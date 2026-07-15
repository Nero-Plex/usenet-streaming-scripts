<#
.SYNOPSIS
    Renames files in the NzbDAV DavItems table to work around Radarr's silent
    ExcludedExtraFilesRegex filter.

.DESCRIPTION
    Radarr's ExcludedExtraFilesRegex silently drops files whose names end
    with -scene, -trailer, -featurette, -deleted, -interview, -behindthescenes,
    and similar patterns before the extension. There is no log entry at any
    level. The import simply doesn't happen.

    Because NzbDAV mounts NZBs virtually, the "filename" is actually a row
    in NzbDAV's SQLite database. This script rewrites those names so Radarr
    accepts them, without touching the underlying NZB.

    ALWAYS backs up the NzbDAV DB first.

.PARAMETER Suffixes
    List of suffixes to strip (case-insensitive). Defaults to the full set
    of known Radarr ExcludedExtraFilesRegex triggers.

.PARAMETER Extensions
    List of file extensions to match against. Defaults to common video
    container extensions.

.PARAMETER RestartContainer
    Restart NzbDAV after the rename so the WebDAV directory listing refreshes.

.PARAMETER Fix
    Actually run the UPDATE. Default is dry-run (SELECT only).

.PARAMETER Force
    Skip confirmation.

.EXAMPLE
    .\Rename-DavItems.ps1
        Report all matches, no changes.

.EXAMPLE
    .\Rename-DavItems.ps1 -Fix -RestartContainer
        Rename all matches and restart NzbDAV.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [string[]]$Suffixes = @('-scene', '-trailer', '-featurette', '-deleted',
                            '-interview', '-behindthescenes', '-short', '-other'),
    [string[]]$Extensions = @('.mkv', '.mp4', '.avi', '.m4v'),
    [switch]$RestartContainer,
    [switch]$Fix,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$sqlite = $cfg.Paths.SqliteBin
$db = $cfg.Paths.NzbdavDb

if (-not (Test-Path $sqlite)) {
    Write-Log -Level ERROR -Message "sqlite3 not found: $sqlite"
    exit 1
}
if (-not (Test-Path $db)) {
    Write-Log -Level ERROR -Message "NzbDAV DB not found: $db"
    exit 1
}

# ----------------------------------------------------------------------
# Build the WHERE clause and nested-REPLACE expression from the params.
# We match case-insensitively via LOWER() in SQL, and REPLACE both
# lowercase and uppercase variants (SQLite REPLACE is case-sensitive).
# ----------------------------------------------------------------------
$likeClauses = @()
$replaceExpr = 'name'
foreach ($s in $Suffixes) {
    foreach ($ext in $Extensions) {
        $likeClauses += "LOWER(name) LIKE '%${s}${ext}'"
        $replaceExpr = "REPLACE(REPLACE($replaceExpr, '${s}${ext}', '${ext}'), '$($s.ToUpper())${ext}', '${ext}')"
    }
}
$whereClause = $likeClauses -join ' OR '

# ----------------------------------------------------------------------
# Dry run: SELECT to show what would change
# ----------------------------------------------------------------------
Write-Log -Level INFO -Message "Scanning DavItems for matching filenames..."
$selectSql = "SELECT id, name FROM DavItems WHERE $whereClause;"
$matches = & $sqlite $db "$selectSql" 2>&1

$matchLines = @($matches | Where-Object { $_ -match '\|' })
Write-Log -Level INFO -Message "Matched rows: $($matchLines.Count)"

if ($matchLines.Count -eq 0) {
    Write-Log -Level INFO -Message "Nothing to rename."
    exit 0
}

# Preview first 20
Write-Log -Level INFO -Message "Preview (up to 20):"
$matchLines | Select-Object -First 20 | ForEach-Object { Write-Log -Level INFO -Message "  $_" }

if (-not $Fix) {
    Write-Log -Level INFO -Message "Dry run. Pass -Fix to rename."
    exit 0
}

# ----------------------------------------------------------------------
# Backup DB, then UPDATE
# ----------------------------------------------------------------------
if (-not $WhatIfPreference) {
    $backup = Backup-SqliteDb -SourcePath $db -Label 'nzbdav'
    if (-not $backup) {
        Write-Log -Level ERROR -Message "Backup failed. Aborting."
        exit 1
    }
}

if (-not (Confirm-Action -Message "About to UPDATE $($matchLines.Count) rows in DavItems. Backup at: $backup" -Force:$Force)) {
    exit 0
}

if ($PSCmdlet.ShouldProcess("$($matchLines.Count) DavItems rows", "UPDATE names to strip suffixes")) {
    $updateSql = "UPDATE DavItems SET name = $replaceExpr WHERE $whereClause;"
    Write-Log -Level DEBUG -Message "SQL: $updateSql"

    $result = & $sqlite $db "$updateSql" 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Log -Level ERROR -Message "UPDATE failed. Output: $result"
        Write-Log -Level ERROR -Message "Restore from backup: $backup"
        exit 1
    }
    Write-Log -Level INFO -Message "UPDATE completed."
}

# ----------------------------------------------------------------------
# Optionally restart NzbDAV so WebDAV picks up the renames
# ----------------------------------------------------------------------
if ($RestartContainer) {
    Write-Log -Level INFO -Message "Restarting NzbDAV container..."
    & docker restart $cfg.Nzbdav.ContainerName | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Log -Level INFO -Message "Container restarted. Directory listings will refresh."
    } else {
        Write-Log -Level ERROR -Message "docker restart failed. Restart manually."
    }
} else {
    Write-Log -Level INFO -Message "Container not restarted. Run 'docker restart $($cfg.Nzbdav.ContainerName)' or"
    Write-Log -Level INFO -Message "wait for the next rclone dir-cache expiry before renamed files appear."
}
