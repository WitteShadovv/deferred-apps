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

- Recorded on 2026-12-23 at 1120x700, with the code that becomes v0.4.0 and the nixpkgs pinned in `flake.lock` (`23bf3288d87f`).
- Pinta 3.1.2 came from cache.nixos.org, not from a local cache: 40 MB (38.1 MiB) to download. Pinta also needs GTK and other libraries, which the Xfce desktop already had.
- The first launch took 12 seconds from Enter to the drawn window, the second one 1.3 seconds.
- This was the fastest of seven recordings. Their first launches took 12 to 44 seconds and the second ones 1.3 to 2.8 seconds. The times depend on the connection and the machine. A recording of an older version on an overloaded machine took 80 and 25 seconds.
- `notification.png` is a frame of `demo.mp4`, 9.5 seconds after its start. The script saves an earlier moment, before the notification shows the progress.
- On Xfce the progress is text only. Other desktops may show a bar as well.
- From an empty store, Pinta with all its libraries would be about 304 MB to download.
- The animation plays once and stops on the last frame.
