# gen_wazuh_certs.ps1 - generate Wazuh TLS certs.
# Works around the broken runtime-download in wazuh-certs-generator:0.0.2 by
# fetching wazuh-certs-tool.sh on the host and running it inside the image.
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$wz = Join-Path $root "wazuh\single-node"
Set-Location $wz
if (-not (Test-Path "wazuh-certs-tool.sh")) {
  Write-Host "Downloading wazuh-certs-tool.sh ..." -ForegroundColor Cyan
  curl.exe -sSL -o "wazuh-certs-tool.sh" https://packages.wazuh.com/4.8/wazuh-certs-tool.sh
}
$p = (Get-Location).Path -replace '\\','/'
$cmd = "cd / && cp /config/certs.yml /config.yml && bash /tool.sh -A && cp -a /wazuh-certificates/* /certificates/ && cp /certificates/root-ca.pem /certificates/root-ca-manager.pem && cp /certificates/root-ca.key /certificates/root-ca-manager.key && ls /certificates"
docker run --rm -v "${p}/config/certs.yml:/config/certs.yml:ro" -v "${p}/wazuh-certs-tool.sh:/tool.sh:ro" -v "${p}/config/wazuh_indexer_ssl_certs:/certificates" --entrypoint bash wazuh/wazuh-certs-generator:0.0.2 -c $cmd
Write-Host "Certs generated in wazuh/single-node/config/wazuh_indexer_ssl_certs/" -ForegroundColor Green
