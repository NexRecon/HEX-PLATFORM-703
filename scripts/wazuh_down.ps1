# wazuh_down.ps1 - stop the Wazuh (SOC) stack
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location (Join-Path $root "wazuh\single-node")
docker compose stop
Write-Host "Wazuh stopped. (Restart core TI with: .\scripts\start.ps1 ti  /  misp)" -ForegroundColor Green
