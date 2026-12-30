<script setup>
import { onMounted, reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import api from '../api.js';
import SectionHeader from '../components/admin/SectionHeader.vue';
import UiButton from '../components/ui/Button.vue';
import { confirmDialog } from '../utils/dialog.js';

const router = useRouter();
const loading = ref(false);
const error = ref('');
const info = ref('');
const users = ref([]);
const channels = ref([]);
const dms = ref([]);
const searchResults = ref([]);
const searchHasMore = ref(false);
const searchCursorBefore = ref(null);
const searching = ref(false);
const loadingMoreSearch = ref(false);
const searched = ref(false);
const searchError = ref('');
const deletingIds = ref(new Set());
const deletingDmIds = ref(new Set());

const searchForm = reactive({
  keyword: '',
  kind: '',
  userId: '',
  channelId: ''
});

async function loadAll() {
  loading.value = true;
  error.value = '';
  try {
    const payload = await api.adminOverview();
    users.value = payload.users || [];
    channels.value = payload.channels || [];
    dms.value = payload.dms || [];
  } catch (currentError) {
    error.value = currentError?.message || '数据加载失败';
  } finally {
    loading.value = false;
  }
}

async function searchMessages() {
  if (searching.value) {
    return;
  }
  searching.value = true;
  searchError.value = '';
  searched.value = false;
  searchResults.value = [];
  searchHasMore.value = false;
  searchCursorBefore.value = null;
  try {
    const payload = await api.searchMessages(searchForm);
    searchResults.value = payload.messages || [];
    searchHasMore.value = Boolean(payload.hasMore);
    const last = searchResults.value[searchResults.value.length - 1];
    searchCursorBefore.value = last ? last.id : null;
    searched.value = true;
  } catch (currentError) {
    searchResults.value = [];
    searchError.value = currentError?.message || '搜索消息失败';
  } finally {
    searching.value = false;
  }
}

async function loadMoreSearchResults() {
  if (loadingMoreSearch.value || !searchHasMore.value || !searchCursorBefore.value) {
    return;
  }
  loadingMoreSearch.value = true;
  searchError.value = '';
  try {
    const payload = await api.searchMessages({
      ...searchForm,
      before: searchCursorBefore.value
    });
    const page = payload.messages || [];
    const known = new Set(searchResults.value.map((item) => Number(item.id)));
    searchResults.value = [
      ...searchResults.value,
      ...page.filter((item) => !known.has(Number(item.id)))
    ];
    searchHasMore.value = Boolean(payload.hasMore) && page.length > 0;
    const last = searchResults.value[searchResults.value.length - 1];
    searchCursorBefore.value = last ? last.id : null;
  } catch (currentError) {
    searchError.value = currentError?.message || '加载更多失败';
  } finally {
    loadingMoreSearch.value = false;
  }
}

async function deleteMessage(item) {
  if (!item?.id || deletingIds.value.has(item.id)) {
    return;
  }
  if (
    !(await confirmDialog({
      title: '撤回并删除消息',
      message: '确认撤回并删除这条消息吗？删除后所有成员端都会同步移除，此操作不可恢复。',
      confirmText: '撤回并删除',
      tone: 'danger'
    }))
  ) {
    return;
  }
  const next = new Set(deletingIds.value);
  next.add(item.id);
  deletingIds.value = next;
  error.value = '';
  info.value = '';
  try {
    await api.adminDeleteMessage(item.id);
    searchResults.value = searchResults.value.filter((entry) => Number(entry.id) !== Number(item.id));
    info.value = `已删除消息 #${item.id}`;
  } catch (currentError) {
    error.value = currentError?.message || '删除消息失败';
  } finally {
    next.delete(item.id);
    deletingIds.value = new Set(next);
  }
}

async function deleteDm(dm) {
  if (!dm?.id || deletingDmIds.value.has(dm.id)) {
    return;
  }
  if (
    !(await confirmDialog({
      title: '删除私信会话',
      message: `确认删除私信会话「${dm.participants || dm.name}」吗？所有消息对双方均不可见，此操作不可恢复。`,
      confirmText: '删除私信会话',
      tone: 'danger'
    }))
  ) {
    return;
  }
  const next = new Set(deletingDmIds.value);
  next.add(dm.id);
  deletingDmIds.value = next;
  error.value = '';
  info.value = '';
  try {
    await api.adminDeleteDm(dm.id);
    info.value = `已删除私信会话「${dm.participants || dm.name}」`;
    await loadAll();
  } catch (currentError) {
    error.value = currentError?.message || '删除私信会话失败';
  } finally {
    next.delete(dm.id);
    deletingDmIds.value = new Set(next);
  }
}

async function removeChannel(channel) {
  if (
    !(await confirmDialog({
      title: '删除群组',
      message: `确认删除群组 ${channel.name} 吗？此操作不可恢复。`,
      confirmText: '删除群组',
      tone: 'danger'
    }))
  ) {
    return;
  }
  error.value = '';
  info.value = '';
  try {
    await api.deleteChannel(channel.id);
    info.value = `已删除群组 ${channel.name}`;
    await loadAll();
  } catch (currentError) {
    error.value = currentError?.message || '删除群组失败';
  }
}

function openRoom(kind, roomId, title, around) {
  const query = { title };
  if (around) {
    query.around = String(around);
  }
  router.push({
    name: 'admin-room',
    params: { kind, roomId },
    query
  });
}

onMounted(loadAll);
</script>

<template>
	<div class="admin-section">
		<SectionHeader
			title="消息查看"
			description="搜索全站消息，进入任意群组或私信查看上下文，或撤回违规消息。"
		>
			<template #actions>
				<UiButton variant="secondary" :disabled="loading" @click="loadAll">
					{{ loading ? '加载中…' : '刷新数据' }}
				</UiButton>
			</template>
		</SectionHeader>

		<p v-if="error" class="error-text" role="alert">{{ error }}</p>
		<p v-if="info" class="admin-info" role="status">{{ info }}</p>
		<p v-if="loading" class="muted" role="status">消息索引与会话数据加载中…</p>

		<section class="admin-panel">
			<h2 class="admin-panel__title">消息搜索</h2>
			<form class="admin-form" @submit.prevent="searchMessages">
				<div class="admin-search-grid">
					<label class="field">
						<span>关键词</span>
						<input
							v-model.trim="searchForm.keyword"
							name="keyword"
							placeholder="消息内容关键词"
							:disabled="searching"
						/>
					</label>
					<label class="field">
						<span>会话类型</span>
						<select v-model="searchForm.kind" name="kind" :disabled="searching">
							<option value="">全部</option>
							<option value="public">公开群组</option>
							<option value="private">私有群组</option>
							<option value="dm">私信</option>
						</select>
					</label>
					<label class="field">
						<span>发送用户</span>
						<select v-model="searchForm.userId" name="userId" :disabled="searching">
							<option value="">全部</option>
							<option v-for="user in users" :key="user.id" :value="user.id">
								{{ user.displayName }}
							</option>
						</select>
					</label>
					<label class="field">
						<span>群组</span>
						<select v-model="searchForm.channelId" name="channelId" :disabled="searching">
							<option value="">全部</option>
							<option v-for="channel in channels" :key="channel.id" :value="channel.id">
								{{ channel.name }}
							</option>
						</select>
					</label>
				</div>
				<div class="inline-actions">
					<UiButton type="submit" :disabled="searching">
						{{ searching ? '搜索中…' : '开始搜索' }}
					</UiButton>
				</div>
			</form>

			<p v-if="searchError" class="error-text" role="alert">{{ searchError }}</p>

			<div v-if="searchResults.length" class="table-wrap admin-search-results">
				<table class="data-table">
					<thead>
						<tr>
							<th>时间</th>
							<th>发送者</th>
							<th>会话</th>
							<th>内容</th>
							<th>操作</th>
						</tr>
					</thead>
					<tbody>
						<tr v-for="item in searchResults" :key="item.id">
							<td class="admin-cell-time">{{ new Date(item.createdAt).toLocaleString() }}</td>
							<td>{{ item.sender.displayName }}</td>
							<td class="admin-cell-nowrap">
								{{ item.room.kind === 'dm' ? '私信' : '群组' }} · {{ item.room.name }}
							</td>
							<td class="admin-cell-text">
								{{ item.content || item.attachmentName || '（无文本内容）' }}
							</td>
							<td class="admin-cell-nowrap">
								<div class="inline-actions">
									<UiButton
										variant="secondary"
										size="sm"
										@click="openRoom(item.room.kind, item.room.id, item.room.name, item.id)"
									>
										上下文
									</UiButton>
									<UiButton
										variant="destructive"
										size="sm"
										:disabled="deletingIds.has(item.id)"
										@click="deleteMessage(item)"
									>
										{{ deletingIds.has(item.id) ? '删除中' : '删除' }}
									</UiButton>
								</div>
							</td>
						</tr>
					</tbody>
				</table>
			</div>
			<p v-else-if="searched && !searching" class="admin-empty">没有找到匹配的消息。</p>
			<div v-if="searchHasMore" class="inline-actions" style="margin-top: 12px">
				<UiButton variant="secondary" size="sm" :disabled="loadingMoreSearch" @click="loadMoreSearchResults">
					{{ loadingMoreSearch ? '加载中…' : '加载更多结果' }}
				</UiButton>
			</div>
		</section>

		<section class="admin-grid admin-grid--two">
			<div class="admin-panel">
				<div class="admin-panel__head">
					<h2 class="admin-panel__title">群组列表</h2>
					<span class="muted">{{ channels.length }} 个群组</span>
				</div>
				<p v-if="!channels.length" class="admin-empty">
					{{ loading ? '加载中…' : '暂无群组。' }}
				</p>
				<div v-else class="table-wrap">
					<table class="data-table">
						<thead>
							<tr>
								<th>群组</th>
								<th>统计</th>
								<th>操作</th>
							</tr>
						</thead>
						<tbody>
							<tr v-for="channel in channels" :key="channel.id">
								<td>
									<div class="admin-cell-stack">
										<strong>{{ channel.name }}</strong>
										<span class="muted">
											{{ channel.kind === 'private' ? '私有群组' : '公开群组' }} · 群主
											{{ channel.ownerDisplayName }}
										</span>
										<span class="muted">{{ channel.description || '无描述' }}</span>
									</div>
								</td>
								<td class="admin-cell-nowrap">
									{{ channel.memberCount }} 人 / {{ channel.messageCount }} 条
								</td>
								<td>
									<div class="inline-actions">
										<UiButton
											variant="secondary"
											size="sm"
											@click="openRoom(channel.kind, channel.id, channel.name)"
										>
											打开对话
										</UiButton>
										<UiButton
											variant="destructive"
											size="sm"
											@click="removeChannel(channel)"
										>
											删除
										</UiButton>
									</div>
								</td>
							</tr>
						</tbody>
					</table>
				</div>
			</div>

			<div class="admin-panel">
				<div class="admin-panel__head">
					<h2 class="admin-panel__title">私信列表</h2>
					<span class="muted">{{ dms.length }} 个会话</span>
				</div>
				<p v-if="!dms.length" class="admin-empty">
					{{ loading ? '加载中…' : '暂无私信会话。' }}
				</p>
				<div v-else class="table-wrap">
					<table class="data-table">
						<thead>
							<tr>
								<th>参与者</th>
								<th>DM Key</th>
								<th>消息数</th>
								<th>操作</th>
							</tr>
						</thead>
						<tbody>
							<tr v-for="dm in dms" :key="dm.id">
								<td><strong>{{ dm.participants }}</strong></td>
								<td class="admin-mono">{{ dm.name }}</td>
								<td>{{ dm.messageCount }}</td>
								<td>
									<div class="inline-actions">
										<UiButton
											variant="secondary"
											size="sm"
											@click="openRoom('dm', dm.id, dm.participants)"
										>
											打开对话
										</UiButton>
										<UiButton
											variant="destructive"
											size="sm"
											:disabled="deletingDmIds.has(dm.id)"
											@click="deleteDm(dm)"
										>
											{{ deletingDmIds.has(dm.id) ? '删除中' : '删除私信' }}
										</UiButton>
									</div>
								</td>
							</tr>
						</tbody>
					</table>
				</div>
			</div>
		</section>
	</div>
</template>
