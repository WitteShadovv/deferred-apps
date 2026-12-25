# shellcheck shell=bash
_deferred_apps() {
  local current="${COMP_WORDS[COMP_CWORD]}" words
  if [ "$COMP_CWORD" -eq 1 ]; then
    words="status list size savings fetch stop sandbox clean rescue doctor --help"
  else
    case "${COMP_WORDS[1]}" in
      status | list) words="--json --online --help" ;;
      size) words="--all --json --help" ;;
      savings)
        # The names here are of installed apps, and finding them takes a while
        words="--all --min-size --check-cache --json --help" ;;
      fetch) words="--all --updates --help" ;;
      stop) words="--all --help" ;;
      sandbox)
        words="--help"
        [ "$COMP_CWORD" -eq 2 ] || words="on off ask" ;;
      clean) words="--stale --all --yes --help" ;;
      rescue) words="--impure --yes --help" ;;
      doctor) words="--json --online --help" ;;
      *) return ;;
    esac
    if [[ ${COMP_WORDS[1]} != @(savings|rescue) && $current != -* && $words != "on off ask" ]]; then
      words=$(deferred-apps __names 2>/dev/null)
    fi
  fi
  mapfile -t COMPREPLY < <(compgen -W "$words" -- "$current")
}
complete -F _deferred_apps deferred-apps
