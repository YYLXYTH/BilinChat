<script setup>
import { computed, nextTick, onMounted, ref } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import api from '../api.js';
import store from '../store.js';
import UiAvatar from '../components/ui/Avatar.vue';
import UiBadge from '../components/ui/Badge.vue';
import UiButton from '../components/ui/Button.vue';
import { confirmDialog } from '../utils/dialog.js';

const route = useRoute();
const router = useRouter();
const loading = ref(false);
const loadingOlder = ref(false);
const loadingNewer = ref(false);
const error = ref('');
const info = ref('');
const room = ref(null);
const messages = ref([]);
const hasMoreOlder = ref(false);
const hasMoreNewer = ref(false);
const highlightedId = ref(0);

const kind = computed(() => route.params.kind);
const roomId = computed(() => route.params.roomId);
const title = computed(() => route.query.title || room.value?.name || '会话详情');
const session = computed(() => store.session);

function formatTime(value) {
  return new Date(value).toLocaleString();
}

function isOwnMessage(message) {
  return Number(message.sender.id) === Number(session.value?.userId);
}

function firstId() {
  const first = messages.value[0];
  return first ? Number(first.id) : 0;
}

function lastId() {
  const last = messages.value[messages.value.length - 1];
  return last ? Number(last.id) : 0;
}

function mergeUnique(existing, incoming) {
  const map = new Map();
  for (const item of [...existing, ...incoming]) {
    if (item && item.id !== undefined) {
      map.set(Number(item.id), item);
    }
  }
  return [...map.values()].sort((a, b) => Number(a.id) - Number(b.id));
}

async function focusHighlight() {
  if (!highlightedId.value) {
    return;
  }
  await nextTick();
  const el = document.querySelector(`[data-admin-msg-id="${highlightedId.value}"]`);
  const reduceMotion =
    typeof window !== 'undefined' &&
    typeof window.matchMedia === 'function' &&
    window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  el?.scrollIntoView?.({ block: 'center', behavior: reduceMotion ? 'auto' : 'smooth' });
}

async function loadRoom() {
  loading.value = true;
  error.value = '';
  try {
    const around = Number(route.query.around || 0);
    const payload = await api.adminRoomMessages(
      kind.value,
      roomId.value,
      around > 0 ? { around } : {}
    );
    room.value = payload.room;
    messages.value = payload.messages || [];
    hasMoreOlder.value = Boolean(payload.hasMoreBefore ?? payload.hasMore);
    hasMoreNewer.value = Boolean(payload.hasMoreAfter);
    highlightedId.value = around > 0 ? around : 0;
    await focusHighlight();
  } catch (currentError) {
    error.value = currentError?.message || '会话加载失败';
  } finally {
    loading.value = false;
  }
}

async function loadOlder() {
  if (loadingOlder.value || !hasMoreOlder.value || !firstId()) {
    return;
  }
  loadingOlder.value = true;
  try {
    const payload = await api.adminRoomMessages(kind.value, roomId.value, { before: firstId(), limit: 50 });
    const page = payload.messages || [];
    messages.value = mergeUnique(page, messages.value);
    hasMoreOlder.value = Boolean(payload.hasMore);
  } catch (currentError) {
    error.value = currentError?.message || '加载更早消息失败';
  } finally {
    loadingOlder.value = false;
  }
}

async function loadNewer() {
  if (loadingNewer.value || !hasMoreNewer.value || !lastId()) {
    return;
  }
  loadingNewer.value = true;
  try {
    // Context endpoint with a generous window around the current last message loads newer rows too;
    // fetch latest page and take rows beyond lastId if contiguous.
    const payload = await api.getMessageContext(roomId.value, lastId(), 40).catch(() => null);
    if (payload?.messages) {
      const fresh = payload.messages.filter((item) => Number(item.id) > lastId());
      messages.value = mergeUnique(messages.value, fresh);
      hasMoreNewer.value = Boolean(payload.hasMoreAfter);
      return;
    }
    hasMoreNewer.value = false;
  } catch (currentError) {
    error.value = currentError?.message || '加载后续消息失败';
  } finally {
    loadingNewer.value = false;
  }
}

async function deleteMessage(message) {
  if (
    !message?.id ||
    !(await confirmDialog({
      title: '删除消息',
      message: `确认删除消息 #${message.id} 吗？所有成员端会实时收到撤回通知，此操作不可恢复。`,
      confirmText: '删除消息',
      tone: 'danger'
    }))
  ) {
    return;
  }
  error.value = '';
  info.value = '';
  try {
    await api.adminDeleteMessage(message.id);
    messages.value = messages.value.filter((item) => Number(item.id) !== Number(message.id));
    info.value = `已删除消息 #${message.id}`;
  } catch (currentError) {
    error.value = currentError?.message || '删除消息失败';
  }
}

onMounted(loadRoom);
</script>

<template>
	<div class="admin-room-page">
		<div class="admin-room">
			<header class="admin-room-header">
				<div class="admin-room-header__text">
					<p class="admin-room-kicker">
						{{ kind === 'dm' ? '管理员私信查看' : '管理员群组查看' }}
					</p>
					<h1 class="admin-room-title">{{ title }}</h1>
				</div>
				<div class="inline-actions">
					<UiBadge variant="secondary">{{ messages.length }} 条消息</UiBadge>
					<UiButton
						v-if="hasMoreNewer || highlightedId"
						variant="secondary"
						size="sm"
						@click="router.replace({ name: 'admin-room', params: { kind, roomId }, query: { title } }).then(loadRoom)"
					>
						回到最新消息
					</UiButton>
					<UiButton variant="secondary" size="sm" @click="router.push('/admin/messages')">
						返回后台
					</UiButton>
				</div>
			</header>

			<p v-if="error" class="error-text" role="alert">{{ error }}</p>
			<p v-if="info" class="admin-info" role="status">{{ info }}</p>
			<p v-if="loading" class="admin-room-state" role="status">正在加载会话…</p>
			<p v-else-if="!messages.length && !loading" class="admin-room-state">这个会话目前没有消息。</p>
			<template v-else>
				<div v-if="hasMoreOlder" class="inline-actions" style="margin: 12px 0">
					<UiButton variant="secondary" size="sm" :disabled="loadingOlder" @click="loadOlder">
						{{ loadingOlder ? '加载中…' : '加载更早消息' }}
					</UiButton>
				</div>
				<div class="admin-msg-list">
					<article
						v-for="message in messages"
						:key="message.id"
						:data-admin-msg-id="message.id"
						class="admin-msg"
						:class="{
							'admin-msg--own': isOwnMessage(message),
							'admin-msg--highlight': Number(message.id) === highlightedId
						}"
					>
						<UiAvatar
							:src="message.sender.avatarUrl || ''"
							:fallback="message.sender.displayName || '?'"
							size="sm"
						/>
						<div class="admin-msg__body">
							<div class="admin-msg__meta">
								<strong class="admin-msg__sender">
									{{ isOwnMessage(message) ? '我' : message.sender.displayName }}
								</strong>
								<span class="admin-msg__time">{{ formatTime(message.createdAt) }}</span>
								<UiButton variant="ghost" size="sm" class="admin-msg__delete" @click="deleteMessage(message)">
									删除
								</UiButton>
							</div>
							<p v-if="message.content" class="admin-msg__content">{{ message.content }}</p>
							<a
								v-if="message.attachment"
								:href="message.attachment.url"
								target="_blank"
								rel="noreferrer"
								class="admin-msg__attachment"
							>
								<svg viewBox="0 0 24 24" aria-hidden="true">
									<path
										d="M20 11.5l-7.8 7.8a4.5 4.5 0 0 1-6.4-6.4l8.2-8.2a3 3 0 0 1 4.3 4.3l-8.2 8.2a1.5 1.5 0 0 1-2.1-2.1l7.4-7.4"
										fill="none"
										stroke="currentColor"
										stroke-width="1.7"
										stroke-linecap="round"
										stroke-linejoin="round"
									/>
								</svg>
								<span>{{ message.attachment.name }}</span>
							</a>
						</div>
					</article>
				</div>
				<div v-if="hasMoreNewer" class="inline-actions" style="margin-top: 12px">
					<UiButton variant="secondary" size="sm" :disabled="loadingNewer" @click="loadNewer">
						{{ loadingNewer ? '加载中…' : '加载后续消息' }}
					</UiButton>
				</div>
			</template>
		</div>
	</div>
</template>
