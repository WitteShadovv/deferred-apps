# shellcheck shell=bash
#
# Service side of programs.deferredApps.systemFetch, see
# ../modules/system-fetch.nix, which puts a "#!" line and these variables first:
#
#   REGISTRY    file with one app per line: name, store path, 1 for a GC root,
#               separated by tabs
#   CURRENT_REGISTRY
#               the registry of the running system, which can have changed since
#               this request started
#   STATE_DIR   directory of this service for locks and GC roots
#   TIMEOUT     seconds one download may take
#
# Usage:
#   system-fetch         serve one request: read an app name from stdin (the
#                        connection), answer "ok" or "error <reason>"
#   system-fetch clean   remove GC roots the registry no longer asks for
#
# The name comes from an untrusted user. It is only ever compared with the names
# in the registry; everything after that comparison uses administrator's data.
# What Nix prints goes to the journal and not to the user, since it can name
# internal servers.

set -euo pipefail
shopt -s nullglob

# Usage: lookup <name> <registry>    sets app_path and app_root
lookup() {
  local entry
  while IFS=$'\t' read -r entry app_path app_root; do
    if [[ "$entry" == "$1" ]]; then
      return 0
    fi
  done <"$2"
  return 1
}

# Usage: drop_stale_root <name> <registry>
#
# Remove the GC root of an app unless the registry asks for exactly this one.
drop_stale_root() {
  local link="$STATE_DIR/gcroots/$1"
  if ! lookup "$1" "$2" || [[ "$app_root" != 1 ]] || [[ "$(readlink "$link")" != "$app_path" ]]; then
    echo "removing the GC root of $1" >&2
    rm -f -- "$link"
  fi
}

# Usage: wants_root <name> <store path> <registry>
wants_root() {
  local app_path app_root
  lookup "$1" "$3" && [[ "$app_root" == 1 && "$app_path" == "$2" ]]
}

# Usage: answer <text>    the user may have hung up, which is no failure
#
# Closing a connection with unread input would discard the answer, so read what
# a client sent after the name. The usual client has sent nothing more and
# closed its side, so this does not wait.
answer() {
  local rest
  IFS= read -r -t 1 -N 65536 rest 2>/dev/null || true
  echo "$1" 2>/dev/null || true
}

refuse() {
  echo "refused: $1" >&2
  answer "error $1"
  exit 0
}

clean() {
  local link
  for link in "$STATE_DIR"/gcroots/*; do
    drop_stale_root "${link##*/}" "$REGISTRY"
  done
}

serve() {
  local name lock
  local -a args

  # One byte more than allowed, to notice names that are too long
  if ! IFS= read -r -t 10 -n 129 name; then
    refuse "no app name received"
  fi
  case "$name" in
  "" | [!A-Za-z0-9_]* | *[!A-Za-z0-9._+-]*) refuse "not a valid app name" ;;
  esac
  if ((${#name} > 128)); then
    refuse "not a valid app name"
  fi
  if ! lookup "$name" "$REGISTRY"; then
    refuse "this app is not on the administrator's list"
  fi

  # Only the first of several requests for an app downloads it
  exec {lock}>"$STATE_DIR/locks/$name"
  if ! flock -w "$TIMEOUT" "$lock"; then
    refuse "another download of this app takes too long"
  fi

  # After a switch, a newer request can have been first. The root is for its version then.
  if [[ "$app_root" == 1 && -r "$CURRENT_REGISTRY" ]] &&
    ! wants_root "$name" "$app_path" "$CURRENT_REGISTRY"; then
    app_root=0
  fi

  # A plain output path can only be substituted, never built. The root is made
  # by the same command, so that no garbage collection can come in between.
  args=(--realise "$app_path")
  if [[ "$app_root" == 1 ]]; then
    args+=(--add-root "$STATE_DIR/gcroots/$name")
  fi
  echo "fetching $name: $app_path" >&2
  if timeout --kill-after=10 "$TIMEOUT" nix-store "${args[@]}" </dev/null >/dev/null {lock}>&-; then
    # The administrator may have taken the app off the list in the meantime. The
    # cleanup of that switch came too early for a root made just now.
    if [[ "$app_root" == 1 && -r "$CURRENT_REGISTRY" ]]; then
      drop_stale_root "$name" "$CURRENT_REGISTRY"
    fi
    answer "ok"
  else
    answer "error the download failed, the system journal has the details"
    exit 1
  fi
}

# Whoever can open a lock file, even only for reading, can hold its lock and so
# block the app for everybody. Only this service may get at them.
(umask 077 && mkdir -p "$STATE_DIR/locks")
chmod 0700 "$STATE_DIR/locks"
mkdir -p "$STATE_DIR/gcroots"
case "${1:-serve}" in
clean) clean ;;
*) serve ;;
esac
