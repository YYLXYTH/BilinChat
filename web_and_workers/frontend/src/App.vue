<script setup>
import { onBeforeUnmount, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import api from './api.js';
import { getStoredToken } from './auth-storage.js';
import AppDialogHost from './components/ui/AppDialogHost.vue';
import {
	isInboxLeader,
	startInbox,
	stopInbox,
	subscribeInbox
} from './composables/useInbox.js';
import store from './store.js';
import { useWebNotifications } from './useWebNotifications.js';

const route = useRoute();
const router = useRouter();
const notif = useWebNotifications();
let unsubscribe = null;
let active = false;
let roomPrefsLoadedAt = 0;
let roomPrefsLoading = null;
const roomNotifyModes = new Map();

async function ensureRoomNotifyModes(force = false) {
	if (roomPrefsLoading) {
		await roomPrefsLoading;
		return;
	}
	if (!force && Date.now() - roomPrefsLoadedAt < 60000) {
		return;
	}
	roomPrefsLoading = (async () => {
		try {
			const payload = await api.bootstrap('');
			const channels = Array.isArray(payload?.channels) ? payload.channels : [];
			const dms = Array.isArray(payload?.dms) ? payload.dms : [];
			for (const item of [...channels, ...dms]) {
				roomNotifyModes.set(`${item.kind}:${Number(item.id)}`, item?.mySettings?.notifyMode || 'all');
			}
			roomPrefsLoadedAt = Date.now();
		} catch {
			// Keep last known modes; defaults to 'all'.
		} finally {
			roomPrefsLoading = null;
		}
	})();
	await roomPrefsLoading;
}

function notifyOutsideChat(payload) {
	if (route.name === 'chat' || !isInboxLeader()) {
		return;
	}
	if (payload?.event === 'preferences_changed') {
		void ensureRoomNotifyModes(true);
		return;
	}
	if (payload?.event === 'call_invited') {
		const call = payload.call;
		if (
			!call ||
			call.status !== 'active' ||
			Number(call.createdBy) === Number(store.session?.userId || 0)
		) {
			return;
		}
		const roomKind = call.channelKind || payload.room?.kind || 'public';
		const roomId = Number(call.channelId || payload.room?.id || 0);
		const roomKey = `${roomKind}:${roomId}`;
		const label =
			call.kind === 'screen' ? '屏幕共享' : call.kind === 'video' ? '视频通话' : '语音通话';
		const inviter = payload.inviter?.displayName || call.creatorName || '有人';
		const roomName = payload.room?.name || '会话';
		const openRoom = () => {
			notif.dismissRoomCards(roomKey);
			void router.push({ name: 'chat', query: { room: roomKey } });
		};
		notif.notify({
			messageId: `call-invite:${call.id}:${Date.now()}`,
			roomKey,
			title: `${roomName} · 邀请你进行${label}`,
			body: `${inviter} 邀请你进行${label}`,
			tag: `call:${call.id}`,
			onClick: openRoom
		});
		return;
	}
	if (payload?.event !== 'message' || payload.own) {
		return;
	}
	const room = payload.room;
	const message = payload.message;
	if (!room || !message) {
		return;
	}
	if (!roomPrefsLoadedAt) {
		void ensureRoomNotifyModes();
	}
	const selfId = Number(store.session?.userId || 0);
	if (Number(message.sender?.id || 0) === selfId) {
		return;
	}
	const roomKey = `${room.kind}:${room.id}`;
	const mode = roomNotifyModes.get(roomKey) || 'all';
	if (mode === 'mute' || notif.isRoomMuted(roomKey)) {
		return;
	}
	if (mode === 'mention' && room.kind !== 'dm') {
		const ids = Array.isArray(message.mentionedUserIds)
			? message.mentionedUserIds.map(Number)
			: [];
		const content = String(message.content || '');
		const mentioned = Boolean(message.mentionAll) || ids.includes(selfId) ||
			content.includes('@全体成员');
		if (!mentioned) {
			return;
		}
	}
	const messageId = message.id ?? message.clientMsgId ?? message.createdAt ?? '';
	const openRoom = () => {
		notif.dismissRoomCards(roomKey);
		void router.push({ name: 'chat', query: { room: roomKey } });
	};
	notif.notify({
		messageId: `msg:${messageId}`,
		roomKey,
		title: room.kind === 'dm' ? message.sender?.displayName || '新私信' : room.name || '新消息',
		body: String(message.content || '').trim().slice(0, 120) || (`[文件] ${message.attachment?.name || ''}`.trim()) || '你有一条新消息',
		tag: `room:${roomKey}`,
		onClick: openRoom
	});
}

function syncSubscription(token) {
	if (token) {
		startInbox();
		if (!unsubscribe) {
			unsubscribe = subscribeInbox(notifyOutsideChat);
		}
		void ensureRoomNotifyModes(true);
		active = true;
	} else if (active) {
		stopInbox();
		if (unsubscribe) {
			unsubscribe();
			unsubscribe = null;
		}
		roomNotifyModes.clear();
		roomPrefsLoadedAt = 0;
		active = false;
	}
}

watch(
	() => store.token || getStoredToken(),
	(token) => syncSubscription(token),
	{ immediate: true }
);

onBeforeUnmount(() => {
	if (unsubscribe) {
		unsubscribe();
		unsubscribe = null;
	}
});
</script>

<template>
  <router-view v-slot="{ Component }">
    <Transition name="page" mode="out-in">
      <component :is="Component" :key="route.matched[0]?.path || route.path" />
    </Transition>
  </router-view>
  <AppDialogHost />
</template>
