<#
.SYNOPSIS
    Ad-hoc NzbDAV SQLite backup. Use before any manual DB surgery.

.DESCRIPTION
    Same as backup_nzbdav_db.ps1 but intended for interactive use before you
    open the DB in sqlite3 or run any script that touches it. Rotates as
    usual per Backup.RetainCount.
#>

[CmdletBinding()]
param()

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$backup = Backup-SqliteDb -SourcePath $Global:UsenetConfig.Paths.NzbdavDb -Label 'nzbdav'
if ($backup) {
    Write-Host ""
    Write-Host "Backup ready: $backup" -ForegroundColor Green
    Write-Host "Restore command if needed:" -ForegroundColor Yellow
    Write-Host "  docker stop $($Global:UsenetConfig.Nzbdav.ContainerName)" -ForegroundColor Gray
    Write-Host "  Copy-Item '$backup' '$($Global:UsenetConfig.Paths.NzbdavDb)' -Force" -ForegroundColor Gray
    Write-Host "  docker start $($Global:UsenetConfig.Nzbdav.ContainerName)" -ForegroundColor Gray
} else {
    exit 1
}
