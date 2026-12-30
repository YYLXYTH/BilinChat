# BilinChat · 比邻

> **BilinChat**（中文名「比邻」，取自“海内存知己，天涯若比邻”）—— 天涯若比邻，让沟通没有距离。  
> 作者：YYLXYTH
>
> 本项目基于 [aozorae/Edgechat](https://github.com/aozorae/Edgechat) 改造，遵循 GPL-3.0-or-later 协议（详见 [LICENSE](LICENSE)）。

BilinChat 是一个部署在 Cloudflare 上的即时通讯系统，包含：

- `web_and_workers/`：Vue 3 + Vite 前端、Cloudflare Workers + Hono 后端、D1 数据库与 Durable Objects 实时层
- `client/`：纯 Dart / Flutter 原生客户端（Windows、Linux、Android）
- `.github/workflows/`：CI 检查与自动发布（Windows / Linux / Android 三架构安装包，推送到 GitHub Releases）

## 主要功能

- 账号体系、公开/私有群组、私信、实时消息、文件与图片/视频上传、管理员后台
- 登录页“保持我的登录状态”：勾选后持久化登录，不勾选仅当前会话有效
- 消息本地持久化与本地优先加载（Web 使用 IndexedDB + Cache API/Service Worker；Flutter 使用本地存储 + 按账号隔离的文件缓存），离线也可查看已有历史
- 个人设置中按时间范围、具体群组/会话清理聊天记录、文件与媒体缓存及其他本地缓存
- 客户端不保留服务器已删除或因保留期到期自动清理的数据（通过同步墓碑与保留期截止时间裁剪本地缓存）

## 快速开始

### Web 与 Worker

```bash
cd web_and_workers
npm ci
npm run dev:frontend
# 部署到 Cloudflare（需先设置 CLOUDFLARE_API_TOKEN 与 CLOUDFLARE_ACCOUNT_ID 环境变量）
npm run deploy
```

### Flutter 客户端

```bash
cd client
flutter pub get
flutter build windows --release   # Windows x64
flutter build linux --release     # Linux x64
flutter build apk --release --split-per-abi  # Android：arm64-v8a / armeabi-v7a / x86_64
```

## GitHub Actions

- `.github/workflows/ci.yml`：Web 单元测试、前端构建、Flutter 静态分析
- `.github/workflows/release.yml`：推送到 `main` / `master` 或手动触发时，自动构建 Windows x64、Linux x64 与 Android 三架构（arm64-v8a、armeabi-v7a、x86_64）安装包，并发布到 GitHub Releases

## 许可

本项目基于 [aozorae/Edgechat](https://github.com/aozorae/Edgechat) 改造，采用 `GPL-3.0-or-later` 协议，详见 [LICENSE](LICENSE)。
