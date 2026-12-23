# shellcheck shell=bash
#
# deferred-apps-fetch: ask the system fetch service for one app.
#
# This program has no privileges and is no security boundary: all checks are in
# the service. ../modules/system-fetch.nix puts a "#!" line, SOCKET and TIMEOUT
# (seconds to wait for an answer) first.

set -euo pipefail

if (($# != 1)) || [[ "$1" == -h || "$1" == --help ]]; then
  echo "Usage: deferred-apps-fetch NAME" >&2
  echo "Download an app from the administrator's list of deferred apps." >&2
  exit 2
fi

if [[ ! -S "$SOCKET" ]]; then
  echo "deferred-apps-fetch: The fetch service is not running." >&2
  exit 1
fi
if [[ ! -w "$SOCKET" ]]; then
  echo "deferred-apps-fetch: You may not use the fetch service. Ask your administrator." >&2
  exit 1
fi

# systemd closes a connection without an answer while too many are open
for ((try = 0; try < 30; try++)); do
  reply=$(printf '%s\n' "$1" | socat -t "$TIMEOUT" - "UNIX-CONNECT:$SOCKET" 2>&1) || true
  case "$reply" in
  ok) exit 0 ;;
  "error "*)
    echo "deferred-apps-fetch: $1: ${reply#error }" >&2
    exit 1
    ;;
  *" E connect("*)
    echo "deferred-apps-fetch: Could not reach the fetch service: ${reply##* E }" >&2
    exit 1
    ;;
  esac
  sleep 2
done
echo "deferred-apps-fetch: $1: The fetch service is busy or gave no answer. Try again later." >&2
exit 1
