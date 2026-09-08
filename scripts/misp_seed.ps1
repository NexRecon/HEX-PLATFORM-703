# misp_seed.ps1 - create a synthetic MISP event with IOC attributes (LAB)
# Re-running adds another event. Requires MISP up (profile: misp).
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$port = ((Get-Content .env | Where-Object {$_ -match '^MISP_PORT='}) -split '=',2)[1].Trim()
$key  = ((Get-Content .env | Where-Object {$_ -match '^MISP_ADMIN_KEY='}) -split '=',2)[1].Trim()
$base = "https://127.0.0.1:$port"

function Hex([int]$n){ -join ((1..$n)|ForEach-Object{ '0123456789abcdef'[(Get-Random -Maximum 16)] }) }

$event = @{ Event = @{
  info = "LAB-CAMPAIGN-001 - Synthetic IOCs (LAB DATA ONLY)"
  distribution = "0"; threat_level_id = "2"; analysis = "2"
  Attribute = @(
    @{type="domain";    category="Network activity"; value="lab-c2.example";                 to_ids=$true; comment="LAB synthetic C2"},
    @{type="ip-dst";    category="Network activity"; value="203.0.113.10";                   to_ids=$true; comment="LAB synthetic C2 IP"},
    @{type="url";       category="Network activity"; value="http://lab-c2.example/gate.php"; to_ids=$true; comment="LAB synthetic"},
    @{type="domain";    category="Network activity"; value="payload-xeno.example";           to_ids=$true; comment="LAB synthetic"},
    @{type="md5";       category="Payload delivery"; value=(Hex 32);                         to_ids=$true; comment="LAB synthetic"},
    @{type="sha256";    category="Payload delivery"; value=(Hex 64);                         to_ids=$true; comment="LAB synthetic"},
    @{type="email-src"; category="Payload delivery"; value="phish@payload-xeno.example";     to_ids=$true; comment="LAB synthetic"}
  )
  Tag = @(@{name="tlp:clear"}, @{name="lab:synthetic"})
}}
$tmp = "$env:TEMP\misp_event.json"
($event | ConvertTo-Json -Depth 6) | Out-File -FilePath $tmp -Encoding ascii

Write-Host "Creating MISP event ..." -ForegroundColor Cyan
curl.exe -sk -H "Authorization: $key" -H "Accept: application/json" -H "Content-Type: application/json" --data-binary "@$tmp" "$base/events/add" | Select-String '"id"|"info"|"uuid"' | Select-Object -First 3
Remove-Item $tmp -ErrorAction SilentlyContinue
Write-Host "Done. View at $base (login required)." -ForegroundColor Green
