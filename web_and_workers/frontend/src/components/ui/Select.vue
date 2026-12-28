<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue';

const props = defineProps({
  modelValue: {
    type: [String, Number],
    default: ''
  },
  options: {
    type: Array,
    default: () => []
  },
  placeholder: {
    type: String,
    default: '请选择'
  },
  disabled: {
    type: Boolean,
    default: false
  },
  placement: {
    type: String,
    default: 'down'
  }
});

const emit = defineEmits(['update:modelValue']);
const rootEl = ref(null);
const triggerEl = ref(null);
const isOpen = ref(false);

const selectedOption = computed(() =>
  props.options.find((option) => String(option.value) === String(props.modelValue)) || null
);

function close() {
  isOpen.value = false;
}

function open() {
  if (props.disabled) return;
  isOpen.value = true;
  nextTick(() => {
    rootEl.value
      ?.querySelector('.ui-select__option--active, .ui-select__option')
      ?.focus?.();
  });
}

function toggle() {
  if (props.disabled) return;
  if (isOpen.value) {
    close();
    triggerEl.value?.focus();
  } else {
    open();
  }
}

function selectOption(value) {
  emit('update:modelValue', value);
  close();
  nextTick(() => triggerEl.value?.focus());
}

function handleWindowPointerDown(event) {
  if (!rootEl.value?.contains(event.target)) {
    close();
  }
}

function handleKeydown(event) {
  if (event.key === 'Escape' && isOpen.value) {
    event.stopPropagation();
    close();
    triggerEl.value?.focus();
  }
}

onMounted(() => {
  window.addEventListener('pointerdown', handleWindowPointerDown);
  window.addEventListener('keydown', handleKeydown);
});
onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handleWindowPointerDown);
  window.removeEventListener('keydown', handleKeydown);
});
</script>

<template>
  <div
    ref="rootEl"
    class="ui-select"
    :class="{
      'ui-select--open': isOpen,
      'ui-select--disabled': disabled,
      'ui-select--top': placement === 'top'
    }"
  >
    <button
      ref="triggerEl"
      type="button"
      class="ui-select__trigger"
      :disabled="disabled"
      aria-haspopup="listbox"
      :aria-expanded="isOpen ? 'true' : 'false'"
      @click="toggle"
    >
      <span class="ui-select__text">
        <strong>{{ selectedOption?.label || placeholder }}</strong>
        <small v-if="selectedOption?.description">{{ selectedOption.description }}</small>
      </span>
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path
          d="M7 14 12 9l5 5"
          fill="none"
          stroke="currentColor"
          stroke-linecap="round"
          stroke-linejoin="round"
          stroke-width="1.8"
        />
      </svg>
    </button>

    <Transition name="ui-select-panel">
      <div v-if="isOpen" class="ui-select__panel" role="listbox">
        <button
          v-for="option in options"
          :key="String(option.value)"
          type="button"
          class="ui-select__option"
          :class="{ 'ui-select__option--active': String(option.value) === String(modelValue) }"
          role="option"
          :aria-selected="String(option.value) === String(modelValue) ? 'true' : 'false'"
          @click="selectOption(option.value)"
        >
          <span class="ui-select__text">
            <strong>{{ option.label }}</strong>
            <small v-if="option.description">{{ option.description }}</small>
          </span>
        </button>
      </div>
    </Transition>
  </div>
</template>
