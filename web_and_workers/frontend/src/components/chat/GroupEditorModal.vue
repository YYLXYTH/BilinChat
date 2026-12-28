<script setup>
import { nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import UiAvatar from '../ui/Avatar.vue';
import UiButton from '../ui/Button.vue';
import UiInput from '../ui/Input.vue';

const props = defineProps({
  open: {
    type: Boolean,
    default: false
  },
  form: {
    type: Object,
    required: true
  },
  saving: {
    type: Boolean,
    default: false
  },
  uploading: {
    type: Boolean,
    default: false
  },
  uploadsEnabled: {
    type: Boolean,
    default: true
  }
});

const emit = defineEmits(['close', 'save', 'pick-avatar']);

const nameInputEl = ref(null);
const fileInputEl = ref(null);

function requestClose() {
	if (props.saving) {
		return;
	}
	emit('close');
}

function submit() {
	if (props.saving || props.uploading) {
		return;
	}
	emit('save');
}

function openAvatarPicker() {
	if (!props.uploadsEnabled || props.uploading) {
		return;
	}
	fileInputEl.value?.click();
}

function handleAvatarChange(event) {
	const input = event.target;
	const file = input.files?.[0];
	if (input) {
		input.value = '';
	}
	if (file) {
		emit('pick-avatar', file);
	}
}

function handleWindowKeydown(event) {
	if (event.key === 'Escape' && props.open) {
		event.stopPropagation();
		requestClose();
	}
}

watch(
	() => props.open,
	(isOpen) => {
		if (isOpen) {
			nextTick(() => {
				nameInputEl.value?.focus?.();
			});
		}
	}
);

onMounted(() => {
	window.addEventListener('keydown', handleWindowKeydown);
});

onBeforeUnmount(() => {
	window.removeEventListener('keydown', handleWindowKeydown);
});
</script>

<template>
  <Teleport to="body">
    <Transition name="chat-fade">
      <div
        v-if="open"
        class="modal-backdrop"
        role="presentation"
        @mousedown.self="requestClose"
      >
        <section
          class="modal-panel"
          role="dialog"
          aria-modal="true"
          aria-labelledby="group-editor-title"
        >
          <header class="modal-panel__header">
            <strong id="group-editor-title">编辑群组</strong>
            <UiButton
              variant="ghost"
              size="icon"
              aria-label="关闭编辑群组"
              title="关闭"
              :disabled="saving"
              @click="requestClose"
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

          <form class="modal-panel__body" @submit.prevent="submit">
            <input
              ref="fileInputEl"
              type="file"
              class="group-editor__file"
              accept="image/*"
              @change="handleAvatarChange"
            />

            <div class="group-editor__avatar">
              <button
                type="button"
                class="group-editor__avatar-btn"
                :disabled="!uploadsEnabled || uploading || saving"
                :aria-label="uploadsEnabled ? '更换群头像' : '当前站点未启用文件上传'"
                :title="uploadsEnabled ? '更换群头像' : '当前站点未启用文件上传'"
                @click="openAvatarPicker"
              >
                <UiAvatar
                  :src="form.avatarUrl"
                  :fallback="form.name || '群'"
                  size="lg"
                />
              </button>
              <span
                class="group-editor__avatar-hint"
                :class="{ 'group-editor__avatar-hint--disabled': !uploadsEnabled }"
              >
                {{
                  !uploadsEnabled
                    ? '当前站点未启用文件上传'
                    : uploading
                      ? '头像上传中…'
                      : '点击更换群头像'
                }}
              </span>
            </div>

            <label class="field">
              <span>群组名称</span>
              <UiInput
                ref="nameInputEl"
                :model-value="form.name"
                type="text"
                maxlength="60"
                autocomplete="off"
                placeholder="输入群组名称"
                :disabled="saving"
                @update:model-value="form.name = $event"
              />
            </label>

            <label class="field">
              <span>群简介</span>
              <textarea
                v-model="form.description"
                class="group-editor__textarea"
                rows="2"
                maxlength="500"
                placeholder="介绍这个群组的用途（选填）"
                :disabled="saving"
              ></textarea>
            </label>

            <label class="field">
              <span>群公告</span>
              <textarea
                v-model="form.announcement"
                class="group-editor__textarea"
                rows="4"
                maxlength="2000"
                placeholder="填写群公告，群成员将在群面板与公告页看到（选填）"
                :disabled="saving"
              ></textarea>
            </label>
          </form>

          <footer class="modal-panel__footer">
            <UiButton variant="secondary" :disabled="saving" @click="requestClose">
              取消
            </UiButton>
            <UiButton
              :disabled="saving || uploading || !String(form.name || '').trim()"
              @click="submit"
            >
              {{ saving ? '保存中…' : '保存' }}
            </UiButton>
          </footer>
        </section>
      </div>
    </Transition>
  </Teleport>
</template>
