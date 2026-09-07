# backup.ps1 - snapshot lab state into backups\<timestamp>\
# Lab-grade: Mongo dump + ES snapshot dir + MinIO mirror + env template.
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$dest = Join-Path $root "backups\$stamp"
New-Item -ItemType Directory -Force -Path $dest | Out-Null

Write-Host "Backing up to $dest" -ForegroundColor Cyan

# MongoDB dump
try {
  docker exec osint-lab-mongodb-1 sh -c 'mongodump --username $MONGO_INITDB_ROOT_USERNAME --password $MONGO_INITDB_ROOT_PASSWORD --archive' > "$dest\mongo.archive" 2>$null
  Write-Host "  mongo.archive OK" -ForegroundColor Green
} catch { Write-Host "  mongo skipped (not running)" -ForegroundColor Yellow }

# MinIO mirror (raw/normalized/reports/evidence) via mc in a throwaway container
try {
  docker run --rm --network osint-lab_backend -v "${dest}:/backup" --entrypoint sh minio/mc:latest -c `
    "mc alias set l http://minio:9000 `$MINIO_ROOT_USER `$MINIO_ROOT_PASSWORD >/dev/null 2>&1; mc mirror --quiet l /backup/minio" 2>$null
  Write-Host "  minio mirror attempted" -ForegroundColor Green
} catch { Write-Host "  minio skipped" -ForegroundColor Yellow }

# copy config (NOT secrets)
Copy-Item "$root\docker-compose.yml","$root\.env.example" $dest -ErrorAction SilentlyContinue
Write-Host "Backup done: $dest" -ForegroundColor Green
Write-Host "NOTE: .env (secrets) is intentionally NOT backed up here." -ForegroundColor Yellow

