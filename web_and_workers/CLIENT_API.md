# 客户端接口文档（API v2 + Web v3 扩展，2026-12-25）

面向原生客户端 / Web 端的完整接口说明，覆盖本次「客户端实时收发 R2」改动：
REST 发送与 WebSocket 统一走房间 Durable Object、幂等去重、限流、R2 文件上传与分发、
增量同步（消息删除 / 房间变化 / 已读）、Bootstrap 缓存协商（ETag/304）、Presence 在线过滤推送、
推送订阅设备信息与失败追踪。

所有 `/api/*` 接口（除公开接口外）都需要 `Authorization: Bearer <token>`（也可用 `?token=`）。
WebSocket 握手同时支持 `Authorization: Bearer <token>` 或 `?token=<token>`。

---

## 0. 通用约定

### 0.1 错误响应

所有错误统一返回 JSON：

```json
{ "error": "可直接展示的中文错误信息", "code": "ERROR_CODE" }
```

| HTTP 状态 | 默认 `code` | 说明 |
| --- | --- | --- |
| 400 | `VALIDATION` | 参数无效 / 校验失败 |
| 401 | `UNAUTHORIZED` | 未登录、会话过期、账号被禁用/删除 |
| 403 | `FORBIDDEN` | 无权限（非成员、非群主/管理员等） |
| 404 | `NOT_FOUND` | 资源不存在 |
| 409 | `CONFLICT` | 资源冲突 |
| 413 | `PAYLOAD_TOO_LARGE` | 请求体过大 |
| 429 | `RATE_LIMITED` | 触发限流，响应带 `Retry-After`（秒） |
| 500 | `INTERNAL` | 服务器内部错误 |

业务错误码补充：

| `code` | 出现场景 |
| --- | --- |
| `CONTENT_TOO_LONG` | 消息内容超过后台「系统设置」中的单条消息最大长度（`max_message_length`，默认 4000 字） |
| `UPLOAD_FAILED` | R2 未配置（503）或上传/写入失败 |
| `RATE_LIMITED` | 登录、注册、上传、WS 发消息过快 |

### 0.2 限流

- 登录 `POST /api/auth/login`：每 IP **20 次 / 300 秒**（固定窗口，计数所有尝试）。
- 公开注册 `POST /api/auth/register` 与邀请注册 `POST /api/register-links/:token/register`：每 IP 合计 **10 次 / 300 秒**。
- 上传 `POST /api/upload`：每用户 **60 次 / 60 秒**。
- WebSocket 发消息：每个连接用户 **令牌桶 5 并发突发，每秒回填 1 个**。
- 触发后返回 `429` + `{ "error": "操作太频繁，请稍后再试", "code": "RATE_LIMITED" }`，带 `Retry-After` 响应头。
- 限流存储不可用时 **fail-open**（放行），不会阻塞正常用户。

### 0.3 站点能力发现

`GET /api/site` 返回：

```json
{
  "site": {
    "siteName": "BilinChat",
    "siteIconUrl": "",
    "allowPublicRegister": false,
    "bootstrapRequired": false,
    "features": {
      "apiVersion": 2,
      "uploads": true,
      "push": "ntfy",
      "pushAllowedHosts": ["ntfy.sh"],
      "maxMessageLength": 4000,
      "maxUploadBytes": 20971520,
      "retentionDays": 7,
      "pushTopicMinLength": 16
    }
  }
}
```

- `allowPublicRegister`：公开注册开关，由管理员在后台「系统设置」维护（默认 `false`）。
- `bootstrapRequired`：`users` 表为空（全新部署）时为 `true`，此时即使 `allowPublicRegister` 为 `false` 也允许注册，且第一个注册的账号会自动成为站点管理员。
- `uploads` 为 `false` 时隐藏上传入口。
- `pushAllowedHosts`：服务端允许的推送 endpoint 主机名列表，来自后台系统设置 `ntfy_allowed_hosts`；开启 `allow_local_push` 时会额外包含 `localhost`、`127.0.0.1`。
- `maxUploadBytes` 来自后台系统设置 `max_upload_mb`，`maxMessageLength` 来自 `max_message_length`，`retentionDays` 来自 `message_retention_days`。所有运行配置均保存在 D1 `site_settings` 表，`wrangler.toml` 不再包含 `[vars]`。

### 0.4 健康检查

`GET /api/health`（公开）：

- 正常：`200 { "ok": true, "db": "ok" }`（会实际执行 `SELECT 1` 检查 D1）。
- 数据库异常：`503 { "ok": false, "db": "error" }`。

---

## 1. 发送消息（REST 与 WebSocket 行为一致）

两者都转发到房间 Durable Object 的同一套发送逻辑：校验成员身份、长度、附件、限流、
`clientMsgId` 幂等去重、落库并更新 `channels.last_message_id`，随后广播与异步扇出。

### 1.1 REST 发送

`POST /api/messages`

```json
{
  "kind": "public",
  "channelId": 10,
  "content": "你好",
  "clientMsgId": "c-7f3a...（可选，<=64 字符）",
  "mentionAll": false,
  "mentionUserIds": [2, 3],
  "attachment": {
    "key": "attachments/2026/12/xxxx.png",
    "name": "截图.png",
    "type": "image/png",
    "size": 12345,
    "width": 800,
    "height": 600
  }
}
```

- `content` 与 `attachment` 至少提供一个；`content` 会 `trim`，长度上限为后台系统设置 `max_message_length`（默认 4000，`CONTENT_TOO_LONG`）。
- `attachment.key` 必须是 `attachments/` 下的合法相对 key（不能含 `..` / `//`），且服务端会通过 `env.FILES.head(key)` 校验 R2 中确实存在该对象；
  `name <= 255`，`type <= 127`；`width` / `height` 为 1–20000 的整数，否则忽略为 `null`。响应的附件 `url` 统一为 `/files/<encodeURIComponent(key)>`。
- `clientMsgId` 的幂等作用域为 `(channel_id, sender_id, client_msg_id)`（唯一索引 `idx_messages_channel_sender_client_msg`）：同一会话内重复提交返回已存在的消息且 `deduped: true`，不会重复落库/广播/推送；不同会话使用同一 `clientMsgId` 互不影响。
- `mentionUserIds` 为被 `@` 的成员用户 id 数组（最多 50 个，仅写入实际属于该会话的成员，自动去重并排除发送者本人），写入 `message_mentions`。
- `mentionAll` 对应 `@全体成员`：**仅群主、群管理员角色（`owner`/`admin`）或站点管理员可用**，普通成员传 `mentionAll: true` 返回 `403`（`仅群主或管理员可以@全体成员`）。
- 群消息发送成功后按群成员维度累计经验值：每条 `+5` EXP、每 UTC 自然日上限 `100` EXP，等级公式 `floor(sqrt(exp / 50)) + 1`（LV1 起步）；数据存于 `channel_members` 的 `exp` / `exp_date` / `exp_today`，不受消息 7 天 GC 影响。

成功响应：

```json
{
  "message": {
    "id": 123,
    "channelId": 10,
    "clientMsgId": "c-7f3a...",
    "content": "你好",
    "mentionAll": false,
    "mentionedUserIds": [2, 3],
    "createdAt": "2026-12-25T08:00:00.000Z",
    "sender": {
      "id": 1, "username": "alice", "displayName": "群昵称或全局昵称",
      "globalDisplayName": "Alice", "nickname": "群昵称", "title": "群头衔", "level": 1,
      "avatarUrl": ""
    },
    "attachment": null
  },
  "deduped": false
}
```

> 注：`GET /api/messages`、同步、上下文等走 `mapMessage` 的列表返回中 `sender` 同样包含 `globalDisplayName` / `nickname` / `title` / `level` 与顶层 `mentionAll`；实时 `message` 广播与发送响应还会携带 `mentionedUserIds`（列表接口的提及名单写入 `message_mentions`，也可通过文本中的 `@昵称` 或 `@全体成员` 展示高亮）。

- 新消息：`201`；幂等重放：`200` 且 `deduped: true`。
- 可能的错误：`400 VALIDATION` / `CONTENT_TOO_LONG`、`401 UNAUTHORIZED`、`403 FORBIDDEN`（不在该会话）、
  `404 NOT_FOUND`（会话不存在）、`429 RATE_LIMITED`、`500 INTERNAL`。

### 1.2 房间 WebSocket

`GET /api/ws/:kind/:id`（`kind` ∈ `public | private | dm`，`Upgrade: websocket`）

握手成功服务端先发送：

```json
{ "type": "ready", "room": { "id": 10, "kind": "public", "name": "general" } }
```

客户端 → 服务端：

- 发送消息：

```json
{
  "type": "send",
  "content": "你好",
  "clientMsgId": "c-7f3a...",
  "mentionAll": false,
  "mentionUserIds": [2],
  "attachment": { "key": "...", "name": "...", "type": "...", "size": 123, "width": 800, "height": 600 }
}
```

- 心跳：`{ "type": "ping" }` → 服务端回 `{ "type": "pong" }`。
- 鉴权提示：普通 HTTP 接口请使用 `Authorization: Bearer <token>`；`?token=` 仅允许出现在 `/api/ws/*` 路径上。房间 WS 每次发送都会校验连接绑定的 `session_version` 是否仍是用户当前版本。
- 未知 `type`：服务端静默忽略，不断开连接，避免客户端协议升级/扩展时误伤。
- 单条 WS 文本帧上限 64KB，超过返回错误 `PAYLOAD_TOO_LARGE` 且不广播。
- 非法 JSON / 非对象载荷：返回 `{ "type": "error", "error": "...", "code": "VALIDATION" }`。

服务端 → 客户端：

- 新消息广播（发给房间内所有连接，包括发送者）：

```json
{ "type": "message", "message": { "...": "同上" } }
```

- 幂等重放（仅发给发起请求的连接，不再广播/推送）：

```json
{ "type": "message", "message": { "...": "已存在的消息" }, "deduped": true }
```

- 发送失败（回显 `clientMsgId` 便于客户端定位）：

```json
{ "type": "error", "error": "消息内容不能超过 4000 字", "code": "CONTENT_TOO_LONG", "clientMsgId": "c-7f3a..." }
```

- 被踢下线关闭码：
  - `4401`：账号被禁用/删除、密码被重置、会话失效（`kickUserSockets`）。
  - `4403`：被移出群组、群组被删除（`kickRoomSockets`）。
  - 客户端应停止自动重连，重新登录或刷新房间列表。重连逻辑建议：`4401` 跳登录，`4403` 关闭该房间。
- 限流错误：`{ "type": "error", "error": "发送太快，请稍后再试", "code": "RATE_LIMITED", "clientMsgId": "..." }`。

### 1.3 用户级收件箱 WebSocket

`GET /api/ws/inbox?deviceId=<可选设备标识>`（也可用 `X-Device-Id` 请求头）

- 建连后服务端发送 `{ "type": "ready", "userId": 1 }`。
- `deviceId` 会记入 Presence 与收件箱连接元数据，用于：
  - 推送时跳过 **当前在线设备**（仅跳过对应 `device_id` 的订阅，其它离线设备仍推送）；
  - 踢下线时可按设备定向关闭。
- 建议客户端首连生成稳定 `deviceId` 存入本地存储，与推送订阅的 `deviceId` 保持一致。

服务端事件：

```json
{ "type": "event", "event": "message", "room": { "id": 10, "kind": "public", "name": "general" },
  "message": { "...": "消息对象" }, "own": false }
```

```json
{ "type": "event", "event": "rooms_changed" }
```

```json
{ "type": "event", "event": "room_removed", "room": { "id": 10, "kind": "private" } }
```

Web v3 新增个人控制事件（均为 `{ "type": "event", "event": "<名称>", ... }` 载荷）：

```json
{ "type": "event", "event": "message_deleted", "room": { "id": 10, "kind": "public" }, "messageId": 122 }
```

```json
{ "type": "event", "event": "preferences_changed", "channelId": 10, "settings": { "remark": "备注", "isPinned": true, "notifyMode": "mention", "clearedBeforeMessageId": 120 } }
```

```json
{ "type": "event", "event": "reads_updated", "reads": [{ "channelId": 10, "lastReadMessageId": 123, "updatedAt": "2026-12-25T08:00:00.000Z" }] }
```

```json
{ "type": "event", "event": "profile_changed", "userId": 2, "displayName": "新昵称", "avatarUrl": "/files/avatars/..." }
```

- `event: "message"`：发给会话成员（包括发送者自己，发送者收到 `own: true`）。仅当 Presence 判定该用户有在线设备时才投递；
  Presence 不可用时回退为全员投递。
- `event: "rooms_changed"`：会话列表需要刷新（建群、邀请、加入、编辑群信息/公告/头衔/本群昵称、转让群主、移除成员、打开私信、删除群组等）。
- `event: "room_removed"`：当前用户被移出群组（`room` 为该群信息）；退出群聊、群组被删除时也会收到。
  收到后应关闭对应房间 socket、从列表移除该会话并清理本地消息缓存。
- `message_deleted` / `preferences_changed` / `reads_updated` / `profile_changed` / `rooms_changed` / `room_removed` 等控制事件通过 `notifyUsersEvent` 发送，**不再被 Presence 在线设备过滤拦截**，直接投递到所有存活的收件箱 socket（离线用户本就没有 socket，由下次 bootstrap/sync 补齐）。
- 客户端可发送 `{ "type": "ping" }` 收到 `{ "type": "pong" }`，同时续期 Presence（TTL 90 秒，服务端按需定时清理）。
- 收到的事件可能重复（与房间 socket 并行），客户端按 `message.id` 去重。
- 会话级 `WS /api/ws/:kind/:id` 保留，可在聊天页继续实时收发。

### 1.4 删除消息后的同步

- 管理员在后台删除消息走 `DELETE /api/admin/messages/:messageId`，会写 `message_deletions`，同时向房间 socket 广播 `{ "type": "message_deleted", room, messageId }`，并向成员收件箱发送 `event: "message_deleted"` 事件。
- 重复删除已软删除的消息幂等返回 `200 { "ok": true, "alreadyDeleted": true }`。
- 客户端若错过实时事件，可通过 `GET /api/sync` 的 `deletedMessageIds` 补偿同步。

---

## 2. 文件上传与分发（R2 `FILES`）

### 2.1 上传

`POST /api/upload`，`multipart/form-data`

| 字段 | 说明 |
| --- | --- |
| `file` | 必填，文件本体 |
| `purpose` | 可选，`avatar` 或 `attachment`（默认 `attachment`），仅影响存储前缀 `avatars/` 或 `attachments/` |
| `width` / `height` | 可选，图片尺寸兜底值；服务端优先从文件字节解析真实尺寸 |

限制：

- 单文件大小 ≤ 后台系统设置 `max_upload_mb`（默认 20MB）。
- 文件类型必须匹配后台系统设置 `allowed_file_types` 前缀（默认 `image/,video/,application/pdf,text/`），
  且禁止 `text/html`、`application/xhtml+xml`、`image/svg+xml`、`text/javascript`、`application/javascript`、`text/xml`、`application/xml`。
- 上传频率：每用户 60 次 / 60 秒。
- 图片会解析 PNG / JPEG / GIF / WebP 真实宽高（失败时退回表单 `width` / `height`，单边范围 1–20000，否则为 `null`）。

成功响应：

```json
{
  "file": {
    "key": "attachments/2026/12/AbCdEf...xyz.png",
    "url": "/files/attachments%2F2026%2F12%2FAbCdEf...xyz.png",
    "name": "截图.png",
    "type": "image/png",
    "size": 12345,
    "width": 800,
    "height": 600
  }
}
```

- 上传成功后把 `file` 作为 `attachment` 传给 `POST /api/messages` 或 WS `send` 即可（`url` 可省略，服务端会重新生成）。
- `503 UPLOAD_FAILED` 表示服务端没有绑定 R2 `FILES`；`500 UPLOAD_FAILED` 表示写 R2 失败。

### 2.2 读取文件

`GET /files/:key{.+}` 与 `HEAD /files/:key`（无需登录，key 为不可猜测随机串）

- 支持 `Range: bytes=start-end`（单区间），命中返回 `206`；非法区间返回 `416` 并带 `Content-Range: bytes */<size>`。
- 始终返回 `Accept-Ranges: bytes`、`Cache-Control: public, max-age=31536000, immutable`、`X-Content-Type-Options: nosniff`、`ETag`。
- 安全类型（图片（不含 SVG）、视频、音频、PDF、纯文本）以 `Content-Disposition: inline` 返回；
  其余类型强制 `Content-Disposition: attachment` 并附加 `Content-Security-Policy: default-src 'none'`。
- `Content-Disposition` 同时提供 ASCII `filename` 与 UTF-8 `filename*`，中文文件名可正常下载。
- key 格式必须为 `attachments/...` 或 `avatars/...`，否则 `404`。

---

## 3. Bootstrap（带 ETag 缓存协商）

`GET /api/bootstrap`

响应体在原有 `users` / `channels` / `dms` 基础上新增顶层 `latestMessageId`：

```json
{
  "users": [ { "id": 2, "username": "bob", "displayName": "Bob", "avatarUrl": "" } ],
  "channels": [
    {
      "id": 10, "name": "general", "description": "", "avatarKey": "", "avatarUrl": "",
      "kind": "public", "ownerDisplayName": "Alice", "isMember": true, "myRole": "member",
      "canManage": false, "memberCount": 3, "lastMessageAt": "2026-12-24T08:00:00.000Z",
      "description": "", "announcement": "", "announcementUpdatedAt": null,
      "lastMessage": { "id": 123, "content": "你好", "mentionAll": false, "mentionMe": false, "createdAt": "2026-12-24T08:00:00.000Z", "sender": { "id": 1, "displayName": "Alice" } },
      "unreadCount": 2, "mentionCount": 0, "previewTag": "",
      "mySettings": { "remark": "", "isPinned": false, "notifyMode": "all", "clearedBeforeMessageId": 0 }
    }
  ],
  "dms": [
    {
      "id": 11, "kind": "dm", "name": "1:2", "lastMessageAt": null, "lastMessage": null, "unreadCount": 0,
      "mentionCount": 0, "previewTag": "",
      "mySettings": { "remark": "", "isPinned": false, "notifyMode": "all", "clearedBeforeMessageId": 0 },
      "otherUser": { "id": 2, "username": "bob", "displayName": "Bob", "avatarUrl": "" }
    }
  ],
  "latestMessageId": 123
}
```

- `latestMessageId` 为当前用户所在会话（含私信与已加入群组）的最大未删除消息 id，可作为 `GET /api/sync?since=` 的初始游标。
- Web v3 字段：`announcement` / `announcementUpdatedAt` 为群公告；`mySettings` 为该用户个人设置（备注 `remark`、置顶 `isPinned`、提醒模式 `notifyMode`、个人清空水位 `clearedBeforeMessageId`）；`unreadCount`、`mentionCount`、`lastMessage` 均已排除 `clearedBeforeMessageId` 之前的消息；`mentionCount > 0` 时 `previewTag` 为 `"[有人@我]"`。
- 响应带 `ETag`（基于响应体的 SHA-256）与 `Cache-Control: private, no-store`。
- 请求带 `If-None-Match: "<etag>"`，内容未变化时返回 `304 Not Modified`（空响应体，仍带 `ETag` 与 `Cache-Control`）。
  客户端可保留上次 `/api/bootstrap` 的缓存内容直接复用。`If-None-Match` 支持 `W/` 前缀与多值列表。

---

## 4. 增量同步

`GET /api/sync?since=<lastMessageId>&sinceTime=<ISO时间（可选）>&limit=<1..200，默认 100>`

```json
{
  "messages": [
    { "...message fields": "...", "roomId": 10, "room": { "id": 10, "kind": "public", "name": "general" } }
  ],
  "deletedMessageIds": [120, 121],
  "rooms": [
    { "id": 10, "kind": "public", "name": "general", "description": "", "avatarUrl": "" },
    { "id": 11, "kind": "private", "name": "核心群", "description": "", "avatarUrl": "" },
    { "id": 12, "kind": "dm", "name": "Bob", "otherUser": { "id": 2, "username": "bob", "displayName": "Bob", "avatarUrl": "" } }
  ],
  "reads": [ { "channelId": 10, "lastReadMessageId": 100, "updatedAt": "2026-12-24T08:00:00.000Z" } ],
  "cursor": 123,
  "latestMessageId": 123,
  "hasMore": false,
  "serverTime": "2026-12-24T08:00:00.000Z"
}
```

- `messages`：当前用户所在会话中 `id > since` 且未删除的消息，按 `id` 升序；`hasMore` 为 true 时用 `cursor` 继续拉。
- `deletedMessageIds`：仅当传 `sinceTime` 时返回。服务端先记录快照 `MAX(id)`（`snapshotMaxId`）与快照时间 `serverTime` 再执行查询，保证并发写入不会漏拉；删除墓碑查询采用 `deleted_at >= sinceTime - 5秒` 的重叠窗口并去重（消除秒级时间戳与毫秒级客户端游标边界误差），客户端应按 id 幂等去重移除。
- 响应另包含 `retentionCutoff`（`now - message_retention_days` 的 ISO 时间，默认 7 天，来自后台系统设置），便于客户端清理已超出服务端保留期的本地旧消息。
- `rooms`：当前用户可见的房间全量快照（公开群 + 已加入私有群 + 私信），含 `kind` 与私信的 `otherUser`。
  客户端可据此与本地房间列表做增删改合并（例如发现某个房间已不在列表中，说明被移出或群组被删除）。
- `reads`：当前用户全部已读游标。
- `latestMessageId`：当前用户所在会话的最大未删除消息 id。
- `cursor`：本批最后一条消息 id（无消息时等于 `since`）。
- `sinceTime` 必须是可解析的日期时间字符串，否则 `400 VALIDATION`。
- 推荐断线重连流程：`sync(cursor, sinceTime)` 补齐消息 + 删除列表 + 房间/已读快照，必要时再 `bootstrap`（带 ETag）。

---

## 5. 已读游标 / 未读数

- `GET /api/reads` → `{ reads: [{ channelId, lastReadMessageId, updatedAt }] }`
- `POST /api/reads` 单条：body `{ "channelId": 10, "lastReadMessageId": 123 }`
  - 返回 `{ ok: true, read: { ... }, reads: [read] }`。
- `POST /api/reads` 批量：body `{ "reads": [{ "channelId": 10, "lastReadMessageId": 123 }, { "channelId": 11, "lastReadMessageId": 50 }] }`
  - 一次最多 200 条，返回 `{ ok: true, reads: [...] }`（顺序与入参去重后的 channelId 顺序一致）。
  - 批量接口会校验所有 channelId 都是当前用户可访问的会话，任意一个无权限则整批 `403 FORBIDDEN`。
- 同名 channelId 重复出现时取较大的 `lastReadMessageId`；游标自动钳制到该会话当前最大未删除消息 id，且只增不减。
- 不在会话中/会话不存在 → `403 FORBIDDEN`。

---

## 6. 推送订阅（ntfy / UnifiedPush）

- `POST /api/push/register`，body：

```json
{
  "provider": "ntfy",
  "endpoint": "https://ntfy.sh",
  "topic": "bilinchat-xxxxxxxxxxxx",
  "deviceId": "android-7f3a...（可选，<=128）",
  "platform": "android（可选，<=32）",
  "deviceName": "Pixel 9（可选，<=128）"
}
```

  - `endpoint`：非本地地址必须 `https`，且主机名必须在后台系统设置 `ntfy_allowed_hosts`（逗号分隔，默认 `ntfy.sh`）内；
    `localhost` / `127.0.0.1` 仅在后台开启 `allow_local_push` 时允许（允许 http，仅用于本地调试）。
  - `topic`：16–64 位 `[A-Za-z0-9_-]`。
  - 单用户最多 8 条订阅；重复 `(user_id, endpoint, topic)` 为幂等更新，并会重置 `disabled_at` / `failure_count` / `last_error`。
  - 返回 `{ ok: true, subscription: { id, provider, endpoint, topic, deviceId, platform, deviceName, failureCount, lastError, disabledAt, createdAt, updatedAt } }`。
- `DELETE /api/push/register`，body 或 query 传 `endpoint` / `topic` / `deviceId`（至少一个；同时传则全部匹配）。
- `GET /api/push/subscriptions` → `{ subscriptions: [ ... ] }`（字段同上）。
- 发送逻辑：房间内有人发消息后，向除发送者外、**未禁用**的所有成员订阅 POST ntfy JSON：

```json
{
  "topic": "...",
  "title": "群名或发送者显示名",
  "message": "消息预览（或 [文件] 文件名）",
  "tags": ["speech_balloon"],
  "priority": 3,
  "data": { "kind": "public", "roomId": "10", "messageId": "123" }
}
```

  - 标题：群组取群名；私信取发送者显示名。
  - 内容预览改为**用户个人偏好** `users.push_include_preview`（默认 `1` 开启，可按收件人分别生效）：当前用户通过 `PATCH /api/me/preferences` 传 `{ "pushIncludePreview": false }` 后，发往该用户订阅的推送正文固定为「你有一条新消息」，其他用户不受影响。该设置只影响 ntfy/UnifiedPush 推送正文，不影响浏览器桌面通知。
  - 推送尊重该成员在此房间的 `notifyMode`（`user_room_settings.notify_mode`）：`mute` 一律不推送；`mention` 仅在消息 `mention_all = 1` 或命中 `message_mentions` 时推送；默认 `all` 正常推送。
  - 若订阅带 `deviceId` 且 Presence 显示该设备当前在线（有活跃收件箱/房间连接），**跳过该设备推送**；其它设备照常推送。
    Presence 不可用时回退为照常推送。
  - 推送请求超时 5 秒；非 2xx 会累计 `failureCount` 与 `lastError`（`http <status>` / 异常信息）；
    失败累计成功后会清零；`404` / `410` 会将订阅标记 `disabledAt` 并不再推送，客户端需重新调用 `POST /api/push/register` 激活。
  - `data` 是否透传到设备取决于 ntfy/UnifiedPush 客户端实现；客户端收到通知后可用 `/api/sync` 拉取真实消息。

---

## 7. 用户与会话相关管理行为（客户端可见变化）

- 会话版本与主动踢下线：
  - 退出登录（`POST /api/auth/logout`）：删除 KV 会话，并按当前 token 的 `tokenHash` 关闭本机收件箱 socket。
  - 用户修改密码（`POST /api/auth/change-password`）：递增 `session_version`、清空推送订阅，保留当前 tokenHash 的会话，踢掉其他所有房间与收件箱 socket（4401）。
  - 管理员重置密码、禁用或删除用户：递增 `session_version`、清理推送订阅并踢掉全部 socket（4401）。禁用用户为幂等状态切换（只有从启用变为禁用时才踢人与清订阅），禁止管理员自我禁用/自我删除，也禁止管理员修改自己的管理员身份（不能自降）；系统会保护最后一位可用管理员（`countOtherActiveAdmins`，基于 `users.is_admin = 1 AND is_disabled = 0 AND deleted_at IS NULL`）。修改其他用户的管理员身份（`isAdmin`）会立即断开该用户现有 WebSocket（HTTP 会话在下一次请求时刷新 `isAdmin`）。
  - 删除用户前会将其名下群组的群主身份与 `channels.created_by` 转让给群内最早加入的有效成员/管理员。
  - 房间 WS 每次发送消息都会校验 `session_version`。
- 删除群组（群主或站点管理员）与删除私信（管理员）：软删除会话与消息，写入 `message_deletions` 供 `/api/sync` 补偿，清理 `room_reads`、`user_room_settings`，释放群组 `name` 唯一占用（`_del_<id>_<ts>` 后缀）或私信 `dm_key`；房间连接关闭（`4403`），成员收到 `room_removed` 与 `rooms_changed`。R2 附件不再直接无保护删除，而是写入 `pending_r2_delete` 队列，由 `scheduleR2Delete` / `drainPendingR2Deletes` 先通过 `isKeyReferenced` 检查是否仍被其他未删除消息、群头像或用户头像引用，未引用才从 R2 删除（失败退避重试）。
- 头像更新/清除（`PATCH /api/me/profile`）：传 `avatarKey: null` 或 `""` 可清除头像；自定义头像 key 必须位于 `avatars/` 前缀、R2 存在且 `customMetadata.uploader` 与当前用户一致；头像上传仅接受 `image/*` MIME。个人资料变更会向同群成员发送 `profile_changed`。
- 邀请与成员管理权限：群主、群角色 `admin` 或站点管理员均可邀请成员；群主与站点管理员可移除任意非群主成员，群角色 `admin` 只能移除普通 `member`；被移除成员清理 `room_reads` 与 `user_room_settings` 并被踢出房间 socket（4403）。移除群主不可行（需先转让或解散）。
- 群资料 `PATCH /api/channels/:channelId`：群名称上限放宽为 `60` 字、简介 `500` 字、公告 `2000` 字。`name` / `description` / `avatarKey` 修改仍需 `canManageChannel`（群主或站点管理员）；仅修改 `announcement` 时允许 `owner`/`admin` 角色或站点管理员操作，并自动更新 `announcement_updated_at` / `announcement_updated_by`。
- 建群 / 邀请 / 加入（公开群）/ 编辑群资料或群公告 / 成员昵称或头衔变更 / 转让群主 / 打开私信：相关成员收到 `rooms_changed`。
- 管理员后台 `GET /api/admin/messages/search` 支持 `before` 分页并返回 `hasMore`，修正了空字符串过滤被解析成 `0` 的问题；`GET /api/admin/rooms/:kind/:roomId/messages` 支持 `around`（返回 `{ messages, hasMoreBefore, hasMoreAfter }` 上下文窗口）或 `before`（返回 `{ messages, hasMore }`）。
- 软删除的用户、群组或私信在重新创建时不会残留占用用户名或 `dm_key` 冲突。

---

## 8. 定时清理（GC）行为

`worker/src/gc.js` 按 `cron` 触发（默认见 `wrangler.toml`）：

- 超过 `message_retention_days`（默认 7 天，后台系统设置）的消息会被硬删除，并删除其 R2 附件；同时清理对应的软删除附件残留。
- `message_deletions` 记录保留 `message_retention_days + 7` 天，供客户端增量同步删除。
- 超过 `soft_delete_retention_days`（默认 60 天，后台系统设置）的软删除项硬删除：
  - 注册链接；
  - 群组：消息、成员、已读、删除日志、群头像与附件（R2）；
  - 用户：消息、成员关系、推送订阅、已读、用户头像与附件（R2）。
- R2 未配置（无 `FILES` 绑定）时跳过 R2 删除并计入 `r2SkippedReferenced`。
- GC 每批条数 `gc_batch_size`（默认 500）与每轮最多批次数 `gc_max_batches_per_run`（默认 20）同样来自后台系统设置。

---

## 9. 部署与迁移

### 9.1 D1 结构变更与迁移脚本

现有迁移文件：
- `worker/migrations/2026-12-24-client-realtime-r2.sql`：`client_msg_id`、附件尺寸、`channels.last_message_id`、`message_deletions`、推送订阅字段等。
- `worker/migrations/2026-12-25-bilinchat-web-v3.sql`（Web v3）：
  - `users.username_lower`（小写规范化用户名 + 唯一索引 `idx_users_username_lower`，老库大小写重名的非首条记录自动追加 `_<id>` 避让）；
  - `channels.announcement` / `announcement_updated_at` / `announcement_updated_by`；
  - `channel_members.nickname` / `title` / `exp` / `exp_date` / `exp_today`；
  - `messages.mention_all`，删除旧 `idx_messages_sender_client_msg` 并改为 `(channel_id, sender_id, client_msg_id)` 联合唯一索引；
  - 新表 `user_room_settings`（个人备注、置顶、提醒方式、清空水位）、`message_mentions`（@提及）、`message_essences`（群精华）及索引；
  - 默认插入 `site_settings.allow_public_register = 'false'`。
- `worker/migrations/2026-12-26-admin-config.sql`（配置后台化）：
  - 向 `site_settings` 补齐全部运行配置默认值（`INSERT OR IGNORE`）：`max_message_length`、`message_retention_days`、`soft_delete_retention_days`、`gc_batch_size`、`gc_max_batches_per_run`、`allowed_file_types`、`max_upload_mb`、`ntfy_allowed_hosts`、`allow_local_push`、`client_deep_link_base`；
  - `users.push_include_preview INTEGER NOT NULL DEFAULT 1`（用户级推送内容预览开关）；
  - 将旧版依赖 `ADMIN_USERNAMES` 环境变量的管理员账号（默认 `admin`，大小写不敏感）提升为 `is_admin = 1`，避免升级后原管理员失去后台权限；如线上改过 `ADMIN_USERNAMES`，需在迁移中补上对应用户名。

`worker/schema.sql` 已同步包含全部最新结构。迁移请统一使用 **`scripts/migrate-d1.mjs`**：

```bash
# 本地
node scripts/migrate-d1.mjs --local
# 或 npm run d1:migrate:local

# 线上（需自行配置 Cloudflare 凭证）
node scripts/migrate-d1.mjs --remote
```

迁移器工作原理：
1. 维护 `app_schema_migrations` 表记录已成功执行的 SQL 文件名；已记录的文件直接跳过。
2. 若目标库还没有 `users` 表（全新库），直接执行完整 `worker/schema.sql` 并将现有迁移文件全部登记到 `app_schema_migrations`。
3. 已有数据库则逐个检查未登记的迁移文件：执行前解析 `ALTER TABLE <table> ADD COLUMN <col>`，通过 `PRAGMA table_info(<table>)` 跳过已存在列，再执行剩余语句并登记文件名；真实 SQL 错误不会被忽略。
3. `deploy.bat` 与 `dev.bat` 均调用 `migrate-d1.mjs`（失败会中止并提示，避免带病部署）。

> 注意：`schema.sql` 中 `CREATE TABLE IF NOT EXISTS` 不会给已有表加列，老环境升级必须运行 `migrate-d1.mjs`。

### 9.2 Worker 配置（`wrangler.toml` / `wrangler.example.toml`）

- 新增 Durable Object 绑定 `PRESENCE` → `Presence`，并新增迁移 `v3`（`new_sqlite_classes = ["Presence"]`）。
  上线前请保持 `wrangler.toml` 中 `[[migrations]]` 的 `v1`、`v2`、`v3` 完整存在。
- 新增 R2 绑定 `FILES` → `bilinchat-files`（需提前 `wrangler r2 bucket create bilinchat-files`）。
- **`wrangler.toml` / `wrangler.example.toml` 已删除全部 `[vars]`**，只保留绑定、`[assets]`、`[triggers]` 等部署配置；所有运行参数统一存放在 D1 `site_settings` 表，由管理员在后台「系统设置」页面维护，修改后无需重新部署：
- 删除的环境变量：`ADMIN_USERNAMES`（改为「首个注册用户自动成为管理员，其余由现有管理员在用户管理页设置」）、`PUSH_INCLUDE_PREVIEW`（改为用户个人偏好 `users.push_include_preview`），其余全部映射为 `site_settings` 键：

| 后台配置项（`site_settings` 键） | 默认值 | 说明 |
| --- | --- | --- |
| `allow_public_register` | `false` | 是否开放公开注册；关闭时仅管理员生成的邀请链接可注册 |
| `max_message_length` | `4000` | 单条消息最大字符数（1–10000） |
| `message_retention_days` | `7` | 消息保留天数（1–3650） |
| `soft_delete_retention_days` | `60` | 软删除项保留天数（1–3650） |
| `gc_batch_size` | `500` | GC 每批处理条数（10–1000） |
| `gc_max_batches_per_run` | `20` | GC 每轮最多批次数（1–100） |
| `allowed_file_types` | `image/,video/,application/pdf,text/` | 允许上传的 MIME 类型或前缀，逗号分隔 |
| `max_upload_mb` | `20` | 单文件大小上限（MB，1–100） |
| `ntfy_allowed_hosts` | `ntfy.sh` | 允许的推送 endpoint 主机名，逗号分隔 |
| `allow_local_push` | `false` | 仅本地调试开启，允许 http://localhost / 127.0.0.1 推送 |
| `client_deep_link_base` | （空） | 推送点击跳转的基础地址，空或 `http(s)://` URL |

- 另有站点基础配置 `site_name`、`site_icon_url`，同样在后台「系统设置」维护。

### 9.3 限制与降级

- Presence 为内存态 DO（TTL 90s，单实例 `idFromName('global')`）；进程重启/驱逐后在线状态自动清空，客户端下次 ping 或重连即恢复。
  所有 Presence 调用都有 try/catch 与回退：不可用时消息投递与推送退化为全量 fanout，不影响发送成功。
- 同时最多 8 个推送订阅/用户；单次上传默认上限 20MB（后台 `max_upload_mb` 可调，上限 100MB）；单条 WS 帧 64KB；单条消息默认上限 4000 字（后台 `max_message_length` 可调，上限 10000）。

---

## 10. 管理后台补充接口（2026-12-24）

- `GET /api/admin/site-settings` / `PATCH /api/admin/site-settings`（管理员）：
  - 请求体可传上述系统配置键的任意子集（camelCase）：`{ siteName?, siteIconUrl?, allowPublicRegister?, maxMessageLength?, messageRetentionDays?, softDeleteRetentionDays?, gcBatchSize?, gcMaxBatchesPerRun?, allowedFileTypes?, maxUploadMb?, ntfyAllowedHosts?, allowLocalPush?, clientDeepLinkBase? }`（`maxUploadBytes` 为只读派生值，忽略）。
  - 服务端逐项校验并规范化（范围校验、CSV 去重/小写、URL 合法性），非法值返回 `400 VALIDATION`；只更新传入字段，返回 `{ site }` 完整配置。
  - `GET` 与 `PATCH` 均返回规范化后的完整 `site` 对象；`GET /api/site` 仅暴露站点名、图标、公开注册开关、`bootstrapRequired` 与 `features`，不泄露 GC/上传主机等内部参数。
- 管理员用户管理（`/api/admin/users`）：
  - `POST /api/admin/users` 新增可选字段 `isAdmin?: boolean`（默认 `false`），可在创建用户时直接设为管理员。
  - `PATCH /api/admin/users/:userId` 支持 `{ displayName?, isDisabled?, isAdmin? }` 任意组合：`isAdmin` 必须为布尔值；禁止管理员修改自己的管理员身份（不能自降），禁止禁用/删除自己；将某活跃管理员降级或禁用前会检查必须至少保留一名可用管理员（`is_admin = 1 AND is_disabled = 0 AND deleted_at IS NULL`）；管理员身份变化会断开该用户现有 WebSocket，HTTP 会话在下一次请求时自动刷新 `isAdmin`。
- `DELETE /api/admin/dms/:dmId`（管理员）：
  - 软删除指定私信会话（`kind = 'dm'`），写入 `message_deletions`（客户端下次 `/api/sync?sinceTime=` 可同步删除），清理已读、个人设置并通过 `pending_r2_delete` 引用检查队列清理附件，向成员收件箱发送 `room_removed` 与 `rooms_changed` 并关闭私信 WS（4403），释放 `dm_key`。
  - 成功 `200 { "ok": true }`；私信不存在或已删除返回 `404 NOT_FOUND`。

---

## 11. Web v3 新增接口（2026-12-25）

以下接口均需要登录（`Authorization: Bearer <token>`），错误遵循通用 `{ error, code }` JSON 结构。

### 11.1 注册、用户名与密码规则

- 用户名：1–32 个字符，仅允许中英文、数字、下划线、点、短横线（正则 `/^[A-Za-z0-9_.\-\u4e00-\u9fa5]+$/`）。
  - 登录与查重不区分大小写（通过 `username_lower` 或 `lower(username)` 匹配）。
  - 已移除 `ADMIN_USERNAMES` 环境变量及保留用户名校验：管理员身份只由 `users.is_admin` 决定。
  - **首个注册用户自动成为管理员**：当 `users` 表没有任何记录（`GET /api/site` 返回 `bootstrapRequired: true`）时，无论是公开注册还是邀请链接注册，第一个成功创建的用户都会以 `is_admin = 1` 写入（通过单条 `INSERT ... SELECT CASE WHEN EXISTS (SELECT 1 FROM users) THEN 0 ELSE 1 END` 原子判定，并发首注册只会产生一名管理员），且此时即使公开注册开关关闭也允许注册。一旦库中已有任意用户（包括已软删除的），后续注册一律为普通用户，只能由现有管理员在后台用户管理页修改 `isAdmin`。
- 密码：长度 6–128 个字符（注册、邀请注册、创建用户、修改密码、重置密码统一校验）。
- 公开注册默认关闭（`allow_public_register = 'false'`），可在后台「系统设置」开启：开启后登录页显示注册入口、`POST /api/auth/register` 放行；关闭时登录页不显示公开注册入口、直接访问 `/register/public` 提示未开放、后端返回 403，仅能通过管理员生成的一次性邀请链接注册或由管理员在后台创建用户（`bootstrapRequired` 的首次初始化除外）。
- 邀请链接注册使用原子占位（`UPDATE registration_invites SET consumed_at ... WHERE token = ? AND consumed_at IS NULL`）防止并发一码多注；若后续建用户失败会回滚 `consumed_at = NULL`。
- 登录 / 会话返回的 `session` 新增 `pushIncludePreview`（用户级推送内容预览开关，默认 `true`）；`POST /api/auth/login`、`GET /api/auth/session`、`PATCH /api/me/profile` 与新的 `PATCH /api/me/preferences` 均会返回/保留该字段。
- `PATCH /api/me/preferences`（需登录）：请求体 `{ "pushIncludePreview": boolean }`，仅更新当前用户自己的 `users.push_include_preview` 并刷新会话，返回 `{ "session": { ... } }`；非布尔值返回 400。该开关仅影响发往该用户 ntfy/UnifiedPush 订阅的推送正文（关闭后正文固定为「你有一条新消息」，标题仍为群名或发送者显示名），不影响其他用户和浏览器桌面通知。

### 11.2 个人会话偏好与个人清空记录

- `PATCH /api/channels/:channelId/preferences`（须为该会话成员）
  - 请求体可选字段：`{ remark?: string(<=100), isPinned?: boolean, notifyMode?: 'all'|'mention'|'mute' }`。
  - 成功 `200 { ok: true, settings: { remark, isPinned, notifyMode, clearedBeforeMessageId } }`。
  - 会异步向当前用户其他在线设备发送 `preferences_changed` 事件以多端同步。
- `POST /api/channels/:channelId/clear-history`
  - 仅清空当前用户在服务端视角下的历史：将 `cleared_before_message_id` 与已读游标 `room_reads.last_read_message_id` 提升到当前会话最大消息 id，不删除消息本体、不影响其他成员。
  - 成功返回 `{ ok: true, clearedBeforeMessageId, settings }`，并发送 `preferences_changed` 与 `reads_updated` 事件。

### 11.3 本群昵称、群头衔、退群与转让群主

- `PATCH /api/channels/:channelId/my-membership`：群成员修改自己的 `{ nickname? }`（≤32 字）和/或 `{ title? }`（≤24 字），至少传一个。
- `PATCH /api/channels/:channelId/members/:userId/title`：设置成员 `title`（≤24 字）。本人可修改自己；修改他人需要群主/群 `admin` 角色或站点管理员权限。
- 以上两个接口成功后返回 `{ ok: true, member }` 并广播 `rooms_changed`。
- `POST /api/channels/:channelId/leave`：退出群组（群主不可直接退出，需先转让或解散；退出后删除该成员的 `channel_members`、`room_reads`、`user_room_settings`）。
- `POST /api/channels/:channelId/transfer-owner`：body `{ userId }`，群主或站点管理员将群主转让给群内现有成员（原群主变为 `member`），返回 `{ ok: true, members }`。
- `GET /api/channels/:channelId/members` 返回的 `members` 元素字段：`{ id, username, globalDisplayName, displayName, nickname, title, level, exp, avatarUrl, role, joinedAt }`，排序为群主、管理员、经验值降序、名称。`room` 字段额外包含 `canModerate`（`owner`/`admin`/站点管理员）和 `announcement` / `announcementUpdatedAt`。

### 11.4 群文件、群相册、群精华

- `GET /api/channels/:channelId/files?kind=all|image|video|file&keyword=<文件名关键词>&before=<messageId>&limit=<1..100>`（需可访问该会话）
  - 自动排除个人清空水位之前与已删除的消息；返回 `{ files: [{ messageId, key, name, type, size, width, height, url, createdAt, sender: { id, username, displayName } }], hasMore }`。
- `GET /api/channels/:channelId/essences?before=<messageId>&limit=<1..100>`：返回 `{ essences: [...message with isEssence: true and essenceAddedAt], hasMore }`。
- `POST /api/channels/:channelId/essences`：body `{ messageId }`，仅群主、群 `admin` 或站点管理员可将群内未删除消息设为群精华（幂等 `INSERT OR IGNORE`），返回 `{ ok: true }`。
- `DELETE /api/channels/:channelId/essences/:messageId`：同上权限取消群精华，返回 `{ ok: true }`。

### 11.5 消息全文搜索与上下文定位

- `GET /api/messages/search?keyword=<关键词>&roomId=<可选会话id>&kind=<可选public|private|dm>&before=<可选id>&limit=<1..100，默认30>`
  - 搜索当前用户已加入会话中未删除且未被个人清空水位屏蔽的消息（`m.content` 或附件名 `LIKE` 匹配）。
  - 返回 `{ messages: [...mapMessage, room: { id, kind, name }], hasMore }`；其中 DM 的 `room.name` 已解析为对方显示名。`keyword` 与 `roomId` 至少提供一个。
- `GET /api/messages/context?roomId=<会话id>&messageId=<消息id>&limit=<1..50，默认15>`
  - 返回目标消息前后各 `limit` 条上下文，合并为按 `id` 升序的 `{ messages, hasMoreBefore, hasMoreAfter }`；消息不存在或会话不可访问返回 404/403。
  - 典型用法：从搜索或精华「定位原文」跳到目标消息后，用该接口替换当前消息列表，再用分页 `before` 向前加载，点击「回到最新」重新拉取 `GET /api/messages`。

### 11.6 文件读取缓存策略

- `purpose=attachment` 的附件响应 `Cache-Control` 为 `private, max-age=3600`（R2 `httpMetadata` 与 `/files` 读取路径一致）；`avatars/` 头像保持 `public, max-age=31536000, immutable` 长缓存。
