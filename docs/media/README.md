# Demo video

`demo.webp` shows deferred-apps in a NixOS VM with an Xfce desktop, in about 52 seconds. `launcher.png` and `notification.png` are frames of the same recording. Everything on the screen happened in one recording and in this order. The camera moves, the captions, the clock and the card at the end were added afterwards.

## Make it again

```bash
docs/media/record.sh
```

The files go to `dist/demo-media`, which git ignores. Copy `demo.webp`, `launcher.png` and `notification.png` from there. `demo.mp4` is the same video as H.264. `cut.json` has the start of every shot.

You need an `x86_64-linux` machine with KVM and internet access. It takes about 4 GB of free memory, up to 2 GB in `/nix` and 1 GB for the output. Other work on the machine makes both launches slower.

| Variable | Default | Meaning |
|----------|---------|---------|
| `DEMO_TAKES` | `3` | How often the demo is recorded. The video uses the take whose first launch took the middle time |
| `DEMO_EDIT_ONLY` | | `1` cuts the existing takes again, for example after a change of a caption |
| `DEMO_DEFERRED_APPS` | this checkout | Path of another deferred-apps checkout |
| `DEMO_NIXPKGS` | revision in `flake.lock` | Path of another nixpkgs |
| `DEMO_JOBS` | `2` | Build jobs, and cores for each job |

Edit `storyboard.toml` to change captions, cuts, zooms or speeds.

## How it works

- `desktop/apps.nix` is the list of apps. `desktop/desktop.nix` is the rest of the configuration.
- `vm.nix` is the VM. It starts with an empty list.
- `record.py` types, moves the mouse and notes when each step happened. `machine.py` starts the VM and records its screen through QEMU.
- `edit.py` makes the video from `storyboard.toml`.
- The VM reads the Nix store of your machine, so the apps in the list must not be in it. `record.py` stops if one is. Downloads go to the disk image of the VM.
- The download speed of the VM is limited to 50 Mbit/s in `desktop/desktop.nix`, so that takes from different places can be compared.

## What was cut or prepared

- Typing: the names from the second to the last play four times as fast.
- Rebuild: the wait is cut out. The result was built before the recording, so the VM only evaluates the configuration and switches to it. Its time is not a measurement.
- Menu: the script restarts the Xfce panel after the rebuild, because Xfce reads new menu entries when the panel starts. You may have to log out and in once on your desktop.
- Download: plays twice as fast from 2.3 seconds after the click until just before the window opens. The clock shows the real seconds.
- Second launch: not cut and not faster.
- Between shots, the drawing was saved and the terminal and the editor were opened and closed. The typing of `deferred-apps status` is cut.
- The window size, the two colours and the brush width of Pinta were set before.

## The sizes

- "8 launchers: 0.7 MB" is what `du` reports for them in the VM, 696,320 bytes.
- "Installed normally: 7.9 GB" is the unpacked size of everything that the eight apps need and that this VM does not have. These are 312 store paths, and the download would be 1.7 GB. It is less on a desktop with more software.
- "38.1 MiB" is the download size of Pinta that Nix reports, or 40 MB. The Xfce desktop already had GTK and other libraries. From an empty store it would be about 304 MB.
- "1012.9 MiB" in the last table is the unpacked size of Pinta with all its libraries.

This prints the number of store paths, their unpacked size and their download size in bytes. Run it in the output directory of `record.sh`. It needs `jq` and does not download the apps.

```bash
nix path-info --recursive --json --json-format 1 --store https://cache.nixos.org \
  $(jq -r '.apps[].path' info) |
  jq -c --rawfile here <(nix-store -qR ./vm) '
    ($here | split("\n") | map({(.): true}) | add) as $here
    | [to_entries[] | select($here[.key] | not) | .value]
    | [length, (map(.narSize) | add), (map(.downloadSize) | add)]'
```

The rebuild also downloads icons and build tools, which the video does not show. See [Measurements](../measurements.md).

## About the current recording

Recorded on 2026-12-24 with code from shortly before v0.4.0 and the nixpkgs pinned in `flake.lock` (`23bf3288d87f`). The video uses take 3 and opens Pinta 3.1.2. Times are from the click to the drawn window. "Load" is the load average of the recording machine, which has 12 threads.

| Take | First launch | Second launch | Load |
|-----:|-------------:|--------------:|-----:|
| 1 | 11.6 s | 7.3 s | 5.6 |
| 2 | 10.0 s | 2.2 s | 4.0 |
| 3 | 10.4 s | 2.0 s | 4.1 |

Without the speed limit, the first launch took between 4 and 44 seconds in other recordings, depending on the connection and the machine.
