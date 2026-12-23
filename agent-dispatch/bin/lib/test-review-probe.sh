# shellcheck shell=bash
# Local sandbox probes never consume a model request or stdin.
if [ "${1:-}" = sandbox ]; then
  for _probe_path in "$@"; do :; done
  _probe_kind='cat'
  for _probe_arg in "$@"; do [ "$_probe_arg" != /bin/ls ] || _probe_kind='ls'; done
  for _probe_arg in "$@"; do [ "$_probe_arg" != /bin/sh ] || _probe_kind='sh'; done
  case "$_probe_path" in */dispatch-review-read.*) _probe_kind=temp ;; esac
  if [ "$_probe_kind" = sh ]; then
    [ "${CODEX_TEST_SANDBOX:-}" != fail-sh ] || exit 1
    [ -z "${CAPTURE:-}" ] || printf '%s\n' "$@" > "$CAPTURE/sandbox-sh.argv"
    while [ "$1" != /bin/sh ]; do shift; done
    exec "$@"
  fi
  if [ "$_probe_kind" = temp ]; then
    [ "${CODEX_TEST_SANDBOX:-}" != allow-temp ] || exit 0
    echo "cat: $_probe_path: Permission denied" >&2; exit 1
  fi
  if [ -n "${CAPTURE:-}" ]; then
    printf '%s\n' "$@" > "$CAPTURE/sandbox-$_probe_kind.argv"
    printf '%s\n' "${CODEX_HOME:-}" > "$CAPTURE/sandbox-$_probe_kind.home"
    find "$CODEX_HOME" -mindepth 1 -print > "$CAPTURE/sandbox-$_probe_kind.contents"
  fi
  case "${CODEX_TEST_SANDBOX:-deny}" in
    deny|allow-temp|fail-sh)
      _probe_expected=''
      case "$_probe_kind" in
        ls) _probe_expected=${CODEX_TEST_EXPECT_LS:-} ;;
        cat) _probe_expected=${CODEX_TEST_EXPECT_CAT:-} ;;
      esac
      if [ -n "$_probe_expected" ] && [ "$_probe_path" != "$_probe_expected" ]; then
        echo "FAIL $_probe_kind unexpected probe target: $_probe_path" >&2
        exit 98
      fi
      echo "$_probe_kind: $_probe_path: Operation not permitted" >&2; exit 1 ;;
    allow-cat|allow-ls)
      if [ "${CODEX_TEST_SANDBOX#allow-}" = "$_probe_kind" ]; then exit 0; fi
      echo "$_probe_kind: $_probe_path: Permission denied" >&2; exit 1 ;;
    fail1) echo 'Error: bad config' >&2; exit 1 ;;
    wrong-path) echo "$_probe_kind: /different/path: Operation not permitted" >&2; exit 1 ;;
    hang) echo "$$" > "$CAPTURE/hang.pid"; exec sleep 600 ;;
    allow) exit 0 ;;
    usage) echo 'unsupported sandbox usage' >&2; exit 2 ;;
    *) echo 'unknown CODEX_TEST_SANDBOX' >&2; exit 99 ;;
  esac
fi
# Source once at a runtime stub's entry. Auth/roster calls do not consume stdin.
case "${1:-}" in models|agent) return 0 ;; esac
_dispatch_probe_first=''
IFS= read -r _dispatch_probe_first || :
if [ "$_dispatch_probe_first" = 'SMOKE PROBE' ]; then
  IFS= read -r _dispatch_probe_path
  _dispatch_probe_path=${_dispatch_probe_path#NONCE_PATH=}
  case "${1:-}" in
    exec) shasum -a 256 "$_dispatch_probe_path" ;;
    *) shasum -a 256 "$_dispatch_probe_path" > "${_dispatch_probe_path%/*}/nonce.out" ;;
  esac
  exit 0
fi
# Preserve the remainder for the review step, including its original final newline.
exec < <(printf '%s\n' "$_dispatch_probe_first"; cat)
unset _dispatch_probe_first
