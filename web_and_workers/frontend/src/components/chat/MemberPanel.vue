<script setup>
import UiAvatar from '../ui/Avatar.vue';
import UiBadge from '../ui/Badge.vue';
import UiButton from '../ui/Button.vue';
import UiSelect from '../ui/Select.vue';

defineProps({
  members: {
    type: Array,
    default: () => []
  },
  loading: {
    type: Boolean,
    default: false
  },
  canManage: {
    type: Boolean,
    default: false
  },
  inviteUserId: {
    type: String,
    default: ''
  },
  inviteOptions: {
    type: Array,
    default: () => []
  },
  inviteSubmitting: {
    type: Boolean,
    default: false
  }
});

const emit = defineEmits([
  'close',
  'invite',
  'remove',
  'open-editor',
  'delete-group',
  'update:inviteUserId'
]);
</script>

<template>
  <div class="member-panel-wrap">
    <button
      type="button"
      class="member-panel__backdrop"
      aria-label="关闭成员面板"
      tabindex="-1"
      @click="emit('close')"
    ></button>

    <aside class="member-panel" aria-label="群组成员">
      <header class="member-panel__header">
        <div class="member-panel__heading">
          <strong>群组成员</strong>
          <span>{{ loading ? '同步中…' : `${members.length} 位成员` }}</span>
        </div>
        <UiButton
          variant="ghost"
          size="icon"
          aria-label="关闭成员面板"
          title="收起成员面板"
          @click="emit('close')"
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
        </UiButton>
      </header>

      <div v-if="canManage" class="member-panel__actions">
        <UiButton variant="secondary" size="sm" @click="emit('open-editor')">
          编辑群组
        </UiButton>
        <UiButton variant="destructive" size="sm" @click="emit('delete-group')">
          删除群组
        </UiButton>
      </div>

      <div class="member-panel__body">
        <div v-if="loading && !members.length" class="member-panel__empty">正在加载成员…</div>
        <div v-else-if="!members.length" class="member-panel__empty">暂无成员信息</div>

        <div v-for="member in members" :key="member.id" class="member-item">
          <UiAvatar
            :src="member.avatarUrl"
            :fallback="member.displayName || member.username || '成员'"
            size="sm"
          />
          <div class="member-item__info">
            <strong>{{ member.displayName || member.username }}</strong>
            <span>@{{ member.username }}</span>
          </div>
          <UiBadge
            class="member-item__role"
            :variant="member.role === 'owner' ? 'default' : 'secondary'"
          >
            {{ member.role === 'owner' ? '群主' : '成员' }}
          </UiBadge>
          <UiButton
            v-if="canManage && member.role !== 'owner'"
            variant="ghost"
            size="sm"
            class="member-item__remove"
            :aria-label="`移除成员 ${member.displayName || member.username}`"
            @click="emit('remove', member)"
          >
            移除
          </UiButton>
        </div>
      </div>

      <div v-if="canManage" class="member-panel__invite">
        <UiSelect
          :model-value="inviteUserId"
          :options="inviteOptions"
          placeholder="选择要邀请的用户"
          placement="top"
          :disabled="inviteSubmitting || !inviteOptions.length"
          @update:model-value="emit('update:inviteUserId', $event)"
        />
        <UiButton
          :disabled="inviteSubmitting || !inviteUserId"
          @click="emit('invite')"
        >
          {{ inviteSubmitting ? '邀请中…' : '邀请' }}
        </UiButton>
      </div>
    </aside>
  </div>
</template>
