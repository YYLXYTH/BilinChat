import { getRuntimeConfig } from '../db.js';
import { parseAllowedPushHosts } from '../runtime-config.js';
import { errorResponse, parseJsonRequest, toISO } from '../utils.js';

const MAX_SUBSCRIPTIONS_PER_USER = 8;
const TOPIC_PATTERN = /^[A-Za-z0-9_-]{16,64}$/;

export function getAllowedPushHosts(settings) {
  return parseAllowedPushHosts(settings?.ntfyAllowedHosts);
}

function parseOptionalText(value, field, maxLength) {
  if (value === undefined || value === null) {
    return { value: null };
  }
  if (typeof value !== 'string' && typeof value !== 'number') {
    return { error: `${field} 参数无效` };
  }
  const text = String(value).trim();
  if (!text) {
    return { value: null };
  }
  if (text.length > maxLength) {
    return { error: `${field} 不能超过 ${maxLength} 个字符` };
  }
  return { value: text };
}

function validateSubscription(settings, payload) {
  const provider = String(payload.provider || 'ntfy').trim().toLowerCase();
  if (provider !== 'ntfy') {
    return { error: '仅支持 ntfy / UnifiedPush 订阅' };
  }

  const endpoint = String(payload.endpoint || '').trim();
  let url;
  try {
    url = new URL(endpoint);
  } catch {
    return { error: '推送地址无效' };
  }

  const hostname = url.hostname.toLowerCase();
  const isLocal = hostname === 'localhost' || hostname === '127.0.0.1';
  const allowLocal = Boolean(settings?.allowLocalPush);

  if (isLocal) {
    if (!allowLocal) {
      return { error: '本地推送地址未启用' };
    }
    if (url.protocol !== 'https:' && url.protocol !== 'http:') {
      return { error: '推送地址必须使用 http 或 https' };
    }
  } else {
    if (url.protocol !== 'https:') {
      return { error: '推送地址必须使用 https' };
    }
    const allowedHosts = getAllowedPushHosts(settings);
    if (!allowedHosts.includes(hostname)) {
      return { error: '推送服务地址不在允许列表中' };
    }
  }

  const topic = String(payload.topic || '').trim();
  if (!TOPIC_PATTERN.test(topic)) {
    return { error: '推送主题格式无效（需 16-64 位字母、数字、下划线或连字符）' };
  }

  const deviceId = parseOptionalText(payload.deviceId, 'deviceId', 128);
  if (deviceId.error) {
    return { error: deviceId.error };
  }
  const platform = parseOptionalText(payload.platform, 'platform', 32);
  if (platform.error) {
    return { error: platform.error };
  }
  const deviceName = parseOptionalText(payload.deviceName, 'deviceName', 128);
  if (deviceName.error) {
    return { error: deviceName.error };
  }

  return {
    provider,
    endpoint: `${url.origin}${url.pathname.replace(/\/+$/, '')}`,
    topic,
    deviceId: deviceId.value,
    platform: platform.value,
    deviceName: deviceName.value
  };
}

function mapSubscription(row) {
  return {
    id: Number(row.id),
    provider: row.provider,
    endpoint: row.endpoint,
    topic: row.topic,
    deviceId: row.device_id || null,
    platform: row.platform || null,
    deviceName: row.device_name || null,
    failureCount: Number(row.failure_count || 0),
    lastError: row.last_error || null,
    disabledAt: toISO(row.disabled_at),
    createdAt: toISO(row.created_at),
    updatedAt: toISO(row.updated_at)
  };
}

export function registerPushRoutes(app) {
  app.get('/api/push/subscriptions', async (c) => {
    const session = c.get('session');
    const { results } = await c.env.DB.prepare(
      `SELECT id,
              provider,
              endpoint,
              topic,
              device_id,
              platform,
              device_name,
              failure_count,
              last_error,
              disabled_at,
              created_at,
              updated_at
       FROM push_subscriptions
       WHERE user_id = ?
       ORDER BY id ASC`
    )
      .bind(session.userId)
      .all();

    return c.json({ subscriptions: results.map(mapSubscription) });
  });

  app.post('/api/push/register', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);
    const settings = await getRuntimeConfig(c.env.DB);
    const subscription = validateSubscription(settings, payload);
    if (subscription.error) {
      return errorResponse(subscription.error, 400, 'VALIDATION');
    }

    const existing = await c.env.DB.prepare(
      `SELECT id
       FROM push_subscriptions
       WHERE user_id = ?
         AND endpoint = ?
         AND topic = ?
       LIMIT 1`
    )
      .bind(session.userId, subscription.endpoint, subscription.topic)
      .all();

    if (!existing.results[0]) {
      const countResult = await c.env.DB.prepare(
        `SELECT COUNT(*) AS total
         FROM push_subscriptions
         WHERE user_id = ?`
      )
        .bind(session.userId)
        .all();
      if (Number(countResult.results[0]?.total || 0) >= MAX_SUBSCRIPTIONS_PER_USER) {
        return errorResponse('推送订阅数量已达上限，请先移除旧设备', 400, 'VALIDATION');
      }
    }

    await c.env.DB.prepare(
      `INSERT INTO push_subscriptions (
         user_id,
         provider,
         endpoint,
         topic,
         device_id,
         platform,
         device_name,
         failure_count,
         last_error,
         disabled_at,
         created_at,
         updated_at
       ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, NULL, NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
       ON CONFLICT(user_id, endpoint, topic) DO UPDATE
       SET provider = excluded.provider,
           device_id = excluded.device_id,
           platform = excluded.platform,
           device_name = excluded.device_name,
           disabled_at = NULL,
           failure_count = 0,
           last_error = NULL,
           updated_at = CURRENT_TIMESTAMP`
    )
      .bind(
        session.userId,
        subscription.provider,
        subscription.endpoint,
        subscription.topic,
        subscription.deviceId,
        subscription.platform,
        subscription.deviceName
      )
      .run();

    return c.json({ ok: true, subscription });
  });

  app.delete('/api/push/register', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);
    const endpoint = String(payload.endpoint || c.req.query('endpoint') || '').trim();
    const topic = String(payload.topic || c.req.query('topic') || '').trim();
    const deviceId = String(payload.deviceId || c.req.query('deviceId') || '').trim();

    if (!endpoint && !topic && !deviceId) {
      return errorResponse('请提供要移除的推送订阅', 400, 'VALIDATION');
    }

    const filters = ['user_id = ?'];
    const binds = [session.userId];
    if (endpoint) {
      filters.push('endpoint = ?');
      binds.push(endpoint.replace(/\/+$/, ''));
    }
    if (topic) {
      filters.push('topic = ?');
      binds.push(topic);
    }
    if (deviceId) {
      filters.push('device_id = ?');
      binds.push(deviceId);
    }

    await c.env.DB.prepare(
      `DELETE FROM push_subscriptions WHERE ${filters.join(' AND ')}`
    )
      .bind(...binds)
      .run();

    return c.json({ ok: true });
  });
}
