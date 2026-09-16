# stop.ps1 - stop a lab stack. Containers and volumes are kept.
# Usage: .\scripts\stop.ps1 [core|ti|misp|sync|wazuh|all] [-DryRun]
#   ti, misp  stop ONLY that stack; core keeps running
#   sync      stop ONLY the MISP->OpenCTI connector; MISP and OpenCTI keep running
#   core      stop core (stop ti and misp first, they use it)
#   wazuh     stop Wazuh
#   all       stop every lab container, Wazuh included
# -DryRun prints what would be stopped without stopping anything.
param(
  [string]$Stack = "core",
  [switch]$DryRun
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Invoke-Step([string]$label, [scriptblock]$action) {
  if ($DryRun) { Write-Host "[dry-run] would $label" -ForegroundColor Yellow }
  else { & $action }
}

# Services defined by an override file but not by the core file
function Get-StackServices([string]$override) {
  $base = @(docker compose -f docker-compose.yml config --services)
  $all  = @(docker compose -f docker-compose.yml -f $override config --services)
  return @($all | Where-Object { $base -notcontains $_ })
}

switch ($Stack) {
  "core" {
    Invoke-Step "stop core services" { docker compose -f docker-compose.yml stop }
  }
  { $_ -eq "ti" -or $_ -eq "misp" -or $_ -eq "sync" } {
    $override = "compose/docker-compose.$Stack.yml"
    $services = Get-StackServices $override
    Invoke-Step "stop $Stack services: $($services -join ', ')" { docker compose -f docker-compose.yml -f $override stop $services }
  }
  { $_ -eq "wazuh" -or $_ -eq "soc" } {
    Invoke-Step "stop Wazuh (scripts\wazuh_down.ps1)" { & (Join-Path $root "scripts\wazuh_down.ps1") }
  }
  "all" {
    Invoke-Step "stop every osint-lab service" { docker compose -f docker-compose.yml -f compose/docker-compose.ti.yml -f compose/docker-compose.misp.yml stop }
    Invoke-Step "stop Wazuh (scripts\wazuh_down.ps1)" { & (Join-Path $root "scripts\wazuh_down.ps1") }
  }
  default { Write-Host "Unknown stack '$Stack' (use core|ti|misp|sync|wazuh|all)" -ForegroundColor Red; exit 1 }
}
if (-not $DryRun) { Write-Host "Stopped: $Stack" -ForegroundColor Green }
