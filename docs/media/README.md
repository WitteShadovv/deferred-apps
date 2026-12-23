# Demo recording

`demo.webp`, `launcher.png` and `notification.png` are a real recording of deferred-apps in a NixOS VM with an Xfce desktop. Nothing was cut, sped up or drawn in afterwards.

## Record it again

```bash
docs/media/record.sh
```

The files go to `dist/demo-media`, which git ignores. Look at them, then copy `demo.webp`, `launcher.png` and `notification.png` here. `demo.mp4` is the same recording as H.264, for places that do not play WebP. `timings.json` has the time of each step, in seconds.

You need an `x86_64-linux` machine with KVM, internet access, about 3 GB of free memory and up to 2 GB of free space in `/nix`. Record on an idle machine: other work makes both launches slower.

These variables change what is recorded:

| Variable | Default | Meaning |
|----------|---------|---------|
| `DEMO_DEFERRED_APPS` | this checkout | Path of another deferred-apps checkout |
| `DEMO_NIXPKGS` | revision in `flake.lock` | Path of another nixpkgs |
| `DEMO_APP` | `pinta` | nixpkgs attribute of the app to launch |
| `DEMO_JOBS` | `2` | Build jobs, and cores for each job |

## How it works

- `vm.nix` is the VM. It has a user called `demo` and a host name `demo`, and uses `programs.deferredApps.packages`.
- `record.py` starts the VM, uses its keyboard and mouse through QEMU, and takes the screenshots through QEMU too. It also checks that the app is missing before the first launch and present after it.
- The VM reads the Nix store of your machine, so the app must not be in it. `record.py` stops if it is. The VM downloads the app to its own disk image, so your store does not change.
- The VM has no GPU, so GTK is set to draw without OpenGL.

## About the current recording

- Recorded on 2026-12-23 at 1120x700, with deferred-apps `2bf0cd8` and nixpkgs `4bd9165a9165`.
- Pinta 3.1.2 came from cache.nixos.org, not from a local cache: 4 store paths, 34 MB to download and 125 MB unpacked. Pinta also needs GTK and other libraries, which the Xfce desktop already had.
- This version is older than v0.4.0: the notification does not show the size and the progress yet.
- The first launch took 13 seconds from Enter to the drawn window, the second one 3 seconds.
- This was the fastest of the recordings made with this script. The slowest, on a machine overloaded with other work, took 80 seconds for the first launch and 25 for the second. The times depend on the connection and the machine.
- `record.py` has changed slightly since: it now drops identical frames to save memory and stops the VM when it is terminated.
- From an empty store, Pinta with all its libraries would be about 286 MB to download.
- The last frame is held for about 2 seconds before the animation repeats.
