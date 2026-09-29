# build_dashboard.ps1 - (re)build and import the Kibana TI dashboards
# Usage:  .\scripts\build_dashboard.ps1
#   TI Lab - Live Pipeline      ti-observables, what the collectors deliver through NiFi
#   TI Lab - Alerts             ti-alerts, what alerting/alerter.py raised
#   TI Lab - Threat Indicators  ti-indicators, the seeder's reference set (only if seeded)
#   TI Real - Live / Alerts     ti-real-observables / ti-real-alerts (DATA_MODE=real)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env" -ForegroundColor Red; exit 1 }

$line = (Get-Content .env | Where-Object { $_ -match '^ELASTIC_PASSWORD=' })
$pw = $line.Substring($line.IndexOf('=')+1).Trim()
$b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("elastic:$pw"))
$headers = @{ Authorization = "Basic $b64"; "kbn-xsrf" = "true" }

$dv = Invoke-RestMethod -Uri "http://127.0.0.1:5601/api/data_views" -Headers $headers
$id = ($dv.data_view | Where-Object { $_.title -eq "ti-indicators" } | Select-Object -First 1).id
if ($id) {
  Write-Host "ti-indicators data view: $id" -ForegroundColor Cyan
} else {
  Write-Host "ti-indicators data view not found - building the live dashboard only (run .\scripts\seed_data.ps1 for the reference set)" -ForegroundColor Yellow
  $id = "-"
}

python kibana/dashboards/build_dashboard.py $id
if ($LASTEXITCODE -ne 0) { Write-Host "build failed" -ForegroundColor Red; exit 1 }
Write-Host "Importing..." -ForegroundColor Cyan
curl.exe -s -u "elastic:$pw" -H "kbn-xsrf: true" -F "file=@kibana/dashboards/ti-lab-dashboard.ndjson" "http://127.0.0.1:5601/api/saved_objects/_import?overwrite=true"
Write-Host "`n`nOpen: http://127.0.0.1:5601/app/dashboards#/view/ti-live-dashboard" -ForegroundColor Green
Write-Host "      http://127.0.0.1:5601/app/dashboards#/view/ti-alerts-dashboard" -ForegroundColor Green
if ($id -ne "-") { Write-Host "      http://127.0.0.1:5601/app/dashboards#/view/ti-lab-dashboard" -ForegroundColor Green }
Write-Host "      http://127.0.0.1:5601/app/dashboards#/view/ti-real-dashboard" -ForegroundColor Green
Write-Host "      http://127.0.0.1:5601/app/dashboards#/view/ti-real-alerts-dashboard" -ForegroundColor Green
