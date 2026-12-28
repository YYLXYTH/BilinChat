<script setup>
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import api from '../../api.js';
import MemberBadges from './MemberBadges.vue';
import UiAvatar from '../ui/Avatar.vue';
import UiButton from '../ui/Button.vue';
import UiSelect from '../ui/Select.vue';

const props = defineProps({
	room: {
		type: Object,
		required: true
	},
	activeView: {
		type: String,
		default: ''
	},
	members: {
		type: Array,
		default: () => []
	},
	memberLoading: {
		type: Boolean,
		default: false
	},
	users: {
		type: Array,
		default: () => []
	},
	ownUserId: {
		type: Number,
		default: 0
	},
	canManage: {
		type: Boolean,
		default: false
	},
	canModerate: {
		type: Boolean,
		default: false
	}
});

const emit = defineEmits([
	'close',
	'update:activeView',
	'preferences-updated',
	'history-cleared',
	'refresh-members',
	'members-changed',
	'remove-member',
	'announcement-updated',
	'jump-to-message',
	'open-editor',
	'delete-group',
	'leave-group',
	'transfer-owner',
	'toast'
]);

const currentView = ref('overview');
const viewRootEl = ref(null);

const remarkDraft = ref('');
const nicknameDraft = ref('');
const myTitleDraft = ref('');
const prefSaving = ref(false);
const profileSaving = ref(false);

const memberQuery = ref('');
const editingTitleUserId = ref(0);
const titleDraft = ref('');
const titleSaving = ref(false);
const transferTargetId = ref('');

const inviteQuery = ref('');
const selectedInviteIds = ref([]);
const localInviteSubmitting = ref(false);

const announcements = ref([]);
const announcementsLoading = ref(false);
const announcementsError = ref('');
const announcementDraft = ref('');
const announcementSaving = ref(false);
const deletingAnnouncementId = ref(0);
let announcementsRequestSeq = 0;
let panelMounted = false;

const files = ref([]);
const filesLoading = ref(false);
const filesHasMore = ref(false);
const fileKind = ref('all');
const fileKeyword = ref('');

const essences = ref([]);
const essencesLoading = ref(false);
const essencesHasMore = ref(false);

let filesTimer = null;
let filesRequestSeq = 0;
let essencesRequestSeq = 0;

const isDm = computed(() => props.room?.kind === 'dm');
const isOwner = computed(
	() => props.room?.myRole === 'owner' || (props.room?.canManage && !props.room?.myRole)
);
const notifyMode = computed(() => props.room?.mySettings?.notifyMode || 'all');
const notifyOptions = [
	{ value: 'all', label: '全部消息提醒', description: '接收所有新消息的桌面通知' },
	{ value: 'mention', label: '仅@我时提醒', description: '只在被@或@全体成员时弹出通知' },
	{ value: 'mute', label: '消息免打扰', description: '不弹出通知，未读数显示为灰色' }
];

const effectiveView = computed(() => {
	const view = currentView.value || 'overview';
	if (isDm.value && ['overview', 'home', 'members', 'invite', 'transfer', 'essences', 'announcement'].includes(view)) {
		return 'settings';
	}
	return view;
});

const viewTitle = computed(() => {
	switch (effectiveView.value) {
		case 'overview':
			return '会话详情';
		case 'home':
			return '群主页';
		case 'members':
			return `群聊成员 ${props.members.length || props.room?.memberCount || 0}`;
		case 'invite':
			return '邀请成员';
		case 'transfer':
			return '转让群主';
		case 'settings':
			return isDm.value ? '私信设置' : '群聊设置';
		case 'files':
			return isDm.value ? '聊天文件' : '群文件';
		case 'album':
			return isDm.value ? '聊天图片' : '群相册';
		case 'essences':
			return '群精华';
		case 'announcement':
			return '群公告';
		default:
			return '会话详情';
	}
});

const showBack = computed(() => {
	if (effectiveView.value === 'settings') {
		return !isDm.value;
	}
	return effectiveView.value !== 'overview';
});

const selfMember = computed(
	() => props.members.find((member) => Number(member.id) === Number(props.ownUserId)) || null
);
const ownerMember = computed(() => props.members.find((member) => member.role === 'owner') || null);

const filteredMembers = computed(() => {
	const keyword = memberQuery.value.trim().toLowerCase();
	if (!keyword) {
		return props.members;
	}
	return props.members.filter((member) =>
		`${member.displayName || ''} ${member.username || ''} ${member.nickname || ''} ${member.title || ''}`.toLowerCase().includes(keyword)
	);
});

const previewMembers = computed(() => props.members.slice(0, 9));

const inviteCandidates = computed(() => {
	const memberIds = new Set(props.members.map((member) => Number(member.id)));
	const keyword = inviteQuery.value.trim().toLowerCase();
	return props.users.filter((user) => {
		if (memberIds.has(Number(user.id)) || Number(user.id) === Number(props.ownUserId)) {
			return false;
		}
		if (!keyword) {
			return true;
		}
		return `${user.displayName || ''} ${user.username || ''}`.toLowerCase().includes(keyword);
	});
});

const transferCandidates = computed(() =>
	props.members.filter((member) => member.role !== 'owner' && Number(member.id) !== Number(props.ownUserId))
);

const transferOptions = computed(() =>
	transferCandidates.value.map((member) => ({
		value: String(member.id),
		label: member.displayName || member.username,
		description: `@${member.username}`
	}))
);

const latestAnnouncement = computed(() => announcements.value[0] || null);
const latestAnnouncementContent = computed(
	() => latestAnnouncement.value?.content || props.room?.announcement || ''
);
const announcementCount = computed(() => announcements.value.length);
const announcementTimeText = computed(() => {
	const value = latestAnnouncement.value?.createdAt || props.room?.announcementUpdatedAt;
	return formatAnnouncementTime(value);
});

function formatAnnouncementTime(value) {
	if (!value) {
		return '';
	}
	const date = new Date(value);
	if (Number.isNaN(date.getTime())) {
		return '';
	}
	return date.toLocaleString('zh-CN', { hour12: false });
}

const shareLink = computed(() => {
	if (typeof window === 'undefined' || !props.room) {
		return '';
	}
	return `${window.location.origin}/?room=${props.room.kind}:${props.room.id}`;
});

function defaultView() {
	return isDm.value ? 'settings' : 'overview';
}

function go(view) {
	currentView.value = view;
	emit('update:activeView', view);
}

function goBack() {
	if (effectiveView.value === 'settings' && isDm.value) {
		emit('close');
		return;
	}
	if (effectiveView.value === 'members' && !isDm.value) {
		go('overview');
		return;
	}
	go(defaultView());
}

function syncDrafts() {
	remarkDraft.value = String(props.room?.mySettings?.remark || '');
	const member = selfMember.value;
	nicknameDraft.value = String(member?.nickname || '');
	myTitleDraft.value = String(member?.title || props.room?.myTitle || '');
}

async function patchPreferences(patch) {
	if (prefSaving.value || !props.room) {
		return false;
	}
	prefSaving.value = true;
	try {
		const payload = await api.updateChannelPreferences(props.room.id, patch);
		emit('preferences-updated', payload?.settings || { ...props.room.mySettings, ...patch });
		return true;
	} catch (error) {
		emit('toast', error.message || '保存设置失败');
		return false;
	} finally {
		prefSaving.value = false;
	}
}

function saveRemark() {
	const clean = remarkDraft.value.trim();
	if (clean === String(props.room?.mySettings?.remark || '')) {
		return;
	}
	patchPreferences({ remark: clean });
}

function togglePin() {
	patchPreferences({ isPinned: !props.room?.mySettings?.isPinned });
}

function toggleMuteSwitch() {
	const next = notifyMode.value === 'mute' ? 'all' : 'mute';
	patchPreferences({ notifyMode: next });
}

function changeNotifyMode(mode) {
	if (mode && mode !== notifyMode.value) {
		patchPreferences({ notifyMode: mode });
	}
}

async function saveMyMembership() {
	if (isDm.value || profileSaving.value) {
		return;
	}
	const member = selfMember.value;
	const nextNickname = nicknameDraft.value.trim();
	const nextTitle = myTitleDraft.value.trim();
	const patch = {};
	if (nextNickname !== String(member?.nickname || '')) {
		patch.nickname = nextNickname;
	}
	if (nextTitle !== String(member?.title || '')) {
		patch.title = nextTitle;
	}
	if (!Object.keys(patch).length) {
		return;
	}
	profileSaving.value = true;
	try {
		await api.updateMyMembership(props.room.id, patch);
		emit('refresh-members');
		emit('toast', '本群信息已更新');
	} catch (error) {
		emit('toast', error.message || '保存失败');
	} finally {
		profileSaving.value = false;
	}
}

async function confirmClearHistory() {
	if (!window.confirm('确定清空你在本会话中的聊天记录吗？仅清除你本地视角可见的历史，其他成员不受影响。')) {
		return;
	}
	try {
		const payload = await api.clearChannelHistory(props.room.id);
		emit('history-cleared', payload);
		emit('toast', '聊天记录已清空');
	} catch (error) {
		emit('toast', error.message || '清空失败');
	}
}

function canRemoveMember(member) {
	if (member.role === 'owner') {
		return false;
	}
	if (isOwner.value || props.room?.canManage) {
		return true;
	}
	return props.room?.myRole === 'admin' && member.role === 'member';
}

function startEditTitle(member) {
	editingTitleUserId.value = Number(member.id);
	titleDraft.value = String(member.title || '');
}

async function saveMemberTitle(member) {
	if (titleSaving.value) {
		return;
	}
	titleSaving.value = true;
	try {
		await api.setMemberTitle(props.room.id, member.id, titleDraft.value.trim());
		editingTitleUserId.value = 0;
		emit('refresh-members');
		emit('toast', '群头衔已更新');
	} catch (error) {
		emit('toast', error.message || '设置群头衔失败');
	} finally {
		titleSaving.value = false;
	}
}

function toggleInviteSelection(userId) {
	const numeric = Number(userId);
	if (selectedInviteIds.value.includes(numeric)) {
		selectedInviteIds.value = selectedInviteIds.value.filter((id) => id !== numeric);
	} else {
		selectedInviteIds.value = [...selectedInviteIds.value, numeric];
	}
}

async function submitInvites() {
	if (!selectedInviteIds.value.length || localInviteSubmitting.value) {
		return;
	}
	localInviteSubmitting.value = true;
	try {
		const payload = await api.inviteChannelMembers(props.room.id, selectedInviteIds.value);
		selectedInviteIds.value = [];
		inviteQuery.value = '';
		if (Array.isArray(payload?.members)) {
			emit('members-changed', payload.members);
		}
		emit('refresh-members');
		emit('toast', '已邀请成员加入群聊');
		go('members');
	} catch (error) {
		emit('toast', error.message || '邀请失败');
	} finally {
		localInviteSubmitting.value = false;
	}
}

function formatSize(size) {
	const bytes = Number(size || 0);
	if (!bytes) {
		return '';
	}
	if (bytes < 1024) {
		return `${bytes} B`;
	}
	if (bytes < 1048576) {
		return `${(bytes / 1024).toFixed(1)} KB`;
	}
	return `${(bytes / 1048576).toFixed(1)} MB`;
}

function isImageFile(file) {
	return String(file?.type || '').startsWith('image/');
}

async function loadFiles(reset = false) {
	if (!props.room || filesLoading.value) {
		return;
	}
	if (reset) {
		files.value = [];
	}
	const seq = ++filesRequestSeq;
	const roomId = props.room.id;
	filesLoading.value = true;
	try {
		const before = !reset && files.value.length ? files.value[files.value.length - 1].messageId : undefined;
		const payload = await api.getRoomFiles(roomId, {
			kind: effectiveView.value === 'album' ? 'image' : fileKind.value,
			keyword: effectiveView.value === 'album' ? '' : fileKeyword.value.trim(),
			before,
			limit: 30
		});
		if (seq !== filesRequestSeq || Number(props.room?.id) !== Number(roomId)) {
			return;
		}
		const list = Array.isArray(payload?.files) ? payload.files : [];
		files.value = reset ? list : [...files.value, ...list];
		filesHasMore.value = Boolean(payload?.hasMore);
	} catch (error) {
		if (seq === filesRequestSeq) {
			emit('toast', error.message || '加载文件失败');
		}
	} finally {
		if (seq === filesRequestSeq) {
			filesLoading.value = false;
		}
	}
}

function scheduleFileSearch() {
	if (filesTimer) {
		clearTimeout(filesTimer);
	}
	filesTimer = setTimeout(() => {
		filesTimer = null;
		if (effectiveView.value === 'files') {
			loadFiles(true);
		}
	}, 250);
}

async function loadEssences(reset = false) {
	if (!props.room || essencesLoading.value) {
		return;
	}
	const seq = ++essencesRequestSeq;
	const roomId = props.room.id;
	essencesLoading.value = true;
	if (reset) {
		essences.value = [];
	}
	try {
		const before = !reset && essences.value.length ? essences.value[essences.value.length - 1].id : undefined;
		const payload = await api.getRoomEssences(roomId, { before, limit: 30 });
		if (seq !== essencesRequestSeq || Number(props.room?.id) !== Number(roomId)) {
			return;
		}
		const list = Array.isArray(payload?.essences) ? payload.essences : [];
		essences.value = reset ? list : [...essences.value, ...list];
		essencesHasMore.value = Boolean(payload?.hasMore);
	} catch (error) {
		if (seq === essencesRequestSeq) {
			emit('toast', error.message || '加载群精华失败');
		}
	} finally {
		if (seq === essencesRequestSeq) {
			essencesLoading.value = false;
		}
	}
}

async function removeEssence(item) {
	if (!window.confirm('确定将该条消息移出群精华吗？')) {
		return;
	}
	try {
		await api.removeRoomEssence(props.room.id, item.id);
		essences.value = essences.value.filter((entry) => entry.id !== item.id);
		emit('toast', '已取消群精华');
	} catch (error) {
		emit('toast', error.message || '操作失败');
	}
}

function jumpTo(item) {
	emit('jump-to-message', Number(item.id || item.messageId));
}

function emitAnnouncementUpdated() {
	if (!props.room) {
		return;
	}
	const newest = announcements.value[0] || null;
	// Keep the local room preview in sync immediately; the parent handler
	// refreshes the sidebar/cached room from the server as well.
	props.room.announcement = newest?.content || '';
	props.room.announcementUpdatedAt = newest?.createdAt || null;
	emit('announcement-updated', {
		...props.room,
		announcement: newest?.content || '',
		announcementUpdatedAt: newest?.createdAt || null
	});
}

async function loadAnnouncements(showLoading = true) {
	const room = props.room;
	if (!room || isDm.value) {
		announcements.value = [];
		return;
	}
	const seq = ++announcementsRequestSeq;
	if (showLoading) {
		announcementsLoading.value = true;
	}
	announcementsError.value = '';
	try {
		const payload = await api.getChannelAnnouncements(room.id);
		if (seq !== announcementsRequestSeq) {
			return;
		}
		announcements.value = Array.isArray(payload?.items) ? payload.items : [];
	} catch (error) {
		if (seq !== announcementsRequestSeq) {
			return;
		}
		announcementsError.value = error?.message || '加载群公告失败';
	} finally {
		if (seq === announcementsRequestSeq) {
			announcementsLoading.value = false;
		}
	}
}

async function publishAnnouncement() {
	if (announcementSaving.value || !props.room) {
		return;
	}
	const content = announcementDraft.value.trim();
	if (!content) {
		emit('toast', '请输入公告内容');
		return;
	}
	if (content.length > 2000) {
		emit('toast', '公告内容不能超过 2000 字');
		return;
	}
	announcementSaving.value = true;
	try {
		const payload = await api.createChannelAnnouncement(props.room.id, content);
		if (Array.isArray(payload?.items)) {
			announcements.value = payload.items;
		}
		announcementDraft.value = '';
		announcementsError.value = '';
		emit('toast', '公告已发布');
		emitAnnouncementUpdated();
	} catch (error) {
		emit('toast', error?.message || '发布公告失败');
	} finally {
		announcementSaving.value = false;
	}
}

async function deleteAnnouncement(item) {
	if (!props.room || !item?.id || deletingAnnouncementId.value) {
		return;
	}
	if (!window.confirm('确定删除这条群公告吗？')) {
		return;
	}
	deletingAnnouncementId.value = Number(item.id);
	try {
		const payload = await api.deleteChannelAnnouncement(props.room.id, item.id);
		if (Array.isArray(payload?.items)) {
			announcements.value = payload.items;
		} else {
			announcements.value = announcements.value.filter(
				(entry) => Number(entry.id) !== Number(item.id)
			);
		}
		emit('toast', '公告已删除');
		emitAnnouncementUpdated();
	} catch (error) {
		emit('toast', error?.message || '删除公告失败');
	} finally {
		deletingAnnouncementId.value = 0;
	}
}

async function copyShareLink() {
	if (!shareLink.value) {
		return;
	}
	try {
		await navigator.clipboard.writeText(shareLink.value);
		emit('toast', '群聊链接已复制');
	} catch {
		emit('toast', '复制失败，请手动复制地址栏链接');
	}
}

async function confirmTransfer() {
	if (!transferTargetId.value) {
		return;
	}
	emit('transfer-owner', Number(transferTargetId.value));
	transferTargetId.value = '';
}

function handleEscape(event) {
	if (event.key === 'Escape' && showBack.value) {
		goBack();
	}
}

watch(
	() => props.activeView,
	(view) => {
		if (view) {
			currentView.value = view;
		}
	}
);

watch(
	() => [props.room?.kind, props.room?.id],
	() => {
		currentView.value = props.activeView || defaultView();
		filesRequestSeq += 1;
		essencesRequestSeq += 1;
		announcementsRequestSeq += 1;
		files.value = [];
		essences.value = [];
		announcements.value = [];
		announcementsLoading.value = false;
		announcementsError.value = '';
		announcementDraft.value = '';
		deletingAnnouncementId.value = 0;
		filesHasMore.value = false;
		essencesHasMore.value = false;
		memberQuery.value = '';
		editingTitleUserId.value = 0;
		selectedInviteIds.value = [];
		transferTargetId.value = '';
		syncDrafts();
		if (panelMounted) {
			loadAnnouncements(effectiveView.value === 'announcement');
		}
	},
	{ immediate: true }
);

watch(selfMember, () => {
	if (document.activeElement?.tagName !== 'INPUT') {
		nicknameDraft.value = String(selfMember.value?.nickname || '');
		myTitleDraft.value = String(selfMember.value?.title || '');
	}
});

watch(
	() => props.room?.mySettings?.remark,
	(value) => {
		if (document.activeElement?.tagName !== 'INPUT') {
			remarkDraft.value = String(value || '');
		}
	}
);

watch(effectiveView, (view) => {
	if (view === 'files' || view === 'album') {
		loadFiles(true);
	}
	if (view === 'essences') {
		loadEssences(true);
	}
	if (view === 'settings') {
		syncDrafts();
	}
	if (view === 'invite') {
		selectedInviteIds.value = [];
	}
	if (view === 'announcement') {
		loadAnnouncements(true);
	} else if (view === 'overview' || view === 'home') {
		loadAnnouncements(false);
	}
});

watch(fileKind, () => {
	if (effectiveView.value === 'files') {
		loadFiles(true);
	}
});

watch(fileKeyword, scheduleFileSearch);

onMounted(() => {
	panelMounted = true;
	window.addEventListener('keydown', handleEscape);
	syncDrafts();
	if (effectiveView.value === 'files' || effectiveView.value === 'album') {
		loadFiles(true);
	}
	if (effectiveView.value === 'essences') {
		loadEssences(true);
	}
	loadAnnouncements(effectiveView.value === 'announcement');
});

onBeforeUnmount(() => {
	panelMounted = false;
	window.removeEventListener('keydown', handleEscape);
	if (filesTimer) {
		clearTimeout(filesTimer);
	}
	filesRequestSeq += 1;
	essencesRequestSeq += 1;
	announcementsRequestSeq += 1;
});
</script>

<template>
  <div class="room-side-panel-wrap">
    <button
      type="button"
      class="room-side-panel__backdrop"
      aria-label="关闭侧边栏"
      tabindex="-1"
      @click="emit('close')"
    ></button>

    <aside ref="viewRootEl" class="room-side-panel" :aria-label="viewTitle">
      <header class="room-side-panel__header">
        <button
          v-if="showBack"
          type="button"
          class="room-side-panel__back"
          aria-label="返回上一级"
          title="返回"
          @click="goBack"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="m14.5 5-7 7 7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" />
          </svg>
        </button>
        <strong class="room-side-panel__title">{{ viewTitle }}</strong>
        <UiButton variant="ghost" size="icon" aria-label="关闭侧边栏" title="关闭" @click="emit('close')">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="m6 6 12 12M18 6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.9" />
          </svg>
        </UiButton>
      </header>

      <div class="room-side-panel__body">
        <!-- 概览 -->
        <template v-if="effectiveView === 'overview'">
          <section class="rsp-card rsp-overview-card">
            <UiAvatar :src="room.avatarUrl" :fallback="room.name || '群'" size="lg" />
            <div class="rsp-overview-card__meta">
              <h2>{{ room.name }}</h2>
              <p>{{ room.memberCount || members.length }} 位成员 · {{ room.kind === 'private' ? '私有群组' : '公开群组' }}</p>
            </div>
            <p v-if="room.description" class="rsp-overview-card__desc">{{ room.description }}</p>
            <button type="button" class="rsp-link-row" @click="copyShareLink">
              <span>群聊链接</span>
              <span class="rsp-link-row__action">复制</span>
            </button>
          </section>

          <div class="rsp-tool-grid">
            <button type="button" class="rsp-tool" @click="go('files')">
              <span class="rsp-tool__icon">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M3.5 7A2 2 0 0 1 5.5 5H10l2 2h6.5a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2V7Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
              </span>
              <span>群文件</span>
            </button>
            <button type="button" class="rsp-tool" @click="go('album')">
              <span class="rsp-tool__icon">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.7" />
                  <path d="m5 17 4.5-4.5 3.5 3 2.5-2.5L19 17" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
              </span>
              <span>群相册</span>
            </button>
            <button type="button" class="rsp-tool" @click="go('essences')">
              <span class="rsp-tool__icon">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="m12 3.8 2.5 5.1 5.6.8-4 4 1 5.6-5.1-2.7-5.1 2.7 1-5.6-4-4 5.6-.8L12 3.8Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
              </span>
              <span>群精华</span>
            </button>
            <button type="button" class="rsp-tool" @click="go('announcement')">
              <span class="rsp-tool__icon">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M4 10v4h3l6 4V6l-6 4H4ZM17 9a4.5 4.5 0 0 1 0 6" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
              </span>
              <span>群公告</span>
            </button>
          </div>

          <section class="rsp-section">
            <div class="rsp-section__head">
              <span>群成员 {{ members.length || room.memberCount || 0 }}</span>
              <button type="button" class="rsp-text-btn" @click="go('members')">管理</button>
            </div>
            <div class="rsp-avatar-grid">
              <div v-for="member in previewMembers" :key="`ov-m-${member.id}`" class="rsp-avatar-tile" :title="`${member.displayName}（LV${member.level || 1}）`">
                <UiAvatar :src="member.avatarUrl" :fallback="member.displayName || member.username" />
                <span>{{ member.displayName }}</span>
              </div>
              <button type="button" class="rsp-avatar-tile rsp-avatar-tile--invite" title="邀请成员" @click="go('invite')">
                <span class="rsp-avatar-tile__plus">
                  <svg viewBox="0 0 24 24" aria-hidden="true">
                    <path d="M12 5v14M5 12h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.9" />
                  </svg>
                </span>
                <span>邀请</span>
              </button>
            </div>
          </section>

          <section class="rsp-section">
            <div class="rsp-section__head">
              <span class="rsp-section__title">
                群公告
                <span v-if="announcementCount" class="rsp-count-pill">共 {{ announcementCount }} 条</span>
              </span>
              <button type="button" class="rsp-text-btn" @click="go('announcement')">详情</button>
            </div>
            <button type="button" class="rsp-announcement-preview" @click="go('announcement')">
              {{ latestAnnouncementContent || '暂无群公告' }}
            </button>
            <p v-if="latestAnnouncementContent && announcementTimeText" class="rsp-hint rsp-announcement-preview__meta">
              最新公告 · {{ announcementTimeText }}
            </p>
          </section>

          <section class="rsp-section">
            <button type="button" class="rsp-menu-row" @click="go('home')">
              <span>群主页</span>
              <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
            </button>
            <button type="button" class="rsp-menu-row" @click="go('settings')">
              <span>群聊设置</span>
              <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
            </button>
          </section>
        </template>

        <!-- 群主页 -->
        <template v-else-if="effectiveView === 'home'">
          <section class="rsp-card rsp-home-hero">
            <UiAvatar :src="room.avatarUrl" :fallback="room.name || '群'" size="lg" />
            <h2>{{ room.name }}</h2>
            <p class="rsp-muted">群主：{{ room.ownerDisplayName || ownerMember?.displayName || '未知' }}</p>
            <p v-if="room.description" class="rsp-desc-text">{{ room.description }}</p>
            <div class="rsp-btn-row">
              <UiButton variant="secondary" size="sm" @click="go('invite')">邀请成员</UiButton>
              <UiButton variant="secondary" size="sm" @click="copyShareLink">复制群链接</UiButton>
            </div>
          </section>

          <section class="rsp-section">
            <div class="rsp-section__head">
              <span class="rsp-section__title">
                群公告
                <span v-if="announcementCount" class="rsp-count-pill">共 {{ announcementCount }} 条</span>
              </span>
              <button type="button" class="rsp-text-btn" @click="go('announcement')">更多</button>
            </div>
            <div class="rsp-card rsp-pre-wrap">{{ latestAnnouncementContent || '暂无群公告' }}</div>
          </section>

          <section class="rsp-section">
            <div class="rsp-section__head">
              <span>群成员</span>
              <button type="button" class="rsp-text-btn" @click="go('members')">全部 {{ members.length }}</button>
            </div>
            <div class="rsp-avatar-grid">
              <button
                v-for="member in previewMembers"
                :key="`home-m-${member.id}`"
                type="button"
                class="rsp-avatar-tile rsp-avatar-tile--btn"
                @click="go('members')"
              >
                <UiAvatar :src="member.avatarUrl" :fallback="member.displayName || member.username" />
                <span>{{ member.displayName }}</span>
              </button>
            </div>
          </section>
        </template>

        <!-- 成员列表 -->
        <template v-else-if="effectiveView === 'members'">
          <div class="rsp-search">
            <input v-model="memberQuery" type="search" placeholder="搜索成员昵称、用户名或头衔" aria-label="搜索成员" autocomplete="off" />
          </div>
          <div class="rsp-section__actions">
            <UiButton variant="secondary" size="sm" @click="go('invite')">邀请成员</UiButton>
          </div>

          <div v-if="memberLoading && !members.length" class="rsp-empty">正在加载成员…</div>
          <div v-else-if="!filteredMembers.length" class="rsp-empty">没有匹配的成员</div>

          <div v-for="member in filteredMembers" :key="`mem-${member.id}`" class="rsp-member">
            <UiAvatar :src="member.avatarUrl" :fallback="member.displayName || member.username" size="sm" />
            <div class="rsp-member__body">
              <div class="rsp-member__name">
                <strong>{{ member.displayName || member.username }}</strong>
                <span v-if="member.nickname" class="rsp-muted">（{{ member.globalDisplayName }}）</span>
              </div>
              <div class="rsp-member__badges">
                <MemberBadges :role="member.role" :level="member.level" :title="member.title" />
              </div>
              <form
                v-if="editingTitleUserId === Number(member.id)"
                class="rsp-inline-form"
                @submit.prevent="saveMemberTitle(member)"
              >
                <input v-model="titleDraft" type="text" maxlength="24" placeholder="输入群头衔（24字内）" aria-label="群头衔" />
                <UiButton type="submit" size="sm" variant="default" :disabled="titleSaving">保存</UiButton>
                <UiButton type="button" size="sm" variant="ghost" @click="editingTitleUserId = 0">取消</UiButton>
              </form>
            </div>
            <div class="rsp-member__ops">
              <button
                v-if="Number(member.id) === Number(ownUserId) || canModerate"
                type="button"
                class="rsp-text-btn"
                @click="editingTitleUserId === Number(member.id) ? (editingTitleUserId = 0) : startEditTitle(member)"
              >
                头衔
              </button>
              <button
                v-if="canRemoveMember(member)"
                type="button"
                class="rsp-text-btn rsp-text-btn--danger"
                @click="emit('remove-member', member)"
              >
                移除
              </button>
            </div>
          </div>
        </template>

        <!-- 邀请成员 -->
        <template v-else-if="effectiveView === 'invite'">
          <div class="rsp-search">
            <input v-model="inviteQuery" type="search" placeholder="搜索要邀请的用户" aria-label="搜索要邀请的用户" autocomplete="off" />
          </div>
          <p class="rsp-muted rsp-pad">已选 {{ selectedInviteIds.length }} 人</p>
          <div v-if="!inviteCandidates.length" class="rsp-empty">没有可邀请的新成员</div>
          <label v-for="user in inviteCandidates" :key="`inv-${user.id}`" class="rsp-check-row">
            <input
              type="checkbox"
              :checked="selectedInviteIds.includes(Number(user.id))"
              @change="toggleInviteSelection(user.id)"
            />
            <UiAvatar :src="user.avatarUrl" :fallback="user.displayName || user.username" size="sm" />
            <span class="rsp-check-row__text">
              <strong>{{ user.displayName || user.username }}</strong>
              <small>@{{ user.username }}</small>
            </span>
          </label>
          <div class="rsp-footer-actions">
            <UiButton variant="default" :disabled="!selectedInviteIds.length || localInviteSubmitting" @click="submitInvites">
              {{ localInviteSubmitting ? '邀请中…' : `邀请所选 (${selectedInviteIds.length})` }}
            </UiButton>
          </div>
        </template>

        <!-- 转让群主 -->
        <template v-else-if="effectiveView === 'transfer'">
          <p class="rsp-muted rsp-pad">转让后你将变为普通成员，群主身份不可自行撤回。</p>
          <div v-if="!transferCandidates.length" class="rsp-empty">暂无可转让的成员</div>
          <template v-else>
            <UiSelect v-model="transferTargetId" :options="transferOptions" placeholder="选择新群主" />
            <div class="rsp-footer-actions">
              <UiButton variant="default" :disabled="!transferTargetId" @click="confirmTransfer">确认转让</UiButton>
            </div>
          </template>
        </template>

        <!-- 会话设置 -->
        <template v-else-if="effectiveView === 'settings'">
          <section v-if="isDm" class="rsp-card rsp-overview-card">
            <UiAvatar :src="room.otherUser?.avatarUrl || room.avatarUrl" :fallback="room.otherUser?.displayName || room.name" size="lg" />
            <div class="rsp-overview-card__meta">
              <h2>{{ room.otherUser?.displayName || room.name }}</h2>
              <p>@{{ room.otherUser?.username || '' }}</p>
            </div>
          </section>

          <section v-if="!isDm" class="rsp-section">
            <div class="rsp-section__head"><span>我在本群的信息</span></div>
            <label class="rsp-field">
              <span>本群昵称</span>
              <input v-model="nicknameDraft" type="text" maxlength="32" placeholder="默认使用个人昵称" aria-label="本群昵称" @blur="saveMyMembership" />
            </label>
            <label class="rsp-field">
              <span>我的群头衔</span>
              <input v-model="myTitleDraft" type="text" maxlength="24" placeholder="设置专属头衔" aria-label="我的群头衔" @blur="saveMyMembership" />
            </label>
            <p class="rsp-hint">离开输入框后自动保存；群头衔会显示在发言气泡上方。</p>
          </section>

          <section class="rsp-section">
            <div class="rsp-section__head"><span>会话偏好（仅自己可见）</span></div>
            <label class="rsp-field">
              <span>{{ isDm ? '好友备注' : '群聊备注' }}</span>
              <input v-model="remarkDraft" type="text" maxlength="100" placeholder="设置备注名" aria-label="会话备注" @blur="saveRemark" />
            </label>

            <div class="rsp-setting-row">
              <span>设为置顶</span>
              <button
                type="button"
                class="flat-switch"
                :class="{ 'flat-switch--on': room.mySettings?.isPinned }"
                :aria-pressed="room.mySettings?.isPinned ? 'true' : 'false'"
                :disabled="prefSaving"
                @click="togglePin"
              >
                <span class="flat-switch__thumb"></span>
              </button>
            </div>

            <div class="rsp-setting-row">
              <span>消息免打扰</span>
              <button
                type="button"
                class="flat-switch"
                :class="{ 'flat-switch--on': notifyMode === 'mute' }"
                :aria-pressed="notifyMode === 'mute' ? 'true' : 'false'"
                :disabled="prefSaving"
                @click="toggleMuteSwitch"
              >
                <span class="flat-switch__thumb"></span>
              </button>
            </div>

            <label class="rsp-field">
              <span>消息提醒方式</span>
              <UiSelect :model-value="notifyMode" :options="notifyOptions" placeholder="选择提醒方式" @update:model-value="changeNotifyMode" />
            </label>
          </section>

          <section class="rsp-section">
            <button type="button" class="rsp-menu-row" @click="confirmClearHistory">
              <span class="rsp-danger-text">清空聊天记录</span>
              <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
            </button>
            <template v-if="!isDm">
              <button type="button" class="rsp-menu-row" @click="go('announcement')">
                <span>查看群公告</span>
                <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
              </button>
              <button v-if="canManage" type="button" class="rsp-menu-row" @click="emit('open-editor')">
                <span>编辑群资料</span>
                <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
              </button>
              <button type="button" class="rsp-menu-row" @click="go('members')">
                <span>群成员与头衔</span>
                <span class="rsp-chevron"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" /></svg></span>
              </button>
            </template>
          </section>

          <section v-if="!isDm" class="rsp-section rsp-section--danger">
            <template v-if="isOwner || room.canManage">
              <button v-if="isOwner || room.myRole === 'owner'" type="button" class="rsp-danger-btn" @click="go('transfer')">
                转让群主
              </button>
              <button type="button" class="rsp-danger-btn" @click="emit('delete-group')">解散群聊</button>
            </template>
            <button v-else type="button" class="rsp-danger-btn" @click="emit('leave-group')">退出群聊</button>
          </section>
        </template>

        <!-- 文件 -->
        <template v-else-if="effectiveView === 'files'">
          <div class="rsp-tabs">
            <button
              v-for="tab in [
                { value: 'all', label: '全部' },
                { value: 'image', label: '图片' },
                { value: 'video', label: '视频' },
                { value: 'file', label: '文件' }
              ]"
              :key="tab.value"
              type="button"
              class="rsp-tab"
              :class="{ 'rsp-tab--active': fileKind === tab.value }"
              @click="fileKind = tab.value"
            >
              {{ tab.label }}
            </button>
          </div>
          <div class="rsp-search">
            <input v-model="fileKeyword" type="search" placeholder="按文件名搜索" aria-label="按文件名搜索" autocomplete="off" />
          </div>
          <div v-if="filesLoading && !files.length" class="rsp-empty">正在加载文件…</div>
          <div v-else-if="!files.length" class="rsp-empty">暂无相关文件</div>
          <a
            v-for="file in files"
            :key="`file-${file.messageId}`"
            class="rsp-file"
            :href="file.url"
            target="_blank"
            rel="noreferrer"
            :title="file.name"
          >
            <img v-if="isImageFile(file)" class="rsp-file__thumb" :src="file.url" :alt="file.name" loading="lazy" />
            <span v-else class="rsp-file__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M7 3.5h6.5L18 8v11a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 6 19V5a1.5 1.5 0 0 1 1-1.5Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                <path d="M13.5 3.8V8H18" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
              </svg>
            </span>
            <span class="rsp-file__info">
              <strong>{{ file.name }}</strong>
              <small>{{ [file.sender?.displayName, formatSize(file.size)].filter(Boolean).join(' · ') }}</small>
            </span>
            <span class="rsp-text-btn" @click.prevent="jumpTo({ id: file.messageId })">定位</span>
          </a>
          <div v-if="filesHasMore" class="rsp-more">
            <UiButton variant="secondary" size="sm" :disabled="filesLoading" @click="loadFiles(false)">
              {{ filesLoading ? '加载中…' : '加载更多' }}
            </UiButton>
          </div>
        </template>

        <!-- 相册 -->
        <template v-else-if="effectiveView === 'album'">
          <div v-if="filesLoading && !files.length" class="rsp-empty">正在加载图片…</div>
          <div v-else-if="!files.length" class="rsp-empty">群里还没有分享过图片</div>
          <div class="rsp-album-grid">
            <a v-for="file in files" :key="`img-${file.messageId}`" class="rsp-album-item" :href="file.url" target="_blank" rel="noreferrer" :title="file.name" :aria-label="file.name || '查看图片'">
              <img :src="file.url" :alt="file.name" loading="lazy" />
              <span class="hidden-input">{{ file.name || '查看图片' }}</span>
            </a>
          </div>
          <div v-if="filesHasMore" class="rsp-more">
            <UiButton variant="secondary" size="sm" :disabled="filesLoading" @click="loadFiles(false)">
              {{ filesLoading ? '加载中…' : '加载更多' }}
            </UiButton>
          </div>
        </template>

        <!-- 群精华 -->
        <template v-else-if="effectiveView === 'essences'">
          <div v-if="essencesLoading && !essences.length" class="rsp-empty">正在加载群精华…</div>
          <div v-else-if="!essences.length" class="rsp-empty">暂无群精华，群主或管理员可在消息上点击星标添加。</div>
          <article v-for="item in essences" :key="`ess-${item.id}`" class="rsp-essence">
            <div class="rsp-essence__meta">
              <strong>{{ item.sender?.displayName || '成员' }}</strong>
              <span>{{ formatSize(item.attachment?.size) }}</span>
            </div>
            <p v-if="item.content" class="rsp-pre-wrap">{{ item.content }}</p>
            <a v-if="item.attachment?.url" :href="item.attachment.url" target="_blank" rel="noreferrer" class="rsp-text-btn">
              {{ item.attachment.name || '查看附件' }}
            </a>
            <div class="rsp-essence__ops">
              <button type="button" class="rsp-text-btn" @click="jumpTo(item)">定位原文</button>
              <button v-if="canModerate" type="button" class="rsp-text-btn rsp-text-btn--danger" @click="removeEssence(item)">取消精华</button>
            </div>
          </article>
          <div v-if="essencesHasMore" class="rsp-more">
            <UiButton variant="secondary" size="sm" :disabled="essencesLoading" @click="loadEssences(false)">
              {{ essencesLoading ? '加载中…' : '加载更多' }}
            </UiButton>
          </div>
        </template>

        <!-- 群公告 -->
        <template v-else-if="effectiveView === 'announcement'">
          <section v-if="canModerate" class="rsp-card rsp-announcement-compose">
            <label class="rsp-announcement-compose__label" for="rsp-announcement-input">
              发布新公告
            </label>
            <textarea
              id="rsp-announcement-input"
              v-model="announcementDraft"
              class="rsp-announcement-input"
              rows="4"
              maxlength="2000"
              placeholder="输入群公告内容（2000 字以内），发布后将保留在公告列表中"
              :disabled="announcementSaving"
            ></textarea>
            <div class="rsp-announcement-compose__foot">
              <span class="rsp-hint">{{ announcementDraft.length }} / 2000</span>
              <UiButton
                variant="default"
                size="sm"
                :disabled="announcementSaving || !announcementDraft.trim()"
                @click="publishAnnouncement"
              >
                {{ announcementSaving ? '发布中…' : '发布公告' }}
              </UiButton>
            </div>
          </section>

          <div
            v-if="announcementsLoading && !announcements.length"
            class="rsp-announcement-state"
            role="status"
          >
            <span class="rsp-announcement-state__spinner" aria-hidden="true"></span>
            正在加载群公告…
          </div>
          <div
            v-else-if="announcementsError && !announcements.length"
            class="rsp-announcement-state rsp-announcement-state--error"
            role="alert"
          >
            <span>{{ announcementsError }}</span>
            <button type="button" class="rsp-text-btn" @click="loadAnnouncements(true)">重试</button>
          </div>
          <div v-else-if="!announcements.length" class="rsp-announcement-state">
            暂无群公告
          </div>
          <template v-else>
            <article
              v-for="(item, index) in announcements"
              :key="item.id ?? `ann-${index}`"
              class="rsp-card rsp-announcement-item"
            >
              <header class="rsp-announcement-item__head">
                <span class="rsp-announcement-item__creator">
                  {{ item.creatorName || '管理员' }}
                </span>
                <span v-if="index === 0" class="rsp-announcement-item__latest">最新</span>
                <time
                  v-if="item.createdAt"
                  class="rsp-announcement-item__time"
                  :datetime="item.createdAt"
                >
                  {{ formatAnnouncementTime(item.createdAt) }}
                </time>
                <button
                  v-if="canModerate"
                  type="button"
                  class="rsp-text-btn rsp-text-btn--danger rsp-announcement-item__delete"
                  :disabled="deletingAnnouncementId === Number(item.id)"
                  @click="deleteAnnouncement(item)"
                >
                  {{ deletingAnnouncementId === Number(item.id) ? '删除中…' : '删除' }}
                </button>
              </header>
              <p class="rsp-pre-wrap rsp-announcement-text rsp-announcement-text--selectable">{{ item.content }}</p>
            </article>
          </template>
        </template>
      </div>
    </aside>
  </div>
</template>
