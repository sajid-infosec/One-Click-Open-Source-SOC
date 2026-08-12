<#
===========================================================================
 One Click Open Source SOC - Windows installer

   .\install-windows.ps1                 interactive
   .\install-windows.ps1 -Yes            take every default, no questions
   .\install-windows.ps1 -Profile core   lighter stack for a 16 GB laptop

 Windows runs the whole stack in Docker Desktop on the WSL2 backend. There
 is no native path: Wazuh's indexer, DFIR-IRIS, IntelOwl and MISP are all
 Linux-only server software. Running them in WSL2 containers is not a
 compromise, it is the supported way.

 If PowerShell refuses to run this file:
   Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
===========================================================================
#>

[CmdletBinding()]
param(
    [Alias('y', 'Defaults')]
    [switch] $Yes,

    [Alias('Profile')]
    [ValidateSet('full', 'core')]
    [string] $Tier = '',

    [int]    $Timeout = 60,

    [string] $EnvFile = '',

    [switch] $Reset,

    [switch] $NoPull,

    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$script:SocRoot   = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DockerDir = Join-Path $SocRoot 'docker'
$script:CertDir   = Join-Path $DockerDir 'config\wazuh_indexer_ssl_certs'
if (-not $EnvFile) { $EnvFile = Join-Path $SocRoot '.env' }
$script:CredFile  = Join-Path $SocRoot 'credentials.txt'
$script:LogFile   = Join-Path $SocRoot 'install.log'
$script:Cfg       = @{}

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

function Write-Log([string]$Level, [string]$Message) {
    $line = '{0} {1,-5} {2}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK'), $Level, $Message
    try { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 } catch { }
}

function Write-Step($m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan; Write-Log 'STEP' $m }
function Write-Info($m) { Write-Host "  -> $m" -ForegroundColor Blue;  Write-Log 'INFO' $m }
function Write-Ok  ($m) { Write-Host "  ok $m" -ForegroundColor Green; Write-Log 'OK'   $m }
function Write-Warn($m) { Write-Host "warn $m" -ForegroundColor Yellow; Write-Log 'WARN' $m }
function Write-Err ($m) { Write-Host " err $m" -ForegroundColor Red;    Write-Log 'ERR'  $m }
function Write-Skip($m) { Write-Host "skip $m" -ForegroundColor DarkGray; Write-Log 'SKIP' $m }

function Stop-WithError($m) { Write-Err $m; exit 1 }

function Show-Banner {
    Write-Host ''
    Write-Host '   ___             ___ _ _   _       ___  ___   ___ ' -ForegroundColor Cyan
    Write-Host '  / _ \ _ _  ___  / __| (_)_| |_    / __|/ _ \ / __|' -ForegroundColor Cyan
    Write-Host ' | (_) | '' \/ -_)| (__| | / _| / /  \__ \ (_) | (__ ' -ForegroundColor Cyan
    Write-Host '  \___/|_||_\___| \___|_|_\__|_\_\  |___/\___/ \___|' -ForegroundColor Cyan
    Write-Host '  One Click Open Source SOC - Wazuh . Suricata . DFIR-IRIS . IntelOwl' -ForegroundColor DarkGray
    Write-Host '  MISP . Shuffle . Grafana . Keycloak' -ForegroundColor DarkGray
    Write-Host ''
}

function Show-Usage {
@'
One Click Open Source SOC - Windows installer

Usage: .\install-windows.ps1 [options]

  -Yes, -y            Accept every default. No prompts. Passwords are
                      generated and written to credentials.txt.
  -Profile full|core  Which tier to deploy (default: full, or core when
                      Docker has under 16 GB)
  -Timeout <sec>      Seconds to wait on each prompt before taking the
                      default (default: 60)
  -EnvFile <path>     Use a different .env
  -Reset              Ignore existing answers and start the interview over
  -NoPull             Do not pull images, use what is cached
  -Help               This text

Before you start
  1. Install Docker Desktop with the WSL2 backend:
       https://docs.docker.com/desktop/install/windows-install/
  2. Docker Desktop > Settings > Resources
       Memory  16 GB or more for the full profile (24 GB is comfortable)
       Disk    60 GB or more
     On WSL2 the memory ceiling is set in %UserProfile%\.wslconfig:
       [wsl2]
       memory=24GB
     then: wsl --shutdown
  3. Run PowerShell as your normal user. Administrator is not required.
'@ | Write-Host
}

if ($Help) { Show-Usage; exit 0 }

# ---------------------------------------------------------------------------
# Prompt engine - every question has a default and a timeout, so an
# unattended run always completes.
# ---------------------------------------------------------------------------

function Test-Interactive {
    if ($Yes) { return $false }
    try { return ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) }
    catch { return $false }
}

function Read-HostWithTimeout {
    param([string] $Prompt, [int] $Seconds = 60, [switch] $Secret)

    Write-Host -NoNewline $Prompt
    $buffer   = New-Object System.Text.StringBuilder
    $deadline = (Get-Date).AddSeconds($Seconds)

    try {
        while ((Get-Date) -lt $deadline) {
            if ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)
                switch ($key.Key) {
                    'Enter'     { Write-Host ''; return $buffer.ToString() }
                    'Backspace' {
                        if ($buffer.Length -gt 0) {
                            [void]$buffer.Remove($buffer.Length - 1, 1)
                            if (-not $Secret) { Write-Host -NoNewline "`b `b" }
                        }
                    }
                    default {
                        if ($key.KeyChar -and -not [char]::IsControl($key.KeyChar)) {
                            [void]$buffer.Append($key.KeyChar)
                            if ($Secret) { Write-Host -NoNewline '*' } else { Write-Host -NoNewline $key.KeyChar }
                        }
                    }
                }
            } else {
                Start-Sleep -Milliseconds 40
            }
        }
    } catch {
        # No usable console (ISE, redirected input). Fall back and let the
        # caller's default apply.
        Write-Host ''
        return ''
    }

    Write-Host ''
    Write-Info "No input after $Seconds seconds - using the default."
    return ''
}

function Ask-Value {
    param(
        [Parameter(Mandatory = $true)][string] $Key,
        [Parameter(Mandatory = $true)][string] $Question,
        [Parameter(Mandatory = $true)][string] $Default,
        [scriptblock] $Validator
    )

    if ($script:Cfg.ContainsKey($Key) -and $script:Cfg[$Key]) {
        Write-Skip "$Question -> keeping existing value"
        return $script:Cfg[$Key]
    }

    if (-not (Test-Interactive)) {
        Write-Host ("  {0} [{1}]" -f $Question, $Default) -ForegroundColor DarkGray
        $script:Cfg[$Key] = $Default
        return $Default
    }

    for ($i = 0; $i -lt 3; $i++) {
        $reply = Read-HostWithTimeout -Prompt ("? {0} [{1}]: " -f $Question, $Default) -Seconds $Timeout
        if ([string]::IsNullOrWhiteSpace($reply)) { $reply = $Default }
        if (-not $Validator -or (& $Validator $reply)) {
            $script:Cfg[$Key] = $reply
            return $reply
        }
        Write-Warn "'$reply' is not valid here. Try again, or press Enter for the default."
    }
    Write-Warn "Too many invalid entries - using the default ($Default)."
    $script:Cfg[$Key] = $Default
    return $Default
}

function Ask-YesNo {
    param([string] $Key, [string] $Question, [string] $Default = 'yes')

    if ($script:Cfg.ContainsKey($Key) -and $script:Cfg[$Key]) { return $script:Cfg[$Key] }

    if (-not (Test-Interactive)) {
        Write-Host ("  {0} [{1}]" -f $Question, $Default) -ForegroundColor DarkGray
        $script:Cfg[$Key] = $Default
        return $Default
    }

    $hint  = if ($Default -eq 'no') { '[y/N]' } else { '[Y/n]' }
    $reply = Read-HostWithTimeout -Prompt ("? {0} {1}: " -f $Question, $hint) -Seconds $Timeout
    $value = switch -Regex ($reply.Trim().ToLower()) {
        '^y(es)?$' { 'yes'; break }
        '^n(o)?$'  { 'no';  break }
        default    { $Default }
    }
    $script:Cfg[$Key] = $value
    return $value
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function New-Password([int] $Length = 24) {
    $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
    $bytes = New-Object 'System.Byte[]' $Length
    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

# Guaranteed to satisfy a mixed-case-plus-digit policy. DFIR-IRIS seeds its
# default at 12 chars with an upper, a lower and a digit; "almost always
# passes" is not good enough for an unattended installer.
function New-PolicyPassword([int] $Length = 24) {
    for ($i = 0; $i -lt 20; $i++) {
        $pw = New-Password $Length
        if ($pw -cmatch '[A-Z]' -and $pw -cmatch '[a-z]' -and $pw -match '[0-9]') { return $pw }
    }
    return ('Soc' + (New-Password ($Length - 5)) + 'A1')
}

# IntelOwl validates DJANGO_SECRET against ^[a-z0-9!@#$%^&*(-_=+)]{50,}$ and
# silently regenerates it if the check fails, which would invalidate every
# session on restart. The lowercase-alphanumeric subset satisfies it.
function New-LowerAlnum([int] $Length = 50) {
    $chars = 'abcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
    $bytes = New-Object 'System.Byte[]' $Length
    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function Get-PrimaryIPv4 {
    try {
        $ip = (Get-NetIPConfiguration |
               Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } |
               Select-Object -First 1).IPv4Address.IPAddress
        if ($ip) { return $ip }
    } catch { }
    try {
        $ip = (Get-NetIPAddress -AddressFamily IPv4 |
               Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
               Select-Object -First 1).IPAddress
        if ($ip) { return $ip }
    } catch { }
    return '127.0.0.1'
}

function Test-ValidHost([string] $Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $ipRef = [ref]([System.Net.IPAddress]::Loopback)
    if ([System.Net.IPAddress]::TryParse($Value, $ipRef)) { return $true }
    return ($Value -match '^[A-Za-z0-9]([A-Za-z0-9.\-]*[A-Za-z0-9])?$')
}

function Test-ValidPort([string] $Value) {
    $n = 0
    if (-not [int]::TryParse($Value, [ref]$n)) { return $false }
    return ($n -ge 1 -and $n -le 65535)
}

function Get-Cfg([string] $Key, $Fallback = '') {
    if ($script:Cfg.ContainsKey($Key) -and $script:Cfg[$Key]) { return $script:Cfg[$Key] }
    return $Fallback
}

function Set-CfgDefault([string] $Key, $Value) {
    if (-not $script:Cfg.ContainsKey($Key) -or -not $script:Cfg[$Key]) { $script:Cfg[$Key] = $Value }
}

function Import-EnvFile([string] $Path) {
    if (-not (Test-Path $Path)) { return }
    Write-Info "Reading previous answers from $(Split-Path -Leaf $Path)"
    foreach ($line in (Get-Content -Path $Path -Encoding UTF8)) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $key = $line.Substring(0, $line.IndexOf('=')).Trim()
        $val = $line.Substring($line.IndexOf('=') + 1).Trim().Trim('"')
        if ($key -match '^[A-Za-z_][A-Za-z0-9_]*$') { $script:Cfg[$key] = $val }
    }
}

function Invoke-Compose {
    param([string[]] $Arguments)
    Push-Location $script:DockerDir
    try {
        $all = @('compose', '--env-file', $EnvFile) + $Arguments
        & docker @all
        return $LASTEXITCODE
    } finally {
        Pop-Location
    }
}

function Get-ProfileArgs {
    if ((Get-Cfg 'SOC_PROFILE' 'full') -eq 'full') { return @('--profile', 'full') }
    return @()
}

function Wait-ForUrl {
    param([string] $Url, [int] $TimeoutSeconds = 180, [string] $Label = '')
    if (-not $Label) { $Label = $Url }
    Write-Host -NoNewline "  waiting for $Label " -ForegroundColor DarkGray
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    # Accept the lab's self-signed certificates while polling.
    try { [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true } } catch { }
    while ((Get-Date) -lt $deadline) {
        try {
            Invoke-WebRequest -Uri $Url -TimeoutSec 5 -UseBasicParsing -ErrorAction Stop | Out-Null
            Write-Host ' up' -ForegroundColor Green
            return $true
        } catch {
            # Any HTTP response at all means the service is listening.
            if ($_.Exception.Response) { Write-Host ' up' -ForegroundColor Green; return $true }
        }
        Write-Host -NoNewline '.'
        Start-Sleep -Seconds 5
    }
    Write-Host ' still starting' -ForegroundColor Yellow
    return $false
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

function Invoke-Preflight {
    Write-Step 'Preflight'

    $os = Get-CimInstance Win32_OperatingSystem
    Write-Info ("Windows {0} ({1})" -f $os.Version, $os.Caption)

    $ramGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 0)
    if ($ramGb -lt 16) {
        Write-Warn "This machine reports $ramGb GB RAM. The full stack wants 16 GB minimum, 24 GB to be comfortable."
        Write-Warn "Consider: -Profile core"
    } else {
        Write-Ok "RAM: $ramGb GB"
    }

    $free = [math]::Round((Get-PSDrive -Name ($SocRoot.Substring(0,1))).Free / 1GB, 0)
    if ($free -lt 50) {
        Write-Warn "Free disk on $($SocRoot.Substring(0,1)): : $free GB. 50 GB+ recommended - log indices grow fast."
    } else {
        Write-Ok "Free disk: $free GB"
    }

    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
@'

  Docker Desktop is required and was not found on PATH.

      https://docs.docker.com/desktop/install/windows-install/

  Install it, choose the WSL2 backend, start it, wait for the whale icon in
  the system tray to stop animating, then run this script again.

'@ | Write-Host
        exit 1
    }

    & docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err 'Docker is installed but the engine is not responding.'
        Write-Err 'Start Docker Desktop and wait for it to finish starting, then re-run.'
        exit 1
    }

    & docker compose version 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Err 'Docker Compose v2 is not available. Update Docker Desktop.'
        exit 1
    }

    $serverOs = (& docker version --format '{{.Server.Os}}' 2>$null)
    if ($serverOs -and $serverOs -ne 'linux') {
        Write-Err "Docker is in Windows container mode. Right-click the tray icon and choose 'Switch to Linux containers'."
        exit 1
    }
    Write-Ok "Docker $(& docker version --format '{{.Server.Version}}' 2>$null) with Compose v2"

    $dmemRaw = & docker info --format '{{.MemTotal}}' 2>$null
    $dmem = 0
    if ([long]::TryParse($dmemRaw, [ref]$dmem) -and $dmem -gt 0) {
        $dmemGb = [math]::Round($dmem / 1GB, 0)
        if ($dmemGb -lt 16) {
            Write-Warn "Docker can only use $dmemGb GB - the full profile will be OOM-killed."
            Write-Warn 'Raise it in Docker Desktop > Settings > Resources > Memory,'
            Write-Warn 'or on WSL2 set memory=24GB in %UserProfile%\.wslconfig then run: wsl --shutdown'
            $script:LowDockerMemory = $true
        } else {
            Write-Ok "Docker memory allocation: $dmemGb GB"
        }
    }
}

# ---------------------------------------------------------------------------
# The interview
# ---------------------------------------------------------------------------

function Invoke-Interview {
    Write-Step 'Configuration'

    if ((Test-Path $EnvFile) -and -not $Reset) {
        Import-EnvFile $EnvFile
        Write-Info 'Existing configuration found. Answered questions are skipped. Start over with -Reset.'
    }

@'

  The address below is what agents connect back to and what gets baked into
  every web console URL. Use this machine's LAN IP if you want to enrol
  agents from other machines; localhost is fine for a single-box lab.

'@ | Write-Host

    Ask-Value -Key 'SOC_HOST' -Question 'Address for this SOC (IP or hostname)' `
              -Default (Get-PrimaryIPv4) -Validator { param($v) Test-ValidHost $v } | Out-Null

    Set-CfgDefault 'SOC_TIMEZONE' ([System.TimeZoneInfo]::Local.Id)

    $defaultProfile = 'full'
    if ($script:LowDockerMemory) { $defaultProfile = 'core' }
    if ($Tier) { $script:Cfg['SOC_PROFILE'] = $Tier }

@'

  Profiles:
    full   all nine components (Wazuh, Suricata, DFIR-IRIS, IntelOwl, MISP,
           Shuffle, Grafana, Keycloak) - about 24 GB to be comfortable
    core   Wazuh + DFIR-IRIS + IntelOwl + MISP only - about 12 GB

'@ | Write-Host

    Ask-Value -Key 'SOC_PROFILE' -Question 'Profile (full/core)' -Default $defaultProfile | Out-Null
    if (@('full','core') -notcontains (Get-Cfg 'SOC_PROFILE')) { $script:Cfg['SOC_PROFILE'] = 'full' }

    # Suricata inside Docker Desktop sees the WSL2 network, so there is no
    # useful interface question to ask here.
    Set-CfgDefault 'SURICATA_INTERFACE' 'eth0'

@'

  Credentials. The default for every one of these is a freshly generated
  24-character random password, written to credentials.txt. No password is
  hardcoded in this project.

'@ | Write-Host

    $auto = Ask-YesNo -Key 'SOC_AUTO_PASSWORDS' -Question 'Generate all passwords automatically' -Default 'yes'

    $secrets = @(
        @{ Key = 'WAZUH_INDEXER_PASSWORD';   Prompt = 'Wazuh indexer admin password' },
        @{ Key = 'WAZUH_API_PASSWORD';       Prompt = 'Wazuh API password (user wazuh-wui)' },
        @{ Key = 'WAZUH_DASHBOARD_PASSWORD'; Prompt = 'Wazuh dashboard service password' },
        @{ Key = 'IRIS_ADM_PASSWORD';             Prompt = 'DFIR-IRIS administrator password'; Policy = $true },
        @{ Key = 'IRIS_POSTGRES_PASSWORD';        Prompt = 'IRIS database password' },
        @{ Key = 'IRIS_POSTGRES_ADMIN_PASSWORD';  Prompt = 'IRIS database admin password' },
        @{ Key = 'INTELOWL_ADMIN_PASSWORD';       Prompt = 'IntelOwl admin password'; Policy = $true },
        @{ Key = 'INTELOWL_DB_PASSWORD';          Prompt = 'IntelOwl database password' },
        @{ Key = 'MISP_ADMIN_PASSWORD';      Prompt = 'MISP admin password' },
        @{ Key = 'MISP_DB_PASSWORD';         Prompt = 'MISP database password' },
        @{ Key = 'MISP_DB_ROOT_PASSWORD';    Prompt = 'MISP database root password' },
        @{ Key = 'SHUFFLE_ADMIN_PASSWORD';   Prompt = 'Shuffle admin password' },
        @{ Key = 'GRAFANA_ADMIN_PASSWORD';   Prompt = 'Grafana admin password' },
        @{ Key = 'KEYCLOAK_ADMIN_PASSWORD';  Prompt = 'Keycloak admin password' },
        @{ Key = 'KEYCLOAK_DB_PASSWORD';     Prompt = 'Keycloak database password' }
    )

    foreach ($s in $secrets) {
        if ($script:Cfg.ContainsKey($s.Key) -and $script:Cfg[$s.Key]) { continue }
        $usePolicy = ($s.ContainsKey('Policy') -and $s.Policy)
        if ($auto -eq 'yes' -or -not (Test-Interactive)) {
            $script:Cfg[$s.Key] = if ($usePolicy) { New-PolicyPassword 24 } else { New-Password 24 }
        } else {
            $reply = Read-HostWithTimeout -Prompt ("? {0} [Enter = auto-generate]: " -f $s.Prompt) -Seconds $Timeout -Secret
            if ([string]::IsNullOrWhiteSpace($reply)) {
                $reply = if ($usePolicy) { New-PolicyPassword 24 } else { New-Password 24 }
            }
            $script:Cfg[$s.Key] = $reply
        }
    }
    if ($auto -eq 'yes') { Write-Ok 'Generated 15 unique passwords' }

    # DFIR-IRIS builds its database URI by naive string formatting, so a
    # password containing + / # or @ breaks the connection outright.
    foreach ($k in @('IRIS_POSTGRES_PASSWORD', 'IRIS_POSTGRES_ADMIN_PASSWORD')) {
        if ($script:Cfg[$k] -match '[+/#@]') {
            Write-Warn "$k contains a character IRIS cannot use in a connection URI - regenerating."
            $script:Cfg[$k] = New-Password 24
        }
    }

    Set-CfgDefault 'IRIS_ADM_USERNAME'           'administrator'
    Set-CfgDefault 'IRIS_ADM_EMAIL'              'administrator@soc.local'
    Set-CfgDefault 'IRIS_ADM_API_KEY'            (New-Password 64)
    Set-CfgDefault 'IRIS_SECRET_KEY'             (New-Password 60)
    Set-CfgDefault 'IRIS_SECURITY_PASSWORD_SALT' (New-Password 60)
    Set-CfgDefault 'IRIS_AUTHENTICATION_TYPE'    'local'
    Set-CfgDefault 'IRIS_POSTGRES_USER'          'postgres'
    Set-CfgDefault 'IRIS_POSTGRES_ADMIN_USER'    'raptor'
    Set-CfgDefault 'IRIS_POSTGRES_DB'            'iris_db'
    Set-CfgDefault 'INTELOWL_ADMIN_USER'         'admin'
    Set-CfgDefault 'INTELOWL_ADMIN_EMAIL'        'admin@soc.local'
    Set-CfgDefault 'INTELOWL_DB_USER'            'intelowl'
    Set-CfgDefault 'INTELOWL_DB_NAME'            'intel_owl_db'
    Set-CfgDefault 'INTELOWL_DJANGO_SECRET'      (New-LowerAlnum 50)
    Set-CfgDefault 'MISP_ADMIN_EMAIL'            'admin@soc.local'
    Set-CfgDefault 'MISP_ORG_NAME'               'OneClickSOC'
    Set-CfgDefault 'MISP_ADMIN_KEY'              (New-Password 40)
    Set-CfgDefault 'MISP_DB_NAME'                'misp'
    Set-CfgDefault 'MISP_DB_USER'                'misp'
    Set-CfgDefault 'MISP_CRON_PULLALL'           '0'
    Set-CfgDefault 'SHUFFLE_ADMIN_USER'          'admin@shuffler.io'
    Set-CfgDefault 'SHUFFLE_API_KEY'             (New-Password 40)
    Set-CfgDefault 'SHUFFLE_OPENSEARCH_PASSWORD' (New-Password 24)
    Set-CfgDefault 'GRAFANA_ADMIN_USER'          'admin'
    Set-CfgDefault 'KEYCLOAK_ADMIN_USER'         'admin'

    # Ports
    $ports = @{
        WAZUH_DASHBOARD_PORT = '8443'; WAZUH_INDEXER_PORT = '9200'
        WAZUH_API_PORT       = '55000'; WAZUH_AGENT_PORT  = '1514'
        WAZUH_ENROLL_PORT    = '1515'; WAZUH_SYSLOG_PORT  = '514'
        IRIS_PORT            = '8445'; INTELOWL_PORT      = '8001'
        MISP_HTTP_PORT       = '8081'; MISP_HTTPS_PORT    = '8444'
        SHUFFLE_HTTP_PORT    = '3001'; SHUFFLE_HTTPS_PORT = '3443'
        GRAFANA_PORT         = '3000'; KEYCLOAK_PORT      = '8082'
    }
    foreach ($k in $ports.Keys) { Set-CfgDefault $k $ports[$k] }

    $custom = Ask-YesNo -Key 'SOC_CUSTOM_PORTS' -Question 'Customise host ports (defaults avoid the usual clashes)' -Default 'no'
    if ($custom -eq 'yes') {
        foreach ($p in @(
            @{ Key = 'WAZUH_DASHBOARD_PORT'; Prompt = 'Wazuh dashboard port' },
            @{ Key = 'IRIS_PORT';            Prompt = 'DFIR-IRIS port' },
            @{ Key = 'INTELOWL_PORT';        Prompt = 'IntelOwl port' },
            @{ Key = 'MISP_HTTPS_PORT';      Prompt = 'MISP HTTPS port' },
            @{ Key = 'SHUFFLE_HTTP_PORT';    Prompt = 'Shuffle port' },
            @{ Key = 'GRAFANA_PORT';         Prompt = 'Grafana port' },
            @{ Key = 'KEYCLOAK_PORT';        Prompt = 'Keycloak port' }
        )) {
            $existing = $script:Cfg[$p.Key]
            $script:Cfg.Remove($p.Key) | Out-Null
            Ask-Value -Key $p.Key -Question $p.Prompt -Default $existing -Validator { param($v) Test-ValidPort $v } | Out-Null
        }
    }

    Set-CfgDefault 'MISP_BASE_URL'    ("https://{0}:{1}" -f (Get-Cfg 'SOC_HOST'), (Get-Cfg 'MISP_HTTPS_PORT'))
    Set-CfgDefault 'GRAFANA_ROOT_URL' ("http://{0}:{1}"  -f (Get-Cfg 'SOC_HOST'), (Get-Cfg 'GRAFANA_PORT'))

    Set-JvmHeaps
    Save-EnvFile
}

function Set-JvmHeaps {
    $dmemRaw = & docker info --format '{{.MemTotal}}' 2>$null
    $dmem = 0
    [void][long]::TryParse($dmemRaw, [ref]$dmem)
    $gb = if ($dmem -gt 0) { [math]::Round($dmem / 1GB, 0) } else { 16 }

    # Only two JVMs left: the Wazuh indexer and Shuffle's OpenSearch.
    if     ($gb -ge 32) { $h = @('4g','2g') }
    elseif ($gb -ge 24) { $h = @('3g','1g') }
    elseif ($gb -ge 16) { $h = @('2g','1g') }
    else                { $h = @('1g','512m') }

    Set-CfgDefault 'WAZUH_INDEXER_HEAP'      $h[0]
    Set-CfgDefault 'SHUFFLE_OPENSEARCH_HEAP' $h[1]
    Write-Info "JVM heaps sized for $gb GB of Docker memory (Wazuh indexer $($h[0]))"
}

function Save-EnvFile {
    # Pinned versions. Bump one at a time - see docs/versions.md.
    $versions = @{
        WAZUH_VERSION = '4.14.7'
        IRIS_VERSION = 'v2.4.29'; INTELOWL_VERSION = 'v6.7.0'
        RABBITMQ_VERSION = '3-management-alpine'
        MISP_CORE_VERSION = 'v2.5.44'; MISP_MODULES_VERSION = 'v3.0.9'
        MARIADB_VERSION = '10.11'; VALKEY_VERSION = '7.2'
        SHUFFLE_VERSION = 'latest'; SHUFFLE_OPENSEARCH_VERSION = '3.2.0'
        GRAFANA_VERSION = '13.1.3'; KEYCLOAK_VERSION = '26.7.1'; POSTGRES_VERSION = '16'
        SURICATA_IMAGE = 'jasonish/suricata:latest'
        COMPOSE_PROJECT_NAME = 'soc'; SOC_NETWORK = 'soc-net'; SOC_INSTALL_MODE = 'docker'
    }
    foreach ($k in $versions.Keys) { Set-CfgDefault $k $versions[$k] }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# One Click Open Source SOC')
    $lines.Add("# Generated $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K') - do not commit this file.")
    $lines.Add('')
    foreach ($k in ($script:Cfg.Keys | Sort-Object)) {
        # Interview-only answers do not belong in the runtime env.
        if ($k -in @('SOC_AUTO_PASSWORDS', 'SOC_CUSTOM_PORTS')) { continue }
        $lines.Add(('{0}="{1}"' -f $k, $script:Cfg[$k]))
    }

    # UTF8 without BOM: Compose chokes on a BOM in --env-file.
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($EnvFile, ($lines -join "`r`n") + "`r`n", $utf8)

    # Owner-only ACL, the closest Windows analogue of chmod 600.
    try {
        $acl = Get-Acl $EnvFile
        $acl.SetAccessRuleProtection($true, $false)
        $acl.Access | ForEach-Object { [void]$acl.RemoveAccessRule($_) }
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().Name,
            'FullControl', 'Allow')
        $acl.SetAccessRule($rule)
        Set-Acl -Path $EnvFile -AclObject $acl
    } catch { Write-Warn 'Could not restrict permissions on .env - review them yourself.' }

    Write-Ok "Wrote $EnvFile"
}

# ---------------------------------------------------------------------------
# Stack preparation
# ---------------------------------------------------------------------------

function New-WazuhCertificates {
    Write-Step 'Wazuh certificates'

    if ((Test-Path (Join-Path $CertDir 'root-ca.pem')) -and
        (Test-Path (Join-Path $CertDir 'wazuh.indexer.pem'))) {
        Write-Skip 'Certificates already present'
        return $true
    }

    New-Item -ItemType Directory -Force -Path $CertDir | Out-Null
    Write-Info 'Generating a private CA and node certificates'

    $certsYml = Join-Path $DockerDir 'config\certs.yml'
    & docker run --rm -v "${CertDir}:/certificates/" -v "${certsYml}:/config/certs.yml:ro" `
        -e CERTS_DIR=/certificates `
        "wazuh/wazuh-certs-generator:0.0.2" 2>&1 | Out-Null

    if ($LASTEXITCODE -ne 0) {
        Write-Err 'Certificate generation failed. Run the docker command by hand to see why.'
        return $false
    }

    $nested = Join-Path $CertDir 'wazuh_indexer_ssl_certs'
    if (Test-Path $nested) {
        Get-ChildItem $nested | Move-Item -Destination $CertDir -Force
        Remove-Item $nested -Force -Recurse
    }

    $rootCa = Join-Path $CertDir 'root-ca.pem'
    if (Test-Path $rootCa) { Copy-Item $rootCa (Join-Path $CertDir 'root-ca-manager.pem') -Force }

    $n = (Get-ChildItem -Path $CertDir -Filter '*.pem' -ErrorAction SilentlyContinue).Count
    Write-Ok "Generated $n certificate files"
    return $true
}

function Get-BcryptHash([string] $Plain) {
    # Uses the hash tool inside the indexer image - no bcrypt dependency on
    # Windows, and it is guaranteed to match what the indexer expects.
    # The password goes in as an environment variable rather than being
    # interpolated into the command string - a custom password containing a
    # quote would otherwise break out of it.
    $wazuh = Get-Cfg 'WAZUH_VERSION' '4.14.7'
    $cmd = 'OPENSEARCH_JAVA_HOME=/usr/share/wazuh-indexer/jdk /usr/share/wazuh-indexer/plugins/opensearch-security/tools/hash.sh -p "$SOC_PW" 2>/dev/null'
    $out = & docker run --rm -e "SOC_PW=$Plain" "wazuh/wazuh-indexer:$wazuh" bash -c $cmd 2>$null
    if (-not $out) { return '' }
    $match = @($out | Where-Object { $_ -match '^\$2[aby]\$' })
    if ($match.Count -eq 0) { return '' }
    return $match[-1].Trim()
}

function New-InternalUsers {
    Write-Step 'Wazuh indexer users'

    $tpl = Join-Path $DockerDir 'config\wazuh_indexer\internal_users.yml.template'
    $out = Join-Path $DockerDir 'config\wazuh_indexer\internal_users.yml'

    if ((Test-Path $out) -and -not $Reset) { Write-Skip 'internal_users.yml already rendered'; return $true }

    Write-Info 'Computing bcrypt hashes (this pulls the indexer image if needed)'
    $adminHash = Get-BcryptHash (Get-Cfg 'WAZUH_INDEXER_PASSWORD')
    $dashHash  = Get-BcryptHash (Get-Cfg 'WAZUH_DASHBOARD_PASSWORD')

    if (-not $adminHash -or -not $dashHash) {
        Write-Err 'Could not compute password hashes with the indexer image.'
        Write-Err 'The stack cannot start with an unhashed internal_users.yml.'
        return $false
    }

    $content = (Get-Content $tpl -Raw -Encoding UTF8).
        Replace('__ADMIN_HASH__', $adminHash).
        Replace('__KIBANASERVER_HASH__', $dashHash)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($out, ($content -replace "`r`n", "`n"), $utf8)
    Write-Ok 'Rendered internal_users.yml'
    return $true
}

function New-KeycloakRealm {
    if ((Get-Cfg 'SOC_PROFILE' 'full') -ne 'full') { return }
    $tpl = Join-Path $DockerDir 'config\keycloak\soc-realm.json.template'
    $out = Join-Path $DockerDir 'config\keycloak\soc-realm.json'
    if (-not (Test-Path $tpl)) { return }
    $content = (Get-Content $tpl -Raw -Encoding UTF8).Replace('__SOC_HOST__', (Get-Cfg 'SOC_HOST'))
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($out, ($content -replace "`r`n", "`n"), $utf8)
    Write-Ok "Rendered Keycloak realm for host $(Get-Cfg 'SOC_HOST')"
}

function New-IrisCertificate {
    Write-Step 'DFIR-IRIS certificate'

    $certRoot = Join-Path $DockerDir 'config\iris\certificates'
    $web = Join-Path $certRoot 'web_certificates'
    $ca  = Join-Path $certRoot 'rootCA'
    foreach ($d in @($web, $ca, (Join-Path $certRoot 'ldap'))) {
        New-Item -ItemType Directory -Force -Path $d | Out-Null
    }

    if ((Test-Path (Join-Path $web 'iris_cert.pem')) -and
        (Test-Path (Join-Path $web 'iris_key.pem')) -and -not $Reset) {
        Write-Skip 'IRIS certificate already generated'
        return $true
    }

    # Upstream ships a self-signed certificate that expired in December 2022.
    # nginx starts happily with it and every browser then refuses to connect,
    # which is a baffling first-run failure. Generate a real one instead.
    $h = Get-Cfg 'SOC_HOST' 'localhost'
    $ipRef = [ref]([System.Net.IPAddress]::Loopback)
    $san = if ([System.Net.IPAddress]::TryParse($h, $ipRef)) {
        "IP:$h,DNS:localhost,DNS:iris-nginx,IP:127.0.0.1"
    } else {
        "DNS:$h,DNS:localhost,DNS:iris-nginx,IP:127.0.0.1"
    }

    Write-Info "Generating a CA and server certificate for $h"

    # Windows has no openssl, so borrow one from a container.
    $script = @'
set -e
openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes   -keyout /certs/rootCA/irisRootCAKey.pem -out /certs/rootCA/irisRootCACert.pem   -subj "/C=XX/O=One Click Open Source SOC/CN=One Click SOC Lab CA"
openssl req -newkey rsa:2048 -nodes   -keyout /certs/web_certificates/iris_key.pem -out /tmp/iris.csr   -subj "/C=XX/O=One Click Open Source SOC/CN=${CN}"
printf "subjectAltName=%s\nextendedKeyUsage=serverAuth\n" "$SAN" > /tmp/ext.cnf
openssl x509 -req -in /tmp/iris.csr -days 825 -sha256   -CA /certs/rootCA/irisRootCACert.pem -CAkey /certs/rootCA/irisRootCAKey.pem   -CAcreateserial -out /certs/web_certificates/iris_cert.pem -extfile /tmp/ext.cnf
'@ -replace "`r`n", "`n"

    & docker run --rm -v "${certRoot}:/certs" -e "SAN=$san" -e "CN=$h" `
        'alpine/openssl:latest' sh -c $script 2>&1 | Out-Null

    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $web 'iris_cert.pem'))) {
        Write-Err 'Could not generate the IRIS certificate.'
        return $false
    }
    Write-Ok 'IRIS certificate valid for 825 days'
    return $true
}

# ---------------------------------------------------------------------------
# IntelOwl - a separate Compose project from its own upstream checkout.
# See lib/intelowl.sh for the reasoning; this mirrors it.
# ---------------------------------------------------------------------------

function Invoke-IntelOwlCompose {
    param([string[]] $Arguments)
    $dir = Join-Path $SocRoot 'vendor\intelowl'
    if (-not (Test-Path $dir)) { return 1 }
    Push-Location $dir
    try {
        $all = @('compose', '--project-directory', 'docker',
                 '-f', 'docker/default.yml',
                 '-f', 'docker/postgres.override.yml',
                 '-f', 'docker/redis.override.yml',
                 '-f', 'docker/soc.override.yml',
                 '-p', 'intelowl') + $Arguments
        & docker @all
        return $LASTEXITCODE
    } finally { Pop-Location }
}

function Install-IntelOwl {
    Write-Step 'IntelOwl (enrichment)'

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Err 'git is required to fetch IntelOwl. Install it from https://git-scm.com/download/win'
        return $false
    }

    $dir = Join-Path $SocRoot 'vendor\intelowl'
    $tag = Get-Cfg 'INTELOWL_VERSION' 'v6.7.0'

    if (Test-Path (Join-Path $dir '.git')) {
        Write-Skip "IntelOwl checkout already present"
    } else {
        Write-Info "Cloning IntelOwl $tag (shallow)"
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dir) | Out-Null
        & git clone --depth 1 --branch $tag 'https://github.com/intelowlproject/IntelOwl.git' $dir 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Err "Could not clone IntelOwl $tag"; return $false }
        Write-Ok "IntelOwl $tag checked out"
    }

    $d = Join-Path $dir 'docker'
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $nl = "`n"

    [System.IO.File]::WriteAllText((Join-Path $d '.env'),
        "REACT_APP_INTELOWL_VERSION=$tag$nl", $utf8)

    $appEnv = @(
        "DJANGO_SECRET=$(Get-Cfg 'INTELOWL_DJANGO_SECRET')",
        'DB_HOST=postgres', 'DB_PORT=5432',
        "DB_USER=$(Get-Cfg 'INTELOWL_DB_USER' 'intelowl')",
        "DB_PASSWORD=$(Get-Cfg 'INTELOWL_DB_PASSWORD')",
        'DB_SSL=False',
        "DB_NAME=$(Get-Cfg 'INTELOWL_DB_NAME' 'intel_owl_db')",
        'OLD_JOBS_RETENTION_DAYS=14',
        "INTELOWL_WEB_CLIENT_DOMAIN=$(Get-Cfg 'SOC_HOST' 'localhost')",
        'DEFAULT_FROM_EMAIL=intelowl@soc.local', 'DEFAULT_EMAIL=intelowl@soc.local',
        'LOCAL_STORAGE=True', 'STAGE=production', 'DEBUG=False',
        'LDAP_ENABLED=False', 'RADIUS_AUTH_ENABLED=False',
        'HTTPS_ENABLED=not_enabled', 'PUBLIC_DEPLOYMENT=False',
        'BROKER_URL=redis://redis:6379/1', 'WEBSOCKETS_URL=redis://redis:6379/0',
        '# Elasticsearch stays off - this is why the stack has no',
        '# Elastic-licensed component in it.',
        'ELASTICSEARCH_DSL_ENABLED=False', 'ELASTICSEARCH_BI_ENABLED=False',
        'TEST_IP=8.8.8.8', 'TEST_DOMAIN=www.google.com',
        'TEST_URL=https://www.google.com/search?test',
        'TEST_MD5=446c5fbb11b9ce058450555c1c27153c'
    ) -join $nl
    [System.IO.File]::WriteAllText((Join-Path $d 'env_file_app'), $appEnv + $nl, $utf8)

    $pgEnv = @(
        "POSTGRES_PASSWORD=$(Get-Cfg 'INTELOWL_DB_PASSWORD')",
        "POSTGRES_USER=$(Get-Cfg 'INTELOWL_DB_USER' 'intelowl')",
        "POSTGRES_DB=$(Get-Cfg 'INTELOWL_DB_NAME' 'intel_owl_db')"
    ) -join $nl
    [System.IO.File]::WriteAllText((Join-Path $d 'env_file_postgres'), $pgEnv + $nl, $utf8)

    $override = @"
# Generated by One Click Open Source SOC - do not edit by hand.
networks:
  soc:
    name: $(Get-Cfg 'SOC_NETWORK' 'soc-net')
    external: true

services:
  postgres:
    networks: [soc]
  redis:
    networks: [soc]
  uwsgi:
    networks: [soc]
  daphne:
    networks: [soc]
  celery_beat:
    networks: [soc]
  celery_worker_default:
    networks: [soc]
  nginx:
    networks: [soc]
    ports:
      - "$(Get-Cfg 'INTELOWL_PORT' '8001'):80"
"@ -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText((Join-Path $d 'soc.override.yml'), $override, $utf8)

    Write-Ok 'Wrote IntelOwl env files and network override'

    & docker network inspect (Get-Cfg 'SOC_NETWORK' 'soc-net') 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { & docker network create (Get-Cfg 'SOC_NETWORK' 'soc-net') 2>&1 | Out-Null }

    if (-not $NoPull) {
        Write-Info 'Pulling IntelOwl images'
        Invoke-IntelOwlCompose @('pull', '--quiet') | Out-Null
    }

    $code = Invoke-IntelOwlCompose @('up', '-d')
    if ($code -ne 0) { Write-Err 'IntelOwl failed to start.'; return $false }
    Write-Ok 'IntelOwl containers created'

    Wait-ForIntelOwl
    New-IntelOwlAdmin
    return $true
}

function Wait-ForIntelOwl {
    # First boot runs a long chain of Django migrations - upstream sets the
    # uwsgi healthcheck start_period to 300s for exactly this reason.
    Write-Host -NoNewline '  waiting for IntelOwl migrations ' -ForegroundColor DarkGray
    $deadline = (Get-Date).AddSeconds(420)
    while ((Get-Date) -lt $deadline) {
        $state = & docker inspect -f '{{.State.Health.Status}}' intelowl_uwsgi 2>$null
        if ($state -eq 'healthy') { Write-Host ' ready' -ForegroundColor Green; return $true }
        Write-Host -NoNewline '.'
        Start-Sleep -Seconds 10
    }
    Write-Host ' still migrating' -ForegroundColor Yellow
    return $false
}

function New-IntelOwlAdmin {
    # IntelOwl has no env var for the first admin. This is the same
    # create_superuser call their own dev entrypoint uses, made idempotent.
    $py = @'
import os
from django.contrib.auth import get_user_model
User = get_user_model()
u = os.environ["SOC_IO_USER"]
if User.objects.filter(username=u).first() is None:
    User.objects.create_superuser(u, os.environ["SOC_IO_EMAIL"], os.environ["SOC_IO_PASS"])
    print("created")
else:
    print("exists")
'@ -replace "`r`n", "`n"

    # PowerShell has no "< file" input redirection, so pipe it in.
    $py | & docker exec -i `
        -e "SOC_IO_USER=$(Get-Cfg 'INTELOWL_ADMIN_USER' 'admin')" `
        -e "SOC_IO_EMAIL=$(Get-Cfg 'INTELOWL_ADMIN_EMAIL' 'admin@soc.local')" `
        -e "SOC_IO_PASS=$(Get-Cfg 'INTELOWL_ADMIN_PASSWORD')" `
        intelowl_uwsgi python3 manage.py shell 2>&1 | Out-Null

    if ($LASTEXITCODE -eq 0) {
        Write-Ok "IntelOwl admin ready ($(Get-Cfg 'INTELOWL_ADMIN_USER' 'admin'))"
    } else {
        Write-Warn 'Could not create the IntelOwl admin automatically. Create it with:'
        Write-Warn '  docker exec -ti intelowl_uwsgi python3 manage.py createsuperuser'
    }
}

function Invoke-StackUp {
    if (-not $NoPull) {
        Write-Step 'Pulling images'
        Write-Info 'First run downloads roughly 8-12 GB. This is the slow part.'
        Invoke-Compose ((Get-ProfileArgs) + @('pull', '--quiet')) | Out-Null
    }

    Write-Step 'Starting the stack'
    $code = Invoke-Compose ((Get-ProfileArgs) + @('up', '-d', '--remove-orphans'))
    if ($code -ne 0) {
        Write-Err 'Compose failed to start the stack.'
        Write-Err 'Inspect with: cd docker; docker compose logs --tail=50'
        return $false
    }
    Write-Ok 'Containers created'
    return $true
}

function Wait-ForStack {
    Write-Step 'Waiting for services'
    Write-Info 'IRIS migrations and the MISP first boot take a few minutes.'

    [void](Wait-ForUrl "https://localhost:$(Get-Cfg 'WAZUH_INDEXER_PORT')"   300 'Wazuh indexer')
    [void](Wait-ForUrl "https://localhost:$(Get-Cfg 'WAZUH_DASHBOARD_PORT')" 300 'Wazuh dashboard')
    [void](Wait-ForUrl "https://localhost:$(Get-Cfg 'IRIS_PORT')"            420 'DFIR-IRIS')
    [void](Wait-ForUrl "http://localhost:$(Get-Cfg 'INTELOWL_PORT')"         300 'IntelOwl')
    [void](Wait-ForUrl "https://localhost:$(Get-Cfg 'MISP_HTTPS_PORT')"      600 'MISP')

    if ((Get-Cfg 'SOC_PROFILE' 'full') -eq 'full') {
        [void](Wait-ForUrl "http://localhost:$(Get-Cfg 'SHUFFLE_HTTP_PORT')" 300 'Shuffle')
        [void](Wait-ForUrl "http://localhost:$(Get-Cfg 'GRAFANA_PORT')"      180 'Grafana')
        [void](Wait-ForUrl "http://localhost:$(Get-Cfg 'KEYCLOAK_PORT')"     240 'Keycloak')
    }
}

# ---------------------------------------------------------------------------
# Credentials + summary
# ---------------------------------------------------------------------------

function Save-Credentials {
    $h = Get-Cfg 'SOC_HOST' 'localhost'
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('One Click Open Source SOC - credentials')
    [void]$sb.AppendLine("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')")
    [void]$sb.AppendLine("Host:      $h")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Keep this file out of version control. It is already in .gitignore.')
    [void]$sb.AppendLine('-------------------------------------------------------------------')
    [void]$sb.AppendLine('')

    function Add-Cred($name, $url, $user, $pass) {
        [void]$sb.AppendLine($name)
        [void]$sb.AppendLine("  url:      $url")
        [void]$sb.AppendLine("  username: $user")
        [void]$sb.AppendLine("  password: $pass")
        [void]$sb.AppendLine('')
    }

    Add-Cred 'Wazuh dashboard' "https://${h}:$(Get-Cfg 'WAZUH_DASHBOARD_PORT')" 'admin' (Get-Cfg 'WAZUH_INDEXER_PASSWORD')
    Add-Cred 'Wazuh API'       "https://${h}:$(Get-Cfg 'WAZUH_API_PORT')"       'wazuh-wui' (Get-Cfg 'WAZUH_API_PASSWORD')
    Add-Cred 'DFIR-IRIS'       "https://${h}:$(Get-Cfg 'IRIS_PORT')"           (Get-Cfg 'IRIS_ADM_USERNAME') (Get-Cfg 'IRIS_ADM_PASSWORD')
    [void]$sb.AppendLine("  IRIS API key: $(Get-Cfg 'IRIS_ADM_API_KEY')")
    [void]$sb.AppendLine('')
    Add-Cred 'IntelOwl'        "http://${h}:$(Get-Cfg 'INTELOWL_PORT')"         (Get-Cfg 'INTELOWL_ADMIN_USER') (Get-Cfg 'INTELOWL_ADMIN_PASSWORD')
    Add-Cred 'MISP'            "https://${h}:$(Get-Cfg 'MISP_HTTPS_PORT')"      (Get-Cfg 'MISP_ADMIN_EMAIL') (Get-Cfg 'MISP_ADMIN_PASSWORD')
    [void]$sb.AppendLine("  MISP API key: $(Get-Cfg 'MISP_ADMIN_KEY')")
    [void]$sb.AppendLine('')

    if ((Get-Cfg 'SOC_PROFILE' 'full') -eq 'full') {
        Add-Cred 'Shuffle'        "http://${h}:$(Get-Cfg 'SHUFFLE_HTTP_PORT')" (Get-Cfg 'SHUFFLE_ADMIN_USER') (Get-Cfg 'SHUFFLE_ADMIN_PASSWORD')
        [void]$sb.AppendLine("  Shuffle API key: $(Get-Cfg 'SHUFFLE_API_KEY')")
        [void]$sb.AppendLine('')
        Add-Cred 'Grafana'        "http://${h}:$(Get-Cfg 'GRAFANA_PORT')"  (Get-Cfg 'GRAFANA_ADMIN_USER')  (Get-Cfg 'GRAFANA_ADMIN_PASSWORD')
        Add-Cred 'Keycloak admin' "http://${h}:$(Get-Cfg 'KEYCLOAK_PORT')" (Get-Cfg 'KEYCLOAK_ADMIN_USER') (Get-Cfg 'KEYCLOAK_ADMIN_PASSWORD')
    }

    [void]$sb.AppendLine('-------------------------------------------------------------------')
    [void]$sb.AppendLine('DFIR-IRIS prints the administrator password to its own log on first')
    [void]$sb.AppendLine('boot, whether or not you set one. Scrub it once you are in:')
    [void]$sb.AppendLine('  docker logs soc-iris-app | findstr create_safe_admin')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('The IRIS admin password is applied only at FIRST start. Changing it in')
    [void]$sb.AppendLine('.env later has no effect - rotate it in the UI instead.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('IntelOwl issues API tokens per user from the GUI under')
    [void]$sb.AppendLine('API Access/Sessions, or via POST /api/auth/apiaccess.')

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($script:CredFile, $sb.ToString(), $utf8)

    try {
        $acl = Get-Acl $script:CredFile
        $acl.SetAccessRuleProtection($true, $false)
        $acl.Access | ForEach-Object { [void]$acl.RemoveAccessRule($_) }
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().Name, 'FullControl', 'Allow')
        $acl.SetAccessRule($rule)
        Set-Acl -Path $script:CredFile -AclObject $acl
    } catch { Write-Warn 'Could not restrict permissions on credentials.txt.' }

    Write-Ok "Wrote $script:CredFile"
}

function Show-Summary {
    $h = Get-Cfg 'SOC_HOST' 'localhost'
    Write-Host ''
    Write-Host 'The lab is up.' -ForegroundColor Green
    Write-Host 'Credentials are in credentials.txt.' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host ("  {0,-18} https://{1}:{2}" -f 'Wazuh dashboard', $h, (Get-Cfg 'WAZUH_DASHBOARD_PORT'))
    Write-Host ("  {0,-18} https://{1}:{2}" -f 'DFIR-IRIS',       $h, (Get-Cfg 'IRIS_PORT'))
    Write-Host ("  {0,-18} http://{1}:{2}"  -f 'IntelOwl',        $h, (Get-Cfg 'INTELOWL_PORT'))
    Write-Host ("  {0,-18} https://{1}:{2}" -f 'MISP',            $h, (Get-Cfg 'MISP_HTTPS_PORT'))
    if ((Get-Cfg 'SOC_PROFILE' 'full') -eq 'full') {
        Write-Host ("  {0,-18} http://{1}:{2}" -f 'Shuffle',  $h, (Get-Cfg 'SHUFFLE_HTTP_PORT'))
        Write-Host ("  {0,-18} http://{1}:{2}" -f 'Grafana',  $h, (Get-Cfg 'GRAFANA_PORT'))
        Write-Host ("  {0,-18} http://{1}:{2}" -f 'Keycloak', $h, (Get-Cfg 'KEYCLOAK_PORT'))
    }
@'

  Next
    .\scripts\status.ps1        what is running, and on which port
    docs\first-run.md           the 20-minute guided tour
    docs\enroll-agents.md       get real telemetry in
    LICENSING.md                every component, licence and OSI status

  Browsers will warn about the self-signed certificates. That is expected
  for a lab; docs\troubleshooting.md covers replacing them.

  Suricata note: inside Docker Desktop it sees the WSL2 virtual network,
  not your LAN. Use it to replay PCAPs. For real traffic you want a Linux
  sensor - docker\config\suricata\README.md explains why.

'@ | Write-Host
}

# ---------------------------------------------------------------------------

function Main {
    Show-Banner
    try { Set-Content -Path $script:LogFile -Value '' -Encoding UTF8 } catch { }
    Write-Info "Log: $script:LogFile"

    Invoke-Preflight
    Invoke-Interview
    Import-EnvFile $EnvFile

    if (-not (New-WazuhCertificates)) { Stop-WithError 'Certificate generation failed.' }
    if (-not (New-InternalUsers))     { Stop-WithError 'Could not prepare indexer users.' }
    if (-not (New-IrisCertificate))   { Stop-WithError 'IRIS certificate generation failed.' }
    New-KeycloakRealm
    if (-not (Invoke-StackUp))        { Stop-WithError 'Stack failed to start.' }
    if (-not (Install-IntelOwl)) {
        Write-Warn 'IntelOwl did not come up cleanly; the rest of the stack is unaffected.'
    }
    Wait-ForStack

    Save-Credentials
    Show-Summary
    Write-Ok "Done. Full log in $script:LogFile"
}

Main
