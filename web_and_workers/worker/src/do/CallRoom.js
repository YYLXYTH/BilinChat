// Durable Object: one instance per call, owning Cloudflare Realtime SFU room
// state (participant sessions, published tracks, subscriptions, pending
// renegotiation offers). Every mutation is serialized through a promise queue
// so SFU track operations never overlap on the same session.
//
// Topology per participant:
//   - producer session: client offer (local tracks) -> SFU answer
//   - consumer session: SFU offer (remote tracks)   -> client answer via /renegotiate
//
// All state is persisted in DO storage so an eviction/restart keeps track ids.

import { createSfuClient, SfuRequestError } from '../sfu.js';

const STATE_KEY = 'call_room_state';
const STALE_PARTICIPANT_MS = 60_000;
const ALARM_INTERVAL_MS = 30_000;
const MAX_SDP_LENGTH = 256_000;
const MAX_PUBLISH_TRACKS = 4;
const SUB_RETRY_COOLDOWN_MS = 5_000;
const PARTICIPANT_TOUCH_PERSIST_MS = 15_000;

function isDisconnectedSessionError(error) {
  if (!error) return false;
  const msg = String(error.message || '').toLowerCase();
  const code = String(error.code || '').toLowerCase();
  if (error.status === 425 || code === 'session_error') return true;
  if (error.status === 404 && (code === 'sfu_error' || msg.includes('session'))) return true;
  return (
    msg.includes('session appears to be disconnected') ||
    msg.includes('peerconnection is connected') ||
    msg.includes('session is disconnected') ||
    (msg.includes('peerconnection') && msg.includes('disconnected'))
  );
}

class RoomError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

function emptyState() {
  return { revision: 0, seq: 0, participants: {}, publications: {} };
}

function normalizeState(raw) {
  const state = raw && typeof raw === 'object' ? raw : emptyState();
  state.revision = Number.isFinite(Number(state.revision)) ? Number(state.revision) : 0;
  state.seq = Number.isFinite(Number(state.seq)) ? Number(state.seq) : 0;
  state.participants = state.participants && typeof state.participants === 'object' ? state.participants : {};
  state.publications = state.publications && typeof state.publications === 'object' ? state.publications : {};
  return state;
}

function newId(prefix) {
  const raw = typeof crypto !== 'undefined' && crypto.randomUUID ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`;
  return `${prefix}_${String(raw).replace(/-/g, '')}`;
}

function validSdp(value) {
  const sdp = String(value || '');
  return sdp.length > 0 && sdp.length <= MAX_SDP_LENGTH ? sdp : '';
}

function publicParticipants(state) {
  return Object.values(state.participants)
    .map((p) => ({ userId: Number(p.userId), name: String(p.name || ''), isCreator: Boolean(p.isCreator) }))
    .sort((a, b) => a.userId - b.userId);
}

function publicPublications(state) {
  return Object.values(state.publications).map((pub) => ({
    id: pub.id,
    userId: Number(pub.userId),
    kind: pub.kind,
    role: pub.role,
    trackName: pub.trackName
  }));
}

function publicSubscriptions(participant) {
  return Object.entries(participant.subscriptions || {}).map(([pubId, sub]) => ({
    pubId,
    mid: sub.mid
  }));
}

function snapshot(state, participant) {
  return {
    revision: state.revision,
    participants: publicParticipants(state),
    publications: publicPublications(state),
    subscriptions: publicSubscriptions(participant),
    offer: participant.pendingOffer || null
  };
}

export class CallRoom {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.queue = Promise.resolve();
  }

  sfuClient() {
    const appId = String(this.env?.REALTIME_SFU_APP_ID || '').trim();
    const bearerToken = String(this.env?.REALTIME_SFU_BEARER_TOKEN || '').trim();
    if (!appId || !bearerToken) {
      throw new RoomError(503, 'CALL_NOT_CONFIGURED', '通话服务尚未配置');
    }
    return createSfuClient({ appId, bearerToken });
  }

  now() {
    return Date.now();
  }

  serialize(task) {
    const run = this.queue.then(task, task);
    this.queue = run.then(
      () => undefined,
      () => undefined
    );
    return run;
  }

  async loadState() {
    const raw = await this.ctx.storage.get(STATE_KEY);
    return normalizeState(raw);
  }

  async saveState(state) {
    await this.ctx.storage.put(STATE_KEY, state);
  }

  async scheduleAlarm(state) {
    if (!this.ctx.storage?.setAlarm) return;
    try {
      if (Object.keys(state.participants).length > 0) {
        await this.ctx.storage.setAlarm(this.now() + ALARM_INTERVAL_MS);
      } else if (this.ctx.storage.deleteAlarm) {
        await this.ctx.storage.deleteAlarm();
      }
    } catch {
      // alarms are best-effort housekeeping; requests still prune stale peers
    }
  }

  async fetch(request) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';
    let body = {};
    if (request.method !== 'GET') {
      try {
        body = await request.json();
      } catch {
        body = {};
      }
    }
    try {
      if (path === '/state') {
        return this.serialize(async () => {
          const state = await this.loadState();
          return json({ revision: state.revision, participants: publicParticipants(state), publications: publicPublications(state) });
        });
      }
      if (path === '/join') return await this.serialize(() => this.handleJoin(body));
      if (path === '/publish') return await this.serialize(() => this.handlePublish(body));
      if (path === '/unpublish') return await this.serialize(() => this.handleUnpublish(body));
      if (path === '/sync') return await this.serialize(() => this.handleSync(body));
      if (path === '/renegotiate') return await this.serialize(() => this.handleRenegotiate(body));
      if (path === '/leave') return await this.serialize(() => this.handleLeave(body));
      if (path === '/close') return await this.serialize(() => this.handleClose());
      return json({ error: '接口不存在', code: 'NOT_FOUND' }, 404);
    } catch (error) {
      if (error instanceof RoomError) {
        return json({ error: error.message, code: error.code }, error.status);
      }
      if (error instanceof SfuRequestError) {
        if (isDisconnectedSessionError(error)) {
          // Session-level disconnect: client should re-join (same recovery as SFU_SESSION_STALE),
          // never surface raw English SFU messages as an ended call.
          return json(
            { error: '媒体连接中断，正在重新建立连接…', code: 'SFU_SESSION_STALE', retryable: true },
            409
          );
        }
        const status = error.status === 404 || error.status === 410 ? 409 : error.retryable ? 503 : 502;
        return json(
          { error: '通话媒体服务繁忙，请稍后重试', code: 'CALL_MEDIA_ERROR', sfuCode: error.code, retryable: true },
          status
        );
      }
      console.error('CallRoom error', path, error);
      return json({ error: '通话媒体服务暂不可用', code: 'CALL_MEDIA_UNAVAILABLE' }, 503);
    }
  }

  // -------------------------------------------------------------------------
  // Participant lifecycle
  // -------------------------------------------------------------------------

  async dropParticipant(state, userId, sfu) {
    const key = String(userId);
    const participant = state.participants[key];
    if (!participant) return;
    const pubEntries = Object.values(state.publications).filter((pub) => String(pub.userId) === key);
    const pubIds = new Set(pubEntries.map((pub) => pub.id));
    const pubMids = pubEntries.map((pub) => pub.mid).filter(Boolean);
    const subMids = Object.values(participant.subscriptions || {}).map((sub) => sub.mid).filter(Boolean);

    if (sfu) {
      if (pubMids.length && participant.producerSessionId) {
        try {
          await sfu.closeTracks(participant.producerSessionId, pubMids);
        } catch {
          // best-effort: SFU garbage-collects silent tracks and idle sessions
        }
      }
      if (subMids.length && participant.consumerSessionId) {
        try {
          await sfu.closeTracks(participant.consumerSessionId, subMids);
        } catch {
          // best-effort cleanup
        }
      }
      // Close other participants' receiving tracks of this user's publications.
      for (const other of Object.values(state.participants)) {
        if (String(other.userId) === key || !other.subscriptions) continue;
        const midsToClose = [];
        for (const [pubId, sub] of Object.entries(other.subscriptions)) {
          if (pubIds.has(pubId)) {
            midsToClose.push(sub.mid);
            delete other.subscriptions[pubId];
          }
        }
        if (midsToClose.length && other.consumerSessionId) {
          try {
            await sfu.closeTracks(other.consumerSessionId, midsToClose);
          } catch {
            // best-effort cleanup
          }
        }
        if (other.skipped) {
          for (const pubId of pubIds) delete other.skipped[pubId];
        }
      }
    }

    delete state.participants[key];
    for (const pubId of pubIds) delete state.publications[pubId];
  }

  async pruneStale(state, sfu, excludeUserId = '') {
    const cutoff = this.now() - STALE_PARTICIPANT_MS;
    let changed = false;
    for (const [key, participant] of Object.entries(state.participants)) {
      if (String(key) === String(excludeUserId)) continue;
      if (Number(participant.lastSeen || 0) < cutoff) {
        await this.dropParticipant(state, key, sfu);
        changed = true;
      }
    }
    return changed;
  }

  requireParticipant(state, body) {
    const key = String(body?.userId ?? '');
    const participant = state.participants[key];
    if (!participant || !body.generation || String(participant.generation) !== String(body.generation)) {
      throw new RoomError(409, 'SFU_SESSION_STALE', '通话媒体会话已失效，请重新加入');
    }
    return participant;
  }

  async handleJoin(body) {
    const userId = String(body?.userId ?? '').trim();
    if (!userId || !Number.isSafeInteger(Number(body?.userId)) || Number(body.userId) <= 0) {
      throw new RoomError(400, 'VALIDATION', '参数无效');
    }
    const sfu = this.sfuClient();
    const state = await this.loadState();
    await this.pruneStale(state, sfu);
    if (state.participants[userId]) {
      await this.dropParticipant(state, userId, sfu);
    }
    const producerSessionId = await sfu.createSession();
    let consumerSessionId;
    try {
      consumerSessionId = await sfu.createSession();
    } catch (error) {
      try {
        await sfu.closeTracks(producerSessionId, []);
      } catch {
        // ignore
      }
      throw error;
    }
    const generation = newId('gen').slice(4);
    const participant = {
      userId: Number(userId),
      name: String(body?.name || '').trim().slice(0, 80) || '成员',
      isCreator: Boolean(body?.isCreator),
      generation,
      producerSessionId,
      consumerSessionId,
      joinedAt: this.now(),
      lastSeen: this.now(),
      subscriptions: {},
      skipped: {},
      pendingOffer: null
    };
    state.participants[userId] = participant;
    state.revision += 1;
    await this.saveState(state);
    await this.scheduleAlarm(state);
    return json({
      ...snapshot(state, participant),
      generation,
      producerSessionId,
      consumerSessionId
    });
  }

  async handlePublish(body) {
    const sfu = this.sfuClient();
    const state = await this.loadState();
    const participant = this.requireParticipant(state, body);
    const offerSdp = validSdp(body?.sessionDescription?.sdp);
    if (!offerSdp || body?.sessionDescription?.type !== 'offer') {
      throw new RoomError(400, 'VALIDATION', '缺少有效的 SDP offer');
    }
    const tracks = Array.isArray(body?.tracks) ? body.tracks : [];
    if (tracks.length === 0 || tracks.length > MAX_PUBLISH_TRACKS) {
      throw new RoomError(400, 'VALIDATION', '本地轨道参数无效');
    }
    const validRoles = { mic: 'audio', camera: 'video', screen: 'video' };
    const seenRoles = new Set();
    const existingRoles = new Set(
      Object.values(state.publications)
        .filter((pub) => String(pub.userId) === String(participant.userId))
        .map((pub) => pub.role)
    );
    const prepared = [];
    const seenMids = new Set();
    for (const item of tracks) {
      const kind = String(item?.kind || '');
      const role = String(item?.role || '');
      const mid = String(item?.mid ?? '').trim();
      if (!validRoles[role] || validRoles[role] !== kind || !/^[A-Za-z0-9._:-]{1,64}$/.test(mid)) {
        throw new RoomError(400, 'VALIDATION', '本地轨道参数无效');
      }
      if (seenRoles.has(role) || existingRoles.has(role) || seenMids.has(mid)) {
        throw new RoomError(409, 'TRACK_ALREADY_PUBLISHED', '该轨道已在发布中');
      }
      seenRoles.add(role);
      seenMids.add(mid);
      const id = newId('pub');
      state.seq += 1;
      prepared.push({
        id,
        mid,
        kind,
        role,
        trackName: `${participant.userId}-${String(participant.generation).slice(0, 8)}-${role}-${state.seq}`
      });
    }

    const response = await sfu.addTracks(participant.producerSessionId, {
      sessionDescription: { type: 'offer', sdp: offerSdp },
      tracks: prepared.map((item) => ({ location: 'local', mid: item.mid, trackName: item.trackName }))
    });
    if (response?.requiresImmediateRenegotiation === true && !response?.sessionDescription?.sdp) {
      throw new RoomError(502, 'CALL_MEDIA_ERROR', '通话媒体协商异常，请重试');
    }
    const answerSdp = validSdp(response?.sessionDescription?.sdp);
    if (!answerSdp || response?.sessionDescription?.type !== 'answer') {
      throw new RoomError(502, 'CALL_MEDIA_ERROR', '通话媒体协商未返回有效应答');
    }

    const resultTracks = Array.isArray(response?.tracks) ? response.tracks : null;
    let accepted = 0;
    let firstError = null;
    for (const item of prepared) {
      let result = null;
      if (resultTracks) {
        result =
          resultTracks.find((entry) => entry && entry.trackName === item.trackName) ||
          resultTracks.find((entry) => entry && String(entry.mid ?? '') === item.mid && !entry.errorCode);
        if (!result || result.errorCode) {
          const failed = resultTracks.find((entry) => entry && entry.trackName === item.trackName) || resultTracks.find((entry) => entry && entry.errorCode);
          firstError = firstError || String(failed?.errorCode || 'track_rejected');
          continue;
        }
      }
      accepted += 1;
      state.publications[item.id] = {
        id: item.id,
        userId: participant.userId,
        sessionId: participant.producerSessionId,
        trackName: item.trackName,
        kind: item.kind,
        role: item.role,
        mid: item.mid,
        stamp: state.revision + 1
      };
    }
    if (accepted === 0) {
      throw new RoomError(502, 'CALL_MEDIA_ERROR', `媒体轨道发布失败（${firstError || 'unknown'}）`);
    }
    participant.lastSeen = this.now();
    state.revision += 1;
    await this.saveState(state);
    return json({
      revision: state.revision,
      sessionDescription: { type: 'answer', sdp: answerSdp },
      publications: publicPublications(state),
      rejected: prepared.length - accepted
    });
  }

  async handleUnpublish(body) {
    const sfu = this.sfuClient();
    const state = await this.loadState();
    const participant = this.requireParticipant(state, body);
    const publicationId = String(body?.publicationId || '');
    const publication = state.publications[publicationId];
    if (!publication || String(publication.userId) !== String(participant.userId)) {
      return json({ ok: true, revision: state.revision, publications: publicPublications(state) });
    }
    try {
      await sfu.closeTracks(participant.producerSessionId, [publication.mid]);
    } catch {
      // Even if the SFU already dropped the track, clear local discovery state.
    }
    delete state.publications[publicationId];
    for (const other of Object.values(state.participants)) {
      const sub = other.subscriptions?.[publicationId];
      if (!sub) continue;
      delete other.subscriptions[publicationId];
      if (other.consumerSessionId && sub.mid) {
        try {
          await sfu.closeTracks(other.consumerSessionId, [sub.mid]);
        } catch {
          // best-effort
        }
      }
    }
    participant.lastSeen = this.now();
    state.revision += 1;
    await this.saveState(state);
    return json({ ok: true, revision: state.revision, publications: publicPublications(state) });
  }

  async handleSync(body) {
    const sfu = this.sfuClient();
    const state = await this.loadState();
    const participant = this.requireParticipant(state, body);
    let dirty = false;
    if (await this.pruneStale(state, sfu, participant.userId)) {
      dirty = true;
    }
    const selfKey = String(participant.userId);
    let changed = false;

    // Drop subscriptions whose publication disappeared (or is our own).
    const toClose = [];
    for (const [pubId, sub] of Object.entries(participant.subscriptions || {})) {
      const pub = state.publications[pubId];
      if (!pub || String(pub.userId) === selfKey) {
        if (sub?.mid) toClose.push(sub.mid);
        delete participant.subscriptions[pubId];
        changed = true;
      }
    }
    if (toClose.length) {
      try {
        await sfu.closeTracks(participant.consumerSessionId, toClose);
      } catch {
        // best-effort
      }
    }

    if (!participant.pendingOffer) {
      const desired = Object.values(state.publications).filter((pub) => {
        if (String(pub.userId) === selfKey) return false;
        if (participant.subscriptions?.[pub.id]) return false;
        const failedAt = Number(participant.skipped?.[pub.id]?.at || participant.skipped?.[pub.id] || 0);
        if (failedAt && this.now() - failedAt < SUB_RETRY_COOLDOWN_MS) return false;
        return true;
      });
      if (desired.length) {
        let response;
        try {
          response = await sfu.addTracks(participant.consumerSessionId, {
            tracks: desired.map((pub) => ({
              location: 'remote',
              sessionId: pub.sessionId,
              trackName: pub.trackName
            }))
          });
        } catch (subErr) {
          if (isDisconnectedSessionError(subErr)) throw subErr;
          // Transient source-side failure (publisher not connected yet, etc.):
          // cool down and retry on a later sync instead of failing the whole poll.
          for (const pub of desired) {
            participant.skipped = participant.skipped || {};
            participant.skipped[pub.id] = { at: this.now() };
          }
          participant.lastSeen = this.now();
          await this.saveState(state);
          return json(snapshot(state, participant));
        }
        const resultTracks = Array.isArray(response?.tracks) ? response.tracks : [];
        let accepted = 0;
        for (const pub of desired) {
          const result =
            resultTracks.find((entry) => entry && entry.trackName === pub.trackName) ||
            resultTracks.find((entry) => entry && entry.mid && !entry.errorCode);
          if (result && !result.errorCode && result.mid) {
            participant.subscriptions = participant.subscriptions || {};
            participant.subscriptions[pub.id] = { mid: String(result.mid) };
            if (participant.skipped) delete participant.skipped[pub.id];
            accepted += 1;
          } else {
            participant.skipped = participant.skipped || {};
            participant.skipped[pub.id] = { at: this.now() };
          }
        }
        if (accepted > 0) changed = true;
        if (response?.requiresImmediateRenegotiation === true) {
          const offerSdp = validSdp(response?.sessionDescription?.sdp);
          if (!offerSdp || response?.sessionDescription?.type !== 'offer') {
            throw new RoomError(502, 'CALL_MEDIA_ERROR', '通话媒体协商未返回有效 offer');
          }
          participant.pendingOffer = { type: 'offer', sdp: offerSdp };
          dirty = true;
        }
      }
    }

    const now = this.now();
    const persistedSeen = Number(participant.lastSeen || 0);
    participant.lastSeen = now;
    if (changed) state.revision += 1;
    // Heartbeat-only syncs should not rewrite the whole DO state every 1.8s.
    // Persist on real changes, or when lastSeen is stale enough to matter for
    // pruneStale (STALE_PARTICIPANT_MS = 60s, so 15s is a safe cadence).
    if (dirty || changed || now - persistedSeen >= PARTICIPANT_TOUCH_PERSIST_MS) {
      await this.saveState(state);
    }
    return json(snapshot(state, participant));
  }

  async handleRenegotiate(body) {
    const sfu = this.sfuClient();
    const state = await this.loadState();
    const participant = this.requireParticipant(state, body);
    const answerSdp = validSdp(body?.sessionDescription?.sdp);
    if (!answerSdp || body?.sessionDescription?.type !== 'answer') {
      throw new RoomError(400, 'VALIDATION', '缺少有效的 SDP answer');
    }
    if (!participant.pendingOffer) {
      // Idempotent duplicate answer after an already-completed negotiation.
      return json({ ok: true, revision: state.revision });
    }
    await sfu.renegotiate(participant.consumerSessionId, { type: 'answer', sdp: answerSdp });
    participant.pendingOffer = null;
    participant.lastSeen = this.now();
    await this.saveState(state);
    return json({ ok: true, revision: state.revision });
  }

  async handleLeave(body) {
    let sfu = null;
    try {
      sfu = this.sfuClient();
    } catch {
      sfu = null;
    }
    const state = await this.loadState();
    const key = String(body?.userId ?? '');
    const participant = state.participants[key];
    if (!participant) {
      return json({ ok: true, revision: state.revision });
    }
    if (body?.generation && String(participant.generation) !== String(body.generation)) {
      return json({ ok: true, revision: state.revision });
    }
    await this.dropParticipant(state, key, sfu);
    state.revision += 1;
    await this.saveState(state);
    await this.scheduleAlarm(state);
    return json({ ok: true, revision: state.revision });
  }

  async handleClose() {
    let sfu = null;
    try {
      sfu = this.sfuClient();
    } catch {
      sfu = null;
    }
    const state = await this.loadState();
    for (const key of Object.keys(state.participants)) {
      await this.dropParticipant(state, key, sfu);
    }
    state.publications = {};
    state.participants = {};
    state.revision += 1;
    await this.saveState(state);
    await this.scheduleAlarm(state);
    return json({ ok: true, revision: state.revision });
  }

  async alarm() {
    let sfu = null;
    try {
      sfu = this.sfuClient();
    } catch {
      sfu = null;
    }
    const state = await this.loadState();
    const changed = await this.pruneStale(state, sfu);
    if (changed) {
      state.revision += 1;
      await this.saveState(state);
    }
    await this.scheduleAlarm(state);
  }
}

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' }
  });
}
