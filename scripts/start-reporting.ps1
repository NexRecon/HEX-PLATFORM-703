param([switch]$Build, [switch]$Offline)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
try {
    $composeArgs = @('compose','-f','docker-compose.yml','-f','compose/docker-compose.ti.yml','-f','compose/docker-compose.pipeline.yml','-f','compose/docker-compose.connector.yml','-f','compose/docker-compose.leakradar.yml','-f','compose/docker-compose.reporting.yml','-f','compose/docker-compose.geography.yml')
    if ($Build) {
        foreach ($service in @('reporting','pipeline-service','leakradar-approval','connector-service')) {
            if ($Offline) { & docker @composeArgs build --build-arg OFFLINE_BUILD=1 $service }
            else { & docker @composeArgs build $service }
            if ($LASTEXITCODE -ne 0) { throw "Build failed: $service" }
        }
    }
    & docker @composeArgs up -d --no-deps --wait reporting
    if ($LASTEXITCODE -ne 0) { throw 'Reporting startup failed; approval was not restarted' }
    & docker @composeArgs up -d --no-deps pipeline-service leakradar-approval connector-service
    if ($LASTEXITCODE -ne 0) { throw 'Dependent service startup failed' }
    Write-Host 'Reporting: http://127.0.0.1:8090 (local OpenCTI administrator credentials)'
} finally { Pop-Location }
