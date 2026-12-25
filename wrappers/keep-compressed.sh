# shellcheck shell=bash
#
# keepCompressed: keeps the packages of some apps on disk as compressed archives, so
# that their launchers can unpack them without a network. ../modules/keep-compressed.nix
# puts the configuration in front of this and runs it as a service after each switch,
# as a system user of its own.
#
# DIR is a binary cache of its own. The archives come from the configured binary caches
# as they are, with their signatures, so the Nix daemon can check them like a download:
#
#   nix-cache-info, <hash>.narinfo, nar/<hash>.nar   the binary cache
#   ready/<name of the store path>   the app can be unpacked. The lines say what that needs:
#       app <name>, nar <hash>, root <store path>, and at last: end
#   roots/                           links that protect paths of the system
#   checked                          when all archives were last read
#   work/                            unfinished downloads: their metadata, nar/, and in
#                                    <hash>.source where they come from. <hash>.damaged
#                                    exists if every download of it was damaged
#
# Paths that the running system contains are not archived. The links in roots/ keep them,
# also when a later system does not contain them any more, until the archives have
# caught up. So an app that was ready once stays ready.
#
# Launchers that could not unpack an archive write to a FIFO, which systemd passes as file
# descriptor 3. What they write is not used.
#
# What a binary cache answers is not trusted. Metadata is checked line by line, and only
# a file that this script wrote from the checked values is given to Nix, for the check of
# the signature, and used afterwards. So Nix cannot read it in another way. Nothing from
# it may become a part of a program (sed, awk, eval) or of an arithmetic expression
# before it was checked.
#
# Never fails because of the network: a unit that fails lets a rebuild fail.
#
# Configuration: TABLE (lines <app>, <store path>, <MiB that stay free>, separated by
# tabs), DIR, SYSTEM, STORE, RETRY_AFTER (seconds), PATIENCE (seconds for something small),
# NETRC_FILE (passwords for the caches, may be missing)

set -euo pipefail
shopt -s nullglob

WORK="${DIR:?}/work"
ROOTS_DIR="$DIR/roots"

NAME_RE='^[0-9a-z]{32}-[A-Za-z0-9+._?=-]+$'
# No zero in front: bash would read an octal number
SIZE_RE='^(0|[1-9][0-9]{0,14})$'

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

# Refuses everything that is not exactly as expected, also a key that comes twice.
#
# Usage: read_info <file>
# Results: INFO_PATH, INFO_URL, INFO_COMPRESSION, INFO_NAR_HASH, INFO_NAR_SIZE, INFO_REFS
# (names), INFO_SIGS, INFO_DERIVER, INFO_CA, INFO_SIZE (of the archive, or of the contents
# if the cache does not tell it), INFO_LIMIT (no archive of these contents is larger)
read_info() {
  local line key value item
  local line_re='^([A-Za-z]+):( (.*))?$' url_re='^[A-Za-z0-9][A-Za-z0-9._/?=&%+-]*$'
  local refs_re='^[A-Za-z0-9+._?= -]*$'
  local -A seen=()
  INFO_PATH="" INFO_URL="" INFO_COMPRESSION=bzip2 INFO_NAR_HASH="" INFO_NAR_SIZE=0
  INFO_REFS=() INFO_SIGS=() INFO_DERIVER="" INFO_CA="" INFO_SIZE=0 INFO_LIMIT=0
  [ -f "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ $line_re ]] || return 1
    key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[3]}"
    [ -z "${seen["$key"]:-}" ] || [ "$key" = Sig ] || return 1
    seen["$key"]=1
    case "$key" in
      StorePath)
        [[ $value == "$STORE/"* && ${value#"$STORE/"} =~ $NAME_RE ]] || return 1
        INFO_PATH="$value"
        ;;
      URL)
        [[ $value =~ $url_re && $value != *..* ]] || return 1
        INFO_URL="$value"
        ;;
      Compression)
        [[ $value =~ ^[a-z0-9]+$ ]] || return 1
        INFO_COMPRESSION="$value"
        ;;
      FileSize)
        [[ $value =~ $SIZE_RE ]] || return 1
        INFO_SIZE="$value"
        ;;
      NarHash)
        [[ $value =~ ^sha256[:-][A-Za-z0-9+/=]{43,64}$ ]] || return 1
        INFO_NAR_HASH="$value"
        ;;
      NarSize)
        [[ $value =~ $SIZE_RE ]] || return 1
        INFO_NAR_SIZE="$value"
        ;;
      References)
        [[ $value =~ $refs_re ]] || return 1
        IFS=' ' read -ra INFO_REFS <<<"$value"
        for item in "${INFO_REFS[@]}"; do
          [[ $item =~ $NAME_RE ]] || return 1
        done
        ;;
      Deriver)
        # Not signed, and only for information
        if [[ $value =~ $NAME_RE && $value == *.drv ]]; then INFO_DERIVER="$value"; fi
        ;;
      Sig)
        [[ $value =~ ^[[:graph:]]+:[A-Za-z0-9+/=]+$ ]] || return 1
        INFO_SIGS+=("$value")
        ;;
      CA)
        [[ $value =~ ^[a-z]+:[A-Za-z0-9:+/=-]+$ ]] || return 1
        INFO_CA="$value"
        ;;
        # Others exist, for example FileHash. write_info leaves them out.
    esac
  done <"$1"
  [ -n "$INFO_PATH" ] && [ -n "$INFO_URL" ] && [ -n "$INFO_NAR_HASH" ] || return 1
  [ "$INFO_NAR_SIZE" -gt 0 ] || return 1
  # The signature covers NarSize, but not FileSize. Compression can make a file slightly
  # larger.
  INFO_LIMIT=$((INFO_NAR_SIZE + INFO_NAR_SIZE / 50 + 65536))
  [ "$INFO_SIZE" -gt 0 ] || INFO_SIZE="$INFO_NAR_SIZE"
  [ "$INFO_SIZE" -le "$INFO_LIMIT" ] || INFO_SIZE="$INFO_LIMIT"
}

# Write the results of read_info, for an archive in nar/<hash>.nar.
#
# Usage: write_info <file>
write_info() {
  local item
  local -a lines=(
    "StorePath: $INFO_PATH"
    "URL: nar/$(hash_of "$INFO_PATH").nar"
    "Compression: $INFO_COMPRESSION"
    "FileSize: $INFO_SIZE"
    "NarHash: $INFO_NAR_HASH"
    "NarSize: $INFO_NAR_SIZE"
    "References: ${INFO_REFS[*]}"
  )
  [ -z "$INFO_DERIVER" ] || lines+=("Deriver: $INFO_DERIVER")
  for item in "${INFO_SIGS[@]}"; do lines+=("Sig: $item"); done
  [ -z "$INFO_CA" ] || lines+=("CA: $INFO_CA")
  printf '%s\n' "${lines[@]}" >"$1"
}

# Is there usable metadata of a store path? A crash can leave an empty file. The results
# are those of read_info.
#
# Usage: has_info <directory> <store path>
has_info() {
  read_info "$1/$(hash_of "$2").narinfo" && [ "$INFO_PATH" = "$2" ]
}

# Can curl read it, and is it safe in a configuration file of curl?
is_address() {
  [[ $1 =~ ^(https?|file)://[[:graph:]]+$ && $1 != *[\"\\]* ]]
}

# The binary caches of the system that curl can read
find_caches() {
  local cache
  local -a all=()
  CACHES=()
  # Not "for cache in $(...)": the shell would take a "?" for a pattern
  read -ra all < <(run_nix config show substituters) || true
  for cache in "${all[@]}"; do
    cache="${cache%%\?*}"
    cache="${cache%/}"
    ! is_address "$cache" || CACHES+=("$cache")
  done
}

# One download, as a part of the configuration for curl. "next" resets most options.
#
# Usage: request <address> <output file> <largest size> <seconds> [<option>]
request() {
  printf '%s\n' "url = \"$1\"" "output = \"$2\"" "max-filesize = $3" \
    silent location fail globoff 'proto = "=http,https,file"' 'proto-redir = "=http,https"' \
    'connect-timeout = 20' 'speed-limit = 1000' "speed-time = $PATIENCE" "max-time = $4" \
    'write-out = "%{exitcode} %{response_code} %{filename_effective}\n"' "${@:5}"
  if [ -r "${NETRC_FILE:-}" ]; then
    printf '%s\n' netrc-optional "netrc-file = \"$NETRC_FILE\""
  fi
  echo next
}

# Run the requests on stdin, which hides passwords in addresses. Prints
# "<exit code> <HTTP status> <output file>" for each one.
#
# Usage: transfer <how many at the same time> <largest size of any file>
transfer() {
  (
    # In case a server does not say how much it sends. Writing more is an error then,
    # and does not end the other downloads.
    trap '' XFSZ
    ulimit -f $(($2 / 1024 + 1)) || true
    # Without the "next" after the last one
    head -n -1 | curl --config - --parallel --parallel-max "$1" --silent || true
  )
}

# Is the metadata in WORK/new signed with a key that this system trusts? Only then can the
# archives be unpacked later.
is_trusted() {
  [ "${#TRUST[@]}" -gt 0 ] ||
    run_nix store verify --quiet --no-contents --store "file://$WORK/new" "$@" 2>/dev/null
}

# Get the metadata of store paths into WORK. Like Nix, ask the next cache if one does not
# have a path or has it without a trusted signature.
#
# Usage: fetch_infos <store path>...
# Results: UNREACHABLE (1 if a cache did not give a clear answer), MISSING (in no cache, or
# only without a trusted signature: then also in UNSIGNED)
fetch_infos() {
  local cache path hash code status file source new trusted size=1048576
  local -a left=("$@") rest found
  declare -gA UNSIGNED=()
  UNREACHABLE=""
  for cache in "${CACHES[@]}"; do
    [ "${#left[@]}" -gt 0 ] || break
    # A directory that is not mounted
    if [[ $cache == file://* && ! -e ${cache#file://}/nix-cache-info ]]; then
      UNREACHABLE=1
      continue
    fi
    local -A clear=() sources=()
    while read -r code status file; do
      case "$code:$status" in
        0:* | 37:* | 22:404 | 22:403 | 22:410) clear["${file##*/}"]=1 ;;
      esac
    done < <(
      for path in "${left[@]}"; do
        hash=$(hash_of "$path")
        rm -f -- "$WORK/${hash:?}.new"
        request "$cache/$hash.narinfo" "$WORK/$hash.new" "$size" "$PATIENCE"
      done | transfer 32 "$size"
    )
    rest=()
    found=()
    for path in "${left[@]}"; do
      hash=$(hash_of "$path")
      new="$WORK/$hash.new"
      if [ -n "${clear["$hash.new"]:-}" ] && [ ! -e "$new" ]; then
        rest+=("$path")
      # Something else can answer in place of the cache, for example a login page
      elif [ -n "${clear["$hash.new"]:-}" ] && read_info "$new" && [ "$INFO_PATH" = "$path" ] &&
        write_info "$WORK/new/$hash.narinfo"; then
        found+=("$path")
        sources["$hash"]="$cache/$INFO_URL"
        rm -f -- "${new:?}"
      else
        rm -f -- "${new:?}" "$WORK/new/${hash:?}.narinfo"
        UNREACHABLE=1
        rest+=("$path")
      fi
    done
    trusted=""
    [ "${#found[@]}" -eq 0 ] || ! is_trusted "${found[@]}" || trusted=1
    for path in "${found[@]}"; do
      hash=$(hash_of "$path")
      if [ -n "$trusted" ] || is_trusted "$path"; then
        source="${sources["$hash"]}"
        # Do not continue the file of another cache
        if [ "$(cat "$WORK/$hash.source" 2>/dev/null)" != "$source" ]; then
          rm -f -- "${WORK:?}/nar/${hash:?}.nar"
          echo "$source" >"$WORK/$hash.source"
        fi
        mv -fT -- "$WORK/new/$hash.narinfo" "$WORK/$hash.narinfo"
      else
        rm -f -- "${WORK:?}/new/${hash:?}.narinfo"
        UNSIGNED["$path"]=1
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
  local path hash ref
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
      has_info "$DIR" "$path" || has_info "$WORK" "$path" || unknown+=("$path")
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
      if ! has_info "$DIR" "$path"; then
        WANTED+=("$hash")
        if ! has_info "$WORK" "$path"; then
          UNREACHABLE=1 MISSING=("$path")
          return 1
        fi
      fi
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

# Metadata can state a wrong size, or none. Write down that of the complete file.
#
# Usage: correct_size <hash>
correct_size() {
  read_info "$WORK/$1.narinfo" || return 1
  INFO_SIZE=$(size_of "$WORK/nar/$1.nar")
  write_info "$WORK/$1.new" && mv -fT -- "$WORK/$1.new" "$WORK/$1.narinfo"
}

# Do not download a file again and again that is damaged in the cache.
#
# Usage: drop_download <hash>
drop_download() {
  rm -f -- "${WORK:?}/nar/${1:?}.nar" "${WORK:?}/${1:?}.narinfo"
  DAMAGED["$1"]=$((${DAMAGED["$1"]:-0} + 1))
  if [ "${DAMAGED["$1"]}" -ge 3 ]; then
    RETRY=""
    : >"$WORK/$1.damaged" || true
  fi
}

# Were all downloads of it damaged, in this run or in one of the last day? Everybody can
# start this service with a request, so a request is no reason to try again so soon.
#
# Usage: is_hopeless <hash>
is_hopeless() {
  local age
  [ "${DAMAGED["$1"]:-0}" -lt 3 ] || return 0
  [ -n "$REQUESTED" ] && [ -e "$WORK/$1.damaged" ] || return 1
  age=$(($(date +%s) - $(stat -c %Y -- "$WORK/$1.damaged")))
  [ "$age" -ge 0 ] && [ "$age" -lt 86400 ]
}

# Check signatures and contents of store paths in a binary cache on this computer. A small
# file can unpack to an endless one, or need more memory than this service may use. Then
# this fails, too.
#
# Usage: verify <size of the contents> <directory> <store path>...
verify() {
  timeout --kill-after=10 $((PATIENCE + $1 / 1048576)) \
    nix --offline --extra-experimental-features nix-command \
    store verify --quiet "${TRUST[@]}" --store "file://$2" "${@:3}"
}

# Complete the archives in WANTED and move them to DIR. An interrupted download goes on
# where it stopped.
#
# Usage: fetch_archives <app> <MiB that have to stay free>
# Results: PROBLEM and, if trying again can help, RETRY
fetch_archives() {
  local app="$1" reserve="$2" hash nar have missing=0 free code status file source largest=0
  local contents=0 most=0 bad=""
  local -a paths=() open=() files=()
  local -A limits=() claims=() answers=()

  RETRY=1
  for hash in "${WANTED[@]}"; do
    if is_hopeless "$hash"; then
      PROBLEM="a downloaded file is damaged"
      RETRY=""
      return 1
    elif ! read_info "$WORK/$hash.narinfo"; then
      PROBLEM="its metadata cannot be read"
      return 1
    fi
    paths+=("$INFO_PATH")
    contents=$((contents + INFO_NAR_SIZE))
    nar="$WORK/nar/$hash.nar"
    have=$(size_of "$nar")
    if [ "$have" -gt "$INFO_SIZE" ]; then
      rm -f -- "${nar:?}"
      have=0
    fi
    if [ "$have" -lt "$INFO_SIZE" ]; then
      open+=("$hash")
      limits["$hash"]=$((INFO_LIMIT - have))
      claims["$hash"]=$((INFO_SIZE - have))
      most=$((most + INFO_LIMIT - have))
      [ "$INFO_LIMIT" -le "$largest" ] || largest="$INFO_LIMIT"
      missing=$((missing + INFO_SIZE - have))
    fi
  done
  free=$(df -k --output=avail -- "$DIR" | tail -n 1)
  free="${free// /}"
  if ! [[ $free =~ $SIZE_RE ]] || [ $((free - missing / 1024)) -lt $((reserve * 1024)) ]; then
    PROBLEM="not enough free disk space: it needs $((missing / 1048576)) MiB, and $reserve MiB have to stay free"
    return 1
  fi
  # The signature does not cover the stated sizes. Accept larger files only if there is
  # enough space for them.
  if [ $((free - most / 1024)) -lt $((reserve * 1024)) ]; then
    for hash in "${open[@]}"; do limits["$hash"]="${claims["$hash"]}"; done
  fi

  if [ "${#open[@]}" -gt 0 ]; then
    say "$app: downloading $((missing / 1048576 + 1)) MiB"
    while read -r code status file; do
      file="${file##*/}"
      [ -z "$file" ] || answers["${file%.nar}"]="$code"
    done < <(
      for hash in "${open[@]}"; do
        source=$(cat -- "$WORK/$hash.source") || continue
        ! is_address "$source" ||
          request "$source" "$WORK/nar/$hash.nar" "${limits["$hash"]}" \
            $((3600 + ${limits["$hash"]} / 16384)) 'continue-at = "-"'
      done | transfer 4 "$largest"
    )
    for hash in "${open[@]}"; do
      code="${answers["$hash"]:-none}"
      if [ "$code" = 0 ] && correct_size "$hash"; then
        continue
      elif [ "$code" = 63 ]; then
        PROBLEM="a file is larger than it should be"
        drop_download "$hash"
        continue
      fi
      PROBLEM="${PROBLEM:-the download was interrupted}"
      # The next attempt asks all caches again, because this one can be gone for good. If
      # it answers, the download goes on where it stopped.
      rm -f -- "${WORK:?}/${hash:?}.narinfo"
      # The server cannot continue it, or does not have this file any more
      case "$code" in
        22 | 33 | 36) rm -f -- "${WORK:?}/nar/${hash:?}.nar" ;;
      esac
    done
    [ -z "$PROBLEM" ] || return 1
  fi

  say "$app: checking the archives"
  if ! verify "$contents" "$WORK" "${paths[@]}" >&2; then
    for hash in "${WANTED[@]}"; do
      if ! read_info "$WORK/$hash.narinfo" ||
        ! verify "$INFO_NAR_SIZE" "$WORK" "$INFO_PATH" 2>/dev/null; then
        drop_download "$hash"
        bad=1
      fi
    done
    if [ -n "$bad" ]; then
      PROBLEM="a downloaded file is damaged"
      return 1
    fi
  fi
  for hash in "${WANTED[@]}"; do
    files+=("$WORK/nar/$hash.nar" "$WORK/$hash.narinfo")
  done
  # The names must not reach the disk before the content
  PROBLEM="cannot write to $DIR"
  chmod 644 -- "${files[@]}" || return 1
  sync -- "${files[@]}" || return 1
  for hash in "${WANTED[@]}"; do
    mv -fT -- "$WORK/nar/$hash.nar" "$DIR/nar/$hash.nar" || return 1
    mv -fT -- "$WORK/$hash.narinfo" "$DIR/$hash.narinfo" || return 1
    rm -f -- "${WORK:?}/${hash:?}.source" "${WORK:?}/${hash:?}.damaged"
  done
  sync -- "$DIR/nar" "$DIR" || return 1
  RETRY="" PROBLEM=""
}

# Did a launcher, or somebody else, ask for a check?
is_requested() {
  [ "${LISTEN_FDS:-}" = 1 ] && read -r -t 0 -u 3
}

# Read all archives now and then, and after a launcher could not unpack one. Damaged ones
# go, so that they are downloaded again.
check_archives() {
  local file age status marker contents=0
  local -a paths=()
  age=$(($(date +%s) - $(stat -c %Y -- "$DIR/checked" 2>/dev/null || echo 0)))
  if [ "$age" -ge 0 ]; then
    # Everybody can ask for a check, so not too often
    [ "$age" -ge 600 ] || return 0
    # Otherwise after six days
    [ "$age" -ge 518400 ] || is_requested || return 0
  fi
  if is_requested; then
    read -r -t 1 -N 65536 -u 3 _ 2>/dev/null || true
  fi
  : >"$WORK/checked" || return 0
  for file in "$DIR/"*.narinfo; do
    if read_info "$file" && [ "$(hash_of "$INFO_PATH").narinfo" = "${file##*/}" ]; then
      paths+=("$INFO_PATH")
      contents=$((contents + INFO_NAR_SIZE))
    else
      rm -f -- "${file:?}"
    fi
  done
  if [ "${#paths[@]}" -gt 0 ]; then
    say "Checking the archives on this computer"
    if ! verify "$contents" "$DIR" "${paths[@]}" 2>/dev/null; then
      for file in "${paths[@]}"; do
        status=0
        has_info "$DIR" "$file" || true
        verify "$INFO_NAR_SIZE" "$DIR" "$file" 2>/dev/null || status=$?
        # Up to 7 is an answer of Nix. Otherwise it took too long (124) or was killed (137).
        # Within the same limits the archive was good before, so the computer is busy.
        if [ "$status" -gt 0 ] && [ "$status" -lt 8 ]; then
          echo "The archive of $file is damaged"
          file=$(hash_of "$file")
          rm -f -- "${DIR:?}/${file:?}.narinfo" "${DIR:?}/nar/${file:?}.nar"
          for marker in "${DIR:?}/ready/"*; do
            read_ready "$marker" || continue
            [[ " ${READY_NEEDS[*]} " != *" nar $file "* ]] || rm -f -- "${marker:?}"
          done
        fi
      done
    fi
  fi
  mv -fT -- "$WORK/checked" "$DIR/checked"
}

# Usage: keep_app <app> <store path> <MiB that have to stay free>
# Results: as fetch_archives
keep_app() {
  local app="$1" path="$2" root hash
  local -a lines
  RETRY="" PROBLEM=""
  if ! walk "$path"; then
    if [ -n "$UNREACHABLE" ]; then
      PROBLEM="not every binary cache could be reached"
      RETRY=1
      # Unfinished downloads can belong to paths that are not known now
      KEEP_WORK=1
    elif [ -n "${UNSIGNED["${MISSING[0]}"]:-}" ]; then
      PROBLEM="a part of it is not signed with a key that this system trusts"
    else
      PROBLEM="no binary cache of this system has ${MISSING[0]}"
    fi
    return 1
  fi
  for hash in "${WANTED[@]}"; do IN_WORK["$hash"]=1; done
  [ "${#WANTED[@]}" -eq 0 ] || fetch_archives "$app" "$3" || return 1
  if ! has_archives; then
    rm -f -- "${DIR:?}/ready/${path##*/}"
    PROBLEM="an archive on this computer is damaged"
    RETRY=1
    return 1
  fi

  for root in "${ROOTS[@]}"; do
    [ "$(readlink -- "$ROOTS_DIR/${root##*/}")" = "$root" ] ||
      nix-store --option substitute false --realise "$root" --add-root "$ROOTS_DIR/${root##*/}" \
        >/dev/null 2>&1 || true
  done
  # A switch and a garbage collection can have come in between
  if [ "${#ROOTS[@]}" -gt 0 ] && ! nix-store --check-validity "${ROOTS[@]}" 2>/dev/null; then
    PROBLEM="the system has changed in the meantime"
    RETRY=1
    return 1
  fi
  for root in "${ROOTS[@]}"; do
    if [ "$(readlink -- "$ROOTS_DIR/${root##*/}")" != "$root" ]; then
      PROBLEM="cannot protect $root from garbage collection"
      RETRY=1
      return 1
    fi
  done
  lines=("app $app")
  for hash in "${ARCHIVES[@]}"; do lines+=("nar $hash"); done
  for root in "${ROOTS[@]}"; do lines+=("root $root"); done
  if ! { printf '%s\n' "${lines[@]}" end >"$WORK/ready" && chmod 644 -- "$WORK/ready" &&
    sync -- "$WORK/ready" && mv -fT -- "$WORK/ready" "$DIR/ready/${path##*/}" &&
    sync -- "$DIR/ready"; }; then
    PROBLEM="cannot write to $DIR"
    RETRY=1
    return 1
  fi
}

# Usage: read_ready <file in ready/>
# Results: READY_APP, READY_NEEDS (lines). Returns 1 if the file is not complete.
read_ready() {
  local key value end=""
  READY_APP="" READY_NEEDS=()
  while read -r key value; do
    [ -z "$end" ] || return 1
    case "$key" in
      app) READY_APP="$value" ;;
      nar)
        [[ $value =~ ^[0-9a-z]{32}$ ]] || return 1
        READY_NEEDS+=("nar $value")
        ;;
      root)
        [[ ${value##*/} =~ $NAME_RE ]] || return 1
        READY_NEEDS+=("root ${value##*/}")
        ;;
      end) end=1 ;;
      *) return 1 ;;
    esac
  done <"$1"
  [ -n "$end" ]
}

# Remove what no app needs any more. The archives of an older version stay until those
# of the new one are complete, or it is clear that they cannot be had (GIVEN_UP).
clean_up() {
  local file name value app unclear=""
  local -A wanted=() pending=() used=()
  while IFS=$'\t' read -r app value _; do
    file="$DIR/ready/${value##*/}"
    wanted["${value##*/}"]="$app"
    { [ -f "$file" ] && read_ready "$file"; } || [ -n "${GIVEN_UP["$app"]:-}" ] || pending["$app"]=1
  done <"$TABLE"
  for file in "${DIR:?}/ready/"*; do
    name="${wanted["${file##*/}"]:-}"
    if read_ready "$file"; then
      if [ -z "$name" ] && [ -z "${pending["${READY_APP:--}"]:-}" ]; then
        rm -f -- "${file:?}"
      else
        for value in "${READY_NEEDS[@]}"; do used["$value"]=1; done
      fi
    # It is unknown what a file needs that is not complete. So nothing may go until it was
    # written again.
    elif [ -n "${pending["${name:--}"]:-}" ] || { [ -z "$name" ] && [ "${#pending[@]}" -gt 0 ]; }; then
      unclear=1
    else
      rm -f -- "${file:?}"
    fi
  done
  if [ -z "$unclear" ]; then
    for file in "${DIR:?}/"*.narinfo "${DIR:?}/nar/"*.nar; do
      value="${file##*/}"
      [ -n "${used["nar ${value%.nar*}"]:-}" ] || rm -f -- "${file:?}"
    done
    for file in "${ROOTS_DIR:?}/"*; do
      [ -n "${used["root ${file##*/}"]:-}" ] || rm -f -- "${file:?}"
    done
  fi
  # Unfinished downloads that nobody wants any more
  [ -z "$KEEP_WORK" ] || return 0
  for file in "${WORK:?}/nar/"* "${WORK:?}/new/"*.* "${WORK:?}/"*.*; do
    value="${file##*/}"
    [ -n "${IN_WORK["${value%%.*}"]:-}" ] || rm -f -- "${file:?}"
  done
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------

# One attempt for all apps. Returns 1 if another one can help.
keep_all() {
  local app path reserve again="" system problems="" info="$DIR/nix-cache-info"
  if ! { mkdir -p -- "$DIR/nar" "$DIR/ready" "$WORK/nar" "$WORK/new" "$ROOTS_DIR" &&
    chmod 700 -- "$WORK" && { [ -s "$info" ] || echo "StoreDir: $STORE" >"$info"; } &&
    cp -- "$info" "$WORK/nix-cache-info" && cp -- "$info" "$WORK/new/nix-cache-info"; }; then
    say "Cannot write to $DIR. Trying again later."
    return 1
  fi

  # The Nix daemon sees DIR as read-only and refuses it without the folders that Nix
  # creates in every binary cache. This creates them.
  run_nix store info --store "file://$DIR" >/dev/null 2>&1 || true

  CACHES=()
  TRUST=()
  [ "$(run_nix config show require-sigs)" != "false" ] || TRUST=(--no-trust)
  system=$(readlink -f -- "$SYSTEM")
  declare -gA IN_SYSTEM=()
  while read -r path; do IN_SYSTEM["$path"]=1; done < <(nix-store --query --requisites "$system")
  # Without the list, everything would be archived
  if [ "${#IN_SYSTEM[@]}" -eq 0 ]; then
    say "Cannot read the contents of the running system. Trying again later."
    return 1
  fi

  # GIVEN_UP: apps for which trying again does not help. IN_WORK: hashes of what is still
  # to be downloaded. KEEP_WORK: 1 if IN_WORK is not complete.
  declare -gA GIVEN_UP=() IN_WORK=()
  KEEP_WORK=1
  clean_up
  KEEP_WORK=""
  check_archives
  while IFS=$'\t' read -r app path reserve; do
    if keep_app "$app" "$path" "$reserve"; then
      echo "$app: ready"
    else
      echo "$app: not kept: $PROBLEM"
      problems+="$app: $PROBLEM. "
      again+="$RETRY"
      [ -n "$RETRY" ] || GIVEN_UP["$app"]=1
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
declare -A DAMAGED=()
REQUESTED=""
! is_requested || REQUESTED=1
while ! keep_all; do
  sleep "$delay"
  delay=$((delay * 2 < 900 ? delay * 2 : 900))
done
