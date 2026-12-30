import { reactive } from 'vue';

const DEFAULT_PROMPT = {
	label: '',
	placeholder: '',
	inputType: 'text',
	minLength: 0,
	maxLength: 200,
	required: true,
	value: '',
	validate: null
};

export const dialogState = reactive({
	open: false,
	kind: 'confirm',
	title: '',
	message: '',
	confirmText: '确认',
	cancelText: '取消',
	tone: 'default',
	showCancel: true,
	prompt: { ...DEFAULT_PROMPT }
});

let activeResolve = null;

function resetState(options = {}) {
	dialogState.kind = options.kind === 'prompt' ? 'prompt' : 'confirm';
	dialogState.title = String(options.title || '');
	dialogState.message = String(options.message || '');
	dialogState.confirmText = String(options.confirmText || (dialogState.kind === 'prompt' ? '确定' : '确认'));
	dialogState.cancelText = String(options.cancelText || '取消');
	dialogState.tone = options.tone === 'danger' ? 'danger' : 'default';
	dialogState.showCancel = options.showCancel !== false;
	dialogState.prompt = {
		...DEFAULT_PROMPT,
		...(options.prompt || {}),
		inputType: options.prompt?.inputType === 'password' ? 'password' : 'text'
	};
}

function resolveActive(result) {
	const resolve = activeResolve;
	activeResolve = null;
	dialogState.open = false;
	if (resolve) {
		resolve(result);
	}
}

export function settleDialog(result) {
	if (!dialogState.open && !activeResolve) {
		return;
	}
	resolveActive(result);
}

function openDialog(options, fallback) {
	if (activeResolve) {
		resolveActive(fallback);
	}
	resetState(options);
	return new Promise((resolve) => {
		activeResolve = resolve;
		dialogState.open = true;
	});
}

export function confirmDialog(options = {}) {
	return openDialog({ ...options, kind: 'confirm' }, false);
}

export function promptDialog(options = {}) {
	return openDialog({ ...options, kind: 'prompt' }, null);
}
