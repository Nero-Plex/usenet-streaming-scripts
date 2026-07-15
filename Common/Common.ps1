# =============================================================================
# Common.ps1  --  Shared helpers for the Usenet Streaming toolkit
# =============================================================================
# Dot-source this at the top of every script:
#
#   . "$PSScriptRoot\..\Common\Common.ps1"
#   Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name
#
# Provides:
#   - Config loading (from ../config/config.ps1)
#   - Timestamped file + console logging
#   - SQLite hot-backup helper
#   - REST wrappers for Radarr, Sonarr, Seerr, Plex, NzbDAV
#   - rclone rc API wrapper
# =============================================================================

# -----------------------------------------------------------------------------
# Config
# -----------------------------------------------------------------------------
function Import-UsenetConfig {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\config.ps1')
    )

    if (-not (Test-Path $ConfigPath)) {
        throw "Config file not found: $ConfigPath`n" +
              "Copy config.example.ps1 to config.ps1 and fill in your values."
    }

    . $ConfigPath

    if (-not $Global:UsenetConfig) {
        throw "config.ps1 did not populate `$Global:UsenetConfig. Check the file."
    }

    # Ensure log and backup directories exist
    foreach ($p in @($Global:UsenetConfig.Paths.LogRoot, $Global:UsenetConfig.Paths.BackupRoot)) {
        if (-not (Test-Path $p)) {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
    }

    return $Global:UsenetConfig
}

# -----------------------------------------------------------------------------
# Logging
# -----------------------------------------------------------------------------
$Script:LogFile = $null
$Script:LogLevel = 'INFO'
$Script:LogConsole = $true
$Script:LogLevels = @{ DEBUG = 0; INFO = 1; WARN = 2; ERROR = 3 }

function Initialize-Log {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptName
    )

    $cfg = $Global:UsenetConfig
    $Script:LogLevel = $cfg.Logging.Level
    $Script:LogConsole = $cfg.Logging.Console

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $base = [IO.Path]::GetFileNameWithoutExtension($ScriptName)
    $Script:LogFile = Join-Path $cfg.Paths.LogRoot "${base}_${stamp}.log"

    Write-Log -Level INFO -Message "=== $ScriptName started ==="
    Write-Log -Level INFO -Message "Log file: $Script:LogFile"
}

function Write-Log {
    [CmdletBinding()]
    param(
        [ValidateSet('DEBUG','INFO','WARN','ERROR')]
        [string]$Level = 'INFO',
        [Parameter(Mandatory)][string]$Message
    )

    if ($Script:LogLevels[$Level] -lt $Script:LogLevels[$Script:LogLevel]) {
        return
    }

    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Level] $Message"

    if ($Script:LogFile) {
        Add-Content -Path $Script:LogFile -Value $line
    }

    if ($Script:LogConsole) {
        $color = switch ($Level) {
            'DEBUG' { 'DarkGray' }
            'INFO'  { 'White' }
            'WARN'  { 'Yellow' }
            'ERROR' { 'Red' }
        }
        Write-Host $line -ForegroundColor $color
    }
}

function Initialize-UsenetToolkit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptName
    )
    Import-UsenetConfig | Out-Null
    Initialize-Log -ScriptName $ScriptName
}

# -----------------------------------------------------------------------------
# SQLite backup
# -----------------------------------------------------------------------------
function Backup-SqliteDb {
    <#
    .SYNOPSIS
        Hot-backs up a SQLite database using the sqlite3 CLI .backup command.
    .PARAMETER SourcePath
        Path to the source .db / .sqlite file.
    .PARAMETER Label
        Short label used in the backup filename (e.g. 'nzbdav', 'radarr').
    .PARAMETER RetainCount
        Number of rolling backups to keep. Defaults to config value.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$Label,
        [int]$RetainCount = $Global:UsenetConfig.Backup.RetainCount
    )

    if (-not (Test-Path $SourcePath)) {
        Write-Log -Level ERROR -Message "Source DB not found: $SourcePath"
        return $null
    }

    $backupDir = Join-Path $Global:UsenetConfig.Paths.BackupRoot $Label
    if (-not (Test-Path $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $ext = [IO.Path]::GetExtension($SourcePath)
    $dst = Join-Path $backupDir "${Label}_${stamp}${ext}"

    $sqlite = $Global:UsenetConfig.Paths.SqliteBin
    if (-not (Test-Path $sqlite)) {
        Write-Log -Level ERROR -Message "sqlite3 CLI not found: $sqlite"
        return $null
    }

    Write-Log -Level INFO -Message "Backing up $SourcePath -> $dst"
    & $sqlite $SourcePath ".backup '$dst'"
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level ERROR -Message "sqlite3 .backup failed with exit code $LASTEXITCODE"
        return $null
    }

    # Prune old backups
    $old = Get-ChildItem $backupDir -Filter "${Label}_*${ext}" |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip $RetainCount
    foreach ($f in $old) {
        Write-Log -Level DEBUG -Message "Pruning old backup: $($f.Name)"
        Remove-Item $f.FullName -Force
    }

    Write-Log -Level INFO -Message "Backup complete: $dst"
    return $dst
}

# -----------------------------------------------------------------------------
# REST API wrappers
# -----------------------------------------------------------------------------
function Invoke-ArrApi {
    <#
    .SYNOPSIS
        Wraps Invoke-RestMethod with Arr-standard headers and error handling.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Radarr','Sonarr','Prowlarr')]
        [string]$Service,
        [Parameter(Mandatory)][string]$Endpoint,
        [ValidateSet('Get','Post','Put','Delete')]
        [string]$Method = 'Get',
        [object]$Body = $null,
        [string]$ApiVersion = 'v3'
    )

    $svc = $Global:UsenetConfig.$Service
    $uri = "$($svc.Url)/api/$ApiVersion/$Endpoint"
    $headers = @{ 'X-Api-Key' = $svc.ApiKey }

    $params = @{
        Uri = $uri
        Method = $Method
        Headers = $headers
        ContentType = 'application/json'
        ErrorAction = 'Stop'
    }

    if ($Body) {
        $params.Body = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 20 }
    }

    Write-Log -Level DEBUG -Message "$Service $Method $Endpoint"

    try {
        return Invoke-RestMethod @params
    } catch {
        Write-Log -Level ERROR -Message "$Service API call failed: $($_.Exception.Message)"
        throw
    }
}

function Invoke-SeerrApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Endpoint,
        [ValidateSet('Get','Post','Put','Delete')]
        [string]$Method = 'Get',
        [object]$Body = $null
    )

    $svc = $Global:UsenetConfig.Seerr
    $uri = "$($svc.Url)/api/v1/$Endpoint"
    $headers = @{ 'X-Api-Key' = $svc.ApiKey }

    $params = @{
        Uri = $uri
        Method = $Method
        Headers = $headers
        ContentType = 'application/json'
        ErrorAction = 'Stop'
    }

    if ($Body) {
        $params.Body = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 20 }
    }

    try {
        return Invoke-RestMethod @params
    } catch {
        Write-Log -Level ERROR -Message "Seerr API call failed: $($_.Exception.Message)"
        throw
    }
}

function Invoke-PlexApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Endpoint,
        [ValidateSet('Get','Put','Delete','Post')]
        [string]$Method = 'Get'
    )

    $svc = $Global:UsenetConfig.Plex
    $sep = if ($Endpoint.Contains('?')) { '&' } else { '?' }
    $uri = "$($svc.Url)/$Endpoint${sep}X-Plex-Token=$($svc.Token)"

    try {
        return Invoke-RestMethod -Uri $uri -Method $Method -ErrorAction Stop
    } catch {
        Write-Log -Level ERROR -Message "Plex API call failed: $($_.Exception.Message)"
        throw
    }
}

function Invoke-NzbdavSabApi {
    <#
    .SYNOPSIS
        Wraps NzbDAV's SABnzbd-compatible API.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Mode,
        [hashtable]$Params = @{}
    )

    $svc = $Global:UsenetConfig.Nzbdav
    $query = @("mode=$Mode", "apikey=$($svc.SabApiKey)", "output=json")
    foreach ($k in $Params.Keys) {
        $query += "$k=$([Uri]::EscapeDataString($Params[$k].ToString()))"
    }
    $uri = "$($svc.Url)/api?$(($query) -join '&')"

    try {
        return Invoke-RestMethod -Uri $uri -Method Get -ErrorAction Stop
    } catch {
        Write-Log -Level ERROR -Message "NzbDAV SAB API call failed: $($_.Exception.Message)"
        throw
    }
}

function Invoke-RcloneRc {
    <#
    .SYNOPSIS
        Wraps rclone's remote-control API. Requires pwsh 6+ for
        -AllowUnencryptedAuthentication.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Command,   # e.g. 'vfs/refresh'
        [hashtable]$Body = @{}
    )

    if ($PSVersionTable.PSVersion.Major -lt 6) {
        throw "Invoke-RcloneRc requires PowerShell 6+. Run this script with pwsh, not powershell."
    }

    $rc = $Global:UsenetConfig.Rclone
    $uri = "$($rc.RcUrl)/$Command"
    $secpass = ConvertTo-SecureString $rc.RcPass -AsPlainText -Force
    $cred = New-Object PSCredential($rc.RcUser, $secpass)

    $params = @{
        Uri = $uri
        Method = 'Post'
        Body = ($Body | ConvertTo-Json -Depth 5)
        ContentType = 'application/json'
        Credential = $cred
        AllowUnencryptedAuthentication = $true
        ErrorAction = 'Stop'
    }

    try {
        return Invoke-RestMethod @params
    } catch {
        Write-Log -Level ERROR -Message "rclone rc call failed: $($_.Exception.Message)"
        throw
    }
}

function Refresh-RcloneCache {
    <#
    .SYNOPSIS
        Convenience wrapper that refreshes a directory in the rclone VFS cache.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Dir
    )
    Write-Log -Level INFO -Message "Refreshing rclone cache for '$Dir'"
    Invoke-RcloneRc -Command 'vfs/refresh' -Body @{ dir = $Dir }
}

# -----------------------------------------------------------------------------
# Utility: confirm destructive action
# -----------------------------------------------------------------------------
function Confirm-Action {
    <#
    .SYNOPSIS
        Prompt the user before a destructive operation unless -Force was passed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [switch]$Force
    )

    if ($Force) { return $true }

    Write-Host ""
    Write-Host $Message -ForegroundColor Yellow
    $answer = Read-Host "Type YES to continue"
    return ($answer -eq 'YES')
}
