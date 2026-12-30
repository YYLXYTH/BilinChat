# BilinChat Windows Release 构建脚本（MSVC / Visual Studio 官方路线）
#
# 用法（在 client 目录或任意目录执行均可）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows.ps1 -PubGet
#
# 可选参数：
#   -FlutterRoot <dir>   Flutter SDK 根目录（包含 bin\flutter.bat），默认自动查找
#   -LibwebrtcDir <dir>  libwebrtc 预编译目录（含 include\ 和 lib\libwebrtc.dll.lib），覆盖环境变量
#   -PubGet              构建前强制执行 flutter pub get
#   -SkipToolchainCheck  跳过本脚本的 MSVC/CMake/Ninja/Windows SDK 预检查（仍由 flutter 自身检查）
#   -SkipVersionBump     跳过构建前自动递增 client\pubspec.yaml 版本号（默认每次构建递增并 +1 build number）
#
# 本脚本走标准 `flutter build windows --release`（Visual Studio 17 2022 + MSVC），
# 不调用任何旧的 MinGW 构建脚本，也不包含 WebView2 相关内容。

[CmdletBinding()]
param(
    [string]$FlutterRoot = '',
    [string]$LibwebrtcDir = '',
    [switch]$PubGet,
    [switch]$SkipToolchainCheck,
    [switch]$SkipVersionBump,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$clientRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not (Test-Path (Join-Path $clientRoot 'windows\runner\CMakeLists.txt'))) {
    Write-Host "错误：未在 $clientRoot 找到 windows\runner\CMakeLists.txt，请确认脚本位于 client\tool 下。" -ForegroundColor Red
    exit 1
}

# 0. 构建前自动递增版本号（x.x.Z+1，patch 到 9 后进位 minor 并归零 patch，build number 始终 +1）
if (-not $SkipVersionBump) {
    & (Join-Path $PSScriptRoot 'bump_version.ps1') -PubspecPath (Join-Path $clientRoot 'pubspec.yaml')
}

function Resolve-FlutterSdk {
    param([string]$Requested)
    $candidates = @()
    if ($Requested) { $candidates += $Requested }
    if ($env:FLUTTER_ROOT) { $candidates += $env:FLUTTER_ROOT }
    $cmd = Get-Command flutter.bat -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command flutter -ErrorAction SilentlyContinue }
    if ($cmd -and $cmd.Source) {
        $candidates += (Split-Path (Split-Path $cmd.Source -Parent) -Parent)
    }
    $candidates += 'D:\Program Files\flutter'
    $candidates += 'C:\src\flutter'
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $dir = ([Environment]::ExpandEnvironmentVariables($cand.Trim().Trim('"'))) -replace '[\\/]+$', ''
        if ($dir -match '[\\/]bin$' -and (Test-Path (Join-Path $dir 'flutter.bat'))) {
            $dir = Split-Path $dir -Parent
        }
        if (Test-Path (Join-Path $dir 'bin\flutter.bat')) {
            return (Resolve-Path $dir).Path
        }
    }
    return $null
}

function Get-VsInstallations {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $results = @()
    if (Test-Path $vswhere) {
        # 不加 -requires，避免安装尚未完成时漏掉已落盘的目录；后面直接按磁盘文件判断。
        $json = & $vswhere -all -products * -format json 2>$null
        if ($LASTEXITCODE -eq 0 -and $json) {
            try {
                $parsed = ($json -join "`n") | ConvertFrom-Json
                foreach ($item in @($parsed)) {
                    if ($item.installationPath) {
                        $results += [pscustomobject]@{
                            Path         = $item.installationPath
                            IsComplete   = [bool]($item.PSObject.Properties['isComplete'] -and $item.isComplete)
                            IsLaunchable = [bool]($item.PSObject.Properties['isLaunchable'] -and $item.isLaunchable)
                            Source       = 'vswhere'
                        }
                    }
                }
            } catch { }
        }
    }
    foreach ($fallback in @(
        'D:\Program Files\Microsoft Visual Studio\2022\Professional',
        'D:\Program Files\Microsoft Visual Studio\2022\Community',
        'D:\Program Files\Microsoft Visual Studio\2022\Enterprise',
        'C:\Program Files\Microsoft Visual Studio\2022\Professional',
        'C:\Program Files\Microsoft Visual Studio\2022\Community',
        'C:\Program Files\Microsoft Visual Studio\2022\Enterprise',
        'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools'
    )) {
        if (Test-Path $fallback) {
            $results += [pscustomobject]@{
                Path         = $fallback
                IsComplete   = $false
                IsLaunchable = $false
                Source       = 'filesystem'
            }
        }
    }
    return @($results | Sort-Object Path -Unique)
}

function Find-InVsInstallations {
    param(
        [object[]]$Installs,
        [string[]]$RelativePatterns
    )
    foreach ($inst in $Installs) {
        foreach ($pattern in $RelativePatterns) {
            $full = Join-Path $inst.Path $pattern
            $matches = @(Get-Item $full -ErrorAction SilentlyContinue | Sort-Object FullName -Descending)
            if ($matches.Count -gt 0) {
                return $matches[0].FullName
            }
        }
    }
    return $null
}

function Test-LibwebrtcDir {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path $Dir)) { return $false }
    return (
        (Test-Path (Join-Path $Dir 'include')) -and
        (Test-Path (Join-Path $Dir 'lib\libwebrtc.dll')) -and
        (Test-Path (Join-Path $Dir 'lib\libwebrtc.dll.lib'))
    )
}

function Resolve-LibwebrtcDir {
    param([string]$Explicit, [string]$FromEnv)
    if ($Explicit) {
        if (Test-LibwebrtcDir $Explicit) { return (Resolve-Path $Explicit).Path }
        Write-Host "警告：-LibwebrtcDir 指定的目录缺少 include 或 lib\libwebrtc.dll(.lib)：$Explicit" -ForegroundColor Yellow
    }
    if (Test-LibwebrtcDir $FromEnv) {
        return (Resolve-Path $FromEnv).Path
    }
    # 默认预热目录（zip 解压后可能多一层 libwebrtc-x64-release 子目录，故向下探测两层）
    $preheatRoots = @(
        (Join-Path $env:LOCALAPPDATA 'Temp\opencode\libwebrtc-win-x64-release'),
        'C:\Users\Zhu\AppData\Local\Temp\opencode\libwebrtc-win-x64-release',
        (Join-Path $clientRoot 'third_party\libwebrtc')
    )
    foreach ($base in $preheatRoots) {
        if (-not $base -or -not (Test-Path $base)) { continue }
        if (Test-LibwebrtcDir $base) { return (Resolve-Path $base).Path }
        $children = @(Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue)
        foreach ($child in $children) {
            if (Test-LibwebrtcDir $child.FullName) { return $child.FullName }
        }
    }
    return $null
}

Write-Host '=== BilinChat Windows Release 构建（MSVC 路线） ===' -ForegroundColor Cyan

# 1. 工具链预检查
$toolchainOk = $true
if (-not $SkipToolchainCheck) {
    $vsInstalls = Get-VsInstallations
    $clExe = Find-InVsInstallations -Installs $vsInstalls -RelativePatterns @('VC\Tools\MSVC\*\bin\Hostx64\x64\cl.exe')
    $cmakeExe = Find-InVsInstallations -Installs $vsInstalls -RelativePatterns @(
        'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
    )
    $ninjaExe = Find-InVsInstallations -Installs $vsInstalls -RelativePatterns @(
        'Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe'
    )

    if (-not $clExe) {
        $vsPathForCmd = ($vsInstalls | Select-Object -First 1).Path
        $vcvars = if ($vsPathForCmd) { Join-Path $vsPathForCmd 'VC\Auxiliary\Build\vcvars64.bat' } else { $null }
        if ($vcvars -and (Test-Path $vcvars)) {
            $out = cmd.exe /d /s /c "`"$vcvars`" >nul 2>&1 && where cl.exe" 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) { $clExe = @($out)[0] }
        }
    }

    if (-not $cmakeExe) {
        $c = Get-Command cmake.exe -ErrorAction SilentlyContinue
        if ($c) { $cmakeExe = $c.Source }
    }
    if (-not $ninjaExe) {
        $n = Get-Command ninja.exe -ErrorAction SilentlyContinue
        if ($n) { $ninjaExe = $n.Source }
    }

    # Windows SDK：优先查 Flutter 实际读取的注册表项，其次 KitsRoot10 与常见目录
    $sdkRoots = @()
    foreach ($reg in @(
        'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Microsoft SDKs\Windows\v10.0',
        'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots'
    )) {
        $p = Get-ItemProperty -Path $reg -ErrorAction SilentlyContinue
        if ($p) {
            foreach ($prop in @('InstallationFolder', 'KitsRoot10')) {
                if ($p.PSObject.Properties[$prop] -and $p.$prop) { $sdkRoots += [string]$p.$prop }
            }
        }
    }
    $sdkRoots += @('C:\Program Files (x86)\Windows Kits\10', 'D:\Windows Kits\10')
    $sdkVersion = $null
    $sdkRootFound = $null
    foreach ($r in ($sdkRoots | Where-Object { $_ } | Select-Object -Unique)) {
        $incBase = Join-Path $r 'Include'
        $libBase = Join-Path $r 'Lib'
        if (-not (Test-Path $incBase) -or -not (Test-Path $libBase)) { continue }
        $vers = @(Get-ChildItem $incBase -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like '10.*' -and (Test-Path (Join-Path $libBase "$($_.Name)\um\x64\kernel32.lib")) -and (Test-Path (Join-Path $incBase "$($_.Name)\um\windows.h")) } |
            Sort-Object Name -Descending)
        if ($vers.Count -gt 0) {
            $sdkVersion = $vers[0].Name
            $sdkRootFound = $r
            break
        }
    }

    if (-not $clExe) {
        $toolchainOk = $false
        Write-Host '[缺失] MSVC C++ 编译器 cl.exe (x64)。' -ForegroundColor Red
        Write-Host '       请打开 Visual Studio Installer，为 VS2022 安装「使用 C++ 的桌面开发」工作负载（含 MSVC v143）。' -ForegroundColor Yellow
    } else {
        Write-Host "[OK] MSVC cl.exe : $clExe"
    }

    if (-not $cmakeExe) {
        $toolchainOk = $false
        Write-Host '[缺失] CMake（cmake.exe）。' -ForegroundColor Red
        Write-Host '       请在 Visual Studio Installer 中勾选「C++ CMake 工具」（位于 单个组件 -> 编译工具，或「使用 C++ 的桌面开发」可选组件）。' -ForegroundColor Yellow
    } else {
        Write-Host "[OK] CMake       : $cmakeExe"
    }

    if (-not $ninjaExe) {
        $toolchainOk = $false
        Write-Host '[缺失] Ninja（ninja.exe）。' -ForegroundColor Red
        Write-Host '       请在 Visual Studio Installer 中勾选「C++ CMake 工具」以同时安装 Ninja。' -ForegroundColor Yellow
    } else {
        Write-Host "[OK] Ninja       : $ninjaExe"
    }

    if (-not $sdkVersion) {
        $toolchainOk = $false
        Write-Host '[缺失] Windows 10/11 SDK（Include / Lib 不完整）。' -ForegroundColor Red
        Write-Host '       请在 Visual Studio Installer 中勾选 Windows 10 SDK（10.0.19041 或更高）或 Windows 11 SDK。' -ForegroundColor Yellow
    } else {
        Write-Host "[OK] Windows SDK : $sdkVersion ($sdkRootFound)"
    }

    # 提示仍在运行的安装程序（只读检查，不阻塞通过的工具链）
    $setupProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -in @('setup', 'vs_installer', 'vsinstaller', 'VSIXInstaller') -or
        ($_.Path -and $_.Path -like '*Microsoft Visual Studio\Installer*setup.exe')
    })
    if ($setupProcs.Count -gt 0) {
        Write-Host "提示：检测到 $($setupProcs.Count) 个 setup 进程仍在运行，若构建异常请先确认 VS 安装已完成。" -ForegroundColor Yellow
    }

    # 检查 Flutter 依赖的 vswhere 要求是否满足（isComplete/isLaunchable 未完成时给出预警）
    $vswhereUsable = $false
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $usablePath = & $vswhere -latest -products * `
            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
            Microsoft.VisualStudio.Component.Windows10SDK Microsoft.VisualStudio.Component.VC.CMake.Project `
            -property installationPath 2>$null
        if ($usablePath) { $vswhereUsable = $true }
    }
    if (-not $vswhereUsable) {
        Write-Host '警告：vswhere 按完整组件条件尚未返回可用实例（VS 可能仍在安装中）。' -ForegroundColor Yellow
        Write-Host '      Flutter 工具会调用 vswhere 检查 MSVC/Windows SDK/CMake 组件注册状态，若随后报 "Unable to find suitable Visual Studio toolchain"，请等安装完成后重试。' -ForegroundColor Yellow
    }

    if (-not $toolchainOk) {
        Write-Host '工具链未就绪，已终止构建。详细安装说明见 client\tool\WINDOWS_BUILD.md。' -ForegroundColor Red
        exit 2
    }
}

# 2. libwebrtc 目录解析（环境变量透传或预热目录自动填充）
$resolvedLibwebrtc = Resolve-LibwebrtcDir -Explicit $LibwebrtcDir -FromEnv $env:FLUTTER_WEBRTC_LIBWEBRTC_DIR
if ($resolvedLibwebrtc) {
    $env:FLUTTER_WEBRTC_LIBWEBRTC_DIR = $resolvedLibwebrtc
    Write-Host "[OK] libwebrtc   : $resolvedLibwebrtc"
} else {
    Write-Host '提示：未设置 FLUTTER_WEBRTC_LIBWEBRTC_DIR，且未发现本地预热目录；CMake 将从 GitHub 下载 libwebrtc（国内网络可能较慢或失败）。' -ForegroundColor Yellow
    Write-Host '      可提前下载解压后设置 $env:FLUTTER_WEBRTC_LIBWEBRTC_DIR = "包含 include/lib 的目录"。详见 WINDOWS_BUILD.md。'
}

# 3. Flutter SDK 与标准构建
$flutterSdk = Resolve-FlutterSdk -Requested $FlutterRoot
if (-not $flutterSdk) {
    Write-Host '错误：未找到 Flutter SDK。请使用 -FlutterRoot "D:\Program Files\flutter" 或配置 PATH / FLUTTER_ROOT。' -ForegroundColor Red
    exit 3
}
$flutterBat = Join-Path $flutterSdk 'bin\flutter.bat'
Write-Host "      Flutter SDK: $flutterSdk"

Push-Location $clientRoot
try {
    if ($PubGet -or -not (Test-Path (Join-Path $clientRoot '.dart_tool\package_config.json'))) {
        Write-Host '[1/2] 运行 flutter pub get ...'
        & $flutterBat pub get
        if ($LASTEXITCODE -ne 0) {
            Write-Host "flutter pub get 失败（退出码 $LASTEXITCODE）。" -ForegroundColor Red
            exit $LASTEXITCODE
        }
    }

    Write-Host '[2/2] 运行 flutter build windows --release ...'
    & $flutterBat build windows --release @ExtraArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Host "构建失败（退出码 $LASTEXITCODE）。" -ForegroundColor Red
        exit $LASTEXITCODE
    }

    $releaseDir = Join-Path $clientRoot 'build\windows\x64\runner\Release'
    Write-Host "构建成功！产物目录：$releaseDir" -ForegroundColor Green
    Write-Host '发布时请整体分发该 Release 文件夹（含 bilin_chat.exe、libwebrtc.dll、flutter_webrtc_plugin.dll、flutter_windows.dll、data 等）。'
} finally {
    Pop-Location
}
