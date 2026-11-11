# stop.ps1 - stop a lab stack. Containers and volumes are kept.
# Usage: .\scripts\stop.ps1 [core|ti|misp|sync|full|leak|wazuh|all] [-DryRun]
#   ti, misp  stop ONLY that stack; core keeps running
#   sync      stop ONLY what sync adds (the MISP->OpenCTI connector)
#   full,leak stop ONLY what that stack adds on top of ti
#   core      stop core (stop ti and misp first, they use it)
#   wazuh     stop Wazuh
#   all       stop every lab container, Wazuh included
# -DryRun prints what would be stopped without stopping anything.
# The compose files of each stack come from scripts\stack-files.ps1, the same list
# start.ps1 uses (SeaweedFS included), so nothing is "orphaned" or pulled from MinIO.
param(
  [string]$Stack = "core",
  [switch]$DryRun
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
. (Join-Path $PSScriptRoot "stack-files.ps1")

function Invoke-Step([string]$label, [scriptblock]$action) {
  if ($DryRun) { Write-Host "[dry-run] would $label" -ForegroundColor Yellow }
  else { & $action }
}

# Services a stack defines that the core stack does not
function Get-StackServices([string]$Name) {
  $base = @(docker compose @(ConvertTo-ComposeArgs (Get-StackFiles "core")) config --services)
  $all  = @(docker compose @(ConvertTo-ComposeArgs (Get-StackFiles $Name)) config --services)
  return @($all | Where-Object { $base -notcontains $_ })
}

switch ($Stack) {
  "core" {
    $f = ConvertTo-ComposeArgs (Get-StackFiles "core")
    Invoke-Step "stop core services" { docker compose @f stop }
  }
  { $_ -in @("ti", "misp", "sync", "full", "leak") } {
    $name = $Stack
    $f = ConvertTo-ComposeArgs (Get-StackFiles $name)
    $services = Get-StackServices $name
    if ($name -in @("sync", "full", "leak")) {
      # sync, full and leak sit on top of ti: leave OpenCTI itself running
      $ti = @(Get-StackServices "ti")
      $services = @($services | Where-Object { $ti -notcontains $_ })
    }
    Invoke-Step "stop $name services: $($services -join ', ')" { docker compose @f stop @services }
  }
  { $_ -eq "wazuh" -or $_ -eq "soc" } {
    Invoke-Step "stop Wazuh (scripts\wazuh_down.ps1)" { & (Join-Path $root "scripts\wazuh_down.ps1") }
  }
  "all" {
    Invoke-Step "stop every osint-lab container" {
      $ids = @(docker ps -q --filter "label=com.docker.compose.project=osint-lab")
      if ($ids.Count -gt 0) { docker stop @ids | Out-Null }
    }
    Invoke-Step "stop Wazuh (scripts\wazuh_down.ps1)" { & (Join-Path $root "scripts\wazuh_down.ps1") }
  }
  default { Write-Host "Unknown stack '$Stack' (use core|ti|misp|sync|full|leak|wazuh|all)" -ForegroundColor Red; exit 1 }
}
if (-not $DryRun) { Write-Host "Stopped: $Stack" -ForegroundColor Green }
