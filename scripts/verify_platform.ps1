# verify_platform.ps1 - full health and correctness check of the whole OSINT lab.
#
#   .\scripts\verify_platform.ps1               # everything that is running
#   .\scripts\verify_platform.ps1 -SkipE2E      # no live event through the chain
#   .\scripts\verify_platform.ps1 -Quick        # our unit tests only, no containers
#   .\scripts\verify_platform.ps1 -PurgeDead    # also empty the dead-letter queues
#
# It checks the platform as a whole, not only the pipeline and connector:
#   0. configuration
#   1. containers
#   2. storage layer      Elasticsearch, MongoDB, MinIO, Redis  (auth + real data)
#   3. message broker     RabbitMQ exchanges, queues, dead letters
#   4. OpenCTI            API, worker, registered connectors, entity counts
#   5. supporting         Kibana, NiFi, and the legacy seeder files
#   6. our test suites    pipeline unit, storage integration, connector
#   7. end to end         one marked event from collector to OpenCTI
#
# Read-only, except step 7 which sends test events, and -PurgeDead.

param(
    [switch]$SkipE2E,
    [switch]$Quick,
    [switch]$PurgeDead
)

$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$compose = @(
    "-f", "docker-compose.yml",
    "-f", "compose/docker-compose.ti.yml",
    "-f", "compose/docker-compose.pipeline.yml",
    "-f", "compose/docker-compose.connector.yml"
)

$script:passed = 0; $script:failed = 0; $script:warned = 0; $script:skipped = 0

function Section($t) {
    Write-Host ""
    Write-Host ("=" * 72) -ForegroundColor DarkGray
    Write-Host "  $t" -ForegroundColor Cyan
    Write-Host ("=" * 72) -ForegroundColor DarkGray
}
function Pass($m) { Write-Host "  [ OK ]  $m" -ForegroundColor Green;  $script:passed++ }
function Fail($m) { Write-Host "  [FAIL]  $m" -ForegroundColor Red;    $script:failed++ }
function Warn($m) { Write-Host "  [WARN]  $m" -ForegroundColor Yellow; $script:warned++ }
function Skip($m) { Write-Host "  [SKIP]  $m" -ForegroundColor DarkYellow; $script:skipped++ }
function Info($m) { Write-Host "          $m" -ForegroundColor DarkGray }

function Get-EnvValue($name) {
    if (-not (Test-Path ".env")) { return $null }
    foreach ($line in Get-Content ".env") {
        if ($line -match "^\s*$name\s*=\s*(.*)$") { return $Matches[1].Trim() }
    }
    return $null
}

function Invoke-In($service, $cmd) {
    # Run a command inside a container and return its output as one string.
    $out = docker compose @compose exec -T $service sh -c $cmd 2>&1 | Out-String
    return $out
}

function Test-Running($name) {
    $running = @(docker ps --format "{{.Names}}")
    return $running -contains $name
}

# ===========================================================================
Section "0. configuration"
# ===========================================================================

if (-not (Test-Path ".env")) { Fail ".env missing - run .\scripts\install.ps1"; exit 1 }
Pass ".env found"

$mongoUser = Get-EnvValue "MONGO_INITDB_ROOT_USERNAME"
$mongoPass = Get-EnvValue "MONGO_INITDB_ROOT_PASSWORD"
$mongoDb   = Get-EnvValue "MONGO_DB"; if (-not $mongoDb) { $mongoDb = "osint" }
$esPass    = Get-EnvValue "ELASTIC_PASSWORD"
$connId    = Get-EnvValue "CONNECTOR_PIPELINE_ID"
$octiToken = Get-EnvValue "OPENCTI_ADMIN_TOKEN"
$minioUser = Get-EnvValue "MINIO_ROOT_USER"
$minioPass = Get-EnvValue "MINIO_ROOT_PASSWORD"

foreach ($pair in @(
    @{n="CONNECTOR_PIPELINE_ID"; v=$connId},
    @{n="MONGO credentials";     v=$(if ($mongoUser -and $mongoPass) {"set"} else {$null})},
    @{n="ELASTIC_PASSWORD";      v=$esPass},
    @{n="OPENCTI_ADMIN_TOKEN";   v=$octiToken},
    @{n="MINIO credentials";     v=$(if ($minioUser -and $minioPass) {"set"} else {$null})}
)) {
    if ($pair.v) { Pass "$($pair.n) present" } else { Fail "$($pair.n) missing from .env" }
}

# ===========================================================================
if (-not $Quick) {
Section "1. containers"
# ===========================================================================

$core = [ordered]@{
    "osint-lab-elasticsearch-1"     = "search + index (OpenCTI's store)"
    "osint-lab-mongodb-1"           = "our event store"
    "osint-lab-minio-1"             = "object storage"
    "osint-lab-redis-1"             = "cache (OpenCTI)"
    "osint-lab-rabbitmq-1"          = "message broker"
    "osint-lab-opencti-1"           = "platform"
    "osint-lab-opencti-worker-1"    = "ingestion worker"
    "osint-lab-pipeline-service-1"  = "our pipeline"
    "osint-lab-connector-service-1" = "our connector"
}
foreach ($name in $core.Keys) {
    if (Test-Running $name) { Pass "$name  -  $($core[$name])" }
    else { Fail "$name is NOT running  -  $($core[$name])" }
}

$optional = [ordered]@{
    "osint-lab-kibana-1"       = "dashboards"
    "osint-lab-nifi-1"         = "flow processing (unused so far)"
    "osint-lab-mock-collector-1" = "placeholder collector"
    "osint-lab-misp-core-1"    = "MISP (separate profile)"
}
foreach ($name in $optional.Keys) {
    if (Test-Running $name) { Info "running (optional): $name  -  $($optional[$name])" }
    else { Info "stopped (optional): $name  -  $($optional[$name])" }
}

# ===========================================================================
Section "2. storage layer"
# ===========================================================================

# --- Elasticsearch ---
if (Test-Running "osint-lab-elasticsearch-1") {
    $health = Invoke-In "elasticsearch" "curl -s -u elastic:$esPass http://localhost:9200/_cluster/health"
    if ($health -match '"status"\s*:\s*"(green|yellow)"') {
        Pass "Elasticsearch cluster is $($Matches[1]) and authentication works"
    } elseif ($health -match "security_exception|unauthorized") {
        Fail "Elasticsearch rejected the password in .env"
    } else {
        Fail "Elasticsearch health check failed"
        Info ($health.Trim() -split "`n" | Select-Object -First 2)
    }

    $indices = Invoke-In "elasticsearch" "curl -s -u elastic:$esPass 'http://localhost:9200/_cat/indices?h=index,docs.count&s=index'"
    $octiIdx = @($indices -split "`n" | Where-Object { $_ -match "^opencti" })
    $tiIdx   = @($indices -split "`n" | Where-Object { $_ -match "^ti-" })

    if ($octiIdx.Count -gt 0) { Pass "OpenCTI indices present ($($octiIdx.Count))" }
    else { Fail "no opencti_* indices - OpenCTI has never written to Elasticsearch" }

    if ($tiIdx.Count -gt 0) {
        Info "lab indices (filled by the OLD seed.py, not by our chain):"
        foreach ($line in $tiIdx) { Info "    $($line.Trim())" }
    } else {
        Info "no ti-* indices yet (the old seeder has not run, or they were removed)"
    }
    Warn "our pipeline does not write to ti-events - the Kibana dashboard shows seeder data only"
} else {
    Skip "Elasticsearch is not running"
}

# --- MongoDB ---
if (Test-Running "osint-lab-mongodb-1") {
    $js = "const d=db.getSiblingDB('$mongoDb');" +
          "print('events='+d.events.countDocuments()+" +
          "' dedup='+d.dedup.countDocuments()+" +
          "' indicators='+d.indicators.countDocuments()+" +
          "' dedup_ledger='+d.dedup_ledger.countDocuments());"
    $counts = docker compose @compose exec -T mongodb mongosh -u $mongoUser -p $mongoPass `
        --authenticationDatabase admin --quiet --eval $js 2>&1 | Out-String

    if ($counts -match "events=(\d+) dedup=(\d+) indicators=(\d+) dedup_ledger=(\d+)") {
        Pass "MongoDB authentication works"
        Info "ours   : events=$($Matches[1])  dedup=$($Matches[2])"
        Info "seeder : indicators=$($Matches[3])  dedup_ledger=$($Matches[4])"
        if ([int]$Matches[1] -eq 0) { Warn "no events stored yet" }
    } else {
        Fail "MongoDB query failed"
        Info ($counts.Trim() -split "`n" | Select-Object -First 2)
    }
} else { Skip "MongoDB is not running" }

# --- MinIO + MongoDB detail (via a tool file: inline python loses its quotes
# passing through PowerShell and docker exec) ---
if (Test-Running "osint-lab-minio-1") {
    $st = docker compose @compose exec -T pipeline-service python tools/storage_status.py 2>&1 | Out-String

    if ($st -match "MINIO unreachable") {
        Fail "MinIO is not reachable from the pipeline container"
    } elseif ($st -match "No such file") {
        Fail "tools/storage_status.py is not in the image - rebuild pipeline-service"
    } else {
        foreach ($line in ($st -split "`n")) {
            if ($line -match "BUCKET (\S+) (yes|no|error) (-?\d+)") {
                if ($Matches[2] -eq "yes") { Pass "MinIO bucket '$($Matches[1])' - $($Matches[3]) object(s)" }
                else { Fail "MinIO bucket '$($Matches[1])' is missing or unreadable" }
            }
            if ($line -match "INDEXES (\S+) (\d+)") { Info "indexes on $($Matches[1]): $($Matches[2])" }
            if ($line -match "TTL dedup (yes|no)") {
                if ($Matches[1] -eq "yes") { Pass "dedup TTL index present (the collection cannot grow forever)" }
                else { Fail "dedup has no TTL index - it will grow without bound" }
            }
        }
    }
} else { Skip "MinIO is not running" }

# --- Redis ---
if (Test-Running "osint-lab-redis-1") {
    $ping = Invoke-In "redis" "redis-cli ping"
    if ($ping -match "PONG") { Pass "Redis responds" } else { Fail "Redis did not answer PING" }
} else { Skip "Redis is not running" }

# ===========================================================================
Section "3. message broker"
# ===========================================================================

if (Test-Running "osint-lab-rabbitmq-1") {
    $ex = docker compose @compose exec -T rabbitmq rabbitmqctl list_exchanges name 2>&1 | Out-String
    foreach ($e in @("osint.collected", "osint.processed", "osint.dead")) {
        if ($ex -match [regex]::Escape($e)) { Pass "exchange $e exists" }
        else { Fail "exchange $e is missing" }
    }

    $q = docker compose @compose exec -T rabbitmq rabbitmqctl list_queues name messages consumers 2>&1 | Out-String

    foreach ($name in @("pipeline.in", "connector.in")) {
        if ($q -match "$([regex]::Escape($name))\s+(\d+)\s+(\d+)") {
            $depth = [int]$Matches[1]; $cons = [int]$Matches[2]
            if ($cons -lt 1) { Fail "$name has NO consumer - events would pile up" }
            elseif ($depth -eq 0) { Pass "$name  drained, $cons consumer(s)" }
            else { Warn "$name has $depth waiting (consumer is behind)" }
        } else { Fail "$name does not exist" }
    }

    $script:deadBefore = @{}
    foreach ($name in @("pipeline.dead", "connector.dead")) {
        if ($q -match "$([regex]::Escape($name))\s+(\d+)") {
            $depth = [int]$Matches[1]
            $script:deadBefore[$name] = $depth
            if ($depth -eq 0) { Pass "$name exists and is empty" }
            else {
                Warn "$name holds $depth message(s)"
                Info "inspect: docker compose ... exec pipeline-service python tools/inspect_dead.py $name"
                Info "(the built-in 'broken' sample is dead-lettered on purpose, one per test run)"
            }
        } else { Fail "$name does not exist - failed messages would be discarded" }
    }

    if ($PurgeDead) {
        foreach ($name in @("pipeline.dead", "connector.dead")) {
            docker compose @compose exec -T rabbitmq rabbitmqctl purge_queue $name 2>&1 | Out-Null
        }
        Info "dead-letter queues purged"
        $script:deadBefore = @{ "pipeline.dead" = 0; "connector.dead" = 0 }
    }
} else { Skip "RabbitMQ is not running" }

# ===========================================================================
Section "4. OpenCTI"
# ===========================================================================

if ((Test-Running "osint-lab-opencti-1") -and (Test-Running "osint-lab-connector-service-1")) {
    $octi = docker compose @compose exec -T connector-service python tools/platform_status.py 2>&1 | Out-String

    if ($octi -match "No such file") {
        Fail "tools/platform_status.py is not in the image - rebuild connector-service"
    } elseif ($octi -match "VERSION (\S+)") {
        Pass "OpenCTI API answers - version $($Matches[1])"
    } else {
        Fail "could not query the OpenCTI API"
        Write-Host ($octi.Trim()) -ForegroundColor DarkRed
    }

    $ours = $false
    foreach ($line in ($octi -split "`n")) {
        if ($line -match "CONNECTOR (active|inactive) (\S+) (.+)$") {
            Info "connector [$($Matches[1])] $($Matches[3].Trim())"
            if ($Matches[3] -match "OSINT Pipeline") { $ours = $true }
        }
        if ($line -match "COUNT (\S+) (\d+)$") { Info "$($Matches[1]) in OpenCTI: $($Matches[2])" }
    }
    if ($ours) { Pass "our connector is registered with OpenCTI" }
    elseif ($octi -match "VERSION") { Fail "'OSINT Pipeline' is not registered in OpenCTI" }

    if (Test-Running "osint-lab-opencti-worker-1") {
        $wlog = docker compose @compose logs --tail 40 opencti-worker 2>&1 | Out-String
        if ($wlog -match "Traceback|CRITICAL") {
            Warn "the OpenCTI worker logged errors - docker compose ... logs opencti-worker"
        } else { Pass "OpenCTI worker running with no recent errors" }
    } else { Fail "the OpenCTI worker is not running - bundles would never be ingested" }
} else { Skip "OpenCTI or the connector is not running" }

# ===========================================================================
Section "5. supporting services and legacy files"
# ===========================================================================

if (Test-Running "osint-lab-kibana-1") {
    $k = Invoke-In "kibana" "curl -s http://localhost:5601/api/status"
    if ($k -match '"level"\s*:\s*"available"') { Pass "Kibana is available" }
    else { Warn "Kibana is running but not reporting 'available' yet" }
} else { Skip "Kibana is not running" }

if (Test-Running "osint-lab-nifi-1") {
    $n = Invoke-In "nifi" "curl -ks https://localhost:8443/nifi/ -o /dev/null -w '%{http_code}'"
    if ($n -match "200|302") { Pass "NiFi responds (not used by the chain yet)" }
    else { Warn "NiFi is running but did not answer on 8443" }
} else { Skip "NiFi is not running" }

foreach ($f in @("pipeline/generate.py", "pipeline/process.py", "pipeline/seed.py", "pipeline/opencti_seed.py")) {
    if (Test-Path $f) { Pass "legacy file intact: $f" } else { Fail "legacy file MISSING: $f" }
}

if (Test-Path "pipeline/process.py") {
    $lab = python -c @"
import sys; sys.path.insert(0, 'pipeline')
import process
ok = process.is_lab_safe('ipv4','203.0.113.10') and not process.is_lab_safe('ipv4','8.8.8.8')
print('LEGACY_OK' if ok else 'LEGACY_BAD')
"@ 2>&1 | Out-String
    if ($lab -match "LEGACY_OK") { Pass "legacy process.py still behaves as designed" }
    elseif ($lab -match "LEGACY_BAD") { Fail "legacy process.py lab rule changed" }
    else { Skip "could not run legacy process.py locally (needs python on PATH)" }
}

foreach ($f in @("scripts/backup.ps1", "scripts/restore.ps1")) {
    if (Test-Path $f) { Pass "backup tooling present: $f" } else { Warn "missing: $f" }
}

}  # end -not $Quick

# ===========================================================================
Section "6. our test suites"
# ===========================================================================

function Run-Suite($title, $service, $path) {
    $out = docker compose @compose exec -T $service python $path 2>&1 | Out-String
    $ran = ([regex]::Match($out, "Ran (\d+) tests? in ([\d.]+)s")).Groups
    $count = if ($ran[1].Success) { $ran[1].Value } else { "?" }
    if ($out -match "(?m)^OK") { Pass "$title  -  $count tests passed" }
    else {
        Fail "$title"
        Write-Host ($out.Trim()) -ForegroundColor DarkRed
    }
}

if ($Quick) {
    Push-Location pipeline; $o = python tests/test_pipeline.py 2>&1 | Out-String; Pop-Location
    if ($o -match "(?m)^OK") { Pass "pipeline unit tests" } else { Fail "pipeline unit tests"; Write-Host $o }
} else {
    Run-Suite "extraction layer (regex + ordering rules)"   "pipeline-service"  "tests/test_extractors.py"
    Run-Suite "secret redaction (archive + dead letters)"  "pipeline-service"  "tests/test_redaction.py"
    Run-Suite "pipeline unit tests (logic)"                "pipeline-service"  "tests/test_pipeline.py"
    Run-Suite "storage integration (real Mongo + MinIO)"   "pipeline-service"  "tests/test_storage_integration.py"
    Run-Suite "connector tests (STIX + queue topology)"    "connector-service" "tests/test_connector.py"
}

# ===========================================================================
if (-not $Quick -and -not $SkipE2E) {
Section "7. end to end: a marked event through the whole chain"
# ===========================================================================

$js = "print(db.getSiblingDB('$mongoDb').events.countDocuments())"
$before = docker compose @compose exec -T mongodb mongosh -u $mongoUser -p $mongoPass `
    --authenticationDatabase admin --quiet --eval $js 2>&1 | Out-String
$before = [int]($before.Trim() -replace "[^\d]", "")
Info "events in MongoDB before: $before"

$send = docker compose @compose exec -T pipeline-service python tools/send_test_event.py --fresh 2>&1 | Out-String
if ($send -match "marker '([0-9a-f]{8})'") {
    $marker = $Matches[1]
    Pass "sent a unique batch (marker $marker)"
} else {
    Fail "could not send the test batch"; Write-Host $send -ForegroundColor DarkRed; $marker = $null
}

if ($marker) {
    Start-Sleep -Seconds 4

    $after = docker compose @compose exec -T mongodb mongosh -u $mongoUser -p $mongoPass `
        --authenticationDatabase admin --quiet --eval $js 2>&1 | Out-String
    $after = [int]($after.Trim() -replace "[^\d]", "")
    if ($after -gt $before) { Pass "MongoDB grew by $($after - $before) event(s)" }
    else { Fail "MongoDB did not grow - events are not being stored" }

    $logs = docker compose @compose logs --tail 250 connector-service 2>&1 | Out-String
    if ($logs -match "event sent to opencti") { Pass "the connector forwarded events" }
    else { Fail "the connector logged nothing sent" }

    # One deliberate dead letter per run: the 'broken' sample has no source.
    $q2 = docker compose @compose exec -T rabbitmq rabbitmqctl list_queues name messages 2>&1 | Out-String
    if ($q2 -match "pipeline\.dead\s+(\d+)") {
        $now = [int]$Matches[1]
        $expected = $script:deadBefore["pipeline.dead"] + 1
        if ($now -eq $expected) { Pass "dead-letter routing works (+1, the intentional 'broken' sample)" }
        elseif ($now -gt $expected) { Fail "$($now - $expected) unexpected dead letter(s) beyond the test sample" }
        else { Fail "the broken sample was NOT dead-lettered" }
    }

    Info "asking OpenCTI directly (waits for the worker)..."
    docker compose @compose exec -T connector-service python tools/find_in_opencti.py $marker --wait 60
    if ($LASTEXITCODE -eq 0) { Pass "the event is in OpenCTI - the full chain works" }
    elseif ($LASTEXITCODE -eq 1) { Fail "the event never reached OpenCTI" }
    else { Fail "could not query OpenCTI" }

    Info ""
    Info "test data carries the marker '$marker' if you want to find or delete it later"
}
}

# ===========================================================================
Section "summary"
# ===========================================================================

Write-Host "  passed:  $script:passed" -ForegroundColor Green
if ($script:warned -gt 0)  { Write-Host "  warnings:$script:warned" -ForegroundColor Yellow }
if ($script:skipped -gt 0) { Write-Host "  skipped: $script:skipped" -ForegroundColor DarkYellow }
if ($script:failed -gt 0) {
    Write-Host "  FAILED:  $script:failed" -ForegroundColor Red
    Write-Host ""
    exit 1
}
Write-Host ""
Write-Host "  the platform checks out." -ForegroundColor Green
Write-Host ""
exit 0
