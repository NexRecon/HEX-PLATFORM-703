# start.ps1 - start a lab stack.
# Usage: .\scripts\start.ps1 [core|ti|misp|wazuh|seaweed]
#   core   Elasticsearch, Kibana, MongoDB, MinIO, Redis, NiFi, mock collector
#   ti     core + OpenCTI (worker, RabbitMQ)
#   misp   core + MISP (MariaDB, Valkey)
#   sync   core + OpenCTI + MISP + the MISP->OpenCTI connector (both heavy stacks)
#   full   core + OpenCTI + the processing pipeline + the OpenCTI connector
#   leak   full + the LeakRadar collector and approval watcher
#
# NOTE: this project stacks compose files. Running `docker compose up -d` with
# no -f arguments starts ONLY the base file, and every service defined in an
# override is then reported as an "orphan". Do NOT pass --remove-orphans in
# that state: it would delete OpenCTI, RabbitMQ, MISP, the pipeline and the
# connector. Use this script instead, which always passes the right files.
#   wazuh  Wazuh indexer, manager, dashboard (stops OpenCTI and MISP first to free RAM)
#   seaweed run the isolated D5 SeaweedFS S3 compatibility smoke test
# On a 16 GB host, run core plus ONE heavy stack at a time. `sync` is the
# exception: it needs MISP and OpenCTI together, so stop Wazuh before it.
param([string]$Stack = "core", [switch]$NoBuild)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

if ($Stack -eq "wazuh" -or $Stack -eq "soc") {
  & (Join-Path $root "scripts\wazuh_up.ps1")
  exit $LASTEXITCODE
}

switch ($Stack) {
  "core" { $files = @("-f", "docker-compose.yml"); $others = $null }
  "ti"   { $files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml"); $others = '^(osint-lab-misp-core-1|wazuh-lab-)' }
  "misp" { $files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.misp.yml"); $others = '^(osint-lab-opencti-1|wazuh-lab-)' }
  "sync" { $files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml", "-f", "compose/docker-compose.misp.yml", "-f", "compose/docker-compose.sync.yml"); $others = '^wazuh-lab-' }
  "full" { $files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml", "-f", "compose/docker-compose.pipeline.yml", "-f", "compose/docker-compose.connector.yml"); $others = '^(osint-lab-misp-core-1|wazuh-lab-)' }
  "leak" { $files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml", "-f", "compose/docker-compose.pipeline.yml", "-f", "compose/docker-compose.connector.yml", "-f", "compose/docker-compose.leakradar.yml"); $others = '^(osint-lab-misp-core-1|wazuh-lab-)' }
  "seaweed" { & (Join-Path $root "scripts\seaweed_smoke.ps1"); exit $LASTEXITCODE }
  default { Write-Host "Unknown stack '$Stack' (use core|ti|misp|sync|full|leak|wazuh|seaweed)" -ForegroundColor Red; exit 1 }
}

# Keep the explicitly installed UI overlay on later full/leak starts.
if ($Stack -in @('full','leak') -and (Test-Path 'compose/docker-compose.geography.yml')) {
  if ((Get-Content .env -Raw) -notmatch '(?m)^OPENCTI_VERSION=6\.2\.18\s*$') { throw 'Rebase the geography overlay before changing OpenCTI version.' }
  if ($Stack -eq 'leak') { $files += @('-f','compose/docker-compose.reporting.yml') }
  $files += @('-f','compose/docker-compose.geography.yml')
}

if ($others) {
  $busy = @(docker ps --format "{{.Names}}" | Where-Object { $_ -match $others })
  if ($busy.Count -gt 0) {
    Write-Host "Note: another heavy stack is running ($($busy -join ', '))." -ForegroundColor Yellow
    Write-Host "      On 16 GB stop it first, for example: .\scripts\stop.ps1 misp" -ForegroundColor Yellow
  }
}

# The LeakRadar services need a token; without one the collector exits at once
# and the reason is buried in `docker compose logs`, which is a poor place to
# discover a missing setting.
if ($Stack -eq "leak") {
  $envText = Get-Content ".env" -Raw
  if ($envText -notmatch '(?m)^\s*LEAKRADAR_TOKEN\s*=\s*\S') {
    Write-Host "LEAKRADAR_TOKEN is missing from .env - the collector cannot start." -ForegroundColor Red
    Write-Host "Get the key from LeakRadar: Settings -> API Key, then add to .env:" -ForegroundColor Yellow
    Write-Host "    LEAKRADAR_TOKEN=<your key>" -ForegroundColor Yellow
    exit 1
  }
  if ($envText -match '(?m)^\s*LEAKRADAR_DRY_RUN\s*=\s*false') {
    Write-Host "LEAKRADAR_DRY_RUN=false - approved unlocks WILL spend points." -ForegroundColor Yellow
  } else {
    Write-Host "LEAKRADAR_DRY_RUN is on - no points will be spent." -ForegroundColor Green
  }
}

# --- why this builds by default ---------------------------------------
# pipeline/Dockerfile.service and the connector image COPY their source into
# the image. Editing a .py file on disk therefore changes NOTHING in a running
# container until the image is rebuilt -- `up -d` sees an unchanged compose
# definition, prints "Running", and keeps serving the old code. That failure is
# completely silent: the container is healthy, the logs are clean, and the fix
# you just made is simply not there.
# Docker's layer cache makes a no-op rebuild take a second or two, so building
# every time costs almost nothing and removes the trap. -NoBuild skips it.
$buildProfiles = @("full", "leak")
if (-not $NoBuild -and $buildProfiles -contains $Stack) {
  Write-Host "Building images (cached when nothing changed)..." -ForegroundColor Cyan
  docker compose @files build
  if ($LASTEXITCODE -ne 0) { Write-Host "Build failed - not starting." -ForegroundColor Red; exit 1 }
}

Write-Host "Starting: $Stack" -ForegroundColor Cyan
docker compose @files up -d
Write-Host "`nRun .\scripts\healthcheck.ps1 to check status." -ForegroundColor Cyan
