<script setup>
import { computed, onMounted, reactive, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import api from '../api.js';
import store from '../store.js';
import { shrinkImageFile } from '../image-utils.js';
import {
  clearMediaCache,
  clearMessages,
  clearSyncMeta,
  collectAttachmentUrls,
  countAllMessages,
  deleteCachedMediaBefore,
  deleteCachedMediaUrls,
  getMediaCacheStats,
  getSyncMeta,
  listCachedRooms,
  loadRoomMessages
} from '../local-cache.js';
import { THEME_MODES, setThemeMode, theme } from '../theme.js';
import { useWebNotifications } from '../useWebNotifications.js';
import UiAvatar from '../components/ui/Avatar.vue';
import UiButton from '../components/ui/Button.vue';
import { confirmDialog } from '../utils/dialog.js';

const router = useRouter();
const session = computed(() => store.session);
const showAdminEntry = computed(() => Boolean(session.value?.isAdmin));
const uploadsEnabled = computed(() => store.features?.uploads !== false);
const themeMode = theme.mode;

const notifications = useWebNotifications();
const { soundEnabled, desktopEnabled, permission, supported } = notifications;

const profileForm = reactive({
  displayName: session.value?.displayName || ''
});
const passwordForm = reactive({
  currentPassword: '',
  newPassword: ''
});

const avatarInputEl = ref(null);
const avatarUploading = ref(false);
const profileSaving = ref(false);
const passwordSaving = ref(false);
const desktopBusy = ref(false);
const profileInfo = ref('');
const profileError = ref('');
const passwordInfo = ref('');
const passwordError = ref('');
const pushPreview = ref(store.session?.pushIncludePreview !== false);
const pushPreviewSaving = ref(false);
const pushPreviewError = ref('');
const pushPreviewInfo = ref('');

watch(
  () => session.value?.displayName,
  (name) => {
    if (typeof name === 'string') {
      profileForm.displayName = name;
    }
  }
);

watch(
  () => store.session?.pushIncludePreview,
  (value) => {
    if (typeof value === 'boolean') {
      pushPreview.value = value;
    }
  }
);

/* ------------------------------------------------------------------
   Local cache cleanup
   ------------------------------------------------------------------ */
const LOCAL_CACHE_CONTENT_OPTIONS = [
  { value: 'messages', label: '聊天记录', description: '本地缓存的会话消息' },
  {
    value: 'autoMedia',
    label: '自动缓存（图片/音频）',
    description: '自动缓存的图片与音频，超出空间时自动清理'
  },
  {
    value: 'manualMedia',
    label: '已下载的媒体',
    description: '手动下载或另存的文件，直到手动清除'
  },
  { value: 'other', label: '其他缓存', description: '同步进度、草稿与最近搜索' }
];
const LOCAL_CACHE_RANGE_OPTIONS = [
  { value: 'all', label: '全部时间' },
  { value: '1d', label: '1 天前' },
  { value: '7d', label: '7 天前' },
  { value: '30d', label: '30 天前' },
  { value: 'custom', label: '自定义时间' }
];

const localCacheStats = reactive({
  messages: 0,
  autoMediaCount: 0,
  autoMediaBytes: 0,
  manualMediaCount: 0,
  manualMediaBytes: 0,
  loading: false
});
const localCacheTypes = reactive({
  messages: true,
  autoMedia: true,
  manualMedia: false,
  other: false
});
const localCacheRange = ref('all');
const localCacheCustomDate = ref('');
const localCacheRooms = ref([]);
const selectedCacheRooms = ref([]);
const localCacheRoomsLoading = ref(false);
const localCacheClearing = ref(false);
const localCacheInfo = ref('');
const localCacheError = ref('');

const localCacheAllSelected = computed(
  () =>
    localCacheRooms.value.length > 0 &&
    selectedCacheRooms.value.length === localCacheRooms.value.length
);

function formatCacheBytes(bytes) {
  const value = Number(bytes || 0);
  if (!Number.isFinite(value) || value <= 0) {
    return '0 B';
  }
  if (value < 1024) {
    return `${value} B`;
  }
  if (value < 1024 * 1024) {
    return `${(value / 1024).toFixed(1)} KB`;
  }
  if (value < 1024 * 1024 * 1024) {
    return `${(value / (1024 * 1024)).toFixed(1)} MB`;
  }
  return `${(value / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

function cacheRoomKindLabel(roomKey) {
  return String(roomKey || '').startsWith('dm:') ? '私聊' : '群聊';
}

function buildCacheRoomList(payload) {
  const rooms = [];
  const dms = Array.isArray(payload?.dms) ? payload.dms : [];
  const channels = Array.isArray(payload?.channels) ? payload.channels : [];
  for (const dm of dms) {
    if (!dm?.id) {
      continue;
    }
    const name =
      dm.otherUser?.displayName ||
      dm.name ||
      dm.otherUser?.username ||
      `私信 #${dm.id}`;
    rooms.push({ key: `dm:${dm.id}`, name, kindLabel: '私聊' });
  }
  for (const channel of channels) {
    if (!channel?.id) {
      continue;
    }
    rooms.push({
      key: `${channel.kind || 'public'}:${channel.id}`,
      name: channel.name || `群组 #${channel.id}`,
      kindLabel: '群聊'
    });
  }
  return rooms;
}

async function loadLocalCacheRooms(cachedRooms) {
  localCacheRoomsLoading.value = true;
  let rooms = [];
  try {
    const payload = await api.bootstrap();
    rooms = buildCacheRoomList(payload);
  } catch {
    rooms = [];
  }
  const seen = new Set(rooms.map((room) => room.key));
  for (const cached of cachedRooms || []) {
    if (!cached?.roomKey || seen.has(cached.roomKey)) {
      continue;
    }
    seen.add(cached.roomKey);
    rooms.push({
      key: cached.roomKey,
      name: `${cached.roomKey}（本地缓存 ${cached.count} 条）`,
      kindLabel: cacheRoomKindLabel(cached.roomKey)
    });
  }
  localCacheRooms.value = rooms;
  selectedCacheRooms.value = rooms.map((room) => room.key);
  localCacheRoomsLoading.value = false;
}

async function refreshLocalCacheOverview(options = {}) {
  const userId = Number(session.value?.userId || 0);
  if (!userId) {
    return;
  }
  localCacheStats.loading = true;
  try {
    const [messageCount, mediaStats, cachedRooms] = await Promise.all([
      countAllMessages(userId),
      getMediaCacheStats(),
      listCachedRooms(userId)
    ]);
    localCacheStats.messages = messageCount;
    localCacheStats.autoMediaCount = Number(mediaStats.autoCount || 0);
    localCacheStats.autoMediaBytes = Number(mediaStats.autoBytes || 0);
    localCacheStats.manualMediaCount = Number(mediaStats.manualCount || 0);
    localCacheStats.manualMediaBytes = Number(mediaStats.manualBytes || 0);
    if (options?.reloadRooms || !localCacheRooms.value.length) {
      await loadLocalCacheRooms(cachedRooms);
    }
  } finally {
    localCacheStats.loading = false;
  }
}

function toggleAllCacheRooms() {
  if (localCacheAllSelected.value) {
    selectedCacheRooms.value = [];
  } else {
    selectedCacheRooms.value = localCacheRooms.value.map((room) => room.key);
  }
}

// Resolve the cleanup range. "全部时间" clears everything; other ranges map to
// a cutoff instant and only data strictly older than it is removed.
function resolveLocalCacheCutoff() {
  const range = localCacheRange.value;
  if (range === 'all') {
    return { all: true, cutoffMs: 0, beforeIso: '' };
  }
  if (range === 'custom') {
    const raw = String(localCacheCustomDate.value || '').trim();
    const parts = raw.split('-').map((part) => Number(part));
    if (parts.length !== 3 || parts.some((part) => !Number.isFinite(part))) {
      return { error: '请选择有效的自定义日期' };
    }
    const [year, month, day] = parts;
    const cutoff = new Date(year, month - 1, day, 0, 0, 0, 0);
    if (Number.isNaN(cutoff.getTime())) {
      return { error: '请选择有效的自定义日期' };
    }
    return { all: false, cutoffMs: cutoff.getTime(), beforeIso: cutoff.toISOString() };
  }
  const days = range === '1d' ? 1 : range === '7d' ? 7 : 30;
  const cutoff = new Date(Date.now() - days * 86400000);
  return { all: false, cutoffMs: cutoff.getTime(), beforeIso: cutoff.toISOString() };
}

async function clearSelectedLocalCache() {
  localCacheInfo.value = '';
  localCacheError.value = '';
  const userId = Number(session.value?.userId || 0);
  if (!userId) {
    return;
  }
  const types = [];
  if (localCacheTypes.messages) {
    types.push('messages');
  }
  if (localCacheTypes.autoMedia) {
    types.push('autoMedia');
  }
  if (localCacheTypes.manualMedia) {
    types.push('manualMedia');
  }
  if (localCacheTypes.other) {
    types.push('other');
  }
  if (!types.length) {
    localCacheError.value = '请至少选择一种要清理的缓存类型';
    return;
  }
  const cutoff = resolveLocalCacheCutoff();
  if (cutoff.error) {
    localCacheError.value = cutoff.error;
    return;
  }
  const hasRoomList = localCacheRooms.value.length > 0;
  const selectedKeys = hasRoomList
    ? localCacheRooms.value
        .filter((room) => selectedCacheRooms.value.includes(room.key))
        .map((room) => room.key)
    : selectedCacheRooms.value.slice();
  if (hasRoomList && !selectedKeys.length) {
    localCacheError.value = '请至少选择一个会话';
    return;
  }
  const allRoomsSelected =
    !hasRoomList || selectedKeys.length === localCacheRooms.value.length;
  const rangeLabel =
    LOCAL_CACHE_RANGE_OPTIONS.find((item) => item.value === localCacheRange.value)?.label ||
    '所选时间';
  const typeLabels = [];
  if (types.includes('messages')) {
    typeLabels.push('聊天记录');
  }
  if (types.includes('autoMedia')) {
    typeLabels.push('自动缓存（图片/音频）');
  }
  if (types.includes('manualMedia')) {
    typeLabels.push('已下载的媒体');
  }
  if (types.includes('other')) {
    typeLabels.push('其他缓存');
  }
  const scopeText = cutoff.all
    ? '所选会话的全部本地数据'
    : `${rangeLabel}之前的本地数据`;
  let confirmText = `确定清除${typeLabels.join('、')}吗？将清理${scopeText}，此操作不可恢复。`;
  if (
    types.includes('messages') &&
    !types.includes('autoMedia') &&
    !types.includes('manualMedia')
  ) {
    confirmText += '；未勾选媒体缓存，对应附件缓存会保留';
  }
  if (types.includes('autoMedia') && !types.includes('manualMedia')) {
    confirmText += '；未勾选“已下载的媒体”，已下载文件会保留';
  }
  if (types.includes('other') && !cutoff.all) {
    confirmText += '；“其他缓存”仅清理早于所选时间的数据';
  }
  if (
    !(await confirmDialog({
      title: '清除本地缓存',
      message: confirmText,
      confirmText: '清除缓存',
      cancelText: '取消',
      tone: 'danger'
    }))
  ) {
    return;
  }

  localCacheClearing.value = true;
  try {
    // Snapshot attachments of selected rooms before their messages are removed.
    let selectedRoomMediaUrls = [];
    const mediaTypes = [];
    if (types.includes('autoMedia')) {
      mediaTypes.push('auto');
    }
    if (types.includes('manualMedia')) {
      mediaTypes.push('manual');
    }
    if (mediaTypes.length && !(cutoff.all && allRoomsSelected)) {
      const mediaRoomKeys = allRoomsSelected
        ? localCacheRooms.value.map((room) => room.key)
        : selectedKeys;
      const urlSet = new Set();
      for (const roomKey of mediaRoomKeys) {
        const record = await loadRoomMessages(userId, roomKey);
        if (!record?.messages?.length) {
          continue;
        }
        const messagesForMedia = cutoff.all
          ? record.messages
          : record.messages.filter((message) => {
              const created = Date.parse(message?.createdAt || '');
              return Number.isFinite(created) && created < cutoff.cutoffMs;
            });
        if (messagesForMedia.length) {
          for (const url of collectAttachmentUrls(messagesForMedia)) {
            urlSet.add(url);
          }
        }
      }
      selectedRoomMediaUrls = [...urlSet];
    }

    let removedMessages = [];
    if (types.includes('messages')) {
      const roomFilter = allRoomsSelected ? undefined : selectedKeys;
      const removed = cutoff.all
        ? await clearMessages(userId, { roomKeys: roomFilter })
        : await clearMessages(userId, {
            roomKeys: roomFilter,
            beforeIso: cutoff.beforeIso
          });
      removedMessages = Array.isArray(removed) ? removed : [];
    }

    if (mediaTypes.length) {
      if (cutoff.all && allRoomsSelected) {
        if (mediaTypes.length === 2) {
          await clearMediaCache();
        } else {
          await clearMediaCache(mediaTypes[0]);
        }
      } else {
        const urls = [
          ...new Set([
            ...selectedRoomMediaUrls,
            ...collectAttachmentUrls(removedMessages)
          ])
        ];
        if (urls.length) {
          if (mediaTypes.length === 2) {
            await deleteCachedMediaUrls(urls);
          } else {
            for (const kind of mediaTypes) {
              await deleteCachedMediaUrls(urls, kind);
            }
          }
        }
        if (allRoomsSelected && !cutoff.all) {
          for (const kind of mediaTypes) {
            await deleteCachedMediaBefore(cutoff.cutoffMs, kind);
          }
        }
      }
    }

    if (types.includes('other')) {
      if (cutoff.all) {
        await clearSyncMeta(userId);
        try {
          localStorage.removeItem(`bilinchat.drafts.${userId}`);
          localStorage.removeItem(`bilinchat.recentSearches.${userId}`);
          localStorage.removeItem('bilinchat.drafts.guest');
          localStorage.removeItem('bilinchat.recentSearches.guest');
        } catch {
          // ignore storage failures
        }
      } else {
        try {
          const meta = await getSyncMeta(userId);
          const updatedMs = Number(meta?.updatedAt);
          if (Number.isFinite(updatedMs) && updatedMs < cutoff.cutoffMs) {
            await clearSyncMeta(userId);
          }
        } catch {
          // ignore sync meta failures
        }
        try {
          const keys = [
            `bilinchat.drafts.${userId}`,
            `bilinchat.recentSearches.${userId}`
          ];
          for (const key of keys) {
            const raw = localStorage.getItem(key);
            if (!raw) {
              continue;
            }
            const parsed = JSON.parse(raw);
            if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
              continue;
            }
            const rawStamp = parsed.updatedAt ?? parsed.ts;
            const stamp = typeof rawStamp === 'number' ? rawStamp : Number.NaN;
            if (Number.isFinite(stamp) && stamp < cutoff.cutoffMs) {
              localStorage.removeItem(key);
            }
          }
        } catch {
          // ignore storage failures
        }
      }
    }

    const summary = [];
    if (types.includes('messages')) {
      summary.push(`${removedMessages.length} 条聊天记录`);
    }
    if (types.includes('autoMedia')) {
      summary.push('自动缓存（图片/音频）');
    }
    if (types.includes('manualMedia')) {
      summary.push('已下载的媒体');
    }
    if (types.includes('other')) {
      summary.push('其他缓存');
    }
    localCacheInfo.value = `已清理${summary.join('、')}`;
  } catch (currentError) {
    localCacheError.value = currentError?.message || '清理缓存失败，请稍后重试';
  } finally {
    localCacheClearing.value = false;
    await refreshLocalCacheOverview();
  }
}

onMounted(() => {
  void refreshLocalCacheOverview();
});

const desktopOn = computed(
  () => permission.value === 'granted' && desktopEnabled.value
);
const desktopSwitchDisabled = computed(
  () => desktopBusy.value || !supported.value || permission.value === 'denied'
);
const desktopStatus = computed(() => {
  if (!supported.value) {
    return { text: '当前浏览器不支持', tone: 'muted' };
  }
  if (permission.value === 'denied') {
    return { text: '已被浏览器拒绝', tone: 'danger' };
  }
  if (permission.value === 'granted') {
    return desktopEnabled.value
      ? { text: '已开启', tone: 'on' }
      : { text: '已授权，当前已关闭', tone: 'muted' };
  }
  return { text: '未授权', tone: 'warn' };
});

function chooseTheme(value) {
  setThemeMode(value);
}

async function toggleDesktop() {
  if (desktopSwitchDisabled.value) {
    return;
  }
  const next = !desktopOn.value;
  desktopBusy.value = true;
  try {
    if (!next) {
      await notifications.setDesktopEnabled(false);
      return;
    }
    if (permission.value === 'granted') {
      await notifications.setDesktopEnabled(true);
      return;
    }
    if (permission.value === 'default') {
      await notifications.requestPermission();
      await notifications.setDesktopEnabled(permission.value === 'granted');
      return;
    }
    notifications.setDesktopEnabled(false);
  } finally {
    desktopBusy.value = false;
  }
}

function toggleSound() {
  notifications.setSoundEnabled(!soundEnabled.value);
}

async function togglePushPreview(event) {
  if (pushPreviewSaving.value) {
    if (event?.target) {
      event.target.checked = pushPreview.value;
    }
    return;
  }
  const next = !pushPreview.value;
  pushPreviewSaving.value = true;
  pushPreviewError.value = '';
  pushPreviewInfo.value = '';
  try {
    const payload = await api.updatePreferences({ pushIncludePreview: next });
    if (payload?.session) {
      store.setSession(payload.session);
    }
    pushPreview.value = next;
    pushPreviewInfo.value = next
      ? '推送将显示消息内容'
      : '推送将只显示“你有一条新消息”';
  } catch (currentError) {
    pushPreviewError.value = currentError?.message || '设置保存失败，请稍后重试';
    if (event?.target) {
      event.target.checked = pushPreview.value;
    }
  } finally {
    pushPreviewSaving.value = false;
  }
}

function openAvatarPicker() {
  if (!uploadsEnabled.value || avatarUploading.value) {
    return;
  }
  avatarInputEl.value?.click();
}

async function uploadAvatar(event) {
  const file = event.target.files?.[0];
  if (!file) {
    return;
  }

  profileError.value = '';
  profileInfo.value = '';
  if (!uploadsEnabled.value) {
    profileError.value = '当前站点未启用文件存储，无法上传头像';
    event.target.value = '';
    return;
  }

  avatarUploading.value = true;
  try {
    const smallFile = await shrinkImageFile(file, { maxSize: 512 });
    const upload = await api.uploadFile(smallFile, { purpose: 'avatar' });
    const avatarKey = upload?.file?.key;
    if (!avatarKey) {
      throw new Error('头像上传失败，请重试');
    }
    const payload = await api.updateProfile({
      displayName: profileForm.displayName.trim() || session.value?.displayName || '',
      avatarKey
    });
    if (payload?.session) {
      store.setSession(payload.session);
    }
    profileInfo.value = '头像已更新';
  } catch (currentError) {
    profileError.value = currentError?.message || '头像上传失败，请稍后重试';
  } finally {
    avatarUploading.value = false;
    event.target.value = '';
  }
}

async function saveProfile() {
  profileError.value = '';
  profileInfo.value = '';
  const displayName = profileForm.displayName.trim();
  if (!displayName) {
    profileError.value = '请输入显示名称';
    return;
  }

  profileSaving.value = true;
  try {
    const payload = await api.updateProfile({ displayName });
    if (payload?.session) {
      store.setSession(payload.session);
      profileForm.displayName = payload.session.displayName || displayName;
    }
    profileInfo.value = '资料已保存';
  } catch (currentError) {
    profileError.value = currentError?.message || '保存失败，请稍后重试';
  } finally {
    profileSaving.value = false;
  }
}

async function changePassword() {
  passwordError.value = '';
  passwordInfo.value = '';
  if (!passwordForm.currentPassword || !passwordForm.newPassword) {
    passwordError.value = '请填写当前密码和新密码';
    return;
  }
  if (passwordForm.newPassword.length < 6 || passwordForm.newPassword.length > 128) {
    passwordError.value = '新密码长度需为 6-128 个字符';
    return;
  }

  passwordSaving.value = true;
  try {
    await api.changePassword({
      currentPassword: passwordForm.currentPassword,
      newPassword: passwordForm.newPassword
    });
    passwordForm.currentPassword = '';
    passwordForm.newPassword = '';
    passwordInfo.value = '密码已更新';
  } catch (currentError) {
    passwordError.value = currentError?.message || '密码更新失败，请稍后重试';
  } finally {
    passwordSaving.value = false;
  }
}
</script>

<template>
	<div class="settings-page">
		<div class="settings-shell">
			<header class="settings-header">
				<div class="settings-header__main">
					<UiButton variant="ghost" size="sm" @click="router.push('/')">
						<svg viewBox="0 0 24 24" aria-hidden="true">
							<path
								d="M15 6l-6 6 6 6"
								fill="none"
								stroke="currentColor"
								stroke-width="1.8"
								stroke-linecap="round"
								stroke-linejoin="round"
							/>
						</svg>
						返回聊天
					</UiButton>
					<div class="settings-header__text">
						<h1 class="settings-title">个人设置</h1>
						<p class="settings-subtitle">管理外观、通知、个人资料与登录密码。</p>
					</div>
				</div>
				<UiButton
					v-if="showAdminEntry"
					variant="secondary"
					size="sm"
					@click="router.push('/admin')"
				>
					管理后台
				</UiButton>
			</header>

			<section class="settings-section" aria-labelledby="settings-theme-title">
				<div class="settings-section__head">
					<h2 id="settings-theme-title" class="settings-section__title">外观</h2>
					<p class="settings-section__desc">选择界面主题，跟随系统或固定为浅色 / 深色。</p>
				</div>
				<div class="theme-options" role="group" aria-label="主题模式">
					<button
						v-for="item in THEME_MODES"
						:key="item.value"
						type="button"
						class="theme-option"
						:class="{ 'theme-option--active': themeMode === item.value }"
						:aria-pressed="themeMode === item.value ? 'true' : 'false'"
						@click="chooseTheme(item.value)"
					>
						<span class="theme-option__top">
							<strong class="theme-option__label">{{ item.label }}</strong>
							<svg
								v-if="themeMode === item.value"
								class="theme-option__check"
								viewBox="0 0 24 24"
								aria-hidden="true"
							>
								<path
									d="M5 12.5l4.5 4.5L19 7.5"
									fill="none"
									stroke="currentColor"
									stroke-width="2"
									stroke-linecap="round"
									stroke-linejoin="round"
								/>
							</svg>
						</span>
						<span
							class="theme-option__preview"
							:class="`theme-option__preview--${item.value}`"
							aria-hidden="true"
						>
							<span class="theme-option__preview-side"></span>
							<span class="theme-option__preview-main">
								<i></i>
								<i></i>
								<i></i>
							</span>
						</span>
						<span class="theme-option__desc">{{ item.description }}</span>
					</button>
				</div>
			</section>

			<section class="settings-section" aria-labelledby="settings-notify-title">
				<div class="settings-section__head">
					<h2 id="settings-notify-title" class="settings-section__title">通知</h2>
					<p class="settings-section__desc">
						控制新消息提醒方式；浏览器提醒设置仅保存在当前浏览器，推送内容偏好保存在账号中。
					</p>
				</div>

				<div class="setting-rows">
					<div class="setting-row">
						<div class="setting-row__text">
							<strong class="setting-row__title">桌面通知</strong>
							<p class="setting-row__desc">新消息到达时在系统桌面弹出通知，首次开启需授权。</p>
							<span
								class="setting-hint"
								:class="`setting-hint--${desktopStatus.tone}`"
								role="status"
							>
								{{ desktopStatus.text }}
							</span>
						</div>
						<label class="setting-switch" :class="{ 'setting-switch--on': desktopOn }">
							<input
								type="checkbox"
								aria-label="桌面通知"
								:checked="desktopOn"
								:disabled="desktopSwitchDisabled"
								@change="toggleDesktop"
							/>
							<span class="setting-switch__thumb" aria-hidden="true"></span>
						</label>
					</div>

					<div class="setting-row">
						<div class="setting-row__text">
							<strong class="setting-row__title">提示音</strong>
							<p class="setting-row__desc">收到新消息时播放提示音。</p>
						</div>
						<label class="setting-switch" :class="{ 'setting-switch--on': soundEnabled }">
							<input
								type="checkbox"
								aria-label="提示音"
								:checked="soundEnabled"
								@change="toggleSound"
							/>
							<span class="setting-switch__thumb" aria-hidden="true"></span>
						</label>
					</div>

					<div class="setting-row">
						<div class="setting-row__text">
							<strong class="setting-row__title">推送通知显示消息内容</strong>
							<p class="setting-row__desc">
								仅对自己生效，适用于 ntfy / UnifiedPush 推送订阅。关闭后，推送到你设备的通知只显示“你有一条新消息”，不显示消息内容。
							</p>
							<span
								v-if="pushPreviewError"
								class="setting-hint setting-hint--danger"
								role="alert"
							>
								{{ pushPreviewError }}
							</span>
							<span
								v-else-if="pushPreviewInfo"
								class="setting-hint setting-hint--on"
								role="status"
							>
								{{ pushPreviewInfo }}
							</span>
						</div>
						<label class="setting-switch" :class="{ 'setting-switch--on': pushPreview }">
							<input
								type="checkbox"
								aria-label="推送通知显示消息内容"
								:checked="pushPreview"
								:disabled="pushPreviewSaving"
								@change="togglePushPreview"
							/>
							<span class="setting-switch__thumb" aria-hidden="true"></span>
						</label>
					</div>
				</div>

				<p class="settings-note">
					网页通知仅在 BilinChat 于浏览器标签页中打开时生效，关闭页面后将无法收到桌面提醒。
				</p>
			</section>

			<section class="settings-section" aria-labelledby="settings-profile-title">
				<div class="settings-section__head">
					<h2 id="settings-profile-title" class="settings-section__title">个人资料</h2>
					<p class="settings-section__desc">更新头像与在聊天中展示的显示名称。</p>
				</div>

				<div class="profile-block">
					<UiAvatar
						:src="session?.avatarUrl || ''"
						:fallback="session?.displayName || session?.username || '?'"
						size="xl"
					/>
					<div class="profile-block__info">
						<strong class="profile-block__name">{{ session?.displayName || '未设置名称' }}</strong>
						<span v-if="session?.username" class="muted">@{{ session.username }}</span>
						<div class="inline-actions profile-block__actions">
							<input
								id="settings-avatar-input"
								ref="avatarInputEl"
								class="hidden-input"
								type="file"
								accept="image/*"
								:disabled="!uploadsEnabled || avatarUploading"
								@change="uploadAvatar"
							/>
							<UiButton
								variant="secondary"
								size="sm"
								:disabled="!uploadsEnabled || avatarUploading"
								@click="openAvatarPicker"
							>
								{{ avatarUploading ? '上传中…' : '更换头像' }}
							</UiButton>
							<span v-if="uploadsEnabled" class="profile-block__hint">
								支持 JPG / PNG / WebP，自动压缩至 512px 内
							</span>
							<span v-else class="profile-block__hint profile-block__hint--warn">
								当前站点未启用文件存储，暂不支持上传头像
							</span>
						</div>
					</div>
				</div>

				<form class="profile-form" novalidate @submit.prevent="saveProfile">
					<label class="field">
						<span>显示名称</span>
						<input
							v-model.trim="profileForm.displayName"
							name="displayName"
							autocomplete="nickname"
							required
							:disabled="profileSaving || avatarUploading"
							placeholder="输入显示名称"
						/>
					</label>
					<div class="form-actions">
						<UiButton type="submit" :disabled="profileSaving || avatarUploading">
							{{ profileSaving ? '保存中…' : '保存资料' }}
						</UiButton>
					</div>
				</form>

				<p v-if="profileInfo" class="settings-info" role="status">{{ profileInfo }}</p>
				<p v-if="profileError" class="error-text" role="alert">{{ profileError }}</p>
			</section>

			<section class="settings-section" aria-labelledby="settings-security-title">
				<div class="settings-section__head">
					<h2 id="settings-security-title" class="settings-section__title">安全设置</h2>
					<p class="settings-section__desc">定期更新登录密码，有助于保护账号安全。</p>
				</div>

				<form class="settings-form" novalidate @submit.prevent="changePassword">
					<div class="settings-form-grid">
						<label class="field">
							<span>当前密码</span>
							<input
								v-model="passwordForm.currentPassword"
								name="current-password"
								type="password"
								autocomplete="current-password"
								required
								:disabled="passwordSaving"
								placeholder="输入当前密码"
							/>
						</label>
						<label class="field">
							<span>新密码</span>
							<input
								v-model="passwordForm.newPassword"
								name="new-password"
								type="password"
								autocomplete="new-password"
								required
								minlength="6"
								maxlength="128"
								:disabled="passwordSaving"
								placeholder="输入新密码（6-128 位）"
							/>
						</label>
					</div>
					<div class="form-actions">
						<UiButton type="submit" :disabled="passwordSaving">
							{{ passwordSaving ? '更新中…' : '更新密码' }}
						</UiButton>
					</div>
				</form>

				<p v-if="passwordInfo" class="settings-info" role="status">{{ passwordInfo }}</p>
				<p v-if="passwordError" class="error-text" role="alert">{{ passwordError }}</p>
			</section>

			<section class="settings-section" aria-labelledby="settings-cache-title">
				<div class="settings-section__head">
					<h2 id="settings-cache-title" class="settings-section__title">本地缓存与聊天记录</h2>
					<p class="settings-section__desc">
						管理保存在当前浏览器中的聊天记录与媒体缓存，可按类型、时间和会话清理。
					</p>
				</div>

				<div class="cache-stats" role="status">
					<span class="cache-stat">
						<strong>{{ localCacheStats.messages }}</strong>
						<span>本地缓存的聊天记录（条）</span>
					</span>
					<span class="cache-stat">
						<strong>{{ localCacheStats.autoMediaCount }}</strong>
						<span>自动缓存图片/音频（{{ formatCacheBytes(localCacheStats.autoMediaBytes) }}）</span>
					</span>
					<span class="cache-stat">
						<strong>{{ localCacheStats.manualMediaCount }}</strong>
						<span>已下载媒体（{{ formatCacheBytes(localCacheStats.manualMediaBytes) }}）</span>
					</span>
					<UiButton
						variant="ghost"
						size="sm"
						:disabled="localCacheStats.loading"
						@click="refreshLocalCacheOverview({ reloadRooms: true })"
					>
						{{ localCacheStats.loading ? '刷新中…' : '刷新' }}
					</UiButton>
				</div>

				<div class="cache-field-group">
					<span class="cache-field-label">清理内容</span>
					<div class="cache-checks">
						<label
							v-for="item in LOCAL_CACHE_CONTENT_OPTIONS"
							:key="item.value"
							class="cache-check"
						>
							<input
								v-model="localCacheTypes[item.value]"
								type="checkbox"
								:disabled="localCacheClearing"
							/>
							<span>
								<strong>{{ item.label }}</strong>
								<small>{{ item.description }}</small>
							</span>
						</label>
					</div>
				</div>

				<div class="cache-controls">
					<label class="field cache-time-field">
						<span>时间范围</span>
						<select v-model="localCacheRange" :disabled="localCacheClearing">
							<option
								v-for="item in LOCAL_CACHE_RANGE_OPTIONS"
								:key="item.value"
								:value="item.value"
							>
								{{ item.label }}
							</option>
						</select>
					</label>
					<label v-if="localCacheRange === 'custom'" class="field cache-time-field">
						<span>清理此日期之前的数据</span>
						<input v-model="localCacheCustomDate" type="date" :disabled="localCacheClearing" />
					</label>
				</div>

				<div class="cache-rooms">
					<div class="cache-rooms__head">
						<span class="cache-field-label">
							适用会话（已选 {{ selectedCacheRooms.length }}/{{ localCacheRooms.length }}）
						</span>
						<UiButton
							variant="ghost"
							size="sm"
							:disabled="localCacheClearing || !localCacheRooms.length"
							@click="toggleAllCacheRooms"
						>
							{{ localCacheAllSelected ? '取消全选' : '全选' }}
						</UiButton>
					</div>
					<p v-if="localCacheRoomsLoading" class="muted">正在加载会话列表…</p>
					<p v-else-if="!localCacheRooms.length" class="muted">暂无可选会话</p>
					<div v-else class="cache-room-list">
						<label v-for="room in localCacheRooms" :key="room.key" class="cache-room">
							<input
								v-model="selectedCacheRooms"
								type="checkbox"
								:value="room.key"
								:disabled="localCacheClearing"
							/>
							<span class="cache-room__name" :title="room.name">{{ room.name }}</span>
							<span class="cache-room__kind">{{ room.kindLabel }}</span>
						</label>
					</div>
				</div>

				<p class="settings-note">
					“全部时间”会清空所选类型与所选会话的全部本地缓存；选择其他时间范围时，只清理该时间之前的数据。清除后再次打开会话会从服务器重新加载。
				</p>

				<div class="form-actions">
					<UiButton
						variant="destructive"
						:disabled="localCacheClearing"
						@click="clearSelectedLocalCache"
					>
						{{ localCacheClearing ? '清理中…' : '清除所选缓存' }}
					</UiButton>
				</div>

				<p v-if="localCacheInfo" class="settings-info" role="status">{{ localCacheInfo }}</p>
				<p v-if="localCacheError" class="error-text" role="alert">{{ localCacheError }}</p>
			</section>
		</div>
	</div>
</template>
