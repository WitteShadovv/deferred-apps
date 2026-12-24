# shellcheck shell=bash
#
# keepCompressed: unpack the app from the archives that
# ../modules/keep-compressed.nix keeps on this computer, without a network. Only part of
# wrappers of apps with this option.
#
# The archives are a binary cache that the Nix daemon lets every user name as a source.
# The daemon checks the signatures as for a download. The directory is a read-only view.
#
# Configuration: _deferred_ARCHIVE_DIR

# Returns if the app is there, or if it has to be downloaded after all
#
# Usage: unpack_archives <arguments of the app>...
unpack_archives() {
  local title="$_deferred_NOTIFICATION_TITLE" body="$_deferred_NOTIFICATION_BODY"
  [ -e "$_deferred_ARCHIVE_DIR/ready/${_deferred_OUT_PATH##*/}" ] || return 0
  _deferred_UNPACKING=1
  lock_download "$@"
  if is_present "$_deferred_OUT_PATH"; then
    return 0
  fi
  note_launch "$@"

  open_log
  # Only this source: caches that do not answer would make it slow
  _deferred_NIX_OPTIONS=(--option substituters "file://$_deferred_ARCHIVE_DIR")
  if [ "$_deferred_MIN_FREE_SPACE_MB" -gt 0 ]; then
    look_up_size
    check_free_space
  fi
  _deferred_NOTIFICATION_BODY="Unpacking the copy on this computer..."
  announce_download
  if realise "$_deferred_OUT_PATH" || is_present "$_deferred_OUT_PATH"; then
    update_notification low "{app} is ready" "" --expire-time=2000
    return 0
  fi

  say "deferred-apps: The compressed copy of $_deferred_PNAME could not be used, so it has to be downloaded"
  # A FIFO that lets the service look for damage. Does not wait if it is full.
  if [ -p "$_deferred_ARCHIVE_DIR-check" ]; then
    echo | dd of="$_deferred_ARCHIVE_DIR-check" oflag=nonblock conv=nocreat,notrunc status=none 2>/dev/null || true
  fi
  _deferred_UNPACKING="" _deferred_NIX_OPTIONS=()
  _deferred_DOWNLOAD_SIZE="" _deferred_UNPACKED_SIZE="" _deferred_WILL_BUILD=""
  _deferred_NOTIFICATION_TITLE="$title" _deferred_NOTIFICATION_BODY="$body"
  release_lock
}
