<script setup>
defineProps({
  title: {
    type: String,
    default: ''
  },
  description: {
    type: String,
    default: ''
  }
});
</script>

<template>
	<header class="admin-section-header">
		<div class="admin-section-header__text">
			<h1>{{ title }}</h1>
			<p v-if="description">{{ description }}</p>
		</div>
		<div v-if="$slots.actions" class="admin-section-header__actions">
			<slot name="actions" />
		</div>
	</header>
</template>
