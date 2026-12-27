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
  searchModule.programs.deferredApps.search = {
    enable = true;
    openUnknownFiles = true;
  };
  withSearch = configWith searchModule;
  profileOf =
    config:
    pkgs.buildEnv {
      name = "open-with-profile";
      paths = lib.filter (
        package: isOpenWith package || lib.hasPrefix "deferred-" (lib.getName package)
      ) config.environment.systemPackages;
      inherit (config.environment) pathsToLink;
    };
  isOpenWith = package: lib.hasPrefix "deferred-apps-open" (lib.getName package);
  hasOpenWith = config: lib.any isOpenWith config.environment.systemPackages;
  directory = "/share/deferred-apps-open";

  homeWith =
    module:
    (import "${helpers.homeManagerSource}/modules" {
      inherit pkgs;
      configuration = {
        imports = [
          ../modules/home-manager.nix
          module
        ];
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
  home = homeWith { };
in
{
  # Who opens a file, asked like a desktop does
  open-with-order =
    let
      profile = profileOf (configWith {
        # Opens EPUB files, and FictionBook files, which are text
        programs.deferredApps.packages = [ pkgs.foliate ];
      });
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
        opens application/epub+zip zz-deferred-apps-foliate.desktop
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
          if grep -E '^MimeType=(.*;)?(text/|application/x-fictionbook\+xml;)' "$file"; then fail "$file has text"; fi
        done
        [ "$(ls "$types/applications" | grep -c desktop)" = 3 ] || { ls "$types/applications"; exit 1; }
        touch "$out"
      '';

  # The search only gets what nothing else opens
  open-with-unknown-files =
    let
      profile = profileOf withSearch;
      app =
        name: types:
        pkgs.runCommand name { nativeBuildInputs = [ pkgs.desktop-file-utils ]; } ''
          mkdir -p "$out/share/applications"
          cat > "$out/share/applications/${name}.desktop" <<'EOF'
          [Desktop Entry]
          Type=Application
          Name=Installed
          Exec=${pkgs.coreutils}/bin/true %f
          MimeType=${types}
          EOF
          update-desktop-database "$out/share/applications"
        '';
      get = "zz-deferred-apps-zz-get-apps.desktop";
      last = "${directory}-unknown";
    in
    pkgs.runCommand "check-open-with-unknown-files"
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
        mime=${pkgs.shared-mime-info}/share
        launchers=${profile}/share:$mime:${profile}${directory}
        unknown=${profile}${last}
        opens() {
          gio mime "$1" > found
          grep -q "Default application .*: $2$" found || fail "$1 should open with $2"
        }

        export XDG_DATA_DIRS="$launchers:$unknown"
        opens application/vnd.oasis.opendocument.spreadsheet ${get}
        opens application/x-krita ${get}
        opens application/epub+zip ${get}
        # Launchers of the configuration
        opens image/png zz-deferred-apps-loupe.desktop
        opens image/x-canon-cr2 zz-deferred-apps-loupe.desktop
        opens video/mp4 zz-deferred-apps-vlc.desktop
        for type in text/plain text/csv text/x-python text/x-shellscript application/x-shellscript \
          application/x-executable application/vnd.appimage inode/directory \
          application/octet-stream x-scheme-handler/https x-scheme-handler/magnet; do
          gio mime "$type" > found
          if grep -F ${get} found; then fail "$type should not lead to the search"; fi
        done

        # Without the launchers
        export XDG_DATA_DIRS="$mime:$unknown"
        opens image/x-canon-cr2 ${get}
        opens audio/x-ms-wma ${get}

        # Every file that an installed app opens, whatever more general type it names
        entry="$unknown/applications/${get}"
        for installed in \
          "${app "raw" "image/x-dcraw;"} image/x-canon-cr2 image/x-canon-cr3 image/x-panasonic-rw2" \
          "${app "tiff" "image/tiff;"} image/x-canon-cr2 image/x-nikon-nef image/x-adobe-dng" \
          "${app "player" "application/vnd.ms-asf;application/x-matroska;video/webm;application/ogg;"} audio/x-ms-wma audio/matroska audio/webm audio/ogg" \
          "${app "office" "application/vnd.openxmlformats-officedocument.wordprocessingml.document;"} application/vnd.ms-word.document.macroEnabled.12"; do
          read -r app types <<< "$installed"
          name=$(basename "$app"/share/applications/*.desktop)
          export XDG_DATA_DIRS="$app/share:$mime:$unknown"
          for type in $types; do opens "$type" "$name"; done
        done

        desktop-file-validate "$entry"
        grep -qx NoDisplay=true "$entry" || fail "it is in the menu"
        program=$(sed -n 's/^Exec=\([^ ]*\) open --file %F$/\1/p' "$entry")
        [ -x "$program" ] || fail "it starts nothing"

        # Home Manager and NixOS, each with the launchers or the search
        directories() {
          printf '%s\necho "$XDG_DATA_DIRS ''${_deferred_dirs-}"\n' "$2" > session
          env XDG_DATA_DIRS="$1" bash -eu session | xargs
        }
        data=/home/testuser/.local/share/deferred-apps
        # The packages of the user and the system come before the launchers
        launchers=${lib.escapeShellArg home.home.sessionVariablesExtra}
        both=${lib.escapeShellArg (homeWith searchModule).home.sessionVariablesExtra}
        same() { [ "$1" = "$2" ] || { echo "FAIL: $1"; echo "not:  $2"; exit 1; }; }
        same "$(directories /a:/sw/share "$launchers")" "/a:/sw/share:$data/open-with"
        same "$(directories "" "$launchers")" "/usr/local/share:/usr/share:$data/open-with"
        same "$(directories "/a:/p${last}:/sw${last}" "$launchers")" \
          "/a:/p${last}:$data/open-with:/sw${last}"
        same "$(directories "/a:/sw${directory}:/sw${last}" "$both")" \
          "/a:/sw${directory}:$data/open-with:/sw${last}:$data/open-unknown"
        touch "$out"
      '';

  # Home Manager translates the variables for fish
  open-with-home-fish =
    let
      fish = (homeWith { programs.fish.enable = true; }).xdg.configFile."fish/config.fish".source;
    in
    pkgs.runCommand "check-open-with-home-fish" { nativeBuildInputs = [ pkgs.fish ]; } ''
      export HOME="$PWD"
      variables=$(grep -o '/nix/store/[^ ]*hm-session-vars.fish' ${fish} | head -n 1)
      directories=$(XDG_DATA_DIRS=/a:/b fish --no-config -c "source $variables; env" | sed -n 's/^XDG_DATA_DIRS=//p')
      [ "$directories" = /a:/b:/home/testuser/.local/share/deferred-apps/open-with ] ||
        { echo "FAIL: $directories"; exit 1; }
      touch "$out"
    '';

  # Desktops have to read the directory last, after every profile
  open-with-directory-is-last =
    let
      line = lib.findFirst (lib.hasPrefix "XDG_DATA_DIRS ") "" (
        lib.splitString "\n" nixos.environment.etc."pam/environment".text
      );
      dirs = lib.splitString ":" (lib.removeSuffix "\"" line);
    in
    mkCheck "open-with-directory-is-last" (
      lib.last dirs == "/run/current-system/sw${directory}"
      && lib.elem "/run/current-system/sw/share" dirs
      # The same path after every rebuild, and it leads to the entries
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
      searchWithFlatnix = configWith {
        imports = [ (stub.module "nixos") ];
        security.flatnix.enable = true;
        programs.deferredApps = {
          packages = lib.mkForce [ ];
          search = {
            enable = true;
            openUnknownFiles = true;
          };
        };
      };
      # Without `search.enable`
      searchAlone = configWith {
        programs.deferredApps = {
          packages = lib.mkForce [ ];
          search.openUnknownFiles = true;
        };
      };
    in
    mkCheck "open-with-off" (
      hasOpenWith nixos
      && !hasOpenWith without
      && !lib.elem directory without.environment.pathsToLink
      && !lib.elem directory without.environment.profileRelativeSessionVariables.XDG_DATA_DIRS
      # The entry would start the app outside of flatnix
      && !hasOpenWith flatnix
      # But the search has the sandbox, too
      && hasOpenWith searchWithFlatnix
      && !hasOpenWith searchAlone
    );
}
