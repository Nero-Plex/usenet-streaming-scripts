<#
.SYNOPSIS
    Detects a failed NzbDAV container on boot and restores the newest DB backup.

.DESCRIPTION
    After Docker Desktop comes up, checks whether the NzbDAV container is
    running. If not (typically because its SQLite DB is corrupt from an
    ungraceful shutdown), copies the newest backup into place and starts the
    container.

.NOTES
    Add a Startup folder shortcut targeting:
        pwsh.exe -ExecutionPolicy Bypass -File <this-file>
#>

[CmdletBinding()]
param(
    [int]$InitialDelaySeconds = 60
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$containerName = $cfg.Nzbdav.ContainerName
$dbPath = $cfg.Paths.NzbdavDb
$backupDir = Join-Path $cfg.Paths.BackupRoot 'nzbdav'

Write-Log -Level INFO -Message "Waiting $InitialDelaySeconds sec for Docker Desktop..."
Start-Sleep -Seconds $InitialDelaySeconds

# ----------------------------------------------------------------------
# Check container state
# ----------------------------------------------------------------------
$state = & docker inspect -f '{{.State.Status}}' $containerName 2>$null

if ($state -eq 'running') {
    Write-Log -Level INFO -Message "NzbDAV container is running. No action needed."
    exit 0
}

Write-Log -Level WARN -Message "NzbDAV container state: '$state'. Attempting recovery."

# ----------------------------------------------------------------------
# Find newest backup
# ----------------------------------------------------------------------
if (-not (Test-Path $backupDir)) {
    Write-Log -Level ERROR -Message "Backup directory not found: $backupDir"
    Write-Log -Level ERROR -Message "Manual intervention required."
    exit 1
}

$latest = Get-ChildItem $backupDir -Filter 'nzbdav_*.sqlite' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if (-not $latest) {
    Write-Log -Level ERROR -Message "No backup files found in $backupDir. Manual intervention required."
    exit 1
}

Write-Log -Level INFO -Message "Newest backup: $($latest.FullName) (age: $((Get-Date) - $latest.LastWriteTime))"

# ----------------------------------------------------------------------
# Restore
# ----------------------------------------------------------------------
try {
    & docker stop $containerName 2>&1 | Out-Null

    # Move current DB aside rather than overwrite - forensics
    if (Test-Path $dbPath) {
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        $badPath = "${dbPath}.corrupt_${stamp}"
        Write-Log -Level INFO -Message "Moving current DB aside: $badPath"
        Move-Item $dbPath $badPath -Force
    }

    Copy-Item -Path $latest.FullName -Destination $dbPath -Force
    Write-Log -Level INFO -Message "Restored $($latest.Name) to $dbPath"

    & docker start $containerName 2>&1 | Out-Null
    Start-Sleep -Seconds 15

    $newState = & docker inspect -f '{{.State.Status}}' $containerName 2>$null
    if ($newState -eq 'running') {
        Write-Log -Level INFO -Message "NzbDAV is now running."
    } else {
        Write-Log -Level ERROR -Message "NzbDAV failed to start after restore. State: '$newState'"
        exit 1
    }
} catch {
    Write-Log -Level ERROR -Message "Restore failed: $($_.Exception.Message)"
    exit 1
}
