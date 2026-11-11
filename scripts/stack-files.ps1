# stack-files.ps1 - which compose files each stack uses. Dot-sourced by start.ps1,
# stop.ps1 and test.ps1, so the three can never disagree about a stack.
#
# Two files are added to every stack that needs them:
#
# * compose/docker-compose.seaweed-store.yml (decision D5). The base file still
#   names the MinIO images, which were removed from Docker Hub and cannot be pulled
#   on a new machine. The override keeps the service name `minio`, its credentials,
#   port 9000 and the `minio_data` volume, and runs SeaweedFS instead. Use the same
#   files for every `up` and `down`, or Compose goes back to the MinIO image.
# * compose/docker-compose.geography.yml for ti, sync, full and leak. In this
#   checkout docker-compose.ti.yml has no `image:` for `opencti`: the OpenCTI image
#   is the custom build `osint-opencti:<version>-geography-v1` defined in that file.

function Get-StackFiles([string]$Stack) {
  $files = @("docker-compose.yml")
  $ti = "compose/docker-compose.ti.yml"
  switch ($Stack) {
    "core" { }
    "ti"   { $files += $ti }
    "misp" { $files += "compose/docker-compose.misp.yml" }
    "sync" { $files += @($ti, "compose/docker-compose.misp.yml", "compose/docker-compose.sync.yml") }
    "full" { $files += @($ti, "compose/docker-compose.pipeline.yml", "compose/docker-compose.connector.yml") }
    "leak" { $files += @($ti, "compose/docker-compose.pipeline.yml", "compose/docker-compose.connector.yml", "compose/docker-compose.leakradar.yml") }
    default { throw "Unknown stack '$Stack' (use core|ti|misp|sync|full|leak)" }
  }
  if (Test-Path "compose/docker-compose.seaweed-store.yml") { $files += "compose/docker-compose.seaweed-store.yml" }
  if ($Stack -in @("ti", "sync", "full", "leak") -and (Test-Path "compose/docker-compose.geography.yml")) {
    if ((Get-Content .env -Raw) -notmatch '(?m)^OPENCTI_VERSION=6\.2\.18\s*$') { throw "Rebase the geography overlay before changing OPENCTI_VERSION." }
    if ($Stack -eq "leak") { $files += "compose/docker-compose.reporting.yml" }
    $files += "compose/docker-compose.geography.yml"
  }
  return $files
}

# ("a","b") -> ("-f","a","-f","b")
function ConvertTo-ComposeArgs([string[]]$Files) {
  $out = @()
  foreach ($f in $Files) { $out += @("-f", $f) }
  return $out
}
