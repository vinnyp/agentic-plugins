#!/usr/bin/env bash
set -eu
if [ "${1:-}" != --case ]; then
  for c in library archive missing-ref caller-gone prelocked late-fail scan-fail ref-error kill detached term closed restore-fail head-moved committed-moved make-fail stale unlocked branch-locked concurrent main-collision linked-layout linked-kill; do
    bash "$0" --case "$c"
    echo "PASS: snapshot-$c"
  done
  exit
fi
if [ "$2" = library ]; then
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
. "$BIN_DIR/lib/snapshot.sh"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-snapshot.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
wt=$scratch/work
mkdir "$repo" "$scratch/home"
git -C "$repo" init -q
echo base > "$repo/file"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" worktree add -qb worker "$wt" HEAD
for hook in pre-commit post-commit post-index-change reference-transaction; do
  if [ "$hook" = reference-transaction ]; then
    version=$(git version | awk '{print $3}')
    major=${version%%.*}; rest=${version#*.}; minor=${rest%%.*}
    if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 28 ]; }; then
      echo 'SKIP: reference-transaction hook requires git 2.28'; continue
    fi
  fi
  printf '#!/bin/sh\necho fired >> "%s"\n' "$scratch/hooks-fired" > "$repo/.git/hooks/$hook"
  chmod +x "$repo/.git/hooks/$hook"
done
echo staged > "$wt/file"
git -C "$wt" -c core.hooksPath=/dev/null add file
echo edited > "$wt/file"
echo new > "$wt/new.txt"
dir=$(git -C "$wt" rev-parse --absolute-git-dir)
cp "$dir/index" "$scratch/index"
printf '\n[commit]\n\tgpgSign = true\n' >> "$repo/.git/config"
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE
export HOME=$scratch/home
snapshot_make "$wt" "$repo" worker
first=$SNAPSHOT_SHA
[ "$(git -C "$wt" show HEAD:file)" = edited ]
git -C "$wt" ls-files --error-unmatch new.txt >/dev/null
snapshot_restore
cmp "$scratch/index" "$dir/index"
[ "$(git -C "$wt" symbolic-ref HEAD)" = refs/heads/worker ]
mkdir "$scratch/other-home"
printf '[i18n]\n\tcommitEncoding = ISO-8859-1\n[commit]\n\tgpgSign = true\n' > "$scratch/other-home/.gitconfig"
export HOME=$scratch/other-home
snapshot_make "$wt" "$repo" worker
[ "$first" = "$SNAPSHOT_SHA" ]
snapshot_restore
[ ! -e "$scratch/hooks-fired" ]
git -C "$wt" -c core.hooksPath=/dev/null checkout --detach -q "$base"
cp "$dir/index" "$scratch/index"
snapshot_make "$wt" "$repo" worker
snapshot_restore
! git -C "$wt" symbolic-ref -q HEAD || exit 1
[ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
cmp "$scratch/index" "$dir/index"
[ ! -e "$scratch/hooks-fired" ]
echo 'PASS: snapshot library hooks, index bytes, deterministic identity and detached restore'

exit
fi
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env
. "$BIN_DIR/lib/hash.sh"
. "$BIN_DIR/lib/snapshot.sh"
c=$2
scratch=$(mktemp -d "${TMPDIR:-/tmp}/snapshot-dispatch.XXXXXX")
[ -n "$scratch" ] || exit 1
scratch=$(cd "$scratch" && pwd -P)
pid=''
cleanup_fixture() {
  local status=$? n=0
  trap - EXIT
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || :
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 100 ]; do n=$((n + 1)); sleep .1; done
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null || :; fi
    wait "$pid" 2>/dev/null || :
  fi
  if [ "$status" != 0 ]; then cat "$scratch/out" "$scratch/err" 2>/dev/null || :; fi
  rm -rf "$scratch"
  exit "$status"
}
trap cleanup_fixture EXIT
repo=$scratch/repo
mkdir "$repo" "$scratch/bin"
git -C "$repo" init -q
echo base > "$repo/file.txt"
echo _coding-result.json > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
SNAP_TEST_REAL_GIT=$(command -v git)
export SNAP_TEST_REAL_GIT
export SNAP_TEST_CASE=$c SNAP_TEST_SCRATCH=$scratch
cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
dir=$(git rev-parse --absolute-git-dir)
[ -f "$SNAP_TEST_SCRATCH/index" ] || cp "$dir/index" "$SNAP_TEST_SCRATCH/index"
echo edited > file.txt
echo new > new.txt
if [ "$SNAP_TEST_CASE" = committed-moved ]; then
  git add .
  git -C "$PWD" -c user.name=Fixture -c user.email=fixture@invalid commit -qm worker
  git rev-parse HEAD > "$SNAP_TEST_SCRATCH/worker-head"
fi
printf '{"status":"complete"}' > _coding-result.json
WORKER
cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
set -eu
case " $* " in
  *' update-ref -d refs/coding-dispatch/snapshots/'*) [ "$SNAP_TEST_CASE" != scan-fail ] || exit 1 ;;
  *' show-ref --verify --quiet refs/coding-dispatch/snapshots/'*) [ "$SNAP_TEST_CASE" != ref-error ] || exit 128 ;;
  *' commit-tree '*) [ "$SNAP_TEST_CASE" != make-fail ] || exit 1 ;;
esac
for arg in "$@"; do
  if [ "$arg" = symbolic-ref ] && { [ "$SNAP_TEST_CASE" = restore-fail ] || [ "$SNAP_TEST_CASE" = late-fail ]; }; then
    # The save probe has -q; only restoration has HEAD as its next argument.
    case " $* " in *' symbolic-ref HEAD '*) exit 1 ;; esac
  fi
done
case " $* " in *' read-tree '*)
  [ "$SNAP_TEST_CASE" != late-fail ] || exit 1 ;;
esac
exec "$SNAP_TEST_REAL_GIT" "$@"
GIT
chmod +x "$scratch/bin/codex" "$scratch/bin/git"
export PATH="$scratch/bin:$PATH"
echo task > "$scratch/prompt"
slug=worker
caller=$repo
if [ "$c" = linked-layout ] || [ "$c" = linked-kill ] || [ "$c" = caller-gone ]; then
  caller=$scratch/linked
  git -C "$repo" worktree add -qb linked "$caller" HEAD
  slug=fromlinked
fi
snapshot_layout "$caller" "$slug"
wt=$SNAPSHOT_PATH
# Keep all throwaway worktrees beneath the suite's temporary directory.
[ "${wt#"$scratch"/}" != "$wt" ]
common=$(git -C "$repo" rev-parse --absolute-git-dir)
ref=refs/coding-dispatch/snapshots/$slug
run() {
  rc=0
  CODING_DISPATCH_WORKTREE=$slug CODING_DISPATCH_RM_ON_FAIL=1 bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" > "$scratch/out" 2> "$scratch/err" || rc=$?
}
assert_restored() {
  [ "$(git -C "$wt" symbolic-ref HEAD)" = refs/heads/"$slug" ]
  [ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
  dir=$(git -C "$wt" rev-parse --absolute-git-dir)
  if [ "${recovered:-0}" = 0 ]; then cmp "$scratch/index" "$dir/index"; fi
  [ "$(cat "$wt/file.txt")" = edited ]
  [ -f "$wt/new.txt" ]
  ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
  if git -C "$repo" worktree list --porcelain | grep -q '^locked'; then exit 1; fi
}
await_dispatch() {
  n=0
  while kill -0 "$pid" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 150 ]; then kill -KILL "$pid"; wait "$pid" 2>/dev/null || :; return 1; fi
    sleep .1
  done
  local done_rc=0
  wait "$pid" || done_rc=$?
  pid=''
  return "$done_rc"
}
wait_ready() {
  n=0
  until [ -e "$scratch/ready" ]; do
    n=$((n + 1)); [ "$n" -lt 100 ] || { cat "$scratch/err"; exit 1; }
    sleep .1
  done
}
recover() {
  command=$(sed -n 's/^if this run prints no DISPATCH_RESULT line, recover with: //p' "$scratch/err" | head -1)
  [ -n "$command" ]
  # This command is generated only from this fixture's own worktree.
  SNAP_TEST_CASE=recovery bash -c "$command"
  recovered=1
  export SNAP_TEST_CASE=recovery
}
gate='true'
case "$c" in
  linked-layout)
    # Independently mirror coding-build-phase's public layout formula.
    name=$(basename "$caller" | tr -cs 'A-Za-z0-9_-' '_')
    hash=$(printf '%s' "$caller" | md5_hex | cut -c1-8)
    expected="$(cd "$caller/.." && pwd -P)/.worktrees/${name}_${hash}/fromlinked"
    run
    [ "$rc" = 0 ]
    [ "$wt" = "$expected" ]; [ -f "$expected/new.txt" ]
    snapshot_layout "$repo" "$slug"
    [ ! -d "$SNAPSHOT_PATH" ] ;;
  missing-ref|caller-gone)
    if [ "$c" = missing-ref ]; then gate="git update-ref -d '$ref'; true"
    else gate="git worktree remove --force '$caller'"; fi
    run
    [ "$rc" = 0 ]; grep -q 'kind=ok' "$scratch/out"
    assert_restored ;;
  prelocked|detached)
    git -C "$repo" worktree add -qb "$slug" "$wt" HEAD
    if [ "$c" = detached ]; then
      git -C "$wt" checkout --detach -q "$base"
      run
      [ "$rc" = 2 ]; grep -q 'reason=worktree-failed' "$scratch/out"
      grep -Fq "$wt has HEAD $base" "$scratch/err"
    else
      git -C "$repo" worktree lock --reason x "$wt"
      run
      [ "$rc" = 12 ]; grep -q 'reason=snapshot-failed' "$scratch/out"
      grep -q 'already.*locked' "$scratch/err"
      grep -q 'DISPATCH_EVIDENCE.*gated=none' "$scratch/out"
      if grep -Eq 'diff SALVAGED|remove --force --force' "$scratch/out" "$scratch/err"; then exit 1; fi
    fi ;;
  scan-fail)
    git -C "$repo" update-ref "$ref" "$base"
    run
    [ "$rc" = 2 ]; grep -q 'reason=internal' "$scratch/out"
    grep -Fq "snapshot scan failed: $ref" "$scratch/err"
    "$SNAP_TEST_REAL_GIT" -C "$repo" show-ref --verify --quiet "$ref" ;;
  ref-error)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    grep -q '^recover with:' "$scratch/err"
    "$SNAP_TEST_REAL_GIT" -C "$repo" show-ref --verify --quiet "$ref" ;;
  late-fail)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    [ -d "$wt" ]
    git -C "$repo" show-ref --verify --quiet "$ref"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    grep -q '^recover with:' "$scratch/err"
    recover; assert_restored ;;
  archive)
    mkdir "$scratch/archive"
    gate="git archive HEAD | tar -x -C '$scratch/archive' && grep -q edited '$scratch/archive/file.txt' && git ls-files --error-unmatch new.txt"
    run
    [ "$rc" = 0 ]; grep -q 'kind=ok reason=changes' "$scratch/out"
    grep -Eq 'snapshot=[0-9a-f]+ gated=[0-9a-f]+' "$scratch/out"
    ! grep -q 'HEAD-derived' "$scratch/err" || exit 1
    assert_restored ;;
  make-fail)
    gate="touch '$scratch/ran'"; run
    [ "$rc" = 12 ]; grep -q 'reason=snapshot-failed' "$scratch/out"
    [ ! -e "$scratch/ran" ]
    ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    ! git -C "$repo" worktree list --porcelain | grep -q '^locked' || exit 1 ;;
  restore-fail)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    [ "$(grep -c 'recover with:' "$scratch/err")" -ge 2 ]
    git -C "$repo" show-ref --verify --quiet "$ref"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    [ -f "$wt/new.txt" ]; recover; assert_restored ;;
  head-moved|committed-moved)
    gate='rm new.txt; echo gate-bytes > file.txt; echo gate-only > gate.txt; git add .; git -C "$PWD" -c user.name=Fixture -c user.email=fixture@invalid commit -qm gate'
    run
    [ "$rc" = 12 ]; grep -q 'reason=head-moved' "$scratch/out"
    [ -d "$wt" ]
    if [ "$c" = committed-moved ]; then
      grep -q 'worker commits kept: 1 (' "$scratch/out"
      grep -q "the gate moved HEAD from" "$scratch/err"
      if grep -Eq 'update-ref -d|worktree unlock' "$scratch/err"; then exit 1; fi
    else
      if grep -q 'worker commits kept:' "$scratch/out"; then exit 1; fi
      grep -q '^recover with:' "$scratch/err"
      if grep -Eq 'diff SALVAGED|remove --force --force' "$scratch/err"; then exit 1; fi
    fi
    patch=$(find "$common/coding-dispatch-fail-patches" -name '*.patch' -type f)
    grep -q '+edited' "$patch"; grep -q 'new.txt' "$patch"; ! grep -q 'gate.txt' "$patch" || exit 1
    git -C "$repo" apply --check "$patch"
    git -C "$repo" apply "$patch"
    [ "$(cat "$repo/file.txt")" = edited ]
    [ "$(cat "$repo/new.txt")" = new ]
    if [ "$c" = committed-moved ]; then
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    else
      snapshot_scan "$repo" '' 2> "$scratch/moved-scan"
      grep -q 'head-moved snapshot:' "$scratch/moved-scan"
      grep -Fq "$common/coding-dispatch-fail-patches" "$scratch/moved-scan"
      recover
    fi ;;
  kill|term|closed|concurrent|linked-kill)
    if [ "$c" = detached ]; then
      git -C "$repo" worktree add -qb worker "$wt" HEAD
      git -C "$wt" checkout --detach -q "$base"
    fi
    gate="touch '$scratch/ready'; sleep 3; touch '$scratch/gate-done'"
    if [ "$c" = closed ]; then
      rc=0
      CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" 1>&- 2> "$scratch/err" || rc=$?
      [ "$rc" = 0 ]; assert_restored
      grep -Eq 'snapshot=[0-9a-f]{40,64} gated=' "$common/coding-dispatch-results.log"
      exit
    fi
    CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" > "$scratch/out" 2> "$scratch/err" &
    pid=$!
    wait_ready
    grep -q 'DISPATCH_EVIDENCE.*snapshot=' "$scratch/out"
    grep -q 'recover with:' "$scratch/err"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    if [ "$c" = term ]; then
      kill -TERM "$pid"
      rc=0; await_dispatch || rc=$?
      [ "$rc" = 143 ]; grep -q 'kind=interrupted' "$scratch/out"
      [ -f "$scratch/gate-done" ]; assert_restored
    elif [ "$c" = concurrent ]; then
      CODING_DISPATCH_WORKTREE=second bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/second-out" 2> "$scratch/second-err"
      grep -q 'stranded snapshot in' "$scratch/second-err"
      git -C "$repo" show-ref --verify --quiet "$ref"
      await_dispatch; assert_restored
    else
      kill -KILL "$pid"; wait "$pid" 2>/dev/null || :
      pid=''
      ! grep -q DISPATCH_RESULT "$scratch/out" || exit 1
      grep -q DISPATCH_EVIDENCE "$common/coding-dispatch-results.log"
      ! grep -q DISPATCH_RESULT "$common/coding-dispatch-results.log" || exit 1
      if [ "$c" = linked-kill ]; then
        git -C "$repo" worktree remove --force "$caller"
        CODING_DISPATCH_WORKTREE=observer bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/main-out" 2> "$scratch/main-err"
        grep -Fq "stranded snapshot in $wt" "$scratch/main-err"
        observer=$repo
      else
        git -C "$repo" worktree add -qb observer "$scratch/observer" HEAD
        observer=$scratch/observer
      fi
      rc=0
      CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$observer" "$scratch/prompt" true > "$scratch/later-out" 2> "$scratch/later-err" || rc=$?
      [ "$rc" = 2 ]; grep -q 'reason=snapshot-stranded' "$scratch/later-out"
      grep -q 'stranded snapshot in' "$scratch/later-err"
      recover
      if [ "$c" = detached ]; then
        ! git -C "$wt" symbolic-ref -q HEAD || exit 1
        [ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
      else assert_restored; fi
      # gate child is ours, bounded by its sleep; let it finish before removing fixtures.
      sleep 4
    fi ;;
  stale|unlocked|branch-locked|main-collision)
    git -C "$repo" worktree add -qb worker "$wt" HEAD
    echo edited > "$wt/file.txt"
    snapshot_make "$wt" "$repo" "$slug" 2> "$scratch/err"
    if [ "$c" = stale ]; then
      rm -rf "$wt"
      run
      [ "$rc" = 2 ]; grep -q 'reason=branch-exists' "$scratch/out"
      grep -q 'stale snapshot record cleared' "$scratch/err"
      [ "$(git -C "$repo" rev-parse refs/heads/worker)" = "$base" ]
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    elif [ "$c" = main-collision ]; then
      git -C "$repo" update-ref refs/coding-dispatch/snapshots/repo "$SNAPSHOT_SHA"
      snapshot_scan "$repo" repo 2> "$scratch/scan-err"
      [ "$SNAPSHOT_BLOCKED" = 1 ]
      ! grep -q "stranded (or still running): $repo$" "$scratch/scan-err" || exit 1
      git -C "$repo" show-ref --verify --quiet "$ref"
      snapshot_restore
    else
      if [ "$c" = unlocked ]; then git -C "$repo" worktree unlock "$wt"
      else git -C "$wt" symbolic-ref HEAD refs/heads/worker; fi
      cp "$scratch/err" "$scratch/recovery"
      run
      [ "$rc" = 2 ]; grep -q 'reason=snapshot-stranded' "$scratch/out"
      [ "$(cat "$wt/file.txt")" = edited ]
      cp "$scratch/recovery" "$scratch/err"
      if [ "$c" = unlocked ]; then
        # The final unlock reports already-unlocked; preceding recovery commands still complete.
        recover 2>/dev/null || :
      else recover; fi
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    fi ;;
esac
