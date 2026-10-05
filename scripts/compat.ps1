# compat.ps1 - one tool for "will an upgrade break this, and is anything
# already broken without saying so".
#
#   .\scripts\compat.ps1                      كل الفحوص
#   .\scripts\compat.ps1 -Only versions       إصدارات فقط
#   .\scripts\compat.ps1 -Only schema         حقول GraphQL فقط
#   .\scripts\compat.ps1 -Only runs           كاشف الفشل الصامت فقط
#   .\scripts\compat.ps1 -DryRun 6.4.2        بروفة ترقية، لا تلمس الشغّال
#
# WHY ONE TOOL AND NOT FOUR
# -------------------------
# Every check here reads the same file: compat/manifest.json. That file is the
# only place a coupling is declared. Four separate scripts would mean four
# places to forget to update, which is the failure this is meant to prevent.
#
# THE FOUR FAILURE CLASSES IT COVERS
# ----------------------------------
#   versions  the platform and the connectors drifting apart (pycti is bound to
#             the platform's GraphQL API), and a compose file that pins a
#             version by hand instead of following OPENCTI_VERSION.
#   schema    a GraphQL field this project calls disappearing in a new release.
#             Checked by introspection, not by calling it and hoping.
#   runs      a connector reporting SUCCESS while importing nothing. No version
#             pin protects against this: the upstream source changes shape on
#             its own schedule. This is the class that cost us a week with
#             ransomware.live, and it is the reason this tool exists.
#   dryrun    whether the patches still apply to a target version, built to
#             throwaway tags, before anything real is changed.
param(
  [ValidateSet("all", "versions", "schema", "runs")][string]$Only = "all",
  [string]$DryRun = ""
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$script:Problems = 0
$script:Warnings = 0
function Fail($m) { Write-Host "  [FAIL] $m" -ForegroundColor Red;    $script:Problems++ }
function Warn($m) { Write-Host "  [WARN] $m" -ForegroundColor Yellow; $script:Warnings++ }
function Good($m) { Write-Host "  [ ok ] $m" -ForegroundColor Green }
function Info($m) { Write-Host "         $m" -ForegroundColor DarkGray }
function Head($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }

# ---------------------------------------------------------------- manifest
$manifestPath = Join-Path $root "compat/manifest.json"
if (-not (Test-Path $manifestPath)) {
  Write-Host "compat/manifest.json is missing - nothing declares what to check." -ForegroundColor Red
  exit 1
}
$mf = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json

# ---------------------------------------------------------------- docker
# Same reason as start-cti.ps1: with $ErrorActionPreference = "Stop", anything
# a native command writes to stderr becomes a NativeCommandError and kills the
# script, and `2>$null` does not prevent it. Lower it around the call only.
function Invoke-Docker {
  $prev = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    $out = (& docker @args 2>&1 | Out-String -Width 8192)
    return [pscustomobject]@{ Text = $out; Code = $LASTEXITCODE }
  } finally { $ErrorActionPreference = $prev }
}

# ---------------------------------------------------------------- graphql
$envText = Get-Content ".env" -Raw
function Get-EnvValue($name) {
  $m = [regex]::Match($envText, "(?m)^\s*$name\s*=\s*(.+?)\s*$")
  if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
$token = Get-EnvValue "OPENCTI_ADMIN_TOKEN"
$port  = Get-EnvValue "OPENCTI_PORT"; if (-not $port) { $port = "8080" }
$bind  = Get-EnvValue "BIND_ADDR"
if (-not $bind -or $bind -eq "0.0.0.0") { $bind = "127.0.0.1" }
$uri = "http://${bind}:${port}/graphql"

# Variables are sent as a hand-built JSON string: Windows PowerShell 5.1
# serialises a single-element array as a bare scalar, so ConvertTo-Json would
# turn ["Country"] into "Country" and GraphQL would reject the query for a
# reason that has nothing to do with compatibility.
function Invoke-CTI($query, $variablesJson, [switch]$Soft) {
  if (-not $variablesJson) { $variablesJson = "{}" }
  $q = ($query -replace "`r?`n", " ") -replace '"', '\"'
  $body = '{"query":"' + $q + '","variables":' + $variablesJson + '}'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
  try {
    $r = Invoke-RestMethod -Uri $uri -Method Post -ContentType "application/json" `
           -Headers @{ Authorization = "Bearer $token" } -Body $bytes -TimeoutSec 90
  } catch {
    if ($Soft) { return $null }
    Write-Host "Cannot reach OpenCTI at $uri - is the platform up?" -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor DarkGray
    exit 1
  }
  if ($r.errors) {
    if ($Soft) { return $null }
    Write-Host "OpenCTI rejected a query: $($r.errors[0].message)" -ForegroundColor Red
    exit 1
  }
  return $r.data
}

# ================================================================ 1. VERSIONS
function Check-Versions {
  Head "1. VERSIONS"

  $declared = Get-EnvValue $mf.platform.env_var
  $live = $null
  $about = Invoke-CTI 'query{ about{ version } }' '{}' -Soft
  if ($about) { $live = $about.about.version }

  Info "declared in .env : $declared"
  if ($live) { Info "running platform : $live" } else { Warn "could not read the live platform version" }

  if ($live -and $declared -and $live -ne $declared) {
    Fail "the running platform is $live but .env says $declared"
    Info "every connector image is built from OPENCTI_VERSION, so they are now"
    Info "talking to a platform they were not pinned against."
  } elseif ($live -and $declared) {
    Good "platform matches .env ($live)"
  }

  if ($declared -ne $mf.platform.verified_against) {
    Warn "every GraphQL field in the manifest was verified against $($mf.platform.verified_against), not $declared"
    Info "run:  .\scripts\compat.ps1 -Only schema    to find out what moved"
  }

  # The trap: a compose file that writes the version by hand. It will not
  # follow OPENCTI_VERSION, so bumping .env moves the connectors and leaves
  # that service behind - silently, because compose reports success.
  Write-Host ""
  foreach ($img in $mf.images) {
    if (-not (Test-Path $img.file)) { Warn "$($img.file) not found"; continue }
    $text = Get-Content $img.file -Raw
    $hard = [regex]::Matches($text, '(?m)^\s*image:\s*(\S*?\d+\.\d+\.\d+\S*)\s*$')
    $usesEnv = $text -match 'image:\s*\S*\$\{OPENCTI_VERSION\}'
    if ($img.pinning -eq "hardcoded" -or ($hard.Count -gt 0 -and -not $usesEnv)) {
      Warn "$($img.service): version hardcoded in $($img.file)"
      if ($img.risk) { Info $img.risk }
      foreach ($h in $hard) { Info "  -> $($h.Groups[1].Value)" }
    } else {
      Good "$($img.service): follows OPENCTI_VERSION"
    }
  }

  # pycti is the actual coupling. Read it from inside each running connector
  # rather than trusting the image tag.
  Write-Host ""
  $table = (Invoke-Docker ps --format "{{.Names}}").Text
  $names = @($table -split "`r?`n" | Where-Object { $_ -match '^osint-lab-connector-' })
  if ($names.Count -eq 0) {
    Info "no connector containers are running - skipping the pycti check"
    return
  }
  foreach ($n in $names) {
    $n = $n.Trim()
    $r = Invoke-Docker exec $n python -c "import pycti,sys;sys.stdout.write(pycti.__version__)"
    $v = ($r.Text -split "`r?`n" | Where-Object { $_ -match '^\d+\.\d+' } | Select-Object -First 1)
    if (-not $v) { Warn "$n : could not read pycti version"; continue }
    $v = $v.Trim()
    if ($live -and $v -ne $live) {
      Fail "$n : pycti $v vs platform $live"
      Info "pycti speaks the platform's GraphQL API. A mismatch fails on specific"
      Info "mutations, not at startup - the connector will look healthy."
    } else {
      Good "$n : pycti $v"
    }
  }
}

# ================================================================ 2. SCHEMA
function Check-Schema {
  Head "2. GRAPHQL FIELDS"
  Info "$($mf.graphql.Count) fields declared in the manifest, checked by introspection"
  Write-Host ""

  # Group by type so each type costs one introspection query, not one per field.
  $byType = @{}
  foreach ($g in $mf.graphql) {
    if (-not $byType.ContainsKey($g.type)) { $byType[$g.type] = @() }
    $byType[$g.type] += $g
  }

  foreach ($typeName in ($byType.Keys | Sort-Object)) {
    $vars = '{"n":"' + $typeName + '"}'
    $d = Invoke-CTI 'query($n:String!){ __type(name:$n){ name fields{ name } } }' $vars -Soft
    if (-not $d -or -not $d.__type) {
      Fail "type $typeName does not exist any more"
      foreach ($g in $byType[$typeName]) { Info "used by $($g.used_by) -> $($g.field)" }
      continue
    }
    $present = @($d.__type.fields | ForEach-Object { $_.name })
    foreach ($g in $byType[$typeName]) {
      if ($present -contains $g.field) {
        Good "$typeName.$($g.field)"
      } else {
        Fail "$typeName.$($g.field) is GONE  (used by $($g.used_by))"
      }
    }
  }
}

# ================================================================ 3. RUNS
function Check-Runs {
  Head "3. SILENT FAILURE (success with nothing imported)"
  Info "a connector can finish 'complete' with zero objects and look perfectly healthy."
  Info "one such run is normal - the source may have nothing new. A RUN of them is a bug."
  Write-Host ""

  $threshold = [int]$mf.empty_run.consecutive_threshold
  $lookBack  = [int]$mf.empty_run.look_back_runs

  $q = 'query{ connectors{ id name active connector_info{ last_run_datetime } works(status:"complete"){ id completed_number completed_time tracking{ import_processed_number import_expected_number } errors{ message } } } }'
  $d = Invoke-CTI $q '{}' -Soft
  if (-not $d) { Warn "could not read connector works"; return }

  # Real container names, so the hint below is a command that actually runs.
  # Deriving one from the connector's display name produces
  # "osint-lab-ransomwarelive-1", which does not exist - the container is
  # "osint-lab-connector-ransomwarelive-1". Match, do not guess.
  $running = @((Invoke-Docker ps -a --format "{{.Names}}").Text -split "`r?`n" |
               Where-Object { $_ -match '\S' } | ForEach-Object { $_.Trim() })
  function Find-Container($displayName) {
    $key = ($displayName -replace '[^a-zA-Z0-9]', '').ToLower()
    if (-not $key) { return $null }
    foreach ($n in $running) {
      if (($n -replace '[^a-zA-Z0-9]', '').ToLower() -like "*$key*") { return $n }
    }
    return $null
  }

  $any = $false
  foreach ($c in $d.connectors) {
    $works = @($c.works)
    if ($works.Count -eq 0) { continue }
    $any = $true

    $recent = @($works | Sort-Object { $_.completed_time } -Descending | Select-Object -First $lookBack)

    # completed_number is the platform's own count of what the work delivered.
    # tracking.import_processed_number is the worker's view. Either being zero
    # on a completed work means nothing landed.
    $streak = 0
    foreach ($w in $recent) {
      $n = $w.completed_number
      if ($null -eq $n) { $n = $w.tracking.import_processed_number }
      if ($null -eq $n) { break }
      if ([int]$n -eq 0) { $streak++ } else { break }
    }

    $errors = @($recent | Where-Object { $_.errors -and $_.errors.Count -gt 0 })
    $lastCount = if ($recent[0].completed_number -ne $null) { $recent[0].completed_number } else { "?" }

    if ($streak -ge $threshold) {
      Fail ("{0}: {1} consecutive successful runs imported NOTHING" -f $c.name, $streak)
      Info "this is the signature of an upstream format change, not a crash."
      $container = Find-Container $c.name
      if ($container) {
        Info "check:  docker logs --tail 50 $container"
      } else {
        Info "no running container matches '$($c.name)' - it may be stopped."
      }
      if ($errors.Count -gt 0) { Info "last error: $($errors[0].errors[0].message)" }
    } elseif ($streak -gt 0) {
      Warn ("{0}: last {1} run(s) imported nothing (threshold {2})" -f $c.name, $streak, $threshold)
    } else {
      Good ("{0}: last run imported {1}" -f $c.name, $lastCount)
    }
  }
  if (-not $any) { Info "no completed works recorded yet - run a connector first" }
}

# ================================================================ 4. DRY RUN
function Check-DryRun($target) {
  Head "4. UPGRADE DRY RUN -> $target"
  Info "builds the patched images against $target under throwaway tags."
  Info "nothing running is touched, .env is not modified, no image is replaced."
  Write-Host ""

  $stamp = "compat-dryrun-" + (Get-Date -Format "yyyyMMddHHmmss")
  $built = @()

  foreach ($p in $mf.patches) {
    if ($p.name -eq "ransomwarelive-dateparse") {
      $tag = "osint-dryrun-ransomwarelive:$stamp"
      Info "building $($p.name) ..."
      $df = @"
FROM opencti/connector-ransomwarelive:$target
COPY connectors-custom/ransomwarelive/patch_dates.py /tmp/p.py
RUN python3 /tmp/p.py $($p.target)
"@
      $tmp = Join-Path $env:TEMP "compat-$stamp-rwlive.Dockerfile"
      Set-Content -LiteralPath $tmp -Value $df -Encoding ASCII
      $r = Invoke-Docker build -f $tmp -t $tag .
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      if ($r.Code -eq 0) {
        Good "$($p.name): the three anchors still apply on $target"
        $built += $tag
      } else {
        Fail "$($p.name): does NOT apply on $target"
        Info "rebase cost: $($p.rebase_cost) - $($p.why)"
        foreach ($l in ($r.Text -split "`r?`n" | Where-Object { $_ -match 'patch_dates:' })) { Info $l.Trim() }
      }
    }
    elseif ($p.name -eq "opencti-front-geography") {
      $tag = "osint-dryrun-opencti:$stamp"
      Info "building $($p.name) ..."
      $df = @"
FROM opencti/platform:$target
COPY opencti-custom/patch-front.cjs /tmp/p.cjs
COPY opencti-custom/geography.js /opt/opencti/public/static/osint-geography.js
COPY opencti-custom/geography.css /opt/opencti/public/static/osint-geography.css
COPY opencti-custom/countries.json /opt/opencti/public/static/osint-countries.json
RUN node /tmp/p.cjs
"@
      $tmp = Join-Path $env:TEMP "compat-$stamp-front.Dockerfile"
      Set-Content -LiteralPath $tmp -Value $df -Encoding ASCII
      $r = Invoke-Docker build -f $tmp -t $tag .
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      if ($r.Code -eq 0) {
        Good "$($p.name): applies on $target"
        $built += $tag
      } else {
        Fail "$($p.name): does NOT apply on $target"
        Info "rebase cost: $($p.rebase_cost) - $($p.why)"
        Info "this is the expensive one: new bundle name and new minified anchors."
      }
    }
  }

  # Throwaway tags are throwaway. Leaving them behind on a 16 GB host is how a
  # dry run turns into a disk problem.
  foreach ($t in $built) { $null = Invoke-Docker rmi $t }
  if ($built.Count -gt 0) { Info "removed $($built.Count) throwaway image(s)" }

  Write-Host ""
  Info "the schema check cannot be run against $target without starting it."
  Info "after upgrading, run:  .\scripts\compat.ps1 -Only schema"
}

# ================================================================ main
Write-Host "`nCompatibility check - compat/manifest.json" -ForegroundColor Cyan

if ($DryRun) {
  Check-DryRun $DryRun
} else {
  if ($Only -eq "all" -or $Only -eq "versions") { Check-Versions }
  if ($Only -eq "all" -or $Only -eq "schema")   { Check-Schema }
  if ($Only -eq "all" -or $Only -eq "runs")     { Check-Runs }
}

Write-Host ""
if ($script:Problems -gt 0) {
  Write-Host "$($script:Problems) problem(s), $($script:Warnings) warning(s)" -ForegroundColor Red
  exit 1
} elseif ($script:Warnings -gt 0) {
  Write-Host "0 problems, $($script:Warnings) warning(s)" -ForegroundColor Yellow
  exit 0
} else {
  Write-Host "everything the manifest declares is intact." -ForegroundColor Green
  exit 0
}
