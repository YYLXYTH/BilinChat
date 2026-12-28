import { defaultErrorCode, errorResponse } from './utils.js';
import { validateSession } from './session.js';

export async function hashToken(token) {
  if (!token) {
    return '';
  }
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(String(token)));
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

function extractToken(request) {
  const authHeader = request.headers.get('authorization') || '';
  if (authHeader.startsWith('Bearer ')) {
    return authHeader.slice('Bearer '.length).trim();
  }

  const url = new URL(request.url);
  if (url.pathname.startsWith('/api/ws/')) {
    return url.searchParams.get('token') || '';
  }
  return '';
}

function rejectWebSocketUnauthorized() {
  // WebSocket handshakes cannot carry an HTTP error body to browser clients;
  // accept then immediately close with 4401 so clients stop reconnecting.
  const pair = new WebSocketPair();
  const [client, server] = Object.values(pair);
  server.accept();
  server.close(4401, 'unauthorized');
  return new Response(null, { status: 101, webSocket: client });
}

// Exact public media paths that do not require a user Bearer session.
// /api/calls/media-session/exchange is authorized by the one-time ticket in its
// body; the media-control endpoints are authorized by X-Media-Control inside
// their handlers. Never broaden these into a prefix bypass.
const MEDIA_EXCHANGE_PATH = '/api/calls/media-session/exchange';
const MEDIA_CONTROL_PATH_RE =
  /^\/api\/calls\/(?:media-control\/(?:status|leave|end)|\d+\/sfu\/(?:join|publish|unpublish|sync|renegotiate|leave))$/;

export function isMediaSessionExemptPath(request, url) {
  const pathname = url.pathname.replace(/\/+$/, '') || '/';
  if (request.method === 'POST' && pathname === MEDIA_EXCHANGE_PATH) {
    return true;
  }
  if (!MEDIA_CONTROL_PATH_RE.test(pathname)) {
    return false;
  }
  const mediaControl = String(request.headers.get('x-media-control') || '').trim();
  return mediaControl.length > 0;
}

export async function authMiddleware(c, next) {
  const requestUrl = new URL(c.req.url);
  if (isMediaSessionExemptPath(c.req.raw, requestUrl)) {
    await next();
    return;
  }
  const token = extractToken(c.req.raw);
  const result = await validateSession(c.env, token);
  if (!result.ok) {
    const upgrade = c.req.header('upgrade') || '';
    const pathname = new URL(c.req.url).pathname;
    if (upgrade.toLowerCase() === 'websocket' && pathname.startsWith('/api/ws/')) {
      return rejectWebSocketUnauthorized();
    }
    return errorResponse(
      result.message,
      result.status,
      result.code || defaultErrorCode(result.status)
    );
  }

  const tokenHash = await hashToken(token);
  c.set('session', { ...result.session, tokenHash });
  await next();
}

export async function adminMiddleware(c, next) {
  const session = c.get('session');
  if (!session?.isAdmin) {
    return errorResponse('需要管理员权限', 403, 'FORBIDDEN');
  }

  await next();
}
