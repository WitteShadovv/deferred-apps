- Experimental: `deferred-apps rescue .#myhost` helps when one app that cannot be built
  or downloaded stops the rebuild. After asking, it builds the same NixOS or Home
  Manager configuration once with a launcher in place of that app, without changing a
  file. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md#one-app-stops-the-rebuild).
