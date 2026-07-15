<#
.SYNOPSIS
    Backs up all relevant SQLite databases in one pass.

.DESCRIPTION
    Radarr, Sonarr, NzbDAV, and Seerr each get a rotated backup under
    <BackupRoot>\<service>\. Use before any reconciliation session.
#>

[CmdletBinding()]
param()

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
$targets = @(
    @{ Label = 'nzbdav'; Path = $cfg.Paths.NzbdavDb }
    @{ Label = 'radarr'; Path = $cfg.Paths.RadarrDb }
    @{ Label = 'sonarr'; Path = $cfg.Paths.SonarrDb }
    @{ Label = 'seerr';  Path = (Join-Path $cfg.Paths.SeerrConfig 'db\db.sqlite3') }
)

$failures = 0
foreach ($t in $targets) {
    if (-not (Test-Path $t.Path)) {
        Write-Log -Level WARN -Message "Skipping $($t.Label): $($t.Path) does not exist."
        continue
    }

    $result = Backup-SqliteDb -SourcePath $t.Path -Label $t.Label
    if (-not $result) {
        $failures++
        Write-Log -Level ERROR -Message "$($t.Label) backup failed."
    }
}

if ($failures -gt 0) {
    Write-Log -Level ERROR -Message "$failures backup(s) failed."
    exit 1
}

Write-Log -Level INFO -Message "All backups completed."
