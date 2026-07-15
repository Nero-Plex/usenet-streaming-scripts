<#
.SYNOPSIS
    Removes ghost entries from Plex libraries.

.DESCRIPTION
    After reconciliation activity, Plex retains database entries for items
    whose underlying files no longer exist. These "ghosts" clutter the UI.
    Running "empty trash" per library section removes them.

    Also runs an Analyze pass on each section afterward to refresh metadata.

.PARAMETER Section
    Restrict to a specific section ID. Omit for all sections.

.PARAMETER Fix
    Actually perform empty-trash. Default is dry-run (shows what would run).

.PARAMETER SkipAnalyze
    Do not trigger analyze after empty-trash.

.PARAMETER Force
    Skip confirmation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [int]$Section = 0,
    [switch]$Fix,
    [switch]$SkipAnalyze,
    [switch]$Force
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

Write-Log -Level INFO -Message "Fetching Plex library sections..."
try {
    $sections = (Invoke-PlexApi -Endpoint 'library/sections').MediaContainer.Directory
} catch {
    Write-Log -Level ERROR -Message "Could not reach Plex. Check URL/token in config."
    exit 1
}

if ($Section -gt 0) {
    $sections = $sections | Where-Object { [int]$_.key -eq $Section }
    if (-not $sections) {
        Write-Log -Level ERROR -Message "No section with key $Section"
        exit 1
    }
}

foreach ($s in $sections) {
    Write-Log -Level INFO -Message "Section $($s.key): $($s.title) [$($s.type)]"
}

if (-not $Fix) {
    Write-Log -Level INFO -Message "Dry run. Pass -Fix to empty trash on the sections above."
    exit 0
}

if (-not (Confirm-Action -Message "About to empty trash on $($sections.Count) Plex section(s)." -Force:$Force)) {
    exit 0
}

# ----------------------------------------------------------------------
# Empty trash + analyze
# ----------------------------------------------------------------------
foreach ($s in $sections) {
    $key = $s.key
    if ($PSCmdlet.ShouldProcess("Section $key ($($s.title))", 'Empty trash')) {
        try {
            Invoke-PlexApi -Endpoint "library/sections/$key/emptyTrash" -Method Put | Out-Null
            Write-Log -Level INFO -Message "Empty trash issued for $($s.title)"
            Start-Sleep -Seconds 5
        } catch {
            Write-Log -Level ERROR -Message "Empty trash failed for $($s.title): $($_.Exception.Message)"
        }
    }

    if (-not $SkipAnalyze) {
        if ($PSCmdlet.ShouldProcess("Section $key", 'Analyze')) {
            try {
                Invoke-PlexApi -Endpoint "library/sections/$key/analyze" -Method Put | Out-Null
                Write-Log -Level INFO -Message "Analyze issued for $($s.title)"
                Start-Sleep -Seconds 2
            } catch {
                Write-Log -Level ERROR -Message "Analyze failed for $($s.title): $($_.Exception.Message)"
            }
        }
    }
}

Write-Log -Level INFO -Message "Done. Plex may take several minutes to complete these operations in the background."
