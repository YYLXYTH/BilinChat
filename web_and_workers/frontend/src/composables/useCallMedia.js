// Shared Cloudflare Realtime SFU media engine for the in-app CallOverlay.
// Two RTCPeerConnections per call: producer (client offer -> SFU answer) and
// consumer (SFU offer -> client answer).
import { computed, markRaw, reactive, ref } from 'vue';
import {
	classifyMediaError,
	classifySfuError,
	isCallEndedError,
	normalizeMediaKind
} from '../utils/mediaErrors.js';
import { acquireCallSession } from '../utils/mediaControl.js';

const SYNC_INTERVAL_MS = 1700;
const ICE_GATHER_TIMEOUT_MS = 10000;
const ROLE_FOR_KIND = { audio: 'mic', video: 'camera', screen: 'screen' };

function safe(fn, fallback = undefined) {
	try {
		return fn();
	} catch {
		return fallback;
	}
}

function isLocalTrack(value) {
	return Boolean(value && typeof value.stop === 'function' && typeof value.kind === 'string');
}

function stopLocalTrack(track) {
	if (!track || typeof track.stop !== 'function') return;
	try {
		track.stop();
	} catch {
		// already stopped
	}
}

function closePeerConnection(pc) {
	if (!pc || typeof pc.close !== 'function') return;
	try {
		pc.close();
	} catch {
		// already closed
	}
}

// Tracks acquired while any call capture session is live are registered on the
// session so pagehide/dispose/late permission prompts can always release them.
const captureState = {
	sessions: new Set(),
	patched: false,
	mediaDeviceRestore: []
};

function isCaptureLive(session) {
	return Boolean(session && !session.closed && captureState.sessions.has(session));
}

function trackAcquiredStream(native, thisArg, args, bound) {
	const result = native.apply(thisArg, args);
	const handleStream = (stream) => {
		const tracks = safe(() => stream?.getTracks?.(), []) || [];
		const live = bound.filter(isCaptureLive);
		if (live.length === 0) {
			for (const track of tracks) {
				if (isLocalTrack(track)) stopLocalTrack(track);
			}
			return stream;
		}
		for (const session of live) {
			for (const track of tracks) {
				if (isLocalTrack(track)) session.tracks.add(track);
			}
		}
		return stream;
	};
	if (result && typeof result.then === 'function') return result.then(handleStream);
	return handleStream(result);
}

function installMediaDevicePatches() {
	if (captureState.patched) return;
	if (typeof navigator === 'undefined') return;
	const devices = safe(() => navigator.mediaDevices, null);
	if (!devices) return;
	const restore = [];
	for (const method of ['getUserMedia', 'getDisplayMedia']) {
		const native = safe(() => devices[method], null);
		if (typeof native !== 'function') continue;
		const ownDescriptor = safe(() => Object.getOwnPropertyDescriptor(devices, method), undefined);
		if (ownDescriptor && ownDescriptor.configurable === false) continue;
		const wrapped = function (...args) {
			const bound = Array.from(captureState.sessions);
			return trackAcquiredStream(native, this, args, bound);
		};
		let installed = false;
		try {
			Object.defineProperty(devices, method, {
				configurable: true,
				enumerable: true,
				writable: true,
				value: wrapped
			});
			installed = true;
		} catch {
			try {
				devices[method] = wrapped;
				installed = true;
			} catch {
				installed = false;
			}
		}
		if (!installed) continue;
		restore.push(() => {
			try {
				if (ownDescriptor) Object.defineProperty(devices, method, ownDescriptor);
				else delete devices[method];
			} catch {
				// ignore restore failures
			}
		});
	}
	captureState.mediaDeviceRestore = restore;
	captureState.patched = restore.length > 0;
}

function uninstallMediaDevicePatches() {
	for (const restore of captureState.mediaDeviceRestore) restore();
	captureState.mediaDeviceRestore = [];
	captureState.patched = false;
}

function syncCapturePatches() {
	if (captureState.sessions.size > 0) installMediaDevicePatches();
	else uninstallMediaDevicePatches();
}

function createCaptureSession() {
	const session = {
		closed: false,
		tracks: new Set(),
		close() {
			if (session.closed) return;
			session.closed = true;
			captureState.sessions.delete(session);
			for (const track of session.tracks) stopLocalTrack(track);
			session.tracks.clear();
			syncCapturePatches();
		}
	};
	captureState.sessions.add(session);
	syncCapturePatches();
	return session;
}

export function clearLocalMediaTracks() {
	for (const session of captureState.sessions) {
		for (const track of session.tracks) stopLocalTrack(track);
	}
}

function createApiError(response, payload) {
	const error = new Error(String(payload?.error || payload?.message || `请求失败 (${response?.status || 0})`));
	error.status = Number(response?.status || 0);
	error.code = String(payload?.code || '');
	error.payload = payload;
	return error;
}

async function apiRequest(url, { method = 'POST', headers = {}, body } = {}) {
	const init = { method, headers: { accept: 'application/json', ...headers } };
	if (body !== undefined) {
		init.headers['Content-Type'] = 'application/json';
		init.body = JSON.stringify(body);
	}
	const response = await fetch(url, init);
	let payload = null;
	try {
		payload = await response.json();
	} catch {
		payload = null;
	}
	if (!response.ok) throw createApiError(response, payload);
	return payload || {};
}

function createPeerConnection(iceServers) {
	const Ctor = globalThis.RTCPeerConnection;
	if (typeof Ctor !== 'function') throw new Error('当前浏览器不支持 WebRTC');
	const pc = new Ctor({
		iceServers: Array.isArray(iceServers) ? iceServers : [],
		bundlePolicy: 'max-bundle'
	});
	return pc;
}

function waitForIceComplete(pc, timeoutMs = ICE_GATHER_TIMEOUT_MS) {
	if (pc.iceGatheringState === 'complete' || /a=candidate:/i.test(String(pc.localDescription?.sdp || ''))) {
		return Promise.resolve();
	}
	return new Promise((resolve) => {
		let settled = false;
		const finish = () => {
			if (settled) return;
			settled = true;
			clearTimeout(timer);
			try {
				pc.removeEventListener('icegatheringstatechange', check);
			} catch {
				// ignore
			}
			resolve();
		};
		const check = () => {
			if (pc.iceGatheringState === 'complete' || /a=candidate:/i.test(String(pc.localDescription?.sdp || ''))) {
				finish();
			}
		};
		const timer = setTimeout(finish, timeoutMs);
		try {
			pc.addEventListener('icegatheringstatechange', check);
		} catch {
			pc.onicegatheringstatechange = check;
		}
		check();
	});
}

function makeAudioConstraints() {
	return {
		echoCancellation: true,
		noiseSuppression: true,
		autoGainControl: true
	};
}

function describeCaptureError(kind, error) {
	const info = classifyMediaError(kind, error);
	// Browsers report dismissing the screen picker as NotAllowedError.
	if (kind === 'screen' && /notallowederror/i.test(String(error?.name || '')) && !info.cancelled) {
		return { ...info, reason: 'cancelled', text: '已取消屏幕共享，点击重试' };
	}
	return info;
}

export function useCallMedia(options = {}) {
	const phase = ref('idle'); // idle | connecting | joined | reconnecting | ended | error
	const joinError = ref('');
	const joinErrorCode = ref('');
	const joinErrorDetail = ref('');
	const roomNotice = ref(null); // { kind, text, retryable }
	const connectionState = ref('connected');
	const autoplayBlocked = ref(false);
	const waiting = ref(false);
	const errors = reactive({ audio: null, video: null, screen: null });
	const busy = reactive({ join: false, audio: false, video: false, screen: false, audioResume: false });
	const selfState = reactive({
		id: '',
		name: '',
		picture: '',
		audioOn: false,
		videoOn: false,
		screenOn: false,
		videoTrack: null,
		screenTrack: null,
		screenAudioOn: false
	});
	const remotes = ref([]);

	let epoch = 0;
	let startSeq = 0;
	let activeSession = null;
	let boundWindow = null;
	let context = null;
	let mediaControlToken = '';
	let callKind = 'voice';
	let screenAutoPrompted = false;
	let opChain = Promise.resolve();
	let syncTimer = null;
	let syncInFlight = false;
	let retryTimer = null;
	let recoverFailures = 0;
	let lastAutoRejoinAt = 0;
	let lastStartOptions = null;
	let publisherBusyCount = 0;
	const teardownTimers = new Set();
	// role -> { kind, role, track, transceiver, publicationId, stream }
	const localPubs = new Map();
	// mid -> { pubId, userId, kind, role, track }
	const remoteTracksByMid = new Map();
	const audioElements = new Map(); // track.id -> HTMLAudioElement

	const connected = computed(() => phase.value === 'joined' || phase.value === 'reconnecting');
	const connecting = computed(() => phase.value === 'connecting');
	const canControl = computed(() => phase.value === 'joined' || phase.value === 'reconnecting');

	function resetSelfState() {
		selfState.id = '';
		selfState.name = '';
		selfState.picture = '';
		selfState.audioOn = false;
		selfState.videoOn = false;
		selfState.screenOn = false;
		selfState.videoTrack = null;
		selfState.screenTrack = null;
		selfState.screenAudioOn = false;
	}

	function resetErrors() {
		errors.audio = null;
		errors.video = null;
		errors.screen = null;
	}

	function resetMediaState() {
		resetSelfState();
		resetErrors();
		remotes.value = [];
		localPubs.clear();
		remoteTracksByMid.clear();
		for (const el of audioElements.values()) {
			try {
				el.pause();
				el.srcObject = null;
				el.remove?.();
			} catch {
				// ignore
			}
		}
		audioElements.clear();
	}

	function stateKeyFor(kind) {
		return kind === 'audio' ? 'audioOn' : kind === 'video' ? 'videoOn' : 'screenOn';
	}

	function syncSelfFlags() {
		const audio = localPubs.get('mic');
		const video = localPubs.get('camera');
		const screen = localPubs.get('screen');
		selfState.audioOn = Boolean(audio?.track && audio.track.readyState !== 'ended');
		selfState.videoOn = Boolean(video?.track && video.track.readyState !== 'ended');
		selfState.screenOn = Boolean(screen?.track && screen.track.readyState !== 'ended');
		selfState.videoTrack = video?.track ? markRaw(video.track) : null;
		selfState.screenTrack = screen?.track ? markRaw(screen.track) : null;
		selfState.screenAudioOn = false;
		if (selfState.audioOn) errors.audio = null;
		if (selfState.videoOn) errors.video = null;
		if (selfState.screenOn) errors.screen = null;
	}

	function ensureAudioElement(track) {
		if (!track || typeof document === 'undefined' || typeof Audio !== 'function') return;
		let entry = audioElements.get(track.id);
		if (!entry) {
			const el = new Audio();
			el.autoplay = true;
			el.srcObject = new MediaStream([track]);
			entry = { el, trackIds: new Set([track.id]) };
			audioElements.set(track.id, entry);
		}
		entry.el.srcObject = new MediaStream([track]);
		const played = entry.el.play?.();
		if (played && typeof played.catch === 'function') {
			played.catch(() => {
				autoplayBlocked.value = true;
			});
		}
	}

	function rebuildRemoteState(participants = [], publications = []) {
		const selfId = Number(selfState.id || context?.ownUserId || 0);
		const pubMap = new Map();
		for (const pub of publications || []) {
			if (!pub?.id) continue;
			pubMap.set(pub.id, pub);
		}
		// Clean up mids no longer subscribed / published.
		for (const [mid, info] of remoteTracksByMid.entries()) {
			if (!pubMap.has(info.pubId) || !info.track || info.track.readyState === 'ended') {
				if (info.track || remoteTracksByMid.has(mid)) {
					// Keep mids that are still subscribed awaiting ontrack; only drop
					// stale publications or ended tracks.
				}
				if (!pubMap.has(info.pubId) || info.track?.readyState === 'ended') {
					remoteTracksByMid.delete(mid);
				}
			}
		}

		const byUser = new Map();
		for (const p of participants || []) {
			const uid = Number(p.userId || 0);
			if (!uid || (selfId && uid === selfId)) continue;
			if (!byUser.has(uid)) {
				byUser.set(uid, {
					id: String(uid),
					userId: String(uid),
					name: String(p.name || `用户 ${uid}`),
					picture: '',
					isHost: Boolean(p.isCreator),
					audioOn: false,
					videoOn: false,
					videoTrack: null,
					screenOn: false,
					screenTrack: null,
					screenAudioOn: false,
					hasScreenAudioTrack: false
				});
			}
		}

		for (const [mid, info] of remoteTracksByMid.entries()) {
			const pub = pubMap.get(info.pubId);
			if (!pub || !info.track || info.track.readyState === 'ended') continue;
			const uid = Number(pub.userId || info.userId || 0);
			if (selfId && uid === selfId) continue;
			if (!byUser.has(uid)) {
				byUser.set(uid, {
					id: String(uid),
					userId: String(uid),
					name: `用户 ${uid}`,
					picture: '',
					isHost: false,
					audioOn: false,
					videoOn: false,
					videoTrack: null,
					screenOn: false,
					screenTrack: null,
					screenAudioOn: false,
					hasScreenAudioTrack: false
				});
			}
			const row = byUser.get(uid);
			if (info.role === 'camera') {
				row.videoOn = true;
				row.videoTrack = markRaw(info.track);
			} else if (info.role === 'screen') {
				row.screenOn = true;
				row.screenTrack = markRaw(info.track);
			} else if (info.role === 'mic') {
				row.audioOn = true;
			}
		}
		const rows = Array.from(byUser.values());
		rows.sort((a, b) => a.name.localeCompare(b.name, 'zh-Hans-CN') || a.id.localeCompare(b.id));
		remotes.value = rows;
	}

	async function sfuRequest(action, body, myEpoch = epoch) {
		if (!mediaControlToken || !context?.callId) {
			const err = new Error('缺少媒体控制凭证');
			err.status = 401;
			err.code = 'MEDIA_CONTROL_INVALID';
			throw err;
		}
		const data = await apiRequest(`/api/calls/${context.callId}/sfu/${action}`, {
			headers: { 'X-Media-Control': mediaControlToken },
			body
		});
		if (myEpoch !== epoch) return data;
		return data;
	}

	function enqueueOp(fn) {
		const run = opChain.then(fn, fn);
		opChain = run.then(
			() => undefined,
			() => undefined
		);
		return run;
	}

	function attachProducer(pc, myEpoch) {
		pc.onconnectionstatechange = () => {
			if (myEpoch !== epoch) return;
			if (pc.connectionState === 'connected') {
				connectionState.value = 'connected';
				recoverFailures = 0;
				if (phase.value === 'reconnecting') {
					phase.value = 'joined';
					roomNotice.value = null;
				}
			} else if (pc.connectionState === 'disconnected' || pc.connectionState === 'failed') {
				if (phase.value === 'joined' || (phase.value === 'reconnecting' && pc.connectionState === 'failed')) {
					phase.value = 'reconnecting';
					connectionState.value = pc.connectionState;
					roomNotice.value = {
						kind: 'recovering',
						text: pc.connectionState === 'failed' ? '媒体连接中断，请重试连接' : '媒体连接中断，正在自动恢复…',
						detail: '',
						retryable: pc.connectionState === 'failed'
					};
				}
			}
		};
	}

	function attachConsumer(pc, myEpoch) {
		pc.ontrack = (event) => {
			if (myEpoch !== epoch || !event?.track) return;
			const mid = String(event.transceiver?.mid ?? '');
			let info = mid ? remoteTracksByMid.get(mid) : null;
			if (!info) {
				// Fallback: infer role from track kind if mid mapping is not ready.
				info = {
					pubId: '',
					userId: 0,
					role: event.track.kind === 'audio' ? 'mic' : 'camera'
				};
			}
			info.track = event.track;
			if (mid) remoteTracksByMid.set(mid, info);
			event.track.addEventListener('ended', () => {
				if (myEpoch !== epoch) return;
				if (mid && remoteTracksByMid.get(mid)?.track === event.track) {
					remoteTracksByMid.delete(mid);
				}
				rebuildRemoteState(context?.participants || [], context?.publications || []);
			});
			if (event.track.kind === 'audio') ensureAudioElement(event.track);
			rebuildRemoteState(context?.participants || [], context?.publications || []);
		};
	}

	function findTransceiverByTrack(pc, track) {
		const list = safe(() => pc.getTransceivers(), []) || [];
		return list.find((tr) => tr.sender?.track === track || tr.sender?.track?.id === track?.id) || null;
	}

	async function performPublish(kind, stream, track, myEpoch) {
		const role = ROLE_FOR_KIND[kind] || 'mic';
		const pc = context?.producerPc;
		if (!pc || myEpoch !== epoch || !context?.generation) {
			stopLocalTrack(track);
			return false;
		}
		if (localPubs.get(role)?.track === track && localPubs.get(role)?.publicationId) {
			return true;
		}
		if (localPubs.get(role)?.publicationId) {
			await performUnpublish(role, myEpoch);
		}

		const transceiver = pc.addTransceiver(track, { direction: 'sendonly' });
		const entry = { kind, role, track, transceiver, publicationId: '', stream };
		localPubs.set(role, entry);
		track.addEventListener('ended', () => {
			if (myEpoch !== epoch) return;
			if (localPubs.get(role)?.track === track) {
				// Native end (browser stop-sharing button, device unplug).
				void enqueueOp(() => performUnpublish(role, myEpoch)).catch(() => {});
			}
		});

		try {
			const offer = await pc.createOffer();
			if (myEpoch !== epoch) return false;
			await pc.setLocalDescription(offer);
			await waitForIceComplete(pc);
			if (myEpoch !== epoch) return false;
			const fresh = findTransceiverByTrack(pc, track) || transceiver;
			const mid = String(fresh.mid ?? '');
			const localDescription = pc.localDescription;
			const data = await sfuRequest(
				'publish',
				{
					generation: context.generation,
					sessionDescription: { type: 'offer', sdp: localDescription?.sdp || offer.sdp },
					tracks: [{ kind, role, mid }]
				},
				myEpoch
			);
			if (myEpoch !== epoch) return false;
			await pc.setRemoteDescription(data.sessionDescription);
			if (myEpoch !== epoch) return false;
			const publications = Array.isArray(data.publications) ? data.publications : [];
			context.publications = publications;
			const mine = publications.find((p) => p.role === role && Number(p.userId) === Number(context.ownUserId));
			entry.publicationId = String(mine?.id || '');
			entry.mid = mid;
			if (kind === 'screen' && stream?.getAudioTracks?.().length) {
				// Screen audio (when present) is mixed only if mic is already on, to avoid
				// stealing the mic role on SFU. Keep screenAudioOn flag honest for local UI.
				selfState.screenAudioOn = false;
			}
			syncSelfFlags();
			return Boolean(selfState[stateKeyFor(kind)]);
		} catch (error) {
			if (localPubs.get(role)?.track === track) {
				localPubs.delete(role);
			}
			safe(() => transceiver.stop?.());
			stopLocalTrack(track);
			if (myEpoch !== epoch) return false;
			const handled = handleSfuError(error, myEpoch);
			if (handled === 'ended') return false;
			if (handled === 'recovering') {
				errors[kind] = { kind, reason: 'recovering', text: '媒体连接中断，请重试', retryable: true };
			} else if (error?.code === 'TRACK_ALREADY_PUBLISHED') {
				errors[kind] = describeCaptureError(kind, { name: 'AbortError', message: '该设备已在共享中，请重试' });
			} else {
				errors[kind] = describeCaptureError(kind, error);
			}
			syncSelfFlags();
			return false;
		}
	}

	async function performUnpublish(role, myEpoch) {
		const entry = localPubs.get(role);
		if (!entry) return;
		localPubs.delete(role);
		if (entry.transceiver) {
			try {
				if (context?.producerPc && !entry.transceiver.stopped) {
					context.producerPc.removeTrack?.(entry.transceiver.sender);
					// Explicitly stop transceiver only after unpublish completes below.
				}
			} catch {
				// ignore removeTrack failures
			}
		}
		if (entry.publicationId && context?.generation && myEpoch === epoch) {
			try {
				const data = await sfuRequest(
					'unpublish',
					{ generation: context.generation, publicationId: entry.publicationId },
					myEpoch
				);
				if (context && myEpoch === epoch && Array.isArray(data.publications)) {
					context.publications = data.publications;
				}
			} catch (error) {
				handleSfuError(error, myEpoch);
			}
		}
		try {
			entry.transceiver?.stop?.();
		} catch {
			// ignore
		}
		stopLocalTrack(entry.track);
		if (entry.stream && entry.stream !== entry.track) {
			for (const t of safe(() => entry.stream.getTracks(), []) || []) stopLocalTrack(t);
		}
		if (myEpoch === epoch) syncSelfFlags();
	}

	async function captureForKind(kind) {
		if (typeof navigator === 'undefined' || !navigator.mediaDevices) {
			throw new Error('当前环境不支持媒体采集');
		}
		if (kind === 'audio') {
			return navigator.mediaDevices.getUserMedia({ audio: makeAudioConstraints(), video: false });
		}
		if (kind === 'video') {
			return navigator.mediaDevices.getUserMedia({
				video: { width: { ideal: 1280 }, height: { ideal: 720 } },
				audio: false
			});
		}
		return navigator.mediaDevices.getDisplayMedia({ video: true, audio: true });
	}

	async function enableDeviceInternal(kind, myEpoch) {
		const normalized = normalizeMediaKind(kind);
		if (myEpoch !== epoch || !canControl.value) return false;
		if (selfState[stateKeyFor(normalized)]) {
			errors[normalized] = null;
			return true;
		}
		busy[normalized] = true;
		publisherBusyCount += 1;
		errors[normalized] = null;
		let stream = null;
		try {
			stream = await captureForKind(normalized);
			if (myEpoch !== epoch) {
				for (const t of safe(() => stream.getTracks(), []) || []) stopLocalTrack(t);
				return false;
			}
			const track = stream.getVideoTracks?.()?.[0] || stream.getAudioTracks?.()?.[0] || stream.getTracks()[0];
			if (!track) throw new Error('未获取到媒体轨道');
			const ok = await performPublish(normalized, stream, track, myEpoch);
			if (!ok && stream) {
				for (const t of safe(() => stream.getTracks(), []) || []) stopLocalTrack(t);
			}
			return ok;
		} catch (error) {
			if (stream) {
				for (const t of safe(() => stream.getTracks(), []) || []) stopLocalTrack(t);
			}
			if (myEpoch === epoch) errors[normalized] = describeCaptureError(normalized, error);
			return false;
		} finally {
			publisherBusyCount = Math.max(0, publisherBusyCount - 1);
			if (myEpoch === epoch) {
				busy[normalized] = false;
				syncSelfFlags();
			}
		}
	}

	function enterRecovering(info) {
		phase.value = 'reconnecting';
		connectionState.value = 'disconnected';
		roomNotice.value = {
			kind: 'recovering',
			text: info.text || '媒体连接中断，正在自动恢复…',
			detail: info.detail || '',
			retryable: true
		};
	}

	function scheduleAutoRejoin(myEpoch) {
		if (retryTimer || myEpoch !== epoch) return;
		const now = Date.now();
		if (now - lastAutoRejoinAt < 8000) return; // never tight-loop re-joins
		lastAutoRejoinAt = now;
		const delayMs = Math.min(1000 * 2 ** Math.min(recoverFailures, 3), 6000);
		retryTimer = setTimeout(() => {
			retryTimer = null;
			if (myEpoch !== epoch || (phase.value !== 'reconnecting' && phase.value !== 'error')) return;
			void recoverConnection({ silent: true });
		}, delayMs);
	}

	/**
	 * Central SFU failure handling for join / sync / publish / renegotiate.
	 * Returns 'ended' | 'recovering' | 'error'.
	 */
	function handleSfuError(error, myEpoch = epoch) {
		if (myEpoch !== epoch) return 'stale';
		const info = classifySfuError(error);
		if (info.kind === 'not-configured') {
			phase.value = 'error';
			joinError.value = info.text;
			joinErrorCode.value = 'CALL_NOT_CONFIGURED';
			joinErrorDetail.value = info.detail;
			teardown({ notifyServer: false, keepPhase: true });
			phase.value = 'error';
			return 'error';
		}
		if (info.ended) {
			phase.value = 'ended';
			roomNotice.value = { kind: 'ended', text: '通话已结束', detail: info.detail || '', retryable: false };
			options.onEnded?.(roomNotice.value);
			options.onRoomLeft?.(roomNotice.value);
			teardown({ notifyServer: false, keepPhase: true });
			phase.value = 'ended';
			return 'ended';
		}
		if (info.phase === 'reconnecting') {
			recoverFailures += 1;
			const exhausted = recoverFailures >= 4;
			enterRecovering({
				...info,
				text: exhausted ? '媒体连接恢复较慢，可点击“重试连接”' : info.text
			});
			if (!exhausted) scheduleAutoRejoin(myEpoch);
			console.warn('[call-media] SFU error, recovering:', info.detail || error);
			return 'recovering';
		}
		phase.value = 'error';
		joinError.value = info.text;
		joinErrorCode.value = String(error?.code || '');
		joinErrorDetail.value = info.detail || '';
		console.warn('[call-media] SFU error:', info.detail || error);
		return 'error';
	}

	function updateRoster(data) {
		if (!data || !context) return;
		if (Array.isArray(data.participants)) context.participants = data.participants;
		if (Array.isArray(data.publications)) context.publications = data.publications;
		rebuildRemoteState(context.participants || [], context.publications || []);
	}

	async function syncOnce(myEpoch) {
		if (myEpoch !== epoch || !context || phase.value === 'ended' || phase.value === 'idle') return;
		if (syncInFlight) return;
		syncInFlight = true;
		try {
			const data = await sfuRequest('sync', { generation: context.generation }, myEpoch);
			if (myEpoch !== epoch || !context) return;

			// Update mid -> publication mapping BEFORE applying the remote offer.
			const pubMap = new Map((data.publications || []).map((p) => [p.id, p]));
			const nextSubs = new Set();
			for (const sub of data.subscriptions || []) {
				const pub = pubMap.get(sub.pubId);
				if (!pub || !sub.mid) continue;
				const mid = String(sub.mid);
				nextSubs.add(mid);
				const prev = remoteTracksByMid.get(mid);
				remoteTracksByMid.set(mid, {
					pubId: pub.id,
					userId: Number(pub.userId || 0),
					role: pub.role,
					kind: pub.kind,
					track: prev?.track || null
				});
			}
			for (const mid of Array.from(remoteTracksByMid.keys())) {
				if (!nextSubs.has(mid)) remoteTracksByMid.delete(mid);
			}
			updateRoster(data);

			if (data.offer?.sdp && context.consumerPc) {
				const pc = context.consumerPc;
				await pc.setRemoteDescription(data.offer);
				if (myEpoch !== epoch) return;
				const answer = await pc.createAnswer();
				if (myEpoch !== epoch) return;
				await pc.setLocalDescription(answer);
				await waitForIceComplete(pc);
				if (myEpoch !== epoch) return;
				await sfuRequest(
					'renegotiate',
					{
						generation: context.generation,
						sessionDescription: { type: 'answer', sdp: pc.localDescription?.sdp || answer.sdp }
					},
					myEpoch
				);
			}
			if (myEpoch === epoch && phase.value === 'reconnecting') {
				const pcs = [context?.producerPc, context?.consumerPc].filter(Boolean);
				const pcOk = pcs.length === 0 || pcs.some((pc) => pc.connectionState === 'connected');
				if (pcOk) {
					recoverFailures = 0;
					phase.value = 'joined';
					roomNotice.value = null;
					connectionState.value = 'connected';
				}
			}
		} catch (error) {
			if (myEpoch !== epoch) return;
			if (isCallEndedError(error)) {
				handleSfuError(error, myEpoch);
				return;
			}
			// Recoverable session / PeerConnection interruptions and transient network
			// or 5xx failures never end the call — keep recovering (or re-join).
			const info = classifySfuError(error);
			if (info.phase === 'reconnecting') {
				recoverFailures += 1;
				const needRejoin = info.kind === 'recovering' || recoverFailures >= 3;
				enterRecovering({
					...info,
					text: recoverFailures >= 3 ? '媒体连接中断，可点击“重试连接”' : info.text
				});
				if (needRejoin) scheduleAutoRejoin(myEpoch);
				console.warn('[call-media] sync failed (recovering):', info.detail || error);
			} else {
				handleSfuError(error, myEpoch);
			}
		} finally {
			syncInFlight = false;
		}
	}

	function startSyncLoop(myEpoch) {
		stopSyncLoop();
		void syncOnce(myEpoch);
		syncTimer = setInterval(() => {
			void syncOnce(myEpoch);
		}, SYNC_INTERVAL_MS);
	}

	function stopSyncLoop() {
		if (syncTimer) {
			clearInterval(syncTimer);
			syncTimer = null;
		}
	}

	function stopSyncLoopsAndTimers() {
		stopSyncLoop();
		if (retryTimer) {
			clearTimeout(retryTimer);
			retryTimer = null;
		}
	}

	function teardown({ notifyServer = true, keepPhase = false, reset = false } = {}) {
		stopSyncLoopsAndTimers();
		const ctx = context;
		context = null;
		const gen = ctx?.generation;
		if (notifyServer && mediaControlToken && ctx?.callId) {
			const req = apiRequest(`/api/calls/${ctx.callId}/sfu/leave`, {
				headers: { 'X-Media-Control': mediaControlToken },
				body: gen ? { generation: gen } : {}
			}).catch(() => {});
			if (teardownTimers.size === 0) {
				const timer = setTimeout(() => {
					teardownTimers.clear();
				}, 2000);
				teardownTimers.add(timer);
			}
			void req;
		}
		// Close SFU session locally first and release every track synchronously.
		closePeerConnection(ctx?.producerPc);
		closePeerConnection(ctx?.consumerPc);
		for (const entry of localPubs.values()) stopLocalTrack(entry.track);
		localPubs.clear();
		const session = activeSession;
		activeSession = null;
		if (session) session.close();
		clearLocalMediaTracks();
		remoteTracksByMid.clear();
		resetMediaState();
		waiting.value = false;
		autoplayBlocked.value = false;
		connectionState.value = 'connected';
		publisherBusyCount = 0;
		busy.join = false;
		busy.audio = false;
		busy.video = false;
		busy.screen = false;
		busy.audioResume = false;
		if (reset) {
			phase.value = 'idle';
			joinError.value = '';
			joinErrorCode.value = '';
			roomNotice.value = null;
		} else if (
			!keepPhase &&
			(phase.value === 'connecting' || phase.value === 'joined' || phase.value === 'reconnecting')
		) {
			phase.value = 'idle';
		}
	}

	function handlePageHide() {
		stopLocalSync();
	}

	function bindGlobalListeners() {
		if (boundWindow || typeof window === 'undefined') return;
		boundWindow = window;
		try {
			window.addEventListener('pagehide', handlePageHide);
			window.addEventListener('beforeunload', handlePageHide);
		} catch {
			// ignore
		}
	}

	function unbindGlobalListeners() {
		if (!boundWindow) return;
		try {
			boundWindow.removeEventListener('pagehide', handlePageHide);
			boundWindow.removeEventListener('beforeunload', handlePageHide);
		} catch {
			// ignore
		}
		boundWindow = null;
	}

	async function resolveMediaSession(startOptions) {
		if (startOptions.mediaControlToken) {
			return {
				mediaControlToken: String(startOptions.mediaControlToken),
				ownName: startOptions.name || '',
				ownUserId: startOptions.ownUserId || 0,
				call: { id: Number(startOptions.callId || 0), kind: startOptions.kind || 'voice' }
			};
		}
		if (startOptions.callId) {
			return acquireCallSession(startOptions.callId);
		}
		// Legacy start({ authToken }): authToken is not a control credential; use session.
		return acquireCallSession(startOptions.callId || 0).catch(() => null);
	}

	async function start(startOptions = {}) {
		const wantAudio = startOptions.audio !== false;
		const wantVideo = Boolean(startOptions.video);
		const friendlyName = String(startOptions.name || '').slice(0, 80);
		const picture = String(startOptions.picture || '');
		callKind = String(startOptions.kind || callKind || 'voice');

		lastStartOptions = { ...startOptions };
		const seq = ++startSeq;
		epoch += 1;
		teardown({ notifyServer: true, keepPhase: true, reset: false });
		if (seq !== startSeq) return false;
		const myEpoch = epoch;

		phase.value = 'connecting';
		recoverFailures = 0;
		joinError.value = '';
		joinErrorCode.value = '';
		joinErrorDetail.value = '';
		roomNotice.value = null;
		waiting.value = false;
		resetErrors();
		resetSelfState();
		remotes.value = [];
		selfState.name = friendlyName;
		selfState.picture = picture;
		screenAutoPrompted = false;
		busy.join = true;

		try {
			const session = await resolveMediaSession(startOptions);
			if (myEpoch !== epoch) return false;
			if (session?.sfu === false && session?.authToken && !session?.mediaControlToken) {
				throw new Error('服务端仅返回 RealtimeKit 凭证，当前客户端已切换至 Cloudflare Realtime SFU');
			}
			mediaControlToken = String(session?.mediaControlToken || '');
			if (!mediaControlToken) {
				const err = new Error('无法获取通话控制凭证，请稍后重试');
				err.code = 'MEDIA_CONTROL_INVALID';
				err.status = 401;
				throw err;
			}
			const callId = Number(session?.call?.id || startOptions.callId || context?.callId || 0);
			if (callId) callKind = String(session?.call?.kind || callKind);
			else if (!startOptions.callId) {
				const err = new Error('缺少通话 ID');
				err.code = 'CALL_NOT_FOUND';
				throw err;
			}

			const ctx = {
				callId,
				generation: '',
				ownUserId: Number(session?.ownUserId || startOptions.ownUserId || 0),
				participants: [],
				publications: [],
				producerPc: null,
				consumerPc: null
			};
			context = ctx;

			const captureSession = createCaptureSession();
			activeSession = captureSession;

			const joined = await sfuRequest('join', {}, myEpoch);
			if (myEpoch !== epoch || context !== ctx) return false;
			ctx.generation = String(joined.generation || '');
			ctx.ownUserId = Number(joined.ownUserId || ctx.ownUserId || 0);
			ctx.participants = Array.isArray(joined.participants) ? joined.participants : [];
			ctx.publications = Array.isArray(joined.publications) ? joined.publications : [];
			selfState.id = String(ctx.ownUserId || '');
			selfState.name = String(joined.ownName || friendlyName || '我');
			if (!ctx.generation) throw new Error('加入通话失败：缺少会话标识');

			const iceServers = Array.isArray(joined.iceServers) ? joined.iceServers : [];
			const producerPc = createPeerConnection(iceServers);
			const consumerPc = createPeerConnection(iceServers);
			ctx.producerPc = producerPc;
			ctx.consumerPc = consumerPc;
			attachProducer(producerPc, myEpoch);
			attachConsumer(consumerPc, myEpoch);

			phase.value = 'joined';
			waiting.value = false;
			connectionState.value = 'connected';
			updateRoster(joined);
			startSyncLoop(myEpoch);

			// Initial capture failures are surfaced inline and never block joining.
			if (wantAudio) await enqueueOp(() => enableDeviceInternal('audio', myEpoch));
			if (myEpoch !== epoch) return false;
			if (wantVideo) await enqueueOp(() => enableDeviceInternal('video', myEpoch));
			if (myEpoch !== epoch) return false;
			if (callKind === 'screen' && !screenAutoPrompted) {
				screenAutoPrompted = true;
				await enqueueOp(() => enableDeviceInternal('screen', myEpoch));
			}
			return true;
		} catch (error) {
			if (myEpoch !== epoch) return false;
			teardown({ notifyServer: false, keepPhase: true, reset: false });
			const outcome = handleSfuError(error, myEpoch);
			if (outcome === 'recovering') {
				roomNotice.value = {
					...roomNotice.value,
					text: '媒体连接中断，正在自动恢复…',
					retryable: true
				};
				scheduleAutoRejoin(myEpoch);
			}
			return false;
		} finally {
			if (myEpoch === epoch) busy.join = false;
		}
	}

	async function enableDevice(kind) {
		const normalized = normalizeMediaKind(kind);
		if (!canControl.value || busy[normalized]) return false;
		return enqueueOp(() => enableDeviceInternal(normalized, epoch));
	}

	async function disableDevice(kind) {
		const normalized = normalizeMediaKind(kind);
		if (!canControl.value || busy[normalized]) return false;
		busy[normalized] = true;
		errors[normalized] = null;
		try {
			const role = ROLE_FOR_KIND[normalized] || normalized;
			await enqueueOp(() => performUnpublish(role, epoch));
		} finally {
			if (phase.value === 'joined' || phase.value === 'reconnecting') {
				busy[normalized] = false;
				syncSelfFlags();
			}
		}
		return selfState[stateKeyFor(normalized)];
	}

	async function toggleAudio() {
		return selfState.audioOn ? await disableDevice('audio') : await enableDevice('audio');
	}

	async function toggleVideo() {
		return selfState.videoOn ? await disableDevice('video') : await enableDevice('video');
	}

	async function toggleScreen() {
		return selfState.screenOn ? await disableDevice('screen') : await enableDevice('screen');
	}

	async function retryDevice(kind) {
		const normalized = normalizeMediaKind(kind);
		if (selfState[stateKeyFor(normalized)]) {
			errors[normalized] = null;
			return true;
		}
		return await enableDevice(normalized);
	}

	function clearError(kind) {
		const normalized = normalizeMediaKind(kind);
		if (normalized in errors) errors[normalized] = null;
	}

	async function resumeAudio() {
		if (busy.audioResume) return false;
		busy.audioResume = true;
		try {
			let ok = true;
			for (const entry of audioElements.values()) {
				try {
					await entry.el.play?.();
				} catch {
					ok = false;
				}
			}
			autoplayBlocked.value = !ok;
			return ok;
		} finally {
			busy.audioResume = false;
		}
	}

	async function stopLocal() {
		startSeq += 1;
		epoch += 1;
		// Stop tracks synchronously before awaiting network leave.
		stopSyncLoopsAndTimers();
		const ctx = context;
		const token = mediaControlToken;
		const gen = ctx?.generation;
		const callId = ctx?.callId;
		context = null;
		closePeerConnection(ctx?.producerPc);
		closePeerConnection(ctx?.consumerPc);
		for (const entry of localPubs.values()) stopLocalTrack(entry.track);
		localPubs.clear();
		const session = activeSession;
		activeSession = null;
		if (session) session.close();
		clearLocalMediaTracks();
		remoteTracksByMid.clear();
		resetMediaState();
		if (token && callId) {
			try {
				await apiRequest(`/api/calls/${callId}/sfu/leave`, {
					headers: { 'X-Media-Control': token },
					body: gen ? { generation: gen } : {}
				});
			} catch {
				// local release already completed
			}
		}
	}

	function stopLocalSync() {
		startSeq += 1;
		epoch += 1;
		teardown({ notifyServer: true, keepPhase: true, reset: false });
		clearLocalMediaTracks();
	}

	async function recoverConnection() {
		if (busy.join) return false;
		const opts = { ...(lastStartOptions || {}) };
		// Mint a fresh media control token when we know the callId instead of
		// reusing a potentially expired token from the failed attempt.
		if (opts.callId) opts.mediaControlToken = '';
		return start(opts);
	}

	async function leave() {
		await stopLocal();
		phase.value = 'idle';
		recoverFailures = 0;
		joinError.value = '';
		joinErrorCode.value = '';
		joinErrorDetail.value = '';
		roomNotice.value = null;
	}

	async function dispose() {
		unbindGlobalListeners();
		await leave();
	}

	bindGlobalListeners();

	return reactive({
		phase,
		joinError,
		joinErrorCode,
		joinErrorDetail,
		roomNotice,
		connectionState,
		autoplayBlocked,
		waiting,
		errors,
		busy,
		selfState,
		remotes,
		connected,
		connecting,
		canControl,
		start,
		recoverConnection,
		stopLocal,
		stopLocalSync,
		leave,
		dispose,
		toggleAudio,
		toggleVideo,
		toggleScreen,
		enableDevice,
		disableDevice,
		retryDevice,
		clearError,
		resumeAudio
	});
}
