# =============================================================================
# Usenet Streaming Config
# =============================================================================
# Copy this file to config.ps1 in the same directory, then fill in your values.
# Every script in this toolkit dot-sources config.ps1 for its settings.
#
# config.ps1 is git-ignored. Keep your API keys and passwords in it.
# =============================================================================

# -----------------------------------------------------------------------------
# Paths
# -----------------------------------------------------------------------------
$Global:UsenetConfig = @{

    Paths = @{
        ScriptRoot   = 'H:\IMDB\Other\scripts'
        LogRoot      = 'H:\IMDB\Other\logs'
        BackupRoot   = 'H:\IMDB\backups'

        RcloneBin    = 'C:\rclone\rclone.exe'
        SqliteBin    = "C:\Users\$env:USERNAME\sqlite\sqlite3.exe"

        NzbdavConfig = 'H:\IMDB\nzbdav\config'
        NzbdavDb     = 'H:\IMDB\nzbdav\config\db.sqlite'
        RcloneCache  = 'H:\rclone-cache'

        SeerrConfig  = 'H:\IMDB\jellyseerr\config'

        RadarrDb     = 'C:\ProgramData\Radarr\radarr.db'
        SonarrDb     = 'C:\ProgramData\Sonarr\sonarr.db'

        PlexBin      = 'C:\Program Files\Plex\Plex Media Server\Plex Media Server.exe'
        JellyfinBin  = 'C:\Program Files\Jellyfin\Server\jellyfin-windows-tray\Jellyfin.Windows.Tray.exe'

        MoviesRoot   = 'J:\content\movies'
        TvRoot       = 'J:\content\tv'
        SymlinkRoot  = 'J:\completed-symlinks'
        MountDrive   = 'J:'
    }

    # -------------------------------------------------------------------------
    # API endpoints and keys
    # -------------------------------------------------------------------------
    Radarr = @{
        Url    = 'http://localhost:7878'
        ApiKey = '<your-radarr-api-key>'
    }

    Sonarr = @{
        Url    = 'http://localhost:8989'
        ApiKey = '<your-sonarr-api-key>'
    }

    Prowlarr = @{
        Url    = 'http://localhost:9696'
        ApiKey = '<your-prowlarr-api-key>'
    }

    Nzbdav = @{
        Url          = 'http://localhost:3000'
        SabApiKey    = '<your-nzbdav-sabnzbd-api-key>'
        WebdavUser   = '<your-nzbdav-webdav-user>'
        WebdavPass   = '<your-nzbdav-webdav-password>'
        ContainerName = 'nzbdav'
    }

    Seerr = @{
        Url    = 'http://localhost:5056'
        ApiKey = '<your-seerr-api-key>'
        ContainerName = 'jellyseerr'
    }

    Plex = @{
        Url   = 'http://localhost:32400'
        Token = '<your-plex-token>'
    }

    Rclone = @{
        RcUrl  = 'http://localhost:5572'
        RcUser = 'nzbdav'
        RcPass = 'nzbdav123'
        RemoteName = 'nzbdav'
    }

    # -------------------------------------------------------------------------
    # Behavior
    # -------------------------------------------------------------------------
    Backup = @{
        RetainCount = 3   # How many rolling backups to keep
    }

    Logging = @{
        Level = 'INFO'    # DEBUG | INFO | WARN | ERROR
        Console = $true   # Echo log lines to console in addition to file
    }
}
