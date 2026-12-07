#!/usr/bin/env bash
# Validate issue trailers without interpreting message text as shell input.
set -euo pipefail
set -f

classify() {
  local line=${1%$'\r'} key ref tracker='' candidate allowed rest
  local valid='^(Completes|Progresses):([ 	]+[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+)+[ 	]*$'
  local malformed='^[Cc][Oo][Mm][Pp][Ll][Ee][Tt][Ee][Ss][ 	]*:'
  local refs='^[Rr][Ee][Ff][Ss][ 	]*:'
  CLASS=other
  if [[ $line =~ $valid ]]; then
    key=${line%%:*}
    rest=${line#*:}
    allowed=1
    # Split only spaces and tabs, plus newlines in the tracker configuration.
    local IFS=$' \t\n'
    for ref in $rest; do
      candidate=${ref%#*}
      if [ -n "$tracker" ] && [ "$tracker" != "$candidate" ]; then allowed=0; fi
      tracker=$candidate
      if [ -n "${COMPLETES_TRACKERS:-}" ]; then
        local found=0
        for candidate in $COMPLETES_TRACKERS; do
          if [ "$candidate" = "$tracker" ]; then found=1; fi
        done
        if [ "$found" -eq 0 ]; then allowed=0; fi
      fi
    done
    if [ "$allowed" -eq 1 ]; then
      case "$key" in Completes) CLASS=completes ;; Progresses) CLASS=progresses ;; esac
      return
    fi
  fi
  if [[ $line =~ $malformed ]]; then CLASS=completes-malformed
  elif [[ $line =~ $refs ]]; then CLASS=refs
  fi
}

check_message() {
  local line sha=$1
  while IFS= read -r line || [ -n "$line" ]; do
    classify "$line"
    case "$CLASS" in
      completes-malformed|refs)
        printf '%s%s: %s\n' "${sha:+$sha: }" "$CLASS" "${line%$'\r'}" >&2
        printf '%s\n' 'use "Completes: <owner>/<repo>#<N>" for the change that finishes an issue, "Progresses: <owner>/<repo>#<N>" otherwise' >&2
        failed=1 ;;
    esac
  done
}

main() {
  [ "$#" -gt 0 ] || return 2
  case "$1" in
    --message-file) [ "$#" -eq 2 ] && [ -r "$2" ] || return 2 ;;
    --range) [ "$#" -eq 2 ] && [[ $2 == ?*..?* ]] || return 2 ;;
    --pr-env) [ "$#" -eq 1 ] || return 2 ;;
    *) return 2 ;;
  esac
  if [ -z "${COMPLETES_TRACKERS:-}" ]; then
    printf '%s\n' '::warning::COMPLETES_TRACKERS is not set; validating trailer structure only'
  fi
  local failed=0 sha message records
  case "$1" in
    --message-file) check_message '' < "$2" ;;
    --pr-env) check_message '' < <(printf '%s\n\n%s\n' "${PR_TITLE:-}" "${PR_BODY:-}") ;;
    --range)
      # Read each SHA separately so failures identify the offending commit.
      records=$(git log --format='%H' "$2" --) || return 2
      while IFS= read -r sha; do
        [ -n "$sha" ] || continue
        message=$(git log -1 --format=%B "$sha" --) || return 2
        check_message "$sha" <<< "$message"
      done <<< "$records" ;;
  esac
  return "$failed"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
