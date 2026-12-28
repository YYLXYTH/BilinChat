export const NOTIFY_MODES = ['all', 'mention', 'mute'];
export const MAX_REMARK_LENGTH = 100;
export const MAX_NICKNAME_LENGTH = 32;
export const MAX_GROUP_TITLE_LENGTH = 24;
export const MAX_ANNOUNCEMENT_LENGTH = 2000;

export function normalizeNotifyMode(value, fallback = 'all') {
  return NOTIFY_MODES.includes(value) ? value : fallback;
}

export function mapRoomSettings(row) {
  return {
    remark: String(row?.remark || ''),
    isPinned: Boolean(Number(row?.is_pinned || 0)),
    notifyMode: normalizeNotifyMode(row?.notify_mode),
    clearedBeforeMessageId: Number(row?.cleared_before_message_id || 0)
  };
}

export const EMPTY_ROOM_SETTINGS = {
  remark: '',
  isPinned: false,
  notifyMode: 'all',
  clearedBeforeMessageId: 0
};

export async function getRoomSettings(db, userId, channelId) {
  const { results } = await db
    .prepare(
      `SELECT remark, is_pinned, notify_mode, cleared_before_message_id
       FROM user_room_settings
       WHERE user_id = ?
         AND channel_id = ?
       LIMIT 1`
    )
    .bind(Number(userId), Number(channelId))
    .all();
  return results[0] ? mapRoomSettings(results[0]) : { ...EMPTY_ROOM_SETTINGS };
}

export async function upsertRoomSettings(db, userId, channelId, patch = {}) {
  const current = await getRoomSettings(db, userId, channelId);
  const next = {
    remark:
      patch.remark === undefined
        ? current.remark
        : String(patch.remark ?? '').trim().slice(0, MAX_REMARK_LENGTH),
    isPinned: patch.isPinned === undefined ? current.isPinned : Boolean(patch.isPinned),
    notifyMode:
      patch.notifyMode === undefined
        ? current.notifyMode
        : normalizeNotifyMode(patch.notifyMode, current.notifyMode),
    clearedBeforeMessageId: current.clearedBeforeMessageId
  };
  await db
    .prepare(
      `INSERT INTO user_room_settings (
         user_id, channel_id, remark, is_pinned, notify_mode, cleared_before_message_id, updated_at
       ) VALUES (?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
       ON CONFLICT(user_id, channel_id) DO UPDATE
       SET remark = excluded.remark,
           is_pinned = excluded.is_pinned,
           notify_mode = excluded.notify_mode,
           updated_at = CURRENT_TIMESTAMP`
    )
    .bind(
      Number(userId),
      Number(channelId),
      next.remark,
      next.isPinned ? 1 : 0,
      next.notifyMode,
      next.clearedBeforeMessageId
    )
    .run();
  return next;
}

export async function recordMessageMentions(db, { messageId, channelId, mentionUserIds }) {
  const ids = [
    ...new Set(
      (Array.isArray(mentionUserIds) ? mentionUserIds : [])
        .map((value) => Number(value))
        .filter((value) => Number.isInteger(value) && value > 0)
    )
  ].slice(0, 50);
  if (!ids.length) {
    return [];
  }
  await db.batch(
    ids.map((userId) =>
      db
        .prepare(
          `INSERT OR IGNORE INTO message_mentions (message_id, user_id, channel_id)
           SELECT ?, cm.user_id, ?
           FROM channel_members cm
           WHERE cm.channel_id = ?
             AND cm.user_id = ?`
        )
        .bind(Number(messageId), Number(channelId), Number(channelId), userId)
    )
  );
  return ids;
}

export async function getMentionedUserIds(db, messageId) {
  const { results } = await db
    .prepare('SELECT user_id FROM message_mentions WHERE message_id = ?')
    .bind(Number(messageId))
    .all();
  return new Set(results.map((row) => Number(row.user_id)));
}

export async function getRoomNotifyModes(db, channelId) {
  const { results } = await db
    .prepare(
      `SELECT user_id, notify_mode
       FROM user_room_settings
       WHERE channel_id = ?
         AND notify_mode != 'all'`
    )
    .bind(Number(channelId))
    .all();
  return new Map(results.map((row) => [Number(row.user_id), normalizeNotifyMode(row.notify_mode)]));
}
