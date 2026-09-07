# healthcheck.ps1 - show status + health of all lab containers
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
Write-Host "=== Containers (project: osint-lab) ===" -ForegroundColor Cyan
docker ps --filter "label=com.docker.compose.project=osint-lab" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
Write-Host "`n=== Health summary ===" -ForegroundColor Cyan
$names = docker ps --filter "label=com.docker.compose.project=osint-lab" --format "{{.Names}}"
foreach ($n in $names) {
  $h = docker inspect --format "{{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}}" $n 2>$null
  "{0,-40} {1}" -f $n, $h
}

