<div align="center">
  <img src="BilinChat.png" alt="BilinChat 标志" />
</div>

[GitHub 仓库](https://github.com/YYLXYTH/BilinChat) · [项目文档](https://doc.chsm666.top/) · [开源协议（GPL v3 或更高版本）](https://www.gnu.org/licenses/gpl-3.0)

> **BilinChat（比邻）** —— 海内存知己，天涯若比邻。

BilinChat 是一个部署在 Cloudflare 上的聊天系统，提供账号体系、公开群组、私有群组、私信、实时消息、文件上传和管理员后台，目标是在 Cloudflare 生态中以较低运维成本实现一套可直接落地的站内 IM。

> 作者：YYLXYTH  
> 本项目基于 [aozorae/Edgechat](https://github.com/aozorae/Edgechat) 改造。

本项目采用 `GPL-3.0-or-later` 协议，详见 [LICENSE](LICENSE)。

## 功能特性

- 支持管理员创建用户、注册邀请链接，以及由管理员控制的公开注册开关（默认关闭公开注册）；全新部署时第一个注册的账号自动成为管理员，其余管理员由现有管理员在后台用户管理中设置
- 运行参数（注册开关、消息长度、消息/软删除保留期、GC 参数、上传大小与类型、推送主机、用户级推送预览等）全部在后台「系统设置」维护，`wrangler.toml` 无需配置 `[vars]`；每个用户可在个人设置中自行决定推送通知是否显示消息内容
- 支持公开群组、私有群组与私信会话；群主与群管理员可邀请成员（群管理员可移除普通成员），支持转让群主、退群与解散群
- 群公告、本群昵称、群头衔、群等级（按发言经验值与每日上限计算，持久化在成员表上）
- 会话个人偏好：群聊/好友备注、置顶、消息提醒方式（全部 / 仅@我 / 免打扰）、个人清空聊天记录水印（不影响其他成员）
- 消息 `@` 提及（`@全体成员` 仅群主/管理员可用）、`[有人@我]` 侧栏提示、群精华（星标收藏）、群文件/相册浏览与文件名搜索、跨会话消息搜索与上下文定位
- 会话深链接 `/?room=kind:id` 与最近打开会话恢复、左侧账户头像菜单、桌面端右侧多视图栏
- 支持实时消息、历史消息分页、文件发送、图片/附件上传（支持粘贴图片上传）与头像管理
- 后台包含用户管理（含用户类型/管理员切换、最后管理员保护、群主身份转移、注册邀请链接）、消息查看（搜索、上下文定位、删除、删除私信）、系统设置等子页面
- 扁平化现代界面（明暗主题、原生线性 SVG 图标），支持实时消息、桌面通知与提示音，已适配移动端并支持基础无障碍能力
- 支持定时硬删除过期消息；R2 附件与头像删除均进入引用检查队列，避免误删仍被其他消息或头像引用的文件

## 技术栈

- 前端：Vue 3、Vue Router、Vite
- 后端：Cloudflare Workers、Hono
- 实时层：Durable Objects WebSocket Hibernation
- 数据库：Cloudflare D1
- 会话：Cloudflare KV
- 部署：Wrangler、本地一键部署脚本（支持 Bash/Batch）

## 部署

### 方式一：本地一键部署（推荐）

适合快速部署到 Cloudflare，无需配置 GitHub Actions。

**前提条件：**
- Node.js 20+
- npm
- Cloudflare API Token（需有 Workers、D1、KV 权限）
- Cloudflare Account ID

**部署步骤：**

#### Windows (使用 Batch 脚本)

1. 设置环境变量：

```cmd
set CLOUDFLARE_API_TOKEN=your_api_token
set CLOUDFLARE_ACCOUNT_ID=your_account_id
```

或者使用 PowerShell：

```powershell
$env:CLOUDFLARE_API_TOKEN='your_api_token'
$env:CLOUDFLARE_ACCOUNT_ID='your_account_id'
```

2. 运行部署脚本：

```cmd
deploy.bat
```

#### Linux / macOS (使用 Bash 脚本)

1. 设置环境变量：

```bash
export CLOUDFLARE_API_TOKEN='your_api_token'
export CLOUDFLARE_ACCOUNT_ID='your_account_id'
```

2. 运行部署脚本：

```bash
./deploy.sh
```

脚本会自动完成以下操作：
- 安装依赖
- 构建前端资源
- 创建/检查 D1 数据库、KV 命名空间与 R2 桶
- 通过 `node scripts/migrate-d1.mjs` 执行增量迁移（按 `app_schema_migrations` 记录已执行文件，并通过 `PRAGMA table_info` 跳过已存在列），再执行幂等 `worker/schema.sql`
- 部署 Worker

部署完成后打开站点，在登录页点击「创建管理员账号」注册第一个账号，该账号会自动成为管理员。之后所有运行配置都在管理员后台「系统设置」中修改（保存在 D1 `site_settings` 表），无需再编辑 `wrangler.toml` 或重新部署。

### 方式二：GitHub Actions 自动部署

适合长期维护和生产环境更新，推送到 `master` 或 `main` 分支后自动部署。

- 快速开始：<https://doc.chsm666.top/guide/getting-started.html>
- 详细教程：<https://doc.chsm666.top/guide/actions-deploy.html>

仓库内已提供 `.github/workflows/deploy-worker.yml`，推送到 `master` 或 `main`，或手动触发 `workflow_dispatch` 后即可执行自动部署。

### 方式三：手动部署

如果你希望完全手动控制部署流程，请查看文档站教程：

- 手动部署教程：<https://doc.chsm666.top/guide/getting-started.html>
- 文档首页：<https://doc.chsm666.top/>

## 快速开始

### 安装依赖

```bash
npm install
```

### 前端开发

```bash
npm run dev:frontend
```

### 本地构建

```bash
npm run build
```

### 本地数据库与测试

推荐使用内置的 schema 感知迁移脚本（本地加 `--local`，线上加 `--remote`，不要混用）：

```bash
# 应用全部未执行迁移到本地 D1（worker/.wrangler/state）
npm run d1:migrate:local

# 或直接执行迁移脚本后初始化 schema
node scripts/migrate-d1.mjs --local

# 单元测试与代码检查
npm test
npx biome check worker/src frontend/src scripts tests
```

迁移脚本会把已执行的迁移文件名写入 `app_schema_migrations` 表，并在执行 `ALTER TABLE ADD COLUMN` 前检查 `PRAGMA table_info`，因此重复执行安全；`deploy.bat` 与 `dev.bat` 已接入该脚本。

完成构建后，可以用 Wrangler 在本地同时启动 Worker、静态前端、D1、KV、R2 与 Durable Objects：

```bash
npm run build
npx wrangler dev --port 8787
```

浏览器访问 <http://localhost:8787> 即可预览完整本地环境。

### 本地手动发布

```bash
npm run deploy
```

在非交互环境下部署时，需要提前设置 `CLOUDFLARE_API_TOKEN`。

PowerShell 示例：

```powershell
$env:CLOUDFLARE_API_TOKEN = "your-token"
npm run deploy
```

## 项目结构

```text
bilinchat/
├─ frontend/
│  ├─ src/
│  │  ├─ api.js
│  │  ├─ router.js
│  │  ├─ store.js
│  │  ├─ theme.js
│  │  ├─ composables/
│  │  ├─ components/{ui,chat,admin}/
│  │  ├─ pages/
│  │  └─ styles/flat/
│  └─ vite.config.js
├─ worker/
│  ├─ schema.sql
│  ├─ migrations/
│  └─ src/
│     ├─ index.js
│     ├─ auth.js
│     ├─ db.js
│     ├─ middleware.js
│     ├─ utils.js
│     ├─ api/
│     └─ do/
├─ wrangler.toml
├─ package.json
├─ README.md
└─ LICENSE
```

更多文档请查看文档站：<https://doc.chsm666.top/>

## 贡献

欢迎提交 Issue 和 Pull Request，一起完善 BilinChat。

## 贡献者

感谢所有为项目提供帮助的贡献者：

[![贡献者](https://contrib.rocks/image?repo=YYLXYTH/BilinChat)](https://github.com/YYLXYTH/BilinChat/graphs/contributors)

## 鸣谢

感谢 <a href="https://linux.do" target="_blank">linux do</a> 在推广方面为本项目做出的贡献。

## 协议说明

本项目采用 `GNU GPL v3.0 or later`。

你可以使用、修改和分发本项目；如果你分发修改版本，需要继续提供对应源代码，并保持 GPL 兼容。
