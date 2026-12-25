# Library and flake outputs

You can build launchers without the module, for example for your own package list.

## Flake outputs

| Output | Description |
|--------|-------------|
| `nixosModules.default` | NixOS module |
| `homeManagerModules.default` | Home Manager module |
| `overlays.default` | Adds the library as `pkgs.deferredApps` and the command as `pkgs.deferred-apps` |
| `packages.<system>.deferred-apps` | The [`deferred-apps` command](cli.md) |
| `apps.<system>.savings` | [Shows what you would save](cli.md#what-would-i-save), for `nix run` |
| `lib.<system>` | The library |

The systems are `x86_64-linux` and `aarch64-linux`.

## Example

Pass `deferred-apps` to your modules, for example with `specialArgs = { inherit deferred-apps; };`. Then:

```nix
{ pkgs, deferred-apps, ... }:

{
  nixpkgs.overlays = [ deferred-apps.overlays.default ];

  environment.systemPackages =
    pkgs.deferredApps.mkDeferredPackages [ pkgs.blender pkgs.gimp ]
    ++ [ pkgs.libnotify ];  # for notifications
}
```

## Functions

| Function | Description |
|----------|-------------|
| `mkDeferredApp { package = ...; }` | One app from a package |
| `mkDeferredApp { pname = "..."; }` | One app by [package name](options.md#packages-or-apps) |
| `mkDeferredPackages [ pkg1 pkg2 ]` | Several apps from packages |
| `mkDeferredApps [ "pkg1" "pkg2" ]` | Several apps by name |
| `mkDeferredAppsFrom flakeRef [ "pkg1" ]` | Several apps by name from another flake |
| `mkDeferredAppsAdvanced [ { ... } ]` | Several apps, each with the arguments of `mkDeferredApp` |
| `detectTerminalCollisions [ ... ]` | Error text if two apps would create the same command, otherwise `null` |
| `detectCollisions [ ... ]` | The same for commands, app names and `.desktop` files |

The functions that make several apps stop with an error if two of them clash.

`mkDeferredApp` takes either `package` or `pname`. It also accepts all other settings of [`extraApps`](options.md#all-options), with the defaults of the global options. `pnameOverride` gives the launcher of a package another name. It does not work with `pname`.

`keepFor` needs the timer from the modules. With the library alone, apps stay protected until you remove the link.

A launcher has the attribute `deferred` with data about the app such as `name`, `outPath`, `exe` and `desktopId`. The same data is installed as a [manifest](cli.md#how-it-finds-apps) for other programs.
