<script setup>
import { computed } from 'vue';

const props = defineProps({
  src: {
    type: String,
    default: ''
  },
  alt: {
    type: String,
    default: ''
  },
  fallback: {
    type: String,
    default: '?'
  },
  size: {
    type: String,
    default: 'default'
  },
  loading: {
    type: String,
    default: 'lazy'
  }
});

const initials = computed(() => String(props.fallback || '?').trim().slice(0, 2).toUpperCase() || '?');

const tone = computed(() => {
	const text = String(props.fallback || '?');
	let hash = 0;
	for (let index = 0; index < text.length; index += 1) {
		hash = (hash * 31 + text.charCodeAt(index)) >>> 0;
	}
	return hash % 6;
});
</script>

<template>
  <div
    class="ui-avatar"
    :class="[`ui-avatar--${size}`, src ? null : `ui-avatar--tone-${tone}`]"
    aria-hidden="true"
  >
    <img v-if="src" :src="src" :alt="alt" :loading="loading" decoding="async" />
    <span v-else>{{ initials }}</span>
  </div>
</template>
