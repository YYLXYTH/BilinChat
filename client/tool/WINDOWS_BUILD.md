# ToneChat Windows 原生构建指南（MSVC 路线）

客户端 Windows 版使用 Flutter 官方 MSVC 工具链（Visual Studio 2022）与 `flutter_webrtc` 插件，不再使用 WebView2/WebView 原生组件，也不再使用旧的 MinGW 构建脚本（`build_windows_mingw.ps1` 已弃用）。

## 1. 必备软件与 VS2022 组件

1. **Visual Studio 2022**（Professional / Community / Enterprise / Build Tools 均可）。
2. 打开 **Visual Studio Installer → 修改**，安装工作负载：
   - **使用 C++ 的桌面开发**（`Desktop development with C++`）
3. 在该工作负载的“安装详细信息”中确认勾选以下组件：
   - **MSVC v143 - VS 2022 C++ x64/x86 生成工具**（必须）
   - **Windows 10 SDK**（10.0.19041 或更高）或 **Windows 11 SDK**（必须，Include 与 Lib 都要完整）
   - **适用于 Windows 的 C++ CMake 工具**（必须，包含 VS 自带的 `cmake.exe` 和 `ninja.exe`）
4. 建议等 Visual Studio Installer 完全结束后再执行构建（`vswhere` 只有在安装实例 `isComplete` / 组件注册完成后才会被 Flutter 工具识别）。

## 2. 构建命令

推荐使用封装脚本（位于 `client/tool/build_windows.ps1`）：

```powershell
cd client

# 标准 Release 构建（自动预检 MSVC cl.exe、CMake、Ninja、Windows SDK）
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows.ps1

# 如需先刷新依赖：
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows.ps1 -PubGet
```

工具链检查通过后，脚本实际执行的标准命令就是：

```powershell
flutter build windows --release
```

脚本也可以显式指定参数：
- `-FlutterRoot "D:\Program Files\flutter"`：指定 Flutter SDK 路径。
- `-LibwebrtcDir "<含 include/lib 的目录>"`：显式指定 libwebrtc 目录。
- `-SkipToolchainCheck`：跳过脚本侧预检（仍会经过 Flutter 自身的检查）。

## 3. libwebrtc 下载、代理与 `FLUTTER_WEBRTC_LIBWEBRTC_DIR`

`flutter_webrtc`（当前 1.8.0）在 CMake 阶段通过 `third_party/CMakeLists.txt` 读取 `third_party/libwebrtc_version.ini`：

- 当前 `binary_version`：**`m150.7871.10`**
- 默认下载地址格式：`<download_url>/<binary_version>/<asset>.zip`
- Windows x64 完整默认 URL：
  ```
  https://github.com/webrtc-sdk/webrtc-build/releases/download/m150.7871.10/libwebrtc-win-x64-release.zip
  ```

如果直连 GitHub 慢或失败，有两种做法（任选其一）：

### 方式 A：使用本地目录 + 环境变量（推荐，最可控）

1. 用代理下载（`curl.exe`）：
   ```powershell
   $zip = "$env:LOCALAPPDATA\Temp\opencode\libwebrtc-win-x64-release.zip"
   curl.exe -L --fail --max-time 180 -o $zip `
     "https://gh-proxy.com/https://github.com/webrtc-sdk/webrtc-build/releases/download/m150.7871.10/libwebrtc-win-x64-release.zip"
   ```
2. 解压并找到**同时包含 `include\` 与 `lib\libwebrtc.dll` + `lib\libwebrtc.dll.lib`** 的那一层目录。注意官方 zip 内通常还有一层 `libwebrtc-x64-release\` 子目录，因此 `FLUTTER_WEBRTC_LIBWEBRTC_DIR` 必须指向这一层，而不是外层解压目录：
   ```powershell
   # 解压示例
   Expand-Archive -Path $zip -DestinationPath "$env:LOCALAPPDATA\Temp\opencode\libwebrtc-win-x64-release" -Force
   # 目录层级为：
   #   libwebrtc-win-x64-release\libwebrtc-x64-release\include\...
   #   libwebrtc-win-x64-release\libwebrtc-x64-release\lib\libwebrtc.dll
   #   libwebrtc-win-x64-release\libwebrtc-x64-release\lib\libwebrtc.dll.lib
   $env:FLUTTER_WEBRTC_LIBWEBRTC_DIR = "$env:LOCALAPPDATA\Temp\opencode\libwebrtc-win-x64-release\libwebrtc-x64-release"
   ```
3. 该环境变量会被 CMake 原样继承（插件 CMake 优先读取 `$ENV{FLUTTER_WEBRTC_LIBWEBRTC_DIR}`，跳过下载）。
   `build_windows.ps1` 会自动透传已有的环境变量；若未设置环境变量，它会自动探测上述默认预热目录及其下一级子目录，只要找到合法的 `include` + `lib` 结构就自动注入。

### 方式 B：让 CMake 自动解压到插件缓存目录

将下载好的 zip 放到插件真实目录的 `third_party\downloads\libwebrtc-win-x64-release.zip`（注意先解析 `.plugin_symlinks` 符号链接到 Pub Cache 真实路径），插件 CMake 会在配置时自动规范化解压为 `third_party\libwebrtc\`（含 `include/` 与 `lib/`）。一般不需要手动修改 Pub Cache 源码，优先使用方式 A。

## 4. 产物路径与随包 DLL

构建成功后，Windows x64 Release 产物位于：

```
client\build\windows\x64\runner\Release\
├── edgechat_client.exe               # 主程序
├── flutter_windows.dll               # Flutter 引擎
├── flutter_webrtc_plugin.dll         # WebRTC 插件动态库
├── libwebrtc.dll                     # flutter_webrtc 原生依赖（由插件 CMake 自动拷贝到 Release 根目录）
├── flutter_secure_storage_windows_plugin.dll
├── screen_retriever_windows_plugin.dll
├── window_manager_plugin.dll
└── data\
    ├── app.so                        # Dart AOT 代码
    ├── icudtl.dat
    └── flutter_assets\               # 资源文件
```

**发布时请分发整个 `Release` 文件夹**（不能只拷贝 `edgechat_client.exe`），其中 `libwebrtc.dll` 是由 `windows/CMakeLists.txt` 的 `PLUGIN_BUNDLED_LIBRARIES` 自动安装到 exe 同目录的。
