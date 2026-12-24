# Measurements

Measured on 2026-12-23 on x86_64-linux with nixpkgs revision `23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`, a commit of 2026-12-16 and the head of `nixos-unstable` on the day we measured. MB is 10^6 bytes. Other revisions give other numbers.

"v0.4.0" means the development branch on that day, shortly before the release.

## Apps

What installing the app normally costs. "Empty store" is the whole closure. "Next to GNOME" and "Next to KDE" leave out the store paths that these package sets already contain:

- GNOME: `gnome-shell`, `nautilus`, `gnome-control-center`, `firefox`
- KDE: `plasma-desktop`, `dolphin`, `firefox`

These sets stand in for a desktop. A full installation contains more, so the real saving there can be smaller.

| App | Empty store: unpacked / download | Next to GNOME | Next to KDE |
|---|--:|--:|--:|
| Blender 5.3.1 | 4,459 / 994 MB | 3,437 / 709 MB | 3,427 / 707 MB |
| OBS Studio 33.0.3 | 2,298 / 549 MB | 1,286 / 292 MB | 970 / 241 MB |
| GIMP 3.2.8 | 1,210 / 306 MB | 472 / 107 MB | 513 / 122 MB |
| LibreOffice 26.8.3.1 | 2,847 / 640 MB | 1,808 / 352 MB | 1,807 / 352 MB |
| ripgrep 16.0.0 | 58 / 14 MB | 7 / 2 MB | 7 / 2 MB |
| Blender, OBS Studio and GIMP together | 6,359 / 1,442 MB | 4,975 / 1,069 MB | 4,694 / 1,033 MB |

The last row is less than the sum because the apps share dependencies.

```bash
# No app is downloaded; this only reads the cache's metadata.
nix path-info --store https://cache.nixos.org -r --json --json-format 1 \
  "$(nix eval --raw github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6#blender.outPath)" |
  jq 'map(.narSize), map(.downloadSize) | add'
```

This prints the unpacked and the download size in bytes. If your Nix version does not know `--json-format`, leave that option out. For the desktop columns, first remove the paths in the desktop set's closure.

Unfree packages are not in that cache. The vendor files alone are 151 MB for Spotify 1.2.95 and 94 MB for Discord 1.0.173.

Numbers move with nixpkgs. With the revision of 2026-04-14 (OBS Studio 32.1.1), OBS Studio was 754 MB to download on an empty store, not 549 MB.

## A deferred rebuild

What Nix downloads to build the wrappers for Blender, OBS Studio and GIMP, plus `libnotify`, which the modules always add:

| | v0.3.0: unpacked / download | v0.4.0: unpacked / download |
|---|--:|--:|
| Empty store | 1,060 / 226 MB | 253 / 54 MB |
| Next to GNOME | 444 / 67 MB | 160 / 32 MB |
| Next to KDE | 319 / 44 MB | 160 / 32 MB |

v0.3.0 needs the Papirus package with its dependencies. v0.4.0 takes the icons from the source of Papirus, 140 MB unpacked and 30 MB to download; the rest is build tools and `libnotify`. A wrapper for GIMP alone needs the same paths. With `iconTheme.resolve = false`, or with only `cliPackages`, v0.4.0 needs 114 / 24 MB on an empty store and 20 / 3 MB next to GNOME or KDE.

This does not include the theme itself, which v0.3.0 also [installs by default](#icon-theme), or the `deferred-apps` command (111 / 26 MB to build on an empty store).

We took the list of paths from `nix-store --realise --dry-run --store <empty directory>` and added up the sizes as above. Nothing was built from it.

What opening all three apps downloads after that:

| | v0.3.0: later | v0.3.0: rebuild and later | v0.4.0: later | v0.4.0: rebuild and later |
|---|--:|--:|--:|--:|
| Empty store | 1,269 MB | 1,496 MB | 1,421 MB | 1,476 MB |
| Next to GNOME | 1,046 MB | 1,113 MB | 1,069 MB | 1,102 MB |
| Next to KDE | 1,032 MB | 1,077 MB | 1,033 MB | 1,065 MB |

These are calculated from the same metadata, not observed launches. "Later" can be less than a normal install, because the rebuild already downloaded some paths the apps need. If garbage collection removes those in between, it can be as much as the normal install.

These paths are only needed while building. Afterwards garbage collection can remove them, and the next rebuild that changes a wrapper downloads them again.

## Wrappers

| Wrapper | v0.3.0 | v0.4.0 |
|---|--:|--:|
| Spotify | 6,392 B | 49,840 B |
| Blender | 7,952 B | 51,312 B |
| OBS Studio | 8,664 B | 52,048 B |
| Discord | 9,696 B | 53,352 B |
| GIMP | 14,896 B | 58,232 B |
| Spotify through `apps` | 5,000 B | 50,896 B |
| OBS Studio through `apps` | 7,304 B | 53,208 B |
| ripgrep through `cliPackages` | | 47,176 B |
| ripgrep through `cliApps` | | 48,368 B |

v0.4.0 is larger because each wrapper contains the code for progress, error messages and download rules. The option [`keepDrv`](options.md#packages-that-no-cache-has) adds more.

This is the NAR size, which here equals the closure size: a wrapper has no runtime dependencies in the store. Most of the difference between apps is the icon. Files occupy whole disk blocks, so the space used on disk is somewhat larger. Repeat it with `nix path-info -sS <wrapper>`.

## Icon theme

What `iconTheme.enable = true`, together with `libnotify`, adds. This is the default in v0.3.0, but not in v0.4.0:

| | Unpacked | Download |
|---|--:|--:|
| Empty store | 1,036 MB | 223 MB |
| Next to GNOME | 424 MB | 64 MB |
| Next to KDE | 299 MB | 42 MB |

Papirus itself is 149 MB unpacked and 23 MB to download. The rest is its dependencies. `libnotify`, which the module always adds, is 83 MB unpacked and 19 MB to download on an empty store.

With `iconTheme.enable = false`, [building desktop wrappers](#a-deferred-rebuild) still needs the theme or its source, because the icons are copied from it.

## Launch time

The package was already in the store and the machine was very busy with other work, so treat these as rough:

| `packages`: `hello` | Fastest | Median |
|---|--:|--:|
| v0.4.0 wrapper | 13.1 ms | 22.8 ms |
| v0.3.0 wrapper | 8.3 ms | 14.3 ms |
| without a wrapper | 2.8 ms | 5.1 ms |

We started the three in turn, 500 to 620 times each, in three series. The table has the fastest launch of all and the middle one of the three medians. So a v0.4.0 wrapper added about 10 to 20 ms, a v0.3.0 one about 5 to 10 ms.

After v0.4.0, a launcher starts an app from `packages` right away if there is nothing else to do. We measured that on 2026-12-24 on a laptop with an Intel Core i7-9750H and a load average of 6 to 7, in three series of 500 launches each:

| `packages`: `hello` | Fastest | Median |
|---|--:|--:|
| v0.4.0 wrapper | 14.4 ms | 19.1 ms |
| wrapper after v0.4.0 | 5.3 ms | 7.3 ms |
| without a wrapper | 1.7 ms | 2.5 ms |

So the new wrapper added about 5 ms, most of it to start bash, and the v0.4.0 one about 17 ms. This is not the first launch of a session, which asks Nix. It also does not apply with `keepFor` or `updates = "background"`.

| `apps`: `hello` | v0.3.0 | v0.4.0 |
|---|--:|--:|
| First launch, two single runs | 0.96 s and 4.65 s | 1.73 s and 3.94 s |
| Later launches | 0.11 to 0.99 s | 0.10 to 0.50 s |

The two versions were measured at different times, so the difference between them may be due to the load. The `apps` test used a local copy of nixpkgs as `flakeRef`, so it does not include looking up a flake over the network.

The [demo recordings](media/README.md#about-the-current-recording) are the only first launches with a real download that we have timed, for 40 MB in a virtual machine: 10.0 to 11.6 seconds in three recordings limited to 50 Mbit/s, and 12 to 44 seconds in seven earlier ones without a limit.

## Compressed copies

The archives that [`keepCompressed`](options.md#compressed-copies) (v0.4.0, experimental) keeps, measured on 2026-12-24 on a laptop with an NVMe disk, an Intel Core i7-9750H and ext4. The system already contained a desktop and many apps. What it contains is left out in all columns; on a smaller system, everything here is more.

| App | Archives | Unpacked | Unpacking, 3 runs |
|---|--:|--:|--:|
| GIMP 3.2.8, 27 store paths | 99 MB | 438 MB | 2.8 to 2.9 s |
| LibreOffice 26.8.3.1, 52 store paths | 350 MB | 1,804 MB | 16.0 to 21.8 s |

The script of the service fetched the archives from cache.nixos.org. `nix-store --realise` then unpacked them into an empty store in another directory, with the signature check on, and with the archives dropped from the page cache before each run. Other programs were running (load average 7 to 8 on 12 threads). While more was running (load average 13 to 18), GIMP took 6 to 12 s and LibreOffice 39 s. We did not measure the launch of a real app.

btrfs with zstd (level 3) would store the same unpacked files in about 174 MB for GIMP and 617 MB for LibreOffice. This is an estimate: we compressed the contents in pieces of 128 KiB, as btrfs does, and rounded up to 4 KiB.

## flatnix recipe mode

[Recipe mode](flatnix.md#recipe-mode-experimental) with VLC 3.0.24, and the flatnix and nixpkgs revisions in `tests/flatnix/flake.lock`:

- The recipe with everything it needs takes 289 MiB unpacked, 138 MiB of that for Python itself. This does not include VLC. Read with `nix path-info -rsSh`.
- When the sandbox wrapper exists, asking Nix for it (`nix-build` on the recipe) took 0.04 to 0.07 s in three runs.
- `vlc --version` through the launcher took 1.8 s the first time, with VLC downloaded but the wrapper not built, and 0.23 to 0.24 s after that. No window was opened.

## Evaluation

Thunks created while evaluating a minimal NixOS system, a count that does not depend on machine load. The five apps are Spotify, Discord, OBS Studio, Blender and GIMP:

| | Thunks |
|---|--:|
| No apps | 5,253,104 |
| Five apps installed normally | 5,748,338 |
| The same five deferred, v0.4.0 | 5,754,413 |

```bash
NIX_SHOW_STATS=1 nix-instantiate --eval \
  -E '(import <nixpkgs/nixos> { configuration = ./test.nix; }).config.system.build.toplevel.drvPath'
```

`test.nix` holds a root file system, `boot.loader.grub.enable = false`, `system.stateVersion`, `nixpkgs.config.allowUnfree = true`, and the apps in `environment.systemPackages` or `programs.deferredApps.packages`. Read `nrThunks` in the output. Small differences in `test.nix` shift all three counts by a few hundred.
