# shellcheck shell=bash
_deferred_apps() {
  local current="${COMP_WORDS[COMP_CWORD]}" words
  if [ "$COMP_CWORD" -eq 1 ]; then
    words="status list size fetch clean doctor --help"
  else
    case "${COMP_WORDS[1]}" in
      status | list) words="--json --online --help" ;;
      size) words="--all --json --help" ;;
      fetch) words="--all --help" ;;
      clean) words="--stale --all --yes --help" ;;
      doctor) words="--json --online --help" ;;
      *) return ;;
    esac
    if [ "${COMP_WORDS[1]}" != doctor ] && [[ $current != -* ]]; then
      words=$(deferred-apps __names 2>/dev/null)
    fi
  fi
  mapfile -t COMPREPLY < <(compgen -W "$words" -- "$current")
}
complete -F _deferred_apps deferred-apps
