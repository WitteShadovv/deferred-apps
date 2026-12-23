# Examples

Five situations, each as one module. Import the file next to the Deferred Apps module, or copy the part you need. If you have no flake yet, start with a [template](../templates/README.md).

| Situation | File | For |
|---|---|---|
| Large apps for occasional work, in the right menu section | [occasional-apps.nix](occasional-apps.nix) | NixOS, Home Manager |
| Several machines, each used for different things | [several-machines.nix](several-machines.nix) | NixOS |
| A stable system with one app from nixos-unstable | [stable-system-newer-app.nix](stable-system-newer-app.nix) | NixOS, Home Manager |
| Unfree apps such as Spotify, and why to think twice | [unfree-apps.nix](unfree-apps.nix) | NixOS, Home Manager |
| A package with several programs, such as `adb` and `fastboot` | [several-commands.nix](several-commands.nix) | NixOS, Home Manager |

All of them evaluate with v0.3.0, the latest release (checked 2026-12-23), and with the code for v0.4.0, which is [not released yet](../README.md#v030-and-v040). Settings that need v0.4.0 are commented out. We started only `adb` and `fastboot`, with the package already downloaded.

In every example, the first launch waits for the whole download and needs a network. v0.3.0 announces it with one notification, v0.4.0 also shows the size and the progress. Install the apps you use every week, or need offline, the normal way.
