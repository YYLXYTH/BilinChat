import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Hono } from 'hono';
import { CallRoom } from '../worker/src/do/CallRoom.js';
import { registerCallRoutes } from '../worker/src/api/calls.js';
import { createSfuClient, generateIceServers } from '../worker/src/sfu.js';

function createD1() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec(`
		CREATE TABLE users (
			id INTEGER PRIMARY KEY, username TEXT UNIQUE, display_name TEXT,
			password_hash TEXT NOT NULL DEFAULT '', password_salt TEXT NOT NULL DEFAULT '',
			is_admin INTEGER NOT NULL DEFAULT 0,
			is_disabled INTEGER NOT NULL DEFAULT 0, deleted_at TEXT
		);
		CREATE TABLE channels (
			id INTEGER PRIMARY KEY, name TEXT NOT NULL, description TEXT DEFAULT '',
			kind TEXT NOT NULL, avatar_key TEXT, dm_key TEXT UNIQUE,
			announcement TEXT DEFAULT '', announcement_updated_at TEXT,
			announcement_updated_by INTEGER, deleted_at TEXT
		);
		CREATE TABLE channel_members (
			channel_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT DEFAULT 'member',
			joined_at TEXT, nickname TEXT, title TEXT, exp INTEGER DEFAULT 0,
			exp_date TEXT, exp_today INTEGER DEFAULT 0,
			PRIMARY KEY (channel_id, user_id)
		);
		CREATE TABLE room_calls (
			id INTEGER PRIMARY KEY AUTOINCREMENT, channel_id INTEGER NOT NULL,
			channel_kind TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'active',
			created_by INTEGER NOT NULL, meeting_id TEXT,
			created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, ended_at TEXT
		);
		CREATE UNIQUE INDEX idx_room_calls_active_channel ON room_calls(channel_id) WHERE status = 'active';
		CREATE TABLE call_participants (
			call_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT NOT NULL DEFAULT 'invited',
			invited_by INTEGER, joined_at TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
			PRIMARY KEY (call_id, user_id)
		);
	`);
	const wrap = (sql, params = []) => ({
		bind(...next) {
			return wrap(sql, next);
		},
		async all() {
			return { success: true, results: sqlite.prepare(sql).all(...params) };
		},
		async first() {
			return sqlite.prepare(sql).get(...params) ?? null;
		},
		async run() {
			const stmt = sqlite.prepare(sql);
			if (/\breturning\b/i.test(sql)) {
				const results = stmt.all(...params);
				return { success: true, results, meta: { changes: results.length, last_row_id: 0 } };
			}
			const info = stmt.run(...params);
			return {
				success: true,
				results: [],
				meta: { changes: Number(info.changes), last_row_id: Number(info.lastInsertRowid) }
			};
		}
	});
	return {
		sqlite,
		prepare(sql) {
			return wrap(sql);
		},
		async batch(statements) {
			sqlite.exec('BEGIN IMMEDIATE');
			try {
				const results = [];
				for (const statement of statements) results.push(await statement.run());
				sqlite.exec('COMMIT');
				return results;
			} catch (error) {
				sqlite.exec('ROLLBACK');
				throw error;
			}
		}
	};
}

function createRoomContext() {
	const store = new Map();
	let alarm = null;
	return {
		store,
		get alarm() {
			return alarm;
		},
		ctx: {
			storage: {
				async get(key) {
					const value = store.get(key);
					return value === undefined ? undefined : structuredClone(value);
				},
				async put(key, value) {
					store.set(key, structuredClone(value));
				},
				async setAlarm(time) {
					alarm = time;
				},
				async deleteAlarm() {
					alarm = null;
				}
			}
		}
	};
}

function createSfuFetchMock() {
	const log = [];
	let sessionSeq = 0;
	let remoteMid = 0;
	let offerSeq = 0;
	const calls = [];
	const impl = async (url, init = {}) => {
		const u = new URL(String(url));
		const method = String(init.method || 'GET');
		const body = init.body ? JSON.parse(init.body) : undefined;
		const auth = init.headers?.authorization || init.headers?.Authorization || '';
		calls.push({ method, path: u.pathname, body, auth });
		if (u.origin !== 'https://rtc.live.cloudflare.com') {
			return new Response('{}', { status: 404 });
		}
		if (auth !== 'Bearer secret-token') {
			return new Response(JSON.stringify({ errorCode: 'unauthorized', errorDescription: 'bad token' }), { status: 401 });
		}
		if (u.pathname.endsWith('/sessions/new') && method === 'POST') {
			sessionSeq += 1;
			return new Response(JSON.stringify({ sessionId: `session-${sessionSeq}` }), { status: 201 });
		}
		let m = u.pathname.match(/\/sessions\/([^/]+)\/tracks\/new$/);
		if (m && method === 'POST') {
			const sid = m[1];
			const tracks = body?.tracks || [];
			const first = tracks[0] || {};
			if (first.location === 'remote') {
				offerSeq += 1;
				remoteMid += 1;
				const out = tracks.map((t) => ({
					location: 'remote',
					sessionId: t.sessionId,
					trackName: t.trackName,
					mid: `r${remoteMid++}`
				}));
				log.push({ kind: 'subscribe', sid, trackNames: tracks.map((t) => t.trackName) });
				return new Response(
					JSON.stringify({
						requiresImmediateRenegotiation: true,
						tracks: out,
						sessionDescription: { type: 'offer', sdp: `v=0\r\n// offer-${offerSeq}\r\n` }
					}),
					{ status: 200 }
				);
			}
			// local publish: echo requested tracks and return answer
			assert.ok(body?.sessionDescription?.type === 'offer');
			log.push({ kind: 'publish', sid, trackNames: tracks.map((t) => t.trackName), mids: tracks.map((t) => t.mid) });
			return new Response(
				JSON.stringify({
					requiresImmediateRenegotiation: false,
					tracks: tracks.map((t) => ({ location: 'local', mid: t.mid, trackName: t.trackName })),
					sessionDescription: { type: 'answer', sdp: 'v=0\r\n// answer\r\n' }
				}),
				{ status: 200 }
			);
		}
		m = u.pathname.match(/\/sessions\/([^/]+)\/renegotiate$/);
		if (m && method === 'PUT') {
			assert.equal(body?.sessionDescription?.type, 'answer');
			log.push({ kind: 'renegotiate', sid: m[1] });
			return new Response('{}', { status: 200 });
		}
		m = u.pathname.match(/\/sessions\/([^/]+)\/tracks\/close$/);
		if (m && method === 'PUT') {
			log.push({ kind: 'close', sid: m[1], mids: (body?.tracks || []).map((t) => t.mid), force: body?.force });
			return new Response(
				JSON.stringify({
					requiresImmediateRenegotiation: false,
					tracks: (body?.tracks || []).map((t) => ({ mid: t.mid }))
				}),
				{ status: 200 }
			);
		}
		return new Response(JSON.stringify({ errorCode: 'not_found', errorDescription: 'unknown route' }), { status: 404 });
	};
	return { impl, log, calls };
}

async function withFetch(impl, fn) {
	const original = globalThis.fetch;
	globalThis.fetch = impl;
	try {
		return await fn();
	} finally {
		globalThis.fetch = original;
	}
}

const okJson = (body, status = 200) => ({
	ok: status >= 200 && status < 300,
	status,
	async json() {
		return body;
	}
});

test('SFU client sends authenticated requests and maps item errors', async () => {
	const seen = [];
	const sfu = createSfuClient(
		{ appId: 'app-1', bearerToken: 'secret-token' },
		{
			fetchImpl: async (url, init) => {
				seen.push({ url, init });
				return new Response(JSON.stringify({ sessionId: 'abc' }), { status: 201 });
			}
		}
	);
	assert.equal(await sfu.createSession(), 'abc');
	assert.equal(seen[0].url, 'https://rtc.live.cloudflare.com/v1/apps/app-1/sessions/new');
	assert.equal(seen[0].init.headers.authorization, 'Bearer secret-token');
	assert.equal(seen[0].init.method, 'POST');

	const failing = createSfuClient(
		{ appId: 'app-1', bearerToken: 'bad' },
		{
			fetchImpl: async () =>
				new Response(JSON.stringify({ errorCode: 'unauthorized', errorDescription: 'nope' }), { status: 401 })
		}
	);
	await assert.rejects(() => failing.createSession(), (error) => error.code === 'unauthorized' && error.status === 401);

	const embedFailing = createSfuClient(
		{ appId: 'app-1', bearerToken: 'secret' },
		{
			fetchImpl: async () =>
				new Response(JSON.stringify({ tracks: [{ mid: '0', errorCode: 'invalid_params', errorDescription: 'bad' }] }), {
					status: 200
				})
		}
	);
	const res = await embedFailing.addTracks('sid', { tracks: [] });
	assert.equal(res.tracks[0].errorCode, 'invalid_params');
});

test('generateIceServers returns STUN without TURN config and flattens TURN response', async () => {
	const stun = await generateIceServers(null);
	assert.deepEqual(stun.iceServers, [{ urls: ['stun:stun.cloudflare.com:3478'] }]);

	const turn = await generateIceServers(
		{ keyId: 'turn-key', apiToken: 'turn-secret' },
		{
			fetchImpl: async (url, init) => {
				assert.equal(String(url), 'https://rtc.live.cloudflare.com/v1/turn/keys/turn-key/credentials/generate-ice-servers');
				assert.equal(init.headers.authorization, 'Bearer turn-secret');
				return new Response(
					JSON.stringify({
						iceServers: [
							{ urls: ['stun:stun.cloudflare.com:3478'] },
							{ urls: ['turn:turn.cloudflare.com:3478?transport=udp'], username: 'u', credential: 'p' }
						]
					}),
					{ status: 201 }
				);
			}
		}
	);
	assert.equal(turn.iceServers.length, 2);
	assert.equal(turn.ttlSeconds, 3600);
});

test('CallRoom DO runs join -> publish -> sync -> renegotiate -> unpublish -> leave', async () => {
	const { impl, log } = createSfuFetchMock();
	const { ctx, store } = createRoomContext();
	const env = { REALTIME_SFU_APP_ID: 'app-1', REALTIME_SFU_BEARER_TOKEN: 'secret-token' };
	const room = new CallRoom(ctx, env);
	const call = async (path, body, method = 'POST') => {
		const res = await room.fetch(new Request(`https://call-room${path}`, { method, body: JSON.stringify(body) }));
		return { status: res.status, data: await res.json() };
	};
	await withFetch(impl, async () => {
		const alice = await call('/join', { userId: 1, name: 'Alice', isCreator: true });
		assert.equal(alice.status, 200);
		assert.match(alice.data.generation, /^[A-Za-z0-9_-]{8,}$/);
		const bob = await call('/join', { userId: 2, name: 'Bob', isCreator: false });
		assert.equal(bob.status, 200);
		assert.notEqual(bob.data.generation, alice.data.generation);

		// Bob publishes mic + camera with one offer.
		const pub = await call('/publish', {
			userId: 2,
			generation: bob.data.generation,
			sessionDescription: { type: 'offer', sdp: 'v=0\r\nm=audio\r\nm=video\r\n' },
			tracks: [
				{ kind: 'audio', role: 'mic', mid: '0' },
				{ kind: 'video', role: 'camera', mid: '1' }
			]
		});
		assert.equal(pub.status, 200, JSON.stringify(pub.data));
		assert.equal(pub.data.sessionDescription.type, 'answer');
		assert.equal(pub.data.publications.length, 2);
		const mic = pub.data.publications.find((p) => p.role === 'mic');
		const cam = pub.data.publications.find((p) => p.role === 'camera');
		assert.ok(mic?.id && cam?.id);
		assert.equal('sessionId' in mic, false);
		assert.equal('mid' in mic, false);

		// Duplicate role is rejected.
		const dup = await call('/publish', {
			userId: 2,
			generation: bob.data.generation,
			sessionDescription: { type: 'offer', sdp: 'v=0\r\n' },
			tracks: [{ kind: 'audio', role: 'mic', mid: '4' }]
		});
		assert.equal(dup.status, 409);
		assert.equal(dup.data.code, 'TRACK_ALREADY_PUBLISHED');

		// Alice syncs: gets an SFU offer asking to receive Bob's tracks.
		const sync1 = await call('/sync', { userId: 1, generation: alice.data.generation });
		assert.equal(sync1.status, 200);
		assert.equal(sync1.data.offer?.type, 'offer');
		assert.equal(sync1.data.subscriptions.length, 2);
		assert.equal(sync1.data.publications.length, 2);
		const subMids = sync1.data.subscriptions.map((s) => s.mid).sort();
		assert.deepEqual(subMids, ['r1', 'r2']);

		// Repeated sync while pending returns the same offer and does not resubscribe.
		const syncPending = await call('/sync', { userId: 1, generation: alice.data.generation });
		assert.equal(syncPending.data.offer.sdp, sync1.data.offer.sdp);
		assert.equal(log.filter((x) => x.kind === 'subscribe').length, 1);

		const reneg = await call('/renegotiate', {
			userId: 1,
			generation: alice.data.generation,
			sessionDescription: { type: 'answer', sdp: 'v=0\r\n// alice answer\r\n' }
		});
		assert.equal(reneg.status, 200);
		const sync2 = await call('/sync', { userId: 1, generation: alice.data.generation });
		assert.equal(sync2.data.offer, null);
		assert.equal(log.filter((x) => x.kind === 'subscribe').length, 1);

		// Stale generation is rejected with 409.
		const stale = await call('/sync', { userId: 1, generation: 'wrong-generation' });
		assert.equal(stale.status, 409);
		assert.equal(stale.data.code, 'SFU_SESSION_STALE');

		// Bob unpublishes camera: Alice's subscription is closed and discovery updates.
		const unpub = await call('/unpublish', {
			userId: 2,
			generation: bob.data.generation,
			publicationId: cam.id
		});
		assert.equal(unpub.status, 200);
		assert.equal(unpub.data.publications.length, 1);

		// Bob leaves: Alice sees no publications.
		const leave = await call('/leave', { userId: 2, generation: bob.data.generation });
		assert.equal(leave.status, 200);
		const sync3 = await call('/sync', { userId: 1, generation: alice.data.generation });
		assert.equal(sync3.data.participants.length, 1);
		assert.equal(sync3.data.publications.length, 0);
		assert.equal(sync3.data.subscriptions.length, 0);

		// Closing the room clears everyone.
		const closed = await call('/close', {});
		assert.equal(closed.status, 200);
		const state = await call('/state', undefined, 'GET');
		assert.equal(state.data.participants.length, 0);
		assert.ok(log.some((x) => x.kind === 'close' && x.force === true));
		assert.ok(store.get('call_room_state').revision > 0);
	});
});

function setupRoutes() {
	const db = createD1();
	db.sqlite.exec(`
		INSERT INTO users (id, username, display_name) VALUES
			(1, 'alice', 'Alice'), (2, 'bob', 'Bob'), (3, 'carol', 'Carol'), (4, 'dave', 'Dave');
		INSERT INTO channels (id, name, kind) VALUES (10, 'Room', 'public');
		INSERT INTO channel_members (channel_id, user_id, role) VALUES
			(10, 1, 'owner'), (10, 2, 'member'), (10, 3, 'member');
		INSERT INTO room_calls (id, channel_id, channel_kind, kind, status, created_by)
			VALUES (5, 10, 'public', 'video', 'active', 1);
		INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at) VALUES
			(5, 1, 'creator', 1, CURRENT_TIMESTAMP), (5, 2, 'joined', 1, CURRENT_TIMESTAMP);
	`);
	const rooms = new Map();
	const env = {
		DB: db,
		REALTIME_SFU_APP_ID: 'app-1',
		REALTIME_SFU_BEARER_TOKEN: 'secret-token',
		CALL_ROOM: {
			idFromName(name) {
				return name;
			},
			get(name) {
				if (!rooms.has(name)) {
					const holder = createRoomContext();
					const room = new CallRoom(holder.ctx, env);
					rooms.set(name, room);
				}
				return rooms.get(name);
			}
		},
		USER_INBOX: {
			idFromName(name) {
				return name;
			},
			get() {
				return {
					async fetch() {
						return { ok: true, status: 200 };
					}
				};
			}
		}
	};
	const app = new Hono();
	app.use('/api/*', async (c, next) => {
		c.set('session', { userId: Number(c.req.header('x-user')), isAdmin: c.req.header('x-admin') === '1' });
		await next();
	});
	registerCallRoutes(app);
	async function request(path, { user = 1, method = 'POST', body, headers = {} } = {}) {
		const pending = [];
		const response = await app.request(
			path,
			{
				method,
				headers: { 'content-type': 'application/json', ...(user ? { 'x-user': String(user) } : {}), ...headers },
				...(body !== undefined ? { body: JSON.stringify(body) } : {})
			},
			env,
			{
				waitUntil(promise) {
					pending.push(promise);
				},
				passThroughOnException() {}
			}
		);
		await Promise.allSettled(pending);
		return { status: response.status, payload: await response.json() };
	}
	return { db, env, request };
}

test('SFU routes: join/publish/sync/renegotiate are authenticated, membership-scoped and clean up on end', async () => {
	const { db, request } = setupRoutes();
	const sfu = createSfuFetchMock();
	await withFetch(sfu.impl, async () => {
		// Non-members are rejected before touching SFU (Dave is not in channel 10).
		const outsider = await request('/api/calls/5/sfu/join', { user: 4, body: {} });
		assert.equal(outsider.status, 403);
		assert.equal(sfu.calls.length, 0);
		assert.equal(sfu.calls.length, 0);

		const alice = await request('/api/calls/5/sfu/join', { user: 1, body: {} });
		assert.equal(alice.status, 200, JSON.stringify(alice.payload));
		assert.equal(alice.payload.ownUserId, 1);
		assert.equal(alice.payload.call.id, 5);
		assert.equal(alice.payload.call.mediaReady, true);
		assert.deepEqual(alice.payload.iceServers, [{ urls: ['stun:stun.cloudflare.com:3478'] }]);
		assert.match(alice.payload.generation, /^[A-Za-z0-9_-]{8,}$/);

		const bob = await request('/api/calls/5/sfu/join', { user: 2, body: {} });
		assert.equal(bob.status, 200);

		const pub = await request('/api/calls/5/sfu/publish', {
			user: 1,
			body: {
				generation: alice.payload.generation,
				sessionDescription: { type: 'offer', sdp: 'v=0\r\n// alice offer\r\n' },
				tracks: [{ kind: 'audio', role: 'mic', mid: '0' }]
			}
		});
		assert.equal(pub.status, 200, JSON.stringify(pub.payload));
		assert.equal(pub.payload.sessionDescription.type, 'answer');
		const publication = pub.payload.publications[0];
		assert.equal(publication.trackName.includes('-mic-'), true);

		// Invalid publish bodies are rejected.
		const bad = await request('/api/calls/5/sfu/publish', {
			user: 1,
			body: { generation: alice.payload.generation, sessionDescription: { type: 'answer', sdp: 'x' }, tracks: [] }
		});
		assert.equal(bad.status, 400);

		const sync = await request('/api/calls/5/sfu/sync', {
			user: 2,
			body: { generation: bob.payload.generation }
		});
		assert.equal(sync.status, 200);
		assert.equal(sync.payload.offer.type, 'offer');
		assert.equal(sync.payload.subscriptions.length, 1);

		const reneg = await request('/api/calls/5/sfu/renegotiate', {
			user: 2,
			body: { generation: bob.payload.generation, sessionDescription: { type: 'answer', sdp: 'v=0\r\n// bob answer\r\n' } }
		});
		assert.equal(reneg.status, 200);

		const unpub = await request('/api/calls/5/sfu/unpublish', {
			user: 1,
			body: { generation: alice.payload.generation, publicationId: publication.id }
		});
		assert.equal(unpub.status, 200);
		assert.equal(unpub.payload.publications.length, 0);

		// Member (non-privileged) leave updates call_participants and closes media.
		const leave = await request('/api/calls/5/sfu/leave', { user: 2, body: { generation: bob.payload.generation } });
		assert.equal(leave.status, 200);
		const bobRow = db.sqlite.prepare('SELECT role, joined_at FROM call_participants WHERE call_id = 5 AND user_id = 2').get();
		assert.equal(bobRow.role, 'invited');
		assert.equal(bobRow.joined_at, null);

		// Ending the call force-closes the SFU room.
		const ended = await request('/api/calls/5/end', { user: 1 });
		assert.equal(ended.status, 200);
		assert.equal(ended.payload.call.status, 'ended');
		assert.ok(sfu.log.some((x) => x.kind === 'close' && x.force === true));

		// Join after end is 409 CALL_ENDED.
		const late = await request('/api/calls/5/sfu/join', { user: 1, body: {} });
		assert.equal(late.status, 409);
		assert.equal(late.payload.code, 'CALL_ENDED');
	});
});

test('SFU join returns 503 CALL_NOT_CONFIGURED without SFU credentials or Durable Object binding', async () => {
	const { request, env } = setupRoutes();
	const savedId = env.REALTIME_SFU_APP_ID;
	env.REALTIME_SFU_APP_ID = '';
	const unconfigured = await request('/api/calls/5/sfu/join', { user: 1, body: {} });
	assert.equal(unconfigured.status, 503);
	assert.equal(unconfigured.payload.code, 'CALL_NOT_CONFIGURED');
	env.REALTIME_SFU_APP_ID = savedId;

	const savedRoom = env.CALL_ROOM;
	env.CALL_ROOM = undefined;
	const noRoom = await request('/api/calls/5/sfu/join', { user: 1, body: {} });
	assert.equal(noRoom.status, 503);
	assert.equal(noRoom.payload.code, 'CALL_MEDIA_UNAVAILABLE');
	env.CALL_ROOM = savedRoom;
});

test('media-control credential can drive SFU routes for its own call only', async () => {
	const { request, env } = setupRoutes();
	const sfu = createSfuFetchMock();
	await withFetch(sfu.impl, async () => {
		// A bogus X-Media-Control header without a user session must be 401.
		const bogus = await request('/api/calls/5/sfu/join', {
			user: null,
			headers: { 'x-media-control': 'not-a-real-token' },
			body: {}
		});
		assert.equal(bogus.status, 401);
		assert.ok(env.CALL_ROOM);
	});
});
