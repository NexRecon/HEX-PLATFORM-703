# map_status.ps1 - answer "why is the homepage map empty" with numbers.
#
#   .\scripts\map_status.ps1
#
# WHAT THIS RUNS
# --------------
# Not an approximation of the widget - the widget's own query. Taken verbatim
# from OpenCTI 6.2.18, opencti-front/src/private/components/Dashboard.jsx,
# where "Targeted countries (3 last months)" is rendered by:
#
#     field:             'internal_id'
#     operation:         'count'
#     relationship_type: 'targets'
#     isTo:              true
#     toRole:            'targets_to'
#     toTypes:           ['Country']
#     startDate:         monthsAgo(3)
#     dateAttribute:     timeField === 'functional' ? 'start_time' : 'created_at'
#     limit:             100
#
# THE dateAttribute IS THE PART PEOPLE GET WRONG
# ----------------------------------------------
# `timeField` is YOUR OWN user setting (me.default_time_field), changed from
# the gear icon on the dashboard. It decides which date the three-month window
# is measured against:
#
#   functional -> start_time   the date the intel says the targeting happened
#   technical  -> created_at   the date the record landed in this platform
#
# That matters for a backfill. An import of older campaigns has old
# start_time values and a created_at of today. On `functional` those fall
# outside the window and the map stays empty while the graph is full. On
# `technical` the same import shows up immediately.
#
# So this script reports BOTH, and says which one your account is using. If
# one is zero and the other is not, nothing is broken - it is a setting.
param([switch]$Raw)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
if (-not (Test-Path ".env")) { Write-Host "No .env here." -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- env
$envText = Get-Content ".env" -Raw
function Get-EnvValue($name) {
  $m = [regex]::Match($envText, "(?m)^\s*$name\s*=\s*(.+?)\s*$")
  if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
$token = Get-EnvValue "OPENCTI_ADMIN_TOKEN"
$port  = Get-EnvValue "OPENCTI_PORT"
$bind  = Get-EnvValue "BIND_ADDR"
if (-not $port) { $port = "8080" }
if (-not $bind -or $bind -eq "0.0.0.0") { $bind = "127.0.0.1" }
if (-not $token) { Write-Host "OPENCTI_ADMIN_TOKEN is not in .env." -ForegroundColor Red; exit 1 }
$uri = "http://${bind}:${port}/graphql"

# ---------------------------------------------------------------- transport
# The variables are sent as a hand-built JSON string, not through
# ConvertTo-Json. Windows PowerShell 5.1 serialises a single-element array as
# a bare scalar, so @("Country") would arrive as "Country" instead of
# ["Country"], and `toTypes` would be the wrong type. GraphQL would reject the
# query and this script would report an empty map for a reason that has
# nothing to do with the data.
# $Soft: return $null on a rejected query instead of exiting. Used by the
# informational last section - a failure there must not kill a run whose main
# answer has already been printed. try/catch alone does NOT give that, because
# `exit` inside a function terminates the script and is not catchable.
function Invoke-CTI($query, $variablesJson, [switch]$Soft) {
  $q = $query -replace "`r?`n", " "
  $q = $q -replace '"', '\"'
  $body = '{"query":"' + $q + '","variables":' + $variablesJson + '}'
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
  try {
    $r = Invoke-RestMethod -Uri $uri -Method Post -ContentType "application/json" `
           -Headers @{ Authorization = "Bearer $token" } -Body $bytes -TimeoutSec 60
  } catch {
    if ($Soft) { return $null }
    Write-Host "Cannot reach OpenCTI at $uri" -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor DarkGray
    Write-Host "Is the platform up?   .\scripts\start.ps1 full" -ForegroundColor Yellow
    exit 1
  }
  if ($r.errors) {
    if ($Soft) {
      Write-Host ("  (query rejected: {0})" -f $r.errors[0].message) -ForegroundColor DarkGray
      return $null
    }
    Write-Host "OpenCTI rejected the query:" -ForegroundColor Red
    Write-Host "  $($r.errors[0].message)" -ForegroundColor DarkGray
    exit 1
  }
  return $r.data
}

$DIST = @'
query($field:String!,$operation:StatsOperation!,$relationship_type:[String],$isTo:Boolean,$toRole:String,$toTypes:[String],$startDate:DateTime,$dateAttribute:String,$limit:Int){
  stixCoreRelationshipsDistribution(field:$field,operation:$operation,relationship_type:$relationship_type,isTo:$isTo,toRole:$toRole,toTypes:$toTypes,startDate:$startDate,dateAttribute:$dateAttribute,limit:$limit){
    label value entity{ ... on StixObject { representative { main } } }
  }
}
'@

function Get-TargetedCountries($dateAttribute, $startDate) {
  $vars = @"
{"field":"internal_id","operation":"count","relationship_type":["targets"],
 "isTo":true,"toRole":"targets_to","toTypes":["Country"],
 "startDate":"$startDate","dateAttribute":"$dateAttribute","limit":100}
"@
  $d = Invoke-CTI $DIST ($vars -replace "`r?`n", "")
  return @($d.stixCoreRelationshipsDistribution)
}

# ---------------------------------------------------------------- 1. setting
Write-Host "`n=== OpenCTI map status ===" -ForegroundColor Cyan
$me = Invoke-CTI 'query{ me{ name default_time_field } }' '{}'
$timeField = $me.me.default_time_field
if (-not $timeField) { $timeField = "technical" }
$active = if ($timeField -eq "functional") { "start_time" } else { "created_at" }
Write-Host ("your dashboard time field : {0}  -> the widget counts {1}" -f $timeField, $active)

# ---------------------------------------------------------------- 2. countries
# Nothing can resolve a country by name until these exist. This is what the
# `base` stage (OpenCTI Datasets connector) creates.
$c = Invoke-CTI 'query{ countries(first:1){ pageInfo{ globalCount } } }' '{}'
$countryCount = [int]$c.countries.pageInfo.globalCount
$colour = if ($countryCount -ge 200) { "Green" } elseif ($countryCount -gt 0) { "Yellow" } else { "Red" }
Write-Host ("Country entities in platform : {0}" -f $countryCount) -ForegroundColor $colour
if ($countryCount -lt 200) {
  Write-Host "  Expect ~250 once the 'base' stage finishes. Until then malpedia and" -ForegroundColor Yellow
  Write-Host "  ransomware.live cannot attach a country and the map cannot fill." -ForegroundColor Yellow
  Write-Host "  Run:  .\scripts\start-cti.ps1 base    then watch its log." -ForegroundColor Yellow
}

# ---------------------------------------------------------------- 3. the widget
$startDate = (Get-Date).ToUniversalTime().AddMonths(-3).ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
Write-Host ("`nwindow : since {0}  (the widget's fixed 3 months)" -f $startDate) -ForegroundColor DarkGray

$byFunctional = Get-TargetedCountries "start_time" $startDate
$byTechnical  = Get-TargetedCountries "created_at" $startDate
$nF = ($byFunctional | Measure-Object -Property value -Sum).Sum
$nT = ($byTechnical  | Measure-Object -Property value -Sum).Sum
if (-not $nF) { $nF = 0 }
if (-not $nT) { $nT = 0 }

Write-Host ""
Write-Host ("targets -> Country, by start_time (functional) : {0} relationships across {1} countries" -f $nF, $byFunctional.Count) -ForegroundColor $(if ($nF -gt 0) { "Green" } else { "Yellow" })
Write-Host ("targets -> Country, by created_at (technical)  : {0} relationships across {1} countries" -f $nT, $byTechnical.Count) -ForegroundColor $(if ($nT -gt 0) { "Green" } else { "Yellow" })

$shown = if ($timeField -eq "functional") { $byFunctional } else { $byTechnical }
if ($shown.Count -gt 0) {
  Write-Host "`nwhat the map is drawing right now (top 15):" -ForegroundColor Cyan
  $shown | Sort-Object -Property value -Descending | Select-Object -First 15 | ForEach-Object {
    $label = $_.entity.representative.main
    if (-not $label) { $label = $_.label }
    Write-Host ("  {0,6}  {1}" -f $_.value, $label)
  }
}

# ---------------------------------------------------------------- 4. verdict
Write-Host "`n--- verdict ---" -ForegroundColor Cyan
if ($countryCount -lt 200) {
  Write-Host "Reference data is missing. The map CANNOT fill yet." -ForegroundColor Red
  Write-Host "  .\scripts\start-cti.ps1 base" -ForegroundColor Yellow
} elseif ($nF -eq 0 -and $nT -eq 0) {
  Write-Host "Countries exist, but no producer has written a single targets -> Country" -ForegroundColor Yellow
  Write-Host "relationship. The connectors that do are ransomware.live, Malpedia and" -ForegroundColor Yellow
  Write-Host "AlienVault. MITRE ATT&CK and OpenCTI Datasets never write one." -ForegroundColor Yellow
  Write-Host "  .\scripts\start-cti.ps1 map        then give it time to pull" -ForegroundColor Yellow
  Write-Host "  .\scripts\start-cti.ps1 status" -ForegroundColor Yellow
} elseif (($timeField -eq "functional" -and $nF -eq 0) -or ($timeField -ne "functional" -and $nT -eq 0)) {
  Write-Host "THE DATA IS THERE BUT YOUR TIME FIELD HIDES IT." -ForegroundColor Yellow
  Write-Host ("Your account counts {0}, which gives 0. The other field gives {1}." -f $active, $(if ($active -eq "start_time") { $nT } else { $nF })) -ForegroundColor Yellow
  Write-Host "Change it on the dashboard: the gear icon, top right -> time field." -ForegroundColor Yellow
  Write-Host "Nothing is broken and no re-import is needed." -ForegroundColor Yellow
} else {
  Write-Host ("The map has data: {0} relationships across {1} countries." -f $(if ($timeField -eq "functional") { $nF } else { $nT }), $shown.Count) -ForegroundColor Green
  Write-Host "If the page still looks empty, it is the browser cache - reload it." -ForegroundColor DarkGray
}

# ---------------------------------------------------------------- 5. our map
# The second widget, the one built in this project: assets we own, placed by an
# explicit asset-country label, never by GeoIP and never as a `targets` edge.
# Kept deliberately separate - our leak data is not threat intelligence about
# who targets whom, and writing it as `targets` would be fabrication.
# The filter goes in as a VARIABLE, never inlined in the query text.
#
# FilterGroup.mode is the enum FilterMode. In GraphQL literal syntax an enum
# must be written bare - `mode: and` - so inlining it as `mode:"and"` is
# rejected with: Enum "FilterMode" cannot represent non-enum value: "and".
# Sent as a JSON variable the string coerces to the enum, which is why
# geography/sync.py has always worked: it passes filters as variables too.
try {
  $lblVars = '{"f":{"mode":"and","filters":[{"key":["value"],"values":["osint-owner-geography"],"operator":"eq","mode":"or"}],"filterGroups":[]}}'
  Write-Host "`nour own asset-ownership map (label osint-owner-geography):" -ForegroundColor DarkGray
  $own = Invoke-CTI 'query($f:FilterGroup){ labels(first:1,filters:$f){ edges{ node{ id value } } } }' $lblVars -Soft
  $ownLabel = $null
  if ($own -and $own.labels.edges.Count -gt 0) { $ownLabel = $own.labels.edges[0].node.id }
  if ($ownLabel) {
    $vars = '{"f":{"mode":"and","filters":[{"key":["objectLabel"],"values":["' + $ownLabel + '"],"operator":"eq","mode":"or"}],"filterGroups":[]}}'
    $r = Invoke-CTI 'query($f:FilterGroup){ stixCoreRelationships(first:1,filters:$f){ pageInfo{ globalCount } } }' $vars -Soft
    if ($r) {
      Write-Host ("  {0} relationships" -f $r.stixCoreRelationships.pageInfo.globalCount) -ForegroundColor DarkGray
    }
  } elseif ($null -eq $own) {
    # Distinguish "could not ask" from "asked, and the answer is none" - the
    # two have completely different fixes.
    Write-Host "  could not be read (see the reason above)" -ForegroundColor DarkGray
  } else {
    Write-Host "  label does not exist yet - geography-sync has not written anything" -ForegroundColor DarkGray
  }
} catch {
  Write-Host "  could not be read ($($_.Exception.Message))" -ForegroundColor DarkGray
}
Write-Host ""
