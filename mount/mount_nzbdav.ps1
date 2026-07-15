<#
.SYNOPSIS
    Mounts the NzbDAV WebDAV endpoint as a Windows drive via rclone.

.DESCRIPTION
    Waits for NzbDAV to be responsive, then invokes rclone mount with the
    tuned VFS cache flags for streaming playback. Enables the rclone rc API
    on localhost:5572 so other scripts can trigger cache refreshes.

.NOTES
    Before double-clicking this script or its shortcut, close any existing
    Mount NzbDAV windows first. A second mount will corrupt the VFS cache.
#>

[CmdletBinding()]
param(
    [int]$InitialDelaySeconds = 30
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig

# ----------------------------------------------------------------------
# Pre-flight
# ----------------------------------------------------------------------
Write-Log -Level INFO -Message "Waiting $InitialDelaySeconds seconds for Docker + NzbDAV..."
Start-Sleep -Seconds $InitialDelaySeconds

# Check NzbDAV health
try {
    $resp = Invoke-WebRequest -Uri "$($cfg.Nzbdav.Url)/health" -UseBasicParsing -TimeoutSec 10
    if ($resp.StatusCode -ne 200) {
        throw "NzbDAV returned HTTP $($resp.StatusCode)"
    }
    Write-Log -Level INFO -Message "NzbDAV is healthy."
} catch {
    Write-Log -Level ERROR -Message "NzbDAV not responding at $($cfg.Nzbdav.Url): $($_.Exception.Message)"
    Write-Log -Level ERROR -Message "Aborting mount."
    exit 1
}

# Verify rclone binary
if (-not (Test-Path $cfg.Paths.RcloneBin)) {
    Write-Log -Level ERROR -Message "rclone binary not found: $($cfg.Paths.RcloneBin)"
    exit 1
}

# Verify drive isn't already in use
$mountLetter = $cfg.Paths.MountDrive.TrimEnd(':', '\')
if (Test-Path "${mountLetter}:\") {
    Write-Log -Level WARN -Message "Drive ${mountLetter}: already exists. Another rclone may be running."
    Write-Log -Level WARN -Message "Close any existing Mount NzbDAV windows and try again."
    exit 1
}

# Ensure cache directory exists
if (-not (Test-Path $cfg.Paths.RcloneCache)) {
    New-Item -ItemType Directory -Path $cfg.Paths.RcloneCache -Force | Out-Null
}

# ----------------------------------------------------------------------
# Mount
# ----------------------------------------------------------------------
$rc = $cfg.Rclone
$mountArgs = @(
    'mount', "$($rc.RemoteName):", $cfg.Paths.MountDrive,
    '--vfs-cache-mode', 'full',
    '--vfs-cache-max-size', '20G',
    '--vfs-cache-max-age', '24h',
    '--vfs-read-ahead', '512M',
    '--buffer-size', '0M',
    '--dir-cache-time', '20s',
    '--cache-dir', $cfg.Paths.RcloneCache,
    '--rc',
    '--rc-addr', ($rc.RcUrl -replace '^https?://', ''),
    '--rc-user', $rc.RcUser,
    '--rc-pass', $rc.RcPass,
    '--log-file', (Join-Path $cfg.Paths.LogRoot 'rclone.log'),
    '--log-level', 'INFO'
)

Write-Log -Level INFO -Message "Launching rclone mount..."
Write-Log -Level DEBUG -Message ($mountArgs -join ' ')

# Run in foreground so this window stays open and mount stays up.
# Closing the window will unmount the drive.
& $cfg.Paths.RcloneBin @mountArgs
