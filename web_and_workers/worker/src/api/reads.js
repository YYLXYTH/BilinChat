import { notifyUsersEvent } from '../notifications.js';
import { errorResponse, parseJsonRequest, runBestEffort, toISO } from '../utils.js';

const MAX_BATCH_READS = 200;

async function requireMembership(db, userId, channelId) {
  const { results } = await db
    .prepare(
      `SELECT c.id
       FROM channels c
       JOIN channel_members cm ON cm.channel_id = c.id AND cm.user_id = ?
       WHERE c.id = ?
         AND c.deleted_at IS NULL
       LIMIT 1`
    )
    .bind(Number(userId), Number(channelId))
    .all();
  return Boolean(results[0]);
}

async function requireMemberships(db, userId, channelIds) {
  if (!channelIds.length) {
    return true;
  }
  const placeholders = channelIds.map(() => '?').join(', ');
  const { results } = await db
    .prepare(
      `SELECT c.id
       FROM channels c
       JOIN channel_members cm ON cm.channel_id = c.id AND cm.user_id = ?
       WHERE c.id IN (${placeholders})
         AND c.deleted_at IS NULL`
    )
    .bind(Number(userId), ...channelIds)
    .all();
  return results.length === channelIds.length;
}

async function getMaxMessageIds(db, channelIds) {
  if (!channelIds.length) {
    return new Map();
  }
  const placeholders = channelIds.map(() => '?').join(', ');
  const { results } = await db
    .prepare(
      `SELECT channel_id, COALESCE(MAX(id), 0) AS max_id
       FROM messages
       WHERE deleted_at IS NULL
         AND channel_id IN (${placeholders})
       GROUP BY channel_id`
    )
    .bind(...channelIds)
    .all();
  return new Map(
    results.map((row) => [Number(row.channel_id), Number(row.max_id || 0)])
  );
}

function buildReadUpsertStatement(db, userId, channelId, cursor) {
  return db
    .prepare(
      `INSERT INTO room_reads (user_id, channel_id, last_read_message_id, updated_at)
       VALUES (?, ?, ?, CURRENT_TIMESTAMP)
       ON CONFLICT(user_id, channel_id) DO UPDATE
       SET last_read_message_id = MAX(room_reads.last_read_message_id, excluded.last_read_message_id),
           updated_at = CURRENT_TIMESTAMP`
    )
    .bind(userId, channelId, cursor);
}

async function loadReads(db, userId, channelIds) {
  const placeholders = channelIds.map(() => '?').join(', ');
  const { results } = await db
    .prepare(
      `SELECT channel_id, last_read_message_id, updated_at
       FROM room_reads
       WHERE user_id = ?
         AND channel_id IN (${placeholders})`
    )
    .bind(userId, ...channelIds)
    .all();
  return new Map(
    results.map((row) => [
      Number(row.channel_id),
      {
        channelId: Number(row.channel_id),
        lastReadMessageId: Number(row.last_read_message_id || 0),
        updatedAt: toISO(row.updated_at)
      }
    ])
  );
}

export function registerReadRoutes(app) {
  app.get('/api/reads', async (c) => {
    const session = c.get('session');
    const { results } = await c.env.DB.prepare(
      `SELECT channel_id, last_read_message_id, updated_at
       FROM room_reads
       WHERE user_id = ?
       ORDER BY channel_id ASC`
    )
      .bind(session.userId)
      .all();

    return c.json({
      reads: results.map((row) => ({
        channelId: Number(row.channel_id),
        lastReadMessageId: Number(row.last_read_message_id || 0),
        updatedAt: toISO(row.updated_at)
      }))
    });
  });

  app.post('/api/reads', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);

    if (Array.isArray(payload?.reads)) {
      const entries = payload.reads;
      if (entries.length > MAX_BATCH_READS) {
        return errorResponse(
          `一次最多更新 ${MAX_BATCH_READS} 条已读记录`,
          400,
          'VALIDATION'
        );
      }

      const requestedByChannel = new Map();
      for (const entry of entries) {
        if (!entry || typeof entry !== 'object') {
          return errorResponse('参数无效', 400, 'VALIDATION');
        }
        const channelId = Number(entry.channelId);
        const requestedId = Number(entry.lastReadMessageId);
        if (!Number.isInteger(channelId) || channelId <= 0) {
          return errorResponse('参数无效', 400, 'VALIDATION');
        }
        if (!Number.isFinite(requestedId) || requestedId < 0) {
          return errorResponse('参数无效', 400, 'VALIDATION');
        }
        const cursor = Math.floor(requestedId);
        const previous = requestedByChannel.get(channelId);
        if (previous === undefined || cursor > previous) {
          requestedByChannel.set(channelId, cursor);
        }
      }

      const channelIds = [...requestedByChannel.keys()];
      if (!channelIds.length) {
        return c.json({ ok: true, reads: [] });
      }

      if (!(await requireMemberships(c.env.DB, session.userId, channelIds))) {
        return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
      }

      const maxByChannel = await getMaxMessageIds(c.env.DB, channelIds);
      const statements = channelIds.map((channelId) => {
        const maxId = maxByChannel.get(channelId) || 0;
        const requested = requestedByChannel.get(channelId) || 0;
        const cursor = Math.max(0, Math.min(requested, maxId));
        return buildReadUpsertStatement(c.env.DB, session.userId, channelId, cursor);
      });
      await c.env.DB.batch(statements);

      const savedByChannel = await loadReads(c.env.DB, session.userId, channelIds);
      const reads = channelIds.map((channelId) => {
        const saved = savedByChannel.get(channelId);
        return (
          saved || {
            channelId,
            lastReadMessageId: Math.max(
              0,
              Math.min(
                requestedByChannel.get(channelId) || 0,
                maxByChannel.get(channelId) || 0
              )
            ),
            updatedAt: null
          }
        );
      });

      runBestEffort(
        c,
        notifyUsersEvent(c.env, [session.userId], 'reads_updated', { reads })
      );
      return c.json({ ok: true, reads });
    }

    const channelId = Number(payload.channelId);
    const requestedId = Number(payload.lastReadMessageId);

    if (!Number.isFinite(channelId) || channelId <= 0) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    if (!Number.isFinite(requestedId) || requestedId < 0) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }

    if (!(await requireMembership(c.env.DB, session.userId, channelId))) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }

    // Never allow a cursor beyond the newest message that actually exists.
    const maxByChannel = await getMaxMessageIds(c.env.DB, [channelId]);
    const maxId = maxByChannel.get(Number(channelId)) || 0;
    const cursor = Math.max(0, Math.min(Math.floor(requestedId), maxId));

    await buildReadUpsertStatement(
      c.env.DB,
      session.userId,
      Number(channelId),
      cursor
    ).run();

    const savedByChannel = await loadReads(c.env.DB, session.userId, [
      Number(channelId)
    ]);
    const read = savedByChannel.get(Number(channelId)) || {
      channelId: Number(channelId),
      lastReadMessageId: cursor,
      updatedAt: null
    };

    runBestEffort(
      c,
      notifyUsersEvent(c.env, [session.userId], 'reads_updated', { reads: [read] })
    );
    return c.json({
      ok: true,
      read,
      reads: [read]
    });
  });
}
