import {
  findMessageBySenderClientMsgId,
  getRuntimeConfig,
  insertMessage,
  requireAccessibleRoom,
  resolveQuote
} from '../db.js';
import { validateMessageAttachment } from '../files.js';
import { computeExpGain, levelFromExp } from '../levels.js';
import { notifyRoomMessage } from '../notifications.js';
import { validateSession } from '../session.js';
import { hashToken } from '../middleware.js';
import { pickAttachment, publicFileUrl } from '../utils.js';

const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';
const VERIFIED_USER_ID_HEADER = 'x-bilinchat-verified-user-id';
const VERIFIED_IS_ADMIN_HEADER = 'x-bilinchat-verified-is-admin';
const VERIFIED_AT_HEADER = 'x-bilinchat-verified-at';
const VERIFIED_TOKEN_HASH_HEADER = 'x-bilinchat-verified-token-hash';
const VERIFIED_SESSION_VERSION_HEADER = 'x-bilinchat-verified-session-version';

const MAX_WS_MESSAGE_LENGTH = 65536;
const DEFAULT_MAX_MESSAGE_LENGTH = 4000;
const RUNTIME_CONFIG_TTL_MS = 60_000;
const RATE_LIMIT_BURST = 5;
const RATE_LIMIT_REFILL_PER_SECOND = 1;

function socketMeta(principal, room) {
  return {
    principal,
    room
  };
}

function sendJson(ws, payload) {
  try {
    ws.send(JSON.stringify(payload));
  } catch {
    // Ignore broken sockets.
  }
}

function sendSocketError(ws, error, code, clientMsgId) {
  const payload = { type: 'error', error: String(error || '发送失败') };
  if (code) {
    payload.code = code;
  }
  if (clientMsgId !== undefined) {
    payload.clientMsgId = clientMsgId;
  }
  sendJson(ws, payload);
}

function normalizeCloseCode(value, fallback) {
  const numeric = Number(value);
  if (Number.isInteger(numeric) && numeric >= 1000 && numeric <= 4999) {
    return numeric;
  }
  return fallback;
}

function parseVerifiedPrincipal(request) {
  if (request.headers.get(INTERNAL_AUTH_HEADER) !== 'worker-verified') {
    return null;
  }

  const userId = Number(request.headers.get(VERIFIED_USER_ID_HEADER) || '');
  const verifiedAt = Number(request.headers.get(VERIFIED_AT_HEADER) || '');
  if (!Number.isFinite(userId) || !Number.isFinite(verifiedAt)) {
    return null;
  }

  return {
    userId,
    isAdmin: request.headers.get(VERIFIED_IS_ADMIN_HEADER) === '1',
    tokenHash: String(request.headers.get(VERIFIED_TOKEN_HASH_HEADER) || ''),
    sessionVersion: request.headers.has(VERIFIED_SESSION_VERSION_HEADER)
      ? Number(request.headers.get(VERIFIED_SESSION_VERSION_HEADER))
      : undefined
  };
}

export class ChannelRoom {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.connections = new Map();
    this.rateLimits = new Map();
    this.maxMessageLengthCache = null;

    for (const socket of this.state.getWebSockets()) {
      const meta = socket.deserializeAttachment();
      if (meta) {
        this.connections.set(socket, meta);
      }
    }
  }

  consumeRateLimit(userId) {
    const now = Date.now();
    const key = String(userId);
    let bucket = this.rateLimits.get(key);
    if (!bucket) {
      bucket = { tokens: RATE_LIMIT_BURST, last: now };
      this.rateLimits.set(key, bucket);
    }
    const elapsedSeconds = Math.max(0, now - bucket.last) / 1000;
    bucket.tokens = Math.min(
      RATE_LIMIT_BURST,
      bucket.tokens + elapsedSeconds * RATE_LIMIT_REFILL_PER_SECOND
    );
    bucket.last = now;
    if (bucket.tokens < 1) {
      return false;
    }
    bucket.tokens -= 1;

    if (this.rateLimits.size > 1000) {
      for (const [entryKey, entry] of this.rateLimits) {
        if (entry.tokens >= RATE_LIMIT_BURST && now - entry.last > 60000) {
          this.rateLimits.delete(entryKey);
        }
      }
    }
    return true;
  }

  async getMaxMessageLength() {
    const now = Date.now();
    if (this.maxMessageLengthCache && now < this.maxMessageLengthCache.expiresAt) {
      return this.maxMessageLengthCache.value;
    }
    try {
      const settings = await getRuntimeConfig(this.env.DB);
      const parsed = Number(settings?.maxMessageLength);
      const maxLength =
        Number.isFinite(parsed) && parsed > 0
          ? Math.floor(parsed)
          : DEFAULT_MAX_MESSAGE_LENGTH;
      this.maxMessageLengthCache = {
        value: maxLength,
        expiresAt: now + RUNTIME_CONFIG_TTL_MS
      };
      return maxLength;
    } catch (error) {
      console.error('load max message length failed', error);
      return DEFAULT_MAX_MESSAGE_LENGTH;
    }
  }

  async handleSend(principal, payload, roomContext) {
    const raw = payload && typeof payload === 'object' ? payload : {};
    const env = this.env;

    const roomId = Number(roomContext?.id ?? roomContext?.channelId ?? roomContext?.roomId);
    const kind = roomContext?.kind;
    if (!['public', 'private', 'dm'].includes(kind) || !Number.isFinite(roomId) || roomId <= 0) {
      return { ok: false, error: '会话参数无效', code: 'VALIDATION', status: 400 };
    }

    const rawClientMsgId = raw.clientMsgId;
    let clientMsgId = null;
    if (rawClientMsgId !== undefined && rawClientMsgId !== null) {
      if (typeof rawClientMsgId !== 'string') {
        return { ok: false, error: 'clientMsgId 参数无效', code: 'VALIDATION', status: 400 };
      }
      const trimmed = rawClientMsgId.trim();
      if (trimmed.length > 64) {
        return {
          ok: false,
          error: 'clientMsgId 不能超过 64 个字符',
          code: 'VALIDATION',
          status: 400
        };
      }
      if (trimmed) {
        clientMsgId = trimmed;
      }
    }

    const maxLength = Number.isFinite(Number(roomContext?.maxLengthHint)) && Number(roomContext.maxLengthHint) > 0
      ? Number(roomContext.maxLengthHint)
      : await this.getMaxMessageLength();
    const content =
      raw.content === undefined || raw.content === null ? '' : String(raw.content).trim();
    if (Number.isFinite(maxLength) && maxLength > 0 && content.length > maxLength) {
      return {
        ok: false,
        error: `消息内容不能超过 ${maxLength} 字`,
        code: 'CONTENT_TOO_LONG',
        status: 400
      };
    }

    const attachment = pickAttachment(raw.attachment);
    if (
      raw.attachment !== undefined &&
      raw.attachment !== null &&
      !attachment
    ) {
      return { ok: false, error: '附件参数无效', code: 'VALIDATION', status: 400 };
    }

    const userId = Number(principal?.userId);
    if (!Number.isFinite(userId) || userId <= 0) {
      return { ok: false, error: '请先登录', code: 'UNAUTHORIZED', status: 401 };
    }

    let quote = null;
    if (raw.quote && typeof raw.quote === 'object') {
      const resolved = await resolveQuote(env.DB, userId, raw.quote);
      if (resolved?.error) {
        return { ok: false, error: resolved.error, code: 'VALIDATION', status: 400 };
      }
      quote = resolved?.quote || null;
    }
    if (!content && !attachment && !quote) {
      return { ok: false, error: '消息内容不能为空', code: 'VALIDATION', status: 400 };
    }

    let senderRow;
    let memberRow;
    let room;
    try {
      const [senderResult, memberResult, roomResult] = await Promise.all([
        env.DB.prepare(
          `SELECT id, username, display_name, avatar_key, is_disabled, deleted_at, session_version
           FROM users
           WHERE id = ?
           LIMIT 1`
        )
          .bind(userId)
          .all(),
        env.DB.prepare(
          `SELECT role, nickname, title, exp, exp_date, exp_today
           FROM channel_members
           WHERE channel_id = ?
             AND user_id = ?
           LIMIT 1`
        )
          .bind(roomId, userId)
          .all(),
        env.DB.prepare(
          `SELECT id, name, description, avatar_key, kind, dm_key
           FROM channels
           WHERE id = ?
             AND deleted_at IS NULL
           LIMIT 1`
        )
          .bind(roomId)
          .all()
      ]);
      senderRow = senderResult.results[0];
      memberRow = memberResult.results[0];
      room = roomResult.results[0];
      if (!senderRow || senderRow.deleted_at || Number(senderRow.is_disabled)) {
        return { ok: false, error: '账号已不可用', code: 'UNAUTHORIZED', status: 401 };
      }
      if (
        principal.sessionVersion !== undefined &&
        Number(principal.sessionVersion) !== Number(senderRow.session_version || 0)
      ) {
        return { ok: false, error: '登录已过期，请重新登录', code: 'UNAUTHORIZED', status: 401 };
      }
      if (!memberRow) {
        if (!principal.isAdmin || room?.kind === 'dm') {
          return {
            ok: false,
            error: '你不在该会话中，无法发送消息',
            code: 'FORBIDDEN',
            status: 403
          };
        }
        memberRow = { role: 'admin', nickname: '', title: '', exp: 0, exp_date: '', exp_today: 0 };
      }
      if (!room || room.kind !== kind) {
        return { ok: false, error: '会话不存在', code: 'NOT_FOUND', status: 404 };
      }
    } catch (error) {
      console.error('handleSend lookup failed', error);
      return { ok: false, error: '发送失败，请稍后再试', code: 'INTERNAL', status: 500 };
    }

    const mentionAll = Boolean(raw.mentionAll) && kind !== 'dm';
    if (mentionAll && !['owner', 'admin'].includes(memberRow.role) && !principal.isAdmin) {
      return {
        ok: false,
        error: '仅群主或管理员可以@全体成员',
        code: 'FORBIDDEN',
        status: 403
      };
    }

    let mentionUserIds = [];
    if (Array.isArray(raw.mentionUserIds)) {
      mentionUserIds = [
        ...new Set(
          raw.mentionUserIds
            .map((value) => Number(value))
            .filter((value) => Number.isInteger(value) && value > 0 && value !== userId)
        )
      ].slice(0, 50);
    }

    if (attachment) {
      const attachmentCheck = await validateMessageAttachment(env, attachment);
      if (!attachmentCheck.ok) {
        return {
          ok: false,
          error: attachmentCheck.message || '附件校验失败',
          code: attachmentCheck.code || 'VALIDATION',
          status: attachmentCheck.status || 400
        };
      }
    }

    try {
      if (clientMsgId) {
        const existing = await findMessageBySenderClientMsgId(env.DB, userId, clientMsgId, roomId);
        if (existing) {
          return { ok: true, message: existing, deduped: true, status: 200, room };
        }
      }

      if (!this.consumeRateLimit(userId)) {
        return {
          ok: false,
          error: '发送太快，请稍后再试',
          code: 'RATE_LIMITED',
          status: 429
        };
      }

      const expUpdate = computeExpGain(memberRow);
      const senderInfo = {
        username: senderRow.username,
        displayName: senderRow.display_name,
        groupNickname: memberRow.nickname || '',
        title: memberRow.title || '',
        exp: expUpdate.exp,
        level: expUpdate.level || levelFromExp(expUpdate.exp),
        avatarUrl: senderRow.avatar_key ? publicFileUrl(senderRow.avatar_key) : ''
      };

      const saved = await insertMessage(
        env.DB,
        {
          channelId: roomId,
          senderId: userId,
          content,
          attachment,
          quote,
          clientMsgId,
          mentionAll,
          mentionUserIds,
          expUpdate
        },
        senderInfo
      );

      return { ok: true, message: saved, deduped: false, status: 201, room };
    } catch (error) {
      if (String(error?.message || '').toUpperCase().includes('UNIQUE') && clientMsgId) {
        try {
          const existing = await findMessageBySenderClientMsgId(env.DB, userId, clientMsgId, roomId);
          if (existing) {
            return { ok: true, message: existing, deduped: true, status: 200, room };
          }
        } catch (lookupError) {
          console.error('dedupe lookup failed', lookupError);
        }
      }
      console.error('insertMessage failed', error);
      return { ok: false, error: '发送失败，请稍后再试', code: 'INTERNAL', status: 500 };
    }
  }

  closeSocket(ws, code, reason) {
    try {
      ws.close(code, reason);
    } catch {
      // Ignore sockets that are already closed.
    }
  }

  async handleHttp(request, url) {
    if (request.headers.get(INTERNAL_AUTH_HEADER) !== 'worker-verified') {
      return new Response('Unauthorized', { status: 401 });
    }

    if (url.pathname === '/send' && request.method === 'POST') {
      const principal = parseVerifiedPrincipal(request);
      if (!principal) {
        return Response.json(
          { ok: false, error: 'Unauthorized', code: 'UNAUTHORIZED' },
          { status: 401 }
        );
      }

      let body;
      try {
        body = await request.json();
      } catch {
        return Response.json(
          { ok: false, error: '无效的请求内容', code: 'VALIDATION' },
          { status: 400 }
        );
      }

      const payload =
        body && typeof body === 'object' && body.payload && typeof body.payload === 'object'
          ? body.payload
          : body && typeof body === 'object'
            ? body
            : {};
      const roomContext = {
        id:
          body?.channelId ??
          body?.roomId ??
          url.searchParams.get('channelId') ??
          url.searchParams.get('id'),
        kind: body?.kind ?? url.searchParams.get('kind'),
        maxLengthHint: body?.maxLengthHint
      };

      const result = await this.handleSend(principal, payload, roomContext);
      if (result.ok) {
        if (!result.deduped) {
          const packet = JSON.stringify({
            type: 'message',
            message: result.message
          });
          this.broadcast(packet);
          this.state.waitUntil(
            notifyRoomMessage(
              this.env,
              result.room || { id: Number(roomContext.id), kind: roomContext.kind },
              result.message,
              principal.userId
            ).catch((error) => {
              console.error('notifyRoomMessage failed', error);
            })
          );
        }
        return Response.json(
          { ok: true, message: result.message, deduped: Boolean(result.deduped) },
          { status: result.deduped ? 200 : 201 }
        );
      }
      return Response.json(
        { ok: false, error: result.error, code: result.code },
        { status: result.status || 400 }
      );
    }

    if (url.pathname === '/broadcast' && request.method === 'POST') {
      let body;
      try {
        body = await request.json();
      } catch {
        return Response.json({ ok: false, error: 'invalid payload' }, { status: 400 });
      }
      const payload = body?.payload && typeof body.payload === 'object' ? body.payload : body;
      if (!payload || typeof payload !== 'object') {
        return Response.json({ ok: false, error: 'invalid payload' }, { status: 400 });
      }
      this.broadcast(JSON.stringify(payload));
      return Response.json({ ok: true });
    }

    if (url.pathname === '/kick' && request.method === 'POST') {
      let body = {};
      try {
        body = await request.json();
      } catch {
        body = {};
      }

      const code = normalizeCloseCode(body?.code, 4403);
      const reason = code === 4401 ? 'kicked' : 'removed';
      const tokenHash = body?.tokenHash ? String(body.tokenHash) : '';
      const exceptTokenHash = body?.exceptTokenHash ? String(body.exceptTokenHash) : '';
      const hasUserId =
        body?.userId !== undefined &&
        body?.userId !== null &&
        Number.isFinite(Number(body.userId));
      const targetUserId = hasUserId ? Number(body.userId) : null;
      const kickAll = Boolean(body?.all) || (!hasUserId && !tokenHash);
      let closed = 0;

      for (const [ws, meta] of [...this.connections]) {
        const metaTokenHash = String(meta?.principal?.tokenHash || '');
        if (exceptTokenHash && metaTokenHash && metaTokenHash === exceptTokenHash) {
          continue;
        }
        const matched =
          kickAll ||
          (targetUserId !== null && Number(meta?.principal?.userId) === targetUserId) ||
          (tokenHash && metaTokenHash === tokenHash);
        if (matched) {
          this.closeSocket(ws, code, reason);
          this.connections.delete(ws);
          closed += 1;
        }
      }

      return Response.json({ ok: true, closed });
    }

    return new Response('Not Found', { status: 404 });
  }

  async fetch(request) {
    const url = new URL(request.url);

    if (request.headers.get('Upgrade') !== 'websocket') {
      return this.handleHttp(request, url);
    }

    const token = url.searchParams.get('token') || '';
    const kind = url.searchParams.get('kind') || '';
    const roomId = Number(url.searchParams.get('id') || '');

    let principal = parseVerifiedPrincipal(request);
    if (!principal) {
      const auth = await validateSession(this.env, token);
      if (!auth.ok) {
        return new Response('Unauthorized', { status: 401 });
      }

      principal = {
        userId: auth.session.userId,
        isAdmin: auth.session.isAdmin,
        username: auth.session.username,
        displayName: auth.session.displayName,
        avatarUrl: auth.session.avatarUrl,
        tokenHash: token ? await hashToken(token) : '',
        sessionVersion: auth.session.sessionVersion
      };
    }

    const room = await requireAccessibleRoom(
      this.env.DB,
      principal.userId,
      kind,
      roomId,
      principal.isAdmin
    );

    if (!room) {
      return new Response('Forbidden', { status: 403 });
    }

    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server);
    const meta = socketMeta(principal, room);
    server.serializeAttachment(meta);
    this.connections.set(server, meta);
    server.send(
      JSON.stringify({
        type: 'ready',
        room: {
          id: Number(room.id),
          kind: room.kind,
          name: room.name
        }
      })
    );

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws, message) {
    const meta = this.connections.get(ws);
    if (!meta) {
      return;
    }

    if (typeof message !== 'string') {
      return;
    }

    if (message.length > MAX_WS_MESSAGE_LENGTH) {
      sendSocketError(ws, '消息过大', 'PAYLOAD_TOO_LARGE');
      return;
    }

    let payload;
    try {
      payload = JSON.parse(message);
    } catch {
      sendSocketError(ws, 'Invalid message payload', 'VALIDATION');
      return;
    }

    if (!payload || typeof payload !== 'object') {
      sendSocketError(ws, 'Invalid message payload', 'VALIDATION');
      return;
    }

    if (payload.type === 'ping') {
      sendJson(ws, { type: 'pong' });
      return;
    }

    if (payload.type !== 'send') {
      // Silently ignore unknown message types.
      return;
    }

    const echoedClientMsgId =
      typeof payload.clientMsgId === 'string' ? payload.clientMsgId : undefined;

    try {
      const result = await this.handleSend(meta.principal, payload, {
        id: meta.room?.id,
        kind: meta.room?.kind
      });

      if (!result.ok) {
        sendSocketError(ws, result.error, result.code, echoedClientMsgId);
        return;
      }

      if (result.deduped) {
        sendJson(ws, { type: 'message', message: result.message, deduped: true });
        return;
      }

      const packet = JSON.stringify({
        type: 'message',
        message: result.message
      });
      this.broadcast(packet);

      // Best-effort fanout to per-user inboxes and push subscriptions.
      // Failures must never block or fail the room broadcast.
      this.state.waitUntil(
        notifyRoomMessage(
          this.env,
          result.room || meta.room,
          result.message,
          meta.principal.userId
        ).catch((error) => {
          console.error('notifyRoomMessage failed', error);
        })
      );
    } catch (error) {
      console.error('webSocketMessage send failed', error);
      sendSocketError(ws, '发送失败，请稍后再试', 'INTERNAL', echoedClientMsgId);
    }
  }

  broadcast(packet) {
    for (const socket of this.connections.keys()) {
      try {
        socket.send(packet);
      } catch {
        this.connections.delete(socket);
      }
    }
  }

  webSocketClose(ws) {
    this.connections.delete(ws);
  }

  webSocketError(ws) {
    this.connections.delete(ws);
  }
}
