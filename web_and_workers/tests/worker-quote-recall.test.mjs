import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { Hono } from 'hono';
import {
	findMessageBySenderClientMsgId,
	getMessageById,
	getMessageContext,
	hydrateMessageQuotes,
	insertMessage,
	listMessagesPage,
	listMessagesSincePage,
	resolveQuote,
	searchMessagesForUser
} from '../worker/src/db.js';
import { registerMessageRoutes } from '../worker/src/api/messages.js';
import { registerRoomExtrasRoutes } from '../worker/src/api/room-extras.js';
import { registerSyncRoutes } from '../worker/src/api/sync.js';
import { registerAdminRoutes } from '../worker/src/api/admin.js';
import { registerExtrasRoutes } from '../worker/src/api/extras.js';

const SCHEMA = `
CREATE TABLE users (
  id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE, username_lower TEXT,
  display_name TEXT NOT NULL DEFAULT '', password_hash TEXT NOT NULL DEFAULT '',
  password_salt TEXT NOT NULL DEFAULT '', avatar_key TEXT, is_admin INTEGER NOT NULL DEFAULT 0,
  is_disabled INTEGER NOT NULL DEFAULT 0, push_include_preview INTEGER NOT NULL DEFAULT 1,
  session_version INTEGER NOT NULL DEFAULT 0, deleted_at TEXT
);
CREATE TABLE channels (
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, description TEXT NOT NULL DEFAULT '',
  announcement TEXT NOT NULL DEFAULT '', announcement_updated_at TEXT, announcement_updated_by INTEGER,
  avatar_key TEXT, kind TEXT NOT NULL DEFAULT 'public', dm_key TEXT, created_by INTEGER,
  last_message_id INTEGER, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, deleted_at TEXT
);
CREATE TABLE channel_members (
  channel_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT NOT NULL DEFAULT 'member',
  nickname TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '', exp INTEGER NOT NULL DEFAULT 0,
  exp_date TEXT NOT NULL DEFAULT '', exp_today INTEGER NOT NULL DEFAULT 0,
  joined_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (channel_id, user_id)
);
CREATE TABLE messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT, channel_id INTEGER NOT NULL, sender_id INTEGER NOT NULL,
  content TEXT NOT NULL DEFAULT '', attachment_key TEXT, attachment_name TEXT, attachment_type TEXT,
  attachment_size INTEGER, attachment_width INTEGER, attachment_height INTEGER, client_msg_id TEXT,
  mention_all INTEGER NOT NULL DEFAULT 0, quote_json TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, edited_at TEXT, deleted_at TEXT
);
CREATE TABLE message_deletions (
  message_id INTEGER PRIMARY KEY, channel_id INTEGER NOT NULL,
  deleted_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE message_mentions (
  message_id INTEGER NOT NULL, user_id INTEGER NOT NULL, channel_id INTEGER NOT NULL,
  PRIMARY KEY (message_id, user_id)
);
CREATE TABLE message_essences (
  message_id INTEGER PRIMARY KEY, channel_id INTEGER NOT NULL, added_by INTEGER,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE room_reads (
  user_id INTEGER NOT NULL, channel_id INTEGER NOT NULL, last_read_message_id INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, channel_id)
);
CREATE TABLE user_room_settings (
  user_id INTEGER NOT NULL, channel_id INTEGER NOT NULL, remark TEXT NOT NULL DEFAULT '',
  is_pinned INTEGER NOT NULL DEFAULT 0, notify_mode TEXT NOT NULL DEFAULT 'all',
  cleared_before_message_id INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, channel_id)
);
CREATE TABLE site_settings (
  setting_key TEXT PRIMARY KEY, setting_value TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE push_subscriptions (
  id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, provider TEXT DEFAULT 'ntfy', endpoint TEXT,
  topic TEXT, device_id TEXT, platform TEXT, device_name TEXT, failure_count INTEGER DEFAULT 0,
  last_error TEXT, disabled_at TEXT, created_at TEXT DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE room_calls (
  id INTEGER PRIMARY KEY AUTOINCREMENT, channel_id INTEGER NOT NULL, channel_kind TEXT NOT NULL,
  kind TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'active', created_by INTEGER NOT NULL,
  meeting_id TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, ended_at TEXT
);
CREATE TABLE call_participants (
  call_id INTEGER NOT NULL, user_id INTEGER NOT NULL, role TEXT NOT NULL DEFAULT 'invited',
  invited_by INTEGER, joined_at TEXT, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (call_id, user_id)
);
CREATE TABLE admin_audit_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT, actor_id INTEGER, action TEXT NOT NULL, target_type TEXT NOT NULL DEFAULT '',
  target_id TEXT NOT NULL DEFAULT '', detail_json TEXT NOT NULL DEFAULT '{}',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE pending_r2_delete (
  object_key TEXT PRIMARY KEY, retry_count INTEGER NOT NULL DEFAULT 0,
  next_retry_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, last_error TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE registration_invites (
  id INTEGER PRIMARY KEY AUTOINCREMENT, token TEXT, note TEXT, created_by INTEGER,
  consumed_by_user_id INTEGER, created_at TEXT DEFAULT CURRENT_TIMESTAMP, consumed_at TEXT, deleted_at TEXT
);
`;

function createD1() {
	const sqlite = new DatabaseSync(':memory:');
	sqlite.exec(SCHEMA);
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

const ORIGINAL_QUOTE = JSON.stringify({
	kind: 'reply',
	messageId: 1,
	channelId: 10,
	senderName: 'Alice',
	content: 'TOP-SECRET-ORIGINAL',
	attachment: { name: 'secret.png', type: 'image/png', size: 1234 }
});

const FORWARD_QUOTE = JSON.stringify({
	kind: 'forward',
	title: 'Chat history',
	items: [
		{
			senderName: 'Alice',
			createdAt: '2026-12-26T00:00:00.000Z',
			content: 'FORWARDED-SNAPSHOT-CONTENT',
			attachment: { name: 'fw.png', type: 'image/png', size: 42 }
		}
	]
});

function setup() {
	const db = createD1();
	db.sqlite.exec(`
		INSERT INTO users (id, username, display_name, is_admin) VALUES
			(1, 'alice', 'Alice', 0), (2, 'bob', 'Bob', 0), (3, 'admin', 'Admin', 1);
		INSERT INTO channels (id, name, kind, created_by) VALUES (10, 'Room', 'public', 1);
		INSERT INTO channel_members (channel_id, user_id, role) VALUES
			(10, 1, 'owner'), (10, 2, 'member'), (10, 3, 'member');
		INSERT INTO messages (id, channel_id, sender_id, content, attachment_key, attachment_name, attachment_type, attachment_size, quote_json, client_msg_id)
		VALUES
			(1, 10, 1, 'TOP-SECRET-ORIGINAL', 'up/secret.png', 'secret.png', 'image/png', 1234, '', 'cid-a'),
			(2, 10, 2, 'reply-with-old-snapshot', NULL, NULL, NULL, NULL, '${ORIGINAL_QUOTE.replace(/'/g, "''")}', 'cid-b'),
			(3, 10, 2, 'forwarded-message', NULL, NULL, NULL, NULL, '${FORWARD_QUOTE.replace(/'/g, "''")}', 'cid-f');
	`);
	const env = { DB: db };
	return { db, env };
}

function assertRecalledQuote(quote, expectedMessageId = 1) {
	assert.ok(quote, 'quote exists');
	assert.equal(quote.kind, 'reply');
	assert.equal(quote.recalled, true);
	assert.equal(quote.messageId, expectedMessageId);
	assert.equal(quote.channelId, 10);
	assert.equal(quote.senderName, 'Alice');
	assert.equal(quote.content, '');
	assert.equal(quote.attachment, null);
	assert.equal(JSON.stringify(quote).includes('TOP-SECRET-ORIGINAL'), false);
	assert.equal(JSON.stringify(quote).includes('secret.png'), false);
}

function assertForwardUntouched(quote) {
	assert.equal(quote.kind, 'forward');
	assert.equal(quote.recalled, undefined);
	assert.equal(quote.items[0].content, 'FORWARDED-SNAPSHOT-CONTENT');
	assert.equal(quote.items[0].attachment.name, 'fw.png');
}

function makeApp(db, { user = 2, isAdmin = false } = {}) {
	const app = new Hono();
	app.use('/api/*', async (c, next) => {
		const headerUser = Number(c.req.header('x-user') || user);
		c.set('session', {
			userId: headerUser,
			isAdmin: c.req.header('x-admin') === '1' || isAdmin,
			displayName: 'Tester'
		});
		await next();
	});
	registerMessageRoutes(app);
	registerRoomExtrasRoutes(app);
	registerSyncRoutes(app);
	registerExtrasRoutes(app);
	registerAdminRoutes(app);
	const request = (path, init = {}) =>
		app.request(path, { headers: { 'content-type': 'application/json' }, ...init }, { DB: db });
	return { app, request };
}

test('quote recall: before recall quote keeps snapshot, after recall every db read path strips it', async () => {
	const { db, env } = setup();
	let page = await listMessagesPage(db, { roomId: 10, limit: 30 });
	let reply = page.messages.find((m) => m.id === 2);
	assert.equal(reply.quote.recalled, undefined);
	assert.equal(reply.quote.content, 'TOP-SECRET-ORIGINAL');
	assert.equal(reply.quote.attachment.name, 'secret.png');

	// Recall the original message (what DELETE /api/messages/:id and admin delete do).
	db.sqlite.prepare("UPDATE messages SET deleted_at = CURRENT_TIMESTAMP WHERE id = 1").run();

	// history
	page = await listMessagesPage(db, { roomId: 10, limit: 30 });
	reply = page.messages.find((m) => m.id === 2);
	assertRecalledQuote(reply.quote);
	assertForwardUntouched(page.messages.find((m) => m.id === 3).quote);

	// incremental sync
	const sync = await listMessagesSincePage(db, { userId: 2, since: 0, limit: 100 });
	assertRecalledQuote(sync.messages.find((m) => m.id === 2).quote);

	// search
	const found = await searchMessagesForUser(db, { userId: 2, keyword: 'reply-with-old', limit: 30 });
	assertRecalledQuote(found.messages.find((m) => m.id === 2).quote);

	// jump context
	const context = await getMessageContext(db, { roomId: 10, messageId: 2, limit: 15 });
	assertRecalledQuote(context.messages.find((m) => m.id === 2).quote);

	// direct lookups
	assertRecalledQuote((await getMessageById(db, 2)).quote);
	assertRecalledQuote((await findMessageBySenderClientMsgId(db, 2, 'cid-b', 10)).quote);

	// missing original (GC'd row) is treated as recalled too
	const orphan = await hydrateMessageQuotes(db, [
		{ id: 99, quote: { kind: 'reply', messageId: 424242, channelId: 10, senderName: 'Ghost', content: 'gone', attachment: { name: 'x' } } }
	]);
	assert.equal(orphan[0].quote.recalled, true);
	assert.equal(orphan[0].quote.content, '');
	assert.equal(orphan[0].quote.attachment, null);

	// forward snapshots stay intact
	const forward = page.messages.find((m) => m.id === 3);
	assertForwardUntouched(forward.quote);
});

test('quote recall covers HTTP read paths: history, sync, search, context, essences, admin room view', async () => {
	const { db, env } = setup();
	db.sqlite.prepare("UPDATE messages SET deleted_at = CURRENT_TIMESTAMP WHERE id = 1").run();
	db.sqlite.prepare('INSERT INTO message_essences (message_id, channel_id, added_by) VALUES (2, 10, 1)').run();
	const { request } = makeApp(db, { user: 2 });

	const expectRecalled = async (path) => {
		const res = await request(path);
		assert.equal(res.status, 200, path);
		const body = await res.json();
		return body;
	};

	const history = await expectRecalled('/api/messages?kind=public&roomId=10&limit=30');
	assertRecalledQuote(history.messages.find((m) => m.id === 2).quote);

	const sync = await expectRecalled('/api/sync?since=0&limit=100');
	assertRecalledQuote(sync.messages.find((m) => m.id === 2).quote);

	const search = await expectRecalled('/api/messages/search?keyword=reply-with-old');
	assertRecalledQuote(search.messages.find((m) => m.id === 2).quote);

	const context = await expectRecalled('/api/messages/context?roomId=10&messageId=2');
	assertRecalledQuote(context.messages.find((m) => m.id === 2).quote);

	const essences = await expectRecalled('/api/channels/10/essences');
	assertRecalledQuote(essences.essences.find((m) => m.id === 2).quote);

	const adminRoom = await expectRecalled('/api/admin/rooms/public/10/messages?around=2');
	assertRecalledQuote(adminRoom.messages.find((m) => m.id === 2).quote);

	const adminSearch = await expectRecalled('/api/admin/messages/search?keyword=reply-with-old');
	assert.equal(adminSearch.messages.some((m) => String(m.content).includes('TOP-SECRET')), false);
});

test('admin delete applies the same recall semantics and new sends cannot revive recalled content', async () => {
	const { db } = setup();
	db.sqlite.prepare("UPDATE messages SET deleted_at = CURRENT_TIMESTAMP WHERE id = 1").run();

	// resolveQuote on send: old original is recalled -> placeholder with no content/attachment.
	const resolved = await resolveQuote(db, 2, { messageId: 1 });
	assert.equal(resolved.error, undefined);
	assertRecalledQuote(resolved.quote);

	// insertMessage with a crafted raw quote that still carries original content must be stripped.
	const saved = await insertMessage(
		db,
		{
			channelId: 10,
			senderId: 2,
			content: 'new reply',
			quote: {
				kind: 'reply',
				messageId: 1,
				channelId: 10,
				senderName: 'Alice',
				content: 'TOP-SECRET-ORIGINAL',
				attachment: { name: 'secret.png', type: 'image/png', size: 1234 }
			}
		},
		{ displayName: 'Bob', username: 'bob' }
	);
	assertRecalledQuote(saved.quote);
	const stored = db.sqlite.prepare('SELECT quote_json FROM messages WHERE id = ?').get(saved.id);
	const storedQuote = JSON.parse(stored.quote_json);
	assert.equal(storedQuote.recalled, true);
	assert.equal(storedQuote.content, '');
	assert.equal(storedQuote.attachment, null);
	assert.equal(stored.quote_json.includes('TOP-SECRET'), false);
	const reread = await getMessageById(db, saved.id);
	assertRecalledQuote(reread.quote);

	// Unknown original is still rejected on send.
	const unknown = await resolveQuote(db, 2, { messageId: 999999 });
	assert.ok(unknown.error);

	// Forwarding a recalled message is rejected (no content resurrection).
	const forwardAttempt = await resolveQuote(db, 2, { kind: 'forward', messageIds: [1] });
	assert.ok(forwardAttempt.error);

	// Admin delete path: deleting a quoted original via /api/admin/messages/:id
	// makes existing replies read as recalled.
	const seeded = await insertMessage(
		db,
		{ channelId: 10, senderId: 1, content: 'ADMIN-TARGET', attachment: { key: 'up/admin-target.png', name: 'target.png', type: 'image/png', size: 9 } },
		{ displayName: 'Alice', username: 'alice' }
	);
	const reply = await insertMessage(
		db,
		{
			channelId: 10,
			senderId: 2,
			content: 'quoting target',
			quote: { kind: 'reply', messageId: seeded.id, channelId: 10, senderName: 'Alice', content: 'ADMIN-TARGET', attachment: { name: 'target.png', type: 'image/png', size: 9 } }
		},
		{ displayName: 'Bob', username: 'bob' }
	);
	assert.equal((await getMessageById(db, reply.id)).quote.recalled, undefined);
	const { request } = makeApp(db, { user: 3, isAdmin: true });
	const del = await request(`/api/admin/messages/${seeded.id}`, { method: 'DELETE' });
	assert.equal(del.status, 200);
	const after = await getMessageById(db, reply.id);
	assertRecalledQuote(after.quote, seeded.id);
	assert.equal(after.quote.content, '');
	assert.equal(after.quote.attachment, null);
});

test('recalled flag stored in snapshot is stripped even if original row exists', async () => {
	const { db } = setup();
	const recalledSnapshot = JSON.stringify({
		kind: 'reply',
		messageId: 1,
		channelId: 10,
		senderName: 'Alice',
		recalled: true,
		content: 'LEAKED',
		attachment: { name: 'leak.png', type: 'image/png', size: 1 }
	});
	db.sqlite.prepare('UPDATE messages SET quote_json = ? WHERE id = 1').run(recalledSnapshot);
	const msg = await getMessageById(db, 1);
	assert.equal(msg.quote.recalled, true);
	assert.equal(msg.quote.content, '');
	assert.equal(msg.quote.attachment, null);
});

test('retention sync: /api/messages exposes retentionCutoff and /api/sync returns tombstones without sinceTime', async () => {
	const { db } = setup();
	db.sqlite.exec(`
		INSERT INTO messages (id, channel_id, sender_id, content, created_at)
		VALUES (4, 10, 1, 'expired-message', datetime('now', '-10 day'));
		INSERT INTO message_deletions (message_id, channel_id, deleted_at)
		VALUES (4, 10, CURRENT_TIMESTAMP);
		INSERT INTO message_deletions (message_id, channel_id, deleted_at)
		VALUES (99, 10, datetime('now', '-30 day'));
	`);
	const { request } = makeApp(db, { user: 2 });

	const historyRes = await request('/api/messages?kind=public&roomId=10&limit=30');
	assert.equal(historyRes.status, 200);
	const history = await historyRes.json();
	assert.equal(typeof history.retentionCutoff, 'string');
	const cutoffMs = Date.parse(history.retentionCutoff);
	assert.ok(Number.isFinite(cutoffMs));
	const expectedMs = Date.now() - 7 * 86400000;
	assert.ok(Math.abs(cutoffMs - expectedMs) < 60000, 'cutoff matches 7-day retention');
	assert.equal(typeof history.serverTime, 'string');

	// Fresh client without sinceTime still receives tombstones within the retention window.
	const syncRes = await request('/api/sync?since=0&limit=100');
	assert.equal(syncRes.status, 200);
	const sync = await syncRes.json();
	assert.ok(sync.deletedMessageIds.includes(4));
	assert.equal(sync.deletedMessageIds.includes(99), false);
	assert.equal(typeof sync.retentionCutoff, 'string');

	// Explicit future sinceTime must not replay older tombstones.
	const future = new Date(Date.now() + 3600000).toISOString();
	const futureRes = await request(`/api/sync?since=0&sinceTime=${encodeURIComponent(future)}&limit=100`);
	const futureSync = await futureRes.json();
	assert.equal(futureSync.deletedMessageIds.includes(4), false);
});
