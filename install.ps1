# install.ps1 - install dsh-anti-curse into the dsh web profile
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this dir>\install.ps1" [-DryRun]
#
# What it does:
#   1. copy the plugin into <dsh home>\profiles\web\node_modules\dsh-anti-curse
#   2. register "dsh-anti-curse" in <profile>\package.json -> dsh.profile.bundles
#   3. back up package.json first
#
# NOTE: the profile uses pnpm. Do not run `pnpm install` afterwards unless the
#       package is in dependencies - a plain install would prune the copied folder.
#       Re-running this script restores it.

[CmdletBinding()]
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$homeDir = $env:USERPROFILE
if (-not $homeDir) { $homeDir = $env:HOME }
if (-not $homeDir) { throw 'cannot resolve home directory' }

$profileDir = Join-Path $homeDir '.dsh\profiles\web'
$nmDir = Join-Path $profileDir 'node_modules'
$destDir = Join-Path $nmDir 'dsh-anti-curse'
$pkgPath = Join-Path $profileDir 'package.json'

Write-Output "source  : $here"
Write-Output "profile : $profileDir"

if (-not (Test-Path $pkgPath)) {
    Write-Output "FAIL: profile package.json not found at $pkgPath"
    exit 2
}

$files = @('index.js', 'package.json', 'cordis.patch.yml', 'README.md', 'test.mjs')
foreach ($f in $files) {
    if (-not (Test-Path (Join-Path $here $f))) {
        Write-Output "FAIL: missing source file $f"
        exit 3
    }
}

# --- copy plugin ---
if ($DryRun) {
    Write-Output "[dry-run] would copy to $destDir"
} else {
    if (-not (Test-Path $nmDir)) { New-Item -ItemType Directory -Force -Path $nmDir | Out-Null }
    if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $destDir | Out-Null
    foreach ($f in $files) { Copy-Item (Join-Path $here $f) (Join-Path $destDir $f) -Force }
    Write-Output "copied  : $destDir"
}

# --- register bundle ---
$raw = Get-Content $pkgPath -Raw -Encoding UTF8
$pkg = $raw | ConvertFrom-Json

if (-not $pkg.dsh) { Write-Output "FAIL: package.json has no 'dsh' section"; exit 4 }
if (-not $pkg.dsh.profile) { Write-Output "FAIL: package.json has no 'dsh.profile' section"; exit 5 }

$bundles = @($pkg.dsh.profile.bundles)
if ($bundles -contains 'dsh-anti-curse') {
    Write-Output "bundle  : already registered"
} elseif ($DryRun) {
    Write-Output "[dry-run] would append 'dsh-anti-curse' to dsh.profile.bundles"
} else {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    Copy-Item $pkgPath "$pkgPath.bak-anti-curse-$stamp" -Force
    Write-Output "backup  : $pkgPath.bak-anti-curse-$stamp"

    $pkg.dsh.profile.bundles = @($bundles + 'dsh-anti-curse')
    $json = $pkg | ConvertTo-Json -Depth 20
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($pkgPath, $json, $enc)
    Write-Output "bundle  : appended 'dsh-anti-curse'"
}

# --- offline self test ---
if (-not $DryRun) {
    Write-Output '--- self test ---'
    & node (Join-Path $destDir 'test.mjs')
    if ($LASTEXITCODE -ne 0) {
        Write-Output 'WARN: self test failed, plugin not verified'
    }
}

Write-Output ''
Write-Output 'Next: restart dsh. After restart the log should show:'
Write-Output '  [anti-curse] active - drop[x-deepseek-harness-session-id] ua="dsh/0.2.1"'
Write-Output ''
Write-Output 'Uninstall: delete node_modules\dsh-anti-curse and remove "dsh-anti-curse" from dsh.profile.bundles.'
