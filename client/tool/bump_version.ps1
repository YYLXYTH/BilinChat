#Requires -Version 5.1
<#
.SYNOPSIS
    Increments the Flutter application version in pubspec.yaml before a build.

.DESCRIPTION
    Reads the top-level `version: X.Y.Z+N` line from pubspec.yaml and:
      * increments the patch number (X.Y.Z+1 -> X.Y.(Z+1));
      * when the patch is 9 (next would be 10), increments the minor number
        and resets the patch to 0 (X.Y.9+N -> X.(Y+1).0+(N+1));
      * always increments the build number +N by 1 so Android versionCode grows.

    Only the version line is modified. Line endings, trailing comments and the
    presence/absence of a UTF-8 BOM are preserved. The file is read/written as
    UTF-8 without altering the rest of pubspec.yaml.

.PARAMETER PubspecPath
    Path to pubspec.yaml. Defaults to ..\pubspec.yaml relative to this script.

.PARAMETER DryRun
    Compute and print the new version without writing pubspec.yaml.
#>
[CmdletBinding()]
param(
    [string]$PubspecPath = '',
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $PubspecPath) {
    $PubspecPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'pubspec.yaml'
}
if (-not (Test-Path -LiteralPath $PubspecPath -PathType Leaf)) {
    throw "pubspec.yaml not found: $PubspecPath"
}
$fullPath = (Resolve-Path -LiteralPath $PubspecPath).Path

$bytes = [System.IO.File]::ReadAllBytes($fullPath)
$hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
$offset = 0
if ($hasBom) { $offset = 3 }
$utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
try {
    $text = $utf8Strict.GetString($bytes, $offset, $bytes.Length - $offset)
} catch {
    throw "pubspec.yaml is not valid UTF-8: $fullPath"
}

$pattern = '(?m)^(version:[ \t]*)([0-9]+\.[0-9]+\.[0-9]+\+[0-9]+)([ \t]*(?:#[^\r\n]*)?)(\r?)$'
$found = [regex]::Matches($text, $pattern)
if ($found.Count -eq 0) {
    throw "No top-level 'version: X.Y.Z+N' line found in $fullPath"
}
if ($found.Count -gt 1) {
    throw "Multiple top-level 'version:' lines found in $fullPath"
}
$match = $found[0]
$oldVersion = $match.Groups[2].Value

$versionPattern = '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\+([0-9]+)$'
$vm = [regex]::Match($oldVersion, $versionPattern)
if (-not $vm.Success) {
    throw "Invalid version format '$oldVersion' in $fullPath (expected X.Y.Z+N without leading zeros)"
}

$major = [long]$vm.Groups[1].Value
$minor = [long]$vm.Groups[2].Value
$patch = [long]$vm.Groups[3].Value
$build = [long]$vm.Groups[4].Value

if ($patch -ge 9) {
    $minor += 1
    $patch = 0
} else {
    $patch += 1
}
$build += 1

$newVersion = '{0}.{1}.{2}+{3}' -f $major, $minor, $patch, $build

if ($DryRun) {
    Write-Host ("[DryRun] Version bump: {0} -> {1} ({2})" -f $oldVersion, $newVersion, $fullPath)
    return
}

$newText = $text.Substring(0, $match.Index) +
    $match.Groups[1].Value + $newVersion + $match.Groups[3].Value + $match.Groups[4].Value +
    $text.Substring($match.Index + $match.Length)

$outEncoding = [System.Text.UTF8Encoding]::new($hasBom)
[System.IO.File]::WriteAllText($fullPath, $newText, $outEncoding)

Write-Host ("Version bump: {0} -> {1} ({2})" -f $oldVersion, $newVersion, $fullPath)
