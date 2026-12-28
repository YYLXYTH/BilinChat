<script setup>
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue';
import UiAvatar from '../ui/Avatar.vue';

const props = defineProps({
  open: { type: Boolean, default: false },
  kind: { type: String, default: 'voice' },
  room: { type: Object, default: null },
  members: { type: Array, default: () => [] },
  ownUserId: { type: Number, default: 0 },
  isGroup: { type: Boolean, default: true },
  loading: { type: Boolean, default: false },
  loadError: { type: String, default: '' }
});

const emit = defineEmits(['close', 'confirm']);

const MAX_CALL_INVITEES = 50;
const query = ref('');
const selected = reactive(new Set());
const initialized = ref(false);

function applyDefaultSelection() {
  query.value = '';
  selected.clear();
  // 默认勾选前 50 人，用户可取消不需要的人。
  const invitable = props.members.filter((member) => {
    const id = Number(member.id || 0);
    return id && id !== props.ownUserId;
  });
  for (const member of invitable.slice(0, MAX_CALL_INVITEES)) {
    selected.add(Number(member.id));
  }
  initialized.value = props.members.length > 0;
}

const canConfirm = computed(
  () => !props.loading && !props.loadError && (!props.isGroup || selected.size > 0)
);

const title = computed(() => {
  const label = props.kind === 'screen' ? '屏幕共享' : props.kind === 'video' ? '视频通话' : '语音通话';
  return `邀请成员进行${label}`;
});

const filteredMembers = computed(() => {
  const q = query.value.trim().toLowerCase();
  return props.members.filter((member) => {
    const id = Number(member.id || 0);
    if (!id || id === props.ownUserId) {
      return false;
    }
    if (!q) {
      return true;
    }
    const name = String(member.displayName || member.nickname || member.username || '').toLowerCase();
    return name.includes(q) || String(member.username || '').toLowerCase().includes(q);
  });
});

watch(
  () => [props.open, props.kind],
  () => {
    query.value = '';
    selected.clear();
    initialized.value = false;
    if (!props.open) {
      return;
    }
    if (!props.loading && !props.loadError && props.members.length) {
      applyDefaultSelection();
    }
  }
);

watch(
  () => [props.members, props.loading, props.loadError],
  () => {
    if (!props.open || initialized.value || props.loading || props.loadError) {
      return;
    }
    if (props.members.length) applyDefaultSelection();
  }
);

function toggle(id) {
  if (selected.has(id)) {
    selected.delete(id);
  } else if (selected.size < MAX_CALL_INVITEES) {
    selected.add(id);
  }
}

function confirm() {
  if (!canConfirm.value) return;
  emit('confirm', [...selected].slice(0, MAX_CALL_INVITEES));
}
</script>

<template>
  <Teleport to="body">
    <Transition name="chat-fade">
      <div v-if="open" class="modal-backdrop" role="presentation" @mousedown.self="emit('close')">
        <section class="modal-panel invite-picker" role="dialog" aria-modal="true" :aria-label="title" @keydown.esc="emit('close')">
          <header class="modal-panel__header">
            <strong>{{ title }}</strong>
            <button type="button" class="invite-picker__close" aria-label="关闭" @click="emit('close')">×</button>
          </header>
          <div class="modal-panel__body">
            <label class="invite-picker__search">
              <input v-model="query" type="search" aria-label="搜索成员" placeholder="搜索成员姓名或用户名" />
            </label>
            <div class="invite-picker__section-title">当前群聊</div>
            <div class="invite-picker__list">
              <p v-if="loading" class="invite-picker__empty" role="status">正在加载成员…</p>
              <div v-else-if="loadError" class="invite-picker__empty" role="alert">
                成员加载失败：{{ loadError }}
                <button type="button" class="ui-btn ui-btn--ghost" @click="emit('retry')">重试</button>
              </div>
              <p v-else-if="!filteredMembers.length" class="invite-picker__empty">{{ query.trim() ? '未找到匹配的成员' : '没有可邀请的成员' }}</p>
              <label
                v-for="member in filteredMembers"
                v-else
                :key="member.id"
                class="invite-picker__item"
              >
                <input
                  type="checkbox"
                  :checked="selected.has(Number(member.id))"
                  :disabled="!selected.has(Number(member.id)) && selected.size >= MAX_CALL_INVITEES"
                  @change="toggle(Number(member.id))"
                />
                <UiAvatar
                  :src="member.avatarUrl || ''"
                  :fallback="member.displayName || member.username || '成'"
                  size="sm"
                />
                <span class="invite-picker__name">
                  {{ member.nickname || member.displayName || member.username }}
                </span>
                <span class="invite-picker__username">@{{ member.username }}</span>
              </label>
            </div>
          </div>
          <footer class="modal-panel__footer invite-picker__footer">
            <span class="invite-picker__count">已选择 {{ selected.size }}/{{ MAX_CALL_INVITEES }} 人（最多邀请 {{ MAX_CALL_INVITEES }} 人；未选的人不会收到通知，可自行加入）</span>
            <div class="invite-picker__buttons">
              <button type="button" class="ui-btn ui-btn--ghost" @click="emit('close')">取消</button>
              <button type="button" class="ui-btn ui-btn--primary" :disabled="!canConfirm" @click="confirm">确定</button>
            </div>
          </footer>
        </section>
      </div>
    </Transition>
  </Teleport>
</template>
