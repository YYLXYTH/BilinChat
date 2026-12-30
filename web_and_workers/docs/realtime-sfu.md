# Cloudflare Realtime SFU / TURN 凭据配置指南

本项目的实时音视频通话优先走 **Cloudflare Realtime SFU**（`worker/src/sfu.js` + `CallRoom` Durable Object），若配置了 `REALTIMEKIT_*` 则保留 RealtimeKit 作为回退；媒体网络穿透优先使用可选的 **Cloudflare TURN Key**，未配置时回退到公共 STUN（`stun:stun.cloudflare.com:3478`）。

## 1. 所需 Secrets

Worker 服务名为 `bilinchat`（见 `wrangler.toml`）。凭据由 `worker/src/runtime-config.js` 中的 `resolveSfuConfig(env)` 与 `resolveTurnConfig(env)` 读取：

| Secret 名称 | 来源（Cloudflare API 字段） | 必填 | 说明 |
| --- | --- | --- | --- |
| `REALTIME_SFU_APP_ID` | 创建 SFU 应用返回的 `result.uid` | 是 | SFU App ID（32 位十六进制字符串），非敏感，但统一以 secret 存放 |
| `REALTIME_SFU_BEARER_TOKEN` | 创建 SFU 应用返回的 `result.secret`（或轮换接口 `secrets/rotate` 的 `result.secret`） | 是 | **SFU App Secret**，作为 `Authorization: Bearer` 调用 `https://rtc.live.cloudflare.com/v1` |
| `REALTIME_TURN_KEY_ID` | 创建 TURN Key 返回的 `result.uid` | 否（建议） | TURN Key ID，需与 secret 同时存在才生效 |
| `REALTIME_TURN_KEY_SECRET` | 创建 TURN Key 返回的 `result.secret` | 否（建议） | TURN Key Secret，用于调用 `POST /v1/turn/keys/{keyId}/credentials/generate-ice-servers` 生成短时 ICE 凭据 |

读取规则：

- `resolveSfuConfig` 只有在 `REALTIME_SFU_APP_ID` 与 `REALTIME_SFU_BEARER_TOKEN` **两者都非空**时返回 `{ appId, bearerToken }`，否则返回 `null`。
- `resolveTurnConfig` 只有在 `REALTIME_TURN_KEY_ID` 与 `REALTIME_TURN_KEY_SECRET` **两者都非空**时返回 `{ keyId, apiToken }`；缺任一时忽略 TURN，回退到公共 STUN。
- 所有 secret 只在 Worker / Durable Object 服务端使用，**绝不发送到浏览器**，也不要写入仓库文件或提交到 Git。本地开发如需测试，可自行写入已被忽略的 `.dev.vars`（格式 `NAME=value`，每行一个）。

> **重要事实：secret 只在创建时返回**
> - Cloudflare 官方文档明确：SFU App Secret 只在**创建应用**（`POST /accounts/{account_id}/realtime/sfu_apps`）或**轮换 secret**（`POST /accounts/{account_id}/realtime/sfu_apps/{app_id}/secrets/rotate`）时返回；列表接口 `GET .../realtime/sfu_apps` 只返回 `uid`/`name`/时间戳，**不返回 secret**。
> - TURN Key Secret 同样只在创建（`POST /accounts/{account_id}/realtime/turn_keys`）时返回，**没有查询或轮换旧 key secret 的接口**（丢失只能新建 TURN Key）。
> - 因此，脚本复用已存在的同名 App / TURN Key 时，不会盲目清空 Worker 上已有的 secret；只有拿到了确定的新 secret 才会执行 `wrangler secret put`。

## 2. 自动配置脚本：`scripts/setup-sfu.mjs`

脚本位置：`web_and_workers/scripts/setup-sfu.mjs`（Node ESM，Node 22+ 自带 `fetch`）。

### 准备权限

- 推荐创建 Cloudflare API Token：Dashboard → 右上角头像 → **My Profile（我的个人资料）** → **API Tokens** → **Create Token（Custom token）**，权限添加：
  - `Account` → `Realtime` → `Edit`（或具备 `Realtime Admin` 权限的令牌；兼容旧令牌 `Calls Write`）
  - Account Resources 选择本账号。
- 脚本凭据查找顺序：
  1. `CLOUDFLARE_API_TOKEN`（也兼容 `CF_API_TOKEN`）；
  2. 未设置时回退读取本机 `wrangler` OAuth 登录态（`~/.wrangler/config/default.toml` 或 `%APPDATA%/xdg.config/.wrangler/config/default.toml` 中的 `oauth_token`）。
- Account ID 查找顺序：`CLOUDFLARE_ACCOUNT_ID`（或 `CF_ACCOUNT_ID`）→ 用令牌调 `GET /client/v4/accounts` 取首个账号 → `npx wrangler whoami` 输出中解析。
- **注意**：`wrangler login` 的 OAuth 令牌 scope 通常**不包含 Realtime 权限**（实测调用 `/realtime/sfu_apps` 和 `/realtime/turn_keys` 返回 `403` / `code 10000 Authentication error`）。若脚本回退到 OAuth 且遇到该错误，会明确提示你改用带 `Realtime` 权限的 `CLOUDFLARE_API_TOKEN`，不会强行绕过。脚本也**不会执行 `wrangler deploy`**。

### 命令行参数与环境变量

在 `web_and_workers` 目录下执行（也可在任何目录用绝对/相对路径调用，脚本内部固定 `cwd` 为 `web_and_workers`）：

```powershell
# PowerShell 示例（使用具备 Realtime 编辑权限的 API Token）
$env:CLOUDFLARE_API_TOKEN = "cfut_..."
$env:CLOUDFLARE_ACCOUNT_ID = "你的32位Account ID"
node scripts/setup-sfu.mjs
```

| 参数 / 环境变量 | 作用 |
| --- | --- |
| `--app-name <name>` | SFU 应用名称，默认 `bilinchat`；也可用环境变量 `REALTIME_SFU_APP_NAME`。同名则复用，否则新建 |
| `--turn-key-name <name>` | TURN Key 名称，默认 `<app-name>-turn` |
| `--with-turn` | 同时配置 TURN Key（**默认行为**） |
| `--no-turn` | 只配置 SFU，不创建/写入 TURN secrets |
| `--skip-secrets` | 只创建/确认 App 和 TURN Key，不调用 `wrangler secret put`（脚本会列出待写名称，不打印值） |
| `--dry-run` | 演练模式：只查询现有资源并打印计划，**不创建任何资源、不写任何 secret、不输出 secret 值** |
| `--rotate-secret` | 复用已有同名 SFU App 时调用 `POST .../realtime/sfu_apps/{uid}/secrets/rotate` 签发新 secret 并覆盖 Worker secret（旧 secret 最多 7 天宽限期内仍有效；请勿对 5xx 失败盲目重试） |
| `REALTIME_SFU_BEARER_TOKEN`（环境变量） | 复用已有 SFU App 时手动提供其 App Secret，脚本会将其写入 Worker |
| `REALTIME_TURN_KEY_SECRET`（环境变量） | 复用已有 TURN Key 时手动提供其 Secret，脚本会将其写入 Worker |
| `REALTIME_SFU_APP_ID` / `REALTIME_TURN_KEY_ID`（环境变量） | 可选，指定要复用的已有 App / TURN Key uid |

### 脚本内部行为

- API 端点（以官方文档为准）：
  - 列表 SFU 应用：`GET https://api.cloudflare.com/client/v4/accounts/{account_id}/realtime/sfu_apps`（响应 `result[]` 含 `uid`、`name`）。
  - 创建 SFU 应用：`POST .../realtime/sfu_apps`，请求体 `{"name":"..."}`，返回 `result.uid` 与 `result.secret`。
  - 轮换 SFU secret：`POST .../realtime/sfu_apps/{app_id}/secrets/rotate`，返回 `result.id` 与 `result.secret`。
  - 列表 TURN Key：`GET .../realtime/turn_keys`；创建：`POST .../realtime/turn_keys`（请求体 `{"name":"..."}`，返回 `result.uid` 与 `result.secret`）。
  - 兼容回退说明：旧路径 `/accounts/{id}/calls/apps` 与 `/accounts/{id}/calls/turn_keys` 已被官方标记 deprecated（计划 2027-09-15 移除），脚本默认使用新的 `/realtime/...` 路径。
- 写入 secret：优先使用项目本地 `node_modules/wrangler/bin/wrangler.js`，找不到时回退 `npx wrangler`，执行：
  `wrangler secret put <NAME> --name bilinchat`，通过 **stdin** 传入值（`cwd = web_and_workers`），stdout/stderr 不回显值。任何错误日志都会对 secret/token 做 `[REDACTED]` 脱敏。

## 3. Dashboard 手动创建步骤

如果不想使用 API Token，可以完全在网页上操作：

1. **创建 SFU App**
   - 打开 [Cloudflare Dashboard → Realtime → Serverless SFU](https://dash.cloudflare.com/?to=/:account/realtime/sfu)（路径：**Realtime → Serverless SFU**）。
   - 点击创建应用，命名如 `bilinchat`。
   - 创建成功后页面会展示 **App ID**（即 `uid`）和 **App Secret**（`secret`）。**立即复制保存 App Secret**，关闭后无法再次查看（如丢失可用 `--rotate-secret` 或新建应用）。
2. **（可选，推荐）创建 TURN Key**
   - 打开 [Cloudflare Dashboard → Realtime → TURN Server](https://dash.cloudflare.com/?to=/:account/realtime/turn)。
   - 点击 **Create TURN Key** 创建密钥，记录 **Key ID**（`uid`）和 **Secret**（只显示一次）。
3. **写入 Worker `bilinchat` 的 Secrets**
   - 命令行方式（在 `web_and_workers` 下逐条执行并按提示粘贴值，粘贴时终端不回显）：
     ```powershell
     npx wrangler secret put REALTIME_SFU_APP_ID
     npx wrangler secret put REALTIME_SFU_BEARER_TOKEN
     npx wrangler secret put REALTIME_TURN_KEY_ID
     npx wrangler secret put REALTIME_TURN_KEY_SECRET
     ```
   - 或在 Dashboard 操作：**Workers & Pages → bilinchat → Settings → Variables and Secrets → Add → Type 选 Secret**，依次添加上述 4 个名称。
4. 检查已配置名称（只列出名称，不显示值）：
   ```powershell
   npx wrangler secret list
   ```
5. 部署 Worker 使代码与 `CallRoom` DO 绑定生效（若当前线上版本尚未包含 SFU 路由或 v4 migration）：
   ```powershell
   npx wrangler deploy
   ```

## 4. SFU 路由与鉴权简述

代码入口：`worker/src/api/calls.js` 中的 `registerSfuCallRoutes(app)`，底层封装在 `worker/src/sfu.js` 和 Durable Object `worker/src/do/CallRoom.js`：

- **服务端到 Cloudflare SFU**：
  - Base URL：`https://rtc.live.cloudflare.com/v1/apps/{REALTIME_SFU_APP_ID}`，鉴权头 `Authorization: Bearer <REALTIME_SFU_BEARER_TOKEN>`。
  - 封装操作：创建 session（`POST /sessions/new`）、发布/订阅 track（`POST /sessions/{id}/tracks/new`）、应答重协商（`PUT /sessions/{id}/renegotiate`）、强制关闭 track（`PUT /sessions/{id}/tracks/close`）。
- **客户端到本 Worker 的信令路由**（前缀 `/api/calls/:id/sfu/...`）：
  - `POST /join`：创建/替换该用户在本通话的 SFU 参与者状态（producer/consumer 会话由 `CallRoom` 维护），并返回 `generation`、`publications`、`subscriptions`、`iceServers` 等。
  - `POST /publish`：提交客户端 offer SDP 与本地 tracks（`mic`/`camera`/`screen` 对应 audio/video，限制 1~4 个 track），返回 answer SDP 与发布列表。
  - `POST /unpublish`：按 `publicationId` 取消发布。
  - `POST /sync`：轮询房间状态并拉取需要订阅的新远端 track 及 SFU 生成的 offer。
  - `POST /renegotiate`：提交客户端对 SFU offer 的 answer SDP。
  - `POST /leave`：离开通话（未配置 SFU 时也允许调用以清理参与状态，`requireSfu: false`）。
- **鉴权与权限模型**（`resolveSfuRoute` / `authenticateCallActor`）：
  1. **登录态或通话媒体控制凭证**：支持普通登录会话（`c.get('session')`，App/Web 端）或请求头 `X-Media-Control`（公开 `/media-call` 页面使用的通话级临时凭证，且强制绑定 `callId`）。
  2. **通话状态与 SFU 就绪检查**：通话 ID 必须为正整数且存在；除 `leave` 外要求 `resolveSfuConfig` 非空（否则返回 `503 CALL_NOT_CONFIGURED`）；通话状态必须为 `active`（否则 `409 CALL_ENDED`）。
  3. **加入权限**：`hasCallJoinAccess` 校验用户是否为该频道成员或被邀请人/管理员，防止越权拉流/推流。
  4. **DO 内状态隔离**：`CallRoom` 以 `callId` 为 DO 实例键，内部维护 `generation`（重连代次）与 `revision`（状态版本），拒绝过期代次操作（`409 SFU_SESSION_STALE`）。App Secret 从不下发给客户端；客户端只拿到 SDP 和带时效的 `iceServers`。

## 5. Durable Object `v4` migration 说明

`wrangler.toml` 中已声明 `CallRoom` 绑定及 migration：

```toml
[[durable_objects.bindings]]
name = "CALL_ROOM"
class_name = "CallRoom"

[[migrations]]
tag = "v4"
new_sqlite_classes = ["CallRoom"]
```

- **作用**：首次把包含 `CallRoom` 的 Worker 代码部署到 Cloudflare 时，Wrangler 会执行 `v4` migration，为 `CallRoom` 类注册 Durable Object 命名空间并启用 SQLite 支持的存储后端（`CallRoom` 代码通过 `this.ctx.storage.get/put/setAlarm` KV 风格 API 读写状态，不直接用 SQL）。已有 `v1`~`v3` 的 DO 类（`ChannelRoom`、`Scheduler`、`UserInbox`、`Presence`）不受影响。
- **注意**：
  - `wrangler secret put` 只更新远程 Worker 的密钥（Cloudflare 会为其生成一次仅改 secret 的部署版本），**不会替你执行尚未上线的代码或 `v4` migration**。若当前线上 Worker 还没有 `CallRoom` 代码与 `v4` migration，必须先运行一次 `npx wrangler deploy`（本任务按要求未执行 deploy）。
  - 若本机 `wrangler deploy` 使用 OAuth 登录态，账号具备 `workers_scripts:write` 权限即可执行 DO migration；只有调 Cloudflare Realtime REST 管理接口需要额外的 `Realtime` API Token 权限。
  - migration tag 具有顺序性，已上线的 `v1`/`v2`/`v3` 不要删除或改名。

## 参考链接

- [Create an SFU app](https://developers.cloudflare.com/api/realtime/sfu/apps/methods/create/)
- [List apps (SFU)](https://developers.cloudflare.com/api/realtime/sfu/apps/methods/list/)
- [Rotate an SFU app secret](https://developers.cloudflare.com/api/realtime/sfu/apps/methods/rotate-secret/)
- [TURN Keys API](https://developers.cloudflare.com/api/realtime/turn/keys/)
- [Generate TURN Credentials](https://developers.cloudflare.com/realtime/turn/generate-credentials/)
- [Realtime SFU Get started](https://developers.cloudflare.com/realtime/sfu/get-started/)
