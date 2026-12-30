import { Hono } from 'hono';
import { cors } from 'hono/cors';
import {
  createSession,
  deleteSession,
  getSession,
  hashPassword,
  isValidUsername,
  normalizeUsername,
  putSession,
  validateNewPassword,
  verifyPassword
} from './auth.js';
import { getSiteSettings, getUserByUsername } from './db.js';
import { ApiError } from './errors.js';
import { validateAvatarKey, scheduleR2Delete } from './files.js';
import { adminMiddleware, authMiddleware } from './middleware.js';
import { kickUserSockets, notifyUsersEvent } from './notifications.js';
import { mapRoomSettings } from './room-settings.js';
import { buildFeatures } from './runtime-config.js';
import { registerAdminRoutes } from './api/admin.js';
import { registerCallRoutes } from './api/calls.js';
import { auditMiddleware, registerExtrasRoutes } from './api/extras.js';
import { registerChannelRoutes } from './api/channels.js';
import { registerDmRoutes } from './api/dm.js';
import { registerMessageRoutes } from './api/messages.js';
import { registerRoomExtrasRoutes } from './api/room-extras.js';
import { registerPushRoutes } from './api/push.js';
import { registerReadRoutes } from './api/reads.js';
import { registerSyncRoutes } from './api/sync.js';
import { registerUploadRoutes } from './api/upload.js';
import { CallRoom } from './do/CallRoom.js';
import { ChannelRoom } from './do/ChannelRoom.js';
import { Presence } from './do/Presence.js';
import { Scheduler } from './do/Scheduler.js';
import { UserInbox } from './do/UserInbox.js';
import { runScheduledGc } from './gc.js';
import { checkRateLimit, clientIp } from './rate-limit.js';
import {
  computeEtag,
  errorResponse,
  ifNoneMatchMatches,
  parseJsonRequest,
  publicFileUrl,
  runBestEffort as runBestEffortSafe,
  toISO
} from './utils.js';

const app = new Hono();
const INTERNAL_AUTH_HEADER = 'x-bilinchat-internal-auth';
const VERIFIED_USER_ID_HEADER = 'x-bilinchat-verified-user-id';
const VERIFIED_IS_ADMIN_HEADER = 'x-bilinchat-verified-is-admin';
const VERIFIED_AT_HEADER = 'x-bilinchat-verified-at';

const LOGIN_RATE_LIMIT = 20;
const REGISTER_RATE_LIMIT = 10;
const AUTH_RATE_WINDOW_SECONDS = 300;

function publicSite(settings, env, bootstrapRequired = false) {
  return {
    siteName: settings.siteName,
    siteIconUrl: settings.siteIconUrl,
    allowPublicRegister: settings.allowPublicRegister,
    bootstrapRequired,
    features: buildFeatures(settings, env)
  };
}

async function needsBootstrap(db) {
  const { results } = await db.prepare('SELECT COUNT(*) AS total FROM users').all();
  return Number(results?.[0]?.total || 0) === 0;
}

async function insertRegisteredUser(
  db,
  { username, displayName, passwordHash, passwordSalt, registrationInviteId = null, bootstrapOnly = false }
) {
  const safeDisplayName = String(displayName || username).trim().slice(0, 64) || username;
  const statement = bootstrapOnly
    ? db
        .prepare(
          `INSERT INTO users (
             username,
             username_lower,
             display_name,
             password_hash,
             password_salt,
             registration_invite_id,
             is_admin
           )
           SELECT ?, ?, ?, ?, ?, ?, 1
           WHERE NOT EXISTS (SELECT 1 FROM users)`
        )
        .bind(
          username,
          normalizeUsername(username),
          safeDisplayName,
          passwordHash,
          passwordSalt,
          registrationInviteId
        )
    : db
        .prepare(
          `INSERT INTO users (
             username,
             username_lower,
             display_name,
             password_hash,
             password_salt,
             registration_invite_id,
             is_admin
           )
           SELECT ?, ?, ?, ?, ?, ?, CASE WHEN EXISTS (SELECT 1 FROM users) THEN 0 ELSE 1 END`
        )
        .bind(
          username,
          normalizeUsername(username),
          safeDisplayName,
          passwordHash,
          passwordSalt,
          registrationInviteId
        );
  const result = await statement.run();
  return {
    userId: Number(result.meta?.last_row_id || 0),
    changes: Number(result.meta?.changes || 0)
  };
}

async function enforceRateLimit(c, { bucket, limit, key }) {
  const rate = await checkRateLimit(c.env, {
    bucket,
    key,
    limit,
    windowSeconds: AUTH_RATE_WINDOW_SECONDS
  });
  if (rate.allowed) {
    return null;
  }
  return errorResponse('操作太频繁，请稍后再试', 429, 'RATE_LIMITED', {
    'Retry-After': String(rate.retryAfter)
  });
}

app.use(
  '/api/*',
  cors({
    origin: '*',
    allowHeaders: [
      'Content-Type',
      'Authorization',
      'If-None-Match',
      'X-Device-Id',
      'Range',
      'X-Media-Control'
    ],
    exposeHeaders: ['ETag', 'Retry-After', 'Content-Range', 'Accept-Ranges'],
    allowMethods: ['GET', 'POST', 'PATCH', 'DELETE', 'OPTIONS']
  })
);

app.get('/api/health', async (c) => {
  try {
    const { results } = await c.env.DB.prepare('SELECT 1 AS ok').all();
    if (Number(results?.[0]?.ok) === 1) {
      return c.json({ ok: true, db: 'ok' });
    }
  } catch (error) {
    console.error('health check failed', error);
  }
  return c.json({ ok: false, db: 'error' }, 503);
});

app.get('/api/site', async (c) => {
  const [settings, bootstrapRequired] = await Promise.all([
    getSiteSettings(c.env.DB),
    needsBootstrap(c.env.DB)
  ]);
  return c.json({
    site: publicSite(settings, c.env, bootstrapRequired)
  });
});

app.get('/api/register-links/:token', async (c) => {
  const token = String(c.req.param('token') || '').trim();
  if (!token) {
    return errorResponse('注册链接不存在', 404);
  }

  const site = await getSiteSettings(c.env.DB);
  const invite = await c.env.DB.prepare(
    `SELECT id, note, created_at, consumed_at, deleted_at
     FROM registration_invites
     WHERE token = ?
     LIMIT 1`
  )
    .bind(token)
    .all();

  const row = invite.results[0];
  if (!row || row.deleted_at || row.consumed_at) {
    return errorResponse('注册链接已失效', 404);
  }

  return c.json({
    site: {
      siteName: site.siteName,
      siteIconUrl: site.siteIconUrl,
      allowPublicRegister: site.allowPublicRegister
    },
    invite: {
      note: row.note || '',
      createdAt: toISO(row.created_at)
    }
  });
});

app.post('/api/register-links/:token/register', async (c) => {
  const rateLimited = await enforceRateLimit(c, {
    bucket: 'register',
    limit: REGISTER_RATE_LIMIT,
    key: clientIp(c)
  });
  if (rateLimited) {
    return rateLimited;
  }

  const token = String(c.req.param('token') || '').trim();
  const payload = await parseJsonRequest(c.req.raw);
  const username = String(payload.username || '').trim();
  const password = String(payload.password || '');
  const displayName = String(payload.displayName || username).trim();

  if (!token) {
    return errorResponse('注册链接不存在', 404);
  }
  if (!isValidUsername(username)) {
    return errorResponse('用户名需为 1-32 位字母、数字、中文、点、下划线或短横线');
  }
  const passwordError = validateNewPassword(password);
  if (passwordError) {
    return errorResponse(passwordError);
  }

  const inviteQuery = await c.env.DB.prepare(
    `SELECT id, consumed_at, deleted_at
     FROM registration_invites
     WHERE token = ?
     LIMIT 1`
  )
    .bind(token)
    .all();

  const invite = inviteQuery.results[0];
  if (!invite || invite.deleted_at || invite.consumed_at) {
    return errorResponse('注册链接已失效', 400);
  }

  const claimed = await c.env.DB.prepare(
    `UPDATE registration_invites
     SET consumed_at = CURRENT_TIMESTAMP
     WHERE id = ? AND consumed_at IS NULL AND deleted_at IS NULL`
  )
    .bind(Number(invite.id))
    .run();
  if (!claimed.meta?.changes) {
    return errorResponse('注册链接已被使用', 400);
  }

  const hashed = await hashPassword(password);
  try {
    const created = await insertRegisteredUser(c.env.DB, {
      username,
      displayName,
      passwordHash: hashed.hash,
      passwordSalt: hashed.salt,
      registrationInviteId: Number(invite.id)
    });
    await c.env.DB.prepare(
      'UPDATE registration_invites SET consumed_by_user_id = ? WHERE id = ?'
    )
      .bind(created.userId, Number(invite.id))
      .run();
  } catch (error) {
    await c.env.DB.prepare(
      'UPDATE registration_invites SET consumed_at = NULL, consumed_by_user_id = NULL WHERE id = ?'
    )
      .bind(Number(invite.id))
      .run();
    if (String(error.message).includes('UNIQUE')) {
      throw new ApiError('用户名已存在或注册链接已被使用');
    }
    throw error;
  }

  return c.json({ ok: true });
});

app.post('/api/auth/login', async (c) => {
  const rateLimited = await enforceRateLimit(c, {
    bucket: 'login',
    limit: LOGIN_RATE_LIMIT,
    key: clientIp(c)
  });
  if (rateLimited) {
    return rateLimited;
  }

  const payload = await parseJsonRequest(c.req.raw);
  const username = String(payload.username || '').trim();
  const password = String(payload.password || '');
  if (!username || !password) {
    return errorResponse('请输入用户名和密码');
  }

  const user = await getUserByUsername(c.env.DB, username);
  if (!user || Number(user.is_disabled)) {
    return errorResponse('账号或密码错误', 401);
  }

  const valid = await verifyPassword(password, user.password_hash, user.password_salt);
  if (!valid) {
    return errorResponse('账号或密码错误', 401);
  }

  const session = await createSession(c.env, user);
  return c.json({
    token: session.token,
    session
  });
});

app.post('/api/auth/register', async (c) => {
  const rateLimited = await enforceRateLimit(c, {
    bucket: 'register',
    limit: REGISTER_RATE_LIMIT,
    key: clientIp(c)
  });
  if (rateLimited) {
    return rateLimited;
  }

  const [site, bootstrapRequired] = await Promise.all([
    getSiteSettings(c.env.DB),
    needsBootstrap(c.env.DB)
  ]);
  if (!site.allowPublicRegister && !bootstrapRequired) {
    return errorResponse('公开注册未开放', 403);
  }

  const payload = await parseJsonRequest(c.req.raw);
  const username = String(payload.username || '').trim();
  const password = String(payload.password || '');
  const displayName = String(payload.displayName || username).trim().slice(0, 64) || username;

  if (!isValidUsername(username)) {
    return errorResponse('用户名需为 1-32 位字母、数字、中文、点、下划线或短横线');
  }
  const passwordError = validateNewPassword(password);
  if (passwordError) {
    return errorResponse(passwordError);
  }

  const hashed = await hashPassword(password);
  let created;
  try {
    created = await insertRegisteredUser(c.env.DB, {
      username,
      displayName,
      passwordHash: hashed.hash,
      passwordSalt: hashed.salt,
      bootstrapOnly: bootstrapRequired && !site.allowPublicRegister
    });
  } catch (error) {
    if (String(error.message).includes('UNIQUE')) {
      throw new ApiError('用户名已存在');
    }
    throw error;
  }
  if (!created.changes) {
    return errorResponse('公开注册未开放', 403);
  }

  return c.json({ ok: true });
});

app.use('/api/*', authMiddleware);

app.get('/api/auth/session', async (c) => {
  const session = c.get('session');
  const user = await c.env.DB.prepare(
    `SELECT display_name, avatar_key, is_disabled, is_admin, push_include_preview
     FROM users
     WHERE id = ?
       AND deleted_at IS NULL
     LIMIT 1`
  )
    .bind(session.userId)
    .all();

  const row = user.results[0];
  if (!row || Number(row.is_disabled)) {
    await deleteSession(c.env, session.token);
    return errorResponse('账号已不可用', 401);
  }

  const freshSession = {
    ...session,
    displayName: row.display_name,
    avatarUrl: row.avatar_key ? `/files/${encodeURIComponent(row.avatar_key)}` : '',
    isAdmin: Boolean(Number(row.is_admin)),
    pushIncludePreview: Boolean(Number(row.push_include_preview))
  };
  await putSession(c.env, freshSession);

  return c.json({ session: freshSession });
});

app.post('/api/auth/logout', async (c) => {
  const session = c.get('session');
  await deleteSession(c.env, session.token);
  runBestEffortSafe(
    c,
    kickUserSockets(c.env, session.userId, 4401, {
      tokenHash: session.tokenHash || '',
      allRooms: true
    })
  );
  return c.json({ ok: true });
});

app.post('/api/auth/change-password', async (c) => {
  const session = c.get('session');
  const payload = await parseJsonRequest(c.req.raw);
  const currentPassword = String(payload.currentPassword || '');
  const newPassword = String(payload.newPassword || '');
  if (!currentPassword || !newPassword) {
    return errorResponse('请填写完整密码');
  }
  const passwordError = validateNewPassword(newPassword);
  if (passwordError) {
    return errorResponse(passwordError);
  }

  const user = await c.env.DB.prepare(
    `SELECT password_hash, password_salt
     FROM users
     WHERE id = ?
       AND deleted_at IS NULL
     LIMIT 1`
  )
    .bind(session.userId)
    .all();

  if (!user.results[0]) {
    return errorResponse('用户不存在', 404);
  }

  const valid = await verifyPassword(
    currentPassword,
    user.results[0].password_hash,
    user.results[0].password_salt
  );
  if (!valid) {
    return errorResponse('当前密码不正确', 400);
  }

  const hashed = await hashPassword(newPassword);
  await c.env.DB.prepare(
    `UPDATE users
     SET password_hash = ?,
          password_salt = ?,
          session_version = session_version + 1,
          updated_at = CURRENT_TIMESTAMP
     WHERE id = ?
       AND deleted_at IS NULL`
  )
    .bind(hashed.hash, hashed.salt, session.userId)
    .run();
  await c.env.DB.prepare('DELETE FROM push_subscriptions WHERE user_id = ?')
    .bind(session.userId)
    .run();

  const nextSession = {
    ...session,
    tokenHash: session.tokenHash || undefined,
    sessionVersion: Number(session.sessionVersion || 0) + 1
  };
  await putSession(c.env, nextSession);
  runBestEffortSafe(
    c,
    kickUserSockets(c.env, session.userId, 4401, { exceptTokenHash: session.tokenHash || '' })
  );

  return c.json({ ok: true });
});

app.patch('/api/me/profile', async (c) => {
  const session = c.get('session');
  const payload = await parseJsonRequest(c.req.raw);
  const displayName =
    payload.displayName === undefined
      ? session.displayName
      : String(payload.displayName || '').trim().slice(0, 64);
  if (!displayName) {
    return errorResponse('显示名称不能为空');
  }

  const currentUserResult = await c.env.DB.prepare(
    'SELECT avatar_key FROM users WHERE id = ? LIMIT 1'
  )
    .bind(session.userId)
    .all();
  const previousAvatarKey = currentUserResult.results[0]?.avatar_key || '';

  let avatarKey = null;
  let updateAvatar = false;
  if (payload.avatarKey !== undefined) {
    updateAvatar = true;
    if (payload.avatarKey !== null && String(payload.avatarKey).trim() !== '') {
      avatarKey = String(payload.avatarKey).trim();
      const check = await validateAvatarKey(c.env, avatarKey, session.userId);
      if (!check.ok) {
        return errorResponse(check.message, check.status || 400, check.code);
      }
    }
  }

  await c.env.DB.prepare(
    `UPDATE users
     SET display_name = ?,
         avatar_key = CASE WHEN ? THEN ? ELSE avatar_key END,
         updated_at = CURRENT_TIMESTAMP
     WHERE id = ?`
  )
    .bind(displayName, updateAvatar ? 1 : 0, avatarKey, session.userId)
    .run();

  if (previousAvatarKey && previousAvatarKey !== avatarKey) {
    runBestEffortSafe(c, scheduleR2Delete(c.env, [previousAvatarKey]));
  }

  const nextSession = (await getSession(c.env, session.token)) || session;
  const resolvedAvatarKey = updateAvatar ? avatarKey : previousAvatarKey;
  const merged = {
    ...nextSession,
    displayName,
    avatarUrl: resolvedAvatarKey ? `/files/${encodeURIComponent(resolvedAvatarKey)}` : ''
  };
  await putSession(c.env, merged);
  const { results: peerRows } = await c.env.DB.prepare(
    `SELECT DISTINCT cm2.user_id
     FROM channel_members cm1
     JOIN channel_members cm2 ON cm2.channel_id = cm1.channel_id
     WHERE cm1.user_id = ? AND cm2.user_id != ?`
  )
    .bind(session.userId, session.userId)
    .all()
    .catch(() => ({ results: [] }));
  const notifyIds = [session.userId, ...peerRows.map((row) => Number(row.user_id))];
  notifyUsersEvent(c.env, notifyIds, 'profile_changed', {
    userId: session.userId,
    displayName,
    avatarUrl: merged.avatarUrl
  }).catch(() => {});

  return c.json({ session: merged });
});

app.patch('/api/me/preferences', async (c) => {
  const session = c.get('session');
  const payload = await parseJsonRequest(c.req.raw);
  if (payload.pushIncludePreview === undefined) {
    return c.json({ session });
  }
  if (typeof payload.pushIncludePreview !== 'boolean') {
    throw new ApiError('参数无效', 400);
  }

  const pushIncludePreview = payload.pushIncludePreview;
  await c.env.DB.prepare(
    `UPDATE users
     SET push_include_preview = ?,
         updated_at = CURRENT_TIMESTAMP
     WHERE id = ?`
  )
    .bind(pushIncludePreview ? 1 : 0, session.userId)
    .run();

  const nextSession = (await getSession(c.env, session.token)) || session;
  const merged = {
    ...nextSession,
    pushIncludePreview
  };
  await putSession(c.env, merged);

  return c.json({ session: merged });
});

app.get('/api/users', async (c) => {
  const session = c.get('session');
  const { results } = await c.env.DB.prepare(
    `SELECT id, username, display_name, avatar_key
     FROM users
     WHERE deleted_at IS NULL
       AND is_disabled = 0
       AND id != ?
     ORDER BY display_name ASC`
  )
    .bind(session.userId)
    .all();

  return c.json({
    users: results.map((row) => ({
      id: Number(row.id),
      username: row.username,
      displayName: row.display_name,
      avatarUrl: row.avatar_key ? `/files/${encodeURIComponent(row.avatar_key)}` : ''
    }))
  });
});

app.get('/api/bootstrap', async (c) => {
  const session = c.get('session');
  const uid = Number(session.userId);
  const [
    usersResult,
    channelsResult,
    dmsResult,
    lastMessagesResult,
    unreadResult,
    mentionResult,
    latestResult
  ] = await Promise.all([
    c.env.DB.prepare(
      `SELECT id, username, display_name, avatar_key
       FROM users
       WHERE deleted_at IS NULL
         AND is_disabled = 0
         AND id != ?
       ORDER BY display_name ASC`
    )
      .bind(uid)
      .all(),
    c.env.DB.prepare(
      `SELECT
         c.id,
         c.name,
         c.description,
         c.announcement,
         c.announcement_updated_at,
         c.avatar_key,
         c.kind,
         owner.display_name AS owner_display_name,
         COALESCE(urs.remark, '') AS setting_remark,
         COALESCE(urs.is_pinned, 0) AS setting_pinned,
         COALESCE(urs.notify_mode, 'all') AS setting_notify_mode,
         COALESCE(urs.cleared_before_message_id, 0) AS setting_cleared_before,
         EXISTS (
           SELECT 1 FROM channel_members cm
           WHERE cm.channel_id = c.id AND cm.user_id = ?
         ) AS is_member,
         COALESCE((
           SELECT cm.role
           FROM channel_members cm
           WHERE cm.channel_id = c.id AND cm.user_id = ?
           LIMIT 1
         ), '') AS my_role,
         EXISTS (
           SELECT 1 FROM channel_members cm
           WHERE cm.channel_id = c.id AND cm.user_id = ? AND cm.role = 'owner'
         ) AS can_manage,
         (
           SELECT COUNT(*)
           FROM channel_members cm
           WHERE cm.channel_id = c.id
         ) AS member_count,
         (
           SELECT MAX(m.created_at)
           FROM messages m
           WHERE m.channel_id = c.id AND m.deleted_at IS NULL
         ) AS last_message_at
       FROM channels c
       LEFT JOIN users owner ON owner.id = c.created_by
       LEFT JOIN user_room_settings urs ON urs.channel_id = c.id AND urs.user_id = ?
       WHERE c.kind IN ('public', 'private')
         AND c.deleted_at IS NULL
         AND (
           c.kind = 'public'
           OR EXISTS (
             SELECT 1 FROM channel_members cm
             WHERE cm.channel_id = c.id AND cm.user_id = ?
           )
         )
       ORDER BY CASE c.kind WHEN 'public' THEN 0 ELSE 1 END, c.name ASC`
    )
      .bind(uid, uid, uid, uid, uid)
      .all(),
    c.env.DB.prepare(
      `SELECT
         c.id,
         c.dm_key,
         other.id AS other_user_id,
         other.username AS other_username,
         other.display_name AS other_display_name,
         other.avatar_key AS other_avatar_key,
         COALESCE(urs.remark, '') AS setting_remark,
         COALESCE(urs.is_pinned, 0) AS setting_pinned,
         COALESCE(urs.notify_mode, 'all') AS setting_notify_mode,
         COALESCE(urs.cleared_before_message_id, 0) AS setting_cleared_before,
         (
           SELECT MAX(m.created_at)
           FROM messages m
           WHERE m.channel_id = c.id AND m.deleted_at IS NULL
         ) AS last_message_at
       FROM channels c
       JOIN channel_members me ON me.channel_id = c.id AND me.user_id = ?
       JOIN channel_members peer ON peer.channel_id = c.id AND peer.user_id != ?
       JOIN users other ON other.id = peer.user_id
       LEFT JOIN user_room_settings urs ON urs.channel_id = c.id AND urs.user_id = ?
       WHERE c.kind = 'dm'
         AND c.deleted_at IS NULL
         AND other.deleted_at IS NULL
       ORDER BY last_message_at DESC NULLS LAST, c.id DESC`
    )
      .bind(uid, uid, uid)
      .all(),
    c.env.DB.prepare(
      `SELECT m.channel_id, m.id, m.content, m.attachment_name, m.created_at, m.sender_id, m.mention_all,
              u.display_name AS sender_display_name,
              EXISTS (
                SELECT 1 FROM message_mentions mm WHERE mm.message_id = m.id AND mm.user_id = ?
              ) AS mention_me
       FROM messages m
       JOIN users u ON u.id = m.sender_id
       WHERE m.deleted_at IS NULL
         AND m.id IN (
           SELECT MAX(m2.id)
           FROM messages m2
           WHERE m2.deleted_at IS NULL
             AND m2.id > COALESCE((
               SELECT urs3.cleared_before_message_id FROM user_room_settings urs3
               WHERE urs3.user_id = ? AND urs3.channel_id = m2.channel_id
             ), 0)
           GROUP BY m2.channel_id
         )
         AND (
           EXISTS (
             SELECT 1 FROM channel_members cm
             WHERE cm.channel_id = m.channel_id AND cm.user_id = ?
           )
           OR EXISTS (
             SELECT 1 FROM channels c2
             WHERE c2.id = m.channel_id AND c2.kind = 'public' AND c2.deleted_at IS NULL
           )
         )`
    )
      .bind(uid, uid, uid)
      .all(),
    c.env.DB.prepare(
      `SELECT m.channel_id, COUNT(*) AS unread_count
       FROM messages m
       JOIN channel_members cm ON cm.channel_id = m.channel_id AND cm.user_id = ?
       LEFT JOIN user_room_settings urs ON urs.channel_id = m.channel_id AND urs.user_id = ?
       WHERE m.deleted_at IS NULL
         AND m.sender_id != ?
         AND m.id > COALESCE(urs.cleared_before_message_id, 0)
         AND m.id > COALESCE((
           SELECT rr.last_read_message_id
           FROM room_reads rr
           WHERE rr.channel_id = m.channel_id AND rr.user_id = ?
         ), 0)
       GROUP BY m.channel_id`
    )
      .bind(uid, uid, uid, uid)
      .all(),
    c.env.DB.prepare(
      `SELECT m.channel_id, COUNT(DISTINCT m.id) AS mention_count
       FROM messages m
       JOIN channel_members cm ON cm.channel_id = m.channel_id AND cm.user_id = ?
       LEFT JOIN user_room_settings urs ON urs.channel_id = m.channel_id AND urs.user_id = ?
       WHERE m.deleted_at IS NULL
         AND m.sender_id != ?
         AND m.id > COALESCE(urs.cleared_before_message_id, 0)
         AND m.id > COALESCE((
           SELECT rr.last_read_message_id FROM room_reads rr
           WHERE rr.channel_id = m.channel_id AND rr.user_id = ?
         ), 0)
         AND (
           m.mention_all = 1
           OR EXISTS (
             SELECT 1 FROM message_mentions mm WHERE mm.message_id = m.id AND mm.user_id = ?
           )
         )
       GROUP BY m.channel_id`
    )
      .bind(uid, uid, uid, uid, uid)
      .all(),
    c.env.DB.prepare(
      `SELECT COALESCE(MAX(m.id), 0) AS latest_message_id
       FROM messages m
       JOIN channels c ON c.id = m.channel_id AND c.deleted_at IS NULL
       JOIN channel_members cm ON cm.channel_id = m.channel_id AND cm.user_id = ?
       WHERE m.deleted_at IS NULL`
    )
      .bind(uid)
      .all()
  ]);

  const lastMessageByChannel = new Map();
  for (const row of lastMessagesResult.results) {
    const content =
      row.content || (row.attachment_name ? `[文件] ${row.attachment_name}` : '');
    lastMessageByChannel.set(Number(row.channel_id), {
      id: Number(row.id),
      content,
      mentionAll: Boolean(Number(row.mention_all || 0)),
      mentionMe: Boolean(Number(row.mention_me || 0)),
      createdAt: toISO(row.created_at),
      sender: {
        id: Number(row.sender_id),
        displayName: row.sender_display_name || ''
      }
    });
  }
  const unreadByChannel = new Map(
    unreadResult.results.map((row) => [Number(row.channel_id), Number(row.unread_count || 0)])
  );
  const mentionByChannel = new Map(
    mentionResult.results.map((row) => [Number(row.channel_id), Number(row.mention_count || 0)])
  );

  const settingsForRow = (row) =>
    mapRoomSettings({
      remark: row.setting_remark,
      is_pinned: row.setting_pinned,
      notify_mode: row.setting_notify_mode,
      cleared_before_message_id: row.setting_cleared_before
    });

  const payload = {
    users: usersResult.results.map((row) => ({
      id: Number(row.id),
      username: row.username,
      displayName: row.display_name,
      avatarUrl: row.avatar_key ? `/files/${encodeURIComponent(row.avatar_key)}` : ''
    })),
    channels: channelsResult.results.map((row) => ({
      id: Number(row.id),
      name: row.name,
      description: row.description,
      announcement: row.announcement || '',
      announcementUpdatedAt: toISO(row.announcement_updated_at),
      avatarKey: row.avatar_key || '',
      avatarUrl: row.avatar_key ? publicFileUrl(row.avatar_key) : '',
      kind: row.kind,
      ownerDisplayName: row.owner_display_name || '',
      isMember: Boolean(Number(row.is_member)),
      myRole: row.my_role || '',
      canManage: Boolean(Number(row.can_manage)),
      memberCount: Number(row.member_count || 0),
      lastMessageAt: toISO(row.last_message_at),
      lastMessage: lastMessageByChannel.get(Number(row.id)) || null,
      unreadCount: unreadByChannel.get(Number(row.id)) || 0,
      mentionCount: mentionByChannel.get(Number(row.id)) || 0,
      previewTag: (mentionByChannel.get(Number(row.id)) || 0) > 0 ? '[有人@我]' : '',
      mySettings: settingsForRow(row)
    })),
    dms: dmsResult.results.map((row) => ({
      id: Number(row.id),
      kind: 'dm',
      name: row.dm_key,
      lastMessageAt: toISO(row.last_message_at),
      lastMessage: lastMessageByChannel.get(Number(row.id)) || null,
      unreadCount: unreadByChannel.get(Number(row.id)) || 0,
      mentionCount: mentionByChannel.get(Number(row.id)) || 0,
      previewTag: (mentionByChannel.get(Number(row.id)) || 0) > 0 ? '[有人@我]' : '',
      mySettings: settingsForRow(row),
      otherUser: {
        id: Number(row.other_user_id),
        username: row.other_username,
        displayName: row.other_display_name,
        avatarUrl: row.other_avatar_key ? `/files/${encodeURIComponent(row.other_avatar_key)}` : ''
      }
    })),
    latestMessageId: Number(latestResult.results[0]?.latest_message_id || 0)
  };

  const body = JSON.stringify(payload);
  const etag = await computeEtag(body);
  const cacheControl = 'private, no-store';
  const ifNoneMatch = c.req.header('if-none-match');

  if (ifNoneMatchMatches(ifNoneMatch, etag)) {
    return new Response(null, {
      status: 304,
      headers: {
        ETag: etag,
        'Cache-Control': cacheControl
      }
    });
  }

  return new Response(body, {
    status: 200,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      ETag: etag,
      'Cache-Control': cacheControl
    }
  });
});

app.use('/api/admin/*', adminMiddleware);

registerMessageRoutes(app);
registerDmRoutes(app);
registerReadRoutes(app);
registerPushRoutes(app);
registerSyncRoutes(app);
registerUploadRoutes(app);
registerChannelRoutes(app);
registerRoomExtrasRoutes(app);
registerCallRoutes(app);
app.use('/api/admin/*', auditMiddleware());
registerExtrasRoutes(app);
registerAdminRoutes(app);

app.get('/api/ws/inbox', async (c) => {
  const session = c.get('session');
  const stub = c.env.USER_INBOX.get(c.env.USER_INBOX.idFromName(`user:${session.userId}`));
  const headers = new Headers(c.req.raw.headers);
  headers.set(INTERNAL_AUTH_HEADER, 'worker-verified');
  headers.set(VERIFIED_USER_ID_HEADER, String(session.userId));
  headers.set(VERIFIED_IS_ADMIN_HEADER, session.isAdmin ? '1' : '0');
  headers.set(VERIFIED_AT_HEADER, String(Date.now()));
  headers.set('x-bilinchat-verified-token-hash', String(session.tokenHash || ''));

  const originalUrl = new URL(c.req.url);
  const connectUrl = new URL('https://inbox/connect');
  const deviceId = String(
    originalUrl.searchParams.get('deviceId') || headers.get('x-device-id') || ''
  ).trim();
  if (deviceId) {
    connectUrl.searchParams.set('deviceId', deviceId.slice(0, 128));
  }

  return stub.fetch(
    new Request(connectUrl.toString(), {
      method: c.req.raw.method,
      headers
    })
  );
});

app.get('/api/ws/:kind/:id', async (c) => {
  const session = c.get('session');
  const kind = c.req.param('kind');
  const id = c.req.param('id');
  if (!['public', 'private', 'dm'].includes(kind)) {
    return errorResponse('无效的会话类型');
  }

  const stub = c.env.CHANNEL_ROOM.get(c.env.CHANNEL_ROOM.idFromName(`${kind}:${id}`));
  const url = new URL(c.req.url);
  url.pathname = '/connect';
  url.searchParams.set('kind', kind);
  url.searchParams.set('id', id);

  const headers = new Headers(c.req.raw.headers);
  headers.set(INTERNAL_AUTH_HEADER, 'worker-verified');
  headers.set(VERIFIED_USER_ID_HEADER, String(session.userId));
  headers.set(VERIFIED_IS_ADMIN_HEADER, session.isAdmin ? '1' : '0');
  headers.set(VERIFIED_AT_HEADER, String(Date.now()));
  headers.set('x-bilinchat-verified-token-hash', String(session.tokenHash || ''));
  headers.set('x-bilinchat-verified-session-version', String(Number(session.sessionVersion || 0)));

  const request = new Request(url.toString(), {
    method: c.req.raw.method,
    headers
  });

  return stub.fetch(request);
});

app.notFound(async (c) => {
  if (new URL(c.req.url).pathname.startsWith('/api/')) {
    return errorResponse('接口不存在', 404);
  }
  return new Response('Not Found', { status: 404 });
});

app.onError((error) => {
  console.error(error);
  if (error instanceof ApiError) {
    return errorResponse(error.message, error.status, error.code);
  }
  return errorResponse('服务器开小差了', 500);
});

export default {
  fetch: app.fetch,
  async scheduled(_controller, env, ctx) {
    ctx.waitUntil(runScheduledGc(env));
  }
};
export { CallRoom, ChannelRoom, Presence, Scheduler, UserInbox };
