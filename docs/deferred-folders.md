# Folders that download themselves

This is for things that other programs read, such as LaTeX, JDKs, SDKs or offline documentation. It works on NixOS only.

```nix
programs.deferredApps = {
  enable = true;
  paths = {
    texlive = pkgs.texliveFull;
    jdk = pkgs.jdk;
  };
};
```

After the rebuild you have the read-only folders `/deferred/texlive` and `/deferred/jdk`. When a program first opens something in a folder, Nix downloads the package and the program waits. Then it reads on as usual.

Use the folder where a program wants a path, for example `JAVA_HOME=/deferred/jdk/lib/openjdk`. You get no command and no menu entry.

## When not to use this

A waiting program shows no message and looks frozen. Don't use this for:

- things a graphical program reads at its start or in a file dialog
- directories in `PATH`, because every mistyped command would start the download
- things that system services, the boot or offline work need
- apps with a menu entry or command, which work better as normal deferred apps
- things you use every week

## What you see

There is no notification. Run [`deferred-apps status`](cli.md) to see if a folder is downloading, or ask systemd:

```console
$ systemctl status deferred-path-texlive
     Active: activating (start) since ...; 8s ago
```

You can start the download yourself with `ls /deferred/texlive/`. Ctrl+C stops a waiting terminal program but not the download.

If the download fails, the program gets the error `No such device`. The reason is in `journalctl -u deferred-path-texlive`. The next access tries again and keeps what was already downloaded.

Linux cannot sleep while a program waits for a folder. Downloads are stopped before sleep and the waiting programs get the same error.

Every local user can read the folders and start these downloads, even without access to Nix.

## What starts a download

| Starts it | Does not |
|---|---|
| `ls /deferred/texlive`, `cd /deferred/texlive` | `ls -l /deferred`, `echo /deferred/*/` |
| `find /`, `find /deferred`, `du /deferred` | `find / -xdev`, `du -x /` |
| `tar` and `borg`, even with `--one-file-system` | `rsync -x` |
| `df -a`, `df /deferred/texlive` | `df`, `mount`, `findmnt` |

Exclude `/deferred` in your backup and search programs, for example with `borg create -e /deferred ...` or `tar --exclude=/deferred ...`. A file manager that shows previews or counts files can also start downloads.

The module adds `/deferred` to `services.locate.prunePaths`. If you set that list yourself, add it there.

During a download, commands that look at the folder from outside wait too. Examples are `ls -l /deferred` and `find / -xdev`.

In a container or sandbox with private mounts you may see `Too many levels of symbolic links`. Open the folder outside first.

## Updates and changes

A rebuild does not download updates. The next access downloads the new version and waits for it.

If a program is using the folder during the rebuild, it keeps showing the old version until it was unused for `idleTimeout`. `deferred-apps status` then says "update waiting".

If you remove a folder from the configuration, its empty directory stays. Delete it with `rmdir`. If you used `gcRoot`, also delete `/var/lib/deferred-apps-paths` once you have removed all folders.

## Garbage collection

A folder is unmounted after one hour without use. Garbage collection can then delete its content and the next access downloads it again. For a large package like TeX Live you may want to keep it:

```nix
programs.deferredApps.pathSettings.gcRoot = true;
```

## Unfree packages, and packages no cache has

Unfree packages are built when the folder is first read. The program waits for the build too. With `keepDrv = false` the rebuild refuses them.

Packages you changed and environments like `texlive.withPackages (...)` or `python3.withPackages (...)` are usually in no cache either. Reading the folder fails unless you set:

```nix
programs.deferredApps.pathSettings.keepDrv = true;
```

## Options

All of them are under `programs.deferredApps`:

| Option | Type | Default | Description |
|---|---|---|---|
| `paths.<name>` | package | | Package to show as the folder `<name>`. For another output, name it like `pkgs.sqlite.doc` |
| `pathSettings.parent` | str | `"/deferred"` | Directory that holds the folders |
| `pathSettings.timeout` | int | `14400` | Seconds until a download is given up |
| `pathSettings.idleTimeout` | int | `3600` | Seconds without use until a folder is unmounted. `0` means never |
| `pathSettings.gcRoot` | bool | the global `gcRoot` | Protect unused folders from garbage collection |
| `pathSettings.keepDrv` | bool or `"unfree"` | the global `keepDrv` | Keep the build recipes of all, no or only unfree packages |

Packages that are a single file do not work.

## How it works

Each folder is a systemd automount. The first access starts `deferred-path-<name>.service`, which asks the Nix daemon for the store path from your configuration. It runs as the user `deferred-apps-paths`. Then systemd mounts the store path read-only in the folder.
