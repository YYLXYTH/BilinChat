const STATUS_ERROR_CODES = {
  400: 'VALIDATION',
  401: 'UNAUTHORIZED',
  403: 'FORBIDDEN',
  404: 'NOT_FOUND',
  409: 'CONFLICT',
  413: 'PAYLOAD_TOO_LARGE',
  429: 'RATE_LIMITED',
  500: 'INTERNAL'
};

export function defaultErrorCode(status = 400) {
  if (STATUS_ERROR_CODES[status]) {
    return STATUS_ERROR_CODES[status];
  }
  return status >= 500 ? 'INTERNAL' : 'VALIDATION';
}

export function jsonResponse(data, init = {}) {
  return new Response(JSON.stringify(data), {
    ...init,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      ...(init.headers || {})
    }
  });
}

export function errorResponse(message, status = 400, code, headers = {}) {
  return jsonResponse(
    { error: message, code: code || defaultErrorCode(status) },
    { status, headers }
  );
}

export function parseJsonRequest(request) {
  return request.json().catch(() => ({}));
}

export function sanitizeLimit(value, fallback = 30, max = 100) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) {
    return fallback;
  }
  return Math.min(parsed, max);
}

function toAttachmentDimension(value) {
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) {
    return null;
  }
  const rounded = Math.floor(numeric);
  if (rounded < 1 || rounded > 20000) {
    return null;
  }
  return rounded;
}

function isReasonableAttachmentKey(key) {
  if (typeof key !== 'string') {
    return false;
  }
  const trimmed = key.trim();
  if (!trimmed || trimmed.length > 512) {
    return false;
  }
  if (trimmed.startsWith('/') || trimmed.includes('..') || trimmed.includes('//')) {
    return false;
  }
  for (let i = 0; i < trimmed.length; i += 1) {
    const code = trimmed.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) {
      return false;
    }
  }
  return /^[A-Za-z0-9][A-Za-z0-9/_\-.]+$/.test(trimmed);
}

export function pickAttachment(payload) {
  if (!payload || typeof payload !== 'object') {
    return null;
  }

  if (typeof payload.key !== 'string' || typeof payload.name !== 'string' || typeof payload.type !== 'string') {
    return null;
  }

  const key = payload.key.trim();
  const name = payload.name.trim();
  const type = payload.type.trim();
  if (!isReasonableAttachmentKey(key) || !name || name.length > 255 || !type || type.length > 127) {
    return null;
  }

  const rawSize = Number(payload.size);
  const size = Number.isFinite(rawSize) && rawSize > 0 ? Math.floor(rawSize) : 0;

  return {
    key,
    name,
    type,
    size,
    width: toAttachmentDimension(payload.width),
    height: toAttachmentDimension(payload.height),
    url: publicFileUrl(key)
  };
}

export function publicFileUrl(key) {
  return `/files/${encodeURIComponent(key)}`;
}

export function nextDailyUtcHour(hour) {
  const target = new Date();
  target.setUTCMinutes(0, 0, 0);
  target.setUTCHours(hour);
  if (target <= new Date()) {
    target.setUTCDate(target.getUTCDate() + 1);
  }
  return target;
}

export function randomToken(byteLength = 24) {
  const bytes = crypto.getRandomValues(new Uint8Array(byteLength));
  const binary = Array.from(bytes, (byte) => String.fromCharCode(byte)).join('');
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function toISO(sqliteTime) {
  if (!sqliteTime) return null;
  const s = String(sqliteTime).trim();
  if (s.includes('T')) return s.endsWith('Z') ? s : `${s}Z`;
  return `${s.replace(' ', 'T')}Z`;
}

/**
 * Strict weak ETag matching: strips W/ prefix and quotes from each candidate.
 */
export function ifNoneMatchMatches(header, etag) {
  if (!header) {
    return false;
  }
  const target = String(etag || '')
    .trim()
    .replace(/^W\//i, '')
    .replace(/^"|"$/g, '');
  if (!target) {
    return false;
  }
  return String(header)
    .split(',')
    .map((item) =>
      item
        .trim()
        .replace(/^W\//i, '')
        .replace(/^"|"$/g, '')
    )
    .some((candidate) => candidate === '*' || candidate === target);
}

export async function computeEtag(body) {
  const data = new TextEncoder().encode(String(body));
  const digest = await crypto.subtle.digest('SHA-256', data);
  const bytes = new Uint8Array(digest);
  const binary = Array.from(bytes, (byte) => String.fromCharCode(byte)).join('');
  const encoded = btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
  return `"${encoded}"`;
}

export function runBestEffort(c, promise) {
  const safe = Promise.resolve(promise).catch((error) => {
    console.error('background task failed', error);
  });
  try {
    c.executionCtx.waitUntil(safe);
  } catch {
    // No execution context available (e.g. unit tests); let it run detached.
  }
}

export async function deleteFileKeys(env, keys) {
  if (!env?.FILES) {
    return 0;
  }
  const unique = [
    ...new Set(
      (Array.isArray(keys) ? keys : [])
        .map((key) => String(key || '').trim())
        .filter(Boolean)
    )
  ];
  if (!unique.length) {
    return 0;
  }

  let deleted = 0;
  await Promise.allSettled(
    unique.map(async (key) => {
      try {
        await env.FILES.delete(key);
        deleted += 1;
      } catch (error) {
        console.error('delete R2 object failed', key, error);
      }
    })
  );
  return deleted;
}
