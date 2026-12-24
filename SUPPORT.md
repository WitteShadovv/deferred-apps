# Getting help

These pages answer most questions:

- [FAQ and trust](docs/faq-and-trust.md): what it runs and downloads, and how to remove it
- [When a launch fails](docs/limits.md#when-a-launch-fails): what the error messages mean
- [Limits](docs/limits.md): special cases
- [Options](docs/options.md): all settings
- [Open and closed issues](https://github.com/WitteShadovv/deferred-apps/issues?q=is%3Aissue)

For everything else [open an issue](https://github.com/WitteShadovv/deferred-apps/issues/new/choose):

| You have | Form |
|---|---|
| A question | Question |
| An error, or behaviour that differs from the documentation | Bug report |
| One app with a wrong name, icon, program or window | An app does not fit |
| A wish | Idea |

Please don't report security problems in an issue. [SECURITY.md](SECURITY.md) has the email address.

## Before you report a bug

Fixes go into the latest [release](https://github.com/WitteShadovv/deferred-apps/releases), so try that first. Please say which version you use.

Check if the app works without Deferred Apps, for example with `nix run nixpkgs#blender`. If it fails there too, report it to [nixpkgs](https://github.com/NixOS/nixpkgs/issues) or to the app's own project. This can start another version than your configuration does. If you are unsure, open an issue here.
