# install-from-github.ps1 - install dsh-anti-curse straight from a GitHub repo address
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-from-github.ps1 -Repo wybzn/dsh-anti-curse
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-from-github.ps1 -Repo wybzn/dsh-anti-curse -Ref main -DryRun
#   powershell -NoProfile -ExecutionPolicy Bypass -File install-from-github.ps1 -Repo wybzn/dsh-anti-curse -Token ghp_xxx
#
# Why this exists:
#   `npm i github:owner/repo` needs https://github.com + codeload.github.com, which are
#   commonly reset on some networks. This script only needs https://api.github.com,
#   which is usually reachable even when git itself is not. It walks the repo tree via
#   the Contents API, downloads every file as base64 and writes it into the profile.
#
# Public repo: no token needed. Private repo: pass -Token.
#
# ASCII only on purpose (PowerShell 5.1 mis-parses non-BOM UTF-8 scripts).

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [string]$Ref = 'main',
    [string]$Token,
    [string]$PackageName = 'dsh-anti-curse',
    [string]$Profile,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Get-ApiHeaders {
    $h = @{
        'accept'     = 'application/vnd.github+json'
        'user-agent' = 'dsh-install-from-github'
    }
    if ($Token) { $h['authorization'] = "Bearer $Token" }
    return $h
}

function Invoke-GitHubApi {
    param([string]$Path)
    return Invoke-RestMethod -Uri "https://api.github.com$Path" -Headers (Get-ApiHeaders) -TimeoutSec 30
}

Write-Output "repo    : $Repo"
Write-Output "ref     : $Ref"

# --- resolve tree ---
$treeApi = "/repos/$Repo/git/trees/$Ref" + '?recursive=1'
try {
    $tree = Invoke-GitHubApi $treeApi
} catch {
    Write-Output "FAIL: cannot read repo tree ($Repo@$Ref): $($_.Exception.Message)"
    Write-Output 'Check the address format: owner/name (e.g. wybzn/dsh-anti-curse)'
    exit 2
}

$wanted = @('.js', '.mjs', '.cjs', '.json', '.yml', '.yaml', '.md', '.txt', '.ps1')
$blobs = @($tree.tree | Where-Object {
    $_.type -eq 'blob' -and
    ($wanted -contains [IO.Path]::GetExtension($_.path).ToLower()) -and
    $_.path -notmatch '^(node_modules|\.git)/' -and
    $_.path -notmatch '\.tgz$'
})

if ($blobs.Count -eq 0) {
    Write-Output 'FAIL: repo tree has no installable files'
    exit 3
}

Write-Output "files   : $($blobs.Count)"

$homeDir = $env:USERPROFILE
if (-not $homeDir) { $homeDir = $env:HOME }

# Resolve the profile to install into. Never hardcode "web": a machine may run
# "desktop", "headless" or a custom profile, and installing into the wrong one
# means the plugin is simply never loaded.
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
    } catch { }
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
$destDir = Join-Path $profileDir "node_modules\$PackageName"

if ($DryRun) {
    Write-Output "[dry-run] would write into $destDir"
    $blobs | ForEach-Object { "  would fetch $($_.path)  ($($_.size) bytes)" }
    exit 0
}

if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }

# --- download every blob via Contents API (no git, no codeload) ---
$failed = 0
foreach ($b in $blobs) {
    $apiPath = "/repos/$Repo/contents/$($b.path)?ref=$Ref"
    try {
        $file = Invoke-GitHubApi $apiPath
        $bytes = [Convert]::FromBase64String($file.content)
        $outPath = Join-Path $destDir $b.path
        $outDir = Split-Path -Parent $outPath
        if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
        [IO.File]::WriteAllBytes($outPath, $bytes)
        Write-Output ("  ok   {0,-24} {1,6} bytes" -f $b.path, $bytes.Length)
    } catch {
        $failed++
        Write-Output ("  FAIL {0,-24} {1}" -f $b.path, $_.Exception.Message)
    }
}

if ($failed -gt 0) {
    Write-Output "FAIL: $failed file(s) could not be downloaded"
    exit 4
}

# --- register in the profile bundle list ---
$pkgPath = Join-Path $profileDir 'package.json'
$register = Join-Path $destDir 'register.mjs'
if ((Test-Path $pkgPath) -and (Test-Path $register)) {
    $state = & node $register $pkgPath --check
    if ($LASTEXITCODE -eq 0) {
        Write-Output 'bundle  : already registered'
    } else {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        Copy-Item $pkgPath "$pkgPath.bak-fromgh-$stamp" -Force
        Write-Output "backup  : $pkgPath.bak-fromgh-$stamp"
        & node $register $pkgPath | ForEach-Object { "bundle  : $_" }
        if ($LASTEXITCODE -ne 0) {
            Copy-Item "$pkgPath.bak-fromgh-$stamp" $pkgPath -Force
            Write-Output 'FAIL: registration failed, backup restored'
            exit 5
        }
    }
} else {
    Write-Output 'WARN: profile package.json or register.mjs missing, skipped registration'
}

# --- self test ---
$test = Join-Path $destDir 'test.mjs'
if (Test-Path $test) {
    Write-Output '--- self test ---'
    & node $test
    if ($LASTEXITCODE -ne 0) { Write-Output 'WARN: self test failed' }
}

Write-Output ''
Write-Output 'DONE. Restart dsh. Expected log line:'
Write-Output '  [anti-curse] active - drop[x-deepseek-harness-session-id] ua="dsh/0.2.1"'
