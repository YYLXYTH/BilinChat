<script setup>
import { computed, onMounted, reactive, ref } from 'vue';
import api from '../api.js';
import store from '../store.js';
import MetricCard from '../components/admin/MetricCard.vue';
import SectionHeader from '../components/admin/SectionHeader.vue';
import UiAvatar from '../components/ui/Avatar.vue';
import UiBadge from '../components/ui/Badge.vue';
import UiButton from '../components/ui/Button.vue';
import { confirmDialog, promptDialog } from '../utils/dialog.js';

const loading = ref(false);
const error = ref('');
const info = ref('');
const users = ref([]);
const inviteSubmitting = ref(false);
const userSubmitting = ref(false);
const userTypeBusyId = ref(0);
const invites = ref([]);
const copiedInviteId = ref(0);

const createUserForm = reactive({
  username: '',
  displayName: '',
  password: '',
  isAdmin: false
});
const inviteForm = reactive({
  note: ''
});

const currentUserId = computed(() => Number(store.session?.userId || 0));
const activeUserCount = computed(
  () => users.value.filter((user) => !user.isDisabled).length
);

async function loadUsers() {
  loading.value = true;
  error.value = '';
  try {
    const [usersPayload, invitePayload] = await Promise.all([
      api.adminUsers(),
      api.listAdminRegisterLinks()
    ]);
    users.value = usersPayload.users || [];
    invites.value = invitePayload.invites || [];
  } catch (currentError) {
    error.value = currentError?.message || '用户数据加载失败';
  } finally {
    loading.value = false;
  }
}

async function submitUser() {
  if (userSubmitting.value) {
    return;
  }
  error.value = '';
  info.value = '';
  const username = createUserForm.username.trim();
  const displayName = createUserForm.displayName.trim();
  if (!username || !displayName || !createUserForm.password) {
    error.value = '请填写用户名、显示名称和初始密码';
    return;
  }

  userSubmitting.value = true;
  try {
    await api.createUser({
      username,
      displayName,
      password: createUserForm.password,
      isAdmin: createUserForm.isAdmin === true
    });
    createUserForm.username = '';
    createUserForm.displayName = '';
    createUserForm.password = '';
    createUserForm.isAdmin = false;
    info.value = '用户已创建';
    await loadUsers();
  } catch (currentError) {
    error.value = currentError?.message || '创建用户失败';
  } finally {
    userSubmitting.value = false;
  }
}

async function toggleUser(user) {
  error.value = '';
  info.value = '';
  const nextDisabled = !user.isDisabled;
  try {
    await api.updateUser(user.id, { isDisabled: nextDisabled });
    info.value = nextDisabled
      ? `已禁用用户 ${user.displayName}`
      : `已启用用户 ${user.displayName}`;
    await loadUsers();
  } catch (currentError) {
    error.value = currentError?.message || '更新用户状态失败';
  }
}

async function changeUserType(user, event) {
  const select = event?.target;
  const nextIsAdmin = select?.value === 'admin';
  const currentlyAdmin = user.isAdmin === true;
  const resetSelect = () => {
    if (select) {
      select.value = currentlyAdmin ? 'admin' : 'member';
    }
  };
  if (
    userTypeBusyId.value ||
    user.id === currentUserId.value ||
    currentlyAdmin === nextIsAdmin
  ) {
    resetSelect();
    return;
  }
  if (
    !nextIsAdmin &&
    !(await confirmDialog({
      title: '移除管理员身份',
      message: `确认将 ${user.displayName} 的管理员身份移除吗？`,
      confirmText: '移除管理员',
      tone: 'danger'
    }))
  ) {
    resetSelect();
    return;
  }
  error.value = '';
  info.value = '';
  userTypeBusyId.value = user.id;
  try {
    await api.updateUser(user.id, { isAdmin: nextIsAdmin });
    info.value = nextIsAdmin
      ? `已将 ${user.displayName} 设为管理员`
      : `已移除 ${user.displayName} 的管理员身份`;
    await loadUsers();
  } catch (currentError) {
    resetSelect();
    error.value = currentError?.message || '更新用户类型失败';
  } finally {
    userTypeBusyId.value = 0;
  }
}

async function resetPassword(user) {
  const password = await promptDialog({
    title: '重置密码',
    message: `为 ${user.displayName} 设置新密码，长度需为 6-128 个字符。`,
    confirmText: '重置密码',
    prompt: {
      label: '新密码',
      placeholder: '请输入 6-128 位新密码',
      inputType: 'password',
      minLength: 6,
      maxLength: 128,
      required: true
    }
  });
  if (password === null) {
    return;
  }
  if (password.length < 6 || password.length > 128) {
    error.value = '密码长度需为 6-128 个字符';
    return;
  }
  error.value = '';
  info.value = '';
  try {
    await api.resetPassword(user.id, password);
    info.value = `已为 ${user.displayName} 重置密码`;
  } catch (currentError) {
    error.value = currentError?.message || '重置密码失败';
  }
}

async function removeUser(user) {
  if (
    !(await confirmDialog({
      title: '删除用户',
      message: `确认删除用户 ${user.displayName} 吗？此操作不可恢复。`,
      confirmText: '删除用户',
      tone: 'danger'
    }))
  ) {
    return;
  }
  error.value = '';
  info.value = '';
  try {
    await api.deleteUser(user.id);
    info.value = `已删除用户 ${user.displayName}`;
    await loadUsers();
  } catch (currentError) {
    error.value = currentError?.message || '删除用户失败';
  }
}

function inviteLinkUrl(token) {
  return new URL(`/register/${token}`, window.location.origin).toString();
}

function inviteStatus(invite) {
  if (invite.isAvailable) {
    return { label: '可用 · 限 1 人注册', variant: 'success' };
  }
  if (invite.deletedAt) {
    return { label: '已停用', variant: 'secondary' };
  }
  return { label: '已使用', variant: 'warning' };
}

async function createInvite() {
  if (inviteSubmitting.value) {
    return;
  }
  inviteSubmitting.value = true;
  error.value = '';
  info.value = '';
  try {
    const payload = await api.createAdminRegisterLink(inviteForm);
    invites.value = [payload.invite, ...invites.value];
    inviteForm.note = '';
    info.value = '注册链接已创建';
  } catch (currentError) {
    error.value = currentError?.message || '创建注册链接失败';
  } finally {
    inviteSubmitting.value = false;
  }
}

async function copyInvite(invite) {
  try {
    await navigator.clipboard.writeText(inviteLinkUrl(invite.token));
    copiedInviteId.value = invite.id;
    window.setTimeout(() => {
      if (copiedInviteId.value === invite.id) {
        copiedInviteId.value = 0;
      }
    }, 1600);
  } catch {
    error.value = '复制失败，请手动复制链接';
  }
}

async function revokeInvite(invite) {
  if (
    !(await confirmDialog({
      title: '停用注册链接',
      message: '确认停用这个注册链接吗？停用后其他人将无法再通过该链接注册。',
      confirmText: '停用链接',
      tone: 'danger'
    }))
  ) {
    return;
  }

  error.value = '';
  info.value = '';
  try {
    await api.revokeAdminRegisterLink(invite.id);
    invites.value = invites.value.map((item) =>
      item.id === invite.id
        ? { ...item, deletedAt: new Date().toISOString(), isAvailable: false }
        : item
    );
    info.value = '注册链接已停用';
  } catch (currentError) {
    error.value = currentError?.message || '停用注册链接失败';
  }
}

onMounted(loadUsers);
</script>

<template>
	<div class="admin-section">
		<SectionHeader title="用户管理" description="统一处理站内账号的创建、状态控制和密码维护。">
			<template #actions>
				<div class="admin-metrics admin-metrics--compact">
					<MetricCard label="总用户数" :value="users.length" />
					<MetricCard label="正常用户" :value="activeUserCount" />
				</div>
			</template>
		</SectionHeader>

		<p v-if="error" class="error-text" role="alert">{{ error }}</p>
		<p v-if="info" class="admin-info" role="status">{{ info }}</p>
		<p v-if="loading" class="muted" role="status">用户数据加载中…</p>

		<section class="admin-grid admin-grid--two">
			<div class="admin-panel">
				<h2 class="admin-panel__title">创建用户</h2>
				<form class="admin-form" novalidate @submit.prevent="submitUser">
					<label class="field">
						<span>用户名</span>
						<input
							v-model.trim="createUserForm.username"
							name="new-username"
							autocomplete="off"
							placeholder="登录用户名"
							:disabled="userSubmitting"
						/>
					</label>
					<label class="field">
						<span>显示名称</span>
						<input
							v-model.trim="createUserForm.displayName"
							name="new-display-name"
							autocomplete="off"
							placeholder="聊天中显示的名称"
							:disabled="userSubmitting"
						/>
					</label>
					<label class="field">
						<span>初始密码</span>
						<input
							v-model="createUserForm.password"
							name="new-user-password"
							type="password"
							autocomplete="new-password"
							minlength="6"
							maxlength="128"
							placeholder="设置初始登录密码（6-128 位）"
							:disabled="userSubmitting"
						/>
					</label>
					<label class="admin-check">
						<input
							v-model="createUserForm.isAdmin"
							type="checkbox"
							name="new-user-is-admin"
							:disabled="userSubmitting"
						/>
						<span>设为管理员</span>
					</label>
					<UiButton type="submit" block :disabled="userSubmitting">
						{{ userSubmitting ? '创建中…' : '创建用户' }}
					</UiButton>
				</form>
			</div>

			<div class="admin-panel">
				<h2 class="admin-panel__title">注册链接</h2>
				<form class="admin-form" @submit.prevent="createInvite">
					<label class="field">
						<span>链接备注</span>
						<input
							v-model.trim="inviteForm.note"
							name="invite-note"
							placeholder="例如：四月新成员入口"
							:disabled="inviteSubmitting"
						/>
					</label>
					<UiButton type="submit" block :disabled="inviteSubmitting">
						{{ inviteSubmitting ? '创建中…' : '创建一次性注册链接' }}
					</UiButton>
				</form>

				<div class="admin-invite-list">
					<p v-if="!invites.length" class="admin-empty">还没有注册链接。</p>
					<article v-for="invite in invites" :key="invite.id" class="admin-invite">
						<div class="admin-invite__head">
							<div class="admin-invite__title">
								<strong>{{ invite.note || '未命名注册链接' }}</strong>
								<UiBadge :variant="inviteStatus(invite).variant">
									{{ inviteStatus(invite).label }}
								</UiBadge>
							</div>
							<div class="inline-actions">
								<UiButton variant="secondary" size="sm" @click="copyInvite(invite)">
									{{ copiedInviteId === invite.id ? '已复制' : '复制链接' }}
								</UiButton>
								<UiButton
									v-if="invite.isAvailable"
									variant="destructive"
									size="sm"
									@click="revokeInvite(invite)"
								>
									停用
								</UiButton>
							</div>
						</div>
						<div class="admin-invite__url">{{ inviteLinkUrl(invite.token) }}</div>
						<div class="admin-invite__meta">
							<span>创建者：{{ invite.creatorDisplayName }}</span>
							<span>创建时间：{{ new Date(invite.createdAt).toLocaleString() }}</span>
							<span v-if="invite.consumerDisplayName">
								使用者：{{ invite.consumerDisplayName }}
							</span>
						</div>
					</article>
				</div>
			</div>
		</section>

		<section class="admin-panel">
			<div class="admin-panel__head">
				<h2 class="admin-panel__title">用户列表</h2>
				<span class="muted">{{ users.length }} 个账号</span>
			</div>
			<p v-if="!loading && !users.length" class="admin-empty">暂无用户数据。</p>
			<div v-else class="table-wrap">
				<table class="data-table">
					<thead>
						<tr>
							<th>用户</th>
							<th>状态</th>
							<th>类型</th>
							<th>创建时间</th>
							<th>操作</th>
						</tr>
					</thead>
					<tbody>
						<tr v-for="user in users" :key="user.id">
							<td>
								<div class="admin-cell-main">
									<UiAvatar
										:src="user.avatarUrl || ''"
										:fallback="user.displayName || user.username || '?'"
										size="sm"
									/>
									<div class="admin-cell-main__text">
										<strong>{{ user.displayName }}</strong>
										<span class="muted">@{{ user.username }}</span>
									</div>
								</div>
							</td>
							<td>
								<UiBadge :variant="user.isDisabled ? 'secondary' : 'success'">
									{{ user.isDisabled ? '已禁用' : '正常' }}
								</UiBadge>
							</td>
							<td>
								<label
									class="field"
									:title="user.id === currentUserId ? '不能修改自己的用户类型' : undefined"
								>
									<select
										:value="user.isAdmin ? 'admin' : 'member'"
										aria-label="用户类型"
										:disabled="user.id === currentUserId || userTypeBusyId === user.id"
										@change="changeUserType(user, $event)"
									>
										<option value="member">普通用户</option>
										<option value="admin">管理员</option>
									</select>
								</label>
							</td>
							<td class="admin-cell-time">{{ new Date(user.createdAt).toLocaleString() }}</td>
							<td>
								<div class="inline-actions">
									<UiButton variant="secondary" size="sm" @click="toggleUser(user)">
										{{ user.isDisabled ? '启用' : '禁用' }}
									</UiButton>
									<UiButton variant="secondary" size="sm" @click="resetPassword(user)">
										重置密码
									</UiButton>
									<UiButton variant="destructive" size="sm" @click="removeUser(user)">
										删除
									</UiButton>
								</div>
							</td>
						</tr>
					</tbody>
				</table>
			</div>
		</section>
	</div>
</template>
