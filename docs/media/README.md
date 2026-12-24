# Demo video

`demo.webp` shows deferred-apps in a NixOS VM with an Xfce desktop, in about 52 seconds. `launcher.png` and `notification.png` are frames of the same recording. Everything on the screen happened in one recording, in the order in which it is shown. The camera moves, the captions, the clock and the card at the end were added afterwards.

## Make it again

```bash
docs/media/record.sh
```

The files go to `dist/demo-media`, which git ignores. Look at them, then copy `demo.webp`, `launcher.png` and `notification.png` here. `demo.mp4` is the same video as H.264, for places that do not play WebP. `cut.json` has the start of every shot.

You need an `x86_64-linux` machine with KVM, internet access, about 4 GB of free memory, up to 2 GB of free space in `/nix` and 1 GB where the output goes. Record on an idle machine: other work makes both launches slower.

| Variable | Default | Meaning |
|----------|---------|---------|
| `DEMO_TAKES` | `3` | How often the whole demo is recorded. The video uses the take whose first launch took the middle time |
| `DEMO_EDIT_ONLY` | | Set it to `1` to cut the existing takes again, for example after a change of a caption |
| `DEMO_DEFERRED_APPS` | this checkout | Path of another deferred-apps checkout |
| `DEMO_NIXPKGS` | revision in `flake.lock` | Path of another nixpkgs |
| `DEMO_JOBS` | `2` | Build jobs, and cores for each job |

To change captions, cuts, zooms or speeds, edit `storyboard.toml`.

## How it works

- `desktop/apps.nix` is the list of apps. `desktop/desktop.nix` is the rest of the configuration: a plain Xfce desktop with the icon theme Papirus and the typeface Atkinson Hyperlegible (OFL).
- `vm.nix` is the VM. It starts with an empty list.
- `record.py` types, moves the mouse and notes when each step happened. `machine.py` starts the VM and reads its screen, 2560x1216 pixels, through QEMU. The recording is lossless and keeps the time of every frame.
- `storyboard.toml` has the shots, the captions and the camera. `edit.py` makes the video from it.
- The VM reads the Nix store of your machine, so the apps in the list must not be in it. `record.py` stops if one is. The VM downloads to its own disk image, so your store does not get them.
- What the VM receives comes in at 50 Mbit/s, set in `desktop/desktop.nix`. On a faster line, the download is over before one can read the notification, and takes from different places could not be compared.
- The VM has no GPU, so GTK is set to draw without OpenGL.

## What was cut, shortened or prepared

- **Typing:** the names from the second to the last play four times as fast, marked with "4x faster".
- **Rebuild:** the wait is cut out and marked with "wait cut out". The result was built before the recording, with the same files, so that the VM does not need a compiler and all sources. In the VM, `nixos-rebuild` only evaluates the configuration and switches to it. Do not take its time as a measurement.
- **Menu:** Xfce reads new entries of the menu when its panel starts. The script restarts the panel after the rebuild, between two shots. You may have to log out and in once, depending on the desktop.
- **Connection:** limited to 50 Mbit/s, see above. The full line of the recording machine is faster.
- **Download:** plays twice as fast from 2.3 seconds after the click until just before the window opens, marked with "2x faster". The clock shows the real seconds.
- **Drawing:** saved between two shots, so that Pinta closes without a question.
- **Second launch:** not cut and not faster, from before Pinta is closed until its new window is drawn.
- **Terminal and editor:** opened and closed between the shots. The typing of `deferred-apps status` is cut, in part the first time and completely the second time.
- **Pinta:** the size of its window, its two colours and the width of the brush were set before.

## The sizes

- **"8 launchers: 0.7 MB":** what `du` reports for them in the VM, 696,320 bytes in whole disk blocks.
- **"Installed normally: 7.9 GB":** the unpacked size of everything that the eight apps need and that this VM without them does not have: 312 store paths, 7.93 GB. The download would be 1.7 GB. On a desktop with more software, it is less. The command below measures it.
- **"38.1 MiB":** what Nix reports as the download size of Pinta, also in the notification. That is 40 MB. Pinta also needs GTK and other libraries, which the Xfce desktop already had. From an empty store it would be about 304 MB.
- **1012.9 MiB** in the last table is the unpacked size of Pinta with all these libraries.

This prints the number of store paths, their unpacked size and their download size, in bytes. It asks cache.nixos.org for the sizes and does not download the apps. Run it in the output directory of `record.sh`; it needs `jq`.

```bash
nix path-info --recursive --json --json-format 1 --store https://cache.nixos.org \
  $(jq -r '.apps[].path' info) |
  jq -c --rawfile here <(nix-store -qR ./vm) '
    ($here | split("\n") | map({(.): true}) | add) as $here
    | [to_entries[] | select($here[.key] | not) | .value]
    | [length, (map(.narSize) | add), (map(.downloadSize) | add)]'
```

The rebuild itself also downloads something: icons and build tools. The video does not show this. See [the measurements](../measurements.md).

## About the current recording

- Recorded on 2026-12-24 with the code that becomes v0.4.0 (not released yet) and the nixpkgs pinned in `flake.lock` (`23bf3288d87f`). The video has 1280x720 pixels and 30 frames per second, plays once and stops on the last frame.
- The first launch of Pinta 3.1.2 took 10.4 seconds from the click to the drawn window, the second one 2.0 seconds.
- On Xfce the progress is text only. Other desktops may show a bar as well.

These are the three takes with this setup. "Load" is the load average of the recording machine, which has 12 threads, at the first launch. The video uses take 3, whose first launch took the middle time.

| Take | First launch | Second launch | Load |
|-----:|-------------:|--------------:|-----:|
| 1 | 11.6 s | 7.3 s | 5.6 |
| 2 | 10.0 s | 2.2 s | 4.0 |
| **3** | **10.4 s** | **2.0 s** | **4.1** |

The times depend on the connection and the machine. In trial recordings without the limit, the first launch took 4.0 to 7.1 seconds on a fast line. On another line and a busier machine it took 14.4 to 34.0 seconds. In seven recordings of an earlier version of this video, on 2026-12-23 and also without the limit, it took 12 to 44 seconds, and the second launch 1.3 to 2.8 seconds.
