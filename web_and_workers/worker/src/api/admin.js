import {
  hashPassword,
  isValidUsername,
  normalizeUsername,
  validateNewPassword
} from '../auth.js';
import {
  getMessageContext,
  getSiteSettings,
  listMessagesPage,
  requireAccessibleRoom,
  updateSiteSettings
} from '../db.js';
import { ApiError } from '../errors.js';
import { scheduleR2Delete } from '../files.js';
import { kickUserSockets, notifyMessageDeleted } from '../notifications.js';
import {
  errorResponse,
  parseJsonRequest,
  randomToken,
  runBestEffort,
  sanitizeLimit,
  toISO
} from '../utils.js';

function parsePositiveIntQuery(value) {
  if (value === undefined || value === null || String(value).trim() === '') {
    return null;
  }
  const numeric = Number(value);
  return Number.isInteger(numeric) && numeric > 0 ? numeric : null;
}

function mapAdminUser(row) {
  return {
    id: Number(row.id),
    username: row.username,
    displayName: row.display_name,
    avatarUrl: row.avatar_key ? `/files/${encodeURIComponent(row.avatar_key)}` : '',
    isDisabled: Boolean(Number(row.is_disabled)),
    isAdmin: Boolean(Number(row.is_admin)),
    createdAt: toISO(row.created_at)
  };
}

async function countOtherActiveAdmins(db, excludeUserId) {
  const { results } = await db
    .prepare(
      `SELECT COUNT(*) AS total
       FROM users
       WHERE id != ?
         AND deleted_at IS NULL
         AND is_disabled = 0
         AND is_admin = 1`
    )
    .bind(Number(excludeUserId))
    .all();
  return Number(results?.[0]?.total || 0);
}

export function registerAdminRoutes(app) {
  app.get('/api/admin/overview', async (c) => {
    const [usersResult, channelsResult, dmsResult, site] = await Promise.all([
      c.env.DB.prepare(
        `SELECT
           id,
           username,
           display_name,
           avatar_key,
           is_disabled,
           is_admin,
           created_at
         FROM users
         WHERE deleted_at IS NULL
         ORDER BY created_at DESC`
      ).all(),
      c.env.DB.prepare(
        `SELECT
           c.id,
           c.name,
           c.description,
           c.kind,
           c.created_at,
           owner.display_name AS owner_display_name,
           (
             SELECT COUNT(*)
             FROM channel_members cm
             WHERE cm.channel_id = c.id
           ) AS member_count,
           (
             SELECT COUNT(*)
             FROM messages m
             WHERE m.channel_id = c.id AND m.deleted_at IS NULL
           ) AS message_count
         FROM channels c
         LEFT JOIN users owner ON owner.id = c.created_by
         WHERE c.deleted_at IS NULL
           AND c.kind IN ('public', 'private')
         ORDER BY c.created_at DESC`
      ).all(),
      c.env.DB.prepare(
        `SELECT
           c.id,
           c.dm_key,
           c.created_at,
           (
             SELECT GROUP_CONCAT(display_name, ' / ')
             FROM (
               SELECT u.display_name AS display_name
               FROM channel_members cm
               JOIN users u ON u.id = cm.user_id
               WHERE cm.channel_id = c.id
                 AND u.deleted_at IS NULL
               ORDER BY u.id ASC
             )
           ) AS participants,
           (
             SELECT COUNT(*)
             FROM messages m
             WHERE m.channel_id = c.id
               AND m.deleted_at IS NULL
           ) AS message_count
         FROM channels c
         WHERE c.kind = 'dm'
           AND c.deleted_at IS NULL
         ORDER BY c.created_at DESC`
      ).all(),
      getSiteSettings(c.env.DB)
    ]);

    return c.json({
      site,
      users: usersResult.results.map((row) => mapAdminUser(row)),
      channels: channelsResult.results.map((row) => ({
        id: Number(row.id),
        name: row.name,
        description: row.description,
        kind: row.kind,
        createdAt: toISO(row.created_at),
        ownerDisplayName: row.owner_display_name || '未知',
        memberCount: Number(row.member_count),
        messageCount: Number(row.message_count)
      })),
      dms: dmsResult.results.map((row) => ({
        id: Number(row.id),
        name: row.dm_key,
        participants: row.participants,
        createdAt: toISO(row.created_at),
        messageCount: Number(row.message_count)
      }))
    });
  });

  app.get('/api/admin/site-settings', async (c) => {
    const site = await getSiteSettings(c.env.DB);
    return c.json({ site });
  });

  app.patch('/api/admin/site-settings', async (c) => {
    const payload = await parseJsonRequest(c.req.raw);
    const allowedKeys = [
      'siteName',
      'siteIconUrl',
      'allowPublicRegister',
      'maxMessageLength',
      'messageRetentionDays',
      'softDeleteRetentionDays',
      'gcBatchSize',
      'gcMaxBatchesPerRun',
      'allowedFileTypes',
      'maxUploadMb',
      'ntfyAllowedHosts',
      'allowLocalPush',
      'clientDeepLinkBase'
    ];
    const patch = {};
    for (const key of allowedKeys) {
      if (payload[key] !== undefined) {
        patch[key] = payload[key];
      }
    }
    const site = await updateSiteSettings(c.env.DB, patch);
    return c.json({ site });
  });

  app.get('/api/admin/register-links', async (c) => {
    const { results } = await c.env.DB.prepare(
      `SELECT
         ri.id,
         ri.token,
         ri.note,
         ri.created_at,
         ri.consumed_at,
         ri.deleted_at,
         creator.display_name AS creator_display_name,
         consumer.display_name AS consumer_display_name
       FROM registration_invites ri
       LEFT JOIN users creator ON creator.id = ri.created_by
       LEFT JOIN users consumer ON consumer.id = ri.consumed_by_user_id
       ORDER BY ri.created_at DESC`
    ).all();

    return c.json({
      invites: results.map((row) => ({
        id: Number(row.id),
        token: row.token,
        note: row.note || '',
        createdAt: toISO(row.created_at),
        consumedAt: toISO(row.consumed_at),
        deletedAt: toISO(row.deleted_at),
        creatorDisplayName: row.creator_display_name || '管理员',
        consumerDisplayName: row.consumer_display_name || '',
        isAvailable: !row.deleted_at && !row.consumed_at
      }))
    });
  });

  app.post('/api/admin/register-links', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);
    const note = String(payload.note || '').trim();
    const token = randomToken(24);

    const result = await c.env.DB.prepare(
      `INSERT INTO registration_invites (token, note, created_by)
       VALUES (?, ?, ?)`
    )
      .bind(token, note, session.userId)
      .run();

    return c.json({
      invite: {
        id: Number(result.meta.last_row_id),
        token,
        note,
        createdAt: new Date().toISOString(),
        consumedAt: null,
        deletedAt: null,
        creatorDisplayName: session.displayName,
        consumerDisplayName: '',
        isAvailable: true
      }
    });
  });

  app.delete('/api/admin/register-links/:inviteId', async (c) => {
    const inviteId = Number(c.req.param('inviteId'));
    if (!Number.isFinite(inviteId)) {
      return errorResponse('注册链接不存在', 404);
    }

    await c.env.DB.prepare(
      `UPDATE registration_invites
       SET deleted_at = CURRENT_TIMESTAMP
       WHERE id = ?
         AND deleted_at IS NULL`
    )
      .bind(inviteId)
      .run();

    return c.json({ ok: true });
  });

  app.get('/api/admin/users', async (c) => {
    const { results } = await c.env.DB.prepare(
      `SELECT
         id,
         username,
         display_name,
         avatar_key,
         is_disabled,
         is_admin,
         created_at
       FROM users
       WHERE deleted_at IS NULL
       ORDER BY created_at DESC`
    ).all();

    return c.json({
      users: results.map((row) => mapAdminUser(row))
    });
  });

  app.post('/api/admin/users', async (c) => {
    const payload = await parseJsonRequest(c.req.raw);
    const username = String(payload.username || '').trim();
    const password = String(payload.password || '');
    const displayName = String(payload.displayName || username).trim().slice(0, 64) || username;
    const isAdmin = payload.isAdmin === true;

    if (!isValidUsername(username)) {
      return errorResponse('用户名需为 1-32 位字母、数字、中文、点、下划线或短横线');
    }
    const passwordError = validateNewPassword(password);
    if (passwordError) {
      return errorResponse(passwordError);
    }

    const hashed = await hashPassword(password);
    const result = await c.env.DB.prepare(
      `INSERT INTO users (
         username,
         username_lower,
         display_name,
         password_hash,
         password_salt,
         is_admin
       ) VALUES (?, ?, ?, ?, ?, ?)`
    )
      .bind(
        username,
        normalizeUsername(username),
        displayName,
        hashed.hash,
        hashed.salt,
        isAdmin ? 1 : 0
      )
      .run()
      .catch((error) => {
        if (String(error.message).includes('UNIQUE')) {
          throw new ApiError('用户名已存在');
        }
        throw error;
      });

    return c.json({
      user: {
        id: result.meta.last_row_id,
        username,
        displayName,
        isDisabled: false,
        isAdmin
      }
    });
  });

  app.patch('/api/admin/users/:userId', async (c) => {
    const session = c.get('session');
    const userId = Number(c.req.param('userId'));
    if (!Number.isInteger(userId) || userId <= 0) {
      return errorResponse('用户不存在', 404);
    }
    const payload = await parseJsonRequest(c.req.raw);

    const targetResult = await c.env.DB.prepare(
      `SELECT id, username, display_name, is_admin, is_disabled, session_version
       FROM users
       WHERE id = ? AND deleted_at IS NULL
       LIMIT 1`
    )
      .bind(userId)
      .all();
    const target = targetResult.results[0];
    if (!target) {
      return errorResponse('用户不存在', 404);
    }

    let nextDisplayName = target.display_name;
    if (payload.displayName !== undefined) {
      nextDisplayName = String(payload.displayName || '').trim().slice(0, 64);
      if (!nextDisplayName) {
        return errorResponse('显示名称不能为空');
      }
    }

    const currentDisabled = Boolean(Number(target.is_disabled));
    const currentIsAdmin = Boolean(Number(target.is_admin));

    let nextDisabled = currentDisabled;
    if (payload.isDisabled !== undefined && payload.isDisabled !== null) {
      nextDisabled = Boolean(payload.isDisabled);
      if (nextDisabled && userId === session.userId) {
        return errorResponse('不能禁用当前登录的管理员账号');
      }
    }

    let nextIsAdmin = currentIsAdmin;
    if (payload.isAdmin !== undefined) {
      if (typeof payload.isAdmin !== 'boolean') {
        return errorResponse('用户类型参数无效');
      }
      nextIsAdmin = payload.isAdmin;
      if (!nextIsAdmin && userId === session.userId) {
        return errorResponse('不能修改自己的管理员身份');
      }
    }

    const wasActiveAdmin = currentIsAdmin && !currentDisabled;
    const willBeActiveAdmin = nextIsAdmin && !nextDisabled;
    if (wasActiveAdmin && !willBeActiveAdmin) {
      const otherAdmins = await countOtherActiveAdmins(c.env.DB, userId);
      if (otherAdmins === 0) {
        return errorResponse('至少需要保留一名可用管理员');
      }
    }

    const bumpVersion = nextDisabled && !currentDisabled ? 1 : 0;
    const adminChanged = nextIsAdmin !== currentIsAdmin;
    const disabledChanged = nextDisabled !== currentDisabled;
    const displayNameChanged =
      payload.displayName !== undefined && nextDisplayName !== target.display_name;

    if (adminChanged || disabledChanged || displayNameChanged) {
      await c.env.DB.prepare(
        `UPDATE users
         SET display_name = ?,
             is_disabled = ?,
             is_admin = ?,
             session_version = session_version + ?,
             updated_at = CURRENT_TIMESTAMP
         WHERE id = ?
           AND deleted_at IS NULL`
      )
        .bind(
          nextDisplayName,
          nextDisabled ? 1 : 0,
          nextIsAdmin ? 1 : 0,
          bumpVersion,
          userId
        )
        .run();
    }

    if (bumpVersion > 0) {
      await c.env.DB.prepare('DELETE FROM push_subscriptions WHERE user_id = ?')
        .bind(userId)
        .run();
    }
    if (bumpVersion > 0 || adminChanged) {
      runBestEffort(c, kickUserSockets(c.env, userId, 4401));
    }

    return c.json({ ok: true });
  });

  app.post('/api/admin/users/:userId/reset-password', async (c) => {
    const userId = Number(c.req.param('userId'));
    const payload = await parseJsonRequest(c.req.raw);
    const password = String(payload.password || '');
    const passwordError = validateNewPassword(password);
    if (passwordError) {
      return errorResponse(passwordError);
    }

    const hashed = await hashPassword(password);
    const updated = await c.env.DB.prepare(
      `UPDATE users
       SET password_hash = ?,
            password_salt = ?,
            session_version = session_version + 1,
            updated_at = CURRENT_TIMESTAMP
       WHERE id = ?
         AND deleted_at IS NULL`
    )
      .bind(hashed.hash, hashed.salt, userId)
      .run();

    if (!updated.meta?.changes) {
      return errorResponse('用户不存在', 404);
    }

    await c.env.DB.prepare('DELETE FROM push_subscriptions WHERE user_id = ?')
      .bind(userId)
      .run();
    runBestEffort(c, kickUserSockets(c.env, userId, 4401));

    return c.json({ ok: true });
  });

  app.delete('/api/admin/users/:userId', async (c) => {
    const session = c.get('session');
    const userId = Number(c.req.param('userId'));
    if (userId === session.userId) {
      return errorResponse('不能删除当前登录的账号');
    }

    const targetResult = await c.env.DB.prepare(
      `SELECT id, username, is_admin
       FROM users
       WHERE id = ? AND deleted_at IS NULL
       LIMIT 1`
    )
      .bind(userId)
      .all();
    const target = targetResult.results[0];
    if (!target) {
      return errorResponse('用户不存在', 404);
    }
    if (Number(target.is_admin)) {
      const otherAdmins = await countOtherActiveAdmins(c.env.DB, userId);
      if (otherAdmins === 0) {
        return errorResponse('至少需要保留一名可用管理员');
      }
    }

    // Transfer ownership of groups owned by this user to their earliest active member.
    const { results: ownedRows } = await c.env.DB.prepare(
      `SELECT channel_id FROM channel_members WHERE user_id = ? AND role = 'owner'`
    )
      .bind(userId)
      .all();
    const statements = [];
    for (const row of ownedRows) {
      const channelId = Number(row.channel_id);
      const successorResult = await c.env.DB.prepare(
        `SELECT cm.user_id
         FROM channel_members cm
         JOIN users u ON u.id = cm.user_id
         WHERE cm.channel_id = ?
           AND cm.user_id != ?
           AND u.deleted_at IS NULL
           AND u.is_disabled = 0
         ORDER BY CASE cm.role WHEN 'admin' THEN 0 ELSE 1 END, cm.joined_at ASC, cm.user_id ASC
         LIMIT 1`
      )
        .bind(channelId, userId)
        .all();
      const successorId = Number(successorResult.results[0]?.user_id || 0);
      if (successorId > 0) {
        statements.push(
          c.env.DB.prepare('UPDATE channels SET created_by = ? WHERE id = ?').bind(successorId, channelId),
          c.env.DB.prepare(
            `UPDATE channel_members SET role = 'owner' WHERE channel_id = ? AND user_id = ?`
          ).bind(channelId, successorId)
        );
      }
    }

    statements.push(
      c.env.DB.prepare(
        `UPDATE users
         SET deleted_at = CURRENT_TIMESTAMP,
             is_disabled = 1,
             session_version = session_version + 1,
             updated_at = CURRENT_TIMESTAMP
         WHERE id = ?`
      ).bind(userId),
      c.env.DB.prepare('DELETE FROM push_subscriptions WHERE user_id = ?').bind(userId),
      c.env.DB.prepare('DELETE FROM room_reads WHERE user_id = ?').bind(userId),
      c.env.DB.prepare('DELETE FROM user_room_settings WHERE user_id = ?').bind(userId),
      c.env.DB.prepare('DELETE FROM channel_members WHERE user_id = ?').bind(userId)
    );
    await c.env.DB.batch(statements);

    runBestEffort(c, kickUserSockets(c.env, userId, 4401));

    return c.json({ ok: true });
  });

  app.get('/api/admin/messages/search', async (c) => {
    const keyword = String(c.req.query('keyword') || '').trim();
    const channelId = parsePositiveIntQuery(c.req.query('channelId'));
    const userId = parsePositiveIntQuery(c.req.query('userId'));
    const beforeId = parsePositiveIntQuery(c.req.query('before'));
    const kind = c.req.query('kind');
    const limit = sanitizeLimit(c.req.query('limit'), 50, 200);
    const filters = ['m.deleted_at IS NULL', 'c.deleted_at IS NULL'];
    const binds = [];

    if (keyword) {
      filters.push('(m.content LIKE ? OR m.attachment_name LIKE ?)');
      binds.push(`%${keyword}%`, `%${keyword}%`);
    }

    if (channelId !== null) {
      filters.push('c.id = ?');
      binds.push(channelId);
    }

    if (userId !== null) {
      filters.push('u.id = ?');
      binds.push(userId);
    }

    if (kind === 'public' || kind === 'private' || kind === 'dm') {
      filters.push('c.kind = ?');
      binds.push(kind);
    }

    if (beforeId !== null) {
      filters.push('m.id < ?');
      binds.push(beforeId);
    }

    const { results } = await c.env.DB.prepare(
      `SELECT
         m.id,
         m.content,
         m.attachment_name,
         m.created_at,
         c.id AS channel_id,
         c.name AS channel_name,
         c.dm_key AS dm_key,
         c.kind AS channel_kind,
         u.id AS sender_id,
         u.display_name AS sender_display_name,
         u.username AS sender_username
       FROM messages m
        JOIN channels c ON c.id = m.channel_id
        JOIN users u ON u.id = m.sender_id
        WHERE ${filters.join(' AND ')}
        ORDER BY m.id DESC
        LIMIT ?`
    )
      .bind(...binds, limit + 1)
      .all();

    const hasMore = results.length > limit;
    const rows = hasMore ? results.slice(0, limit) : results;
    return c.json({
      messages: rows.map((row) => ({
        id: Number(row.id),
        content: row.content,
        attachmentName: row.attachment_name,
        createdAt: toISO(row.created_at),
        room: {
          id: Number(row.channel_id),
          name: row.channel_kind === 'dm' ? row.dm_key || row.channel_name : row.channel_name,
          kind: row.channel_kind
        },
        sender: {
          id: Number(row.sender_id),
          username: row.sender_username,
          displayName: row.sender_display_name
        }
      })),
      hasMore
    });
  });

  app.delete('/api/admin/messages/:messageId', async (c) => {
    const messageId = Number(c.req.param('messageId'));
    if (!Number.isInteger(messageId) || messageId <= 0) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }

    const { results } = await c.env.DB.prepare(
      `SELECT m.id, m.channel_id, m.attachment_key, m.deleted_at,
              c.kind AS room_kind, c.name AS room_name
       FROM messages m
       JOIN channels c ON c.id = m.channel_id
       WHERE m.id = ?
       LIMIT 1`
    )
      .bind(messageId)
      .all();

    const message = results[0];
    if (!message) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }
    if (message.deleted_at) {
      return c.json({ ok: true, alreadyDeleted: true });
    }

    const channelId = Number(message.channel_id);
    await c.env.DB.batch([
      c.env.DB.prepare(
        `UPDATE messages
         SET deleted_at = CURRENT_TIMESTAMP
         WHERE id = ?
           AND deleted_at IS NULL`
      ).bind(messageId),
      c.env.DB.prepare(
        `INSERT OR REPLACE INTO message_deletions (message_id, channel_id, deleted_at)
         VALUES (?, ?, CURRENT_TIMESTAMP)`
      ).bind(messageId, channelId),
      c.env.DB.prepare(
        `UPDATE channels
         SET last_message_id = (
               SELECT MAX(id)
               FROM messages
               WHERE channel_id = ?
                 AND deleted_at IS NULL
             ),
             updated_at = CURRENT_TIMESTAMP
         WHERE id = ?`
      ).bind(channelId, channelId)
    ]);

    runBestEffort(
      c,
      Promise.allSettled([
        notifyMessageDeleted(
          c.env,
          { id: channelId, kind: message.room_kind, name: message.room_name },
          messageId
        ),
        message.attachment_key
          ? scheduleR2Delete(c.env, [message.attachment_key])
          : Promise.resolve()
      ])
    );

    return c.json({ ok: true });
  });

  app.get('/api/admin/rooms/:kind/:roomId/messages', async (c) => {
    const kind = c.req.param('kind');
    const roomId = Number(c.req.param('roomId'));
    if (!['public', 'private', 'dm'].includes(kind)) {
      return errorResponse('会话类型无效', 400, 'VALIDATION');
    }
    const before = parsePositiveIntQuery(c.req.query('before'));
    const around = parsePositiveIntQuery(c.req.query('around'));
    const limit = sanitizeLimit(c.req.query('limit'), 50, 100);
    const room = await requireAccessibleRoom(c.env.DB, 0, kind, roomId, true);
    if (!room) {
      return errorResponse('会话不存在', 404);
    }

    if (around !== null) {
      const context = await getMessageContext(c.env.DB, {
        roomId,
        messageId: around,
        limit: Math.min(50, Math.max(5, Math.floor(limit / 2)))
      });
      if (!context) {
        return errorResponse('消息不存在或已删除', 404, 'NOT_FOUND');
      }
      return c.json({ room, messages: context.messages, ...context });
    }

    const { messages, hasMore } = await listMessagesPage(c.env.DB, {
      roomId,
      before,
      limit
    });
    return c.json({ room, messages, hasMore });
  });
}
