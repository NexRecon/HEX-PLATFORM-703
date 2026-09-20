# nifi_deploy.ps1 - (re)deploy the OSINT ingestion flow into NiFi.
# Usage: .\scripts\nifi_deploy.ps1 [-Stop] [-Delete]
# The flow is defined in nifi/build_flow.py; this only runs it. Rebuilding
# replaces the process group, so edits made on the NiFi canvas are discarded.
param([switch]$Stop, [switch]$Delete)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

$args = @()
if ($Stop)   { $args += "--stop" }
if ($Delete) { $args += "--delete" }

python "nifi/build_flow.py" @args
exit $LASTEXITCODE
