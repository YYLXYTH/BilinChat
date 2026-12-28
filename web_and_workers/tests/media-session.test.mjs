import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Hono } from 'hono';
import { registerCallRoutes, MEDIA_TICKET_TTL_SECONDS, MEDIA_CONTROL_TTL_SECONDS } from '../worker/src/api/calls.js';
import { isMediaSessionExemptPath, authMiddleware } from '../worker/src/middleware.js';
import { CallRoom } from '../worker/src/do/CallRoom.js';

const SCHEMA = `
CREATE TABLE users (
  id INTEGER PRIMARY KEY, username TEXT UNIQUE, display_name TEXT,
  password_hash TEXT NOT NULL DEFAULT '', password_salt TEXT NOT NULL DEFAULT '',
  is_admin INTEGER NOT NULL DEFAULT 0, is_disabled INTEGER NOT NULL DEFAULT 0,
  push_include_preview INTEGER NOT NULL DEFAULT 1, session_version INTEGER NOT NULL DEFAULT 0,
  deleted_at TEXT
);
CREATE TABLE channels (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL, description TEXT DEFAULT '', kind TEXT NOT NULL,
  avatar_key TEXT, dm_key TEXT UNIQUE, announcement TEXT DEFAULT '', announcement_updated_at TEXT,
  announcement_updated_by INTEGER, last_message_id INTEGER, deleted_at TEXT
);
CREATE TABLE channel_members (
  channel_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT DEFAULT 'member',
  joined_at TEXT, nickname TEXT, title TEXT, exp INTEGER DEFAULT 0, exp_date TEXT,
  exp_today INTEGER DEFAULT 0, PRIMARY KEY (channel_id, user_id)
);
CREATE TABLE room_calls (
  id INTEGER PRIMARY KEY AUTOINCREMENT, channel_id INTEGER NOT NULL, channel_kind TEXT NOT NULL,
  kind TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'active', created_by INTEGER NOT NULL,
  meeting_id TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, ended_at TEXT
);
CREATE UNIQUE INDEX idx_room_calls_active_channel ON room_calls(channel_id) WHERE status = 'active';
CREATE TABLE call_participants (
  call_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT NOT NULL DEFAULT 'invited',
  invited_by INTEGER, joined_at TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (call_id, user_id)
);
`;

function createD1() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec(SCHEMA);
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
			return { success: true, results: [], meta: { changes: Number(info.changes), last_row_id: Number(info.lastInsertRowid) } };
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

function createKV() {
	const store = new Map();
	return {
		store,
		async get(key) {
			const entry = store.get(key);
			if (!entry) return null;
			if (entry.expiresAt && entry.expiresAt <= Date.now()) {
				store.delete(key);
				return null;
			}
			return entry.value;
		},
		async put(key, value, options = {}) {
			store.set(key, {
				value: String(value),
				expiresAt: options.expirationTtl ? Date.now() + options.expirationTtl * 1000 : null
			});
		},
		async delete(key) {
			store.delete(key);
		}
	};
}

const okJson = (body, status = 200) => ({
	ok: status >= 200 && status < 300,
	status,
	async json() {
		return body;
	}
});

async function withFetch(impl, fn) {
	const original = globalThis.fetch;
	globalThis.fetch = impl;
	try {
		return await fn();
	} finally {
		globalThis.fetch = original;
	}
}

function rkFetch(log = []) {
	return async (url, init = {}) => {
		const href = String(url);
		const method = init.method || 'GET';
		log.push({ method, url: href, body: init.body ? JSON.parse(init.body) : null });
		if (href.endsWith('/meetings') && method === 'POST') {
			return okJson({ success: true, data: { id: 'meeting-created-1' } }, 201);
		}
		if (href.endsWith('/participants') && method === 'POST') {
			const body = JSON.parse(init.body);
			const userId = String(body.custom_participant_id || '').split(':').pop();
			return okJson({ success: true, data: { id: `rk-p-${userId}`, token: `rk-auth-token-${userId}` } }, 201);
		}
		if (method === 'DELETE') {
			return okJson({ success: true }, 200);
		}
		return okJson({ success: false }, 404);
	};
}

function seedSession(kv, user) {
	const token = `session-token-${user.id}`;
	const session = {
		token,
		userId: user.id,
		username: user.username,
		displayName: user.displayName,
		isAdmin: Boolean(user.isAdmin),
		pushIncludePreview: true,
		sessionVersion: 0
	};
	kv.store.set(token, { value: JSON.stringify(session), expiresAt: Date.now() + 3600_000 });
	return token;
}

function createSfuFetchMock(log = []) {
	return async (url, init = {}) => {
		const u = new URL(String(url));
		const method = String(init.method || 'GET');
		const body = init.body ? JSON.parse(init.body) : null;
		log.push({ method, url: u.pathname, body });
		if (u.pathname.endsWith('/sessions/new')) {
			return new Response(JSON.stringify({ sessionId: `s-${log.length}` }), { status: 201 });
		}
		if (u.pathname.endsWith('/tracks/new')) {
			const remote = body?.tracks?.[0]?.location === 'remote';
			if (remote) {
				return new Response(JSON.stringify({
					requiresImmediateRenegotiation: true,
					tracks: body.tracks.map((t, i) => ({ location: 'remote', trackName: t.trackName, mid: `r${i}` })),
					sessionDescription: { type: 'offer', sdp: 'v=0\r\n// sfu offer\r\n' }
				}), { status: 200 });
			}
			return new Response(JSON.stringify({
				requiresImmediateRenegotiation: false,
				tracks: body.tracks.map((t) => ({ location: 'local', trackName: t.trackName, mid: t.mid })),
				sessionDescription: { type: 'answer', sdp: 'v=0\r\n// sfu answer\r\n' }
			}), { status: 200 });
		}
		return new Response(JSON.stringify({}), { status: 200 });
	};
}

function setup({ callStatus = 'active', meetingId = 'meeting-5', sfu = false, rk = true } = {}) {
	const db = createD1();
	db.sqlite.exec(`
		INSERT INTO users (id, username, display_name, is_admin) VALUES
			(1, 'alice', 'Alice', 0), (2, 'bob', 'Bob', 0), (3, 'carol', 'Carol', 0), (4, 'dave', 'Dave', 0);
		INSERT INTO channels (id, name, kind) VALUES (10, 'Room', 'public');
		INSERT INTO channel_members (channel_id, user_id, role) VALUES
			(10, 1, 'owner'), (10, 2, 'member'), (10, 3, 'admin');
		INSERT INTO room_calls (id, channel_id, channel_kind, kind, status, created_by, meeting_id, ended_at)
		VALUES (5, 10, 'public', 'video', '${callStatus}', 1, ${meetingId ? `'${meetingId}'` : 'NULL'}, ${callStatus === 'ended' ? "CURRENT_TIMESTAMP" : 'NULL'});
		INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at) VALUES
			(5, 1, 'creator', 1, CURRENT_TIMESTAMP),
			(5, 2, 'invited', 1, NULL),
			(5, 3, 'invited', 1, NULL);
	`);
	const kv = createKV();
	const sessions = {
		1: seedSession(kv, { id: 1, username: 'alice', displayName: 'Alice' }),
		2: seedSession(kv, { id: 2, username: 'bob', displayName: 'Bob' }),
		3: seedSession(kv, { id: 3, username: 'carol', displayName: 'Carol' }),
		4: seedSession(kv, { id: 4, username: 'dave', displayName: 'Dave' })
	};
	const delivered = [];
	let pending = [];
	const rooms = new Map();
	const env = {
		DB: db,
		SESSIONS: kv,
		...(rk ? {
			REALTIMEKIT_APP_ID: 'app',
			REALTIMEKIT_API_TOKEN: 'token',
			REALTIMEKIT_ACCOUNT_ID: 'acc'
		} : {}),
		...(sfu ? {
			REALTIME_SFU_APP_ID: 'sfu-app',
			REALTIME_SFU_BEARER_TOKEN: 'sfu-secret',
			CALL_ROOM: {
				idFromName(name) { return name; },
				get(name) {
					if (!rooms.has(name)) {
						const store = new Map();
						const ctx = {
							storage: {
								async get(k) { return store.get(k); },
								async put(k, v) { store.set(k, structuredClone(v)); },
								async setAlarm() {},
								async deleteAlarm() {}
							}
						};
						rooms.set(name, new CallRoom(ctx, env));
					}
					return rooms.get(name);
				}
			}
		} : {}),
		USER_INBOX: {
			idFromName(name) {
				return name;
			},
			get(id) {
				return {
					async fetch(_url, init) {
						delivered.push({ id, payload: JSON.parse(init.body) });
						return { ok: true, status: 200 };
					}
				};
			}
		}
	};
	const app = new Hono();
	app.use('/api/*', authMiddleware);
	registerCallRoutes(app);

	async function request(path, { method = 'GET', user = null, headers = {}, body, origin = 'https://chat.example.test' } = {}) {
		pending = [];
		const finalHeaders = { 'content-type': 'application/json', ...headers };
		if (user && !finalHeaders.authorization) {
			finalHeaders.authorization = `Bearer ${sessions[user]}`;
		}
		const init = { method, headers: finalHeaders };
		if (body !== undefined) init.body = JSON.stringify(body);
		const response = await app.request(`${origin}${path}`, init, env, {
			waitUntil(promise) {
				pending.push(promise);
			},
			passThroughOnException() {}
		});
		await Promise.allSettled(pending);
		const payload = await response.json();
		return { status: response.status, payload };
	}

	async function createTicket(callId = 5, user = 2) {
		const res = await request(`/api/calls/${callId}/media-session`, { method: 'POST', user });
		assert.equal(res.status, 200, JSON.stringify(res.payload));
		const ticket = new URL(res.payload.url).searchParams.get('ticket');
		return { ...res, ticket };
	}

	async function exchange(ticket) {
		return request('/api/calls/media-session/exchange', { method: 'POST', body: { ticket } });
	}

	return { db, kv, env, sessions, delivered, request, createTicket, exchange, app };
}

test('media session ticket: authenticated creation returns origin-based URL and TTL metadata', async () => {
	const { db, kv, request } = setup();
	const res = await request('/api/calls/5/media-session', { method: 'POST', user: 2, origin: 'https://media.example.org:8443' });
	assert.equal(res.status, 200);
	assert.deepEqual(Object.keys(res.payload).sort(), ['expiresAt', 'expiresIn', 'url']);
	assert.equal(res.payload.expiresIn, MEDIA_TICKET_TTL_SECONDS);
	assert.ok(res.payload.url.startsWith('https://media.example.org:8443/media-call?ticket='));
	const ticket = new URL(res.payload.url).searchParams.get('ticket');
	assert.ok(ticket.length >= 32);
	const stored = await kv.get(`callmedia:ticket:${ticket}`);
	assert.equal(JSON.parse(stored).callId, 5);
	assert.equal(JSON.parse(stored).userId, 2);
	const entry = kv.store.get(`callmedia:ticket:${ticket}`);
	assert.ok(entry.expiresAt > Date.now() + 60_000);
	assert.ok(entry.expiresAt <= Date.now() + MEDIA_TICKET_TTL_SECONDS * 1000);
	assert.equal(db.sqlite.prepare('SELECT 1 AS x FROM room_calls WHERE id = 5').get().x, 1);

	// Not a member / outsider -> 403; no session -> 401; ended call -> 409; unknown call -> 404.
	const outsider = await request('/api/calls/5/media-session', { method: 'POST', user: 4 });
	assert.equal(outsider.status, 403);
	const anon = await request('/api/calls/5/media-session', { method: 'POST' });
	assert.equal(anon.status, 401);
	db.sqlite.prepare("UPDATE room_calls SET status = 'ended', ended_at = CURRENT_TIMESTAMP WHERE id = 5").run();
	const ended = await request('/api/calls/5/media-session', { method: 'POST', user: 2 });
	assert.equal(ended.status, 409);
	assert.equal(ended.payload.code, 'CALL_ENDED');
	const missing = await request('/api/calls/999/media-session', { method: 'POST', user: 2 });
	assert.equal(missing.status, 404);
});

test('media session exchange: no user session needed, consumes ticket once, issues token + scoped control credential', async () => {
	const { db, kv, delivered, createTicket, exchange, request } = setup({ meetingId: null });
	await withFetch(rkFetch(), async () => {
		const { ticket } = await createTicket(5, 2);
		const res = await exchange(ticket);
		assert.equal(res.status, 200, JSON.stringify(res.payload));
		for (const key of [
			'authToken',
			'call',
			'ownName',
			'ownUserId',
			'meetingId',
			'mediaControlToken',
			'mediaControlExpiresAt'
		]) {
			assert.ok(key in res.payload, `missing ${key}`);
		}
		assert.equal(res.payload.authToken, 'rk-auth-token-2');
		assert.equal(res.payload.ownName, 'Bob');
		assert.equal(res.payload.ownUserId, 2);
		assert.equal(res.payload.meetingId, 'meeting-created-1');
		assert.equal(res.payload.call.id, 5);
		assert.equal(res.payload.call.status, 'active');
		assert.ok(res.payload.mediaControlToken.length >= 32);
		assert.ok(Date.parse(res.payload.mediaControlExpiresAt) > Date.now() + 10 * 60_000);
		assert.equal('token' in res.payload, false, 'never returns a long-lived user session');
		// Ticket is gone; one-time marker recorded.
		assert.equal(await kv.get(`callmedia:ticket:${ticket}`), null);
		assert.ok(await kv.get(`callmedia:ticket-used:${ticket}`));
		// Meeting provisioned internally and participant joined.
		const callRow = db.sqlite.prepare('SELECT meeting_id FROM room_calls WHERE id = 5').get();
		assert.equal(callRow.meeting_id, 'meeting-created-1');
		const participant = db.sqlite.prepare('SELECT role, joined_at FROM call_participants WHERE call_id = 5 AND user_id = 2').get();
		assert.equal(participant.role, 'joined');
		assert.ok(participant.joined_at);
		// control credential lives in KV with call/user binding, TTL ~15min
		const controlEntries = [...kv.store.entries()].filter(([key]) => key.startsWith('callmedia:control:'));
		assert.equal(controlEntries.length, 1);
		const cred = JSON.parse(controlEntries[0][1].value);
		assert.equal(cred.callId, 5);
		assert.equal(cred.userId, 2);
		assert.ok(cred.expiresAt > Date.now() + 10 * 60_000);
		assert.equal(controlEntries[0][1].expiresAt - Date.now() <= MEDIA_CONTROL_TTL_SECONDS * 1000, true);
		// Control credential does not appear in inbox broadcasts.
		assert.equal(JSON.stringify(delivered).includes(res.payload.mediaControlToken), false);
		assert.equal(JSON.stringify(delivered).includes('rk-auth-token-2'), false);

		// Reuse -> rejected without auth token.
		const reuse = await exchange(ticket);
		assert.equal(reuse.status, 409);
		assert.equal(reuse.payload.code, 'MEDIA_TICKET_USED');
		assert.equal(reuse.payload.authToken, undefined);

		// Unknown ticket -> 401; missing -> 400.
		const unknown = await exchange('A'.repeat(43));
		assert.equal(unknown.status, 401);
		assert.equal(unknown.payload.code, 'MEDIA_TICKET_INVALID');
		const bodyMissing = await request('/api/calls/media-session/exchange', { method: 'POST', body: {} });
		assert.equal(bodyMissing.status, 400);
	});
});

test('media ticket expiry, concurrent reuse, and re-validation at exchange time', async () => {
	const { db, kv, createTicket, exchange } = setup();
	await withFetch(rkFetch(), async () => {
		// Expired ticket -> 410, never exchangeable.
		const expired = await createTicket(5, 2);
		const key = `callmedia:ticket:${expired.ticket}`;
		const entry = kv.store.get(key);
		const payload = JSON.parse(entry.value);
		payload.expiresAt = Date.now() - 1000;
		entry.value = JSON.stringify(payload);
		const expiredRes = await exchange(expired.ticket);
		assert.equal(expiredRes.status, 410);
		assert.equal(expiredRes.payload.code, 'MEDIA_TICKET_EXPIRED');
		assert.equal(expiredRes.payload.authToken, undefined);
		assert.equal(await kv.get(key), null);

		// Concurrent exchange of the same ticket: exactly one succeeds.
		const race = await createTicket(5, 2);
		const [a, b] = await Promise.all([exchange(race.ticket), exchange(race.ticket)]);
		const statuses = [a.status, b.status].sort();
		assert.deepEqual(statuses, [200, 409]);

		// Membership removed after ticket issue -> 403 at exchange, ticket consumed.
		const removed = await createTicket(5, 2);
		db.sqlite.prepare('DELETE FROM channel_members WHERE channel_id = 10 AND user_id = 2').run();
		const removedRes = await exchange(removed.ticket);
		assert.equal(removedRes.status, 403);
		assert.equal(removedRes.payload.code, 'FORBIDDEN');
		assert.equal(removedRes.payload.authToken, undefined);
		const replay = await exchange(removed.ticket);
		assert.equal(replay.status, 409);
		db.sqlite.prepare("INSERT INTO channel_members (channel_id, user_id, role) VALUES (10, 2, 'member')").run();

		// Account disabled after ticket issue -> 401, no token.
		const disabled = await createTicket(5, 2);
		db.sqlite.prepare('UPDATE users SET is_disabled = 1 WHERE id = 2').run();
		const disabledRes = await exchange(disabled.ticket);
		assert.equal(disabledRes.status, 401);
		assert.equal(disabledRes.payload.authToken, undefined);
		db.sqlite.prepare('UPDATE users SET is_disabled = 0 WHERE id = 2').run();

		// Call ended after ticket issue -> 409, no token, no joined participant.
		const ended = await createTicket(5, 3);
		db.sqlite.prepare("UPDATE room_calls SET status = 'ended', ended_at = CURRENT_TIMESTAMP WHERE id = 5").run();
		const endedRes = await exchange(ended.ticket);
		assert.equal(endedRes.status, 409);
		assert.equal(endedRes.payload.code, 'CALL_ENDED');
		assert.equal(endedRes.payload.authToken, undefined);
		const row = db.sqlite.prepare('SELECT role FROM call_participants WHERE call_id = 5 AND user_id = 3').get();
		assert.equal(row.role, 'invited');
	});
});

test('media control: status/leave/end are scoped by X-Media-Control and call state', async () => {
	const { db, delivered, request, createTicket, exchange } = setup();
	await withFetch(rkFetch(), async () => {
		const bobTicket = await createTicket(5, 2);
		const bob = await exchange(bobTicket.ticket);
		assert.equal(bob.status, 200);
		const bobControl = bob.payload.mediaControlToken;

		// authMiddleware must not allow control paths without header/session.
		const anon = await request('/api/calls/media-control/status');
		assert.equal(anon.status, 401);
		const noHeaderWithSession = await request('/api/calls/media-control/status', { user: 1 });
		assert.equal(noHeaderWithSession.status, 401);
		assert.equal(noHeaderWithSession.payload.code, 'MEDIA_CONTROL_REQUIRED');
		const bogus = await request('/api/calls/media-control/status', { headers: { 'x-media-control': 'B'.repeat(43) } });
		assert.equal(bogus.status, 401);
		assert.equal(bogus.payload.code, 'MEDIA_CONTROL_INVALID');

		// Bob (ordinary member): status ok, canEnd false, ended false.
		const status = await request('/api/calls/media-control/status', { headers: { 'x-media-control': bobControl } });
		assert.equal(status.status, 200);
		assert.equal(status.payload.canEnd, false);
		assert.equal(status.payload.ended, false);
		assert.equal(status.payload.call.id, 5);
		assert.equal(status.payload.call.status, 'active');

		// Ordinary member cannot end.
		const bobEnd = await request('/api/calls/media-control/end', { method: 'POST', headers: { 'x-media-control': bobControl } });
		assert.equal(bobEnd.status, 403);
		assert.equal(db.sqlite.prepare('SELECT status FROM room_calls WHERE id = 5').get().status, 'active');

		// Ordinary member leave: marks participant left, never ends the call, revokes own credential.
		const bobLeave = await request('/api/calls/media-control/leave', { method: 'POST', headers: { 'x-media-control': bobControl } });
		assert.equal(bobLeave.status, 200);
		assert.equal(bobLeave.payload.ok, true);
		assert.equal(bobLeave.payload.call.status, 'active');
		const bobRow = db.sqlite.prepare('SELECT role, joined_at FROM call_participants WHERE call_id = 5 AND user_id = 2').get();
		assert.equal(bobRow.role, 'invited');
		assert.equal(bobRow.joined_at, null);
		assert.equal(db.sqlite.prepare('SELECT status FROM room_calls WHERE id = 5').get().status, 'active');
		const afterLeave = await request('/api/calls/media-control/status', { headers: { 'x-media-control': bobControl } });
		assert.equal(afterLeave.status, 401);

		// Creator: canEnd true; leave is rejected and never ends; end ends the call.
		const aliceTicket = await createTicket(5, 1);
		const alice = await exchange(aliceTicket.ticket);
		assert.equal(alice.status, 200);
		const aliceControl = alice.payload.mediaControlToken;
		const aliceStatus = await request('/api/calls/media-control/status', { headers: { 'x-media-control': aliceControl } });
		assert.equal(aliceStatus.status, 200);
		assert.equal(aliceStatus.payload.canEnd, true);
		const aliceLeave = await request('/api/calls/media-control/leave', { method: 'POST', headers: { 'x-media-control': aliceControl } });
		assert.equal(aliceLeave.status, 403);
		assert.equal(aliceLeave.payload.code, 'USE_CALL_END');
		assert.equal(db.sqlite.prepare('SELECT status FROM room_calls WHERE id = 5').get().status, 'active');

		// Group admin (role=admin, not creator) can also end.
		const carolTicket = await createTicket(5, 3);
		const carol = await exchange(carolTicket.ticket);
		const carolControl = carol.payload.mediaControlToken;
		const carolStatus = await request('/api/calls/media-control/status', { headers: { 'x-media-control': carolControl } });
		assert.equal(carolStatus.payload.canEnd, true);
		const carolLeave = await request('/api/calls/media-control/leave', { method: 'POST', headers: { 'x-media-control': carolControl } });
		assert.equal(carolLeave.status, 403);

		const aliceEnd = await request('/api/calls/media-control/end', { method: 'POST', headers: { 'x-media-control': aliceControl } });
		assert.equal(aliceEnd.status, 200);
		assert.equal(aliceEnd.payload.call.status, 'ended');
		const endedRow = db.sqlite.prepare('SELECT status, ended_at FROM room_calls WHERE id = 5').get();
		assert.equal(endedRow.status, 'ended');
		assert.ok(endedRow.ended_at);
		assert.ok(delivered.some((item) => item.payload.event === 'call_ended' && item.payload.callId === 5));
		assert.ok(delivered.some((item) => item.payload.event === 'call_state' && item.payload.call.status === 'ended'));

		// Carol's credential (not revoked by Alice's end) can poll status and sees ended, but cannot act.
		const carolAfter = await request('/api/calls/media-control/status', { headers: { 'x-media-control': carolControl } });
		assert.equal(carolAfter.status, 200);
		assert.equal(carolAfter.payload.ended, true);
		assert.equal(carolAfter.payload.call.status, 'ended');
		// No heartbeat route is exposed; unknown media subpaths stay behind normal auth.
		const carolHeartbeat = await request('/api/calls/media-control/heartbeat', { method: 'POST', headers: { 'x-media-control': carolControl } });
		assert.equal(carolHeartbeat.status, 401);

		// Another user's credential cannot be forged by pairing it with a session.
		const mismatched = await request('/api/calls/media-control/status', { user: 4, headers: { 'x-media-control': carolControl } });
		assert.equal(mismatched.status, 200);
		assert.equal(mismatched.payload.call.id, 5);
	});
});

test('media control credential expiry and revoke after leave/end; isMediaSessionExemptPath is exact', async () => {
	const { db, kv, request, createTicket, exchange } = setup();
	await withFetch(rkFetch(), async () => {
		const ticketRes = await createTicket(5, 2);
		const bob = await exchange(ticketRes.ticket);
		const token = bob.payload.mediaControlToken;
		// Force credential expiry in KV.
		const credEntry = [...kv.store.entries()].find(([key]) => key.startsWith('callmedia:control:'));
		const record = JSON.parse(credEntry[1].value);
		record.expiresAt = Date.now() - 1;
		credEntry[1].value = JSON.stringify(record);
		const expired = await request('/api/calls/media-control/status', { headers: { 'x-media-control': token } });
		assert.equal(expired.status, 401);
		assert.equal(expired.payload.code, 'MEDIA_CONTROL_INVALID');
	});

	// Exact path exemption rules.
	const mk = (method, path, headers = {}) => ({
		method,
		headers: new Headers(headers)
	});
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/media-session/exchange'), new URL('https://x/api/calls/media-session/exchange')), true);
	assert.equal(isMediaSessionExemptPath(mk('GET', '/api/calls/media-session/exchange'), new URL('https://x/api/calls/media-session/exchange')), false);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/media-session/exchange/extra'), new URL('https://x/api/calls/media-session/exchange/extra')), false);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/5/media-session'), new URL('https://x/api/calls/5/media-session')), false);
	assert.equal(isMediaSessionExemptPath(mk('GET', '/api/calls/media-control/status', { 'x-media-control': 'x' }), new URL('https://x/api/calls/media-control/status')), true);
	assert.equal(isMediaSessionExemptPath(mk('GET', '/api/calls/media-control/status'), new URL('https://x/api/calls/media-control/status')), false);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/media-control/leave', { 'x-media-control': 'x' }), new URL('https://x/api/calls/media-control/leave')), true);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/media-control/end', { 'x-media-control': 'x' }), new URL('https://x/api/calls/media-control/end')), true);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/5/end', { 'x-media-control': 'x' }), new URL('https://x/api/calls/5/end')), false);
	assert.equal(isMediaSessionExemptPath(mk('POST', '/api/calls/media-control/unknown', { 'x-media-control': 'x' }), new URL('https://x/api/calls/media-control/unknown')), false);
});

test('media control: member removed from channel cannot read status or leave (403, participant untouched)', async () => {
	const { db, request, createTicket, exchange } = setup();
	await withFetch(rkFetch(), async () => {
		const bobTicket = await createTicket(5, 2);
		const bob = await exchange(bobTicket.ticket);
		assert.equal(bob.status, 200);
		const control = bob.payload.mediaControlToken;

		// Before removal both endpoints work normally.
		const before = await request('/api/calls/media-control/status', { headers: { 'x-media-control': control } });
		assert.equal(before.status, 200);

		// Make the room private first so removed members cannot view it via public access.
		db.sqlite.exec("UPDATE channels SET kind = 'private' WHERE id = 10");

		// Remove Bob from the group while his control credential is still live.
		db.sqlite.exec("DELETE FROM channel_members WHERE channel_id = 10 AND user_id = 2");

		const status = await request('/api/calls/media-control/status', { headers: { 'x-media-control': control } });
		assert.equal(status.status, 403);
		const leave = await request('/api/calls/media-control/leave', { method: 'POST', headers: { 'x-media-control': control } });
		assert.equal(leave.status, 403);

		const row = db.sqlite.prepare('SELECT role, joined_at FROM call_participants WHERE call_id = 5 AND user_id = 2').get();
		// Participant row must be untouched by the rejected leave (exchange set it to joined).
		assert.equal(row.role, 'joined');
		assert.ok(row.joined_at);
	});
});

test('SFU mode: exchange issues mediaControlToken only and credential drives SFU routes', async () => {
	const { request, createTicket, exchange, db } = setup({ sfu: true, rk: false });
	const sfuLog = [];
	await withFetch(createSfuFetchMock(sfuLog), async () => {
		const { ticket } = await createTicket(5, 2);
		const res = await exchange(ticket);
		assert.equal(res.status, 200, JSON.stringify(res.payload));
		assert.equal(res.payload.sfu, true);
		assert.equal('authToken' in res.payload, false);
		assert.equal('meetingId' in res.payload, false);
		assert.equal(res.payload.ownUserId, 2);
		assert.ok(res.payload.mediaControlToken.length >= 32);
		assert.equal(db.sqlite.prepare('SELECT meeting_id FROM room_calls WHERE id = 5').get().meeting_id, 'meeting-5');
		assert.equal(db.sqlite.prepare('SELECT role FROM call_participants WHERE call_id = 5 AND user_id = 2').get().role, 'joined');

		const headers = { 'x-media-control': res.payload.mediaControlToken };
		const join = await request('/api/calls/5/sfu/join', { method: 'POST', headers, body: {} });
		assert.equal(join.status, 200, JSON.stringify(join.payload));
		assert.ok(join.payload.generation);

		const cross = await request('/api/calls/999/sfu/join', { method: 'POST', headers, body: {} });
		assert.equal(cross.status, 404);

		const leave = await request('/api/calls/5/sfu/leave', {
			method: 'POST',
			headers,
			body: { generation: join.payload.generation }
		});
		assert.equal(leave.status, 200);
		const after = await request('/api/calls/5/sfu/join', { method: 'POST', headers, body: {} });
		assert.equal(after.status, 401);
		assert.ok(sfuLog.some((item) => item.url.includes('rtc.live.cloudflare.com') || item.url.includes('/sessions/')));
	});

	const sfuOnly = setup({ sfu: true, rk: false });
	const t = await sfuOnly.createTicket(5, 2);
	assert.ok(t.ticket);
});

test('SFU mode: exchange returns 503 when unconfigured, and prefers SFU over RealtimeKit when both configured', async () => {
	const unconfigured = setup({ sfu: false, rk: false });
	const ticket = 'T'.repeat(43);
	await unconfigured.kv.put(`callmedia:ticket:${ticket}`, JSON.stringify({
		callId: 5, userId: 2, expiresAt: Date.now() + 60_000
	}));
	const res = await unconfigured.exchange(ticket);
	assert.equal(res.status, 503);
	assert.equal(res.payload.code, 'CALL_NOT_CONFIGURED');

	const both = setup({ sfu: true, rk: true });
	const calls = [];
	const sfuMock = createSfuFetchMock([]);
	await withFetch(async (url, init = {}) => {
		calls.push(String(url));
		return sfuMock(url, init);
	}, async () => {
		const { ticket: t } = await both.createTicket(5, 2);
		const out = await both.exchange(t);
		assert.equal(out.status, 200);
		assert.equal(out.payload.sfu, true);
		assert.equal(calls.some((u) => u.includes('api.cloudflare.com')), false);
	});
});
