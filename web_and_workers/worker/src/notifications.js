import { getRuntimeConfig } from './db.js';
import { fetchOnlineDevices } from './presence.js';
import { scheduleR2Delete } from './files.js';

const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';

function internalHeaders() {
  return {
    'content-type': 'application/json',
    [INTERNAL_AUTH_HEADER]: 'worker-verified'
  };
}

function truncate(value, max = 120) {
  const text = String(value || '').replace(/\s+/g, ' ').trim();
  if (text.length <= max) {
    return text;
  }
  return `${text.slice(0, max - 1)}…`;
}

function roomLabel(room, message) {
  if (room.kind === 'dm') {
    return message?.sender?.displayName || '新私信';
  }
  return room.name || '新消息';
}

function pushPreview(message) {
  const content = truncate(message?.content, 120);
  if (!content && message?.attachment) {
    return `[文件] ${message.attachment.name || ''}`.trim();
  }
  return content || '新消息';
}

export function buildInboxEvent(room, message, { own = false } = {}) {
  const isDm = room.kind === 'dm';
  return {
    type: 'event',
    event: 'message',
    room: {
      id: Number(room.id),
      kind: room.kind,
      name: isDm ? message?.sender?.displayName || '' : room.name || ''
    },
    message,
    own: Boolean(own)
  };
}

export async function notifyUserInbox(env, userId, payload) {
  if (!env?.USER_INBOX) {
    return;
  }
  const stub = env.USER_INBOX.get(env.USER_INBOX.idFromName(`user:${userId}`));
  const response = await stub.fetch('https://inbox/notify', {
    method: 'POST',
    headers: internalHeaders(),
    body: JSON.stringify(payload)
  });
  if (!response.ok) {
    throw new Error(`inbox notify failed: ${response.status}`);
  }
}

async function kickInbox(env, userId, body) {
  if (!env?.USER_INBOX) {
    return;
  }
  const stub = env.USER_INBOX.get(env.USER_INBOX.idFromName(`user:${userId}`));
  const response = await stub.fetch('https://inbox/kick', {
    method: 'POST',
    headers: internalHeaders(),
    body: JSON.stringify(body)
  });
  if (!response.ok) {
    throw new Error(`inbox kick failed: ${response.status}`);
  }
}

export async function kickRoomSockets(
  env,
  room,
  { userId, all = false, code = 4403, tokenHash, exceptTokenHash } = {}
) {
  if (!env?.CHANNEL_ROOM || !room?.kind) {
    return;
  }
  const roomId = Number(room.id);
  if (!Number.isFinite(roomId)) {
    return;
  }
  const payload = { all: Boolean(all), code };
  if (userId !== undefined && userId !== null) {
    payload.userId = Number(userId);
  }
  if (tokenHash) {
    payload.tokenHash = tokenHash;
  }
  if (exceptTokenHash) {
    payload.exceptTokenHash = exceptTokenHash;
  }

  const stub = env.CHANNEL_ROOM.get(
    env.CHANNEL_ROOM.idFromName(`${room.kind}:${roomId}`)
  );
  const response = await stub.fetch('https://room/kick', {
    method: 'POST',
    headers: internalHeaders(),
    body: JSON.stringify(payload)
  });
  if (!response.ok) {
    throw new Error(`room kick failed: ${response.status}`);
  }
}

export async function broadcastRoomPacket(env, room, payload) {
  if (!env?.CHANNEL_ROOM || !room?.kind || !Number.isFinite(Number(room.id))) {
    return;
  }
  const stub = env.CHANNEL_ROOM.get(
    env.CHANNEL_ROOM.idFromName(`${room.kind}:${Number(room.id)}`)
  );
  const response = await stub.fetch('https://room/broadcast', {
    method: 'POST',
    headers: internalHeaders(),
    body: JSON.stringify(payload)
  });
  if (!response.ok) {
    throw new Error(`room broadcast failed: ${response.status}`);
  }
}

function normalizeUserIds(userIds) {
  return [
    ...new Set(
      (Array.isArray(userIds) ? userIds : [])
        .map((value) => Number(value))
        .filter((value) => Number.isFinite(value) && value > 0)
    )
  ];
}

/**
 * Deliver an event to users' personal inbox DOs without filtering by Presence.
 * The inbox DO itself only forwards to live WebSocket connections; skipping
 * offline users here caused control events (deletes, settings, removals) to be lost
 * when Presence TTL lagged behind actual sockets.
 */
export async function notifyUsersEvent(env, userIds, event, data = {}) {
  try {
    const ids = normalizeUserIds(userIds);
    if (!ids.length) {
      return;
    }
    const payload = { type: 'event', event, ...data };
    await Promise.allSettled(
      ids.map((userId) =>
        notifyUserInbox(env, userId, payload).catch((error) =>
          console.error('notifyUsersEvent inbox failed', userId, error)
        )
      )
    );
  } catch (error) {
    console.error('notifyUsersEvent failed', error);
  }
}

export async function notifyRoomsChanged(env, userIds) {
  await notifyUsersEvent(env, userIds, 'rooms_changed');
}

export async function notifyRoomRemoved(env, userIds, room) {
  await notifyUsersEvent(env, userIds, 'room_removed', {
    room: { id: Number(room.id), kind: room.kind }
  });
}

export async function notifyMessageDeleted(env, room, messageId, memberIds = null) {
  const payload = {
    room: { id: Number(room.id), kind: room.kind },
    messageId: Number(messageId)
  };
  const tasks = [broadcastRoomPacket(env, room, { type: 'message_deleted', ...payload })];
  if (memberIds) {
    tasks.push(notifyUsersEvent(env, memberIds, 'message_deleted', payload));
  } else if (env?.DB) {
    tasks.push(
      env.DB.prepare('SELECT user_id FROM channel_members WHERE channel_id = ?')
        .bind(Number(room.id))
        .all()
        .then((res) =>
          notifyUsersEvent(
            env,
            res.results.map((row) => row.user_id),
            'message_deleted',
            payload
          )
        )
    );
  }
  await Promise.allSettled(tasks);
}

export async function kickUserSockets(
  env,
  userId,
  code = 4401,
  { exceptTokenHash = '', tokenHash = '', allRooms = false } = {}
) {
  try {
    const id = Number(userId);
    if (!Number.isFinite(id) || id <= 0) {
      return;
    }

    const inboxBody = { all: !tokenHash, code };
    if (tokenHash) {
      inboxBody.tokenHash = tokenHash;
      inboxBody.all = false;
    }
    if (exceptTokenHash) {
      inboxBody.all = true;
      inboxBody.exceptTokenHash = exceptTokenHash;
    }

    const tasks = [
      kickInbox(env, id, inboxBody).catch((error) =>
        console.error('inbox kick failed', error)
      )
    ];

    if (env?.DB && env?.CHANNEL_ROOM) {
      try {
        const { results } = await env.DB.prepare(
          `SELECT c.id, c.kind
           FROM channels c
           JOIN channel_members cm ON cm.channel_id = c.id
           WHERE cm.user_id = ?`
        )
          .bind(id)
          .all();
        for (const row of results) {
          if (tokenHash && !allRooms) {
            continue;
          }
          tasks.push(
            kickRoomSockets(
              env,
              { id: Number(row.id), kind: row.kind },
              tokenHash
                ? { tokenHash, code, exceptTokenHash }
                : { userId: id, code, exceptTokenHash }
            ).catch((error) => console.error('room kick failed', error))
          );
        }
      } catch (error) {
        console.error('kickUserSockets channel lookup failed', error);
      }
    }

    await Promise.allSettled(tasks);
  } catch (error) {
    console.error('kickUserSockets failed', error);
  }
}

async function updatePushFailure(env, id, { disable = false, errorText }) {
  try {
    if (disable) {
      await env.DB.prepare(
        `UPDATE push_subscriptions
         SET disabled_at = CURRENT_TIMESTAMP,
             failure_count = failure_count + 1,
             last_error = ?,
             updated_at = CURRENT_TIMESTAMP
         WHERE id = ?`
      )
        .bind(errorText, id)
        .run();
      return;
    }
    await env.DB.prepare(
      `UPDATE push_subscriptions
       SET failure_count = failure_count + 1,
           last_error = ?,
           updated_at = CURRENT_TIMESTAMP
       WHERE id = ?`
    )
      .bind(errorText, id)
      .run();
  } catch (error) {
    console.error('push failure update failed', error);
  }
}

async function deliverPush(env, subscription, payload) {
  const id = Number(subscription.id);
  try {
    const response = await fetch(subscription.endpoint, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(5000)
    });

    if (response.ok) {
      if (Number(subscription.failure_count || 0) > 0 || subscription.last_error) {
        try {
          await env.DB.prepare(
            `UPDATE push_subscriptions
             SET failure_count = 0,
                 last_error = NULL,
                 updated_at = CURRENT_TIMESTAMP
             WHERE id = ?`
          )
            .bind(id)
            .run();
        } catch (error) {
          console.error('push reset update failed', error);
        }
      }
      return;
    }

    const errorText = `http ${response.status}`;
    const disable = response.status === 404 || response.status === 410;
    await updatePushFailure(env, id, { disable, errorText });
  } catch (error) {
    const errorText = String(error?.message || error || 'push_failed').slice(0, 300);
    await updatePushFailure(env, id, { errorText });
  }
}

async function sendPush(env, room, message, senderId, online) {
  const [settings, subscriptionResult] = await Promise.all([
    getRuntimeConfig(env.DB),
    env.DB.prepare(
      `SELECT s.id,
              s.user_id,
              s.endpoint,
              s.topic,
              s.device_id,
              s.failure_count,
              s.last_error,
              u.push_include_preview,
              COALESCE(urs.notify_mode, 'all') AS notify_mode
       FROM push_subscriptions s
       JOIN users u ON u.id = s.user_id
       JOIN channel_members cm ON cm.user_id = s.user_id AND cm.channel_id = ?
       LEFT JOIN user_room_settings urs ON urs.user_id = s.user_id AND urs.channel_id = ?
       WHERE s.user_id != ?
         AND s.disabled_at IS NULL`
    )
      .bind(Number(room.id), Number(room.id), Number(senderId))
      .all()
  ]);
  const results = subscriptionResult.results || [];

  if (!results.length) {
    return;
  }

  const title = roomLabel(room, message);
  const previewBody = pushPreview(message);
  const data = {
    kind: room.kind,
    roomId: String(room.id),
    messageId: String(message.id)
  };
  const deepLinkBase = String(settings?.clientDeepLinkBase || '');
  const click = deepLinkBase
    ? `${deepLinkBase}${room.kind}/${room.id}/${message.id}`
    : null;
  const mentionedIds = Array.isArray(message.mentionedUserIds)
    ? new Set(message.mentionedUserIds.map(Number))
    : new Set();

  const tasks = [];
  for (const row of results) {
    const notifyMode = String(row.notify_mode || 'all');
    if (notifyMode === 'mute') {
      continue;
    }
    if (notifyMode === 'mention' && !message.mentionAll && !mentionedIds.has(Number(row.user_id))) {
      continue;
    }

    const deviceId = row.device_id ? String(row.device_id).trim() : '';
    if (deviceId && online) {
      const devices = online[String(row.user_id)];
      if (Array.isArray(devices) && devices.includes(deviceId)) {
        // Device has an active realtime connection; skip push.
        continue;
      }
    }

    const body = Number(row.push_include_preview) ? previewBody : '你有一条新消息';
    const payload = {
      topic: row.topic,
      title,
      message: body,
      tags: ['speech_balloon'],
      priority: 3,
      data
    };
    if (click) {
      payload.click = click;
    }
    tasks.push(deliverPush(env, row, payload));
  }

  await Promise.allSettled(tasks);
}

/**
 * Fan a newly created message out to all room members' inbox DOs (inbox
 * connections themselves are already filtered by open WebSockets) and to push
 * subscriptions (ntfy skips devices currently online per Presence).
 * Must never throw into the send path.
 */
export async function notifyRoomMessage(env, room, message, senderId) {
  try {
    const roomId = Number(room.id);
    const sender = Number(senderId);
    const { results: memberRows } = await env.DB.prepare(
      `SELECT user_id
       FROM channel_members
       WHERE channel_id = ?`
    )
      .bind(roomId)
      .all();

    const memberIds = normalizeUserIds(memberRows.map((row) => row.user_id));
    if (!memberIds.length) {
      return;
    }

    let online = null;
    if (env.PRESENCE) {
      online = await fetchOnlineDevices(env, memberIds);
    }

    const inboxTargets = memberIds;

    const inboxTasks = inboxTargets.map((memberId) =>
      notifyUserInbox(
        env,
        memberId,
        buildInboxEvent(room, message, { own: memberId === sender })
      ).catch((error) => console.error('notifyUserInbox failed', error))
    );

    const pushTask = sendPush(env, room, message, sender, online).catch((error) =>
      console.error('sendPush failed', error)
    );

    await Promise.allSettled([...inboxTasks, pushTask]);
  } catch (error) {
    console.error('notifyRoomMessage failed', error);
  }
}

/**
 * Soft-delete a group channel, release its unique name/avatar bindings so they
 * can be reused, tombstone its messages for sync, and clean up via reference-safe
 * R2 deletion. Throws when the database update fails.
 */
export async function removeChannel(env, channelId) {
  const id = Number(channelId);
  if (!Number.isFinite(id) || id <= 0) {
    throw new Error('无效的群组 ID');
  }

  const channelResult = await env.DB.prepare(
    `SELECT id, kind, name, avatar_key, deleted_at
     FROM channels
     WHERE id = ?
       AND kind IN ('public', 'private')
     LIMIT 1`
  )
    .bind(id)
    .all();
  const channel = channelResult.results[0];
  if (!channel) {
    return { ok: true, alreadyRemoved: true };
  }
  if (channel.deleted_at) {
    return { ok: true, alreadyRemoved: true, channel };
  }

  const [memberResult, attachmentResult] = await Promise.all([
    env.DB.prepare(
      `SELECT user_id FROM channel_members WHERE channel_id = ?`
    )
      .bind(id)
      .all(),
    env.DB.prepare(
      `SELECT DISTINCT attachment_key
       FROM messages
       WHERE channel_id = ?
         AND attachment_key IS NOT NULL`
    )
      .bind(id)
      .all()
  ]);

  const memberIds = normalizeUserIds(
    memberResult.results.map((row) => row.user_id)
  );
  const fileKeys = attachmentResult.results.map((row) => row.attachment_key);
  if (channel.avatar_key) {
    fileKeys.push(channel.avatar_key);
  }

  const tombstoneName = `${String(channel.name || 'group').slice(0, 60)}_del_${id}_${Date.now()}`;
  await env.DB.batch([
    env.DB.prepare(
      `UPDATE channels
       SET name = ?,
           avatar_key = NULL,
           dm_key = CASE WHEN dm_key IS NOT NULL THEN dm_key || '_del_' || id ELSE NULL END,
           deleted_at = COALESCE(deleted_at, CURRENT_TIMESTAMP),
           updated_at = CURRENT_TIMESTAMP
       WHERE id = ?`
    ).bind(tombstoneName, id),
    env.DB.prepare(
      `INSERT OR IGNORE INTO message_deletions (message_id, channel_id, deleted_at)
       SELECT id, channel_id, CURRENT_TIMESTAMP
       FROM messages
       WHERE channel_id = ?`
    ).bind(id),
    env.DB.prepare(
      `UPDATE messages
       SET deleted_at = COALESCE(deleted_at, CURRENT_TIMESTAMP)
       WHERE channel_id = ?`
    ).bind(id),
    env.DB.prepare(`DELETE FROM room_reads WHERE channel_id = ?`).bind(id),
    env.DB.prepare(`DELETE FROM user_room_settings WHERE channel_id = ?`).bind(id)
  ]);

  await Promise.allSettled([
    notifyRoomRemoved(env, memberIds, { id, kind: channel.kind }),
    notifyRoomsChanged(env, memberIds),
    kickRoomSockets(
      env,
      { id, kind: channel.kind },
      { all: true, code: 4403 }
    ),
    scheduleR2Delete(env, fileKeys)
  ]);

  return { ok: true, channel };
}

/**
 * Broadcast the latest call state (active or ended) to room members' inboxes.
 */
export async function notifyCallState(env, userIds, call) {
  await notifyUsersEvent(env, userIds, 'call_state', { call });
}

/**
 * Notify only the explicitly invited user ids about an active call invitation.
 * Ending calls never emit invitations and the call creator is never notified
 * about their own invitation.
 */
export async function notifyCallInvited(env, userIds, { call, inviter, room } = {}) {
  if (!call || call.status !== 'active') {
    return;
  }
  const creatorId = Number(call.createdBy ?? call.created_by ?? 0);
  const targets = normalizeUserIds(userIds).filter((id) => id !== creatorId);
  if (!targets.length) {
    return;
  }
  await notifyUsersEvent(env, targets, 'call_invited', { call, inviter, room });
}

/**
 * Notify room members that a call has ended.
 */
export async function notifyCallEnded(env, userIds, { callId, room }) {
  await notifyUsersEvent(env, userIds, 'call_ended', {
    callId: Number(callId),
    room: { id: Number(room?.id), kind: room?.kind }
  });
}
