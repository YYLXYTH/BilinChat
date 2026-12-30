import { computed, ref } from 'vue';

export const THEME_STORAGE_KEY = 'bilinchat.theme';
export const THEME_MODES = [
	{ value: 'system', label: '跟随系统', description: '自动匹配系统深浅色' },
	{ value: 'light', label: '浅色', description: '明亮、干净的浅色界面' },
	{ value: 'dark', label: '深色', description: '适合夜间与长时间使用' }
];

const THEME_COLORS = {
	light: '#ffffff',
	dark: '#1c1d21'
};
let themeSwitchTimer = null;

function readStoredMode() {
	try {
		const value = localStorage.getItem(THEME_STORAGE_KEY);
		return THEME_MODES.some((mode) => mode.value === value) ? value : 'system';
	} catch {
		return 'system';
	}
}

const mode = ref(typeof window === 'undefined' ? 'system' : readStoredMode());
const resolved = ref('light');
const media =
	typeof window !== 'undefined' && typeof window.matchMedia === 'function'
		? window.matchMedia('(prefers-color-scheme: dark)')
		: null;
let initialized = false;

function resolveTheme(nextMode) {
	if (nextMode === 'dark' || nextMode === 'light') {
		return nextMode;
	}
	return media?.matches ? 'dark' : 'light';
}

export function applyTheme() {
	if (typeof document === 'undefined') {
		return;
	}
	const nextResolved = resolveTheme(mode.value);
	const changed = resolved.value !== nextResolved;
	resolved.value = nextResolved;
	const root = document.documentElement;
	if (changed && typeof window !== 'undefined') {
		root.classList.add('theme-switching');
		window.clearTimeout(themeSwitchTimer);
		themeSwitchTimer = window.setTimeout(() => {
			root.classList.remove('theme-switching');
		}, 260);
	}
	root.dataset.theme = nextResolved;
	root.style.colorScheme = nextResolved;
	const meta = document.querySelector('meta[name="theme-color"]');
	if (meta) {
		meta.setAttribute('content', THEME_COLORS[nextResolved]);
	}
}

function handleSystemChange() {
	if (mode.value === 'system') {
		applyTheme();
	}
}

export function initTheme() {
	applyTheme();
	if (initialized) {
		return;
	}
	initialized = true;
	media?.addEventListener?.('change', handleSystemChange);
}

export function setThemeMode(nextMode) {
	const clean = THEME_MODES.some((item) => item.value === nextMode)
		? nextMode
		: 'system';
	mode.value = clean;
	try {
		localStorage.setItem(THEME_STORAGE_KEY, clean);
	} catch {
		// ignore storage failures
	}
	applyTheme();
}

export function toggleTheme() {
	setThemeMode(resolved.value === 'dark' ? 'light' : 'dark');
}

export const theme = {
	mode,
	resolved,
	isDark: computed(() => resolved.value === 'dark')
};
