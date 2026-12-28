import { getRuntimeConfig, listMessagesSincePage } from '../db.js';
import { errorResponse, publicFileUrl, sanitizeLimit, toISO } from '../utils.js';

function normalizeSinceTime(value) {
  const text = String(value ?? '').trim();
  if (!text) {
    return { sqlite: null };
  }
  const date = new Date(text);
  if (Number.isNaN(date.getTime())) {
    return { error: true };
  }
  return { sqlite: date.toISOString().slice(0, 19).replace('T', ' ') };
}

export function registerSyncRoutes(app) {
  app.get('/api/sync', async (c) => {
    const session = c.get('session');
    const sinceParam = c.req.query('since');
    const since = sinceParam === undefined ? 0 : Number(sinceParam);
    if (!Number.isFinite(since) || since < 0) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    const floorSince = Math.floor(since);
    const limit = sanitizeLimit(c.req.query('limit'), 100, 200);
    const settings = await getRuntimeConfig(c.env.DB);
    const rawRetentionDays = Number(settings.messageRetentionDays || 7);
    const retentionDays = Math.max(1, Number.isFinite(rawRetentionDays) ? rawRetentionDays : 7);

    const sinceTime = normalizeSinceTime(c.req.query('sinceTime'));
    if (sinceTime.error) {
      return errorResponse('sinceTime 参数无效', 400, 'VALIDATION');
    }

    // Capture snapshot watermarks BEFORE running data queries so concurrent writes
    // after this point are picked up on the next incremental sync instead of skipped.
    const snapshotResult = await c.env.DB.prepare(
      `SELECT COALESCE(MAX(id), 0) AS max_id
       FROM messages`
    ).all();
    const snapshotMaxId = Number(snapshotResult.results[0]?.max_id || 0);
    const snapshotServerTime = new Date().toISOString();
    const retentionCutoff = new Date(Date.now() - retentionDays * 86400000).toISOString();

    // SQLite CURRENT_TIMESTAMP is second-granularity while client timestamps may carry
    // milliseconds; subtract a small overlap window and dedupe ids client-side so boundary
    // deletions are never missed.
    const tombstoneVisibility = `(
      channel_id IN (
        SELECT channel_id FROM channel_members WHERE user_id = ?
      )
      OR channel_id IN (
        SELECT id FROM channels WHERE kind = 'public' AND deleted_at IS NULL
      )
    )`;
    let tombstoneSince = sinceTime.sqlite;
    if (tombstoneSince) {
      const overlapDate = new Date(`${tombstoneSince.replace(' ', 'T')}Z`);
      overlapDate.setUTCSeconds(overlapDate.getUTCSeconds() - 5);
      tombstoneSince = overlapDate.toISOString().slice(0, 19).replace('T', ' ');
    }

    // Clients with a local cache but no stored sinceTime yet still need to drop
    // messages deleted/expired within the tombstone retention window.
    const deletedQuery = tombstoneSince
      ? c.env.DB.prepare(
          `SELECT DISTINCT message_id
           FROM message_deletions
           WHERE deleted_at >= ?
             AND deleted_at <= CURRENT_TIMESTAMP
             AND ${tombstoneVisibility}
           ORDER BY message_id ASC`
        )
          .bind(tombstoneSince, session.userId)
          .all()
      : c.env.DB.prepare(
          `SELECT DISTINCT message_id
           FROM message_deletions
           WHERE deleted_at >= datetime('now', ?)
             AND deleted_at <= CURRENT_TIMESTAMP
             AND ${tombstoneVisibility}
           ORDER BY message_id ASC`
        )
          .bind(`-${retentionDays + 7} day`, session.userId)
          .all();

    const [page, reads, deleted, channels, dms, latest] = await Promise.all([
      listMessagesSincePage(c.env.DB, {
        userId: session.userId,
        since: floorSince,
        limit,
        maxId: snapshotMaxId
      }),
      c.env.DB.prepare(
        `SELECT channel_id, last_read_message_id, updated_at
         FROM room_reads
         WHERE user_id = ?
         ORDER BY channel_id ASC`
      )
        .bind(session.userId)
        .all(),
      deletedQuery,
      c.env.DB.prepare(
        `SELECT c.id, c.kind, c.name, c.description, c.avatar_key, c.announcement
         FROM channels c
         WHERE c.kind IN ('public', 'private')
           AND c.deleted_at IS NULL
           AND (
             c.kind = 'public'
             OR EXISTS (
               SELECT 1 FROM channel_members cm
               WHERE cm.channel_id = c.id AND cm.user_id = ?
             )
           )
         ORDER BY CASE c.kind WHEN 'public' THEN 0 ELSE 1 END, c.name ASC`
      )
        .bind(session.userId)
        .all(),
      c.env.DB.prepare(
        `SELECT
           c.id,
           other.id AS other_user_id,
           other.username AS other_username,
           other.display_name AS other_display_name,
           other.avatar_key AS other_avatar_key
         FROM channels c
         JOIN channel_members me ON me.channel_id = c.id AND me.user_id = ?
         JOIN channel_members peer ON peer.channel_id = c.id AND peer.user_id != ?
         JOIN users other ON other.id = peer.user_id
         WHERE c.kind = 'dm'
           AND c.deleted_at IS NULL
           AND other.deleted_at IS NULL
         ORDER BY c.id DESC`
      )
        .bind(session.userId, session.userId)
        .all(),
      c.env.DB.prepare(
        `SELECT COALESCE(MAX(m.id), 0) AS latest_message_id
         FROM messages m
         JOIN channels c ON c.id = m.channel_id AND c.deleted_at IS NULL
         JOIN channel_members cm ON cm.channel_id = m.channel_id AND cm.user_id = ?
         WHERE m.deleted_at IS NULL`
      )
        .bind(session.userId)
        .all()
    ]);

    const rooms = [
      ...channels.results.map((row) => ({
        id: Number(row.id),
        kind: row.kind,
        name: row.name,
        description: row.description,
        announcement: row.announcement || '',
        avatarUrl: row.avatar_key ? publicFileUrl(row.avatar_key) : ''
      })),
      ...dms.results.map((row) => ({
        id: Number(row.id),
        kind: 'dm',
        name: row.other_display_name || '',
        otherUser: {
          id: Number(row.other_user_id),
          username: row.other_username,
          displayName: row.other_display_name,
          avatarUrl: row.other_avatar_key
            ? publicFileUrl(row.other_avatar_key)
            : ''
        }
      }))
    ];

    return c.json({
      messages: page.messages,
      deletedMessageIds: [...new Set(deleted.results.map((row) => Number(row.message_id)))],
      rooms,
      reads: reads.results.map((row) => ({
        channelId: Number(row.channel_id),
        lastReadMessageId: Number(row.last_read_message_id || 0),
        updatedAt: toISO(row.updated_at)
      })),
      cursor: page.hasMore ? page.lastId : Math.max(page.lastId, snapshotMaxId),
      latestMessageId: Number(latest.results[0]?.latest_message_id || 0),
      hasMore: page.hasMore,
      retentionCutoff,
      serverTime: snapshotServerTime
    });
  });
}
