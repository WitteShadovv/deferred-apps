# Folders that download themselves

**Experimental, NixOS only. Needs v0.4.0.** Tested in virtual machines with tiny packages, not with TeX Live, a desktop, a real suspend or SELinux. The options can still change.

Deferred apps are for things you click. This is for things that other programs read: LaTeX, JDKs, SDKs, language data, offline documentation.

```nix
programs.deferredApps = {
  enable = true;
  paths = {
    texlive = pkgs.texliveFull;
    jdk = pkgs.jdk;
  };
};
```

After the rebuild there are the folders `/deferred/texlive` and `/deferred/jdk`. They show the content of the package, read-only. Nothing is downloaded until a program opens something inside: then it waits, Nix downloads the package, and the program reads on. Use such a folder where a program wants a path, for example `JAVA_HOME=/deferred/jdk/lib/openjdk`. It adds no command and no menu entry.

## When not to use this

A waiting program cannot tell you that it is waiting. So do not use it

- **for anything a graphical program reads at its start or in a file dialog.** Its window freezes until the download is done.
- **in `PATH`.** Each command that the shell does not find in the directories before it starts the download, also a typing error.
- **for what a system service or the boot needs**, or what must work offline. Install that normally.
- **if a backup, search or indexing program goes through the whole disk** and you cannot [exclude the folder](#what-starts-a-download).
- **for something with a launcher or a command of its own.** A normal deferred app shows the size, the progress and the reason of a failure; this does not.
- **for something you use every week.** Install it.

## What you see

**During the download: nothing.** The program hangs, for as long as the download takes. In our test, `cat`, `ls`, Python, Vim, Java and Make waited three minutes and then went on as usual. We did not try LaTeX or a graphical program. Ctrl+C ends a waiting terminal program; the download goes on.

There is no notification, no progress and no message in the terminal. The program that reads knows nothing about the download, and the service that downloads does not know who is reading. If something hangs, ask [`deferred-apps status`](cli.md), which lists the folders and says "downloading", or ask systemd, also as an ordinary user:

```console
$ systemctl status deferred-path-texlive
     Active: activating (start) since ...; 8s ago
```

"activating" means that it is downloading. As administrator, you can follow it with `journalctl -fu 'deferred-path-*'`. To avoid the surprise, start the download yourself at a good moment with `ls /deferred/texlive/`.

**After a failure**, for example offline, the program gets the error `No such device` (`ENODEV`). `test -e` says that the file does not exist. The journal of the service has the reason. Without a network, this took about a second. If the network drops all packets, it took 76 seconds, because Nix tries several times. A connection that breaks down during the download can take much longer; `pathSettings.timeout` is the limit.

**Trying again works at once and without root**: the next access starts a new download. Nix keeps the store paths that were complete, so a large package made of many paths goes on where it stopped. A failed download stays in `systemctl --failed` until the next one works.

**Sleep:** Linux cannot suspend a computer while a program waits for such a folder. So downloads are stopped before it sleeps, the waiting programs get the error above, and no new download starts until the computer wakes up. The next access after waking up goes on with the download.

Users who may not use the Nix daemon (`nix.settings.allowed-users`) can read the folders too. This also means that every local user and service can start the downloads you listed, but no others.

## What starts a download

Anything that opens the folder itself or goes through it:

| Starts it | Does not |
|---|---|
| `ls /deferred/texlive`, `cd /deferred/texlive` | `ls -l /deferred`, `echo /deferred/*/` |
| `find /`, `find /deferred`, `du /deferred` | `find / -xdev`, `du -x /` |
| `tar` and `borg`, **even with `--one-file-system`** | `rsync -x` |
| `df -a`, `df /deferred/texlive` | `df`, `mount`, `findmnt` |
| `updatedb` without the setting below | `updatedb` as this module sets it up |

- **Backups:** exclude the whole parent folder by name, for example `borg create -e /deferred ...` or `tar --exclude=/deferred ...`. We tested these two. Do the same in other programs, also if they have an option to stay in one file system: `tar` and `borg` open a folder before they notice that it is another one.
- **`locate`:** the module adds `/deferred` to `services.locate.prunePaths`. If you set that list yourself, add it there; the rebuild warns if it is missing.
- **File managers:** one that shows how many files a folder has, or a preview, can start all downloads when you open `/deferred`. We did not test any.

**While a folder is being downloaded, looking at it from outside hangs too**: `ls -l /deferred`, `stat /deferred/texlive` and `find / -xdev` wait until the download is done. The kernel does that, and we cannot change it. Plain `ls /deferred`, `df`, the other folders, and programs that exclude `/deferred` are not affected.

A container or sandbox can show `Too many levels of symbolic links` instead of starting the download, if its mounts are cut off from the system's (`private`). Open the folder outside first. Bubblewrap and the sandbox options of systemd services worked.

## Updates and changes

- **Update:** the switch downloads nothing. If nobody uses the folder, the next access downloads the new version, **and waits for it again**, also right after an update that changed only a little. The journal names the version.
- **Update while a program has files open or works in the folder:** the folder keeps showing the old version, to everybody, until it was unused for `idleTimeout`. No program that reads it is told. `deferred-apps status` says "update waiting", and `journalctl -u deferred-paths-refresh` says it, too. A switch during a download lets it finish and then gets the new version.
- **Removed from the configuration, or switched off:** the folder is empty at once. Programs that have files open can go on reading those, but garbage collection no longer spares them. The empty directories stay; remove them with `rmdir /deferred/* /deferred`. If you used `gcRoot`, also delete `/var/lib/deferred-apps-paths`.

## Garbage collection

A folder that is mounted is safe. After one hour without use (`pathSettings.idleTimeout`) it is unmounted, and from then on garbage collection may delete the content. If it does not run, the next access finds everything still there, needs no network and takes less than a second.

We chose this, and not to keep everything forever, because deferred apps work the same way: what you do not use can go. With automatic garbage collection, that can mean downloading TeX Live (2.5 GiB) again after each run. Then set `pathSettings.gcRoot = true`: downloaded folders stay until you update or remove them.

## Unfree packages, and packages no cache has

cache.nixos.org does not have unfree packages. v0.4.0 therefore refuses them at the rebuild. The next version, not released yet, keeps their build recipes, and builds the folder when it is first read. It only refuses them with `keepDrv = false`. For other packages Nix cannot know this in advance. Packages that you changed, and environments such as `texlive.withPackages (...)` or `python3.withPackages (...)`, are usually in no cache: reading the folder then fails.

`pathSettings.keepDrv = true` is the way out for all of them. The system then keeps the build recipes, and a folder that no cache has is built when it is first read. The reading program waits for the build too.

## Options

All under `programs.deferredApps`, all need v0.4.0:

| Option | Default | Description |
|---|---|---|
| `paths.<name>` | none | Package to show as the folder `<name>`. For one output, name it: `pkgs.sqlite.doc` |
| `pathSettings.parent` | `"/deferred"` | Directory that holds the folders |
| `pathSettings.timeout` | `14400` (4 hours) | Seconds until a download is given up and the waiting programs get an error. Enough for TeX Live (`texliveFull`, about 2.5 GiB to download) at 2 Mbit/s |
| `pathSettings.idleTimeout` | `3600` (1 hour) | Seconds without use until a folder is unmounted; `0` for never |
| `pathSettings.gcRoot` | the global `gcRoot` | Protect folders that are not in use from garbage collection |
| `pathSettings.keepDrv` | the global `keepDrv` | Keep the build recipes, and build what no cache has |

There is no Home Manager version, because mounting needs root.

## How it works

Each folder is a systemd automount. On the first access, the kernel holds the program and systemd starts `deferred-path-<name>.service`. This asks the Nix daemon for the exact store path from your configuration, as its own unprivileged user (`deferred-apps-paths`, which is added to the users that may connect to the daemon). It cannot be given another path. Then systemd shows the store path in the folder, with a read-only bind mount. Your system only holds the store path as text, so the package is not part of it, and [the same limits](limits.md#disk-and-evaluation) apply as for apps.

All folders share this one user, and root shows whatever the link of that user points to. So somebody who took over the user could show other content in the folders.
