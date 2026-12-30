import {
  getChannelMembership,
  getRuntimeConfig,
  listMessagesPage,
  requireAccessibleRoom
} from '../db.js';
import { scheduleR2Delete } from '../files.js';
import { notifyMessageDeleted } from '../notifications.js';
import { evaluateRecallPermission } from '../recall-policy.js';
import { getRoomSettings } from '../room-settings.js';
import {
  errorResponse,
  parseJsonRequest,
  pickAttachment,
  runBestEffort,
  sanitizeLimit
} from '../utils.js';

const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';
const VERIFIED_USER_ID_HEADER = 'x-bilinchat-verified-user-id';
const VERIFIED_IS_ADMIN_HEADER = 'x-bilinchat-verified-is-admin';
const VERIFIED_AT_HEADER = 'x-bilinchat-verified-at';
const VERIFIED_TOKEN_HASH_HEADER = 'x-bilinchat-verified-token-hash';
const VERIFIED_SESSION_VERSION_HEADER = 'x-bilinchat-verified-session-version';

export function registerMessageRoutes(app) {
  app.get('/api/messages', async (c) => {
    const session = c.get('session');
    const kind = c.req.query('kind');
    const roomId = Number(c.req.query('roomId'));
    const before = c.req.query('before');
    const limit = sanitizeLimit(c.req.query('limit'));

    if (!['public', 'private', 'dm'].includes(kind) || !Number.isFinite(roomId)) {
      return errorResponse('参数无效');
    }

    const room = await requireAccessibleRoom(
      c.env.DB,
      session.userId,
      kind,
      roomId,
      session.isAdmin
    );

    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }

    const [settings, runtimeConfig] = await Promise.all([
      getRoomSettings(c.env.DB, session.userId, roomId),
      getRuntimeConfig(c.env.DB)
    ]);
    const rawRetentionDays = Number(runtimeConfig.messageRetentionDays || 7);
    const retentionDays = Math.max(1, Number.isFinite(rawRetentionDays) ? rawRetentionDays : 7);
    const retentionCutoff = new Date(Date.now() - retentionDays * 86400000).toISOString();
    const { messages, hasMore } = await listMessagesPage(c.env.DB, {
      roomId,
      before,
      limit,
      clearedBeforeMessageId: settings.clearedBeforeMessageId
    });
    return c.json({
      room: {
        id: Number(room.id),
        kind: room.kind,
        name: room.name,
        description: room.description,
        announcement: room.announcement || '',
        announcementUpdatedAt: room.announcement_updated_at || null
      },
      settings,
      hasMore,
      messages,
      retentionCutoff,
      serverTime: new Date().toISOString()
    });
  });

  app.post('/api/messages', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);
    const kind = String(payload.kind || '').trim();
    const channelId = Number(payload.channelId);

    if (!['public', 'private', 'dm'].includes(kind) || !Number.isInteger(channelId) || channelId <= 0) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }

    let clientMsgId = null;
    if (payload.clientMsgId !== undefined && payload.clientMsgId !== null) {
      if (typeof payload.clientMsgId !== 'string') {
        return errorResponse('clientMsgId 参数无效', 400, 'VALIDATION');
      }
      const trimmed = payload.clientMsgId.trim();
      if (trimmed.length > 64) {
        return errorResponse('clientMsgId 不能超过 64 个字符', 400, 'VALIDATION');
      }
      if (trimmed) {
        clientMsgId = trimmed;
      }
    }

    const [settings, room, membership] = await Promise.all([
      getRuntimeConfig(c.env.DB),
      requireAccessibleRoom(
        c.env.DB,
        session.userId,
        kind,
        channelId,
        session.isAdmin
      ),
      getChannelMembership(c.env.DB, channelId, session.userId)
    ]);
    const maxLength = Number(settings.maxMessageLength || 4000);
    const content =
      payload.content === undefined || payload.content === null
        ? ''
        : String(payload.content).trim();
    if (Number.isFinite(maxLength) && maxLength > 0 && content.length > maxLength) {
      return errorResponse(`消息内容不能超过 ${maxLength} 字`, 400, 'CONTENT_TOO_LONG');
    }

    const attachment = pickAttachment(payload.attachment);
    if (payload.attachment !== undefined && payload.attachment !== null && !attachment) {
      return errorResponse('附件参数无效', 400, 'VALIDATION');
    }

    const quote =
      payload.quote && typeof payload.quote === 'object' ? payload.quote : null;

    if (!content && !attachment && !quote) {
      return errorResponse('消息内容不能为空', 400, 'VALIDATION');
    }

    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }

    if (!membership && !(session.isAdmin && room.kind === 'public')) {
      return errorResponse('你不在该会话中，无法发送消息', 403, 'FORBIDDEN');
    }

    const mentionUserIds = Array.isArray(payload.mentionUserIds)
      ? payload.mentionUserIds.map((value) => Number(value)).filter((value) => Number.isInteger(value) && value > 0)
      : [];

    const stub = c.env.CHANNEL_ROOM.get(
      c.env.CHANNEL_ROOM.idFromName(`${kind}:${channelId}`)
    );
    const headers = new Headers({
      'content-type': 'application/json',
      [INTERNAL_AUTH_HEADER]: 'worker-verified',
      [VERIFIED_USER_ID_HEADER]: String(session.userId),
      [VERIFIED_IS_ADMIN_HEADER]: session.isAdmin ? '1' : '0',
      [VERIFIED_AT_HEADER]: String(Date.now()),
      [VERIFIED_TOKEN_HASH_HEADER]: String(session.tokenHash || ''),
      [VERIFIED_SESSION_VERSION_HEADER]: String(Number(session.sessionVersion || 0))
    });

    let response;
    let result;
    try {
      response = await stub.fetch('https://room/send', {
        method: 'POST',
        headers,
        body: JSON.stringify({
          kind,
          channelId,
          maxLengthHint: maxLength,
          payload: {
            content,
            attachment,
            quote,
            clientMsgId,
            mentionAll: Boolean(payload.mentionAll),
            mentionUserIds
          }
        })
      });
      result = await response.json().catch(() => null);
    } catch (error) {
      console.error('room send dispatch failed', error);
      return errorResponse('发送失败，请稍后再试', 500, 'INTERNAL');
    }

    if (!response.ok || !result?.ok) {
      const status =
        Number.isInteger(response.status) && response.status >= 400
          ? response.status
          : 500;
      return errorResponse(
        result?.error || '发送失败，请稍后再试',
        status,
        result?.code
      );
    }

    const deduped = Boolean(result.deduped);
    return c.json(
      { message: result.message, deduped },
      deduped ? 200 : 201
    );
  });

  // 撤回消息：普通成员仅可在发送后 2 分钟内撤回自己的消息；
  // 群主 / 管理员可随时撤回任意成员的消息。
  app.delete('/api/messages/:messageId', async (c) => {
    const session = c.get('session');
    const messageId = Number(c.req.param('messageId'));
    if (!Number.isInteger(messageId) || messageId <= 0) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }

    const { results } = await c.env.DB.prepare(
      `SELECT m.id, m.channel_id, m.sender_id, m.attachment_key, m.deleted_at,
              c.kind AS room_kind, c.name AS room_name, c.deleted_at AS channel_deleted_at,
              CAST((julianday('now') - julianday(m.created_at)) * 86400 AS INTEGER) AS age_seconds
       FROM messages m
       JOIN channels c ON c.id = m.channel_id
       WHERE m.id = ?
       LIMIT 1`
    )
      .bind(messageId)
      .all();

    const message = results[0];
    if (!message || message.channel_deleted_at) {
      return errorResponse('消息不存在', 404, 'NOT_FOUND');
    }

    const channelId = Number(message.channel_id);
    const room = await requireAccessibleRoom(
      c.env.DB,
      session.userId,
      message.room_kind,
      channelId,
      session.isAdmin
    );
    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }

    if (message.deleted_at) {
      return c.json({ ok: true, alreadyDeleted: true });
    }

    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    const isSelf = Number(message.sender_id) === Number(session.userId);
    const isPrivileged =
      Boolean(session.isAdmin) || (membership && membership.role === 'owner');
    const permission = evaluateRecallPermission({
      isSelf,
      isPrivileged,
      ageSeconds: Number(message.age_seconds)
    });
    if (!permission.allowed) {
      return errorResponse(permission.message, permission.status, permission.code);
    }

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

    return c.json({
      ok: true,
      messageId,
      recalledBy: permission.recalledBy
    });
  });
}
