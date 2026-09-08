# wazuh_up.ps1 - start Wazuh (SOC). Frees RAM by stopping OpenCTI + MISP first.
# NOTE: Wazuh runs as its own compose project (wazuh-lab) in wazuh/single-node/.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$wz = Join-Path $root "wazuh\single-node"

Write-Host "Stopping OpenCTI + MISP to free RAM ..." -ForegroundColor Cyan
docker stop osint-lab-opencti-worker-1 osint-lab-opencti-1 osint-lab-rabbitmq-1 osint-lab-misp-core-1 osint-lab-misp-db-1 osint-lab-misp-redis-1 2>$null | Out-Null

Set-Location $wz
if (-not (Test-Path "config\wazuh_indexer_ssl_certs\root-ca.pem")) {
  Write-Host "TLS certs missing - generating ..." -ForegroundColor Yellow
  & (Join-Path $root "scripts\gen_wazuh_certs.ps1")
  Set-Location $wz
}
docker compose up -d
Write-Host "`nWazuh starting (indexer ~1-2 min, then dashboard)." -ForegroundColor Green
Write-Host "Dashboard: https://127.0.0.1:8444   (admin / SecretPassword)" -ForegroundColor Green
