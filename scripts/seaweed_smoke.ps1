# Validate the SeaweedFS S3-compatible backend without replacing the running lab.
# The suite is intentionally isolated under a temporary Compose project.
param([switch]$Keep)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

$project = "osint-seaweed-smoke-$PID"
$files = @("-f", "compose/docker-compose.seaweed-smoke.yml")
try {
  docker compose -p $project --env-file .env @files up -d minio setup
  if ($LASTEXITCODE -ne 0) { throw "SeaweedFS failed to start" }
  docker compose -p $project --env-file .env @files run --rm --no-deps setup
  if ($LASTEXITCODE -ne 0) { throw "SeaweedFS bucket setup failed" }
  Write-Host "SeaweedFS S3 smoke passed" -ForegroundColor Green
} finally {
  if (-not $Keep) { docker compose -p $project --env-file .env @files down -v }
}
