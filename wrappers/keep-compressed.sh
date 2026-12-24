# shellcheck shell=bash
#
# keepCompressed: keeps the packages of some apps on disk as compressed archives, so
# that their launchers can unpack them without a network. ../modules/keep-compressed.nix
# puts the configuration in front of this and runs it as a service after each switch.
#
# DIR is a binary cache of its own. The archives come from the configured binary caches
# as they are, with their signatures, so the Nix daemon can check them like a download:
#
#   nix-cache-info, <hash>.narinfo, nar/<hash>.nar   the binary cache
#   ready/<name of the store path>   the app can be unpacked. The lines say what that needs:
#       app <name>, nar <hash>, root <store path>
#   work/                            unfinished downloads
#
# Paths that the running system contains are not archived. Links in ROOTS_DIR keep them,
# also when a later system does not contain them any more, until the archives have
# caught up. So an app that was ready once stays ready.
#
# Never fails because of the network: a unit that fails lets a rebuild fail.
#
# Configuration: TABLE (lines <app>, <store path>, <MiB that stay free>, separated by
# tabs), DIR, ROOTS_DIR, SYSTEM, STORE, RETRY_AFTER (seconds)

set -euo pipefail
shopt -s nullglob

WORK="${DIR:?}/work"

say() {
  echo "$1"
  if [ -n "${NOTIFY_SOCKET:-}" ]; then
    systemd-notify --status="$1" || true
  fi
}

# None of these commands needs the network. Without --offline, each one warns if there is
# none.
run_nix() {
  nix --offline --extra-experimental-features nix-command "$@"
}

hash_of() {
  local name="${1##*/}"
  echo "${name:0:32}"
}

# ----------------------------------------------------------------------------
# Metadata
# ----------------------------------------------------------------------------

# Usage: read_info <file>
# Results: INFO_PATH, INFO_URL, INFO_REFS, INFO_SIZE (of the archive), INFO_GUESSED (1 if
# the cache does not tell it, so that INFO_SIZE is that of the contents)
read_info() {
  local key value
  INFO_PATH="" INFO_URL="" INFO_SIZE="" INFO_GUESSED="" INFO_REFS=()
  while IFS=' ' read -r key value; do
    case "$key" in
      StorePath:) INFO_PATH="$value" ;;
      URL:) INFO_URL="$value" ;;
      FileSize:) INFO_SIZE="$value" INFO_GUESSED="" ;;
      NarSize:) [ -n "$INFO_SIZE" ] || INFO_SIZE="$value" INFO_GUESSED=1 ;;
      References:) read -ra INFO_REFS <<<"$value" ;;
    esac
  done <"$1"
  [[ $INFO_SIZE =~ ^[0-9]{1,15}$ ]]
}

# The binary caches of the system that curl can read
find_caches() {
  local cache
  CACHES=()
  for cache in $(run_nix config show substituters); do
    cache="${cache%%\?*}"
    cache="${cache%/}"
    case "$cache" in
      *[\"\\]*) ;;
      http://* | https://* | file://*) CACHES+=("$cache") ;;
    esac
  done
}

# Run curl with a configuration on stdin, which hides passwords in addresses. Prints
# "<exit code> <HTTP status> <output file>" for each transfer.
transfer() {
  curl --config - "${NETRC[@]}" --parallel --silent --location --fail \
    --connect-timeout 20 --speed-limit 1 --speed-time 60 \
    --write-out '%{exitcode} %{response_code} %{filename_effective}\n' "$@" || true
}

# Get the metadata of store paths into WORK.
#
# Usage: fetch_infos <store path>...
# Results: UNREACHABLE (1 if a cache did not give a clear answer), MISSING (in no cache)
fetch_infos() {
  local cache path hash code status file source new
  local -a left=("$@") rest
  UNREACHABLE=""
  for cache in "${CACHES[@]}"; do
    [ "${#left[@]}" -gt 0 ] || break
    # A directory that is not mounted
    if [[ $cache == file://* && ! -e ${cache#file://}/nix-cache-info ]]; then
      UNREACHABLE=1
      continue
    fi
    local -A clear=()
    while read -r code status file; do
      case "$code:$status" in
        0:* | 37:* | 22:404 | 22:403 | 22:410) clear["${file##*/}"]=1 ;;
      esac
    done < <(
      for path in "${left[@]}"; do
        hash=$(hash_of "$path")
        printf 'url = "%s/%s.narinfo"\noutput = "%s/%s.new"\n' "$cache" "$hash" "$WORK" "$hash"
      done | transfer --parallel-max 32
    )
    rest=()
    for path in "${left[@]}"; do
      hash=$(hash_of "$path")
      new="$WORK/$hash.new"
      if [ -n "${clear["$hash.new"]:-}" ] && [ ! -e "$new" ]; then
        rest+=("$path")
      # Something else can answer in place of the cache, for example a login page
      elif [ -n "${clear["$hash.new"]:-}" ] && read_info "$new" && [ "$INFO_PATH" = "$path" ] &&
        [[ $INFO_URL =~ ^[A-Za-z0-9][A-Za-z0-9._/?=\&%+-]*$ && $INFO_URL != *..* ]]; then
        source="$cache/$INFO_URL"
        # Do not continue the file of another cache
        if [ "$(cat "$WORK/$hash.source" 2>/dev/null)" != "$source" ]; then
          rm -f -- "${WORK:?}/nar/${hash:?}.nar"
          echo "$source" >"$WORK/$hash.source"
        fi
        # The signature does not cover this line
        sed "s|^URL: .*|URL: nar/$hash.nar|" "$new" >"$WORK/$hash.narinfo"
        rm -f -- "${new:?}"
      else
        rm -f -- "${new:?}"
        UNREACHABLE=1
        rest+=("$path")
      fi
    done
    left=("${rest[@]}")
  done
  MISSING=("${left[@]}")
}

# Find what an app needs in addition to the system.
#
# Usage: walk <store path>
# Results: ARCHIVES (hashes), WANTED (hashes that are not in DIR yet), ROOTS (paths of
# the system that the archives refer to), and those of fetch_infos if it fails
walk() {
  local path hash file ref
  local -a level=("$1") next unknown
  local -A seen=(["$1"]=1)
  ARCHIVES=() WANTED=() ROOTS=()
  while [ "${#level[@]}" -gt 0 ]; do
    unknown=()
    next=()
    for path in "${level[@]}"; do
      if [ -n "${IN_SYSTEM["$path"]:-}" ]; then
        ROOTS+=("$path")
        continue
      fi
      next+=("$path")
      hash=$(hash_of "$path")
      [ -f "$DIR/$hash.narinfo" ] || [ -f "$WORK/$hash.narinfo" ] || unknown+=("$path")
    done
    if [ "${#unknown[@]}" -gt 0 ]; then
      [ "${#CACHES[@]}" -gt 0 ] || find_caches
      fetch_infos "${unknown[@]}"
      [ "${#MISSING[@]}" -eq 0 ] || return 1
    fi
    level=()
    for path in "${next[@]}"; do
      hash=$(hash_of "$path")
      ARCHIVES+=("$hash")
      file="$DIR/$hash.narinfo"
      if [ ! -f "$file" ]; then
        WANTED+=("$hash")
        file="$WORK/$hash.narinfo"
      fi
      read_info "$file" || true
      for ref in "${INFO_REFS[@]}"; do
        ref="$STORE/$ref"
        [ -z "${seen["$ref"]:-}" ] || continue
        seen["$ref"]=1
        level+=("$ref")
      done
    done
  done
}

# ----------------------------------------------------------------------------
# Archives
# ----------------------------------------------------------------------------

size_of() {
  stat -c %s -- "$1" 2>/dev/null || echo 0
}

# Is everything in ARCHIVES in DIR? If not, the next attempt gets it again.
has_archives() {
  local hash result=0
  for hash in "${ARCHIVES[@]}"; do
    if ! read_info "$DIR/$hash.narinfo" || [ "$(size_of "$DIR/nar/$hash.nar")" != "$INFO_SIZE" ]; then
      rm -f -- "${DIR:?}/${hash:?}.narinfo"
      result=1
    fi
  done
  return "$result"
}

paths_of() {
  local hash
  for hash; do
    read_info "$WORK/$hash.narinfo" || true
    echo "$INFO_PATH"
  done
}

# Complete the archives in WANTED and move them to DIR. An interrupted download goes on
# where it stopped.
#
# Usage: fetch_archives <app> <MiB that have to stay free>
# Results: PROBLEM and, if trying again can help, RETRY
fetch_archives() {
  local app="$1" reserve="$2" hash nar have missing=0 free code status file
  local -a trust=() paths open=() files=()
  mapfile -t paths < <(paths_of "${WANTED[@]}")
  # Before the download: only what a key of this system has signed can be unpacked later
  if [ "$(run_nix config show require-sigs)" = "false" ]; then
    trust=(--no-trust)
  elif ! run_nix store verify --quiet --no-contents --store "file://$WORK" "${paths[@]}" >&2; then
    # Another cache can have a signed copy next time
    for hash in "${WANTED[@]}"; do rm -f -- "${WORK:?}/${hash:?}.narinfo"; done
    PROBLEM="a part of it is not signed with a key that this system trusts"
    return 1
  fi

  for hash in "${WANTED[@]}"; do
    read_info "$WORK/$hash.narinfo" || true
    nar="$WORK/nar/$hash.nar"
    have=$(size_of "$nar")
    if [ "$have" -gt "$INFO_SIZE" ]; then
      rm -f -- "${nar:?}"
      have=0
    fi
    if [ "$have" -lt "$INFO_SIZE" ]; then
      open+=("$hash")
      missing=$((missing + INFO_SIZE - have))
    fi
  done
  free=$(df -Pk -- "$DIR" | awk 'NR == 2 { print int($4 / 1024) }')
  if [ $((free - missing / 1048576)) -lt "$reserve" ]; then
    PROBLEM="not enough free disk space: it needs $((missing / 1048576)) MiB, and $reserve MiB have to stay free"
    RETRY=1
    return 1
  fi

  if [ "${#open[@]}" -gt 0 ]; then
    say "$app: downloading $((missing / 1048576 + 1)) MiB"
    while read -r code status file; do
      [ "$code" != 0 ] || continue
      PROBLEM="the download was interrupted"
      # The server cannot continue it, or does not have this file any more
      case "$code" in
        22 | 33 | 36) rm -f -- "${file:?}" "${WORK:?}/$(basename -- "${file:?}" .nar).narinfo" ;;
      esac
    done < <(
      for hash in "${open[@]}"; do
        printf 'url = "%s"\noutput = "%s"\n' "$(cat "$WORK/$hash.source")" "$WORK/nar/$hash.nar"
      done | transfer --parallel-max 4 --continue-at -
    )
    if [ -n "$PROBLEM" ]; then
      RETRY=1
      return 1
    fi
  fi

  for hash in "${WANTED[@]}"; do
    read_info "$WORK/$hash.narinfo" || true
    [ -z "$INFO_GUESSED" ] || echo "FileSize: $(size_of "$WORK/nar/$hash.nar")" >>"$WORK/$hash.narinfo"
    files+=("$WORK/nar/$hash.nar" "$WORK/$hash.narinfo")
  done
  say "$app: checking the archives"
  if ! run_nix store verify --quiet "${trust[@]}" --store "file://$WORK" "${paths[@]}" >&2; then
    for hash in "${WANTED[@]}"; do
      run_nix store verify --quiet "${trust[@]}" --store "file://$WORK" "$(paths_of "$hash")" 2>/dev/null ||
        rm -f -- "${WORK:?}/nar/${hash:?}.nar" "${WORK:?}/${hash:?}.narinfo"
    done
    PROBLEM="a downloaded file is damaged"
    RETRY=1
    return 1
  fi
  # The names must not reach the disk before the content
  chmod 644 -- "${files[@]}"
  sync -- "${files[@]}"
  for hash in "${WANTED[@]}"; do
    mv -fT -- "$WORK/nar/$hash.nar" "$DIR/nar/$hash.nar"
    mv -fT -- "$WORK/$hash.narinfo" "$DIR/$hash.narinfo"
    rm -f -- "${WORK:?}/${hash:?}.source"
  done
}

# Usage: keep_app <app> <store path> <MiB that have to stay free>
# Results: as fetch_archives
keep_app() {
  local app="$1" path="$2" root
  RETRY="" PROBLEM=""
  if ! walk "$path"; then
    if [ -n "$UNREACHABLE" ]; then
      PROBLEM="not every binary cache could be reached"
      RETRY=1
    else
      PROBLEM="no binary cache of this system has ${MISSING[0]}"
    fi
    return 1
  fi
  [ "${#WANTED[@]}" -eq 0 ] || fetch_archives "$app" "$3" || return 1
  if ! has_archives; then
    rm -f -- "${DIR:?}/ready/${path##*/}"
    PROBLEM="an archive on this computer is damaged"
    RETRY=1
    return 1
  fi

  for root in "${ROOTS[@]}"; do
    [ -L "$ROOTS_DIR/${root##*/}" ] || ln -s -- "$root" "$ROOTS_DIR/${root##*/}"
  done
  # A switch and a garbage collection can have come in between
  if [ "${#ROOTS[@]}" -gt 0 ] && ! nix-store --check-validity "${ROOTS[@]}" 2>/dev/null; then
    PROBLEM="the system has changed in the meantime"
    RETRY=1
    return 1
  fi
  {
    echo "app $app"
    [ "${#ARCHIVES[@]}" -eq 0 ] || printf 'nar %s\n' "${ARCHIVES[@]}"
    [ "${#ROOTS[@]}" -eq 0 ] || printf 'root %s\n' "${ROOTS[@]}"
  } >"$WORK/ready"
  chmod 644 -- "$WORK/ready"
  mv -fT -- "$WORK/ready" "$DIR/ready/${path##*/}"
}

# Remove what no app needs any more. The archives of an older version stay until those
# of the new one are complete.
clean_up() {
  local file key value app
  local -A wanted=() pending=() used=()
  while IFS=$'\t' read -r app value _; do
    wanted["${value##*/}"]=1
    [ -f "$DIR/ready/${value##*/}" ] || pending["$app"]=1
  done <"$TABLE"
  for file in "${DIR:?}/ready/"*; do
    read -r _ app <"$file" || app="-"
    if [ -z "${wanted["${file##*/}"]:-}" ] && [ -z "${pending["$app"]:-}" ]; then
      rm -f -- "${file:?}"
      continue
    fi
    while read -r key value; do
      used["$key ${value##*/}"]=1
    done <"$file"
  done
  for file in "${DIR:?}/"*.narinfo "${DIR:?}/nar/"*.nar; do
    value="${file##*/}"
    [ -n "${used["nar ${value%.nar*}"]:-}" ] || rm -f -- "${file:?}"
  done
  for file in "${ROOTS_DIR:?}/"*; do
    [ -n "${used["root ${file##*/}"]:-}" ] || rm -f -- "${file:?}"
  done
  # Of versions that nobody wants any more
  if [ "${#pending[@]}" -eq 0 ]; then
    rm -f -- "${WORK:?}/nar/"* "${WORK:?}/"*.*
  fi
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------

# One attempt for all apps. Returns 1 if another one can help.
keep_all() {
  local app path reserve again="" system problems="" info file
  mkdir -p -- "$DIR/nar" "$DIR/ready" "$WORK/nar" "$ROOTS_DIR"
  chmod 700 -- "$WORK"
  info="$DIR/nix-cache-info"
  [ -f "$info" ] || printf 'StoreDir: %s\n' "$STORE" >"$info"

  CACHES=()
  NETRC=()
  file=$(run_nix config show netrc-file)
  [ ! -r "$file" ] || NETRC=(--netrc-optional --netrc-file "$file")
  system=$(readlink -f -- "$SYSTEM")
  declare -gA IN_SYSTEM=()
  while read -r path; do IN_SYSTEM["$path"]=1; done < <(nix-store --query --requisites "$system")
  # Without the list, everything would be archived
  if [ "${#IN_SYSTEM[@]}" -eq 0 ]; then
    say "Cannot read the contents of the running system. Trying again later."
    return 1
  fi

  clean_up
  cp -- "$info" "$WORK/nix-cache-info"
  while IFS=$'\t' read -r app path reserve; do
    if keep_app "$app" "$path" "$reserve"; then
      echo "$app: ready"
    else
      echo "$app: not kept: $PROBLEM"
      problems+="$app: $PROBLEM. "
      again+="$RETRY"
    fi
  done <"$TABLE"
  clean_up
  [ "$(readlink -f -- "$SYSTEM")" = "$system" ] || return 1

  if [ -n "$again" ]; then
    say "${problems}Trying again later."
    return 1
  fi
  say "${problems:-All apps are ready. }$(du -sh -- "$DIR" | cut -f 1) on disk"
}

umask 022
delay="$RETRY_AFTER"
while ! keep_all; do
  sleep "$delay"
  delay=$((delay * 2 < 900 ? delay * 2 : 900))
done
