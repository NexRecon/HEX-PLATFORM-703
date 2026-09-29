# install.ps1 - generate .env with strong random secrets from .env.example
# Usage:  .\scripts\install.ps1   (run from project root)
# With an existing .env, only secrets that .env.example gained since are added;
# a value already in .env is never changed.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$example = Join-Path $root ".env.example"
$envFile = Join-Path $root ".env"

if (-not (Test-Path $example)) { throw ".env.example not found" }

# Secrets come from the operating system's cryptographic generator: Get-Random
# is not one, and with -Count it also never repeats a character.
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
function New-Secret([int]$len = 24) {
  $alphabet = [char[]]((48..57) + (65..90) + (97..122))   # 0-9 A-Z a-z (no symbols -> shell-safe)
  $sb = New-Object System.Text.StringBuilder
  $buf = New-Object byte[] 64
  while ($sb.Length -lt $len) {
    $rng.GetBytes($buf)
    foreach ($b in $buf) {
      # 248 = 4 x 62: dropping the bytes above keeps every character equally likely
      if ($b -lt 248 -and $sb.Length -lt $len) { [void]$sb.Append($alphabet[$b % 62]) }
    }
  }
  $sb.ToString()
}
function New-Base64Key([int]$bytes = 32) {
  $buf = New-Object byte[] $bytes
  $rng.GetBytes($buf)
  [Convert]::ToBase64String($buf)
}
function New-Uuid { [guid]::NewGuid().ToString() }

function New-Value([string]$key) {
  switch -Regex ($key) {
    '^OPENCTI_ENCRYPTION_KEY$' { "$key=$(New-Base64Key 32)"; break }   # base64, as OpenCTI decodes it
    'ENCRYPTION_KEY'    { "$key=$(New-Secret 48)"; break }
    'ADMIN_TOKEN'       { "$key=$(New-Uuid)"; break }
    'HEALTHCHECK_ACCESS_KEY' { "$key=$(New-Uuid)"; break }
    '^CONNECTOR_.*_ID$' { "$key=$(New-Uuid)"; break }
    'MISP_ADMIN_KEY'    { "$key=$(New-Secret 40)"; break }   # MISP API keys are 40 chars
    default             { "$key=$(New-Secret 24)" }
  }
}

if (Test-Path $envFile) {
  $have = @{}
  Get-Content $envFile | ForEach-Object { if ($_ -match '^\s*([A-Z0-9_]+)=') { $have[$Matches[1]] = $true } }
  $added = @()
  Get-Content $example | ForEach-Object {
    if ($_ -match '^\s*([A-Z0-9_]+)=CHANGE_ME' -and -not $have[$Matches[1]]) { $added += New-Value $Matches[1] }
  }
  if ($added.Count -eq 0) {
    Write-Host ".env already exists and has every secret - left untouched." -ForegroundColor Yellow
    exit 0
  }
  Add-Content -Path $envFile -Encoding utf8 -Value (@("", "# ---- added by install.ps1 on $(Get-Date -Format yyyy-MM-dd) ----") + $added)
  Write-Host ".env: added $($added.Count) new secret(s): $(($added | ForEach-Object { ($_ -split '=')[0] }) -join ', ')" -ForegroundColor Green
  exit 0
}

$out = Get-Content $example | ForEach-Object {
  if ($_ -match '^\s*([A-Z0-9_]+)=CHANGE_ME') { New-Value $Matches[1] } else { $_ }
}
$out | Set-Content -Path $envFile -Encoding utf8
Write-Host ".env created with generated secrets (git-ignored)." -ForegroundColor Green
Write-Host "Next: .\scripts\start.ps1 core" -ForegroundColor Cyan

