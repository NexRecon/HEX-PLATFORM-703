# seed_data.ps1 - build the seeder image and run the reference pipeline (STEP 5/6)
# Flow: generate -> MinIO(raw) -> parse/normalize/validate/IOC/dedup/enrich
#       -> Elasticsearch(ti-indicators) + MongoDB + MinIO(normalized)
# Usage:  .\scripts\seed_data.ps1            (default 120 records)
#         .\scripts\seed_data.ps1 -Count 300
param([int]$Count = 120)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

Write-Host "Building seeder image..." -ForegroundColor Cyan
docker build -t osint-seeder -f pipeline/Dockerfile .
if ($LASTEXITCODE -ne 0) { Write-Host "build failed" -ForegroundColor Red; exit 1 }

# Read only the vars the seeder needs from .env (robust against BOM/comments)
$envMap = @{}
Get-Content ".env" | ForEach-Object {
  if ($_ -match '^\s*([A-Z0-9_]+)\s*=\s*(.*)$') { $envMap[$matches[1]] = $matches[2] }
}
$needed = @("ELASTIC_PASSWORD","MONGO_INITDB_ROOT_USERNAME","MONGO_INITDB_ROOT_PASSWORD","MONGO_DB","MINIO_ROOT_USER","MINIO_ROOT_PASSWORD")
$envArgs = @()
foreach ($k in $needed) { $envArgs += "-e"; $envArgs += "$k=$($envMap[$k])" }

Write-Host "Running reference pipeline (SEED_COUNT=$Count)..." -ForegroundColor Cyan
docker run --rm --network osint-lab_backend @envArgs -e "SEED_COUNT=$Count" osint-seeder
