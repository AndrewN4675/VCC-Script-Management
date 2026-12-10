<#
.SYNOPSIS
  Backs up (or restores) everything the app stores on the host computer.

.DESCRIPTION
  A backup is a dated folder containing:
    data\            the SQLite files: auth.db (accounts) and actor.db (actors)
    mongo.archive.gz the scripts, versions, requests and artifacts (MongoDB)
    info.txt         what was saved, with sizes and checksums

  The app must be running (start it with .\start-host.ps1). Backups contain
  password hashes, so keep them somewhere private. A copy on the same disk does
  not survive a disk failure: point -Destination at a USB drive or network share.

.EXAMPLE
  .\backup-host.ps1
  Saves to .\backups\<date>_<time> and keeps the newest 14.

.EXAMPLE
  .\backup-host.ps1 -Destination E:\vcc-backups -Keep 30

.EXAMPLE
  .\backup-host.ps1 -Restore .\backups\2026-12-01_020000
  Replaces ALL current accounts and scripts with that backup. A safety backup of
  the current state is saved first.
#>
param(
  # Where backup folders go (default: .\backups next to this script)
  [string]$Destination,
  # How many dated backups to keep; older ones are deleted
  [int]$Keep = 14,
  # Restore from this backup folder instead of making a backup
  [string]$Restore,
  # With -Restore: don't ask for confirmation
  [switch]$Force
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$envFile = Join-Path $repoRoot '.env'
$composeFile = Join-Path $repoRoot 'Docker\docker-compose.yml'
# --env-file matters: Compose otherwise looks for .env next to the compose file (Docker\), not here.
$compose = @('compose', '--env-file', $envFile, '-f', $composeFile)
if (-not $Destination) { $Destination = Join-Path $repoRoot 'backups' }
if ($Keep -lt 1) { throw '-Keep must be at least 1.' }

$stampPattern = '^\d{4}-\d{2}-\d{2}_\d{6}$'
# The app always uses this MongoDB database.
$mongoDb = 'vccwebsite'
$mongoArchive = '/tmp/vcc-backup.archive'
# Credentials come from the MongoDB container's own environment, so they never pass through this script.
$mongoAuth = '-u $MONGO_INITDB_ROOT_USERNAME -p $MONGO_INITDB_ROOT_PASSWORD --authenticationDatabase admin'

# --- helpers -----------------------------------------------------------------

function Test-DockerRunning {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    & docker info *> $null
    return ($LASTEXITCODE -eq 0)
  } catch {
    return $false
  } finally {
    $ErrorActionPreference = $old
  }
}

# Docker prints progress on stderr, which Windows PowerShell turns into errors
# when output is redirected. Judge success by the exit code instead.
function Invoke-Docker {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & docker @args } finally { $ErrorActionPreference = $old }
}

function Assert-Docker([string]$what) {
  if ($LASTEXITCODE -ne 0) { throw "$what failed (see the messages above)." }
}

function Assert-AppRunning {
  if (-not (Test-DockerRunning)) {
    throw "Docker isn't running (or isn't installed). Start Docker Desktop, then run this again."
  }
  $running = @(Invoke-Docker @compose ps --status running --services)
  if (($running -notcontains 'backend') -or ($running -notcontains 'mongodb')) {
    throw 'The app is not running, so there is nothing to back up. Start it with .\start-host.ps1 first.'
  }
}

function Get-DataFiles([string]$dir) {
  return @(Get-ChildItem -Path $dir -Recurse -File | Sort-Object FullName)
}

# Copies /app/data out of the backend container twice and compares the copies,
# so a file that was being written during the first copy is noticed and retried.
function Copy-DataConsistently([string]$into) {
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    $a = Join-Path $into 'data'
    $b = Join-Path $into 'check'
    foreach ($d in @($a, $b)) { if (Test-Path $d) { Remove-Item $d -Recurse -Force } }
    Invoke-Docker @compose cp 'backend:/app/data' $a
    Assert-Docker 'Copying the data files'
    Invoke-Docker @compose cp 'backend:/app/data' $b
    Assert-Docker 'Copying the data files'

    $same = $true
    $filesA = Get-DataFiles $a
    $filesB = Get-DataFiles $b
    if ($filesA.Count -ne $filesB.Count) { $same = $false }
    else {
      for ($i = 0; $i -lt $filesA.Count; $i++) {
        if ((Get-FileHash $filesA[$i].FullName).Hash -ne (Get-FileHash $filesB[$i].FullName).Hash) { $same = $false }
      }
    }
    Remove-Item $b -Recurse -Force
    if ($same) { return }
    Start-Sleep -Seconds 2
  }
  throw 'The data files kept changing while they were being copied. Try again in a moment.'
}

function Backup-App([string]$root, [string]$name) {
  Assert-AppRunning
  if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root | Out-Null }
  $final = Join-Path $root $name
  $partial = "$final.partial"
  if (Test-Path $partial) { Remove-Item $partial -Recurse -Force }
  New-Item -ItemType Directory -Path $partial | Out-Null

  try {
    Write-Host 'Copying accounts and actors...'
    Copy-DataConsistently $partial
    $authDb = Join-Path $partial 'data\auth.db'
    if (-not (Test-Path $authDb) -or (Get-Item $authDb).Length -eq 0) { throw 'auth.db was not copied out of the container.' }

    Write-Host 'Dumping scripts from MongoDB...'
    Invoke-Docker @compose exec -T mongodb sh -c "mongodump --quiet --db=$mongoDb --archive=$mongoArchive --gzip $mongoAuth"
    Assert-Docker 'The MongoDB dump'
    $archive = Join-Path $partial 'mongo.archive.gz'
    Invoke-Docker @compose cp "mongodb:$mongoArchive" $archive
    Assert-Docker 'Copying the MongoDB dump'
    Invoke-Docker @compose exec -T mongodb rm -f $mongoArchive
    if (-not (Test-Path $archive) -or (Get-Item $archive).Length -eq 0) { throw 'The MongoDB dump is empty.' }

    $lines = @("Backup made $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') on $($env:COMPUTERNAME)", '')
    foreach ($f in (Get-ChildItem -Path $partial -Recurse -File | Sort-Object FullName)) {
      $rel = $f.FullName.Substring($partial.Length + 1)
      $lines += ('{0,-24} {1,10} bytes  sha256 {2}' -f $rel, $f.Length, (Get-FileHash $f.FullName).Hash)
    }
    [System.IO.File]::WriteAllLines((Join-Path $partial 'info.txt'), [string[]]$lines)
  } catch {
    # Never leave something that looks like a finished backup but isn't.
    if (Test-Path $partial) { Remove-Item $partial -Recurse -Force }
    throw
  }

  Rename-Item $partial $name
  return $final
}

# --- restore -----------------------------------------------------------------

if ($Restore) {
  $source = (Resolve-Path $Restore -ErrorAction Stop).Path
  foreach ($need in @('data\auth.db', 'mongo.archive.gz')) {
    if (-not (Test-Path (Join-Path $source $need))) { throw "$source is not a backup folder (missing $need)." }
  }
  Assert-AppRunning

  if (-not $Force) {
    Write-Host "This replaces ALL current accounts and scripts with the backup in:`n  $source" -ForegroundColor Yellow
    Write-Host 'A safety backup of the current state is saved first.'
    if ((Read-Host 'Type RESTORE to continue') -ne 'RESTORE') { throw 'Cancelled. Nothing was changed.' }
  }

  # Not named like a dated backup, so -Keep never deletes it.
  $safety = Backup-App $Destination ('before-restore_' + (Get-Date -Format 'yyyy-MM-dd_HHmmss'))
  Write-Host "Saved the current state to $safety"

  Write-Host 'Stopping the app...'
  Invoke-Docker @compose stop backend
  Assert-Docker 'Stopping the app'

  try {
    Write-Host 'Restoring accounts and actors...'
    Invoke-Docker @compose cp (Join-Path $source 'data\.') 'backend:/app/data'
    Assert-Docker 'Restoring the data files'

    Write-Host 'Restoring scripts into MongoDB...'
    Invoke-Docker @compose cp (Join-Path $source 'mongo.archive.gz') "mongodb:$mongoArchive"
    Assert-Docker 'Copying the dump into MongoDB'
    # Drop the whole database first, so collections created after the backup don't survive the restore.
    Invoke-Docker @compose exec -T mongodb sh -c "mongosh $mongoDb --quiet $mongoAuth --eval db.dropDatabase\(\)"
    Assert-Docker 'Clearing the current scripts'
    Invoke-Docker @compose exec -T mongodb sh -c "mongorestore --quiet --nsInclude=$mongoDb.* --archive=$mongoArchive --gzip $mongoAuth"
    Assert-Docker 'The MongoDB restore'
    Invoke-Docker @compose exec -T mongodb rm -f $mongoArchive
  } catch {
    # Start the app again anyway: restoring the safety backup needs it running.
    Write-Host 'Starting the app again...'
    Invoke-Docker @compose start backend
    throw "$($_.Exception.Message) The restore did not finish, so the data may be incomplete. Put back the previous state with: .\backup-host.ps1 -Restore `"$safety`""
  }

  Write-Host 'Starting the app...'
  Invoke-Docker @compose start backend
  Assert-Docker 'Starting the app'

  Write-Host ''
  Write-Host "Restored from $source" -ForegroundColor Green
  Write-Host "If that was a mistake, restore the safety backup: $safety"
  return
}

# --- backup ------------------------------------------------------------------

$name = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$made = Backup-App $Destination $name

# Delete the oldest dated backups beyond -Keep. Only folders named like one are
# touched, never the before-restore ones or anything else in the folder.
$old = @(Get-ChildItem -Path $Destination -Directory |
  Where-Object { $_.Name -match $stampPattern } |
  Sort-Object Name -Descending |
  Select-Object -Skip $Keep)
foreach ($dir in $old) {
  Remove-Item -LiteralPath $dir.FullName -Recurse -Force
  Write-Host "Removed old backup $($dir.Name)"
}

Write-Host ''
Write-Host "Backup saved to $made" -ForegroundColor Green
Get-Content (Join-Path $made 'info.txt') | Select-Object -Skip 2 | ForEach-Object { Write-Host "  $_" }
Write-Host ''
Write-Host 'A copy on this same disk will not survive a disk failure. Copy it somewhere else, or use -Destination.'
