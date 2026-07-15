<#
.SYNOPSIS
    Clears the NzbDAV completed-symlinks staging history via the SABnzbd API.

.DESCRIPTION
    NzbDAV keeps a completed-symlinks staging list that accumulates entries
    even after the Arrs have consumed them. Over months this grows to tens
    of thousands of records. This script deletes completed entries older
    than a cutoff in batches.

.PARAMETER OlderThanDays
    Only delete entries completed more than this many days ago. Default 7.

.PARAMETER Fix
    Actually delete. Default is dry-run.

.PARAMETER Force
    Skip confirmation.

.PARAMETER BatchSize
    Number of nzo_ids per API call. Default 100.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [int]$OlderThanDays = 7,
    [switch]$Fix,
    [switch]$Force,
    [int]$BatchSize = 100
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cutoff = (Get-Date).AddDays(-$OlderThanDays)
Write-Log -Level INFO -Message "Fetching NzbDAV history (cutoff: $cutoff)..."

$hist = Invoke-NzbdavSabApi -Mode 'history' -Params @{ limit = 100000 }
$slots = $hist.history.slots
Write-Log -Level INFO -Message "Total history entries: $($slots.Count)"

$targets = $slots | Where-Object {
    $_.status -eq 'Completed' -and
    $_.completed -and
    ([DateTimeOffset]::FromUnixTimeSeconds($_.completed).LocalDateTime -lt $cutoff)
}

Write-Log -Level INFO -Message "Deletable (Completed + older than cutoff): $($targets.Count)"

if ($targets.Count -eq 0) { exit 0 }

if (-not $Fix) {
    Write-Log -Level INFO -Message "Dry run. Pass -Fix to delete."
    exit 0
}

if (-not (Confirm-Action -Message "About to delete $($targets.Count) NzbDAV history entries." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Delete in batches
# ----------------------------------------------------------------------
$total = 0
for ($i = 0; $i -lt $targets.Count; $i += $BatchSize) {
    $end = [Math]::Min($i + $BatchSize - 1, $targets.Count - 1)
    $batch = $targets[$i..$end]
    $ids = ($batch | ForEach-Object { $_.nzo_id }) -join ','

    if ($PSCmdlet.ShouldProcess("$($batch.Count) entries starting at index $i", 'Delete NzbDAV history')) {
        try {
            $resp = Invoke-NzbdavSabApi -Mode 'history' -Params @{ name = 'delete'; value = $ids }
            if ($resp.status -eq $true -or $resp.status -eq 'True') {
                $total += $batch.Count
            } else {
                Write-Log -Level WARN -Message "API returned unexpected status for batch $i"
            }
            Start-Sleep -Milliseconds 200
        } catch {
            Write-Log -Level ERROR -Message "Batch $i failed: $($_.Exception.Message)"
        }
    }
}

Write-Log -Level INFO -Message "Total history entries deleted: $total"
