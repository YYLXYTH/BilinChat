<script setup>
import { ref } from 'vue';

defineProps({
  modelValue: {
    type: String,
    default: ''
  }
});

const emit = defineEmits(['update:modelValue']);
const inputEl = ref(null);

function focus() {
  inputEl.value?.focus();
}

defineExpose({ focus });
</script>

<template>
  <input
    ref="inputEl"
    class="ui-input"
    :value="modelValue"
    @input="emit('update:modelValue', $event.target.value)"
  />
</template>
