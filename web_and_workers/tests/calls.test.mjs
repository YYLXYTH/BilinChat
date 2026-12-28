import assert from 'node:assert/strict';
import test from 'node:test';
import {
	buildCallTitle,
	CALL_KINDS,
	callParticipantCustomId,
	HOST_PRESET,
	mapCallRow,
	MAX_CALL_INVITEES,
	PARTICIPANT_PRESET,
	parsePositiveId,
	parseUserIdList,
	realtimeKitAddParticipant,
	realtimeKitCreateMeeting,
	realtimeKitEnsureParticipantToken,
	ROOM_KINDS
} from '../worker/src/api/calls.js';
import {
	notifyCallEnded,
	notifyCallInvited,
	notifyCallState
} from '../worker/src/notifications.js';
import {
	isRealtimeKitConfigured,
	resolveRealtimeKitConfig
} from '../worker/src/runtime-config.js';
import { buildFeatures } from '../worker/src/runtime-config.js';

const CONFIG = {
	accountId: 'acc-123',
	appId: 'app-456',
	apiToken: 'secret-token'
};

function jsonResponse(body, status = 200) {
	return {
		ok: status >= 200 && status < 300,
		status,
		async json() {
			return body;
		}
	};
}

test('resolveRealtimeKitConfig requires app id, token and account id', () => {
	assert.equal(resolveRealtimeKitConfig(undefined), null);
	assert.equal(resolveRealtimeKitConfig({}), null);
	assert.equal(
		resolveRealtimeKitConfig({ REALTIMEKIT_APP_ID: 'app', REALTIMEKIT_API_TOKEN: 'tok' }),
		null
	);
	assert.equal(
		resolveRealtimeKitConfig({ REALTIMEKIT_APP_ID: 'app', REALTIMEKIT_ACCOUNT_ID: 'acc' }),
		null
	);
	assert.equal(isRealtimeKitConfigured({ REALTIMEKIT_APP_ID: ' app ' }), false);

	assert.deepEqual(
		resolveRealtimeKitConfig({
			REALTIMEKIT_APP_ID: ' app ',
			REALTIMEKIT_API_TOKEN: ' tok ',
			REALTIMEKIT_ACCOUNT_ID: ' acc '
		}),
		{ appId: 'app', apiToken: 'tok', accountId: 'acc' }
	);
	assert.equal(
		resolveRealtimeKitConfig({
			REALTIMEKIT_APP_ID: 'app',
			REALTIMEKIT_API_TOKEN: 'tok',
			CLOUDFLARE_ACCOUNT_ID: 'cf-acc'
		}).accountId,
		'cf-acc'
	);
	assert.equal(
		resolveRealtimeKitConfig({
			REALTIMEKIT_APP_ID: 'app',
			REALTIMEKIT_API_TOKEN: 'tok',
			CF_ACCOUNT_ID: 'cf-legacy'
		}).accountId,
		'cf-legacy'
	);
	assert.equal(isRealtimeKitConfigured(CONFIG), true);
	assert.deepEqual(buildFeatures({}, { REALTIMEKIT_APP_ID: 'app' }).calls, {
		enabled: true,
		mediaReady: false
	});
});

test('call constants and input parsers validate strictly', () => {
	assert.deepEqual(ROOM_KINDS, ['public', 'private', 'dm']);
	assert.deepEqual(CALL_KINDS, ['voice', 'video', 'screen']);
	assert.equal(parsePositiveId(12), 12);
	assert.equal(parsePositiveId(' 42 '), 42);
	assert.equal(parsePositiveId('0'), null);
	assert.equal(parsePositiveId('-1'), null);
	assert.equal(parsePositiveId('1.5'), null);
	assert.equal(parsePositiveId('abc'), null);
	assert.equal(parsePositiveId(''), null);
	assert.equal(parsePositiveId(null), null);
	assert.equal(parsePositiveId(true), null);

	assert.deepEqual(parseUserIdList([2, '3', 2]), [2, 3]);
	assert.deepEqual(parseUserIdList([]), []);
	assert.equal(parseUserIdList('2'), null);
	assert.equal(parseUserIdList([2, 0]), null);
	assert.equal(parseUserIdList([2, true]), null);
	assert.equal(parseUserIdList([2, 2.5]), null);
	const tooMany = Array.from({ length: MAX_CALL_INVITEES + 1 }, (_, index) => index + 1);
	assert.equal(parseUserIdList(tooMany), null);
	assert.equal(callParticipantCustomId(7, 9), 'call:7:user:9');
});

test('mapCallRow produces the public call JSON shape', () => {
	const call = mapCallRow(
		{
			id: '5',
			kind: 'video',
			status: 'active',
			channel_id: '10',
			channel_kind: 'private',
			created_by: '3',
			creator_name: 'Alice',
			created_at: '2026-12-26 08:00:00',
			ended_at: null,
			meeting_id: 'rk-meeting'
		},
		[
			{ user_id: 3, role: 'creator' },
			{ user_id: 4, role: 'invited' }
		],
		{ mediaReady: true }
	);
	assert.deepEqual(call, {
		id: 5,
		kind: 'video',
		status: 'active',
		channelId: 10,
		channelKind: 'private',
		createdBy: 3,
		creatorName: 'Alice',
		createdAt: '2026-12-26T08:00:00Z',
		endedAt: null,
		mediaReady: true,
		participants: [
			{ userId: 3, role: 'creator' },
			{ userId: 4, role: 'invited' }
		]
	});
	assert.equal('meeting_id' in call, false);
	assert.equal('meetingId' in call, false);

	const ended = mapCallRow(
		{
			id: 6,
			kind: 'voice',
			status: 'ended',
			channel_id: 11,
			channel_kind: 'dm',
			created_by: 1,
			creator_name: '',
			created_at: '2026-12-26 08:00:00',
			ended_at: '2026-12-26 08:05:00'
		},
		[],
		{}
	);
	assert.equal(ended.mediaReady, false);
	assert.equal(ended.endedAt, '2026-12-26T08:05:00Z');
	assert.deepEqual(ended.participants, []);
	assert.ok(buildCallTitle('screen', '张三').includes('屏幕共享'));
	assert.ok(buildCallTitle('voice', 'x'.repeat(100)).length <= 120);
});

test('realtimeKitCreateMeeting calls the meetings endpoint and parses data/result', async () => {
	const calls = [];
	const fetchImpl = async (url, init) => {
		calls.push({ url, init });
		return jsonResponse({ success: true, data: { id: 'meeting-uuid' } }, 201);
	};
	const meetingId = await realtimeKitCreateMeeting(
		CONFIG,
		{ title: 'Alice 发起的视频通话' },
		fetchImpl
	);
	assert.equal(meetingId, 'meeting-uuid');
	assert.equal(calls.length, 1);
	assert.equal(
		calls[0].url,
		'https://api.cloudflare.com/client/v4/accounts/acc-123/realtime/kit/app-456/meetings'
	);
	assert.equal(calls[0].init.method, 'POST');
	assert.equal(calls[0].init.headers.authorization, 'Bearer secret-token');
	assert.deepEqual(JSON.parse(calls[0].init.body), { title: 'Alice 发起的视频通话' });

	const legacy = await realtimeKitCreateMeeting(CONFIG, { title: 't' }, async () =>
		jsonResponse({ success: true, result: { id: 'legacy-id' } })
	);
	assert.equal(legacy, 'legacy-id');

	const failed = await realtimeKitCreateMeeting(CONFIG, { title: 't' }, async () =>
		jsonResponse({ success: false, error: { message: 'nope' } }, 403)
	);
	assert.equal(failed, null);
	assert.equal(await realtimeKitCreateMeeting(null, { title: 't' }), null);

	const thrown = await realtimeKitCreateMeeting(CONFIG, { title: 't' }, async () => {
		throw new Error('network down');
	});
	assert.equal(thrown, null);
});

test('realtimeKitAddParticipant sends custom id + preset and falls back to participant preset', async () => {
	const requests = [];
	const fetchImpl = async (url, init) => {
		const body = JSON.parse(init.body);
		requests.push({ url, init, body });
		if (body.preset_name === HOST_PRESET) {
			return jsonResponse({ success: false, error: { message: 'preset not found' } }, 400);
		}
		return jsonResponse(
			{ success: true, data: { id: 'rk-p-1', token: 'participant-jwt' } },
			201
		);
	};

	const result = await realtimeKitAddParticipant(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 9, name: 'Alice', presetName: HOST_PRESET },
		fetchImpl
	);
	assert.deepEqual(result, {
		ok: true,
		status: 201,
		participantId: 'rk-p-1',
		token: 'participant-jwt'
	});
	assert.equal(requests.length, 2);
	assert.equal(
		requests[0].url,
		'https://api.cloudflare.com/client/v4/accounts/acc-123/realtime/kit/app-456/meetings/meeting-uuid/participants'
	);
	assert.equal(requests[0].init.method, 'POST');
	assert.equal(requests[0].init.headers.authorization, 'Bearer secret-token');
	assert.deepEqual(requests[0].body, {
		custom_participant_id: 'call:5:user:9',
		preset_name: HOST_PRESET,
		name: 'Alice'
	});
	assert.equal(requests[1].body.preset_name, PARTICIPANT_PRESET);

	const direct = await realtimeKitAddParticipant(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 10, name: 'Bob' },
		async () =>
			jsonResponse({ success: true, data: { id: 'rk-p-2', token: 'tok-2' } }, 201)
	);
	assert.equal(direct.ok, true);
	assert.equal(direct.token, 'tok-2');

	const missing = await realtimeKitAddParticipant(CONFIG, '', { callId: 1, userId: 1 });
	assert.equal(missing.ok, false);
	assert.equal(missing.token, '');
});

test('realtimeKitEnsureParticipantToken reuses existing participant and refreshes token', async () => {
	const requests = [];
	const fetchImpl = async (url, init) => {
		requests.push({ url, method: init.method });
		if (url.endsWith('/participants') && init.method === 'POST') {
			return jsonResponse({ success: false, error: { message: 'exists' } }, 409);
		}
		if (url.endsWith('/participants') && init.method === 'GET') {
			return jsonResponse({
				success: true,
				data: {
					participants: [
						{ id: 'other', custom_participant_id: 'call:5:user:1' },
						{ id: 'rk-existing', custom_participant_id: 'call:5:user:9' }
					]
				}
			});
		}
		if (url.endsWith('/participants/rk-existing/token') && init.method === 'POST') {
			return jsonResponse({ success: true, data: { token: 'fresh-jwt' } });
		}
		return jsonResponse({ success: false }, 500);
	};

	const result = await realtimeKitEnsureParticipantToken(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 9, name: 'Alice' },
		fetchImpl
	);
	assert.deepEqual(result, { ok: true, token: 'fresh-jwt', participantId: 'rk-existing' });
	assert.deepEqual(
		requests.map((item) => item.method),
		['POST', 'GET', 'POST']
	);
	assert.ok(
		requests[2].url.endsWith(
			'/meetings/meeting-uuid/participants/rk-existing/token'
		)
	);

	// First add succeeds → no list/refresh round trip.
	const direct = await realtimeKitEnsureParticipantToken(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 9, name: 'Alice' },
		async (url, init) => {
			assert.equal(init.method, 'POST');
			return jsonResponse({ success: true, data: { id: 'new', token: 'new-jwt' } }, 201);
		}
	);
	assert.deepEqual(direct, { ok: true, token: 'new-jwt', participantId: 'new' });

	// Nothing resolvable → structured failure, no throw.
	const failed = await realtimeKitEnsureParticipantToken(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 9, name: 'Alice' },
		async () => jsonResponse({ success: false }, 500)
	);
	assert.equal(failed.ok, false);
	assert.equal(failed.token, '');
});

test('call presets match RealtimeKit defaults and missing presets fall back to an available app preset', async () => {
	assert.equal(HOST_PRESET, 'group_call_host');
	assert.equal(PARTICIPANT_PRESET, 'group_call_participant');
	const requestedPresets = [];
	const fetchImpl = async (url, init) => {
		if (url.endsWith('/presets') && init.method === 'GET') {
			return jsonResponse({
				success: true,
				data: [{ name: 'group_call_guest' }, { name: 'group_call_participant' }]
			});
		}
		if (url.endsWith('/participants') && init.method === 'POST') {
			const body = JSON.parse(init.body);
			requestedPresets.push(body.preset_name);
			if (body.preset_name === 'missing_preset') {
				return jsonResponse({ success: false }, 400);
			}
			return jsonResponse({ success: true, data: { id: 'p-fallback', token: 'fallback-jwt' } }, 201);
		}
		if (url.endsWith('/participants') && init.method === 'GET') {
			return jsonResponse({ success: true, data: { participants: [] } });
		}
		return jsonResponse({ success: false }, 404);
	};
	const result = await realtimeKitEnsureParticipantToken(
		CONFIG,
		'meeting-uuid',
		{ callId: 5, userId: 9, name: 'Alice', presetName: 'missing_preset' },
		fetchImpl
	);
	assert.deepEqual(result, { ok: true, token: 'fallback-jwt', participantId: 'p-fallback' });
	assert.deepEqual(requestedPresets, ['missing_preset', PARTICIPANT_PRESET]);
});

test('call inbox helpers deliver event payloads to the requested users only', async () => {
	const delivered = [];
	const env = {
		USER_INBOX: {
			idFromName(name) {
				return name;
			},
			get(id) {
				return {
					async fetch(url, init) {
						delivered.push({ id, url, payload: JSON.parse(init.body) });
						return { ok: true, status: 200 };
					}
				};
			}
		}
	};
	const call = { id: 5, kind: 'voice', status: 'active' };
	await notifyCallState(env, [1, 2], call);
	await notifyCallInvited(env, [2], {
		call,
		inviter: { id: 1, displayName: 'Alice' },
		room: { id: 10, kind: 'dm', name: 'Alice' }
	});
	await notifyCallEnded(env, [1, 2], { callId: 5, room: { id: 10, kind: 'dm' } });

	const stateEvents = delivered.filter((item) => item.payload.event === 'call_state');
	assert.equal(stateEvents.length, 2);
	assert.deepEqual(stateEvents.map((item) => item.id).sort(), ['user:1', 'user:2']);
	assert.deepEqual(stateEvents[0].payload, { type: 'event', event: 'call_state', call });

	const invited = delivered.filter((item) => item.payload.event === 'call_invited');
	assert.equal(invited.length, 1);
	assert.equal(invited[0].id, 'user:2');
	assert.deepEqual(invited[0].payload, {
		type: 'event',
		event: 'call_invited',
		call,
		inviter: { id: 1, displayName: 'Alice' },
		room: { id: 10, kind: 'dm', name: 'Alice' }
	});

	const ended = delivered.filter((item) => item.payload.event === 'call_ended');
	assert.equal(ended.length, 2);
	assert.deepEqual(ended[0].payload, {
		type: 'event',
		event: 'call_ended',
		callId: 5,
		room: { id: 10, kind: 'dm' }
	});

	// Never throws when the inbox binding is missing.
	await notifyCallState({}, [1], call);
});
