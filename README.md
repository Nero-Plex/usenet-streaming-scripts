# Usenet Streaming Scripts

> **Read the full guide → [The Windows-Native Usenet Streaming Guide](docs/usenet-streaming-guide.md)**

Companion PowerShell toolkit for **[The Windows-Native Usenet Streaming Guide](docs/usenet-streaming-guide.md)**. Production-ready scripts for setting up, running, and reconciling a NUC-class Windows 11 Plex/Jellyfin library backed by NzbDAV, rclone, and the Arrs.

Every destructive script supports `-WhatIf`. Every script that touches SQLite backs it up first. All output goes to timestamped log files under your configured log root.

---

## Prerequisites

- Windows 10 or 11
- PowerShell 7+ (`pwsh`) — some scripts require it and will refuse to run under Windows PowerShell 5.1
- Docker Desktop with the NzbDAV container running
- rclone installed with WinFsp
- The SQLite CLI (`sqlite3.exe`) available on disk
- Radarr and/or Sonarr running with API keys handy

See the main guide for a full installation walkthrough.

---

## Setup (once)

1. Clone or download this repo.

2. Copy the config template and fill in your values:

   ```powershell
   Copy-Item config\config.example.ps1 config\config.ps1
   notepad config\config.ps1
   ```

   `config\config.ps1` is git-ignored. Keep your API keys and passwords in it.

3. Verify PowerShell 7 is installed:

   ```powershell
   pwsh --version
   ```

   If not: `winget install Microsoft.PowerShell`

4. Confirm the toolkit loads by running any read-only script:

   ```powershell
   pwsh .\plex\Get-PlexSections.ps1
   ```

   You should see your Plex libraries listed. If not, check the error message — most commonly it's a wrong URL or API key in `config.ps1`.

---

## Decision tree: what should I run?

### "I'm setting up the system for the first time"

- Follow the main guide to install components
- Set up autostart with:
  - **`mount\mount_nzbdav.ps1`** — mounts J: on boot
  - **`watchdog\watchdog_plex.ps1`** — restarts Plex if it crashes
  - **`watchdog\restore_nzbdav_if_needed.ps1`** — restores DB on boot if container failed
- Schedule with Task Scheduler:
  - **`backup\backup_nzbdav_db.ps1`** — daily 02:00

### "Plex won't scan"

- Full-scan crashes are a known issue on this stack
- Use **`plex\Scan-PerFolder.ps1 -Section <n>`** instead
- Find your section ID first with **`plex\Get-PlexSections.ps1`**

### "New files aren't showing up in J:"

- Refresh the rclone cache: **`mount\Refresh-Cache.ps1 -Path /content/movies`**
- Wait 20 seconds and check again — the dir-cache-time will also expire
- If still nothing: check that NzbDAV is running and the file actually landed in staging

### "Radarr shows red records / phantom entries"

Run in this order:

1. **`reconcile\Find-PhantomRecords.ps1`** — reports records marked as having files that don't exist
2. **`reconcile\Find-PhantomRecords.ps1 -Fix`** — clears those file references, dropping records to NoFile state
3. **`reconcile\Repoint-Complete-Records.ps1`** — for records whose folder still exists on disk, re-attaches the files
4. **`reconcile\Repoint-Complete-Records.ps1 -Fix`** — actually runs the scan commands

### "I have folders on J: that Radarr doesn't know about"

- **`reconcile\Find-OrphanFolders.ps1`** — reports them, sorted by size
- For each keeper: **`reconcile\Smart-Import.ps1 -Service Radarr -SourceFolder "<folder>" -Fix`**
- For each throwaway: delete manually (they're symlinks — safe to remove)

### "A specific movie downloads through NzbDAV but Radarr says 'no video files found'"

- The filename probably ends with `-scene.mkv`, `-trailer.mkv`, or similar
- Radarr silently drops these via `ExcludedExtraFilesRegex`
- **`nzbdav\Rename-DavItems.ps1`** — reports matches
- **`nzbdav\Rename-DavItems.ps1 -Fix -RestartContainer`** — strips the suffixes in NzbDAV's DB

### "NzbDAV won't start after a crash / power loss"

- Do nothing manually — the boot-time restore should handle it if you set it up
- If you didn't, or it didn't work:
  ```powershell
  pwsh .\watchdog\restore_nzbdav_if_needed.ps1
  ```
- The script will use the newest backup under `<BackupRoot>\nzbdav\`

### "Seerr / Portainer / Jellyseerr won't start after a crash"

- Check the [Troubleshooting section](docs/usenet-streaming-guide.md#troubleshooting-reference) of the main guide
- Each has a documented WAL / DB recovery procedure

### "The reconciliation has been running for weeks and everything is a mess"

Full nuclear reconciliation sweep:

```powershell
# 1. Back up EVERYTHING first
pwsh .\backup\backup_all.ps1

# 2. Report all drift categories (no changes yet)
pwsh .\reconcile\Find-PhantomRecords.ps1
pwsh .\reconcile\Find-OrphanFolders.ps1 -Service Radarr
pwsh .\reconcile\Fix-OffRoot.ps1 -Service Radarr
pwsh .\reconcile\Fix-Stale.ps1

# 3. Review the CSVs written to the log directory

# 4. Fix in order, one script at a time, reviewing between each:
pwsh .\reconcile\Find-PhantomRecords.ps1 -Fix
pwsh .\reconcile\Fix-OffRoot.ps1 -Service Radarr -Fix
pwsh .\reconcile\Repoint-Complete-Records.ps1 -Fix
pwsh .\reconcile\Fix-Stale.ps1 -Fix
pwsh .\reconcile\Clear-NzbdavStaging.ps1 -Fix
pwsh .\reconcile\Clear-PlexGhosts.ps1 -Fix
pwsh .\reconcile\Clear-SeerrStale.ps1 -Fix
```

---

## Script index

### mount/
| Script | Purpose |
|--------|---------|
| `mount_nzbdav.ps1` | Mounts J: via rclone with tuned VFS flags |
| `Refresh-Cache.ps1` | Forces re-read of rclone dir cache |

### watchdog/
| Script | Purpose |
|--------|---------|
| `watchdog_plex.ps1` | Polls Plex; restarts if the process dies |
| `restore_nzbdav_if_needed.ps1` | On boot, restores NzbDAV DB if container failed |

### backup/
| Script | Purpose |
|--------|---------|
| `backup_nzbdav_db.ps1` | Nightly hot-copy of NzbDAV DB with rotation |
| `backup_all.ps1` | Same but for Radarr, Sonarr, NzbDAV, and Seerr |

### reconcile/
| Script | Purpose |
|--------|---------|
| `Find-PhantomRecords.ps1` | Radarr records with hasFile=true but file missing |
| `Find-OrphanFolders.ps1` | Folders on disk with no matching Radarr/Sonarr record |
| `Fix-OffRoot.ps1` | Radarr/Sonarr records whose file lives outside root |
| `Fix-Stale.ps1` | Broken symlinks + old NzbDAV history entries |
| `Repoint-Complete-Records.ps1` | Attach existing files to NoFile records |
| `Smart-Import.ps1` | ManualImport with the API footguns handled |
| `Clear-NzbdavStaging.ps1` | Bulk-delete stale NzbDAV history via SAB API |
| `Clear-PlexGhosts.ps1` | Empty Plex trash on each library section |
| `Clear-SeerrStale.ps1` | Delete old fulfilled Seerr requests |

### plex/
| Script | Purpose |
|--------|---------|
| `Get-PlexSections.ps1` | Lists library section IDs |
| `Scan-PerFolder.ps1` | Iterates root and scans each folder (crash workaround) |

### nzbdav/
| Script | Purpose |
|--------|---------|
| `Rename-DavItems.ps1` | Strip -scene/-trailer suffixes via SQLite UPDATE |
| `Sqlite-Backup.ps1` | Ad-hoc NzbDAV DB backup before manual surgery |

### Common/
| Script | Purpose |
|--------|---------|
| `Common.ps1` | Shared helpers: config, logging, API wrappers, backup |

### config/
| File | Purpose |
|------|---------|
| `config.example.ps1` | Template to copy and fill in |
| `config.ps1` | Your real config (git-ignored) |

---

## Conventions used in every script

**Dot-source the common module and initialize the toolkit at the top:**
```powershell
. "$PSScriptRoot\..\Common\Common.ps1"
Initialize-UsenetToolkit -ScriptName $MyInvocation.MyCommand.Name
```

That single call:
- Loads `config\config.ps1` into `$Global:UsenetConfig`
- Creates the log and backup directories if missing
- Opens a timestamped log file for the script
- Emits a start banner

**`-WhatIf` on every destructive script.** Preview any change:
```powershell
pwsh .\reconcile\Find-PhantomRecords.ps1 -Fix -WhatIf
```

**`-Force` skips the confirmation prompt.** Only use in unattended scripts.

**Logs go to `<LogRoot>\<script-name>_<timestamp>.log`.** Reports (CSVs) go to the same directory.

**Every SQLite-modifying script backs up first.** Backups go to `<BackupRoot>\<label>\` with rotation.

**API keys and passwords live only in `config\config.ps1`.** Never hardcoded in scripts.

---

## Contributing

Issues and pull requests welcome. This toolkit came out of a year of real-world operation; there are almost certainly edge cases not covered here. If you've hit one and solved it, share the solution.

For contributions:
- Follow the existing script structure (dot-source Common, use `-WhatIf`, log to file)
- Sanitize any personal paths or API keys in examples
- Add your script to the decision tree and index in this README

---

## License

MIT. See LICENSE.

---

## Warning

Every script here does what its comment block says it does. Read the header before running. `-WhatIf` mode exists for a reason — use it first when you don't know exactly what a script will do to your library.

The reconciliation scripts in particular can move or delete a lot of records if you point them wrong. Backups are automatic but they only help if you notice the problem before running the same script again.
