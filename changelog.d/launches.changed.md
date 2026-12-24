- Stopping a launcher during a download stops the download too.
- If an app is already being downloaded, further launches wait for it. A second click
  on the menu entry, without a file to open, does not wait and does not start a second
  copy: a notification shows the progress and has a Stop button.
  If the first start may not open a window, such as `blender --version`, the click waits
  and opens the app.
- If a download fails, launchers from `apps` stop instead of trying again with
  `nix shell`.
- The first launch prints the size, the progress and the warnings of Nix to stderr.
- `DEFERRED_APPS_OFFLINE=1` in the environment forbids downloads for one launch.
- Launchers are larger: 63 to 70 KB for Blender, OBS Studio and GIMP, before 8 to 15 KB.
