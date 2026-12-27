# Launchers with a real Nix. tests/default.nix also runs them with other versions of it.
{ pkgs, harness, ... }:

let
  inherit (harness) packageApp pnameApp;
in
{
  # The fakes only know what harness.nix tells them about Nix. This check runs the
  # wrapper with the real one, in a store of its own inside the build directory.
  # The builders end with `exit`: Nix kills a builder that has closed its output, and
  # chmod as the last process closes it shortly before it exits.
  wrapper-real-nix =
    pkgs.runCommand "check-wrapper-real-nix"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.util-linux
        ];
        cached = pnameApp {
          pname = "hello";
          flakeRef = "path:/build/flake";
          gcRoot = true;
        };
        broken = pnameApp {
          pname = "cowsay";
          flakeRef = "path:/build/flake";
        };
      }
      ''
        fail() { echo "FAIL: $1"; cat log; exit 1; }
        [ "$PWD" = /build ] || { mkdir -p /build && cd /build; }
        export HOME="$PWD/home" NIX_REMOTE=local NIX_STORE_DIR="$PWD/nix/store"
        export NIX_STATE_DIR="$PWD/nix/var" NIX_LOG_DIR="$PWD/nix/log" NIX_CONF_DIR="$PWD/nix/etc"
        unset XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR NIX_BUILD_TOP
        mkdir -p "$HOME" flake
        # Nix sees no network here and would not ask any cache by itself
        # A stock configuration does not have the features that flakes need
        settings="experimental-features =
        substitute = true
        sandbox = false
        require-sigs = false
        build-users-group ="
        export NIX_CONFIG="$settings
        substituters ="

        cat > flake/flake.nix <<EOF
        {
          nixConfig.extra-substituters = [ "file:///build/cache" ];
          outputs = _: {
            packages.${pkgs.stdenv.hostPlatform.system} =
              let
                app = name: script: derivation {
                  inherit name;
                  system = "${pkgs.stdenv.hostPlatform.system}";
                  builder = "$BASH";
                  PATH = "$PATH";
                  args = [ "-c" script ];
                };
              in
              {
                hello = app "hello" "[ ! -e /build/no-builds ] && mkdir -p \$out/bin && printf '#!$BASH\necho started\n' > \$out/bin/hello && chmod +x \$out/bin/hello && exit 0";
                cowsay = app "cowsay" "exit 1";
              };
          };
        }
        EOF

        # The user has agreed to use the cache of the flake
        mkdir -p "$HOME/.local/share/nix"
        echo '{"extra-substituters":{"file:///build/cache":true}}' > "$HOME/.local/share/nix/trusted-settings.json"

        # Fill the cache of the flake, then forget the package
        ! nix build path:/build/flake#hello --dry-run 2> log || fail "flakes should be off here"
        path=$(nix build --extra-experimental-features "nix-command flakes" path:/build/flake#hello --no-link --print-out-paths)
        nix copy --extra-experimental-features nix-command --to file:///build/cache "$path"
        nix-store --delete "$path"
        touch no-builds

        # The home directory still has the root, but this Nix does not know it
        root="$HOME/.local/share/deferred-apps/gcroots/hello"
        mkdir -p "$(dirname "$root")"
        ln -s "$path" "$root"

        # Only the flake knows the cache that has the package
        "$cached"/libexec/deferred-hello > stdout 2> log || fail "did not use the cache of the flake"
        cat log
        [ "$(cat stdout)" = started ] || fail "app did not start"
        [ "$(grep -c "Downloading hello: .* unpacked" log)" = 1 ] || fail "should show the size once"
        nix-store --query --roots "$path" | tee log
        grep -qF "$root" log || fail "Nix does not know the GC root"
        [ "$(ls -A "$(dirname "$root")")" = hello ] || fail "left something behind"

        # A cache that cannot be reached is not why a build fails
        export NIX_CONFIG="$settings
        substituters = http://127.0.0.1:9"
        status=0
        "$broken"/libexec/deferred-cowsay 2> log || status=$?
        cat log
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        grep -q "unable to download 'http://127.0.0.1:9" log || fail "the cache should be unreachable"
        grep -q "Could not download cowsay: .*it could not be built" log || fail "wrong cause"
        touch $out
      '';

  # A binary cache that has the package but does not deliver it
  wrapper-real-nix-broken-cache =
    pkgs.runCommand "check-wrapper-real-nix-broken-cache"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.python3Minimal
          pkgs.util-linux
        ];
        drvPath = packageApp { };
        server = pkgs.writeText "server.py" ''
          import http.server, pathlib, time

          class Handler(http.server.BaseHTTPRequestHandler):
              def do_GET(self):
                  file = pathlib.Path("cache" + self.path)
                  mode = pathlib.Path("mode").read_text().strip()
                  if not file.is_file():
                      return self.send_error(404)
                  data = file.read_bytes()
                  size = len(data)
                  if self.path.startswith("/nar/"):
                      if mode == "error":
                          return self.send_error(500)
                      if mode == "partial":
                          data = data[: size // 2]
                      if mode == "damaged":
                          data = data.replace(b"started", b"damaged")
                  self.send_response(200)
                  self.send_header("Content-Length", str(size))
                  self.end_headers()
                  if self.path.startswith("/nar/") and mode == "slow":
                      # Lix says only after a moment how much it expects
                      self.wfile.write(data[: size // 2])
                      time.sleep(1)
                      data = data[size // 2 :]
                  self.wfile.write(data)

          server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
          pathlib.Path("port").write_text(str(server.server_port))
          server.serve_forever()
        '';
      }
      ''
        fail() { echo "FAIL: $1"; cat log; exit 1; }
        export HOME="$PWD/home" NIX_REMOTE=local NIX_STORE_DIR="$PWD/nix/store"
        export NIX_STATE_DIR="$PWD/nix/var" NIX_LOG_DIR="$PWD/nix/log" NIX_CONF_DIR="$PWD/nix/etc"
        unset XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR NIX_BUILD_TOP
        mkdir -p "$HOME" app/bin
        settings="experimental-features = nix-command
        require-sigs = false
        build-users-group =
        download-attempts = 1
        substitute = true"
        export NIX_CONFIG="$settings
        substituters ="

        # Put a package into the cache and forget it
        printf '#!%s\necho started\n' "$BASH" > app/bin/fake
        chmod +x app/bin/fake
        # Large enough for messages about the progress
        head -c 1000000 /dev/zero > app/data
        path=$(nix-store --add app)
        nix copy --to "file://$PWD/cache?compression=none" "$path"
        nix-store --delete "$path"
        sed "s|/@store@/fake-out|$path|g" "$drvPath"/libexec/deferred-fake > wrapper
        chmod +x wrapper

        echo partial > mode
        python3 "$server" 2> server.log &
        for _ in $(seq 600); do [ -s port ] && break; sleep 0.1; done
        export NIX_CONFIG="$settings
        substituters = http://127.0.0.1:$(cat port)"

        expect() {
          status=0
          ./wrapper > stdout 2> log || status=$?
          cat log
          [ "$status" = 1 ] || fail "should exit with 1, got $status"
          grep -q "Downloading fake" log || fail "the cache should offer the package"
          grep -qF "Could not download fake: $1" log || fail "should say: $1"
        }
        expect "the download was interrupted"
        echo error > mode
        expect "the download was interrupted"
        echo damaged > mode
        expect "the downloaded data is damaged"

        # The same cache without the package
        mv cache/*.narinfo .
        mkdir empty-home
        status=0
        HOME="$PWD/empty-home" ./wrapper > stdout 2> log || status=$?
        cat log
        grep -q "it is not in any binary cache" log || fail "wrong cause"

        # And everything in order
        mv ./*.narinfo cache/
        echo slow > mode
        TERM=xterm script -qec ./wrapper /dev/null < /dev/null > log || fail "exit status $?"
        grep -q started log || fail "app did not start"
        grep -q "fake: [1-9][0-9]*%" log || fail "shows no progress"
        kill %1
        touch $out
      '';
}
