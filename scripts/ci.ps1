# ci.ps1 - the checks CI runs, runnable on this machine too. The GitHub workflow
# (.github/workflows/ci.yml) calls this same script, one stage per job, so a
# check means the same thing in both places.
#
# Usage: .\scripts\ci.ps1                     every stage, in order
#        .\scripts\ci.ps1 -Stage rules        one stage: config, unit, rules or images
#        .\scripts\ci.ps1 -Stage images -OutDir ci-out
#                                             also keep an SBOM of every image
#
#   config  every compose stack parses; every PowerShell script and Python file
#           parses; the workflow passes actionlint
#   unit    tests/unit in the collectors image, as .\scripts\test.ps1 runs them
#   rules   the Wazuh rules against Docker events (tests/wazuh), on a throwaway
#           manager: up to 1 GB for about half a minute
#   images  builds the lab's own images, tagged :ci so the lab's :latest ones stay
#           as they are, and scans them with Trivy. A CRITICAL or HIGH finding
#           that has a fix, a secret, or a base OS past its end of life fails it
#
# No lab service is touched, and no .env is needed: without one, compose reads
# .env.example. Needs docker, and python on the PATH.
param(
  [ValidateSet("all", "config", "unit", "rules", "images")]
  [string]$Stage = "all",
  [string]$OutDir
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# Native tools report on stderr, which PowerShell 5.1 turns into errors under
# "Stop"; each step checks its exit code instead.
$ErrorActionPreference = "Continue"
$env:COMPOSE_IGNORE_ORPHANS = "True"
$envFile = if (Test-Path ".env") { ".env" } else { ".env.example" }
$python = if (Get-Command python -ErrorAction SilentlyContinue) { "python" } else { "python3" }

# Tools are pinned by digest. Trivy's own release pipeline was compromised in
# March 2026 (0.69.4 to 0.69.6 were malicious). 0.74.0 came after the cleanup,
# and on 2026-09-22 its signature was checked with cosign against Trivy's release
# workflow for that tag.
$Trivy = "aquasec/trivy:0.74.0@sha256:62b1e65e8869bc4b4c6aa4fa2b21595256c7c2f6018a9d9ad61caf87187c1969"
$Actionlint = "rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"

# The images the lab builds and runs. The seed images in pipeline/ are one-shot
# tools, run by hand, and are not scanned here.
$Images = [ordered]@{
  "osint-collectors"     = "collectors/Dockerfile"
  "osint-alerter"        = "alerting/Dockerfile"
  "osint-misp-publisher" = "misp/Dockerfile.publisher"
  "osint-tor"            = "collectors/torbot/Dockerfile.tor"
  "osint-wazuh-agent"    = "wazuh/agent/Dockerfile"
  "osint-egress"         = "egress/Dockerfile"
}

$script:failed = @()
# The check runs in this function's scope, and PowerShell resolves variables
# dynamically: a parameter named like a caller's variable ($name) would shadow
# it inside the check. Hence the unusual parameter names.
function Step([string]$StepTitle, [scriptblock]$StepCheck) {
  Write-Host "-- $StepTitle" -ForegroundColor Cyan
  $global:LASTEXITCODE = 0
  & $StepCheck
  if ($LASTEXITCODE -ne 0) {
    Write-Host "   FAILED: $StepTitle" -ForegroundColor Red
    $script:failed += $StepTitle
  }
}

function Invoke-Config {
  $stacks = [ordered]@{
    "core, with the tor profile" = @("-f", "docker-compose.yml", "--profile", "tor")
    "ti"   = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml")
    "misp" = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.misp.yml")
    "sync" = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.ti.yml",
               "-f", "compose/docker-compose.misp.yml", "-f", "compose/docker-compose.sync.yml")
    "test" = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.test.yml", "--profile", "test")
    "seaweed" = @("-f", "docker-compose.yml", "-f", "compose/docker-compose.seaweed.yml", "--profile", "seaweed")
    "seaweed smoke" = @("-f", "compose/docker-compose.seaweed-smoke.yml")
  }
  foreach ($name in $stacks.Keys) {
    $files = $stacks[$name]
    Step "compose parses: $name" { docker compose --env-file $envFile @files config --quiet }
  }
  Step "compose parses: wazuh" { docker compose -f wazuh/single-node/docker-compose.yml config --quiet }

  Step "PowerShell scripts parse" {
    $scripts = @(Get-ChildItem scripts -Filter *.ps1)
    $bad = 0
    foreach ($f in $scripts) {
      $errors = $null
      [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
      foreach ($e in $errors) { Write-Host "   $($f.Name):$($e.Extent.StartLineNumber) $($e.Message)"; $bad++ }
    }
    Write-Host "   $($scripts.Count) scripts, $bad error(s)"
    $global:LASTEXITCODE = [int]($bad -gt 0)
  }

  # fed on stdin: PowerShell 5.1 mangles quotes in arguments to native programs
  Step "Python files parse" {
    @'
import ast, subprocess, sys
listed = subprocess.run(["git", "ls-files", "-z", "*.py"], capture_output=True, text=True, check=True)
files = [f for f in listed.stdout.split("\0") if f]
bad = 0
for path in files:
    try:
        with open(path, encoding="utf-8") as fh:
            ast.parse(fh.read(), path)
    except SyntaxError as e:
        print(f"   {path}:{e.lineno}: {e.msg}")
        bad += 1
print(f"   {len(files)} files, {bad} error(s)")
sys.exit(1 if bad else 0)
'@ | & $python -
  }

  Step "workflow passes actionlint" { docker run --rm -v "${root}:/repo:ro" -w /repo $Actionlint }
}

function Invoke-Unit {
  Step "unit tests" {
    docker compose --env-file $envFile -f docker-compose.yml -f compose/docker-compose.test.yml run --rm -e DATA_MODE=lab tests
  }
}

function Invoke-Rules {
  Step "Wazuh rules against Docker events" { & $python tests/wazuh/run_logtest.py }
}

function Invoke-Images {
  $work = if ($OutDir) { $OutDir } else { Join-Path ([IO.Path]::GetTempPath()) "osint-ci-$PID" }
  $work = (New-Item -ItemType Directory -Force $work).FullName
  foreach ($name in $Images.Keys) {
    $dockerfile = $Images[$name]
    Step "build $name" { docker build --quiet -t "${name}:ci" -f $dockerfile . }
    if ($LASTEXITCODE -ne 0) { continue }
    $tar = Join-Path $work "$name.tar"
    docker save "${name}:ci" -o $tar
    Step "scan $name" {
      docker run --rm -v "${work}:/scan" -v osint-trivy-cache:/root/.cache/trivy $Trivy image `
        --input "/scan/$name.tar" --scanners vuln,secret --severity CRITICAL,HIGH `
        --ignore-unfixed --exit-code 1 --exit-on-eol 1 --no-progress
    }
    if ($OutDir) {
      docker run --rm -v "${work}:/scan" -v osint-trivy-cache:/root/.cache/trivy $Trivy image `
        --input "/scan/$name.tar" --format cyclonedx --output "/scan/$name.cdx.json" --quiet
    }
    Remove-Item $tar
  }
  if (-not $OutDir) { Remove-Item -Recurse -Force $work }
}

$stages = if ($Stage -eq "all") { @("config", "unit", "rules", "images") } else { @($Stage) }
foreach ($s in $stages) {
  Write-Host "`n== $s ==" -ForegroundColor Cyan
  switch ($s) {
    "config" { Invoke-Config }
    "unit"   { Invoke-Unit }
    "rules"  { Invoke-Rules }
    "images" { Invoke-Images }
  }
}

if ($script:failed.Count) {
  Write-Host "`nFailed: $($script:failed -join '; ')" -ForegroundColor Red
  exit 1
}
Write-Host "`nAll CI checks passed." -ForegroundColor Green
exit 0
