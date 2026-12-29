# ToneChat Flutter 原生客户端

> 作者：YYLXYTH · 本项目基于 [aozorae/Edgechat](https://github.com/aozorae/Edgechat) 改造，遵循 GPL-3.0-or-later 协议。

纯 Dart / Flutter 原生实现的 ToneChat 客户端（API v2），不使用 WebView / WebView2 / WebKitGTK / Electron / Tauri，不嵌入任何 Web 前端页面；不使用任何离线推送（忽略 `push` / `pushAllowedHosts` / `pushTopicMinLength`，不调用 `/api/push/*`）。

## 支持平台与目标

- Windows 10 / 11 x64
- Android 8.0+（`minSdk = 26`）
- Linux x64

## 构建与运行

### 通用准备

本机环境安装了以下工具链（均位于 `D:\Program Files` 或用户目录，未写入系统临时目录作为 SDK 存放地）：

- Flutter 3.50.4 stable（Dart 3.14.4）：`D:\Program Files\flutter`
- Android SDK：`D:\Program Files\Android\Sdk`（为避免路径含空格，本机通过 junction `C:\AndroidSdk` 使用，详见下文 Android 章节）
- JDK 17：`C:\Users\Zhu\AppData\Roaming\.minecraft\runtime\java-runtime-beta`

首次构建/拉取依赖：

```bash
cd client
flutter pub get
```

> 若本机 Flutter SDK 首次运行卡在 `pub cache preload`（网络受限环境），可预先设置环境变量 `PUB_CACHE`（例如 `set PUB_CACHE=%LOCALAPPDATA%\Pub\Cache`）跳过该预下载步骤，并使用 `--no-pub` 运行后续命令。

客户端图标与提示音复用 Web 端资源（`web_and_workers/frontend/public/logo.svg` 与 `new_message.mp3`），由脚本转成 Windows/Android 所需格式，不单独手绘：

```bash
node tool/sync_web_assets.mjs
```

> 依赖 `web_and_workers/node_modules/sharp`（渲染 SVG）与 PATH 中的 `ffmpeg`（MP3 转 WAV）。生成 `assets/{icon,tray_icon}.png`、`windows/runner/resources/app_icon.ico`、Android `mipmap-*/ic_launcher.png` 与 `assets/notification.wav`。

客户端主题字体按平台设置（`lib/src/ui/theme.dart`）：Windows 使用 `Segoe UI`（中文回退 `Microsoft YaHei UI`），Linux 使用 `Noto Sans CJK SC`，Android 使用 `Noto Sans CJK`；Windows 原生托盘通知弹窗（`windows/runner/native_integration.cpp`）同样使用 `Segoe UI`。站点图标为空、指向 SVG 或加载失败时，登录/注册页、会话导航栏、空会话水印、管理后台侧栏与站点设置预览统一回退到随包内置的 `assets/icon.png`（由 Web 端 `logo.svg` 生成），由 `lib/src/ui/chat/shell_widgets.dart` 的 `ShellBrandMark` 与 `shellSiteIconUrl` 统一处理。

本地联调后端（在 `web_and_workers/` 下，不修改后端代码）：

```powershell
npx wrangler dev --port 8799 --ip 127.0.0.1 --local --persist-to "$env:TEMP\opencode\tonechat-state"
```

首次打开客户端时服务器地址填：`http://127.0.0.1:8799`。测试账号：`admin` / `11` / `1`，密码 `testpass123`（客户端不硬编码任何账号密码）。

### Windows

```bash
flutter build windows --release
# 产物：build/windows/x64/runner/Release/tonechat_client.exe
# 调试运行：flutter run -d windows
```

命令行参数：`tonechat_client.exe --autostart --minimized` 静默启动到系统托盘不弹主窗口。再次启动 exe 会通过命名互斥体聚焦已有主窗口，不创建第二个进程或第二个托盘图标。

#### 没有 MSVC、只有 MinGW-w64 时

Flutter 官方 `flutter build windows --release` 和 `flutter run -d windows` 在 Windows 上只识别 Visual Studio / MSVC 工具链（通过 `vswhere.exe` 查找 `cl.exe` / `link.exe` 和 CMake）；仅把 MinGW-w64 加入 PATH 无法绕过，仍会报 `Unable to find suitable Visual Studio toolchain`。有两种处理方式：

1. **推荐**：安装 Visual Studio Build Tools 2022，勾选「使用 C++ 的桌面开发」及 Windows 10/11 SDK，然后直接使用上面的官方命令。
2. **只有 MinGW-w64 的兜底方案**：本仓库内置 `tool/build_windows_mingw.ps1` 脚本、`windows/mingw_compat/` 兼容头和 `windows/runner/secure_storage_shim.cpp`，不依赖 MSVC 也能生成 Windows Release 包。本机实测环境为 Flutter 3.50.4（`D:\Program Files\flutter`）+ MinGW-w64 GCC 14.2.0（`C:\Users\Zhu\AppData\Local\Nuitka\Nuitka\Cache\downloads\gcc\x86_64\14.2.0posix-19.1.1-12.0.0-msvcrt-r2\mingw64`）；脚本会自动定位这两个位置，不要求它们已加入当前终端的 PATH。

**一键构建（推荐）**

在 `client/` 目录执行：

```powershell
cd client
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows_mingw.ps1
```

脚本流程：

1. 自动定位 Flutter（含 `bin\flutter.bat`）和 MinGW-w64（含 `bin\gcc.exe`、`g++.exe`、`windres.exe`）：依次检查参数、环境变量 `FLUTTER_ROOT` / `PATH`、本机实测路径，以及 `%LOCALAPPDATA%\Nuitka\Nuitka\Cache\downloads\gcc\x86_64\*\mingw64`；找不到会直接报错并提示传参。
2. 若缺少 `.dart_tool\package_config.json` 或 `windows\flutter\generated_plugin_registrant.cc`，自动执行 `flutter pub get`（加 `-PubGet` 可强制刷新；若 `pub cache preload` 卡住，按上文设置 `PUB_CACHE`）。
3. 用 `subst` 把 `client/` 临时映射到一个空闲盘符（优先 `X:`，被占用则自动改用 `Y:`/`Z:` 等），规避中文路径下 `app.dill` 读取乱码；**无论成功还是失败，退出时都会自动执行 `subst <盘符>: /D` 清理虚拟盘**，不再残留「本地磁盘 X」。
4. 在 `%TEMP%\opencode\fakevs` 准备临时假 `vswhere`/VS 目录，仅用于让 `flutter assemble` 的工具链校验通过（不会调用 MSVC）；随后调用 `tool_backend.bat windows-x64 Release` 生成 `build/windows/app.so` 与 `build/flutter_assets`。
5. 用 MinGW 的 `windres`、`g++` 编译 runner（含 `native_integration.cpp`、`secure_storage_shim.cpp`）、`cpp_client_wrapper` 和 Windows 插件，链接生成 `build/windows/x64/runner/Release/tonechat_client.exe`，再复制 `flutter_windows.dll`、`data/app.so`、`data/icudtl.dat` 和 `data/flutter_assets`；最后校验关键产物均存在且 `data/app.so` 与 `build/windows/app.so` 一致。

可选参数：

| 参数 | 说明 |
| --- | --- |
| `-FlutterRoot <dir>` | 指定 Flutter SDK 根目录（含 `bin\flutter.bat`） |
| `-MinGWRoot <dir>` | 指定 MinGW-w64 根目录（含 `bin\gcc.exe`、`g++.exe`、`windres.exe`） |
| `-DriveLetter <X>` | 指定临时 `subst` 盘符；默认自动选择空闲盘符 |
| `-PubGet` | 构建前强制运行 `flutter pub get` |
| `-KeepSubstDrive` | 构建结束后保留临时虚拟盘（仅排错用；正常会自动清理） |

手动指定路径的示例：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows_mingw.ps1 `
  -FlutterRoot 'D:\Program Files\flutter' `
  -MinGWRoot 'C:\Users\Zhu\AppData\Local\Nuitka\Nuitka\Cache\downloads\gcc\x86_64\14.2.0posix-19.1.1-12.0.0-msvcrt-r2\mingw64'
```

补充说明：

- 如果改过 Web 图标或提示音，先执行 `node tool/sync_web_assets.mjs` 再构建；Windows 图标/提示音来自 `assets/` 与 `windows/runner/resources/app_icon.ico`。
- 假 `vswhere` 只欺骗 `flutter assemble` 的 `build_hooks` 校验；`pubspec.yaml` 已配置 `cnativeapi.skip_platforms: [windows]`，Windows 上不会真正调用 MSVC，也不需要修改 Flutter SDK。
- `core_implementations.o` 等 `cpp_client_wrapper` 与 runner 主干不加 `-DFLUTTER_PLUGIN_IMPL`；插件与 `secure_storage_shim` 必须加，否则链接会报插件注册函数未定义。
- `windows/mingw_compat/flutter/method_channel.h`、`flutter_ostream_compat.h`、`shobjidl_core.h` 分别处理 libstdc++ 不支持 `ostream << unique_ptr`、MSVC STL 扩展与 Taskbar 接口头差异。
- 该方案只用于生成 Release 包；`flutter run -d windows` 与热重载仍依赖 MSVC/Visual Studio，不能用于 MinGW 包调试。安装 Visual Studio Build Tools 后建议切回官方命令。
- 构建耗时约 5～12 分钟（主要花在 MinGW 逐个编译 C++ 单元）。只跑 Dart 单元测试不需要 MSVC，直接在 `client/` 执行 `flutter test` 即可（本机 42 项通过）。

### Android

最低支持 **Android 8.0（`minSdk = 26`）**，编译需 Flutter 3.50.4 要求的 Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20 / `compileSdk = 36`（项目已配置好，无需再改）。

#### 1. 环境准备（Windows 本机一次性配置）

1. **JDK 17**：设置 `JAVA_HOME` 指向 JDK 17 根目录（本机为 `C:\Users\Zhu\AppData\Roaming\.minecraft\runtime\java-runtime-beta`）。
2. **Android SDK 组件**（`sdkmanager`，接受许可 `sdkmanager --licenses`）：
   ```powershell
   & "D:\Program Files\Android\Sdk\cmdline-tools\latest\bin\sdkmanager.bat" `
     "platform-tools" "platforms;android-36" "build-tools;36.0.0" `
     "cmake;3.22.1" "ndk;28.2.13676358"
   ```
3. **SDK 路径不能含空格**（NDK 工具链限制）。本机 SDK 在 `D:\Program Files\Android\Sdk`，已建立 junction `C:\AndroidSdk` 指向它，`android/local.properties` 中写 `sdk.dir=C:/AndroidSdk`：
   ```powershell
   cmd /c mklink /J C:\AndroidSdk "D:\Program Files\Android\Sdk"
   ```
4. **Gradle 9.5.0**：`gradle-wrapper.properties` 默认从 `services.gradle.org` 下载；若下载缓慢/卡住，可手动从腾讯镜像下载并解压到 Wrapper 缓存：
   `%USERPROFILE%\.gradle\wrapper\dists\gradle-9.5.0-all\aca6g93cdtcf0oapcfka748qh\`
   （下载 `https://mirrors.cloud.tencent.com/gradle/gradle-9.5.0-all.zip`，解压出 `gradle-9.5.0\` 并新建空文件 `gradle-9.5.0-all.zip.ok`）。

#### 2. 构建（PowerShell，已验证通过）

```powershell
$env:JAVA_HOME = 'C:\Users\Zhu\AppData\Roaming\.minecraft\runtime\java-runtime-beta'
$env:ANDROID_HOME = 'C:\AndroidSdk'
$env:ANDROID_SDK_ROOT = 'C:\AndroidSdk'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'   # 国内加速 Flutter 引擎/依赖下载
$env:Path = "$env:JAVA_HOME\bin;D:\Program Files\flutter\bin;$env:Path"

# 推荐经 ASCII 路径构建：C:\tonechat_src 是指向 client 的 junction，避免中文路径在 MSBuild/Gradle 中乱码
cd C:\tonechat_src
flutter pub get --offline
cd android
.\gradlew.bat --console=plain --no-daemon assembleDebug   # Debug 包
.\gradlew.bat --console=plain --no-daemon assembleRelease # Release 包
```

- 首次构建需下载 AGP/Kotlin/AndroidX 依赖并编译各插件，耗时较长；之后 Debug 增量构建约 2～3 分钟。Release 需要额外执行 AOT 编译、R8 压缩与 lintVital，本机实测约 14 分 38 秒（464 个任务）。
- 若项目所在路径本身不含中文/空格，也可直接用官方命令：`cd client; flutter build apk --debug` / `flutter build apk --release`。
- **Debug 产物（两个路径内容完全相同，SHA256 一致，任选其一即可安装）**：
  - `build/app/outputs/flutter-apk/app-debug.apk`（Flutter 约定路径，推荐使用这个）
  - `build/app/outputs/apk/debug/app-debug.apk`（Gradle 原始输出）
  - 本机实测约 189 MB，含 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个 ABI。
- **Release 产物（两个路径内容完全相同，SHA256 `9B54CC68...F344C5BB`，任选其一）**：
  - `build/app/outputs/flutter-apk/app-release.apk`（Flutter 约定路径，推荐分发/安装用这个）
  - `build/app/outputs/apk/release/app-release.apk`（Gradle 原始输出）
  - 本机实测约 89.6 MB（经 R8 压缩），同样包含 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个 ABI。
- 两个包均经 `aapt2 dump badging` 校验：包名 `com.tonechat.tonechat_client`、`minSdkVersion=26`、`targetSdkVersion=36`、`compileSdkVersion=36`；Release 经 `apksigner verify` 通过（v2 签名，当前为 Android Debug 证书，正式分发前需替换自有 keystore）。
- 安装到真机：`adb install -r build\app\outputs\flutter-apk\app-release.apk`（或 `app-debug.apk`），也可直接把 APK 拷到手机安装。

#### 3. APK 体积构成与瘦身（可选，尚未编译拆分产物）

Release APK（89.56 MB）中 **87.53 MB 是原生 `.so` 库**，其余（dex、资源、字体、图标等）合计不到 2 MB：

| 内容 | 三架构合计 | 说明 |
|---|---:|---|
| `libjingle_peerconnection_so.so` | 33.73 MB | `flutter_webrtc` 的原生 WebRTC 库（语音/视频通话必需） |
| `libflutter.so` | 30.78 MB | Flutter 引擎 |
| `libapp.so` | 22.69 MB | Dart 代码 AOT 编译产物 |
| `libdartjni.so` 等其他 | 0.33 MB | |
| `classes.dex` | 0.84 MB | Java/Kotlin 代码（R8 压缩后） |
| `assets` + `res` + 其他 | ~1.0 MB | 图标、提示音、字体、资源 |
| **合计** | **89.56 MB** | |

按 ABI 拆开看：

| ABI | 大小 | 用途 |
|---|---:|---|
| `arm64-v8a` | 29.96 MB | 现在绝大多数手机（64 位 ARM） |
| `armeabi-v7a` | 22.60 MB | 老款 32 位手机 |
| `x86_64` | 34.97 MB | 安卓模拟器（真机用不到） |

- `.so` 在 APK 中未压缩存储（compressed = raw），这是 Android 15+ 的 16 KB 页对齐要求，不是没压。
- Debug 包约 189 MB：`libflutter.so` 是带 JIT、调试符号与调试检查的调试版引擎，同样打包三个 ABI，因此比 Release 大一倍多。
- 当前 89.6 MB 是「三合一通用包」，任何设备都能装；每台手机实际只用其中一个 ABI（约 30 MB）。需要减小分发体积时可选：

```powershell
# 方式一：按 ABI 拆成 3 个独立 APK（官方 flutter 命令，未在本机实测）
cd C:\tonechat_src
flutter build apk --release --split-per-abi
# 产物在 build/app/outputs/flutter-apk/：
#   app-arm64-v8a-release.apk   （约 30 MB，主流安卓 8+ 手机装这个）
#   app-armeabi-v7a-release.apk （约 23 MB）
#   app-x86_64-release.apk      （约 35 MB）

# 等价的 Gradle 直调写法（本机已验证的是不带 -Psplit-per-abi 的通用包）
cd C:\tonechat_src\android
.\gradlew.bat --console=plain --no-daemon assembleRelease -Psplit-per-abi=true

# 方式二：只编单个 ABI（如仅 arm64-v8a，约 30 MB）
flutter build apk --release --target-platform android-arm64

# 方式三：上架 Google Play / 支持按设备分发的商店，用 AAB
flutter build appbundle --release
# 产物：build/app/outputs/bundle/release/app-release.aab
```

#### 4. 构建配置说明（排查用）

- **Gradle / AGP / Kotlin 版本**：`android/gradle/wrapper/gradle-wrapper.properties`、`android/settings.gradle.kts` 已升级到 Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20；旧模板版本会被 Flutter Gradle 插件直接拒绝。
- **core library desugaring**：`android/app/build.gradle.kts` 已开启 `isCoreLibraryDesugaringEnabled = true` 并添加 `coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")`，`flutter_local_notifications` 必需。
- **插件 compileSdk 统一**：`file_picker` 等 pub 包硬编码 `compileSdk 34/35`，而 `flutter_plugin_android_lifecycle` 要求 36；`android/build.gradle.kts` 已对所有插件子模块统一设置 `compileSdk = 36`。
- **跳过 `cnativeapi`**：`pubspec.yaml` 的 `hooks.user_defines.cnativeapi.skip_platforms` 已包含 `android`。`cnativeapi` 是 `tray_manager` 的原生依赖，而 `tray_manager` 只支持 Windows/Linux/macOS；不跳过会为 Android 编译整套 C++ 原生库并长时间卡在 `compileFlutterBuildDebug`。
- **签名**：在 `android/key.properties` 配置 `storeFile` / `storePassword` / `keyAlias` / `keyPassword`（见 `key.properties.example`，勿提交真实密钥）后 release 自动使用正式 keystore；未配置时仍回退 debug 签名以便本地测试，CI 正式发布应提供 secrets。
- **明文 HTTP**：`res/xml/network_security_config.xml` 允许明文（与旧版 `usesCleartextTraffic="true"` 一致），以兼容自建服务器的局域网 `http://192.168.x.x` / `ws://` 部署；如服务器支持 HTTPS 建议优先使用 HTTPS。
- **深链**：Manifest 声明 `tonechat://register/<token>` 与 `tonechat://room/<id>`（可带 `?msg=<id>`）；Windows 首次启动写入 `HKCU\Software\Classes\tonechat`；Linux 安装包附带 `data/com.tonechat.tonechat.desktop`（`x-scheme-handler/tonechat`）。

### Linux x64

Linux 无法直接在 Windows 上交叉编译（Flutter Linux 桌面需 Linux 本机或 CI 容器构建）。在 Ubuntu/Debian 上执行：

```bash
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev \
  libayatana-appindicator3-dev libsecret-1-dev libnotify-dev libkeybinder-3.0-dev
flutter build linux --release
# 运行：./build/linux/x64/release/bundle/tonechat_client
```

**Linux 托盘说明**：Linux 系统托盘通过 `tray_manager`（StatusNotifier / AppIndicator D-Bus 协议）实现。依赖运行时库 `libayatana-appindicator3-1`（或兼容 `libappindicator3` 的 SNI 实现）。GNOME 桌面默认不显示传统托盘图标，需安装并启用 GNOME Shell 扩展 **AppIndicator and KStatusNotifierItem Support**（`gnome-shell-extension-appindicator`）后才能看到托盘图标。菜单包含「打开主窗口」「静音通知」「设置」「退出」，左键点击托盘图标切换主窗口显示/隐藏。Linux 关闭到托盘依赖 `window_manager` 的 `setPreventClose(true)`。

## 服务器地址规则

- 服务器地址即 ToneChat Web 部署地址，所有 REST、`/files/...` 和 WebSocket（http→ws、https→wss）均相对该地址拼接。
- **仅两种情况显示地址输入页**：
  1. 首次打开且本地未保存过 `serverUrl`；
  2. 用户在登录页或设置页主动点击「切换服务器」。
- 输入校验：`normalizeServerUrl` 自动补 `https://`（也接受 `http://`、`ws/wss` 转 `http/https`），去除末尾 `/`、多余路径、query 和 fragment，只保留 `scheme://host[:port]`；通过 `GET /api/site` 校验（12s 超时）成功后保存。
- 切换服务器：先校验新地址可用，确认弹窗后清除旧 token（安全存储）、旧服务器会话/消息缓存/bootstrap ETag/`syncCursor`/`lastSyncTime`，保存新地址回到登录页；保留本机 `deviceId`。
- 登录页仅只读展示当前服务器地址 + 「切换服务器」按钮，不默认展示地址输入框。
- 邀请链接支持 `https://<服务器>/register/<token>`、`tonechat://register/<token>` 或纯 token 粘贴到邀请注册 Tab。跨服务器邀请链接（域名与当前服务器不同）会提示切换服务器。

## 权限与隐私说明

- Token 使用 `flutter_secure_storage` 写入系统安全存储（Windows DPAPI / 凭据管理器、Linux libsecret、Android Keystore/EncryptedSharedPreferences）；安全存储不可用时仅在内存中保留会话，不再回落到 SharedPreferences 明文，并在启动时清理遗留的 `tonechat.token` 键。代码不打印 token 或密码。
- 设置、主题、`deviceId`（UUID v4 持久化，切服保留）存于 SharedPreferences；消息缓存与 `syncCursor`、`lastSyncTime`、bootstrap ETag 存于按「服务器地址 + 账号」隔离的 SQLite 数据库（Android 系统 SQLite `sqflite`，Windows/Linux `sqflite_common_ffi` + `sqlite3_flutter_libs`），每会话最多保留 5000 条，旧版 SharedPreferences 消息在首次访问时自动迁移并清理。
- 桌面托盘关闭行为：「关闭窗口时最小化到托盘」默认开启，点击窗口关闭仅隐藏窗口并保持收件箱 WS 连接，只有托盘菜单「退出」才真正清理托盘图标、断开连接并退出进程。首次最小化到托盘提示可在 UI 或系统通知中给出。

## Android 保活方案与厂商限制

采用 **用户主动开启的前台服务 + 后台收件箱 WebSocket + 本地通知 + 系统省电白名单引导**（无任何 ntfy/UnifiedPush/FCM 离线推送）：

1. **前台服务**：`ToneChatForegroundService` 常驻低重要性通知「ToneChat 正在保持连接」，点击回应用；`START_STICKY`、`stopWithTask=false`，声明 `foregroundServiceType="remoteMessaging"`（Android 14+ 使用 `FOREGROUND_SERVICE_REMOTE_MESSAGING` 权限，规避 Android 15 `dataSync` 6 小时累计限制）。用户可在设置页「后台常驻连接」随时关闭。
2. **后台连接**：Service 内用原生 Kotlin `java.net.Socket`/`SSLSocket` 自实现最小 RFC6455 WebSocket 客户端（无额外 Gradle 依赖、不依赖插件 isolate，强制 HTTPS 主机名校验，携带 `Authorization: Bearer <token>` 与 `deviceId`）连接 `/api/ws/inbox`（25s 心跳、1s→30s 指数退避加抖动重连、`ConnectivityManager.NetworkCallback` 网络恢复立即重连）。Activity 前台存活时 Service 跳过本地通知避免与 Dart 重复弹窗；Activity 从最近任务划掉或销毁后，Service 继续收消息并直接发本地高重要性通知（读取本地偏好尊重通知总开关与按会话静音、消息 ID 去重）。点击通知带 `roomId`/`kind` 回传 Dart 跳转会话。
3. **开机恢复**：`BootReceiver` 接收 `BOOT_COMPLETED`，仅当用户开启「开机自启」（保存在应用私有 `tonechat_native` SharedPreferences 的 `auto_start`）时 `try { startForegroundService(...) } catch {}`，不弹界面；失败静默不崩溃。部分厂商 ROM 会限制开机自启，需在用户解锁/放宽电池限制或允许自启动后生效。
4. **保活引导页（设置 → 后台常驻与保活引导）**：显示后台常驻开关与服务运行状态、通知权限请求与系统通知设置跳转、电池优化白名单状态与系统「电池优化」列表页跳转（`ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`，不再直接请求 `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`，降低应用商店审核风险）、小米/华为荣耀/OPPO/vivo/三星自启动跳转尝试与中文分步指引。
5. **声明权限**：`INTERNET`、`ACCESS_NETWORK_STATE`、`POST_NOTIFICATIONS`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_REMOTE_MESSAGING`、`RECEIVE_BOOT_COMPLETED`、`WAKE_LOCK`。
- **备份**：`allowBackup="false"` 且 `fullBackupContent="false"`，`BootReceiver` 不再导出（`exported="false"`）。

**Android 系统/厂商限制**：

- 服务已从 `dataSync` 迁移为 `remoteMessaging`，不受 Android 15 `dataSync` 6 小时累计时长限制；`onTimeout` 仍保留作为极端情况的兜底处理。
- Android 12+ 对后台启动前台服务有限制，`BOOT_COMPLETED` 部分机型（尤其国产 ROM）仍需用户在系统「自启动管理」中手动允许后才会放行。
- 小米/华为/OPPO/vivo 等深度定制系统若用户在多任务界面「强力清理」或系统深度休眠强制停止应用，任何非推送方案都无法保证 100% 拉起，需要用户重新打开应用或依赖下次开机恢复。

## Windows 悬浮通知与系统托盘实现

Windows 系统托盘、关闭到托盘拦截、注册表开机自启（`HKCU\Software\Microsoft\Windows\CurrentVersion\Run\ToneChat`）、单实例互斥、提示音（Win32 `PlaySoundW` 播放打包的 `assets/notification.wav`）与右下角桌面悬浮通知均在 `windows/runner` 中以最小 Win32 C++ 集成（任务规范允许的范围），没有引入额外 C++/Rust 业务工程或 WebView。

桌面悬浮通知（2026-12-26 起）：不再使用 GDI 自绘卡片。主进程 `showNotification` 通过 C++ `SpawnPopupWindow` 启动同一 exe 的轻量 `--notify-popup <roomId> <kind> <b64 title> <b64 body>` 子进程；子进程跳过单实例锁与托盘，由 `windows/runner/main.cpp` 创建 `WS_POPUP + WS_EX_TOOLWINDOW + WS_EX_TOPMOST` 独立窗口（任务栏不显示、右下角定位、DWM 圆角），Dart 侧 `NotificationPopupApp`（`lib/src/ui/notification_popup.dart`）使用真实 `assets/icon.png` 渲染标题/正文，约 4.5 秒自动关闭；点击卡片通过 C++ `activateMainWindow` 激活主窗口并写入临时目标文件，主进程在 `windowFocus/windowShown/启动后` 调用 `consumePopupTarget()` 读取并跳转会话。Android 消息通知保持原有本地通知/前台服务逻辑不变；Linux 仍走原通知路径。提示音由 C++ `PlaySoundW` 播放打包的 `assets/notification.wav`，缺失时回退系统提示音。

## 安全与桌面原生桥接

- `MethodChannel('tonechat/platform')` 负责 Dart 与 Win32 / Android Kotlin 通信。
- 桌面快捷键：Enter 发送、Shift+Enter 换行（输入法 composing 状态不误发送）、Esc 关闭系统弹窗；窗口标题与托盘 tooltip 随未读数更新为 `(N) 站点名`。

## 后端接口缺口与契约差异（未修改后端）

> 以下第 1、2 项后端缺口已在用户明确授权（「后端缺少接口就加」）后补齐后端实现并在本地 8799 实测通过；客户端也已对接，不再存在缺口。为此在授权下改动了 `web_and_workers/worker/src/db.js`、`api/admin.js`、`api/dm.js`（其余后端逻辑与推送协议未改动）。

1. ~~管理后台「允许公开注册」无法持久化~~ **已修复**：`PATCH /api/admin/site-settings` 现支持单独或联合传入 `allowPublicRegister`（布尔值），`updateSiteSettings` 将其持久化写入 `allow_public_register` 键；同时支持部分字段更新（未传 `siteName` 时保留原值）。实测在 `admin` 登录态下 PATCH 为 `false` 后 `GET /api/site` 返回 `false`，再还原为 `true` 正常。
2. ~~没有独立的删除私信管理接口~~ **已新增**：`DELETE /api/admin/dms/:dmId`（挂载于 `app.use('/api/admin/*', adminMiddleware)` 之后，要求管理员权限）。软删除 DM 会话、写入 `message_deletions`（供 `/api/sync` 下发删除）、清理 `room_reads` 与附件，并向成员推送 `room_removed` / `rooms_changed`、以 4403 关闭房间 WS。实测首次删除返回 `200 {ok:true}`，重复删除返回 `404 {"error":"私信会话不存在","code":"NOT_FOUND"}`。客户端后台「删除私信」已改调 `api.deleteAdminDm` 走该接口。
3. **`sync` 房间快照字段较精简**：`/api/sync` 的 `rooms` 仅返回 `id/kind/name/description/avatarUrl/otherUser`（无 `canManage`、`isMember`、`lastMessage`、`unreadCount`），客户端采用字段级合并而非直接替换本地 Room，避免把 bootstrap 中的权限与未读信息清空。
4. **公开群未读游标**：后端 `/api/bootstrap` 与 `/api/reads` 只统计已加入（`channel_members`）会话的未读；未加入的公开群 `unreadCount` 恒为 0，符合后端行为。
5. **实时事件 `room_removed` / 4403 不带完整列表**：`4403` 关闭码本身不带具体房间 ID（inbox 关闭帧 reason 文本不含结构化 id），客户端收到后通过 `bootstrap` + 房间快照对账收敛成员关系变化。
6. **i18n / Material 组件提示**：Flutter 3.50 对部分 `material.dart` 符号给出 info 级 deprecated 提示（不影响构建与运行）。

## 已验证 / 未验证与已知限制

- **依赖**：`dart pub get` 成功（103 个依赖）。
- **静态分析**：`dart analyze lib/src/core lib/src/state lib/src/ui lib/src/platform lib test --no-fatal-warnings` **成功完成，0 error、0 warning**（剩余 49 条均为 info 级提示，如 Flutter 3.50 对 `package:flutter/material.dart` 的弃用提示、lint 建议等）。整包默认路径的 `dart analyze` 在本机沙箱/中文路径下曾出现 analysis server 超时（exit 124），分目录/文件参数方式稳定完成。
- **单元测试（真实通过）**：在主工程直接执行 `flutter test` 通过 **10/10**（`00:00 +10: All tests passed!`，`test/core_test.dart` 覆盖服务器地址规范化、消息去重/乐观收敛、实时事件不推进同步游标/分页推进游标、未读与静音/通知抑制规则、5 分钟消息合并分组、邀请链接解析）。
- **Windows 构建（MinGW-w64 兜底，真实产包并启动）**：本机无 Visual Studio/MSVC，官方 `flutter build windows --release` 与 `flutter run -d windows` 会报 `Unable to find suitable Visual Studio toolchain`；已按上文「没有 MSVC、只有 MinGW-w64 时」使用 MinGW-w64 GCC 14.2.0（Nuitka 缓存中的 `x86_64-w64-mingw32` 工具链）产出 `build/windows/x64/runner/Release/tonechat_client.exe`（2026-12-26 08:55，1,311,744 字节），并安装 release 引擎 `flutter_windows.dll`、`data/app.so`、`data/icudtl.dat` 与 `data/flutter_assets`（含 Web 端 `logo.svg` 派生的图标与 `new_message.mp3` 转出的提示音）。实机启动 8 秒后进程存活、窗口标题为 `ToneChat`、响应正常，并确认 exe 内嵌图标已更新为 Web Logo。该次重建已包含平台字体修复（Windows `Segoe UI` + `Microsoft YaHei UI` 中文回退、Linux `Noto Sans CJK SC`、Android `Noto Sans CJK`）、统一品牌 Logo 回退（登录/注册页、会话导航栏、空会话水印、管理后台侧栏与站点设置预览）以及 Windows 原生通知弹窗字体改为 `Segoe UI`。尚未做实机交互验证的部分：托盘/悬浮窗点击跳转、双账号实时联调、Linux 与 Android 实机构建。
- **悬浮通知样式**：已按用户提供的截图改为深灰扁平圆角卡片 `#2B2B2B`（窗口圆角 Region 12px）：左上角 16px 蓝色小应用图标 + 「ToneChat」浅灰小字、右上角 × 关闭热区（38×32）、左侧 48px 圆形头像（6 色确定性色板 + 首字白色粗体）、右侧白色加粗标题 + 单行浅灰正文省略号（`DT_END_ELLIPSIS`），同会话更新原卡片并在标题追加 `(N)` 与右下角 `xN`；无左侧色条/渐变/模糊。已随 MinGW Release 包编入并通过启动冒烟，悬浮窗样式未实机截图验证。
- **原生细节**：修复了 `native_integration.cpp` 中 `MethodChannel` 构造第三参数需取地址 `&StandardMethodCodec::GetInstance()` 的编译错误（MSVC 与 GCC 均要求指针）。
- **后端接口补齐**：已在用户授权下修改 `web_and_workers/worker/src/{db.js,api/admin.js,api/dm.js}` 并实测通过（见上文接口缺口章节），同步更新了 `web_and_workers/CLIENT_API.md` 第 10 节；`client/lib/src/core/api_client.dart` 新增 `deleteAdminDm`，`admin_page.dart` 删除私信改走 `/api/admin/dms/:id`。
- **Android**：Debug APK 已真实构建成功（`gradlew.bat --no-daemon assembleDebug`，BUILD SUCCESSFUL，350 个任务）；产物 `build/app/outputs/flutter-apk/app-debug.apk`（与 `build/app/outputs/apk/debug/app-debug.apk` 内容相同，约 189 MB，含 `arm64-v8a`/`armeabi-v7a`/`x86_64`），`aapt2` 校验包名 `com.tonechat.tonechat_client`、`minSdkVersion=26`（Android 8.0+）、`targetSdkVersion=36`、`compileSdkVersion=36`。构建过程中修复了 `ToneChatForegroundService` 缺少 `onBind` 实现、`flutter_local_notifications` 需要 core library desugaring、`file_picker` 等插件 compileSdk 过低，以及跳过 Android 无用的 `cnativeapi` 原生构建 hook。Release APK 也已真实构建成功（`gradlew.bat --no-daemon assembleRelease`，BUILD SUCCESSFUL in 14m 38s，464 个任务），产物 `build/app/outputs/flutter-apk/app-release.apk`（与 `build/app/outputs/apk/release/app-release.apk` 相同，约 89.6 MB，含三 ABI），`apksigner verify` 通过（v2 签名，签名证书为 Android Debug，正式分发需换自有 keystore）。未做真机安装/运行验证。
- **Linux**：未在 Linux 上构建或运行验证；依赖与构建命令见上文。
- **代码来源说明**：多模块由并行 SubAgent 分工编写后汇总，Dart 侧 `dart analyze` 0 error 且核心逻辑测试 10/10 通过；Android Kotlin 与 Linux 端尚未经编译器/运行期验证。
- 原生 agent 已说明的已知取舍：Windows 悬浮通知卡片为保证自动消失与句柄清理采用即时显示（无滑入/淡出动画）；Android 15+ 对 `BOOT_COMPLETED` 启动 `dataSync` 前台服务有限制。

- 单元测试：`test/core_test.dart` 覆盖服务器地址规范化、消息去重/乐观收敛、实时事件不推进同步游标/分页推进游标、未读与静音/通知抑制规则、5 分钟消息合并分组、邀请链接解析。
- 禁止项自检：未使用任何 WebView/内嵌网页、未引入 Rust、未接入任何离线推送、未使用流氓保活（1x1 悬浮窗/无声音频/无障碍）。
- Linux：源码与平台目录、插件（tray_manager、window_manager、flutter_secure_storage 等）配置完整；**Windows 主机无法交叉编译 Linux 二进制**，未在 Windows 上验证 Linux 桌面端编译与 AppIndicator 运行表现。
