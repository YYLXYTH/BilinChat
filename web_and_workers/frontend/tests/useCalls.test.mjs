import assert from 'node:assert/strict';
import test from 'node:test';
import { ref } from 'vue';
import api from '../src/api.js';
import { useCalls } from '../src/composables/useCalls.js';

function deferred() {
	let resolve;
	let reject;
	const promise = new Promise((res, rej) => {
		resolve = res;
		reject = rej;
	});
	return { promise, resolve, reject };
}

function flush() {
	return new Promise((resolve) => setTimeout(resolve, 0));
}

function makeCall(id, overrides = {}) {
	return {
		id,
		kind: 'voice',
		status: 'active',
		channelId: 10,
		channelKind: 'private',
		createdBy: 1,
		creatorName: 'Alice',
		mediaReady: true,
		participants: [],
		...overrides
	};
}

function httpError(status, message, code = '') {
	const error = new Error(message);
	error.status = status;
	error.code = code;
	return error;
}

function setup({ ownUserId = 1, isAdmin = false, room = { id: 10, kind: 'private', myRole: 'member' } } = {}) {
	const activeRoom = ref(room);
	const toasts = [];
	const notifications = [];
	const apiCalls = {
		activeCalls: [],
		createCall: [],
		callToken: [],
		endCall: []
	};
	const original = {
		activeCalls: api.activeCalls,
		createCall: api.createCall,
		callToken: api.callToken,
		endCall: api.endCall
	};
	api.activeCalls = (...args) => {
		apiCalls.activeCalls.push(args);
		return Promise.resolve({ calls: [] });
	};
	api.createCall = (...args) => {
		apiCalls.createCall.push(args);
		return Promise.reject(new Error('createCall not stubbed'));
	};
	api.callToken = (...args) => {
		apiCalls.callToken.push(args);
		return Promise.reject(new Error('callToken not stubbed'));
	};
	api.endCall = (...args) => {
		apiCalls.endCall.push(args);
		return Promise.resolve({ call: null });
	};
	const calls = useCalls({
		activeRoom,
		activeRoomKey: ref('private:10'),
		ownUserId: ref(ownUserId),
		notif: {
			notify: (payload) => notifications.push(payload),
			dismissRoomCards: () => {}
		},
		showToast: (message) => toasts.push(message),
		router: { push: () => {} },
		isAdmin
	});
	const restore = () => Object.assign(api, original);
	return { calls, apiCalls, toasts, notifications, activeRoom, restore };
}

test('creator flow: create -> upsert -> joinCall(created) -> /token -> open only active + authToken', async () => {
	const ctx = setup();
	try {
		const created = makeCall(7);
		ctx.apiCalls.createCall.push([{ channelId: 10, channelKind: 'private', kind: 'voice', inviteUserIds: [2] }]);
		api.createCall = (payload) => {
			ctx.apiCalls.createCall.push([payload]);
			return Promise.resolve({ call: created });
		};
		const tokenDeferred = deferred();
		let tokenCallArg = null;
		api.callToken = (callId) => {
			tokenCallArg = callId;
			return tokenDeferred.promise;
		};
		const pending = ctx.calls.confirmStartCall([2]);
		await flush();
		// create succeeded, /token pending: overlay must NOT open yet.
		assert.equal(tokenCallArg, 7);
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 1);
		tokenDeferred.resolve({
			call: makeCall(7, { participants: [{ userId: 1, role: 'joined' }] }),
			authToken: 'jwt-7'
		});
		assert.equal(await pending, true);
		assert.equal(ctx.calls.overlay.open, true);
		assert.equal(ctx.calls.overlay.call.id, 7);
		assert.equal(ctx.calls.overlay.authToken, 'jwt-7');
		assert.equal(ctx.calls.overlay.synthetic, false);
	} finally {
		ctx.restore();
	}
});

test('token errors: only CALL_NOT_CONFIGURED enters labelled no-media mode; others error and stay retryable', async () => {
	const ctx = setup();
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(11) });
		api.callToken = () => Promise.reject(httpError(503, '媒体服务暂不可用', 'CALL_MEDIA_UNAVAILABLE'));
		assert.equal(await ctx.calls.joinCall(ctx.calls.activeCalls.value[0]), false);
		assert.equal(ctx.calls.overlay.open, false);
		assert.ok(ctx.toasts.at(-1).includes('重试'));
		// Call stays in the active list so the user can retry.
		assert.equal(ctx.calls.activeCalls.value.length, 1);

		api.callToken = () => Promise.reject(httpError(502, '凭证失败', 'CALL_MEDIA_ERROR'));
		assert.equal(await ctx.calls.joinCall(ctx.calls.activeCalls.value[0]), false);
		assert.equal(ctx.calls.overlay.open, false);

		api.callToken = () => Promise.reject(httpError(503, '其他 503', 'SOMETHING_ELSE'));
		assert.equal(await ctx.calls.joinCall(ctx.calls.activeCalls.value[0]), false);
		assert.equal(ctx.calls.overlay.open, false);

		api.callToken = () => Promise.reject(new Error('network down'));
		assert.equal(await ctx.calls.joinCall(ctx.calls.activeCalls.value[0]), false);
		assert.equal(ctx.calls.overlay.open, false);

		api.callToken = () => Promise.reject(httpError(503, '通话服务尚未配置', 'CALL_NOT_CONFIGURED'));
		assert.equal(await ctx.calls.joinCall(ctx.calls.activeCalls.value[0]), true);
		assert.equal(ctx.calls.overlay.open, true);
		assert.equal(ctx.calls.overlay.synthetic, true);
		assert.equal(ctx.calls.overlay.authToken, '');
	} finally {
		ctx.restore();
	}
});

test('/token 409 CALL_ENDED / NOT_FOUND / non-active removes call and closes matching overlay', async () => {
	const ctx = setup();
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(21) });
		ctx.calls._ = null;
		api.callToken = () => Promise.reject(httpError(409, '通话已结束', 'CALL_ENDED'));
		assert.equal(await ctx.calls.joinCall(makeCall(21)), false);
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 0);
		// Tombstone: same id active event is ignored.
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(21) });
		assert.equal(ctx.calls.activeCalls.value.length, 0);

		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(22) });
		api.callToken = () => Promise.reject(httpError(404, '通话不存在', 'NOT_FOUND'));
		assert.equal(await ctx.calls.joinCall(makeCall(22)), false);
		assert.equal(ctx.calls.activeCalls.value.length, 0);

		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(23) });
		api.callToken = () => Promise.resolve({ call: makeCall(23, { status: 'ended' }), authToken: 'jwt' });
		assert.equal(await ctx.calls.joinCall(makeCall(23)), false);
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 0);
	} finally {
		ctx.restore();
	}
});

test('per-room versioning: larger id wins, ended is terminal, one active per room, stale invite ignored', async () => {
	const ctx = setup({ ownUserId: 2 });
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(5) });
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(6) });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), [6]);
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(5, { creatorName: 'stale' }) });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), [6]);
		ctx.calls.handleCallEvent({ event: 'call_invited', call: makeCall(5), inviter: { displayName: 'Alice' } });
		assert.equal(ctx.notifications.length, 0);

		// Invite for active call created by someone else notifies once.
		ctx.calls.handleCallEvent({
			event: 'call_invited',
			call: makeCall(6),
			inviter: { displayName: 'Alice' },
			room: { name: 'Room' }
		});
		assert.equal(ctx.notifications.length, 1);
		// Own call / ended call never notify.
		ctx.calls.handleCallEvent({ event: 'call_invited', call: makeCall(7, { createdBy: 2 }) });
		ctx.calls.handleCallEvent({ event: 'call_invited', call: makeCall(7, { createdBy: 1, status: 'ended' }) });
		ctx.calls.handleCallEvent({ event: 'call_invited', call: makeCall(6, { status: 'ended' }) });
		assert.equal(ctx.notifications.length, 1);

		// Ended id 6 is tombstoned; replayed active 6 ignored; newer 8 accepted.
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), []);
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(6) });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), []);
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(8) });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), [8]);
		// Older call_ended cannot remove newer active call.
		ctx.calls.handleCallEvent({ event: 'call_ended', callId: 6, room: { id: 10, kind: 'private' } });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), [8]);
		// Another room keeps its own independent version.
		ctx.calls.handleCallEvent({
			event: 'call_state',
			call: makeCall(2, { channelId: 11, channelKind: 'dm' })
		});
		assert.equal(ctx.calls.activeCalls.value.length, 2);
		// Newer call in same room replaces active.
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(9) });
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id).sort(), [2, 9]);
	} finally {
		ctx.restore();
	}
});

test('stale /active snapshot cannot overwrite events handled during the request', async () => {
	const ctx = setup();
	try {
		ctx.calls.handleCallEvent({
			event: 'call_state',
			call: makeCall(1, { channelId: 11, channelKind: 'dm' })
		});
		ctx.calls.handleCallEvent({
			event: 'call_state',
			call: makeCall(1, { channelId: 12, channelKind: 'public' })
		});
		const pending = deferred();
		api.activeCalls = () => pending.promise;
		const refresh = ctx.calls.refreshActiveCalls();
		// Event for room 10 arrives while snapshot is in flight.
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(30) });
		// Snapshot contains stale room 10 call (id 29), fresh room 11 (id 2),
		// and omits public:12 (which ended while offline).
		pending.resolve({
			calls: [
				makeCall(29),
				makeCall(2, { channelId: 11, channelKind: 'dm' })
			]
		});
		await refresh;
		const room10 = ctx.calls.getActiveCallForRoom('private', 10);
		assert.equal(room10?.id, 30);
		const room11 = ctx.calls.getActiveCallForRoom('dm', 11);
		assert.equal(room11?.id, 2);
		// Absent-from-snapshot active call for public:12 gets reconciled as ended.
		const room12 = ctx.calls.getActiveCallForRoom('public', 12);
		assert.equal(room12, null);
	} finally {
		ctx.restore();
	}
});

test('newer refresh supersedes older refresh response', async () => {
	const ctx = setup();
	try {
		const first = deferred();
		const second = deferred();
		let call = 0;
		api.activeCalls = () => {
			call += 1;
			return call === 1 ? first.promise : second.promise;
		};
		const r1 = ctx.calls.refreshActiveCalls();
		const r2 = ctx.calls.refreshActiveCalls();
		second.resolve({ calls: [makeCall(4)] });
		await r2;
		first.resolve({ calls: [makeCall(3)] });
		await r1;
		assert.deepEqual(ctx.calls.activeCalls.value.map((c) => c.id), [4]);
	} finally {
		ctx.restore();
	}
});

test('stale /token responses are ignored after overlay closed or newer join starts', async () => {
	const ctx = setup();
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(31) });
		ctx.calls.handleCallEvent({
			event: 'call_state',
			call: makeCall(32, { channelId: 11, channelKind: 'dm' })
		});
		const first = deferred();
		const second = deferred();
		api.callToken = (id) => (id === 31 ? first.promise : second.promise);
		const p1 = ctx.calls.joinCall(makeCall(31));
		const p2 = ctx.calls.joinCall(makeCall(32, { channelId: 11, channelKind: 'dm' }));
		second.resolve({ call: makeCall(32, { channelId: 11, channelKind: 'dm' }), authToken: 'jwt-32' });
		assert.equal(await p2, true);
		first.resolve({ call: makeCall(31), authToken: 'jwt-31' });
		assert.equal(await p1, false);
		assert.equal(ctx.calls.overlay.call.id, 32);

		// Close while /token pending: late response must not reopen.
		const third = deferred();
		api.callToken = () => third.promise;
		const p3 = ctx.calls.joinCall(makeCall(31));
		ctx.calls.closeOverlay();
		third.resolve({ call: makeCall(31), authToken: 'jwt-31' });
		assert.equal(await p3, false);
		assert.equal(ctx.calls.overlay.open, false);
	} finally {
		ctx.restore();
	}
});

test('hangup: creator always /end (including synthetic); ordinary participant local leave only', async () => {
	const ctx = setup({ ownUserId: 1 });
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(41, { createdBy: 1 }) });
		api.callToken = () => Promise.reject(httpError(503, '未配置', 'CALL_NOT_CONFIGURED'));
		await ctx.calls.joinCall(makeCall(41, { createdBy: 1 }));
		assert.equal(ctx.calls.overlay.synthetic, true);
		let endCalled = 0;
		api.endCall = (id) => {
			endCalled += 1;
			assert.equal(id, 41);
			return Promise.resolve({ call: makeCall(41, { status: 'ended' }) });
		};
		assert.equal(await ctx.calls.hangupOverlay(), true);
		assert.equal(endCalled, 1);
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 0);
	} finally {
		ctx.restore();
	}

	const other = setup({ ownUserId: 3 });
	try {
		other.calls.handleCallEvent({ event: 'call_state', call: makeCall(42, { createdBy: 1 }) });
		api.callToken = () => Promise.resolve({ call: makeCall(42, { createdBy: 1 }), authToken: 'jwt' });
		await other.calls.joinCall(makeCall(42, { createdBy: 1 }));
		let endCalled = 0;
		api.endCall = () => {
			endCalled += 1;
			return Promise.resolve({});
		};
		assert.equal(await other.calls.hangupOverlay(), true);
		assert.equal(endCalled, 0);
		assert.equal(other.calls.overlay.open, false);
		// Call remains active for others; user only left locally.
		assert.equal(other.calls.activeCalls.value.length, 1);
	} finally {
		other.restore();
	}
});

test('hangup failure: 403 local leave; other errors keep overlay/state and allow retry', async () => {
	const ctx = setup({ ownUserId: 1 });
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(51, { createdBy: 1 }) });
		api.callToken = () => Promise.resolve({ call: makeCall(51, { createdBy: 1 }), authToken: 'jwt' });
		await ctx.calls.joinCall(makeCall(51, { createdBy: 1 }));

		api.endCall = () => Promise.reject(new Error('network down'));
		assert.equal(await ctx.calls.hangupOverlay(), false);
		assert.equal(ctx.calls.overlay.open, true);
		assert.equal(ctx.calls.overlay.ending, false);
		assert.equal(ctx.calls.overlay.endError, 'network down');
		assert.ok(ctx.toasts.at(-1).includes('重试'));
		assert.equal(ctx.calls.activeCalls.value.length, 1);

		api.endCall = () => Promise.resolve({ call: makeCall(51, { status: 'ended' }) });
		assert.equal(await ctx.calls.hangupOverlay(), true);
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 0);
	} finally {
		ctx.restore();
	}

	const forbidden = setup({ ownUserId: 1 });
	try {
		forbidden.calls.handleCallEvent({ event: 'call_state', call: makeCall(52, { createdBy: 1 }) });
		api.callToken = () => Promise.resolve({ call: makeCall(52, { createdBy: 1 }), authToken: 'jwt' });
		await forbidden.calls.joinCall(makeCall(52, { createdBy: 1 }));
		api.endCall = () => Promise.reject(httpError(403, '无权结束', 'FORBIDDEN'));
		assert.equal(await forbidden.calls.hangupOverlay(), true);
		assert.equal(forbidden.calls.overlay.open, false);
		// 403 is local leave: the call stays active (not tombstoned) for the user.
		assert.equal(forbidden.calls.activeCalls.value.length, 1);
	} finally {
		forbidden.restore();
	}
});

test('room banner can end an active call directly even when media entry failed', async () => {
	const ctx = setup({ ownUserId: 1 });
	try {
		ctx.calls.handleCallEvent({ event: 'call_state', call: makeCall(61, { createdBy: 1 }) });
		api.callToken = () => Promise.reject(httpError(502, '无法获取通话凭证，请稍后重试', 'CALL_MEDIA_ERROR'));
		assert.equal(await ctx.calls.joinCall(makeCall(61, { createdBy: 1 })), false);
		// Retry hint must not be duplicated in the toast.
		assert.equal(ctx.toasts.at(-1), '无法获取通话凭证，请稍后重试');
		assert.equal(ctx.calls.overlay.open, false);
		assert.equal(ctx.calls.activeCalls.value.length, 1);
		let endCalled = 0;
		api.endCall = (id) => {
			endCalled += 1;
			assert.equal(id, 61);
			return Promise.resolve({ call: makeCall(61, { status: 'ended' }) });
		};
		assert.equal(await ctx.calls.endCall(ctx.calls.activeRoomCall.value), true);
		assert.equal(endCalled, 1);
		assert.equal(ctx.calls.activeCalls.value.length, 0);
		assert.equal(ctx.calls.endingCallId.value, 0);

		// Non-privileged members cannot end from the banner.
		const member = setup({ ownUserId: 2 });
		try {
			member.calls.handleCallEvent({ event: 'call_state', call: makeCall(62, { createdBy: 1 }) });
			api.endCall = () => Promise.reject(new Error('must not be called'));
			assert.equal(await member.calls.endCall(makeCall(62, { createdBy: 1 })), false);
			assert.equal(member.calls.activeCalls.value.length, 1);
		} finally {
			member.restore();
		}
	} finally {
		ctx.restore();
	}
});
