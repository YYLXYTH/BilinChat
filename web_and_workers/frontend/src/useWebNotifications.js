import { computed, ref } from 'vue';
import { playMessageSound } from './composables/useNotificationSound.js';

const SETTINGS_KEY = 'bilinchat.notify.settings';
const MUTED_KEY = 'bilinchat.notify.muted';
const PROMPT_SESSION_KEY = 'bilinchat.notify.promptSession';
const MAX_IN_PAGE_CARDS = 3;
const CARD_TTL_MS = 5000;
const NOTIFICATION_ICON = '/icon.png';

const soundEnabled = ref(true);
const desktopEnabled = ref(true);
const mutedRooms = ref([]);
const inPageCards = ref([]);
const promptDismissed = ref(false);
const permission = ref(
	typeof Notification !== 'undefined' ? Notification.permission : 'unsupported'
);
const supported = computed(() => typeof Notification !== 'undefined');

let loaded = false;
let cardSeq = 0;
let permissionPending = null;
const mutedSet = new Set();
const notifiedIds = new Set();
const cardTimers = new Map();
const cardClickHandlers = new Map();

function safeGet(key) {
	try {
		return localStorage.getItem(key);
	} catch {
		return null;
	}
}

function safeSet(key, value) {
	try {
		localStorage.setItem(key, value);
	} catch {
		// ignore storage failures
	}
}

function sessionGet(key) {
	try {
		return sessionStorage.getItem(key) || '';
	} catch {
		return '';
	}
}

function sessionSet(key, value) {
	try {
		sessionStorage.setItem(key, value);
	} catch {
		// ignore storage failures
	}
}

function ensureLoaded() {
	if (loaded || typeof window === 'undefined') {
		return;
	}
	loaded = true;

	try {
		const settings = JSON.parse(safeGet(SETTINGS_KEY) || '{}');
		if (typeof settings.sound === 'boolean') {
			soundEnabled.value = settings.sound;
		}
		if (typeof settings.desktop === 'boolean') {
			desktopEnabled.value = settings.desktop;
		}
	} catch {
		// ignore malformed settings
	}

	try {
		const muted = JSON.parse(safeGet(MUTED_KEY) || '[]');
		if (Array.isArray(muted)) {
			mutedRooms.value = muted.filter((item) => typeof item === 'string');
			for (const key of mutedRooms.value) {
				mutedSet.add(key);
			}
		}
	} catch {
		// ignore malformed muted list
	}

	promptDismissed.value = sessionGet(PROMPT_SESSION_KEY) === '1';

	if (typeof Notification !== 'undefined') {
		permission.value = Notification.permission;
	} else {
		permission.value = 'unsupported';
	}
}

function persistSettings() {
	safeSet(
		SETTINGS_KEY,
		JSON.stringify({
			sound: soundEnabled.value,
			desktop: desktopEnabled.value
		})
	);
}

function persistMuted() {
	safeSet(MUTED_KEY, JSON.stringify([...mutedSet]));
}

function setSoundEnabled(value) {
	ensureLoaded();
	soundEnabled.value = Boolean(value);
	persistSettings();
}

function refreshPermission() {
	ensureLoaded();
	if (typeof Notification === 'undefined') {
		permission.value = 'unsupported';
		return permission.value;
	}
	permission.value = Notification.permission;
	return permission.value;
}

async function requestPermission() {
	ensureLoaded();
	if (typeof Notification === 'undefined') {
		permission.value = 'unsupported';
		return 'unsupported';
	}
	if (Notification.permission === 'granted' || Notification.permission === 'denied') {
		permission.value = Notification.permission;
		return Notification.permission;
	}
	if (permissionPending) {
		return permissionPending;
	}
	permissionPending = (async () => {
		try {
			const result = await Notification.requestPermission();
			permission.value = result || Notification.permission;
		} catch {
			permission.value = Notification.permission;
		} finally {
			permissionPending = null;
		}
		if (permission.value === 'granted') {
			desktopEnabled.value = true;
		}
		persistSettings();
		return permission.value;
	})();
	return permissionPending;
}

async function setDesktopEnabled(value) {
	ensureLoaded();
	if (!value) {
		desktopEnabled.value = false;
		persistSettings();
		return false;
	}
	if (typeof Notification === 'undefined') {
		desktopEnabled.value = false;
		permission.value = 'unsupported';
		persistSettings();
		return false;
	}
	const result =
		Notification.permission === 'granted'
			? 'granted'
			: await requestPermission();
	desktopEnabled.value = result === 'granted';
	persistSettings();
	return desktopEnabled.value;
}

function dismissPermissionPrompt() {
	ensureLoaded();
	promptDismissed.value = true;
	sessionSet(PROMPT_SESSION_KEY, '1');
}

/** True while we should ask the user for the browser notification permission. */
const showPermissionPrompt = computed(
	() =>
		supported.value &&
		permission.value === 'default' &&
		desktopEnabled.value &&
		!promptDismissed.value
);

/** Whether the first-interaction auto request should still run this session. */
function shouldAutoRequestPermission() {
	ensureLoaded();
	return (
		supported.value &&
		permission.value === 'default' &&
		desktopEnabled.value &&
		sessionGet(PROMPT_SESSION_KEY) !== '1'
	);
}

function markAutoPrompted() {
	promptDismissed.value = true;
	sessionSet(PROMPT_SESSION_KEY, '1');
}

function removeCard(id) {
	const timer = cardTimers.get(id);
	if (timer) {
		clearTimeout(timer);
		cardTimers.delete(id);
	}
	inPageCards.value = inPageCards.value.filter((card) => card.id !== id);
}

function pushInPageCard({ title, body, roomKey, onClick }) {
	const id = ++cardSeq;
	const card = {
		id,
		title: title || 'BilinChat',
		body: body || '你有一条新消息',
		roomKey: roomKey || '',
		createdAt: Date.now()
	};
	const next = [...inPageCards.value, card];
	while (next.length > MAX_IN_PAGE_CARDS) {
		const dropped = next.shift();
		const droppedTimer = cardTimers.get(dropped.id);
		if (droppedTimer) {
			clearTimeout(droppedTimer);
			cardTimers.delete(dropped.id);
		}
	}
	inPageCards.value = next;
	cardTimers.set(
		id,
		setTimeout(() => {
			removeCard(id);
		}, CARD_TTL_MS)
	);
	// Keep the click handler out of reactive state.
	cardClickHandlers.set(id, typeof onClick === 'function' ? onClick : null);
	return id;
}

function dismissInPageCard(id) {
	cardClickHandlers.delete(id);
	removeCard(id);
}

function openInPageCard(id) {
	const handler = cardClickHandlers.get(id);
	dismissInPageCard(id);
	try {
		window.focus();
	} catch {
		// ignore focus errors
	}
	try {
		handler?.();
	} catch {
		// ignore navigation errors
	}
}

function dismissAllInPageCards() {
	for (const card of [...inPageCards.value]) {
		dismissInPageCard(card.id);
	}
}

function dismissRoomCards(roomKey) {
	if (!roomKey) {
		return;
	}
	for (const card of [...inPageCards.value]) {
		if (card.roomKey === roomKey) {
			dismissInPageCard(card.id);
		}
	}
}

function isRoomMuted(roomKey) {
	ensureLoaded();
	return mutedRooms.value.includes(roomKey);
}

function toggleRoomMuted(roomKey) {
	ensureLoaded();
	if (!roomKey) {
		return false;
	}
	if (mutedSet.has(roomKey)) {
		mutedSet.delete(roomKey);
	} else {
		mutedSet.add(roomKey);
	}
	mutedRooms.value = [...mutedSet];
	persistMuted();
	return isRoomMuted(roomKey);
}

/**
 * Deliver a new-message notification.
 * - Sound plays when enabled.
 * - System notification is used when desktop notifications are enabled and
 *   permission is granted.
 * - Otherwise (permission not granted / unsupported / construction failed) an
 *   in-page card is stacked bottom-right for ~5s.
 * - If the user explicitly disabled desktop notifications, only sound plays.
 * @returns {boolean} true when at least one channel handled the notification
 */
function notify({ messageId, roomKey, title, body, tag, onClick }) {
	ensureLoaded();
	if (messageId !== undefined && messageId !== null) {
		if (notifiedIds.has(messageId)) {
			return false;
		}
		if (notifiedIds.size > 500) {
			notifiedIds.clear();
		}
		notifiedIds.add(messageId);
	}
	if (isRoomMuted(roomKey)) {
		return false;
	}

	let delivered = false;

	if (soundEnabled.value) {
		playMessageSound();
		delivered = true;
	}

	if (!desktopEnabled.value) {
		// Explicitly disabled by the user: no system notification, no in-page card.
		return delivered;
	}

	let systemShown = false;
	const browserPermission =
		typeof Notification !== 'undefined' ? Notification.permission : 'unsupported';
	permission.value = browserPermission;

	if (browserPermission === 'granted') {
		try {
			const notification = new Notification(title || 'BilinChat', {
				body: body || '你有一条新消息',
				tag: tag || `room:${roomKey}`,
				icon: NOTIFICATION_ICON,
				badge: NOTIFICATION_ICON,
				silent: true
			});
			notification.onclick = (event) => {
				event?.preventDefault?.();
				try {
					window.focus();
				} catch {
					// ignore focus errors
				}
				try {
					notification.close();
				} catch {
					// ignore close errors
				}
				onClick?.();
			};
			notification.onshow = () => {
				// no-op: presence of the instance is enough
			};
			notification.onerror = () => {
				pushInPageCard({ title, body, roomKey, onClick });
			};
			systemShown = true;
			delivered = true;
		} catch {
			// Some browsers only allow notifications from a service worker; fall back to the in-page card.
			systemShown = false;
		}
	}

	if (!systemShown) {
		pushInPageCard({ title, body, roomKey, onClick });
		delivered = true;
	}

	return delivered;
}

if (typeof window !== 'undefined') {
	ensureLoaded();
}

export function useWebNotifications() {
	ensureLoaded();
	return {
		soundEnabled,
		desktopEnabled,
		permission,
		mutedRooms,
		supported,
		inPageCards,
		showPermissionPrompt,
		notify,
		setSoundEnabled,
		setDesktopEnabled,
		requestPermission,
		refreshPermission,
		dismissPermissionPrompt,
		shouldAutoRequestPermission,
		markAutoPrompted,
		dismissInPageCard,
		openInPageCard,
		dismissRoomCards,
		dismissAllInPageCards,
		isRoomMuted,
		toggleRoomMuted
	};
}
