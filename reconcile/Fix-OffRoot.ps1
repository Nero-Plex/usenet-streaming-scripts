<#
.SYNOPSIS
    Finds Radarr records whose file lives outside the configured root folder.

.DESCRIPTION
    After manual imports, root folder changes, or a migration, some Radarr
    records point at files that exist but sit outside the movie root
    (J:\content\movies by default). Radarr won't rename or move them because
    it doesn't recognize them as under its management.

    This script reports off-root records and can optionally trigger a
    RefreshMovie + RenameMovie for each so Radarr moves them back home.

.PARAMETER Service
    'Radarr' (default) or 'Sonarr'.

.PARAMETER Fix
    Also issue RenameMovie commands to move the files under root.

.PARAMETER Force
    Skip confirmation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [ValidateSet('Radarr','Sonarr')]
    [string]$Service = 'Radarr',
    [switch]$Fix,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$rootPath = if ($Service -eq 'Radarr') { $cfg.Paths.MoviesRoot } else { $cfg.Paths.TvRoot }
$dbPath   = if ($Service -eq 'Radarr') { $cfg.Paths.RadarrDb }   else { $cfg.Paths.SonarrDb }
$endpoint = if ($Service -eq 'Radarr') { 'movie' } else { 'series' }
$renameCommand = if ($Service -eq 'Radarr') { 'RenameMovie' } else { 'RenameSeries' }

Write-Log -Level INFO -Message "$Service off-root check. Expected root: $rootPath"

if ($Fix -and -not $WhatIfPreference) {
    Backup-SqliteDb -SourcePath $dbPath -Label $Service.ToLower() | Out-Null
}

# ----------------------------------------------------------------------
# Fetch items with files
# ----------------------------------------------------------------------
$items = Invoke-ArrApi -Service $Service -Endpoint $endpoint

$offRoot = @()
foreach ($item in $items) {
    if ($Service -eq 'Radarr') {
        if ($item.hasFile -and $item.movieFile -and $item.movieFile.path) {
            $filePath = $item.movieFile.path
            if (-not $filePath.StartsWith($rootPath, [StringComparison]::OrdinalIgnoreCase)) {
                $offRoot += [PSCustomObject]@{
                    Id       = $item.id
                    Title    = $item.title
                    Path     = $filePath
                    FolderId = $item.movieFile.id
                }
            }
        }
    } else {
        # Sonarr: series has a path, not individual files at top level
        if ($item.path -and -not $item.path.StartsWith($rootPath, [StringComparison]::OrdinalIgnoreCase)) {
            $offRoot += [PSCustomObject]@{
                Id       = $item.id
                Title    = $item.title
                Path     = $item.path
                FolderId = $null
            }
        }
    }
}

Write-Log -Level INFO -Message "Found $($offRoot.Count) off-root records."

if ($offRoot.Count -eq 0) { exit 0 }

$reportPath = Join-Path $cfg.Paths.LogRoot "offroot_${Service}_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"
$offRoot | Export-Csv $reportPath -NoTypeInformation
Write-Log -Level INFO -Message "Report: $reportPath"
$offRoot | Format-Table -AutoSize

if (-not $Fix) {
    Write-Log -Level INFO -Message "Report-only. Pass -Fix to trigger rename operations."
    exit 0
}

if (-not (Confirm-Action -Message "About to rename $($offRoot.Count) $Service items into $rootPath." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Trigger rename per item
# ----------------------------------------------------------------------
$ok = 0; $fail = 0
foreach ($r in $offRoot) {
    if ($PSCmdlet.ShouldProcess($r.Title, "Rename to under $rootPath")) {
        try {
            $body = if ($Service -eq 'Radarr') {
                @{ name = $renameCommand; movieIds = @($r.Id) }
            } else {
                @{ name = $renameCommand; seriesIds = @($r.Id) }
            }
            Invoke-ArrApi -Service $Service -Endpoint 'command' -Method Post -Body $body | Out-Null
            $ok++
            Write-Log -Level DEBUG -Message "Queued rename: $($r.Title)"
            Start-Sleep -Milliseconds 200  # Avoid overwhelming the Arr's command queue
        } catch {
            $fail++
            Write-Log -Level ERROR -Message "$($r.Title): $($_.Exception.Message)"
        }
    }
}

Write-Log -Level INFO -Message "Rename commands queued: $ok   Failed: $fail"
