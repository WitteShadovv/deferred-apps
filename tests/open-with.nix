# Launchers under "Open with": lib/open-with.nix and what the modules do with it
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) evalModule mkCheck;
  stub = import ./flatnix-stub.nix { inherit pkgs lib; };

  # Their entries are files in the packages, so the types come from
  # lib/desktop-entries.json
  packages = [
    pkgs.loupe
    pkgs.vlc
    pkgs.gnome-text-editor
    pkgs.emacs
    pkgs.hello
  ];
  configWith =
    module:
    (evalModule {
      imports = [ module ];
      programs.deferredApps = {
        enable = true;
        inherit packages;
      };
    }).config;
  nixos = configWith { };
  isOpenWith = package: lib.getName package == "deferred-apps-open-with";
  hasOpenWith = config: lib.any isOpenWith config.environment.systemPackages;
  directory = "/share/deferred-apps-open";

  home =
    (import "${helpers.homeManagerSource}/modules" {
      inherit pkgs;
      configuration = {
        imports = [ ../modules/home-manager.nix ];
        home = {
          username = "testuser";
          homeDirectory = "/home/testuser";
          stateVersion = "25.11";
        };
        manual.manpages.enable = false;
        programs.man.enable = false;
        programs.deferredApps = {
          enable = true;
          inherit packages;
        };
      };
    }).config;
in
{
  # Who opens a file, asked like a desktop does
  open-with-order =
    let
      profile = pkgs.buildEnv {
        name = "open-with-profile";
        paths = lib.filter (
          package: isOpenWith package || lib.hasPrefix "deferred-" (lib.getName package)
        ) nixos.environment.systemPackages;
        inherit (nixos.environment) pathsToLink;
      };
      installed = pkgs.runCommand "installed" { nativeBuildInputs = [ pkgs.desktop-file-utils ]; } ''
        mkdir -p "$out/share/applications"
        cat > "$out/share/applications/zathura.desktop" <<'EOF'
        [Desktop Entry]
        Type=Application
        Name=Installed
        Exec=${pkgs.coreutils}/bin/true %f
        MimeType=image/png;text/plain;
        EOF
        update-desktop-database "$out/share/applications"
      '';
    in
    pkgs.runCommand "check-open-with-order"
      {
        nativeBuildInputs = [
          pkgs.glib
          pkgs.desktop-file-utils
        ];
      }
      ''
        fail() { echo "FAIL: $1"; cat found || true; exit 1; }
        export HOME="$PWD/home" XDG_CONFIG_DIRS="$PWD/none"
        mkdir -p "$HOME/.config"
        types=${profile}${directory}
        launchers=${profile}/share:${pkgs.shared-mime-info}/share
        opens() {
          gio mime "$1" > found
          grep -q "Default application .*: $2$" found || fail "$1 should open with $2"
        }

        export XDG_DATA_DIRS="${installed}/share:$launchers:$types"
        opens image/png zathura.desktop
        grep -q zz-deferred-apps-loupe.desktop found || fail "the launcher is not under Open with"
        # The installed app does not know these
        opens image/jpeg zz-deferred-apps-loupe.desktop
        opens video/mp4 zz-deferred-apps-vlc.desktop
        # An editor does not lose scripts to a launcher
        opens text/x-python zathura.desktop

        export XDG_DATA_DIRS="$launchers:$types"
        opens image/png zz-deferred-apps-loupe.desktop

        printf '[Default Applications]\nimage/png=zz-deferred-apps-loupe.desktop\n' > "$HOME/.config/mimeapps.list"
        export XDG_DATA_DIRS="${installed}/share:$launchers:$types"
        opens image/png zz-deferred-apps-loupe.desktop

        # The entry in the menu has none of these types, and this one is in no menu
        if grep -l '^MimeType=.*image/' ${profile}/share/applications/*; then fail "types in the menu"; fi
        for file in "$types"/applications/*.desktop; do
          desktop-file-validate "$file"
          grep -qx NoDisplay=true "$file" || fail "$file is in the menu"
          program=$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' "$file")
          [ -x "$program" ] || fail "$file starts nothing"
          if grep -E '^MimeType=(.*;)?text/' "$file"; then fail "$file has text"; fi
        done
        [ "$(ls "$types/applications" | grep -c desktop)" = 2 ] || { ls "$types/applications"; exit 1; }
        touch "$out"
      '';

  # Desktops have to read the directory last, after every profile
  open-with-directory-is-last =
    let
      line = lib.findFirst (lib.hasPrefix "XDG_DATA_DIRS ") "" (
        lib.splitString "\n" nixos.environment.etc."pam/environment".text
      );
      dirs = lib.splitString ":" (lib.removeSuffix "\"" line);
      shell = home.home.sessionVariablesExtra;
    in
    mkCheck "open-with-directory-is-last" (
      lib.last dirs == "/run/current-system/sw${directory}"
      && lib.elem "/run/current-system/sw/share" dirs
      # The same path after every rebuild, and it leads to the entries
      && lib.hasInfix ''XDG_DATA_DIRS="''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:/home/testuser/.local/share/deferred-apps/open-with"'' shell
      && lib.hasSuffix directory home.xdg.dataFile."deferred-apps/open-with".source
      && lib.any (package: lib.getName package == "deferred-loupe") home.home.packages
      && !lib.any isOpenWith home.home.packages
    );

  # Only if there is something for it
  open-with-off =
    let
      without = configWith {
        programs.deferredApps.extraApps = {
          loupe.mimeTypes = [ ];
          vlc.mimeTypes = [ "video/mp4" ];
          gnome-text-editor.mimeTypes = [ ];
          emacs.mimeTypes = [ ];
        };
      };
      flatnix = configWith {
        imports = [ (stub.module "nixos") ];
        security.flatnix.enable = true;
      };
    in
    mkCheck "open-with-off" (
      hasOpenWith nixos
      && !hasOpenWith without
      && !lib.elem directory without.environment.pathsToLink
      && !lib.elem directory without.environment.profileRelativeSessionVariables.XDG_DATA_DIRS
      # The entry would start the app outside of flatnix
      && !hasOpenWith flatnix
    );
}
