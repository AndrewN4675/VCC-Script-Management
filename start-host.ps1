<#
.SYNOPSIS
  Starts the VCC Script Management app on a shared "host" computer.

.DESCRIPTION
  Run this from the repository root on the host computer. It:
    - checks that Docker Desktop is running
    - creates .env with a random JWT_SECRET on the first run
    - saves the address people will use (-AppUrl), so set-password links point at it
    - opens the Windows Firewall port (only when run as Administrator)
    - builds and starts the app in the background; it restarts with Docker
    - optionally invites the first admin (-AdminName and -AdminEmail)

  Everyone else just opens the app's address in a web browser.

.EXAMPLE
  .\start-host.ps1 -AppUrl http://VCC-DESKTOP:8080 -AdminName "Admin Name" -AdminEmail admin@example.edu

.EXAMPLE
  .\start-host.ps1
  Restarts after an update. Settings in .env are kept.
#>
param(
  # Address other people type into their browser, e.g. http://VCC-DESKTOP:8080
  [string]$AppUrl,
  # Together, these create an admin invite and print a set-password link
  [string]$AdminName,
  [string]$AdminEmail,
  [switch]$NoBrowser,
  # Copy data from an older version's Docker project with this name (see "data from an older version")
  [string]$MigrateFrom,
  # Start empty even if data from an older version is found
  [switch]$NoMigrate
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$envFile = Join-Path $repoRoot '.env'
$composeFile = Join-Path $repoRoot 'Docker\docker-compose.yml'
# --env-file matters: Compose otherwise looks for .env next to the compose file (Docker\), not here.
$compose = @('compose', '--env-file', $envFile, '-f', $composeFile)

if ([bool]$AdminName -ne [bool]$AdminEmail) {
  throw 'Give both -AdminName and -AdminEmail, or neither.'
}
if ($MigrateFrom -and $NoMigrate) {
  throw 'Give -MigrateFrom or -NoMigrate, not both.'
}

# The project name decides what Docker calls the data volumes (<project>_mongo_data,
# <project>_actor_db); the compose file's container_name lines are fixed names that
# another copy of the app could already be using.
$project = 'vcc-script-management'
$containerNames = @()
foreach ($line in [System.IO.File]::ReadAllLines($composeFile)) {
  if ($line -match '^name:\s*(\S+)') { $project = $Matches[1] }
  if ($line -match '^\s*container_name:\s*(\S+)') { $containerNames += $Matches[1] }
}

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

# Docker Compose prints its progress on stderr, which Windows PowerShell turns
# into errors when output is redirected (to a log file, for example). Judge
# success by the exit code instead.
function Invoke-Docker {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & docker @args } finally { $ErrorActionPreference = $old }
}

function Test-Volume([string]$name) {
  return [bool](Invoke-Docker volume ls -q --filter "name=^$name$")
}

# Copies an older version's data volumes into this version's, after stopping and
# removing that version's containers. The old volumes are only read, never changed,
# so the older version's data stays available if anything goes wrong.
function Copy-OldData([string]$from) {
  $old = @(Invoke-Docker ps -aq --filter "label=com.docker.compose.project=$from")
  $old += @(Invoke-Docker ps -aq --filter "volume=${from}_mongo_data")
  $old = @($old | Where-Object { $_ } | Select-Object -Unique)
  if ($old.Count -gt 0) {
    Write-Host 'Stopping the older version...'
    Invoke-Docker stop @old | Out-Null
    Invoke-Docker rm @old | Out-Null
  }
  foreach ($kind in @('mongo_data', 'actor_db')) {
    $src = "${from}_$kind"
    $dst = "${project}_$kind"
    if (-not (Test-Volume $src)) { continue }
    Write-Host "Copying $src to $dst..."
    Invoke-Docker volume create --label "com.docker.compose.project=$project" --label "com.docker.compose.volume=$kind" $dst | Out-Null
    Invoke-Docker run --rm -v "${src}:/from:ro" -v "${dst}:/to" --entrypoint sh mongo:7 -c 'cp -a /from/. /to/'
    if ($LASTEXITCODE -ne 0) {
      Invoke-Docker volume rm $dst *> $null
      throw "Copying $src failed (see above). Nothing was lost: the older version's data is still in $src."
    }
  }
}

function New-Secret {
  $bytes = New-Object byte[] 32
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($bytes)
  $rng.Dispose()
  return (-join ($bytes | ForEach-Object { $_.ToString('x2') }))
}

function Read-EnvFile {
  if (Test-Path $envFile) { return [string[]][System.IO.File]::ReadAllLines($envFile) }
  return [string[]]@()
}

function Get-EnvValue([string]$key) {
  foreach ($line in (Read-EnvFile)) {
    if ($line -match "^\s*$key=(.*)$") { return $Matches[1].Trim() }
  }
  return ''
}

# Replaces KEY=... in .env (keeping comments and other lines), or appends it.
function Set-EnvValue([string]$key, [string]$value) {
  $lines = [System.Collections.Generic.List[string]](Read-EnvFile)
  $found = $false
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match "^\s*$key=") { $lines[$i] = "$key=$value"; $found = $true }
  }
  if (-not $found) { $lines.Add("$key=$value") }
  [System.IO.File]::WriteAllLines($envFile, $lines.ToArray())
}

# --- checks ------------------------------------------------------------------

if (-not (Test-DockerRunning)) {
  throw "Docker isn't running (or isn't installed). Start Docker Desktop, wait until it says it is running, then run this again."
}

# --- data from an older version ---------------------------------------------------
# Before October 2026 the compose file didn't fix the project name, so Docker named the
# data volumes after the folder the code was in (for example myfolder_mongo_data). This
# version always uses <project>_..., so on its first run, offer to copy older data across.
# This runs before .env is touched, so a refusal below changes nothing.

$migrated = $false
if (-not (Test-Volume "${project}_mongo_data") -and -not $NoMigrate) {
  $candidates = @(Invoke-Docker volume ls -q |
    Where-Object { $_ -match '_mongo_data$' -and $_ -ne "${project}_mongo_data" } |
    ForEach-Object { $_ -replace '_mongo_data$', '' })
  $from = ''
  if ($MigrateFrom) {
    if ($candidates -notcontains $MigrateFrom) { throw "There is no data volume named ${MigrateFrom}_mongo_data to copy from." }
    $from = $MigrateFrom
  } elseif ($candidates.Count -gt 0) {
    Write-Host ''
    Write-Host 'Found data from an older version of the app:' -ForegroundColor Yellow
    $candidates | ForEach-Object { Write-Host "  $_" }
    $hint = "Run again with -MigrateFrom <one of the names above> to copy it, or -NoMigrate to start empty."
    try {
      if ($candidates.Count -eq 1) {
        $answer = Read-Host "Copy '$($candidates[0])' into this version? The original is kept unchanged. [Y/n]"
        if ($answer -match '^\s*(y|yes)?\s*$') { $from = $candidates[0] }
      } else {
        $answer = (Read-Host 'Type the name to copy into this version, or press Enter to start empty').Trim()
        if ($answer) {
          if ($candidates -notcontains $answer) { throw "'$answer' is not one of the names listed. $hint" }
          $from = $answer
        }
      }
    } catch [System.Management.Automation.PSInvalidOperationException] {
      throw "Found data from an older version ($($candidates -join ', ')). $hint"
    }
    if (-not $from) { throw "Nothing was changed. $hint" }
  }
  if ($from) {
    Copy-OldData $from
    $migrated = $true
  }
}

# A container with one of this app's fixed names, but from another copy of the app,
# would stop it from starting.
# (All labels are read and the project picked out here: a format like {{.Label "x"}}
# would need inner quotes, which Windows PowerShell strips from native arguments.)
$existing = @(Invoke-Docker ps -a --format '{{.Names}}|{{.Labels}}')
if ($LASTEXITCODE -ne 0) { throw 'Could not list Docker containers (see above).' }
foreach ($row in $existing) {
  $name, $labels = "$row" -split '\|', 2
  $owner = ''
  if ($labels -match '(?:^|,)com\.docker\.compose\.project=([^,]*)') { $owner = $Matches[1] }
  if (($containerNames -contains $name) -and ($owner -ne $project)) {
    throw "A container named '$name' from another copy of the app (Docker project '$owner') is in the way. If you no longer need that copy, remove the container with: docker stop $name; docker rm $name   (its data stays in its volumes; to bring that data into this version instead, run this script with -MigrateFrom $owner)."
  }
}

# --- .env --------------------------------------------------------------------

if (-not (Test-Path $envFile)) {
  Copy-Item (Join-Path $repoRoot '.env.example') $envFile
  Write-Host 'Created .env'
}

if (-not (Get-EnvValue 'JWT_SECRET')) {
  Set-EnvValue 'JWT_SECRET' (New-Secret)
  Write-Host 'Generated a random JWT_SECRET'
}

# MongoDB only accepts its password on a fresh install, so only set one if its
# data volume doesn't exist yet. It is not reachable from the network anyway.
if (-not (Get-EnvValue 'MONGO_PASSWORD')) {
  if (-not (Test-Volume "${project}_mongo_data")) {
    Set-EnvValue 'MONGO_PASSWORD' (New-Secret)
    Write-Host 'Generated a random MONGO_PASSWORD'
  }
}

$port = Get-EnvValue 'PORT'
if (-not $port) { $port = '8080' }
if ($port -notmatch '^\d{1,5}$') { throw "PORT in .env must be a number, not '$port'." }

if ($AppUrl) {
  $AppUrl = $AppUrl.Trim().TrimEnd('/')
  if ($AppUrl -notmatch '^https?://[^/\s]+$') {
    throw "-AppUrl must look like http://VCC-DESKTOP:$port (no path), not '$AppUrl'."
  }
  Set-EnvValue 'APP_URL' $AppUrl
} elseif (-not (Get-EnvValue 'APP_URL')) {
  Set-EnvValue 'APP_URL' "http://$($env:COMPUTERNAME):$port"
  Write-Host "No -AppUrl given, so set-password links will use http://$($env:COMPUTERNAME):$port"
}
$publicUrl = Get-EnvValue 'APP_URL'
if ($publicUrl -match '//(localhost|127\.0\.0\.1)') {
  Write-Warning "APP_URL is $publicUrl, which other computers can't open. Re-run with -AppUrl http://<this computer's name or address>:$port"
}

# --- firewall ----------------------------------------------------------------

$ruleName = "VCC Script Management (TCP $port)"
$ruleExists = $false
try { $ruleExists = [bool](Get-NetFirewallRule -DisplayName $ruleName -ErrorAction Stop) } catch { }
if (-not $ruleExists) {
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($isAdmin) {
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow | Out-Null
    Write-Host "Opened Windows Firewall for port $port"
  } else {
    Write-Warning "Other computers can't connect until Windows Firewall allows port $port. Run this once in an Administrator PowerShell:"
    Write-Host "  New-NetFirewallRule -DisplayName '$ruleName' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow"
  }
}

# --- start -------------------------------------------------------------------

Write-Host 'Building and starting the app (the first run takes a few minutes)...'
Invoke-Docker @compose up -d --build mongodb backend
if ($LASTEXITCODE -ne 0) {
  throw 'docker compose failed. Scroll up for the reason. A "network" or "timeout" error usually goes away if you run this again.'
}

$localUrl = "http://localhost:$port"
$ready = $false
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
  try {
    if ((Invoke-WebRequest "$localUrl/api/health" -UseBasicParsing -TimeoutSec 3).StatusCode -eq 200) { $ready = $true; break }
  } catch { }
  Start-Sleep -Seconds 2
}
if (-not $ready) {
  throw "The app didn't answer at $localUrl within 2 minutes. See what it printed with: docker compose --env-file .env -f Docker\docker-compose.yml logs backend"
}

# Check the copied scripts are readable with the database login this version uses
# (the app keeps running without MongoDB, so a mismatch would otherwise go unnoticed).
if ($migrated) {
  $count = Invoke-Docker @compose exec -T mongodb sh -c 'mongosh vccwebsite --quiet -u $MONGO_INITDB_ROOT_USERNAME -p $MONGO_INITDB_ROOT_PASSWORD --authenticationDatabase admin --eval db.scripts.countDocuments\(\)'
  if ($LASTEXITCODE -eq 0 -and "$count".Trim() -match '^\d+$') {
    Write-Host "Copied the older version's data: $("$count".Trim()) scripts." -ForegroundColor Green
  } else {
    Write-Warning "The older version's data was copied, but this version can't sign in to its database. If the older version's .env set MONGO_USER or MONGO_PASSWORD, put the same lines in this .env and run this script again. The original data is untouched."
  }
}

# --- first admin -------------------------------------------------------------

if ($AdminEmail) {
  Write-Host ''
  Invoke-Docker @compose exec -T -e "ADMIN_NAME=$AdminName" -e "ADMIN_EMAIL=$AdminEmail" backend ./seed-admin
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Could not create the admin invite (see above). If $AdminEmail already has an account, an admin can reset it from the Users list."
  }
}

# --- summary -----------------------------------------------------------------

Write-Host ''
Write-Host 'The app is running.' -ForegroundColor Green
Write-Host "  On this computer: $localUrl"
Write-Host "  For everyone else: $publicUrl"
$addresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object { $_.IPAddress -notmatch '^(127|169\.254)\.' -and $_.InterfaceAlias -notmatch 'vEthernet|WSL|Loopback|Docker' } |
  ForEach-Object { "http://$($_.IPAddress):$port" })
if ($addresses.Count -gt 0) {
  Write-Host "  This computer's address(es): $($addresses -join ', ')"
}
Write-Host ''
Write-Host 'Before telling anyone: open the "For everyone else" address from ANOTHER computer on the network.'
Write-Host 'To stop the app (keeps all data): docker compose --env-file .env -f Docker\docker-compose.yml down'

if (-not $NoBrowser) { Start-Process $localUrl }
