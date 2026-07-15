<#
.SYNOPSIS
    Finds Radarr records that claim to have a file but the file doesn't exist.

.DESCRIPTION
    A "phantom" is a Radarr movie with hasFile=true whose movieFile.path does
    not exist on disk. In the UI these often appear with a red missing tag.
    This script identifies them and optionally clears the file reference so
    Radarr's state agrees with reality.

.PARAMETER Fix
    Also delete the phantom movieFile references, dropping those movies back
    to a NoFile state. Without -Fix the script only reports.

.PARAMETER Force
    Skip the confirmation prompt when using -Fix.

.EXAMPLE
    .\Find-PhantomRecords.ps1
        # Report only.

.EXAMPLE
    .\Find-PhantomRecords.ps1 -WhatIf
        # Show what would be deleted.

.EXAMPLE
    .\Find-PhantomRecords.ps1 -Fix -Force
        # Delete phantom refs without prompting. Backup DB first.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [switch]$Fix,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

# ----------------------------------------------------------------------
# Safety: backup Radarr DB before any modification
# ----------------------------------------------------------------------
if ($Fix -and -not $WhatIfPreference) {
    Write-Log -Level INFO -Message "Backing up Radarr DB before modification..."
    $backup = Backup-SqliteDb -SourcePath $Global:UsenetConfig.Paths.RadarrDb -Label 'radarr'
    if (-not $backup) {
        Write-Log -Level ERROR -Message "Backup failed. Aborting."
        exit 1
    }
}

# ----------------------------------------------------------------------
# Fetch movies
# ----------------------------------------------------------------------
Write-Log -Level INFO -Message "Fetching Radarr movie list..."
$movies = Invoke-ArrApi -Service Radarr -Endpoint 'movie'
Write-Log -Level INFO -Message "Total Radarr movies: $($movies.Count)"

# ----------------------------------------------------------------------
# Identify phantoms
# ----------------------------------------------------------------------
$phantoms = @()
foreach ($m in $movies) {
    if ($m.hasFile -and $m.movieFile) {
        $filePath = $m.movieFile.path
        if (-not (Test-Path $filePath)) {
            $phantoms += [PSCustomObject]@{
                Id          = $m.id
                MovieFileId = $m.movieFile.id
                Title       = $m.title
                Year        = $m.year
                Path        = $filePath
            }
        }
    }
}

Write-Log -Level INFO -Message "Found $($phantoms.Count) phantom records."

if ($phantoms.Count -eq 0) {
    Write-Log -Level INFO -Message "No phantoms. Nothing to do."
    exit 0
}

# ----------------------------------------------------------------------
# Report
# ----------------------------------------------------------------------
$reportPath = Join-Path $Global:UsenetConfig.Paths.LogRoot "phantoms_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$phantoms | Export-Csv -Path $reportPath -NoTypeInformation
Write-Log -Level INFO -Message "Phantom report written to: $reportPath"

$phantoms | Select-Object Title, Year, Path | Format-Table -AutoSize

if (-not $Fix) {
    Write-Log -Level INFO -Message "Report-only mode. Pass -Fix to clear these movieFile references."
    exit 0
}

# ----------------------------------------------------------------------
# Confirm and fix
# ----------------------------------------------------------------------
if (-not (Confirm-Action -Message "About to delete $($phantoms.Count) movieFile references from Radarr." -Force:$Force)) {
    Write-Log -Level INFO -Message "Aborted by user."
    exit 0
}

$deleted = 0
$failed = 0
foreach ($p in $phantoms) {
    if ($PSCmdlet.ShouldProcess("Movie '$($p.Title) ($($p.Year))'", 'Delete movieFile reference')) {
        try {
            Invoke-ArrApi -Service Radarr -Endpoint "movieFile/$($p.MovieFileId)" -Method Delete | Out-Null
            $deleted++
            Write-Log -Level DEBUG -Message "Cleared: $($p.Title) ($($p.Year))"
        } catch {
            $failed++
            Write-Log -Level ERROR -Message "Failed for $($p.Title): $($_.Exception.Message)"
        }
    }
}

Write-Log -Level INFO -Message "Deleted: $deleted   Failed: $failed"
