<#
.SYNOPSIS
    Deletes old fulfilled or dead Jellyseerr requests.

.DESCRIPTION
    Seerr keeps every request forever by default. This script removes
    requests older than a cutoff that are in "Available" or "Declined"
    state.

    Statuses per Seerr API: 1=Pending, 2=Approved, 3=Available, 4=Declined.

.PARAMETER OlderThanDays
    Only delete requests older than this many days. Default 30.

.PARAMETER Statuses
    Which status IDs to delete. Default: 3 (Available), 4 (Declined).

.PARAMETER Fix
    Actually delete. Default is dry-run.

.PARAMETER Force
    Skip confirmation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [int]$OlderThanDays = 30,
    [int[]]$Statuses = @(3, 4),
    [switch]$Fix,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cutoff = (Get-Date).AddDays(-$OlderThanDays)
Write-Log -Level INFO -Message "Cutoff: $cutoff   Statuses: $($Statuses -join ',')"

# ----------------------------------------------------------------------
# Fetch all requests (paginated)
# ----------------------------------------------------------------------
$allRequests = @()
$skip = 0
$take = 100
do {
    $page = Invoke-SeerrApi -Endpoint "request?take=$take&skip=$skip"
    if (-not $page.results) { break }
    $allRequests += $page.results
    $skip += $take
} while ($page.results.Count -eq $take)

Write-Log -Level INFO -Message "Total Seerr requests: $($allRequests.Count)"

# ----------------------------------------------------------------------
# Filter by status and age
# ----------------------------------------------------------------------
$stale = $allRequests | Where-Object {
    ($_.status -in $Statuses) -and ([DateTime]$_.createdAt -lt $cutoff)
}

Write-Log -Level INFO -Message "Stale requests to delete: $($stale.Count)"

if ($stale.Count -eq 0) { exit 0 }

$reportPath = Join-Path $Global:UsenetConfig.Paths.LogRoot "seerr_stale_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$stale | Select-Object id, status, createdAt, @{n='MediaTitle';e={$_.media.mediaType}} |
    Export-Csv $reportPath -NoTypeInformation
Write-Log -Level INFO -Message "Report: $reportPath"

if (-not $Fix) {
    Write-Log -Level INFO -Message "Dry run. Pass -Fix to delete."
    exit 0
}

if (-not (Confirm-Action -Message "About to delete $($stale.Count) Seerr requests." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Delete
# ----------------------------------------------------------------------
$ok = 0; $fail = 0
foreach ($r in $stale) {
    if ($PSCmdlet.ShouldProcess("Request $($r.id) (status $($r.status))", 'Delete')) {
        try {
            Invoke-SeerrApi -Endpoint "request/$($r.id)" -Method Delete | Out-Null
            $ok++
            Start-Sleep -Milliseconds 100
        } catch {
            $fail++
            Write-Log -Level ERROR -Message "Delete failed for request $($r.id): $($_.Exception.Message)"
        }
    }
}

Write-Log -Level INFO -Message "Deleted: $ok   Failed: $fail"
