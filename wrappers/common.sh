# shellcheck shell=bash
#
# Functions shared by both modes.
#
# Keep stdout clean, it belongs to the app. Messages go to stderr.

# GC root directory for this user
GC_ROOT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/deferred-apps/gcroots"

notifications_enabled() {
  [ "$SHOW_NOTIFICATION" = "1" ] && command -v notify-send >/dev/null 2>&1
}

# Silent: without a desktop session (SSH, a console) notify-send only prints
# errors, which would bury the ones that matter.
#
# Usage: notify <urgency> <title> <body>
notify() {
  notify-send \
    --app-name="Deferred Apps" \
    --urgency="$1" \
    --icon="$ICON" \
    "$2" \
    "$3" >/dev/null 2>&1
}

# Tell the user that a download starts
notify_download() {
  if notifications_enabled; then
    # Substitute {app} with the actual app name
    notify low \
      "${NOTIFICATION_TITLE//\{app\}/"$PNAME"}" \
      "${NOTIFICATION_BODY//\{app\}/"$PNAME"}" &
  fi
}

# Report a failed launch and exit. Desktop launches have no visible stderr, so
# this also sends a notification.
#
# Usage: die <message> [<hint that only makes sense in the notification>]
die() {
  echo "deferred-apps: $1" >&2
  if notifications_enabled; then
    # Not in the background: some desktops kill what is left when we exit
    notify normal "Failed to start $PNAME" "$1${2:+ $2}" || true
  fi
  exit 1
}

# Protect store paths from garbage collection. Failing to do so is not fatal.
# For several paths, Nix names the roots <name>, <name>-2, ...
#
# Usage: add_gc_root <store path>...
add_gc_root() {
  if ! mkdir -p "$GC_ROOT_DIR" ||
    ! nix-store --add-root "$GC_ROOT_DIR/$PNAME" --indirect -r "$@" >/dev/null; then
    echo "deferred-apps: Could not create a GC root for $PNAME" >&2
  fi
}
