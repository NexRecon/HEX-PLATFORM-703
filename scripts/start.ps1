# start.ps1 - bring up a profile.  Usage: .\scripts\start.ps1 [core|ti|soc]
param([string]$Profile = "core")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

switch ($Profile) {
  "core" { $files = @("-f","docker-compose.yml") }
  "ti"   { $files = @("-f","docker-compose.yml","-f","compose/docker-compose.ti.yml") }
  "soc"  { $files = @("-f","docker-compose.yml","-f","compose/docker-compose.soc.yml") }
  "misp" { $files = @("-f","docker-compose.yml","-f","compose/docker-compose.misp.yml") }
  default { Write-Host "Unknown profile '$Profile' (use core|ti|soc|misp)" -ForegroundColor Red; exit 1 }
}
Write-Host "Starting profile: $Profile" -ForegroundColor Cyan
docker compose @files up -d
Write-Host "`nRun .\scripts\healthcheck.ps1 to check status." -ForegroundColor Cyan

