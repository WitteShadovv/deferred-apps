# Examples

Each file is one module. Import it next to the Deferred Apps module or copy the part you need. If you have no flake yet, start with a [template](../templates/README.md).

| Situation | File | For |
|---|---|---|
| Large apps in the right menu section | [occasional-apps.nix](occasional-apps.nix) | NixOS, Home Manager |
| Several machines, each used for different things | [several-machines.nix](several-machines.nix) | NixOS |
| A stable system with one app from nixos-unstable | [stable-system-newer-app.nix](stable-system-newer-app.nix) | NixOS, Home Manager |
| Unfree apps such as Spotify | [unfree-apps.nix](unfree-apps.nix) | NixOS, Home Manager |
| A package with several programs, such as `adb` and `fastboot` | [several-commands.nix](several-commands.nix) | NixOS, Home Manager |
