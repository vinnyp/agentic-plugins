# shellcheck shell=bash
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
