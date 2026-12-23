- The optional `deferred-apps` command shows which apps are downloaded, downloads them
  ahead of time and removes old GC roots. Enable it with `cli.enable = true`, see the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md).
  It is also in the flake as `packages.<system>.deferred-apps` and in the overlay.
