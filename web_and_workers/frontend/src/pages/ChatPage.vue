<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import api from '../api.js';
import AppRail from '../components/chat/AppRail.vue';
import CallInviteModal from '../components/chat/CallInviteModal.vue';
import CallOverlay from '../components/chat/CallOverlay.vue';
import ChatHeader from '../components/chat/ChatHeader.vue';
import ConversationSidebar from '../components/chat/ConversationSidebar.vue';
import EmptyChatState from '../components/chat/EmptyChatState.vue';
import ForwardPickerModal from '../components/chat/ForwardPickerModal.vue';
import GroupEditorModal from '../components/chat/GroupEditorModal.vue';
import ImageViewer from '../components/chat/ImageViewer.vue';
import MessageComposer from '../components/chat/MessageComposer.vue';
import MessageList from '../components/chat/MessageList.vue';
import RoomSidePanel from '../components/chat/RoomSidePanel.vue';
import { useActiveRoom } from '../composables/useActiveRoom.js';
import { useCalls } from '../composables/useCalls.js';
import { useChatRoom } from '../composables/useChatRoom.js';
import { useChatSidebar } from '../composables/useChatSidebar.js';
import { useChatViewport } from '../composables/useChatViewport.js';
import {
	collectAttachmentUrls,
	deleteCachedMediaUrls,
	deleteRoomMessages,
	pruneMessagesBefore,
	removeMessageIdsFromCache,
	removeMessagesUpToId
} from '../local-cache.js';
import { markRecalledQuotes } from '../utils/quoteRecall.js';
import {
	inboxStatus,
	isInboxLeader,
	onInboxSyncNeeded,
	reconnectInboxIfUnhealthy,
	reconnectInboxNow,
	subscribeInbox
} from '../composables/useInbox.js';
import store from '../store.js';
import { theme, toggleTheme } from '../theme.js';
import { useWebNotifications } from '../useWebNotifications.js';

const router = useRouter();
const route = useRoute();
const error = ref('');
const activeRoom = ref(null);
const atBottom = ref(true);
const toast = ref('');
const contextMode = ref(false);
const sidePanelView = ref('');
const replyTarget = ref(null);
const forwardPicker = ref(null);
const forwardSending = ref(false);
const selectionResetKey = ref(0);
const imageViewerOpen = ref(false);
const imageViewerIndex = ref(0);
const groupSettingsForm = reactive({
	name: '',
	description: '',
	announcement: '',
	avatarUrl: '',
	avatarKey: ''
});

const notif = useWebNotifications();
const showNotifPrompt = notif.showPermissionPrompt;
const notifCards = notif.inPageCards;
const { resolved: themeResolved } = theme;

const session = computed(() => store.session);
const showAdminEntry = computed(() => Boolean(session.value?.isAdmin));
const ownUserId = computed(() => Number(session.value?.userId || 0));
const features = computed(() => store.features || {});
const uploadsEnabled = computed(() => features.value.uploads !== false);
const maxMessageLength = computed(() =>
	Math.max(1, Number(features.value.maxMessageLength || 4000))
);
const siteName = computed(() => store.site?.siteName || 'Edgechat');
const siteIconUrl = computed(() => store.site?.siteIconUrl || '');
const lastRoomStorageKey = computed(
	() => `edgechat.lastRoom.${Number(session.value?.userId || 0) || 'guest'}`
);

let toastTimer = null;
let unsubscribeInbox = null;
let unsubscribeSync = null;
let titleFlashTimer = null;
let titleFlashPhase = false;

function showToast(message) {
	if (!message) {
		return;
	}
	toast.value = message;
	if (toastTimer) {
		clearTimeout(toastTimer);
	}
	toastTimer = setTimeout(() => {
		toast.value = '';
		toastTimer = null;
	}, 3200);
}

const {
	isMobile,
	isDesktop,
	mobileView,
	showMemberPanel,
	syncViewportState,
	openConversationView,
	returnToConversationList,
	closeMemberPanel
} = useChatViewport({ activeRoom });

const {
	activeRoomKey,
	canManageActiveRoom,
	hasManageLayer,
	activeRoomSubtitle,
	applyActiveChannel,
	selectDm,
	syncGroupSettingsForm
} = useActiveRoom({ activeRoom, groupSettingsForm });

const calls = useCalls({
	activeRoom,
	activeRoomKey,
	ownUserId,
	rooms: () => channels.value,
	notif,
	showToast,
	router,
	isAdmin: computed(() => Boolean(session.value?.isAdmin))
});

const sidebar = useChatSidebar({
	error,
	applyActiveChannel,
	selectDm,
	getActiveRoomKey: () => activeRoomKey.value,
	getSessionUserId: () => Number(store.session?.userId || 0),
	isActiveRoomAtBottom: () =>
		atBottom.value && (!isMobile.value || mobileView.value === 'chat'),
	getActiveCallForRoom: (kind, id) => calls.getActiveCallForRoom(kind, id)
});

const {
	channels,
	users,
	sidebarLoading,
	initialized: sidebarInitialized,
	showQuickActions,
	quickActionMode,
	groupSubmitting,
	createGroupForm,
	groupVisibilityOptions,
	usersWithoutDm,
	conversationItems,
	unreadTotal,
	formatListTime,
	toggleQuickActions,
	setQuickActionMode,
	refreshSidebar,
	scheduleSidebarRefresh,
	hydrateSyncMeta,
	catchUp,
	openConversation: openConversationInternal,
	openDmWithUser: openDmWithUserInternal,
	createGroup,
	applyInboxMessage,
	applyOwnMessage,
	applyPreferencesChanged,
	applySyncedReads,
	removeRoom,
	getRoom,
	getReadCursor,
	queueRead,
	dispose: disposeSidebar
} = sidebar;

const chatRoom = useChatRoom({
	activeRoom,
	channels,
	users,
	session,
	error,
	refreshSidebar,
	canManageActiveRoom,
	syncGroupSettingsForm,
	groupSettingsForm,
	returnToConversationList,
	onMessageSent: handleOwnMessageSent,
	replyTarget,
	syncNow: runCatchUp
});

const {
	groupMembers,
	messages,
	highlightMessageId,
	loading,
	loadingOlder,
	loadOlderError,
	hasMoreOlder,
	memberLoading,
	memberError,
	composerText,
	pendingAttachments,
	uploadingAttachment,
	uploadingAttachmentName,
	uploadErrors,
	groupSettingsSaving,
	groupAvatarUploading,
	showGroupEditor,
	loadMessages,
	loadOlder,
	loadMembers,
	persistCurrentMessages,
	leaveActiveRoomDraft,
	receiveMessage,
	sendMessage,
	retryMessage,
	discardFailed,
	stageFiles,
	removePendingAttachment,
	retryPendingAttachment,
	openGroupEditor,
	closeGroupEditor,
	removeMember,
	deleteGroup,
	uploadGroupAvatarFile,
	saveGroupSettings,
	jumpToMessage,
	leaveGroup,
	transferGroupOwner
} = chatRoom;

const memberPanelOpen = computed(
	() =>
		Boolean(activeRoom.value) &&
		hasManageLayer.value &&
		Boolean(showMemberPanel.value)
);

const canModerateRoom = computed(
	() =>
		Boolean(activeRoom.value) &&
		(session.value?.isAdmin ||
			Boolean(activeRoom.value?.canModerate) ||
			Boolean(activeRoom.value?.canManage) ||
			['owner', 'admin'].includes(activeRoom.value?.myRole || ''))
);

const canMentionAll = computed(
	() =>
		Boolean(activeRoom.value) &&
		activeRoom.value.kind !== 'dm' &&
		(session.value?.isAdmin ||
			['owner', 'admin'].includes(activeRoom.value?.myRole || '') ||
			Boolean(activeRoom.value?.canManage))
);

const memberCount = computed(
	() => groupMembers.value.length || Number(activeRoom.value?.memberCount || 0)
);

const imageMessages = computed(() => {
	const list = [];
	for (const message of messages.value) {
		const attachment = message?.attachment;
		if (!attachment?.url) {
			continue;
		}
		if (!String(attachment.type || '').toLowerCase().startsWith('image/')) {
			continue;
		}
		list.push({
			key: `${message.id ?? message.clientMsgId ?? list.length}:${attachment.key || attachment.url}`,
			url: attachment.url,
			name: attachment.name || '图片',
			message
		});
	}
	return list;
});

const showRail = computed(() => isDesktop.value);
const showSidebarFooter = computed(() => !isDesktop.value);
const showSidebarPane = computed(
	() => !isMobile.value || mobileView.value === 'list'
);
const showChatPane = computed(
	() => !isMobile.value || mobileView.value === 'chat'
);
const chatAppClasses = computed(() => ({
	'chat-app--mobile-list': isMobile.value && mobileView.value === 'list',
	'chat-app--mobile-chat': isMobile.value && mobileView.value === 'chat'
}));

function handleOwnMessageSent(roomSnapshot, serverMessage) {
	if (!roomSnapshot || !serverMessage) {
		return;
	}
	applyOwnMessage(
		{
			id: roomSnapshot.id,
			kind: roomSnapshot.kind,
			name: roomSnapshot.name || ''
		},
		serverMessage
	);
}

function persistActiveRoomMessages() {
	if (contextMode.value) {
		return;
	}
	void persistCurrentMessages();
}

// Serialize non-active-room cache mutations so a queued append can never
// overwrite a newer delete / prune snapshot for the same room.
let cacheTaskChain = Promise.resolve();

function enqueueCacheTask(task) {
	const run = cacheTaskChain.catch(() => {}).then(task).catch(() => {});
	cacheTaskChain = run;
	return run;
}

function flushCacheTasks() {
	return cacheTaskChain.catch(() => {});
}

function cacheRoomKey(room) {
	if (!room) {
		return '';
	}
	if (typeof room === 'string') {
		return room;
	}
	if (room.id === undefined || room.id === null || !room.kind) {
		return '';
	}
	return `${room.kind}:${room.id}`;
}

// Append a realtime / synced message to a cached room that is not updating
// its live list (inactive room, or active room while viewing a context jump).
function appendMessageToRoomCache(room, message, options = {}) {
	const userId = ownUserId.value;
	const roomKey = cacheRoomKey(room);
	const messageId = Number(message?.id || 0);
	if (!userId || !roomKey || !Number.isFinite(messageId) || messageId <= 0) {
		return Promise.resolve();
	}
	const clean = { ...message };
	delete clean.room;
	const replaceClientMsgId = options?.replaceClientMsgId || clean.clientMsgId || '';
	return enqueueCacheTask(async () => {
		const record = await loadRoomMessages(userId, roomKey);
		if (!record || !Array.isArray(record.messages) || !record.messages.length) {
			return;
		}
		const serverMessages = [];
		const extras = [];
		for (const item of record.messages) {
			if (!item) {
				continue;
			}
			if (typeof item.id === 'number') {
				if (item.id !== messageId) {
					serverMessages.push(item);
				}
			} else if (!(replaceClientMsgId && item.clientMsgId === replaceClientMsgId)) {
				extras.push(item);
			}
		}
		serverMessages.push(clean);
		serverMessages.sort((left, right) => Number(left.id) - Number(right.id));
		let nextMessages = [...serverMessages, ...extras];
		let hasMoreOlder = Boolean(record.hasMoreOlder);
		if (nextMessages.length > 400) {
			nextMessages = nextMessages.slice(-400);
			hasMoreOlder = true;
		}
		await saveRoomMessages(userId, roomKey, {
			messages: nextMessages,
			hasMoreOlder
		});
	});
}

function updateMessageInRoomCache(room, message) {
	const userId = ownUserId.value;
	const roomKey = cacheRoomKey(room);
	const messageId = Number(message?.id || 0);
	if (!userId || !roomKey || !Number.isFinite(messageId) || messageId <= 0) {
		return Promise.resolve();
	}
	const clean = { ...message };
	delete clean.room;
	return enqueueCacheTask(async () => {
		const record = await loadRoomMessages(userId, roomKey);
		if (!record || !Array.isArray(record.messages) || !record.messages.length) {
			return;
		}
		let changed = false;
		const next = record.messages.map((item) => {
			if (typeof item?.id === 'number' && item.id === messageId) {
				changed = true;
				return { ...item, ...clean };
			}
			return item;
		});
		if (!changed) {
			return;
		}
		await saveRoomMessages(userId, roomKey, {
			messages: next,
			hasMoreOlder: Boolean(record.hasMoreOlder)
		});
	});
}

function purgeMessagesUpToWatermark(room, maxId, knownMessages = []) {
	const userId = ownUserId.value;
	const roomKey = cacheRoomKey(room);
	const limit = Number(maxId);
	if (!userId || !roomKey || !Number.isFinite(limit) || limit <= 0) {
		return Promise.resolve();
	}
	return enqueueCacheTask(async () => {
		const removed = await removeMessagesUpToId(userId, roomKey, limit);
		const urls = collectAttachmentUrls([...(removed || []), ...(knownMessages || [])]);
		if (urls.length) {
			await deleteCachedMediaUrls(urls);
		}
	});
}

async function purgeDeletedMessages(ids, knownMessages = []) {
	const userId = ownUserId.value;
	if (!userId) {
		return;
	}
	const uniqueIds = [
		...new Set(
			(Array.isArray(ids) ? ids : [ids])
				.map((id) => Number(id))
				.filter((id) => Number.isFinite(id) && id > 0)
		)
	];
	if (!uniqueIds.length) {
		return;
	}
	await enqueueCacheTask(async () => {
		const removed = await removeMessageIdsFromCache(userId, uniqueIds);
		const urls = collectAttachmentUrls([...(removed || []), ...(knownMessages || [])]);
		if (urls.length) {
			await deleteCachedMediaUrls(urls);
		}
	});
}

// Server retention: drop locally cached messages older than the cutoff and
// remove their cached media in the same pass.
async function applyRetentionCutoff(userId, cutoffIso) {
	const cutoffMs = Date.parse(cutoffIso || '');
	if (!userId || !Number.isFinite(cutoffMs) || cutoffMs <= 0) {
		return;
	}
	const locallyRemoved = [];
	if (activeRoom.value) {
		const kept = [];
		for (const message of messages.value) {
			const created = Date.parse(message?.createdAt || '');
			if (Number.isFinite(created) && created < cutoffMs) {
				locallyRemoved.push(message);
			} else {
				kept.push(message);
			}
		}
		if (locallyRemoved.length) {
			messages.value = kept;
		}
	}
	await enqueueCacheTask(async () => {
		const removed = await pruneMessagesBefore(userId, cutoffIso);
		const urls = collectAttachmentUrls([...(removed || []), ...locallyRemoved]);
		if (urls.length) {
			await deleteCachedMediaUrls(urls);
		}
	});
	persistActiveRoomMessages();
}

function buildReplyQuote(target) {
	const attachment = target?.attachment || null;
	return {
		kind: 'reply',
		messageId: Number(target?.id || 0),
		channelId: Number(activeRoom.value?.id || 0),
		senderName: target?.sender?.displayName || target?.sender?.username || '成员',
		content: String(target?.content || '').trim().slice(0, 200),
		attachment: attachment
			? {
					name: attachment.name || '',
					type: attachment.type || '',
					size: Number(attachment.size || 0)
				}
			: null
	};
}

const composerSending = ref(false);

async function handleComposerSend(options = {}) {
	if (composerSending.value) {
		return false;
	}
	const roomKey = activeRoomKey.value;
	const target = replyTarget.value;
	const payload = { ...options };
	if (target) {
		const quote = buildReplyQuote(target);
		payload.quote = quote;
		payload.optimisticQuote = quote;
	}
	// Clear the reply bar synchronously so a quick Enter keypress or a room
	// switch can never re-send the same quote. On failure (nothing enqueued)
	// restore it only if the user is still in the same room.
	replyTarget.value = null;
	composerSending.value = true;
	let ok = false;
	try {
		ok = await sendMessage(payload);
	} finally {
		composerSending.value = false;
	}
	if (!ok && error.value) {
		showToast(error.value);
		if (target && activeRoomKey.value === roomKey && !replyTarget.value) {
			replyTarget.value = target;
		}
	}
	return ok;
}

function handleReply(message) {
	if (!message) {
		return;
	}
	if (message.recalled) {
		showToast('原消息已被撤回，无法引用');
		return;
	}
	replyTarget.value = message;
}

// Apply a recalled/deleted original message to every local reply quote that
// references it, regardless of room, and clear a stale composer reply target.
function applyLocalQuoteRecall(messageId) {
	const next = markRecalledQuotes(messages.value, messageId);
	if (next) {
		messages.value = next;
	}
	const targetId = Number(replyTarget.value?.id || 0);
	if (targetId > 0 && targetId === Number(messageId)) {
		replyTarget.value = null;
		showToast('原消息已被撤回，已取消引用');
	}
}

function handleClearReply() {
	replyTarget.value = null;
}

function handleOpenImage(message) {
	const list = imageMessages.value;
	if (!list.length) {
		return;
	}
	let index = list.findIndex((item) => item.message === message);
	if (index < 0) {
		const targetId = Number(message?.id || 0);
		const targetUrl = message?.attachment?.url || '';
		index = list.findIndex(
			(item) => Number(item.message?.id || 0) === targetId && item.url === targetUrl
		);
	}
	imageViewerIndex.value = Math.max(0, index);
	imageViewerOpen.value = true;
}

function closeImageViewer() {
	imageViewerOpen.value = false;
}

function handleMessageForward(payload) {
	const list = Array.isArray(payload?.messages) ? payload.messages.filter(Boolean) : [];
	if (!list.length) {
		return;
	}
	const mode = payload?.mode === 'merged' || list.length > 1 ? 'merged' : 'single';
	forwardPicker.value = { mode, messages: list };
}

async function handleRecallMessage(message) {
	if (!message?.id) {
		return;
	}
	const messageId = Number(message.id);
	if (!Number.isFinite(messageId) || messageId <= 0) {
		return;
	}
	const isOwn = Number(message.sender?.id || 0) === ownUserId.value;
	const privileged = canModerateRoom.value;
	if (!isOwn && !privileged) {
		showToast('只能撤回自己的消息');
		return;
	}
	if (isOwn && !privileged) {
		const created = new Date(message.createdAt || 0).getTime();
		if (Number.isFinite(created) && created > 0 && Date.now() - created > 2 * 60 * 1000) {
			showToast('超过 2 分钟的消息不能撤回');
			return;
		}
	}
	const prompt = isOwn ? '确认撤回这条消息吗？' : '确认撤回该成员的消息吗？';
	if (typeof window !== 'undefined' && !window.confirm(prompt)) {
		return;
	}
	try {
		await api.recallMessage(messageId);
		const removedMessage =
			messages.value.find((item) => typeof item.id === 'number' && item.id === messageId) ||
			message;
		messages.value = messages.value.filter(
			(item) => !(typeof item.id === 'number' && item.id === messageId)
		);
		applyLocalQuoteRecall(messageId);
		void purgeDeletedMessages([messageId], [removedMessage]);
		persistActiveRoomMessages();
		showToast('消息已撤回');
	} catch (error) {
		if (error?.code === 'RECALL_EXPIRED') {
			showToast('超过 2 分钟的消息不能撤回');
		} else {
			showToast(error?.message || '撤回失败，请稍后再试');
		}
	}
}

function handleForwardFromViewer(message) {
	if (!message) {
		return;
	}
	handleMessageForward({ messages: [message], mode: 'single' });
}

function handleCloseForwardPicker() {
	if (forwardSending.value) {
		return;
	}
	forwardPicker.value = null;
}

function buildForwardOptimisticItem(message) {
	const attachment = message?.attachment || null;
	return {
		senderName: message?.sender?.displayName || message?.sender?.username || '成员',
		createdAt: message?.createdAt || new Date().toISOString(),
		content: String(message?.content || ''),
		attachment: attachment
			? {
					key: attachment.key || '',
					name: attachment.name || '',
					type: attachment.type || '',
					size: Number(attachment.size || 0),
					width: Number(attachment.width || 0) || null,
					height: Number(attachment.height || 0) || null,
					url: attachment.url || ''
				}
			: null
	};
}

async function handleForwardSelect(room) {
	const picker = forwardPicker.value;
	if (!picker || !room || forwardSending.value) {
		return;
	}
	if (room.kind !== 'dm' && room.source && room.source.isMember === false) {
		showToast('你尚未加入该群组，无法发送');
		return;
	}
	const targetKey = room.key || `${room.kind}:${room.id}`;
	const targetIsActive =
		targetKey === activeRoomKey.value &&
		Boolean(activeRoom.value) &&
		activeRoom.value.kind === room.kind &&
		Number(activeRoom.value.id) === Number(room.id);
	const targetName = room.title || room.originalTitle || '会话';
	const roomSnapshot = { id: room.id, kind: room.kind, name: targetName };
	forwardSending.value = true;
	try {
		let success = false;
		if (picker.mode === 'merged') {
			const messageIds = picker.messages
				.map((message) => Number(message?.id))
				.filter((id) => Number.isInteger(id) && id > 0);
			if (!messageIds.length) {
				showToast('所选消息尚未发送完成，无法转发');
				return;
			}
			const quotePayload = { kind: 'forward', messageIds };
			if (targetIsActive) {
				const optimisticQuote = {
					kind: 'forward',
					title: '聊天记录',
					items: picker.messages.map(buildForwardOptimisticItem)
				};
				success = await sendMessage({
					content: '',
					attachment: null,
					quote: quotePayload,
					optimisticQuote,
					keepDraft: true
				});
			} else {
				const payload = await api.sendMessage({
					kind: room.kind,
					channelId: Number(room.id),
					content: '',
					quote: quotePayload
				});
				success = Boolean(payload?.message);
				if (success) {
					applyOwnMessage(roomSnapshot, payload.message);
				}
			}
		} else {
			const source = picker.messages[0];
			const content = String(source?.content || '').trim();
			const attachment = source?.attachment || null;
			if (!content && !attachment) {
				showToast('该消息没有可转发的内容');
				return;
			}
			if (targetIsActive) {
				success = await sendMessage({
					content,
					attachment: attachment || null,
					quote: null,
					optimisticQuote: null,
					keepDraft: true
				});
			} else {
				const payload = await api.sendMessage({
					kind: room.kind,
					channelId: Number(room.id),
					content,
					attachment: attachment || undefined
				});
				success = Boolean(payload?.message);
				if (success) {
					applyOwnMessage(roomSnapshot, payload.message);
				}
			}
		}
		if (success) {
			showToast(`已转发到 ${targetName}`);
			forwardPicker.value = null;
			selectionResetKey.value += 1;
		} else if (error.value) {
			showToast(error.value);
		} else {
			showToast('转发失败，请稍后重试');
		}
	} catch (currentError) {
		showToast(currentError?.message || '转发失败，请稍后重试');
	} finally {
		forwardSending.value = false;
	}
}

/* ------------------------------------------------------------------
   Web notifications: permission prompt, in-page cards, title flashing
   ------------------------------------------------------------------ */
function handleEnableNotifications() {
	void notif.requestPermission().then((result) => {
		notif.markAutoPrompted();
		if (result === 'granted') {
			showToast('已开启桌面通知');
		} else if (result === 'denied') {
			showToast('通知权限已被拒绝，可在浏览器的网站设置中重新开启');
		} else {
			showToast('未获得通知权限，新消息将在页面内提醒');
		}
	});
}

function handleDismissNotifPrompt() {
	notif.dismissPermissionPrompt();
	notif.markAutoPrompted();
}

function removeGestureListeners() {
	window.removeEventListener('pointerdown', handleFirstUserGesture, true);
	window.removeEventListener('keydown', handleFirstUserGesture, true);
}

function handleFirstUserGesture(event) {
	if (!notif.shouldAutoRequestPermission()) {
		removeGestureListeners();
		return;
	}
	const target = event?.target;
	if (target instanceof Element && target.closest('.notif-prompt, .notif-card')) {
		return;
	}
	notif.markAutoPrompted();
	removeGestureListeners();
	void notif.requestPermission();
}

function applyDocumentTitle() {
	const base = store.site?.siteName || 'Edgechat';
	const total = Number(unreadTotal.value || 0);
	const hidden = typeof document !== 'undefined' && document.hidden;
	if (total > 0 && hidden) {
		document.title = titleFlashPhase ? `【新消息】${base}` : `(${total}) ${base}`;
		return;
	}
	document.title = total > 0 ? `(${total}) ${base}` : base;
}

function stopTitleFlash() {
	if (titleFlashTimer) {
		clearInterval(titleFlashTimer);
		titleFlashTimer = null;
	}
	titleFlashPhase = false;
	applyDocumentTitle();
}

function startTitleFlash() {
	if (titleFlashTimer || typeof document === 'undefined') {
		return;
	}
	titleFlashTimer = setInterval(() => {
		titleFlashPhase = !titleFlashPhase;
		applyDocumentTitle();
	}, 1000);
}

async function handleNotificationClick(roomKey) {
	if (!roomKey) {
		return;
	}
	try {
		window.focus();
	} catch {
		// ignore focus errors
	}
	notif.dismissRoomCards(roomKey);
	let item = conversationItems.value.find((entry) => entry.key === roomKey);
	if (!item) {
		await refreshSidebar({ silent: true, force: true }).catch(() => {});
		item = conversationItems.value.find((entry) => entry.key === roomKey);
	}
	if (item) {
		await handleOpenConversation(item);
	} else {
		showToast('该会话可能已被移除');
	}
}

function isViewingRoom(roomKey) {
	if (!roomKey || activeRoomKey.value !== roomKey) {
		return false;
	}
	if (isMobile.value && mobileView.value !== 'chat') {
		return false;
	}
	if (typeof document === 'undefined') {
		return false;
	}
	if (document.visibilityState !== 'visible' || document.hidden) {
		return false;
	}
	if (typeof document.hasFocus === 'function' && !document.hasFocus()) {
		return false;
	}
	return true;
}

function notificationTitle(room, message) {
	if (room.kind === 'dm') {
		return message?.sender?.displayName || room.name || '新私信';
	}
	return room.name || '新消息';
}

function notificationBody(message) {
	const content = String(message?.content || '').trim();
	if (content) {
		return content.length > 120 ? `${content.slice(0, 119)}…` : content;
	}
	if (message?.attachment) {
		return `[文件] ${message.attachment.name || ''}`.trim();
	}
	return '你有一条新消息';
}

function allowsDesktopNotification(roomKey, room, message) {
	if (notif.mutedRooms.value.includes(roomKey)) {
		return false;
	}
	const storedRoom =
		getRoom(room.kind, room.id) ||
		(activeRoomKey.value === roomKey ? activeRoom.value : null);
	const mode = storedRoom?.mySettings?.notifyMode || 'all';
	if (mode === 'mute') {
		return false;
	}
	if (mode === 'mention' && room.kind !== 'dm') {
		const ids = Array.isArray(message?.mentionedUserIds)
			? message.mentionedUserIds.map(Number)
			: [];
		const content = String(message?.content || '');
		const names = [session.value?.displayName, session.value?.username]
			.filter(Boolean)
			.map((name) => `@${name}`);
		const mentionedMe =
			Boolean(message?.mentionAll) ||
			ids.includes(ownUserId.value) ||
			names.some((tag) => content.includes(tag));
		if (!mentionedMe) {
			return false;
		}
	}
	return true;
}

function handleInboxMessageEvent(payload) {
	const room = payload?.room;
	const message = payload?.message;
	if (!room || !message) {
		return;
	}
	const roomKey = `${room.kind}:${room.id}`;
	const own = Boolean(payload.own);
	const isActive = roomKey === activeRoomKey.value;

	applyInboxMessage(payload);

	if (isActive && !contextMode.value && highlightMessageId.value <= 0) {
		receiveMessage(message);
	} else {
		void appendMessageToRoomCache(room, message, { replaceClientMsgId: payload?.clientMsgId });
	}

	if (
		!own &&
		isInboxLeader() &&
		!isViewingRoom(roomKey) &&
		allowsDesktopNotification(roomKey, room, message)
	) {
		const messageId = message.id ?? message.clientMsgId ?? message.createdAt ?? '';
		notif.notify({
			messageId: `msg:${messageId}`,
			roomKey,
			title: notificationTitle(room, message),
			body: notificationBody(message),
			tag: `room:${roomKey}`,
			onClick: () => {
				void handleNotificationClick(roomKey);
			}
		});
	}
}

const editingMessage = ref(null);
const editingText = ref('');
const editingSaving = ref(false);
const editTextareaEl = ref(null);

function handleEditMessage(message) {
	editingMessage.value = message;
	editingText.value = String(message?.content || '');
}

function isEditDirty() {
	const target = editingMessage.value;
	if (!target) {
		return false;
	}
	return editingText.value.trim() !== String(target.content || '').trim();
}

function requestCloseEditModal() {
	if (!editingMessage.value || editingSaving.value) {
		return;
	}
	if (isEditDirty() && !window.confirm('放弃对消息的修改吗？')) {
		return;
	}
	editingMessage.value = null;
}

watch(editingMessage, async (message) => {
	if (!message) {
		return;
	}
	await nextTick();
	const textarea = editTextareaEl.value;
	if (!textarea) {
		return;
	}
	textarea.focus();
	const end = editingText.value.length;
	try {
		textarea.setSelectionRange(end, end);
	} catch {
		// ignore selection failures
	}
});

async function saveEditedMessage() {
	const target = editingMessage.value;
	if (!target || editingSaving.value) return;
	const next = editingText.value.trim();
	if (!next) {
		showToast('消息内容不能为空');
		return;
	}
	if (next.length > maxMessageLength.value) {
		showToast(`消息过长，最多 ${maxMessageLength.value} 个字符。`);
		return;
	}
	editingSaving.value = true;
	try {
		const payload = await api.editMessage(target.id, next);
		const index = messages.value.findIndex((item) => item.id === target.id);
		if (index !== -1) {
			messages.value[index] = payload?.message || { ...target, content: next, editedAt: new Date().toISOString() };
			persistActiveRoomMessages();
		}
		editingMessage.value = null;
		showToast('消息已编辑');
	} catch (err) {
		showToast(err?.code === 'EDIT_EXPIRED' ? '发送超过 15 分钟的消息不能编辑' : err?.message || '编辑失败');
	} finally {
		editingSaving.value = false;
	}
}

function handleMessageEditedEvent(payload) {
	const msg = payload?.message;
	if (!msg?.id) return;
	const index = messages.value.findIndex((item) => item.id === Number(msg.id));
	if (index !== -1) {
		messages.value[index] = { ...messages.value[index], ...msg };
		persistActiveRoomMessages();
		return;
	}
	const room =
		payload?.room ||
		(activeRoom.value
			? { id: activeRoom.value.id, kind: activeRoom.value.kind }
			: null);
	if (room) {
		void updateMessageInRoomCache(room, msg);
	}
}

function handleMessageDeletedEvent(payload) {
	const room = payload?.room;
	const messageId = Number(payload?.messageId || 0);
	if (!room || !messageId) {
		return;
	}
	const known = messages.value.filter(
		(message) => typeof message.id === 'number' && message.id === messageId
	);
	if (activeRoom.value && Number(activeRoom.value.id) === Number(room.id) && activeRoom.value.kind === room.kind) {
		const before = messages.value.length;
		messages.value = messages.value.filter(
			(message) => !(typeof message.id === 'number' && message.id === messageId)
		);
		if (messages.value.length !== before) {
			showToast('消息已撤回');
		}
	}
	applyLocalQuoteRecall(messageId);
	void purgeDeletedMessages([messageId], known);
	persistActiveRoomMessages();
	scheduleSidebarRefresh();
}

function handlePreferencesChangedEvent(payload) {
	const channelId = Number(payload?.channelId || 0);
	const settings = payload?.settings;
	if (!channelId || !settings) {
		return;
	}
	applyPreferencesChanged(channelId, settings);
	if (activeRoom.value && Number(activeRoom.value.id) === channelId) {
		const previousWatermark = Number(activeRoom.value.mySettings?.clearedBeforeMessageId || 0);
		const nextWatermark = Number(settings.clearedBeforeMessageId || previousWatermark);
		activeRoom.value.mySettings = {
			...(activeRoom.value.mySettings || {}),
			...settings
		};
		if (nextWatermark > previousWatermark) {
			const removed = [];
			const kept = [];
			for (const message of messages.value) {
				if (typeof message.id === 'number' && message.id <= nextWatermark) {
					removed.push(message);
				} else {
					kept.push(message);
				}
			}
			messages.value = kept;
			void purgeMessagesUpToWatermark(activeRoom.value, nextWatermark, removed);
			contextMode.value = false;
			highlightMessageId.value = 0;
			persistActiveRoomMessages();
			void refreshSidebar({ silent: true, force: true });
		}
	}
}

function handleProfileChangedEvent(payload) {
	const userId = Number(payload?.userId || ownUserId.value);
	const user = users.value.find((entry) => Number(entry.id) === userId);
	if (user) {
		if (payload?.displayName) {
			user.displayName = payload.displayName;
		}
		if (payload?.avatarUrl !== undefined) {
			user.avatarUrl = payload.avatarUrl;
		}
	}
	if (userId === ownUserId.value && store.session) {
		store.setSession({
			...store.session,
			...(payload?.displayName ? { displayName: payload.displayName } : {}),
			...(payload?.avatarUrl !== undefined ? { avatarUrl: payload.avatarUrl } : {})
		});
	}
	if (activeRoom.value?.kind === 'dm' && Number(activeRoom.value.otherUser?.id) === userId) {
		activeRoom.value.otherUser = {
			...activeRoom.value.otherUser,
			displayName: payload?.displayName || activeRoom.value.otherUser.displayName,
			avatarUrl: payload?.avatarUrl !== undefined ? payload.avatarUrl : activeRoom.value.otherUser.avatarUrl
		};
	}
	for (const message of messages.value) {
		if (Number(message?.sender?.id) === userId) {
			if (payload?.avatarUrl !== undefined) {
				message.sender.avatarUrl = payload.avatarUrl;
			}
		}
	}
	persistActiveRoomMessages();
	scheduleSidebarRefresh();
}

function handleInboxEvent(payload) {
	if (!payload || typeof payload !== 'object') {
		return;
	}
	switch (payload.event || payload.type) {
		case 'message_edited':
			handleMessageEditedEvent(payload);
			break;
		case 'message':
			handleInboxMessageEvent(payload);
			break;
		case 'rooms_changed':
			void handleRoomsChanged();
			break;
		case 'room_removed':
			handleRoomRemoved(payload.room);
			break;
		case 'message_deleted':
			handleMessageDeletedEvent(payload);
			break;
		case 'preferences_changed':
			handlePreferencesChangedEvent(payload);
			break;
		case 'reads_updated':
			applySyncedReads(payload.reads);
			break;
		case 'profile_changed':
			handleProfileChangedEvent(payload);
			break;
		case 'call_state':
		case 'call_ended':
		case 'call_invited':
			calls.handleCallEvent(payload);
			break;
		default:
			break;
	}
}

function dropActiveRoom(message) {
	activeRoom.value = null;
	showGroupEditor.value = false;
	contextMode.value = false;
	highlightMessageId.value = 0;
	closeMemberPanel();
	returnToConversationList();
	if (message) {
		showToast(message);
	}
}

function reconcileActiveRoom() {
	const room = activeRoom.value;
	if (!room) {
		return;
	}
	const current = getRoom(room.kind, room.id);
	if (!current) {
		return;
	}

	if (room.kind === 'dm') {
		if (current.otherUser) {
			room.otherUser = { ...(room.otherUser || {}), ...current.otherUser };
			room.avatarUrl = current.otherUser.avatarUrl || '';
			room.name = current.otherUser.displayName || room.name;
		}
		if (current.mySettings) {
			room.mySettings = { ...(room.mySettings || {}), ...current.mySettings };
		}
		return;
	}

	if (current.isMember === false) {
		dropActiveRoom('你已被移出该会话。');
		return;
	}

	room.name = current.name || room.name;
	room.description = current.description ?? room.description;
	room.announcement = current.announcement ?? room.announcement;
	room.announcementUpdatedAt = current.announcementUpdatedAt || room.announcementUpdatedAt || null;
	room.avatarUrl = current.avatarUrl || '';
	room.avatarKey = current.avatarKey || '';
	room.ownerDisplayName = current.ownerDisplayName || room.ownerDisplayName || '';
	room.canManage = Boolean(current.canManage);
	room.myRole = current.myRole || room.myRole || '';
	room.memberCount = Number(current.memberCount || 0);
	if (current.mySettings) {
		room.mySettings = { ...(room.mySettings || {}), ...current.mySettings };
	}
}

async function handleRoomsChanged() {
	try {
		await refreshSidebar({ silent: true, force: true });
	} catch {
		return;
	}
	reconcileActiveRoom();
	if (activeRoom.value && activeRoom.value.kind !== 'dm') {
		await loadMembers();
	}
}

function handleRoomRemoved(room) {
	if (!room) {
		return;
	}
	const key = `${room.kind}:${room.id}`;
	const wasActive = activeRoomKey.value === key;
	removeRoom(room.kind, room.id);
	if (wasActive) {
		dropActiveRoom('该会话已被移除。');
	}
}

function handleSyncedMessages(syncedMessages, page) {
	const roomKey = activeRoomKey.value;
	if (Array.isArray(syncedMessages)) {
		const serverReads = new Map();
		if (Array.isArray(page?.reads)) {
			for (const r of page.reads) {
				serverReads.set(Number(r?.channelId || 0), Number(r?.lastReadMessageId || 0));
			}
		}
		let notifiedCount = 0;
		for (const message of syncedMessages) {
			const room = message?.room;
			if (!room) {
				continue;
			}
			const messageRoomKey = `${room.kind}:${room.id}`;
			if (roomKey && messageRoomKey === roomKey && contextMode.value === false) {
				receiveMessage(message);
			} else {
				void appendMessageToRoomCache(room, message, {
					replaceClientMsgId: message?.clientMsgId
				});
			}
			// Messages missed while disconnected should still notify once they arrive
			// via catch-up, but never ones already read (including read on this device,
			// where getReadCursor includes local mark-as-read state) or stale backlog.
			const myRead = Math.max(
				getReadCursor(room.id),
				serverReads.get(Number(room.id)) || 0
			);
			const createdMs = Date.parse(message.createdAt || '') || 0;
			const isRecent = !createdMs || Date.now() - createdMs < 24 * 3600 * 1000;
			const isOwn = Boolean(message.own) || Number(message.sender?.id || 0) === ownUserId.value;
			if (
				notifiedCount < 10 &&
				isInboxLeader() &&
				!isOwn &&
				!isViewingRoom(messageRoomKey) &&
				isRecent &&
				Number(message.id || 0) > myRead &&
				allowsDesktopNotification(messageRoomKey, room, message)
			) {
				notifiedCount++;
				const messageId = message.id ?? message.clientMsgId ?? message.createdAt ?? '';
				notif.notify({
					messageId: `msg:${messageId}`,
					roomKey: messageRoomKey,
					title: notificationTitle(room, message),
					body: notificationBody(message),
					tag: `room:${messageRoomKey}`,
					onClick: () => {
						void handleNotificationClick(messageRoomKey);
					}
				});
			}
		}
		persistActiveRoomMessages();
	}
}

async function handleDeletedMessages(deletedIds) {
	if (!Array.isArray(deletedIds) || !deletedIds.length) {
		return;
	}
	const deleted = new Set(
		deletedIds.map((id) => Number(id)).filter((id) => Number.isFinite(id) && id > 0)
	);
	if (!deleted.size) {
		return;
	}
	const known = messages.value.filter(
		(message) => typeof message.id === 'number' && deleted.has(message.id)
	);
	messages.value = messages.value.filter(
		(message) => !(typeof message.id === 'number' && deleted.has(message.id))
	);
	for (const id of deleted) {
		applyLocalQuoteRecall(id);
	}
	await purgeDeletedMessages([...deleted], known);
	persistActiveRoomMessages();
}

async function runCatchUp(options = {}) {
	if (!sidebarInitialized.value) {
		return false;
	}
	const result = await catchUp({
		since: Number(options?.since || 0) || undefined,
		onMessages: async (syncedMessages, page) => {
			await applyRetentionCutoff(ownUserId.value, page?.retentionCutoff);
			handleSyncedMessages(syncedMessages, page);
			persistActiveRoomMessages();
		},
		onDeleted: handleDeletedMessages
	});
	reconcileActiveRoom();
	return result;
}

function handleOnline() {
	reconnectInboxNow();
	void calls.refreshActiveCalls();
	void runCatchUp();
}

function handleVisibilityChange() {
	if (document.visibilityState === 'visible') {
		stopTitleFlash();
		reconnectInboxIfUnhealthy();
		void calls.refreshActiveCalls();
		void runCatchUp();
	} else if (Number(unreadTotal.value || 0) > 0) {
		startTitleFlash();
	}
}

function handleWindowFocus() {
	stopTitleFlash();
	reconnectInboxIfUnhealthy();
	void calls.refreshActiveCalls();
	void runCatchUp();
}

function handleInboxSyncNeeded() {
	// Inbox socket ready/reconnected: resync call state missed while offline.
	void calls.refreshActiveCalls();
	void runCatchUp();
}

async function handleOpenConversation(item) {
	error.value = '';
	try {
		await openConversationInternal(item);
		openConversationView();
	} catch (currentError) {
		error.value = currentError.message || '打开会话失败';
		showToast(currentError.message || '打开会话失败');
	}
}

async function handleOpenDmWithUser(user) {
	error.value = '';
	try {
		await openDmWithUserInternal(user);
		openConversationView();
	} catch (currentError) {
		error.value = currentError.message || '发起私信失败';
		showToast(currentError.message || '发起私信失败');
	}
}

async function handleCreateGroup() {
	const created = await createGroup();
	if (created) {
		openConversationView();
	} else if (error.value) {
		showToast(error.value);
	}
	return created;
}

async function openRoomDescriptorByKey(key) {
	if (!key || typeof key !== 'string') {
		return false;
	}
	const separator = key.indexOf(':');
	if (separator <= 0) {
		return false;
	}
	const kind = key.slice(0, separator);
	const id = Number(key.slice(separator + 1));
	if (!['public', 'private', 'dm'].includes(kind) || !Number.isInteger(id) || id <= 0) {
		return false;
	}
	await refreshSidebar({ silent: true, force: true }).catch(() => {});
	const item = conversationItems.value.find((entry) => entry.key === `${kind}:${id}`);
	if (!item) {
		return false;
	}
	await handleOpenConversation(item);
	return activeRoomKey.value === `${kind}:${id}`;
}

function parseRouteRoomKey(value) {
	const raw = Array.isArray(value) ? value[0] : value;
	return typeof raw === 'string' ? raw.trim() : '';
}

async function handleJumpSearchResult(payload) {
	const targetRoom = payload?.room;
	const messageId = Number(payload?.messageId || 0);
	if (!targetRoom || !messageId) {
		return;
	}
	const key = `${targetRoom.kind}:${targetRoom.id}`;
	try {
		const opened = activeRoomKey.value === key || (await openRoomDescriptorByKey(key));
		if (!opened) {
			showToast('无法打开该消息所在会话，可能已被移除。');
			return;
		}
		const ok = await jumpToMessage(messageId);
		if (ok) {
			contextMode.value = true;
		} else {
			showToast('该消息不存在或已被清理。');
		}
	} catch (currentError) {
		showToast(currentError.message || '定位消息失败');
	}
}

async function returnToLatestMessages() {
	highlightMessageId.value = 0;
	contextMode.value = false;
	atBottom.value = true;
	await loadMessages();
}

function handleRead(latestMessageId) {
	const room = activeRoom.value;
	if (!room || !isViewingRoom(activeRoomKey.value)) {
		return;
	}
	queueRead(room.id, latestMessageId);
}

function handleAtBottom(value) {
	atBottom.value = Boolean(value);
}

function openSidePanelView(view) {
	if (!activeRoom.value) {
		return;
	}
	const resolvedView =
		activeRoom.value.kind === 'dm' &&
		['overview', 'home', 'members', 'invite', 'transfer', 'essences', 'announcement'].includes(view)
			? 'settings'
			: view;
	sidePanelView.value = resolvedView || 'overview';
	if (!showMemberPanel.value) {
		showMemberPanel.value = true;
	}
}

function handleHeaderOpenView(view) {
	openSidePanelView(view);
}

function handleHeaderOpenInvite() {
	openSidePanelView('invite');
}

function applyPreferencesUpdated(settings) {
	const room = activeRoom.value;
	if (!room || !settings) {
		return;
	}
	room.mySettings = { ...(room.mySettings || {}), ...settings };
	applyPreferencesChanged(room.id, settings);
}

async function handleHistoryCleared(payload) {
	if (payload?.settings && activeRoom.value) {
		applyPreferencesUpdated(payload.settings);
	}
	contextMode.value = false;
	highlightMessageId.value = 0;
	const roomKey = activeRoomKey.value;
	const userId = ownUserId.value;
	const removed = messages.value.slice();
	if (roomKey && userId) {
		try {
			await deleteRoomMessages(userId, roomKey);
			const urls = collectAttachmentUrls(removed);
			if (urls.length) {
				await deleteCachedMediaUrls(urls);
			}
		} catch {
			// ignore local cache failures
		}
	}
	await loadMessages({ forceNetwork: true });
	await refreshSidebar({ silent: true, force: true }).catch(() => {});
}

async function handleAddEssence(message) {
	if (!activeRoom.value || !message?.id || typeof message.id !== 'number') {
		return;
	}
	try {
		await api.addRoomEssence(activeRoom.value.id, message.id);
		message.isEssence = true;
		showToast('已设为群精华');
	} catch (currentError) {
		showToast(currentError.message || '设置群精华失败');
	}
}

function handleAnnouncementUpdated(channel) {
	if (!activeRoom.value || !channel) {
		return;
	}
	activeRoom.value.name = channel.name || activeRoom.value.name;
	activeRoom.value.description = channel.description ?? activeRoom.value.description;
	activeRoom.value.announcement = channel.announcement || '';
	activeRoom.value.announcementUpdatedAt = channel.announcementUpdatedAt || null;
	activeRoom.value.avatarUrl = channel.avatarUrl || activeRoom.value.avatarUrl || '';
	activeRoom.value.avatarKey = channel.avatarKey || '';
	syncGroupSettingsForm();
	void refreshSidebar({ silent: true, force: true }).catch(() => {});
}

async function handleDeleteGroup() {
	await deleteGroup();
	if (!activeRoom.value) {
		showToast(error.value || '群组已解散');
		error.value = '';
	} else if (error.value) {
		showToast(error.value);
	}
}

async function handleLeaveGroup() {
	const ok = await leaveGroup();
	if (ok) {
		showToast('已退出群聊');
	} else if (error.value) {
		showToast(error.value);
	}
}

async function handleTransferOwner(userId) {
	try {
		const ok = await transferGroupOwner(userId);
		if (ok) {
			showToast('群主已转让');
		}
	} catch (currentError) {
		showToast(currentError.message || '转让群主失败');
	}
}

function handlePanelJumpMessage(messageId) {
	if (!messageId) {
		return;
	}
	void jumpToMessage(Number(messageId)).then((ok) => {
		if (ok) {
			contextMode.value = true;
			if (isMobile.value) {
				closeMemberPanel();
			}
		} else {
			showToast('该消息不存在或已被清理');
		}
	});
}

function handleBackToList() {
	returnToConversationList();
}

function openSettings() {
	void router.push('/settings');
}

function openAdmin() {
	void router.push('/admin');
}

async function handleLogout() {
	try {
		await calls.dispose();
	} catch {
		// best-effort call cleanup before logout
	}
	try {
		await flushCacheTasks();
	} catch {
		// best-effort cache flush before logout
	}
	try {
		await store.logout();
	} finally {
		stopTitleFlash();
		notif.dismissAllInPageCards?.();
		stopInbox();
		void router.push('/login');
	}
}

async function bootstrap() {
	error.value = '';
	try {
		await hydrateSyncMeta();
		await refreshSidebar({ force: true });
		syncViewportState();
		const deepLinkKey = parseRouteRoomKey(route.query.room);
		let opened = false;
		if (deepLinkKey) {
			opened = await openRoomDescriptorByKey(deepLinkKey);
		}
		if (!opened && !isMobile.value) {
			let savedKey = '';
			try {
				savedKey = localStorage.getItem(lastRoomStorageKey.value) || '';
			} catch {
				savedKey = '';
			}
			if (savedKey) {
				opened = await openRoomDescriptorByKey(savedKey);
			}
		}
		// Catch up anything that arrived between the bootstrap snapshot and the
		// inbox socket coming online.
		void runCatchUp();
	} catch (currentError) {
		error.value = currentError.message || '加载会话失败';
		showToast(currentError.message || '加载会话失败');
	}
}

watch(unreadTotal, (total) => {
	if (Number(total || 0) > 0 && typeof document !== 'undefined' && document.hidden) {
		startTitleFlash();
	} else {
		stopTitleFlash();
	}
});

watch(
	() => store.site?.siteName,
	() => {
		applyDocumentTitle();
	},
	{ immediate: true }
);

watch(activeRoomKey, async (roomKey) => {
	contextMode.value = false;
	highlightMessageId.value = 0;
	editingMessage.value = null;
	forwardPicker.value = null;
	imageViewerOpen.value = false;
	selectionResetKey.value += 1;
	if (roomKey) {
		notif.dismissRoomCards(roomKey);
	}

	if (!roomKey) {
		// Keep the composer draft for this room (restored on reopen) while
		// clearing the live composer and reply bar.
		leaveActiveRoomDraft();
		showGroupEditor.value = false;
		closeMemberPanel();
		if (parseRouteRoomKey(route.query.room)) {
			const nextQuery = { ...route.query };
			delete nextQuery.room;
			void router.replace({ query: nextQuery });
		}
		return;
	}

	try {
		localStorage.setItem(lastRoomStorageKey.value, roomKey);
	} catch {
		// ignore storage failure
	}
	if (parseRouteRoomKey(route.query.room) !== roomKey) {
		void router.replace({ query: { ...route.query, room: roomKey } });
	}

	error.value = '';
	atBottom.value = true;
	sidePanelView.value = roomKey.startsWith('dm:') ? 'settings' : 'overview';
	// Keep the desktop right sidebar state persistent across room switches.
	if (!isDesktop.value) {
		closeMemberPanel();
	}

	await loadMessages();
	if (activeRoomKey.value !== roomKey) {
		return;
	}
	await loadMembers();
});

watch(
	() => route.query.room,
	(value) => {
		const key = parseRouteRoomKey(value);
		if (!key || key === activeRoomKey.value || !sidebarInitialized.value) {
			return;
		}
		void openRoomDescriptorByKey(key);
	}
);

onMounted(() => {
	notif.refreshPermission();
	syncViewportState();
	window.addEventListener('resize', syncViewportState);
	window.addEventListener('online', handleOnline);
	window.addEventListener('focus', handleWindowFocus);
	document.addEventListener('visibilitychange', handleVisibilityChange);
	// Ask for notification permission on the first real user gesture once per session.
	window.addEventListener('pointerdown', handleFirstUserGesture, true);
	window.addEventListener('keydown', handleFirstUserGesture, true);
	unsubscribeInbox = subscribeInbox(handleInboxEvent);
	unsubscribeSync = onInboxSyncNeeded(handleInboxSyncNeeded);
	void bootstrap();
	void calls.refreshActiveCalls();
});

onBeforeUnmount(() => {
	window.removeEventListener('resize', syncViewportState);
	window.removeEventListener('online', handleOnline);
	window.removeEventListener('focus', handleWindowFocus);
	document.removeEventListener('visibilitychange', handleVisibilityChange);
	removeGestureListeners();
	if (titleFlashTimer) {
		clearInterval(titleFlashTimer);
		titleFlashTimer = null;
	}
	if (unsubscribeInbox) {
		unsubscribeInbox();
		unsubscribeInbox = null;
	}
	if (unsubscribeSync) {
		unsubscribeSync();
		unsubscribeSync = null;
	}
	if (toastTimer) {
		clearTimeout(toastTimer);
		toastTimer = null;
	}
	// Do not end calls on unmount: navigating to /settings or /admin keeps
	// managed calls alive; logout calls calls.dispose() explicitly.
	editingMessage.value = null;
	persistActiveRoomMessages();
	disposeSidebar();
});
</script>

<template>
  <div class="chat-app" :class="chatAppClasses">
    <AppRail
      v-if="showRail"
      :site-name="siteName"
      :site-icon-url="siteIconUrl"
      :is-admin="showAdminEntry"
      :unread-total="unreadTotal"
      :theme-resolved="themeResolved"
      :session="session"
      @admin="openAdmin"
      @settings="openSettings"
      @logout="handleLogout"
      @toggle-theme="toggleTheme"
    />

    <ConversationSidebar
      v-if="showSidebarPane"
      :session="session"
      :conversation-items="conversationItems"
      :active-room-key="activeRoomKey"
      :sidebar-loading="sidebarLoading"
      :users="users"
      :users-without-dm="usersWithoutDm"
      :show-quick-actions="showQuickActions"
      :quick-action-mode="quickActionMode"
      :group-submitting="groupSubmitting"
      :create-group-form="createGroupForm"
      :group-visibility-options="groupVisibilityOptions"
      :show-footer="showSidebarFooter"
      :format-list-time="formatListTime"
      :is-room-muted="(key) => notif.mutedRooms.value.includes(key)"
      :is-admin="showAdminEntry"
      :create-group-action="handleCreateGroup"
      @toggle-quick-actions="toggleQuickActions"
      @set-quick-mode="setQuickActionMode"
      @create-group="handleCreateGroup"
      @open-conversation="handleOpenConversation"
      @open-dm="handleOpenDmWithUser"
      @jump-to-message="handleJumpSearchResult"
      @open-settings="openSettings"
      @open-admin="openAdmin"
      @logout="handleLogout"
    />

    <main v-if="showChatPane" class="chat-main">
      <template v-if="activeRoom">
        <ChatHeader
          :room="activeRoom"
          :subtitle="activeRoomSubtitle"
          :is-mobile="isMobile"
          :member-count="memberCount"
          :inbox-status="inboxStatus"
          :is-group-member="activeRoom.isMember !== false"
          :active-call="calls.activeRoomCall.value"
          :call-busy="calls.callBusy.value"
          @back="handleBackToList"
          @open-view="handleHeaderOpenView"
          @open-invite="handleHeaderOpenInvite"
          @start-call="calls.requestStartCall"
        />

        <div v-if="calls.activeRoomCall.value && !calls.overlay.open" class="active-call-bar">
          <span class="active-call-bar__dot"></span>
          <span class="active-call-bar__text">
            正在通话中 · {{ calls.callLabel(calls.activeRoomCall.value.kind) }}
          </span>
          <button
            v-if="calls.canEndCall(calls.activeRoomCall.value)"
            type="button"
            class="active-call-bar__end"
            :disabled="calls.endingCallId.value === Number(calls.activeRoomCall.value.id)"
            @click="calls.endCall(calls.activeRoomCall.value)"
          >
            <template v-if="calls.endingCallId.value === Number(calls.activeRoomCall.value.id)">结束中…</template>
            <template v-else>结束通话</template>
          </button>
          <button
            type="button"
            class="active-call-bar__join"
            :disabled="calls.callBusy.value || calls.endingCallId.value === Number(calls.activeRoomCall.value.id)"
            @click="calls.joinCall(calls.activeRoomCall.value)"
          >
            <template v-if="calls.joiningCallId.value === Number(calls.activeRoomCall.value.id)">加入中…</template>
            <template v-else>{{ calls.activeRoomCall.value.kind === 'screen' ? '加入共享' : '加入通话' }}</template>
          </button>
        </div>

        <div v-if="contextMode || highlightMessageId > 0" class="context-return-bar">
          <span>正在定位历史消息</span>
          <button type="button" @click="returnToLatestMessages">回到最新消息</button>
        </div>

        <div class="chat-body">
          <div class="chat-pane">
            <MessageList
              :room-key="activeRoomKey"
              :room-kind="activeRoom.kind"
              :messages="messages"
              :members="groupMembers"
              :own-user-id="ownUserId"
              :can-moderate="canModerateRoom"
              :highlight-message-id="highlightMessageId"
              :loading="loading"
              :loading-older="loadingOlder"
              :load-older-error="loadOlderError"
              :has-more-older="hasMoreOlder"
              :selection-reset-key="selectionResetKey"
              @load-older="loadOlder"
              @retry="retryMessage"
              @discard="discardFailed"
              @read="handleRead"
              @at-bottom="handleAtBottom"
              @add-essence="handleAddEssence"
              @toast="showToast"
              @open-image="handleOpenImage"
              @reply="handleReply"
              @forward="handleMessageForward"
              @recall="handleRecallMessage"
              @edit="handleEditMessage"
              @jump-message="handlePanelJumpMessage"
            />

            <MessageComposer
              v-model="composerText"
              :attachments="pendingAttachments"
              :uploading="uploadingAttachment"
              :uploading-name="uploadingAttachmentName"
              :disabled="!activeRoom"
              :error="error"
              :max-length="maxMessageLength"
              :can-attach="uploadsEnabled"
              :room-kind="activeRoom.kind"
              :members="groupMembers"
              :own-user-id="ownUserId"
              :can-mention-all="canMentionAll"
              :reply-target="replyTarget"
              :sending="composerSending"
              @send="handleComposerSend"
              @attach="stageFiles"
              @remove-attachment="removePendingAttachment"
              @retry-attachment="retryPendingAttachment"
              @clear-error="error = ''"
              @clear-reply="handleClearReply"
            />
          </div>

          <Transition name="member-panel">
            <RoomSidePanel
              v-if="memberPanelOpen"
              :room="activeRoom"
              :active-view="sidePanelView"
              :members="groupMembers"
              :member-loading="memberLoading"
              :users="users"
              :own-user-id="ownUserId"
              :can-manage="canManageActiveRoom"
              :can-moderate="canModerateRoom"
              @close="closeMemberPanel"
              @update:activeView="sidePanelView = $event"
              @preferences-updated="applyPreferencesUpdated"
              @history-cleared="handleHistoryCleared"
              @refresh-members="loadMembers"
              @members-changed="groupMembers = $event"
              @remove-member="removeMember"
              @announcement-updated="handleAnnouncementUpdated"
              @jump-to-message="handlePanelJumpMessage"
              @open-editor="openGroupEditor"
              @delete-group="handleDeleteGroup"
              @leave-group="handleLeaveGroup"
              @transfer-owner="handleTransferOwner"
              @toast="showToast"
            />
          </Transition>
        </div>
      </template>

      <EmptyChatState v-else :site-icon-url="siteIconUrl" :site-name="siteName" />
    </main>

    <GroupEditorModal
      :open="showGroupEditor && canManageActiveRoom"
      :form="groupSettingsForm"
      :saving="groupSettingsSaving"
      :uploading="groupAvatarUploading"
      :uploads-enabled="uploadsEnabled"
      @close="closeGroupEditor"
      @save="saveGroupSettings"
      @pick-avatar="uploadGroupAvatarFile"
    />

    <ImageViewer
      :open="imageViewerOpen"
      :images="imageMessages"
      :initial-index="imageViewerIndex"
      @close="closeImageViewer"
      @forward="handleForwardFromViewer"
      @toast="showToast"
    />

    <ForwardPickerModal
      :open="Boolean(forwardPicker)"
      :rooms="conversationItems"
      :active-room-key="activeRoomKey"
      :mode="forwardPicker?.mode || 'single'"
      :count="forwardPicker?.messages?.length || 0"
      :sending="forwardSending"
      @close="handleCloseForwardPicker"
      @select="handleForwardSelect"
    />

    <CallInviteModal
      :open="calls.inviteState.open"
      :kind="calls.inviteState.kind"
      :room="activeRoom"
      :members="activeRoom?.kind === 'dm' && activeRoom?.otherUser ? [activeRoom.otherUser] : groupMembers"
      :own-user-id="ownUserId"
      :is-group="activeRoom?.kind !== 'dm'"
      :loading="memberLoading"
      :load-error="memberError"
      @close="calls.inviteState.open = false"
      @retry="loadMembers"
      @confirm="calls.confirmStartCall"
    />

    <Teleport to="body">
      <Transition name="chat-fade">
        <div
          v-if="editingMessage"
          class="modal-backdrop"
          role="presentation"
          @mousedown.self="requestCloseEditModal"
          @keydown.esc.stop.prevent="requestCloseEditModal"
        >
          <section class="modal-panel" style="width: min(460px, 94vw)" role="dialog" aria-modal="true" aria-label="编辑消息">
            <header class="modal-panel__header">
              <strong>编辑消息</strong>
              <button
                type="button"
                class="invite-picker__close"
                aria-label="关闭"
                :disabled="editingSaving"
                @click="requestCloseEditModal"
              >×</button>
            </header>
            <div class="modal-panel__body">
              <textarea
                ref="editTextareaEl"
                v-model="editingText"
                rows="4"
                aria-label="编辑消息内容"
                :maxlength="maxMessageLength"
                :disabled="editingSaving"
                @keydown.esc.stop.prevent="requestCloseEditModal"
                style="width: 100%; box-sizing: border-box; padding: 10px; border-radius: 10px; border: 1px solid var(--border-subtle); background: var(--bg-input, transparent); color: var(--text-primary); resize: vertical"
              ></textarea>
            </div>
            <footer class="modal-panel__footer" style="display: flex; justify-content: flex-end; gap: 8px">
              <button
                type="button"
                class="ui-btn ui-btn--ghost"
                :disabled="editingSaving"
                @click="requestCloseEditModal"
              >取消</button>
              <button type="button" class="ui-btn ui-btn--primary" :disabled="editingSaving" @click="saveEditedMessage">保存</button>
            </footer>
          </section>
        </div>
      </Transition>
    </Teleport>

    <CallOverlay
      :open="calls.overlay.open"
      :minimized="calls.overlay.minimized"
      :call="calls.overlay.call"
      :auth-token="calls.overlay.authToken"
      :synthetic="calls.overlay.synthetic"
      :ending="calls.overlay.ending"
      :end-error="calls.overlay.endError"
      :room="activeRoom"
      :own-name="session?.displayName || session?.username || '我'"
      :own-avatar="session?.avatarUrl || ''"
      @hangup="calls.hangupOverlay"
      @minimize="calls.overlay.minimized = !calls.overlay.minimized"
    />

    <Transition name="notif-prompt">
      <div v-if="showNotifPrompt" class="notif-prompt" role="status">
        <span class="notif-prompt__icon" aria-hidden="true">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              d="M6.5 9.5a5.5 5.5 0 0 1 11 0c0 4 1.5 5.5 2.2 6.3H4.3c.7-.8 2.2-2.3 2.2-6.3Z"
              fill="none"
              stroke="currentColor"
              stroke-linejoin="round"
              stroke-width="1.8"
            />
            <path
              d="M10 18.6a2.2 2.2 0 0 0 4 0"
              fill="none"
              stroke="currentColor"
              stroke-linecap="round"
              stroke-width="1.8"
            />
          </svg>
        </span>
        <span class="notif-prompt__text">开启桌面通知，及时收到新消息</span>
        <span class="notif-prompt__actions">
          <button
            type="button"
            class="notif-prompt__btn notif-prompt__btn--primary"
            @click="handleEnableNotifications"
          >
            开启
          </button>
          <button
            type="button"
            class="notif-prompt__btn"
            @click="handleDismissNotifPrompt"
          >
            暂不
          </button>
        </span>
      </div>
    </Transition>

    <Teleport to="body">
      <div v-if="notifCards.length" class="notif-cards" aria-live="polite" aria-label="新消息提醒">
        <TransitionGroup name="notif-card">
          <div v-for="card in notifCards" :key="card.id" class="notif-card" role="group">
            <button
              type="button"
              class="notif-card__main"
              :title="`打开 ${card.title || '会话'}`"
              @click="notif.openInPageCard(card.id)"
            >
              <img
                class="notif-card__icon"
                :src="siteIconUrl || '/icon.png'"
                alt=""
                aria-hidden="true"
              />
              <span class="notif-card__content">
                <strong class="notif-card__title">{{ card.title }}</strong>
                <span class="notif-card__body">{{ card.body }}</span>
              </span>
            </button>
            <button
              type="button"
              class="notif-card__close"
              aria-label="关闭通知"
              title="关闭"
              @click="notif.dismissInPageCard(card.id)"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path
                  d="m6 6 12 12M18 6 6 18"
                  fill="none"
                  stroke="currentColor"
                  stroke-linecap="round"
                  stroke-width="1.9"
                />
              </svg>
            </button>
          </div>
        </TransitionGroup>
      </div>
    </Teleport>

    <Transition name="chat-fade">
      <div v-if="toast" class="chat-toast" role="status">{{ toast }}</div>
    </Transition>
  </div>
</template>
