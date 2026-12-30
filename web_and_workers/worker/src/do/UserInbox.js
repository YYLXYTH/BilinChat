import { touchPresence } from '../presence.js';

const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';
const VERIFIED_USER_ID_HEADER = 'x-bilinchat-verified-user-id';
const VERIFIED_TOKEN_HASH_HEADER = 'x-bilinchat-verified-token-hash';

function sendJson(ws, payload) {
  try {
    ws.send(JSON.stringify(payload));
  } catch {
    // Ignore broken sockets.
  }
}

function normalizeDeviceId(value) {
  if (value === null || value === undefined) {
    return '';
  }
  return String(value).trim().slice(0, 128);
}

function normalizeCloseCode(value, fallback) {
  const numeric = Number(value);
  if (Number.isInteger(numeric) && numeric >= 1000 && numeric <= 4999) {
    return numeric;
  }
  return fallback;
}

/**
 * Per-user inbox Durable Object.
 *
 * Keeps long-lived WebSockets per user device (desktop/mobile client) and
 * accepts internal `/notify` and `/kick` POSTs from the worker and room DOs
 * so a client only needs a single connection to receive realtime events for
 * every conversation.
 */
export class UserInbox {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.connections = new Map();

    for (const socket of this.state.getWebSockets()) {
      const meta = socket.deserializeAttachment();
      if (meta) {
        this.connections.set(socket, meta);
      }
    }
  }

  closeSocket(ws, code, reason) {
    try {
      ws.close(code, reason);
    } catch {
      // Ignore sockets that are already closed.
    }
  }

  async fetch(request) {
    const url = new URL(request.url);
    const authenticated = request.headers.get(INTERNAL_AUTH_HEADER) === 'worker-verified';

    if (url.pathname === '/notify' && request.method === 'POST') {
      if (!authenticated) {
        return new Response('Unauthorized', { status: 401 });
      }

      let payload;
      try {
        payload = await request.json();
      } catch {
        return Response.json({ ok: false, error: 'invalid payload' }, { status: 400 });
      }

      const packet = JSON.stringify(payload);
      let delivered = 0;
      for (const socket of this.connections.keys()) {
        try {
          socket.send(packet);
          delivered += 1;
        } catch {
          this.connections.delete(socket);
        }
      }
      return Response.json({ ok: true, delivered });
    }

    if (url.pathname === '/kick' && request.method === 'POST') {
      if (!authenticated) {
        return new Response('Unauthorized', { status: 401 });
      }

      let body = {};
      try {
        body = await request.json();
      } catch {
        body = {};
      }

      const code = normalizeCloseCode(body?.code, 4401);
      const tokenHash = body?.tokenHash ? String(body.tokenHash) : '';
      const exceptTokenHash = body?.exceptTokenHash ? String(body.exceptTokenHash) : '';
      const deviceId = body?.deviceId === undefined || body?.deviceId === null
        ? ''
        : normalizeDeviceId(body.deviceId);
      const kickAll = Boolean(body?.all) || (!deviceId && !tokenHash);

      let closed = 0;
      for (const [ws, meta] of [...this.connections]) {
        if (exceptTokenHash && meta?.tokenHash && meta.tokenHash === exceptTokenHash) {
          continue;
        }
        const matched =
          (tokenHash && meta?.tokenHash === tokenHash) ||
          (kickAll && (!tokenHash || meta?.tokenHash !== tokenHash)) ||
          (deviceId && !tokenHash && normalizeDeviceId(meta?.deviceId) === deviceId);
        if (matched) {
          this.closeSocket(ws, code, 'kicked');
          this.connections.delete(ws);
          closed += 1;
        }
      }

      return Response.json({ ok: true, closed });
    }

    if (request.headers.get('Upgrade') !== 'websocket') {
      return new Response('Expected websocket', { status: 426 });
    }

    const userId = Number(request.headers.get(VERIFIED_USER_ID_HEADER) || '');
    if (!authenticated || !Number.isFinite(userId) || userId <= 0) {
      return new Response('Unauthorized', { status: 401 });
    }

    const deviceId = normalizeDeviceId(
      url.searchParams.get('deviceId') || request.headers.get('x-device-id') || ''
    );

    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server);
    const meta = {
      userId,
      deviceId,
      tokenHash: String(request.headers.get(VERIFIED_TOKEN_HASH_HEADER) || '')
    };
    server.serializeAttachment(meta);
    this.connections.set(server, meta);
    sendJson(server, { type: 'ready', userId });

    await touchPresence(this.env, userId, deviceId);

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws, message) {
    if (!this.connections.has(ws)) {
      return;
    }

    let payload;
    try {
      payload = JSON.parse(message);
    } catch {
      return;
    }

    if (payload?.type === 'ping') {
      sendJson(ws, { type: 'pong' });
      const meta = this.connections.get(ws);
      if (meta) {
        try {
          this.state.waitUntil(
            touchPresence(this.env, meta.userId, meta.deviceId || '')
          );
        } catch {
          // Hibernation state without waitUntil support; ignore.
        }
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
