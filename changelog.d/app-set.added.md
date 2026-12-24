- `preload` downloads apps together with the system instead of on first launch.
- `extraApps.<name>` also overrides apps from `packages`, `cliPackages` and `cliApps`.
- `showNotification`, `notificationTitle` and `notificationBody`, for all apps, in
  `extraApps.<name>` and in `mkDeferredApp`.
- `mimeTypes`, `keywords`, `actions`, `startupWMClass` and `desktopId` in `extraApps`
  and `mkDeferredApp`. Without them, launchers take over the desktop entry of the
  package if it is known without a download.
- Each launcher has a manifest in `share/deferred-apps/apps.d/`, for other programs.
