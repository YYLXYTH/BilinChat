import {
  getChannelById,
  getChannelMembership,
  hydrateMessageQuotes,
  listChannelMembers,
  mapMessage,
  requireAccessibleRoom,
  searchMessagesForUser,
  getMessageContext
} from '../db.js';
import { kickRoomSockets, notifyRoomRemoved, notifyRoomsChanged, notifyUsersEvent } from '../notifications.js';
import {
  MAX_ANNOUNCEMENT_LENGTH,
  MAX_GROUP_TITLE_LENGTH,
  MAX_NICKNAME_LENGTH,
  MAX_REMARK_LENGTH,
  NOTIFY_MODES,
  getRoomSettings,
  upsertRoomSettings
} from '../room-settings.js';
import {
  errorResponse,
  parseJsonRequest,
  publicFileUrl,
  runBestEffort,
  sanitizeLimit,
  toISO
} from '../utils.js';

function escapeLike(value) {
  return String(value).replace(/[\\%_]/g, (ch) => `\\${ch}`);
}

function positiveInt(value) {
  const numeric = Number(value);
  return Number.isInteger(numeric) && numeric > 0 ? numeric : null;
}

async function listRoomMemberIds(db, channelId) {
  const { results } = await db
    .prepare('SELECT user_id FROM channel_members WHERE channel_id = ?')
    .bind(Number(channelId))
    .all();
  return results.map((row) => Number(row.user_id));
}

async function findMemberView(db, channelId, userId) {
  const members = await listChannelMembers(db, channelId);
  return members.find((member) => member.id === Number(userId)) || null;
}

async function listChannelAnnouncements(db, channelId) {
  const { results } = await db
    .prepare(
      `SELECT id, channel_id, content, created_by, creator_name, created_at
       FROM channel_announcements
       WHERE channel_id = ?
       ORDER BY id DESC
       LIMIT 100`
    )
    .bind(Number(channelId))
    .all();
  return (results || []).map((row) => ({
    id: Number(row.id),
    channelId: Number(row.channel_id),
    content: row.content || '',
    createdBy: Number(row.created_by),
    creatorName: row.creator_name || '',
    createdAt: toISO(row.created_at)
  }));
}

async function canPublishAnnouncement(db, channelId, userId, isAdmin) {
  if (isAdmin) return true;
  const membership = await getChannelMembership(db, channelId, userId);
  return ['owner', 'admin'].includes(membership?.role || '');
}

async function syncLatestAnnouncementColumn(db, channelId, userId) {
  const items = await listChannelAnnouncements(db, channelId);
  const latest = items[0];
  await db
    .prepare(
      `UPDATE channels
       SET announcement = ?, announcement_updated_at = ?, announcement_updated_by = ?
       WHERE id = ?`
    )
    .bind(
      latest?.content || '',
      latest?.createdAt ? String(latest.createdAt).slice(0, 19).replace('T', ' ') : null,
      latest ? Number(latest.createdBy) : Number(userId),
      Number(channelId)
    )
    .run();
  return items;
}

export function registerRoomExtrasRoutes(app) {
  app.get('/api/channels/:channelId/announcements', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    if (!Number.isInteger(channelId) || channelId <= 0) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!membership) {
      return errorResponse('你不在该会话中', 403, 'FORBIDDEN');
    }
    const items = await listChannelAnnouncements(c.env.DB, channelId);
    return c.json({ items });
  });

  app.post('/api/channels/:channelId/announcements', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    if (!Number.isInteger(channelId) || channelId <= 0) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel || !['public', 'private'].includes(channel.kind)) {
      return errorResponse('只有群组可以发布群公告', 400, 'VALIDATION');
    }
    if (!(await canPublishAnnouncement(c.env.DB, channelId, session.userId, session.isAdmin))) {
      return errorResponse('只有群主或管理员可以发布群公告', 403, 'FORBIDDEN');
    }
    const payload = await parseJsonRequest(c.req.raw);
    const content = String(payload.content ?? '').trim();
    if (!content) return errorResponse('公告内容不能为空');
    if (content.length > MAX_ANNOUNCEMENT_LENGTH) {
      return errorResponse(`单条群公告不能超过 ${MAX_ANNOUNCEMENT_LENGTH} 字`);
    }
    const userRow = await c.env.DB
      .prepare('SELECT display_name FROM users WHERE id = ? LIMIT 1')
      .bind(Number(session.userId))
      .all();
    const creatorName = userRow.results?.[0]?.display_name || '管理员';
    await c.env.DB
      .prepare(
        `INSERT INTO channel_announcements (channel_id, content, created_by, creator_name)
         VALUES (?, ?, ?, ?)`
      )
      .bind(channelId, content, Number(session.userId), creatorName)
      .run();
    const items = await syncLatestAnnouncementColumn(c.env.DB, channelId, session.userId);
    const memberIds = await listRoomMemberIds(c.env.DB, channelId);
    runBestEffort(c, notifyRoomsChanged(c.env, memberIds));
    return c.json({ ok: true, items }, 201);
  });

  app.delete('/api/channels/:channelId/announcements/:announcementId', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const announcementId = Number(c.req.param('announcementId'));
    if (!(await canPublishAnnouncement(c.env.DB, channelId, session.userId, session.isAdmin))) {
      return errorResponse('只有群主或管理员可以删除群公告', 403, 'FORBIDDEN');
    }
    await c.env.DB
      .prepare('DELETE FROM channel_announcements WHERE id = ? AND channel_id = ?')
      .bind(announcementId, channelId)
      .run();
    const items = await syncLatestAnnouncementColumn(c.env.DB, channelId, session.userId);
    const memberIds = await listRoomMemberIds(c.env.DB, channelId);
    runBestEffort(c, notifyRoomsChanged(c.env, memberIds));
    return c.json({ ok: true, items });
  });
  app.patch('/api/channels/:channelId/preferences', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const payload = await parseJsonRequest(c.req.raw);
    if (!Number.isInteger(channelId) || channelId <= 0) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!membership) {
      return errorResponse('你不在该会话中', 403, 'FORBIDDEN');
    }

    if (payload.notifyMode !== undefined && !NOTIFY_MODES.includes(payload.notifyMode)) {
      return errorResponse('消息提醒方式无效');
    }
    if (
      payload.remark !== undefined &&
      String(payload.remark ?? '').trim().length > MAX_REMARK_LENGTH
    ) {
      return errorResponse(`备注不能超过 ${MAX_REMARK_LENGTH} 字`);
    }

    const settings = await upsertRoomSettings(c.env.DB, session.userId, channelId, {
      remark: payload.remark,
      isPinned: payload.isPinned,
      notifyMode: payload.notifyMode
    });
    runBestEffort(
      c,
      notifyUsersEvent(c.env, [session.userId], 'preferences_changed', {
        channelId,
        settings
      })
    );
    return c.json({ ok: true, settings });
  });

  app.post('/api/channels/:channelId/clear-history', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    if (!Number.isInteger(channelId) || channelId <= 0) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!membership) {
      return errorResponse('你不在该会话中', 403, 'FORBIDDEN');
    }

    const maxResult = await c.env.DB.prepare(
      'SELECT COALESCE(MAX(id), 0) AS max_id FROM messages WHERE channel_id = ?'
    )
      .bind(channelId)
      .all();
    const maxId = Number(maxResult.results[0]?.max_id || 0);

    await c.env.DB.batch([
      c.env.DB.prepare(
        `INSERT INTO user_room_settings (
           user_id, channel_id, remark, is_pinned, notify_mode, cleared_before_message_id, updated_at
         ) VALUES (?, ?, '', 0, 'all', ?, CURRENT_TIMESTAMP)
         ON CONFLICT(user_id, channel_id) DO UPDATE
         SET cleared_before_message_id = MAX(user_room_settings.cleared_before_message_id, excluded.cleared_before_message_id),
             updated_at = CURRENT_TIMESTAMP`
      ).bind(session.userId, channelId, maxId),
      c.env.DB.prepare(
        `INSERT INTO room_reads (user_id, channel_id, last_read_message_id, updated_at)
         VALUES (?, ?, ?, CURRENT_TIMESTAMP)
         ON CONFLICT(user_id, channel_id) DO UPDATE
         SET last_read_message_id = MAX(room_reads.last_read_message_id, excluded.last_read_message_id),
             updated_at = CURRENT_TIMESTAMP`
      ).bind(session.userId, channelId, maxId)
    ]);

    const settings = await getRoomSettings(c.env.DB, session.userId, channelId);
    runBestEffort(
      c,
      Promise.allSettled([
        notifyUsersEvent(c.env, [session.userId], 'preferences_changed', { channelId, settings }),
        notifyUsersEvent(c.env, [session.userId], 'reads_updated', {
          reads: [{ channelId, lastReadMessageId: maxId, updatedAt: new Date().toISOString() }]
        })
      ])
    );
    return c.json({ ok: true, clearedBeforeMessageId: settings.clearedBeforeMessageId, settings });
  });

  app.patch('/api/channels/:channelId/my-membership', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const payload = await parseJsonRequest(c.req.raw);
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel || channel.kind === 'dm') {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!membership) {
      return errorResponse('你不在该群组中', 403, 'FORBIDDEN');
    }

    const updates = [];
    const binds = [];
    if (payload.nickname !== undefined) {
      const nickname = String(payload.nickname ?? '').trim();
      if (nickname.length > MAX_NICKNAME_LENGTH) {
        return errorResponse(`本群昵称不能超过 ${MAX_NICKNAME_LENGTH} 字`);
      }
      updates.push('nickname = ?');
      binds.push(nickname);
    }
    if (payload.title !== undefined) {
      const title = String(payload.title ?? '').trim();
      if (title.length > MAX_GROUP_TITLE_LENGTH) {
        return errorResponse(`群头衔不能超过 ${MAX_GROUP_TITLE_LENGTH} 字`);
      }
      updates.push('title = ?');
      binds.push(title);
    }
    if (!updates.length) {
      return errorResponse('没有需要修改的内容');
    }

    await c.env.DB.prepare(
      `UPDATE channel_members SET ${updates.join(', ')} WHERE channel_id = ? AND user_id = ?`
    )
      .bind(...binds, channelId, session.userId)
      .run();

    const member = await findMemberView(c.env.DB, channelId, session.userId);
    runBestEffort(c, notifyRoomsChanged(c.env, await listRoomMemberIds(c.env.DB, channelId)));
    return c.json({ ok: true, member });
  });

  app.patch('/api/channels/:channelId/members/:userId/title', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const targetUserId = Number(c.req.param('userId'));
    const payload = await parseJsonRequest(c.req.raw);
    const title = String(payload.title ?? '').trim();
    if (title.length > MAX_GROUP_TITLE_LENGTH) {
      return errorResponse(`群头衔不能超过 ${MAX_GROUP_TITLE_LENGTH} 字`);
    }

    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel || channel.kind === 'dm') {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const actorMembership = await getChannelMembership(c.env.DB, channelId, session.userId);
    const targetMembership = await getChannelMembership(c.env.DB, channelId, targetUserId);
    if (!targetMembership) {
      return errorResponse('成员不存在', 404, 'NOT_FOUND');
    }
    const isSelf = targetUserId === session.userId;
    const isModerator =
      session.isAdmin || ['owner', 'admin'].includes(actorMembership?.role || '');
    if (!isSelf && !isModerator) {
      return errorResponse('只有本人或群主可以设置该成员群头衔', 403, 'FORBIDDEN');
    }

    await c.env.DB.prepare(
      'UPDATE channel_members SET title = ? WHERE channel_id = ? AND user_id = ?'
    )
      .bind(title, channelId, targetUserId)
      .run();

    const member = await findMemberView(c.env.DB, channelId, targetUserId);
    runBestEffort(c, notifyRoomsChanged(c.env, await listRoomMemberIds(c.env.DB, channelId)));
    return c.json({ ok: true, member });
  });

  app.post('/api/channels/:channelId/leave', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel || channel.kind === 'dm') {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!membership) {
      return errorResponse('你不在该群组中', 403, 'FORBIDDEN');
    }
    if (membership.role === 'owner' && !session.isAdmin) {
      return errorResponse('群主不能直接退出群聊，请先转让群主或解散群聊');
    }

    await c.env.DB.batch([
      c.env.DB.prepare('DELETE FROM channel_members WHERE channel_id = ? AND user_id = ?').bind(channelId, session.userId),
      c.env.DB.prepare('DELETE FROM room_reads WHERE channel_id = ? AND user_id = ?').bind(channelId, session.userId),
      c.env.DB.prepare('DELETE FROM user_room_settings WHERE channel_id = ? AND user_id = ?').bind(channelId, session.userId)
    ]);

    const remainingIds = await listRoomMemberIds(c.env.DB, channelId);
    runBestEffort(
      c,
      Promise.allSettled([
        notifyRoomRemoved(c.env, [session.userId], channel),
        kickRoomSockets(c.env, channel, { userId: session.userId, code: 4403 }),
        notifyRoomsChanged(c.env, remainingIds)
      ])
    );
    return c.json({ ok: true });
  });

  app.post('/api/channels/:channelId/transfer-owner', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const payload = await parseJsonRequest(c.req.raw);
    const targetUserId = Number(payload.userId);
    if (!Number.isInteger(targetUserId) || targetUserId <= 0) {
      return errorResponse('请选择要转让的成员', 400, 'VALIDATION');
    }

    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel || channel.kind === 'dm') {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const actorMembership = await getChannelMembership(c.env.DB, channelId, session.userId);
    if (!session.isAdmin && actorMembership?.role !== 'owner') {
      return errorResponse('只有群主可以转让群主身份', 403, 'FORBIDDEN');
    }
    const targetMembership = await getChannelMembership(c.env.DB, channelId, targetUserId);
    if (!targetMembership) {
      return errorResponse('目标成员不在该群组中', 404, 'NOT_FOUND');
    }
    if (targetUserId === Number(actorMembership?.user_id || session.userId)) {
      return errorResponse('你已经是群主');
    }

    const statements = [];
    if (actorMembership) {
      statements.push(
        c.env.DB.prepare(
          `UPDATE channel_members SET role = 'member' WHERE channel_id = ? AND user_id = ?`
        ).bind(channelId, session.userId)
      );
    }
    statements.push(
      c.env.DB.prepare(
        `UPDATE channel_members SET role = 'owner' WHERE channel_id = ? AND user_id = ?`
      ).bind(channelId, targetUserId),
      c.env.DB.prepare(
        `UPDATE channels SET created_by = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?`
      ).bind(targetUserId, channelId)
    );
    await c.env.DB.batch(statements);

    runBestEffort(c, notifyRoomsChanged(c.env, await listRoomMemberIds(c.env.DB, channelId)));
    return c.json({ ok: true, members: await listChannelMembers(c.env.DB, channelId) });
  });

  app.get('/api/channels/:channelId/files', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const kind = String(c.req.query('kind') || 'all');
    const keyword = String(c.req.query('keyword') || '').trim().slice(0, 100);
    const before = positiveInt(c.req.query('before'));
    const limit = sanitizeLimit(c.req.query('limit'), 30, 100);

    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const room = await requireAccessibleRoom(c.env.DB, session.userId, channel.kind, channelId, session.isAdmin);
    if (!room) {
      return errorResponse('无权查看该会话文件', 403, 'FORBIDDEN');
    }
    const settings = await getRoomSettings(c.env.DB, session.userId, channelId);

    const filters = [
      'm.channel_id = ?',
      'm.deleted_at IS NULL',
      'm.attachment_key IS NOT NULL',
      'm.id > ?'
    ];
    const binds = [channelId, settings.clearedBeforeMessageId];
    if (kind === 'image') {
      filters.push("m.attachment_type LIKE 'image/%'");
    } else if (kind === 'video') {
      filters.push("m.attachment_type LIKE 'video/%'");
    } else if (kind === 'file') {
      filters.push("(m.attachment_type IS NULL OR (m.attachment_type NOT LIKE 'image/%' AND m.attachment_type NOT LIKE 'video/%'))");
    }
    if (keyword) {
      filters.push("m.attachment_name LIKE ? ESCAPE '\\'");
      binds.push(`%${escapeLike(keyword)}%`);
    }
    if (before) {
      filters.push('m.id < ?');
      binds.push(before);
    }

    const { results } = await c.env.DB.prepare(
      `SELECT m.id, m.channel_id, m.attachment_key, m.attachment_name, m.attachment_type,
              m.attachment_size, m.attachment_width, m.attachment_height, m.created_at,
              u.id AS sender_id, u.display_name AS sender_display_name, u.username AS sender_username
       FROM messages m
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
      files: rows.map((row) => ({
        messageId: Number(row.id),
        key: row.attachment_key,
        name: row.attachment_name || 'file',
        type: row.attachment_type || 'application/octet-stream',
        size: Number(row.attachment_size || 0),
        width: row.attachment_width ? Number(row.attachment_width) : null,
        height: row.attachment_height ? Number(row.attachment_height) : null,
        url: publicFileUrl(row.attachment_key),
        createdAt: toISO(row.created_at),
        sender: {
          id: Number(row.sender_id),
          username: row.sender_username,
          displayName: row.sender_display_name
        }
      })),
      hasMore
    });
  });

  app.get('/api/channels/:channelId/essences', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const limit = sanitizeLimit(c.req.query('limit'), 50, 100);
    const before = positiveInt(c.req.query('before'));
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const room = await requireAccessibleRoom(c.env.DB, session.userId, channel.kind, channelId, session.isAdmin);
    if (!room) {
      return errorResponse('无权查看群精华', 403, 'FORBIDDEN');
    }

    const filters = ['m.channel_id = ?', 'm.deleted_at IS NULL'];
    const binds = [channelId];
    if (before) {
      filters.push('m.id < ?');
      binds.push(before);
    }

    const { results } = await c.env.DB.prepare(
      `SELECT m.id, m.channel_id, m.content, m.attachment_key, m.attachment_name, m.attachment_type,
              m.attachment_size, m.attachment_width, m.attachment_height, m.client_msg_id, m.mention_all,
              m.quote_json, m.created_at, me.created_at AS essence_created_at,
              u.id AS sender_id, u.username AS sender_username, u.display_name AS sender_display_name,
              u.avatar_key AS sender_avatar_key, cm_msg.nickname AS sender_nickname,
              cm_msg.title AS sender_title, cm_msg.exp AS sender_exp
       FROM message_essences me
       JOIN messages m ON m.id = me.message_id
       JOIN users u ON u.id = m.sender_id
       LEFT JOIN channel_members cm_msg ON cm_msg.channel_id = m.channel_id AND cm_msg.user_id = m.sender_id
       WHERE ${filters.join(' AND ')}
       ORDER BY m.id DESC
       LIMIT ?`
    )
      .bind(...binds, limit + 1)
      .all();

    const hasMore = results.length > limit;
    const rows = hasMore ? results.slice(0, limit) : results;
    const hydrated = await hydrateMessageQuotes(
      c.env.DB,
      rows.map((row) => mapMessage({ ...row, is_essence: 1 }))
    );
    return c.json({
      essences: hydrated.map((message, index) => ({
        ...message,
        essenceAddedAt: toISO(rows[index].essence_created_at)
      })),
      hasMore
    });
  });

  app.post('/api/channels/:channelId/essences', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const payload = await parseJsonRequest(c.req.raw);
    const messageId = Number(payload.messageId);
    if (!Number.isInteger(messageId) || messageId <= 0) {
      return errorResponse('消息参数无效', 400, 'VALIDATION');
    }

    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    const allowed =
      session.isAdmin || ['owner', 'admin'].includes(membership?.role || '');
    if (!allowed) {
      return errorResponse('只有群主或管理员可以设置群精华', 403, 'FORBIDDEN');
    }

    const messageResult = await c.env.DB.prepare(
      'SELECT id FROM messages WHERE id = ? AND channel_id = ? AND deleted_at IS NULL LIMIT 1'
    )
      .bind(messageId, channelId)
      .all();
    if (!messageResult.results[0]) {
      return errorResponse('消息不存在或已撤回', 404, 'NOT_FOUND');
    }

    await c.env.DB.prepare(
      'INSERT OR IGNORE INTO message_essences (message_id, channel_id, added_by) VALUES (?, ?, ?)'
    )
      .bind(messageId, channelId, session.userId)
      .run();
    runBestEffort(c, notifyRoomsChanged(c.env, await listRoomMemberIds(c.env.DB, channelId)));
    return c.json({ ok: true });
  });

  app.delete('/api/channels/:channelId/essences/:messageId', async (c) => {
    const session = c.get('session');
    const channelId = Number(c.req.param('channelId'));
    const messageId = Number(c.req.param('messageId'));
    const channel = await getChannelById(c.env.DB, channelId);
    if (!channel) {
      return errorResponse('群组不存在', 404, 'NOT_FOUND');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, session.userId);
    const allowed =
      session.isAdmin || ['owner', 'admin'].includes(membership?.role || '');
    if (!allowed) {
      return errorResponse('只有群主或管理员可以取消群精华', 403, 'FORBIDDEN');
    }

    await c.env.DB.prepare('DELETE FROM message_essences WHERE message_id = ? AND channel_id = ?')
      .bind(messageId, channelId)
      .run();
    runBestEffort(c, notifyRoomsChanged(c.env, await listRoomMemberIds(c.env.DB, channelId)));
    return c.json({ ok: true });
  });

  app.get('/api/messages/search', async (c) => {
    const session = c.get('session');
    const keyword = String(c.req.query('keyword') || '').trim().slice(0, 100);
    const roomId = positiveInt(c.req.query('roomId'));
    const kind = c.req.query('kind');
    const before = positiveInt(c.req.query('before'));
    const limit = sanitizeLimit(c.req.query('limit'), 30, 100);
    if (!keyword && roomId === null) {
      return errorResponse('请输入搜索关键词', 400, 'VALIDATION');
    }

    const { messages, hasMore } = await searchMessagesForUser(c.env.DB, {
      userId: session.userId,
      keyword,
      roomId,
      kind: ['public', 'private', 'dm'].includes(kind) ? kind : null,
      before,
      limit
    });

    const dmChannelIds = [
      ...new Set(messages.filter((m) => m.room?.kind === 'dm').map((m) => m.room.id))
    ];
    const dmNames = new Map();
    if (dmChannelIds.length) {
      const marks = dmChannelIds.map(() => '?').join(', ');
      const { results } = await c.env.DB.prepare(
        `SELECT cm.channel_id, u.display_name
         FROM channel_members cm
         JOIN users u ON u.id = cm.user_id
         WHERE cm.channel_id IN (${marks}) AND cm.user_id != ? AND u.deleted_at IS NULL`
      )
        .bind(...dmChannelIds, session.userId)
        .all();
      for (const row of results) {
        dmNames.set(Number(row.channel_id), row.display_name || '私信');
      }
    }

    for (const message of messages) {
      if (message.room?.kind === 'dm') {
        message.room.name = dmNames.get(message.room.id) || '私信';
      }
    }

    return c.json({ messages, hasMore });
  });

  app.get('/api/messages/context', async (c) => {
    const session = c.get('session');
    const roomId = positiveInt(c.req.query('roomId'));
    const messageId = positiveInt(c.req.query('messageId'));
    const limit = sanitizeLimit(c.req.query('limit'), 15, 50);
    if (!roomId || !messageId) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }

    const channel = await getChannelById(c.env.DB, roomId);
    if (!channel) {
      return errorResponse('会话不存在', 404, 'NOT_FOUND');
    }
    const room = await requireAccessibleRoom(
      c.env.DB,
      session.userId,
      channel.kind,
      roomId,
      session.isAdmin
    );
    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }
    const settings = await getRoomSettings(c.env.DB, session.userId, roomId);
    const context = await getMessageContext(c.env.DB, {
      roomId,
      messageId,
      limit,
      clearedBeforeMessageId: settings.clearedBeforeMessageId
    });
    if (!context) {
      return errorResponse('消息不存在或已被清理', 404, 'NOT_FOUND');
    }
    return c.json(context);
  });
}
