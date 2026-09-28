# start.ps1 - start a lab stack.
# Usage: .\scripts\start.ps1 [core|ti|misp|wazuh|seaweed]
#   core   Elasticsearch, Kibana, MongoDB, MinIO, Redis, NiFi, mock collector
#   ti     core + OpenCTI (worker, RabbitMQ)
#   misp   core + MISP (MariaDB, Valkey)
#   sync   core + OpenCTI + MISP + the MISP->OpenCTI connector (both heavy stacks)
#   wazuh  Wazuh indexer, manager, dashboard (stops OpenCTI and MISP first to free RAM)
#   seaweed run the isolated D5 SeaweedFS S3 compatibility smoke test
# On a 16 GB host, run core plus ONE heavy stack at a time. `sync` is the
# exception: it needs MISP and OpenCTI together, so stop Wazuh before it.
param([string]$Stack = "core")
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
  "seaweed" { & (Join-Path $root "scripts\seaweed_smoke.ps1"); exit $LASTEXITCODE }
  default { Write-Host "Unknown stack '$Stack' (use core|ti|misp|sync|wazuh)" -ForegroundColor Red; exit 1 }
}

if ($others) {
  $busy = @(docker ps --format "{{.Names}}" | Where-Object { $_ -match $others })
  if ($busy.Count -gt 0) {
    Write-Host "Note: another heavy stack is running ($($busy -join ', '))." -ForegroundColor Yellow
    Write-Host "      On 16 GB stop it first, for example: .\scripts\stop.ps1 misp" -ForegroundColor Yellow
  }
}

Write-Host "Starting: $Stack" -ForegroundColor Cyan
docker compose @files up -d
Write-Host "`nRun .\scripts\healthcheck.ps1 to check status." -ForegroundColor Cyan
