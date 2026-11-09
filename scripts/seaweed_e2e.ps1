# seaweed_e2e.ps1 - D5: run the end-to-end suite against SeaweedFS instead of MinIO.
# Usage: .\scripts\seaweed_e2e.ps1          (needs core up and the flow deployed)
#        .\scripts\seaweed_e2e.ps1 -Keep    leave SeaweedFS running afterwards
#
# SeaweedFS starts next to MinIO with MinIO's credentials and buckets. The NiFi
# flow is rebuilt against it, the suite runs, and the flow is always rebuilt
# against MinIO again. MinIO and its data are never touched; while the suite
# runs, the lab's own collectors keep writing to MinIO and NiFi catches up after.
param([switch]$Keep)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

# Native tools report on stderr, which PowerShell 5.1 turns into errors under
# "Stop"; each step checks its exit code instead.
$ErrorActionPreference = "Continue"
$env:COMPOSE_IGNORE_ORPHANS = "True"
$files = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.seaweed.yml")
$python = if (Get-Command python -ErrorAction SilentlyContinue) { "python" } else { "python3" }
$result = 1

try {
  Write-Host "SeaweedFS up, buckets created" -ForegroundColor Cyan
  docker compose @files --profile seaweed up -d seaweedfs
  if ($LASTEXITCODE -ne 0) { throw "SeaweedFS failed to start" }
  docker compose @files --profile seaweed run --rm seaweedfs-setup
  if ($LASTEXITCODE -ne 0) { throw "bucket setup on SeaweedFS failed" }

  Write-Host "`nNiFi flow rebuilt against SeaweedFS" -ForegroundColor Cyan
  $env:MINIO_ENDPOINT = "seaweedfs:8333"
  & $python "nifi/build_flow.py"
  if ($LASTEXITCODE -ne 0) { throw "the flow did not deploy against SeaweedFS" }

  $env:TEST_S3_ENDPOINT = "seaweedfs:8333"
  & (Join-Path $root "scripts\test.ps1") -E2E
  $result = $LASTEXITCODE
} catch {
  Write-Host $_ -ForegroundColor Red
} finally {
  Remove-Item Env:\MINIO_ENDPOINT, Env:\TEST_S3_ENDPOINT -ErrorAction SilentlyContinue
  Write-Host "`nNiFi flow rebuilt against MinIO" -ForegroundColor Cyan
  & $python "nifi/build_flow.py"
  if ($LASTEXITCODE -ne 0) {
    Write-Host "the flow did NOT go back to MinIO - run .\scripts\nifi_deploy.ps1" -ForegroundColor Red
    $result = 1
  }
  if (-not $Keep) { docker compose @files --profile seaweed stop seaweedfs }
}

if ($result -eq 0) { Write-Host "`nD5: the end-to-end suite passes on SeaweedFS" -ForegroundColor Green }
else { Write-Host "`nD5: the end-to-end suite FAILED on SeaweedFS" -ForegroundColor Red }
exit $result
