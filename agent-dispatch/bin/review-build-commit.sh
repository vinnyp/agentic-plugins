#!/usr/bin/env bash
# Commit only the BUILD task's declared changes; never push.
set -Eeo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE CDPATH
unset GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
export GIT_LITERAL_PATHSPECS=1
usage() { echo 'Usage: review-build-commit.sh --paths-file <file> --message <text> [--preexisting-file <file>] [--log <path>] [--base <rev>] | review-build-commit.sh --baseline <file>'; }
error() { echo "REVIEW_BUILD_COMMIT kind=error reason=$1"; echo "REVIEW_BUILD_COMMIT kind=error reason=$1" >&2; exit "${2:-17}"; }
bad() { usage >&2; error usage 2; }
trap 'error internal' ERR
_src=${BASH_SOURCE[0]}
while [ -L "$_src" ]; do
  _dir=$(cd -P "$(dirname "$_src")" && pwd)
  _src=$(readlink "$_src")
  case "$_src" in /*) ;; *) _src=$_dir/$_src ;; esac
done
bin_dir=$(cd -P "$(dirname "$_src")" && pwd)
paths_file='' message='' preexisting_file='' log='' base='' baseline=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --help) usage; exit 0 ;;
    --paths-file|--message|--preexisting-file|--log|--base|--baseline)
      [ "$#" -ge 2 ] && [ -n "$2" ] || bad
      case "$1" in
        --paths-file) paths_file=$2 ;; --message) message=$2 ;;
        --preexisting-file) preexisting_file=$2 ;; --log) log=$2 ;; --base) base=$2 ;; --baseline) baseline=$2 ;;
      esac
      shift 2 ;;
    *) bad ;;
  esac
done
if [ -n "$baseline" ]; then
  [ -z "$paths_file$message$preexisting_file$log$base" ] || bad
else
  [ -n "$paths_file" ] && [ -n "$message" ] || bad
fi
declared=() preexisting=() changed=() staged=() selected=()
valid_path() {
  case "$1" in ''|/*|*$'\t'*|*$'\n'*|..|../*|*/../*|*/..) return 1 ;; esac
  # Reject aliases that could bypass exact matching or mean the whole checkout.
  case "$1" in .|./*|*/./*|*/.|*//*) return 1 ;; esac
}
read_paths() {
  local file=$1 target=$2 line
  [ -r "$file" ] || bad
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'|'# '*) continue ;; esac
    valid_path "$line" || bad
    if [ "$target" = declared ]; then declared+=("$line"); else preexisting+=("$line"); fi
  done < "$file"
}
if [ -z "$baseline" ]; then
  read_paths "$paths_file" declared
  [ "${#declared[@]}" -gt 0 ] || bad
  if [ -n "$preexisting_file" ]; then read_paths "$preexisting_file" preexisting; fi
fi
case "$log" in ''|/*) : ;; *) log=$PWD/$log ;; esac
case "$baseline" in ''|/*) : ;; *) baseline=$PWD/$baseline ;; esac
root=$(git rev-parse --show-toplevel 2>/dev/null) || error not-work-tree
cd "$root"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-build-commit.XXXXXX") || error temporary-directory
[ -n "$tmp" ] || error temporary-directory
trap 'rm -rf "$tmp"' EXIT
# One status parser serves baseline capture and commit validation, including rename sources.
git status --porcelain=v1 -z --untracked-files=all > "$tmp/status" || error status-failed
while IFS= read -r -d '' entry; do
  code=${entry:0:2}; path=${entry:3}
  changed+=("$path")
  case "$code" in ' '?|'??') : ;; *) staged+=("$path") ;; esac
  case "$code" in *R*|*C*)
    IFS= read -r -d '' source || error status-failed
    changed+=("$source")
    case "$code" in ' '*) : ;; *) staged+=("$source") ;; esac ;;
  esac
done < "$tmp/status"
if [ -n "$baseline" ]; then
  for path in "${changed[@]}"; do
    case "$path" in *$'\n'*|*$'\t'*|'#'*) bad ;; esac
  done
  : > "$tmp/baseline"
  if [ "${#changed[@]}" -gt 0 ]; then printf '%s\n' "${changed[@]}" > "$tmp/baseline"; fi
  cat "$tmp/baseline" > "$baseline" || error baseline-write-failed
  exit 0
fi
branch=$(git symbolic-ref --quiet --short HEAD) || error refused-branch
default_ref=$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || :)
default=${default_ref#refs/remotes/origin/}
if [ -z "$default" ]; then default=$(git config --get init.defaultBranch || :); fi
case "$branch" in main|master) error refused-branch ;; esac
[ -z "$default" ] || [ "$branch" != "$default" ] || error refused-branch
if [ -n "$base" ]; then
  base=$(git merge-base HEAD "$base" 2>/dev/null) || error no-base
else
  target=
  if [ -n "$default" ]; then
    if git rev-parse --verify "refs/remotes/origin/$default^{commit}" >/dev/null 2>&1; then target=refs/remotes/origin/$default
    elif git rev-parse --verify "refs/heads/$default^{commit}" >/dev/null 2>&1; then target=refs/heads/$default; fi
  fi
  if [ -z "$target" ] || ! base=$(git merge-base HEAD "$target"); then
    echo 'No base resolves; pass --base <rev>.' >&2; error no-base
  fi
fi
local_log=0
if [ -n "$log" ]; then
  [ -x "$bin_dir/review-log-status" ] || error log-status-missing
  log_dir=$(cd "$(dirname "$log")" && pwd -P) || error log-missing
  log_abs=$log_dir/$(basename "$log")
  case "$log_abs" in "$root"/*) : ;; *) error log-outside-repo ;; esac
  if [ -L "$log" ]; then error log-outside-repo; fi
  log_rc=0
  log_state=$("$bin_dir/review-log-status" "$log") || log_rc=$?
  log_state=${log_state%%[[:space:]]*}
  case "$log_state:$log_rc" in
    ignored:4) local_log=1 ;;
    committed:0) : ;;
    untracked:3|staged:6)
      log_dir=$(cd "$(dirname "$log")" && pwd -P) || error log-missing
      log_abs=$log_dir/$(basename "$log")
      case "$log_abs" in "$root"/*) log_rel=${log_abs#"$root"/} ;; *) error log-outside-repo ;; esac
      valid_path "$log_rel" || bad
      declared+=("$log_rel") ;;
    *) error log-missing ;;
  esac
fi
matches() {
  local path=$1 entry
  shift
  for entry in "$@"; do
    case "$entry" in
      */) case "$path" in "$entry"*) return 0 ;; esac ;;
      *) [ "$path" != "$entry" ] || return 0 ;;
    esac
  done
  return 1
}
# Check the index first so an undeclared staged entry has its own diagnosis.
for path in "${staged[@]}"; do
  if ! matches "$path" "${declared[@]}"; then echo "$path" >&2; error index-not-clean; fi
done
failure=
for path in "${changed[@]}"; do
  if matches "$path" "${declared[@]}"; then
    if matches "$path" "${preexisting[@]}"; then echo "$path" >&2; failure='declared-path-was-dirty'
    else selected+=("$path"); fi
  elif matches "$path" "${preexisting[@]}"; then echo "preexisting: $path" >&2
  else echo "$path" >&2; [ -n "$failure" ] || failure=undeclared-change; fi
done
[ -z "$failure" ] || error "$failure"
reason=no-change
if [ "${#selected[@]}" -gt 0 ]; then
  # Keep the exact index snapshot: a failed hook must not discard pre-staged task work.
  index=$(git rev-parse --git-path index)
  cp "$index" "$tmp/index"
  for path in "${selected[@]}"; do
    # A staged deletion (including a rename source) is already absent from the index.
    if [ ! -e "$path" ] && [ ! -L "$path" ] && ! git ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then continue; fi
    if ! git add -- "$path"; then cp "$tmp/index" "$index"; error stage-failed; fi
  done
  if ! git commit -q -m "$message" > "$tmp/commit" 2>&1; then
    cp "$tmp/index" "$index"
    tail -n 30 "$tmp/commit" >&2
    error commit-failed
  fi
  reason=committed
fi
head=$(git rev-parse HEAD)
printf 'REVIEW_HEAD=%s\nREVIEW_RANGE=%s..%s\n' "$head" "$base" "$head"
if [ "$local_log" -eq 1 ]; then echo REVIEW_LOG=local-only; fi
echo "REVIEW_BUILD_COMMIT kind=ok reason=$reason"
