<#
.SYNOPSIS
    Restarts Plex Media Server if it disappears.

.DESCRIPTION
    Polls every $PollSeconds seconds. If the "Plex Media Server" process is
    not found, launches it. Runs indefinitely; put a shortcut in the Startup
    folder with -WindowStyle Hidden.

.NOTES
    Addresses the VCRUNTIME140.dll crash at offset 0x11f62 that Plex has
    never fixed. Also catches the mid-scan Plex watchdog kill.
#>

[CmdletBinding()]
param(
    [int]$PollSeconds = 10,
    [int]$PostStartWaitSeconds = 30
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$plexBin = $cfg.Paths.PlexBin

if (-not (Test-Path $plexBin)) {
    Write-Log -Level ERROR -Message "Plex binary not found: $plexBin"
    exit 1
}

Write-Log -Level INFO -Message "Watchdog started. Polling every $PollSeconds sec."

while ($true) {
    $proc = Get-Process -Name 'Plex Media Server' -ErrorAction SilentlyContinue
    if (-not $proc) {
        Write-Log -Level WARN -Message "Plex process not found. Restarting."
        try {
            Start-Process -FilePath $plexBin -ErrorAction Stop
            Write-Log -Level INFO -Message "Plex launch issued. Waiting $PostStartWaitSeconds sec."
            Start-Sleep -Seconds $PostStartWaitSeconds
        } catch {
            Write-Log -Level ERROR -Message "Failed to start Plex: $($_.Exception.Message)"
            Start-Sleep -Seconds 60
        }
    }
    Start-Sleep -Seconds $PollSeconds
}
