// Cloudflare Realtime SFU Connection API client (server-side only).
//
// Base URL: https://rtc.live.cloudflare.com/v1
// Auth:     Authorization: Bearer <SFU App Secret>
// Docs:     https://developers.cloudflare.com/realtime/sfu/api/
//
// The app secret never leaves the Worker / Durable Object. Endpoints only
// receive SDP and opaque identifiers (session ids, track names, mids).

export const SFU_API_BASE = 'https://rtc.live.cloudflare.com/v1';
export const TURN_API_BASE = 'https://rtc.live.cloudflare.com/v1';
const SFU_TIMEOUT_MS = 10000;

export class SfuRequestError extends Error {
  constructor(message, { status = 0, code = 'sfu_error', retryable = false, body = null } = {}) {
    super(message);
    this.name = 'SfuRequestError';
    this.status = status;
    this.code = code;
    this.retryable = retryable;
    this.body = body;
  }
}

function cleanCode(value, fallback = 'sfu_error') {
  const text = String(value || '').trim().toLowerCase();
  return /^[a-z0-9_]{1,80}$/.test(text) ? text : fallback;
}

async function postJson(url, { method = 'POST', token, body, fetchImpl, timeoutMs = SFU_TIMEOUT_MS } = {}) {
  const impl = fetchImpl || (globalThis.fetch && globalThis.fetch.bind(globalThis));
  if (!impl) {
    throw new SfuRequestError('fetch unavailable', { code: 'network_error', retryable: true });
  }
  const init = {
    method,
    headers: {
      authorization: `Bearer ${token}`,
      'content-type': 'application/json'
    }
  };
  if (body !== undefined) {
    init.body = JSON.stringify(body);
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  let response;
  let text = '';
  try {
    response = await impl(url, { ...init, signal: controller.signal });
    text = typeof response.text === 'function' ? await response.text() : '';
  } catch (error) {
    const aborted = error?.name === 'AbortError';
    throw new SfuRequestError(aborted ? 'SFU request timed out' : 'SFU request failed', {
      code: aborted ? 'timeout' : 'network_error',
      retryable: true
    });
  } finally {
    clearTimeout(timer);
  }
  let payload = null;
  if (text) {
    try {
      payload = JSON.parse(text);
    } catch {
      payload = null;
    }
  }
  const status = Number(response?.status || 0);
  const ok = Boolean(response?.ok ?? (status >= 200 && status < 300));
  const itemErrors = Array.isArray(payload?.tracks)
    ? payload.tracks.filter((item) => item && item.errorCode)
    : [];
  if (!ok) {
    const code = cleanCode(payload?.errorCode, status === 401 ? 'unauthorized' : 'sfu_error');
    const message = String(payload?.errorDescription || payload?.error || `SFU HTTP ${status}`).slice(0, 300);
    throw new SfuRequestError(message, {
      status,
      code,
      retryable: status === 429 || status >= 500 || status === 0,
      body: payload
    });
  }
  if (itemErrors.length === 0 && payload?.errorCode) {
    throw new SfuRequestError(String(payload.errorDescription || 'SFU error').slice(0, 300), {
      status,
      code: cleanCode(payload.errorCode),
      body: payload
    });
  }
  return { status, data: payload && typeof payload === 'object' ? payload : {} };
}

/**
 * Create a small SFU client bound to one application id + bearer token.
 */
export function createSfuClient({ appId, bearerToken }, { fetchImpl } = {}) {
  const base = `${SFU_API_BASE}/apps/${encodeURIComponent(appId)}`;
  const req = (method, path, body) => postJson(`${base}${path}`, { method, token: bearerToken, body, fetchImpl });

  return {
    async createSession() {
      const { data } = await req('POST', '/sessions/new');
      const sessionId = String(data?.sessionId || '').trim();
      if (!sessionId) {
        throw new SfuRequestError('SFU did not return a session id', { code: 'invalid_response' });
      }
      return sessionId;
    },

    /** Publish local tracks (client offer) or subscribe remote tracks (no offer). */
    async addTracks(sessionId, payload) {
      const { data } = await req('POST', `/sessions/${encodeURIComponent(sessionId)}/tracks/new`, payload);
      return data;
    },

    /** Submit the endpoint answer for an SFU-generated offer. */
    async renegotiate(sessionId, answer) {
      const { data } = await req('PUT', `/sessions/${encodeURIComponent(sessionId)}/renegotiate`, {
        sessionDescription: { type: 'answer', sdp: String(answer?.sdp || '') }
      });
      return data;
    },

    /** Forced close: no SDP exchange; 404/410 mean the session/tracks are already gone. */
    async closeTracks(sessionId, mids) {
      const list = (mids || []).map((mid) => String(mid || '').trim()).filter(Boolean);
      if (!list.length) {
        return { closed: [], failed: [] };
      }
      try {
        const { data } = await req('PUT', `/sessions/${encodeURIComponent(sessionId)}/tracks/close`, {
          tracks: list.map((mid) => ({ mid })),
          force: true
        });
        const failed = [];
        for (const item of Array.isArray(data?.tracks) ? data.tracks : []) {
          if (item?.errorCode && item.errorCode !== 'close_track_error') {
            failed.push({ mid: String(item.mid || ''), code: cleanCode(item.errorCode) });
          }
        }
        return { closed: list, failed };
      } catch (error) {
        if (error instanceof SfuRequestError && (error.status === 404 || error.status === 410)) {
          return { closed: list, failed: [], gone: true };
        }
        throw error;
      }
    }
  };
}

/**
 * Generate short-lived ICE servers for clients. Uses Cloudflare TURN when a
 * key is configured, otherwise falls back to Cloudflare's public STUN server.
 * Client SDKs must flatten each `urls` array into one URL per server entry.
 */
export async function generateIceServers(turnConfig, { ttl = 3600, fetchImpl } = {}) {
  const fallback = { iceServers: [{ urls: ['stun:stun.cloudflare.com:3478'] }], ttlSeconds: 0 };
  if (!turnConfig?.keyId || !turnConfig?.apiToken) {
    return fallback;
  }
  try {
    const url = `${TURN_API_BASE}/turn/keys/${encodeURIComponent(turnConfig.keyId)}/credentials/generate-ice-servers`;
    const { data } = await postJson(url, {
      token: turnConfig.apiToken,
      body: { ttl },
      fetchImpl,
      timeoutMs: 6000
    });
    const servers = Array.isArray(data?.iceServers) ? data.iceServers : [];
    if (!servers.length) {
      return fallback;
    }
    return { iceServers: servers, ttlSeconds: ttl };
  } catch {
    return fallback;
  }
}
