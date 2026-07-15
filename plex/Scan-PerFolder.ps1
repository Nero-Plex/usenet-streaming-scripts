<#
.SYNOPSIS
    Iterates a Plex library root and scans each subfolder individually.

.DESCRIPTION
    Plex full-library scans crash mid-scan on this stack, in the
    UltraBlurProcessor / CreditsDetectionManager phase. The workaround is
    to scan folder-by-folder. This script does that reliably, with progress
    output and configurable throttling.

    Uses the local Plex.exe CLI for speed. If you prefer the API path, use
    Scan-PerFolder-Api.ps1.

.PARAMETER Section
    Plex library section ID. Use Get-PlexSections.ps1 to find it.

.PARAMETER Root
    Folder to iterate. Defaults to the movies root from config.

.PARAMETER DelayMs
    Sleep between per-folder scans in milliseconds. Default 200.

.PARAMETER StartAt
    Skip folders before this name (alphabetical). Useful for resuming.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$Section,
    [string]$Root = $null,
    [int]$DelayMs = 200,
    [string]$StartAt = $null
)

. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name

$cfg = $Global:UsenetConfig
if (-not $Root) { $Root = $cfg.Paths.MoviesRoot }

if (-not (Test-Path $Root)) {
    Write-Log -Level ERROR -Message "Root not found: $Root"
    exit 1
}

$plex = $cfg.Paths.PlexBin
if (-not (Test-Path $plex)) {
    Write-Log -Level ERROR -Message "Plex binary not found: $plex"
    exit 1
}

$folders = Get-ChildItem $Root -Directory | Sort-Object Name
Write-Log -Level INFO -Message "Root '$Root' contains $($folders.Count) folders."

if ($StartAt) {
    $folders = $folders | Where-Object { $_.Name -ge $StartAt }
    Write-Log -Level INFO -Message "Resuming at '$StartAt'. Remaining: $($folders.Count)"
}

$done = 0
$failed = 0
$total = $folders.Count

foreach ($f in $folders) {
    $done++
    try {
        & $plex --scan --section $Section --directory "$($f.FullName)" 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Log -Level WARN -Message "[$done/$total] Non-zero exit for $($f.Name)"
            $failed++
        } else {
            Write-Log -Level DEBUG -Message "[$done/$total] Scanned: $($f.Name)"
        }

        # Periodic progress at INFO level
        if ($done % 25 -eq 0) {
            Write-Log -Level INFO -Message "Progress: $done/$total   Failed: $failed"
        }
    } catch {
        $failed++
        Write-Log -Level ERROR -Message "Exception on $($f.Name): $($_.Exception.Message)"
    }

    Start-Sleep -Milliseconds $DelayMs
}

Write-Log -Level INFO -Message "Complete. Scanned $done folders. Failed: $failed"
