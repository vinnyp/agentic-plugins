#!/usr/bin/env bash
# Validate issue trailers without interpreting message text as shell input.
# COMPLETES_TRACKERS: whitespace/newline separated owner/repo values.
# Malformed Progresses: is deliberately other: it closes nothing, matching the closer.
# GitHub closing keywords (for example Fixes #N) are outside this check's scope.
set -euo pipefail
set -f

classify() {
  local line=${1%$'\r'} key ref tracker='' candidate allowed rest
  local valid='^(Completes|Progresses):([ 	]+[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+)+[ 	]*$'
  local malformed='^[Cc][Oo][Mm][Pp][Ll][Ee][Tt][Ee][Ss][ 	]*:'
  local refs='^[Rr][Ee][Ff][Ss][ 	]*:'
  CLASS=other
  REASON="bad structure"
  if [[ $line =~ $valid ]]; then
    key=${line%%:*}
    rest=${line#*:}
    allowed=1
    # Split only spaces and tabs, plus newlines in the tracker configuration.
    local IFS=$' \t\n'
    for ref in $rest; do
      candidate=${ref%#*}
      if [ -n "$tracker" ] && [ "$tracker" != "$candidate" ]; then allowed=0; REASON="trackers mixed on one line"; fi
      tracker=$candidate
      if [ -n "${COMPLETES_TRACKERS:-}" ]; then
        local found=0
        for candidate in $COMPLETES_TRACKERS; do
          if [ "$candidate" = "$tracker" ]; then found=1; fi
        done
        if [ "$found" -eq 0 ]; then allowed=0; [ "$REASON" = "trackers mixed on one line" ] || REASON="unknown tracker $tracker"; fi
      fi
    done
    if [ "$allowed" -eq 1 ]; then
      case "$key" in Completes) CLASS=completes ;; Progresses) CLASS=progresses ;; esac
      return
    fi
  fi
  if [[ $line =~ $malformed ]]; then CLASS=completes-malformed
  elif [[ $line =~ $refs ]]; then CLASS=refs; REASON="retired trailer"
  fi
}

check_message() {
  local line safe sha=$1
  while IFS= read -r line || [ -n "$line" ]; do
    classify "$line"
    case "$CLASS" in
      completes-malformed|refs)
        safe=$(printf '%s' "${line%$'\r'}" | LC_ALL=C tr '\000-\037\177' '?')
        printf '%s%s: %s (%s)\n' "${sha:+$sha: }" "$CLASS" "$safe" "$REASON" >&2
        printf '%s\n' 'use "Completes: <owner>/<repo>#<N>" for the change that finishes an issue, "Progresses: <owner>/<repo>#<N>" otherwise' >&2
        failed=1 ;;
    esac
  done < <(LC_ALL=C tr '\000' '?')
}

main() {
  [ "$#" -gt 0 ] || return 2
  case "$1" in
    --message-file) [ "$#" -eq 2 ] && [ -r "$2" ] || return 2 ;;
    --range) [ "$#" -eq 2 ] && [[ $2 == ?*..?* && $2 != -* ]] || return 2 ;;
    --push) [ "$#" -eq 3 ] && [[ $2 != -* && $3 != -* ]] || return 2 ;;
    --pr-env) [ "$#" -eq 1 ] || return 2
      [ -n "${PR_TITLE:-}" ] || { printf '%s\n' '::error::PR_TITLE is empty' >&2; return 2; } ;;
    *) return 2 ;;
  esac
  if [ -z "${COMPLETES_TRACKERS:-}" ]; then
    printf '%s\n' '::warning::COMPLETES_TRACKERS is not set; validating trailer structure only'
  fi
  local failed=0 sha message records count=0 rev
  rev=${2:-}
  if [ "$1" = --push ]; then
    if [[ $2 =~ ^0+$ ]] || ! git merge-base --is-ancestor "$2" "$3" 2>/dev/null || [ "$2" = "$3" ]; then
      rev=$3
      printf '::warning::push range could not be determined; checking %s only\n' "$3" >&2
    else
      rev=$2..$3
    fi
  fi
  case "$1" in
    --message-file) check_message '' < "$2" ;;
    --pr-env) check_message '' < <(printf '%s\n\n%s\n' "${PR_TITLE:-}" "${PR_BODY:-}") ;;
    --range|--push)
      # Read each SHA separately so failures identify the offending commit.
      if [[ $rev == *..* ]]; then
        records=$(git log --format='%H' --end-of-options "$rev" --) || return 2
      else
        records=$(git log -1 --format='%H' --end-of-options "$rev" --) || return 2
      fi
      [ -n "$records" ] || { printf '::error::no commits in %s; nothing evaluated\n' "$rev" >&2; return 2; }
      while IFS= read -r sha; do
        [ -n "$sha" ] || continue
        count=$((count + 1))
        message=$(git log -1 --format=%B --end-of-options "$sha" -- | LC_ALL=C tr '\000' '?') || return 2
        check_message "$sha" <<< "$message"
      done <<< "$records"
      [ "$failed" -ne 0 ] || printf 'checked %s commit(s)\n' "$count" ;;
  esac
  return "$failed"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
