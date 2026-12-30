# [已弃用 / DEPRECATED] 本脚本为早期无 MSVC 环境下的临时 MinGW-w64 方案，已不再维护。
# 请改用标准 MSVC 构建脚本：client/tool/build_windows.ps1（详见 client/tool/WINDOWS_BUILD.md）。
# 注意：flutter_webrtc 预编译 libwebrtc 仅面向 MSVC ABI，MinGW 路线无法链接。
#
# Build the BilinChat Windows Release client with MinGW-w64 (no MSVC/Visual Studio required).
#
# Usage (from anywhere, usually client/):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\build_windows_mingw.ps1
#
# Optional parameters:
#   -FlutterRoot <dir>   Flutter SDK directory (contains bin\flutter.bat)
#   -MinGWRoot <dir>     MinGW-w64 directory (contains bin\gcc.exe, g++.exe, windres.exe)
#   -DriveLetter <X>     Drive letter for the temporary subst mapping (default: first free, preferring X:)
#   -PubGet              Force "flutter pub get" before building
#   -KeepSubstDrive      Keep the temporary subst drive after the build (debugging only)
#   -SkipVersionBump     Skip auto-incrementing client\pubspec.yaml before building
#
# The project path contains non-ASCII characters. Flutter's Dart AOT step fails to
# read app.dill through such paths, so the script temporarily maps a free drive
# letter to client/ with subst and ALWAYS removes it in finally (unless -KeepSubstDrive).

[CmdletBinding()]
param(
    [string]$FlutterRoot = '',
    [string]$MinGWRoot = '',
    [string]$DriveLetter = '',
    [switch]$PubGet,
    [switch]$KeepSubstDrive,
    [switch]$SkipVersionBump
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not (Test-Path (Join-Path $root 'windows\runner\Runner.rc'))) {
    throw "Cannot find windows\runner\Runner.rc under $root. Keep this script in client\tool\."
}

# Auto-increment the app version before building (same rule as build_windows.ps1).
if (-not $SkipVersionBump) {
    & (Join-Path $PSScriptRoot 'bump_version.ps1') -PubspecPath (Join-Path $root 'pubspec.yaml')
}

function Resolve-FlutterRoot {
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
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $dir = ([Environment]::ExpandEnvironmentVariables($cand.Trim().Trim('"'))) -replace '[\\/]+$', ''
        if ($dir -match '\\bin$' -and (Test-Path (Join-Path $dir 'flutter.bat'))) {
            $dir = Split-Path $dir -Parent
        }
        if (Test-Path (Join-Path $dir 'bin\flutter.bat')) {
            return (Resolve-Path $dir).Path
        }
    }
    throw 'Flutter SDK not found. Pass -FlutterRoot <dir containing bin\flutter.bat>.'
}

function Resolve-MinGWRoot {
    param([string]$Requested)
    $candidates = @()
    if ($Requested) { $candidates += $Requested }
    foreach ($tool in 'g++.exe', 'gcc.exe', 'windres.exe') {
        $cmd = Get-Command $tool -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source) { $candidates += (Split-Path $cmd.Source -Parent) }
    }
    $candidates += 'C:\Users\Zhu\AppData\Local\Nuitka\Nuitka\Cache\downloads\gcc\x86_64\14.2.0posix-19.1.1-12.0.0-msvcrt-r2\mingw64'
    if ($env:LOCALAPPDATA) {
        $nuitkaGcc = Join-Path $env:LOCALAPPDATA 'Nuitka\Nuitka\Cache\downloads\gcc\x86_64'
        if (Test-Path $nuitkaGcc) {
            Get-ChildItem $nuitkaGcc -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object { $candidates += (Join-Path $_.FullName 'mingw64') }
        }
    }
    foreach ($cand in $candidates) {
        if (-not $cand) { continue }
        $dir = ([Environment]::ExpandEnvironmentVariables($cand.Trim().Trim('"'))) -replace '[\\/]+$', ''
        if ($dir -match '\\bin$' -and (Test-Path (Join-Path $dir 'g++.exe'))) {
            $dir = Split-Path $dir -Parent
        }
        if ((Test-Path (Join-Path $dir 'bin\g++.exe')) -and
            (Test-Path (Join-Path $dir 'bin\gcc.exe')) -and
            (Test-Path (Join-Path $dir 'bin\windres.exe'))) {
            return (Resolve-Path $dir).Path
        }
    }
    throw 'MinGW-w64 (gcc/g++/windres) not found. Pass -MinGWRoot <dir containing bin\g++.exe>.'
}

function Test-DriveLetterInUse {
    param([string]$Letter)
    if (Get-PSDrive -Name $Letter -ErrorAction SilentlyContinue) { return $true }
    if (Test-Path -LiteralPath "${Letter}:\") { return $true }
    return $false
}

function Invoke-Compile {
    param(
        [string]$Compiler,
        [string[]]$Flags,
        [string]$Source,
        [string]$Output,
        [string]$Label
    )
    & $Compiler @Flags -c $Source -o $Output
    if ($LASTEXITCODE -ne 0) { throw "Compile failed: $Label" }
}

$flutterRoot = Resolve-FlutterRoot -Requested $FlutterRoot
$mingwRoot = Resolve-MinGWRoot -Requested $MinGWRoot
$flutterBat = Join-Path $flutterRoot 'bin\flutter.bat'
$mingwBin = Join-Path $mingwRoot 'bin'
$gcc = Join-Path $mingwBin 'gcc.exe'
$gxx = Join-Path $mingwBin 'g++.exe'
$windres = Join-Path $mingwBin 'windres.exe'
$substExe = Join-Path $env:SystemRoot 'System32\subst.exe'

$envKeys = @(
    'PATH', 'FLUTTER_ROOT', 'FLUTTER_EPHEMERAL_DIR', 'PROJECT_DIR', 'FLUTTER_TARGET',
    'DART_DEFINES', 'DART_OBFUSCATION', 'TRACK_WIDGET_CREATION', 'TREE_SHAKE_ICONS',
    'PACKAGE_CONFIG', 'FLUTTER_NATIVE_ASSETS'
)
$savedEnv = @{}
foreach ($key in $envKeys) {
    $savedEnv[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
}
$savedPf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)', 'Process')

$pushed = $false
$substCreated = $false
$letter = ''
$started = Get-Date

try {
    $env:PATH = "$(Join-Path $flutterRoot 'bin');$mingwBin;$($savedEnv['PATH'])"

    Write-Host "[0/5] Flutter: $flutterRoot"
    Write-Host "      MinGW:   $mingwRoot"

    $needsPub = [bool]$PubGet -or
        -not (Test-Path (Join-Path $root '.dart_tool\package_config.json')) -or
        -not (Test-Path (Join-Path $root 'windows\flutter\generated_plugin_registrant.cc'))
    if ($needsPub) {
        Write-Host '[1/5] flutter pub get'
        Push-Location $root
        $pushed = $true
        & $flutterBat pub get
        $code = $LASTEXITCODE
        Pop-Location
        $pushed = $false
        if ($code -ne 0) { throw "flutter pub get failed (exit $code)" }
    } else {
        Write-Host '[1/5] Dependencies already resolved (skip flutter pub get; pass -PubGet to refresh)'
    }

    Write-Host '[2/5] Preparing Flutter version defines and temporary drive'
    $versionRaw = (& $flutterBat --version --machine 2>$null) -join "`n"
    $jsonStart = $versionRaw.IndexOf('{')
    $jsonEnd = $versionRaw.LastIndexOf('}')
    if ($jsonStart -lt 0 -or $jsonEnd -le $jsonStart) {
        throw 'Unable to parse output of "flutter --version --machine".'
    }
    $ver = $versionRaw.Substring($jsonStart, $jsonEnd - $jsonStart + 1) | ConvertFrom-Json

    $buildName = '1.0.0'
    $buildNumber = '1'
    $pubspec = Join-Path $root 'pubspec.yaml'
    if (Test-Path $pubspec) {
        $versionLine = Select-String -Path $pubspec -Pattern '^version:\s*(.+?)\s*$' | Select-Object -First 1
        if ($versionLine) {
            $versionText = $versionLine.Matches[0].Groups[1].Value
            if ($versionText.Contains('+')) {
                $parts = $versionText.Split('+', 2)
                $buildName = $parts[0]
                $buildNumber = $parts[1]
            } else {
                $buildName = $versionText
            }
        }
    }
    $frameworkRev = [string]($ver.frameworkRevision)
    if ($frameworkRev.Length -gt 10) { $frameworkRev = $frameworkRev.Substring(0, 10) }
    $engineRev = [string]($ver.engineRevision)
    if ($engineRev.Length -gt 10) { $engineRev = $engineRev.Substring(0, 10) }
    $definePairs = [ordered]@{
        FLUTTER_BUILD_NAME       = $buildName
        FLUTTER_BUILD_NUMBER     = $buildNumber
        FLUTTER_VERSION          = [string]($ver.flutterVersion)
        FLUTTER_CHANNEL          = [string]($ver.channel)
        FLUTTER_GIT_URL          = [string]($ver.repositoryUrl)
        FLUTTER_FRAMEWORK_REVISION = $frameworkRev
        FLUTTER_ENGINE_REVISION  = $engineRev
        FLUTTER_DART_VERSION     = [string]($ver.dartSdkVersion)
    }
    $dartDefines = (($definePairs.GetEnumerator() | ForEach-Object {
        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($_.Key)=$($_.Value)"))
    }) -join ',')

    if ($DriveLetter) {
        $letter = $DriveLetter.Trim().TrimEnd(':').ToUpperInvariant()
        if ($letter -notmatch '^[A-Z]$') { throw "Invalid -DriveLetter '$DriveLetter'." }
        if (Test-DriveLetterInUse $letter) {
            throw "Drive letter ${letter}: is already in use. Omit -DriveLetter to auto-select a free one."
        }
    } else {
        foreach ($cand in @('X', 'Y', 'Z', 'W', 'V', 'U', 'T', 'S', 'R', 'Q', 'P', 'O', 'N', 'M', 'L', 'K', 'J', 'I', 'H', 'G', 'F', 'E')) {
            if (-not (Test-DriveLetterInUse $cand)) { $letter = $cand; break }
        }
        if (-not $letter) { throw 'No free drive letter found for the temporary subst mapping.' }
    }
    $drive = "${letter}:"
    & $substExe $drive $root | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path "${drive}\windows\runner\Runner.rc")) {
        throw "Failed to map ${drive} to $root with subst."
    }
    $substCreated = $true
    Write-Host "      ${drive} -> $root (will be removed on exit)"

    # Mock vswhere/VS directories so flutter assemble's toolchain check passes.
    # gcc/g++/windres below still do all real compiling and linking.
    $fake = Join-Path $env:TEMP 'opencode\fakevs'
    $vs = Join-Path $fake 'VS'
    $vcBin = Join-Path $vs 'VC\Tools\MSVC\14.40.33807\bin\Hostx64\x64'
    $installerDir = Join-Path $fake 'Microsoft Visual Studio\Installer'
    New-Item -ItemType Directory -Force -Path $installerDir, $vcBin, (Join-Path $vs 'VC\Auxiliary\Build') | Out-Null
    foreach ($f in 'cl.exe', 'lib.exe', 'link.exe') {
        Set-Content -Path (Join-Path $vcBin $f) -Value '' -Encoding ASCII
    }
    Set-Content -Path (Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat') -Value '@echo off' -Encoding ASCII
    $vsJson = '[{"installationPath":"' + ($vs -replace '\\', '\\') + '","installationVersion":"17.10.0","displayName":"Visual Studio Build Tools 2022","isComplete":true,"isLaunchable":true,"isRebootRequired":false,"isPrerelease":false,"catalog":{"productDisplayVersion":"17.10.0"}}]'
    Set-Content -Path (Join-Path $fake 'Microsoft Visual Studio\vswhere_stdout.txt') -Value $vsJson -Encoding ASCII
    $vswhereC = Join-Path $fake 'vswhere.c'
    $vswhereCode = @'
#include <stdio.h>
#include <string.h>
#include <windows.h>
int main(void) {
  char exe[MAX_PATH]; GetModuleFileNameA(NULL, exe, MAX_PATH);
  char *p = strrchr(exe, '\\'); if (p) *p = 0;
  char path[MAX_PATH]; snprintf(path, MAX_PATH, "%s\\..\\vswhere_stdout.txt", exe);
  FILE *f = fopen(path, "rb");
  if (f) { char buf[8192]; size_t n; while ((n = fread(buf, 1, sizeof buf, f)) > 0) fwrite(buf, 1, n, stdout); fclose(f); }
  return 0;
}
'@
    Set-Content -Path $vswhereC -Value $vswhereCode -Encoding ASCII
    $vswhereExe = Join-Path $installerDir 'vswhere.exe'
    & $gcc -O2 -o $vswhereExe $vswhereC
    if ($LASTEXITCODE -ne 0) { throw 'Failed to compile mock vswhere.exe.' }

    [Environment]::SetEnvironmentVariable('ProgramFiles(x86)', $fake, 'Process')
    [Environment]::SetEnvironmentVariable('FLUTTER_ROOT', $flutterRoot, 'Process')
    [Environment]::SetEnvironmentVariable('FLUTTER_EPHEMERAL_DIR', "${drive}\windows\flutter\ephemeral", 'Process')
    [Environment]::SetEnvironmentVariable('PROJECT_DIR', "${drive}\", 'Process')
    [Environment]::SetEnvironmentVariable('FLUTTER_TARGET', 'lib\main.dart', 'Process')
    [Environment]::SetEnvironmentVariable('DART_DEFINES', $dartDefines, 'Process')
    [Environment]::SetEnvironmentVariable('DART_OBFUSCATION', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('TRACK_WIDGET_CREATION', 'true', 'Process')
    [Environment]::SetEnvironmentVariable('TREE_SHAKE_ICONS', 'true', 'Process')
    [Environment]::SetEnvironmentVariable('PACKAGE_CONFIG', "${drive}\.dart_tool\package_config.json", 'Process')
    [Environment]::SetEnvironmentVariable('FLUTTER_NATIVE_ASSETS', $null, 'Process')

    Write-Host '[3/5] Generating Dart AOT snapshot and flutter_assets (tool_backend.bat)'
    Push-Location $root
    $pushed = $true
    & (Join-Path $flutterRoot 'packages\flutter_tools\bin\tool_backend.bat') windows-x64 Release
    $code = $LASTEXITCODE
    Pop-Location
    $pushed = $false
    if ($code -ne 0) { throw "tool_backend.bat failed (exit $code)" }
    foreach ($required in 'build\windows\app.so', 'build\flutter_assets\AssetManifest.bin') {
        if (-not (Test-Path (Join-Path $root $required))) {
            throw "tool_backend.bat did not produce $required"
        }
    }

    $sdk = Join-Path $flutterRoot 'bin\cache\artifacts\engine\windows-x64'
    $wrapper = Join-Path $sdk 'cpp_client_wrapper'
    $plugins = Join-Path $root 'windows\flutter\ephemeral\.plugin_symlinks'
    foreach ($p in @($sdk, $wrapper, $plugins)) {
        if (-not (Test-Path $p)) { throw "Missing required path: $p" }
    }
    $obj = Join-Path $root 'build\mingw_obj'
    New-Item -ItemType Directory -Force -Path $obj | Out-Null

    $verParts = [regex]::Match($buildName, '^(\d+)\.(\d+)\.(\d+)')
    if ($verParts.Success) {
        $versionMajor = $verParts.Groups[1].Value
        $versionMinor = $verParts.Groups[2].Value
        $versionPatch = $verParts.Groups[3].Value
    } else {
        $versionMajor = '0'
        $versionMinor = '0'
        $versionPatch = '0'
    }
    $versionBuild = if ($buildNumber -match '^\d+$') { $buildNumber } else { '0' }
    $versionString = '"' + $buildName + '+' + $buildNumber + '"'

    $rc = [IO.File]::ReadAllText((Join-Path $root 'windows\runner\Runner.rc'))
    $rc = $rc -replace '#include "winres\.h"', '#include <winresrc.h>'
    $rc = [regex]::Replace($rc, '(?s)#if defined\(FLUTTER_VERSION_MAJOR\).*?#define VERSION_AS_STRING "1\.0\.0"\r?\n#endif\r?\n', '')
    $rc = $rc -replace 'VERSION_AS_NUMBER', "$versionMajor,$versionMinor,$versionPatch,$versionBuild" -replace 'VERSION_AS_STRING', $versionString
    $rcPath = Join-Path $obj 'Runner_mingw.rc'
    [IO.File]::WriteAllText($rcPath, $rc, (New-Object System.Text.UTF8Encoding($false)))

    Write-Host '[4/5] Compiling MinGW runner, plugins and cpp_client_wrapper'
    & $windres -I (Join-Path $root 'windows\runner') -I (Join-Path $root 'windows\runner\resources') -i $rcPath -O coff -o (Join-Path $obj 'runner.res')
    if ($LASTEXITCODE -ne 0) { throw 'windres failed' }

    $includes = @(
        "-I$root\windows", "-I$root\windows\runner", "-I$root\windows\mingw_compat",
        "-I$sdk", "-I$wrapper\include", "-I$wrapper",
        "-I$plugins\flutter_secure_storage_windows\windows\include",
        "-I$plugins\screen_retriever_windows\windows\include", "-I$plugins\screen_retriever_windows\windows",
        "-I$plugins\window_manager\windows\include", "-I$plugins\window_manager\windows"
    )
    $defines = @(
        '-std=c++17', '-O2', '-DNDEBUG', '-DUNICODE', '-D_UNICODE', '-DBILINCHAT_MINGW_BUILD',
        "-DFLUTTER_VERSION=$versionString", "-DFLUTTER_VERSION_MAJOR=$versionMajor",
        "-DFLUTTER_VERSION_MINOR=$versionMinor", "-DFLUTTER_VERSION_PATCH=$versionPatch",
        "-DFLUTTER_VERSION_BUILD=$versionBuild", '-DNOMINMAX'
    )
    $compatFlags = @('-fpermissive', '-include', 'locale', '-include', 'cmath', '-include', "$root\windows\mingw_compat\flutter_ostream_compat.h")
    $coreFlags = @('-DWIN32_LEAN_AND_MEAN') + $defines + $includes
    $utilsFlags = $compatFlags + $defines + $includes
    $pluginFlags = @('-DFLUTTER_PLUGIN_IMPL') + $compatFlags + $defines + $includes

    $coreUnits = @(
        @('main.o', "$root\windows\runner\main.cpp"),
        @('flutter_window.o', "$root\windows\runner\flutter_window.cpp"),
        @('win32_window.o', "$root\windows\runner\win32_window.cpp"),
        @('native_integration.o', "$root\windows\runner\native_integration.cpp"),
        @('core_implementations.o', "$wrapper\core_implementations.cc"),
        @('standard_codec.o', "$wrapper\standard_codec.cc"),
        @('flutter_engine.o', "$wrapper\flutter_engine.cc"),
        @('flutter_view_controller.o', "$wrapper\flutter_view_controller.cc"),
        @('plugin_registrar.o', "$wrapper\plugin_registrar.cc")
    )
    $pluginUnits = @(
        @('secure_storage_shim.o', "$root\windows\runner\secure_storage_shim.cpp"),
        @('generated_plugin_registrant.o', "$root\windows\flutter\generated_plugin_registrant.cc"),
        @('screen_retriever_windows_plugin.o', "$plugins\screen_retriever_windows\windows\screen_retriever_windows_plugin.cpp"),
        @('screen_retriever_windows_plugin_c_api.o', "$plugins\screen_retriever_windows\windows\screen_retriever_windows_plugin_c_api.cpp"),
        @('window_manager.o', "$plugins\window_manager\windows\window_manager.cpp"),
        @('window_manager_plugin.o', "$plugins\window_manager\windows\window_manager_plugin.cpp")
    )
    foreach ($u in $coreUnits) {
        Invoke-Compile -Compiler $gxx -Flags $coreFlags -Source $u[1] -Output (Join-Path $obj $u[0]) -Label $u[0]
    }
    Invoke-Compile -Compiler $gxx -Flags $utilsFlags -Source (Join-Path $root 'windows\runner\utils.cpp') -Output (Join-Path $obj 'utils.o') -Label 'utils.o'
    foreach ($u in $pluginUnits) {
        Invoke-Compile -Compiler $gxx -Flags $pluginFlags -Source $u[1] -Output (Join-Path $obj $u[0]) -Label $u[0]
    }

    Write-Host '[5/5] Linking and packaging Release output'
    $objs = @(
        'main.o', 'flutter_window.o', 'win32_window.o', 'utils.o', 'native_integration.o', 'secure_storage_shim.o',
        'generated_plugin_registrant.o', 'core_implementations.o', 'standard_codec.o', 'flutter_engine.o',
        'flutter_view_controller.o', 'plugin_registrar.o', 'screen_retriever_windows_plugin.o',
        'screen_retriever_windows_plugin_c_api.o', 'window_manager.o', 'window_manager_plugin.o'
    ) | ForEach-Object { Join-Path $obj $_ }
    $objs += Join-Path $obj 'runner.res'
    $libs = @(
        '-ldwmapi', '-lwinmm', '-lshell32', '-luser32', '-lgdi32', '-lole32', '-loleaut32', '-luuid',
        '-ladvapi32', '-lcomctl32', '-lshlwapi', '-lversion', '-lshcore', '-ldwrite', '-luxtheme', '-lpropsys',
        '-lruntimeobject', '-lcrypt32', '-lws2_32'
    )
    $release = Join-Path $root 'build\windows\x64\runner\Release'
    $releaseData = Join-Path $release 'data'
    New-Item -ItemType Directory -Force -Path $releaseData | Out-Null
    $exePath = Join-Path $release 'bilin_chat.exe'
    & $gxx -municode -mwindows -static -static-libgcc -static-libstdc++ '-Wl,-s' -o $exePath @objs (Join-Path $sdk 'flutter_windows.dll.lib') @libs
    if ($LASTEXITCODE -ne 0) { throw 'Linking failed' }

    $engineRelease = Join-Path $flutterRoot 'bin\cache\artifacts\engine\windows-x64-release'
    Copy-Item -Force (Join-Path $engineRelease 'flutter_windows.dll') (Join-Path $release 'flutter_windows.dll')
    Copy-Item -Force (Join-Path $sdk 'icudtl.dat') (Join-Path $releaseData 'icudtl.dat')
    Copy-Item -Force (Join-Path $root 'build\windows\app.so') (Join-Path $releaseData 'app.so')
    $releaseAssets = Join-Path $releaseData 'flutter_assets'
    if (Test-Path $releaseAssets) { Remove-Item -Recurse -Force $releaseAssets }
    Copy-Item -Recurse -Force (Join-Path $root 'build\flutter_assets') $releaseAssets

    foreach ($rel in @('bilin_chat.exe', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat', 'data\flutter_assets\AssetManifest.bin')) {
        if (-not (Test-Path (Join-Path $release $rel))) { throw "Missing release artifact: $rel" }
    }
    $builtAppSo = Get-Item (Join-Path $root 'build\windows\app.so')
    $packagedAppSo = Get-Item (Join-Path $releaseData 'app.so')
    if ($builtAppSo.Length -ne $packagedAppSo.Length) {
        throw 'Packaged data\app.so does not match build\windows\app.so'
    }
    $exe = Get-Item $exePath
    $elapsed = (Get-Date) - $started
    Write-Host ('Build OK: {0} ({1:N0} bytes, {2:mm\:ss})' -f $exe.FullName, $exe.Length, $elapsed)
} finally {
    if ($pushed) { Pop-Location }
    if ($substCreated -and -not $KeepSubstDrive) {
        & $substExe "${letter}:" /D | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning "Failed to remove temporary drive ${letter}:." }
    } elseif ($substCreated -and $KeepSubstDrive) {
        Write-Warning "Temporary drive ${letter}: kept (-KeepSubstDrive). Remove it with: subst ${letter}: /D"
    }
    foreach ($key in $envKeys) {
        [Environment]::SetEnvironmentVariable($key, $savedEnv[$key], 'Process')
    }
    [Environment]::SetEnvironmentVariable('ProgramFiles(x86)', $savedPf86, 'Process')
}
