# start.ps1 - start a lab stack.
# Usage: .\scripts\start.ps1 [core|ti|misp|sync|full|leak|wazuh|seaweed]
#   core   Elasticsearch, Kibana, MongoDB, SeaweedFS (as `minio`), Redis, NiFi, collectors, alerter
#   ti     core + OpenCTI (worker, RabbitMQ)
#   misp   core + MISP (MariaDB, Valkey) and the MISP publisher
#   sync   core + OpenCTI + MISP + the MISP->OpenCTI connector (both heavy stacks)
#   full   core + OpenCTI + the processing pipeline + the OpenCTI connector
#   leak   full + the LeakRadar collector and approval watcher
#   wazuh  Wazuh indexer, manager, dashboard (stops OpenCTI and MISP first to free RAM)
#   seaweed run the isolated D5 SeaweedFS S3 compatibility smoke test
#
# The files of each stack are defined once, in scripts\stack-files.ps1. Every stack
# that has an object store uses SeaweedFS (compose/docker-compose.seaweed-store.yml).
#
# NOTE: this project stacks compose files. Running `docker compose up -d` with
# no -f arguments starts ONLY the base file, and every service defined in an
# override is then reported as an "orphan". Do NOT pass --remove-orphans in
# that state: it would delete OpenCTI, RabbitMQ, MISP, the pipeline and the
# connector. Use this script instead, which always passes the right files.
# On a 16 GB host, run core plus ONE heavy stack at a time. `sync` is the
# exception: it needs MISP and OpenCTI together, so stop Wazuh before it.
param([string]$Stack = "core", [switch]$NoBuild)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }
. (Join-Path $PSScriptRoot "stack-files.ps1")

if ($Stack -eq "wazuh" -or $Stack -eq "soc") {
  & (Join-Path $root "scripts\wazuh_up.ps1")
  exit $LASTEXITCODE
}
if ($Stack -eq "seaweed") { & (Join-Path $root "scripts\seaweed_smoke.ps1"); exit $LASTEXITCODE }

try { $list = Get-StackFiles $Stack } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
$files = ConvertTo-ComposeArgs $list

$others = switch ($Stack) {
  "ti"   { '^(osint-lab-misp-core-1|wazuh-lab-)' }
  "misp" { '^(osint-lab-opencti-1|wazuh-lab-)' }
  "sync" { '^wazuh-lab-' }
  "full" { '^(osint-lab-misp-core-1|wazuh-lab-)' }
  "leak" { '^(osint-lab-misp-core-1|wazuh-lab-)' }
  default { $null }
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
$buildProfiles = @("ti", "sync", "full", "leak")
if (-not $NoBuild -and $buildProfiles -contains $Stack) {
  # geography-sync runs the reporting image, which only the leak stack builds
  if (($list -contains "compose/docker-compose.geography.yml") -and ($list -notcontains "compose/docker-compose.reporting.yml")) {
    docker image inspect osint-reporting:local *> $null
    if ($LASTEXITCODE -ne 0) {
      Write-Host "Building osint-reporting:local (used by geography-sync)..." -ForegroundColor Cyan
      docker build -t osint-reporting:local -f reporting/Dockerfile .
      if ($LASTEXITCODE -ne 0) { Write-Host "Build failed - not starting." -ForegroundColor Red; exit 1 }
    }
  }
  Write-Host "Building images (cached when nothing changed)..." -ForegroundColor Cyan
  docker compose @files build
  if ($LASTEXITCODE -ne 0) { Write-Host "Build failed - not starting." -ForegroundColor Red; exit 1 }
}

Write-Host "Starting: $Stack" -ForegroundColor Cyan
docker compose @files up -d
if ($LASTEXITCODE -ne 0) { Write-Host "docker compose up failed." -ForegroundColor Red; exit $LASTEXITCODE }
Write-Host "`nRun .\scripts\healthcheck.ps1 to check status." -ForegroundColor Cyan
