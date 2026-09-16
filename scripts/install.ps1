# install.ps1 - generate .env with strong random secrets from .env.example
# Usage:  .\scripts\install.ps1   (run from project root)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$example = Join-Path $root ".env.example"
$envFile = Join-Path $root ".env"

if (-not (Test-Path $example)) { throw ".env.example not found" }
if (Test-Path $envFile) {
  Write-Host ".env already exists - leaving it untouched. Delete it to regenerate." -ForegroundColor Yellow
  exit 0
}

function New-Secret([int]$len = 24) {
  $chars = (48..57) + (65..90) + (97..122)   # 0-9 A-Z a-z (no symbols -> shell-safe)
  -join ($chars | Get-Random -Count $len | ForEach-Object { [char]$_ })
}
function New-Uuid { [guid]::NewGuid().ToString() }

$out = Get-Content $example | ForEach-Object {
  $line = $_
  if ($line -match '^\s*([A-Z0-9_]+)=CHANGE_ME') {
    $key = $Matches[1]
    switch -Regex ($key) {
      'ENCRYPTION_KEY'    { "$key=$(New-Secret 48)"; break }
      'ADMIN_TOKEN'       { "$key=$(New-Uuid)"; break }
      '^CONNECTOR_.*_ID$' { "$key=$(New-Uuid)"; break }
      'MISP_ADMIN_KEY'    { "$key=$(New-Secret 40)"; break }   # MISP API keys are 40 chars
      default             { "$key=$(New-Secret 24)" }
    }
  } else { $line }
}
$out | Set-Content -Path $envFile -Encoding utf8
Write-Host ".env created with generated secrets (git-ignored)." -ForegroundColor Green
Write-Host "Next: .\scripts\start.ps1 core" -ForegroundColor Cyan

