<#
.SYNOPSIS
    Refreshes the rclone VFS directory cache for one or more paths.

.DESCRIPTION
    Uses the rclone rc API to force an immediate re-read of a directory,
    so newly-added files appear in the J: mount without waiting for the
    dir-cache-time to expire.

    REQUIRES pwsh (PowerShell 6+) for -AllowUnencryptedAuthentication.
    Windows PowerShell 5.1 will not work.

.PARAMETER Path
    One or more rclone-relative paths to refresh. Examples:
        /content/movies
        /content/tv
        /completed-symlinks/movies

.EXAMPLE
    .\Refresh-Cache.ps1 -Path /content/movies

.EXAMPLE
    .\Refresh-Cache.ps1 -Path /content/movies, /content/tv
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Path
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

if ($PSVersionTable.PSVersion.Major -lt 6) {
    Write-Log -Level ERROR -Message "This script requires pwsh (PowerShell 6+), not Windows PowerShell."
    Write-Log -Level ERROR -Message "Change 'powershell.exe' to 'pwsh.exe' in your Task Scheduler action or shortcut."
    exit 1
}

foreach ($p in $Path) {
    try {
        $result = Refresh-RcloneCache -Dir $p
        Write-Log -Level INFO -Message "Refreshed '$p' -- result: $($result.result | ConvertTo-Json -Compress)"
    } catch {
        Write-Log -Level ERROR -Message "Refresh failed for '$p': $($_.Exception.Message)"
    }
}
