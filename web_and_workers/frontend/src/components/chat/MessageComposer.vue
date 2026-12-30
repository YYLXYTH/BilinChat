<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import UiButton from '../ui/Button.vue';
import UiTextarea from '../ui/Textarea.vue';

const props = defineProps({
  modelValue: {
    type: String,
    default: ''
  },
  attachments: {
    type: Array,
    default: () => []
  },
  uploading: {
    type: Boolean,
    default: false
  },
  uploadingName: {
    type: String,
    default: ''
  },
  disabled: {
    type: Boolean,
    default: false
  },
  error: {
    type: String,
    default: ''
  },
  maxLength: {
    type: Number,
    default: 4000
  },
  canAttach: {
    type: Boolean,
    default: true
  },
  roomKind: {
    type: String,
    default: 'public'
  },
  members: {
    type: Array,
    default: () => []
  },
  ownUserId: {
    type: Number,
    default: 0
  },
  canMentionAll: {
    type: Boolean,
    default: false
  },
  replyTarget: {
    type: Object,
    default: null
  },
  sending: {
    type: Boolean,
    default: false
  }
});

const emit = defineEmits([
  'update:modelValue',
  'send',
  'attach',
  'remove-attachment',
  'retry-attachment',
  'clear-error',
  'clear-reply'
]);

const SEND_MODE_KEY = 'bilinchat.composer.sendMode';

const fileInputEl = ref(null);
const textareaWrapEl = ref(null);
const composerRootEl = ref(null);
const composing = ref(false);
const sendMode = ref('enter');
const sendMenuOpen = ref(false);
const mentionMenuOpen = ref(false);
const mentionQuery = ref('');
const mentionAllPicked = ref(false);
const selectedMentionIds = ref([]);
const pickerAccept = ref('');

const text = computed(() => String(props.modelValue || ''));
const trimmedLength = computed(() => text.value.trim().length);
const overLimit = computed(
  () => props.maxLength > 0 && trimmedLength.value > props.maxLength
);
const nearLimit = computed(
  () =>
    props.maxLength > 0 &&
    text.value.length >= Math.floor(props.maxLength * 0.8)
);
const stagedAttachments = computed(() => (Array.isArray(props.attachments) ? props.attachments : []));
const hasUploadingAttachment = computed(() => stagedAttachments.value.some((item) => item?.status === 'uploading'));
const hasFailedAttachment = computed(() => stagedAttachments.value.some((item) => item?.status === 'failed'));
const readyAttachmentCount = computed(
  () => stagedAttachments.value.filter((item) => item?.status === 'ready' && item.attachment).length
);
const submitLocked = ref(false);
const canSend = computed(
  () =>
    !props.disabled &&
    !props.sending &&
    !submitLocked.value &&
    !props.uploading &&
    !hasUploadingAttachment.value &&
    !hasFailedAttachment.value &&
    !overLimit.value &&
    (trimmedLength.value > 0 || readyAttachmentCount.value > 0 || Boolean(props.replyTarget && !props.replyTarget.recalled))
);
const replyPreview = computed(() => {
  const target = props.replyTarget;
  if (!target) {
    return '';
  }
  if (target.recalled) {
    return '原消息已被撤回';
  }
  const content = String(target.content || '').trim();
  const attachment = target.attachment;
  const attachmentLabel = attachment
    ? `${String(attachment.type || '').toLowerCase().startsWith('image/') ? '[图片]' : '[文件]'} ${attachment.name || ''}`.trim()
    : '';
  const preview = content || attachmentLabel || '（无消息内容）';
  return preview.length > 80 ? `${preview.slice(0, 79)}…` : preview;
});
const replySenderName = computed(
  () =>
    props.replyTarget?.sender?.displayName ||
    props.replyTarget?.sender?.username ||
    '成员'
);

function pendingItemMeta(item) {
  if (!item) {
    return '';
  }
  if (item.status === 'uploading') {
    return '上传中…';
  }
  if (item.status === 'failed') {
    return item.error ? `上传失败：${item.error}` : '上传失败';
  }
  const type = String(item.attachment?.type || item.type || '');
  const typeLabel = type.includes('/')
    ? type.split('/')[1].split('+')[0].toUpperCase().slice(0, 10)
    : '';
  return [typeLabel, formatBytes(item.size || item.attachment?.size)].filter(Boolean).join(' · ') || '已就绪';
}

function pendingItemIsImage(item) {
  const url = item?.attachment?.url || '';
  return String(item?.attachment?.type || item?.type || '').toLowerCase().startsWith('image/') && Boolean(url);
}

const isGroup = computed(() => props.roomKind !== 'dm');
const mentionCandidates = computed(() => {
  const keyword = mentionQuery.value.trim().toLowerCase();
  return props.members.filter((member) => {
    if (Number(member.id) === Number(props.ownUserId)) {
      return false;
    }
    if (!keyword) {
      return true;
    }
    return `${member.displayName || ''} ${member.username || ''} ${member.nickname || ''}`.toLowerCase().includes(keyword);
  });
});

const placeholderText = computed(() => {
  if (props.disabled) {
    return '选择会话后开始聊天';
  }
  return sendMode.value === 'ctrl-enter'
    ? '输入消息，Ctrl+Enter 发送，Enter 换行'
    : '输入消息，Enter 发送，Shift+Enter 换行';
});
const tipText = computed(() =>
  sendMode.value === 'ctrl-enter' ? 'Ctrl+Enter 发送 · Enter 换行' : 'Enter 发送 · Shift+Enter 换行'
);

function loadSendMode() {
  try {
    const saved = localStorage.getItem(SEND_MODE_KEY);
    if (saved === 'enter' || saved === 'ctrl-enter') {
      sendMode.value = saved;
    }
  } catch {
    // ignore storage failure
  }
}

function chooseSendMode(mode) {
  sendMode.value = mode;
  sendMenuOpen.value = false;
  try {
    localStorage.setItem(SEND_MODE_KEY, mode);
  } catch {
    // ignore storage failure
  }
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
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

function openFilePicker(accept = '') {
  if (!props.canAttach || props.uploading || props.disabled) {
    return;
  }
  pickerAccept.value = accept;
  if (fileInputEl.value) {
    fileInputEl.value.accept = accept;
    fileInputEl.value.value = '';
    fileInputEl.value.click();
  }
}

function handleFileChange(event) {
  const input = event.target;
  const files = Array.from(input?.files || []);
  if (input) {
    input.value = '';
  }
  if (files.length) {
    emit('attach', files);
  }
}

function handlePaste(event) {
  if (!props.canAttach || props.uploading || props.disabled) {
    return;
  }
  const items = event.clipboardData?.items;
  if (!items) {
    return;
  }
  const files = [];
  for (const item of items) {
    if (item.type?.startsWith('image/')) {
      const file = item.getAsFile();
      if (file) {
        files.push(file);
      }
    }
  }
  if (files.length) {
    event.preventDefault();
    emit('attach', files);
  }
}

function insertAtCursor(snippet) {
  const textarea = textareaWrapEl.value?.querySelector('textarea');
  const current = text.value;
  const start = textarea?.selectionStart ?? current.length;
  const end = textarea?.selectionEnd ?? current.length;
  const next = `${current.slice(0, start)}${snippet}${current.slice(end)}`;
  emit('update:modelValue', next);
  emit('clear-error');
  requestAnimationFrame(() => {
    if (!textarea) {
      return;
    }
    textarea.focus();
    const pos = start + snippet.length;
    textarea.setSelectionRange(pos, pos);
  });
}

function pickMentionAll() {
  if (!props.canMentionAll) {
    return;
  }
  mentionAllPicked.value = true;
  mentionMenuOpen.value = false;
  insertAtCursor('@全体成员 ');
}

function pickMember(member) {
  const name = member.displayName || member.username || '';
  if (!name) {
    return;
  }
  const id = Number(member.id);
  if (!selectedMentionIds.value.includes(id)) {
    selectedMentionIds.value = [...selectedMentionIds.value, id];
  }
  mentionMenuOpen.value = false;
  insertAtCursor(`@${name} `);
}

function toggleMentionMenu() {
  mentionMenuOpen.value = !mentionMenuOpen.value;
  sendMenuOpen.value = false;
  mentionQuery.value = '';
}

function toggleSendMenu() {
  sendMenuOpen.value = !sendMenuOpen.value;
  mentionMenuOpen.value = false;
}

function collectMentions() {
  const value = text.value;
  const mentionUserIds = [];
  for (const member of props.members) {
    const id = Number(member.id);
    if (id === Number(props.ownUserId) || !selectedMentionIds.value.includes(id)) {
      continue;
    }
    const names = [member.displayName, member.nickname, member.username]
      .filter(Boolean)
      .map((name) => `@${name}`);
    if (names.some((tag) => value.includes(tag))) {
      mentionUserIds.push(id);
    }
  }
  const mentionAll =
    isGroup.value && props.canMentionAll && mentionAllPicked.value && value.includes('@全体成员');
  return { mentionAll, mentionUserIds };
}

function submit() {
  if (!canSend.value || submitLocked.value || props.sending) {
    return;
  }
  // Hold the lock across the parent's async send; release it on the next
  // tick when the parent is not tracking a sending state, or when the
  // parent's `sending` prop flips back to false (success or failure).
  submitLocked.value = true;
  emit('send', collectMentions());
  mentionAllPicked.value = false;
  selectedMentionIds.value = [];
  mentionMenuOpen.value = false;
  sendMenuOpen.value = false;
  nextTick(() => {
    if (!props.sending) {
      submitLocked.value = false;
    }
  });
}

function handleKeydown(event) {
  if (event.key === 'Escape') {
    mentionMenuOpen.value = false;
    sendMenuOpen.value = false;
    return;
  }
  if (event.key !== 'Enter') {
    return;
  }
  if (composing.value || event.isComposing || event.keyCode === 229) {
    return;
  }
  if (sendMode.value === 'ctrl-enter') {
    if (event.ctrlKey || event.metaKey) {
      event.preventDefault();
      submit();
    }
    return;
  }
  if (event.ctrlKey || event.metaKey) {
    event.preventDefault();
    submit();
    return;
  }
  if (event.shiftKey || event.altKey) {
    return;
  }
  event.preventDefault();
  submit();
}

function handleCompositionStart() {
  composing.value = true;
}

function handleCompositionEnd() {
  composing.value = false;
}

function handleOutside(event) {
  if (composerRootEl.value && !composerRootEl.value.contains(event.target)) {
    mentionMenuOpen.value = false;
    sendMenuOpen.value = false;
  }
}

watch(
  () => props.sending,
  (value) => {
    if (!value) {
      submitLocked.value = false;
    }
  }
);

watch(
  () => props.roomKind,
  () => {
    mentionAllPicked.value = false;
    selectedMentionIds.value = [];
    mentionMenuOpen.value = false;
  }
);

onMounted(() => {
  loadSendMode();
  window.addEventListener('pointerdown', handleOutside);
});
onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handleOutside);
});
</script>

<template>
  <footer ref="composerRootEl" class="composer composer--flat">
    <div class="composer__inner">
      <div v-if="error" class="composer__error" role="alert">
        <span>{{ error }}</span>
        <button
          type="button"
          class="composer__error-dismiss"
          aria-label="关闭错误提示"
          @click="emit('clear-error')"
        >
          关闭
        </button>
      </div>

      <div
        v-if="stagedAttachments.length || uploading"
        class="composer__tray"
        role="list"
        aria-label="待发送附件"
      >
        <div
          v-for="item in stagedAttachments"
          :key="item.id"
          class="composer__attachment"
          :class="{
            'composer__attachment--uploading': item.status === 'uploading',
            'composer__attachment--failed': item.status === 'failed'
          }"
          role="listitem"
        >
          <img
            v-if="pendingItemIsImage(item) && item.status === 'ready'"
            class="composer__attachment-thumb"
            :src="item.attachment.url"
            alt=""
          />
          <span
            v-else
            class="composer__attachment-thumb composer__attachment-thumb--file"
            aria-hidden="true"
          >
            <span v-if="item.status === 'uploading'" class="composer__tray-spinner" />
            <svg v-else viewBox="0 0 24 24" aria-hidden="true">
              <path d="M7 3.5h6.5L18 8v11a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 6 19V5a1.5 1.5 0 0 1 1-1.5Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.8" />
              <path d="M13.5 3.8V8H18" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.8" />
            </svg>
          </span>
          <span class="composer__attachment-text">
            <span class="composer__attachment-name">{{ item.name || '附件' }}</span>
            <span class="composer__attachment-meta">{{ pendingItemMeta(item) }}</span>
          </span>
          <UiButton
            v-if="item.status === 'failed'"
            variant="ghost"
            size="sm"
            aria-label="重试上传"
            title="重试上传"
            @click="emit('retry-attachment', item.id)"
          >
            重试
          </UiButton>
          <UiButton
            variant="ghost"
            size="sm"
            aria-label="移除附件"
            title="移除附件"
            @click="emit('remove-attachment', item.id)"
          >
            移除
          </UiButton>
        </div>
        <span v-if="uploading && uploadingName" class="composer__tray-status">{{ uploadingName }}</span>
      </div>

      <div class="composer__panel">
        <input
          ref="fileInputEl"
          type="file"
          class="composer__file"
          multiple
          :accept="pickerAccept || undefined"
          :disabled="!canAttach || uploading || disabled"
          @change="handleFileChange"
        />

        <div class="composer__toolbar">
          <button
            type="button"
            class="composer__tool-btn"
            :disabled="!canAttach || uploading || disabled"
            :title="canAttach ? '发送图片' : '当前站点未启用文件上传'"
            aria-label="发送图片"
            @click="openFilePicker('image/*')"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.7" />
              <circle cx="9" cy="10" r="1.5" fill="none" stroke="currentColor" stroke-width="1.5" />
              <path d="m5 17 4.5-4.5 3.5 3 2.5-2.5L19 17" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
            </svg>
          </button>

          <button
            type="button"
            class="composer__tool-btn"
            :disabled="!canAttach || uploading || disabled"
            :title="canAttach ? '发送文件附件' : '当前站点未启用文件上传'"
            aria-label="发送文件附件"
            @click="openFilePicker('')"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="m20 11.5-8.2 8.2a5 5 0 0 1-7.1-7.1l8.5-8.5a3.4 3.4 0 0 1 4.8 4.8l-8.4 8.4a1.8 1.8 0 0 1-2.6-2.6l7.8-7.8" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
            </svg>
          </button>

          <div v-if="isGroup" class="composer__tool-wrap">
            <button
              type="button"
              class="composer__tool-btn"
              :class="{ 'composer__tool-btn--active': mentionMenuOpen }"
              :disabled="disabled"
              title="提及群成员"
              aria-label="提及群成员"
              :aria-expanded="mentionMenuOpen ? 'true' : 'false'"
              @click="toggleMentionMenu"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <circle cx="12" cy="12" r="4" fill="none" stroke="currentColor" stroke-width="1.7" />
                <path d="M16 12v1.5a2.5 2.5 0 0 0 5 0V12a9 9 0 1 0-3.5 7.1" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
              </svg>
            </button>

            <Transition name="chat-fade">
              <div v-if="mentionMenuOpen" class="mention-picker" role="listbox" aria-label="选择要@的成员">
                <div class="mention-picker__search">
                  <input v-model="mentionQuery" type="search" placeholder="搜索群成员" aria-label="搜索群成员" autocomplete="off" />
                </div>
                <div class="mention-picker__list">
                  <button v-if="canMentionAll" type="button" class="mention-picker__item mention-picker__item--all" @click="pickMentionAll">
                    <span class="mention-picker__at">@</span>
                    <span>
                      <strong>全体成员</strong>
                      <small>提醒群内所有成员</small>
                    </span>
                  </button>
                  <button
                    v-for="member in mentionCandidates"
                    :key="`at-${member.id}`"
                    type="button"
                    class="mention-picker__item"
                    @click="pickMember(member)"
                  >
                    <span class="mention-picker__at">@</span>
                    <span>
                      <strong>{{ member.displayName || member.username }}</strong>
                      <small>@{{ member.username }}{{ member.title ? ` · ${member.title}` : '' }}</small>
                    </span>
                  </button>
                  <p v-if="!mentionCandidates.length && !(canMentionAll && !mentionQuery.trim())" class="mention-picker__empty">
                    没有匹配的成员
                  </p>
                </div>
              </div>
            </Transition>
          </div>
        </div>

        <Transition name="quote-bar">
          <div v-if="replyTarget" class="composer__reply" :class="{ 'composer__reply--recalled': replyTarget.recalled }" role="status">
            <span class="composer__reply-icon" aria-hidden="true">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M10 8 5 12l5 4M5 12h8.5a5 5 0 0 1 5 5v1" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
              </svg>
            </span>
            <span class="composer__reply-text">
              回复 <strong>{{ replySenderName }}</strong>：{{ replyPreview }}
            </span>
            <button
              type="button"
              class="composer__reply-close"
              aria-label="取消引用"
              title="取消引用"
              @click="emit('clear-reply')"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="m6 6 12 12M18 6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.9" />
              </svg>
            </button>
          </div>
        </Transition>

        <div ref="textareaWrapEl" class="composer__input-wrap">
          <UiTextarea
            class="composer__input"
            :model-value="modelValue"
            :disabled="disabled"
            :auto-grow="true"
            :max-height="180"
            rows="1"
            autocomplete="off"
            :placeholder="placeholderText"
            aria-label="消息内容"
            @update:model-value="emit('update:modelValue', $event)"
            @keydown="handleKeydown"
            @paste="handlePaste"
            @compositionstart="handleCompositionStart"
            @compositionend="handleCompositionEnd"
          />
        </div>

        <div class="composer__bar">
          <span class="composer__tip">{{ tipText }}</span>
          <div class="composer__bar-right">
            <span
              v-if="nearLimit"
              class="composer__count"
              :class="{ 'composer__count--limit': overLimit }"
            >
              {{ trimmedLength }} / {{ maxLength }}
            </span>

            <div class="composer__send-split">
              <button
                type="button"
                class="composer__send-main"
                :disabled="!canSend"
                :aria-busy="sending ? 'true' : undefined"
                @click="submit"
              >
                {{ sending ? '发送中…' : '发送' }}
              </button>
              <button
                type="button"
                class="composer__send-caret"
                :disabled="disabled"
                aria-label="选择发送快捷键"
                title="发送快捷键设置"
                @click="toggleSendMenu"
              >
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="m7 10 5 5 5-5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2" />
                </svg>
              </button>
              <Transition name="chat-fade">
                <div v-if="sendMenuOpen" class="composer__send-menu" role="menu">
                  <button
                    type="button"
                    class="composer__send-option"
                    :class="{ 'composer__send-option--active': sendMode === 'enter' }"
                    @click="chooseSendMode('enter')"
                  >
                    <span>按 Enter 键发送</span>
                    <span>Enter</span>
                  </button>
                  <button
                    type="button"
                    class="composer__send-option"
                    :class="{ 'composer__send-option--active': sendMode === 'ctrl-enter' }"
                    @click="chooseSendMode('ctrl-enter')"
                  >
                    <span>按 Ctrl+Enter 键发送</span>
                    <span>Ctrl+Enter</span>
                  </button>
                </div>
              </Transition>
            </div>
          </div>
        </div>
      </div>
    </div>
  </footer>
</template>
