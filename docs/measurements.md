# Measurements

Measured in December 2026 on x86_64-linux with nixpkgs revision `23bf3288d87fd6d46b0f2ef6e7050b770839f5d6` from `nixos-unstable`. MB is 10^6 bytes. Other revisions give other numbers.

## Apps

What a normal install costs. "Empty store" is the whole closure. The desktop columns leave out what these packages already contain:

- GNOME: `gnome-shell`, `nautilus`, `gnome-control-center`, `firefox`
- KDE: `plasma-desktop`, `dolphin`, `firefox`

A full desktop contains more, so the saving there can be smaller.

| App | Empty store: unpacked / download | Next to GNOME | Next to KDE |
|---|--:|--:|--:|
| Blender 5.3.1 | 4,459 / 994 MB | 3,437 / 709 MB | 3,427 / 707 MB |
| OBS Studio 33.0.3 | 2,298 / 549 MB | 1,286 / 292 MB | 970 / 241 MB |
| GIMP 3.2.8 | 1,210 / 306 MB | 472 / 107 MB | 513 / 122 MB |
| LibreOffice 26.8.3.1 | 2,847 / 640 MB | 1,808 / 352 MB | 1,807 / 352 MB |
| ripgrep 16.0.0 | 58 / 14 MB | 7 / 2 MB | 7 / 2 MB |
| Blender, OBS Studio and GIMP together | 6,359 / 1,442 MB | 4,975 / 1,069 MB | 4,694 / 1,033 MB |

The apps share dependencies, so the last row is less than the sum.

This prints the unpacked and the download size in bytes. It only reads the metadata of the cache. Leave out `--json-format 1` if your Nix does not know it.

```bash
nix path-info --store https://cache.nixos.org -r --json --json-format 1 \
  "$(nix eval --raw github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6#blender.outPath)" |
  jq 'map(.narSize), map(.downloadSize) | add'
```

For the desktop columns, first remove the paths in the closure of the desktop packages.

Unfree packages are not in that cache. The vendor files alone are 151 MB for Spotify 1.2.95 and 94 MB for Discord 1.0.173.

## A deferred rebuild

What Nix downloads to build the launchers for Blender, OBS Studio and GIMP with v0.5.0, and `libnotify`:

| | Unpacked / download | Without icons |
|---|--:|--:|
| Empty store | 253 / 54 MB | 114 / 24 MB |
| Next to GNOME | 160 / 32 MB | 20 / 2 MB |
| Next to KDE | 160 / 32 MB | 20 / 2 MB |

The source of the Papirus icons is 140 MB unpacked and 30 MB to download. The rest is build tools and `libnotify`. GIMP alone needs the same paths. "Without icons" is for `iconTheme.resolve = false` or a list with only `cliPackages`.

The [`deferred-apps` command](cli.md) needs another 111 / 26 MB to build on an empty store.

The list of paths comes from `nix-store --realise --dry-run --store <empty directory>`, with the sizes added up as above.

What opening all three apps downloads after that:

| | Later | Rebuild and later |
|---|--:|--:|
| Empty store | 1,421 MB | 1,476 MB |
| Next to GNOME | 1,069 MB | 1,102 MB |
| Next to KDE | 1,033 MB | 1,065 MB |

These numbers are calculated from the same metadata.

Garbage collection can remove the build tools and icons after the rebuild. The next rebuild that changes a launcher then downloads them again.

## Launcher size

| Launcher | Size |
|---|--:|
| Spotify | 52,208 B |
| Blender | 53,672 B |
| OBS Studio | 54,416 B |
| Discord | 55,712 B |
| GIMP | 60,600 B |
| Spotify through `apps` | 51,104 B |
| OBS Studio through `apps` | 53,416 B |
| ripgrep through `cliPackages` | 49,544 B |
| ripgrep through `cliApps` | 48,576 B |

This is the NAR size from `nix path-info -s` with v0.5.0. A launcher has no runtime dependencies in the store. Unfree packages are the exception, because [`keepDrv`](options.md#packages-that-no-cache-has) keeps their build recipes. That adds 12.5 MB for Discord and 12.8 MB for Spotify.

## Icon theme

What `iconTheme.enable = true` adds, together with `libnotify`:

| | Unpacked | Download |
|---|--:|--:|
| Empty store | 1,036 MB | 223 MB |
| Next to GNOME | 424 MB | 64 MB |
| Next to KDE | 299 MB | 42 MB |

Papirus itself is 149 MB unpacked and 23 MB to download. The rest is its dependencies.

## Launch time

Starting `hello` from `packages` when it is already downloaded. This was three series of 500 launches each on a laptop with an Intel Core i7-9750H and a load average of 6 to 7:

| | Fastest | Median |
|---|--:|--:|
| with the v0.5.0 launcher | 5.3 ms | 7.3 ms |
| without a launcher | 1.7 ms | 2.5 ms |

The launcher adds about 5 ms. The first launch after a login takes longer because it asks Nix. So does every launch with `keepFor` or `updates = "background"`.

Through `apps`, later launches of `hello` took 0.10 to 0.50 s and two first launches took 1.73 s and 3.94 s. This was measured with v0.4.0 and a local copy of nixpkgs as `flakeRef`.

The [demo recordings](media/README.md#about-the-current-recording) show a first launch with a real download. It took 10.0 to 11.6 seconds for 40 MB at 50 Mbit/s.

## Compressed copies

The archives that [`keepCompressed`](options.md#compressed-copies) keeps, on a laptop with an NVMe disk, an Intel Core i7-9750H and ext4. The sizes leave out what the system already contained, which was a desktop and many apps.

| App | Archives | Unpacked | Unpacking, 3 runs |
|---|--:|--:|--:|
| GIMP 3.2.8, 27 store paths | 99 MB | 438 MB | 2.8 to 2.9 s |
| LibreOffice 26.8.3.1, 52 store paths | 350 MB | 1,804 MB | 16.0 to 21.8 s |

`nix-store --realise` unpacked the archives into an empty store with the signature check on. The page cache was cleared before each run, and the load average was 7 to 8 on 12 threads. At a load of 13 to 18, GIMP took 6 to 12 s and LibreOffice 39 s.

btrfs with zstd level 3 would store the unpacked files in about 174 MB for GIMP and 617 MB for LibreOffice. This is an estimate from compressing the contents in pieces of 128 KiB.

## flatnix recipe mode

[Recipe mode](flatnix.md#recipe-mode) with VLC 3.0.24 and the revisions in `tests/flatnix/flake.lock`:

- The recipe with everything it needs takes 289 MiB unpacked, without VLC. Python is 138 MiB of that.
- Asking Nix for an existing sandbox wrapper took 0.04 to 0.07 s in three runs.
- `vlc --version` took 1.8 s the first time, with VLC downloaded and the wrapper not built. After that it took 0.23 to 0.24 s.

## Evaluation

Thunks created while evaluating a minimal NixOS system. This count does not depend on the load of the machine. The five apps are Spotify, Discord, OBS Studio, Blender and GIMP.

| | Thunks |
|---|--:|
| No apps | 5,253,139 |
| Five apps installed normally | 5,748,401 |
| The same five deferred with v0.5.0 | 5,759,252 |

```bash
NIX_SHOW_STATS=1 nix-instantiate --eval \
  -E '(import <nixpkgs/nixos> { configuration = ./test.nix; }).config.system.build.toplevel.drvPath'
```

`test.nix` holds a root file system, `boot.loader.grub.enable = false`, `system.stateVersion`, `nixpkgs.config.allowUnfree = true` and the apps. Read `nrThunks` in the output. Small differences in `test.nix` shift all three counts by a few hundred.
