#!/usr/bin/env bash
# Sourceable private review clone builder; preserves caller shell options.
[ -r "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/portable-stat.sh" ] || {
  echo "review-clone.sh: broken install: portable-stat.sh not readable" >&2
  return 2 2>/dev/null || exit 2
}
# shellcheck source=portable-stat.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/portable-stat.sh"
_REVIEW_CLONE_LOCAL_ENV_VARS=$(git rev-parse --local-env-vars 2>/dev/null)

_review_clone_git() (
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_PREFIX
  # Git supplies the whitespace-separated names of its repository-local variables.
  # shellcheck disable=SC2086
  unset $_REVIEW_CLONE_LOCAL_ENV_VARS
  export GIT_OPTIONAL_LOCKS=0
  git "$@"
)

_review_clone_reason() {
  REVIEW_CLONE_REASON=$1
  printf 'review-clone: %s\n' "$1" >&2
  return "${2:-3}"
}

review_clone_guarded_rm() {
  local parent=${1:-} path=${2:-} physical_parent physical_path_parent
  case "$path" in
    ''|*/|[!/]*) _review_clone_reason 'invalid removal path'; return 3 ;;
  esac
  case "$parent" in
    /*) ;;
    *) _review_clone_reason 'invalid removal parent'; return 3 ;;
  esac
  if [ -L "$path" ]; then _review_clone_reason 'symlink removal path'; return 3; fi
  case "${path##*/}" in
    dispatch-review-wt.*) ;;
    *) _review_clone_reason 'invalid removal basename'; return 3 ;;
  esac
  physical_parent=$(cd -P "$parent" 2>/dev/null && pwd -P) || {
    _review_clone_reason 'unreadable removal parent'; return 3;
  }
  physical_path_parent=$(cd -P "$(dirname "$path")" 2>/dev/null && pwd -P) || {
    _review_clone_reason 'unreadable path parent'; return 3;
  }
  if [ "$physical_parent" != "$physical_path_parent" ]; then
    _review_clone_reason 'different removal parent'; return 3
  fi
  rm -rf -- "$path" 2>/dev/null || { _review_clone_reason 'removal failed'; return 3; }
}

_review_clone_refs() {
  local refs
  refs=$(_review_clone_git -C "$1" for-each-ref --format='%(refname) %(objectname)' refs/heads refs/tags refs/remotes) || return 1
  printf '%s\n' "$refs" | sed '\|^refs/remotes/origin/HEAD |d'
}

# Only called after validating a destination safe for this build.
_review_clone_failed() {
  review_clone_guarded_rm "$2" "$3" 2>/dev/null || true
  _review_clone_reason "$1" 4
}

# The review worker invokes this entire operation in one bounded child that
# sources this library. Git statuses are mapped to library statuses below; a
# timeout belongs to the caller and must never become the rc-4 fallback.
# Arguments: source, destination, commit, mode, optional private scratch directory.
# Minimal bundles (including Git locks) and diagnostics use scratch, defaulting
# to the destination parent for existing callers.
review_clone_build() {
  local src=${1:-} dest=${2:-} sha=${3:-} parent common config key value
  local path attributes target source_refs dest_refs status mode attempt entry
  REVIEW_CLONE_SHA=''
  # Public output variable for sourced callers.
  # shellcheck disable=SC2034
  REVIEW_CLONE_REASON=''
  case "$dest" in
    ''|*/|[!/]*) _review_clone_reason 'invalid destination path'; return 3 ;;
  esac
  if [ -L "$dest" ] || [ -e "$dest" ]; then
    if [ ! -d "$dest" ] || [ -L "$dest" ] || [ ! -O "$dest" ]; then
      _review_clone_reason 'unsafe existing destination'; return 3
    fi
    mode=$(pstat_mode "$dest" 2>/dev/null) || mode=''
    if [ "$mode" != 700 ]; then
      _review_clone_reason 'destination mode is not 700'; return 3
    fi
    for entry in "$dest"/* "$dest"/.[!.]* "$dest"/..?*; do
      if [ -e "$entry" ] || [ -L "$entry" ]; then
        _review_clone_reason 'destination is not empty'; return 3
      fi
    done
  fi
  case "${dest##*/}" in
    dispatch-review-wt.*) ;;
    *) _review_clone_reason 'invalid destination basename'; return 3 ;;
  esac
  case "$src" in
    /*) ;;
    *) _review_clone_reason 'source is not an absolute work tree'; return 3 ;;
  esac
  if [ "$(_review_clone_git -C "$src" rev-parse --is-inside-work-tree 2>/dev/null)" != true ]; then
    _review_clone_reason 'source is not a work tree'; return 3
  fi
  parent=$(cd -P "$(dirname "$dest")" 2>/dev/null && pwd -P) || {
    _review_clone_reason 'unreadable destination parent'; return 3;
  }
  if [ -z "$sha" ]; then
    sha=$(_review_clone_git -C "$src" rev-parse --verify HEAD 2>/dev/null) || {
      _review_clone_failed 'unborn or unreadable HEAD' "$parent" "$dest"; return 4;
    }
  fi
  # Validate explicit pins as commits as well as implicit HEAD.
  sha=$(_review_clone_git -C "$src" rev-parse --verify "$sha^{commit}" 2>/dev/null) || {
    _review_clone_failed 'unborn or unreadable HEAD' "$parent" "$dest"; return 4;
  }
  config=$(_review_clone_git -C "$src" config --show-scope --get-regexp '^filter\.' 2>/dev/null) || {
    case $? in
      1) ;;
      *) _review_clone_failed 'unreadable filter config' "$parent" "$dest"; return 4 ;;
    esac
  }
  if printf '%s\n' "$config" | grep -Eq '^(local|worktree)[[:space:]]'; then
    _review_clone_failed 'local or worktree filter config' "$parent" "$dest"; return 4
  fi
  if _review_clone_git -C "$src" config --get extensions.partialclone >/dev/null 2>&1; then
    _review_clone_failed 'partial clone' "$parent" "$dest"; return 4
  fi
  config=$(_review_clone_git -C "$src" config --get-regexp '^remote\..*\.promisor$' 2>/dev/null) || {
    case $? in
      1) ;;
      *) _review_clone_failed 'unreadable promisor config' "$parent" "$dest"; return 4 ;;
    esac
  }
  while read -r key value; do
    [ -n "$key" ] || continue
    value=$(_review_clone_git -C "$src" config --bool --get "$key" 2>/dev/null) || {
      _review_clone_failed 'unreadable promisor config' "$parent" "$dest"; return 4;
    }
    if [ "$value" = true ]; then
      _review_clone_failed 'promisor remote' "$parent" "$dest"; return 4
    fi
  done <<< "$config"
  common=$(_review_clone_git -C "$src" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
    _review_clone_failed 'unreadable common directory' "$parent" "$dest"; return 4;
  }
  if [ -e "$common/lfs" ]; then
    _review_clone_failed 'LFS directory' "$parent" "$dest"; return 4
  fi
  if [ -f "$common/info/attributes" ]; then
    attributes=$(cat "$common/info/attributes" 2>/dev/null) || {
      _review_clone_failed 'unreadable info attributes' "$parent" "$dest"; return 4;
    }
    if printf '%s\n' "$attributes" | awk '!/^[[:space:]]*#/ && /(^|[[:space:]])-?filter=/ {f=1} END {exit !f}'; then
      _review_clone_failed 'filter in info attributes' "$parent" "$dest"; return 4
    fi
  fi
  _review_clone_git -C "$src" ls-tree -r -z --name-only "$sha" >/dev/null 2>&1 || {
    _review_clone_failed 'unreadable pinned tree' "$parent" "$dest"; return 4;
  }
  while IFS= read -r -d '' path; do
    case "$path" in .gitattributes|*/.gitattributes) ;; *) continue ;; esac
    attributes=$(_review_clone_git -C "$src" show "$sha:$path" 2>/dev/null) || {
      _review_clone_failed 'unreadable tree attributes' "$parent" "$dest"; return 4;
    }
    if printf '%s\n' "$attributes" | awk '!/^[[:space:]]*#/ && /(^|[[:space:]])-?filter=/ {f=1} END {exit !f}'; then
      _review_clone_failed 'filter in tree attributes' "$parent" "$dest"; return 4
    fi
  done < <(_review_clone_git -C "$src" ls-tree -r -z --name-only "$sha" 2>/dev/null)
  # Minimal mode shares the destination and suitability checks above with agy.
  # A HEAD-only bundle never imports unrelated refs or a live object alternate.
  if [ "${4:-}" = minimal ]; then
    local scratch=${5:-$parent}
    local bundle="$scratch/review.bundle" ref refs bundle_head
    if ! _review_clone_git -C "$src" bundle create "$bundle" HEAD 2>>"$scratch/clone.stderr" ||
       ! bundle_head=$(_review_clone_git -C "$src" bundle list-heads "$bundle" HEAD 2>>"$scratch/clone.stderr") ||
       [ "$bundle_head" != "$sha HEAD" ] ||
       ! _review_clone_git clone --quiet --no-tags "$bundle" "$dest" 2>>"$scratch/clone.stderr" ||
       ! chmod 700 "$dest" ||
       ! _review_clone_git -C "$dest" checkout --quiet --detach "$sha" 2>>"$scratch/clone.stderr" ||
       ! _review_clone_git -C "$dest" remote remove origin 2>>"$scratch/clone.stderr"; then
      rm -f "$bundle"
      _review_clone_failed 'minimal clone failed' "$parent" "$dest"; return 4
    fi
    rm -f "$bundle"
    refs=$(_review_clone_git -C "$dest" for-each-ref --format='%(refname)') || return 3
    while IFS= read -r ref; do
      [ -z "$ref" ] || _review_clone_git -C "$dest" update-ref -d "$ref" || return 3
    done <<< "$refs"
    REVIEW_CLONE_SHA=$sha
    return 0
  fi
  if ! _review_clone_git clone --quiet --local --no-checkout "$src" "$dest" 2>/dev/null ||
     ! chmod 700 "$dest" 2>/dev/null; then
    _review_clone_failed 'clone failed' "$parent" "$dest"; return 4
  fi
  _review_clone_git -C "$dest" remote set-head origin -d 2>/dev/null || true
  for attempt in 1 2 3; do
  if ! _review_clone_git -C "$dest" fetch --quiet --no-tags --prune --update-head-ok "$src" \
      '+refs/heads/*:refs/heads/*' '+refs/remotes/*:refs/remotes/*' '+refs/tags/*:refs/tags/*' 2>/dev/null; then
    _review_clone_failed 'ref mirror failed' "$parent" "$dest"; return 4
  fi
  if target=$(_review_clone_git -C "$src" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null); then
    _review_clone_git -C "$dest" symbolic-ref refs/remotes/origin/HEAD "$target" 2>/dev/null || {
      _review_clone_failed 'origin HEAD mirror failed' "$parent" "$dest"; return 4;
    }
  fi
  if ! _review_clone_git -C "$dest" remote set-url origin "$dest/.git/review-clone-disabled-remote" 2>/dev/null ||
     ! _review_clone_git -C "$dest" remote set-url --push origin "$dest/.git/review-clone-disabled-remote" 2>/dev/null ||
     ! _review_clone_git -C "$dest" checkout --quiet --detach "$sha" 2>/dev/null; then
    _review_clone_failed 'remote isolation or checkout failed' "$parent" "$dest"; return 4
  fi
  status=$(_review_clone_git -C "$dest" status --porcelain 2>/dev/null) || {
    _review_clone_failed 'status verification failed' "$parent" "$dest"; return 4;
  }
  if ! source_refs=$(_review_clone_refs "$src" 2>/dev/null) ||
     ! dest_refs=$(_review_clone_refs "$dest" 2>/dev/null); then
      _review_clone_failed 'ref verification failed' "$parent" "$dest"; return 4
  fi
  if [ -n "$status" ]; then
    _review_clone_failed 'dirty checkout or mismatched refs' "$parent" "$dest"; return 4
  fi
  [ "$source_refs" != "$dest_refs" ] || break
  if [ "$attempt" = 3 ]; then
    _review_clone_failed 'dirty checkout or mismatched refs' "$parent" "$dest"; return 4
  fi
  done
  # Public output variable for sourced callers.
  # shellcheck disable=SC2034
  REVIEW_CLONE_SHA=$sha
}
