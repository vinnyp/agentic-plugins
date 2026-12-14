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

snapshot_recovery() {
  local saved=$1 wt=$2 parent=$3 slug=$4 first
  case "$saved" in
    refs/*) printf -v first 'git -C %q symbolic-ref HEAD %q' "$wt" "$saved" ;;
    *) printf -v first 'git -C %q update-ref --no-deref HEAD %q' "$wt" "$saved" ;;
  esac
  printf -v SNAPSHOT_RECOVERY '%s; git -C %q reset -q; git -C %q update-ref -d %q; git -C %q worktree unlock %q' \
    "$first" "$wt" "$parent" "refs/coding-dispatch/snapshots/$slug" "$parent" "$wt"
}
snapshot_warn() {
  printf 'if this run prints no DISPATCH_RESULT line, recover with: %s\n' "$SNAPSHOT_RECOVERY" >&2
  printf '%s\n' 'Recovery reset -q returns the index to HEAD and keeps working files; worker staging is lost.' >&2
}

snapshot_restore() {
  local head tmp saved record
  record=$(_snapshot_git -C "$SNAPSHOT_PARENT" rev-parse --verify "$SNAPSHOT_REF" 2>/dev/null) || return 0
  head=$(_snapshot_git -C "$SNAPSHOT_WT" rev-parse HEAD) || return 1
  [ "$head" = "$record" ] || return 2
  saved=$(cat "$SNAPSHOT_STATE/head.saved") || return 1
  tmp=$(mktemp "$SNAPSHOT_STATE/../index.restore.XXXXXX") || return 1
  if ! cp -p "$SNAPSHOT_STATE/index.saved" "$tmp" || ! mv -f "$tmp" "$SNAPSHOT_STATE/../index"; then
    rm -f "$tmp"; return 1
  fi
  case "$saved" in
    refs/*) _snapshot_git -C "$SNAPSHOT_WT" symbolic-ref HEAD "$saved" || return 1 ;;
    *) _snapshot_git -C "$SNAPSHOT_WT" update-ref --no-deref HEAD "$saved" || return 1 ;;
  esac
  _snapshot_git -C "$SNAPSHOT_PARENT" update-ref -d "$SNAPSHOT_REF" || return 1
  if ! _snapshot_git -C "$SNAPSHOT_PARENT" worktree unlock "$SNAPSHOT_WT"; then
    _snapshot_git -C "$SNAPSHOT_PARENT" update-ref "$SNAPSHOT_REF" "$record" || :
    return 1
  fi
}

snapshot_make() {
  SNAPSHOT_WT=$1 SNAPSHOT_PARENT=$2 SNAPSHOT_REF="refs/coding-dispatch/snapshots/$3"
  local dir base saved tree stamp temp locked=0 recorded=0 moved=0 failed=0
  dir=$(_snapshot_git -C "$1" rev-parse --absolute-git-dir) || return 1
  SNAPSHOT_STATE=$dir/coding-dispatch
  mkdir -p "$SNAPSHOT_STATE" || return 1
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
    # The caller emits evidence here, before any recovery metadata or HEAD mutation.
    if [ -n "${4:-}" ]; then "$4" || :; fi
    snapshot_recovery "$saved" "$1" "$2" "$3"
    _snapshot_git -C "$2" worktree lock --reason "$SNAPSHOT_RECOVERY" "$1" && locked=1 || failed=1
  fi
  if [ "$failed" = 0 ]; then
    _snapshot_git -C "$2" update-ref "$SNAPSHOT_REF" "$SNAPSHOT_SHA" && recorded=1 || failed=1
  fi
  if [ "$failed" = 0 ]; then
    snapshot_warn
    _snapshot_git -C "$1" update-ref --no-deref HEAD "$SNAPSHOT_SHA" && moved=1 || failed=1
  fi
  [ "$failed" = 1 ] || _snapshot_git -C "$1" read-tree "$SNAPSHOT_SHA" || failed=1
  if [ "$failed" = 1 ]; then
    if [ "$moved" = 1 ]; then
      snapshot_restore || return 1
    else
      [ "$recorded" = 0 ] || _snapshot_git -C "$2" update-ref -d "$SNAPSHOT_REF" || return 1
      [ "$locked" = 0 ] || _snapshot_git -C "$2" worktree unlock "$1" || return 1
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

snapshot_scan() {
  local parent=$1 selected=${2:-} refs list ref sha slug expected creator match wt='' head='' branch='' locked=0 first=1 saved dir found line common
  # Public result read by the sourcing dispatcher.
  # shellcheck disable=SC2034
  SNAPSHOT_BLOCKED=0
  refs=$(_snapshot_git -C "$parent" for-each-ref --format='%(refname) %(objectname)' refs/coding-dispatch/snapshots/) || return 1
  list=$(_snapshot_git -C "$parent" -c core.quotePath=false worktree list --porcelain) || return 1
  while read -r ref sha; do
    [ -n "$ref" ] || continue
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
          if [ "$match" = 1 ]; then
            found=1
            if [ ! -d "$wt" ]; then
              _snapshot_git -C "$parent" worktree unlock "$wt" 2>/dev/null || :
              _snapshot_git -C "$parent" update-ref -d "$ref" || return 1
              printf 'stale snapshot record cleared: %s (worktree directory gone)\n' "$slug" >&2
              _snapshot_git -C "$parent" worktree prune || return 1
            elif [ "$locked" = 1 ] || { [ -z "$branch" ] && [ "$head" = "$sha" ]; }; then
              dir=$(_snapshot_git -C "$wt" rev-parse --absolute-git-dir) || return 1
              saved=$(cat "$dir/coding-dispatch/head.saved" 2>/dev/null) || saved="refs/heads/$slug"
              snapshot_recovery "$saved" "$wt" "$parent" "$slug"
              if [ "$locked" = 1 ] && [ -z "$branch" ] && [ "$head" != "$sha" ]; then
                common=$(_snapshot_git -C "$parent" rev-parse --git-common-dir) || return 1
                case "$common" in /*) ;; *) common="$parent/$common" ;; esac
                printf 'head-moved snapshot: %s; saved patch directory: %s/coding-dispatch-fail-patches\n' "$wt" "$common" >&2
              else
                printf 'snapshot stranded (or still running): %s\n' "$wt" >&2
              fi
              snapshot_warn
              # shellcheck disable=SC2034
              [ "$selected" != "$slug" ] || SNAPSHOT_BLOCKED=1
            else
              _snapshot_git -C "$parent" update-ref -d "$ref" || return 1
              printf 'stale snapshot record cleared: %s (unlocked and off snapshot)\n' "$slug" >&2
            fi
          fi
          first=0 wt='' head='' branch='' locked=0 ;;
      esac
    done <<< "$list

"
    if [ "$found" = 0 ]; then
      # A main-checkout name collision must never identify the main entry.
      _snapshot_git -C "$parent" update-ref -d "$ref" || return 1
      printf 'stale snapshot record cleared: %s (no linked entry)\n' "$slug" >&2
    fi
  done <<< "$refs"
}
