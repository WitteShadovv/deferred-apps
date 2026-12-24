- `exe`, `icon` and `desktopId` can be taken from a path of the package, for example
  `exe = baseNameOf (lib.getExe pkgs.gimp)`. Before, the modules stopped with an error
  and `mkDeferredApp` downloaded the app with the rebuild.
