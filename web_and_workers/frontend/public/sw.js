/* BilinChat PWA service worker: 安装能力、通知点击聚焦，以及 /files/ 媒体缓存。 */
const MEDIA_CACHE_NAME = 'bilinchat-media-v1';
const MEDIA_CACHE_HEADER = 'x-bilinchat-cached-at';

self.addEventListener('install', () => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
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

function isCacheableMediaRequest(request) {
  try {
    if (!request || request.method !== 'GET') {
      return false;
    }
    if (request.headers?.has('Range')) {
      return false;
    }
    const url = new URL(request.url);
    return url.origin === self.location.origin && url.pathname.startsWith('/files/');
  } catch {
    return false;
  }
}

async function storeMediaResponse(cache, request, response) {
  if (!cache || !response?.ok || response.type !== 'basic') {
    return;
  }
  try {
    const headers = new Headers(response.headers);
    headers.set(MEDIA_CACHE_HEADER, String(Date.now()));
    const blob = await response.clone().blob();
    const tagged = new Response(blob, {
      status: response.status,
      statusText: response.statusText,
      headers
    });
    await cache.put(request, tagged);
  } catch {
    // 忽略缓存写入失败（配额、不可缓存响应等）
  }
}

async function handleMediaRequest(request) {
  let cache = null;
  try {
    cache = await caches.open(MEDIA_CACHE_NAME);
  } catch {
    cache = null;
  }

  if (cache) {
    try {
      const cached = await cache.match(request);
      if (cached) {
        return cached;
      }
    } catch {
      // 继续走网络
    }
  }

  try {
    const response = await fetch(request);
    if (cache) {
      await storeMediaResponse(cache, request, response);
    }
    return response;
  } catch (error) {
    if (cache) {
      try {
        const cached = await cache.match(request);
        if (cached) {
          return cached;
        }
      } catch {
        // 忽略缓存读取失败
      }
    }
    throw error;
  }
}

self.addEventListener('fetch', (event) => {
  if (!isCacheableMediaRequest(event.request)) {
    return;
  }
  event.respondWith(handleMediaRequest(event.request));
});
