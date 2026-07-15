<#
.SYNOPSIS
    Finds folders under the movie/tv root that have no corresponding
    Radarr or Sonarr record.

.DESCRIPTION
    Inverse of Find-PhantomRecords. Finds folders on disk that Radarr /
    Sonarr doesn't know about. These are typically orphaned by manual
    imports, aborted renames, or renamed source material.

    Reports only. Cleanup requires human judgment: some orphans are
    importable, some are junk, some are intentional.

.PARAMETER Service
    'Radarr' or 'Sonarr'.
#>

[CmdletBinding()]
param(
    [ValidateSet('Radarr','Sonarr')]
    [string]$Service = 'Radarr'
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$root = if ($Service -eq 'Radarr') { $cfg.Paths.MoviesRoot } else { $cfg.Paths.TvRoot }
$endpoint = if ($Service -eq 'Radarr') { 'movie' } else { 'series' }

if (-not (Test-Path $root)) {
    Write-Log -Level ERROR -Message "Root not found: $root"
    exit 1
}

Write-Log -Level INFO -Message "Fetching $Service records..."
$records = Invoke-ArrApi -Service $Service -Endpoint $endpoint
Write-Log -Level INFO -Message "$Service records: $($records.Count)"

# Known paths from the Arr
$knownPaths = $records | ForEach-Object { $_.path } | Where-Object { $_ }
$knownPathsUpper = $knownPaths | ForEach-Object { $_.ToUpperInvariant().TrimEnd('\') }

# Actual folders on disk
$diskFolders = Get-ChildItem -Path $root -Directory
Write-Log -Level INFO -Message "Disk folders in $root`: $($diskFolders.Count)"

$orphans = @()
foreach ($f in $diskFolders) {
    if ($knownPathsUpper -notcontains $f.FullName.ToUpperInvariant().TrimEnd('\')) {
        # Get folder size / file count for triage
        $files = Get-ChildItem $f.FullName -File -Recurse -ErrorAction SilentlyContinue
        $sizeGB = if ($files) { [math]::Round(($files | Measure-Object -Sum Length).Sum / 1GB, 2) } else { 0 }
        $orphans += [PSCustomObject]@{
            Folder    = $f.FullName
            FileCount = ($files | Measure-Object).Count
            SizeGB    = $sizeGB
        }
    }
}

Write-Log -Level INFO -Message "Orphan folders (on disk, unknown to $Service): $($orphans.Count)"

if ($orphans.Count -eq 0) { exit 0 }

$reportPath = Join-Path $cfg.Paths.LogRoot "orphans_${Service}_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$orphans | Sort-Object -Property SizeGB -Descending | Export-Csv $reportPath -NoTypeInformation
Write-Log -Level INFO -Message "Report: $reportPath"

$orphans | Sort-Object -Property SizeGB -Descending | Select-Object -First 30 | Format-Table -AutoSize

Write-Host ""
Write-Host "To import an orphan, use Smart-Import.ps1:" -ForegroundColor Yellow
Write-Host "  .\Smart-Import.ps1 -Service $Service -SourceFolder '<folder>' -Fix" -ForegroundColor Gray
