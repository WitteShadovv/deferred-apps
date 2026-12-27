# Changelog

What changed for users, newest release first. Changes since the last release
are in [changelog.d](changelog.d/).

## v0.8.0 - 2026-12-27

### Upgrading

- `apps`, `cliApps` and `extraApps` refuse the name of a package set such as
  `kdePackages`. So far you got a launcher that could not start anything. If your
  configuration has such an entry, the build stops and names it. Remove it, or use a
  package of the set such as `kdePackages.kate`.

### Changed

- App search: if your nixpkgs has a new version of an app and the disk is full or the Nix
  daemon does not run, the version that you have accepted starts. So far this only worked
  without a network. With flatnix the daemon has to run.

### Fixed

- fish no longer completes `deferred-apps search`, `run` and `open` with the names of other commands.
- Home Manager builds if you have a `notify-send` of your own or another version of `libnotify`.
  It stopped with "two given paths contain a conflicting subpath".
- `deferred-apps savings` works in a home directory that was copied from another computer.
  Before, a link of Home Manager to a generation that is not there stopped it.
- App search: the arrow keys go on from the apps "On This Computer" to "All Apps".
- App search: `search`, `run` and `open` say when they cannot write their output to a full
  disk. Before, they printed a Python traceback.
- App search: `deferred-apps search --limit 0` no longer says that no app was found.
- App search: more common words find the right apps, such as `zeichenprogramm`,
  `pdf bearbeiten`, `private browser`, `acrobat` and `7zip`.
- App search: a word that only begins like another app no longer finds that app.
  `wireguard` found the messenger Wire, and `powershell` found a video editor.
- App search: screen readers now also read the purpose and the size of an app in the list.
  Before, they only read its name.
- App search: the arrow keys and Enter work after you select an app in the list with the
  keyboard and then type on.
- App search: a word that no app has no longer changes the results for the other words.
  `zen browser` and `schneller browser` showed a database editor first.
- `deferred-apps search --help` shows that `--json` can be left out.

## v0.7.1 - 2026-12-27

### Fixed

- `deferred-apps clean --stale` keeps an app that has `gcRoot` in NixOS and not in Home
  Manager, or the other way round.
- If `SHELLOPTS` is exported, apps that are shell scripts no longer get the strict options
  of the launcher. They could fail with "unbound variable".
- With `flatnix.enable`, a launcher that downloads an app again also adds its garbage
  collection root again. Before, every garbage collection could remove the app if Nix had
  forgotten the root.
- A full disk no longer makes `keepFor` forget which apps it looks after. Before, the time
  of every app started again.
- If a download fails on a full disk, the launcher now also gives the reason if Nix printed
  a lot of errors. Before, it ended without a notification.
- With `updates = "background"`, a launch on a full disk no longer leaves an empty file
  in `~/.local/state/deferred-apps/updates`.
- Home Manager builds again with `programs.fish.enable` if a deferred app opens files. This
  was broken in v0.7.0.
- If NixOS has `search.openUnknownFiles`, the launchers from Home Manager no longer open files
  that an installed app opens.
- App search: an app that you have used before also starts if the connection breaks
  off while a newer version is looked up. So far it only started without any network.
- App search: if a binary cache is down for a moment, the window says that the download was
  interrupted and lets you try again. Before, it said that the app has to be built on your
  computer.
- App search: `search`, `run` and `open` give the right exit status if their output is
  closed, as with `>&-`.
- App search: apps keep your language settings. Without a locale that Nix finds, they got
  `LC_CTYPE=C.UTF-8`.
- App search: the window for files that no app opens comes faster if you open many files
  at once.
- App search: `nohup deferred-apps run` and `nohup deferred-apps open` keep the download
  and the app when the terminal closes.
- App search: `deferred-apps run` and `deferred-apps open` no longer suggest an unrelated
  app for a name without letters.

### Security

- App search: a link in place of a lock file or a temporary file in
  `~/.local/state/deferred-apps/get` no longer leads to a write in another file. An app
  with access to this directory could overwrite files that its sandbox does not let it change.

## v0.7.0 - 2026-12-26

### Added

- `programs.deferredApps.search.enable` lets you search for apps in GNOME, KRunner and
  Noctalia and start them without a rebuild. A window shows the app and asks before
  the first download. The `deferred-apps` command gets `search`, `run` and `open` for this.
  With flatnix the apps start in its sandbox.
- `programs.deferredApps.search.openUnknownFiles` suggests apps for files that no app on your
  computer opens. The app you pick is downloaded and opens the file.
- `deferred-apps open --file FILE` shows these apps, and `deferred-apps run APP --file FILE`
  opens a file with an app.

### Changed

- Launchers show the real name, category and search words of more than 2,200 apps, such as VLC,
  GIMP and Blender. Terminal programs such as htop open in a terminal.
- Launchers of more than 600 apps are also listed under "Open with". They open a file by themselves only if
  no installed app names its type. Set `mimeTypes = [ ]` for an app to turn that off.

## v0.6.2 - 2026-12-26

### Fixed

- A system with [nixos-selinux](https://github.com/WitteShadovv/nixos-selinux) now builds if an
  unfree app is in `packages` or `paths`. It stopped with "path ... is not valid".
- `nixos-rebuild build-vm` works with unfree apps, too.

## v0.6.1 - 2026-12-26

### Fixed

- `deferred-apps rescue` works again for configurations that do not use the Deferred Apps module.
  It stopped with a missing file.

## v0.6.0 - 2026-12-25

### Added

- With `flatnix.ask` a launcher asks at the first launch if the app should run in
  flatnix's sandbox. `true` is for all apps, a list of names only for some.
- `deferred-apps sandbox NAME` shows or changes the answer.

### Fixed

- The progress in the notification goes on if the clock is set back during a download.
- If the copy of an app in the binary cache is damaged, `keepCompressed` no longer
  downloads it again at every request for a check. It waits a day first.
- A content-addressed package is now refused with a clear error. Its launcher could never
  start the app, because Nix only knows the store path after the build.
- If the NixOS and the Home Manager module have the same app, the longer `keepFor` counts.
  `gcRoot = true` in one of them keeps the app.
- An app also gets the variable `POSIXLY_CORRECT` if your session sets it.
- Cancel in the download question of zenity always means no. Before, the app was
  downloaded if your session set a variable such as `ZENITY_CANCEL` or `DIALOG_CANCEL`
  to 0.

## v0.5.1 - 2026-12-25

### Fixed

- On GNOME, a second click during a download shows the notification with the Stop
  button right away. Before, it was only in the notification list.
- The notification says that a download stands still, also if you clicked the app again
  shortly before.
- Packages with a combined license count as unfree if one part is, for example
  VeraCrypt. Their build recipes are kept, and `apps` asks for `allowUnfree`.
- `deferred-apps fetch`, `clean`, `stop` and `rescue` exit with status 1 if the program
  that reads their output ends before the work is done. Before, the status was 0.
- `deferred-apps` works without an input, output or error stream. It says when it cannot
  write its output to a full disk.
- Without the variable `USER`, `deferred-apps` finds the apps in the profile of your user.
  Before, `clean --stale` could remove their links.
- The weekly check of `keepCompressed` no longer deletes good copies when the
  computer is too busy to read them in time.
- A user who has `/run/deferred-apps-compressed` open can no longer keep the old
  folder there after you turn `keepCompressed` off. If you turned it on again, the
  launchers did not find the new copies until a reboot.
- During the download of an app with `gcRoot` or `keepFor`, `deferred-apps doctor` and
  `clean` no longer warn about a file that Deferred Apps did not make.
- `deferred-apps fetch --updates` skips an app if you did not open it for the time of
  `keepFor`. Before, it could protect such an app again for the whole time.
- `minFreeSpaceMb` read the wrong number if the name of the file system contains a space,
  as with some ZFS datasets.
- On a desktop that was started from a text console, the question before a download
  could go to that hidden console. The launch then waited forever. It now asks in a
  dialog, shows a popup for the download and writes a log.
- The JSON output of `deferred-apps` is also valid if a name is not valid Unicode.
- A launch no longer ends without a message if the program that started it closes during
  the download.
- `exe`, `icon` and `desktopId` can be taken from a path of the package, for example
  `exe = baseNameOf (lib.getExe pkgs.gimp)`. Before, the modules stopped with an error
  and `mkDeferredApp` downloaded the app with the rebuild.
- Version numbers and the path of the log can contain characters such as `&` and `<`
  without breaking the notification.
- `mkDeferredApp` refuses `pnameOverride` together with `pname`. The launcher looked
  for a package with the new name.
- On KDE Plasma, the notification with the progress stays on the screen until the
  download ends, and a failed start shows a notification. Before, the first one closed
  after 5 seconds without news, and then the second one was not shown.
- On KDE Plasma, the progress of a first download stays closed if you close it. Before,
  the next update brought it back.
- An app with its own `flakeRef` and `exe` works if nixpkgs has removed a package
  of the same name.
- `deferred-apps savings` also finds the names of your apps in nixpkgs if one of them is
  the name of a function or a set of packages there. Before, all apps got the comment
  `# check this name`.
- With `systemFetch` and `gcRoot`, a request from before an update could remove the
  protection of the new version if both ran at the same time.
- The windows of about 1,300 apps now belong to their launcher, for example Calculator,
  Kate, OBS Studio and Telegram. Before, the dock could show a generic icon or a second
  item.

### Security

- `deferred-apps size` no longer shows the password of a binary cache in the address of
  a cache that does not answer. This happened with Lix.
- The error page of a binary cache could send control sequences to the terminal. Some
  terminals follow characters that the launchers did not remove.

## v0.5.0 - 2026-12-24

### Upgrading

- With unfree packages in `packages` or `cliPackages`, your system grows by 12 to 20 MiB,
  and so does what you copy to other computers. If a cache of yours has these packages,
  you can set `keepDrv = false`.

### Added

- `deferred-apps fetch --updates` downloads updates, but only of apps that you use. It
  finds apps with `gcRoot`, `keepFor` or `updates = "background"`.
- `deferred-apps doctor --online` finds apps that cannot start, because no cache has them
  and what is needed to build them is gone.

### Changed

- `deferred-apps status` lists the downloaded apps first and says how many there are.
- When an app is in no binary cache, the message links to a way to start it now. Before,
  it only said how to avoid this in future.
- Apps from `packages` and `cliPackages` that are downloaded already start faster. In our
  measurement, the launcher added about 5 ms instead of 17 ms in v0.4.0. The first start
  after a login takes as long as before, and so does every start with `keepFor` or with
  updates in the background.
- `keepDrv` is `"unfree"` by default: the system keeps what is needed to build unfree
  packages such as Spotify and Discord, so they still start after a garbage collection.
  This takes 12 to 20 MiB. `keepDrv = false` turns it off.

### Fixed

- With Lix, a failed launch also says if the app is in no binary cache, and what to do.

## v0.4.0 - 2026-12-24

### Upgrading

- If your desktop uses the icon theme that this module installed, Papirus or your own
  `iconTheme.package`, set `programs.deferredApps.iconTheme.enable = true`. It is no
  longer on by default.
- If an `exe` is a path, such as `../libexec/app`, also set `createTerminalCommand = false`.
- `exe` must be a program of the package itself. In v0.3.0, an app from `apps` could
  also name another program of your system. Now such an app does not start.
- If an app is in `packages` and in `extraApps`, there is now one launcher with the
  settings of both. With `createTerminalCommand = false`, its command is gone.
- If two apps have the same name, `.desktop` file or terminal command, the rebuild stops
  and says what to change.
- Terminal commands of nested packages without a main program are now the last part of
  the name: `numpy` instead of `python313packages.numpy`.
- Menu entries now use the name, category and actions of the app itself if they are
  known without a download: "Visual Studio Code" instead of "Vscode". The names of the
  `.desktop` files stay the same.
- Launchers also offer their app for its file types and links: Visual Studio Code for
  text files and folders, for example. If you do not want that, set
  `extraApps.<name>.mimeTypes = [ ]`.
- The rebuild warns if a deferred app is also installed normally, for example by
  `programs.steam.enable`. Remove it from one of the two places.

### Added

- `extraApps.<name>` also overrides apps from `packages`, `cliPackages` and `cliApps`.
- `showNotification = false` turns the notifications off: for all apps, in `extraApps.<name>` and in `mkDeferredApp`.
- `mimeTypes`, `keywords`, `actions`, `startupWMClass` and `desktopId` in `extraApps`
  and `mkDeferredApp`. Without them, launchers take over the desktop entry of the
  package if it is known without a download.
- Each launcher has a manifest in `share/deferred-apps/apps.d/`, for other programs.
- On NixOS, `config.system.build.deferredApps` downloads or builds all real apps with
  a known package, for a check before a switch, in CI, or to fill a private binary
  cache. The system does not refer to it.
- `cliPackages` and `cliApps` options, and `cliOnly` for a single app: deferred
  command line tools without a desktop entry or icon.
- The optional `deferred-apps` command shows which apps are downloaded, downloads them
  ahead of time and removes old GC roots. Enable it with `cli.enable = true`, see the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md).
  It is also in the flake as `packages.<system>.deferred-apps` and in the overlay.
- NixOS only: `paths.<name>` makes a folder such as `/deferred/texlive`
  that shows the content of a package and downloads it when a program first reads it.
  For LaTeX, JDKs, SDKs or offline documentation. The reading program waits without
  a message; see [when not to use this](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/deferred-folders.md#when-not-to-use-this).
- `deferred-apps doctor NAME` says why an app is not in the menu, and why its last start
  from the menu failed. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md#an-app-is-missing-in-the-menu-or-does-not-start).
- `confirmDownload` and `minFreeSpaceMb` decide if an app may be downloaded on
  launch, for all apps or in `extraApps.<name>`.
- `keepDrv` keeps what is needed to build packages that are in no binary cache, such
  as Spotify, after a garbage collection.
- The download notification shows the size and the progress. With
  `notificationDetail = "generic"`, it does not name the app.
- A log of the last download of each app that was started without a terminal, in
  `~/.local/state/deferred-apps/log/`.
- When a launch fails, the message says so if the maker of the app has removed or
  replaced a file, if a login page or a proxy seems to answer in place of the
  server, if the certificate of the server is not valid today, if a login is needed,
  or if there were too many requests.
- `flatnix.enable` starts deferred apps in the sandbox of
  [flatnix](https://github.com/WitteShadovv/flatnix). If only flatnix itself is
  enabled, a warning names the launchers that do not work with it. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/flatnix.md).
- `icon` also takes the path of a file, such as `./my-icon.svg`. Icons from the Nix store
  are copied into the launcher.
- `iconTheme.resolve = false`: launchers only name their icon and leave it to the
  desktop to find it, so that no icon theme is needed to build them.
- The rebuild warns if a deferred app is also installed normally, for example by
  `programs.firefox.enable`. Deferring it saves nothing then.
- NixOS only: `keepCompressed = [ "gimp" ]` keeps apps on disk as
  compressed archives. Their first launch unpacks them, so it works without a
  network. A service downloads the archives after the rebuild, without what the
  system already contains, and runs as its own system user. `deferred-apps status` shows which copies are ready.
- `keepFor = "60d"` protects a downloaded app from garbage collection
  until it was not started for that long. A systemd user timer then removes the
  protection. `extraApps.<name>.keepFor` sets it for one app.
- `config.programs.deferredApps.launchers.<name>` is the launcher of an app, to use it
  in other parts of the configuration: start an app at login, or make it the default
  for a file type. The app stays deferred.
- `confirmDownload = "metered"` asks before a download only if
  NetworkManager says or guesses that the connection is metered. An update in the
  background then waits for another connection.
- With `openAfterDownload = "ask"`, no window opens by itself after a
  long download. A notification with an Open button says that the app is ready. It
  applies to downloads of more than 45 seconds that were not started in a terminal.
- `deferred-apps rescue .#myhost` helps when one app that cannot be built
  or downloaded stops the rebuild. After asking, it builds the same NixOS or Home
  Manager configuration once with a launcher in place of that app, without changing a
  file. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md#one-app-stops-the-rebuild).
- `deferred-apps savings` shows what deferring your installed apps would
  free and which ones are worth it. It works without the module:
  `nix run github:WitteShadovv/deferred-apps#savings`. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/cli.md#what-would-i-save).
- The notification and the terminal say when a download has not moved for 30 seconds,
  or that Nix is building the app on this computer.
- `deferred-apps stop NAME` stops the download of an app that you have opened. Starts
  that were waiting for it end too.
- NixOS only: `systemFetch.enable` lets users who may not use the Nix
  daemon, such as confined SELinux logins, download the apps that the administrator
  lists. A warning points out such logins. See the
  [documentation](https://github.com/WitteShadovv/deferred-apps/blob/main/docs/selinux.md).
- Flake templates for NixOS, Home Manager and existing flakes
  (`nix flake init -t`), and an `examples/` directory.
- With `updates = "background"`, an app whose update is not downloaded
  yet starts in the version you used last, and the update is downloaded behind it. A
  notification says so and names both versions. If it cannot be sent, the launch
  waits as before; "Do not disturb" hides it. After `updatesMaxAge`, 7 days by default, it waits too.
- `deferred-apps status` shows updates that are missing or downloading, how long
  `keepFor` still protects an app, and the folders of `paths`.

### Changed

- In the modules, an app that is listed twice in the same way counts once. If the
  entries differ, or two apps have the same name or `.desktop` file, the configuration fails with an
  explanation.
- Launchers offer their app for the file types and links in the desktop entry of its
  package, if that is known without a download. So an app that is not downloaded yet
  can become the default browser or mail program. Set
  `extraApps.<name>.mimeTypes = [ ]` to turn this off.
- An `exe` that is a path, such as `../libexec/app`, needs `createTerminalCommand = false`.
- If a package is also installed in the normal way, it wins over its launcher.
- Terminal commands also exist in their original spelling, such as `Telegram`.
- The default desktop category is `Utility`. The old one, `Application`, is not
  a registered category.
- Notifications and download dialogs use the name of the app in the menu, such as
  "Obs Studio". Messages in the terminal and logs keep the name from the
  configuration.
- The first notification of a download has normal urgency if the app was not started
  in a terminal. GNOME should show it as a popup now, not only in the notification
  list; this was read in its source, not tried on a desktop.
- `iconTheme.enable` is off by default. The icons of deferred apps do not need the
  icon theme, which adds about 1 GB. `GTK_ICON_THEME` is no longer set; GTK 3 and 4
  do not appear to read it. If you use the theme for your desktop, set `iconTheme.enable = true`
  to keep it.
- Building the first launcher downloads about 50 MiB instead of 215 MiB: icons come
  from the source of the Papirus theme, without GTK, Qt and Python.
- The launcher of an app from `packages` has the version of the app in its package
  name, such as `deferred-gimp-3.2.8`. Tools that compare two systems, such as
  `nix store diff-closures`, now show when a deferred app was updated.
- Stopping a launcher during a download stops the download too.
- If an app is already being downloaded, further launches wait for it. A second click
  on the menu entry, without a file to open, does not wait and does not start a second
  copy: a notification shows the progress and has a Stop button.
  If the first start may not open a window, such as `blender --version`, the click waits
  and opens the app.
- If a download fails, launchers from `apps` stop instead of trying again with
  `nix shell`.
- The first launch prints the size, the progress and the warnings of Nix to stderr.
- `DEFERRED_APPS_OFFLINE=1` in the environment forbids downloads for one launch.
- Launchers are larger: 51 to 58 KB for Blender, OBS Studio and GIMP, before 8 to 15 KB.
- The license is now GPL-3.0-or-later instead of AGPL-3.0.
- The rebuild warns about an entry in `extraApps` that was probably meant for an app
  in a list, but has another name, such as `extraApps.pinta` for the package `Pinta`.
  If that stopped the rebuild before, the error now says which name to use.
- A misspelled name in `apps` stops with a list of similar names, for example `gimp`
  for `gimpp`. The error about an unfree app in `apps` names the complete option,
  which is not the one of nixpkgs.

### Fixed

- Apps get your environment variables unchanged. A variable called `ICON`, for
  example, was replaced by the launcher.
- Nested packages without a main program, such as `kdePackages.kate`, now start
  the program named by the last part (`kate`). Before, the launch failed after
  the download.
  Their terminal command changes too. If two apps now have the same command, the
  rebuild stops: set `createTerminalCommand = false` for one of them.
- Apps given by name also work if the `nix-command` and `flakes` features are not
  enabled.
- PNG icons of an icon theme are found, not only SVG ones.
- The download notification no longer appears on every launch of apps given by name.
- A dangling or outdated GC root no longer counts as a downloaded package; the
  root of an older version is replaced.
- Packages with several outputs get GC roots too if they are given by name.
- Download errors are shown, and a failed launch sends a notification with the likely
  reason, such as an interrupted download or a full disk.
- Programs in the `bin` output of a package are found for apps from `packages`.
- Option values are no longer expanded by the shell.

## v0.3.0 - 2025-12-28

### Added

- `packages` option and `mkDeferredApp { package = ...; }`: pass a package
  directly instead of its name.

## v0.2.0 - 2025-12-26

### Added

- Home Manager module.

## v0.1.3 - 2025-12-26

### Added

- Nested packages, such as `python313Packages.numpy`.

## v0.1.1 - 2025-12-25

### Fixed

- Terminal commands are lower case, and the wrapper scripts no longer show up
  in the terminal's completion.

## v0.1.0 - 2025-12-25

First release.
