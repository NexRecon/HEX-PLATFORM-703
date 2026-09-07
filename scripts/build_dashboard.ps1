# build_dashboard.ps1 - (re)build and import the Kibana TI dashboard
# Usage:  .\scripts\build_dashboard.ps1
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
if (-not $id) { Write-Host "ti-indicators data view not found - run the seeder first" -ForegroundColor Red; exit 1 }
Write-Host "data view id: $id" -ForegroundColor Cyan

python kibana/dashboards/build_dashboard.py $id
Write-Host "Importing..." -ForegroundColor Cyan
curl.exe -s -u "elastic:$pw" -H "kbn-xsrf: true" -F "file=@kibana/dashboards/ti-lab-dashboard.ndjson" "http://127.0.0.1:5601/api/saved_objects/_import?overwrite=true"
Write-Host "`n`nOpen: http://127.0.0.1:5601/app/dashboards#/view/ti-lab-dashboard" -ForegroundColor Green
