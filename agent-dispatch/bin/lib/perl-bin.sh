#!/usr/bin/env bash
# Sourceable Perl resolver; callers retain the result for the whole run.
dispatch_perl_bin() {
  local candidate
  for candidate in /usr/bin/perl "$(command -v perl 2>/dev/null)"; do
    [ -n "$candidate" ] || continue
    case "$candidate" in
      /*) ;;
      *) candidate="$(cd -P "$(dirname "$candidate")" && pwd)/$(basename "$candidate")" || continue ;;
    esac
    if "$candidate" -MMIME::Base64 -MDigest::SHA -e 'exit 0' >/dev/null 2>&1; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}
