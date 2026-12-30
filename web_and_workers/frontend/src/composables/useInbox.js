import { ref } from 'vue';
import api from '../api.js';
import { dispatchAuthInvalid, getStoredToken } from '../auth-storage.js';

const CHANNEL_NAME = 'bilinchat-inbox';
const LEADER_KEY = 'bilinchat.inbox.leader';
const DEVICE_KEY = 'bilinchat.deviceId';
const TICK_MS = 1000;
const LEADER_TTL_MS = 5000;
const PING_MS = 25000;
const RECONNECT_BASE_MS = 1000;
const RECONNECT_MAX_MS = 20000;
const WS_CLOSE_UNAUTHORIZED = 4401;
const WS_CLOSE_FORBIDDEN = 4403;

const inboxStatus = ref('idle');
const eventListeners = new Set();
const syncListeners = new Set();

let running = false;
let stopped = true;
let leader = false;
let everOpened = false;
let tabId = '';
let deviceId = '';
let channel = null;
let socket = null;
let tickTimer = null;
let pingTimer = null;
let reconnectTimer = null;
let attempt = 0;
let lastFrameAt = 0;

function randomId() {
	try {
		if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
			return crypto.randomUUID();
		}
	} catch {
		// fall through
	}
	return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;
}

export function getDeviceId() {
	if (deviceId) {
		return deviceId;
	}
	try {
		const stored = localStorage.getItem(DEVICE_KEY);
		if (stored) {
			deviceId = stored;
			return deviceId;
		}
		deviceId = `web-${randomId()}`;
		localStorage.setItem(DEVICE_KEY, deviceId);
		return deviceId;
	} catch {
		deviceId = `web-${randomId()}`;
		return deviceId;
	}
}

function readLock() {
	try {
		const raw = localStorage.getItem(LEADER_KEY);
		if (!raw) {
			return null;
		}
		const lock = JSON.parse(raw);
		if (!lock || typeof lock.id !== 'string' || typeof lock.expiresAt !== 'number') {
			return null;
		}
		return lock;
	} catch {
		return null;
	}
}

function writeLock() {
	try {
		localStorage.setItem(
			LEADER_KEY,
			JSON.stringify({ id: tabId, expiresAt: Date.now() + LEADER_TTL_MS })
		);
	} catch {
		// ignore
	}
}

function ownsLock() {
	const lock = readLock();
	return Boolean(lock && lock.id === tabId);
}

function otherLeaderAlive() {
	const lock = readLock();
	return Boolean(lock && lock.id !== tabId && lock.expiresAt > Date.now());
}

function broadcast(message) {
	try {
		channel?.postMessage(message);
	} catch {
		// ignore
	}
}

function setStatus(next) {
	if (inboxStatus.value !== next) {
		inboxStatus.value = next;
	}
	if (leader) {
		broadcast({ type: 'status', id: tabId, status: next });
	}
}

function emitLocalEvent(payload) {
	for (const listener of [...eventListeners]) {
		try {
			listener(payload);
		} catch (error) {
			console.error('inbox listener failed', error);
		}
	}
}

function emitLocalSync() {
	for (const listener of [...syncListeners]) {
		try {
			listener();
		} catch (error) {
			console.error('inbox sync listener failed', error);
		}
	}
}

function clearReconnectTimer() {
	if (reconnectTimer) {
		clearTimeout(reconnectTimer);
		reconnectTimer = null;
	}
}

function stopPing() {
	if (pingTimer) {
		clearInterval(pingTimer);
		pingTimer = null;
	}
}

function startPing() {
	stopPing();
	pingTimer = setInterval(() => {
		if (!socket || socket.readyState !== WebSocket.OPEN) {
			return;
		}
		if (lastFrameAt && Date.now() - lastFrameAt > 60000) {
			try {
				socket.close(4000, 'heartbeat-timeout');
			} catch {
				// ignore
			}
			return;
		}
		try {
			socket.send(JSON.stringify({ type: 'ping' }));
		} catch {
			// reconnect loop handles a dead socket
		}
	}, PING_MS);
}

function closeSocket() {
	clearReconnectTimer();
	stopPing();
	if (!socket) {
		return;
	}
	const current = socket;
	socket = null;
	try {
		current.close(1000, 'client-stop');
	} catch {
		// ignore
	}
}

function scheduleReconnect() {
	if (!leader || stopped || !running || reconnectTimer) {
		return;
	}
	setStatus('reconnecting');
	const backoff = Math.min(RECONNECT_MAX_MS, RECONNECT_BASE_MS * 2 ** attempt);
	const delay = Math.round(backoff * (0.75 + Math.random() * 0.5));
	attempt += 1;
	reconnectTimer = setTimeout(() => {
		reconnectTimer = null;
		connectSocket();
	}, delay);
}

function handleSocketMessage(event) {
	lastFrameAt = Date.now();
	let payload;
	try {
		payload = JSON.parse(event.data);
	} catch {
		return;
	}
	if (!payload || typeof payload !== 'object') {
		return;
	}
	if (payload.type === 'pong' || payload.type === 'ready') {
		return;
	}
	if (payload.type === 'event') {
		emitLocalEvent(payload);
		broadcast({ type: 'event', id: tabId, payload });
	}
}

function connectSocket() {
	if (!leader || stopped || !running || socket) {
		return;
	}
	if (!getStoredToken()) {
		setStatus('closed');
		return;
	}
	let nextSocket;
	try {
		nextSocket = new WebSocket(api.getInboxWebSocketUrl(getDeviceId()));
	} catch {
		scheduleReconnect();
		return;
	}
	socket = nextSocket;
	setStatus(attempt > 0 || everOpened ? 'reconnecting' : 'connecting');

	nextSocket.addEventListener('open', () => {
		if (socket !== nextSocket || !leader || stopped) {
			return;
		}
		attempt = 0;
		everOpened = true;
		lastFrameAt = Date.now();
		setStatus('open');
		startPing();
		emitLocalSync();
		broadcast({ type: 'sync', id: tabId });
	});

	nextSocket.addEventListener('message', handleSocketMessage);

	nextSocket.addEventListener('close', (event) => {
		if (socket !== nextSocket) {
			return;
		}
		socket = null;
		stopPing();
		if (stopped || !leader) {
			return;
		}
		const code = Number(event?.code || 0);
		if (code === WS_CLOSE_UNAUTHORIZED || code === WS_CLOSE_FORBIDDEN) {
			stopInbox();
			dispatchAuthInvalid(
				code === WS_CLOSE_UNAUTHORIZED
					? '登录状态已失效，请重新登录'
					: '当前账号无法继续接收实时消息，请重新登录'
			);
			return;
		}
		scheduleReconnect();
	});

	nextSocket.addEventListener('error', () => {
		// The close event drives reconnection.
	});
}

function stepDown() {
	leader = false;
	closeSocket();
	inboxStatus.value = 'connecting';
}

function becomeLeader() {
	if (!running || stopped) {
		return;
	}
	leader = true;
	attempt = 0;
	everOpened = false;
	writeLock();
	broadcast({
		type: 'leader',
		id: tabId,
		expiresAt: Date.now() + LEADER_TTL_MS
	});
	inboxStatus.value = 'connecting';
	broadcast({ type: 'status', id: tabId, status: inboxStatus.value });
	connectSocket();
}

function tick() {
	if (!running || stopped) {
		return;
	}
	if (leader) {
		writeLock();
		broadcast({
			type: 'leader',
			id: tabId,
			expiresAt: Date.now() + LEADER_TTL_MS
		});
		broadcast({ type: 'status', id: tabId, status: inboxStatus.value });
		if (!socket && !reconnectTimer) {
			connectSocket();
		}
		return;
	}
	if (otherLeaderAlive()) {
		return;
	}
	becomeLeader();
}

function handleBroadcast(event) {
	const message = event?.data;
	if (!message || typeof message !== 'object') {
		return;
	}
	switch (message.type) {
		case 'event':
			if (message.payload) {
				emitLocalEvent(message.payload);
			}
			break;
		case 'sync':
			if (!leader) {
				emitLocalSync();
			}
			break;
		case 'leader':
			if (
				leader &&
				typeof message.id === 'string' &&
				message.id !== tabId &&
				message.id < tabId
			) {
				stepDown();
			}
			break;
		case 'status':
			if (!leader && typeof message.status === 'string') {
				inboxStatus.value = message.status;
			}
			break;
		case 'leader-leave':
			if (!leader) {
				const lock = readLock();
				if (!lock || lock.id === message.id || lock.expiresAt <= Date.now()) {
					tick();
				}
			}
			break;
		default:
			break;
	}
}

function handlePageHide() {
	if (!leader) {
		return;
	}
	if (ownsLock()) {
		try {
			localStorage.removeItem(LEADER_KEY);
		} catch {
			// ignore
		}
	}
	broadcast({ type: 'leader-leave', id: tabId });
	closeSocket();
	leader = false;
}

export function startInbox() {
	if (running || typeof window === 'undefined') {
		return;
	}
	running = true;
	stopped = false;
	leader = false;
	everOpened = false;
	attempt = 0;
	tabId = `tab-${randomId()}`;
	getDeviceId();

	if (typeof BroadcastChannel !== 'undefined') {
		try {
			channel = new BroadcastChannel(CHANNEL_NAME);
			channel.addEventListener('message', handleBroadcast);
		} catch {
			channel = null;
		}
	}

	window.addEventListener('pagehide', handlePageHide);
	window.addEventListener('pageshow', handlePageShow);
	tickTimer = setInterval(tick, TICK_MS);
	tick();
}

export function stopInbox() {
	if (!running) {
		return;
	}
	running = false;
	stopped = true;
	if (tickTimer) {
		clearInterval(tickTimer);
		tickTimer = null;
	}
	closeSocket();
	if (leader) {
		if (ownsLock()) {
			try {
				localStorage.removeItem(LEADER_KEY);
			} catch {
				// ignore
			}
		}
		broadcast({ type: 'leader-leave', id: tabId });
		leader = false;
	}
	window.removeEventListener('pagehide', handlePageHide);
	window.removeEventListener('pageshow', handlePageShow);
	try {
		channel?.close();
	} catch {
		// ignore
	}
	channel = null;
	inboxStatus.value = 'idle';
}

function handlePageShow() {
	if (!running || stopped) {
		return;
	}
	reconnectInboxIfUnhealthy();
}

export function reconnectInboxIfUnhealthy(maxSilenceMs = 60000) {
	if (!running || stopped) {
		return;
	}
	if (!leader) {
		if (!otherLeaderAlive()) becomeLeader();
		return;
	}
	if (
		socket &&
		socket.readyState === WebSocket.OPEN &&
		lastFrameAt &&
		Date.now() - lastFrameAt <= maxSilenceMs
	) {
		return;
	}
	reconnectInboxNow();
}

export function reconnectInboxNow() {
	if (!running || stopped) {
		return;
	}
	if (leader) {
		attempt = 0;
		closeSocket();
		connectSocket();
		return;
	}
	if (!otherLeaderAlive()) {
		becomeLeader();
	}
}

export function subscribeInbox(handler) {
	eventListeners.add(handler);
	return () => {
		eventListeners.delete(handler);
	};
}

export function onInboxSyncNeeded(handler) {
	syncListeners.add(handler);
	return () => {
		syncListeners.delete(handler);
	};
}

export function isInboxLeader() {
	return !running || stopped || leader || !otherLeaderAlive();
}

export { inboxStatus };
