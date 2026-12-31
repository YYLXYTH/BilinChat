<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import MemberBadges from './MemberBadges.vue';
import UiAvatar from '../ui/Avatar.vue';
import { copyText, downloadFile } from '../../utils/media.js';
import { replyQuotePreviewText } from '../../utils/quoteRecall.js';

const props = defineProps({
  roomKey: {
    type: String,
    default: ''
  },
  roomId: {
    type: Number,
    default: 0
  },
  roomKind: {
    type: String,
    default: 'public'
  },
  messages: {
    type: Array,
    default: () => []
  },
  members: {
    type: Array,
    default: () => []
  },
  ownUserId: {
    type: Number,
    default: 0
  },
  canModerate: {
    type: Boolean,
    default: false
  },
  highlightMessageId: {
    type: Number,
    default: 0
  },
  loading: {
    type: Boolean,
    default: false
  },
  loadingOlder: {
    type: Boolean,
    default: false
  },
  loadOlderError: {
    type: String,
    default: ''
  },
  hasMoreOlder: {
    type: Boolean,
    default: false
  },
  selectionResetKey: {
    type: Number,
    default: 0
  }
});

const emit = defineEmits([
  'load-older',
  'retry',
  'discard',
  'read',
  'at-bottom',
  'toast',
  'open-image',
  'reply',
  'forward',
  'recall',
  'edit',
  'jump-message'
]);

const AT_BOTTOM_THRESHOLD = 120;
const GROUP_GAP_MS = 5 * 60 * 1000;
const READ_SETTLE_MS = 350;
const MENTION_PATTERN = /@全体成员|@[^\s@，。！？、,!?：:；;（）()]+/g;

const scrollerEl = ref(null);
const nearBottom = ref(true);
const failedImages = ref({});
const activeHighlightId = ref(0);

const contextMenuEl = ref(null);
const contextMenu = ref(null);
const selectionMode = ref(false);
const selectedIds = ref([]);
const forwardDetail = ref(null);

let restoreScroll = null;
let prevFirstServerId = 0;
let prevLastKey = '';
let readTimer = null;
let highlightTimer = null;
let contextMenuTrigger = null;
let audioObserver = null;
const audioPrefetchedUrls = new Set();
const observedAudioNodes = new WeakSet();

// Announce only the latest message to assistive tech; the message history
// itself must not be a live region (it would re-announce on every prepend).
const liveAnnouncement = computed(() => {
  const list = props.messages;
  if (!list.length) {
    return '';
  }
  const last = list[list.length - 1];
  const sender = last?.sender?.displayName || last?.sender?.username || '成员';
  const text = String(last?.content || '').trim() || (last?.attachment ? '发送了一个附件' : '');
  return text ? `新消息，${sender}：${text.slice(0, 80)}` : '';
});

const memberById = computed(() => {
  const map = new Map();
  for (const member of props.members) {
    map.set(Number(member.id), member);
  }
  return map;
});

const selectedSet = computed(() => new Set(selectedIds.value));

function isNumericId(id) {
  return typeof id === 'number' && Number.isFinite(id);
}

function isOwnMessage(message) {
  const senderId = Number(message?.sender?.id || 0);
  return senderId > 0 && senderId === Number(props.ownUserId || 0);
}

function roleOf(message) {
  if (props.roomKind === 'dm') {
    return '';
  }
  return memberById.value.get(Number(message?.sender?.id))?.role || '';
}

function titleOf(message) {
  if (props.roomKind === 'dm') {
    return '';
  }
  return message?.sender?.title || memberById.value.get(Number(message?.sender?.id))?.title || '';
}

function levelOf(message) {
  if (props.roomKind === 'dm') {
    return 0;
  }
  return Number(message?.sender?.level || memberById.value.get(Number(message?.sender?.id))?.level || 0);
}

function contentSegments(content) {
  const text = String(content || '');
  if (!text) {
    return [];
  }
  const segments = [];
  let lastIndex = 0;
  for (const match of text.matchAll(MENTION_PATTERN)) {
    const index = match.index ?? 0;
    if (index > lastIndex) {
      segments.push({ type: 'text', text: text.slice(lastIndex, index) });
    }
    const token = match[0];
    segments.push({
      type: token === '@全体成员' ? 'mention-all' : 'mention',
      text: token
    });
    lastIndex = index + token.length;
  }
  if (lastIndex < text.length) {
    segments.push({ type: 'text', text: text.slice(lastIndex) });
  }
  return segments.length ? segments : [{ type: 'text', text }];
}

function attachmentKey(message) {
  const attachment = message?.attachment || {};
  return `${message?.id ?? ''}:${attachment.key || attachment.url || ''}`;
}

function isImageType(attachment) {
  return String(attachment?.type || '')
    .toLowerCase()
    .startsWith('image/');
}

function isImageAttachment(attachment) {
  return Boolean(attachment?.url && isImageType(attachment));
}

function isAudioType(attachment) {
  return String(attachment?.type || '')
    .toLowerCase()
    .startsWith('audio/');
}

function audioPrefetchUrl(message) {
  const attachment = message?.attachment;
  if (!attachment?.url || !isAudioType(attachment)) {
    return '';
  }
  return attachment.url;
}

function hasBrokenImage(message) {
  return Boolean(failedImages.value[attachmentKey(message)]);
}

function markImageBroken(message) {
  failedImages.value = {
    ...failedImages.value,
    [attachmentKey(message)]: true
  };
}

function validDate(value) {
  const date = value ? new Date(value) : null;
  if (!date || Number.isNaN(date.getTime())) {
    return null;
  }
  return date;
}

function pad(value) {
  return String(value).padStart(2, '0');
}

function formatTime(value) {
  const date = validDate(value);
  if (!date) {
    return '';
  }
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function formatFullTime(value) {
  const date = validDate(value);
  if (!date) {
    return '';
  }
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function dayStart(date) {
  return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
}

function dayKey(value) {
  const date = validDate(value);
  if (!date) {
    return 'unknown';
  }
  return `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`;
}

function formatDateLabel(value) {
  const date = validDate(value);
  if (!date) {
    return '';
  }
  const now = new Date();
  const diffDays = Math.round((dayStart(now) - dayStart(date)) / 86400000);
  if (diffDays === 0) {
    return '今天';
  }
  if (diffDays === 1) {
    return '昨天';
  }
  if (date.getFullYear() === now.getFullYear()) {
    return `${date.getMonth() + 1}月${date.getDate()}日`;
  }
  return `${date.getFullYear()}年${date.getMonth() + 1}月${date.getDate()}日`;
}

function formatBytes(size) {
  const bytes = Number(size || 0);
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '';
  }
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(bytes < 10240 ? 1 : 0)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
  }
  return `${(bytes / 1024 / 1024 / 1024).toFixed(2)} GB`;
}

function formatAttachmentMeta(attachment) {
  if (!attachment) {
    return '';
  }
  const type = String(attachment.type || '');
  let typeLabel = '';
  if (type.includes('/')) {
    typeLabel = type.split('/')[1].split('+')[0].toUpperCase().slice(0, 10);
  } else {
    const name = String(attachment.name || '');
    const dot = name.lastIndexOf('.');
    typeLabel = dot > 0 ? name.slice(dot + 1).toUpperCase().slice(0, 8) : '';
  }
  return [typeLabel, formatBytes(attachment.size)].filter(Boolean).join(' · ');
}

function imageStyle(attachment) {
  const width = Number(attachment?.width || 0);
  const height = Number(attachment?.height || 0);
  if (!(width > 0 && height > 0)) {
    return {};
  }
  const scale = Math.min(1, 280 / width, 280 / height);
  return {
    width: `${Math.max(1, Math.round(width * scale))}px`,
    height: `${Math.max(1, Math.round(height * scale))}px`,
    aspectRatio: `${width} / ${height}`
  };
}

function renderAsImage(message) {
  return isImageAttachment(message?.attachment) && !hasBrokenImage(message);
}

/* ------------------------------------------------------------------
   Quote / forward previews
   ------------------------------------------------------------------ */
function attachmentSummaryLabel(attachment) {
  if (!attachment) {
    return '';
  }
  const kind = isImageType(attachment) ? '[图片]' : '[文件]';
  return `${kind} ${attachment.name || ''}`.trim();
}

function replyQuoteText(quote) {
  if (quote?.recalled) {
    return replyQuotePreviewText(quote);
  }
  const content = String(quote?.content || '').trim();
  const attachmentLabel = attachmentSummaryLabel(quote?.attachment);
  if (content && attachmentLabel) {
    return `${content} ${attachmentLabel}`;
  }
  return content || attachmentLabel || '（空消息）';
}

function forwardItemText(item) {
  const content = String(item?.content || '').trim();
  const attachmentLabel = attachmentSummaryLabel(item?.attachment);
  if (content && attachmentLabel) {
    return `${content} ${attachmentLabel}`;
  }
  return content || attachmentLabel || '（空消息）';
}

function quoteJumpTitle(quote) {
  if (quote?.recalled) {
    return '原消息已被撤回';
  }
  const channelId = Number(quote?.channelId || 0);
  if (channelId && props.roomId && channelId !== Number(props.roomId)) {
    return '原消息位于其他会话';
  }
  return '点击跳转到原消息';
}

function handleQuoteClick(quote) {
  if (quote?.recalled) {
    return;
  }
  if (selectionMode.value) {
    return;
  }
  const messageId = Number(quote?.messageId || 0);
  if (!messageId) {
    return;
  }
  const channelId = Number(quote?.channelId || 0);
  if (channelId && props.roomId && channelId !== Number(props.roomId)) {
    emit('toast', '原消息位于其他会话，无法跳转');
    return;
  }
  emit('jump-message', messageId);
}

function openForwardDetail(quote) {
  if (!quote || quote.kind !== 'forward') {
    return;
  }
  forwardDetail.value = quote;
}

/* ------------------------------------------------------------------
   Context menu
   ------------------------------------------------------------------ */
function hasCopyText(message) {
  return Boolean(String(message?.content || '').trim());
}

function hasSaveAttachment(message) {
  return Boolean(message?.attachment?.url);
}

function canActOnMessage(message) {
  return Boolean(isNumericId(message?.id) && !message?.pending && !message?.failed);
}

function openContextMenu(event, message, anchorEl = null) {
  if (!message || selectionMode.value) {
    return;
  }
  let x = Number(event?.clientX || 0);
  let y = Number(event?.clientY || 0);
  const trigger =
    anchorEl ||
    (event?.currentTarget instanceof HTMLElement ? event.currentTarget : null) ||
    (event?.target instanceof HTMLElement ? event.target.closest('.msg-row') : null);
  // Keyboard invocation has no pointer coordinates: anchor to the row.
  if (!x && !y && trigger?.getBoundingClientRect) {
    const rect = trigger.getBoundingClientRect();
    x = rect.left + 24;
    y = rect.bottom - 4;
  }
  contextMenuTrigger =
    trigger || (document.activeElement instanceof HTMLElement ? document.activeElement : null);
  contextMenu.value = { x, y, message };
  nextTick(() => {
    const el = contextMenuEl.value;
    if (!el || !contextMenu.value) {
      return;
    }
    const rect = el.getBoundingClientRect();
    const margin = 8;
    const maxX = Math.max(margin, window.innerWidth - rect.width - margin);
    const maxY = Math.max(margin, window.innerHeight - rect.height - margin);
    contextMenu.value = {
      ...contextMenu.value,
      x: Math.min(Math.max(margin, x), maxX),
      y: Math.min(Math.max(margin, y), maxY)
    };
    // Move focus into the menu so keyboard users can pick an action.
    const firstItem = el.querySelector('[role="menuitem"]:not(:disabled)');
    firstItem?.focus({ preventScroll: true });
  });
}

function closeContextMenu() {
  if (!contextMenu.value) {
    return;
  }
  const menuEl = contextMenuEl.value;
  const active = document.activeElement;
  const shouldRestore =
    contextMenuTrigger &&
    contextMenuTrigger.isConnected &&
    (!active || active === document.body || Boolean(menuEl && menuEl.contains(active)));
  contextMenu.value = null;
  if (shouldRestore) {
    contextMenuTrigger.focus?.({ preventScroll: true });
  }
  contextMenuTrigger = null;
}

function handleContextMenuKeydown(event) {
  const el = contextMenuEl.value;
  if (!el) {
    return;
  }
  const items = Array.from(el.querySelectorAll('[role="menuitem"]:not(:disabled)'));
  if (!items.length) {
    return;
  }
  const current = items.indexOf(document.activeElement);
  let next = -1;
  if (event.key === 'ArrowDown') {
    next = (current + 1) % items.length;
  } else if (event.key === 'ArrowUp') {
    next = (current - 1 + items.length) % items.length;
  } else if (event.key === 'Home') {
    next = 0;
  } else if (event.key === 'End') {
    next = items.length - 1;
  } else if (event.key === 'Tab') {
    closeContextMenu();
    return;
  } else {
    return;
  }
  event.preventDefault();
  event.stopPropagation();
  items[next]?.focus({ preventScroll: true });
}

function handleRowKeydown(event, message) {
  const isMenuKey =
    event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10');
  if (isMenuKey) {
    if (selectionMode.value) {
      return;
    }
    event.preventDefault();
    event.stopPropagation();
    openContextMenu({ clientX: 0, clientY: 0 }, message, event.currentTarget);
    return;
  }
  // Only react to Enter/Space when the row itself has focus, never when the
  // event bubbled up from an inner button, link, checkbox or input.
  if (event.target !== event.currentTarget) {
    return;
  }
  if (event.key !== 'Enter' && event.key !== ' ' && event.key !== 'Spacebar') {
    return;
  }
  event.preventDefault();
  event.stopPropagation();
  if (selectionMode.value) {
    if (isNumericId(message?.id)) {
      toggleSelect(message);
    }
    return;
  }
  openContextMenu({ clientX: 0, clientY: 0 }, message, event.currentTarget);
}

function rowAriaLabel(message, own) {
  const sender = own
    ? '我'
    : message?.sender?.displayName || message?.sender?.username || '成员';
  const content = String(message?.content || '').trim();
  const attachment = message?.attachment ? attachmentSummaryLabel(message.attachment) : '';
  const body = [content, attachment].filter(Boolean).join(' ') || '空消息';
  const preview = body.length > 160 ? `${body.slice(0, 159)}…` : body;
  const time = formatTime(message?.createdAt);
  const state = message?.failed ? '，发送失败' : message?.pending ? '，发送中' : '';
  return `${sender}${time ? ` ${time}` : ''}：${preview}${state}`;
}

async function copyMessage(message) {
  closeContextMenu();
  const ok = await copyText(message?.content || '');
  emit('toast', ok ? '已复制消息内容' : '复制失败，请手动选择文本复制');
}

async function saveMessageAttachment(message) {
  closeContextMenu();
  const attachment = message?.attachment;
  if (!attachment?.url) {
    return;
  }
  const ok = await downloadFile(attachment.url, attachment.name || '附件');
  emit('toast', ok ? `已开始下载：${attachment.name || '附件'}` : '下载失败，请稍后重试');
}

function forwardMessage(message) {
  closeContextMenu();
  if (!canActOnMessage(message)) {
    emit('toast', '该消息尚未发送完成，无法转发');
    return;
  }
  emit('forward', { messages: [message], mode: 'single' });
}

function replyMessage(message) {
  closeContextMenu();
  if (!canActOnMessage(message)) {
    emit('toast', '该消息尚未发送完成，无法引用');
    return;
  }
  emit('reply', message);
}

function canRecallMessage(message) {
  if (!message || !isNumericId(message.id)) {
    return false;
  }
  // 群主 / 管理员可随时撤回任意成员的消息
  if (props.canModerate) {
    return true;
  }
  // 普通成员仅可在发送后 2 分钟内撤回自己的消息
  if (!isOwnMessage(message)) {
    return false;
  }
  const created = new Date(message.createdAt || 0).getTime();
  if (!Number.isFinite(created) || created <= 0) {
    return true;
  }
  return Date.now() - created <= 2 * 60 * 1000;
}

function recallMessage(message) {
  if (!message || !isNumericId(message.id)) {
    return;
  }
  contextMenu.value = null;
  emit('recall', message);
}

function canEditMessage(message) {
  if (!message || !isNumericId(message.id) || !message.content) {
    return false;
  }
  if (props.canModerate) return true;
  if (!isOwnMessage(message)) return false;
  const created = new Date(message.createdAt || 0).getTime();
  if (!Number.isFinite(created) || created <= 0) return true;
  return Date.now() - created <= 15 * 60 * 1000;
}

function editMessage(message) {
  contextMenu.value = null;
  emit('edit', message);
}

function startMultiSelect(message) {
  closeContextMenu();
  if (!canActOnMessage(message)) {
    emit('toast', '该消息尚未发送完成，无法多选');
    return;
  }
  selectionMode.value = true;
  const id = Number(message.id);
  if (!selectedIds.value.includes(id)) {
    selectedIds.value = [...selectedIds.value, id];
  }
}

/* ------------------------------------------------------------------
   Multi-select
   ------------------------------------------------------------------ */
function exitSelection() {
  selectionMode.value = false;
  selectedIds.value = [];
}

function toggleSelect(message) {
  const id = Number(message?.id);
  if (!isNumericId(message?.id) || id <= 0) {
    return;
  }
  if (selectedIds.value.includes(id)) {
    selectedIds.value = selectedIds.value.filter((item) => item !== id);
  } else {
    selectedIds.value = [...selectedIds.value, id];
  }
}

function handleRowClick(message) {
  if (!selectionMode.value) {
    return;
  }
  toggleSelect(message);
}

function forwardSelected() {
  const ids = new Set(selectedIds.value);
  const selected = props.messages.filter((message) => isNumericId(message?.id) && ids.has(message.id));
  if (!selected.length) {
    return;
  }
  emit('forward', { messages: selected, mode: 'merged' });
}

/* ------------------------------------------------------------------
   Image / file clicks
   ------------------------------------------------------------------ */
function handleImageClick(event, message) {
  if (selectionMode.value) {
    event.preventDefault();
    toggleSelect(message);
    return;
  }
  event.preventDefault();
  emit('open-image', message);
}

async function handleFileClick(event, message) {
  if (selectionMode.value) {
    event.preventDefault();
    toggleSelect(message);
    return;
  }
  event.preventDefault();
  const attachment = message?.attachment;
  if (!attachment?.url) {
    return;
  }
  const ok = await downloadFile(attachment.url, attachment.name || '附件');
  emit('toast', ok ? `已开始下载：${attachment.name || '附件'}` : '下载失败，请稍后重试');
}

function prefetchAudio(url) {
  if (!url || audioPrefetchedUrls.has(url)) {
    return;
  }
  audioPrefetchedUrls.add(url);
  try {
    fetch(url, { credentials: 'include' })
      .then((response) => {
        if (!response?.ok) {
          return null;
        }
        return response.arrayBuffer().catch(() => null);
      })
      .catch(() => {
        // Best-effort background prefetch; failures are ignored.
      });
  } catch {
    // Ignore environments where fetch is unavailable.
  }
}

function initAudioObserver() {
  if (audioObserver || typeof IntersectionObserver === 'undefined') {
    return;
  }
  audioObserver = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) {
          continue;
        }
        const url = entry.target?.dataset?.audioPrefetchUrl || '';
        audioObserver?.unobserve(entry.target);
        if (url) {
          prefetchAudio(url);
        }
      }
    },
    {
      root: scrollerEl.value || null,
      rootMargin: '120px 0px',
      threshold: 0.01
    }
  );
}

function observeAudioRows() {
  initAudioObserver();
  if (!audioObserver) {
    return;
  }
  const root = scrollerEl.value;
  if (!root) {
    return;
  }
  const nodes = root.querySelectorAll('[data-audio-prefetch-url]');
  for (const node of nodes) {
    if (observedAudioNodes.has(node)) {
      continue;
    }
    observedAudioNodes.add(node);
    audioObserver.observe(node);
  }
}

function handleWindowPointerDown(event) {
  if (!contextMenu.value) {
    return;
  }
  const el = contextMenuEl.value;
  if (el?.contains(event.target)) {
    return;
  }
  closeContextMenu();
}

function handleWindowKeydown(event) {
  if (event.key !== 'Escape') {
    return;
  }
  if (forwardDetail.value) {
    forwardDetail.value = null;
    return;
  }
  if (contextMenu.value) {
    closeContextMenu();
    return;
  }
  if (
    selectionMode.value &&
    !document.querySelector('.image-viewer, .modal-backdrop, .forward-picker-backdrop')
  ) {
    exitSelection();
  }
}

function handleWindowScroll() {
  if (contextMenu.value) {
    closeContextMenu();
  }
}

function handleWindowResize() {
  if (contextMenu.value) {
    closeContextMenu();
  }
}

const rows = computed(() => {
  const result = [];
  let prevDay = '';
  let prevSenderId = null;
  let prevCreatedAt = 0;

  for (const message of props.messages) {
    const created = validDate(message?.createdAt);
    const createdTime = created ? created.getTime() : 0;
    const currentDay = dayKey(message?.createdAt);

    if (currentDay !== prevDay) {
      result.push({
        type: 'date',
        key: `date-${currentDay}-${message?.id ?? result.length}`,
        label: formatDateLabel(message?.createdAt)
      });
      prevDay = currentDay;
      prevSenderId = null;
      prevCreatedAt = 0;
    }

    const senderId = Number(message?.sender?.id || 0);
    const first =
      senderId !== prevSenderId ||
      !created ||
      prevCreatedAt === 0 ||
      createdTime - prevCreatedAt > GROUP_GAP_MS ||
      createdTime < prevCreatedAt;

    result.push({
      type: 'message',
      key: String(message?.id ?? `row-${result.length}`),
      message,
      own: isOwnMessage(message),
      first
    });

    prevSenderId = senderId;
    prevCreatedAt = createdTime;
  }

  return result;
});

const firstServerId = computed(() => {
  for (const message of props.messages) {
    if (isNumericId(message?.id)) {
      return message.id;
    }
  }
  return 0;
});

const lastKey = computed(() => {
  const total = props.messages.length;
  if (!total) {
    return '';
  }
  const last = props.messages[total - 1];
  return `${last?.id ?? ''}|${last?.pending ? 'p' : '0'}|${last?.failed ? 'f' : '0'}`;
});

function isAtBottom() {
  const el = scrollerEl.value;
  if (!el) {
    return true;
  }
  return el.scrollHeight - el.scrollTop - el.clientHeight <= AT_BOTTOM_THRESHOLD;
}

function setNearBottom(value) {
  if (nearBottom.value !== value) {
    nearBottom.value = value;
    emit('at-bottom', value);
  }
}

function clearReadTimer() {
  if (readTimer) {
    clearTimeout(readTimer);
    readTimer = null;
  }
}

function scheduleReadEmit() {
  if (readTimer) {
    return;
  }
  readTimer = setTimeout(() => {
    readTimer = null;
    if (!nearBottom.value || props.highlightMessageId > 0) {
      return;
    }
    if (typeof document !== 'undefined' && document.visibilityState === 'hidden') {
      return;
    }
    const latest = props.messages.reduce(
      (max, message) => (isNumericId(message?.id) ? Math.max(max, message.id) : max),
      0
    );
    if (latest > 0) {
      emit('read', latest);
    }
  }, READ_SETTLE_MS);
}

function scrollToBottom() {
  nextTick(() => {
    const el = scrollerEl.value;
    if (!el) {
      return;
    }
    el.scrollTop = el.scrollHeight;
    setNearBottom(true);
    scheduleReadEmit();
  });
}

function scrollToMessageId(targetId) {
  const el = scrollerEl.value;
  if (!el || !targetId) {
    return false;
  }
  const node = el.querySelector(`[data-msg-id="${targetId}"]`);
  if (!node) {
    return false;
  }
  const reduceMotion =
    typeof window !== 'undefined' &&
    typeof window.matchMedia === 'function' &&
    window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  node.scrollIntoView({ behavior: reduceMotion ? 'auto' : 'smooth', block: 'center' });
  activeHighlightId.value = Number(targetId);
  if (highlightTimer) {
    clearTimeout(highlightTimer);
  }
  highlightTimer = setTimeout(() => {
    activeHighlightId.value = 0;
    highlightTimer = null;
  }, 2800);
  setNearBottom(isAtBottom());
  return true;
}

function handleScroll() {
  if (contextMenu.value) {
    closeContextMenu();
  }
  const bottom = isAtBottom();
  setNearBottom(bottom);
  if (bottom) {
    scheduleReadEmit();
  }
}

function handleLoadOlder() {
  if (props.loadingOlder || !props.hasMoreOlder) {
    return;
  }
  const el = scrollerEl.value;
  if (el) {
    restoreScroll = { height: el.scrollHeight, top: el.scrollTop };
  }
  emit('load-older');
}

function handleVisibilityChange() {
  if (document.visibilityState !== 'visible') {
    clearReadTimer();
    return;
  }
  const bottom = isAtBottom();
  setNearBottom(bottom);
  if (bottom) {
    scheduleReadEmit();
  }
}

function handleWindowFocus() {
  const bottom = isAtBottom();
  setNearBottom(bottom);
  if (bottom) {
    scheduleReadEmit();
  }
}

watch(
  () => props.highlightMessageId,
  (targetId, previousId) => {
    if (!targetId || targetId === previousId) {
      return;
    }
    nextTick(() => {
      if (scrollToMessageId(targetId)) {
        return;
      }
      setTimeout(() => scrollToMessageId(targetId), 120);
    });
  }
);

watch(
  () => props.selectionResetKey,
  () => {
    exitSelection();
  }
);

watch(
  () => props.roomKey,
  () => {
    exitSelection();
    closeContextMenu();
    forwardDetail.value = null;
  }
);

watch(
  rows,
  () => {
    observeAudioRows();
  },
  { flush: 'post' }
);

watch(
  [firstServerId, lastKey, () => props.roomKey, () => props.loadingOlder, () => props.loading],
  async ([firstId, last], [oldFirstId, , oldRoomKey]) => {
    const roomChanged = props.roomKey !== oldRoomKey;
    await nextTick();
    const el = scrollerEl.value;

    if (!el) {
      prevFirstServerId = firstId;
      prevLastKey = last;
      return;
    }

    if (props.highlightMessageId > 0 && !roomChanged) {
      prevFirstServerId = firstId;
      prevLastKey = last;
      return;
    }

    if (roomChanged) {
      restoreScroll = null;
      failedImages.value = {};
      activeHighlightId.value = 0;
      prevFirstServerId = firstId;
      prevLastKey = last;
      scrollToBottom();
      return;
    }

    if (restoreScroll && firstId > 0 && firstId < (oldFirstId || prevFirstServerId)) {
      el.scrollTop = el.scrollHeight - restoreScroll.height + restoreScroll.top;
      restoreScroll = null;
      setNearBottom(isAtBottom());
    } else if (last !== prevLastKey) {
      const lastMessage = props.messages[props.messages.length - 1];
      const ownNew = String(lastMessage?.id ?? '').startsWith('local-');
      if (nearBottom.value || ownNew) {
        el.scrollTop = el.scrollHeight;
        setNearBottom(true);
        scheduleReadEmit();
      } else {
        setNearBottom(false);
      }
    }

    if (!props.loadingOlder) {
      restoreScroll = null;
    }

    prevFirstServerId = firstId;
    prevLastKey = last;
  },
  { flush: 'post' }
);

onMounted(() => {
  document.addEventListener('visibilitychange', handleVisibilityChange);
  window.addEventListener('focus', handleWindowFocus);
  window.addEventListener('pointerdown', handleWindowPointerDown);
  window.addEventListener('keydown', handleWindowKeydown);
  window.addEventListener('resize', handleWindowResize);
  window.addEventListener('scroll', handleWindowScroll, true);
  prevFirstServerId = firstServerId.value;
  prevLastKey = lastKey.value;
  initAudioObserver();
  observeAudioRows();
  emit('at-bottom', true);
  if (props.highlightMessageId > 0) {
    nextTick(() => scrollToMessageId(props.highlightMessageId));
  } else {
    scrollToBottom();
  }
});

onBeforeUnmount(() => {
  clearReadTimer();
  if (highlightTimer) {
    clearTimeout(highlightTimer);
  }
  if (audioObserver) {
    audioObserver.disconnect();
    audioObserver = null;
  }
  document.removeEventListener('visibilitychange', handleVisibilityChange);
  window.removeEventListener('focus', handleWindowFocus);
  window.removeEventListener('pointerdown', handleWindowPointerDown);
  window.removeEventListener('keydown', handleWindowKeydown);
  window.removeEventListener('resize', handleWindowResize);
  window.removeEventListener('scroll', handleWindowScroll, true);
});
</script>

<template>
  <div class="msg-area">
    <div class="sr-only" role="status" aria-live="polite" aria-atomic="true">{{ liveAnnouncement }}</div>
    <div
      ref="scrollerEl"
      class="msg-scroller"
      role="region"
      aria-label="消息记录"
      @scroll.passive="handleScroll"
    >
      <div :key="roomKey" class="msg-inner">
        <div v-if="hasMoreOlder || loadingOlder || loadOlderError" class="msg-top">
          <button
            type="button"
            class="msg-top__btn"
            :disabled="loadingOlder"
            @click="handleLoadOlder"
          >
            {{ loadingOlder ? '正在加载更早的消息…' : '加载更早消息' }}
          </button>
          <p v-if="loadOlderError" class="msg-top__error" role="alert">{{ loadOlderError }}</p>
        </div>

        <div
          v-if="loading && !messages.length"
          class="msg-skel"
          aria-label="正在加载消息"
        >
          <div
            v-for="index in 5"
            :key="index"
            class="msg-skel__row"
            :class="{ 'msg-skel__row--own': index % 3 === 0 }"
            aria-hidden="true"
          >
            <span v-if="index % 3 !== 0" class="msg-skel__avatar"></span>
            <span class="msg-skel__bubble"></span>
          </div>
        </div>

        <div v-else-if="!messages.length" class="msg-state">
          <div class="msg-state__icon" aria-hidden="true">
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H12l-4.2 3.2a.6.6 0 0 1-1-.5V17H6.5A2.5 2.5 0 0 1 4 14.5v-8Z"
                fill="none"
                stroke="currentColor"
                stroke-linejoin="round"
                stroke-width="1.8"
              />
              <path
                d="M8.5 9h7M8.5 12.2h4.5"
                fill="none"
                stroke="currentColor"
                stroke-linecap="round"
                stroke-width="1.8"
              />
            </svg>
          </div>
          <strong>还没有消息</strong>
          <p>发送第一条消息，开始这段对话。</p>
        </div>

        <template v-for="row in rows" v-else :key="row.key">
          <div v-if="row.type === 'date'" class="msg-date">{{ row.label }}</div>

          <article
            v-else
            class="msg-row"
            :class="{
              'msg-row--own': row.own,
              'msg-row--first': row.first,
              'msg-row--pending': row.message.pending,
              'msg-row--failed': row.message.failed,
              'msg-row--highlight': activeHighlightId > 0 && Number(row.message.id) === activeHighlightId,
              'msg-row--selectable': selectionMode,
              'msg-row--selected': selectionMode && selectedSet.has(Number(row.message.id))
            }"
            :role="selectionMode ? 'checkbox' : 'article'"
            :aria-checked="selectionMode ? (selectedSet.has(Number(row.message.id)) ? 'true' : 'false') : undefined"
            :aria-label="rowAriaLabel(row.message, row.own)"
            :aria-haspopup="selectionMode ? undefined : 'menu'"
            :aria-keyshortcuts="selectionMode ? undefined : 'Enter Space'"
            :data-msg-id="isNumericId(row.message.id) ? row.message.id : undefined"
            :tabindex="selectionMode ? -1 : 0"
            @contextmenu.prevent="openContextMenu($event, row.message, $event.currentTarget)"
            @keydown="handleRowKeydown($event, row.message)"
            @click="handleRowClick(row.message)"
          >
            <span v-if="selectionMode" class="msg-select">
              <input
                type="checkbox"
                class="msg-select__box"
                :checked="selectedSet.has(Number(row.message.id))"
                :disabled="!isNumericId(row.message.id)"
                :aria-label="`选择 ${row.message.sender?.displayName || row.message.sender?.username || '消息'}`"
                @click.stop
                @change="toggleSelect(row.message)"
              />
            </span>

            <UiAvatar
              v-if="!row.own"
              class="msg-row__avatar"
              :src="row.message.sender?.avatarUrl"
              :fallback="row.message.sender?.displayName || row.message.sender?.username || '?'"
              size="sm"
            />

            <div class="msg-row__body">
              <div class="msg-row__meta">
                <template v-if="!row.own">
                  <strong>{{ row.message.sender?.displayName || row.message.sender?.username || '成员' }}</strong>
                  <MemberBadges
                    v-if="roomKind !== 'dm'"
                    :role="roleOf(row.message)"
                    :level="levelOf(row.message)"
                    :title="titleOf(row.message)"
                  />
                </template>
                <time :datetime="row.message.createdAt">{{ formatTime(row.message.createdAt) }}</time>
                <span v-if="row.message.editedAt" class="msg-edited-tag">（已编辑）</span>
              </div>

              <div class="msg-row__bubble-line">
                <div
                  class="msg-bubble"
                  :class="{
                    'msg-bubble--own': row.own,
                    'msg-bubble--media': renderAsImage(row.message),
                    'msg-bubble--quoted': Boolean(row.message.quote)
                  }"
                >
                  <template v-if="row.message.quote">
                    <button
                      v-if="row.message.quote.kind === 'reply'"
                      type="button"
                      class="msg-quote"
                      :class="{
                        'msg-quote--own': row.own,
                        'msg-quote--recalled': row.message.quote.recalled
                      }"
                      :disabled="Boolean(row.message.quote.recalled)"
                      :title="quoteJumpTitle(row.message.quote)"
                      @click.stop="handleQuoteClick(row.message.quote)"
                    >
                      <span v-if="!row.message.quote.recalled" class="msg-quote__sender">{{ row.message.quote.senderName || '成员' }}</span>
                      <span class="msg-quote__text">{{ replyQuoteText(row.message.quote) }}</span>
                    </button>

                    <div
                      v-else-if="row.message.quote.kind === 'forward'"
                      class="msg-forward-card"
                      :class="{ 'msg-forward-card--own': row.own }"
                    >
                      <div class="msg-forward-card__title">
                        <svg viewBox="0 0 24 24" aria-hidden="true">
                          <path d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H12l-4.2 3.2a.6.6 0 0 1-1-.5V17H6.5A2.5 2.5 0 0 1 4 14.5v-8Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                          <path d="M8.5 9h7M8.5 12.2h4.5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
                        </svg>
                        <span>{{ row.message.quote.title || '聊天记录' }}</span>
                      </div>
                      <ul v-if="row.message.quote.items?.length" class="msg-forward-card__list">
                        <li
                          v-for="(item, index) in row.message.quote.items.slice(0, 5)"
                          :key="`fwd-prev-${index}`"
                        >
                          <strong>{{ item.senderName || '成员' }}：</strong>{{ forwardItemText(item) }}
                        </li>
                      </ul>
                      <button
                        type="button"
                        class="msg-forward-card__more"
                        @click.stop="openForwardDetail(row.message.quote)"
                      >
                        查看 {{ row.message.quote.items?.length || 0 }} 条聊天记录
                      </button>
                    </div>
                  </template>

                  <p v-if="row.message.content" class="msg-text"><template v-for="(segment, index) in contentSegments(row.message.content)" :key="`seg-${index}`"><span v-if="segment.type !== 'text'" class="msg-mention" :class="{ 'msg-mention--all': segment.type === 'mention-all' }">{{ segment.text }}</span><template v-else>{{ segment.text }}</template></template></p>

                  <template v-if="row.message.attachment">
                    <a
                      v-if="renderAsImage(row.message)"
                      class="msg-image-link"
                      :href="row.message.attachment.url"
                      target="_blank"
                      rel="noreferrer"
                      :title="row.message.attachment.name || '查看原图'"
                      :aria-label="`查看图片：${row.message.attachment.name || '图片附件'}`"
                      @click="handleImageClick($event, row.message)"
                    >
                      <span class="hidden-input">{{ row.message.attachment.name || '图片附件' }}</span>
                      <img
                        class="msg-image"
                        :src="row.message.attachment.url"
                        :alt="row.message.attachment.name || '图片附件'"
                        :width="row.message.attachment.width || undefined"
                        :height="row.message.attachment.height || undefined"
                        :style="imageStyle(row.message.attachment)"
                        loading="lazy"
                        decoding="async"
                        @error="markImageBroken(row.message)"
                      />
                    </a>

                    <a
                      v-else
                      class="msg-file"
                      :href="row.message.attachment.url"
                      :download="row.message.attachment.name || '附件'"
                      rel="noopener"
                      :data-audio-prefetch-url="audioPrefetchUrl(row.message) || undefined"
                      :title="`${row.message.attachment.name || '附件'}（点击下载）`"
                      @click="handleFileClick($event, row.message)"
                    >
                      <span class="msg-file__icon" aria-hidden="true">
                        <svg
                          v-if="isImageAttachment(row.message.attachment)"
                          viewBox="0 0 24 24"
                          aria-hidden="true"
                        >
                          <rect
                            x="3.5"
                            y="5"
                            width="17"
                            height="14"
                            rx="2.5"
                            fill="none"
                            stroke="currentColor"
                            stroke-width="1.8"
                          />
                          <circle cx="9" cy="10" r="1.5" fill="currentColor" />
                          <path
                            d="m5 17 4.5-4.5 3.5 3.5 2.5-2.5L19 17"
                            fill="none"
                            stroke="currentColor"
                            stroke-linecap="round"
                            stroke-linejoin="round"
                            stroke-width="1.8"
                          />
                        </svg>
                        <svg v-else viewBox="0 0 24 24" aria-hidden="true">
                          <path
                            d="M7 3.5h6.5L18 8v11a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 6 19V5a1.5 1.5 0 0 1 1-1.5Z"
                            fill="none"
                            stroke="currentColor"
                            stroke-linejoin="round"
                            stroke-width="1.8"
                          />
                          <path
                            d="M13.5 3.8V8H18"
                            fill="none"
                            stroke="currentColor"
                            stroke-linejoin="round"
                            stroke-width="1.8"
                          />
                        </svg>
                      </span>
                      <span class="msg-file__info">
                        <span class="msg-file__name">
                          {{ row.message.attachment.name || '附件' }}
                        </span>
                        <span class="msg-file__meta">
                          {{ formatAttachmentMeta(row.message.attachment) || '点击查看' }}
                        </span>
                      </span>
                    </a>
                  </template>

                  <p
                    v-if="!row.message.content && !row.message.attachment && !row.message.quote"
                    class="msg-bubble__error"
                  >
                    （空消息）
                  </p>
                </div>

              </div>

              <div
                v-if="row.message.failed"
                class="msg-row__foot msg-row__foot--error"
                :title="row.message.error || '发送失败'"
              >
                <span>发送失败</span>
                <button
                  type="button"
                  class="msg-foot-btn"
                  title="重新发送"
                  @click.stop="emit('retry', row.message)"
                >
                  重试
                </button>
                <button
                  type="button"
                  class="msg-foot-btn msg-foot-btn--muted"
                  title="丢弃这条未发送的消息"
                  @click.stop="emit('discard', row.message)"
                >
                  丢弃
                </button>
              </div>
              <div v-else-if="row.message.pending" class="msg-row__foot msg-row__foot--pending">
                发送中…
              </div>
            </div>

            <UiAvatar
              v-if="row.own"
              class="msg-row__avatar"
              :src="row.message.sender?.avatarUrl"
              :fallback="row.message.sender?.displayName || '我'"
              size="sm"
            />
          </article>
        </template>
      </div>
    </div>

    <Transition name="selection-bar">
      <div v-if="selectionMode" class="msg-select-bar" role="region" aria-label="多选操作">
        <span class="msg-select-bar__count">已选择 {{ selectedIds.length }} 条</span>
        <button
          type="button"
          class="msg-select-bar__btn msg-select-bar__btn--primary"
          :disabled="!selectedIds.length"
          @click="forwardSelected"
        >
          转发
        </button>
        <button type="button" class="msg-select-bar__btn" @click="exitSelection">
          取消
        </button>
      </div>
    </Transition>

    <Transition name="chat-fade">
      <button
        v-if="!nearBottom && messages.length && highlightMessageId <= 0"
        type="button"
        class="msg-jump"
        aria-label="回到最新消息"
        @click="scrollToBottom"
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <path
            d="M12 5v14M6 13l6 6 6-6"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-linejoin="round"
            stroke-width="1.9"
          />
        </svg>
        回到底部
      </button>
    </Transition>

    <Teleport to="body">
      <Transition name="chat-pop">
        <div
          v-if="contextMenu"
          ref="contextMenuEl"
          class="msg-context-menu"
          role="menu"
          aria-label="消息操作"
          :style="{ left: `${contextMenu.x}px`, top: `${contextMenu.y}px` }"
          @contextmenu.prevent
          @keydown="handleContextMenuKeydown"
        >
          <button
            v-if="hasCopyText(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="copyMessage(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="8.5" y="8.5" width="11" height="11" rx="2" fill="none" stroke="currentColor" stroke-width="1.7" />
              <path d="M15.5 8.5V6.5a2 2 0 0 0-2-2h-7a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h2" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
            </svg>
            <span>复制</span>
          </button>
          <button
            v-if="hasSaveAttachment(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="saveMessageAttachment(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M12 4v11m0 0-4-4m4 4 4-4M5 19.5h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>另存为</span>
          </button>
          <button
            v-if="canActOnMessage(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="forwardMessage(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M4 11.5 20 4l-6.5 16-2.6-6.4L4 11.5Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>转发</span>
          </button>
          <button
            v-if="canActOnMessage(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="replyMessage(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M10 8 5 12l5 4M5 12h8.5a5 5 0 0 1 5 5v1" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>引用</span>
          </button>
          <button
            v-if="canRecallMessage(contextMenu.message)"
            type="button"
            class="msg-context-menu__item msg-context-menu__item--danger"
            role="menuitem"
            @click="recallMessage(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M4 7h16M9 7V5a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2m-8 0 1 12a1 1 0 0 0 1 1h6a1 1 0 0 0 1-1l1-12M10 11v6m4-6v6" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>撤回</span>
          </button>
          <button
            v-if="canEditMessage(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="editMessage(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M4 20h4l11-11a2.1 2.1 0 0 0-3-3L5 17v3Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>编辑</span>
          </button>
          <button
            v-if="canActOnMessage(contextMenu.message)"
            type="button"
            class="msg-context-menu__item"
            role="menuitem"
            @click="startMultiSelect(contextMenu.message)"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="4" y="4" width="16" height="16" rx="4" fill="none" stroke="currentColor" stroke-width="1.7" />
              <path d="m8.5 12 2.5 2.5 4.5-5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
            <span>多选</span>
          </button>
        </div>
      </Transition>
    </Teleport>

    <Teleport to="body">
      <Transition name="chat-fade">
        <div
          v-if="forwardDetail"
          class="modal-backdrop forward-detail"
          role="presentation"
          @mousedown.self="forwardDetail = null"
        >
          <section
            class="modal-panel forward-detail__panel"
            role="dialog"
            aria-modal="true"
            aria-label="聊天记录"
          >
            <header class="modal-panel__header">
              <strong>{{ forwardDetail.title || '聊天记录' }}</strong>
              <button
                type="button"
                class="forward-detail__close"
                aria-label="关闭聊天记录"
                title="关闭"
                @click="forwardDetail = null"
              >
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="m6 6 12 12M18 6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.9" />
                </svg>
              </button>
            </header>
            <div class="modal-panel__body forward-detail__body">
              <p v-if="!forwardDetail.items?.length" class="forward-detail__empty">没有可显示的聊天记录</p>
              <article
                v-for="(item, index) in forwardDetail.items || []"
                :key="`fwd-detail-${index}`"
                class="forward-detail__item"
              >
                <header class="forward-detail__meta">
                  <strong>{{ item.senderName || '成员' }}</strong>
                  <time v-if="item.createdAt" :datetime="item.createdAt">{{ formatFullTime(item.createdAt) }}</time>
                </header>
                <p v-if="item.content" class="forward-detail__text">{{ item.content }}</p>
                <template v-if="item.attachment">
                  <a
                    v-if="isImageAttachment(item.attachment)"
                    class="forward-detail__image"
                    :href="item.attachment.url"
                    target="_blank"
                    rel="noreferrer"
                    :title="item.attachment.name || '查看图片'"
                    :aria-label="`查看图片：${item.attachment.name || '图片'}`"
                  >
                    <img :src="item.attachment.url" :alt="item.attachment.name || '图片'" loading="lazy" />
                    <span class="sr-only">查看图片</span>
                  </a>
                  <a
                    v-else-if="item.attachment.url"
                    class="msg-file forward-detail__file"
                    :href="item.attachment.url"
                    target="_blank"
                    rel="noreferrer"
                  >
                    <span class="msg-file__info">
                      <span class="msg-file__name">{{ item.attachment.name || '附件' }}</span>
                      <span class="msg-file__meta">{{ formatAttachmentMeta(item.attachment) || '点击查看' }}</span>
                    </span>
                  </a>
                  <p v-else class="forward-detail__file-missing">
                    {{ attachmentSummaryLabel(item.attachment) || '[附件]' }}
                  </p>
                </template>
              </article>
            </div>
          </section>
        </div>
      </Transition>
    </Teleport>
  </div>
</template>
