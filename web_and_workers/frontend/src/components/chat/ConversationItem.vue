<script setup>
import { computed } from 'vue';
import UiAvatar from '../ui/Avatar.vue';

const props = defineProps({
  item: {
    type: Object,
    required: true
  },
  active: {
    type: Boolean,
    default: false
  },
  muted: {
    type: Boolean,
    default: false
  },
  timeText: {
    type: String,
    default: ''
  }
});

const emit = defineEmits(['select']);

const isMuted = computed(
  () => props.muted || props.item.notifyMode === 'mute'
);
const isGreyBadge = computed(
  () =>
    props.item.notifyMode === 'mute' ||
    (props.item.notifyMode === 'mention' && Number(props.item.mentionCount || 0) === 0)
);
</script>

<template>
  <button
    type="button"
    class="chat-list-item"
    :class="{
      'chat-list-item--active': active,
      'chat-list-item--pinned': item.isPinned
    }"
    :aria-current="active ? 'true' : undefined"
    @click="emit('select')"
  >
    <div class="chat-list-item__avatar-wrap">
      <UiAvatar :src="item.avatarUrl" :fallback="item.fallback" />
      <span v-if="item.isPinned" class="chat-list-item__pin" title="已置顶" aria-label="已置顶">
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <path
            d="m9 4 6 0-.6 4.5 2.6 2.5v2H7v-2l2.6-2.5L9 4ZM12 13v7"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
        </svg>
      </span>
    </div>

    <span class="chat-list-item__body">
      <span class="chat-list-item__head">
        <span class="chat-list-item__title" :title="item.originalTitle || item.title">{{ item.title }}</span>
        <span v-if="timeText" class="chat-list-item__time">{{ timeText }}</span>
      </span>

      <span class="chat-list-item__row">
        <span class="chat-list-item__preview">
          <span v-if="item.previewTag" class="chat-list-item__tag">{{ item.previewTag }}</span>
          <span>{{ item.preview || item.subtitle }}</span>
        </span>

        <svg
          v-if="isMuted"
          class="chat-list-item__mute"
          viewBox="0 0 24 24"
          role="img"
          aria-label="消息免打扰"
        >
          <path
            d="M9.2 5.3A5 5 0 0 1 17 9c0 4 1.6 5.4 2.2 5.9H9.5M6 9.5c.1-.9.4-1.7.9-2.4M5.5 15.4c.9-.8 1.5-2.2 1.5-4.3M5 5l14 14M10 19a2 2 0 0 0 3.6.9"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
        </svg>

        <span
          v-if="item.unreadCount > 0"
          :key="item.unreadCount"
          class="chat-list-item__unread"
          :class="{ 'chat-list-item__unread--grey': isGreyBadge }"
          :aria-label="`${item.unreadCount} 条未读消息`"
        >
          {{ item.unreadCount > 99 ? '99+' : item.unreadCount }}
        </span>
      </span>
    </span>
  </button>
</template>
