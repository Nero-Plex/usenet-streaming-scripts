<#
.SYNOPSIS
    Nightly hot-copy of the NzbDAV SQLite database.

.DESCRIPTION
    Uses sqlite3 .backup for a consistent copy while the container is running.
    Rotates to keep the N most recent backups (config: Backup.RetainCount).

.NOTES
    Schedule via Task Scheduler daily at 02:00:
        Program: pwsh.exe
        Args:    -ExecutionPolicy Bypass -File <this-file>
#>

[CmdletBinding()]
param()

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$dst = Backup-SqliteDb `
    -SourcePath $Global:UsenetConfig.Paths.NzbdavDb `
    -Label 'nzbdav'

if ($dst) {
    Write-Log -Level INFO -Message "Success. Backup at: $dst"
    exit 0
} else {
    Write-Log -Level ERROR -Message "Backup failed."
    exit 1
}
