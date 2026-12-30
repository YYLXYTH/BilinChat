<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { dialogState, settleDialog } from '../../utils/dialog.js';
import UiButton from './Button.vue';

const panelEl = ref(null);
const inputEl = ref(null);
const inputValue = ref('');
const inputError = ref('');

let returnFocusEl = null;

const titleId = 'app-dialog-title';
const messageId = 'app-dialog-message';
const inputId = 'app-dialog-input';
const errorId = 'app-dialog-input-error';

const isPrompt = computed(() => dialogState.kind === 'prompt');
const isDanger = computed(() => dialogState.tone === 'danger');
const messageText = computed(() => dialogState.message.trim());

function getFocusable() {
	const root = panelEl.value;
	if (!root) {
		return [];
	}
	return Array.from(
		root.querySelectorAll(
			'a[href], button:not([disabled]), input:not([disabled]), textarea:not([disabled]), select:not([disabled]), [tabindex]:not([tabindex="-1"])'
		)
	).filter((el) => el.getClientRects().length > 0);
}

function cancel() {
	settleDialog(isPrompt.value ? null : false);
}

function accept() {
	if (isPrompt.value) {
		const prompt = dialogState.prompt;
		const value = inputValue.value;
		const label = prompt.label || '内容';
		if (prompt.required && !value.trim()) {
			inputError.value = `请输入${label}`;
			nextTick(() => inputEl.value?.focus());
			return;
		}
		const length = value.length;
		const min = Number(prompt.minLength || 0);
		const max = Number(prompt.maxLength || 0);
		if ((min > 0 && length < min) || (max > 0 && length > max)) {
			inputError.value =
				min > 0 && max > 0
					? `${label}长度需为 ${min}-${max} 个字符`
					: min > 0
						? `${label}至少需要 ${min} 个字符`
						: `${label}最多 ${max} 个字符`;
			nextTick(() => inputEl.value?.focus());
			return;
		}
		if (typeof prompt.validate === 'function') {
			const customError = prompt.validate(value);
			if (customError) {
				inputError.value = String(customError);
				nextTick(() => inputEl.value?.focus());
				return;
			}
		}
		settleDialog(value);
		return;
	}
	settleDialog(true);
}

watch(
	() => dialogState.open,
	async (open) => {
		if (open) {
			returnFocusEl = document.activeElement instanceof HTMLElement ? document.activeElement : null;
			inputError.value = '';
			inputValue.value = isPrompt.value ? String(dialogState.prompt.value || '') : '';
			await nextTick();
			const target = isPrompt.value
				? inputEl.value
				: panelEl.value?.querySelector('.app-dialog__footer .ui-button');
			target?.focus?.();
		} else {
			const target = returnFocusEl;
			returnFocusEl = null;
			await nextTick();
			if (target && document.contains(target)) {
				target.focus({ preventScroll: true });
			}
		}
	}
);

function handleWindowKeydown(event) {
	if (!dialogState.open) {
		return;
	}
	if (event.key === 'Escape') {
		event.preventDefault();
		event.stopImmediatePropagation();
		cancel();
		return;
	}
	if (event.key !== 'Tab') {
		return;
	}
	const focusable = getFocusable();
	if (!focusable.length) {
		event.preventDefault();
		panelEl.value?.focus?.();
		return;
	}
	const first = focusable[0];
	const last = focusable[focusable.length - 1];
	const active = document.activeElement;
	if (!panelEl.value?.contains(active)) {
		event.preventDefault();
		first.focus();
		return;
	}
	if (event.shiftKey && active === first) {
		event.preventDefault();
		last.focus();
	} else if (!event.shiftKey && active === last) {
		event.preventDefault();
		first.focus();
	}
}

function handleInput() {
	if (inputError.value) {
		inputError.value = '';
	}
}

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
				v-if="dialogState.open"
				class="modal-backdrop app-dialog-backdrop"
				role="presentation"
				@mousedown.self="cancel"
			>
				<section
					ref="panelEl"
					class="modal-panel app-dialog"
					:class="{ 'app-dialog--danger': isDanger }"
					role="dialog"
					aria-modal="true"
					:aria-labelledby="titleId"
					:aria-describedby="messageText ? messageId : undefined"
					tabindex="-1"
				>
					<header class="modal-panel__header app-dialog__header">
						<strong :id="titleId">{{ dialogState.title }}</strong>
						<UiButton
							variant="ghost"
							size="icon"
							aria-label="关闭弹窗"
							title="关闭"
							@click="cancel"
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

					<form class="app-dialog__form" novalidate @submit.prevent="accept">
						<div class="modal-panel__body app-dialog__body">
							<p v-if="messageText" :id="messageId" class="app-dialog__message">
								{{ messageText }}
							</p>

							<label v-if="isPrompt" class="field app-dialog__field" :for="inputId">
								<span>{{ dialogState.prompt.label || '请输入内容' }}</span>
								<input
									:id="inputId"
									ref="inputEl"
									v-model="inputValue"
									class="ui-input app-dialog__input"
									:class="{ 'app-dialog__input--invalid': inputError }"
									:type="dialogState.prompt.inputType"
									:placeholder="dialogState.prompt.placeholder"
									:autocomplete="dialogState.prompt.inputType === 'password' ? 'new-password' : 'off'"
									:minlength="dialogState.prompt.minLength || undefined"
									:maxlength="dialogState.prompt.maxLength || undefined"
									:aria-invalid="inputError ? 'true' : undefined"
									:aria-describedby="inputError ? errorId : undefined"
									@input="handleInput"
								/>
							</label>
							<p v-if="inputError" :id="errorId" class="app-dialog__error" role="alert">
								{{ inputError }}
							</p>
						</div>

						<footer class="modal-panel__footer app-dialog__footer">
							<UiButton
								v-if="dialogState.showCancel"
								variant="secondary"
								@click="cancel"
							>
								{{ dialogState.cancelText }}
							</UiButton>
							<UiButton
								type="submit"
								:variant="isDanger ? 'destructive' : 'default'"
								:class="{ 'app-dialog__confirm--danger': isDanger }"
							>
								{{ dialogState.confirmText }}
							</UiButton>
						</footer>
					</form>
				</section>
			</div>
		</Transition>
	</Teleport>
</template>
