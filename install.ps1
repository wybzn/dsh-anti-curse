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
param(
    [switch]$DryRun,
    [string]$Profile
)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$homeDir = $env:USERPROFILE
if (-not $homeDir) { $homeDir = $env:HOME }
if (-not $homeDir) { throw 'cannot resolve home directory' }

# --- resolve which profile to install into ---------------------------------
# Never hardcode "web": a machine may run "desktop", "headless", or a custom one.
function Resolve-ProfileDir {
    param([string]$Explicit, [string]$HomeRoot)
    $root = Join-Path $HomeRoot '.dsh\profiles'
    if (-not (Test-Path $root)) { return $null }

    if ($Explicit) {
        $d = Join-Path $root $Explicit
        if (Test-Path (Join-Path $d 'package.json')) {
            return [pscustomobject]@{ Dir = $d; Name = $Explicit; Why = 'explicit -Profile' }
        }
        return $null
    }

    # 1) a running dsh process that names its profile on the command line
    try {
        $procs = Get-CimInstance Win32_Process -Filter "name='node.exe'" -ErrorAction Stop
        foreach ($p in $procs) {
            if ($p.CommandLine -and $p.CommandLine -match '--profile[= ]([\w.\-]+)') {
                $name = $Matches[1]
                $d = Join-Path $root $name
                if (Test-Path (Join-Path $d 'package.json')) {
                    return [pscustomobject]@{ Dir = $d; Name = $name; Why = "running process --profile $name" }
                }
            }
        }
    } catch {
        # CIM unavailable: fall through
    }

    # 2) newest package.json wins (the active profile keeps getting written)
    $cands = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'package.json') } |
        ForEach-Object {
            [pscustomobject]@{
                Name  = $_.Name
                Dir   = $_.FullName
                MTime = (Get-Item (Join-Path $_.FullName 'package.json')).LastWriteTime
            }
        } | Sort-Object MTime -Descending

    if ($cands -and $cands.Count -gt 0) {
        return [pscustomobject]@{ Dir = $cands[0].Dir; Name = $cands[0].Name; Why = 'newest package.json (no --profile found)' }
    }
    return $null
}

Write-Output "---- candidate profiles ----"
$profRoot = Join-Path $homeDir '.dsh\profiles'
if (Test-Path $profRoot) {
    Get-ChildItem $profRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Join-Path $_.FullName 'package.json'
        $mt = if (Test-Path $p) { (Get-Item $p).LastWriteTime.ToString('yyyy-MM-dd HH:mm') } else { '-' }
        Write-Output ("  {0,-12} package.json={1,-5} mtime={2}" -f $_.Name, (Test-Path $p), $mt)
    }
}

$resolved = Resolve-ProfileDir -Explicit $Profile -HomeRoot $homeDir
if (-not $resolved) {
    Write-Output 'FAIL: cannot determine which profile to install into.'
    Write-Output '      Pass it explicitly, e.g.  -Profile desktop'
    exit 2
}
Write-Output ("selected: {0}  ({1})" -f $resolved.Name, $resolved.Why)

$profileDir = $resolved.Dir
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
# Delegate to register.mjs for a minimal edit. Do NOT go back to
# ConvertFrom-Json / ConvertTo-Json here: PowerShell 5.1 escapes non-ASCII
# into \uXXXX and rewrites the whole file, which can corrupt a profile that
# contains CJK paths such as file:D:/<cjk>/...
$register = Join-Path $here 'register.mjs'
if (-not (Test-Path $register)) { Write-Output "FAIL: register.mjs not found"; exit 6 }

if ($DryRun) {
    & node $register $pkgPath --check | ForEach-Object { "[dry-run] $_" }
} else {
    $state = & node $register $pkgPath --check
    if ($LASTEXITCODE -eq 0) {
        Write-Output "bundle  : already registered"
    } else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        Copy-Item $pkgPath "$pkgPath.bak-anti-curse-$stamp" -Force
        Write-Output "backup  : $pkgPath.bak-anti-curse-$stamp"
        & node $register $pkgPath | ForEach-Object { "bundle  : $_" }
        if ($LASTEXITCODE -ne 0) {
            Write-Output "FAIL: registration failed, restoring backup"
            Copy-Item "$pkgPath.bak-anti-curse-$stamp" $pkgPath -Force
            exit 7
        }
    }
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
