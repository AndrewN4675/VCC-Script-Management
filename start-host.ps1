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
  .\start-host.ps1 -AppUrl http://VCC-DESKTOP:8080 -AdminName "Nathan Smith" -AdminEmail nathan@example.edu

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
  [switch]$NoBrowser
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
  $mongoVolume = Invoke-Docker volume ls -q --filter 'name=^vcc-script-management_mongo_data$'
  if (-not $mongoVolume) {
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
