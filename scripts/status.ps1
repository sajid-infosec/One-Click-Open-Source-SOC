<#
  What is running, and where. Windows counterpart of scripts/status.sh.

    .\scripts\status.ps1
#>

$ErrorActionPreference = 'SilentlyContinue'

$root    = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$envFile = Join-Path $root '.env'

if (-not (Test-Path $envFile)) {
    Write-Host 'No .env found. Run .\install-windows.ps1 first.' -ForegroundColor Red
    exit 1
}

$cfg = @{}
foreach ($line in (Get-Content $envFile)) {
    if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
    $k = $line.Substring(0, $line.IndexOf('=')).Trim()
    $v = $line.Substring($line.IndexOf('=') + 1).Trim().Trim('"')
    $cfg[$k] = $v
}

function Get-Val($key, $fallback) {
    if ($cfg.ContainsKey($key) -and $cfg[$key]) { return $cfg[$key] }
    return $fallback
}

try { [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true } } catch { }

function Test-Service {
    param([string] $Label, [string] $Url)
    $status = 'down'; $colour = 'Red'; $detail = ''
    try {
        $r = Invoke-WebRequest -Uri $Url -TimeoutSec 4 -UseBasicParsing -ErrorAction Stop
        $status = 'up'; $colour = 'Green'; $detail = "HTTP $($r.StatusCode)"
    } catch {
        if ($_.Exception.Response) {
            $status = 'up'; $colour = 'Green'
            $detail = "HTTP $([int]$_.Exception.Response.StatusCode)"
        }
    }
    Write-Host ('  {0,-5}' -f $status) -ForegroundColor $colour -NoNewline
    Write-Host (' {0,-18} {1,-42} ' -f $Label, $Url) -NoNewline
    Write-Host $detail -ForegroundColor DarkGray
}

$h = Get-Val 'SOC_HOST' 'localhost'

Write-Host ''
Write-Host 'Services' -ForegroundColor White
Test-Service 'Wazuh dashboard' ("https://{0}:{1}" -f $h, (Get-Val 'WAZUH_DASHBOARD_PORT' '8443'))
Test-Service 'Wazuh indexer'   ("https://{0}:{1}" -f $h, (Get-Val 'WAZUH_INDEXER_PORT'   '9200'))
Test-Service 'DFIR-IRIS'       ("https://{0}:{1}" -f $h, (Get-Val 'IRIS_PORT'           '8445'))
Test-Service 'IntelOwl'        ("http://{0}:{1}"  -f $h, (Get-Val 'INTELOWL_PORT'       '8001'))
Test-Service 'MISP'            ("https://{0}:{1}" -f $h, (Get-Val 'MISP_HTTPS_PORT'      '8444'))

if ((Get-Val 'SOC_PROFILE' 'full') -eq 'full') {
    Test-Service 'Shuffle'  ("http://{0}:{1}" -f $h, (Get-Val 'SHUFFLE_HTTP_PORT' '3001'))
    Test-Service 'Grafana'  ("http://{0}:{1}" -f $h, (Get-Val 'GRAFANA_PORT'      '3000'))
    Test-Service 'Keycloak' ("http://{0}:{1}" -f $h, (Get-Val 'KEYCLOAK_PORT'     '8082'))
}

Write-Host ''
Write-Host 'Containers' -ForegroundColor White
# IntelOwl runs as its own Compose project, so match both.
$project = Get-Val 'COMPOSE_PROJECT_NAME' 'soc'
& docker ps --filter "label=com.docker.compose.project=$project" `
            --filter "label=com.docker.compose.project=intelowl" `
            --format 'table  {{.Names}}\t{{.Status}}\t{{.Ports}}'

Write-Host ''
Write-Host 'Disk' -ForegroundColor White
& docker system df | ForEach-Object { "  $_" }
Write-Host ''
