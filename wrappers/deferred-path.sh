# shellcheck shell=bash
#
# Service side of programs.deferredApps.paths, see ../modules/deferred-paths.nix,
# which puts a "#!" line and these variables first:
#
#   PATHS       directory with one link per folder: its name, and the store path
#               it shows. This belongs to the running system, so it can change
#               during a download.
#   RECIPES     the same for the .drv files, only there with keepDrv
#   RUNTIME     directory with one directory per folder, which systemd removes
#               when the folder is unmounted. Its link "root" is a GC root, and
#               says which version is mounted.
#   GC_ROOTS    directory for GC roots that stay when the folder is unmounted
#   KEEP        1 to make roots in GC_ROOTS
#   PARENT      directory of the folders
#
# Usage:
#   deferred-path fetch <name>   download what a folder shows
#   deferred-path refresh        after a switch: unmount folders that show an old
#                                version, and remove GC roots nobody asks for
#   deferred-path sleep          before the computer sleeps: stop downloads

set -euo pipefail
shopt -s nullglob

# Usage: get <name> <store path>
get() {
  local root="$RUNTIME/$1/root" recipe
  # Valid paths need no network. A plain output path is never built.
  if nix-store --realise "$2" --add-root "$root" </dev/null >/dev/null; then
    return 0
  fi
  recipe=$(readlink "$RECIPES/$1") || {
    echo "$PARENT/$1: the download failed, see the messages of Nix above" >&2
    return 1
  }
  echo "$PARENT/$1: no binary cache delivered it, trying to build it" >&2
  nix-store --realise "$recipe" --add-root "$RUNTIME/$1/build" </dev/null >/dev/null
  nix-store --realise "$2" --add-root "$root" </dev/null >/dev/null
}

fetch() {
  local name="$1" path
  path=$(readlink "$PATHS/$name")
  while :; do
    if [[ -e "$path" ]]; then
      echo "$PARENT/$name: opening $path" >&2
    else
      echo "$PARENT/$name: downloading $path, programs that read the folder wait" >&2
    fi
    get "$name" "$path"
    # A switch in the meantime may want another version
    [[ "$(readlink "$PATHS/$name")" != "$path" ]] || break
    path=$(readlink "$PATHS/$name")
  done
  if [[ ! -d "$path" ]]; then
    echo "$PARENT/$name: $path is a file, only directories can be shown as a folder" >&2
    return 1
  fi
  if [[ "$KEEP" == 1 ]]; then
    nix-store --realise "$path" --add-root "$GC_ROOTS/$name" </dev/null >/dev/null
  fi
  echo "$PARENT/$name: ready" >&2
}

refresh() {
  local link name
  for link in "$GC_ROOTS"/*; do
    name="${link##*/}"
    if [[ "$KEEP" != 1 || "$(readlink "$link")" != "$(readlink "$PATHS/$name")" ]]; then
      echo "removing the GC root of $PARENT/$name" >&2
      rm -f -- "$link"
    fi
  done
  for link in "$RUNTIME"/*/root; do
    name="${link%/root}"
    name="${name##*/}"
    if [[ "$(readlink "$link")" == "$(readlink "$PATHS/$name")" ]]; then
      continue
    fi
    # Fails if a program has something open in it. "systemctl stop" would first stop
    # the services that use the folder.
    if umount "$PARENT/$name"; then
      echo "$PARENT/$name: the next program that reads it downloads the new version" >&2
    else
      echo "$PARENT/$name: in use, shows the old version until it was idle for a while" >&2
    fi
  done
}

# The kernel cannot freeze a program that waits for a folder, and without that the
# computer does not sleep
stop_downloads() {
  local unit
  while read -r unit _; do
    echo "stopping $unit before the computer sleeps, waiting programs get an error" >&2
    systemctl stop "$unit"
  done < <(systemctl list-units --plain --no-legend --state=activating 'deferred-path-*.service')
}

case "$1" in
fetch) fetch "$2" ;;
refresh) refresh ;;
sleep) stop_downloads ;;
esac
