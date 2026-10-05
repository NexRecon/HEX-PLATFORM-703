param([switch]$Build, [switch]$Offline)
$ErrorActionPreference='Stop'
$projectRoot=Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
try {
    if ((Get-Content .env -Raw) -notmatch '(?m)^OPENCTI_VERSION=6\.2\.18\s*$') { throw 'Geography overlay targets OpenCTI 6.2.18. Rebase and verify the overlay before upgrading.' }
    $argsList=@('compose','-f','docker-compose.yml','-f','compose/docker-compose.ti.yml','-f','compose/docker-compose.pipeline.yml','-f','compose/docker-compose.connector.yml','-f','compose/docker-compose.leakradar.yml','-f','compose/docker-compose.reporting.yml','-f','compose/docker-compose.geography.yml')
    if($Build){
        foreach($service in @('opencti','reporting','connector-service','pipeline-service')){
            if($Offline){ & docker @argsList build --build-arg OFFLINE_BUILD=1 $service }
            else{ & docker @argsList build $service }
            if($LASTEXITCODE -ne 0){throw "Build failed: $service"}
        }
    }
    & docker @argsList up -d --no-deps --wait opencti reporting
    if($LASTEXITCODE -ne 0){throw 'Startup failed'}
    & docker @argsList up -d --no-deps geography-sync connector-service pipeline-service
    if($LASTEXITCODE -ne 0){throw 'Sync startup failed'}
    & docker @argsList exec -T connector-service python tools/geography_workspace.py
    if($LASTEXITCODE -ne 0){throw 'Dashboard setup failed'}
}finally{Pop-Location}
