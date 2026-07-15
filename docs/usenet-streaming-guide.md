# The Windows-Native Usenet Streaming Guide

*A NUC-scale, zero-download Plex/Jellyfin library built on NzbDAV, rclone, and the Arrs — with the troubleshooting reference nobody else wrote.*

**Version 7.5** · Last updated 2026

---

## Who this is for

You want a Plex or Jellyfin library that streams content directly from Usenet on demand — no downloads, no local storage burn, no cloud drive — running natively on Windows 11 on a NUC-class machine. You are comfortable with PowerShell, Docker Desktop, and reading logs. You do not want to run a Linux VM just to host a media stack.

Every other guide assumes Docker Compose on Linux with an rclone sidecar container. This one doesn't. Everything here has been running in production on a Ryzen 9 7940HS / 64GB / AMD 780M iGPU NUC for the better part of a year across roughly 16,000 movies and a large TV catalog. What follows is what actually works, what breaks, and how to fix it when it does.

---

## Table of contents

1. [Architecture overview](#architecture-overview)
2. [Reference hardware and prerequisites](#reference-hardware-and-prerequisites)
3. [Filesystem layout](#filesystem-layout)
4. [Component installation](#component-installation)
5. [Wiring the pipeline](#wiring-the-pipeline)
6. [Startup, mounts, and orchestration](#startup-mounts-and-orchestration)
7. [Operations and maintenance](#operations-and-maintenance)
8. [Reconciliation cookbook](#reconciliation-cookbook)
9. [Troubleshooting reference](#troubleshooting-reference)
10. [rclone cache reference](#rclone-cache-reference)
11. [Quick reference appendix](#quick-reference-appendix)
12. [Version history](#version-history)

---

## Architecture overview

The pipeline is one-directional. A request comes in through the top, it walks down to Usenet, and the returned stream walks back up through rclone into a symlink that Plex sees as a regular file.

```
                           ┌──────────────────────────┐
                           │  Seerr (Jellyseerr)      │  request UI
                           └────────────┬─────────────┘
                                        ▼
             ┌─────────────────────────────────────────────┐
             │   Radarr        Sonarr        (Lidarr)      │  library managers
             └───────┬───────────────┬────────────────┬────┘
                     ▼               ▼                ▼
                           ┌────────────────────┐
                           │     Prowlarr       │  indexer aggregator
                           └──────────┬─────────┘
                                      ▼
                           ┌────────────────────┐
                           │      NzbDAV        │  virtual SABnzbd + WebDAV
                           └──────────┬─────────┘
                                      ▼
                           ┌────────────────────┐
                           │  Usenet provider   │  the actual bytes
                           └──────────┬─────────┘
                                      ▼
                           ┌────────────────────┐
                           │  rclone WebDAV     │  mounted as J:\
                           │  mount + VFS cache │
                           └──────────┬─────────┘
                                      ▼
             ┌─────────────────────────────────────────────┐
             │   Plex          Jellyfin        Dispatcharr │  playback / live TV
             └─────────────────────────────────────────────┘
```

Key points:

- **NzbDAV** speaks the SABnzbd API to Radarr/Sonarr, but instead of downloading NZBs it mounts them as a WebDAV filesystem. A "completed" download from Radarr's perspective is a symlink pointing into the WebDAV mount.
- **rclone** mounts the NzbDAV WebDAV endpoint as a Windows drive letter (`J:` in this guide). All Plex/Jellyfin libraries point at this drive.
- **The symlinks are the library.** Radarr/Sonarr rename and organize them under `J:\content\movies` and `J:\content\tv`. Plex indexes those folders. When Plex reads a file, rclone streams it from Usenet in real time.
- **Nothing is downloaded to disk.** The rclone VFS cache holds recently-read chunks for playback smoothness, but there is no permanent local copy of any media file.

---

## Reference hardware and prerequisites

The guide was developed on this hardware. Anything roughly equivalent will work; the CPU headroom matters more than storage.

| Component | Reference spec | Notes |
|-----------|---------------|-------|
| Platform | Intel NUC-class | Any small-form-factor mini PC |
| CPU | Ryzen 9 7940HS | 8 cores adequate; transcoding wants iGPU |
| RAM | 64 GB | 32 GB workable; more helps rclone VFS |
| iGPU | AMD Radeon 780M | Used by Jellyfin for AMF transcoding |
| OS | Windows 11 Pro | Home works; Pro helps with services |
| Network | Gigabit wired | Wi-Fi will work but streaming stutters |
| Local storage | 500 GB NVMe minimum | Only for OS, containers, cache, DBs |
| Usenet provider | 20+ connections | Provider quality matters a lot |
| Indexers | 3+ | NZBGeek, DrunkenSlug, NZB.su, etc. |
| Internet | 100 Mbps+ down | 4K remuxes want 300+ |

You will need active accounts with a Usenet provider and at least one Usenet indexer before any of the software below is useful. Set those up first.

---

## Filesystem layout

The layout below is what this guide assumes. Adjust the drive letters to taste, but keep the *shape* — every troubleshooting recipe references these paths.

```
C:\                                  OS, Docker Desktop, program files
├── Program Files\
│   ├── Plex\
│   └── Jellyfin\Server\
└── Users\<you>\
    ├── sqlite\sqlite3.exe           SQLite CLI for NzbDAV DB work
    └── Startup\                     watchdog + mount shortcuts

H:\                                  Config drive (backed up regularly)
└── IMDB\
    ├── nzbdav\config\               NzbDAV config + db.sqlite
    ├── jellyseerr\config\           Seerr config + db
    ├── rclone-cache\                rclone VFS cache
    ├── backups\                     Nightly DB backups
    └── Other\scripts\               ALL scripts live here — never Desktop

J:\                                  rclone WebDAV mount (virtual)
├── completed-symlinks\
│   ├── movies\                      NzbDAV places symlinks here
│   └── tv\
└── content\
    ├── movies\                      Radarr root folder (renamed symlinks)
    └── tv\                          Sonarr root folder
```

Two hard rules:

1. **All scripts live under `H:\IMDB\Other\scripts\`.** Never the Desktop, never `Documents`, never inline in Task Scheduler actions. Startup shortcuts point to files in this directory.
2. **`J:\` is virtual.** It does not exist when rclone is not running. Do not put anything real on it. Do not let any script write to it directly outside the Arrs' rename-and-symlink workflow.

---

## Component installation

Install and get each component to a "responds on its port" state before wiring them together. Wiring order matters and is covered in the next section.

### Docker Desktop

Install Docker Desktop for Windows. Enable WSL2 backend. Confirm `docker version` runs from PowerShell without elevation.

Two Windows-specific gotchas that will bite you later:

- **Do not migrate WSL2 to systemd.** It breaks NzbDAV container startup in ways that are hard to diagnose. If you've already done it and NzbDAV won't start, reinstall Docker Desktop.
- **Set all containers to `restart: always`.** Docker Desktop shuts everything down cleanly at reboot; without `restart: always`, nothing comes back until you log in and launch Docker Desktop manually.

### NzbDAV

The heart of the stack. Pulls NZBs and mounts them via WebDAV instead of downloading.

```powershell
docker run -d `
  --name nzbdav `
  --restart always `
  -p 3000:3000 `
  -v H:\IMDB\nzbdav\config:/config `
  -e PUID=1000 -e PGID=1000 `
  -e TZ=America/Denver `
  ghcr.io/nzbdav-dev/nzbdav:latest
```

Open `http://localhost:3000`, complete first-run setup:

1. Set a WebDAV username and password. rclone will use these.
2. Add your Usenet provider(s). Start with 8 connections per stream; raise if your provider allows more.
3. Under **Settings → SABnzbd**, note the API key. Radarr/Sonarr use this.
4. Under **Settings → Categories**, create `radarr` and `sonarr` (and any additional 4K/anime categories you want to split).
5. Under **Settings → Maintenance**, enable **Migrate Large Database Blobs to Blobstore** if you're on 0.6.x — it runs in the background and shrinks the DB. Run **SQLite VACUUM** once after it completes.

Version check: as of this writing the current stable is 0.6.4. The `latest` tag on `ghcr.io/nzbdav-dev/nzbdav` always points to the current stable. There is a `pre-release` tag for early adopters; ignore it unless you have a reason.

**Security note.** NzbDAV had an auth-bypass CVE affecting versions 0.2.46 through 0.6.1, patched 2026-03-18. Patched images have a `+260317` suffix in the UI version display. Anything 0.6.2 or newer is fine. Do not expose the NzbDAV port to the internet regardless.

### rclone

Native Windows install, not a Docker sidecar. Download from [rclone.org](https://rclone.org/downloads/) and drop `rclone.exe` somewhere permanent — this guide assumes `C:\rclone\rclone.exe`. Also install WinFsp from [winfsp.dev](https://winfsp.dev/rel/), which rclone needs to mount as a drive letter.

Configure the WebDAV remote once:

```powershell
C:\rclone\rclone.exe config
```

Create a new remote named `nzbdav`, type `webdav`, URL `http://localhost:3000`, vendor `other`, user and password matching your NzbDAV WebDAV credentials (rclone will obscure the password automatically).

The mount is scripted, not installed as a service. See [Startup, mounts, and orchestration](#startup-mounts-and-orchestration) below.

### Radarr

Native Windows install from [radarr.video](https://radarr.video/). Default port 7878.

Initial settings:

- **Media Management → Root Folder:** `J:\content\movies`
- **Media Management → Movie Naming:** enable, use standard `{Movie Title} ({Release Year})` folder / `{Movie Title} ({Release Year}) [{Quality Full}]` file
- **Media Management → File Management → Import Extra Files:** leave blank or add only `srt,ass`. Adding `nfo` will import a lot of junk.
- **Media Management → Advanced → Analyze video files:** **OFF.** This tries to ffprobe every symlink, which pulls the whole file through rclone. Devastating.
- **Profiles → Quality Definitions:** raise the maximum size caps if you keep 4K remuxes; the defaults truncate at ~90 GB.
- **Profiles → Custom Formats:** set `Language` and `Quality` blocked scores to `-10000`, not just negative — Radarr treats "negative" as "prefer less" but `-10000` treats it as "reject."
- **Settings → General → Log Level:** `debug` while you're bringing the system up. `info` once stable.
- **Settings → Media Management → Upgrades Allowed:** **OFF** once your library is built. This is the single biggest cause of re-download churn.

### Sonarr

Native Windows install from [sonarr.tv](https://sonarr.tv/). Default port 8989. Same principles as Radarr:

- Root folder: `J:\content\tv`
- Analyze video files: OFF
- Upgrades Allowed: OFF once stable
- Custom format language/quality blocked: `-10000`

### Prowlarr

Native Windows install from [prowlarr.com](https://prowlarr.com/). Default port 9696.

Add your indexers here — not in Radarr/Sonarr directly. Prowlarr syncs them to the Arrs automatically. Three good NZB indexers is the sweet spot; more than five just increases search latency without meaningfully improving hit rate.

Under **Settings → Apps**, add Radarr and Sonarr with their API keys (found under **Settings → General** in each Arr).

### Seerr (Jellyseerr)

Docker container, serves the request UI:

```powershell
docker run -d `
  --name jellyseerr `
  --restart always `
  -p 5056:5055 `
  -v H:\IMDB\jellyseerr\config:/app/config `
  -e PUID=1000 -e PGID=1000 `
  -e TZ=America/Denver `
  fallenbagel/jellyseerr:latest
```

Note the host port is 5056, container port is 5055. Complete first-run at `http://localhost:5056`, connect to Radarr and Sonarr with their API keys.

### Plex

Standard installer from [plex.tv](https://www.plex.tv/media-server-downloads/). Point libraries at `J:\content\movies` and `J:\content\tv`.

Two settings that matter:

- **Settings → Library → Scan my library automatically:** **OFF.** Full auto-scans crash. See troubleshooting.
- **Settings → Library → Video preview thumbnails:** **OFF** unless you enjoy pulling entire movies through rclone for no reason.

Skip Kometa, poster overlays, and other library-scanning-heavy tools until the base is stable.

### Jellyfin

Native Windows install from [jellyfin.org](https://jellyfin.org/downloads/). Runs alongside Plex on port 8096 without conflict — they can share the same library folders.

The tray application lives at `C:\Program Files\Jellyfin\Server\jellyfin-windows-tray\Jellyfin.Windows.Tray.exe`. Add it to the Startup folder for autostart.

For AMD iGPU hardware transcoding (780M), install the AMD Adrenalin driver, then in Jellyfin's playback settings choose **AMD AMF** as the hardware acceleration option. HEVC and AV1 decode both work; AV1 encode does not on RDNA3 iGPUs.

### Dispatcharr (optional, for live TV)

Docker container, aggregates IPTV M3U sources into a Plex/Jellyfin-friendly HDHomeRun emulator:

```powershell
docker run -d `
  --name dispatcharr `
  --restart always `
  -p 9191:9191 `
  -v H:\IMDB\dispatcharr\config:/data/db `
  ghcr.io/dispatcharr/dispatcharr:latest
```

Add your M3U and EPG sources, group channels, enable PlexFix on all channels. Point Plex Live TV at `http://<your-nuc-ip>:9191/hdhr` as an HDHomeRun tuner.

### Portainer (optional but recommended)

For managing your Docker containers with a UI:

```powershell
docker run -d `
  --name portainer `
  --restart always `
  -p 9000:9000 `
  -v /var/run/docker.sock:/var/run/docker.sock `
  -v portainer_data:/data `
  portainer/portainer-ce:latest
```

---

## Wiring the pipeline

Order matters. Do it in this sequence and each step tests cleanly before the next.

### 1. Point Radarr and Sonarr at NzbDAV as a SABnzbd download client

In each Arr: **Settings → Download Clients → Add → SABnzbd**.

| Field | Value |
|-------|-------|
| Name | NzbDAV |
| Host | `localhost` |
| Port | `3000` |
| API Key | (NzbDAV Settings → SABnzbd → API Key) |
| Category | `radarr` (or `sonarr`) |
| Use SSL | **OFF** |
| Remove Completed | ON |
| Remove Failed | ON |

Click **Test**. It should return green. If it doesn't, you have the wrong API key or wrong port.

### 2. Set the Remote Path Mapping

This is the step that catches everyone. Because NzbDAV runs in Docker but Radarr runs natively, the paths don't line up. NzbDAV thinks it's dropping symlinks at `/completed-symlinks/movies`; Radarr looks at `J:\completed-symlinks\movies`.

In each Arr: **Settings → Download Clients → Remote Path Mappings → Add**.

| Field | Value |
|-------|-------|
| Host | `localhost` |
| Remote Path | `/completed-symlinks/movies/` (or `/tv/`) |
| Local Path | `J:\completed-symlinks\movies\` (or `\tv\`) |

Trailing slashes matter. If Radarr complains about "no files found" after NzbDAV reports success, the Remote Path Mapping is wrong.

### 3. Set import mode to Copy

By default the Arrs try to hardlink. Hardlinks across virtual filesystems don't work.

**Settings → Media Management → File Management → Import Using:** **Copy** (or **Move**, but Copy is safer while you're learning).

If you're driving the ManualImport API directly from PowerShell, you must pass `importMode: "copy"` explicitly — it does not default. And when you're passing a single item, wrap the array with `@()` before `ConvertTo-Json` or PowerShell will collapse it:

```powershell
$body = @{
    files = @($fileObject)   # NOT $fileObject alone
    importMode = "copy"
} | ConvertTo-Json -Depth 5
```

Without the `@()`, PowerShell sends a single object where the API expects a single-element array, and the import silently no-ops.

### 4. Prowlarr → Arrs sync

In Prowlarr: **Settings → Apps → Add Radarr / Sonarr**. Once configured, your indexers appear in each Arr automatically. Do a test search in each Arr to confirm.

### 5. Seerr → Arrs

In Seerr: **Settings → Services → Radarr / Sonarr**. Point at each Arr's URL and API key. Set the default quality profile, root folder, and language profile.

### 6. Plex/Jellyfin libraries

Create the movie and TV libraries pointing at `J:\content\movies` and `J:\content\tv`. Do **not** enable any of the following:

- Video preview thumbnails / intro detection / credit detection (Plex)
- Real-time monitoring / chapter image extraction (Jellyfin)

These features are designed for local storage. Over rclone they will grind for days and often crash.

---

## Startup, mounts, and orchestration

Everything above is useless if the rclone mount isn't up when the Arrs try to import. This section is the glue that keeps the stack running through reboots.

### The mount script

Save this as `H:\IMDB\Other\scripts\mount_nzbdav.ps1`:

```powershell
# Wait for Docker + NzbDAV to be responsive before mounting
Start-Sleep -Seconds 30

# Sanity check: is NzbDAV responding?
try {
    $health = Invoke-WebRequest -Uri "http://localhost:3000/health" -UseBasicParsing -TimeoutSec 5
    if ($health.StatusCode -ne 200) { throw "NzbDAV not healthy" }
} catch {
    Write-Host "NzbDAV not responding, aborting mount"
    exit 1
}

# Mount
C:\rclone\rclone.exe mount nzbdav: J: `
    --vfs-cache-mode full `
    --vfs-cache-max-size 20G `
    --vfs-cache-max-age 24h `
    --vfs-read-ahead 512M `
    --buffer-size 0M `
    --dir-cache-time 20s `
    --cache-dir H:\rclone-cache `
    --rc `
    --rc-addr localhost:5572 `
    --rc-user nzbdav `
    --rc-pass nzbdav123 `
    --log-file H:\IMDB\Other\logs\rclone.log `
    --log-level INFO
```

Key flag choices:

- `--vfs-cache-mode full` — required for seeking, without it Plex scrubbing breaks
- `--buffer-size 0M` + `--vfs-read-ahead 512M` — recommended NzbDAV combination; avoids double-caching between kernel and rclone
- `--dir-cache-time 20s` — short enough that new symlinks appear quickly, long enough to not thrash
- `--rc` — enables the remote control API on port 5572 so you can trigger cache refreshes without remounting

Create a shortcut in `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup` that runs `powershell.exe -ExecutionPolicy Bypass -File H:\IMDB\Other\scripts\mount_nzbdav.ps1`.

**Critical operational note.** If you need to remount, always **close any existing mount windows first**. Double-clicking the shortcut with a mount still running creates a second, half-broken mount that will corrupt your rclone cache and require you to delete `H:\rclone-cache` to recover.

### The Plex watchdog

Plex has a recurring segfault (see troubleshooting) where the process dies silently mid-scan. This watchdog polls every ten seconds and restarts it. Save as `H:\IMDB\Other\scripts\watchdog_plex.ps1`:

```powershell
$plexPath = "C:\Program Files\Plex\Plex Media Server\Plex Media Server.exe"

while ($true) {
    $proc = Get-Process -Name "Plex Media Server" -ErrorAction SilentlyContinue
    if (-not $proc) {
        Write-Host "$(Get-Date): Plex not running, launching..."
        Start-Process -FilePath $plexPath
        Start-Sleep -Seconds 30
    }
    Start-Sleep -Seconds 10
}
```

Put a shortcut in the Startup folder. It runs indefinitely in a hidden PowerShell window and restarts Plex within ten seconds of any crash.

### NzbDAV nightly backup

Save as `H:\IMDB\Other\scripts\backup_nzbdav_db.ps1`:

```powershell
$src = "H:\IMDB\nzbdav\config\db.sqlite"
$dstDir = "H:\IMDB\backups\nzbdav"
$keep = 3

if (-not (Test-Path $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
$dst = Join-Path $dstDir "db_$stamp.sqlite"

# Use SQLite .backup for hot-copy safety
& "C:\Users\$env:USERNAME\sqlite\sqlite3.exe" $src ".backup '$dst'"

# Prune to $keep most recent
Get-ChildItem $dstDir -Filter "db_*.sqlite" |
    Sort-Object LastWriteTime -Descending |
    Select-Object -Skip $keep |
    Remove-Item -Force
```

Register with Task Scheduler to run daily at 02:00 as your user account. Wake to run is optional; if you sleep the NUC, run it during a known-awake window instead.

### NzbDAV auto-restore

If the NzbDAV database corrupts mid-write (rare but happens on power loss), the container will fail to start. This script detects that on boot and restores the newest backup. Save as `H:\IMDB\Other\scripts\restore_nzbdav_if_needed.ps1`:

```powershell
Start-Sleep -Seconds 60  # Let Docker Desktop come up

$state = docker inspect -f '{{.State.Status}}' nzbdav 2>$null
if ($state -eq "running") { exit 0 }

Write-Host "NzbDAV not running. Attempting restore..."

$backupDir = "H:\IMDB\backups\nzbdav"
$latest = Get-ChildItem $backupDir -Filter "db_*.sqlite" |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if (-not $latest) {
    Write-Host "No backup found. Manual intervention required."
    exit 1
}

docker stop nzbdav 2>$null
Copy-Item -Path $latest.FullName -Destination "H:\IMDB\nzbdav\config\db.sqlite" -Force
docker start nzbdav

Write-Host "Restored from $($latest.Name)"
```

Startup folder shortcut, same as the mount script.

### Startup order

The system tolerates most orderings but is happiest with:

1. Docker Desktop autostarts (login)
2. NzbDAV, Seerr, Portainer, Dispatcharr containers autostart (`restart: always`)
3. `restore_nzbdav_if_needed.ps1` runs (Startup shortcut, 60s delay)
4. `mount_nzbdav.ps1` runs (Startup shortcut, 30s delay from its own script)
5. Radarr, Sonarr, Prowlarr services or autostart entries fire
6. Plex Media Server autostarts
7. `watchdog_plex.ps1` runs (Startup shortcut)
8. Jellyfin tray application autostarts

If Radarr fires before the mount is up, it will mark queue items as "Import Failed" and stop retrying. Either accept that you'll do a manual Radarr rescan post-boot, or add a longer delay before the Radarr service starts.

---

## Operations and maintenance

### Refreshing the rclone cache

When Radarr or Sonarr writes to `J:\`, the change goes through NzbDAV → WebDAV, but rclone's directory cache still has the old view. Until it expires (`--dir-cache-time 20s`) or you refresh it manually, Plex won't see the new files.

Manual refresh via the rc API:

```powershell
$creds = @{
    Uri = 'http://localhost:5572/vfs/refresh'
    Method = 'POST'
    Body = (@{dir = '/content/movies'} | ConvertTo-Json)
    ContentType = 'application/json'
    Credential = (New-Object PSCredential('nzbdav', (ConvertTo-SecureString 'nzbdav123' -AsPlainText -Force)))
    AllowUnencryptedAuthentication = $true
}
Invoke-RestMethod @creds
```

Three things to know:

1. **Use `pwsh`, not `powershell`.** `-AllowUnencryptedAuthentication` requires PowerShell 6+. Windows PowerShell 5.1 will throw a parameter-not-found error. Any script that hits the rclone rc API must have `pwsh` in its shebang or scheduled task command.
2. **`vfs/refresh`, not `vfs/forget`.** `forget` invalidates the cache but does not re-read; the next access still fails and *then* re-reads. `refresh` re-reads immediately.
3. **Refresh the smallest scope that covers your change.** Refreshing `/` walks the whole filesystem and can take minutes. Refresh the specific subdirectory that changed.

### Plex library scans

**Full library scans crash on this stack.** See troubleshooting for details. The workaround: scan folder-by-folder.

For a newly-added movie folder `J:\content\movies\Some Movie (2024)`:

```powershell
$plex = "C:\Program Files\Plex\Plex Media Server\Plex Media Server.exe"
$section = 1  # your Movies library ID
$folder = "J:\content\movies\Some Movie (2024)"

& $plex --scan --section $section --directory "$folder"
```

This targeted scan runs the metadata pipeline for one folder in isolation. It completes in seconds and does not trigger the crash path.

You can build library-wide scans by iterating over the folders directly:

```powershell
Get-ChildItem "J:\content\movies" -Directory | ForEach-Object {
    & $plex --scan --section 1 --directory "$($_.FullName)"
    Start-Sleep -Milliseconds 200
}
```

Slower than a full scan would be if it worked, but it works.

### Preventing re-download churn

Radarr's default behavior is to keep looking for "better" versions of files it already has. In a normal (local storage) setup this is annoying; in a streaming setup it's catastrophic — every "upgrade" re-imports through NzbDAV, generates a new symlink, and often creates duplicate entries.

Two settings, both on:

- **Radarr → Settings → Profiles → Quality Profile → Upgrades Allowed: OFF**
- **Radarr → Settings → Media Management → Advanced → Rescan Movie Folder after Refresh: Never**

For Sonarr the equivalents live under the individual series settings and the global media management page.

---

## Reconciliation cookbook

The setup guides on the internet stop at "point Plex at the mount and enjoy." What they don't tell you is that after your first few thousand imports, drift sets in:

- Radarr records with no file on disk
- Files on disk with no Radarr record
- Plex ghost entries pointing at symlinks that no longer resolve
- Seerr requests that were fulfilled but never cleared
- NzbDAV completed-symlinks entries stuck in "processing" forever

None of this is covered anywhere else. Here's the workflow that got a drifted 18,044-record Radarr instance back to a clean 15,850 green records.

### Step 0: Backup everything

Before running any of the scripts below:

```powershell
# Radarr DB
Copy-Item "C:\ProgramData\Radarr\radarr.db" "H:\IMDB\backups\radarr_pre_reconcile.db"

# Sonarr DB
Copy-Item "C:\ProgramData\Sonarr\sonarr.db" "H:\IMDB\backups\sonarr_pre_reconcile.db"

# NzbDAV DB
& "C:\Users\$env:USERNAME\sqlite\sqlite3.exe" `
    "H:\IMDB\nzbdav\config\db.sqlite" `
    ".backup 'H:\IMDB\backups\nzbdav_pre_reconcile.sqlite'"
```

### Step 1: Identify phantom records

A "phantom" is a Radarr record marked as "downloaded" pointing at a file that doesn't exist on disk. In the Radarr UI these appear with a red "missing" tag despite the record thinking it has a file.

```powershell
$radarrApi = "http://localhost:7878/api/v3"
$apiKey = "<your-radarr-api-key>"
$headers = @{ "X-Api-Key" = $apiKey }

$movies = Invoke-RestMethod -Uri "$radarrApi/movie" -Headers $headers

$phantoms = $movies | Where-Object {
    $_.hasFile -eq $true -and (-not (Test-Path $_.movieFile.path))
}

Write-Host "Found $($phantoms.Count) phantom records"
$phantoms | Select-Object title, path | Format-Table -AutoSize
```

Review the list. When you're satisfied it's correct, delete the phantom file references (not the movies themselves):

```powershell
foreach ($p in $phantoms) {
    Invoke-RestMethod -Uri "$radarrApi/movieFile/$($p.movieFile.id)" `
        -Headers $headers -Method Delete
}
```

Radarr's internal state now agrees that these movies have no file. They'll fall back to "wanted" status and Radarr will search again if you have it set to do so — which you shouldn't, per the earlier warnings.

### Step 2: The NoFile decision

After Step 1 you have some number of movies with no file. For each, decide:

- **Keep and let Radarr search:** it will re-download. Fine for a small handful.
- **Unmonitor:** Radarr stops looking. You keep the record but no automation.
- **Delete the movie entirely:** removes it from Radarr.

For thousands of records, this is a bulk operation. The path most people want is "unmonitor everything except a small keep list."

```powershell
$keepListPath = "H:\IMDB\Other\keep-list.txt"
$keepTitles = Get-Content $keepListPath

foreach ($m in ($movies | Where-Object { -not $_.hasFile })) {
    if ($keepTitles -notcontains $m.title) {
        $m.monitored = $false
        Invoke-RestMethod -Uri "$radarrApi/movie/$($m.id)" `
            -Headers $headers -Method Put `
            -Body ($m | ConvertTo-Json -Depth 10) `
            -ContentType "application/json"
    }
}
```

### Step 3: Reconcile files-on-disk against Radarr

The inverse of Step 1: files exist under `J:\content\movies` that Radarr has no record of. These usually come from manual imports, aborted rename operations, or partial de-syncs.

```powershell
$radarrPaths = $movies | Where-Object { $_.hasFile } | ForEach-Object { $_.path }
$diskFolders = Get-ChildItem "J:\content\movies" -Directory | Select-Object -ExpandProperty FullName

$orphaned = $diskFolders | Where-Object { $radarrPaths -notcontains $_ }

Write-Host "Found $($orphaned.Count) folders on disk with no Radarr record"
```

For each orphan, you have three choices: import it into Radarr (if it's a valid movie), delete it (if it's junk), or leave it (if it's an intentional side folder). The Radarr `/command/DownloadedMoviesScan` endpoint can be used to attempt import per-folder.

### Step 4: NzbDAV staging cleanup

NzbDAV keeps a completed-symlinks staging area that accumulates entries even after Radarr has consumed them. Over time this grows into the tens of thousands.

You clear it via the SABnzbd history API, not by touching files directly:

```powershell
$sabApi = "http://localhost:3000/api"
$sabKey = "<your-nzbdav-sabnzbd-api-key>"

# Get all history
$history = Invoke-RestMethod -Uri "$sabApi?mode=history&apikey=$sabKey&limit=100000"

# Filter to completed entries older than 7 days
$cutoff = (Get-Date).AddDays(-7)
$toDelete = $history.history.slots | Where-Object {
    $_.status -eq "Completed" -and
    ([DateTimeOffset]::FromUnixTimeSeconds($_.completed).LocalDateTime -lt $cutoff)
}

# Delete in batches
$batches = for ($i = 0; $i -lt $toDelete.Count; $i += 100) {
    ,($toDelete[$i..([Math]::Min($i+99, $toDelete.Count-1))])
}

foreach ($batch in $batches) {
    $nzoIds = ($batch | ForEach-Object { $_.nzo_id }) -join ","
    Invoke-RestMethod -Uri "$sabApi?mode=history&name=delete&value=$nzoIds&apikey=$sabKey"
    Start-Sleep -Milliseconds 200
}
```

### Step 5: Plex ghost cleanup

Plex retains database entries for items that used to exist. After heavy reconciliation you'll have hundreds or thousands of these.

Plex doesn't expose a clean API for this, but running an "empty trash" operation on each library section does the job:

```powershell
$plexToken = "<your-plex-token>"
$plexUrl = "http://localhost:32400"
$sections = (Invoke-RestMethod -Uri "$plexUrl/library/sections?X-Plex-Token=$plexToken").MediaContainer.Directory

foreach ($s in $sections) {
    Invoke-RestMethod -Uri "$plexUrl/library/sections/$($s.key)/emptyTrash?X-Plex-Token=$plexToken" -Method Put
    Start-Sleep -Seconds 5
    Invoke-RestMethod -Uri "$plexUrl/library/sections/$($s.key)/analyze?X-Plex-Token=$plexToken" -Method Put
}
```

### Step 6: Seerr request cleanup

Seerr accumulates "available" requests that were fulfilled long ago. There's no direct UI for bulk deletion but the API works fine:

```powershell
$seerrApi = "http://localhost:5056/api/v1"
$seerrKey = "<your-seerr-api-key>"
$seerrHeaders = @{ "X-Api-Key" = $seerrKey }

$requests = (Invoke-RestMethod -Uri "$seerrApi/request?take=1000" -Headers $seerrHeaders).results

# Available and older than 30 days
$cutoff = (Get-Date).AddDays(-30)
$stale = $requests | Where-Object {
    $_.status -eq 3 -and  # 3 = Available
    [DateTime]$_.createdAt -lt $cutoff
}

foreach ($r in $stale) {
    Invoke-RestMethod -Uri "$seerrApi/request/$($r.id)" -Headers $seerrHeaders -Method Delete
}
```

### The scripts

The full reconciliation toolkit — `Fix-OffRoot.ps1`, `Fix-Stale.ps1`, `Repoint-Complete-Records.ps1`, `Smart-Import.ps1`, and the per-step helpers — is out of scope for a single-file guide but the code above shows the shape. If there's community interest, I'll publish the full set as a companion repo.

---

## Troubleshooting reference

This section is the reason this guide exists. Every entry below is a real failure mode that took hours to diagnose the first time.

### Plex full library scans crash mid-scan

**Symptom:** You trigger a full library scan on a large library. Plex Media Server runs for anywhere from ten minutes to two hours, then the process disappears. No error in the UI. Task Manager shows no Plex process. Logs contain a partial scan followed by silence.

**Root cause:** The scan enters the `UltraBlurProcessor` / `CreditsDetectionManager` phase, which does deep per-file analysis. On a virtual filesystem where every file read pulls bytes through rclone, this phase hits some combination of memory pressure, thread starvation, and I/O timeout that triggers the Plex watchdog to kill the process. The Plex watchdog then restarts it, which restarts the scan, which crashes again. Nothing is ever committed.

**Fix:** Do not run full library scans. Use the per-folder scan approach documented in [Plex library scans](#plex-library-scans) above. Also disable **Video preview thumbnails**, **Intro detection**, and **Credit detection** in library settings — these are the specific features that trigger the crash phase.

**What doesn't fix it:** Reinstalling Plex, updating Plex, more RAM, more CPU, changing rclone flags, changing the library location.

### Plex crashes with VCRUNTIME140.dll fault

**Symptom:** Plex Media Server crashes randomly, not correlated with scans. Event Viewer shows a faulting module `VCRUNTIME140.dll` at offset `0x11f62`.

**Root cause:** Unknown. Reported to Plex forums with no response. Appears to be an interaction between Plex's Windows build and one of the C++ redistributables. Repeating on multiple systems suggests it's not local corruption.

**Fix:** The watchdog script documented in [The Plex watchdog](#the-plex-watchdog). Restarts Plex within ten seconds of the crash. Not elegant, but the crash is infrequent enough that the disruption is minimal.

### Radarr silently drops files ending in -scene, -trailer, etc.

**Symptom:** A movie downloads and imports through NzbDAV successfully. NzbDAV shows the file. `J:\completed-symlinks\movies\` contains it. Radarr's import queue says "no video files found." The file never appears in the library.

**Root cause:** Radarr's `ExcludedExtraFilesRegex` (a setting most users don't know exists and can't easily see) matches any file ending in `-scene`, `-trailer`, `-featurette`, `-behindthescenes`, `-deleted`, `-interview`, and several others *before* the extension. So `Dead Mail (2025) [Bluray-1080p]-SCENE.mkv` is excluded — the `-SCENE` suffix looks like an extras marker.

Even worse: **the exclusion is silent.** It doesn't log at debug, info, warning, or error. The file is filtered out during pre-import scanning and the queue moves on.

**Fix:** Rename the file at the NzbDAV layer before Radarr sees it. Because NzbDAV mounts NZBs virtually, the "rename" is a database update in NzbDAV's SQLite:

```sql
-- Back up first!
UPDATE DavItems
SET name = REPLACE(name, '-SCENE.', '.')
WHERE name LIKE '%-SCENE.mkv';

UPDATE DavItems
SET name = REPLACE(name, '-TRAILER.', '-Trailer.')
WHERE name LIKE '%-TRAILER.mkv';
```

Apply liberally for the suffixes Radarr's regex catches. After the update, restart NzbDAV so the WebDAV directory listing refreshes.

### ManualImport API silently no-ops

**Symptom:** You POST to `/api/v3/command` with a `ManualImport` payload. It returns 200 OK with a command ID. The command shows `completed` in `/api/v3/command/{id}`. But nothing was imported.

**Root cause:** Two independent causes, both silent:

1. **Missing `importMode`.** The API does *not* default. If you don't set it explicitly to `copy` or `move`, the command completes without doing anything. There is no warning.
2. **Single item not wrapped in array.** PowerShell's `ConvertTo-Json` will emit a single object where the API expects a single-element array. The API accepts the object, ignores it, and completes silently.

**Fix:** Always specify `importMode`, always wrap with `@()`:

```powershell
$payload = @{
    name = "ManualImport"
    files = @($fileObj)     # NOT $fileObj
    importMode = "copy"     # NOT omitted
} | ConvertTo-Json -Depth 10
```

### Seerr SQLite WAL corruption

**Symptom:** Seerr container starts, then exits with an "unable to open database" or "database is locked" error. Repeated restart attempts fail.

**Root cause:** SQLite's WAL (Write-Ahead Log) sidecar files (`.db-wal`, `.db-shm`) got out of sync with the main DB, typically after an ungraceful shutdown.

**Fix:**

```powershell
docker stop jellyseerr
& "C:\Users\$env:USERNAME\sqlite\sqlite3.exe" `
    "H:\IMDB\jellyseerr\config\db\db.sqlite3" `
    "PRAGMA wal_checkpoint(TRUNCATE);"
Remove-Item "H:\IMDB\jellyseerr\config\db\db.sqlite3-wal" -ErrorAction SilentlyContinue
Remove-Item "H:\IMDB\jellyseerr\config\db\db.sqlite3-shm" -ErrorAction SilentlyContinue
docker start jellyseerr
```

The checkpoint flushes any recoverable WAL contents into the main DB, then the sidecars are deleted so SQLite recreates them fresh.

### Seerr container recurring permissions error

**Symptom:** Every few days Seerr starts logging permissions errors on `/app/config`. Root cause is the Alpine base image running rootless.

**Fix:**

```powershell
docker exec -u root jellyseerr chown -R 1000:1000 /app/config
docker restart jellyseerr
```

Turn this into a scheduled task if it becomes frequent. It's not something Seerr's team is going to fix upstream.

### Portainer BoltDB corruption

**Symptom:** Portainer container starts, then exits. Logs contain `panic: page X of database "..."`.

**Root cause:** BoltDB doesn't handle sudden shutdown as gracefully as SQLite. Any ungraceful termination during a write can leave the DB unreadable.

**Fix:**

```powershell
docker stop portainer
# Portainer's data volume path depends on how you created it; adjust as needed
$dataPath = (docker volume inspect portainer_data --format '{{.Mountpoint}}')
Copy-Item "$dataPath\portainer.db" "$dataPath\portainer.db.corrupt"
Remove-Item "$dataPath\portainer.db"
docker start portainer
```

Portainer will start fresh with a new admin setup. Your container definitions are preserved because they live in Docker, not Portainer.

### NzbDAV database corruption

**Symptom:** NzbDAV won't start, or starts but immediately loses all its imports and history. UI shows an empty state.

**Root cause:** Same class of issue as Portainer, but affecting SQLite. Usually triggered by disk full, sudden power loss, or a Docker Desktop crash mid-write.

**Fix:** Restore from your nightly backup:

```powershell
docker stop nzbdav
$latest = Get-ChildItem "H:\IMDB\backups\nzbdav" -Filter "db_*.sqlite" |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
Copy-Item $latest.FullName "H:\IMDB\nzbdav\config\db.sqlite" -Force
docker start nzbdav
```

If you don't have a backup, the recovery path is to fully wipe NzbDAV's config, reinstall, and re-import all your NZBs from scratch. This takes many hours on a large library. Do not skip the nightly backup script.

### Docker Desktop stops working after WSL2 systemd migration

**Symptom:** You enabled systemd in your WSL2 config (`/etc/wsl.conf`). After next reboot, NzbDAV (and possibly other Linux containers) won't start. Docker Desktop UI shows errors about the WSL integration.

**Root cause:** Systemd's process supervision inside WSL2 conflicts with Docker Desktop's own supervision of the WSL2 backend. This is a Windows-specific footgun.

**Fix:** Disable systemd in `/etc/wsl.conf`, restart WSL2 (`wsl --shutdown`), restart Docker Desktop. If the state is bad enough that Docker Desktop won't reset cleanly, reinstall it.

### Dispatcharr EPG "Error communicating with provider"

**Symptom:** Dispatcharr won't fetch the XMLTV EPG from your provider URL. Logs say "error communicating with provider" but the URL works in a browser.

**Root cause:** Dispatcharr resolves `localhost` differently than the browser does inside its container. If your XMLTV URL is set as `http://localhost/...`, the container can't reach it.

**Fix:** Replace `localhost` with your NUC's LAN IP in the XMLTV URL setting. Everything else works the same.

### rclone mount disappears after Windows update

**Symptom:** After a Windows Update reboot, `J:\` doesn't exist. rclone isn't running. The Startup shortcut didn't fire.

**Root cause:** Windows Updates sometimes clear or reorder the Startup folder shortcuts. Sometimes they also update WinFsp, which requires a re-authorization prompt that blocks the mount.

**Fix:** Re-run the mount shortcut manually. If WinFsp updated, launch its GUI once to acknowledge the trust prompt. Verify the shortcut still exists in `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup`.

### -AllowUnencryptedAuthentication parameter not found

**Symptom:** You wrote a script that calls the rclone rc API. It works when you paste it into a terminal but fails when Task Scheduler runs it, with "A parameter cannot be found that matches parameter name 'AllowUnencryptedAuthentication'."

**Root cause:** The parameter is PowerShell 6+ (pwsh). Task Scheduler is running the script under Windows PowerShell 5.1.

**Fix:** Change the Task Scheduler action's program from `powershell.exe` to `pwsh.exe`. If pwsh isn't installed, install PowerShell 7 from Microsoft Store or the MSI installer.

---

## rclone cache reference

The rclone VFS cache is the single component with the biggest effect on playback quality and system health. Understanding it is worth ten minutes.

### What lives in the cache

`H:\rclone-cache\` (or wherever you set `--cache-dir`) contains:

- **`vfs/`** — actual file chunks pulled from Usenet
- **`vfsMeta/`** — metadata about which chunks are cached
- **`journal/`** — the write-ahead log for cache state

The cache is sized by `--vfs-cache-max-size`. Once full, oldest chunks evict first.

### Refresh operations

| Operation | What it does | When to use |
|-----------|-------------|-------------|
| `vfs/refresh dir=/path` | Re-reads directory listing immediately | New files added, need Plex to see them |
| `vfs/forget dir=/path` | Invalidates directory cache, doesn't re-read | Rarely — refresh is almost always better |
| `vfs/list` | Shows currently-cached files | Debugging cache pressure |
| `vfs/stats` | Cache size, hit rate | Performance investigation |

### When to blow the cache away

If playback starts stuttering badly and other diagnostics look fine, the cache may be corrupted (rare but happens after ungraceful shutdown or a double-mount incident):

```powershell
# Unmount first
Get-Process rclone | Stop-Process -Force

# Clear cache
Remove-Item "H:\rclone-cache\*" -Recurse -Force

# Remount
& H:\IMDB\Other\scripts\mount_nzbdav.ps1
```

You lose the "recently read" advantage for a few hours but everything rebuilds naturally.

### Sizing the cache

Rule of thumb: `--vfs-cache-max-size` should be at least 2x the size of your largest single file plus 10% of your monthly hot content. For 4K remuxes (~80 GB each) and a typical viewing pattern, 200 GB is comfortable, 500 GB is generous. Below 20 GB starts hurting seek performance on large files.

---

## Quick reference appendix

### Default ports

| Service | Port | Protocol |
|---------|------|----------|
| NzbDAV | 3000 | HTTP |
| Radarr | 7878 | HTTP |
| Sonarr | 8989 | HTTP |
| Prowlarr | 9696 | HTTP |
| Seerr | 5056 | HTTP |
| Plex | 32400 | HTTP |
| Jellyfin | 8096 | HTTP |
| Dispatcharr | 9191 | HTTP |
| Portainer | 9000 | HTTP |
| rclone rc | 5572 | HTTP |

### Config paths

| Item | Path |
|------|------|
| Scripts | `H:\IMDB\Other\scripts\` |
| Logs | `H:\IMDB\Other\logs\` |
| Backups | `H:\IMDB\backups\` |
| NzbDAV config | `H:\IMDB\nzbdav\config\` |
| NzbDAV DB | `H:\IMDB\nzbdav\config\db.sqlite` |
| Seerr config | `H:\IMDB\jellyseerr\config\` |
| Radarr data | `C:\ProgramData\Radarr\` |
| Sonarr data | `C:\ProgramData\Sonarr\` |
| Plex data | `%LOCALAPPDATA%\Plex Media Server\` |
| Jellyfin data | `C:\ProgramData\Jellyfin\Server\` |
| SQLite CLI | `C:\Users\<you>\sqlite\sqlite3.exe` |
| rclone binary | `C:\rclone\rclone.exe` |

### API key locations

| Service | Where to find |
|---------|--------------|
| Radarr | Settings → General → Security → API Key |
| Sonarr | Settings → General → Security → API Key |
| Prowlarr | Settings → General → Security → API Key |
| NzbDAV (SABnzbd) | Settings → SABnzbd → API Key |
| Seerr | Settings → API Keys |
| Plex | Account → Devices, or extract from `Preferences.xml` |

### Startup shortcut targets

All in `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\`:

| Shortcut | Target |
|----------|--------|
| Restore NzbDAV | `pwsh.exe -ExecutionPolicy Bypass -File H:\IMDB\Other\scripts\restore_nzbdav_if_needed.ps1` |
| Mount NzbDAV | `pwsh.exe -ExecutionPolicy Bypass -File H:\IMDB\Other\scripts\mount_nzbdav.ps1` |
| Plex Watchdog | `pwsh.exe -ExecutionPolicy Bypass -WindowStyle Hidden -File H:\IMDB\Other\scripts\watchdog_plex.ps1` |
| Jellyfin Tray | `C:\Program Files\Jellyfin\Server\jellyfin-windows-tray\Jellyfin.Windows.Tray.exe` |

### Scheduled tasks

| Task | Frequency | Command |
|------|-----------|---------|
| Backup NzbDAV DB | Daily 02:00 | `pwsh.exe -File H:\IMDB\Other\scripts\backup_nzbdav_db.ps1` |
| Backup Radarr DB | Weekly Sun 03:00 | (Radarr does its own; verify enabled) |
| Backup Sonarr DB | Weekly Sun 03:15 | (Sonarr does its own; verify enabled) |

---

## Version history

**v7.5 (2026)** — Comprehensive rewrite. Full troubleshooting reference, reconciliation cookbook, rclone cache reference, Windows-native orchestration section. Reflects one year of production operation on a NUC-class Windows 11 build.

**v6.x** — NzbDAV auto-restore and watchdog scripts added. Nightly backup script formalized. Startup Monitor dashboard built (out of scope for this guide). Docker Desktop reinstall procedures after WSL2 systemd migration issue documented.

**v5.x** — Dispatcharr integration. Jellyfin native Windows install alongside Plex. AMD AMF hardware acceleration path.

**v4.x** — Prowlarr replaces NZBHydra2. Seerr WAL corruption fix documented. First reconciliation-adjacent scripts (Fix-OffRoot, Fix-Stale).

**v3.x** — ManualImport pipeline documentation. Foreign-language filter tuning. NzbDAV Remote Path Mapping corrections.

**v2.x** — First stable Radarr/Sonarr integration with NzbDAV as SABnzbd. Basic rclone mount script.

**v1.x (March 2026)** — Initial 36-hour build. Pipeline established. First bulk imports.

---

## Colophon

This guide was assembled by someone who built the system from scratch and made every mistake documented in it. The Windows-native angle exists because Linux VMs on a NUC felt like overkill, and because Docker Desktop on Windows is genuinely stable enough for this workload once you know its edges.

Corrections, additional troubleshooting entries, and community reconciliation scripts are welcome. This is v7.5 — v8 will include whatever the next year of edge cases produces.
