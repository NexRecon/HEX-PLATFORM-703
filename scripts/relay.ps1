# relay.ps1 - run it once, leave it open. It executes commands written to a
# file and records the output beside it, so the diagnosis loop stops costing a
# copy-paste round trip per command.
#
#   .\scripts\relay.ps1          start it
#   Ctrl+C                       stop it, any time
#
# HOW IT WORKS
# ------------
#   var\relay\in.txt    commands, one per line. Lines starting with # ignored.
#   var\relay\out.txt   everything that ran, with output and exit codes.
#   var\relay\state.txt the hash of the last batch executed.
#
# It polls in.txt. When the content changes, it runs each line IN ORDER and
# appends the result to out.txt. The same batch never runs twice: the hash has
# to change first.
#
# WHAT IT REFUSES TO RUN
# ----------------------
# A deny list, checked before every line. Not because a mistake is expected,
# but because a file-driven runner should not be able to do the things that
# cannot be undone or that cost money:
#
#   * anything that spends LeakRadar points (auto_unlock, approved=True,
#     unlock_once, --approve). Spending needs a human saying yes, in OpenCTI,
#     through the approval watcher that writes the ledger. Not through here.
#   * --remove-orphans, which in this project would delete OpenCTI, MISP,
#     RabbitMQ, the pipeline, the connectors and reporting.
#   * docker system prune / volume rm / image rm -f
#   * rm -rf, Remove-Item -Recurse -Force, del /s, format
#   * git push, git reset --hard, git clean -fd
#
# A refused line is logged as REFUSED and the batch continues with the next.
# Nothing silently does not happen.
#
# Everything it runs is echoed to YOUR screen as it runs, so nothing happens
# out of your sight. Close the window and it all stops.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$dir   = Join-Path $root "var\relay"
$in    = Join-Path $dir "in.txt"
$out   = Join-Path $dir "out.txt"
$state = Join-Path $dir "state.txt"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
if (-not (Test-Path $in))  { Set-Content -LiteralPath $in  -Value "# write commands here, one per line" -Encoding UTF8 }
if (-not (Test-Path $out)) { Set-Content -LiteralPath $out -Value "" -Encoding UTF8 }

# Picked once. $IsWindows does not exist on Windows PowerShell 5.1, so it is
# $null there, `$false -eq $null` is false, and we land on cmd.exe - correct.
# Being explicit also makes the runner testable on a non-Windows box.
$onWindows = ($IsWindows -ne $false)
$shellExe  = if ($onWindows) { "cmd.exe" } else { "/bin/sh" }
$shellArg  = if ($onWindows) { "/c" }      else { "" }
$scriptExt = if ($onWindows) { ".cmd" }    else { ".sh" }
$scriptHead = if ($onWindows) { "@echo off`r`n" } else { "" }
$tempDir   = if ($env:TEMP) { $env:TEMP } else { "/tmp" }

$DENY = @(
  '--remove-orphans', 'auto_unlock', 'approved\s*=\s*True', 'unlock_once', '--approve\b',
  'system\s+prune', 'volume\s+rm', 'image\s+rm\s+-f', 'rmi\s+-f',
  # NOT '\bformat\b' - that blocks `docker ps --format`, which is in half the
  # diagnostics here. Match the drive-format command instead: `format D:`.
  'rm\s+-rf', 'Remove-Item.*-Recurse.*-Force', '\bdel\s+/s', '(^|\s)format\s+[a-zA-Z]:',
  'git\s+push', 'git\s+reset\s+--hard', 'git\s+clean\s+-[a-z]*f'
)

function Write-Both($text, $colour = "Gray") {
  Write-Host $text -ForegroundColor $colour
  Add-Content -LiteralPath $out -Value $text -Encoding UTF8
}

Write-Host ""
Write-Host "relay is running." -ForegroundColor Cyan
Write-Host "  commands : $in"
Write-Host "  output   : $out"
Write-Host "  stop     : Ctrl+C, or just close this window"
Write-Host ""
Write-Host "Waiting for commands..." -ForegroundColor DarkGray

$lastHash = if (Test-Path $state) { (Get-Content -LiteralPath $state -Raw).Trim() } else { "" }

while ($true) {
  Start-Sleep -Seconds 3
  if (-not (Test-Path $in)) { continue }

  $raw = Get-Content -LiteralPath $in -Raw -Encoding UTF8
  if (-not $raw) { continue }
  $hash = (Get-FileHash -LiteralPath $in -Algorithm SHA256).Hash
  if ($hash -eq $lastHash) { continue }
  $lastHash = $hash
  Set-Content -LiteralPath $state -Value $hash -Encoding UTF8

  $lines = @($raw -split "`r?`n" | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith("#") })
  if ($lines.Count -eq 0) { continue }

  $stamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  Write-Both ""
  Write-Both ("=" * 72)
  Write-Both "BATCH $stamp  ($($lines.Count) command(s))" "Cyan"
  Write-Both ("=" * 72)

  foreach ($line in $lines) {
    $cmd = $line.Trim()
    $blocked = $null
    foreach ($pattern in $DENY) { if ($cmd -match $pattern) { $blocked = $pattern; break } }

    Write-Both ""
    Write-Both "--- $cmd" "Yellow"

    if ($blocked) {
      Write-Both "REFUSED: matches the deny list ($blocked). Run it yourself if you mean it." "Red"
      continue
    }

    # Start-Process with file redirection. THIRD attempt, and the reason the
    # first two failed is worth keeping.
    #
    #   1. Invoke-Expression $cmd 2>&1 | Out-String
    #      start.ps1 sets $ErrorActionPreference = "Stop" inside ITSELF, and
    #      capturing its output into the PowerShell pipeline is precisely what
    #      turns docker's build progress on stderr into a terminating error in
    #      there. Run by hand it works, because nothing captures it.
    #
    #   2. & cmd /c "$toRun > ""$tmp"" 2>&1"
    #      Right idea, wrong mechanism. PowerShell re-quotes a string when it
    #      hands it to a native command, so the embedded quotes around $tmp are
    #      mangled, cmd misparses the line, the redirect does not take, and the
    #      output lands back in PowerShell - straight into failure 1 again.
    #
    #   3. this one. Start-Process takes the arguments as an ARRAY, so nothing
    #      is re-quoted, and -RedirectStandardOutput/-Error are done by the OS
    #      at process creation. PowerShell never touches the streams, so there
    #      is no capture to go wrong and the child's preferences stay the
    #      child's problem.
    #
    # The shell is chosen once at the top of the file so this is testable off
    # Windows; on 5.1 $IsWindows is undefined, which lands on cmd.exe - right.
    # The command goes into a SCRIPT FILE and the file is executed. Not passed
    # as an argument string.
    #
    # Start-Process joins -ArgumentList with spaces and does NOT quote the
    # elements, so `sh -c "echo hi"` arrives as `sh -c echo hi`, which runs
    # echo with no argument and prints a blank line - a command that reports
    # exit 0 and no output, which is the worst possible failure here. Quoting
    # it back by hand just moves the problem, because the commands themselves
    # contain quotes (`--format "{{.Names}}"`).
    #
    # A script file has no quoting layer at all: the line is written verbatim
    # and the shell reads it as its own source.
    $stem   = Join-Path $tempDir ("relay-" + [guid]::NewGuid().ToString("N"))
    $script = $stem + $scriptExt
    $outTmp = $stem + "-o.txt"
    $errTmp = $stem + "-e.txt"
    $toRun = if ($cmd -match '\.ps1(\s|$)') {
      "powershell -NoProfile -ExecutionPolicy Bypass -File $cmd"
    } else { $cmd }
    Set-Content -LiteralPath $script -Value ($scriptHead + $toRun) -Encoding ASCII

    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
      $argList = if ($shellArg) { @($shellArg, $script) } else { @($script) }
      $proc = Start-Process -FilePath $shellExe -ArgumentList $argList `
                -WorkingDirectory $root -NoNewWindow -Wait -PassThru `
                -RedirectStandardOutput $outTmp -RedirectStandardError $errTmp
      $code = $proc.ExitCode
      $result = ""
      foreach ($f in @($outTmp, $errTmp)) {
        if (Test-Path $f) {
          $chunk = Get-Content -LiteralPath $f -Raw
          if ($chunk) { $result += $chunk }
        }
      }
    } catch {
      $result = "relay caught: $($_.Exception.Message)"
      $code = -1
    } finally {
      Remove-Item -LiteralPath $outTmp, $errTmp, $script -Force -ErrorAction SilentlyContinue
      $ErrorActionPreference = $prev
    }
    if ($result) { Write-Both $result.TrimEnd() }
    Write-Both "[exit $code]" $(if ($code -eq 0 -or $null -eq $code) { "DarkGray" } else { "Red" })
  }

  Write-Both ""
  Write-Both "BATCH DONE $(Get-Date -Format 'HH:mm:ss')" "Green"
  Write-Host "Waiting for commands..." -ForegroundColor DarkGray
}
