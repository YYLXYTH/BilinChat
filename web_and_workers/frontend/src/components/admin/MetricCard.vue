<script setup>
defineProps({
  label: {
    type: String,
    default: ''
  },
  value: {
    type: [String, Number],
    default: ''
  }
});
</script>

<template>
	<div class="admin-metric">
		<strong class="admin-metric__value">{{ value }}</strong>
		<span class="admin-metric__label">{{ label }}</span>
	</div>
</template>
