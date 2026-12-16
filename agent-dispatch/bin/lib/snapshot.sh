#!/usr/bin/env bash
# Temporary commits for gates; no operation writes working files.
_snapshot_git() (
  local index=''
  if [ "${1:-}" = --index ]; then index=$2; shift 2; fi
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_PREFIX
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars 2>/dev/null)
  export GIT_OPTIONAL_LOCKS=0
  [ -z "$index" ] || export GIT_INDEX_FILE="$index"
  git -c core.hooksPath=/dev/null "$@"
)

# Run git with the snapshot environment isolation and hooks policy.
snapshot_git() {
  _snapshot_git "$@"
}

snapshot_recovery() {
  local saved=$1 wt=$2 slug=$3 first
  case "$saved" in
    refs/*) printf -v first 'git -C %q symbolic-ref HEAD %q' "$wt" "$saved" ;;
    *) printf -v first 'git -C %q update-ref --no-deref HEAD %q' "$wt" "$saved" ;;
  esac
  printf -v SNAPSHOT_RECOVERY '%s; git -C %q reset -q; git -C %q update-ref -d %q; git -C %q worktree unlock %q' \
    "$first" "$wt" "$wt" "refs/coding-dispatch/snapshots/$slug" "$wt" "$wt"
}
snapshot_warn() {
  printf 'if this run prints no DISPATCH_RESULT line, recover with: %s\n' "$SNAPSHOT_RECOVERY" >&2
  printf '%s\n' 'Recovery reset -q returns the index to HEAD and keeps working files; worker staging is lost.' >&2
}

# A concurrent owner may delete or replace the record before our CAS.
snapshot_delete_record() {
  local rc=0 current
  _snapshot_git -C "$1" update-ref -d "$2" "$3" && return 0
  _snapshot_git -C "$1" show-ref --verify --quiet "$2" || rc=$?
  case "$rc" in
    0) current=$(_snapshot_git -C "$1" rev-parse --verify "$2") || return 1
      [ "$current" != "$3" ] ;;
    1) return 0 ;;
    *) return 1 ;;
  esac
}

snapshot_restore() {
  local head tmp saved record rc=0
  case "${SNAPSHOT_SHA:-none}" in ''|none) return 0 ;; esac
  [ "${SNAPSHOT_RESTORED:-0}" = 0 ] || return 0
  head=$(_snapshot_git -C "$SNAPSHOT_WT" rev-parse HEAD) || return 1
  [ "$head" = "$SNAPSHOT_SHA" ] || return 2
  saved=$(cat "$SNAPSHOT_STATE/head.saved") || return 1
  tmp=$(mktemp "$SNAPSHOT_STATE/../index.restore.XXXXXX") || return 1
  if ! cp -p "$SNAPSHOT_STATE/index.saved" "$tmp" || ! mv -f "$tmp" "$SNAPSHOT_STATE/../index"; then
    rm -f "$tmp"; return 1
  fi
  case "$saved" in
    refs/*) _snapshot_git -C "$SNAPSHOT_WT" symbolic-ref HEAD "$saved" || return 1 ;;
    *) _snapshot_git -C "$SNAPSHOT_WT" update-ref --no-deref HEAD "$saved" || return 1 ;;
  esac
  _snapshot_git -C "$SNAPSHOT_WT" show-ref --verify --quiet "$SNAPSHOT_REF" || rc=$?
  case "$rc" in
    0)
      record=$(_snapshot_git -C "$SNAPSHOT_WT" rev-parse --verify "$SNAPSHOT_REF") || return 1
      if [ "$record" = "$SNAPSHOT_SHA" ]; then
        snapshot_delete_record "$SNAPSHOT_WT" "$SNAPSHOT_REF" "$SNAPSHOT_SHA" || return 1
      fi ;;
    1) ;;
    *) return 1 ;;
  esac
  if [ -f "$SNAPSHOT_STATE/../locked" ] && ! _snapshot_git -C "$SNAPSHOT_WT" worktree unlock "$SNAPSHOT_WT"; then
    _snapshot_git -C "$SNAPSHOT_WT" update-ref "$SNAPSHOT_REF" "$SNAPSHOT_SHA" '' || :
    return 1
  fi
  SNAPSHOT_RESTORED=1
}

snapshot_make() {
  SNAPSHOT_WT=$1 SNAPSHOT_REF="refs/coding-dispatch/snapshots/$3"
  SNAPSHOT_RESTORED=0
  SNAPSHOT_SHA=none
  local dir base saved tree stamp temp locked=0 recorded=0 moved=0 failed=0
  dir=$(_snapshot_git -C "$1" rev-parse --absolute-git-dir) || return 1
  if [ -f "$dir/locked" ]; then
    printf 'snapshot worktree %s was already locked\n' "$1" >&2
    SNAPSHOT_SHA=none
    return 1
  fi
  SNAPSHOT_STATE=$dir/coding-dispatch
  mkdir -p "$SNAPSHOT_STATE" || return 1
  printf '%s\n' "$3" > "$SNAPSHOT_STATE/slug" || return 1
  base=$(_snapshot_git -C "$1" rev-parse HEAD) || return 1
  saved=$(_snapshot_git -C "$1" symbolic-ref -q HEAD) || saved=$base
  printf '%s\n' "$saved" > "$SNAPSHOT_STATE/head.saved" || return 1
  cp -p "$dir/index" "$SNAPSHOT_STATE/index.saved" || return 1
  temp=$(mktemp "$dir/index.snapshot.XXXXXX") || return 1
  # Preserve the index timestamp: changing it can hide racily clean entries.
  cp -p "$dir/index" "$temp" || failed=1
  [ "$failed" = 1 ] || _snapshot_git --index "$temp" -C "$1" add -A -- :/ || failed=1
  [ "$failed" = 1 ] || tree=$(_snapshot_git --index "$temp" -C "$1" write-tree) || failed=1
  rm -f "$temp"
  [ "$failed" = 1 ] || stamp=$(_snapshot_git -C "$1" log -1 --format=%ct "$base") || failed=1
  if [ "$failed" = 0 ]; then
    SNAPSHOT_SHA=$(GIT_AUTHOR_NAME=coding-dispatch GIT_COMMITTER_NAME=coding-dispatch \
      GIT_AUTHOR_EMAIL=coding-dispatch@invalid GIT_COMMITTER_EMAIL=coding-dispatch@invalid \
      GIT_AUTHOR_DATE="@$stamp +0000" GIT_COMMITTER_DATE="@$stamp +0000" \
      _snapshot_git -C "$1" -c i18n.commitEncoding=UTF-8 commit-tree "$tree" -p "$base" --no-gpg-sign -m 'coding-dispatch snapshot') || failed=1
  fi
  if [ "$failed" = 0 ]; then
    snapshot_recovery "$saved" "$1" "$3"
    _snapshot_git -C "$1" worktree lock --reason "$SNAPSHOT_RECOVERY" "$1" && locked=1 || failed=1
  fi
  if [ "$failed" = 0 ]; then
    _snapshot_git -C "$1" update-ref "$SNAPSHOT_REF" "$SNAPSHOT_SHA" && recorded=1 || failed=1
  fi
  if [ "$failed" = 0 ]; then
    if [ -n "${4:-}" ]; then "$4" || :; fi
    snapshot_warn
    _snapshot_git -C "$1" update-ref --no-deref HEAD "$SNAPSHOT_SHA" && moved=1 || failed=1
  fi
  [ "$failed" = 1 ] || _snapshot_git -C "$1" read-tree "$SNAPSHOT_SHA" || failed=1
  if [ "$failed" = 1 ]; then
    if [ "$moved" = 1 ]; then
      snapshot_restore || return 3
    else
      [ "$locked" = 1 ] || SNAPSHOT_SHA=none
      [ "$recorded" = 0 ] || snapshot_delete_record "$1" "$SNAPSHOT_REF" "$SNAPSHOT_SHA" || return 3
      if [ "$locked" = 1 ] && ! _snapshot_git -C "$1" worktree unlock "$1"; then
        _snapshot_git -C "$1" update-ref "$SNAPSHOT_REF" "$SNAPSHOT_SHA" '' || :
        return 3
      fi
    fi
    SNAPSHOT_SHA=none
    return 1
  fi
}

snapshot_layout() {
  local parent=$1 slug=$2 name hash
  name=$(basename "$parent" | tr -cs 'A-Za-z0-9_-' '_') || return 1
  hash=$(printf '%s' "$parent" | md5_hex | cut -c1-8) || return 1
  SNAPSHOT_PATH="$(cd "$parent/.." && pwd -P)/.worktrees/${name}_${hash}/$slug"
}

# Scan context and blocked status are consumed by the dispatcher.
# shellcheck disable=SC2034
snapshot_scan() {
  local parent=$1 selected=${2:-} refs list ref sha slug expected creator match wt='' head='' branch='' locked=0 first=1 saved dir found line common
  # Public result read by the sourcing dispatcher.
  # shellcheck disable=SC2034
  SNAPSHOT_BLOCKED=0
  SNAPSHOT_SCAN_CONTEXT="record listing in $parent"
  refs=$(_snapshot_git -C "$parent" for-each-ref --format='%(refname) %(objectname)' refs/coding-dispatch/snapshots/) || return 1
  list=$(_snapshot_git -C "$parent" -c core.quotePath=false worktree list --porcelain) || return 1
  while read -r ref sha; do
    [ -n "$ref" ] || continue
    SNAPSHOT_SCAN_CONTEXT="$ref"
    slug=${ref#refs/coding-dispatch/snapshots/}
    found=0 first=1 wt='' head='' branch='' locked=0
    while IFS= read -r line; do
      case "$line" in
        'worktree '*) wt=${line#worktree } ;;
        'HEAD '*) head=${line#HEAD } ;;
        'branch '*) branch=${line#branch } ;;
        locked|locked\ *) locked=1 ;;
        '')
          match=0
          if [ "$first" = 0 ]; then
            # Any checkout can create a dispatch namespace; refs are shared.
            while IFS= read -r creator; do
              case "$creator" in
                'worktree '*)
                  # A prunable checkout cannot resolve its physical parent.
                  [ -d "${creator#worktree }/.." ] || continue
                  snapshot_layout "${creator#worktree }" "$slug" || return 1
                  expected=$SNAPSHOT_PATH
                  [ "$wt" != "$expected" ] || match=1 ;;
              esac
            done <<< "$list"
          fi
          if [ "$first" = 0 ] && [ "$match" = 0 ]; then
            if [ -d "$wt" ]; then
              if ! dir=$(_snapshot_git -C "$wt" rev-parse --absolute-git-dir); then
                printf 'snapshot scan skipped unrelated broken worktree: %s\n' "$wt" >&2
                first=0 wt='' head='' branch='' locked=0
                continue
              fi
              if [ -f "$dir/coding-dispatch/slug" ] && [ "$(cat "$dir/coding-dispatch/slug")" = "$slug" ]; then
                if { [ -z "$branch" ] && [ "$head" = "$sha" ]; } ||
                   { [ "$locked" = 1 ] && [ -f "$dir/coding-dispatch/head.saved" ]; }; then match=1; fi
              fi
            fi
          fi
          if [ "$match" = 1 ]; then
            SNAPSHOT_SCAN_CONTEXT="$ref (worktree $wt)"
            found=1
            if [ ! -d "$wt" ]; then
              _snapshot_git -C "$parent" worktree unlock "$wt" 2>/dev/null || :
              snapshot_delete_record "$parent" "$ref" "$sha" || return 1
              printf 'stale snapshot record cleared: %s (worktree directory gone)\n' "$slug" >&2
              _snapshot_git -C "$parent" worktree prune || return 1
            elif [ "$locked" = 1 ] || { [ -z "$branch" ] && [ "$head" = "$sha" ]; }; then
              dir=$(_snapshot_git -C "$wt" rev-parse --absolute-git-dir) || return 1
              saved=$(cat "$dir/coding-dispatch/head.saved" 2>/dev/null) || saved="refs/heads/$slug"
              snapshot_recovery "$saved" "$wt" "$slug"
              if [ "$locked" = 1 ] && [ -z "$branch" ] && [ "$head" != "$sha" ]; then
                common=$(_snapshot_git -C "$parent" rev-parse --git-common-dir) || return 1
                case "$common" in /*) ;; *) common="$parent/$common" ;; esac
                printf 'head-moved snapshot: %s; saved patch directory: %s/coding-dispatch-fail-patches\n' "$wt" "$common" >&2
              else
                printf 'snapshot stranded (or still running): %s\n' "$wt" >&2
              fi
              printf 'stranded snapshot in %s (a dispatch may still be running in it); once none is, recover with: %s\n' "$wt" "$SNAPSHOT_RECOVERY" >&2
              # shellcheck disable=SC2034
              [ "$selected" != "$slug" ] || SNAPSHOT_BLOCKED=1
            else
              snapshot_delete_record "$parent" "$ref" "$sha" || return 1
              printf 'stale snapshot record cleared: %s (unlocked and off snapshot)\n' "$slug" >&2
            fi
          fi
          first=0 wt='' head='' branch='' locked=0 ;;
      esac
    done <<< "$list

"
    if [ "$found" = 0 ]; then
      SNAPSHOT_SCAN_CONTEXT="$ref"
      # A main-checkout name collision must never identify the main entry.
      snapshot_delete_record "$parent" "$ref" "$sha" || return 1
      printf 'stale snapshot record cleared: %s (no linked entry)\n' "$slug" >&2
    fi
  done <<< "$refs"
}
