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
#   SLEEPING    exists while the computer goes to sleep
#   GC_ROOTS    directory for GC roots that stay when the folder is unmounted
#   KEEP        1 to make roots in GC_ROOTS
#   PARENT      directory of the folders
#
# Usage:
#   deferred-path fetch <name>   download what a folder shows
#   deferred-path refresh        after a switch: unmount folders that show an old
#                                version, and remove GC roots nobody asks for
#   deferred-path sleep          before the computer sleeps: stop downloads. As long
#                                as SLEEPING exists, no other one starts.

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
    elif [[ -e "$SLEEPING" ]]; then
      echo "$PARENT/$name: not downloaded now, the computer is going to sleep" >&2
      return 1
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

# Is there more than the automount? Unmounting that would switch the folder off.
is_mounted() {
  local -a fields
  while read -r -a fields; do
    if [[ "${fields[4]}" == "$1" && " ${fields[*]} " != *" - autofs "* ]]; then
      return 0
    fi
  done </proc/self/mountinfo
  return 1
}

# Unmount a folder that shows an old version. A program that reads it at this moment
# mounts it again before systemd has ended the service, and still gets the old version,
# so try again.
#
# Usage: replace <name> <store path that it shows>
replace() {
  local root="$RUNTIME/$1/root" try
  for ((try = 0; try < 100; try++)); do
    # Fails if a program has something open in it. "systemctl stop" would first stop
    # the services that use the folder.
    if is_mounted "$PARENT/$1" && ! umount "$PARENT/$1" && is_mounted "$PARENT/$1"; then
      return 1
    fi
    sleep 0.1
    [[ "$(readlink "$root")" == "$2" ]] || return 0
  done
  return 1
}

refresh() {
  local link name shown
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
    shown=$(readlink "$link") || continue
    if [[ "$shown" == "$(readlink "$PATHS/$name")" ]]; then
      continue
    fi
    if replace "$name" "$shown"; then
      echo "$PARENT/$name: the next program that reads it downloads the new version" >&2
    else
      echo "$PARENT/$name: in use, shows the old version until it was idle for a while" >&2
    fi
  done
}

# The kernel cannot freeze a program that waits for a folder, and without that the
# computer does not sleep
stop_downloads() {
  local unit units try quiet=5
  # The next access can cancel the stop of a service. That one then ends by itself,
  # because of SLEEPING. A program that got an error may read the next file or folder
  # right away, so wait until nothing has started for half a second.
  for ((try = 0; try < 50; try++)); do
    mapfile -t units < <(systemctl list-units --plain --no-legend --state=activating 'deferred-path-*.service')
    if [[ "${#units[@]}" -gt 0 ]]; then
      quiet=0
    elif [[ "$((quiet++))" -ge 5 ]]; then
      return 0
    fi
    for unit in "${units[@]%% *}"; do
      echo "stopping $unit before the computer sleeps, waiting programs get an error" >&2
      systemctl stop "$unit" || true
    done
    sleep 0.1
  done
}

case "$1" in
fetch) fetch "$2" ;;
refresh) refresh ;;
sleep) stop_downloads ;;
esac
