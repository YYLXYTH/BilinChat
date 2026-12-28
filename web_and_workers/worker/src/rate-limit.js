/**
 * Fixed-window rate limiter backed by the SESSIONS KV namespace.
 * Fails open when KV is unavailable or errors out.
 */
export async function checkRateLimit(
  env,
  { bucket, key, limit, windowSeconds = 300 }
) {
  const safeLimit = Math.max(1, Math.floor(Number(limit) || 1));
  const safeWindow = Math.max(1, Math.floor(Number(windowSeconds) || 300));
  const kv = env?.SESSIONS;
  if (!kv) {
    return { allowed: true, remaining: safeLimit, retryAfter: 0 };
  }

  const storageKey = `rl:${bucket}:${key}`;
  let current = 0;
  try {
    const raw = await kv.get(storageKey);
    const parsed = Number(raw);
    current = Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed) : 0;
  } catch (error) {
    console.error('rate limit read failed', error);
    return { allowed: true, remaining: safeLimit, retryAfter: 0 };
  }

  if (current >= safeLimit) {
    return { allowed: false, remaining: 0, retryAfter: safeWindow };
  }

  try {
    await kv.put(storageKey, String(current + 1), {
      // Cloudflare KV requires expirationTtl >= 60 seconds.
      expirationTtl: Math.max(60, safeWindow)
    });
  } catch (error) {
    console.error('rate limit write failed', error);
  }

  return { allowed: true, remaining: Math.max(0, safeLimit - current - 1), retryAfter: 0 };
}

export function clientIp(c) {
  const direct = String(c.req.header('cf-connecting-ip') || '').trim();
  if (direct) {
    return direct;
  }
  const forwarded = String(c.req.header('x-forwarded-for') || '').split(',')[0].trim();
  return forwarded || 'local';
}
