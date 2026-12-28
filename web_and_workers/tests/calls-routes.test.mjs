import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Hono } from 'hono';
import { registerCallRoutes } from '../worker/src/api/calls.js';
import { notifyCallInvited } from '../worker/src/notifications.js';

function createD1() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec(`
		CREATE TABLE users (
			id INTEGER PRIMARY KEY, username TEXT UNIQUE, display_name TEXT,
			password_hash TEXT NOT NULL DEFAULT '', password_salt TEXT NOT NULL DEFAULT '',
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
		__sql: sql,
		__params: params,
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
				for (const statement of statements) {
					results.push(await statement.run());
				}
				sqlite.exec('COMMIT');
				return results;
			} catch (error) {
				sqlite.exec('ROLLBACK');
				throw error;
			}
		}
	};
}

function seed(db) {
	db.sqlite.exec(`
		INSERT INTO users (id, username, display_name) VALUES
			(1, 'alice', 'Alice'), (2, 'bob', 'Bob'), (3, 'carol', 'Carol'), (4, 'dave', 'Dave');
		INSERT INTO channels (id, name, kind) VALUES (10, 'Room', 'public');
		INSERT INTO channel_members (channel_id, user_id, role) VALUES
			(10, 1, 'owner'), (10, 2, 'member'), (10, 3, 'member');
	`);
}

function setup({ withSfu = false } = {}) {
	const db = createD1();
	seed(db);
	const delivered = [];
	let pending = [];
	const env = {
		DB: db,
		...(withSfu
			? { REALTIME_SFU_APP_ID: 'app', REALTIME_SFU_BEARER_TOKEN: 'token' }
			: {}),
		REALTIMEKIT_APP_ID: 'app',
		REALTIMEKIT_API_TOKEN: 'token',
		REALTIMEKIT_ACCOUNT_ID: 'acc',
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
	app.use('/api/*', async (c, next) => {
		c.set('session', {
			userId: Number(c.req.header('x-user')),
			isAdmin: c.req.header('x-admin') === '1',
			displayName: c.req.header('x-name') || '成员'
		});
		await next();
	});
	registerCallRoutes(app);
	async function request(path, { user = 1, method = 'GET', body, rawBody } = {}) {
		pending = [];
		const headers = { 'x-user': String(user), 'content-type': 'application/json' };
		const init = { method, headers };
		if (rawBody !== undefined) {
			init.body = rawBody;
		} else if (body !== undefined) {
			init.body = JSON.stringify(body);
		}
		const response = await app.request(path, init, env, {
			waitUntil(promise) {
				pending.push(promise);
			},
			passThroughOnException() {}
		});
		await Promise.allSettled(pending);
		const payload = await response.json();
		return { status: response.status, payload };
	}
	return { db, delivered, env, request };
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

test('POST /api/calls rejects non-object JSON bodies with 400', async () => {
	const { request } = setup();
	for (const rawBody of ['null', '[]', '"x"', '123']) {
		const res = await request('/api/calls', { method: 'POST', rawBody });
		assert.equal(res.status, 400, rawBody);
	}
});

test('POST /api/calls commits call switch atomically before creating RK meeting', async () => {
	const { db, delivered, request } = setup({ withSfu: true });
	db.sqlite.exec(`
		INSERT INTO room_calls (id, channel_id, channel_kind, kind, status, created_by)
		VALUES (1, 10, 'public', 'voice', 'active', 2);
		INSERT INTO call_participants (call_id, user_id, role, invited_by)
		VALUES (1, 2, 'creator', 2);
	`);
	let meetingCreates = 0;
	await withFetch(
		async (url, init) => {
			if (String(url).endsWith('/meetings') && init.method === 'POST') {
				meetingCreates += 1;
				const rows = db.sqlite
					.prepare("SELECT id, status FROM room_calls ORDER BY id")
					.all();
				assert.deepEqual(
					rows.map((row) => [Number(row.id), row.status]),
					[
						[1, 'ended'],
						[2, 'active']
					]
				);
				return okJson({ success: true, data: { id: 'meeting-2' } }, 201);
			}
			return okJson({ success: false }, 404);
		},
		async () => {
			const res = await request('/api/calls', {
				method: 'POST',
				user: 1,
				body: { channelId: 10, channelKind: 'public', kind: 'video', inviteUserIds: [2] }
			});
			assert.equal(res.status, 201);
			assert.equal(res.payload.call.id, 2);
			assert.equal(res.payload.call.status, 'active');
			assert.equal(res.payload.call.mediaReady, true);
		}
	);
	assert.equal(meetingCreates, 1);
	const stored = db.sqlite.prepare('SELECT status, meeting_id, ended_at FROM room_calls WHERE id = 1').get();
	assert.equal(stored.status, 'ended');
	assert.ok(stored.ended_at);
	const meeting = db.sqlite.prepare('SELECT meeting_id FROM room_calls WHERE id = 2').get();
	assert.equal(meeting.meeting_id, 'meeting-2');
	const participants = db.sqlite
		.prepare('SELECT user_id, role FROM call_participants WHERE call_id = 2 ORDER BY user_id')
		.all();
	assert.deepEqual(
		participants.map((row) => [Number(row.user_id), row.role]),
		[
			[1, 'creator'],
			[2, 'invited']
		]
	);
	const invited = delivered.filter((item) => item.payload.event === 'call_invited');
	assert.deepEqual(invited.map((item) => item.id), ['user:2']);
	assert.ok(delivered.some((item) => item.payload.event === 'call_ended' && item.id === 'user:2'));
});

test('POST /api/calls does not return 201 or invite when call is superseded during meeting creation', async () => {
	const { db, delivered, request } = setup();
	await withFetch(
		async (url, init) => {
			if (String(url).endsWith('/meetings') && init.method === 'POST') {
				db.sqlite
					.prepare("UPDATE room_calls SET status = 'ended', ended_at = CURRENT_TIMESTAMP WHERE status = 'active'")
					.run();
				return okJson({ success: true, data: { id: 'orphan-meeting' } }, 201);
			}
			if (init.method === 'DELETE') {
				return okJson({ success: true }, 200);
			}
			return okJson({ success: false }, 404);
		},
		async () => {
			const res = await request('/api/calls', {
				method: 'POST',
				user: 1,
				body: { channelId: 10, channelKind: 'public', kind: 'video', inviteUserIds: [2] }
			});
			assert.equal(res.status, 409);
			assert.equal(res.payload.code, 'CALL_ENDED');
		}
	);
	assert.equal(db.sqlite.prepare('SELECT meeting_id FROM room_calls WHERE status = ?').get('ended').meeting_id, null);
	assert.equal(delivered.some((item) => item.payload.event === 'call_invited'), false);
	assert.equal(delivered.some((item) => item.payload.event === 'call_state' && item.payload.call.status === 'active'), false);
});

test('POST /api/calls/:id/token returns 409 and writes no participant if call ends during token fetch', async () => {
	const { db, delivered, request } = setup();
	db.sqlite.exec(`
		INSERT INTO room_calls (id, channel_id, channel_kind, kind, status, created_by, meeting_id)
		VALUES (5, 10, 'public', 'video', 'active', 1, 'meeting-5');
		INSERT INTO call_participants (call_id, user_id, role, invited_by)
		VALUES (5, 1, 'creator', 1);
	`);
	await withFetch(
		async (url) => {
			if (String(url).endsWith('/participants') ) {
				db.sqlite.prepare("UPDATE room_calls SET status = 'ended', ended_at = CURRENT_TIMESTAMP WHERE id = 5").run();
				return okJson({ success: true, data: { id: 'p-2', token: 'secret-token' } }, 201);
			}
			return okJson({ success: false }, 404);
		},
		async () => {
			const res = await request('/api/calls/5/token', { method: 'POST', user: 2 });
			assert.equal(res.status, 409);
			assert.equal(res.payload.code, 'CALL_ENDED');
			assert.equal(res.payload.authToken, undefined);
		}
	);
	const participant = db.sqlite
		.prepare('SELECT 1 AS present FROM call_participants WHERE call_id = 5 AND user_id = 2')
		.get();
	assert.equal(participant, undefined);
	assert.equal(delivered.some((item) => item.payload.event === 'call_state'), false);
});

test('POST /api/calls/:id/invite enforces current membership and active targets, and rechecks after RK await', async () => {
	const { db, delivered, request } = setup();
	db.sqlite.exec(`
		INSERT INTO room_calls (id, channel_id, channel_kind, kind, status, created_by, meeting_id)
		VALUES (6, 10, 'public', 'voice', 'active', 1, 'meeting-6');
		INSERT INTO call_participants (call_id, user_id, role, invited_by)
		VALUES (6, 1, 'creator', 1), (6, 2, 'joined', 1);
		INSERT INTO channel_members (channel_id, user_id, role) VALUES (10, 4, 'member');
		DELETE FROM channel_members WHERE channel_id = 10 AND user_id = 2;
	`);
	// Historical joined participant removed from the room can no longer invite.
	let res = await request('/api/calls/6/invite', { method: 'POST', user: 2, body: { userIds: [4] } });
	assert.equal(res.status, 403);
	// Non-participant current member cannot invite.
	res = await request('/api/calls/6/invite', { method: 'POST', user: 4, body: { userIds: [2] } });
	assert.equal(res.status, 403);
	// Deleted / disabled / non-member targets are rejected.
	db.sqlite.prepare('UPDATE users SET is_disabled = 1 WHERE id = 4').run();
	res = await request('/api/calls/6/invite', { method: 'POST', user: 1, body: { userIds: [4] } });
	assert.equal(res.status, 400);
	db.sqlite.prepare('UPDATE users SET deleted_at = CURRENT_TIMESTAMP WHERE id = 4').run();
	res = await request('/api/calls/6/invite', { method: 'POST', user: 1, body: { userIds: [4] } });
	assert.equal(res.status, 400);
	res = await request('/api/calls/6/invite', { method: 'POST', user: 1, body: { userIds: [2] } });
	assert.equal(res.status, 400);
	// Valid invite only notifies the invited user, never the creator.
	db.sqlite.prepare("UPDATE users SET is_disabled = 0, deleted_at = NULL WHERE id = 4").run();
	await withFetch(
		async (url) => {
			if (String(url).endsWith('/participants')) {
				return okJson({ success: true, data: { id: 'p-4', token: '' } }, 201);
			}
			return okJson({ success: false }, 404);
		},
		async () => {
			res = await request('/api/calls/6/invite', { method: 'POST', user: 1, body: { userIds: [4] } });
			assert.equal(res.status, 200);
		}
	);
	const exists = db.sqlite.prepare('SELECT role FROM call_participants WHERE call_id = 6 AND user_id = 4').get();
	assert.equal(exists.role, 'invited');
	assert.ok(delivered.some((item) => item.payload.event === 'call_invited' && item.id === 'user:4'));
	assert.equal(delivered.some((item) => item.payload.event === 'call_invited' && item.id === 'user:1'), false);

	// Invite ended during the external RK add: 409, no participant write, no events.
	const beforeEvents = delivered.length;
	await withFetch(
		async (url) => {
			if (String(url).endsWith('/participants')) {
				db.sqlite.prepare("UPDATE room_calls SET status = 'ended', ended_at = CURRENT_TIMESTAMP WHERE id = 6").run();
				return okJson({ success: true, data: { id: 'p-2', token: '' } }, 201);
			}
			return okJson({ success: false }, 404);
		},
		async () => {
			res = await request('/api/calls/6/invite', { method: 'POST', user: 1, body: { userIds: [3] } });
			assert.equal(res.status, 409);
			assert.equal(res.payload.code, 'CALL_ENDED');
		}
	);
	const newDelivery = delivered.slice(beforeEvents);
	assert.equal(newDelivery.length, 0);
	const row = db.sqlite
		.prepare('SELECT role FROM call_participants WHERE call_id = 6 AND user_id = 3')
		.get();
	assert.equal(row, undefined);
});

test('notifyCallInvited filters ended calls and creator ids', async () => {
	const delivered = [];
	const env = {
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
	await notifyCallInvited(env, [1, 2], {
		call: { id: 1, status: 'ended', createdBy: 1 },
		inviter: { id: 1 },
		room: { id: 10, kind: 'public', name: 'Room' }
	});
	assert.equal(delivered.length, 0);
	await notifyCallInvited(env, [1, 2], {
		call: { id: 1, status: 'active', createdBy: 1 },
		inviter: { id: 1 },
		room: { id: 10, kind: 'public', name: 'Room' }
	});
	assert.deepEqual(delivered.map((item) => item.id), ['user:2']);
});
