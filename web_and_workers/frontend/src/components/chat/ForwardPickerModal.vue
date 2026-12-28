<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import UiAvatar from '../ui/Avatar.vue';

const props = defineProps({
  open: {
    type: Boolean,
    default: false
  },
  rooms: {
    type: Array,
    default: () => []
  },
  activeRoomKey: {
    type: String,
    default: ''
  },
  mode: {
    type: String,
    default: 'single'
  },
  count: {
    type: Number,
    default: 1
  },
  sending: {
    type: Boolean,
    default: false
  }
});

const emit = defineEmits(['close', 'select']);

const query = ref('');
const searchEl = ref(null);

const filteredRooms = computed(() => {
  const keyword = query.value.trim().toLowerCase();
  const rooms = Array.isArray(props.rooms) ? props.rooms : [];
  if (!keyword) {
    return rooms;
  }
  return rooms.filter((room) => {
    const haystack = [
      room.title,
      room.originalTitle,
      room.remark,
      room.subtitle,
      room.kind === 'dm' ? '私信' : '群聊'
    ]
      .filter(Boolean)
      .join(' ')
      .toLowerCase();
    return haystack.includes(keyword);
  });
});

const headingText = computed(() =>
  props.mode === 'merged' ? `转发 ${props.count} 条消息` : '转发消息'
);

function isRoomDisabled(room) {
  return Boolean(room?.kind !== 'dm' && room?.source && room.source.isMember === false);
}

function selectRoom(room) {
  if (props.sending || isRoomDisabled(room)) {
    return;
  }
  emit('select', room);
}

function close() {
  if (props.sending) {
    return;
  }
  emit('close');
}

function handleWindowKeydown(event) {
  if (!props.open || event.key !== 'Escape') {
    return;
  }
  if (typeof document !== 'undefined' && document.querySelector('.image-viewer')) {
    // The image viewer handles its own Escape; only close the picker here.
    event.stopImmediatePropagation();
  }
  event.preventDefault();
  close();
}

watch(
  () => props.open,
  (open) => {
    if (open) {
      query.value = '';
      nextTick(() => {
        searchEl.value?.focus?.();
      });
    }
  }
);

onMounted(() => {
  window.addEventListener('keydown', handleWindowKeydown, true);
});

onBeforeUnmount(() => {
  window.removeEventListener('keydown', handleWindowKeydown, true);
});
</script>

<template>
  <Teleport to="body">
    <Transition name="chat-fade">
      <div
        v-if="open"
        class="forward-picker-backdrop"
        role="presentation"
        @mousedown.self="close"
      >
        <section
          class="forward-picker"
          role="dialog"
          aria-modal="true"
          :aria-label="headingText"
        >
          <header class="forward-picker__header">
            <div class="forward-picker__heading">
              <strong>{{ headingText }}</strong>
              <p>选择一个会话，转发后对方会收到消息提醒</p>
            </div>
            <button
              type="button"
              class="forward-picker__close"
              aria-label="关闭转发窗口"
              title="关闭 (Esc)"
              :disabled="sending"
              @click="close"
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
          </header>

          <div class="forward-picker__search">
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <circle cx="11" cy="11" r="6.5" fill="none" stroke="currentColor" stroke-width="1.8" />
              <path d="m16 16 4 4" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8" />
            </svg>
            <input
              ref="searchEl"
              v-model="query"
              type="search"
              class="forward-picker__input"
              placeholder="搜索群聊或私信"
              autocomplete="off"
              aria-label="搜索会话"
            />
          </div>

          <div class="forward-picker__list" role="listbox" aria-label="会话列表">
            <p v-if="!filteredRooms.length" class="forward-picker__empty">
              {{ rooms.length ? '没有匹配的会话' : '暂无可转发的会话' }}
            </p>
            <button
              v-for="room in filteredRooms"
              :key="room.key"
              type="button"
              class="forward-picker__item"
              :class="{
                'forward-picker__item--active': room.key === activeRoomKey,
                'forward-picker__item--disabled': isRoomDisabled(room)
              }"
              role="option"
              :aria-selected="room.key === activeRoomKey"
              :disabled="sending || isRoomDisabled(room)"
              @click="selectRoom(room)"
            >
              <UiAvatar
                :src="room.avatarUrl"
                :fallback="room.fallback || room.title || '会'"
                size="sm"
              />
              <span class="forward-picker__info">
                <span class="forward-picker__name">
                  {{ room.title || room.originalTitle || '会话' }}
                  <span v-if="room.key === activeRoomKey" class="forward-picker__current">当前会话</span>
                </span>
                <span class="forward-picker__sub">
                  {{ isRoomDisabled(room) ? '尚未加入该群组，无法发送' : room.subtitle || (room.kind === 'dm' ? '私信' : '群聊') }}
                </span>
              </span>
              <span
                class="forward-picker__kind"
                :class="room.kind === 'dm' ? 'forward-picker__kind--dm' : 'forward-picker__kind--group'"
              >
                {{ room.kind === 'dm' ? '私信' : '群聊' }}
              </span>
            </button>
          </div>

          <footer v-if="sending" class="forward-picker__foot" role="status">
            <span class="forward-picker__spinner" aria-hidden="true"></span>
            正在转发…
          </footer>
        </section>
      </div>
    </Transition>
  </Teleport>
</template>
