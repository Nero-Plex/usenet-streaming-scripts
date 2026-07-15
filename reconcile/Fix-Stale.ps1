<#
.SYNOPSIS
    Clears stale NzbDAV completed-symlinks staging entries and dead symlinks.

.DESCRIPTION
    Two sources of drift accumulate in the NzbDAV completed-symlinks staging
    area over time:

    1. Symlink files under J:\completed-symlinks\{movies,tv}\ that point to
       DavItems no longer present in NzbDAV. These appear as broken links.
    2. NzbDAV history entries in "Completed" state whose target symlinks
       have already been consumed and moved by the Arrs.

    This script identifies both, reports them, and can optionally clean them.

.PARAMETER OlderThanDays
    Only consider entries older than this many days. Default 7.

.PARAMETER Fix
    Actually remove broken symlinks and delete history entries.

.PARAMETER Force
    Skip confirmation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [int]$OlderThanDays = 7,
    [switch]$Fix,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$cutoff = (Get-Date).AddDays(-$OlderThanDays)
Write-Log -Level INFO -Message "Cutoff: $cutoff"

# ----------------------------------------------------------------------
# Broken symlinks under completed-symlinks
# ----------------------------------------------------------------------
$staging = $cfg.Paths.SymlinkRoot
Write-Log -Level INFO -Message "Scanning $staging for broken symlinks..."

$broken = @()
if (Test-Path $staging) {
    $links = Get-ChildItem $staging -Recurse -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Attributes -match 'ReparsePoint' -and $_.LastWriteTime -lt $cutoff }

    foreach ($l in $links) {
        try {
            $target = (Get-Item $l.FullName -ErrorAction Stop).Target
            if ($target -and -not (Test-Path $target)) {
                $broken += $l
            }
        } catch {
            $broken += $l  # Can't even resolve = definitely broken
        }
    }
}

Write-Log -Level INFO -Message "Broken symlinks: $($broken.Count)"

# ----------------------------------------------------------------------
# Stale NzbDAV history entries
# ----------------------------------------------------------------------
Write-Log -Level INFO -Message "Fetching NzbDAV history..."
try {
    $hist = Invoke-NzbdavSabApi -Mode 'history' -Params @{ limit = 100000 }
    $slots = $hist.history.slots
} catch {
    Write-Log -Level ERROR -Message "Could not fetch NzbDAV history: $($_.Exception.Message)"
    $slots = @()
}

$staleHistory = @()
foreach ($s in $slots) {
    if ($s.status -eq 'Completed' -and $s.completed) {
        $completedAt = [DateTimeOffset]::FromUnixTimeSeconds($s.completed).LocalDateTime
        if ($completedAt -lt $cutoff) {
            $staleHistory += $s
        }
    }
}

Write-Log -Level INFO -Message "Stale NzbDAV history entries: $($staleHistory.Count)"

# ----------------------------------------------------------------------
# Report
# ----------------------------------------------------------------------
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
if ($broken.Count -gt 0) {
    $p = Join-Path $cfg.Paths.LogRoot "broken_symlinks_${stamp}.csv"
    $broken | Select-Object FullName, LastWriteTime | Export-Csv $p -NoTypeInformation
    Write-Log -Level INFO -Message "Broken symlinks report: $p"
}
if ($staleHistory.Count -gt 0) {
    $p = Join-Path $cfg.Paths.LogRoot "stale_history_${stamp}.csv"
    $staleHistory | Select-Object nzo_id, name, status, completed | Export-Csv $p -NoTypeInformation
    Write-Log -Level INFO -Message "Stale history report: $p"
}

if (-not $Fix) {
    Write-Log -Level INFO -Message "Report-only. Pass -Fix to clean."
    exit 0
}

if (($broken.Count + $staleHistory.Count) -eq 0) {
    Write-Log -Level INFO -Message "Nothing to clean."
    exit 0
}

if (-not (Confirm-Action -Message "About to delete $($broken.Count) broken symlinks and $($staleHistory.Count) history entries." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Delete broken symlinks
# ----------------------------------------------------------------------
$rmOk = 0; $rmFail = 0
foreach ($b in $broken) {
    if ($PSCmdlet.ShouldProcess($b.FullName, 'Remove broken symlink')) {
        try {
            Remove-Item -LiteralPath $b.FullName -Force -ErrorAction Stop
            $rmOk++
        } catch {
            $rmFail++
            Write-Log -Level ERROR -Message "Remove failed for $($b.FullName): $($_.Exception.Message)"
        }
    }
}
Write-Log -Level INFO -Message "Symlinks removed: $rmOk   Failed: $rmFail"

# ----------------------------------------------------------------------
# Delete NzbDAV history in batches (SAB API takes comma-separated IDs)
# ----------------------------------------------------------------------
$batchSize = 100
$totalDeleted = 0
for ($i = 0; $i -lt $staleHistory.Count; $i += $batchSize) {
    $end = [Math]::Min($i + $batchSize - 1, $staleHistory.Count - 1)
    $batch = $staleHistory[$i..$end]
    $ids = ($batch | ForEach-Object { $_.nzo_id }) -join ','

    if ($PSCmdlet.ShouldProcess("Batch of $($batch.Count) items", 'Delete NzbDAV history')) {
        try {
            Invoke-NzbdavSabApi -Mode 'history' -Params @{ name = 'delete'; value = $ids } | Out-Null
            $totalDeleted += $batch.Count
            Start-Sleep -Milliseconds 200
        } catch {
            Write-Log -Level ERROR -Message "Batch delete failed at index $i`: $($_.Exception.Message)"
        }
    }
}
Write-Log -Level INFO -Message "History entries deleted: $totalDeleted"
