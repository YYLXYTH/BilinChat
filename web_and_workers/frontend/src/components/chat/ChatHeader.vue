<script setup>
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import UiAvatar from '../ui/Avatar.vue';
import UiBadge from '../ui/Badge.vue';
import UiButton from '../ui/Button.vue';

const props = defineProps({
  room: {
    type: Object,
    required: true
  },
  subtitle: {
    type: String,
    default: ''
  },
  isMobile: {
    type: Boolean,
    default: false
  },
  memberCount: {
    type: Number,
    default: 0
  },
  inboxStatus: {
    type: String,
    default: 'idle'
  },
  isGroupMember: {
    type: Boolean,
    default: true
  },
  activeCall: {
    type: Object,
    default: null
  },
  callBusy: {
    type: Boolean,
    default: false
  }
});

const emit = defineEmits(['back', 'open-view', 'open-invite', 'start-call']);

const titleMenuOpen = ref(false);
const headerRootEl = ref(null);

const isDm = computed(() => props.room?.kind === 'dm');
const title = computed(() => {
  if (!props.room) return '';
  if (isDm.value) {
    return props.room.otherUser?.displayName || props.room.name || '私信';
  }
  return props.room.name || '群组';
});
const singleLineTitle = computed(() =>
  !isDm.value && props.memberCount > 0 ? `${title.value} (${props.memberCount})` : title.value
);
const fallback = computed(() => props.room?.otherUser?.displayName || props.room?.name || '聊');

watch(
  () => props.isMobile,
  (mobile) => {
    if (mobile) titleMenuOpen.value = false;
  }
);

const connectionLabel = computed(() => {
  switch (props.inboxStatus) {
    case 'connecting':
      return '连接中…';
    case 'reconnecting':
      return '正在重新连接…';
    case 'closed':
      return '实时连接已断开';
    default:
      return '';
  }
});
const connectionVariant = computed(() =>
  props.inboxStatus === 'reconnecting' || props.inboxStatus === 'closed' ? 'warning' : 'secondary'
);

function toggleTitleMenu() {
  titleMenuOpen.value = !titleMenuOpen.value;
}

function runView(view) {
  titleMenuOpen.value = false;
  emit('open-view', view);
}

function handleOutside(event) {
  if (headerRootEl.value && !headerRootEl.value.contains(event.target)) {
    titleMenuOpen.value = false;
  }
}

function handleKeydown(event) {
  if (event.key === 'Escape') {
    titleMenuOpen.value = false;
  }
}

onMounted(() => {
  window.addEventListener('pointerdown', handleOutside);
  window.addEventListener('keydown', handleKeydown);
});
onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handleOutside);
  window.removeEventListener('keydown', handleKeydown);
});
</script>

<template>
  <header ref="headerRootEl" class="chat-header chat-header--flat">
    <UiButton
      v-if="isMobile"
      variant="ghost"
      size="icon"
      class="chat-header__back"
      aria-label="返回会话列表"
      title="返回会话列表"
      @click="emit('back')"
    >
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path d="m14.5 5-7 7 7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.9" />
      </svg>
    </UiButton>

    <UiAvatar :src="room.avatarUrl || room.otherUser?.avatarUrl || ''" :fallback="fallback" />

    <div class="chat-header__title-wrap">
      <div class="chat-header__title" :class="{ 'chat-header__title--clickable': !isMobile }">
        <button
          v-if="!isMobile"
          type="button"
          class="chat-header__title-btn"
          :aria-expanded="titleMenuOpen ? 'true' : 'false'"
          title="打开会话功能菜单"
          @click="toggleTitleMenu"
        >
          <h1>{{ singleLineTitle }}</h1>
          <svg viewBox="0 0 24 24" aria-hidden="true" :class="{ 'is-open': titleMenuOpen }">
            <path d="m7 10 5 5 5-5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
          </svg>
        </button>
        <h1 v-else class="chat-header__title-static">{{ singleLineTitle }}</h1>
        <p v-if="subtitle">{{ subtitle }}</p>
      </div>

      <Transition name="chat-fade">
        <div v-if="!isMobile && titleMenuOpen" class="chat-header__dropdown chat-header__dropdown--grid" role="menu">
          <button type="button" class="chat-header-grid-item" @click="runView('files')">
            <span class="chat-header-grid-item__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M3.5 7A2 2 0 0 1 5.5 5H10l2 2h6.5a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2V7Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
              </svg>
            </span>
            <span>{{ isDm ? '聊天文件' : '群文件' }}</span>
          </button>
          <button type="button" class="chat-header-grid-item" @click="runView('album')">
            <span class="chat-header-grid-item__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <rect x="3.5" y="4.5" width="17" height="15" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.7" />
                <circle cx="9" cy="10" r="1.5" fill="none" stroke="currentColor" stroke-width="1.5" />
                <path d="m5 18 4.5-4.5 3.5 3 2.5-2.5L19 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
              </svg>
            </span>
            <span>{{ isDm ? '聊天图片' : '群相册' }}</span>
          </button>
          <button v-if="!isDm" type="button" class="chat-header-grid-item" @click="runView('announcement')">
            <span class="chat-header-grid-item__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M4 10v4h3l6 4V6l-6 4H4ZM17 9a4.5 4.5 0 0 1 0 6" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
              </svg>
            </span>
            <span>群公告</span>
          </button>
          <button v-if="!isDm" type="button" class="chat-header-grid-item" @click="runView('home')">
            <span class="chat-header-grid-item__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="m4 11 8-7 8 7v8a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 19v-8Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                <path d="M10 20.5V15h4v5.5" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
              </svg>
            </span>
            <span>群主页</span>
          </button>
          <button type="button" class="chat-header-grid-item" @click="runView('settings')">
            <span class="chat-header-grid-item__icon">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <circle cx="12" cy="12" r="3" fill="none" stroke="currentColor" stroke-width="1.7" />
                <path d="M12 3.5v2M12 18.5v2M3.5 12h2M18.5 12h2M6 6l1.4 1.4M16.6 16.6 18 18M18 6l-1.4 1.4M7.4 16.6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
              </svg>
            </span>
            <span>{{ isDm ? '私聊设置' : '群聊设置' }}</span>
          </button>
        </div>
      </Transition>
    </div>

    <div class="chat-header__actions">
      <UiBadge v-if="connectionLabel" class="chat-header__badge" :variant="connectionVariant" role="status">
        {{ connectionLabel }}
      </UiBadge>

      <template v-if="isGroupMember">
        <UiButton
          variant="ghost"
          size="icon"
          class="chat-header__call-btn"
          :title="callBusy ? '通话发起/加入中…' : '语音通话'"
          :aria-label="callBusy ? '通话发起/加入中' : '语音通话'"
          :disabled="callBusy"
          @click="emit('start-call', 'voice')"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d="M5.5 4.5h3l1.6 4-2 1.6a11.5 11.5 0 0 0 5.8 5.8l1.6-2 4 1.6v3a1.8 1.8 0 0 1-2 1.8A15.5 15.5 0 0 1 3.7 6.5a1.8 1.8 0 0 1 1.8-2Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.8" />
          </svg>
        </UiButton>
        <UiButton
          variant="ghost"
          size="icon"
          class="chat-header__call-btn"
          :title="callBusy ? '通话发起/加入中…' : '视频通话'"
          :aria-label="callBusy ? '通话发起/加入中' : '视频通话'"
          :disabled="callBusy"
          @click="emit('start-call', 'video')"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <rect x="3" y="6" width="12.5" height="12" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.8" />
            <path d="m15.5 10 5.5-3v10l-5.5-3" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.8" />
          </svg>
        </UiButton>
        <UiButton
          variant="ghost"
          size="icon"
          class="chat-header__call-btn"
          :title="callBusy ? '通话发起/加入中…' : '屏幕共享'"
          :aria-label="callBusy ? '通话发起/加入中' : '屏幕共享'"
          :disabled="callBusy"
          @click="emit('start-call', 'screen')"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <rect x="3" y="4.5" width="18" height="13" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.8" />
            <path d="M12 15V8.5m0 0-2.6 2.6M12 8.5l2.6 2.6M8.5 20.5h7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
          </svg>
        </UiButton>
      </template>

      <UiButton
        v-if="!isDm && isGroupMember"
        variant="ghost"
        size="icon"
        title="邀请成员"
        aria-label="邀请成员"
        @click="emit('open-invite')"
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <circle cx="9.5" cy="8" r="3.2" fill="none" stroke="currentColor" stroke-width="1.8" />
          <path d="M3.5 19.5c.5-3.2 3-4.8 6-4.8s5.5 1.6 6 4.8M18.5 8.5v6M15.5 11.5h6" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8" />
        </svg>
      </UiButton>

      <UiButton
        v-if="isMobile"
        variant="ghost"
        size="icon"
        :aria-label="isDm ? '私信设置' : '群设置'"
        :title="isDm ? '私信设置' : '群设置'"
        @click="runView('settings')"
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <circle cx="5.5" cy="12" r="1.5" fill="currentColor" />
          <circle cx="12" cy="12" r="1.5" fill="currentColor" />
          <circle cx="18.5" cy="12" r="1.5" fill="currentColor" />
        </svg>
      </UiButton>
    </div>
  </header>
</template>
