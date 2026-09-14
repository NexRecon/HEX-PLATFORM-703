# restore.ps1 - restore lab Docker volumes (and optionally .env) from a backup made by backup.ps1.
#
# Usage:
#   .\scripts\restore.ps1 -From 20260914-130000 -Verify
#       SAFE. Checks each archive (sha256 against the manifest, gzip integrity), extracts it into
#       a temporary volume, and compares entry counts and file ownership. Live data is not touched.
#   .\scripts\restore.ps1 -From 20260914-130000 -Force
#       DESTRUCTIVE. Stops the running containers that use each volume, replaces the volume
#       contents with the archive, then starts those containers again.
#   .\scripts\restore.ps1 -From 20260914-130000 -Force -Only osint-lab_mongo_data
#   .\scripts\restore.ps1 -From 20260914-130000 -Force -RestoreEnv
#       Also puts back .env. The current .env is kept as .env.before-restore-<time>.
#   .\scripts\restore.ps1 -From 20260914-130000 -Verify -Force
#       Verify first; restore only if every archive passes.
#
# -From takes a folder name under .\backups or a full path.
# Native commands are never run with 2> redirection (see note in backup.ps1).
param(
  [Parameter(Mandatory = $true)][string]$From,
  [switch]$Verify,
  [switch]$Force,
  [switch]$RestoreEnv,
  [string[]]$Only
)
$ErrorActionPreference = "Stop"
$Image = "alpine:3.20"
$storagePattern = 'elasticsearch|mongodb|minio-1|-redis-1|misp-db|rabbitmq|wazuh\.indexer'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (-not $Verify -and -not $Force) {
  Write-Host "Nothing done. Pick a mode:" -ForegroundColor Yellow
  Write-Host "  -Verify   test the backup without touching live data"
  Write-Host "  -Force    overwrite live volumes with the backup (destructive)"
  exit 1
}

if (Test-Path $From) { $src = (Resolve-Path $From).Path } else { $src = Join-Path $root "backups\$From" }
$volDir = Join-Path $src "volumes"
if (-not (Test-Path $volDir)) { throw "Backup not found: $volDir" }
$volDirFwd = $volDir -replace '\\', '/'

$null = docker info --format "{{.ServerVersion}}"
if ($LASTEXITCODE -ne 0) { throw "Docker is not reachable. Start Docker Desktop first." }

$manifest = $null
$manifestFile = Join-Path $src "manifest.json"
if (Test-Path $manifestFile) { $manifest = Get-Content $manifestFile -Raw | ConvertFrom-Json }

$archives = @(Get-ChildItem $volDir -Filter "*.tar.gz" | Sort-Object Name)
if ($Only) { $archives = @($archives | Where-Object { $Only -contains ($_.Name -replace '\.tar\.gz$', '') }) }
if ($archives.Count -eq 0) { throw "No matching archives in $volDir" }

Write-Host "=== Restore source: $src ($($archives.Count) archives) ===" -ForegroundColor Cyan

# 1) sha256 against the manifest, before anything else
$checked = 0
foreach ($a in $archives) {
  $name = $a.Name -replace '\.tar\.gz$', ''
  $expected = $null
  if ($manifest -and $manifest.archives) {
    $entry = $manifest.archives | Where-Object { $_.volume -eq $name } | Select-Object -First 1
    if ($entry) { $expected = $entry.sha256 }
  }
  if ($expected) {
    $actual = (Get-FileHash $a.FullName -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) { throw "SHA256 mismatch for $name. The archive is damaged or was changed. Nothing was restored." }
    $checked++
  }
}
Write-Host "sha256 matches the manifest for $checked of $($archives.Count) archives" -ForegroundColor Green

$liveVolumes = @(docker volume ls --format "{{.Name}}")
$bad = 0

# 2) Verify: extract every archive into a temporary volume and compare
if ($Verify) {
  foreach ($a in $archives) {
    $name = $a.Name -replace '\.tar\.gz$', ''
    $tmp = "verify_$name"
    $null = docker volume create $tmp
    try {
      $cmd = "find /data -mindepth 1 -delete && gzip -t /backup/$($a.Name) && tar xzf /backup/$($a.Name) -C /data && tar tzf /backup/$($a.Name) | grep -vx ./ | wc -l && find /data -mindepth 1 | wc -l && find /data -mindepth 1 -exec stat -c %u:%g {} + | sort -u | xargs"
      $out = @(docker run --rm -v "${tmp}:/data" -v "${volDirFwd}:/backup:ro" $Image sh -c $cmd)
      $exit = $LASTEXITCODE
      $entries = ""; $files = ""; $owners = ""
      if ($out.Count -ge 1) { $entries = "$($out[0])".Trim() }
      if ($out.Count -ge 2) { $files = "$($out[1])".Trim() }
      if ($out.Count -ge 3) { $owners = "$($out[2])".Trim() }
      $ok = ($exit -eq 0) -and ($out.Count -ge 2) -and ($entries -eq $files)

      $note = ""
      if ($ok -and ($liveVolumes -contains $name)) {
        $live = (@(docker run --rm -v "${name}:/data:ro" $Image sh -c "find /data -mindepth 1 -exec stat -c %u:%g {} + | sort -u | xargs") -join " ").Trim()
        if ($live -ne $owners) { $note = "  (live volume owners now: $live)" }
      }
      if ($ok) { Write-Host ("  [OK]   {0,-42} entries={1,-6} owners={2}{3}" -f $name, $entries, $owners, $note) -ForegroundColor Green }
      else { Write-Host ("  [FAIL] {0,-42} exit={1} entries={2} extracted={3}" -f $name, $exit, $entries, $files) -ForegroundColor Red; $bad++ }
    }
    finally {
      $null = docker volume rm $tmp
    }
  }
  Write-Host ""
  if ($bad -gt 0) { Write-Host "=== Verify FAILED for $bad archive(s). Nothing was restored. ===" -ForegroundColor Red; exit 1 }
  Write-Host "=== Verify passed: all $($archives.Count) archives restore cleanly ===" -ForegroundColor Cyan
  if (-not $Force) { exit 0 }
}

# 3) Force: replace live volume contents
if ($Force) {
  $users = @()
  foreach ($a in $archives) {
    $name = $a.Name -replace '\.tar\.gz$', ''
    $users += @(docker ps --filter "volume=$name" --format "{{.Names}}")
  }
  $users   = @($users | Where-Object { $_ } | Sort-Object -Unique)
  $storage = @($users | Where-Object { $_ -match $storagePattern })
  $apps    = @($users | Where-Object { $_ -notmatch $storagePattern })

  if ($users.Count -gt 0) {
    Write-Host "Stopping containers that use these volumes: $($users -join ', ')" -ForegroundColor Yellow
    if ($apps.Count -gt 0)    { $null = docker stop $apps }
    if ($storage.Count -gt 0) { $null = docker stop $storage }
  }
  try {
    foreach ($a in $archives) {
      $name = $a.Name -replace '\.tar\.gz$', ''
      if (-not ($liveVolumes -contains $name)) {
        $i = $name.IndexOf('_')
        $null = docker volume create --label "com.docker.compose.project=$($name.Substring(0, $i))" --label "com.docker.compose.volume=$($name.Substring($i + 1))" $name
      }
      # gzip -t first, so a damaged archive can never wipe the live volume
      $cmd = "gzip -t /backup/$($a.Name) && find /data -mindepth 1 -delete && tar xzf /backup/$($a.Name) -C /data"
      $null = docker run --rm -v "${name}:/data" -v "${volDirFwd}:/backup:ro" $Image sh -c $cmd
      $exit = $LASTEXITCODE
      if ($exit -eq 0) { Write-Host "  [OK]   restored $name" -ForegroundColor Green }
      else { Write-Host ("  [FAIL] {0} exit={1}" -f $name, $exit) -ForegroundColor Red; $bad++ }
    }
    if ($RestoreEnv) {
      $envSrc = Join-Path $src ".env"
      if (Test-Path $envSrc) {
        if (Test-Path ".env") { Copy-Item ".env" (".env.before-restore-" + (Get-Date -Format "yyyyMMdd-HHmmss")) }
        Copy-Item $envSrc ".env" -Force
        Write-Host "  [OK]   .env restored (previous copy kept as .env.before-restore-*)" -ForegroundColor Yellow
      }
      else { Write-Host "  [--]   this backup has no .env" -ForegroundColor Yellow }
    }
  }
  finally {
    if ($users.Count -gt 0) {
      Write-Host "Starting those containers again (storage first) ..." -ForegroundColor Yellow
      if ($storage.Count -gt 0) { $null = docker start $storage }
      if ($apps.Count -gt 0)    { $null = docker start $apps }
    }
  }
  Write-Host ""
  if ($bad -eq 0) { Write-Host "=== Restore done: $($archives.Count) volumes ===" -ForegroundColor Cyan }
  else { Write-Host "=== Restore finished with $bad failure(s) ===" -ForegroundColor Red }
  Write-Host "If .env was restored, recreate the stacks so they pick it up (for example .\scripts\start.ps1 core)."
  Write-Host "Wazuh TLS certs are in the backup under config\wazuh\config\wazuh_indexer_ssl_certs, or run .\scripts\gen_wazuh_certs.ps1."
  if ($bad -gt 0) { exit 1 }
}
