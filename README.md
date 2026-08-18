# Deferred Apps

[![CI](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml/badge.svg)](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

**Apps appear in your launcher but only download when first launched.**

Deferred Apps creates wrapper scripts that look like installed applications but only download the actual package on first use. Perfect for apps you rarely use but want available.

**Contributing?** See [CONTRIBUTING.md](CONTRIBUTING.md) and [TESTING.md](TESTING.md).

## Features

- **Instant availability** — Apps appear in your launcher immediately
- **Deferred downloads** — Package outputs download on first launch, not at build time
- **Flake.lock pinning** — Packages pinned to exact versions from your flake
- **Overlay support** — Use packages from custom nixpkgs instances with your overlays
- **Proper icons** — Automatically resolves icons from Papirus theme
- **Auto-detection** — Detects executable names from package metadata
- **NixOS & Home Manager** — Works with both system-wide and per-user configurations

## Quick Start

### NixOS

Add to your `flake.nix`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    deferred-apps.url = "github:WitteShadovv/deferred-apps";
  };

  outputs = { nixpkgs, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        deferred-apps.nixosModules.default
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [
              spotify
              discord
              obs-studio
              blender
              gimp
            ];
          };
        })
      ];
    };
  };
}
```

> **Note**: For unfree packages like `spotify` and `discord` in `packages` mode, the nixpkgs instance that produced `pkgs` must have `config.allowUnfree = true`. See [Unfree Packages](#unfree-packages).

Run `nixos-rebuild switch` and the apps appear in your launcher.

### Home Manager

#### Standalone Home Manager

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    deferred-apps.url = "github:WitteShadovv/deferred-apps";
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    homeConfigurations.myuser = home-manager.lib.homeManagerConfiguration {
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
      };
      modules = [
        deferred-apps.homeManagerModules.default
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [ spotify discord obs-studio ];
          };
        })
      ];
    };
  };
}
```

#### Home Manager as NixOS Module

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    deferred-apps.url = "github:WitteShadovv/deferred-apps";
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        home-manager.nixosModules.home-manager
        {
          home-manager.users.myuser = { pkgs, ... }: {
            imports = [ deferred-apps.homeManagerModules.default ];
            programs.deferredApps = {
              enable = true;
              packages = with pkgs; [ spotify discord obs-studio ];
            };
          };
        }
      ];
    };
  };
}
```

Run `home-manager switch` (standalone) or `nixos-rebuild switch` (NixOS module) and the apps appear in your launcher.

## How It Works

1. **At build time**: Creates wrapper scripts (~5KB each) with `.desktop` files. Icons are copied from the theme to avoid large dependencies.
2. **At first launch**: Downloads the package via `nix-store -r` (from binary cache) or builds it if needed.
3. **Subsequent launches**: Uses the Nix store cache (near-instant).

When you pass package derivations from your own flake inputs, those versions stay pinned by that flake's lock file, and custom overlays are preserved.

> **Note**: By default, downloaded packages may be removed by `nix-collect-garbage`. Enable `gcRoot = true` to prevent this (see [Garbage Collection](#garbage-collection)).

## Unfree Packages

When you use package derivations for unfree packages (spotify, discord, steam, etc.), the nixpkgs instance producing those derivations must have `config.allowUnfree = true`:

```nix
# In your flake.nix
nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
  modules = [
    {
      nixpkgs.config.allowUnfree = true;
    }
    # ... your other modules
  ];
};
```

That license check happens at evaluation time. If you reference an unfree package derivation without enabling `config.allowUnfree`, you'll get an error during `nix flake check` or `nixos-rebuild`, not at runtime. If you use `apps` instead, set `programs.deferredApps.allowUnfree = true` so the runtime `nix shell` invocation can opt in as well.

## Garbage Collection

By default, downloaded packages are **not** protected from garbage collection. This means after `nix-collect-garbage`, apps may need to re-download on next launch.

To enable GC protection:
```nix
programs.deferredApps.gcRoot = true;
```

When enabled, GC roots are stored in `~/.local/share/deferred-apps/gcroots/`.

To clean up protected packages:
```bash
rm -rf ~/.local/share/deferred-apps/gcroots/
nix-collect-garbage
```

## Configuration

### Basic

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ obs-studio blender gimp ];
};
```

### With Custom nixpkgs

Use packages from a different nixpkgs channel or with overlays:

```nix
{ inputs, pkgs, ... }:

let
  # Example: unstable nixpkgs with your overlays
  pkgs-unstable = import inputs.nixpkgs-unstable {
    inherit (pkgs) system;
    config.allowUnfree = true;
    overlays = [ myOverlay ];
  };
in {
  programs.deferredApps = {
    enable = true;
    packages = [
      pkgs-unstable.spotify
      pkgs-unstable.discord
      inputs.some-flake.packages.${pkgs.system}.custom-app
    ];
  };
}
```

### Advanced with extraApps

Use `extraApps` for packages needing custom configuration:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp ];
  
  # Custom icon theme (optional)
  iconTheme = {
    package = pkgs.papirus-icon-theme;
    name = "Papirus-Light";
  };
  
  extraApps = {
    # Package with custom options
    my-spotify = {
      package = pkgs.spotify;
      createTerminalCommand = false;  # GUI only, no terminal command
      showNotification = true;
      notificationTitle = "Starting {app}...";
      notificationBody = "Downloading application (first run only)...";
    };
    
    # Override auto-detected values
    some-package = {
      package = pkgs.some-package;
      exe = "custom-binary-name";
      desktopName = "My Custom Name";
      icon = "custom-icon";
      categories = [ "Development" ];
    };

    # CLI-only wrapper via extraApps
    ripgrep = {
      package = pkgs.ripgrep;
      cliOnly = true;
    };
  };
};
```

Notification placeholders support `{app}` and are resolved when the wrapper runs. Module users get `libnotify` automatically, and wrappers simply skip the notification step if `notify-send` is unavailable.

### CLI-only tools

Use `cliPackages` or `cliApps` for tools that should be available in the terminal but should not create desktop files or icons:

```nix
programs.deferredApps = {
  enable = true;

  cliPackages = with pkgs; [ ripgrep fd jq ];
  cliApps = [ "hello" "cowsay" ];
};
```

### Alternative: Package Names (apps option)

For simpler setups, you can use package names instead of direct references:

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" "blender" "gimp" ];
};
```

This uses `nix shell` at runtime to fetch packages from the flake registry. However, this approach:
- Requires `allowUnfree = true` option for unfree packages (uses `--impure` mode)
- Uses flake registry versions instead of your package derivations
- Doesn't support custom overlays

**We recommend using `packages` instead** for better reproducibility and cleaner unfree handling.

<details>
<summary>Apps mode configuration examples</summary>

#### With Unfree Packages

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "spotify" "discord" "obs-studio" ];
  allowUnfree = true;  # Required for spotify, discord (uses --impure)
};
```

#### Pin to Specific nixpkgs

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" "blender" ];
  flakeRef = "github:NixOS/nixpkgs/nixos-24.11";
};
```

#### With extraApps (pname mode)

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" ];
  extraApps = {
    some-package = {
      exe = "custom-binary-name";
      desktopName = "My Custom Name";
    };
  };
};
```

</details>

### Using the Library Directly

```nix
{
  nixpkgs.overlays = [ deferred-apps.overlays.default ];
  
  environment.systemPackages = 
    pkgs.deferredApps.mkDeferredPackages [ pkgs.spotify pkgs.discord ];
}
```

For package names via library:
```nix
environment.systemPackages = 
  pkgs.deferredApps.mkDeferredApps [ "hello" "cowsay" ];
```

> **Note**: Library/overlay users should ensure `libnotify` is available for download notifications.

## Installation Without Flakes

The non-flake examples below are managed by the release process so the documented version and hash can be updated automatically for future releases.

### NixOS

<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: nixos -->
```nix
let
  deferred-apps = import (fetchTarball {
    url = "https://github.com/WitteShadovv/deferred-apps/archive/refs/tags/v0.3.0.tar.gz";
    sha256 = "17afqfj95bbpy55vgs20m27p6x0irkyn74l1qka1yc7hwkzc3y3i";
  });
in {
  imports = [ deferred-apps.nixosModules.default ];
  programs.deferredApps.enable = true;
  programs.deferredApps.packages = with pkgs; [ hello ];
}
```
<!-- END MANAGED RELEASE TARBALL EXAMPLE: nixos -->

### Home Manager

<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: home-manager -->
```nix
let
  deferred-apps = import (fetchTarball {
    url = "https://github.com/WitteShadovv/deferred-apps/archive/refs/tags/v0.3.0.tar.gz";
    sha256 = "17afqfj95bbpy55vgs20m27p6x0irkyn74l1qka1yc7hwkzc3y3i";
  });
in {
  imports = [ deferred-apps.homeManagerModules.default ];
  programs.deferredApps.enable = true;
  programs.deferredApps.packages = with pkgs; [ hello ];
}
```
<!-- END MANAGED RELEASE TARBALL EXAMPLE: home-manager -->

## Module Options

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enable` | bool | `false` | Enable deferred apps |
| `packages` | list of package | `[]` | Package derivations to defer (recommended) |
| `apps` | list of str | `[]` | Package names to defer (uses `nix shell` at runtime) |
| `cliPackages` | list of package | `[]` | CLI-only package derivations; no desktop files or icons |
| `cliApps` | list of str | `[]` | CLI-only package names; no desktop files or icons |
| `flakeRef` | str | `"nixpkgs"` | Flake reference for `apps` option |
| `allowUnfree` | bool | `false` | Allow unfree packages in `apps` (uses `--impure`) |
| `gcRoot` | bool | `false` | Create GC roots to prevent cleanup |
| `iconTheme.enable` | bool | `true` | Install/configure the icon theme when desktop apps are generated |
| `iconTheme.package` | package | `pkgs.papirus-icon-theme` | Icon theme package |
| `iconTheme.name` | str | `"Papirus-Dark"` | Icon theme name |
| `extraApps` | attrs | `{}` | Apps with custom configuration |
| `extraApps.<name>.package` | package | `null` | Direct package reference |
| `extraApps.<name>.exe` | str | `null` | Override executable name |
| `extraApps.<name>.desktopName` | str | `null` | Override launcher display name |
| `extraApps.<name>.description` | str | `null` | Override desktop entry description |
| `extraApps.<name>.icon` | str | `null` | Override icon name or absolute icon path |
| `extraApps.<name>.categories` | list of str | `[ "Application" ]` | Override desktop entry categories |
| `extraApps.<name>.createTerminalCommand` | bool | `true` | Create terminal command symlink |
| `extraApps.<name>.flakeRef` | str | `null` | Per-app flake reference in pname mode |
| `extraApps.<name>.allowUnfree` | bool | `null` | Per-app unfree override in pname mode |
| `extraApps.<name>.gcRoot` | bool | `null` | Per-app GC root override |
| `extraApps.<name>.showNotification` | bool | `null` | Per-app download notification override |
| `extraApps.<name>.notificationTitle` | str | `null` | Custom notification title; supports `{app}` |
| `extraApps.<name>.notificationBody` | str | `null` | Custom notification body; supports `{app}` |
| `extraApps.<name>.cliOnly` | bool | `null` | Skip desktop file and icons for this app |

## Flake Outputs

| Output | Description |
|--------|-------------|
| `nixosModules.default` | NixOS module for `programs.deferredApps` |
| `homeManagerModules.default` | Home Manager module for `programs.deferredApps` |
| `overlays.default` | Adds `pkgs.deferredApps` library |
| `lib.<system>` | Direct library access |

### Library Functions

| Function | Description |
|----------|-------------|
| `mkDeferredApp { package }` | Create a single deferred app from a package derivation |
| `mkDeferredApp { pname }` | Create a single deferred app by package name |
| `mkDeferredPackages [ pkg1 pkg2 ]` | Create multiple deferred apps from derivations |
| `mkDeferredApps [ "pkg1" "pkg2" ]` | Create multiple deferred apps by names |
| `mkDeferredAppsAdvanced [ { ... } ]` | Create multiple apps with full configuration |

## FAQ

**Q: Why not just use `nix shell -p`?**

It achieves the same thing, but doesn't give you desktop icons or launcher integration.

**Q: Will this work offline?**

Only if Nix has already cached the package from a previous run.

**Q: Should I use the NixOS module or Home Manager module?**

- Use **NixOS module** if you want deferred apps available system-wide for all users
- Use **Home Manager module** if you want per-user configuration or don't have root access

Both modules have identical options and behavior.

**Q: My downloaded package disappeared after `nix-collect-garbage`?**

This is expected by default. Enable `gcRoot = true` to protect downloaded packages from garbage collection. See [Garbage Collection](#garbage-collection).

**Q: Should I use `packages` or `apps`?**

**Use `packages`** (recommended) for:
- Versions pinned by the flake inputs that produced the package derivations
- Packages from custom nixpkgs instances or overlays
- Cleaner unfree handling (checked at eval time, not runtime)

**Use `apps`** for:
- Quick, simple configuration with just package names
- When you want packages from the flake registry (dynamic versions)

**Q: Does this work with multi-output packages?**

The module assumes binaries are in `$out/bin/`. For packages where the binary is in a different output (rare), you can use the `exe` option with a custom path.

**Q: Why not use [comma](https://github.com/nix-community/comma)?**

Comma is excellent for CLI users who want to run arbitrary commands on-demand from the terminal. Deferred Apps solves a different problem: making GUI applications appear in your desktop launcher *before* they're downloaded.

| | Comma | Deferred Apps |
|---|---|---|
| **Use case** | Run CLI commands on-demand | GUI apps in launcher |
| **Interface** | Terminal (`, cowsay hello`) | Desktop files & app launchers |
| **Discovery** | nix-index database | Explicit package list |
| **Icons** | N/A | Auto-resolved from Papirus |
| **Version pinning** | Uses nix-index results | Pinned to your `flake.lock` |

Use comma for CLI tools; use Deferred Apps for GUI applications you want in your launcher without the upfront download.

## See Also

- [nixpkgs](https://github.com/NixOS/nixpkgs) — Where the packages come from
- [Papirus Icon Theme](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme) — Default icon source
- [Home Manager](https://github.com/nix-community/home-manager) — User environment management

## License

Deferred Apps is licensed under the GNU General Public License, version 3 or any later version ([GPL-3.0-or-later](LICENSE)).

## Maintainer

Maintained by [WitteShadovv](https://witteshadovv.dev).
