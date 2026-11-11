# wazuh_up.ps1 - start Wazuh (SOC). Frees RAM by stopping OpenCTI + MISP first.
# Usage: .\scripts\wazuh_up.ps1 [-KeepOthers]
#   -KeepOthers  do not stop OpenCTI and MISP. Use it on a host with plenty of RAM
#                (tested on a 32 GB Docker VM: core + OpenCTI + MISP + Wazuh together).
# NOTE: Wazuh runs as its own compose project (wazuh-lab) in wazuh/single-node/.
param([switch]$KeepOthers)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$wz = Join-Path $root "wazuh\single-node"

if (-not $KeepOthers) {
  Write-Host "Stopping OpenCTI + MISP (if running) to free RAM ..." -ForegroundColor Cyan
  # Stop only what is running. No 2> redirection: under PS 5.1 with Stop it throws.
  # The connector and the MISP publisher go too: without MISP and OpenCTI they only fail.
  $heavy = @(docker ps --format "{{.Names}}" | Where-Object { $_ -match '^osint-lab-(opencti|opencti-worker|opencti-connector-misp|rabbitmq|misp-core|misp-db|misp-redis|misp-publisher)-1$' })
  if ($heavy.Count -gt 0) { $null = docker stop $heavy }
}

Set-Location $wz
if (-not (Test-Path "config\wazuh_indexer_ssl_certs\root-ca.pem")) {
  Write-Host "TLS certs missing - generating ..." -ForegroundColor Yellow
  & (Join-Path $root "scripts\gen_wazuh_certs.ps1")
  Set-Location $wz
}
docker compose up -d
Write-Host "`nWazuh starting (indexer ~1-2 min, then dashboard)." -ForegroundColor Green
Write-Host "Dashboard: https://127.0.0.1:8444   (user admin; the password is in wazuh/single-node/docker-compose.yml)" -ForegroundColor Green
