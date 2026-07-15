<#
.SYNOPSIS
    Bulk ManualImport for Radarr/Sonarr with all the API footguns handled.

.DESCRIPTION
    Walks a source folder, uses the Arr's ManualImport API to identify what
    could be imported, then POSTs the import command with:

    - importMode explicitly set to "copy" (default silently no-ops)
    - Single-item files array wrapped with @() (otherwise silently no-ops)
    - Per-file error handling with detailed logging

    Bypasses the queue and blocking-queue issues that plague normal downloads.

.PARAMETER Service
    'Radarr' or 'Sonarr'.

.PARAMETER SourceFolder
    Root folder to scan for importable files (e.g. J:\completed-symlinks\movies).

.PARAMETER ImportMode
    'Copy' (default), 'Move', or 'Hardlink'. On virtual filesystems, use Copy.

.PARAMETER Fix
    Actually POST the imports. Without it, dry-run only.

.PARAMETER Force
    Skip confirmation.

.PARAMETER Limit
    Cap the number of imports issued this run.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Radarr','Sonarr')]
    [string]$Service,

    [Parameter(Mandatory)]
    [string]$SourceFolder,

    [ValidateSet('Copy','Move','Hardlink')]
    [string]$ImportMode = 'Copy',

    [switch]$Fix,
    [switch]$Force,
    [int]$Limit = 0
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

if (-not (Test-Path $SourceFolder)) {
    Write-Log -Level ERROR -Message "Source folder not found: $SourceFolder"
    exit 1
}

$cfg = $Global:UsenetConfig
$dbPath = if ($Service -eq 'Radarr') { $cfg.Paths.RadarrDb } else { $cfg.Paths.SonarrDb }

if ($Fix -and -not $WhatIfPreference) {
    Backup-SqliteDb -SourcePath $dbPath -Label $Service.ToLower() | Out-Null
}

# ----------------------------------------------------------------------
# Ask the Arr what it thinks it can import from the folder
# ----------------------------------------------------------------------
Write-Log -Level INFO -Message "Querying $Service ManualImport for: $SourceFolder"
try {
    $endpoint = "manualimport?folder=$([Uri]::EscapeDataString($SourceFolder))&filterExistingFiles=true"
    $candidates = Invoke-ArrApi -Service $Service -Endpoint $endpoint
} catch {
    Write-Log -Level ERROR -Message "ManualImport query failed: $($_.Exception.Message)"
    exit 1
}

# Filter to candidates the Arr recognizes as importable
$importable = $candidates | Where-Object {
    if ($Service -eq 'Radarr') {
        $_.movie -and $_.quality -and -not $_.rejections
    } else {
        $_.series -and $_.quality -and -not $_.rejections
    }
}

Write-Log -Level INFO -Message "Total candidates: $($candidates.Count)   Importable: $($importable.Count)"

# Log rejections for visibility
$rejected = $candidates | Where-Object { $_.rejections }
foreach ($r in $rejected) {
    $reasons = ($r.rejections | ForEach-Object { $_.reason }) -join '; '
    Write-Log -Level WARN -Message "Rejected: $($r.path) -- $reasons"
}

if ($Limit -gt 0 -and $importable.Count -gt $Limit) {
    Write-Log -Level INFO -Message "Applying limit: processing first $Limit"
    $importable = $importable | Select-Object -First $Limit
}

if ($importable.Count -eq 0) {
    Write-Log -Level INFO -Message "Nothing importable. Exiting."
    exit 0
}

if (-not $Fix) {
    Write-Log -Level INFO -Message "Dry run. Pass -Fix to execute."
    $importable | Select-Object path, @{n='Title';e={if ($Service -eq 'Radarr') { $_.movie.title } else { $_.series.title }}} | Format-Table -AutoSize
    exit 0
}

if (-not (Confirm-Action -Message "About to import $($importable.Count) files into $Service using mode=$ImportMode." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Import loop -- one file per POST for clean error handling
# ----------------------------------------------------------------------
$ok = 0; $fail = 0

foreach ($item in $importable) {
    $displayName = $item.path
    if (-not $PSCmdlet.ShouldProcess($displayName, "ManualImport ($ImportMode)")) {
        continue
    }

    # Build the file object per Arr expectations
    if ($Service -eq 'Radarr') {
        $fileObj = @{
            path         = $item.path
            movieId      = $item.movie.id
            quality      = $item.quality
            languages    = $item.languages
            releaseGroup = $item.releaseGroup
        }
    } else {
        $fileObj = @{
            path         = $item.path
            seriesId     = $item.series.id
            episodeIds   = ($item.episodes | ForEach-Object { $_.id })
            quality      = $item.quality
            languages    = $item.languages
            releaseGroup = $item.releaseGroup
        }
    }

    # CRITICAL: wrap files array with @() and set importMode explicitly.
    $body = @{
        name       = 'ManualImport'
        files      = @($fileObj)      # NEVER pass $fileObj bare
        importMode = $ImportMode.ToLower()
    }

    try {
        $cmd = Invoke-ArrApi -Service $Service -Endpoint 'command' -Method Post -Body $body
        Write-Log -Level DEBUG -Message "Queued import: $displayName (command id: $($cmd.id))"
        $ok++
        Start-Sleep -Milliseconds 300
    } catch {
        Write-Log -Level ERROR -Message "Import failed for $displayName`: $($_.Exception.Message)"
        $fail++
    }
}

Write-Log -Level INFO -Message "Imports queued: $ok   Failed: $fail"
