# WebSocket auth handoff

BilinChat validates WebSocket sessions in the Worker before forwarding the upgrade
request to the `ChannelRoom` or `UserInbox` Durable Object.

## Token transport

- Prefer `Authorization: Bearer <token>` on all HTTP and WebSocket requests.
- `?token=` query parameters are accepted **only** on `/api/ws/*` paths (inbox and
  room sockets). Other API routes ignore `?token=` so tokens do not leak through
  normal API query strings, referrers, or access logs.
- The browser SPA uses a single `/api/ws/inbox` connection (leader-tab election)
  for all realtime messages and control events. Native clients may also use
  `/api/ws/:kind/:id` room sockets directly.

## Normal request flow

1. The client opens `/api/ws/inbox` or `/api/ws/:kind/:id`.
2. `authMiddleware` validates the session from KV, checks account state, and
   attaches `tokenHash` (SHA-256 hex of the token) and `sessionVersion` to the session.
3. The Worker forwards the upgrade request to the Durable Object and overwrites
   internal headers (clients cannot spoof these because the Worker replaces them):
   - `x-bilinchat-internal-auth` (`worker-verified`)
   - `x-bilinchat-verified-user-id`
   - `x-bilinchat-verified-is-admin`
   - `x-bilinchat-verified-at`
   - `x-bilinchat-verified-token-hash`
   - `x-bilinchat-verified-session-version`
4. `ChannelRoom` / `UserInbox` store `{ deviceId, tokenHash, sessionVersion }` in
   the WebSocket hibernation attachment (`serializeAttachment`).

## Fallback path

If internal headers are missing or malformed (for example, when a Durable Object
receives a non-Worker request in local debugging), `ChannelRoom` falls back to
the token-based `validateSession()` check. The normal production path always uses
Worker-injected headers.

## Session invalidation and active kicking

Open sockets **are** actively closed and revalidated when security state changes:

- **Logout**: `POST /api/auth/logout` kicks inbox sockets attached with the
  current session's `tokenHash` (best-effort). Other devices stay signed in.
- **Change password**: bumps `session_version` in D1, clears push subscriptions,
  and kicks all room + inbox sockets whose `tokenHash` differs from the current
  session (`exceptTokenHash`). The device that changed the password stays online.
- **Admin reset password / disable / delete user**: bumps `session_version`,
  clears push subscriptions (on disable/reset), and kicks all sockets for that
  user (`4401`).
- **Removed from group / group deleted**: kicks room sockets for that user or room
  with close code `4403` and emits `room_removed` + `rooms_changed` inbox events.
- **Per-message check**: `ChannelRoom.handleSend` also compares the socket's
  `session_version` against the user's current D1 `session_version` on every send,
  so stale pre-reset room sockets cannot send messages even before they close.

Clients receiving close code `4401` should clear local tokens and return to the
login page; on `4403` they should refresh the room list and close that room.
