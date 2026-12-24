- Stopping a launcher during a download stops the download too.
- If an app is already being downloaded, further launches wait for it.
- If a download fails, launchers from `apps` stop instead of trying again with
  `nix shell`.
- The first launch prints the size, the progress and the warnings of Nix to stderr.
- `DEFERRED_APPS_OFFLINE=1` in the environment forbids downloads for one launch.
- Launchers are larger: 40 to 47 KB for Blender, OBS Studio and GIMP, before 8 to 15 KB.
