# push-to-github.ps1 - one-shot sync of this plugin folder to GitHub
#
# Run it from anywhere:
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<this dir>\push-to-github.ps1"
#
# It will:
#   1. git init (if needed) and set the "origin" remote
#   2. stage everything (.gitignore already excludes *.tgz and node_modules)
#   3. commit
#   4. rename the current branch to main
#   5. push
#
# After it finishes, open the repo Settings and set the DEFAULT BRANCH to main.
# A leftover "Branche" branch from the GitHub web UI will otherwise stay default
# and visitors will see an empty repo.

[CmdletBinding()]
param(
    [string]$Repo = 'https://github.com/wybzn/dsh-anti-curse.git',
    [string]$Branch = 'main',
    [string]$Message = 'fix: exact host matching, safe Request rebuild, log redaction; add LICENSE/.gitignore/register.mjs'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Output 'FAIL: git not found in PATH'
    exit 2
}

Write-Output "repo   : $here"
Write-Output "remote : $Repo"
Write-Output "branch : $Branch"

if (-not (Test-Path (Join-Path $here '.git'))) {
    git init | Out-Null
    Write-Output 'git    : initialized'
} else {
    Write-Output 'git    : already initialized'
}

$existing = git remote 2>$null
if ($existing -contains 'origin') {
    git remote set-url origin $Repo
} else {
    git remote add origin $Repo
}
Write-Output 'remote : origin set'

# make sure the tarball never enters the repo
if (Test-Path (Join-Path $here 'dsh-anti-curse-0.1.0.tgz')) {
    git rm --cached 'dsh-anti-curse-0.1.0.tgz' 2>$null | Out-Null
}

git add -A
$staged = git diff --cached --name-only
if (-not $staged) {
    Write-Output 'staged : nothing to commit'
} else {
    Write-Output 'staged :'
    $staged | ForEach-Object { "  $_" }
    git commit -m $Message | Out-Null
    Write-Output 'commit : done'
}

git branch -M $Branch
Write-Output 'push   : starting (a browser/auth prompt may appear)'
git push -u origin $Branch
if ($LASTEXITCODE -ne 0) {
    Write-Output 'FAIL: push rejected. Check credentials, or the remote may protect this branch.'
    exit 3
}

Write-Output ''
Write-Output 'DONE. Two manual steps left in the GitHub web UI:'
Write-Output '  1. Settings -> Branches -> Default branch: switch to "' + $Branch + '"'
Write-Output '  2. Delete the leftover "Branche" branch (it only holds a LICENSE)'
Write-Output ''
Write-Output 'Verify after that:'
Write-Output "  https://github.com/wybzn/dsh-anti-curse"
Write-Output "  https://raw.githubusercontent.com/wybzn/dsh-anti-curse/$Branch/index.js"
