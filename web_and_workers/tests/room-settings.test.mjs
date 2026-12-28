import assert from 'node:assert/strict';
import test from 'node:test';
import {
	EMPTY_ROOM_SETTINGS,
	getRoomSettings,
	mapRoomSettings,
	normalizeNotifyMode,
	upsertRoomSettings
} from '../worker/src/room-settings.js';

function createSettingsDb() {
	const rows = new Map();
	return {
		rows,
		prepare(sql) {
			return {
				bind(...args) {
					return {
						async all() {
							if (sql.includes('SELECT remark, is_pinned, notify_mode')) {
								const [userId, channelId] = args;
								const row = rows.get(`${userId}:${channelId}`);
								return { results: row ? [row] : [] };
							}
							return { results: [] };
						},
						async run() {
							if (sql.includes('INSERT INTO user_room_settings')) {
								const [userId, channelId, remark, isPinned, notifyMode, clearedBefore] = args;
								const key = `${userId}:${channelId}`;
								const prev = rows.get(key);
								rows.set(key, {
									user_id: userId,
									channel_id: channelId,
									remark,
									is_pinned: isPinned,
									notify_mode: notifyMode,
									cleared_before_message_id:
										clearedBefore !== undefined && clearedBefore !== null
											? clearedBefore
											: prev?.cleared_before_message_id || 0
								});
							}
							return { meta: { changes: 1 } };
						}
					};
				}
			};
		}
	};
}

test('normalizeNotifyMode falls back safely', () => {
	assert.equal(normalizeNotifyMode('all'), 'all');
	assert.equal(normalizeNotifyMode('mention'), 'mention');
	assert.equal(normalizeNotifyMode('mute'), 'mute');
	assert.equal(normalizeNotifyMode('weird'), 'all');
	assert.equal(normalizeNotifyMode('weird', 'mention'), 'mention');
});

test('mapRoomSettings converts sqlite integers to booleans and numbers', () => {
	assert.deepEqual(
		mapRoomSettings({
			remark: '产品讨论',
			is_pinned: 1,
			notify_mode: 'mute',
			cleared_before_message_id: 42
		}),
		{ remark: '产品讨论', isPinned: true, notifyMode: 'mute', clearedBeforeMessageId: 42 }
	);
	assert.deepEqual(mapRoomSettings(null), EMPTY_ROOM_SETTINGS);
});

test('upsertRoomSettings merges partial patches and preserves watermark', async () => {
	const db = createSettingsDb();
	const initial = await getRoomSettings(db, 1, 10);
	assert.deepEqual(initial, EMPTY_ROOM_SETTINGS);

	const s1 = await upsertRoomSettings(db, 1, 10, { remark: '核心群', isPinned: true });
	assert.equal(s1.remark, '核心群');
	assert.equal(s1.isPinned, true);
	assert.equal(s1.notifyMode, 'all');

	const s2 = await upsertRoomSettings(db, 1, 10, { notifyMode: 'mention' });
	assert.equal(s2.remark, '核心群');
	assert.equal(s2.isPinned, true);
	assert.equal(s2.notifyMode, 'mention');

	const s3 = await upsertRoomSettings(db, 1, 10, { notifyMode: 'invalid' });
	assert.equal(s3.notifyMode, 'mention');

	const s4 = await upsertRoomSettings(db, 1, 10, { remark: '长'.repeat(130) });
	assert.equal(s4.remark.length, 100);

	const otherUser = await getRoomSettings(db, 2, 10);
	assert.equal(otherUser.remark, '');
});
