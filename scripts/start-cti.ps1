# start-cti.ps1 - bring up the official OpenCTI connectors, one stage at a time.
#
# Usage: .\scripts\start-cti.ps1 <stage>   where stage is
#   base    OpenCTI Datasets   - the 250 Country entities. RUN THIS FIRST.
#   map     ransomware.live + Malpedia - the two dashboard map widgets. No key.
#   vuln    CVE (NVD) + CISA KEV        - needs NVD_API_KEY.
#   otx     AlienVault OTX              - needs OTX_API_KEY.
#   attack  MITRE ATT&CK  - 26,086 objects. Run alone, once.
#   status  what is running and what each one has logged
#   stop    stop every connector, leave the platform up
#
# WHY STAGES AND NOT ONE COMMAND
# ------------------------------
# Each connector is its own Python container on a 16 GB host that is already
# running Elasticsearch, OpenCTI, MongoDB, MinIO, RabbitMQ and Redis. Starting
# seven importers at once is how the platform starts swapping and every one of
# them looks broken at the same time. Bring them up in order, watch one settle,
# then add the next.
#
# Order matters for correctness too, not just RAM: Malpedia and ransomware.live
# attach their `targets` relationships to a Country they look up BY NAME, so the
# `base` stage has to have finished or those lookups miss and the map stays
# empty while every container reports healthy.
param([Parameter(Position = 0)][string]$Stage = "status")
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env - run .\scripts\install.ps1 first" -ForegroundColor Red; exit 1 }

# THE FILE SET MUST MATCH start.ps1, OR `up -d` DESTROYS THE PLATFORM
# ------------------------------------------------------------------
# The compose project is a single project (name: osint-lab). Every service
# declared in the files passed here gets its resolved config compared against
# the running container, and anything that differs is RECREATED.
#
# compose/docker-compose.geography.yml redeclares `opencti` with
# `image: osint-opencti:6.2.18-geography-v1` - the locally built, patched
# platform image this lab actually runs. docker-compose.ti.yml declares the
# same service with the stock `opencti/platform:${OPENCTI_VERSION}`.
#
# So passing base + ti + connectors WITHOUT geography.yml resolves opencti to
# the stock image, and `up -d` quietly recreates the platform on it - throwing
# away the geography build and the custom container, while every message on
# screen says a connector is starting. Include geography.yml whenever it
# exists, exactly as start.ps1 does.
#
# Services belonging to files NOT listed here (pipeline, connector-service,
# leakradar, reporting, misp) are orphans to this invocation. Compose leaves
# orphans alone and only warns - which is why --remove-orphans must never be
# passed in this project.
$files = @("-f", "docker-compose.yml",
           "-f", "compose/docker-compose.ti.yml",
           "-f", "compose/docker-compose.connectors.yml")
if (Test-Path "compose/docker-compose.geography.yml") {
  $files += @("-f", "compose/docker-compose.geography.yml")
}

# Compose service names per stage. Container name is "osint-lab-<service>-1".
$services = @{
  base   = @("connector-datasets")
  map    = @("connector-ransomwarelive", "connector-malpedia")
  vuln   = @("connector-cve", "connector-cisa-kev")
  otx    = @("connector-alienvault")
  attack = @("connector-mitre")
}
$names = @{}
foreach ($k in $services.Keys) { $names[$k] = @($services[$k] | ForEach-Object { "osint-lab-$_-1" }) }

# Container-state lookup that tolerates a container that does not exist.
#
# NOT `docker inspect -f '{{.State.Status}}' $n 2>$null`. With
# $ErrorActionPreference = "Stop", PowerShell turns anything a native command
# writes to stderr into a NativeCommandError and aborts the script - and
# `2>$null` does not suppress it, because the redirection applies to the
# stream, not to PowerShell's error-record wrapping. `docker inspect` on an
# absent container writes "error: no such object: ..." to stderr, which is the
# normal answer to "is this running yet?", not a failure.
#
# `docker ps -a` lists what exists and says nothing about what does not, so a
# missing container is simply an absent row. Returns $null when absent.
#
# The listing is fetched ONCE per run, not once per name: fifteen `docker ps`
# calls for five names is slow for no reason, and a container that starts
# mid-loop would make the table inconsistent with itself.
$script:PsCache = $null
# EVERY native docker call goes through this. Not a style preference - the
# reason is structural.
#
# $ErrorActionPreference = "Stop" makes Windows PowerShell wrap ANYTHING a
# native command writes to stderr in a NativeCommandError and abort the
# script. `2>$null` does not stop that, and neither does `2>&1`: the wrapping
# happens before the redirection. The only thing that works is lowering the
# preference around the call.
#
# And "stderr" here is not an error. The OpenCTI connectors write their
# structured JSON log to stderr, so `docker logs` on a perfectly healthy
# connector crashed this script at the `status` stage - a healthy container
# reporting "next run in: 6.99 days" was enough to kill it.
# -Width 8192 is not cosmetic. Merged stderr reaches the pipeline as error
# records, and Out-String renders them at the CONSOLE WIDTH by default - so one
# 400-character JSON log line came out as several, and "the last line" was a
# meaningless tail fragment ending in '"}'. Width must be larger than any log
# line we expect to read.
function Invoke-Docker {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    $out = (& docker @args 2>&1 | Out-String -Width 8192)
    return [pscustomobject]@{ Text = $out; Code = $LASTEXITCODE }
  } finally { $ErrorActionPreference = $prev }
}

# Last connector log message, as a message and not as a JSON blob.
#
# Does NOT trust line boundaries. Even with -Width above, a wrapped line is one
# newline PowerShell inserted into the middle of an object, and no amount of
# splitting recovers it. So the whole blob is searched for complete JSON
# objects across newlines, and internal whitespace is collapsed afterwards -
# which reassembles a wrapped object wherever the break landed.
function Get-ConnectorStatusLine($name) {
  $raw = (Invoke-Docker logs $name --tail 4).Text
  if (-not $raw) { return $null }

  $line = $null
  $matches = [regex]::Matches($raw, '\{\s*"timestamp".*?\}\s*$', 'Singleline, Multiline')
  if ($matches.Count -eq 0) {
    $matches = [regex]::Matches($raw, '\{\s*"timestamp".*?"\}', 'Singleline')
  }
  if ($matches.Count -gt 0) {
    $candidate = $matches[$matches.Count - 1].Value -replace '\s+', ' '
    try {
      $o = $candidate | ConvertFrom-Json
      if ($o.message) {
        $line = [string]$o.message
        if ($o.attributes) {
          # The useful detail usually lives here - which family, which error.
          $detail = ($o.attributes.PSObject.Properties |
                     ForEach-Object { "$($_.Name)=$($_.Value)" }) -join " "
          if ($detail) { $line = "$line  ($detail)" }
        }
        if ($o.level -and $o.level -ne "INFO") { $line = "[$($o.level)] $line" }
      }
    } catch { }
  }

  if (-not $line) {
    # Not JSON at all, or unrecoverable: show the last non-empty line as-is
    # rather than nothing, but say so, so a fragment is never mistaken for
    # the whole message.
    $fallback = ($raw -split "`r?`n" | Where-Object { $_ -match '\S' } | Select-Object -Last 1)
    if ($fallback) { $line = "(unparsed) " + $fallback.Trim() }
  }
  if ($line -and $line.Length -gt 160) { $line = $line.Substring(0, 160) + "..." }
  return $line
}

function Get-DockerTable {
  if ($null -ne $script:PsCache) { return $script:PsCache }

  $r = Invoke-Docker ps -a --format "{{.Names}}`t{{.State}}`t{{.Status}}"
  $raw = $r.Text; $code = $r.Code

  # The exit code, not the wording. `docker ps -a` returns 0 whenever it could
  # talk to the daemon - including when the answer is an empty list - and
  # non-zero only when it could not list at all (daemon down, bad template).
  # Matching on the message text instead would miss "failed to connect ... no
  # such file or directory", and then every container would read as absent and
  # this script would tell you to run `base` while base was already running:
  # a silent wrong answer, worse than the crash this function replaced.
  if ($code -ne 0) {
    Write-Host "Cannot read the container list from docker:" -ForegroundColor Red
    Write-Host "  $($raw.Trim())" -ForegroundColor DarkGray
    Write-Host "Is Docker Desktop running?" -ForegroundColor Yellow
    exit 1
  }

  $table = @{}
  foreach ($line in $raw -split "`r?`n") {
    $parts = $line -split "`t"
    if ($parts.Count -ge 3 -and $parts[0].Trim()) { $table[$parts[0].Trim()] = $parts[1].Trim() }
  }
  $script:PsCache = $table
  return $table
}
function Get-ContainerState($name) {
  $t = Get-DockerTable
  if ($t.ContainsKey($name)) { return $t[$name] }
  return $null
}

function Require-Key($name, $where) {
  if ((Get-Content ".env" -Raw) -notmatch "(?m)^\s*$name\s*=\s*\S") {
    Write-Host "$name is missing from .env - this stage cannot start." -ForegroundColor Red
    Write-Host "  Get one free at $where, then add to .env:" -ForegroundColor Yellow
    Write-Host "      $name=<your key>" -ForegroundColor Yellow
    exit 1
  }
}

if ($Stage -eq "status") {
  Write-Host "`nConnectors:" -ForegroundColor Cyan
  $any = $false
  foreach ($stage in $names.Keys | Sort-Object) {
    foreach ($n in $names[$stage]) {
      $state = Get-ContainerState $n
      if (-not $state) { continue }
      $any = $true
      $colour = if ($state -eq "running") { "Green" } else { "Yellow" }
      Write-Host ("  {0,-8} {1,-42} {2}" -f $stage, $n, $state) -ForegroundColor $colour
      $line = Get-ConnectorStatusLine $n
      if ($line) {
        $c = if ($line -match '^\[ERROR\]|^\[CRITICAL\]') { "Red" } else { "DarkGray" }
        Write-Host "           $line" -ForegroundColor $c
      }
    }
  }
  if (-not $any) { Write-Host "  (none running - start with: .\scripts\start-cti.ps1 base)" -ForegroundColor DarkGray }
  Write-Host "`nWhat the homepage map needs: the 'map' stage, after 'base' has finished." -ForegroundColor DarkGray
  # Single quotes: in a double-quoted string the backtick is PowerShell's
  # escape character, so "`targets`" printed as a TAB followed by "argets".
  Write-Host 'It counts `targets` relationships to a Country over the LAST THREE MONTHS,' -ForegroundColor DarkGray
  Write-Host "measured against start_time OR created_at - whichever your own" -ForegroundColor DarkGray
  Write-Host "dashboard time field selects. Malpedia writes its victim relationships" -ForegroundColor DarkGray
  Write-Host "with NO start_time, and OpenCTI stores a missing start_time as" -ForegroundColor DarkGray
  Write-Host "1970-01-01, which is outside every window. So on 'functional' those" -ForegroundColor DarkGray
  Write-Host "relationships never appear, however long the connector runs." -ForegroundColor DarkGray
  Write-Host "`nRun  .\scripts\map_status.ps1  - it counts both and names the cause.`n" -ForegroundColor DarkGray
  exit 0
}

if ($Stage -eq "stop") {
  # Only stop what exists, for the same reason Get-ContainerState exists:
  # `docker stop` on an absent name writes to stderr and aborts the script.
  $present = @()
  foreach ($n in ($names.Values | ForEach-Object { $_ })) {
    if (Get-ContainerState $n) { $present += $n }
  }
  if ($present.Count -eq 0) {
    Write-Host "No connectors are running." -ForegroundColor DarkGray
    exit 0
  }
  $null = Invoke-Docker stop @present
  Write-Host "Connectors stopped ($($present.Count)). The platform is untouched." -ForegroundColor Cyan
  exit 0
}

if (-not $names.ContainsKey($Stage)) {
  Write-Host "Unknown stage '$Stage' (use base|map|vuln|otx|attack|status|stop)" -ForegroundColor Red
  exit 1
}

if ($Stage -eq "vuln")  { Require-Key "NVD_API_KEY" "nvd.nist.gov/developers/request-an-api-key" }
if ($Stage -eq "otx")   { Require-Key "OTX_API_KEY" "otx.alienvault.com (free account -> API key)" }

# The platform has to be up: a connector that cannot reach OpenCTI retries in a
# loop and its log reads like a broken connector rather than a missing platform.
# Reuse the one table already fetched, rather than a second raw `docker ps`.
if ((Get-ContainerState "osint-lab-opencti-1") -ne "running") {
  Write-Host "OpenCTI is not running. Start it first:  .\scripts\start.ps1 full" -ForegroundColor Red
  exit 1
}

if ($Stage -eq "base") {
  Write-Host "Reference data first: this creates the Country entities the map resolves against." -ForegroundColor Cyan
} elseif ($Stage -eq "map") {
  $datasets = Get-ContainerState "osint-lab-connector-datasets-1"
  if (-not $datasets) {
    Write-Host "The 'base' stage has never run. Malpedia and ransomware.live resolve a" -ForegroundColor Yellow
    Write-Host "country BY NAME, so without those entities the map stays empty while" -ForegroundColor Yellow
    Write-Host "everything looks healthy. Run:  .\scripts\start-cti.ps1 base" -ForegroundColor Yellow
    exit 1
  }
} elseif ($Stage -eq "attack") {
  Write-Host "MITRE ATT&CK is ~26,000 objects and ~21,000 relationships in one bundle." -ForegroundColor Yellow
  Write-Host "Let it finish before starting another stage." -ForegroundColor Yellow
}

Write-Host "Starting stage: $Stage" -ForegroundColor Cyan

# Named services + --no-deps, not `--profile X up -d` on its own.
#
# `--profile X up -d` means "converge every service this invocation can see",
# which includes Elasticsearch, OpenCTI, Mongo, RabbitMQ and the rest. That is
# how a one-line file-set mistake turns a connector start into a platform
# rebuild. Naming the two or three connector services and passing --no-deps
# makes that structurally impossible: compose creates exactly these and
# nothing else, whatever the file set resolves to.
#
# --no-deps skips the `depends_on: opencti: service_healthy` gate, which is
# safe here only because the check above already confirmed opencti is running.
$svc = $services[$Stage]

# Not routed through Invoke-Docker: that captures output, and compose's pull
# and progress display is the one thing here worth watching live. The
# preference is lowered the same way, because compose writes its progress to
# stderr - but the exit code is still checked, so a real failure is loud.
$prev = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try   { docker compose @files --profile $Stage up -d --no-deps @svc; $code = $LASTEXITCODE }
finally { $ErrorActionPreference = $prev }
if ($code -ne 0) { Write-Host "Start failed." -ForegroundColor Red; exit 1 }

Write-Host "`nWatch it settle:" -ForegroundColor Cyan
foreach ($n in $names[$Stage]) { Write-Host "    docker logs -f $n" -ForegroundColor DarkGray }
Write-Host "    .\scripts\start-cti.ps1 status`n" -ForegroundColor DarkGray
