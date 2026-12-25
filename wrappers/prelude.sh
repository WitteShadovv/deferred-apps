# shellcheck shell=bash
#
# Start of every wrapper script. package.nix assembles a wrapper from:
#
#   #!/bin/sh
#   prelude.sh               this file
#   _deferred_NAME="value"   the configuration of the app, see `wrapperConfig`
#   directories.sh           where the files are
#   quick.sh                 only in package mode: starts an app that is there
#   running.sh               what others can know about a running download
#   common.sh                functions shared by both modes
#   open.sh                  only with openAfterDownload = "ask"
#   update.sh                only for packages with updates = "background"
#   package.sh or pname.sh   the code of the mode, ends by running `main`
#
# The wrapper is a bash script behind a /bin/sh shebang: /bin/sh exists on every
# system, and unlike a bash from the Nix store it does not add bash and glibc
# (~36 MiB) to the closure of the wrapper. If /bin/sh is not bash, hand over to
# the bash in PATH. Shells read scripts line by line, so a plain POSIX shell
# never sees the bash syntax further down.
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# Bash starts in POSIX mode when it is called "sh". Leaving that mode removes
# POSIXLY_CORRECT. The app gets it back if the user has exported it.
_deferred_POSIXLY_CORRECT="${POSIXLY_CORRECT@a}"
set +o posix

set -euo pipefail
