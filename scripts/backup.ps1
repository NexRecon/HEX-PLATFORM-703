# backup.ps1 - full lab backup: every osint-lab_* and wazuh-lab_* Docker volume as tar.gz,
# plus config files, optional .env, and a manifest with a sha256 for each archive.
#
# Usage:
#   .\scripts\backup.ps1                     # hot backup (services keep running), .env included
#   .\scripts\backup.ps1 -Cold               # stop lab containers, back up, start them again
#   .\scripts\backup.ps1 -NoEnv              # leave .env out (restore then needs the SAME .env)
#   .\scripts\backup.ps1 -Only osint-lab_mongo_data,osint-lab_misp_mysql
#   .\scripts\backup.ps1 -OutDir D:\lab-backups
#
# Notes:
# - The backup holds secrets: .env, and the Wazuh TLS private keys that are copied with
#   wazuh/single-node/config. Keep it PRIVATE. The backups/ folder is git-ignored.
# - A hot backup of a running database (Elasticsearch, MariaDB, MongoDB, Wazuh indexer)
#   can be inconsistent. Use -Cold for a backup you plan to restore from.
# - Wazuh's re-downloadable vulnerability feed cache (queue/vd_updater/tmp, queue/vd/feed)
#   is skipped.
# - Native commands are never run with 2> redirection here: in Windows PowerShell 5.1 that
#   turns stderr into a terminating error when ErrorActionPreference is Stop.
param(
  [switch]$NoEnv,
  [switch]$Cold,
  [string[]]$Only,
  [string]$OutDir
)
$ErrorActionPreference = "Stop"
$Image = "alpine:3.20"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# Paths skipped inside specific volumes (re-downloadable caches)
$excludes = @{
  "wazuh-lab_wazuh_queue" = @("./vd_updater/tmp", "./vd/feed")
}
# Storage containers start before the apps that use them, and stop after them
$storagePattern = 'elasticsearch|mongodb|minio-1|-redis-1|misp-db|rabbitmq|wazuh\.indexer'

$null = docker info --format "{{.ServerVersion}}"
if ($LASTEXITCODE -ne 0) { throw "Docker is not reachable. Start Docker Desktop first." }

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
if (-not $OutDir) { $OutDir = Join-Path $root "backups" }
$dest = Join-Path $OutDir $stamp
$volDir = Join-Path $dest "volumes"
New-Item -ItemType Directory -Force -Path $volDir | Out-Null
$volDirFwd = $volDir -replace '\\', '/'

$vols = @(docker volume ls --format "{{.Name}}" | Where-Object { $_ -match '^(osint-lab|wazuh-lab)_' } | Sort-Object)
if ($Only) { $vols = @($vols | Where-Object { $Only -contains $_ }) }
if ($vols.Count -eq 0) { throw "No matching volumes to back up." }

$mode = "hot"
if ($Cold) { $mode = "cold" }
Write-Host "=== Lab backup ($mode) -> $dest ===" -ForegroundColor Cyan

$running = @(); $storage = @(); $apps = @()
if ($Cold) {
  $running = @(docker ps --format "{{.Names}}" | Where-Object { $_ -match '^(osint-lab|wazuh-lab)-' })
  $storage = @($running | Where-Object { $_ -match $storagePattern })
  $apps    = @($running | Where-Object { $_ -notmatch $storagePattern })
  if ($running.Count -gt 0) {
    Write-Host "Stopping $($running.Count) containers (apps first, then storage) ..." -ForegroundColor Yellow
    if ($apps.Count -gt 0)    { $null = docker stop $apps }
    if ($storage.Count -gt 0) { $null = docker stop $storage }
  }
}

$results = @()
$failed = 0
try {
  foreach ($v in $vols) {
    $ex = ""
    if ($excludes.ContainsKey($v)) { $ex = ($excludes[$v] | ForEach-Object { "--exclude=$_" }) -join " " }
    $archive = Join-Path $volDir "$v.tar.gz"
    $cmd = "tar czf /backup/$v.tar.gz $ex -C /data . && gzip -t /backup/$v.tar.gz"
    $null = docker run --rm -v "${v}:/data:ro" -v "${volDirFwd}:/backup" $Image sh -c $cmd
    $exit = $LASTEXITCODE
    if ($exit -eq 0 -and (Test-Path $archive)) {
      $mb = [math]::Round((Get-Item $archive).Length / 1MB, 2)
      $hash = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLower()
      Write-Host ("  [OK]   {0,-42} {1,9} MB" -f $v, $mb) -ForegroundColor Green
      $results += [pscustomobject]@{ volume = $v; file = "$v.tar.gz"; size_mb = $mb; sha256 = $hash; excluded = $excludes[$v] }
    }
    else {
      Write-Host ("  [FAIL] {0,-42} exit={1}" -f $v, $exit) -ForegroundColor Red
      $failed++
      # never leave a half-written archive that looks usable
      if (Test-Path $archive) { Remove-Item $archive -Force }
    }
  }
}
finally {
  if ($running.Count -gt 0) {
    Write-Host "Starting containers again (storage first, then apps) ..." -ForegroundColor Yellow
    # `docker start` ignores depends_on, and the heavy-stack apps use restart: "no": one that
    # starts while what it needs is still opening exits and stays down ("Search engine seems
    # down", an OpenCTI worker with no API). So start in three waves and wait for health between.
    function Wait-Healthy([string[]]$names) {
      $deadline = (Get-Date).AddSeconds(180)
      do {
        $notReady = @($names | Where-Object { (docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}healthy{{end}}' $_) -ne 'healthy' })
        if ($notReady.Count -eq 0) { return }
        Start-Sleep -Seconds 3
      } while ((Get-Date) -lt $deadline)
      Write-Host "Not healthy after 180 s: $($notReady -join ', ') - continuing." -ForegroundColor Yellow
    }
    $dependents = '^osint-lab-(opencti-worker|opencti-connector-misp|connector-service|misp-publisher|pipeline-service)-1$'
    $late  = @($apps | Where-Object { $_ -match $dependents })
    $early = @($apps | Where-Object { $_ -notmatch $dependents })
    if ($storage.Count -gt 0) { $null = docker start $storage; Wait-Healthy $storage }
    if ($early.Count -gt 0)   { $null = docker start $early;   Wait-Healthy $early }
    if ($late.Count -gt 0)    { $null = docker start $late }
  }
}

# Config. wazuh/single-node/config includes the Wazuh TLS certificates AND private keys.
$cfg = Join-Path $dest "config"
New-Item -ItemType Directory -Force -Path $cfg | Out-Null
Copy-Item "docker-compose.yml", ".env.example", ".gitignore", ".gitattributes" $cfg -ErrorAction SilentlyContinue
Copy-Item -Recurse "compose" (Join-Path $cfg "compose") -ErrorAction SilentlyContinue
Copy-Item -Recurse "kibana\dashboards" (Join-Path $cfg "kibana_dashboards") -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $cfg "wazuh") | Out-Null
Copy-Item "wazuh\single-node\docker-compose.yml" (Join-Path $cfg "wazuh") -ErrorAction SilentlyContinue
Copy-Item -Recurse "wazuh\single-node\config" (Join-Path $cfg "wazuh\config") -ErrorAction SilentlyContinue

# .env holds the secrets the encrypted stores (Kibana, OpenCTI, MISP) were created with.
if (-not $NoEnv) {
  Copy-Item ".env" $dest -ErrorAction SilentlyContinue
  Write-Host "  [OK]   .env included (secrets - keep this backup PRIVATE)" -ForegroundColor Yellow
}
else {
  Write-Host "  [--]   .env left out (-NoEnv). Restore needs the SAME .env or encrypted data will not open." -ForegroundColor Yellow
}

$commit = ""
try { $commit = "$(& git rev-parse --short HEAD)" } catch { $commit = "" }
[pscustomobject]@{
  timestamp    = $stamp
  git_commit   = $commit
  mode         = $mode
  env_included = (-not $NoEnv)
  volume_count = $results.Count
  failed       = $failed
  archives     = $results
} | ConvertTo-Json -Depth 5 | Out-File (Join-Path $dest "manifest.json") -Encoding ascii

$sum = (Get-ChildItem $volDir -File | Measure-Object Length -Sum).Sum
$total = [math]::Round(($sum + 0) / 1MB, 1)
Write-Host ""
Write-Host "=== Backup done: $($results.Count) volumes, $total MB, $failed failed ===" -ForegroundColor Cyan
Write-Host "Folder: $dest"
Write-Host "Check it: .\scripts\restore.ps1 -From `"$dest`" -Verify" -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
