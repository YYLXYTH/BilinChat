<script setup>
defineProps({
  role: {
    type: String,
    default: ''
  },
  level: {
    type: Number,
    default: 0
  },
  title: {
    type: String,
    default: ''
  },
  compact: {
    type: Boolean,
    default: false
  }
});
</script>

<template>
  <span v-if="title || role === 'owner' || role === 'admin' || level > 0" class="member-badges">
    <span v-if="title" class="member-badge member-badge--title">{{ title }}</span>
    <span v-if="role === 'owner'" class="member-badge member-badge--owner">群主</span>
    <span v-else-if="role === 'admin'" class="member-badge member-badge--admin">管理员</span>
    <span v-if="level > 0" class="member-badge member-badge--level">LV{{ level }}</span>
  </span>
</template>
