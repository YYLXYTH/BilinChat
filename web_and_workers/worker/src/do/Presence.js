const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';
const PRESENCE_TTL_MS = 90000;

function jsonResponse(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' }
  });
}

function normalizeDeviceId(value) {
  if (value === null || value === undefined) {
    return '';
  }
  return String(value).trim().slice(0, 128);
}

/**
 * In-memory, best-effort device presence registry.
 *
 * Maps userId -> { deviceId -> expiresAt }. Clients touch their device on
 * inbox connect and on every ping (TTL 90s). A single alarm removes expired
 * entries. If the DO is evicted/restarted the map is simply empty until
 * clients touch again (callers treat Presence as optional/defensive).
 */
export class Presence {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.users = new Map();
  }

  prune(now = Date.now()) {
    for (const [userId, devices] of this.users) {
      for (const [deviceId, expiresAt] of devices) {
        if (!(expiresAt > now)) {
          devices.delete(deviceId);
        }
      }
      if (!devices.size) {
        this.users.delete(userId);
      }
    }
  }

  nextExpiry() {
    let next = Infinity;
    for (const devices of this.users.values()) {
      for (const expiresAt of devices.values()) {
        if (expiresAt < next) {
          next = expiresAt;
        }
      }
    }
    return next;
  }

  async scheduleAlarm(expiresAt) {
    try {
      const current = await this.state.storage.getAlarm();
      if (current === null || current === undefined || expiresAt < current) {
        await this.state.storage.setAlarm(expiresAt);
      }
    } catch (error) {
      console.error('Presence scheduleAlarm failed', error);
    }
  }

  async fetch(request) {
    const url = new URL(request.url);

    if (request.headers.get(INTERNAL_AUTH_HEADER) !== 'worker-verified') {
      return jsonResponse({ error: 'Unauthorized' }, 401);
    }

    if (url.pathname === '/touch' && request.method === 'POST') {
      let payload;
      try {
        payload = await request.json();
      } catch {
        return jsonResponse({ error: 'Invalid payload' }, 400);
      }

      const userId = Number(payload?.userId);
      if (!Number.isFinite(userId) || userId <= 0) {
        return jsonResponse({ error: 'Invalid userId' }, 400);
      }

      const deviceId = normalizeDeviceId(payload?.deviceId);
      const now = Date.now();
      const expiresAt = now + PRESENCE_TTL_MS;
      const key = String(Math.floor(userId));

      let devices = this.users.get(key);
      if (!devices) {
        devices = new Map();
        this.users.set(key, devices);
      }
      devices.set(deviceId, expiresAt);
      await this.scheduleAlarm(expiresAt);

      return jsonResponse({ ok: true, expiresAt });
    }

    if (url.pathname === '/online' && request.method === 'POST') {
      let payload;
      try {
        payload = await request.json();
      } catch {
        return jsonResponse({ error: 'Invalid payload' }, 400);
      }

      const userIds = Array.isArray(payload?.userIds) ? payload.userIds : [];
      const now = Date.now();
      this.prune(now);

      const online = {};
      for (const raw of userIds) {
        const userId = Number(raw);
        if (!Number.isFinite(userId) || userId <= 0) {
          continue;
        }
        const key = String(Math.floor(userId));
        const devices = this.users.get(key);
        if (!devices) {
          continue;
        }
        const deviceIds = [];
        for (const [deviceId, expiresAt] of devices) {
          if (expiresAt > now) {
            deviceIds.push(deviceId);
          }
        }
        if (deviceIds.length) {
          online[key] = [...new Set(deviceIds)];
        }
      }

      return jsonResponse({ online });
    }

    return jsonResponse({ error: 'Not found' }, 404);
  }

  async alarm() {
    const now = Date.now();
    this.prune(now);
    const next = this.nextExpiry();
    try {
      if (Number.isFinite(next)) {
        await this.state.storage.setAlarm(next);
      } else {
        await this.state.storage.deleteAlarm();
      }
    } catch (error) {
      console.error('Presence alarm reschedule failed', error);
    }
  }
}
