# opencti_seed.ps1 - build + run the OpenCTI worked-example seeder (STEP 7b)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env" -ForegroundColor Red; exit 1 }
$envMap = @{}
Get-Content ".env" | ForEach-Object { if ($_ -match '^\s*([A-Z0-9_]+)\s*=\s*(.*)$') { $envMap[$matches[1]] = $matches[2] } }

Write-Host "Building opencti-seed image..." -ForegroundColor Cyan
docker build -t osint-opencti-seed -f pipeline/Dockerfile.opencti .
if ($LASTEXITCODE -ne 0) { Write-Host "build failed" -ForegroundColor Red; exit 1 }

Write-Host "Running OpenCTI seed (worked example)..." -ForegroundColor Cyan
docker run --rm --network osint-lab_backend -e "OPENCTI_URL=http://opencti:8080" -e "OPENCTI_ADMIN_TOKEN=$($envMap['OPENCTI_ADMIN_TOKEN'])" osint-opencti-seed
