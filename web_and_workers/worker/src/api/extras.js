import { getChannelMembership, hydrateMessageQuotes, mapMessage, requireAccessibleRoom } from '../db.js';
import { broadcastRoomPacket, notifyUsersEvent } from '../notifications.js';
import { errorResponse, parseJsonRequest, runBestEffort } from '../utils.js';

export const MESSAGE_EDIT_WINDOW_SECONDS = 15 * 60;

export function evaluateEditPermission({ isSelf, isPrivileged, ageSeconds }) {
  if (isPrivileged) {
    return { allowed: true };
  }
  if (!isSelf) {
    return {
      allowed: false,
      status: 403,
      code: 'FORBIDDEN',
      message: '只能编辑自己的消息'
    };
  }
  if (Number(ageSeconds) > MESSAGE_EDIT_WINDOW_SECONDS) {
    return {
      allowed: false,
      status: 403,
      code: 'EDIT_EXPIRED',
      message: '发送超过 15 分钟的消息不能编辑'
    };
  }
  return { allowed: true };
}

export async function recordAdminAction(
  env,
  { actorId, action, targetType = '', targetId = '', detail = {} }
) {
  await env.DB.prepare(
    `INSERT INTO admin_audit_logs (actor_id, action, target_type, target_id, detail_json)
     VALUES (?, ?, ?, ?, ?)`
  )
    .bind(
      Number(actorId) || null,
      String(action).slice(0, 120),
      String(targetType).slice(0, 40),
      String(targetId).slice(0, 80),
      JSON.stringify(detail).slice(0, 2000)
    )
    .run();
}

async function collectBackupPayload(db) {
  const [users, channels, members, messages, settings] = await Promise.all([
    db
      .prepare(
        `SELECT id, username, display_name, is_admin, is_disabled, created_at, deleted_at FROM users`
      )
      .all(),
    db
      .prepare(
        `SELECT id, name, description, kind, dm_key, created_by, created_at, deleted_at FROM channels`
      )
      .all(),
    db
      .prepare(`SELECT channel_id, user_id, role, joined_at FROM channel_members`)
      .all(),
    db
      .prepare(
        `SELECT id, channel_id, sender_id, content, attachment_key, attachment_name, quote_json, created_at, edited_at, deleted_at FROM messages ORDER BY id ASC LIMIT 50000`
      )
      .all(),
    db.prepare(`SELECT setting_key, setting_value FROM site_settings`).all()
  ]);
  return {
    exportedAt: new Date().toISOString(),
    format: 'bilinchat-export-v1',
    users: users.results || [],
    channels: channels.results || [],
    channelMembers: members.results || [],
    messages: messages.results || [],
    siteSettings: settings.results || []
  };
}

export function registerExtrasRoutes(app) {
  // 消息编辑：本人 15 分钟内可编辑；管理员/群主可编辑任意消息。
  app.patch('/api/messages/:messageId', async (c) => {
    const session = c.get('session');
    const messageId = Number(c.req.param('messageId'));
    if (!Number.isInteger(messageId) || messageId <= 0) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }
    const payload = await parseJsonRequest(c.req.raw);
    const content = typeof payload.content === 'string' ? payload.content.trim() : '';
    const maxLen = 4000;
    if (!content) {
      return errorResponse('消息内容不能为空', 400, 'VALIDATION');
    }
    if (content.length > maxLen) {
      return errorResponse('消息内容过长', 400, 'VALIDATION');
    }

    const { results } = await c.env.DB.prepare(
      `SELECT m.id, m.channel_id, m.sender_id, m.deleted_at, m.attachment_key,
              c.kind AS room_kind, c.name AS room_name, c.deleted_at AS channel_deleted_at,
              CAST((julianday('now') - julianday(m.created_at)) * 86400 AS INTEGER) AS age_seconds
       FROM messages m
       JOIN channels c ON c.id = m.channel_id
       WHERE m.id = ?
       LIMIT 1`
    )
      .bind(messageId)
      .all();
    const row = results?.[0];
    if (!row || row.deleted_at || row.channel_deleted_at) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }
    const channelId = Number(row.channel_id);
    const room = await requireAccessibleRoom(
      c.env.DB,
      session.userId,
      row.room_kind,
      channelId,
      session.isAdmin
    );
    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    const permission = evaluateEditPermission({
      isSelf: Number(row.sender_id) === Number(session.userId),
      isPrivileged:
        Boolean(session.isAdmin) || (membership && membership.role === 'owner'),
      ageSeconds: Number(row.age_seconds)
    });
    if (!permission.allowed) {
      return errorResponse(permission.message, permission.status, permission.code);
    }

    await c.env.DB.prepare(
      `UPDATE messages SET content = ?, edited_at = CURRENT_TIMESTAMP WHERE id = ?`
    )
      .bind(content, messageId)
      .run();

    const updatedRows = await c.env.DB.prepare(
      `SELECT id, channel_id, content, attachment_key, attachment_name, attachment_type, attachment_size, attachment_width, attachment_height, client_msg_id, mention_all, quote_json, created_at, edited_at,
              (SELECT u.id FROM users u WHERE u.id = m.sender_id) AS sender_id,
              (SELECT u.username FROM users u WHERE u.id = m.sender_id) AS sender_username,
              (SELECT u.display_name FROM users u WHERE u.id = m.sender_id) AS sender_display_name,
              (SELECT u.avatar_key FROM users u WHERE u.id = m.sender_id) AS sender_avatar_key,
              (SELECT cm.nickname FROM channel_members cm WHERE cm.channel_id = m.channel_id AND cm.user_id = m.sender_id) AS sender_nickname,
              (SELECT cm.title FROM channel_members cm WHERE cm.channel_id = m.channel_id AND cm.user_id = m.sender_id) AS sender_title,
              (SELECT cm.exp FROM channel_members cm WHERE cm.channel_id = m.channel_id AND cm.user_id = m.sender_id) AS sender_exp
       FROM messages m WHERE id = ? LIMIT 1`
    )
      .bind(messageId)
      .all();
    const [message] = updatedRows.results?.[0]
      ? await hydrateMessageQuotes(c.env.DB, [mapMessage(updatedRows.results[0])])
      : [null];
    const roomRef = { id: channelId, kind: row.room_kind };
    const packet = { type: 'message_edited', room: roomRef, message };
    runBestEffort(
      c,
      Promise.allSettled([
        broadcastRoomPacket(c.env, roomRef, packet),
        c.env.DB.prepare('SELECT user_id FROM channel_members WHERE channel_id = ?')
          .bind(channelId)
          .all()
          .then((res) =>
            notifyUsersEvent(
              c.env,
              (res.results || []).map((r) => Number(r.user_id)),
              'message_edited',
              { room: roomRef, message }
            )
          )
      ])
    );
    return c.json({ message });
  });

  app.get('/api/admin/audit-logs', async (c) => {
    const limit = Math.max(1, Math.min(200, Number(c.req.query('limit')) || 50));
    const { results } = await c.env.DB.prepare(
      `SELECT a.id, a.actor_id, u.display_name AS actor_name, a.action, a.target_type, a.target_id, a.detail_json, a.created_at
       FROM admin_audit_logs a
       LEFT JOIN users u ON u.id = a.actor_id
       ORDER BY a.id DESC
       LIMIT ?`
    )
      .bind(limit)
      .all();
    return c.json({ logs: results || [] });
  });

  app.get('/api/admin/export', async (c) => {
    const payload = await collectBackupPayload(c.env.DB);
    return c.json(payload);
  });

  app.get('/api/admin/backups', async (c) => {
    if (!c.env.FILES) {
      return errorResponse('R2 存储未绑定', 503, 'R2_NOT_BOUND');
    }
    const listed = await c.env.FILES.list({ prefix: 'backups/', limit: 50 });
    const items = (listed.objects || [])
      .map((obj) => ({
        key: obj.key,
        size: obj.size,
        uploadedAt: obj.uploaded
      }))
      .sort((a, b) => String(b.key).localeCompare(String(a.key)));
    return c.json({ backups: items });
  });

  app.post('/api/admin/backup', async (c) => {
    if (!c.env.FILES) {
      return errorResponse('R2 存储未绑定', 503, 'R2_NOT_BOUND');
    }
    const payload = await collectBackupPayload(c.env.DB);
    const stamp = payload.exportedAt.replace(/[:.]/g, '-');
    const key = `backups/bilinchat-${stamp}.json`;
    await c.env.FILES.put(key, JSON.stringify(payload), {
      httpMetadata: { contentType: 'application/json' }
    });
    runBestEffort(
      c,
      recordAdminAction(c.env, {
        actorId: c.get('session')?.userId,
        action: 'backup.create',
        targetType: 'r2',
        targetId: key
      })
    );
    return c.json({ ok: true, key }, 201);
  });

  app.get('/api/admin/metrics', async (c) => {
    const [users, channels, messages, calls, audits] = await Promise.all([
      c.env.DB.prepare(`SELECT COUNT(*) AS n FROM users WHERE deleted_at IS NULL`).first(),
      c.env.DB.prepare(`SELECT COUNT(*) AS n FROM channels WHERE deleted_at IS NULL`).first(),
      c.env.DB.prepare(`SELECT COUNT(*) AS n FROM messages WHERE deleted_at IS NULL`).first(),
      c.env.DB.prepare(`SELECT COUNT(*) AS n FROM room_calls WHERE status = 'active'`).first(),
      c.env.DB.prepare(`SELECT COUNT(*) AS n FROM admin_audit_logs`).first()
    ]);
    return c.json({
      users: Number(users?.n || 0),
      channels: Number(channels?.n || 0),
      messages: Number(messages?.n || 0),
      activeCalls: Number(calls?.n || 0),
      auditLogs: Number(audits?.n || 0)
    });
  });
}

export function auditMiddleware() {
  return async (c, next) => {
    await next();
    const method = c.req.method.toUpperCase();
    if (method === 'GET' || method === 'HEAD' || method === 'OPTIONS') {
      return;
    }
    if (c.res.status >= 400) {
      return;
    }
    const session = c.get('session');
    if (!session?.isAdmin) {
      return;
    }
    const path = new URL(c.req.url).pathname;
    const parts = path.split('/').filter(Boolean);
    const targetType = parts[2] || '';
    const targetId = parts[3] || '';
    runBestEffort(
      c,
      recordAdminAction(c.env, {
        actorId: session.userId,
        action: `${method} ${path}`,
        targetType,
        targetId
      })
    );
  };
}
