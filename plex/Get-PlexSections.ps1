<#
.SYNOPSIS
    Lists all Plex library sections with their IDs.

.DESCRIPTION
    Every Plex library has an integer section ID assigned in creation order.
    The CLI scanner and API expect the ID, not the library name. Run this
    once to find your Movies / TV / etc. IDs before using other scripts.

.EXAMPLE
    .\Get-PlexSections.ps1

    key type    title       agent
    --- ----    -----       -----
    1   movie   Movies      tv.plex.agents.movie
    2   show    TV Shows    tv.plex.agents.series
#>

[CmdletBinding()]
param()

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

try {
    $sections = (Invoke-PlexApi -Endpoint 'library/sections').MediaContainer.Directory
} catch {
    Write-Log -Level ERROR -Message "Could not reach Plex. Check Plex.Url and Plex.Token in config."
    exit 1
}

$sections |
    Select-Object key, type, title, agent, @{n='Locations';e={ ($_.Location.path) -join '; ' }} |
    Format-Table -AutoSize
