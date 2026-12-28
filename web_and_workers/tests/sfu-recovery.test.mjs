import test from 'node:test';
import assert from 'node:assert/strict';

import { CallRoom } from '../worker/src/do/CallRoom.js';
import { SfuRequestError } from '../worker/src/sfu.js';

function createRoomContext() {
  const store = new Map();
  return {
    ctx: {
      storage: {
        async get(key) {
          return store.has(key) ? structuredClone(store.get(key)) : undefined;
        },
        async put(key, value) {
          store.set(key, structuredClone(value));
        },
        async setAlarm() {},
        async deleteAlarm() {}
      }
    }
  };
}

function makeSfuDouble(overrides = {}) {
  const state = {
    sessions: [],
    subCalls: [],
    failSubscribe: false,
    failRenegotiate: false
  };
  const client = {
    async createSession() {
      const id = `sess-${state.sessions.length + 1}`;
      state.sessions.push(id);
      return id;
    },
    async addTracks(sessionId, payload) {
      if (payload.sessionDescription) {
        return {
          requiresImmediateRenegotiation: false,
          tracks: (payload.tracks || []).map((t) => ({ mid: t.mid, trackName: t.trackName })),
          sessionDescription: { type: 'answer', sdp: 'v=0\r\nanswer\r\n' }
        };
      }
      state.subCalls.push({ sessionId, tracks: payload.tracks });
      if (state.failSubscribe) {
        throw new SfuRequestError('Subscription source not ready', { status: 404, code: 'not_found_track_error' });
      }
      return {
        requiresImmediateRenegotiation: true,
        tracks: payload.tracks.map((t, idx) => ({ trackName: t.trackName, mid: String(idx + 1) })),
        sessionDescription: { type: 'offer', sdp: 'v=0\r\noffer\r\n' }
      };
    },
    async renegotiate() {
      if (state.failRenegotiate) {
        throw new SfuRequestError('Session appears to be disconnected. Please check if the PeerConnection is connected.', {
          status: 425,
          code: 'session_error'
        });
      }
      return {};
    },
    async closeTracks() {
      return { closed: [], failed: [] };
    },
    ...overrides
  };
  return { client, state };
}

async function call(room, path, body) {
  const res = await room.fetch(
    new Request(`https://call-room${path}`, { method: 'POST', body: JSON.stringify(body || {}) })
  );
  return { status: res.status, data: await res.json() };
}

test('SFU disconnected session on renegotiate maps to 409 SFU_SESSION_STALE with friendly Chinese message', async () => {
  const { ctx } = createRoomContext();
  const { client, state } = makeSfuDouble();
  const room = new CallRoom(ctx, { REALTIME_SFU_APP_ID: 'app', REALTIME_SFU_BEARER_TOKEN: 'tok' });
  room.sfuClient = () => client;

  const joined = await call(room, '/join', { userId: 1, name: 'Alice' });
  await call(room, '/sync', { userId: 1, generation: joined.data.generation });
  // Simulate an outstanding offer so renegotiate reaches SFU.
  await client.addTracks(joined.data.consumerSessionId, {
    tracks: [{ location: 'remote', sessionId: 'other', trackName: 't' }]
  });
  // Set pendingOffer via a real sync on a fake publication.
  const raw = await ctx.storage.get('call_room_state');
  raw.participants['1'].pendingOffer = { type: 'offer', sdp: 'v=0\r\noffer\r\n' };
  await ctx.storage.put('call_room_state', raw);

  state.failRenegotiate = true;
  const re = await call(room, '/renegotiate', {
    userId: 1,
    generation: joined.data.generation,
    sessionDescription: { type: 'answer', sdp: 'v=0\r\nanswer\r\n' }
  });
  assert.equal(re.status, 409);
  assert.equal(re.data.code, 'SFU_SESSION_STALE');
  assert.equal(re.data.retryable, true);
  assert.doesNotMatch(re.data.error, /PeerConnection/);
  assert.doesNotMatch(re.data.error, /通话已结束/);
});

test('Subscription failures cool down and retry instead of permanently skipping publications', async () => {
  const { ctx } = createRoomContext();
  const { client, state } = makeSfuDouble();
  const room = new CallRoom(ctx, { REALTIME_SFU_APP_ID: 'app', REALTIME_SFU_BEARER_TOKEN: 'tok' });
  room.sfuClient = () => client;

  const pub = await call(room, '/join', { userId: 1, name: 'Publisher' });
  const sub = await call(room, '/join', { userId: 2, name: 'Subscriber' });
  await call(room, '/publish', {
    userId: 1,
    generation: pub.data.generation,
    sessionDescription: { type: 'offer', sdp: 'v=0\r\noffer\r\n' },
    tracks: [{ kind: 'audio', role: 'mic', mid: '0' }]
  });

  // First sync: publisher not connected yet -> subscription fails and is recorded.
  state.failSubscribe = true;
  const sync1 = await call(room, '/sync', { userId: 2, generation: sub.data.generation });
  assert.equal(sync1.status, 200);
  assert.equal(state.subCalls.length, 1);

  // Immediate sync within cooldown: does NOT hammer SFU.
  const sync2 = await call(room, '/sync', { userId: 2, generation: sub.data.generation });
  assert.equal(sync2.status, 200);
  assert.equal(state.subCalls.length, 1);

  // Publisher now ready; after cooldown expires, subscription succeeds and pendingOffer is set.
  state.failSubscribe = false;
  const raw = await ctx.storage.get('call_room_state');
  const oldTs = Date.now() - 10_000;
  for (const key of Object.keys(raw.participants['2'].skipped || {})) {
    raw.participants['2'].skipped[key] = { at: oldTs };
  }
  await ctx.storage.put('call_room_state', raw);

  const sync3 = await call(room, '/sync', { userId: 2, generation: sub.data.generation });
  assert.equal(sync3.status, 200);
  assert.equal(state.subCalls.length, 2);
  assert.ok(sync3.data.offer && sync3.data.offer.sdp);
  assert.equal(sync3.data.subscriptions.length, 1);
});
