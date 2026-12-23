- `offline`, `preDownloadCheck`, `confirmDownload` and `minFreeSpaceMb` decide if an
  app may be downloaded on launch, for all apps or in `extraApps.<name>`.
- `keepDrv` keeps what is needed to build packages that are in no binary cache, such
  as Spotify, after a garbage collection.
- The download notification shows the size and the progress. With
  `notificationDetail = "generic"`, it does not name the app.
- A log of the last download of each app that was started without a terminal, in
  `~/.local/state/deferred-apps/log/`.
