const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';

function presenceStub(env) {
  if (!env?.PRESENCE) {
    return null;
  }
  return env.PRESENCE.get(env.PRESENCE.idFromName('global'));
}

function internalJsonHeaders() {
  return {
    'content-type': 'application/json',
    [INTERNAL_AUTH_HEADER]: 'worker-verified'
  };
}

/**
 * Mark a user's device as online (TTL 90s). Best-effort; never throws.
 */
export async function touchPresence(env, userId, deviceId = '') {
  try {
    const stub = presenceStub(env);
    if (!stub) {
      return;
    }
    const id = Number(userId);
    if (!Number.isFinite(id) || id <= 0) {
      return;
    }
    const response = await stub.fetch('https://presence/touch', {
      method: 'POST',
      headers: internalJsonHeaders(),
      body: JSON.stringify({
        userId: Math.floor(id),
        deviceId: String(deviceId || '').trim().slice(0, 128)
      })
    });
    if (!response.ok) {
      console.error('touchPresence failed', response.status);
    }
  } catch (error) {
    console.error('touchPresence failed', error);
  }
}

/**
 * Returns `{ [userId]: string[] }` for online devices, or `null` when the
 * Presence service is unavailable so callers can fall back to fanout-all.
 */
export async function fetchOnlineDevices(env, userIds) {
  const stub = presenceStub(env);
  if (!stub || !Array.isArray(userIds) || !userIds.length) {
    return null;
  }
  try {
    const response = await stub.fetch('https://presence/online', {
      method: 'POST',
      headers: internalJsonHeaders(),
      body: JSON.stringify({ userIds })
    });
    if (!response.ok) {
      return null;
    }
    const payload = await response.json();
    if (!payload?.online || typeof payload.online !== 'object') {
      return {};
    }
    return payload.online;
  } catch (error) {
    console.error('fetchOnlineDevices failed', error);
    return null;
  }
}
