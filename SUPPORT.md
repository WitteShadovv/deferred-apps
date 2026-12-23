# Getting help

Deferred Apps has one maintainer, who works on it in spare time. There is no chat, and no response time is promised.

## Look here first

- [FAQ and trust](docs/faq-and-trust.md): what it runs and downloads, what can go wrong, how to remove it
- [When a launch fails](docs/limits.md#when-a-launch-fails): how to see the real error
- [Limits](docs/limits.md): what Deferred Apps does not do, for example offline first launches
- [Options](docs/options.md): all settings
- [Open and closed issues](https://github.com/WitteShadovv/deferred-apps/issues?q=is%3Aissue)

## Then open an issue

[Choose a form](https://github.com/WitteShadovv/deferred-apps/issues/new/choose):

| You have | Form |
|---|---|
| A question, also a basic one | Question |
| An error, or behaviour that differs from the documentation | Bug report |
| One app with a wrong name, icon, program or window | An app does not fit |
| A wish | Idea |

**Security problems do not belong in an issue.** [SECURITY.md](SECURITY.md) has the email address and says how such reports are handled.

## Is it a Deferred Apps problem?

Install the app the normal way, or run it once with `nix run`, for example `nix run nixpkgs#blender`.

- It fails there too: report it to [nixpkgs](https://github.com/NixOS/nixpkgs/issues) or to the app's own project.
- It works there but not with Deferred Apps: open an issue here.

Note that `nix run nixpkgs#...` can start another version than your configuration does. If you are unsure, open an issue here.

## Versions

The latest release is v0.3.0. v0.4.0 is [not released yet](README.md#v030-and-v040); its code is in the `development` branch. Please say which version you use.

Older releases get no fixes, so please try the latest one before you report a bug. If you can, try the development branch too: the problem may be fixed there.
