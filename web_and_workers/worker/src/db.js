import { EXP_DAILY_CAP, levelFromExp } from './levels.js';
import { normalizeUsername } from './auth.js';
import { normalizeSiteSettings, validateSiteSettingsPatch } from './runtime-config.js';
import { pickAttachment, publicFileUrl, toISO } from './utils.js';

const MESSAGE_SELECT_COLUMNS = `
  m.id,
  m.channel_id,
  m.content,
  m.attachment_key,
  m.attachment_name,
  m.attachment_type,
  m.attachment_size,
  m.attachment_width,
  m.attachment_height,
  m.client_msg_id,
  m.mention_all,
  m.quote_json,
  CASE
    WHEN m.quote_json IS NOT NULL
     AND m.quote_json != ''
     AND json_valid(m.quote_json)
     AND COALESCE(json_extract(m.quote_json, '$.kind'), 'reply') = 'reply'
     AND CAST(COALESCE(json_extract(m.quote_json, '$.messageId'), 0) AS INTEGER) > 0
     AND NOT EXISTS (
       SELECT 1
       FROM messages qm
       WHERE qm.id = CAST(json_extract(m.quote_json, '$.messageId') AS INTEGER)
         AND qm.deleted_at IS NULL
     )
    THEN 1
    ELSE 0
  END AS quote_recalled,
  m.created_at,
  m.edited_at,
  u.id AS sender_id,
  u.username AS sender_username,
  u.display_name AS sender_display_name,
  u.avatar_key AS sender_avatar_key,
  cm_msg.nickname AS sender_nickname,
  cm_msg.title AS sender_title,
  cm_msg.exp AS sender_exp
`;

const MESSAGE_FROM_CLAUSE = `
  FROM messages m
  JOIN users u ON u.id = m.sender_id
  LEFT JOIN channel_members cm_msg
    ON cm_msg.channel_id = m.channel_id
   AND cm_msg.user_id = m.sender_id
`;

function toNullableNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function escapeLike(value) {
  return String(value).replace(/[\\%_]/g, (ch) => `\\${ch}`);
}

export async function getUserByUsername(db, username) {
  const clean = String(username || '').trim();
  const lower = normalizeUsername(clean);
  const { results } = await db
    .prepare(
      `SELECT *
       FROM users
       WHERE (username_lower = ? OR COALESCE(username_lower, lower(username)) = lower(?))
         AND deleted_at IS NULL
       LIMIT 1`
    )
    .bind(lower || clean, clean)
    .all();

  return results[0] || null;
}

export async function isUserActiveById(db, userId) {
  const { results } = await db
    .prepare(
      `SELECT id
       FROM users
       WHERE id = ?
         AND deleted_at IS NULL
         AND is_disabled = 0
       LIMIT 1`
    )
    .bind(Number(userId))
    .all();

  return Boolean(results[0]);
}

export async function getSiteSettings(db) {
  const { results } = await db
    .prepare(
      `SELECT setting_key, setting_value
       FROM site_settings`
    )
    .all();

  const map = Object.fromEntries(
    (results || []).map((row) => [row.setting_key, row.setting_value])
  );
  return normalizeSiteSettings(map);
}

export async function getRuntimeConfig(db) {
  return getSiteSettings(db);
}

export async function updateSiteSettings(db, patch) {
  // Throws ApiError(400) for invalid fields before touching the database.
  const values = validateSiteSettingsPatch(patch);
  const entries = Object.entries(values);
  const statements = entries.map(([key, value]) =>
    db
      .prepare(
        `INSERT INTO site_settings (setting_key, setting_value, updated_at)
         VALUES (?, ?, CURRENT_TIMESTAMP)
         ON CONFLICT(setting_key) DO UPDATE
         SET setting_value = excluded.setting_value,
             updated_at = CURRENT_TIMESTAMP`
      )
      .bind(key, value)
  );

  if (statements.length) {
    await db.batch(statements);
  }

  return getSiteSettings(db);
}

export async function getChannelById(db, channelId) {
  const { results } = await db
    .prepare(
      `SELECT id, name, description, avatar_key, kind, dm_key, created_by,
              announcement, announcement_updated_at, announcement_updated_by
       FROM channels
       WHERE id = ?
         AND deleted_at IS NULL
       LIMIT 1`
    )
    .bind(Number(channelId))
    .all();

  return results[0] || null;
}

export async function getChannelMembership(db, channelId, userId) {
  const { results } = await db
    .prepare(
      `SELECT channel_id, user_id, role, joined_at, nickname, title, exp, exp_date, exp_today
       FROM channel_members
       WHERE channel_id = ?
         AND user_id = ?
       LIMIT 1`
    )
    .bind(Number(channelId), Number(userId))
    .all();

  return results[0] || null;
}

export async function requireAccessibleRoom(db, userId, kind, roomId, isAdmin = false) {
  const numericRoomId = Number(roomId);
  if (!Number.isFinite(numericRoomId)) {
    return null;
  }

  const membershipCondition = isAdmin
    ? '1 = 1'
    : 'EXISTS (SELECT 1 FROM channel_members cm WHERE cm.channel_id = c.id AND cm.user_id = ?)';

  const statement = db.prepare(
    `SELECT c.id, c.name, c.description, c.avatar_key, c.kind, c.dm_key,
            c.announcement, c.announcement_updated_at, c.announcement_updated_by
     FROM channels c
     WHERE c.id = ?
       AND c.kind = ?
       AND c.deleted_at IS NULL
       AND ${membershipCondition}
     LIMIT 1`
  );

  const bound = isAdmin
    ? statement.bind(numericRoomId, kind)
    : statement.bind(numericRoomId, kind, Number(userId));
  const { results } = await bound.all();
  return results[0] || null;
}

export async function canManageChannel(db, channelId, userId, isAdmin = false) {
  const channel = await getChannelById(db, channelId);
  if (!channel || channel.kind === 'dm') {
    return null;
  }

  if (isAdmin) {
    return {
      channel,
      membership: { role: 'owner' }
    };
  }

  const membership = await getChannelMembership(db, channelId, userId);
  if (!membership || membership.role !== 'owner') {
    return null;
  }

  return { channel, membership };
}

export function canModerateGroupRole(role) {
  return role === 'owner' || role === 'admin';
}

export async function listChannelMembers(db, channelId) {
  const { results } = await db
    .prepare(
      `SELECT
         cm.user_id,
         cm.role,
         cm.joined_at,
         cm.nickname,
         cm.title,
         cm.exp,
         u.username,
         u.display_name,
         u.avatar_key
       FROM channel_members cm
       JOIN users u ON u.id = cm.user_id
       WHERE cm.channel_id = ?
         AND u.deleted_at IS NULL
       ORDER BY CASE cm.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END,
                cm.exp DESC,
                u.display_name ASC`
    )
    .bind(Number(channelId))
    .all();

  return results.map((row) => {
    const exp = Number(row.exp || 0);
    return {
      id: Number(row.user_id),
      username: row.username,
      globalDisplayName: row.display_name,
      displayName: row.nickname || row.display_name,
      nickname: row.nickname || '',
      title: row.title || '',
      level: levelFromExp(exp),
      exp,
      avatarUrl: row.avatar_key ? publicFileUrl(row.avatar_key) : '',
      role: row.role,
      joinedAt: toISO(row.joined_at)
    };
  });
}

export async function listMessagesPage(
  db,
  { roomId, before = null, limit = 30, clearedBeforeMessageId = 0, isEssenceOnly = false }
) {
  const safeLimit = Math.max(1, Math.min(100, Number(limit) || 30));
  const filters = ['m.channel_id = ?', 'm.deleted_at IS NULL'];
  const binds = [Number(roomId)];
  if (Number(clearedBeforeMessageId) > 0) {
    filters.push('m.id > ?');
    binds.push(Number(clearedBeforeMessageId));
  }
  if (before && Number(before) > 0) {
    filters.push('m.id < ?');
    binds.push(Number(before));
  }
  if (isEssenceOnly) {
    filters.push('EXISTS (SELECT 1 FROM message_essences me WHERE me.message_id = m.id)');
  }

  const { results } = await db
    .prepare(
      `SELECT ${MESSAGE_SELECT_COLUMNS}
       ${MESSAGE_FROM_CLAUSE}
       WHERE ${filters.join(' AND ')}
       ORDER BY m.id DESC
       LIMIT ?`
    )
    .bind(...binds, safeLimit + 1)
    .all();

  const hasMore = results.length > safeLimit;
  const page = hasMore ? results.slice(0, safeLimit) : results;
  const messages = await hydrateMessageQuotes(db, page.map((row) => mapMessage(row)));
  return {
    messages: messages.reverse(),
    hasMore
  };
}

export async function listMessages(db, roomId, before = null, limit = 30, options = {}) {
  const { messages } = await listMessagesPage(db, {
    roomId,
    before,
    limit,
    clearedBeforeMessageId: options.clearedBeforeMessageId || 0,
    isEssenceOnly: Boolean(options.isEssenceOnly)
  });
  return messages;
}

export async function listMessagesSincePage(db, { userId, since = 0, limit = 100, maxId = null }) {
  const safeLimit = Math.max(1, Math.min(200, Number(limit) || 100));
  const filters = ['m.id > ?', 'm.deleted_at IS NULL'];
  const binds = [Number(since) || 0];
  if (maxId !== null && maxId !== undefined) {
    filters.push('m.id <= ?');
    binds.push(Number(maxId));
  }

  const { results } = await db
    .prepare(
      `SELECT
         ${MESSAGE_SELECT_COLUMNS},
         c.kind AS room_kind,
         c.name AS room_name,
         c.dm_key AS room_dm_key
       ${MESSAGE_FROM_CLAUSE}
       JOIN channels c ON c.id = m.channel_id AND c.deleted_at IS NULL
       JOIN channel_members me ON me.channel_id = m.channel_id AND me.user_id = ?
       WHERE ${filters.join(' AND ')}
       ORDER BY m.id ASC
       LIMIT ?`
    )
    .bind(Number(userId), ...binds, safeLimit + 1)
    .all();

  const hasMore = results.length > safeLimit;
  const rows = hasMore ? results.slice(0, safeLimit) : results;
  const mapped = await hydrateMessageQuotes(
    db,
    rows.map((row) => mapMessage(row))
  );
  const messages = mapped.map((message, index) => {
    const row = rows[index];
    return {
      ...message,
      roomId: Number(row.channel_id),
      room: {
        id: Number(row.channel_id),
        kind: row.room_kind,
        name:
          row.room_kind === 'dm'
            ? row.sender_id !== Number(userId)
              ? row.sender_display_name || ''
              : ''
            : row.room_name || ''
      }
    };
  });
  return {
    messages,
    hasMore,
    lastId: messages.length ? messages[messages.length - 1].id : Number(since) || 0
  };
}

export async function listMessagesSince(db, { userId, since = 0, limit = 100 }) {
  const { messages } = await listMessagesSincePage(db, { userId, since, limit });
  return messages;
}

export async function searchMessagesForUser(
  db,
  { userId, keyword = '', roomId = null, kind = null, before = null, limit = 30 }
) {
  const safeLimit = Math.max(1, Math.min(100, Number(limit) || 30));
  const cleanKeyword = String(keyword || '').trim().slice(0, 100);
  const filters = ['cm.user_id = ?', 'm.deleted_at IS NULL', 'm.id > COALESCE(urs.cleared_before_message_id, 0)'];
  const binds = [Number(userId)];

  if (roomId !== null && roomId !== undefined && roomId !== '') {
    const numericRoomId = Number(roomId);
    if (Number.isFinite(numericRoomId) && numericRoomId > 0) {
      filters.push('m.channel_id = ?');
      binds.push(numericRoomId);
    }
  }
  if (['public', 'private', 'dm'].includes(kind)) {
    filters.push('c.kind = ?');
    binds.push(kind);
  }
  if (cleanKeyword) {
    const like = `%${escapeLike(cleanKeyword)}%`;
    filters.push("(m.content LIKE ? ESCAPE '\\' OR m.attachment_name LIKE ? ESCAPE '\\')");
    binds.push(like, like);
  }
  if (before !== null && before !== undefined && Number(before) > 0) {
    filters.push('m.id < ?');
    binds.push(Number(before));
  }

  const { results } = await db
    .prepare(
      `SELECT
         ${MESSAGE_SELECT_COLUMNS},
         c.kind AS room_kind,
         c.name AS room_name
       ${MESSAGE_FROM_CLAUSE}
       JOIN channels c ON c.id = m.channel_id AND c.deleted_at IS NULL
       JOIN channel_members cm ON cm.channel_id = m.channel_id
       LEFT JOIN user_room_settings urs
         ON urs.channel_id = m.channel_id AND urs.user_id = ?
       WHERE ${filters.join(' AND ')}
       ORDER BY m.id DESC
       LIMIT ?`
    )
    .bind(Number(userId), ...binds, safeLimit + 1)
    .all();

  const hasMore = results.length > safeLimit;
  const rows = hasMore ? results.slice(0, safeLimit) : results;
  const mapped = await hydrateMessageQuotes(
    db,
    rows.map((row) => mapMessage(row))
  );
  return {
    messages: mapped.map((message, index) => {
      const row = rows[index];
      return {
        ...message,
        room: {
          id: Number(row.channel_id),
          kind: row.room_kind,
          name: row.room_kind === 'dm' ? '' : row.room_name || ''
        }
      };
    }),
    hasMore
  };
}

export async function getMessageContext(
  db,
  { roomId, messageId, limit = 15, clearedBeforeMessageId = 0 }
) {
  const safeLimit = Math.max(1, Math.min(50, Number(limit) || 15));
  const targetResult = await db
    .prepare(
      `SELECT ${MESSAGE_SELECT_COLUMNS}
       ${MESSAGE_FROM_CLAUSE}
       WHERE m.id = ? AND m.channel_id = ? AND m.deleted_at IS NULL
       LIMIT 1`
    )
    .bind(Number(messageId), Number(roomId))
    .all();
  const targetRow = targetResult.results[0];
  if (!targetRow) {
    return null;
  }

  const watermarkFilter = Number(clearedBeforeMessageId) > 0 ? 'AND m.id > ?' : '';
  const beforeBinds =
    Number(clearedBeforeMessageId) > 0
      ? [Number(roomId), Number(clearedBeforeMessageId), Number(messageId), safeLimit + 1]
      : [Number(roomId), Number(messageId), safeLimit + 1];
  const afterBinds =
    Number(clearedBeforeMessageId) > 0
      ? [Number(roomId), Number(clearedBeforeMessageId), Number(messageId), safeLimit + 1]
      : [Number(roomId), Number(messageId), safeLimit + 1];

  const [beforeResult, afterResult] = await Promise.all([
    db
      .prepare(
        `SELECT ${MESSAGE_SELECT_COLUMNS}
         ${MESSAGE_FROM_CLAUSE}
         WHERE m.channel_id = ? AND m.deleted_at IS NULL ${watermarkFilter} AND m.id < ?
         ORDER BY m.id DESC
         LIMIT ?`
      )
      .bind(...beforeBinds)
      .all(),
    db
      .prepare(
        `SELECT ${MESSAGE_SELECT_COLUMNS}
         ${MESSAGE_FROM_CLAUSE}
         WHERE m.channel_id = ? AND m.deleted_at IS NULL ${watermarkFilter} AND m.id >= ?
         ORDER BY m.id ASC
         LIMIT ?`
      )
      .bind(...afterBinds)
      .all()
  ]);

  const beforeRows = beforeResult.results;
  const hasMoreBefore = beforeRows.length > safeLimit;
  const trimmedBefore = (hasMoreBefore ? beforeRows.slice(0, safeLimit) : beforeRows).reverse();
  const afterRows = afterResult.results;
  const hasMoreAfter = afterRows.length > safeLimit;
  const trimmedAfter = hasMoreAfter ? afterRows.slice(0, safeLimit) : afterRows;

  const messages = await hydrateMessageQuotes(
    db,
    [...trimmedBefore, ...trimmedAfter].map((row) => mapMessage(row))
  );
  return {
    messages,
    hasMoreBefore,
    hasMoreAfter
  };
}

function normalizeQuotePayload(quote) {
  if (!quote || typeof quote !== 'object') return null;
  if (quote.kind === 'forward') {
    const items = (Array.isArray(quote.items) ? quote.items : [])
      .map((item) => {
        const att = pickAttachment(item?.attachment);
        const text = String(item?.content || '').trim().slice(0, 2000);
        if (!text && !att) return null;
        return {
          senderName: String(item?.senderName || '成员').slice(0, 64) || '成员',
          createdAt: String(item?.createdAt || '').slice(0, 40),
          content: text,
          attachment: att
        };
      })
      .filter(Boolean)
      .slice(0, 30);
    if (!items.length) return null;
    return {
      kind: 'forward',
      title: String(quote.title || '聊天记录').slice(0, 80) || '聊天记录',
      items
    };
  }
  const messageId = Number(quote.messageId);
  if (!Number.isInteger(messageId) || messageId <= 0) return null;
  const recalled = quote.recalled === true;
  return {
    kind: 'reply',
    messageId,
    channelId: Number(quote.channelId || 0),
    senderName: String(quote.senderName || '成员').slice(0, 64) || '成员',
    ...(recalled ? { recalled: true } : {}),
    content: recalled ? '' : String(quote.content || '').slice(0, 200),
    attachment:
      !recalled && quote.attachment
        ? { name: quote.attachment.name, type: quote.attachment.type, size: quote.attachment.size }
        : null
  };
}

export function parseQuoteJson(raw) {
  if (!raw) return null;
  try {
    const parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch {
    return null;
  }
}

/**
 * Strip the original content/attachment from a reply quote while keeping the
 * placeholder metadata (senderName/messageId/channelId). Forward snapshots are
 * intentionally left untouched: they are a self-contained copy.
 */
export function stripRecalledQuote(quote) {
  if (!quote || typeof quote !== 'object') return quote;
  if (quote.kind === 'forward') return quote;
  const messageId = Number(quote.messageId);
  if (!Number.isInteger(messageId) || messageId <= 0) return quote;
  return {
    kind: 'reply',
    messageId,
    channelId: Number(quote.channelId || 0),
    senderName: String(quote.senderName || '成员').slice(0, 64) || '成员',
    recalled: true,
    content: '',
    attachment: null
  };
}

/**
 * Normalize a read-time message quote: if the SQL flag marked it recalled or the
 * stored snapshot already says so, return the stripped placeholder.
 */
function resolveQuoteForRead(quote, recalledFlag) {
  if (!quote || typeof quote !== 'object') return quote;
  if (quote.kind === 'forward') return quote;
  if (recalledFlag || quote.recalled === true) {
    return stripRecalledQuote(quote);
  }
  return quote;
}

/**
 * Batch read-time hydration: mark reply quotes whose original message is
 * missing or soft-deleted as recalled and strip original content/attachment.
 * Works for legacy quote_json snapshots without any D1 migration.
 */
export async function hydrateMessageQuotes(db, messages) {
  const list = Array.isArray(messages) ? messages : [];
  const ids = new Set();
  for (const message of list) {
    const quote = message?.quote;
    if (!quote || typeof quote !== 'object' || quote.kind === 'forward') continue;
    const messageId = Number(quote.messageId);
    if (Number.isInteger(messageId) && messageId > 0) {
      ids.add(messageId);
    }
  }
  if (!ids.size) {
    return list;
  }
  const allIds = [...ids];
  const alive = new Set();
  for (let offset = 0; offset < allIds.length; offset += 90) {
    const chunk = allIds.slice(offset, offset + 90);
    const placeholders = chunk.map(() => '?').join(',');
    const { results } = await db
      .prepare(
        `SELECT id FROM messages
         WHERE id IN (${placeholders}) AND deleted_at IS NULL`
      )
      .bind(...chunk)
      .all();
    for (const row of results || []) {
      alive.add(Number(row.id));
    }
  }
  return list.map((message) => {
    const quote = message?.quote;
    if (!quote || typeof quote !== 'object' || quote.kind === 'forward') {
      return message;
    }
    const messageId = Number(quote.messageId);
    if (!Number.isInteger(messageId) || messageId <= 0) {
      return message;
    }
    if (alive.has(messageId) && quote.recalled !== true) {
      return message;
    }
    return { ...message, quote: stripRecalledQuote(quote) };
  });
}

function quoteAttachmentSummary(attachment) {
  if (!attachment) return null;
  return {
    name: attachment.name,
    type: attachment.type,
    size: attachment.size
  };
}

function quoteSenderName(row) {
  return row.sender_nickname || row.sender_display_name || '成员';
}

export async function resolveQuote(db, userId, rawQuote) {
  if (!rawQuote || typeof rawQuote !== 'object') return null;
  if (rawQuote.kind === 'forward') {
    const ids = [
      ...new Set(
        (Array.isArray(rawQuote.messageIds) ? rawQuote.messageIds : [rawQuote.messageId])
          .map((v) => Number(v))
          .filter((v) => Number.isInteger(v) && v > 0)
      )
    ].slice(0, 30);
    if (!ids.length) return { error: '转发的消息参数无效' };
    const placeholders = ids.map(() => '?').join(',');
    const { results } = await db
      .prepare(
        `SELECT ${MESSAGE_SELECT_COLUMNS}
         ${MESSAGE_FROM_CLAUSE}
         WHERE m.id IN (${placeholders}) AND m.deleted_at IS NULL
           AND EXISTS (SELECT 1 FROM channel_members cm2 WHERE cm2.channel_id = m.channel_id AND cm2.user_id = ?)
         ORDER BY m.id ASC`
      )
      .bind(...ids, Number(userId))
      .all();
    if (!results || results.length !== ids.length) {
      return { error: '部分消息不存在或你无权转发' };
    }
    return {
      quote: {
        kind: 'forward',
        title: String(rawQuote.title || '聊天记录').trim().slice(0, 80) || '聊天记录',
        items: results.map((row) => {
          const att = mapMessage(row).attachment;
          return {
            senderName: quoteSenderName(row),
            createdAt: toISO(row.created_at),
            content: String(row.content || '').slice(0, 2000),
            attachment: att
          };
        })
      }
    };
  }

  const messageId = Number(rawQuote.messageId);
  if (!Number.isInteger(messageId) || messageId <= 0) {
    return { error: '引用的消息参数无效' };
  }
  const { results } = await db
    .prepare(
      `SELECT ${MESSAGE_SELECT_COLUMNS},
              m.deleted_at AS quoted_deleted_at
       ${MESSAGE_FROM_CLAUSE}
       WHERE m.id = ?
         AND EXISTS (SELECT 1 FROM channel_members cm2 WHERE cm2.channel_id = m.channel_id AND cm2.user_id = ?)
       LIMIT 1`
    )
    .bind(messageId, Number(userId))
    .all();
  const row = results?.[0];
  if (!row) return { error: '被引用的消息不存在或你无权查看' };
  if (row.quoted_deleted_at) {
    // The original was recalled: never copy its content/attachment into a new
    // snapshot. Store a recalled placeholder instead so it cannot be revived.
    return {
      quote: {
        kind: 'reply',
        messageId: Number(row.id),
        channelId: Number(row.channel_id),
        senderName: quoteSenderName(row),
        recalled: true,
        content: '',
        attachment: null
      }
    };
  }
  const att = mapMessage({ ...row, quote_recalled: 0 }).attachment;
  return {
    quote: {
      kind: 'reply',
      messageId: Number(row.id),
      channelId: Number(row.channel_id),
      senderName: quoteSenderName(row),
      content: String(row.content || '').trim().slice(0, 200),
      attachment: quoteAttachmentSummary(att)
    }
  };
}

export async function insertMessage(
  db,
  { channelId, senderId, content, attachment, clientMsgId, mentionAll = false, mentionUserIds = [], expUpdate = null, quote = null },
  senderInfo = {}
) {
  const cleanAttachment = pickAttachment(attachment);
  let cleanQuote = normalizeQuotePayload(quote);
  if (cleanQuote && cleanQuote.kind !== 'forward' && cleanQuote.recalled !== true) {
    // Enforce recall truth on write: a crafted snapshot must not store original
    // content/attachment once the referenced message is recalled/deleted.
    const original = await db
      .prepare('SELECT id FROM messages WHERE id = ? AND deleted_at IS NULL LIMIT 1')
      .bind(Number(cleanQuote.messageId))
      .all();
    if (!original.results?.[0]) {
      cleanQuote = stripRecalledQuote(cleanQuote);
    }
  }
  const cleanQuoteJson = cleanQuote ? JSON.stringify(cleanQuote) : '';
  const cleanContent = String(content || '').trim();
  const cleanClientMsgId =
    clientMsgId === undefined || clientMsgId === null || clientMsgId === ''
      ? null
      : String(clientMsgId).trim().slice(0, 64) || null;

  if (!cleanContent && !cleanAttachment && !cleanQuote) {
    throw new Error('Message content cannot be empty');
  }

  const insertStmt = db
    .prepare(
      `INSERT INTO messages (
         channel_id,
         sender_id,
         content,
         attachment_key,
         attachment_name,
         attachment_type,
         attachment_size,
         attachment_width,
         attachment_height,
         client_msg_id,
         mention_all,
         quote_json
       ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       RETURNING id,
                 channel_id,
                 content,
                 attachment_key,
                 attachment_name,
                 attachment_type,
                 attachment_size,
                 attachment_width,
                 attachment_height,
                 client_msg_id,
                 mention_all,
                 quote_json,
                 created_at`
    )
    .bind(
      Number(channelId),
      Number(senderId),
      cleanContent,
      cleanAttachment?.key || null,
      cleanAttachment?.name || null,
      cleanAttachment?.type || null,
      cleanAttachment?.size || null,
      cleanAttachment?.width || null,
      cleanAttachment?.height || null,
      cleanClientMsgId,
      mentionAll ? 1 : 0,
      cleanQuoteJson
    );

  const sideEffects = [
    insertStmt,
    db
      .prepare(
        `UPDATE channels
         SET last_message_id = (SELECT id FROM messages WHERE channel_id = ? ORDER BY id DESC LIMIT 1),
             updated_at = CURRENT_TIMESTAMP
         WHERE id = ?`
      )
      .bind(Number(channelId), Number(channelId))
  ];
  let expResultIndex = -1;
  if (expUpdate) {
    const expDate = String(expUpdate.expDate || '');
    let expStatement;
    if (
      expUpdate.gain !== undefined &&
      expUpdate.gain !== null &&
      Number.isFinite(Number(expUpdate.gain))
    ) {
      const gain = Math.max(
        0,
        Math.min(EXP_DAILY_CAP, Math.floor(Number(expUpdate.gain) || 0))
      );
      // Atomic additive update so concurrent sends cannot overwrite each other's exp.
      expStatement = db
        .prepare(
          `UPDATE channel_members
           SET exp = exp + MIN(
                 ?,
                 MAX(0, ? - CASE WHEN exp_date = ? THEN MIN(exp_today, ?) ELSE 0 END)
               ),
               exp_today = CASE
                 WHEN exp_date = ? THEN MIN(?, exp_today + ?)
                 ELSE MIN(?, ?)
               END,
               exp_date = ?
           WHERE channel_id = ? AND user_id = ?
           RETURNING exp`
        )
        .bind(
          gain,
          EXP_DAILY_CAP,
          expDate,
          EXP_DAILY_CAP,
          expDate,
          EXP_DAILY_CAP,
          gain,
          EXP_DAILY_CAP,
          gain,
          expDate,
          Number(channelId),
          Number(senderId)
        );
    } else {
      // Legacy callers without a gain keep persisting an explicit snapshot.
      expStatement = db
        .prepare(
          `UPDATE channel_members
           SET exp = ?, exp_date = ?, exp_today = ?
           WHERE channel_id = ? AND user_id = ?
           RETURNING exp`
        )
        .bind(
          Number(expUpdate.exp || 0),
          expDate,
          Number(expUpdate.expToday || 0),
          Number(channelId),
          Number(senderId)
        );
    }
    expResultIndex = sideEffects.length;
    sideEffects.push(expStatement);
  }

  const mentionIds = [
    ...new Set(
      (Array.isArray(mentionUserIds) ? mentionUserIds : [])
        .map((value) => Number(value))
        .filter((value) => Number.isInteger(value) && value > 0)
    )
  ].slice(0, 50);

  const batchResults = await db.batch(sideEffects);

  const row = batchResults[0]?.results?.[0];
  if (!row) {
    throw new Error('Message insert returned no row');
  }
  const messageId = Number(row.id);
  const mentionedIds = mentionIds;

  if (mentionIds.length) {
    // Use the real inserted message id instead of re-discovering it by client_msg_id
    // (which races with concurrent sends sharing the same/null client_msg_id).
    await db.batch(
      mentionIds.map((userId) =>
        db
          .prepare(
            `INSERT OR IGNORE INTO message_mentions (message_id, user_id, channel_id)
             SELECT ?, cm.user_id, ?
             FROM channel_members cm
             WHERE cm.channel_id = ?
               AND cm.user_id = ?`
          )
          .bind(messageId, Number(channelId), Number(channelId), userId)
      )
    );
  }

  const exp = Number(expUpdate?.exp ?? senderInfo.exp ?? 0);
  const resolvedExp =
    expResultIndex >= 0
      ? Number(batchResults[expResultIndex]?.results?.[0]?.exp ?? exp)
      : exp;
  const message = {
    id: messageId,
    channelId: Number(channelId),
    clientMsgId: row.client_msg_id || null,
    content: row.content,
    mentionAll: Boolean(Number(row.mention_all || 0)),
    mentionedUserIds: mentionedIds,
    quote: parseQuoteJson(row.quote_json),
    createdAt: toISO(row.created_at),
    sender: {
      id: Number(senderId),
      username: senderInfo.username || '',
      displayName: senderInfo.groupNickname || senderInfo.displayName || '',
      globalDisplayName: senderInfo.displayName || '',
      nickname: senderInfo.groupNickname || '',
      title: senderInfo.title || '',
      level:
        Number(
          expUpdate ? levelFromExp(resolvedExp) : senderInfo.level || levelFromExp(resolvedExp)
        ) || 1,
      avatarUrl: senderInfo.avatarUrl || ''
    },
    attachment: row.attachment_key
      ? {
          key: row.attachment_key,
          name: row.attachment_name,
          type: row.attachment_type,
          size: toNullableNumber(row.attachment_size) || 0,
          width: toNullableNumber(row.attachment_width),
          height: toNullableNumber(row.attachment_height),
          url: publicFileUrl(row.attachment_key)
        }
      : null
  };
  // Enforce recall truth on send: even a caller-supplied snapshot cannot carry
  // original content/attachment of a recalled/deleted message.
  const [safeMessage] = await hydrateMessageQuotes(db, [message]);
  return safeMessage;
}

export async function findMessageBySenderClientMsgId(db, senderId, clientMsgId, channelId = null) {
  const clean = String(clientMsgId || '').trim();
  if (!clean) {
    return null;
  }
  const channelFilter = channelId !== null && channelId !== undefined ? 'AND m.channel_id = ?' : '';
  const binds = [Number(senderId), clean];
  if (channelFilter) {
    binds.push(Number(channelId));
  }
  const { results } = await db
    .prepare(
      `SELECT ${MESSAGE_SELECT_COLUMNS}
       ${MESSAGE_FROM_CLAUSE}
       WHERE m.sender_id = ?
         AND m.client_msg_id = ?
         ${channelFilter}
       ORDER BY m.id ASC
       LIMIT 1`
    )
    .bind(...binds)
    .all();

  if (!results[0]) {
    return null;
  }
  const [message] = await hydrateMessageQuotes(db, [mapMessage(results[0])]);
  return message;
}

export async function getMessageById(db, messageId) {
  const { results } = await db
    .prepare(
      `SELECT ${MESSAGE_SELECT_COLUMNS}
       ${MESSAGE_FROM_CLAUSE}
       WHERE m.id = ?
       LIMIT 1`
    )
    .bind(Number(messageId))
    .all();

  if (!results[0]) {
    return null;
  }
  const [message] = await hydrateMessageQuotes(db, [mapMessage(results[0])]);
  return message;
}

export function mapMessage(row) {
  const senderExp = Number(row.sender_exp || 0);
  const nickname = row.sender_nickname || '';
  return {
    id: Number(row.id),
    channelId: row.channel_id !== undefined && row.channel_id !== null ? Number(row.channel_id) : undefined,
    clientMsgId: row.client_msg_id || null,
    content: row.content,
    mentionAll: Boolean(Number(row.mention_all || 0)),
    quote: resolveQuoteForRead(
      parseQuoteJson(row.quote_json),
      Number(row.quote_recalled || 0) === 1
    ),
    isEssence: Boolean(Number(row.is_essence || 0)),
    createdAt: toISO(row.created_at),
    editedAt: row.edited_at ? toISO(row.edited_at) : null,
    sender: {
      id: Number(row.sender_id),
      username: row.sender_username,
      displayName: nickname || row.sender_display_name,
      globalDisplayName: row.sender_display_name,
      nickname,
      title: row.sender_title || '',
      level: levelFromExp(senderExp),
      avatarUrl: row.sender_avatar_key ? publicFileUrl(row.sender_avatar_key) : ''
    },
    attachment: row.attachment_key
      ? {
          key: row.attachment_key,
          name: row.attachment_name,
          type: row.attachment_type,
          size: toNullableNumber(row.attachment_size) || 0,
          width: toNullableNumber(row.attachment_width),
          height: toNullableNumber(row.attachment_height),
          url: publicFileUrl(row.attachment_key)
        }
      : null
  };
}

export async function ensureDmChannel(db, actorId, targetUserId) {
  const dmKey = [Number(actorId), Number(targetUserId)].sort((a, b) => a - b).join(':');
  const existing = await db
    .prepare(
      `SELECT id, name, dm_key
       FROM channels
       WHERE kind = 'dm'
         AND dm_key = ?
         AND deleted_at IS NULL
       LIMIT 1`
    )
    .bind(dmKey)
    .all();

  if (existing.results[0]) {
    return existing.results[0];
  }

  let channelId = null;
  try {
    const created = await db
      .prepare(
        `INSERT INTO channels (name, description, kind, dm_key, created_by, updated_at)
         VALUES (?, '', 'dm', ?, ?, CURRENT_TIMESTAMP)`
      )
      .bind(dmKey, dmKey, Number(actorId))
      .run();
    channelId = created.meta.last_row_id;
  } catch (error) {
    if (String(error?.message || '').includes('UNIQUE')) {
      const retry = await db
        .prepare(
          `SELECT id, name, dm_key
           FROM channels
           WHERE kind = 'dm' AND dm_key = ? AND deleted_at IS NULL
           LIMIT 1`
        )
        .bind(dmKey)
        .all();
      if (retry.results[0]) {
        return retry.results[0];
      }
    }
    throw error;
  }

  await db.batch([
    db
      .prepare(
        `INSERT OR IGNORE INTO channel_members (channel_id, user_id, role, invited_by)
         VALUES (?, ?, 'member', ?)`
      )
      .bind(channelId, Number(actorId), Number(actorId)),
    db
      .prepare(
        `INSERT OR IGNORE INTO channel_members (channel_id, user_id, role, invited_by)
         VALUES (?, ?, 'member', ?)`
      )
      .bind(channelId, Number(targetUserId), Number(actorId))
  ]);

  return {
    id: channelId,
    name: dmKey,
    dm_key: dmKey
  };
}
