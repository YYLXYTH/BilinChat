const STORAGE_KEY_PATTERN = /^(attachments|avatars)\/[A-Za-z0-9/_\-.]+$/;

export function isValidStorageKey(key, prefix = null) {
  if (typeof key !== 'string') {
    return false;
  }
  const trimmed = key.trim();
  if (!trimmed || trimmed.length > 512 || trimmed.includes('..') || trimmed.includes('//')) {
    return false;
  }
  if (!STORAGE_KEY_PATTERN.test(trimmed)) {
    return false;
  }
  if (prefix && !trimmed.startsWith(`${prefix}/`)) {
    return false;
  }
  return true;
}

export async function validateMessageAttachment(env, attachment) {
  if (!attachment || typeof attachment !== 'object') {
    return { ok: false, message: '附件参数无效' };
  }
  const key = String(attachment.key || '').trim();
  if (!isValidStorageKey(key, 'attachments')) {
    return { ok: false, message: '附件参数无效' };
  }
  if (!env?.FILES) {
    return { ok: false, message: '文件存储未配置', status: 503, code: 'UPLOAD_FAILED' };
  }
  try {
    const head = await env.FILES.head(key);
    if (!head) {
      return { ok: false, message: '附件文件不存在或已过期', code: 'NOT_FOUND' };
    }
  } catch (error) {
    console.error('attachment verification failed', error);
    return { ok: false, message: '附件校验失败，请稍后重试', status: 500, code: 'INTERNAL' };
  }
  return { ok: true, key };
}

export async function validateAvatarKey(env, key, userId) {
  if (key === null || key === undefined || key === '') {
    return { ok: true, key: null };
  }
  const clean = String(key).trim();
  if (!isValidStorageKey(clean, 'avatars')) {
    return { ok: false, message: '头像参数无效' };
  }
  if (!env?.FILES) {
    return { ok: false, message: '文件存储未配置', status: 503, code: 'UPLOAD_FAILED' };
  }
  try {
    const head = await env.FILES.head(clean);
    if (!head) {
      return { ok: false, message: '头像文件不存在或已过期', code: 'NOT_FOUND' };
    }
    const uploader = String(head.customMetadata?.uploader || '').trim();
    if (uploader && String(userId) !== uploader) {
      return { ok: false, message: '只能使用自己上传的头像文件', status: 403, code: 'FORBIDDEN' };
    }
  } catch (error) {
    console.error('avatar verification failed', error);
    return { ok: false, message: '头像校验失败，请稍后重试', status: 500, code: 'INTERNAL' };
  }
  return { ok: true, key: clean };
}

export async function isKeyReferenced(db, key) {
  if (!db || !key) {
    return false;
  }
  const { results } = await db
    .prepare(
      `SELECT 1 AS hit
       FROM messages
       WHERE attachment_key = ?
         AND deleted_at IS NULL
       UNION ALL
       SELECT 1 AS hit
       FROM channels
       WHERE avatar_key = ?
         AND deleted_at IS NULL
       UNION ALL
       SELECT 1 AS hit
       FROM users
       WHERE avatar_key = ?
       LIMIT 1`
    )
    .bind(key, key, key)
    .all();
  return results.length > 0;
}

export async function drainPendingR2Deletes(env, { limit = 100 } = {}) {
  const result = { deleted: 0, skipped: 0, errors: 0, remaining: 0 };
  if (!env?.DB) {
    return result;
  }
  const { results } = await env.DB.prepare(
    `SELECT object_key
     FROM pending_r2_delete
     WHERE next_retry_at <= CURRENT_TIMESTAMP
     ORDER BY next_retry_at ASC
     LIMIT ?`
  )
    .bind(Math.max(1, Math.min(500, Math.floor(Number(limit) || 100))))
    .all();

  for (const row of results) {
    const key = String(row.object_key || '');
    if (!key || !isValidStorageKey(key)) {
      await env.DB.prepare('DELETE FROM pending_r2_delete WHERE object_key = ?')
        .bind(row.object_key)
        .run()
        .catch(() => {});
      continue;
    }
    try {
      if (await isKeyReferenced(env.DB, key)) {
        await env.DB.prepare('DELETE FROM pending_r2_delete WHERE object_key = ?')
          .bind(key)
          .run();
        result.skipped += 1;
        continue;
      }
      if (!env.FILES) {
        await env.DB.prepare(
          `UPDATE pending_r2_delete
           SET retry_count = retry_count + 1,
               next_retry_at = datetime('now', '+6 hours'),
               last_error = 'r2_binding_missing',
               updated_at = CURRENT_TIMESTAMP
           WHERE object_key = ?`
        )
          .bind(key)
          .run();
        result.errors += 1;
        continue;
      }
      await env.FILES.delete(key);
      await env.DB.prepare('DELETE FROM pending_r2_delete WHERE object_key = ?')
        .bind(key)
        .run();
      result.deleted += 1;
    } catch (error) {
      result.errors += 1;
      const message = String(error?.message || error || 'r2_delete_failed').slice(0, 300);
      await env.DB.prepare(
        `UPDATE pending_r2_delete
         SET retry_count = retry_count + 1,
             next_retry_at = datetime('now', CASE WHEN retry_count >= 4 THEN '+6 hours' ELSE '+15 minutes' END),
             last_error = ?,
             updated_at = CURRENT_TIMESTAMP
         WHERE object_key = ?`
      )
        .bind(message, key)
        .run()
        .catch(() => {});
    }
  }

  const countRow = await env.DB.prepare('SELECT COUNT(*) AS total FROM pending_r2_delete')
    .all()
    .catch(() => ({ results: [{ total: 0 }] }));
  result.remaining = Number(countRow.results?.[0]?.total || 0);
  return result;
}

/**
 * Queue R2 objects for reference-checked deletion and try to drain them now.
 * Never deletes a key that is still referenced by a live message, channel avatar or user avatar.
 */
export async function scheduleR2Delete(env, keys) {
  if (!env?.DB) {
    return { deleted: 0, skipped: 0, errors: 0, remaining: 0 };
  }
  const unique = [
    ...new Set(
      (Array.isArray(keys) ? keys : [])
        .map((key) => String(key || '').trim())
        .filter((key) => key && isValidStorageKey(key))
    )
  ];
  if (!unique.length) {
    return { deleted: 0, skipped: 0, errors: 0, remaining: 0 };
  }
  await env.DB.batch(
    unique.map((key) =>
      env.DB.prepare(
        `INSERT OR IGNORE INTO pending_r2_delete (object_key)
         VALUES (?)`
      ).bind(key)
    )
  );
  return drainPendingR2Deletes(env, { limit: 100 });
}
