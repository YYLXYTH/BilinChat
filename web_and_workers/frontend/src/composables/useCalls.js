import { computed, reactive, ref } from 'vue';
import api from '../api.js';

function normalizeCallId(value) {
	const id = Number(value);
	return Number.isInteger(id) && id > 0 ? id : 0;
}

function flagValue(flag) {
	if (typeof flag === 'function') return Boolean(flag());
	if (flag && typeof flag === 'object' && 'value' in flag) return Boolean(flag.value);
	return Boolean(flag);
}

function withRetryHint(message, fallback = '请稍后重试') {
	const text = String(message || '').trim();
	if (!text) return fallback;
	return /请[^，。,!！]{0,4}重试/.test(text) ? text : `${text}，请重试`;
}

export function useCalls({
	activeRoom,
	activeRoomKey,
	ownUserId,
	rooms,
	notif,
	showToast,
	router,
	isAdmin
}) {
	const activeCalls = ref([]);
	const inviteState = reactive({ open: false, kind: 'voice' });
	const callStarting = ref(false);
	const joiningCallId = ref(0);
	const endingCallId = ref(0);
	const callBusy = computed(() => callStarting.value || joiningCallId.value > 0);
	let disposed = false;
	const overlay = reactive({
		open: false,
		call: null,
		authToken: '',
		minimized: false,
		synthetic: false,
		ending: false,
		endError: ''
	});
	let refreshSeq = 0;
	let joinSeq = 0;
	// Per-room monotonic call id (versions) and snapshot freshness epochs.
	const roomLatestId = new Map();
	const roomEventEpoch = new Map();
	// Ended / gone call ids can never become active again.
	const tombstoneCallIds = new Set();

	const callLabelMap = {
		voice: '语音通话',
		video: '视频通话',
		screen: '屏幕共享'
	};

	function callLabel(kind) {
		return callLabelMap[kind] || '语音通话';
	}

	function roomKeyOfCall(call) {
		return `${call?.channelKind}:${Number(call?.channelId || 0)}`;
	}

	function roomKeyOfRef(room) {
		if (!room?.kind || !room?.id) return '';
		return `${room.kind}:${Number(room.id)}`;
	}

	function isValidRoomKey(key) {
		return Boolean(key) && !key.startsWith('undefined') && !key.endsWith(':0') && !key.endsWith(':NaN');
	}

	function bumpRoomEpoch(roomKey) {
		if (!roomKey) return;
		roomEventEpoch.set(roomKey, (roomEventEpoch.get(roomKey) || 0) + 1);
	}

	function getActiveCallForRoom(kind, id) {
		return (
			activeCalls.value.find(
				(call) => call.channelKind === kind && Number(call.channelId) === Number(id)
			) || null
		);
	}

	const activeRoomCall = computed(() => {
		const room = activeRoom.value;
		if (!room) return null;
		return getActiveCallForRoom(room.kind, Number(room.id));
	});

	function removeCallById(callId) {
		const id = normalizeCallId(callId);
		if (!id) return false;
		const next = activeCalls.value.filter((call) => normalizeCallId(call?.id) !== id);
		if (next.length === activeCalls.value.length) return false;
		activeCalls.value = next;
		return true;
	}

	/**
	 * Apply one call object (from realtime event, REST response or snapshot).
	 * Rules:
	 *  - call.id is the per-room version; only a higher id replaces state.
	 *  - same-id active updates refresh the existing call (participants etc.).
	 *  - ended is terminal: tombstone the id and ignore later active events.
	 *  - source 'event'/'local' invalidates in-flight snapshots for that room.
	 */
	function upsertCall(call, { source = 'event' } = {}) {
		if (!call || typeof call !== 'object') return false;
		const id = normalizeCallId(call.id);
		const roomKey = roomKeyOfCall(call);
		if (!id || !isValidRoomKey(roomKey)) return false;
		const status = String(call.status || '');
		if (source !== 'snapshot') bumpRoomEpoch(roomKey);

		if (status !== 'active') {
			tombstoneCallIds.add(id);
			closeOverlayIfCall(id);
			const latest = roomLatestId.get(roomKey) || 0;
			if (id < latest) return false;
			roomLatestId.set(roomKey, id);
			// A newer ended call supersedes any older active call in the room.
			const next = activeCalls.value.filter((item) => {
				const itemId = normalizeCallId(item?.id);
				if (roomKeyOfCall(item) === roomKey && itemId <= id) return false;
				return itemId !== id;
			});
			if (next.length !== activeCalls.value.length) activeCalls.value = next;
			return true;
		}

		// Active state for a tombstoned id is always stale.
		if (tombstoneCallIds.has(id)) return false;
		const latest = roomLatestId.get(roomKey) || 0;
		if (id < latest) return false;

		// A newer active call supersedes the older one in the same room: close any
		// old overlay and tombstone the displaced id so late events cannot revive it.
		const displacedIds = new Set();
		for (const item of activeCalls.value) {
			if (roomKeyOfCall(item) !== roomKey) continue;
			const itemId = normalizeCallId(item?.id);
			if (itemId && itemId !== id) displacedIds.add(itemId);
		}
		if (overlay.open && overlay.call && roomKeyOfCall(overlay.call) === roomKey) {
			const overlayId = normalizeCallId(overlay.call.id);
			if (overlayId && overlayId !== id) displacedIds.add(overlayId);
		}
		for (const oldId of displacedIds) {
			tombstoneCallIds.add(oldId);
			closeOverlayIfCall(oldId);
		}

		roomLatestId.set(roomKey, Math.max(latest, id));
		const next = activeCalls.value.filter((item) => {
			const itemId = normalizeCallId(item?.id);
			if (itemId === id) return false;
			// Keep only one active call per room (same or newer version replaces older).
			if (roomKeyOfCall(item) === roomKey) return false;
			return true;
		});
		next.push(call);
		activeCalls.value = next;
		return true;
	}

	/** Mark a call ended locally/gone: tombstone, remove and close matching overlay. */
	function markCallEndedLocally(callOrId, roomKeyHint = '') {
		const id = normalizeCallId(typeof callOrId === 'object' ? callOrId?.id : callOrId);
		if (!id) return false;
		tombstoneCallIds.add(id);
		const existing = activeCalls.value.find((call) => normalizeCallId(call?.id) === id);
		const roomKey =
			roomKeyHint ||
			(existing ? roomKeyOfCall(existing) : typeof callOrId === 'object' ? roomKeyOfCall(callOrId) : '');
		if (isValidRoomKey(roomKey)) {
			bumpRoomEpoch(roomKey);
			const latest = roomLatestId.get(roomKey) || 0;
			if (id >= latest) {
				roomLatestId.set(roomKey, id);
				const next = activeCalls.value.filter((item) => {
					const itemId = normalizeCallId(item?.id);
					if (roomKeyOfCall(item) === roomKey && itemId <= id) return false;
					return itemId !== id;
				});
				activeCalls.value = next;
			} else {
				removeCallById(id);
			}
		} else {
			removeCallById(id);
		}
		closeOverlayIfCall(id);
		return true;
	}

	function handleCallEndedEvent(callId, room) {
		const id = normalizeCallId(callId);
		if (!id) return false;
		tombstoneCallIds.add(id);
		closeOverlayIfCall(id);
		let roomKey = roomKeyOfRef(room);
		if (!isValidRoomKey(roomKey)) {
			const containing = activeCalls.value.find((call) => normalizeCallId(call?.id) === id);
			roomKey = containing ? roomKeyOfCall(containing) : '';
		}
		if (!isValidRoomKey(roomKey)) return false;
		bumpRoomEpoch(roomKey);
		const latest = roomLatestId.get(roomKey) || 0;
		if (id < latest) return false; // ended notice for an older call must not touch newer state
		roomLatestId.set(roomKey, id);
		const next = activeCalls.value.filter((item) => {
			const itemId = normalizeCallId(item?.id);
			if (roomKeyOfCall(item) === roomKey && itemId <= id) return false;
			return itemId !== id;
		});
		if (next.length !== activeCalls.value.length) activeCalls.value = next;
		return true;
	}

	function applySnapshot(snapshotCalls, epochsAtStart, seq) {
		if (seq !== refreshSeq) return;
		const snapshotByRoom = new Map();
		for (const raw of Array.isArray(snapshotCalls) ? snapshotCalls : []) {
			if (!raw || typeof raw !== 'object') continue;
			const id = normalizeCallId(raw.id);
			const roomKey = roomKeyOfCall(raw);
			if (!id || !isValidRoomKey(roomKey)) continue;
			if (raw.status !== 'active') {
				tombstoneCallIds.add(id);
				continue;
			}
			if (tombstoneCallIds.has(id)) continue;
			const existing = snapshotByRoom.get(roomKey);
			if (!existing || normalizeCallId(existing.id) < id) snapshotByRoom.set(roomKey, raw);
		}
		const roomIsDirty = (roomKey) =>
			(roomEventEpoch.get(roomKey) || 0) !== (epochsAtStart.get(roomKey) || 0);

		for (const [roomKey, call] of snapshotByRoom) {
			// An event/local mutation for this room happened while the snapshot was in flight:
			// discard that room's snapshot entry instead of overwriting newer state.
			if (roomIsDirty(roomKey)) continue;
			const id = normalizeCallId(call.id);
			const latest = roomLatestId.get(roomKey) || 0;
			if (id < latest) continue;
			upsertCall(call, { source: 'snapshot' });
		}

		// Reconcile calls that disappeared from the server snapshot (e.g. ended while offline).
		const absent = activeCalls.value.filter((call) => {
			const roomKey = roomKeyOfCall(call);
			if (!isValidRoomKey(roomKey)) return false;
			if (snapshotByRoom.has(roomKey)) return false;
			return !roomIsDirty(roomKey);
		});
		for (const call of absent) {
			markCallEndedLocally(call, roomKeyOfCall(call));
		}

		// The overlay may show the same call or a call absent from activeCalls:
		// reconcile it against the snapshot even when activeCalls was already empty.
		if (overlay.open && overlay.call) {
			const overlayId = normalizeCallId(overlay.call.id);
			const overlayKey = roomKeyOfCall(overlay.call);
			if (overlayId && isValidRoomKey(overlayKey) && !roomIsDirty(overlayKey)) {
				const snapCall = snapshotByRoom.get(overlayKey);
				if (!snapCall || normalizeCallId(snapCall.id) !== overlayId) {
					markCallEndedLocally(overlay.call, overlayKey);
				}
			}
		}
	}

	async function refreshActiveCalls() {
		const seq = ++refreshSeq;
		const epochsAtStart = new Map(roomEventEpoch);
		let payload;
		try {
			payload = await api.activeCalls();
		} catch {
			// 通话列表拉取失败不影响聊天。
			return;
		}
		if (seq !== refreshSeq) return; // a newer refresh superseded this response
		applySnapshot(payload?.calls, epochsAtStart, seq);
	}

	function handleCallEvent(payload) {
		if (!payload || typeof payload !== 'object') return false;
		if (payload.event === 'call_state') {
			const call = payload.call;
			if (!call || typeof call !== 'object') return true;
			upsertCall(call, { source: 'event' });
			if (call.status !== 'active') closeOverlayIfCall(call.id);
			return true;
		}
		if (payload.event === 'call_ended') {
			handleCallEndedEvent(payload.callId, payload.room);
			return true;
		}
		if (payload.event === 'call_invited') {
			const call = payload.call;
			if (!call || typeof call !== 'object') return true;
			const accepted = upsertCall(call, { source: 'event' });
			const own = Number(ownUserId?.value ?? ownUserId ?? 0);
			if (!accepted || call.status !== 'active' || Number(call.createdBy) === own) {
				return true;
			}
			const inviterName = payload.inviter?.displayName || call.creatorName || '成员';
			const roomName = payload.room?.name || '会话';
			const roomKey = roomKeyOfCall(call);
			const label = callLabel(call.kind);
			notif.notify({
				messageId: `call-invite:${call.id}`,
				roomKey,
				title: `${roomName} · 邀请你进行${label}`,
				body: `${inviterName} 邀请你进行${label}`,
				tag: `call:${call.id}`,
				onClick: () => {
					notif.dismissRoomCards(roomKey);
					router.push({ name: 'chat', query: { room: roomKey } });
				}
			});
			showToast(`${inviterName} 邀请你进行${label}`);
			return true;
		}
		return false;
	}

	function openCallMedia(call, authToken = '', synthetic = false) {
		if (!call || typeof call !== 'object') return false;
		if (!normalizeCallId(call.id)) return false;
		if (synthetic) {
			if (call.status !== 'active') return false;
		} else if (call.status !== 'active' || !authToken) {
			// Normal media overlay requires an active call and a real media token.
			return false;
		}
		overlay.call = call;
		overlay.authToken = synthetic ? '' : authToken;
		overlay.synthetic = Boolean(synthetic);
		overlay.minimized = false;
		overlay.ending = false;
		overlay.endError = '';
		overlay.open = true;
		return true;
	}

	function closeOverlay() {
		// Invalidate any in-flight /token response so it cannot reopen a closed/switched overlay.
		joinSeq += 1;
		overlay.open = false;
		overlay.call = null;
		overlay.authToken = '';
		overlay.synthetic = false;
		overlay.minimized = false;
		overlay.ending = false;
		overlay.endError = '';
	}

	function closeOverlayIfCall(callId) {
		const id = normalizeCallId(callId);
		if (!id) return false;
		if (overlay.open && overlay.call && normalizeCallId(overlay.call.id) === id) {
			closeOverlay();
			return true;
		}
		return false;
	}

	function canEndCall(call) {
		if (!call?.id) return false;
		const own = Number(ownUserId?.value ?? ownUserId ?? 0);
		if (own && Number(call.createdBy) === own) return true;
		if (flagValue(isAdmin)) return true;
		const list = typeof rooms === 'function' ? rooms() : rooms?.value || [];
		const matchingRoom = (Array.isArray(list) ? list : []).find(
			(room) =>
				room &&
				room.kind === call.channelKind &&
				Number(room.id) === Number(call.channelId)
		);
		const fallback = activeRoom?.value;
		const room =
			matchingRoom ||
			(fallback &&
			fallback.kind === call.channelKind &&
			Number(fallback.id) === Number(call.channelId)
				? fallback
				: null);
		return ['owner', 'admin'].includes(String(room?.myRole || '').toLowerCase());
	}

	async function createAndJoin(kind, inviteUserIds) {
		if (disposed || callStarting.value || joiningCallId.value > 0) return false;
		const room = activeRoom.value;
		if (!room) return false;
		const seq = ++joinSeq;
		callStarting.value = true;
		const client = api;
		try {
			const payload = await client.createCall({
				channelId: Number(room.id),
				channelKind: room.kind,
				kind,
				inviteUserIds
			});
			const created = payload?.call;
			if (disposed || seq !== joinSeq) {
				// Logout/unmount while POST /calls was in flight: end the call we just created.
				const createdId = normalizeCallId(created?.id);
				if (createdId && created?.createdBy != null && Number(created.createdBy) === Number(ownUserId?.value ?? ownUserId ?? 0)) {
					void client.endCall(createdId).catch(() => {});
				}
				return false;
			}
			if (!created || !normalizeCallId(created.id)) {
				showToast('发起通话失败');
				return false;
			}
			const accepted = upsertCall(created, { source: 'local' });
			if (!accepted || created.status !== 'active') {
				// Superseded by a newer call/event; never open media for a stale created call.
				void refreshActiveCalls();
				return false;
			}
			// Never open the overlay straight from createCall: always acquire /token first.
			return await joinCall(created, { skipLock: true });
		} catch (error) {
			if (!disposed) showToast(error?.message || '发起通话失败');
			return false;
		} finally {
			callStarting.value = false;
		}
	}

	async function startCallWithInvitees(kind, inviteUserIds) {
		const room = activeRoom.value;
		if (!room) return false;
		return createAndJoin(kind, inviteUserIds);
	}

	function requestStartCall(kind) {
		if (disposed || callBusy.value) return;
		if (!activeRoom.value) return;
		if (activeRoomCall.value) {
			// 已有进行中的通话时直接进入/加入。
			void joinCall(activeRoomCall.value);
			return;
		}
		const normalized = ['voice', 'video', 'screen'].includes(kind) ? kind : 'voice';
		if (activeRoom.value.kind === 'dm') {
			const otherId = Number(activeRoom.value.otherUser?.id || 0);
			void startCallWithInvitees(normalized, otherId ? [otherId] : []);
			return;
		}
		inviteState.kind = normalized;
		inviteState.open = true;
	}

	async function confirmStartCall(inviteUserIds) {
		if (disposed || callBusy.value) return false;
		const room = activeRoom.value;
		if (!room) return false;
		inviteState.open = false;
		return createAndJoin(inviteState.kind, inviteUserIds);
	}

	async function joinCall(call, { skipLock = false } = {}) {
		if (disposed) return false;
		const callId = normalizeCallId(call?.id);
		if (!callId) return false;
		if (call.status && call.status !== 'active') return false;
		if (!skipLock) {
			// Same-call re-entry is blocked; a different call supersedes the
			// in-flight join via joinSeq (late /token responses are then ignored).
			if (callStarting.value || joiningCallId.value === callId) return false;
			joiningCallId.value = callId;
		}
		const seq = ++joinSeq;
		const ownsJoinLock = !skipLock;
		try {
			let payload;
			try {
				payload = await api.callToken(callId);
			} catch (error) {
				if (disposed || seq !== joinSeq) return false;
				const code = String(error?.code || '');
				const status = Number(error?.status || 0);
				if (code === 'CALL_ENDED' || code === 'NOT_FOUND' || status === 404) {
					markCallEndedLocally(call, roomKeyOfCall(call));
					showToast(code === 'NOT_FOUND' || status === 404 ? '通话不存在或已结束' : '通话已结束');
					return false;
				}
				if (status === 409 && code !== 'CALL_ENDED') {
					// 409 with a non-CALL_ENDED code (e.g. SFU_SESSION_STALE) is a
					// recoverable session conflict, NOT proof the call ended.
					showToast('媒体会话连接异常，请重试');
					return false;
				}
				if (code === 'CALL_NOT_CONFIGURED') {
					// Only this explicit server code enters the clearly-labelled state-only (no media) mode.
					const fallback =
						activeCalls.value.find((item) => normalizeCallId(item.id) === callId) || call;
					if (!fallback || fallback.status !== 'active' || tombstoneCallIds.has(callId)) {
						return false;
					}
					if (!openCallMedia(fallback, '', true)) return false;
					showToast('通话服务未配置，已进入仅通话状态（无媒体）模式');
					return true;
				}
				// CALL_MEDIA_UNAVAILABLE / CALL_MEDIA_ERROR / network / other 503: normal error, retryable.
				showToast(withRetryHint(error?.message || '加入通话失败'));
				return false;
			}
			if (disposed || seq !== joinSeq) return false;
			const resolved = payload?.call && normalizeCallId(payload.call.id) ? payload.call : call;
			if (!resolved || resolved.status !== 'active') {
				markCallEndedLocally(resolved || call, roomKeyOfCall(resolved || call));
				showToast('通话已结束');
				return false;
			}
			if (!upsertCall(resolved, { source: 'local' })) {
				// Tombstoned or superseded by a newer call for the same room.
				closeOverlayIfCall(callId);
				return false;
			}
			if (!payload?.authToken && !payload?.mediaControlToken) {
				showToast('无法获取通话凭证，请重试');
				return false;
			}
			if (disposed || seq !== joinSeq) return false;
			return openCallMedia(resolved, payload.authToken || payload.mediaControlToken, false);
		} finally {
			if (ownsJoinLock && seq === joinSeq && joiningCallId.value === callId) joiningCallId.value = 0;
		}
	}

	/** End an active call directly from the room banner (works even if media entry failed). */
	async function endCall(call) {
		const callId = normalizeCallId(call?.id);
		if (disposed || !callId || endingCallId.value || !canEndCall(call)) return false;
		endingCallId.value = callId;
		const roomKey = roomKeyOfCall(call);
		try {
			await api.endCall(callId);
			markCallEndedLocally(callId, roomKey);
			return true;
		} catch (error) {
			const status = Number(error?.status || 0);
			const code = String(error?.code || '');
			if (status === 404 || code === 'NOT_FOUND' || code === 'CALL_ENDED' || status === 409) {
				markCallEndedLocally(callId, roomKey);
				return true;
			}
			showToast(withRetryHint(error?.message || '结束通话失败'));
			return false;
		} finally {
			if (endingCallId.value === callId) endingCallId.value = 0;
		}
	}

	async function hangupOverlay() {
		const call = overlay.call;
		if (!call?.id) {
			closeOverlay();
			return true;
		}
		if (!canEndCall(call)) {
			// Ordinary participant: local leave only, never call /end.
			closeOverlay();
			return true;
		}
		if (overlay.ending) return false;
		overlay.ending = true;
		overlay.endError = '';
		const callId = normalizeCallId(call.id);
		const roomKey = roomKeyOfCall(call);
		try {
			// Creator / privileged users always hit /end, including synthetic (no-media) mode.
			await api.endCall(callId);
			markCallEndedLocally(callId, roomKey);
			return true;
		} catch (error) {
			const stillShowing = overlay.call && normalizeCallId(overlay.call.id) === callId;
			if (stillShowing) overlay.ending = false;
			const status = Number(error?.status || 0);
			const code = String(error?.code || '');
			if (status === 403) {
				// No permission to end: treat as leaving locally; the call stays active for others.
				if (stillShowing) closeOverlay();
				showToast('你没有权限结束该通话，已本地退出');
				return true;
			}
			if (status === 404 || code === 'NOT_FOUND' || code === 'CALL_ENDED' || status === 409) {
				markCallEndedLocally(callId, roomKey);
				showToast('通话已结束');
				return true;
			}
			const message = String(error?.message || '').trim() || '结束通话失败';
			if (stillShowing) overlay.endError = message;
			showToast(withRetryHint(message));
			return false;
		}
	}

	/** Best-effort end of every call this user may end, then close local overlay. */
	async function dispose() {
		if (disposed) return;
		disposed = true;
		joinSeq += 1;
		refreshSeq += 1;
		const owned = new Map();
		const consider = (call) => {
			const id = normalizeCallId(call?.id);
			if (!id || tombstoneCallIds.has(id) || owned.has(id)) return;
			if (canEndCall(call)) owned.set(id, call);
		};
		for (const call of activeCalls.value) consider(call);
		consider(overlay.call);
		closeOverlay();
		inviteState.open = false;
		if (!owned.size) return;
		const client = api;
		await Promise.allSettled(
			[...owned.keys()].map((id) =>
				Promise.race([
					client.endCall(id),
					new Promise((resolve) => setTimeout(resolve, 1500))
				])
			)
		);
	}

	return {
		activeCalls,
		inviteState,
		overlay,
		activeRoomCall,
		callLabel,
		getActiveCallForRoom,
		refreshActiveCalls,
		handleCallEvent,
		requestStartCall,
		confirmStartCall,
		joinCall,
		endCall,
		canEndCall,
		closeOverlay,
		hangupOverlay,
		dispose,
		callBusy,
		callStarting,
		joiningCallId,
		endingCallId,
		roomKeyOfCall
	};
}
