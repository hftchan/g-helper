# Pulls new seerge/g-helper commits into this fork, then rebuilds and relaunches the app.
# Runs from Task Scheduler ("GHelper Upstream Sync"). Log: %LOCALAPPDATA%\GHelperSync\sync.log
$ErrorActionPreference = 'Stop'

$repo    = Split-Path -Parent $PSScriptRoot
$app     = Join-Path $repo 'app'
$logDir  = Join-Path $env:LOCALAPPDATA 'GHelperSync'
$log     = Join-Path $logDir 'sync.log'
$dotnet  = Join-Path $env:USERPROFILE '.dotnet\dotnet.exe'
if (-not (Test-Path $dotnet)) { $dotnet = 'dotnet' }
$publish = Join-Path $app 'bin\x64\Release\net10.0-windows\win-x64\publish'

New-Item -ItemType Directory -Force $logDir | Out-Null
function Log($msg) { "$(Get-Date -Format 's') $msg" | Add-Content -Path $log -Encoding utf8 }

Set-Location $repo
try {
    git fetch upstream main --quiet
    if ($LASTEXITCODE -ne 0) { throw "git fetch failed" }

    $before = git rev-parse HEAD
    $branch = git branch --show-current

    # Move local main to upstream without touching the working tree
    if ($branch -eq 'main') {
        git merge --ff-only upstream/main --quiet
    } else {
        git fetch upstream main:main --quiet
    }
    if ($LASTEXITCODE -ne 0) { throw "could not fast-forward main to upstream/main" }

    # Rebase the feature branch on top of main; uncommitted edits are stashed and restored
    if ($branch -ne 'main') {
        git rebase --autostash main --quiet
        if ($LASTEXITCODE -ne 0) {
            git rebase --abort 2>$null
            throw "rebase onto main hit conflicts; aborted, fork left unchanged"
        }
    }

    # Mirror to your GitHub fork (origin) so it always carries the latest rebased work
    if (git remote get-url origin 2>$null) {
        git push origin main --quiet
        if ($LASTEXITCODE -ne 0) { Log "warning: push of main to origin failed" }
        if ($branch -ne 'main') {
            git push --force-with-lease origin $branch --quiet
            if ($LASTEXITCODE -ne 0) { Log "warning: push of $branch to origin failed" }
        }
    }

    $after = git rev-parse HEAD
    if ($before -eq $after) { Log "up to date ($($after.Substring(0,8)))"; exit 0 }
    Log "pulled $($before.Substring(0,8)) -> $($after.Substring(0,8)); rebuilding"

    $wasRunning = [bool](Get-Process GHelper -ErrorAction SilentlyContinue)
    Set-Location $app
    & $dotnet publish GHelper.csproj -p:PublishProfile=FolderProfile -v quiet
    if ($LASTEXITCODE -ne 0) { throw "publish failed (exit $LASTEXITCODE)" }
    Log "published $publish"

    # Stable install folder (the autostart task should point here)
    $install = Join-Path $env:LOCALAPPDATA 'Programs\GHelper'
    New-Item -ItemType Directory -Force $install | Out-Null

    if ($wasRunning) {
        Get-Process GHelper -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        for ($i = 0; $i -lt 25; $i++) {
            if (-not (Get-Process GHelper -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 200
        }
    }

    Copy-Item (Join-Path $publish 'GHelper.exe'), (Join-Path $publish 'GHelper.dll.config') $install -Force
    Log "installed to $install"

    if ($wasRunning) {
        Start-Process -FilePath (Join-Path $install 'GHelper.exe') -WorkingDirectory $install
        Log "relaunched GHelper from $install"
    }
}
catch {
    Log "ERROR: $($_.Exception.Message)"
    exit 1
}
