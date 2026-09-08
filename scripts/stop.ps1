# stop.ps1 - stop a profile or everything.  Usage: .\scripts\stop.ps1 [core|ti|soc|all]
param([string]$Profile = "core")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

switch ($Profile) {
  "core" { docker compose -f docker-compose.yml stop }
  "ti"   { docker compose -f docker-compose.yml -f compose/docker-compose.ti.yml stop }
  "soc"  { docker compose -f docker-compose.yml -f compose/docker-compose.soc.yml stop }
  "misp" { docker compose -f docker-compose.yml -f compose/docker-compose.misp.yml stop }
  "all"  { docker compose -f docker-compose.yml -f compose/docker-compose.ti.yml -f compose/docker-compose.soc.yml -f compose/docker-compose.misp.yml down }
  default { Write-Host "Unknown '$Profile' (use core|ti|soc|misp|all)" -ForegroundColor Red; exit 1 }
}
Write-Host "Stopped: $Profile" -ForegroundColor Green

