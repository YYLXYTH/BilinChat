/* BilinChat PWA service worker: 安装能力、通知点击聚焦，以及 /files/ 媒体缓存。
 *
 * 缓存策略：
 * - 图片 / 音频：自动缓存（Cache API，LRU 预算，仅淘汰 auto 条目）。
 * - 视频 / 其他附件：仅在页面显式下载后由页面写入 manual 条目；SW 绝不自动缓存。
 * - 任意带 download=1 的请求：不自动缓存。
 * - Range：优先从完整缓存条目合成单段 206；可自动缓存的图片/音频未命中时抓取完整文件；
 *   视频/其他未命中直接走网络；多段 Range 直接回退网络；不缓存 206。
 */
const MEDIA_CACHE_NAME = 'bilinchat-media-v2';
const LEGACY_MEDIA_CACHE_NAMES = ['bilinchat-media-v1'];
const MEDIA_CACHE_HEADER = 'x-bilinchat-cached-at';
const MEDIA_CACHE_KIND_HEADER = 'x-bilinchat-cache-kind';
const MEDIA_KIND_AUTO = 'auto';
const MEDIA_KIND_MANUAL = 'manual';
const MAX_AUTO_CACHE_BYTES = 100 * 1024 * 1024;
const MAX_AUTO_BODY_BYTES = 50 * 1024 * 1024;

self.addEventListener('install', () => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      try {
        await migrateLegacyMediaCaches();
      } catch {
        // 忽略旧缓存迁移失败
      }
      await self.clients.claim();
    })()
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = event.notification?.data?.url || '/';
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      for (const client of clients) {
        if ('focus' in client) {
          if ('navigate' in client && target && target !== '/') {
            client.navigate(target).catch(() => {});
          }
          return client.focus();
        }
      }
      if (self.clients.openWindow) {
        return self.clients.openWindow(target);
      }
      return undefined;
    })
  );
});

function normalizeContentType(value) {
  return String(value || '')
    .split(';')[0]
    .trim()
    .toLowerCase();
}

function isAutoCacheableType(contentType) {
  const type = normalizeContentType(contentType);
  return type.startsWith('image/') || type.startsWith('audio/');
}

function isDownloadUrl(url) {
  try {
    return new URL(url).searchParams.get('download') === '1';
  } catch {
    return false;
  }
}

function isSameOriginFilesUrl(url) {
  try {
    const parsed = new URL(url);
    return parsed.origin === self.location.origin && parsed.pathname.startsWith('/files/');
  } catch {
    return false;
  }
}

function isCacheableMediaRequest(request) {
  try {
    if (!request || request.method !== 'GET') {
      return false;
    }
    return isSameOriginFilesUrl(request.url);
  } catch {
    return false;
  }
}

function parseRangeHeader(header, size) {
  const text = String(header || '').trim();
  if (!text) {
    return { type: 'none' };
  }
  if (text.includes(',')) {
    return { type: 'multi' };
  }
  const match = /^bytes=(\d*)-(\d*)$/i.exec(text);
  if (!match) {
    return { type: 'invalid' };
  }
  const startRaw = match[1];
  const endRaw = match[2];
  if (!startRaw && !endRaw) {
    return { type: 'invalid' };
  }
  if (!Number.isFinite(size) || size <= 0) {
    return { type: 'invalid' };
  }
  if (!startRaw) {
    const suffix = Number(endRaw);
    if (!Number.isFinite(suffix) || suffix <= 0) {
      return { type: 'invalid' };
    }
    const length = Math.min(Math.floor(suffix), size);
    const offset = size - length;
    return { type: 'range', start: offset, end: size - 1, length };
  }
  const start = Number(startRaw);
  if (!Number.isFinite(start) || start < 0 || start >= size) {
    return { type: 'invalid' };
  }
  let end = endRaw === '' ? size - 1 : Number(endRaw);
  if (!Number.isFinite(end) || end < start) {
    return { type: 'invalid' };
  }
  end = Math.min(Math.floor(end), size - 1);
  const offset = Math.floor(start);
  return { type: 'range', start: offset, end, length: end - offset + 1 };
}

function rangeNotSatisfiable(size) {
  const headers = new Headers();
  headers.set('Content-Range', `bytes */${size}`);
  headers.set('Accept-Ranges', 'bytes');
  return new Response(null, { status: 416, statusText: 'Range Not Satisfiable', headers });
}

function buildRangeResponse(buffer, sourceHeaders, rangeHeader) {
  const size = buffer.byteLength;
  const parsed = parseRangeHeader(rangeHeader, size);
  if (parsed.type === 'multi') {
    return null;
  }
  if (parsed.type === 'invalid' || parsed.type === 'none') {
    return rangeNotSatisfiable(size);
  }
  const headers = new Headers(sourceHeaders || {});
  headers.set('Content-Range', `bytes ${parsed.start}-${parsed.end}/${size}`);
  headers.set('Content-Length', String(parsed.length));
  headers.set('Accept-Ranges', 'bytes');
  headers.delete('Content-Encoding');
  const slice = buffer.slice(parsed.start, parsed.end + 1);
  return new Response(slice, {
    status: 206,
    statusText: 'Partial Content',
    headers
  });
}

function responseCacheKind(response, url) {
  const header = String(response?.headers?.get(MEDIA_CACHE_KIND_HEADER) || '')
    .trim()
    .toLowerCase();
  if (header === MEDIA_KIND_AUTO || header === MEDIA_KIND_MANUAL) {
    return header;
  }
  if (isDownloadUrl(url)) {
    return MEDIA_KIND_MANUAL;
  }
  return isAutoCacheableType(response?.headers?.get('content-type'))
    ? MEDIA_KIND_AUTO
    : MEDIA_KIND_MANUAL;
}

async function responseBytes(response) {
  if (!response) {
    return 0;
  }
  try {
    const header = Number(response.headers?.get('content-length'));
    if (Number.isFinite(header) && header > 0) {
      return header;
    }
  } catch {
    // fall back to blob size
  }
  try {
    const blob = await response.clone().blob();
    return Number(blob?.size || 0);
  } catch {
    return 0;
  }
}

async function openMediaCache() {
  try {
    return await caches.open(MEDIA_CACHE_NAME);
  } catch {
    return null;
  }
}

async function pruneAutoCache(cache) {
  if (!cache) {
    return;
  }
  try {
    const requests = await cache.keys();
    const entries = [];
    let total = 0;
    for (const request of requests) {
      try {
        const response = await cache.match(request);
        if (!response) {
          continue;
        }
        if (responseCacheKind(response, request.url) !== MEDIA_KIND_AUTO) {
          continue;
        }
        const bytes = await responseBytes(response);
        const cachedAt = Number(response.headers?.get(MEDIA_CACHE_HEADER) || 0) || 0;
        total += bytes;
        entries.push({ request, bytes, cachedAt });
      } catch {
        // skip unreadable entries
      }
    }
    if (total <= MAX_AUTO_CACHE_BYTES) {
      return;
    }
    entries.sort((left, right) => left.cachedAt - right.cachedAt);
    for (const entry of entries) {
      if (total <= MAX_AUTO_CACHE_BYTES) {
        break;
      }
      try {
        if (await cache.delete(entry.request)) {
          total -= entry.bytes;
        }
      } catch {
        // keep pruning the rest
      }
    }
  } catch {
    // 忽略缓存清理失败
  }
}

function isAutoCacheableNetworkResponse(response, url) {
  if (!response?.ok || response.status !== 200 || response.type !== 'basic') {
    return false;
  }
  if (response.headers?.has('content-range')) {
    return false;
  }
  if (isDownloadUrl(url)) {
    return false;
  }
  return isAutoCacheableType(response.headers?.get('content-type'));
}

async function existingEntryIsManual(cache, url) {
  const existing = await findCachedMedia(cache, url);
  if (!existing) {
    return false;
  }
  return responseCacheKind(existing, url) === MEDIA_KIND_MANUAL;
}

async function storeAutoResponse(cache, url, response) {
  if (!cache || !isAutoCacheableNetworkResponse(response, url)) {
    return false;
  }
  try {
    if (await existingEntryIsManual(cache, url)) {
      return false;
    }
    const declaredLength = Number(response.headers?.get('content-length') || 0);
    if (Number.isFinite(declaredLength) && declaredLength > MAX_AUTO_BODY_BYTES) {
      return false;
    }
    const blob = await response.blob();
    if (!blob || blob.size <= 0 || blob.size > MAX_AUTO_BODY_BYTES) {
      return false;
    }
    if (await existingEntryIsManual(cache, url)) {
      return false;
    }
    const headers = new Headers(response.headers);
    headers.set(MEDIA_CACHE_HEADER, String(Date.now()));
    headers.set(MEDIA_CACHE_KIND_HEADER, MEDIA_KIND_AUTO);
    const tagged = new Response(blob, {
      status: 200,
      statusText: response.statusText || 'OK',
      headers
    });
    await cache.put(new Request(url), tagged);
    await pruneAutoCache(cache);
    return true;
  } catch {
    return false;
  }
}

async function findCachedMedia(cache, url) {
  if (!cache) {
    return null;
  }
  try {
    return (await cache.match(url)) || (await cache.match(new Request(url)));
  } catch {
    return null;
  }
}

async function migrateLegacyMediaCaches() {
  if (typeof caches === 'undefined') {
    return;
  }
  const v2 = await openMediaCache();
  if (!v2) {
    return;
  }
  for (const name of LEGACY_MEDIA_CACHE_NAMES) {
    let legacy = null;
    try {
      if (typeof caches.has === 'function' && !(await caches.has(name))) {
        continue;
      }
      legacy = await caches.open(name);
    } catch {
      legacy = null;
    }
    if (!legacy) {
      continue;
    }
    try {
      const requests = await legacy.keys();
      for (const request of requests) {
        try {
          const response = await legacy.match(request);
          if (!response) {
            continue;
          }
          const complete =
            response.status === 200 &&
            !response.headers?.has('content-range');
          if (!complete) {
            continue;
          }
          const url = request.url;
          const type = response.headers?.get('content-type');
          let kind = '';
          if (isDownloadUrl(url)) {
            kind = MEDIA_KIND_MANUAL;
          } else if (isAutoCacheableType(type)) {
            kind = MEDIA_KIND_AUTO;
          }
          if (!kind) {
            continue;
          }
          if (await findCachedMedia(v2, url)) {
            continue;
          }
          const blob = await response.blob();
          if (!blob || blob.size <= 0) {
            continue;
          }
          const headers = new Headers(response.headers);
          headers.set(MEDIA_CACHE_KIND_HEADER, kind);
          if (!headers.get(MEDIA_CACHE_HEADER)) {
            headers.set(MEDIA_CACHE_HEADER, String(Date.now()));
          }
          const tagged = new Response(blob, {
            status: 200,
            statusText: response.statusText || 'OK',
            headers
          });
          await v2.put(new Request(url), tagged);
        } catch {
          // skip individual entries
        }
      }
    } catch {
      // ignore legacy cache read failures
    }
    try {
      await caches.delete(name);
    } catch {
      // ignore delete failures
    }
  }
  await pruneAutoCache(v2);
}

async function fetchFullAutoMedia(request) {
  const url = request.url;
  if (isDownloadUrl(url)) {
    return null;
  }
  let head = null;
  try {
    head = await fetch(url, {
      method: 'HEAD',
      credentials: request.credentials,
      cache: 'no-store'
    });
  } catch {
    return null;
  }
  if (!head?.ok) {
    return null;
  }
  const headType = head.headers?.get('content-type');
  if (!isAutoCacheableType(headType)) {
    return null;
  }
  const headers = new Headers(request.headers);
  headers.delete('range');
  headers.delete('if-range');
  let full = null;
  try {
    full = await fetch(url, {
      method: 'GET',
      credentials: request.credentials,
      headers
    });
  } catch {
    return null;
  }
  if (!isAutoCacheableNetworkResponse(full, url)) {
    try {
      await full?.body?.cancel?.();
    } catch {
      // ignore
    }
    return null;
  }
  try {
    const declaredLength = Number(full.headers?.get('content-length') || 0);
    if (Number.isFinite(declaredLength) && declaredLength > MAX_AUTO_BODY_BYTES) {
      return null;
    }
    const buffer = await full.arrayBuffer();
    if (!buffer || buffer.byteLength <= 0 || buffer.byteLength > MAX_AUTO_BODY_BYTES) {
      return null;
    }
    return { buffer, headers: full.headers };
  } catch {
    return null;
  }
}

async function handleRangeRequest(request, cache, rangeHeader) {
  if (rangeHeader.includes(',')) {
    return fetch(request);
  }
  const cached = await findCachedMedia(cache, request.url);
  if (cached) {
    try {
      const buffer = await cached.arrayBuffer();
      const rangeResponse = buildRangeResponse(buffer, cached.headers, rangeHeader);
      return rangeResponse || fetch(request);
    } catch {
      // 缓存条目损坏，继续走网络
    }
  }
  if (isDownloadUrl(request.url)) {
    return fetch(request);
  }
  let probeType = '';
  try {
    const head = await fetch(request.url, {
      method: 'HEAD',
      credentials: request.credentials,
      cache: 'no-store'
    });
    if (head?.ok) {
      probeType = head.headers?.get('content-type') || '';
    }
  } catch {
    probeType = '';
  }
  if (!isAutoCacheableType(probeType)) {
    return fetch(request);
  }
  const full = await fetchFullAutoMedia(request);
  if (!full) {
    return fetch(request);
  }
  if (cache) {
    try {
      if (!(await existingEntryIsManual(cache, request.url))) {
        const headers = new Headers(full.headers);
        headers.set(MEDIA_CACHE_HEADER, String(Date.now()));
        headers.set(MEDIA_CACHE_KIND_HEADER, MEDIA_KIND_AUTO);
        const tagged = new Response(full.buffer.slice(0), {
          status: 200,
          statusText: 'OK',
          headers
        });
        await cache.put(new Request(request.url), tagged);
        await pruneAutoCache(cache);
      }
    } catch {
      // 缓存写入失败仍然返回本次 Range 内容
    }
  }
  const rangeResponse = buildRangeResponse(
    full.buffer,
    full.headers,
    rangeHeader
  );
  return rangeResponse || fetch(request);
}

async function handleMediaRequest(request, event) {
  const cache = await openMediaCache();
  const rangeHeader = request.headers?.get('range') || '';

  if (!rangeHeader) {
    const cached = await findCachedMedia(cache, request.url);
    if (cached) {
      return cached;
    }
  }

  if (rangeHeader) {
    return handleRangeRequest(request, cache, rangeHeader);
  }

  const response = await fetch(request);
  if (cache && isAutoCacheableNetworkResponse(response, request.url)) {
    try {
      const clone = response.clone();
      const task = storeAutoResponse(cache, request.url, clone).catch(() => {});
      if (event && typeof event.waitUntil === 'function') {
        event.waitUntil(task);
      }
    } catch {
      // 克隆失败时直接返回网络响应
    }
  }
  return response;
}

self.addEventListener('fetch', (event) => {
  if (!isCacheableMediaRequest(event.request)) {
    return;
  }
  event.respondWith(handleMediaRequest(event.request, event));
});
