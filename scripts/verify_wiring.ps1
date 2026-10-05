# verify_wiring.ps1 - does the DEPLOYED system match the code we wrote?
#
# Usage: .\scripts\verify_wiring.ps1 [-Quick] [-Stack full|leak]
#
# WHY THIS EXISTS, AND WHY THE UNIT TESTS WERE NOT ENOUGH
# --------------------------------------------------------
# Every defect that reached the user in this project got past a green test
# suite, because they were not defects in the logic. They were defects in the
# SEAMS:
#
#   * code edited on disk but never rebuilt into the image  (silent: "Running")
#   * a single-file volume mount hiding a generated file beside it
#   * a reload that only fired when a message arrived, so an idle queue
#     never reloaded at all
#   * an IP filed into the domains list, matching nothing forever
#   * an API endpoint that did not exist, answered happily by a fake server
#
# Unit tests import the source and call it directly, so they never see the
# image, the mounts, the queue, or the real API. Each of those failures is
# invisible: the container is healthy, the logs are clean, and the thing simply
# does not work.
#
# So this script checks the things that live BETWEEN the parts, and asserts on
# observable outcomes rather than on "the container is up".
#
# It changes nothing except writing (and removing) one temporary asset file
# used to prove hot-reload works.

param([switch]$Quick, [string]$Stack = "full")
$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$script:Pass = 0; $script:Fail = 0; $script:Warn = 0
function Ok   ($m) { Write-Host "  PASS  $m" -ForegroundColor Green;  $script:Pass++ }
function Bad  ($m) { Write-Host "  FAIL  $m" -ForegroundColor Red;    $script:Fail++ }
function Note ($m) { Write-Host "  WARN  $m" -ForegroundColor Yellow; $script:Warn++ }
function Head ($m) { Write-Host "`n$m" -ForegroundColor Cyan }

$pipeline  = "osint-lab-pipeline-service-1"
$connector = "osint-lab-connector-service-1"

function Running($name) {
  $state = docker inspect -f '{{.State.Running}}' $name 2>$null
  return ($state -eq "true")
}

# ============================================================
Head "1. Is the running code the code on disk?"
# The check that would have caught the biggest failure in this project, and it
# covers EVERY image we build -- not just the pipeline. The collector was left
# out at first, so its container kept running a stale image while this section
# reported green, and two freshly written tools came back "No such file".
# ============================================================
function Compare-ImageToDisk($container, $localGlob, $containerDir, $label) {
  if (-not (Running $container)) {
    Note "$label is not running - cannot compare its code"
    return
  }
  $drift = @(); $checked = 0
  Get-ChildItem $localGlob -ErrorAction SilentlyContinue | ForEach-Object {
    $local = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower()
    $inContainer = (docker exec $container sha256sum "$containerDir/$($_.Name)" 2>$null)
    if (-not $inContainer) { $drift += "$($_.Name) is missing from the image" }
    else {
      $remote = ($inContainer -split '\s+')[0]
      if ($remote -ne $local) { $drift += "$($_.Name) differs" }
    }
    $checked++
  }
  if ($checked -eq 0) { Note "$label - nothing found at $localGlob"; return }
  if ($drift.Count -eq 0) {
    Ok "$label - all $checked file(s) in the image match the source on disk"
  } else {
    Bad "$label is running DIFFERENT code from your working copy:"
    $drift | ForEach-Object { Write-Host "          - $_" -ForegroundColor Red }
    Write-Host "        The image was not rebuilt. Fix with:" -ForegroundColor Yellow
    Write-Host "            .\scripts\start.ps1 $Stack" -ForegroundColor Yellow
  }
}

Compare-ImageToDisk $pipeline  "pipeline\app\*.py"        "/app/app"   "pipeline modules"
Compare-ImageToDisk $pipeline  "pipeline\tools\*.py"      "/app/tools" "pipeline tools"
Compare-ImageToDisk "osint-lab-leakradar-collector-1" "collectors\leakradar\*.py" "/app/leakradar" "collector modules"
Compare-ImageToDisk "osint-lab-leakradar-collector-1" "collectors\tools\*.py"     "/app/tools"     "collector tools"

# ============================================================
Head "2. Are the config mounts shaped the way the code expects?"
# ============================================================
if (Running $pipeline) {
  $isDir = docker exec $pipeline sh -c "test -d /app/config && echo yes || echo no" 2>$null
  if ($isDir -match "yes") {
    Ok "/app/config is a directory (generated asset files beside assets.json are visible)"
  } else {
    Bad "/app/config is NOT a directory - assets.leakradar.json can never be seen"
  }

  $files = docker exec $pipeline sh -c "ls /app/config" 2>$null
  if ($files -match "assets\.json")            { Ok "assets.json is visible in the container" }
  else                                          { Bad "assets.json is not visible in the container" }
  if ($files -match "assets\.leakradar\.json") { Ok "assets.leakradar.json is visible in the container" }
  else { Note "assets.leakradar.json is not there yet - run: cd collectors; python tools/sync_assets.py --pull" }
}

# ============================================================
Head "3. Do the loaded assets match the files?"
# A count that silently disagrees is how 'configured but protecting nothing' looks.
# ============================================================
$expected = 0
Get-ChildItem "pipeline\config\assets*.json" -ErrorAction SilentlyContinue | ForEach-Object {
  $data = Get-Content $_.FullName -Raw | ConvertFrom-Json
  foreach ($k in @("domains","ips","emails","brands","keywords","cves")) {
    if ($data.PSObject.Properties.Name -contains $k -and $data.$k) { $expected += $data.$k.Count }
  }
}
if (Running $pipeline) {
  $logs = docker logs $pipeline --tail 200 2>&1 | Out-String
  $matches = [regex]::Matches($logs, '"monitored_assets":\s*(\d+)')
  if ($matches.Count -gt 0) {
    $loaded = [int]$matches[$matches.Count - 1].Groups[1].Value
    if ($loaded -eq $expected) {
      Ok "the pipeline has $loaded assets loaded, matching the $expected in the files"
    } else {
      Bad "the pipeline has $loaded assets loaded but the files contain $expected"
      Write-Host "        Either the image is stale, or the mount is wrong, or the" -ForegroundColor Yellow
      Write-Host "        reload has not run yet. Sections 1 and 2 say which." -ForegroundColor Yellow
    }
  } else {
    Note "no 'monitored_assets' line in the recent logs - cannot compare"
  }
}

# ============================================================
Head "4. Does adding a monitor change how the NEXT leak is scored?"
# This is the whole requirement, stated as the one observable outcome: add an
# asset, and the next event mentioning it is scored as ours. Earlier versions
# of this check watched for a log line from a background timer -- a proxy for
# the requirement, not the requirement, and it sent us chasing the mechanism
# instead of the result.
# ============================================================
if ($Quick) {
  Note "skipped (-Quick)"
} elseif (Running $pipeline) {
  $probe  = "pipeline\config\assets.wiringprobe.json"
  $domain = "probe$(Get-Random).example"
  try {
    Write-Host "        scoring a leak for $domain BEFORE monitoring it..." -ForegroundColor DarkGray
    $before = docker exec $pipeline python tools/score_probe.py $domain 2>&1 | Out-String

    # WriteAllText, not Set-Content -Encoding UTF8: the latter writes a BOM on
    # Windows PowerShell, which is exactly the bug this platform had.
    [System.IO.File]::WriteAllText(
      (Join-Path $PWD $probe),
      '{"_comment":"temporary probe from verify_wiring.ps1","domains":["' + $domain + '"]}',
      (New-Object System.Text.UTF8Encoding $false))
    Start-Sleep -Seconds 7      # past the 5s re-read guard

    Write-Host "        scoring the same leak AFTER adding it..." -ForegroundColor DarkGray
    $after = docker exec $pipeline python tools/score_probe.py $domain 2>&1 | Out-String

    if ($before -match "matched=0" -and $after -match "matched=1") {
      Ok "a newly added asset is matched on the very next leak, with no restart"
    } elseif ($before -notmatch "matched=") {
      Bad "could not score a probe leak - is tools/score_probe.py in the image?"
      Write-Host ($before -split "`n" | Select-Object -First 4) -ForegroundColor DarkGray
    } elseif ($after -match "matched=0") {
      Bad "the asset was added but the next leak still did not match it"
      Write-Host "        The file is not reaching the container, or the merge is" -ForegroundColor Yellow
      Write-Host "        not picking it up. Section 2 says which:" -ForegroundColor Yellow
      Write-Host "            docker exec $pipeline ls -la /app/config/" -ForegroundColor Yellow
    } else {
      Note "inconclusive - the probe matched even before being added"
    }
  } finally {
    Remove-Item $probe -ErrorAction SilentlyContinue
  }
}

# ============================================================
Head "5. Does a real event travel the whole chain?"
# ============================================================
if ($Quick) {
  Note "skipped (-Quick)"
} elseif ((Running $pipeline) -and (Running $connector)) {
  $before = docker exec $pipeline python tools/storage_status.py 2>&1 | Out-String
  $send   = docker exec $pipeline python tools/send_test_event.py --fresh 2>&1 | Out-String
  if ($LASTEXITCODE -eq 0) {
    Ok "a test event was published to the queue"
    Start-Sleep -Seconds 8
    $after = docker exec $pipeline python tools/storage_status.py 2>&1 | Out-String
    if ($after -ne $before) { Ok "storage changed after the event (the pipeline consumed it)" }
    else { Bad "storage is unchanged - the event was published but not processed" }
  } else {
    Bad "could not publish a test event"
    Write-Host ($send -split "`n" | Select-Object -First 3) -ForegroundColor DarkGray
  }
} else {
  Note "pipeline or connector not running - end-to-end check skipped"
}

# ============================================================
Head "6. Is anything failing quietly?"
# ============================================================
if (Running $pipeline) {
  $recent = docker logs $pipeline --since 10m 2>&1 | Out-String
  if ($recent -match "asset file could not be read") {
    Bad "an asset file cannot be parsed - its assets match NOTHING"
    Write-Host "        Usually a byte-order mark from an editor. The log names the file." -ForegroundColor Yellow
  } else {
    Ok "no unreadable asset files"
  }

  # Proof of life: an idle pipeline must still say something.
  Write-Host "        waiting ~35s for a heartbeat..." -ForegroundColor DarkGray
  $mark = Get-Date
  Start-Sleep -Seconds 35
  $since = docker logs $pipeline --since $mark.ToUniversalTime().ToString("o") 2>&1 | Out-String
  if ($since -match '"heartbeats":\s*[1-9]' -or $since -match "pipeline stats") {
    Ok "the pipeline reports in while idle (it is alive, not just quiet)"
  } else {
    Note "no heartbeat line in 35s - an idle pipeline will look identical to a dead one"
  }
}

# ============================================================
Head "7. Can the collector actually reach its source?"
# Added after a run that scored 12/12 while the collector could not resolve
# api.leakradar.io at all. Everything INSIDE the platform was wired correctly;
# nothing checked the one link that goes outside it, so the report was green
# and no data was arriving.
# ============================================================
$collector = "osint-lab-leakradar-collector-1"
if (-not (Running $collector)) {
  Note "the LeakRadar collector is not running (start with: .\scripts\start.ps1 leak)"
} else {
  $access = docker exec $collector python tools/check_access.py 2>&1 | Out-String
  if ($access -match "LeakRadar is reachable") {
    Ok "the collector can reach LeakRadar and the account works"
    foreach ($line in ($access -split "`n")) {
      if ($line -match "POINTS|MONITORS") { Write-Host "       $($line.Trim())" -ForegroundColor DarkGray }
    }
  } else {
    Bad "the collector cannot reach LeakRadar - no leaks will ever arrive"
    foreach ($line in ($access -split "`n")) {
      if ($line.Trim()) { Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow }
    }
  }

  $recent = docker logs $collector --since 10m 2>&1 | Out-String
  if ($recent -match "name resolution") {
    Bad "DNS is failing inside the collector - it is missing the egress network"
  }
}

# ============================================================
Head "8. What is switched off that you may think is on?"
# Not failures - settings that make the platform quietly do nothing.
# ============================================================
$envText = if (Test-Path ".env") { Get-Content ".env" -Raw } else { "" }
if ($envText -match '(?m)^\s*LAB_MODE\s*=\s*false') {
  Ok "LAB_MODE is off - real indicators are accepted"
} else {
  Note "LAB_MODE is ON - every real IP and domain is dropped before it can match"
}
if ($envText -match '(?m)^\s*LEAKRADAR_TOKEN\s*=\s*\S') { Ok "LEAKRADAR_TOKEN is set" }
else { Note "LEAKRADAR_TOKEN is not set - the collector cannot run" }

# ============================================================
Head "9. Would a real leak actually reach OpenCTI?"
# The one question every other section only approaches. Sections 1-8 prove the
# parts are deployed, reachable and configured; none of them proves that the
# data the API is returning TODAY survives the whole path.
#
# That gap is not hypothetical here. The LeakRadar mapping was written for
# credential records, and every notification run on the live account turned out
# to be dataset='raw_files' -- a shape with no url, no username and no indicator
# of any kind. Unit tests stayed green because they tested the shape someone had
# typed into a test file. The container was healthy. The dashboard was empty.
#
# So this runs the real collector code against the real account to build the
# messages a poll would publish, pipes them into the real normalizer, risk
# engine and asset files in the pipeline container, and asserts that something
# comes out publishable. Nothing is consumed, published or unlocked, and no
# point is spent.
# ============================================================
if (-not (Running $collector)) {
  Note "the LeakRadar collector is not running - cannot replay live data"
} elseif (-not (Running $pipeline)) {
  Note "the pipeline is not running - cannot replay live data"
} else {
  # Step one: does the collector produce messages with an asset attached?
  $previewText = docker exec $collector python tools/preview_messages.py 2>&1 | Out-String
  $preview     = $LASTEXITCODE
  if ($previewText -match "with a resolved asset:\s*(\d+)/(\d+)") {
    $resolved = [int]$Matches[1]; $totalMsgs = [int]$Matches[2]
    if ($resolved -eq $totalMsgs) {
      Ok "$totalMsgs pending leak(s); every one resolved to a monitored asset"
    } else {
      Bad "$($totalMsgs - $resolved) of $totalMsgs pending leak(s) have no monitored asset - those will dead-letter"
    }
  } elseif ($previewText -match "0 message\(s\) would be published") {
    # Not a failure: it is the normal state once everything has been ingested.
    Note "no pending leaks to replay (all runs already published, or all withheld)"
    foreach ($line in ($previewText -split "`n")) {
      if ($line -match "ERROR|WARNING|withheld") { Write-Host "       $($line.Trim())" -ForegroundColor DarkGray }
    }
  } else {
    Bad "could not preview what the collector would publish"
    foreach ($line in ($previewText -split "`n")) {
      if ($line.Trim()) { Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow }
    }
  }

  # Step two: the pipeline half, on a captured record. Always runnable, so the
  # mapping is still proven on a quiet day when the account has nothing new.
  $sample = docker exec $pipeline python tools/replay_message.py --sample raw_files 2>&1 | Out-String
  if ($sample -match "publishable 1/1") {
    if ($sample -match "score=\s*(\d+)") {
      Ok "a raw_files hit on a monitored asset scores $($Matches[1]) and reaches OpenCTI"
    } else {
      Ok "a raw_files hit on a monitored asset reaches OpenCTI"
    }
  } elseif ($sample -match "no monitored assets are loaded") {
    Bad "the pipeline has no monitored assets, so every leak would score as a stranger's"
  } else {
    Bad "a raw_files hit does NOT reach OpenCTI - the mapping for the live dataset is broken"
    foreach ($line in ($sample -split "`n")) {
      if ($line -match "DEAD LETTER|DROPPED|NOTHING MATCHED|ERROR") {
        Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow
      }
    }
  }

  # Step three: the seam between the two images. Only this catches a collector
  # whose message shape the pipeline cannot read -- the two are built and
  # deployed separately, so nothing else compares them.
  if (-not $Quick -and $preview -eq 0) {
    $json  = docker exec $collector python tools/preview_messages.py --json 2>$null | Out-String
    if ($json.Trim().StartsWith("[") -and $json.Trim() -ne "[]") {
      $chain = $json | docker exec -i $pipeline python tools/replay_message.py - 2>&1 | Out-String
      if ($chain -match "publishable (\d+)/(\d+)") {
        $good = [int]$Matches[1]; $all = [int]$Matches[2]
        if ($good -eq $all) {
          Ok "end to end: all $all live message(s) survive collector -> pipeline"
        } else {
          Bad "end to end: only $good of $all live message(s) would reach OpenCTI"
          foreach ($line in ($chain -split "`n")) {
            if ($line -match "DEAD LETTER|DROPPED|NOTHING MATCHED") {
              Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow
            }
          }
        }
      } else {
        Bad "end to end: the pipeline could not read the collector's messages"
      }
    }
  }
}

# ============================================================
Head "10. Can a published message actually be ROUTED?"
# The seam section 9 cannot see. Section 9 runs the collector's code and the
# pipeline's code and proves their SHAPES agree -- but it hands the message
# across in Python, so it never touches RabbitMQ.
#
# That gap hid a real failure twice. The collector published with
# `leakradar.leak` while the pipeline binds `collected.#`. A topic exchange does
# NOT fail on an unroutable message: RabbitMQ accepted every publish, returned
# success, and threw the message away. publish() returned True, nothing was
# logged, the container stayed healthy, and no leak ever arrived. The same bug
# was still live in the approval watcher after the collector was fixed -- and
# there the discarded message is the one that already cost a point.
#
# So this checks three separate things, because each can fail alone:
#   the bindings exist   ·   something is reading   ·   the IMAGE's keys match
# ============================================================
$rabbit = "osint-lab-rabbitmq-1"
if (-not (Running $rabbit)) {
  Note "RabbitMQ is not running - cannot check routing"
} else {
  $bindings = docker exec $rabbit rabbitmqctl list_bindings source_name destination_name routing_key 2>$null | Out-String

  $expected = @(
    @{ Exchange = "osint.collected"; Queue = "pipeline.in";  Key = "collected.#"      },
    @{ Exchange = "osint.processed"; Queue = "connector.in"; Key = "processed.event.#" }
  )
  foreach ($bind in $expected) {
    $pattern = "(?m)^\s*$([regex]::Escape($bind.Exchange))\s+$([regex]::Escape($bind.Queue))\s+$([regex]::Escape($bind.Key))\s*$"
    if ($bindings -match $pattern) {
      Ok "$($bind.Exchange) -> $($bind.Queue) is bound with $($bind.Key)"
    } else {
      Bad "no binding $($bind.Exchange) -> $($bind.Queue) with $($bind.Key) - messages on that path are discarded silently"
    }
  }

  # A bound queue nobody reads looks identical in the logs to a working one.
  $queues = docker exec $rabbit rabbitmqctl list_queues name messages consumers 2>$null | Out-String
  foreach ($name in @("pipeline.in", "connector.in")) {
    if ($queues -match "(?m)^\s*$([regex]::Escape($name))\s+(\d+)\s+(\d+)\s*$") {
      $depth = [int]$Matches[1]; $readers = [int]$Matches[2]
      if ($readers -lt 1) {
        Bad "$name has no consumer - messages arrive and sit there forever"
      } elseif ($depth -gt 100) {
        Note "$name is backing up ($depth messages, $readers consumer(s))"
      } else {
        Ok "$name is being read ($readers consumer(s), $depth waiting)"
      }
    } else {
      Bad "queue $name does not exist"
    }
  }

  # And the part that matters most: the keys inside the RUNNING IMAGES, not the
  # ones on disk. Section 1 proves the files match; this proves what they say.
  if (Running $collector) {
    $guard = docker exec $collector python -m unittest -q `
      tests.test_leakradar.TestRoutingKeysCanActuallyReachThePipeline 2>&1 | Out-String
    if ($guard -match "OK") {
      Ok "every publisher in the collector image uses a key the pipeline binds"
    } else {
      Bad "the collector image publishes with an unroutable key - those messages are thrown away"
      foreach ($line in ($guard -split "`n")) {
        if ($line -match "discard|AssertionError|routing") {
          Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow
        }
      }
    }
  }
  if (Running $pipeline) {
    $guard = docker exec $pipeline python -m unittest -q `
      tests.test_pipeline.TestPublishedKeysReachTheConnector 2>&1 | Out-String
    if ($guard -match "OK") {
      Ok "the pipeline image publishes keys the connector binds, in every risk band"
    } else {
      Bad "the pipeline image publishes a key the connector does not bind"
      foreach ($line in ($guard -split "`n")) {
        if ($line -match "discard|AssertionError|never receive") {
          Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow
        }
      }
    }
  }
}

# ============================================================
Head "11. Could an approval spend a point on the WRONG record?"
# The only irreversible action in this platform. Everything else can be re-run;
# a spent point cannot be un-spent.
#
# LeakRadar has no unlock-by-id: unlocking is scoped to a RUN and narrowed with
# a `search` filter, so which record a point buys depends entirely on that term.
# An EMPTY term does not mean "no filter, same result" -- it unlocks the run from
# the top. A raw_files event has no url and no username (the hit is a line inside
# a file), so it produced an empty term, and approving the third hit in a
# passwords file would have bought the first and fed it back against the approved
# report. A point spent on a record nobody chose, labelled unlock-done.
# ============================================================
$approval = "osint-lab-leakradar-approval-1"
if (-not (Running $approval)) {
  Note "the approval watcher is not running - cannot check the unlock rails"
} else {
  $rails = docker exec $approval python -m unittest -q `
    tests.test_leakradar.TestAnUnlockCannotBuyTheWrongRecord 2>&1 | Out-String
  if ($rails -match "OK") {
    Ok "the approval image refuses to unlock when it cannot aim at one record"
  } else {
    Bad "the approval image could spend a point on a record nobody approved"
    foreach ($line in ($rails -split "`n")) {
      if ($line -match "AssertionError|arbitrary|aim") {
        Write-Host "        $($line.TrimEnd())" -ForegroundColor Yellow
      }
    }
  }

  # DRY_RUN is the switch that decides whether any of this costs money, so it is
  # reported as a fact either way rather than as a pass or a failure.
  $dry = docker exec $approval printenv LEAKRADAR_DRY_RUN 2>$null
  if ($dry -match '^(false|0|no)$') {
    Note "LEAKRADAR_DRY_RUN=$dry - an approved label WILL spend a real point"
  } else {
    Ok "LEAKRADAR_DRY_RUN=$dry - approvals are rehearsed, nothing is billed"
  }
  $auto = docker exec $approval printenv LEAKRADAR_AUTO_UNLOCK 2>$null
  if ($auto -match '^(true|1|yes)$') {
    Note "LEAKRADAR_AUTO_UNLOCK=$auto - points can be spent without a human"
  } else {
    Ok "automatic unlocking is off - every point needs a label from you"
  }

  # The ceiling that covers HUMAN approvals. Only meaningful once DRY_RUN is off,
  # so it is a warning there and a fact otherwise: with no ceiling, five labels
  # left on five reports spend five points on the next pass, 120 seconds later.
  $cap = docker exec $approval printenv LEAKRADAR_MAX_PER_DAY 2>$null
  if ($cap -match '^\d+$' -and [int]$cap -gt 0) {
    Ok "at most $cap approved unlock(s) per day - the rest wait, they are not dropped"
  } elseif ($dry -match '^(false|0|no)$') {
    Bad "LEAKRADAR_MAX_PER_DAY is not set while DRY_RUN is off - every approved label spends"
  } else {
    Note "LEAKRADAR_MAX_PER_DAY is not set - set it to 1 before turning DRY_RUN off"
  }

  # What is queued right now, and what it would cost. Reads only.
  if (-not $Quick) {
    $plan = docker exec $approval python tools/explain_unlock.py --pending 2>&1 | Out-String
    if ($plan -match "TOTAL: (\d+) point") {
      $cost = [int]$Matches[1]
      if ($cost -eq 0) { Ok "nothing is queued for unlocking (0 points at stake)" }
      else { Note "$cost point(s) would be spent on the next watcher pass" }
      foreach ($line in ($plan -split "`n")) {
        if ($line -match "aim\s+(BROAD|NONE)|VERDICT") {
          Write-Host "       $($line.Trim())" -ForegroundColor DarkGray
        }
      }
    } elseif ($plan -match "No report currently carries") {
      Ok "nothing is queued for unlocking (0 points at stake)"
    } else {
      Note "could not read the pending unlock plan"
    }
  }
}

# ============================================================
Head "12. Do the risk engine and the province report see the same estate?"
# The newest subsystems were outside every check here, and the first thing that
# went wrong in them was the oldest failure in this project wearing a new coat.
#
# Two references described the same assets, and only one kept itself current:
#
#   risk scoring   -> config/assets*.json, refreshed hourly by the collector
#                     straight from the LeakRadar monitors
#   classification -> Mongo asset_registry, refreshed ONLY when a human pressed
#                     "جلب الأصول المراقبة الحالية" in the reporting console
#
# So between adding a monitor and remembering to press it, a leak for that asset
# scored correctly as ours AND came out `province:unclassified`: in the risk
# queue, missing from the province report, nothing logged anywhere. The registry
# now syncs itself; this is the check that says so out loud.
# ============================================================
$reporting = "osint-lab-reporting-1"
if (-not (Running $reporting)) {
  Note "the reporting console is not running - cannot compare the two asset lists"
} else {
  $drift = docker exec $reporting python -c "import json,urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8090/health').read().decode())" 2>$null
  # The comparison itself runs in-process: /api/assets-drift needs a session, and
  # a check that has to log in is a check nobody runs.
  $json = docker exec $reporting python -c @"
import json, os
os.environ.setdefault('MONGO_URI', os.environ.get('MONGO_URI',''))
from pymongo import MongoClient
from pathlib import Path
from platform_common.classification import normalize_value
db = MongoClient(os.environ['MONGO_URI'])[os.getenv('MONGO_DB','osint')]
found=set(); problems=[]
for p in sorted(Path(os.getenv('ASSETS_CONFIG_DIR','/app/config')).glob('assets*.json')):
    try: c=json.loads(p.read_text(encoding='utf-8-sig'))
    except Exception as e: problems.append(f'{p.name}: {e}'); continue
    for key,kind in [('domains','domain'),('ips','ip')]:
        for v in c.get(key) or []:
            try: v=normalize_value(kind,v)
            except Exception: continue
            if v.endswith('.example') or v.endswith('.example.com'): continue
            found.add((kind,v))
active={(r['kind'],r['value']) for r in db.asset_registry.find({'active':True},{'_id':0,'kind':1,'value':1})}
print(json.dumps({'files':len(found),'registry':len(active),
                  'missing':sorted(f'{k}:{v}' for k,v in found-active),
                  'problems':problems}))
"@ 2>&1 | Select-Object -Last 1

  try { $d = $json | ConvertFrom-Json } catch { $d = $null }
  if ($null -eq $d) {
    Bad "could not compare the asset lists"
    Write-Host "        $json" -ForegroundColor Yellow
  } elseif ($d.problems.Count -gt 0) {
    Bad "an asset file could not be read - the estate is only partly covered"
    foreach ($p in $d.problems) { Write-Host "        $p" -ForegroundColor Yellow }
  } elseif ($d.missing.Count -gt 0) {
    Bad "$($d.missing.Count) monitored asset(s) are scored but NOT classified - their leaks will be missing from the province report"
    foreach ($m in $d.missing) { Write-Host "        $m" -ForegroundColor Yellow }
    Write-Host "        restart the reporting console, or POST /api/import-assets" -ForegroundColor Yellow
  } else {
    Ok "both lists describe the same $($d.files) asset(s)"
  }
}

# ============================================================
Write-Host "`n------------------------------------------------------------"
Write-Host ("  passed: {0}    failed: {1}    warnings: {2}" -f $script:Pass, $script:Fail, $script:Warn)
if ($script:Fail -gt 0) {
  Write-Host "  Fix section 1 first if it failed - a stale image makes every" -ForegroundColor Yellow
  Write-Host "  other result meaningless, because you are testing old code." -ForegroundColor Yellow
  exit 1
}
Write-Host "  The deployed system matches the code." -ForegroundColor Green
exit 0
