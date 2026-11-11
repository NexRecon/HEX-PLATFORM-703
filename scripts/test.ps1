# test.ps1 - run the tests in a throwaway container of the collectors image.
# Usage: .\scripts\test.ps1         unit tests only; no lab service is touched
#        .\scripts\test.ps1 -E2E    also run the five collectors on fixtures through
#                                   MinIO -> NiFi -> Elasticsearch / MongoDB (needs core up
#                                   and the flow deployed); writes test data to the lab
# collectors/, ingestion/ and tests/ are mounted read-only from this checkout, so
# what runs is the working tree - no image rebuild is needed to test a change.
param([switch]$E2E)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

# unittest reports on stderr, which PowerShell 5.1 can turn into errors; the
# exit codes are checked instead
$ErrorActionPreference = "Continue"
# the OpenCTI/MISP containers come from other compose files; without this every
# run warns that they are orphans (never pass --remove-orphans here)
$env:COMPOSE_IGNORE_ORPHANS = "True"
# same file list as start.ps1 (SeaweedFS as `minio`), plus the test container
. (Join-Path $PSScriptRoot "stack-files.ps1")
$files = (ConvertTo-ComposeArgs (Get-StackFiles "core")) + @("-f", "compose/docker-compose.test.yml")

Write-Host "Unit tests" -ForegroundColor Cyan
# unit tests are the same whatever the lab's DATA_MODE is
docker compose @files run --rm -e DATA_MODE=lab tests python -m unittest discover -s tests/unit -t . -v
if ($LASTEXITCODE -ne 0) { Write-Host "unit tests failed" -ForegroundColor Red; exit $LASTEXITCODE }

if ($E2E) {
  Write-Host "`nEnd-to-end run through the lab pipeline (up to 3 minutes)" -ForegroundColor Cyan
  docker compose @files run --rm tests python -m unittest discover -s tests/e2e -t . -v
  if ($LASTEXITCODE -ne 0) { Write-Host "end-to-end tests failed" -ForegroundColor Red; exit $LASTEXITCODE }
}
Write-Host "`nAll tests passed." -ForegroundColor Green
