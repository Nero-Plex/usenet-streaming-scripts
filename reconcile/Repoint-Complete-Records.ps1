<#
.SYNOPSIS
    Attaches on-disk files to Radarr records that are marked NoFile.

.DESCRIPTION
    After phantom cleanup or a manual folder move, Radarr often has records
    in NoFile state whose folder still exists under the movie root and
    contains the actual media file. This script walks those records, checks
    for a matching folder on disk, and if found, issues a
    DownloadedMoviesScan command to trigger the import.

    Unlike a blind rescan, this is targeted per-folder and idempotent.

.PARAMETER Fix
    Actually issue scan commands. Without it, report only.

.PARAMETER Limit
    Maximum number of records to process this run. Useful for pacing.

.PARAMETER Force
    Skip confirmation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [switch]$Fix,
    [int]$Limit = 0,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig

if ($Fix -and -not $WhatIfPreference) {
    Backup-SqliteDb -SourcePath $cfg.Paths.RadarrDb -Label 'radarr' | Out-Null
}

Write-Log -Level INFO -Message "Fetching NoFile Radarr records..."
$movies = Invoke-ArrApi -Service Radarr -Endpoint 'movie'
$noFile = $movies | Where-Object { -not $_.hasFile }
Write-Log -Level INFO -Message "NoFile records: $($noFile.Count)"

# ----------------------------------------------------------------------
# Find candidates: NoFile records whose folder exists with a media file
# ----------------------------------------------------------------------
$videoExts = '.mkv','.mp4','.avi','.m4v','.mov','.wmv','.mpg','.mpeg','.ts'
$candidates = @()

foreach ($m in $noFile) {
    if (-not $m.path) { continue }
    if (-not (Test-Path $m.path)) { continue }

    $mediaFiles = Get-ChildItem -Path $m.path -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $videoExts -contains $_.Extension.ToLower() -and $_.Length -gt 50MB }

    if ($mediaFiles) {
        $candidates += [PSCustomObject]@{
            Id     = $m.id
            Title  = $m.title
            Folder = $m.path
            Files  = $mediaFiles.Count
        }
    }
}

Write-Log -Level INFO -Message "NoFile records with on-disk media: $($candidates.Count)"

if ($Limit -gt 0 -and $candidates.Count -gt $Limit) {
    Write-Log -Level INFO -Message "Applying limit: processing first $Limit"
    $candidates = $candidates | Select-Object -First $Limit
}

$reportPath = Join-Path $cfg.Paths.LogRoot "repoint_candidates_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$candidates | Export-Csv $reportPath -NoTypeInformation
Write-Log -Level INFO -Message "Report: $reportPath"

if (-not $Fix) {
    Write-Log -Level INFO -Message "Report-only. Pass -Fix to trigger scans."
    exit 0
}

if (-not (Confirm-Action -Message "About to trigger DownloadedMoviesScan on $($candidates.Count) folders." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Fire per-folder scans
# ----------------------------------------------------------------------
$ok = 0; $fail = 0
foreach ($c in $candidates) {
    if ($PSCmdlet.ShouldProcess("$($c.Title) [$($c.Folder)]", 'DownloadedMoviesScan')) {
        try {
            $body = @{
                name = 'DownloadedMoviesScan'
                path = $c.Folder
                importMode = 'Copy'
            }
            Invoke-ArrApi -Service Radarr -Endpoint 'command' -Method Post -Body $body | Out-Null
            $ok++
            Write-Log -Level DEBUG -Message "Scan queued: $($c.Title)"
            Start-Sleep -Milliseconds 500
        } catch {
            $fail++
            Write-Log -Level ERROR -Message "$($c.Title): $($_.Exception.Message)"
        }
    }
}

Write-Log -Level INFO -Message "Scans queued: $ok   Failed: $fail"
Write-Log -Level INFO -Message "Wait a few minutes then re-check Radarr for imported records."
