import { getChannelMembership, requireAccessibleRoom } from '../db.js';
import { hashToken } from '../middleware.js';
import { notifyCallEnded, notifyCallInvited, notifyCallState } from '../notifications.js';
import {
  isCallsMediaReady,
  resolveRealtimeKitConfig,
  resolveSfuConfig,
  resolveTurnConfig
} from '../runtime-config.js';
import { generateIceServers } from '../sfu.js';
import {
  errorResponse,
  parseJsonRequest,
  randomToken,
  runBestEffort,
  toISO
} from '../utils.js';

// ---------------------------------------------------------------------------
// Constants & exports
// ---------------------------------------------------------------------------

export const ROOM_KINDS = ['public', 'private', 'dm'];
export const CALL_KINDS = ['voice', 'video', 'screen'];

// Must match the presets created by scripts/setup-realtimekit.mjs (and the
// defaults every new RealtimeKit app ships with). A mismatch makes every
// participant creation fail, which surfaces to users as "无法获取通话凭证".
export const HOST_PRESET = 'group_call_host';
export const PARTICIPANT_PRESET = 'group_call_participant';
export const MAX_CALL_INVITEES = 50;

// One-time media ticket: handed to the Flutter client, exchanged at
// /api/calls/media-session/exchange for a RealtimeKit authToken without a
// user session. Tickets live only in the SESSIONS KV with a short TTL.
export const MEDIA_TICKET_TTL_SECONDS = 120;
// Short-lived call-scoped control credential for the public /media-call page.
export const MEDIA_CONTROL_TTL_SECONDS = 15 * 60;
export const MEDIA_CONTROL_HEADER = 'X-Media-Control';

const MEDIA_KV_PREFIX = 'callmedia:';
const MEDIA_TOKEN_PATTERN = /^[A-Za-z0-9_-]{24,256}$/;

const RK_API_BASE = 'https://api.cloudflare.com/client/v4';
const RK_TIMEOUT_MS = 8000;

const CALL_KIND_LABELS = {
  voice: '语音通话',
  video: '视频通话',
  screen: '屏幕共享'
};

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

function isJsonObject(value) {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value);
}

export function parsePositiveId(value) {
  if (typeof value === 'number') {
    return Number.isSafeInteger(value) && value > 0 ? value : null;
  }
  if (typeof value !== 'string') {
    return null;
  }
  const text = value.trim();
  if (!/^\d+$/.test(text)) {
    return null;
  }
  const parsed = Number(text);
  return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null;
}

export function parseUserIdList(value) {
  if (!Array.isArray(value)) {
    return null;
  }
  const ids = [];
  for (const item of value) {
    let id;
    if (typeof item === 'number') {
      if (!Number.isSafeInteger(item) || item <= 0) {
        return null;
      }
      id = item;
    } else if (typeof item === 'string' && /^\d+$/.test(item.trim())) {
      id = Number(item.trim());
      if (!Number.isSafeInteger(id) || id <= 0) {
        return null;
      }
    } else {
      return null;
    }
    if (!ids.includes(id)) {
      ids.push(id);
    }
  }
  if (ids.length > MAX_CALL_INVITEES) {
    return null;
  }
  return ids;
}

export function callParticipantCustomId(callId, userId) {
  return `call:${Number(callId)}:user:${Number(userId)}`;
}

export function buildCallTitle(kind, creatorName) {
  const label = CALL_KIND_LABELS[kind] || '通话';
  const name = String(creatorName || '').trim().slice(0, 80) || '成员';
  return `${name} 发起的${label}`.slice(0, 120);
}

function memberDisplayName(member, fallback = '成员') {
  if (typeof member === 'string' && member.trim()) {
    return member.trim();
  }
  const name = [member?.nickname, member?.display_name, member?.username]
    .map((value) => String(value ?? '').trim())
    .find(Boolean);
  return name || String(fallback ?? '').trim() || '成员';
}

// ---------------------------------------------------------------------------
// D1 helpers
// ---------------------------------------------------------------------------

// NOTE: CALL_SELECT must not join `channels`; the /active list query adds its
// own channels join and a second join with the same table would be invalid.
const CALL_SELECT = `
  SELECT rc.id, rc.kind, rc.status, rc.channel_id, rc.channel_kind, rc.created_by,
         rc.created_at, rc.ended_at, rc.meeting_id,
         COALESCE(NULLIF(cm.nickname, ''), NULLIF(u.display_name, ''), NULLIF(u.username, '')) AS creator_name
  FROM room_calls rc
  JOIN users u ON u.id = rc.created_by
  LEFT JOIN channel_members cm
    ON cm.channel_id = rc.channel_id AND cm.user_id = rc.created_by`;

export function mapCallRow(row, participants = [], options = {}) {
  return {
    id: Number(row.id),
    kind: String(row.kind),
    status: String(row.status),
    channelId: Number(row.channel_id),
    channelKind: String(row.channel_kind),
    createdBy: Number(row.created_by),
    creatorName: String(row.creator_name ?? ''),
    createdAt: toISO(row.created_at),
    endedAt: row.ended_at ? toISO(row.ended_at) : null,
    mediaReady: Boolean(options.mediaReady),
    participants: (participants || []).map((item) => ({
      userId: Number(item.user_id),
      role: String(item.role)
    }))
  };
}

async function getCallRow(db, callId) {
  const row = await db
    .prepare(`${CALL_SELECT} WHERE rc.id = ? LIMIT 1`)
    .bind(Number(callId))
    .first();
  return row || null;
}

async function hydrateCalls(env, rows) {
  const mediaReady = isCallsMediaReady(env);
  const calls = [];
  for (const row of rows || []) {
    const { results } = await env.DB
      .prepare('SELECT user_id, role FROM call_participants WHERE call_id = ? ORDER BY user_id')
      .bind(Number(row.id))
      .all();
    calls.push(
      mapCallRow(row, results || [], { mediaReady })
    );
  }
  return calls;
}

async function loadCallJson(env, callId) {
  const row = await getCallRow(env.DB, callId);
  if (!row) {
    return null;
  }
  const [call] = await hydrateCalls(env, [row]);
  return call || null;
}

// Active, non-deleted room members only: disabled/deleted users must not be
// invite targets, notified, or counted as participants.
async function listRoomMembers(db, channelId) {
  const { results } = await db
    .prepare(
      `SELECT cm.user_id, cm.role, cm.nickname, u.username, u.display_name
       FROM channel_members cm
       JOIN users u ON u.id = cm.user_id
       WHERE cm.channel_id = ?
         AND u.deleted_at IS NULL
         AND u.is_disabled = 0`
    )
    .bind(Number(channelId))
    .all();
  return results || [];
}

async function getActiveUser(db, userId) {
  const { results } = await db
    .prepare(
      `SELECT id, username, display_name, is_admin, is_disabled, deleted_at
       FROM users
       WHERE id = ?
       LIMIT 1`
    )
    .bind(Number(userId))
    .all();
  const user = results?.[0];
  if (!user || user.deleted_at || Number(user.is_disabled)) {
    return null;
  }
  return user;
}

// A user may join a call's media only while they can still access the room AND
// hold a channel membership. Used by /token, media-session and media-control.
async function hasCallJoinAccess(env, row, userId, isAdmin = false) {
  const room = await requireAccessibleRoom(
    env.DB,
    Number(userId),
    row.channel_kind,
    row.channel_id,
    Boolean(isAdmin)
  );
  if (!room) {
    return false;
  }
  const membership = await getChannelMembership(env.DB, row.channel_id, Number(userId));
  return Boolean(membership);
}

// Creator, room owner/admin or global admin may end a call.
async function canEndCallRow(db, row, user) {
  if (!user) {
    return { allowed: false };
  }
  if (Number(user.is_admin)) {
    return { allowed: true };
  }
  if (Number(row.created_by) === Number(user.id)) {
    return { allowed: true };
  }
  const membership = await getChannelMembership(db, row.channel_id, Number(user.id));
  if (['owner', 'admin'].includes(String(membership?.role || ''))) {
    return { allowed: true };
  }
  return { allowed: false };
}

// ---------------------------------------------------------------------------
// RealtimeKit HTTP client
// ---------------------------------------------------------------------------

async function rkRequest(config, method, path, body, fetchImpl) {
  const url = `${RK_API_BASE}/accounts/${config.accountId}/realtime/kit/${config.appId}${path}`;
  const impl = fetchImpl || (globalThis.fetch && globalThis.fetch.bind(globalThis));
  if (!impl) {
    return { ok: false, status: 0, data: null };
  }
  const init = {
    method,
    headers: {
      authorization: `Bearer ${config.apiToken}`,
      'content-type': 'application/json'
    }
  };
  if (body !== undefined) {
    init.body = JSON.stringify(body);
  }
  let response;
  if (fetchImpl) {
    response = await impl(url, init);
  } else {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), RK_TIMEOUT_MS);
    try {
      response = await impl(url, { ...init, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }
  let payload = null;
  try {
    payload = await response.json();
  } catch {
    payload = null;
  }
  const source = payload && typeof payload === 'object' ? payload : {};
  return {
    ok: Boolean(response.ok),
    status: Number(response.status || 0),
    data: source.data ?? source.result ?? null
  };
}

export async function realtimeKitCreateMeeting(config, { title } = {}, fetchImpl) {
  if (!config) {
    return null;
  }
  try {
    const response = await rkRequest(config, 'POST', '/meetings', { title }, fetchImpl);
    if (!response.ok || !response.data?.id) {
      return null;
    }
    return String(response.data.id);
  } catch {
    return null;
  }
}

async function realtimeKitDeleteMeeting(config, meetingId, fetchImpl) {
  if (!config || !meetingId) {
    return false;
  }
  try {
    const response = await rkRequest(
      config,
      'DELETE',
      `/meetings/${encodeURIComponent(meetingId)}`,
      undefined,
      fetchImpl
    );
    return Boolean(response.ok);
  } catch {
    return false;
  }
}

// Adds a participant with the requested preset. When the host preset is
// rejected (e.g. preset missing on the app), retry once with the participant
// preset unless options.singleAttempt is set.
export async function realtimeKitAddParticipant(
  config,
  meetingId,
  participant = {},
  fetchImpl,
  options = {}
) {
  if (!config || !meetingId) {
    return { ok: false, status: 0, participantId: '', token: '' };
  }
  const requested = participant.presetName || HOST_PRESET;
  const chain =
    options.singleAttempt === true || requested !== HOST_PRESET
      ? [requested]
      : [HOST_PRESET, PARTICIPANT_PRESET];
  let last = { status: 0 };
  for (const presetName of chain) {
    const response = await rkRequest(
      config,
      'POST',
      `/meetings/${encodeURIComponent(meetingId)}/participants`,
      {
        custom_participant_id: callParticipantCustomId(participant.callId, participant.userId),
        preset_name: presetName,
        name: participant.name
      },
      fetchImpl
    );
    last = response;
    if (response.ok) {
      return {
        ok: true,
        status: response.status,
        participantId: String(response.data?.id || ''),
        token: String(response.data?.token || '')
      };
    }
  }
  return { ok: false, status: last.status, participantId: '', token: '' };
}

async function realtimeKitListParticipantIds(config, meetingId, fetchImpl) {
  const listed = await rkRequest(
    config,
    'GET',
    `/meetings/${encodeURIComponent(meetingId)}/participants`,
    undefined,
    fetchImpl
  );
  if (!listed.ok || !Array.isArray(listed.data?.participants)) {
    return [];
  }
  return listed.data.participants;
}

async function realtimeKitListPresetNames(config, fetchImpl) {
  try {
    const listed = await rkRequest(config, 'GET', '/presets', undefined, fetchImpl);
    if (!listed.ok || !Array.isArray(listed.data)) {
      return [];
    }
    return listed.data
      .map((item) => String(item?.name || '').trim())
      .filter(Boolean);
  } catch {
    return [];
  }
}

// Ensures the current user has a usable participant token: try to add them,
// then find an existing participant by custom id and refresh its token, and
// finally retry the add with a preset that actually exists on the app.
export async function realtimeKitEnsureParticipantToken(
  config,
  meetingId,
  participant = {},
  fetchImpl
) {
  if (!config || !meetingId) {
    return { ok: false, token: '', participantId: '' };
  }
  const requestedPreset = String(participant.presetName || PARTICIPANT_PRESET);
  const add = await realtimeKitAddParticipant(
    config,
    meetingId,
    { ...participant, presetName: requestedPreset },
    fetchImpl,
    { singleAttempt: true }
  );
  if (add.ok && add.token) {
    return { ok: true, token: add.token, participantId: add.participantId };
  }
  try {
    const participants = await realtimeKitListParticipantIds(config, meetingId, fetchImpl);
    const customId = callParticipantCustomId(participant.callId, participant.userId);
    const existing = participants.find(
      (item) => String(item?.custom_participant_id || '') === customId
    );
    if (existing?.id) {
      const refreshed = await rkRequest(
        config,
        'POST',
        `/meetings/${encodeURIComponent(meetingId)}/participants/${encodeURIComponent(existing.id)}/token`,
        undefined,
        fetchImpl
      );
      if (refreshed.ok && refreshed.data?.token) {
        return { ok: true, token: String(refreshed.data.token), participantId: String(existing.id) };
      }
    }
  } catch {
    // fall through to preset discovery
  }
  // Configured preset may be missing on this RealtimeKit app (e.g. renamed in
  // the dashboard). Retry once with known good presets / the app's own presets.
  const available = await realtimeKitListPresetNames(config, fetchImpl);
  const candidates = [
    PARTICIPANT_PRESET,
    HOST_PRESET,
    'group_call_guest',
    ...available
  ].filter((name, index, list) => name && name !== requestedPreset && list.indexOf(name) === index);
  const usable =
    available.length > 0
      ? candidates.filter((name) => available.includes(name))
      : [];
  for (const presetName of usable) {
    const retry = await realtimeKitAddParticipant(
      config,
      meetingId,
      { ...participant, presetName },
      fetchImpl,
      { singleAttempt: true }
    );
    if (retry.ok && retry.token) {
      return { ok: true, token: retry.token, participantId: retry.participantId };
    }
  }
  return { ok: false, token: '', participantId: '' };
}

// ---------------------------------------------------------------------------
// Meeting lifecycle
// ---------------------------------------------------------------------------

async function ensureCallMeeting(env, callId, options = {}) {
  const row = await getCallRow(env.DB, callId);
  if (!row) {
    return { status: 'not_found' };
  }
  if (row.status !== 'active') {
    return { status: 'ended' };
  }
  if (row.meeting_id) {
    return { status: 'active', meetingId: row.meeting_id };
  }
  const config = resolveRealtimeKitConfig(env);
  if (!config) {
    return { status: 'unconfigured' };
  }
  const meetingId = await realtimeKitCreateMeeting(config, {
    title:
      options.title ||
      buildCallTitle(row.kind, row.creator_name || '成员')
  });
  if (!meetingId) {
    return { status: 'error' };
  }
  // The RealtimeKit call may outlive our D1 row: re-check before persisting so
  // an ended call never keeps an orphan meeting id.
  const fresh = await getCallRow(env.DB, callId);
  if (!fresh || fresh.status !== 'active') {
    return { status: 'ended' };
  }
  await env.DB
    .prepare(`UPDATE room_calls SET meeting_id = ? WHERE id = ? AND status = 'active'`)
    .bind(meetingId, Number(callId))
    .run();
  const stored = await getCallRow(env.DB, callId);
  if (!stored?.meeting_id) {
    return { status: 'ended' };
  }
  return { status: 'active', meetingId: stored.meeting_id };
}

async function cleanupEndedMeetings(env, callIds) {
  const ids = [...new Set((callIds || []).map(Number))]
    .filter((id) => Number.isSafeInteger(id) && id > 0);
  if (!ids.length) {
    return;
  }
  for (const id of ids) {
    try {
      // SFU rooms are Durable Objects: force-close every published/subscribed
      // track and clear discovery state. Safe to call for calls that never
      // joined (the room is simply empty).
      await closeSfuRoom(env, id);
      const row = await getCallRow(env.DB, id);
      if (!row || !row.meeting_id || row.status === 'active') {
        continue;
      }
      const config = resolveRealtimeKitConfig(env);
      if (config) {
        await realtimeKitDeleteMeeting(config, row.meeting_id);
      }
    } catch (error) {
      console.error('cleanup ended meeting failed', id, error);
    }
  }
}

// ---------------------------------------------------------------------------
// Cloudflare Realtime SFU room helpers (one CallRoom Durable Object per call)
// ---------------------------------------------------------------------------

const turnCache = new WeakMap();

function callRoomStub(env, callId) {
  const namespace = env?.CALL_ROOM;
  if (!namespace || typeof namespace.idFromName !== 'function' || typeof namespace.get !== 'function') {
    return null;
  }
  try {
    return namespace.get(namespace.idFromName(`call:${Number(callId)}`));
  } catch {
    return null;
  }
}

async function callRoomFetch(env, callId, path, body, method = 'POST') {
  const stub = callRoomStub(env, callId);
  if (!stub) {
    return {
      ok: false,
      status: 503,
      data: { error: '通话媒体服务暂不可用', code: 'CALL_MEDIA_UNAVAILABLE' }
    };
  }
  let response;
  try {
    response = await stub.fetch(
      new Request(`https://call-room${path}`, {
        method,
        headers: { 'content-type': 'application/json' },
        body: body === undefined ? undefined : JSON.stringify(body)
      })
    );
  } catch (error) {
    console.error('call room request failed', path, error);
    return {
      ok: false,
      status: 503,
      data: { error: '通话媒体服务暂不可用', code: 'CALL_MEDIA_UNAVAILABLE' }
    };
  }
  let data = {};
  try {
    data = (await response.json()) || {};
  } catch {
    data = {};
  }
  return { ok: Boolean(response.ok), status: Number(response.status || 502), data };
}

async function closeSfuRoom(env, callId) {
  if (!callRoomStub(env, callId)) return;
  await callRoomFetch(env, callId, '/close', {});
}

async function iceServersForCall(env) {
  const turn = resolveTurnConfig(env);
  if (!turn) {
    return generateIceServers(null);
  }
  const cached = env && typeof env === 'object' ? turnCache.get(env) : null;
  if (cached && cached.expiresAt > Date.now()) {
    return cached.value;
  }
  const value = await generateIceServers(turn, { ttl: 3600 });
  if (value.ttlSeconds > 0 && env && typeof env === 'object') {
    turnCache.set(env, {
      value,
      expiresAt: Date.now() + Math.floor(value.ttlSeconds * 1000 * 0.8)
    });
  }
  return value;
}

// SFU endpoints accept either a normal user session (Flutter client) or the
// call-scoped X-Media-Control credential (public /media-call page). The
// middleware only lets X-Media-Control requests past auth on the exact sfu
// paths; every other request reaches here with a validated user session.
async function authenticateCallActor(c) {
  const mediaControl = String(c.req.header('x-media-control') || '').trim();
  if (mediaControl) {
    const auth = await authenticateMediaControl(c);
    if (auth.error) return auth;
    const user = await getActiveUser(c.env.DB, auth.cred.userId);
    if (!user) {
      return { error: errorResponse('账号已不可用', 401, 'ACCOUNT_INVALID') };
    }
    return {
      actor: {
        userId: Number(user.id),
        isAdmin: Boolean(Number(user.is_admin)),
        via: 'media-control',
        controlKey: auth.cred.key
      },
      controlCallId: auth.cred.callId
    };
  }
  const session = c.get('session');
  if (!session?.userId) {
    return { error: errorResponse('请先登录', 401, 'UNAUTHORIZED') };
  }
  const user = await getActiveUser(c.env.DB, session.userId);
  if (!user) {
    return { error: errorResponse('账号已不可用', 401, 'ACCOUNT_UNAVAILABLE') };
  }
  return {
    actor: {
      userId: Number(user.id),
      isAdmin: Boolean(Number(user.is_admin)) || Boolean(session.isAdmin),
      via: 'session'
    }
  };
}

async function resolveSfuRoute(c, { requireSfu = true, withDisplayName = false } = {}) {
  const callId = parsePositiveId(c.req.param('id'));
  if (!callId) {
    return { error: errorResponse('通话不存在', 404, 'NOT_FOUND') };
  }
  const auth = await authenticateCallActor(c);
  if (auth.error) return auth;
  if (auth.controlCallId && Number(auth.controlCallId) !== callId) {
    return { error: errorResponse('通话不存在', 404, 'NOT_FOUND') };
  }
  const row = await getCallRow(c.env.DB, callId);
  if (!row) {
    return { error: errorResponse('通话不存在', 404, 'NOT_FOUND') };
  }
  if (requireSfu && !resolveSfuConfig(c.env)) {
    return { error: errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED') };
  }
  if (row.status !== 'active') {
    return { error: errorResponse('通话已结束', 409, 'CALL_ENDED') };
  }
  const { actor } = auth;
  if (!(await hasCallJoinAccess(c.env, row, actor.userId, actor.isAdmin))) {
    return { error: errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN') };
  }
  // High-frequency routes (sync/renegotiate/unpublish/leave) never use the
  // display name; skip the extra D1 lookup on every 1.8s heartbeat.
  if (!withDisplayName) {
    return { callId, row, actor, auth };
  }
  const userRow = await c.env.DB
    .prepare('SELECT username, display_name FROM users WHERE id = ? LIMIT 1')
    .bind(actor.userId)
    .first();
  const displayName = memberDisplayName(userRow, `用户 ${actor.userId}`);
  return { callId, row, actor, displayName, auth };
}

function sfuErrorResponse(result) {
  const status = Number(result?.status || 502);
  const data = result?.data && typeof result.data === 'object' ? result.data : {};
  const code = String(data.code || 'CALL_MEDIA_ERROR');
  const message = String(data.error || '').trim();
  if (status === 400) {
    return errorResponse(message || '参数无效', 400, code === 'VALIDATION' ? 'VALIDATION' : code);
  }
  if (status === 401) {
    return errorResponse('无权进行通话媒体操作', 401, 'FORBIDDEN');
  }
  if (status === 403) {
    return errorResponse(message || '无权进行通话媒体操作', 403, 'FORBIDDEN');
  }
  if (status === 404) {
    return errorResponse('通话不存在', 404, 'NOT_FOUND');
  }
  if (status === 409) {
    return errorResponse(message || '通话媒体会话已失效，请重新加入', 409, code === 'CALL_ENDED' ? 'CALL_ENDED' : code);
  }
  if (status === 503) {
    if (code === 'CALL_NOT_CONFIGURED') {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }
    return errorResponse(message || '通话媒体服务暂不可用，请稍后重试', 503, 'CALL_MEDIA_UNAVAILABLE');
  }
  if (code === 'SFU_SESSION_STALE' || code === 'TRACK_ALREADY_PUBLISHED') {
    return errorResponse(message || '通话媒体会话已失效，请重新加入', 409, code);
  }
  return errorResponse(message || '通话媒体服务暂不可用，请稍后重试', 502, 'CALL_MEDIA_ERROR');
}

function parseSfuBody(payload) {
  if (!isJsonObject(payload)) return null;
  return payload;
}

function validSfuGeneration(value) {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{8,96}$/.test(value);
}

function validSfuSdp(value, type) {
  return (
    isJsonObject(value) &&
    value.type === type &&
    typeof value.sdp === 'string' &&
    value.sdp.length > 0 &&
    value.sdp.length <= 256000
  );
}

const SFU_ROLES = { mic: 'audio', camera: 'video', screen: 'video' };

function registerSfuCallRoutes(app) {
  // Create (or replace) this user's SFU participant: two WebRTC sessions
  // (producer + consumer) and short-lived ICE servers.
  app.post('/api/calls/:id/sfu/join', async (c) => {
    const ctx = await resolveSfuRoute(c, { withDisplayName: true });
    if (ctx.error) return ctx.error;
    const { callId, row, actor, displayName } = ctx;
    const ice = await iceServersForCall(c.env);
    const joined = await callRoomFetch(c.env, callId, '/join', {
      userId: actor.userId,
      name: displayName,
      isCreator: Number(row.created_by) === actor.userId
    });
    if (!joined.ok || !joined.data.generation) {
      return sfuErrorResponse(joined);
    }
    // Re-validate after external awaits: never persist participation or hand
    // out session state for a call that ended / membership that was removed.
    const freshRow = await getCallRow(c.env.DB, callId);
    if (!freshRow || freshRow.status !== 'active') {
      runBestEffort(c, callRoomFetch(c.env, callId, '/leave', { userId: actor.userId, generation: joined.data.generation }));
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (!(await hasCallJoinAccess(c.env, freshRow, actor.userId, actor.isAdmin))) {
      runBestEffort(c, callRoomFetch(c.env, callId, '/leave', { userId: actor.userId, generation: joined.data.generation }));
      return errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }
    await c.env.DB
      .prepare(
        `INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at, created_at)
         SELECT ?, ?, 'joined', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
         WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')
         ON CONFLICT(call_id, user_id) DO UPDATE SET
           role = CASE WHEN call_participants.role = 'creator' THEN 'creator' ELSE 'joined' END,
           joined_at = COALESCE(call_participants.joined_at, CURRENT_TIMESTAMP)`
      )
      .bind(callId, actor.userId, callId)
      .run();
    const call = await loadCallJson(c.env, callId);
    if (!call || call.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) => Number(member.user_id));
    runBestEffort(c, notifyCallState(c.env, memberIds, call));
    return c.json({
      call,
      ownUserId: actor.userId,
      ownName: displayName,
      generation: joined.data.generation,
      revision: Number(joined.data.revision || 0),
      participants: Array.isArray(joined.data.participants) ? joined.data.participants : [],
      publications: Array.isArray(joined.data.publications) ? joined.data.publications : [],
      subscriptions: Array.isArray(joined.data.subscriptions) ? joined.data.subscriptions : [],
      iceServers: ice.iceServers
    });
  });

  // Publish local tracks: client offer SDP + local transceiver mids.
  app.post('/api/calls/:id/sfu/publish', async (c) => {
    const ctx = await resolveSfuRoute(c);
    if (ctx.error) return ctx.error;
    const payload = parseSfuBody(await parseJsonRequest(c.req.raw));
    if (
      !payload ||
      !validSfuGeneration(payload.generation) ||
      !validSfuSdp(payload.sessionDescription, 'offer') ||
      !Array.isArray(payload.tracks) ||
      payload.tracks.length < 1 ||
      payload.tracks.length > 4
    ) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    const tracks = [];
    for (const item of payload.tracks) {
      const kind = String(item?.kind || '');
      const role = String(item?.role || '');
      const mid = String(item?.mid ?? '');
      if (!SFU_ROLES[role] || SFU_ROLES[role] !== kind || !/^[A-Za-z0-9._:-]{1,64}$/.test(mid)) {
        return errorResponse('参数无效', 400, 'VALIDATION');
      }
      tracks.push({ kind, role, mid });
    }
    const published = await callRoomFetch(c.env, ctx.callId, '/publish', {
      userId: ctx.actor.userId,
      generation: payload.generation,
      sessionDescription: payload.sessionDescription,
      tracks
    });
    if (!published.ok) return sfuErrorResponse(published);
    return c.json({
      revision: Number(published.data.revision || 0),
      sessionDescription: published.data.sessionDescription,
      publications: Array.isArray(published.data.publications) ? published.data.publications : [],
      rejected: Number(published.data.rejected || 0)
    });
  });

  app.post('/api/calls/:id/sfu/unpublish', async (c) => {
    const ctx = await resolveSfuRoute(c);
    if (ctx.error) return ctx.error;
    const payload = parseSfuBody(await parseJsonRequest(c.req.raw));
    if (
      !payload ||
      !validSfuGeneration(payload.generation) ||
      typeof payload.publicationId !== 'string' ||
      payload.publicationId.length < 1 ||
      payload.publicationId.length > 128
    ) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    const result = await callRoomFetch(c.env, ctx.callId, '/unpublish', {
      userId: ctx.actor.userId,
      generation: payload.generation,
      publicationId: payload.publicationId
    });
    if (!result.ok) return sfuErrorResponse(result);
    return c.json({
      ok: true,
      revision: Number(result.data.revision || 0),
      publications: Array.isArray(result.data.publications) ? result.data.publications : []
    });
  });

  // Poll room state and subscribe to any new remote publications.
  app.post('/api/calls/:id/sfu/sync', async (c) => {
    const ctx = await resolveSfuRoute(c);
    if (ctx.error) return ctx.error;
    const payload = parseSfuBody(await parseJsonRequest(c.req.raw));
    if (!payload || !validSfuGeneration(payload.generation)) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    const result = await callRoomFetch(c.env, ctx.callId, '/sync', {
      userId: ctx.actor.userId,
      generation: payload.generation
    });
    if (!result.ok) return sfuErrorResponse(result);
    return c.json({
      revision: Number(result.data.revision || 0),
      participants: Array.isArray(result.data.participants) ? result.data.participants : [],
      publications: Array.isArray(result.data.publications) ? result.data.publications : [],
      subscriptions: Array.isArray(result.data.subscriptions) ? result.data.subscriptions : [],
      offer: result.data.offer && result.data.offer.sdp ? result.data.offer : null
    });
  });

  app.post('/api/calls/:id/sfu/renegotiate', async (c) => {
    const ctx = await resolveSfuRoute(c);
    if (ctx.error) return ctx.error;
    const payload = parseSfuBody(await parseJsonRequest(c.req.raw));
    if (!payload || !validSfuGeneration(payload.generation) || !validSfuSdp(payload.sessionDescription, 'answer')) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }
    const result = await callRoomFetch(c.env, ctx.callId, '/renegotiate', {
      userId: ctx.actor.userId,
      generation: payload.generation,
      sessionDescription: payload.sessionDescription
    });
    if (!result.ok) return sfuErrorResponse(result);
    return c.json({ ok: true, revision: Number(result.data.revision || 0) });
  });

  app.post('/api/calls/:id/sfu/leave', async (c) => {
    const ctx = await resolveSfuRoute(c, { requireSfu: false });
    if (ctx.error) return ctx.error;
    const payload = parseSfuBody(await parseJsonRequest(c.req.raw));
    const generation = validSfuGeneration(payload?.generation) ? payload.generation : undefined;
    const result = await callRoomFetch(c.env, ctx.callId, '/leave', {
      userId: ctx.actor.userId,
      ...(generation ? { generation } : {})
    });
    if (!result.ok && result.status !== 404) {
      return sfuErrorResponse(result);
    }
    const { row, actor } = ctx;
    const user = {
      id: actor.userId,
      is_admin: actor.isAdmin ? 1 : 0
    };
    const permission = await canEndCallRow(c.env.DB, row, user);
    if (!permission.allowed && row.status === 'active') {
      await c.env.DB
        .prepare(
          `UPDATE call_participants
           SET role = 'invited', joined_at = NULL
           WHERE call_id = ? AND user_id = ? AND role != 'creator'`
        )
        .bind(ctx.callId, actor.userId)
        .run();
    }
    if (actor.via === 'media-control' && actor.controlKey) {
      await revokeMediaControlCredential(c.env, actor.controlKey);
    }
    const call = await loadCallJson(c.env, ctx.callId);
    if (row.status === 'active' && call) {
      const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) => Number(member.user_id));
      runBestEffort(c, notifyCallState(c.env, memberIds, call));
    }
    return c.json({ ok: true, revision: Number(result.data?.revision || 0), call });
  });
}

async function endCallWithNotifications(c, row, callId) {
  const id = Number(callId);
  await c.env.DB
    .prepare(
      `UPDATE room_calls
       SET status = 'ended', ended_at = CURRENT_TIMESTAMP
       WHERE id = ? AND status = 'active'`
    )
    .bind(id)
    .run();
  const call = await loadCallJson(c.env, id);
  runBestEffort(c, cleanupEndedMeetings(c.env, [id]));
  const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) =>
    Number(member.user_id)
  );
  const roomRef = { id: Number(row.channel_id), kind: row.channel_kind };
  runBestEffort(
    c,
    Promise.allSettled([
      notifyCallEnded(c.env, memberIds, { callId: id, room: roomRef }),
      notifyCallState(c.env, memberIds, call)
    ])
  );
  return call;
}

// ---------------------------------------------------------------------------
// Media ticket + control credential (SESSIONS KV only, no D1 migration)
// ---------------------------------------------------------------------------

// In-isolate single-use lock for ticket exchange. KV has no atomic
// get-and-delete across isolates; delete-before-use plus a consumed marker
// keep the reuse window as small as possible (accepted best-effort design).
const mediaTicketLocks = new WeakMap();

async function consumeMediaTicket(c, ticket) {
  const env = c.env;
  if (typeof ticket !== 'string' || !MEDIA_TOKEN_PATTERN.test(ticket)) {
    return { error: errorResponse('媒体票据无效', 401, 'MEDIA_TICKET_INVALID') };
  }
  let locks = mediaTicketLocks.get(env);
  if (!locks) {
    locks = new Map();
    mediaTicketLocks.set(env, locks);
  }
  const previous = locks.get(ticket) || null;
  let release = () => {};
  const gate = new Promise((resolve) => {
    release = resolve;
  });
  locks.set(ticket, gate);
  try {
    if (previous) {
      await previous;
    }
    const key = `${MEDIA_KV_PREFIX}ticket:${ticket}`;
    const usedKey = `${MEDIA_KV_PREFIX}ticket-used:${ticket}`;
    const alreadyUsed = await env.SESSIONS.get(usedKey);
    if (alreadyUsed) {
      return { error: errorResponse('媒体票据已被使用', 409, 'MEDIA_TICKET_USED') };
    }
    const raw = await env.SESSIONS.get(key);
    if (!raw) {
      return alreadyUsed
        ? { error: errorResponse('媒体票据已被使用', 409, 'MEDIA_TICKET_USED') }
        : { error: errorResponse('媒体票据无效', 401, 'MEDIA_TICKET_INVALID') };
    }
    // Delete before use: any later exchange of the same ticket must fail.
    await env.SESSIONS.delete(key);
    let payload = null;
    try {
      payload = JSON.parse(raw);
    } catch {
      payload = null;
    }
    if (!isJsonObject(payload)) {
      return { error: errorResponse('媒体票据无效', 401, 'MEDIA_TICKET_INVALID') };
    }
    const expiresAt = Number(payload.expiresAt || 0);
    if (!Number.isFinite(expiresAt) || expiresAt <= Date.now()) {
      await env.SESSIONS.put(usedKey, '1', {
        expirationTtl: Math.max(MEDIA_TICKET_TTL_SECONDS, 60)
      });
      return { error: errorResponse('媒体票据已过期', 410, 'MEDIA_TICKET_EXPIRED') };
    }
    await env.SESSIONS.put(usedKey, '1', {
      expirationTtl: Math.max(MEDIA_TICKET_TTL_SECONDS, 60)
    });
    return { record: payload };
  } finally {
    if (locks.get(ticket) === gate) {
      locks.delete(ticket);
    }
    release();
  }
}

async function putMediaControlCredential(env, { callId, userId }) {
  if (!env?.SESSIONS) {
    return null;
  }
  const token = randomToken(32);
  const key = `${MEDIA_KV_PREFIX}control:${await hashToken(token)}`;
  const expiresAt = Date.now() + MEDIA_CONTROL_TTL_SECONDS * 1000;
  await env.SESSIONS.put(
    key,
    JSON.stringify({ callId: Number(callId), userId: Number(userId), expiresAt }),
    { expirationTtl: MEDIA_CONTROL_TTL_SECONDS }
  );
  return { token, key, expiresAt };
}

async function revokeMediaControlCredential(env, key) {
  try {
    await env?.SESSIONS?.delete(key);
  } catch {
    // best-effort revoke
  }
}

// Authorized ONLY by the X-Media-Control header; never by the user session.
async function authenticateMediaControl(c) {
  const token = String(c.req.header('x-media-control') || '').trim();
  if (!token) {
    return { error: errorResponse('缺少媒体控制凭证', 401, 'MEDIA_CONTROL_REQUIRED') };
  }
  if (!MEDIA_TOKEN_PATTERN.test(token)) {
    return { error: errorResponse('媒体控制凭证无效', 401, 'MEDIA_CONTROL_INVALID') };
  }
  const key = `${MEDIA_KV_PREFIX}control:${await hashToken(token)}`;
  const raw = await c.env.SESSIONS.get(key);
  if (!raw) {
    return { error: errorResponse('媒体控制凭证无效', 401, 'MEDIA_CONTROL_INVALID') };
  }
  let cred = null;
  try {
    cred = JSON.parse(raw);
  } catch {
    cred = null;
  }
  const expiresAt = Number(cred?.expiresAt || 0);
  if (
    !isJsonObject(cred) ||
    !Number.isSafeInteger(Number(cred.callId)) ||
    !Number.isSafeInteger(Number(cred.userId)) ||
    !Number.isFinite(expiresAt) ||
    expiresAt <= Date.now()
  ) {
    return { error: errorResponse('媒体控制凭证无效', 401, 'MEDIA_CONTROL_INVALID') };
  }
  return { cred: { callId: Number(cred.callId), userId: Number(cred.userId), key } };
}

// ---------------------------------------------------------------------------
// Routes
// ---------------------------------------------------------------------------

export function registerCallRoutes(app) {
  // Authenticated: mint a one-time media ticket for the Flutter relay.
  // URL is derived from the request origin so the ticket works on any deployment.
  app.post('/api/calls/:id/media-session', async (c) => {
    const session = c.get('session');
    const callId = parsePositiveId(c.req.param('id'));
    if (!callId) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const row = await getCallRow(c.env.DB, callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    if (row.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const userId = Number(session.userId);
    if (!(await hasCallJoinAccess(c.env, row, userId, Boolean(session.isAdmin)))) {
      return errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }
    if (!resolveSfuConfig(c.env) && !resolveRealtimeKitConfig(c.env)) {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }
    const ticket = randomToken(32);
    const expiresAt = Date.now() + MEDIA_TICKET_TTL_SECONDS * 1000;
    await c.env.SESSIONS.put(
      `${MEDIA_KV_PREFIX}ticket:${ticket}`,
      JSON.stringify({ callId, userId, expiresAt }),
      { expirationTtl: MEDIA_TICKET_TTL_SECONDS }
    );
    const origin = new URL(c.req.url).origin;
    return c.json({
      url: `${origin}/media-call?ticket=${encodeURIComponent(ticket)}`,
      expiresAt: new Date(expiresAt).toISOString(),
      expiresIn: MEDIA_TICKET_TTL_SECONDS
    });
  });

  // Public: exchange the one-time ticket for a RealtimeKit authToken plus a
  // short-lived call-scoped control credential. No user session involved.
  app.post('/api/calls/media-session/exchange', async (c) => {
    const payload = await parseJsonRequest(c.req.raw);
    if (!isJsonObject(payload) || typeof payload.ticket !== 'string' || !payload.ticket.trim()) {
      return errorResponse('请求体必须是 JSON 对象', 400, 'VALIDATION');
    }
    const consumed = await consumeMediaTicket(c, payload.ticket.trim());
    if (consumed.error) {
      return consumed.error;
    }
    const callId = Number(consumed.record.callId || 0);
    const userId = Number(consumed.record.userId || 0);

    const row = await getCallRow(c.env.DB, callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    if (row.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const user = await getActiveUser(c.env.DB, userId);
    if (!user) {
      return errorResponse('账号已不可用', 401, 'ACCOUNT_UNAVAILABLE');
    }
    const isAdmin = Boolean(Number(user.is_admin));
    if (!(await hasCallJoinAccess(c.env, row, userId, isAdmin))) {
      return errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }
    const displayName = memberDisplayName(user, `用户 ${userId}`);

    if (resolveSfuConfig(c.env)) {
      await c.env.DB
        .prepare(
          `INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at, created_at)
           SELECT ?, ?, 'joined', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
           WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')
           ON CONFLICT(call_id, user_id) DO UPDATE SET
             role = CASE WHEN call_participants.role = 'creator' THEN 'creator' ELSE 'joined' END,
             joined_at = COALESCE(call_participants.joined_at, CURRENT_TIMESTAMP)`
        )
        .bind(callId, userId, callId)
        .run();
      const freshRow = await getCallRow(c.env.DB, callId);
      if (!freshRow || freshRow.status !== 'active') {
        return errorResponse('通话已结束', 409, 'CALL_ENDED');
      }
      const call = await loadCallJson(c.env, callId);
      if (!call || call.status !== 'active') {
        return errorResponse('通话已结束', 409, 'CALL_ENDED');
      }
      const control = await putMediaControlCredential(c.env, { callId, userId });
      if (!control) {
        return errorResponse('通话媒体数据暂不可用', 503, 'MEDIA_STORAGE_UNAVAILABLE');
      }
      const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) =>
        Number(member.user_id)
      );
      runBestEffort(c, notifyCallState(c.env, memberIds, call));
      return c.json({
        call,
        ownName: displayName,
        ownUserId: userId,
        mediaControlToken: control.token,
        mediaControlExpiresAt: new Date(control.expiresAt).toISOString(),
        sfu: true
      });
    }

    const config = resolveRealtimeKitConfig(c.env);
    if (!config) {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }

    const ensured = await ensureCallMeeting(c.env, callId);
    if (ensured.status === 'ended' || ensured.status === 'not_found') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (ensured.status === 'unconfigured') {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }
    if (ensured.status !== 'active' || !ensured.meetingId) {
      return errorResponse('通话媒体服务暂不可用，请稍后重试', 503, 'CALL_MEDIA_UNAVAILABLE');
    }
    const meetingId = ensured.meetingId;

    const rowBeforeToken = await getCallRow(c.env.DB, callId);
    if (!rowBeforeToken || rowBeforeToken.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (!(await hasCallJoinAccess(c.env, rowBeforeToken, userId, isAdmin))) {
      return errorResponse('通话已结束或你已不在该会话中', 409, 'CALL_ENDED');
    }

    const presetName =
      Number(rowBeforeToken.created_by) === userId ? HOST_PRESET : PARTICIPANT_PRESET;
    const tokenResult = await realtimeKitEnsureParticipantToken(config, meetingId, {
      callId,
      userId,
      name: displayName,
      presetName
    });
    // The token request awaited an external API: re-validate before handing
    // anything out or persisting participation.
    const rowAfterToken = await getCallRow(c.env.DB, callId);
    if (!rowAfterToken || rowAfterToken.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (!(await hasCallJoinAccess(c.env, rowAfterToken, userId, isAdmin))) {
      return errorResponse('通话已结束或你已不在该会话中', 409, 'CALL_ENDED');
    }
    if (!tokenResult.ok || !tokenResult.token) {
      return errorResponse('无法获取通话凭证，请稍后重试', 502, 'CALL_MEDIA_ERROR');
    }

    await c.env.DB
      .prepare(
        `INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at, created_at)
         SELECT ?, ?, 'joined', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
         WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')
         ON CONFLICT(call_id, user_id) DO UPDATE SET
           role = CASE WHEN call_participants.role = 'creator' THEN 'creator' ELSE 'joined' END,
           joined_at = COALESCE(call_participants.joined_at, CURRENT_TIMESTAMP)`
      )
      .bind(callId, userId, callId)
      .run();

    const memberIds = (await listRoomMembers(c.env.DB, rowBeforeToken.channel_id)).map(
      (member) => Number(member.user_id)
    );
    const call = await loadCallJson(c.env, callId);
    if (!call || call.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const finalRow = await getCallRow(c.env.DB, callId);
    if (
      !finalRow ||
      finalRow.status !== 'active' ||
      !(await hasCallJoinAccess(c.env, finalRow, userId, isAdmin))
    ) {
      return errorResponse('通话已结束或你已不在该会话中', 409, 'CALL_ENDED');
    }

    const control = await putMediaControlCredential(c.env, { callId, userId });
    if (!control) {
      return errorResponse('通话媒体数据暂不可用', 503, 'MEDIA_STORAGE_UNAVAILABLE');
    }
    runBestEffort(c, notifyCallState(c.env, memberIds, call));

    return c.json({
      authToken: tokenResult.token,
      call,
      ownName: displayName,
      ownUserId: userId,
      meetingId,
      mediaControlToken: control.token,
      mediaControlExpiresAt: new Date(control.expiresAt).toISOString()
    });
  });

  // Call-scoped media control endpoints: authorized ONLY by X-Media-Control.
  app.get('/api/calls/media-control/status', async (c) => {
    const auth = await authenticateMediaControl(c);
    if (auth.error) return auth.error;
    const { cred } = auth;
    const row = await getCallRow(c.env.DB, cred.callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const user = await getActiveUser(c.env.DB, cred.userId);
    if (!user) {
      return errorResponse('账号已不可用', 401, 'ACCOUNT_INVALID');
    }
    // Revalidate room membership on every poll (active or ended): a removed
    // member must not read call details via a leftover credential.
    if (
      !(await hasCallJoinAccess(c.env, row, cred.userId, Boolean(Number(user.is_admin))))
    ) {
      return errorResponse('你已不在该会话中', 403, 'FORBIDDEN');
    }
    const permission = await canEndCallRow(c.env.DB, row, user);
    const ended = row.status !== 'active';
    const call = await loadCallJson(c.env, cred.callId);
    return c.json({
      call,
      canEnd: Boolean(permission.allowed),
      ended
    });
  });

  app.post('/api/calls/media-control/leave', async (c) => {
    const auth = await authenticateMediaControl(c);
    if (auth.error) return auth.error;
    const { cred } = auth;
    const row = await getCallRow(c.env.DB, cred.callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const user = await getActiveUser(c.env.DB, cred.userId);
    if (!user) {
      return errorResponse('账号已不可用', 401, 'ACCOUNT_INVALID');
    }
    // Removed members cannot mutate participant state with a stale credential.
    if (
      !(await hasCallJoinAccess(c.env, row, cred.userId, Boolean(Number(user.is_admin))))
    ) {
      return errorResponse('你已不在该会话中', 403, 'FORBIDDEN');
    }
    const permission = await canEndCallRow(c.env.DB, row, user);
    if (permission.allowed) {
      // Creators / privileged users must end the call explicitly; leave never ends it.
      return errorResponse('发起人、群主或管理员请结束通话，普通退出不会结束通话', 403, 'USE_CALL_END');
    }
    if (row.status === 'active') {
      await c.env.DB
        .prepare(
          `UPDATE call_participants
           SET role = 'invited', joined_at = NULL
           WHERE call_id = ? AND user_id = ? AND role != 'creator'`
        )
        .bind(cred.callId, cred.userId)
        .run();
    }
    await revokeMediaControlCredential(c.env, cred.key);
    const call = await loadCallJson(c.env, cred.callId);
    if (row.status === 'active' && call) {
      const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) =>
        Number(member.user_id)
      );
      runBestEffort(c, notifyCallState(c.env, memberIds, call));
    }
    return c.json({ ok: true, call });
  });

  app.post('/api/calls/media-control/end', async (c) => {
    const auth = await authenticateMediaControl(c);
    if (auth.error) return auth.error;
    const { cred } = auth;
    const row = await getCallRow(c.env.DB, cred.callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const user = await getActiveUser(c.env.DB, cred.userId);
    if (!user) {
      return errorResponse('账号已不可用', 401, 'ACCOUNT_INVALID');
    }
    const permission = await canEndCallRow(c.env.DB, row, user);
    if (!permission.allowed) {
      return errorResponse('只有通话发起人、群主或管理员可以结束通话', 403, 'FORBIDDEN');
    }
    if (row.status !== 'active') {
      await revokeMediaControlCredential(c.env, cred.key);
      return c.json({ ok: true, call: await loadCallJson(c.env, cred.callId), ended: true });
    }
    const call = await endCallWithNotifications(c, row, cred.callId);
    await revokeMediaControlCredential(c.env, cred.key);
    return c.json({ ok: true, call, ended: true });
  });

  app.get('/api/calls/active', async (c) => {
    const session = c.get('session');
    const rawChannelId = c.req.query('channelId');
    const rawChannelKind = c.req.query('channelKind');
    const hasChannelId = rawChannelId !== undefined && String(rawChannelId).trim() !== '';
    const hasChannelKind = rawChannelKind !== undefined && String(rawChannelKind).trim() !== '';

    if (hasChannelId || hasChannelKind) {
      if (!hasChannelId || !hasChannelKind) {
        return errorResponse('参数无效', 400, 'VALIDATION');
      }
      const channelId = parsePositiveId(String(rawChannelId));
      const channelKind = String(rawChannelKind).trim();
      if (!channelId || !ROOM_KINDS.includes(channelKind)) {
        return errorResponse('参数无效', 400, 'VALIDATION');
      }
      const room = await requireAccessibleRoom(
        c.env.DB,
        session.userId,
        channelKind,
        channelId,
        Boolean(session.isAdmin)
      );
      if (!room) {
        return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
      }
      const { results } = await c.env.DB.prepare(
        `${CALL_SELECT}
         WHERE rc.channel_id = ?
           AND rc.channel_kind = ?
           AND rc.status = 'active'
         ORDER BY rc.id DESC
         LIMIT 1`
      )
        .bind(channelId, channelKind)
        .all();
      const rows = results?.[0] ? [results[0]] : [];
      const [call] = await hydrateCalls(c.env, rows);
      return c.json({ call: call || null });
    }

    const { results } = await c.env.DB.prepare(
      `${CALL_SELECT}
       JOIN channels ch
         ON ch.id = rc.channel_id
        AND ch.deleted_at IS NULL
        AND ch.kind = rc.channel_kind
       WHERE rc.status = 'active'
         AND (
           EXISTS (
             SELECT 1 FROM channel_members cm
             WHERE cm.channel_id = rc.channel_id AND cm.user_id = ?
           )
           OR ? = 1
         )
       ORDER BY rc.created_at DESC, rc.id DESC
       LIMIT 100`
    )
      .bind(Number(session.userId), session.isAdmin ? 1 : 0)
      .all();
    const calls = await hydrateCalls(c.env, results || []);
    return c.json({ calls });
  });

  app.post('/api/calls', async (c) => {
    const session = c.get('session');
    const payload = await parseJsonRequest(c.req.raw);
    if (!isJsonObject(payload)) {
      return errorResponse('请求体必须是 JSON 对象', 400, 'VALIDATION');
    }
    const channelId = parsePositiveId(payload.channelId);
    const channelKind = String(payload.channelKind || '').trim();
    const kind = String(payload.kind || '').trim();
    if (!channelId || !ROOM_KINDS.includes(channelKind) || !CALL_KINDS.includes(kind)) {
      return errorResponse('参数无效', 400, 'VALIDATION');
    }

    let requestedInvitees = null;
    if (payload.inviteUserIds !== undefined && payload.inviteUserIds !== null) {
      requestedInvitees = parseUserIdList(payload.inviteUserIds);
      if (!requestedInvitees) {
        return errorResponse('邀请成员参数无效', 400, 'VALIDATION');
      }
    }

    const userId = Number(session.userId);
    const room = await requireAccessibleRoom(
      c.env.DB,
      userId,
      channelKind,
      channelId,
      Boolean(session.isAdmin)
    );
    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }
    const membership = await getChannelMembership(c.env.DB, channelId, userId);
    if (!membership) {
      return errorResponse('你不在该会话中，无法发起通话', 403, 'FORBIDDEN');
    }

    const memberRows = await listRoomMembers(c.env.DB, channelId);
    const memberIds = memberRows.map((row) => Number(row.user_id));
    const memberIdSet = new Set(memberIds);
    if (!memberIdSet.has(userId)) {
      return errorResponse('你不在该会话中，无法发起通话', 403, 'FORBIDDEN');
    }
    const memberById = new Map(memberRows.map((row) => [Number(row.user_id), row]));

    const inviteeIds =
      requestedInvitees === null
        ? channelKind === 'dm'
          ? memberIds.filter((id) => id !== userId)
          : []
        : requestedInvitees.filter((id) => id !== userId);
    if (inviteeIds.some((id) => !memberIdSet.has(id))) {
      return errorResponse('被邀请人不在该会话中', 400, 'VALIDATION');
    }

    const creatorName = memberDisplayName(
      memberById.get(userId),
      session.displayName || '成员'
    );

    // Only one active call per channel. End the previous active call, insert
    // the new call, and create its participants in one atomic D1 batch. The
    // RealtimeKit meeting is provisioned afterwards (and retried on demand by
    // /token) so a failed insert never leaves an orphan meeting behind.
    const meetingTitle = buildCallTitle(kind, creatorName);
    let batchResult = null;
    let previousCallIds = [];
    let callId = 0;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      const batchStatements = [
        c.env.DB.prepare(
          `UPDATE room_calls
           SET status = 'ended', ended_at = CURRENT_TIMESTAMP
           WHERE channel_id = ? AND status = 'active'
           RETURNING id`
        ).bind(channelId),
        c.env.DB.prepare(
          `INSERT INTO room_calls (channel_id, channel_kind, kind, status, created_by)
           VALUES (?, ?, ?, 'active', ?)
           RETURNING id`
        ).bind(channelId, channelKind, kind, userId),
        c.env.DB.prepare(
          `INSERT OR IGNORE INTO call_participants (call_id, user_id, role, invited_by)
           SELECT rc.id, ?, 'creator', ?
           FROM room_calls rc
           WHERE rc.channel_id = ?
             AND rc.status = 'active'
             AND rc.created_by = ?`
        ).bind(userId, userId, channelId, userId)
      ];
      for (const inviteeId of inviteeIds) {
        batchStatements.push(
          c.env.DB.prepare(
            `INSERT OR IGNORE INTO call_participants (call_id, user_id, role, invited_by)
             SELECT rc.id, ?, 'invited', ?
             FROM room_calls rc
             WHERE rc.channel_id = ?
               AND rc.status = 'active'
               AND rc.created_by = ?`
          ).bind(inviteeId, userId, channelId, userId)
        );
      }
      try {
        batchResult = await c.env.DB.batch(batchStatements);
      } catch (error) {
        if (attempt < 2 && String(error?.message || '').includes('UNIQUE')) {
          continue;
        }
        throw error;
      }
      const endedRows = Array.isArray(batchResult?.[0]?.results)
        ? batchResult[0].results
        : [];
      previousCallIds = endedRows
        .map((item) => Number(item?.id))
        .filter((id) => Number.isSafeInteger(id) && id > 0);
      const insertedRows = Array.isArray(batchResult?.[1]?.results)
        ? batchResult[1].results
        : [];
      callId = Number(insertedRows[0]?.id || batchResult?.[1]?.meta?.last_row_id || 0);
      break;
    }
    if (!callId) {
      throw new Error('Failed to create call');
    }

    const config = resolveRealtimeKitConfig(c.env);
    let call = await loadCallJson(c.env, callId);
    if (config && call?.status === 'active') {
      await ensureCallMeeting(c.env, callId, { title: meetingTitle });
      call = await loadCallJson(c.env, callId);
    }
    const stillActive = Boolean(
      call && call.status === 'active' && Number(call.id) === callId
    );

    const roomRef = { id: channelId, kind: channelKind };
    const inviteRoom = {
      id: channelId,
      kind: channelKind,
      name: channelKind === 'dm' ? creatorName : room.name || ''
    };

    const tasks = [];
    for (const previousCallId of previousCallIds) {
      const previousCall = await loadCallJson(c.env, previousCallId);
      tasks.push(notifyCallEnded(c.env, memberIds, { callId: previousCallId, room: roomRef }));
      if (previousCall) {
        tasks.push(notifyCallState(c.env, memberIds, previousCall));
      }
    }
    if (previousCallIds.length) {
      runBestEffort(c, cleanupEndedMeetings(c.env, previousCallIds));
    }
    if (stillActive) {
      tasks.push(notifyCallState(c.env, memberIds, call));
      if (inviteeIds.length) {
        tasks.push(
          notifyCallInvited(c.env, inviteeIds, {
            call,
            inviter: { id: userId, displayName: creatorName },
            room: inviteRoom
          })
        );
      }
    }
    if (tasks.length) {
      runBestEffort(c, Promise.allSettled(tasks));
    }

    if (!stillActive) {
      return errorResponse('通话已被新的通话取代', 409, 'CALL_ENDED');
    }
    return c.json({ call }, 201);
  });

  app.post('/api/calls/:id/token', async (c) => {
    const session = c.get('session');
    const callId = parsePositiveId(c.req.param('id'));
    if (!callId) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const row = await getCallRow(c.env.DB, callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    if (row.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }

    const userId = Number(session.userId);
    const room = await requireAccessibleRoom(
      c.env.DB,
      userId,
      row.channel_kind,
      row.channel_id,
      Boolean(session.isAdmin)
    );
    if (!room) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }
    const membership = await getChannelMembership(c.env.DB, row.channel_id, userId);
    if (!membership) {
      return errorResponse('你不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }

    if (resolveSfuConfig(c.env)) {
      const userRow = await c.env.DB
        .prepare('SELECT username, display_name FROM users WHERE id = ? LIMIT 1')
        .bind(userId)
        .all();
      const sfuDisplayName = memberDisplayName(userRow.results?.[0], session.displayName || '成员');
      const control = await putMediaControlCredential(c.env, { callId, userId });
      if (!control) {
        return errorResponse('通话媒体数据暂不可用', 503, 'MEDIA_STORAGE_UNAVAILABLE');
      }
      await c.env.DB
        .prepare(
          `INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at, created_at)
           SELECT ?, ?, 'joined', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
           WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')
           ON CONFLICT(call_id, user_id) DO UPDATE SET
             role = CASE WHEN call_participants.role = 'creator' THEN 'creator' ELSE 'joined' END,
             joined_at = COALESCE(call_participants.joined_at, CURRENT_TIMESTAMP)`
        )
        .bind(callId, userId, callId)
        .run();
      const call = await loadCallJson(c.env, callId);
      if (!call || call.status !== 'active') {
        return errorResponse('通话已结束', 409, 'CALL_ENDED');
      }
      return c.json({
        call,
        ownName: sfuDisplayName,
        ownUserId: userId,
        mediaControlToken: control.token,
        mediaControlExpiresAt: new Date(control.expiresAt).toISOString(),
        sfu: true
      });
    }

    const config = resolveRealtimeKitConfig(c.env);
    if (!config) {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }

    const userResult = await c.env.DB.prepare(
      'SELECT display_name, username FROM users WHERE id = ? LIMIT 1'
    )
      .bind(userId)
      .all();
    const displayName = memberDisplayName(userResult.results?.[0], session.displayName || '成员');

    const ensured = await ensureCallMeeting(c.env, callId);
    if (ensured.status === 'ended' || ensured.status === 'not_found') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (ensured.status === 'unconfigured') {
      return errorResponse('通话服务尚未配置', 503, 'CALL_NOT_CONFIGURED');
    }
    if (ensured.status !== 'active' || !ensured.meetingId) {
      return errorResponse('通话媒体服务暂不可用，请稍后重试', 503, 'CALL_MEDIA_UNAVAILABLE');
    }
    const meetingId = ensured.meetingId;
    const rowBeforeToken = await getCallRow(c.env.DB, callId);
    if (!rowBeforeToken || rowBeforeToken.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (!(await hasCallJoinAccess(c.env, rowBeforeToken, userId, session.isAdmin))) {
      return errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }

    const presetName = Number(rowBeforeToken.created_by) === userId ? HOST_PRESET : PARTICIPANT_PRESET;
    const tokenResult = await realtimeKitEnsureParticipantToken(config, meetingId, {
      callId,
      userId,
      name: displayName,
      presetName
    });
    // The token request awaited the RealtimeKit API: never hand out a token or
    // persist participation if the call ended in the meantime.
    const rowAfterToken = await getCallRow(c.env.DB, callId);
    if (!rowAfterToken || rowAfterToken.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    if (!(await hasCallJoinAccess(c.env, rowAfterToken, userId, session.isAdmin))) {
      return errorResponse('你已不在该会话中，无法加入通话', 403, 'FORBIDDEN');
    }
    if (!tokenResult.ok || !tokenResult.token) {
      return errorResponse('无法获取通话凭证，请稍后重试', 502, 'CALL_MEDIA_ERROR');
    }

    await c.env.DB.prepare(
      `INSERT INTO call_participants (call_id, user_id, role, invited_by, joined_at, created_at)
       SELECT ?, ?, 'joined', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
       WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')
       ON CONFLICT(call_id, user_id) DO UPDATE SET
         role = CASE WHEN call_participants.role = 'creator' THEN 'creator' ELSE 'joined' END,
         joined_at = COALESCE(call_participants.joined_at, CURRENT_TIMESTAMP)`
    )
      .bind(callId, userId, callId)
      .run();

    const memberIds = (await listRoomMembers(c.env.DB, rowBeforeToken.channel_id)).map((member) =>
      Number(member.user_id)
    );
    const call = await loadCallJson(c.env, callId);
    if (!call || call.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const finalRow = await getCallRow(c.env.DB, callId);
    if (
      !finalRow ||
      finalRow.status !== 'active' ||
      !(await hasCallJoinAccess(c.env, finalRow, userId, session.isAdmin))
    ) {
      return errorResponse('通话已结束或你已不在该会话中', 409, 'CALL_ENDED');
    }
    runBestEffort(c, notifyCallState(c.env, memberIds, call));

    return c.json({
      call,
      authToken: tokenResult.token,
      meetingId
    });
  });

  app.post('/api/calls/:id/end', async (c) => {
    const session = c.get('session');
    const callId = parsePositiveId(c.req.param('id'));
    if (!callId) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const row = await getCallRow(c.env.DB, callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }

    const userId = Number(session.userId);
    const membership = await getChannelMembership(c.env.DB, row.channel_id, userId);
    const allowed =
      Boolean(session.isAdmin) ||
      Number(row.created_by) === userId ||
      ['owner', 'admin'].includes(membership?.role || '');
    if (!allowed) {
      return errorResponse('只有通话发起人、群主或管理员可以结束通话', 403, 'FORBIDDEN');
    }

    if (row.status !== 'active') {
      return c.json({ call: await loadCallJson(c.env, callId) });
    }

    await c.env.DB.prepare(
      `UPDATE room_calls
       SET status = 'ended', ended_at = CURRENT_TIMESTAMP
       WHERE id = ? AND status = 'active'`
    )
      .bind(callId)
      .run();

    const call = await loadCallJson(c.env, callId);
    runBestEffort(c, cleanupEndedMeetings(c.env, [callId]));
    const memberIds = (await listRoomMembers(c.env.DB, row.channel_id)).map((member) =>
      Number(member.user_id)
    );
    const roomRef = { id: Number(row.channel_id), kind: row.channel_kind };
    runBestEffort(
      c,
      Promise.allSettled([
        notifyCallEnded(c.env, memberIds, { callId, room: roomRef }),
        notifyCallState(c.env, memberIds, call)
      ])
    );

    return c.json({ call });
  });

  app.post('/api/calls/:id/invite', async (c) => {
    const session = c.get('session');
    const callId = parsePositiveId(c.req.param('id'));
    if (!callId) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    const payload = await parseJsonRequest(c.req.raw);
    if (!isJsonObject(payload)) {
      return errorResponse('请求体必须是 JSON 对象', 400, 'VALIDATION');
    }
    const requested = parseUserIdList(payload.userIds);
    if (!requested?.length) {
      return errorResponse('邀请成员参数无效', 400, 'VALIDATION');
    }

    const row = await getCallRow(c.env.DB, callId);
    if (!row) {
      return errorResponse('通话不存在', 404, 'NOT_FOUND');
    }
    if (row.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }

    const userId = Number(session.userId);
    const room = await requireAccessibleRoom(
      c.env.DB,
      userId,
      row.channel_kind,
      row.channel_id,
      Boolean(session.isAdmin)
    );
    const membership = await getChannelMembership(c.env.DB, row.channel_id, userId);
    if (!room || !membership) {
      return errorResponse('无权访问该会话', 403, 'FORBIDDEN');
    }

    const actorResult = await c.env.DB.prepare(
      'SELECT role FROM call_participants WHERE call_id = ? AND user_id = ? LIMIT 1'
    )
      .bind(callId, userId)
      .all();
    const actorRole = actorResult.results?.[0]?.role || '';
    if (Number(row.created_by) !== userId && !['creator', 'joined'].includes(actorRole)) {
      return errorResponse('只有通话发起人或已加入的参与者可以邀请成员', 403, 'FORBIDDEN');
    }

    let memberRows = await listRoomMembers(c.env.DB, row.channel_id);
    let memberById = new Map(memberRows.map((member) => [Number(member.user_id), member]));
    if (!memberById.has(userId)) {
      return errorResponse('你不在该会话中，无法邀请成员', 403, 'FORBIDDEN');
    }
    if (requested.some((id) => !memberById.has(id))) {
      return errorResponse('被邀请人不在该会话中', 400, 'VALIDATION');
    }

    const existingResult = await c.env.DB.prepare(
      'SELECT user_id FROM call_participants WHERE call_id = ?'
    )
      .bind(callId)
      .all();
    const existingIds = new Set(
      (existingResult.results || []).map((item) => Number(item.user_id))
    );
    const creatorId = Number(row.created_by);
    const newInviteeIds = requested.filter(
      (id) => id !== creatorId && id !== userId && !existingIds.has(id)
    );
    if (!newInviteeIds.length) {
      const current = await loadCallJson(c.env, callId);
      if (!current || current.status !== 'active') {
        return errorResponse('通话已结束', 409, 'CALL_ENDED');
      }
      return c.json({ call: current });
    }

    const config = resolveRealtimeKitConfig(c.env);
    if (config && row.meeting_id) {
      await Promise.allSettled(
        newInviteeIds.map((inviteeId) =>
          realtimeKitAddParticipant(config, row.meeting_id, {
            callId,
            userId: inviteeId,
            name: memberDisplayName(memberById.get(inviteeId), `用户 ${inviteeId}`),
            presetName: PARTICIPANT_PRESET
          })
        )
      );
    }

    // Every external await above may outlive the call or the room membership.
    const freshRow = await getCallRow(c.env.DB, callId);
    if (!freshRow || freshRow.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    memberRows = await listRoomMembers(c.env.DB, row.channel_id);
    memberById = new Map(memberRows.map((member) => [Number(member.user_id), member]));
    if (!memberById.has(userId)) {
      return errorResponse('你不在该会话中，无法邀请成员', 403, 'FORBIDDEN');
    }
    if (newInviteeIds.some((id) => !memberById.has(id))) {
      return errorResponse('被邀请人不在该会话中', 400, 'VALIDATION');
    }

    await c.env.DB.batch(
      newInviteeIds.map((inviteeId) =>
        c.env.DB.prepare(
          `INSERT OR IGNORE INTO call_participants (call_id, user_id, role, invited_by)
           SELECT ?, ?, 'invited', ?
           WHERE EXISTS (SELECT 1 FROM room_calls WHERE id = ? AND status = 'active')`
        ).bind(callId, inviteeId, userId, callId)
      )
    );

    let call = await loadCallJson(c.env, callId);
    if (!call || call.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const inviterName = memberDisplayName(
      memberById.get(userId),
      session.displayName || '成员'
    );
    const roomName =
      row.channel_kind === 'dm' ? inviterName : (await getRoomName(c.env, row, userId, session)) || '';
    const finalRow = await getCallRow(c.env.DB, callId);
    if (!finalRow || finalRow.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    call = await loadCallJson(c.env, callId);
    if (!call || call.status !== 'active') {
      return errorResponse('通话已结束', 409, 'CALL_ENDED');
    }
    const memberIds = [...memberById.keys()];

    runBestEffort(
      c,
      Promise.allSettled([
        notifyCallState(c.env, memberIds, call),
        notifyCallInvited(c.env, newInviteeIds, {
          call,
          inviter: { id: userId, displayName: inviterName },
          room: { id: Number(row.channel_id), kind: row.channel_kind, name: roomName }
        })
      ])
    );

    return c.json({ call });
  });

  registerSfuCallRoutes(app);
}

async function getRoomName(env, row, userId, session) {
  const room = await requireAccessibleRoom(
    env.DB,
    userId,
    row.channel_kind,
    row.channel_id,
    Boolean(session.isAdmin)
  );
  return room?.name || '';
}
