#!/usr/bin/env bash
set -uo pipefail
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"; TMP="$(set -eu; p="$(mktemp -d "${TMPDIR:-/tmp}/build-phase.XXXXXX")"; [ -n "$p" ]; cd "$p"; pwd -P)" || exit 1; trap 'rm -rf "$TMP"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# shellcheck disable=SC1091
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env  # neutralize any operator-exported dispatch vars before the suite runs

# Explicit fixture controls for scrubbed dispatch children.
export CODEX_LIMIT_FIXTURE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../test" && pwd)/fixture-codex-limit"
export CODING_DISPATCH_PASS_ENV="CODEX_HOME CODEX_LIMIT_FIXTURE CD_ARGS_FILE CD_TIMEOUT_FILE CTX_DIR GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM NOOP_SEEN OUTCOME PHASE_GUARD_CASE PHASE_GUARD_GIT PHASE_GUARD_LIB PHASE_GUARD_SEEN PHASE_TEST_LIB REAL_DISPATCH REATTACH_DIR RESUME_LOG RESUME_MODE RESUME_REPO RETRY_DISPATCH RETRY_GUARD RETRY_IN_PLACE RETRY_LOG RETRY_MESSAGE RETRY_MODE RETRY_PLAN RETRY_REAL_GIT RETRY_SHIM RETRY_SIGNAL RETRY_TASKS SAFE_CASE SAFE_DIR SAFE_GIT SAFE_LIB SHARED_PHASE_COUNT SIGNAL_DELAY SIGNAL_DIR SNAPSHOT_PATH TREE_CASE TYPED_ARGS TYPED_EDIT TYPED_LINE TYPED_PROMPT TYPED_RC WORKER_COMMITS"
export CODEX_HOME="$TMP/codex-home"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/coding-dispatch.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CD_ARGS_FILE"
printf '%s %s\n' "${1:-}" "${CODING_DISPATCH_TIMEOUT:-}" >> "$CD_TIMEOUT_FILE"
echo "DISPATCH_RESULT kind=ok reason=noop"
STUB
chmod +x "$TMP/bin/coding-dispatch.sh"; export CODING_BUILD_PHASE_DISPATCH="$TMP/bin/coding-dispatch.sh"; export PATH="$TMP/bin:$PATH"; export CD_ARGS_FILE="$TMP/cd-args"; export CD_TIMEOUT_FILE="$TMP/cd-timeouts"
printf '### Task 1: x\nimplement x\n' > "$TMP/plan.md"
git -C "$TMP" init -q
: > "$CD_TIMEOUT_FILE"

new_phase_repo() {
  local p="$1"; mkdir -p "$p"; git -C "$p" init -q
  printf 'base\n' > "$p/tracked.txt"
  echo _coding-result.json > "$p/.gitignore"
  git -C "$p" add -A; git -C "$p" commit -qm base
}

# Only these recorded pids belong to this test; reap them on every exit path.
signal_driver=""
signal_dispatch=""
cleanup_signal_case() {
  local pid
  for pid in "$signal_driver" "$signal_dispatch"; do
    [ -n "$pid" ] || continue
    kill -KILL "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
  done
}
trap 'cleanup_signal_case; rm -rf "$TMP"' EXIT
mkdir "$TMP/signalbin"
cat > "$TMP/signalbin/dispatch" <<'STUB'
#!/usr/bin/env bash
finish() {
  touch "$SIGNAL_DIR/got-term"
  if [ "$SIGNAL_DELAY" = 1 ]; then
    trap '' TERM
    sleep 2
  fi
  touch "$SIGNAL_DIR/finished"
  echo 'DISPATCH_RESULT kind=interrupted reason=signal'
  exit 143
}
trap finish TERM
echo change >> "$2/tracked.txt"
echo "$$" > "$SIGNAL_DIR/pid"
for ((step=0; step<100; step++)); do sleep 0.1; done
exit 1
STUB
chmod +x "$TMP/signalbin/dispatch"
for signal_delay in 0 1; do
  signal_dir="$TMP/signal-$signal_delay"; new_phase_repo "$signal_dir"
  signal_head=$(git -C "$signal_dir" rev-parse HEAD)
  SIGNAL_DIR="$signal_dir" SIGNAL_DELAY="$signal_delay" CODING_BUILD_PHASE_DISPATCH="$TMP/signalbin/dispatch" \
    "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$signal_dir" 1 --in-place --build-cmd true \
    </dev/null > "$TMP/signal-output" 2>&1 &
  signal_driver=$!
  for ((poll=0; poll<100; poll++)); do
    [ ! -s "$signal_dir/pid" ] || break
    sleep 0.1
  done
  [ -s "$signal_dir/pid" ] || { echo 'FAIL: signal fixture did not start'; exit 1; }
  signal_dispatch=$(cat "$signal_dir/pid")
  kill -TERM "$signal_driver"
  for ((poll=0; poll<200; poll++)); do
    kill -0 "$signal_driver" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$signal_driver" 2>/dev/null; then echo 'FAIL: signal driver did not finish'; exit 1; fi
  wait "$signal_driver"; rc=$?
  signal_driver=""
  [ -f "$signal_dir/got-term" ] || { echo 'FAIL: phase signal was not forwarded to dispatch'; exit 1; }
  [ "$rc" -eq 143 ] &&
    tail -n 1 "$TMP/signal-output" | grep -Eq '^PHASE=stopped-at:1 kind=interrupted reason=signal branch=.+ worktree=none$' &&
    grep -Fxq 'DISPATCH_RESULT kind=interrupted reason=signal' "$TMP/signal-output" &&
    [ -f "$signal_dir/finished" ] &&
    ! kill -0 "$signal_dispatch" 2>/dev/null &&
    [ "$(git -C "$signal_dir" rev-parse HEAD)" = "$signal_head" ] ||
    { cat "$TMP/signal-output"; echo 'FAIL: signal stop waits, replays output and makes no task commit'; exit 1; }
  signal_dispatch=""
  echo "test phase signal forwarding delay=$signal_delay PASS"
done

# Safe points must also override a successful dispatch and finish an active commit.
printf '### Task 1: change\nchange\n### Task 2: later\nlater\n' > "$TMP/safe-plan.md"
real_git=$(command -v git)
mkdir "$TMP/safebin" "$TMP/commitbin"
cat > "$TMP/safebin/dispatch" <<'STUB'
#!/usr/bin/env bash
set -eu
. "$SAFE_LIB/hash.sh"
. "$SAFE_LIB/snapshot.sh"
snapshot_layout "$2" "$CODING_DISPATCH_WORKTREE"
if [ -e "$SAFE_DIR/ran" ]; then touch "$SAFE_DIR/second"; exit 1; fi
touch "$SAFE_DIR/ran"
git -C "$2" worktree add -qb "$CODING_DISPATCH_WORKTREE" "$SNAPSHOT_PATH" HEAD
printf '%s\n' "$SNAPSHOT_PATH" > "$SAFE_DIR/path"
echo change >> "$SNAPSHOT_PATH/tracked.txt"
git -C "$SNAPSHOT_PATH" add -A
gated=$(git -C "$SNAPSHOT_PATH" write-tree)
git -C "$SNAPSHOT_PATH" reset -q
finish() {
  trap '' TERM
  touch "$SAFE_DIR/got-term"
  echo "DISPATCH_EVIDENCE mode=worktree snapshot=$gated"
  echo 'DISPATCH_RESULT kind=ok reason=changes'
  exit 0
}
if [ "$SAFE_CASE" = dispatch ]; then
  trap finish TERM
  echo "$$" > "$SAFE_DIR/pid"
  for ((step=0; step<100; step++)); do sleep 0.1; done
  exit 1
fi
finish
STUB
cat > "$TMP/commitbin/git" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = commit ]; then
    echo "$$" > "$SAFE_DIR/pid"
    sleep 3
    break
  fi
done
exec "$SAFE_GIT" "$@"
STUB
chmod +x "$TMP/safebin/dispatch" "$TMP/commitbin/git"
for safe_case in dispatch commit; do
  safe_dir="$TMP/safe-$safe_case"; mkdir "$safe_dir"
  safe_repo="$safe_dir/repo"; new_phase_repo "$safe_repo"
  safe_head=$(git -C "$safe_repo" rev-parse HEAD)
  safe_path="$PATH"
  [ "$safe_case" != commit ] || safe_path="$TMP/commitbin:$PATH"
  SAFE_DIR="$safe_dir" SAFE_CASE="$safe_case" SAFE_LIB="$SELF_DIR/lib" SAFE_GIT="$real_git" PATH="$safe_path" \
    CODING_BUILD_PHASE_DISPATCH="$TMP/safebin/dispatch" \
    "$SELF_DIR/coding-build-phase.sh" codex "$TMP/safe-plan.md" "$safe_repo" 1 2 --build-cmd true \
    </dev/null > "$safe_dir/stdout" 2> "$safe_dir/stderr" &
  signal_driver=$!
  for ((poll=0; poll<100; poll++)); do
    [ ! -s "$safe_dir/pid" ] || break
    sleep 0.1
  done
  [ -s "$safe_dir/pid" ] || { echo 'FAIL: safe-point fixture did not start'; exit 1; }
  signal_dispatch=$(cat "$safe_dir/pid")
  kill -TERM "$signal_driver"
  for ((poll=0; poll<200; poll++)); do
    kill -0 "$signal_driver" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$signal_driver" 2>/dev/null; then echo 'FAIL: safe-point driver did not finish'; exit 1; fi
  wait "$signal_driver"; rc=$?
  signal_driver=""
  safe_tree=$(cat "$safe_dir/path")
  if [ "$safe_case" = dispatch ]; then
    [ "$rc" = 143 ] &&
      tail -n 1 "$safe_dir/stdout" | grep -Eq '^PHASE=stopped-at:1 kind=interrupted reason=signal branch=.+ worktree=.+$' &&
      grep -Fxq 'DISPATCH_RESULT kind=ok reason=changes' "$safe_dir/stdout" &&
      [ -f "$safe_dir/got-term" ] && [ ! -e "$safe_dir/second" ] &&
      [ "$(git -C "$safe_tree" rev-parse HEAD)" = "$safe_head" ] ||
      { cat "$safe_dir/stdout"; echo 'FAIL: successful dispatch signal replays and stops before commit'; exit 1; }
  else
    [ "$rc" = 143 ] &&
      tail -n 1 "$safe_dir/stdout" | grep -Eq '^PHASE=stopped-at:2 kind=interrupted reason=signal branch=.+ worktree=.+$' &&
      [ "$(git -C "$safe_tree" rev-list --count "$safe_head..HEAD")" = 1 ] &&
      [ "$(git -C "$safe_tree" log -1 --format=%s)" = 'feat(repo): task 1 via codex' ] &&
      [ ! -e "$safe_dir/second" ] &&
      [ -z "$(git -C "$safe_tree" status --porcelain --untracked-files=all)" ] ||
      { cat "$safe_dir/stdout"; echo 'FAIL: commit signal finishes task and stops at next task'; exit 1; }
  fi
  # The driver has reaped its dispatch or commit wrapper before returning.
  signal_dispatch=""
  echo "test safe-point $safe_case PASS"
done

broken_bin="$TMP/brokenbin"; mkdir -p "$broken_bin/lib"
cp "$SELF_DIR/coding-build-phase.sh" "$broken_bin/"
cp "$SELF_DIR/lib/hash.sh" "$SELF_DIR/lib/result-kinds.sh" "$broken_bin/lib/"
out=$("$broken_bin/coding-build-phase.sh" 2> "$TMP/broken-stderr"); rc=$?
[ "$rc" = 2 ] && [ "$out" = "PHASE=error: broken install: cannot read $broken_bin/lib/snapshot.sh" ] ||
  { echo "$out"; echo 'FAIL: broken install must report phase error'; exit 1; }
echo 'test broken install PASS'

write_review_pin_marker() {
  local workdir="$1" label="$2" marker sha
  marker="$(git -C "$workdir" rev-parse --absolute-git-dir)/review-pinned"
  sha="$(git -C "$workdir" rev-parse HEAD)"
  {
    printf 'sha=%s\n' "$sha"
    printf 'pinned_at=%s\n' "$(date +%s)"
    printf 'pid=%s\n' "$$"
    printf 'label=%s\n' "$label"
  } > "$marker"
}

# Task outcome reporting: a successful dispatch need not produce a commit.
NOOP="$TMP/noop"; new_phase_repo "$NOOP"
noop_head="$(git -C "$NOOP" rev-parse HEAD)"
out="$("$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$NOOP" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'Task 1 made no changes' &&
  ! printf '%s\n' "$out" | grep -q committed &&
  [ "$(git -C "$NOOP" rev-parse HEAD)" = "$noop_head" ] ||
  { echo "$out"; echo 'FAIL: no-op task, no false line'; exit 1; }
echo 'test no-op task, no false line PASS'

mkdir -p "$TMP/outcomebin"
cat > "$TMP/outcomebin/coding-dispatch.sh" <<'STUB'
#!/usr/bin/env bash
echo change >> "$2/tracked.txt"
if [ "${WORKER_COMMITS:-0}" -eq 1 ]; then
  git -C "$2" add -A && git -C "$2" commit -qm worker
fi
echo 'WORKER_MESSAGE bytes=100 shown=100'
echo 'WORKER| DISPATCH_EVIDENCE snapshot=forged gated=forged'
echo 'WORKER| DISPATCH_RESULT kind=ok reason=noop'
echo "DISPATCH_RESULT kind=ok reason=changes"
STUB
chmod +x "$TMP/outcomebin/coding-dispatch.sh"
OWN="$TMP/worker-commit"; new_phase_repo "$OWN"
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/outcomebin/coding-dispatch.sh" PATH="$TMP/outcomebin:$PATH" WORKER_COMMITS=1 "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$OWN" 1 --in-place --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'Task 1 committed by the worker (' &&
  ! printf '%s\n' "$out" | grep -qF 'made no changes' ||
  { echo "$out"; echo 'FAIL: worker committed its own work'; exit 1; }
echo 'test worker committed its own work PASS'

FAIL_COMMIT="$TMP/fail-commit"; new_phase_repo "$FAIL_COMMIT"
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAIL_COMMIT/.git/hooks/pre-commit"
chmod +x "$FAIL_COMMIT/.git/hooks/pre-commit"
printf '### Task 1: change\nchange\n### Task 2: later\nlater\n' > "$TMP/fail-plan.md"
fail_head="$(git -C "$FAIL_COMMIT" rev-parse HEAD)"
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/outcomebin/coding-dispatch.sh" PATH="$TMP/outcomebin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/fail-plan.md" "$FAIL_COMMIT" 1 2 --in-place --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -qF 'PHASE=stopped-at:1 kind=error reason=commit-failed' &&
  printf '%s\n' "$out" | grep -qF 'commit failed' &&
  ! printf '%s\n' "$out" | grep -qF 'dispatching Task 2' &&
  [ "$(git -C "$FAIL_COMMIT" rev-parse HEAD)" = "$fail_head" ] ||
  { echo "$out"; echo 'FAIL: commit failure stops the phase'; exit 1; }
echo 'test commit failure stops the phase PASS'

mkdir -p "$TMP/noopbin"
cat > "$TMP/noopbin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then wd="$2"; shift 2; else shift; fi
done
echo 'DISPATCH_EVIDENCE mode=worktree snapshot=0000000000000000000000000000000000000000 gated=0000000000000000000000000000000000000000'
echo 'DISPATCH_RESULT kind=ok reason=noop'
if [ ! -e "$NOOP_SEEN" ]; then
  touch "$NOOP_SEEN"
  printf '{"status":"complete","files_written":[],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
else
  echo change >> "$wd/agent_made_this.txt"
  printf '{"status":"complete"}' > "$wd/_coding-result.json"
fi
STUB
chmod +x "$TMP/noopbin/codex"
NEXT="$TMP/noop-next"; new_phase_repo "$NEXT"
next_head="$(git -C "$NEXT" rev-parse HEAD)"
printf '### Task 1: noop\nnoop\n### Task 2: change\nchange\n' > "$TMP/noop-next.md"
out="$(CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" PATH="$SELF_DIR:$TMP/noopbin:$PATH" NOOP_SEEN="$TMP/noop-seen" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/noop-next.md" "$NEXT" 1 2 --worktree --build-cmd true 2>&1)"; rc=$?
next_branch="$(printf '%s\n' "$out" | sed -n 's/.*PHASE=ok worktree=[^ ]* branch=\([^ ]*\) .*/\1/p')"
[ "$rc" -eq 0 ] && [ -n "$next_branch" ] &&
  printf '%s\n' "$out" | grep -qF 'DISPATCH=ok-noop' &&
  printf '%s\n' "$out" | grep -qF 'Task 1 made no changes' &&
  printf '%s\n' "$out" | grep -qF 'WORKER| DISPATCH_EVIDENCE mode=worktree snapshot=0000000000000000000000000000000000000000' &&
  printf '%s\n' "$out" | grep -qF 'WORKER| DISPATCH_RESULT kind=ok reason=noop' &&
  printf '%s\n' "$out" | grep -qF 'Task 2 committed (' &&
  [ "$(git -C "$NEXT" rev-list --count "$next_head..$next_branch")" -eq 1 ] &&
  [ "$(git -C "$NEXT" show "$next_branch:agent_made_this.txt")" = change ] ||
  { echo "$out"; echo 'FAIL: worktree no-op, then next task'; exit 1; }
echo 'test worktree no-op, then next task PASS'

# Real dispatcher outcomes in a worktree, including hook failure and worker residue.
mkdir -p "$TMP/outcome-worker"
cat > "$TMP/outcome-worker/codex" <<'STUB'
#!/usr/bin/env bash
wd=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then wd="$2"; shift 2; else shift; fi
done
if [ "$OUTCOME" != noop ]; then
  echo change >> "$wd/tracked.txt"
  if [ "$OUTCOME" != failure ]; then
    git -C "$wd" add tracked.txt && git -C "$wd" commit -qm worker || exit 1
  fi
  if [ "$OUTCOME" = residue ]; then echo residue >> "$wd/residue.txt"; fi
fi
printf '{"status":"complete","files_written":[],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/outcome-worker/codex"
for outcome in worker failure residue noop; do
  outcome_repo="$TMP/outcome-$outcome"; new_phase_repo "$outcome_repo"
  outcome_head="$(git -C "$outcome_repo" rev-parse HEAD)"
  if [ "$outcome" = failure ]; then
    printf '#!/usr/bin/env bash\nexit 1\n' > "$outcome_repo/.git/hooks/pre-commit"
    chmod +x "$outcome_repo/.git/hooks/pre-commit"
  fi
  out="$(CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" PATH="$SELF_DIR:$TMP/outcome-worker:$PATH" OUTCOME="$outcome" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/fail-plan.md" "$outcome_repo" 1 2 --worktree --build-cmd true 2>&1)"; rc=$?
  case "$outcome" in
    failure)
      [ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -qF 'PHASE=stopped-at:1 kind=error reason=commit-failed' &&
        printf '%s\n' "$out" | grep -qF 'commit failed' &&
        ! printf '%s\n' "$out" | grep -qF 'dispatching Task 2' ||
        { echo "$out"; echo 'FAIL: worktree commit failure stops the phase'; exit 1; } ;;
    noop)
      [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'PHASE=ok branch=none' &&
        printf '%s\n' "$out" | grep -qF 'worktree=none' ||
        { echo "$out"; echo 'FAIL: all tasks no-op'; exit 1; } ;;
    worker|residue)
      outcome_branch="$(printf '%s\n' "$out" | sed -n 's/.*PHASE=ok worktree=[^ ]* branch=\([^ ]*\) .*/\1/p')"
      expected_count=2; expected_line='committed by the worker ('
      if [ "$outcome" = residue ]; then expected_count=4; expected_line='committed ('; fi
      [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF "$expected_line" &&
        [ "$(git -C "$outcome_repo" rev-list --count "$outcome_head..$outcome_branch")" -eq "$expected_count" ] ||
        { echo "$out"; echo "FAIL: worktree $outcome outcome"; exit 1; } ;;
  esac
  echo "test worktree $outcome outcome PASS"
done

# Model a dispatcher reattaching an existing branch between tasks.
mkdir -p "$TMP/reattachbin"
cat > "$TMP/reattachbin/coding-dispatch.sh" <<'STUB'
#!/usr/bin/env bash
repo="$2"
slug="$CODING_DISPATCH_WORKTREE"
if ! git -C "$repo" show-ref --verify --quiet "refs/heads/$slug"; then
  git -C "$repo" worktree add -q -b "$slug" "$REATTACH_DIR" HEAD || exit 1
  echo prior > "$REATTACH_DIR/prior.txt"
  git -C "$REATTACH_DIR" add -A && git -C "$REATTACH_DIR" commit -qm prior || exit 1
  git -C "$repo" worktree remove "$REATTACH_DIR" || exit 1
else
  # shellcheck disable=SC1091
  . "$PHASE_TEST_LIB/hash.sh"
  root="$(git -C "$repo" rev-parse --show-toplevel)"
  base=$(basename "$root" | tr -cs 'A-Za-z0-9_-' '_')
  hash=$(printf '%s' "$root" | md5_hex | cut -c1-8)
  target="$(cd "$root/.." && pwd -P)/.worktrees/${base}_${hash}/$slug"
  mkdir -p "$(dirname "$target")"
  git -C "$repo" worktree add -q "$target" "$slug" || exit 1
fi
echo "DISPATCH_RESULT kind=ok reason=noop"
STUB
chmod +x "$TMP/reattachbin/coding-dispatch.sh"
BRANCH_NOOP="$TMP/branch-noop"; new_phase_repo "$BRANCH_NOOP"
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/reattachbin/coding-dispatch.sh" PATH="$TMP/reattachbin:$PATH" PHASE_TEST_LIB="$SELF_DIR/lib" REATTACH_DIR="$TMP/prior-wt" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/fail-plan.md" "$BRANCH_NOOP" 1 2 --worktree --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF 'Task 2 made no changes' &&
  ! printf '%s\n' "$out" | grep -qF 'committed by the worker' ||
  { echo "$out"; echo 'FAIL: no-op on a branch with commits'; exit 1; }
echo 'test no-op on a branch with commits PASS'

"$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$TMP" 1 --build-cmd "pytest -q" >/dev/null 2>&1
grep -qF "pytest -q" "$CD_ARGS_FILE" || { echo "FAIL: --build-cmd not passed through"; exit 1; }
grep -q "go build" "$CD_ARGS_FILE" && { echo "FAIL: hardcoded go gate leaked"; exit 1; }
grep -q '^codex 20m$' "$CD_TIMEOUT_FILE" || { cat "$CD_TIMEOUT_FILE"; echo "FAIL: codex phase default timeout should be 20m"; exit 1; }
echo "test (passthrough, non-worktree) PASS"

# #140: an active review pin refuses the phase before any task dispatch, with rc 9
# and without the false "dispatch reverted the tree" diagnostic.
PINNED_PHASE="$TMP/pinned-phase"; new_phase_repo "$PINNED_PHASE"
pinned_phase_sha="$(git -C "$PINNED_PHASE" rev-parse HEAD)"
write_review_pin_marker "$PINNED_PHASE" "phase review"
: > "$CD_ARGS_FILE"
out="$("$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$PINNED_PHASE" 1 --build-cmd "pytest -q" 2>&1)"; rc=$?
[ "$rc" -eq 9 ] || { echo "$out"; echo "FAIL: pinned phase should exit 9, got $rc"; exit 1; }
printf '%s\n' "$out" | grep -q "$pinned_phase_sha" || { echo "$out"; echo "FAIL: pinned phase refusal should name pinned SHA $pinned_phase_sha"; exit 1; }
printf '%s\n' "$out" | grep -q "label=phase review" || { echo "$out"; echo "FAIL: pinned phase refusal should name label"; exit 1; }
printf '%s\n' "$out" | grep -q "age=" || { echo "$out"; echo "FAIL: pinned phase refusal should name age"; exit 1; }
printf '%s\n' "$out" | grep -q "review-pin.sh release" || { echo "$out"; echo "FAIL: pinned phase refusal should print release command"; exit 1; }
! grep -q . "$CD_ARGS_FILE" || { cat "$CD_ARGS_FILE"; echo "FAIL: pinned phase should refuse before any task dispatch"; exit 1; }
! printf '%s\n' "$out" | grep -q "reverted" || { echo "$out"; echo "FAIL: pinned phase refusal must not claim the tree was reverted"; exit 1; }
echo "test #140 build phase refuses active review pin before dispatch PASS"

# A packaged phase without review-pin.sh still dispatches its task.
missing_pin_bin="$TMP/missing-pin-bin"; mkdir -p "$missing_pin_bin/lib"
cp "$SELF_DIR/coding-build-phase.sh" "$missing_pin_bin/"
cp "$SELF_DIR/lib/hash.sh" "$SELF_DIR/lib/snapshot.sh" "$SELF_DIR/lib/result-kinds.sh" "$SELF_DIR/lib/guards.sh" "$SELF_DIR/lib/worker-env.sh" "$SELF_DIR/lib/perl-bin.sh" "$SELF_DIR/lib/scrub-env.pl" "$missing_pin_bin/lib/"
[ ! -e "$missing_pin_bin/review-pin.sh" ] || { echo "FAIL: missing-pin fixture unexpectedly has helper"; exit 1; }
: > "$CD_ARGS_FILE"
out="$(bash "$missing_pin_bin/coding-build-phase.sh" codex "$TMP/plan.md" "$TMP" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: missing review-pin.sh phase should proceed, got $rc"; exit 1; }
grep -qF "$TMP" "$CD_ARGS_FILE" || { echo "FAIL: missing review-pin.sh phase should dispatch"; exit 1; }
echo "test missing review-pin.sh build phase proceeds PASS"

# #20: phase-driven dispatch must pass the agent-aware default timeout through to coding-dispatch.
: > "$CD_TIMEOUT_FILE"
"$SELF_DIR/coding-build-phase.sh" agy "$TMP/plan.md" "$TMP" 1 --build-cmd "pytest -q" >/dev/null 2>&1
grep -q '^agy 25m$' "$CD_TIMEOUT_FILE" || { cat "$CD_TIMEOUT_FILE"; echo "FAIL: agy phase default timeout should be 25m"; exit 1; }
: > "$CD_TIMEOUT_FILE"
CODING_DISPATCH_TIMEOUT=10m "$SELF_DIR/coding-build-phase.sh" agy "$TMP/plan.md" "$TMP" 1 --build-cmd "pytest -q" >/dev/null 2>&1
grep -q '^agy 10m$' "$CD_TIMEOUT_FILE" || { cat "$CD_TIMEOUT_FILE"; echo "FAIL: explicit CODING_DISPATCH_TIMEOUT should override agy phase default"; exit 1; }
echo "test #20 phase timeout propagation PASS"

# #60: repo guard accepts a real git worktree (.git is a file) and rejects a plain non-git dir.
MAIN="$TMP/mainRepo"; mkdir -p "$MAIN"; git -C "$MAIN" init -q
echo base > "$MAIN/f.txt"; git -C "$MAIN" add -A; git -C "$MAIN" commit -qm base
WT_REPO="$TMP/linkedWT"
git -C "$MAIN" worktree add -q -b linkedWT "$WT_REPO" HEAD
out="$("$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$WT_REPO" 1 --build-cmd "pytest -q" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: git worktree repo should proceed past repo check, got rc $rc"; exit 1; }
printf '%s\n' "$out" | grep -q "PHASE=error: not a git repo" && { echo "$out"; echo "FAIL: git worktree was rejected as non-git"; exit 1; }
NONGIT="$(set -eu; p="$(mktemp -d "${TMPDIR:-/tmp}/build-phase-nongit.XXXXXX")"; [ -n "$p" ]; printf '%s' "$p")" || exit 1
out="$("$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$NONGIT" 1 --build-cmd "pytest -q" 2>&1)"; rc=$?
[ "$rc" -eq 2 ] || { echo "$out"; echo "FAIL: non-git dir should exit 2, got $rc"; exit 1; }
printf '%s\n' "$out" | grep -q "PHASE=error: not a git repo: $NONGIT" || { echo "$out"; echo "FAIL: non-git error message missing"; exit 1; }
git -C "$MAIN" worktree remove --force "$WT_REPO" 2>/dev/null || true
rm -rf "$NONGIT"
echo "test #60 repo guard worktree accepted + non-git rejected PASS"

# ---- --worktree multi-task: REAL coding-dispatch.sh + a real (distinct-content) codex stub ----
# The case above stubs the DISPATCHER; here we need the real one to actually create a worktree.
mkdir -p "$TMP/uniqbin"
cat > "$TMP/uniqbin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "change $(date +%s)$RANDOM" >> "$wd/agent_made_this.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/uniqbin/codex"
PARENT="$TMP/parentWT"; mkdir -p "$PARENT"; git -C "$PARENT" init -q
echo base > "$PARENT/tracked.txt"; git -C "$PARENT" add -A; git -C "$PARENT" commit -qm base
parent_head="$(git -C "$PARENT" rev-parse HEAD)"
printf '### Task 1: a\nimplement a\n### Task 2: b\nimplement b\n' > "$TMP/plan2.md"
out="$(CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" PATH="$SELF_DIR:$TMP/uniqbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan2.md" "$PARENT" 1 2 --build-cmd "true" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: phase --worktree should exit 0, got $rc"; exit 1; }
[ "$(git -C "$PARENT" rev-parse HEAD)" = "$parent_head" ] || { echo "FAIL: parent main moved (commits should be on the worktree branch)"; exit 1; }
SLUG="$(printf '%s\n' "$out" | sed -n 's/.*PHASE=ok worktree=[^ ]* branch=\([^ ]*\) .*/\1/p')"
[ -n "$SLUG" ] || { echo "$out"; echo "FAIL: phase should print PHASE=ok worktree=... branch=..."; exit 1; }
n="$(git -C "$PARENT" rev-list --count "$parent_head".."$SLUG")"
[ "$n" -eq 2 ] || { echo "FAIL: worktree branch should have 2 task commits, got $n"; exit 1; }
# #242: config-conventional's subject-case rejects a sentence-case "Task N" subject.
subjects="$(git -C "$PARENT" log --format=%s --reverse "$parent_head".."$SLUG")"
want="$(printf 'feat(parentWT): task 1 via codex\nfeat(parentWT): task 2 via codex')"
[ "$subjects" = "$want" ] || { printf '%s\n' "$subjects"; echo "FAIL: #242 worktree commit subjects should be lower-case conventional"; exit 1; }
# B2 cross-script path identity: the path build-phase printed IS the registered worktree path.
WT_PRINTED="$(printf '%s\n' "$out" | sed -n 's/.*PHASE=ok worktree=\([^ ]*\) branch=.*/\1/p')"
git -C "$PARENT" worktree list --porcelain | grep -Fxq -- "worktree $WT_PRINTED" || { echo "FAIL: printed worktree path not registered (cross-script divergence)"; exit 1; }
git -C "$PARENT" worktree remove --force "$WT_PRINTED" 2>/dev/null || true
echo "test (phase --worktree: 2 commits off-main + path identity) PASS"

# #242: the in-place commit site uses the same lower-case conventional subject.
mkdir -p "$TMP/inplacebin"
cat > "$TMP/inplacebin/coding-dispatch.sh" <<'STUB'
#!/usr/bin/env bash
echo "change" >> "$2/agent_made_this.txt"
subject=''
repo=$2
while [ $# -gt 0 ]; do
  if [ "$1" = --commit-subject ]; then subject=$2; shift 2; else shift; fi
done
git -C "$repo" add -A && git -C "$repo" commit -qm "$subject" || exit 1
echo "DISPATCH_RESULT kind=ok reason=changes"
STUB
chmod +x "$TMP/inplacebin/coding-dispatch.sh"
INPLACE="$TMP/inplace242"; new_phase_repo "$INPLACE"
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/inplacebin/coding-dispatch.sh" PATH="$TMP/inplacebin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$INPLACE" 1 --in-place --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: #242 in-place phase should exit 0, got $rc"; exit 1; }
[ "$(git -C "$INPLACE" log -1 --format=%s)" = "feat(inplace242): task 1 via codex" ] || { git -C "$INPLACE" log -1 --format=%s; echo "FAIL: #242 in-place commit subject should be lower-case conventional"; exit 1; }
echo "test #242 commit subjects PASS"


# foundry#237: every task prompt carries the plan preamble (goal, spec path, global
# constraints) ahead of its task spec; orchestrator boilerplate is removed; no preamble
# means no block; an over-cap preamble is cut with a visible note.
mkdir -p "$TMP/ctxbin"
cat > "$TMP/ctxbin/coding-dispatch.sh" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in *.prompt) n=$(( $(find "$CTX_DIR" -type f | wc -l) + 1 )); cp "$a" "$CTX_DIR/$n";; esac; done
echo "DISPATCH_RESULT kind=ok reason=noop"
STUB
chmod +x "$TMP/ctxbin/coding-dispatch.sh"
cat > "$TMP/plan-ctx.md" <<'PLAN'
---
type: plan
---
# Widget Implementation Plan

> **For agentic workers:** executed via `coding-build-phase.sh codex <this plan> ...`. Spec (READ FIRST, absolute path): `/abs/path/specs/x.md`

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development.
>
> **Executed unattended** via `coding-build-phase.sh codex <this plan> ...`.
> Only each ### Task N: block reaches the coding agent ...
> Keep this worker guidance.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. **Read the spec alongside this plan** — source: `projects/agent-tooling/specs/2026-06-15-x-spec.md`.

> **For agentic workers:** executed via `coding-build-phase.sh codex <this plan> ...`. Specs (READ BOTH FIRST, absolute paths): `/abs/specs/a.md` and `/abs/specs/b.md`. Also '/abs/specs/a.md', "/abs/specs/c.md";

> **For agentic workers:** REQUIRED SUB-SKILL: ... Spec: [[2026-06-12-x-design]] and [[2026-06-12-x-design]]

> **For agentic workers:** REQUIRED SUB-SKILL: **docs/b.md**, <docs/c.md>, docs/d.md#goals, [spec](docs/e.md)
Prose mentioning superpowers: and coding-build-phase.sh stays.

> Ordinary blockquote stays.

**Goal:** GOAL-237 ship the widget
**Spec:** docs/specs/widget-design.md

## Global Constraints
- RULE-237 never use innerHTML

### Task 1: first
BODY-ONE
### Task 2: second
BODY-TWO
PLAN
# Keep an independent saved contract so wording changes require an explicit test update.
cat > "$TMP/expected-rules-template" <<'RULES'
You are implementing ONE task from an implementation plan. Do every required step of the
task below. Read this whole prompt and check the task's prerequisites before you edit.
Write the test(s) first, then the implementation.

1. FILES YOU MAY CHANGE. You may read any file. You may change only the files below. They
   are what the ground rules above call your task's "declared files".
   a. A file the task names for a change, in its file list or in a required step. A folder
      or pattern in the file list covers the files in it. "Possibly modify" means: change
      it if the work needs it. A file that is marked read-only or "do not modify", or
      mentioned only to read, run or copy from, is not included.
   b. A file or folder for which the plan's shared introduction requires or permits a
      change. Make only that change, and only if it is addressed to this task or to every
      task, or a required step or check of this task needs it. A list of files the plan
      will touch is not permission.
   c. A new test file, where the repository keeps tests for that kind of code. If the
      existing test file is not one you may change, put your tests in a new file.
   d. A new support file this task needs, in the same folder as a file covered by a.
   If the plan forbids changing a file, or gives that change to another task, b, c and d
   do not apply to it. If one instruction requires a change without giving it to another
   task, and another instruction in the plan forbids this task to make it, that is a
   conflict: stop under rule 5. A file list that leaves out a file covered by a step or by b
   is incomplete, not a prohibition. Git-ignored output from commands you run is not a change.

2. DO IT OR REPORT IT. Never leave out a required edit silently. If the shared introduction
   requires an edit but names no task, and your task neither needs it nor forbids it, leave
   it and list it under NOTES as LEFT UNDONE. Skip steps marked (optional) or "NOT wired by default".
   Add no dependency that the required steps do not need.

3. IF THE PLAN'S CODE DOES NOT WORK. Use the plan's code as given. If it fails, make the
   smallest change, in files you may change, that gives the result the plan asks for, and
   list it under NOTES. Keep the names, interfaces and values the plan states. If the plan
   requires the failing method itself, stop. Never weaken, skip or delete a check, and
   never change what an existing check accepts, unless the task tells you to.

4. BUILD GATE. Before you finish, run this command in the foreground and fix the failures
   your work caused: <build command>
   It is this task's own gate, not the "long gate" in the ground rules, so you do run it.
   If your environment forbids it or cuts it off, say so under NOTES. That alone is not a
   reason to stop, because the driver runs the gate again after you. If it runs and still
   fails, the task has not succeeded.

5. WHEN TO STOP. Stop only if one of these is true after you apply rules 1-4:
   - Two instructions cannot both be followed: stop and report the conflict.
   - A required step or check needs a change that rule 1 does not allow, or needs something
     that does not exist yet and that a different task is meant to create.
   - The plan or a project rules file says to stop in a certain case, and that case is true.
   - A tool, version, environment variable, credential or service the task needs is missing.
     Do not install, switch or invent one unless a required step tells you to.
   - You cannot tell which part of the task is yours. A detail the task leaves open is not a
     reason to stop: make a sensible choice and list it under NOTES.
   - You cannot get a required check, or the build gate, to pass within these rules.
   Missing or stale build output is not a missing prerequisite if the project already has a
   command that produces it. Run that command and continue, unless it installs packages or
   changes tracked files that rule 1 does not allow, or the plan says to stop for that
   output by name.
   Before you stop, look through the rest of the task for other blockers. Leave your
   finished edits in place.

6. FINAL MESSAGE. The task has succeeded only if every required step is done and every
   required check passes, apart from a gate your environment would not run.
   If it succeeded, end with:
     NOTES: each file added under 1c or 1d; each change from the plan's code; each detail you
     chose; each edit LEFT UNDONE; or "none".
   If you stopped, do not write the completion marker, and end with:
     DONE: what is finished, and which checks pass.
     STOPPED: every blocker, quoting the instruction or error that caused each one.
     NEEDED: for each blocker, the exact file permission, plan change, value or tool that
     would let this task finish. For a file, give the line to add to the plan:
     Possibly modify: <path> (<why>)
RULES
check_prompt_rules() {
  local prompt="$1" command="$2"
  { sed '/^   your work caused:/,$d' "$TMP/expected-rules-template"
    printf '   your work caused: %s\n' "$command"
    sed '1,/^   your work caused:/d' "$TMP/expected-rules-template"
  } > "$TMP/expected-rules"
  sed '/^PLAN CONTEXT/,$d; /^TASK SPEC/,$d' "$prompt" > "$TMP/actual-rules"
  printf '\n' >> "$TMP/expected-rules"
  diff -u "$TMP/expected-rules" "$TMP/actual-rules" || { echo 'FAIL: prompt rules differ'; exit 1; }
  for removed in 'Touch ONLY' 'EXACTLY as written' 'follow it exactly'; do
    ! grep -qF "$removed" "$prompt" || { echo "FAIL: obsolete instruction $removed"; exit 1; }
  done
  [ "$(grep -c '^TASK SPEC' "$prompt")" -eq 1 ] || exit 1
}
repo237="$TMP/phase237"; new_phase_repo "$repo237"
export CTX_DIR="$TMP/ctx237"; mkdir -p "$CTX_DIR"
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-ctx.md" "$repo237" 1 2 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: #237 phase should exit 0, got $rc"; exit 1; }
[ -f "$CTX_DIR/1" ] && [ -f "$CTX_DIR/2" ] || { ls "$CTX_DIR"; echo "FAIL: #237 expected two captured prompts"; exit 1; }
for n237 in 1 2; do
  f237="$CTX_DIR/$n237"
  check_prompt_rules "$f237" true
  [ "$(grep -c '^PLAN CONTEXT' "$f237")" -eq 1 ] || exit 1
  for want237 in "PLAN CONTEXT" "GOAL-237" "docs/specs/widget-design.md" "RULE-237" "/abs/path/specs/x.md" "Prose mentioning superpowers: and coding-build-phase.sh stays." "Ordinary blockquote stays." "Keep this worker guidance." "Two instructions cannot both be followed: stop and report the conflict." "instructions addressed to the orchestrator"; do
    grep -qF "$want237" "$f237" || { cat "$f237"; echo "FAIL: #237 task $n237 prompt missing '$want237'"; exit 1; }
  done
  for token237 in /abs/path/specs/x.md projects/agent-tooling/specs/2026-06-15-x-spec.md /abs/specs/a.md /abs/specs/b.md /abs/specs/c.md '[[2026-06-12-x-design]]' docs/b.md docs/c.md docs/d.md docs/e.md; do
    [ "$(grep -cxF "> Spec: $token237" "$f237")" -eq 1 ] || { cat "$f237"; echo "FAIL: missing or duplicate spec $token237"; exit 1; }
  done
  for unwanted237 in 'Executed unattended' 'REQUIRED SUB-SKILL' 'coding-build-phase.sh' 'superpowers:' '> **For agentic workers:**' 'reaches the coding agent' 'type: plan'; do
    ! grep -vFx "Prose mentioning superpowers: and coding-build-phase.sh stays." "$f237" | grep -qF "$unwanted237" || { cat "$f237"; echo "FAIL: leaked $unwanted237"; exit 1; }
  done
  rule_line="$(grep -nF "RULE-237" "$f237" | head -1 | cut -d: -f1)"
  spec_line="$(grep -nF "TASK SPEC" "$f237" | head -1 | cut -d: -f1)"
  [ "$rule_line" -lt "$spec_line" ] || { cat "$f237"; echo "FAIL: #237 plan context must precede the task spec"; exit 1; }
done
grep -qF "BODY-ONE" "$CTX_DIR/1" && ! grep -qF "BODY-TWO" "$CTX_DIR/1" || { echo "FAIL: #237 task 1 prompt should carry only its own body"; exit 1; }
grep -qF "BODY-TWO" "$CTX_DIR/2" && ! grep -qF "BODY-ONE" "$CTX_DIR/2" || { echo "FAIL: #237 task 2 prompt should carry only its own body"; exit 1; }
rm -f "$CTX_DIR"/*
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$repo237" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$CTX_DIR/1" ] || { echo "$out"; echo "FAIL: #237 no-preamble phase should dispatch"; exit 1; }
! grep -qF "PLAN CONTEXT" "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo "FAIL: #237 a plan with no preamble must not get a PLAN CONTEXT block"; exit 1; }
check_prompt_rules "$CTX_DIR/1" true
# Shell metacharacters must reach the worker without evaluation.
literal_build="$(cat <<'BUILD'
printf 'single' "double" $HOME `touch "$CTX_DIR/backtick-ran"` \end
BUILD
)"
for literal_plan in "$TMP/plan.md" "$TMP/plan-ctx.md"; do
  rm -f "$CTX_DIR"/*
  out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" "$SELF_DIR/coding-build-phase.sh" codex "$literal_plan" "$repo237" 1 --build-cmd "$literal_build" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { echo "$out"; exit 1; }
  check_prompt_rules "$CTX_DIR/1" "$literal_build"
  [ ! -e "$CTX_DIR/backtick-ran" ] || { echo 'FAIL: build command evaluated'; exit 1; }
done
rm -f "$CTX_DIR"/*
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" CODING_BUILD_PLAN_CONTEXT_MAX=40 "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-ctx.md" "$repo237" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$CTX_DIR/1" ] || { echo "$out"; echo "FAIL: #237 capped phase should dispatch"; exit 1; }
grep -qF "[plan context truncated: first 40 of" "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo "FAIL: #237 over-cap preamble needs a truncation note"; exit 1; }
! grep -qF "RULE-237" "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo "FAIL: #237 cap was not applied"; exit 1; }
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" CODING_BUILD_PLAN_CONTEXT_MAX=lots "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-ctx.md" "$repo237" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 2 ] || { echo "$out"; echo "FAIL: #237 a non-numeric cap should exit 2, got $rc"; exit 1; }
# Boundary and decimal parsing use a preamble with an exact, known length.
printf 'abcdefghij\n### Task 1: x\nbody\n### Task 2: y\nbody two\n' > "$TMP/boundary.md"
for cap237 in 10 9 08; do
  rm -f "$CTX_DIR"/*
  out="$(cd "$TMP" && CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" CODING_BUILD_PLAN_CONTEXT_MAX="$cap237" "$SELF_DIR/coding-build-phase.sh" codex boundary.md "$repo237" 1 2 --build-cmd true)"; rc=$?
  [ "$rc" -eq 0 ] && [ -f "$CTX_DIR/1" ] && [ -f "$CTX_DIR/2" ] || { echo "FAIL: cap $cap237 did not dispatch task 1: $out"; exit 1; }
  if [ "$cap237" = 10 ]; then
    ! grep -qF 'plan context truncated' "$CTX_DIR/1" || { echo 'FAIL: exact cap truncated'; exit 1; }
    ! printf '%s' "$out" | grep -qF 'WARNING:' || { echo 'FAIL: exact cap warned'; exit 1; }
  else
    expected237="$cap237"; [ "$cap237" != 08 ] || expected237=8
    grep -qF "first $expected237 of 10" "$CTX_DIR/1" || { echo 'FAIL: decimal cap/note'; exit 1; }
    grep -qF "full plan at $TMP/boundary.md" "$CTX_DIR/1" || { echo 'FAIL: relative plan not absolutized'; exit 1; }
    ! printf '%s\n' "$out" | grep -qF 'truncated: [plan context truncated:' || { echo "$out"; echo 'FAIL: duplicate warning text'; exit 1; }
    [ "$(printf '%s\n' "$out" | grep -cF 'WARNING: plan context truncated')" -eq 1 ] || { echo 'FAIL: expected one stdout warning'; exit 1; }
  fi
done
out="$(CODING_BUILD_PLAN_CONTEXT_MAX=0 "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$repo237" 1 --build-cmd true)"; rc=$?
[ "$rc" -eq 2 ] || { echo 'FAIL: zero cap accepted'; exit 1; }
printf '%s\n' "$out" | grep -qF 'PHASE=error: CODING_BUILD_PLAN_CONTEXT_MAX must be a positive whole number of characters' || { echo "$out"; echo 'FAIL: zero cap diagnostic missing'; exit 1; }
printf '  \n\t\n### Task 1: x\nbody\n' > "$TMP/whitespace.md"
rm -f "$CTX_DIR"/*
CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/whitespace.md" "$repo237" 1 --build-cmd true >/dev/null
[ -f "$CTX_DIR/1" ] || { echo 'FAIL: whitespace prompt not captured'; exit 1; }
! grep -qF 'PLAN CONTEXT' "$CTX_DIR/1" || { echo 'FAIL: whitespace context emitted'; exit 1; }
for front237 in unclosed crlf; do
  rm -f "$CTX_DIR"/*
  if [ "$front237" = unclosed ]; then
    printf '%s\n' '---' 'KEEP-UNCLOSED' 'title: x' '> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:x ... `/abs/specs/s.md`' '### Task 1: x' body > "$TMP/front.md"
  else
    printf '%s\r\n' '---' 'HIDE-CRLF' '---' 'KEEP-CRLF' '### Task 1: x' body > "$TMP/front.md"
  fi
  CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/front.md" "$repo237" 1 --build-cmd true >/dev/null
  [ -f "$CTX_DIR/1" ] || { echo 'FAIL: frontmatter prompt not captured'; exit 1; }
  if [ "$front237" = unclosed ]; then
    grep -qxF KEEP-UNCLOSED "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo 'FAIL: unclosed frontmatter swallowed preamble'; exit 1; }
    ! grep -qF 'REQUIRED SUB-SKILL' "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo 'FAIL: unclosed frontmatter leaked banner'; exit 1; }
    grep -qxF '> Spec: /abs/specs/s.md' "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo 'FAIL: unclosed frontmatter lost spec'; exit 1; }
  else
    ! grep -qF HIDE-CRLF "$CTX_DIR/1" && grep -qxF KEEP-CRLF "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo 'FAIL: CRLF frontmatter'; exit 1; }
  fi
done
unset CTX_DIR
echo "test #237 plan context reaches every task prompt PASS"

# foundry#261: a task block ends at any level-2 heading, so a plan's closing sections stay out
# of the prompt. A "## " line inside a code fence is task content, and an unclosed fence must
# not swallow the next task.
cat > "$TMP/plan-261.md" <<'PLAN'
### Task 1: quotes a document
BEFORE-FENCE
```markdown
## Quoted heading
QUOTED-BODY
```
AFTER-FENCE
#### Subheading
SUB-BODY
## Stage 2 heading
STAGE-TEXT
### Task 2: nested fences
````markdown
```
## Nested heading
```
NESTED-BODY
````
~~~
## Tilde heading
```
## Backtick inside tilde
~~~
TILDE-AFTER
```inline``` is not a fence
## Orchestrator steps
ORCH-TEXT open a PR and merge it
## Self-review
SELF-TEXT
PLAN
cat > "$TMP/plan-261-unclosed.md" <<'PLAN'
### Task 1: unclosed
```
OPEN-FENCE-BODY
## Inside unclosed
INSIDE-UNCLOSED
### Task 2: next
NEXT-BODY
## Closing notes
CLOSING-TEXT
PLAN
printf '%s\r\n' '### Task 1: crlf' '```' '## Quoted crlf' '```' 'CRLF-AFTER' '## Trailing' 'CRLF-TRAILING' > "$TMP/plan-261-crlf.md"
repo261="$TMP/phase261"; new_phase_repo "$repo261"
export CTX_DIR="$TMP/ctx261"; mkdir -p "$CTX_DIR"
expect_261() { # <prompt file> <want|deny> <literal>...
  local f261="$1" mode261="$2"; shift 2
  local w261
  for w261 in "$@"; do
    if [ "$mode261" = want ]; then
      grep -qF -- "$w261" "$f261" || { cat "$f261"; echo "FAIL: #261 $f261 should carry '$w261'"; exit 1; }
    else
      ! grep -qF -- "$w261" "$f261" || { cat "$f261"; echo "FAIL: #261 $f261 should not carry '$w261'"; exit 1; }
    fi
  done
}
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-261.md" "$repo261" 1 2 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: #261 phase should exit 0, got $rc"; exit 1; }
expect_261 "$CTX_DIR/1" want BEFORE-FENCE '## Quoted heading' QUOTED-BODY AFTER-FENCE '#### Subheading' SUB-BODY
expect_261 "$CTX_DIR/1" deny STAGE-TEXT NESTED-BODY
expect_261 "$CTX_DIR/2" want '## Nested heading' NESTED-BODY '## Tilde heading' '## Backtick inside tilde' TILDE-AFTER '```inline``` is not a fence'
expect_261 "$CTX_DIR/2" deny '## Orchestrator steps' ORCH-TEXT SELF-TEXT
rm -f "$CTX_DIR"/*
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-261-unclosed.md" "$repo261" 1 2 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: #261 unclosed-fence phase should exit 0, got $rc"; exit 1; }
expect_261 "$CTX_DIR/1" want OPEN-FENCE-BODY INSIDE-UNCLOSED
expect_261 "$CTX_DIR/1" deny NEXT-BODY
expect_261 "$CTX_DIR/2" want NEXT-BODY
expect_261 "$CTX_DIR/2" deny CLOSING-TEXT
rm -f "$CTX_DIR"/*
out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan-261-crlf.md" "$repo261" 1 --build-cmd true 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "$out"; echo "FAIL: #261 CRLF phase should exit 0, got $rc"; exit 1; }
expect_261 "$CTX_DIR/1" want '## Quoted crlf' CRLF-AFTER
expect_261 "$CTX_DIR/1" deny CRLF-TRAILING
# A closed fence protects every "## " line, including quoted Phase and Self-Review headings, and
# only a real closer ends it. Unfenced, those headings still end the block.
printf '%s\n' '### Task 1: closers' '```' '## Phase 1 quoted' '## Self-Review quoted' '```bash' '## Info not a closer' '```' \
  'AFTER-INFO' '```' '## Longer closer' '````' 'AFTER-LONG' '   ```' '## Indented fence' '    ```' '## Four spaces not a closer' '   ```' \
  'AFTER-INDENT' '    ```' '## Four spaces not an opener' 'INDENT-TRAILING' > "$TMP/plan-261-closers.md"
printf '%s\n' '### Task 1: real phase' 'PHASE-BODY' '## Phase 2' 'PHASE-TEXT' > "$TMP/plan-261-phase.md"
printf '%s\n' '### Task 1: real self-review' 'SELF-BODY' '## Self-Review' 'SELF-REVIEW-TEXT' > "$TMP/plan-261-self.md"
printf '### Task 1: tab closer\n```\n## Tab quoted\n```\t\nTAB-AFTER\n## Trailing\nTAB-TRAILING\n' > "$TMP/plan-261-tab.md"
printf '%s\n' '### Task 1: stray fence' 'STRAY-BODY' '```' '## Orchestrator steps' 'STRAY-TEXT' > "$TMP/plan-261-stray.md"
# A heredoc in a fence hides its document: the inner closer would otherwise close the outer fence
# and the document's next "## " would cut the task mid-file. Here-strings, comments, a glued "1<<n"
# and a lower-case "a << b" open nothing.
printf '%s\n' '### Task 1: heredoc' '```bash' "cat > f <<'EOF'" '```sh' 'inner' '```' '## Quoted section' 'TAIL' 'EOF' '```' 'STEP-2' \
  '### Notes' 'NOTES-BODY' '~~~ `x`' '## Tilde info quoted' '~~~' 'AFTER-TILDE' '```' 'echo $((1<<n)) ; a << b ; cat <<<word' '```' 'AFTER-SHIFT' \
  '## Orchestrator steps' 'HEREDOC-TRAILING' > "$TMP/plan-261-heredoc.md"
printf '%s\n' '### Task 1: heredoc variants' '```' 'cat <<-"END"' '```' '## Dash quoted' '	END' 'python3 - <<PY' '## Python quoted' 'PY' '```' 'VARIANTS-AFTER' '## Trailing' 'VARIANTS-TRAILING' > "$TMP/plan-261-heredoc2.md"
run_261() { # <plan> <task id>
  rm -f "$CTX_DIR"/*
  out="$(CODING_BUILD_PHASE_DISPATCH="$TMP/ctxbin/coding-dispatch.sh" PATH="$TMP/ctxbin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$1" "$repo261" "$2" --build-cmd true 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && [ -f "$CTX_DIR/1" ] || { echo "$out"; echo "FAIL: #261 $1 phase should dispatch and exit 0, got $rc"; exit 1; }
}
run_261 "$TMP/plan-261-closers.md" 1
expect_261 "$CTX_DIR/1" want '## Phase 1 quoted' '## Self-Review quoted' '## Info not a closer' AFTER-INFO '## Longer closer' AFTER-LONG '## Indented fence' '## Four spaces not a closer' AFTER-INDENT
expect_261 "$CTX_DIR/1" deny '## Four spaces not an opener' INDENT-TRAILING
printf '%s\n' "$out" | grep -qF 'task 1 stops at heading: ## Four spaces not an opener' || { echo "$out"; echo "FAIL: #261 the stopping heading should be named"; exit 1; }
run_261 "$TMP/plan-261-heredoc.md" 1
expect_261 "$CTX_DIR/1" want '## Quoted section' TAIL STEP-2 '### Notes' NOTES-BODY '## Tilde info quoted' AFTER-TILDE AFTER-SHIFT
grep -qxF EOF "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo "FAIL: #261 the heredoc's end line should reach the worker"; exit 1; }
expect_261 "$CTX_DIR/1" deny '## Orchestrator steps' HEREDOC-TRAILING
run_261 "$TMP/plan-261-heredoc2.md" 1
expect_261 "$CTX_DIR/1" want '## Dash quoted' '## Python quoted' VARIANTS-AFTER
expect_261 "$CTX_DIR/1" deny VARIANTS-TRAILING
# Each heredoc spelling keeps its document and still stops at the closing section.
heredoc_261() { # <opener line> <end line>
  printf '%s\n' '### Task 1: spelling' '```bash' "$1" '```sh' 'inner' '```' '## Quoted' 'AFTER-DOC' "$2" '```' 'STEP-AFTER' '## notes' 'SPELLING-TRAILING' > "$TMP/plan-261-spelling.md"
  run_261 "$TMP/plan-261-spelling.md" 1
  expect_261 "$CTX_DIR/1" want '## Quoted' AFTER-DOC STEP-AFTER
  expect_261 "$CTX_DIR/1" deny SPELLING-TRAILING
  grep -qxF -- "$2" "$CTX_DIR/1" || { cat "$CTX_DIR/1"; echo "FAIL: #261 the prompt lost the end line '$2'"; exit 1; }
  ! printf '%s\n' "$out" | grep -qF 'task 1 ends inside' || { echo "$out"; echo "FAIL: #261 a closed heredoc must not warn: $1"; exit 1; }
}
heredoc_261 "cat << 'EOF'" EOF
heredoc_261 "cat<<'EOF'" EOF
heredoc_261 'cat <<\EOF' EOF
heredoc_261 'cat << EOF' EOF
heredoc_261 'cat <<EOF > f' EOF
heredoc_261 "cat <<'END-OF-DOC'" END-OF-DOC
heredoc_261 "cat <<'plan.md'" plan.md
heredoc_261 "cat <<'END DOC'" 'END DOC'
heredoc_261 "   cat <<'EOF'" '   EOF'
heredoc_261 'cat <<-EOF' "$(printf '\tEOF')"
heredoc_261 'cat <<- EOF' "$(printf '\tEOF')"
heredoc_261 'python3 - <<PY' PY
heredoc_261 'cat <<MY_END2' MY_END2
# The end word must match the whole line.
printf '%s\n' '### Task 1: exact word' '```' "cat <<'EOF'" 'EOFISH' '```' '## Still quoted' 'EOF' '```' 'EXACT-AFTER' '## Trailing' 'EXACT-TRAILING' > "$TMP/plan-261-exact.md"
run_261 "$TMP/plan-261-exact.md" 1
expect_261 "$CTX_DIR/1" want '## Still quoted' EXACT-AFTER
expect_261 "$CTX_DIR/1" deny EXACT-TRAILING
for opener261 in 'cat <<EOF' 'cat << EOF'; do
  printf '%s\r\n' '### Task 1: crlf heredoc' '```' "$opener261" '```sh' 'inner' '```' '## Quoted' 'EOF' '```' 'CRLF-DOC-AFTER' '## Trailing' 'CRLF-DOC-TRAILING' > "$TMP/plan-261-crlf2.md"
  run_261 "$TMP/plan-261-crlf2.md" 1
  expect_261 "$CTX_DIR/1" want '## Quoted' CRLF-DOC-AFTER
  expect_261 "$CTX_DIR/1" deny CRLF-DOC-TRAILING
done
# Text that only resembles a heredoc opens nothing, so the closing section stays out, silently.
printf '%s\n' '### Task 1: not heredocs' '```' 'x = a << b' 'y = 1<<n' 'std::cout <<endl;' '# prefer cat <<EOF over echo' '  # prefer cat <<EOF here' 'cat <<<word' 'cat <<< "$x"' "cat <<<'word'" '```' 'NOT-AFTER' '## Trailing' 'NOT-TRAILING' > "$TMP/plan-261-not.md"
run_261 "$TMP/plan-261-not.md" 1
expect_261 "$CTX_DIR/1" want NOT-AFTER
expect_261 "$CTX_DIR/1" deny NOT-TRAILING
! printf '%s\n' "$out" | grep -qF 'task 1 ends inside' || { echo "$out"; echo "FAIL: #261 these lines must not read as heredocs"; exit 1; }
# A heredoc outside any fence hides nothing.
printf '%s\n' '### Task 1: unfenced' 'run cat <<EOF' '## Trailing' 'UNFENCED-TRAILING' > "$TMP/plan-261-unfenced.md"
run_261 "$TMP/plan-261-unfenced.md" 1
expect_261 "$CTX_DIR/1" deny UNFENCED-TRAILING
# An accepted false open leaks as it did before #261, and says so, naming the word.
printf '%s\n' '### Task 1: false open' '```' 'mask = 1 <<bits' '```' '## Orchestrator steps' 'FALSE-OPEN-TEXT' > "$TMP/plan-261-false.md"
run_261 "$TMP/plan-261-false.md" 1
expect_261 "$CTX_DIR/1" want FALSE-OPEN-TEXT
printf '%s\n' "$out" | grep -qF 'task 1 ends inside a heredoc that never reached bits' || { echo "$out"; echo "FAIL: #261 a false open should warn and name its word"; exit 1; }
# An unterminated heredoc still stops at the next task, and warns.
printf '%s\n' '### Task 1: unterminated' '```' 'cat <<EOF' 'NEVER-CLOSED' '### Task 2: next' 'NEXT-AFTER-HEREDOC' > "$TMP/plan-261-open.md"
run_261 "$TMP/plan-261-open.md" 1
expect_261 "$CTX_DIR/1" want NEVER-CLOSED
expect_261 "$CTX_DIR/1" deny NEXT-AFTER-HEREDOC
printf '%s\n' "$out" | grep -qF 'task 1 ends inside a heredoc that never reached EOF' || { echo "$out"; echo "FAIL: #261 an unterminated heredoc should warn"; exit 1; }
# A fence left open at the next task warns as well.
run_261 "$TMP/plan-261-unclosed.md" 1
printf '%s\n' "$out" | grep -qF 'task 1 ends inside an open code fence' || { echo "$out"; echo "FAIL: #261 a fence open at the next task should warn"; exit 1; }
run_261 "$TMP/plan-261-phase.md" 1
expect_261 "$CTX_DIR/1" want PHASE-BODY
expect_261 "$CTX_DIR/1" deny PHASE-TEXT
run_261 "$TMP/plan-261-self.md" 1
expect_261 "$CTX_DIR/1" want SELF-BODY
expect_261 "$CTX_DIR/1" deny SELF-REVIEW-TEXT
run_261 "$TMP/plan-261-tab.md" 1
expect_261 "$CTX_DIR/1" want '## Tab quoted' TAB-AFTER
expect_261 "$CTX_DIR/1" deny TAB-TRAILING
run_261 "$TMP/plan-261-stray.md" 1
expect_261 "$CTX_DIR/1" want STRAY-TEXT
printf '%s\n' "$out" | grep -qF 'task 1 ends inside an open code fence' || { echo "$out"; echo "FAIL: #261 an open fence at the end of a block should warn"; exit 1; }
run_261 "$TMP/plan-261.md" 1
! printf '%s\n' "$out" | grep -qF 'open code fence' || { echo "$out"; echo "FAIL: #261 a balanced block must not warn"; exit 1; }
unset CTX_DIR
echo "test #261 task block ends at a level-2 heading outside a fence PASS"

# #234: unavailable agents block either phase mode without committing.
printf '#!/usr/bin/env bash\necho "DISPATCH_RESULT kind=unavailable reason=capacity"\nexit 6\n' > "$TMP/bin/coding-dispatch.sh"
for mode234 in in-place worktree; do
  repo234="$TMP/phase234-$mode234"; new_phase_repo "$repo234"
  head234="$(git -C "$repo234" rev-parse HEAD)"
  args234=(--in-place); [ "$mode234" != worktree ] || args234=(--worktree)
  out="$(PATH="$TMP/bin:$PATH" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$repo234" 1 ${args234[@]+"${args234[@]}"} --build-cmd true 2>&1)"; rc=$?
  [ "$rc" -eq 6 ] && printf '%s\n' "$out" | grep -qF 'PHASE=blocked-unavailable:1' || { echo "FAIL: #234 $mode234 rc=$rc $out"; exit 1; }
  [ "$(git -C "$repo234" rev-parse HEAD)" = "$head234" ] && [ "$(git -C "$repo234" rev-list --all --count)" -eq 1 ] || { echo 'FAIL: #234 phase committed'; exit 1; }
  echo "test #234 $mode234 PASS"
done

# Typed result validation and in-place completion ownership.
mkdir -p "$TMP/typed"
cat > "$TMP/typed/dispatch" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$TYPED_ARGS"
cp "$3" "$TYPED_PROMPT"
if [ "${TYPED_EDIT:-0}" = 1 ]; then echo residue >> "$2/tracked.txt"; fi
echo 'WORKER| DISPATCH_RESULT kind=ok reason=changes'
[ "${TYPED_LINE:-missing}" = missing ] || printf '%s\n' "$TYPED_LINE"
exit "$TYPED_RC"
STUB
chmod +x "$TMP/typed/dispatch"
export TYPED_ARGS="$TMP/typed/args" TYPED_PROMPT="$TMP/typed/prompt"
TYPED_REPO="$TMP/typed-repo"; new_phase_repo "$TYPED_REPO"
phase_typed() {
  out=$(CODING_BUILD_PHASE_DISPATCH="$TMP/typed/dispatch" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$TYPED_REPO" 1 --in-place --build-cmd true "$@" 2> "$TMP/typed/stderr"); rc=$?
  last=$(printf '%s\n' "$out" | tail -n 1)
}
for row in 'ok noop 0' 'build-failed gate 1' 'error usage 2' 'unavailable capacity 6' 'refused review-pin 9' 'unfinished no-marker 10' 'hung timeout 11' 'build-unverified no-gate 12' 'rejected scope 13' 'rejected shared-config 13' 'interrupted signal 143'; do
  read -r k r expected <<< "$row"
  export TYPED_RC="$expected" TYPED_LINE="DISPATCH_RESULT kind=$k reason=$r"
  phase_typed
  [ "$rc" -eq "$expected" ] || { echo "$out"; echo "FAIL: typed $k exit"; exit 1; }
  if [ "$k" = refused ]; then
    grep -q '^PHASE=refused:' "$TMP/typed/stderr" || { echo 'FAIL: refused stderr'; exit 1; }
  elif [ "$k" = ok ]; then
    [[ "$last" = PHASE=ok*worktree=none* ]] || { echo "$out"; exit 1; }
  else
    [[ "$last" = PHASE=*kind=$k*reason=$r*branch=*worktree=none ]] || { echo "$out"; echo 'FAIL: last typed phase line'; exit 1; }
  fi
done
for pair in '0 missing' '1 ok' '0 trailing' '0 malformed' '0 unknown'; do
  read -r TYPED_RC variant <<< "$pair"; export TYPED_RC
  case "$variant" in
    missing) TYPED_LINE=missing ;;
    ok) TYPED_LINE='DISPATCH_RESULT kind=ok reason=changes' ;;
    trailing) TYPED_LINE=$(printf 'DISPATCH_RESULT kind=ok reason=changes\ntrailing output') ;;
    malformed) TYPED_LINE='DISPATCH_RESULT kind=ok reason=changes extra' ;;
    unknown) TYPED_LINE='DISPATCH_RESULT kind=other reason=unknown' ;;
  esac
  export TYPED_LINE
  TYPED_REPO="$TMP/invalid-$variant"; new_phase_repo "$TYPED_REPO"
  before=$(git -C "$TYPED_REPO" rev-parse HEAD)
  export TYPED_EDIT=1
  phase_typed
  unset TYPED_EDIT
  [ "$rc" -eq 2 ] && [[ "$last" = *'kind=error reason=no-result'* ]] && [ "$(git -C "$TYPED_REPO" rev-parse HEAD)" = "$before" ] || { echo "$out"; echo 'FAIL: invalid result accepted'; exit 1; }
done
TYPED_REPO="$TMP/typed-repo"
export TYPED_RC=10 TYPED_LINE='DISPATCH_RESULT kind=unfinished reason=no-marker'
phase_typed
[ "$rc" -eq 10 ] && grep -qx -- --in-place "$TYPED_ARGS" && grep -qx -- --commit-subject "$TYPED_ARGS" && grep -qxF "feat(typed-repo): task 1 via codex" "$TYPED_ARGS" || { echo 'FAIL: in-place subject forwarding'; exit 1; }
if grep -E 'git commit|_coding-result.json' "$TYPED_PROMPT"; then echo 'FAIL: phase owns completion instructions'; exit 1; fi
grep -qF "$TMP/typed/dispatch" "$TMP/typed/stderr" || { echo 'FAIL: override disclosure'; exit 1; }
if grep -E '(^|[[:space:]])coding-dispatch.sh[[:space:]]' "$SELF_DIR/coding-build-phase.sh" | grep -v '^#'; then echo 'FAIL: PATH dispatch'; exit 1; fi
echo 'test all typed kinds, invalid results, in-place ownership and override PASS'

# Usage contradictions must not reach dispatch.
for option in --worktree --setup --base --allow-stale-base --unknown; do
  rm -f "$TYPED_ARGS"
  extra=("$option")
  case "$option" in --setup|--base) extra+=(true) ;; esac
  phase_typed "${extra[@]}"
  [ "$rc" -eq 2 ] && [[ "$last" = PHASE=error:* ]] && [ ! -e "$TYPED_ARGS" ] || { echo "$out"; echo "FAIL: contradiction $option"; exit 1; }
done
rm -f "$TYPED_ARGS"
out=$(CODING_DISPATCH_WORKTREE=resume CODING_BUILD_PHASE_DISPATCH="$TMP/typed/dispatch" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$TYPED_REPO" 1 --in-place --build-cmd true); rc=$?
[ "$rc" -eq 2 ] && [[ "$out" = *'env -u CODING_DISPATCH_WORKTREE'* ]] && [ ! -e "$TYPED_ARGS" ] || { echo 'FAIL: caller slug contradiction'; exit 1; }
rm -f "$TYPED_ARGS"
out=$(CODING_BUILD_PHASE_DISPATCH="$TMP/typed/dispatch" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$TYPED_REPO" 1 --unknown --build-cmd true); rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$TYPED_ARGS" ] || { echo 'FAIL: unknown option'; exit 1; }
echo 'test contradictory and unknown options PASS'

# Retry fixtures use real dispatch in a path containing spaces.
mkdir -p "$TMP/retry worker"
cat > "$TMP/retry worker/codex" <<'STUB'
#!/usr/bin/env bash
wd=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then wd="$2"; shift 2; else shift; fi
done
cat > "$RETRY_LOG/prompt"
echo "$wd" > "$RETRY_LOG/path"
n=0; [ ! -f "$RETRY_LOG/count" ] || n=$(cat "$RETRY_LOG/count")
n=$((n + 1)); echo "$n" > "$RETRY_LOG/count"
if [ "$RETRY_MODE" = middle ] && [ "$n" != 2 ]; then
  echo success >> "$wd/tracked.txt"
  printf '{"status":"complete"}' > "$wd/_coding-result.json"
  exit 0
fi
if [ "$n" -eq 2 ] && [ "$RETRY_MODE" != middle ]; then
  git -C "$wd" status --porcelain --untracked-files=all -- :/ > "$RETRY_LOG/second-status"
  [ ! -f "$wd/ignored" ] || touch "$RETRY_LOG/ignored-kept"
  if [ "$RETRY_MODE" != twice ]; then
    if [ "$RETRY_MODE" != noop ]; then echo success >> "$wd/tracked.txt"; fi
    printf '{"status":"complete"}' > "$wd/_coding-result.json"
    exit 0
  fi
fi
case "$RETRY_MODE" in
  locked-empty) git -C "$wd" worktree lock "$wd"; exit 0 ;;
  submodule|submodule-empty)
    git -C "$wd" -c protocol.file.allow=always submodule update --init -q
    echo inside >> "$wd/sub/tracked.txt"
    [ "$RETRY_MODE" != submodule-empty ] || exit 0 ;;
  empty|noop|limit) [ "$RETRY_MODE" != limit ] || echo "rate limit exceeded"; exit 0 ;;
esac
echo first >> "$wd/tracked.txt"
echo new > "$wd/new.txt"
case "$RETRY_MODE" in
  uppercase|untracked-ignore)
    mkdir -p "$wd/sub"
    name=.gitignore; [ "$RETRY_MODE" != uppercase ] || name=.GITIGNORE
    echo hidden > "$wd/sub/$name"; echo hidden > "$wd/sub/hidden"
    [ "$RETRY_MODE" != uppercase ] || git -C "$wd" add "sub/$name" ;;
  reason) printf '%s\n' "$RETRY_MESSAGE" ;;
  prose) printf 'I stopped looking at the example.\n' ;;
  long) printf 'STOPPED: reason\n'; perl -e 'print "x" x 9000, "\n"' ;;
  locked) git -C "$wd" worktree lock "$wd" ;;
  index) touch "$(git -C "$wd" rev-parse --absolute-git-dir)/index.lock" ;;
  nested) mkdir "$wd/nested"; git -C "$wd/nested" init -q; echo nested > "$wd/nested/file"; git -C "$wd/nested" add .; git -C "$wd/nested" commit -qm nested ;;
  ignore) printf 'hidden\n' >> "$wd/.gitignore"; echo hidden > "$wd/hidden" ;;
  committed) git -C "$wd" add .; git -C "$wd" commit -qm worker ;;
  patchfail) common=$(git -C "$wd" rev-parse --git-common-dir); echo blocked > "$common/coding-dispatch-fail-patches" ;;
esac
STUB
cat > "$TMP/retry worker/dispatch" <<'STUB'
#!/usr/bin/env bash
n=0; [ ! -f "$RETRY_LOG/calls" ] || n=$(cat "$RETRY_LOG/calls")
n=$((n + 1)); echo "$n" > "$RETRY_LOG/calls"
printf '%s\n' "$@" > "$RETRY_LOG/argv.$n"
if [ "$RETRY_MODE" = submodule-empty ]; then
  # Real dispatch sees dirty submodules; isolate the phase's empty-diff guard.
  "$REAL_DISPATCH" "$@" > "$RETRY_LOG/raw"
  rc=$?
  sed 's/^DISPATCH=fail:.*/DISPATCH=fail: empty diff (agent changed nothing, rc=0)/' "$RETRY_LOG/raw"
  exit "$rc"
fi
exec "$REAL_DISPATCH" "$@"
STUB
chmod +x "$TMP/retry worker/codex" "$TMP/retry worker/dispatch"
export REAL_DISPATCH="$SELF_DIR/coding-dispatch.sh"
retry_check() {
  local expected="$1"; shift
  if ! "$@"; then echo "$out"; echo "FAIL: retry-$retry_case: $expected"; exit 1; fi
}
run_retry() {
  retry_case=$1; export RETRY_MODE=$2
  RETRY_LOG="$TMP/retry-$retry_case"; export RETRY_LOG; mkdir -p "$RETRY_LOG"
  retry_repo="$RETRY_LOG/repo space"; new_phase_repo "$retry_repo"
  if [ "$RETRY_MODE" = older ] || [ "$RETRY_MODE" = noop ]; then
    git -C "$retry_repo" branch older-base
    echo caller >> "$retry_repo/tracked.txt"
    git -C "$retry_repo" add .; git -C "$retry_repo" commit -qm caller
  fi
  case "$RETRY_MODE" in submodule|submodule-empty)
    source_repo="$RETRY_LOG/source"; new_phase_repo "$source_repo"
    git -C "$retry_repo" -c protocol.file.allow=always submodule add -q "$source_repo" sub
    git -C "$retry_repo" commit -qam submodule
    git -C "$retry_repo" config submodule.recurse true ;;
  esac
  retry_base=$(git -C "$retry_repo" rev-parse HEAD)
  shift 2
  retry_slug="retry-$retry_case"
  [ "${RETRY_IN_PLACE:-0}" = 0 ] || retry_slug=""
  retry_tasks=(1)
  [ "${RETRY_TASKS:-1}" != '1 2 3' ] || retry_tasks=(1 2 3)
  out=$(PATH="${RETRY_SHIM:-$TMP/retry worker}:$TMP/retry worker:$PATH" CODING_BUILD_PHASE_DISPATCH="${RETRY_DISPATCH:-$TMP/retry worker/dispatch}" CODING_DISPATCH_WORKTREE="$retry_slug" \
    "$SELF_DIR/coding-build-phase.sh" codex "${RETRY_PLAN:-$TMP/plan.md}" "$retry_repo" "${retry_tasks[@]}" --build-cmd true "$@" 2> "$RETRY_LOG/stderr"); rc=$?
  retry_path=$(cat "$RETRY_LOG/path")
}
export PHASE_AGENT_PASS=dummy PHASE_GATE_PASS=dummy
run_retry edits edits --pass-env PHASE_AGENT_PASS --pass-env-gate PHASE_GATE_PASS
for attempt in 1 2; do
  for flag in --pass-env --pass-env-gate; do
    retry_check "attempt $attempt forwards $flag" grep -Fxq -- "$flag" "$RETRY_LOG/argv.$attempt"
  done
  retry_check "attempt $attempt forwards agent name" grep -Fxq PHASE_AGENT_PASS "$RETRY_LOG/argv.$attempt"
  retry_check "attempt $attempt forwards gate name" grep -Fxq PHASE_GATE_PASS "$RETRY_LOG/argv.$attempt"
done
retry_check 'clean suppresses Removing lines' test "$(printf '%s\n' "$out" | grep -c '^Removing ')" = 0
retry_check "successful retry exits zero" test "$rc" -eq 0
retry_check 'reset suppresses HEAD message' test "$(printf '%s\n' "$out" | grep -c '^HEAD is now at')" = 0
retry_check "retry dispatches twice" test "$(cat "$RETRY_LOG/count")" = 2
retry_check "second attempt starts clean" test ! -s "$RETRY_LOG/second-status"
retry_patch=$(printf '%s\n' "$out" | sed -n 's/^PHASE_RETRY .* patch=//p')
retry_check "first patch exists" test -s "$retry_patch"
retry_check "patch keeps tracked edit" grep -q '+first' "$retry_patch"
retry_check "patch keeps new file" grep -q '+new' "$retry_patch"
retry_check "retry creates one commit" test "$(git -C "$retry_path" rev-list --count "$retry_base..HEAD")" = 1
retry_check "retry prompt explains prior attempt" grep -q 'earlier attempt' "$RETRY_LOG/prompt"
retry_check "retry prompt requests stop report" grep -q 'STOPPED: report' "$RETRY_LOG/prompt"
for mode in uppercase untracked-ignore submodule submodule-empty; do
  run_retry "$mode" "$mode"
  retry_check 'protected changes allow one dispatch' test "$(cat "$RETRY_LOG/calls")" = 1
  case "$mode" in
    uppercase|untracked-ignore)
      retry_check 'hidden file kept' test -f "$retry_path/sub/hidden"
      retry_check 'ignore guard keeps tracked edit' grep -q first "$retry_path/tracked.txt" ;;
    *) retry_check 'submodule edit kept' grep -q inside "$retry_path/sub/tracked.txt" ;;
  esac
  if [ "$mode" = submodule-empty ]; then
    retry_check 'submodule-only dispatch reports empty diff' grep -q '^DISPATCH=fail: empty diff' <<< "$out"
    retry_check 'dirty empty diff skips reset' test "$(printf '%s\n' "$out" | grep -c 'Retry stopped:')" = 0
  fi
done
run_retry twice twice
retry_check "second failure exits unfinished" test "$rc" -eq 10
retry_check "second failure dispatches twice" test "$(cat "$RETRY_LOG/count")" = 2
retry_check "both failures save patches" test "$(printf '%s\n' "$out" | grep -c '; patch: ')" = 2
# shellcheck disable=SC2016
first_patch=$(printf '%s\n' "$out" | sed -n 's/^DISPATCH=fail:.*; patch: //p' | head -n 1)
retry_check "second failure names first patch" grep -Fxq "Second attempt failed; first attempt patch=$first_patch" <<< "$out"
for message in 'STOPPED: reason' '**STOPPED:** reason' '**STOPPED**: reason' '- STOPPED: reason' '1. Stopped: reason' '## STOPPED: reason' 'BLOCKED: reason' 'NEEDED: reason'; do
  export RETRY_MESSAGE="$message"
  run_retry "reason-$(echo "$message" | cksum | cut -d ' ' -f 1)" reason
  retry_check "reported stop exits unfinished" test "$rc" -eq 10
  retry_check "reported stop dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
  retry_check "reported stop keeps edits" grep -q first "$retry_path/tracked.txt"
  # shellcheck disable=SC2016
  retry_check "reported stop explains skip" bash -c '[[ "$1" = *"WORKER| lines above"* ]]' _ "$out"
done
for mode in prose empty; do
  run_retry "$mode" "$mode"
  retry_check "silent retry succeeds" test "$rc" -eq 0
  retry_check "silent retry dispatches twice" test "$(cat "$RETRY_LOG/count")" = 2
done
for mode in long locked locked-empty ignore index nested committed; do
  run_retry "$mode" "$mode"
  if [ "$mode" = nested ]; then
    retry_check 'nested repository stops after clean' test "$(cat "$RETRY_LOG/calls")" = 1
  fi
  retry_check "guarded stop uses one dispatch" test "$(cat "$RETRY_LOG/calls")" = 1
  retry_check "guarded stop exits unfinished" test "$rc" -eq 10
  retry_check "guarded stop dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
  # shellcheck disable=SC2016
  retry_check "guarded stop emits no retry" bash -c '[[ "$1" != *PHASE_RETRY* ]]' _ "$out"
  case "$mode" in
    locked|ignore|index) retry_check "guarded stop keeps new file" test -f "$retry_path/new.txt" ;;
    committed) retry_check "worker commit kept" test "$(git -C "$retry_path" rev-list --count "$retry_base..HEAD")" = 1 ;;
  esac
  if [ "$mode" = ignore ]; then
    retry_check "ignored file kept" test -f "$retry_path/hidden"
    retry_check "ignore rule kept" grep -q hidden "$retry_path/.gitignore"
  fi
  if [ "$mode" = nested ] || [ "$mode" = index ]; then
    # shellcheck disable=SC2016
    retry_check "failed reset names partly reset tree" bash -c '[[ "$1" = *"partly reset"*"patch="* ]]' _ "$out"
  fi
done
for mode in older noop; do
  run_retry "base-$mode" "$mode" --base older-base --setup "printf 'ignored\\n' >> \"\$(git rev-parse --git-path info/exclude)\"; touch ignored; echo setup >> '$TMP/retry-setup-$mode'"
  retry_check "base retry succeeds" test "$rc" -eq 0
  retry_check "base retry dispatches twice" test "$(cat "$RETRY_LOG/count")" = 2
  retry_check "setup runs once" test "$(wc -l < "$TMP/retry-setup-$mode" | tr -d ' ')" = 1
  retry_check "ignored setup file kept" test -f "$RETRY_LOG/ignored-kept"
  if grep -Eq '^--(setup|base|allow-stale-base)$' "$RETRY_LOG/argv.2"; then
    echo "FAIL: retry-$retry_case: provisioning flags on second attempt"; exit 1
  fi
  retry_check "retry retains requested ancestry" test "$(git -C "$retry_path" merge-base HEAD older-base)" = "$(git -C "$retry_repo" rev-parse older-base)"
  if [ "$mode" = noop ]; then
    retry_check "noop retains requested base" test "$(git -C "$retry_path" rev-parse HEAD)" = "$(git -C "$retry_repo" rev-parse older-base)"
    retry_check "noop reports no changes" grep -q 'Task 1 made no changes' <<< "$out"
  fi
done
for mode in patchfail limit; do
  run_retry "$mode" "$mode"
  retry_check "unsuitable failure exits unfinished" test "$rc" -eq 10
  retry_check "unsuitable failure dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
  if [ "$mode" = patchfail ]; then retry_check "patch failure keeps edits" grep -q first "$retry_path/tracked.txt"; fi
  if [ "$mode" = limit ]; then retry_check "possible limit reported" grep -q 'possible limit, not confirmed' <<< "$out"; fi
done
for mode in edits committed; do
  export CODING_DISPATCH_RM_ON_FAIL=1
  run_retry "removed-$mode" "$mode"
  unset CODING_DISPATCH_RM_ON_FAIL
  retry_check "removed worktree exits unfinished" test "$rc" -eq 10
  retry_check "removed worktree dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
done
export RETRY_IN_PLACE=1
run_retry in-place edits --in-place
unset RETRY_IN_PLACE
retry_check "in-place exits unfinished" test "$rc" -eq 10
retry_check "in-place dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
export RETRY_IN_PLACE=1 RETRY_MESSAGE='STOPPED: fixture reason'
run_retry in-place-reason reason --in-place
unset RETRY_IN_PLACE
retry_check 'in-place has no retry skip note' test "$(printf '%s\n' "$out" | grep -c 'Retry skipped')" = 0
printf '### Task 1: first\nfirst\n### Task 2: second\nsecond\n### Task 3: third\nthird\n' > "$TMP/retry-plan"
export RETRY_PLAN="$TMP/retry-plan" RETRY_TASKS='1 2 3'
run_retry middle middle
unset RETRY_PLAN RETRY_TASKS
retry_check "middle retry succeeds" test "$rc" -eq 0
retry_check "middle retry calls four workers" test "$(cat "$RETRY_LOG/count")" = 4
retry_check "middle retry creates three commits" test "$(git -C "$retry_path" rev-list --count "$retry_base..HEAD")" = 3
# The real dispatcher always emits a message header; omit it only in this fixture.
cat > "$TMP/retry worker/no-message" <<'STUB'
#!/usr/bin/env bash
"$REAL_DISPATCH" "$@" > "$RETRY_LOG/dispatch-output"
rc=$?
sed '/^WORKER_MESSAGE /d' "$RETRY_LOG/dispatch-output"
exit "$rc"
STUB
chmod +x "$TMP/retry worker/no-message"
export REAL_DISPATCH="$SELF_DIR/coding-dispatch.sh" RETRY_DISPATCH="$TMP/retry worker/no-message"
run_retry no-message edits
unset RETRY_DISPATCH
retry_check "missing header exits unfinished" test "$rc" -eq 10
retry_check "missing header dispatches once" test "$(cat "$RETRY_LOG/count")" = 1
# Alter complete real output to isolate each conservative retry guard.
cat > "$TMP/retry worker/guard-dispatch" <<'STUB'
#!/usr/bin/env bash
n=0; [ ! -f "$RETRY_LOG/calls" ] || n=$(cat "$RETRY_LOG/calls")
echo "$((n + 1))" > "$RETRY_LOG/calls"
"$REAL_DISPATCH" "$@" > "$RETRY_LOG/raw"
rc=$?
if [ "$rc" -eq 0 ]; then cat "$RETRY_LOG/raw"; exit 0; fi
wd=$(cat "$RETRY_LOG/path")
case "$RETRY_GUARD" in
  branch) git -C "$wd" checkout -qb other ;;
  head) git -C "$wd" -c user.name=t -c user.email=t@example.com commit --allow-empty -qm moved ;;
  outside|link|empty-patch)
    patch=$(sed -n 's/^DISPATCH=fail:.*; patch: //p' "$RETRY_LOG/raw")
    if [ "$RETRY_GUARD" = outside ]; then
      cp "$patch" "$RETRY_LOG/outside.patch"; replacement="$RETRY_LOG/outside.patch"
    elif [ "$RETRY_GUARD" = empty-patch ]; then
      replacement="$(dirname "$patch")/empty.patch"; : > "$replacement"
    else
      replacement="$(dirname "$patch")/link.patch"; ln -s "$patch" "$replacement"
    fi
    sed "s|; patch: .*|; patch: $replacement|" "$RETRY_LOG/raw"
    exit "$rc" ;;
esac
case "$RETRY_GUARD" in
  kind) sed 's/kind=unfinished reason=no-marker/kind=hung reason=timeout/' "$RETRY_LOG/raw"; exit 11 ;;
  reason) sed 's/kind=unfinished reason=no-marker/kind=unfinished reason=worker-exit/' "$RETRY_LOG/raw" ;;
  *) cat "$RETRY_LOG/raw" ;;
esac
exit "$rc"
STUB
chmod +x "$TMP/retry worker/guard-dispatch"
export RETRY_DISPATCH="$TMP/retry worker/guard-dispatch"
for RETRY_GUARD in head branch kind reason outside link empty-patch; do
  export RETRY_GUARD
  mode=empty
  case "$RETRY_GUARD" in outside|link|empty-patch) mode=edits ;; esac
  run_retry "guard-$RETRY_GUARD" "$mode"
  retry_check "$RETRY_GUARD guard allows one dispatch" test "$(cat "$RETRY_LOG/calls")" = 1
  case "$RETRY_GUARD" in outside|link|empty-patch)
    retry_check "$RETRY_GUARD guard preserves tracked edits" grep -q first "$retry_path/tracked.txt"
    retry_check "$RETRY_GUARD guard preserves new file" test -f "$retry_path/new.txt" ;;
  esac
done
unset RETRY_DISPATCH RETRY_GUARD
# Signal fixtures retain real dispatch.
cat > "$TMP/retry worker/signal-dispatch" <<'STUB'
#!/usr/bin/env bash
n=0; [ ! -f "$RETRY_LOG/calls" ] || n=$(cat "$RETRY_LOG/calls")
echo "$((n + 1))" > "$RETRY_LOG/calls"
echo "$PPID" > "$RETRY_LOG/phase-pid"
"$REAL_DISPATCH" "$@"
rc=$?
if [ "${RETRY_SIGNAL:-}" = second-refused ] && [ "$(cat "$RETRY_LOG/count")" = 2 ]; then
  echo 'DISPATCH_RESULT kind=refused reason=review-pin'
  exit 9
fi
if [ "${RETRY_SIGNAL:-}" = second ] && [ "$(cat "$RETRY_LOG/count")" = 2 ]; then
  kill -TERM "$PPID"
fi
touch "$RETRY_LOG/dispatched"
exit "$rc"
STUB
mkdir -p "$TMP/retry git"
cat > "$TMP/retry git/git" <<'STUB'
#!/usr/bin/env bash
if [ -f "$RETRY_LOG/dispatched" ] && [ ! -f "$RETRY_LOG/signalled" ]; then
  case " $* " in
    *' commit -q -m '*)
      if [ "$RETRY_SIGNAL" = commit-fail ]; then exit 1; fi ;;
    *' status --porcelain '*)
      if [ "$RETRY_SIGNAL" = before ]; then
        touch "$RETRY_LOG/signalled"; kill -TERM "$(cat "$RETRY_LOG/phase-pid")"
      fi ;;
    *' reset -q --hard '*)
      if [ "$RETRY_SIGNAL" = reset ]; then
        touch "$RETRY_LOG/signalled"
        mkfifo "$RETRY_LOG/reset-release"
        (kill -TERM "$(cat "$RETRY_LOG/phase-pid")"; echo release > "$RETRY_LOG/reset-release") &
        sender=$!
        read -r release < "$RETRY_LOG/reset-release"
        wait "$sender"
      fi ;;
    *' clean -'*'fd '*)
      if [ "$RETRY_SIGNAL" = after ]; then
        "$RETRY_REAL_GIT" "$@" || exit $?
        touch "$RETRY_LOG/signalled"; kill -TERM "$(cat "$RETRY_LOG/phase-pid")"
        exit 0
      fi ;;
  esac
fi
exec "$RETRY_REAL_GIT" "$@"
STUB
chmod +x "$TMP/retry worker/signal-dispatch" "$TMP/retry git/git"
export RETRY_REAL_GIT="$real_git" RETRY_DISPATCH="$TMP/retry worker/signal-dispatch" RETRY_SHIM="$TMP/retry git"
for RETRY_SIGNAL in before after reset second commit-fail second-refused; do
  export RETRY_SIGNAL
  run_retry "signal-$RETRY_SIGNAL" edits
  if [ "$RETRY_SIGNAL" = second-refused ]; then
    first_patch=$(printf '%s\n' "$out" | sed -n 's/^DISPATCH=fail:.*; patch: //p' | head -n 1)
    retry_check 'second refusal exits refused' test "$rc" -eq 9
    retry_check 'refusal stdout ends with dispatch result' test "$(printf '%s\n' "$out" | tail -n 1)" = 'DISPATCH_RESULT kind=refused reason=review-pin'
    retry_check 'second refusal names first patch on stderr' grep -Fxq "Second attempt failed; first attempt patch=$first_patch" "$RETRY_LOG/stderr"
    retry_check 'refusal stderr ends with phase result' grep -q '^PHASE=refused:' <(tail -n 1 "$RETRY_LOG/stderr")
    continue
  fi
  if [ "$RETRY_SIGNAL" = commit-fail ]; then
    first_patch=$(printf '%s\n' "$out" | sed -n 's/^DISPATCH=fail:.*; patch: //p' | head -n 1)
    retry_check 'second commit failure exits error' test "$rc" -eq 2
    retry_check 'second commit failure names first patch' grep -Fxq "Second attempt succeeded but its commit failed; first attempt patch=$first_patch" <<< "$out"
    continue
  fi
  retry_check "signal exits interrupted" test "$rc" -eq 143
  retry_check "signal dispatch count" test "$(cat "$RETRY_LOG/calls")" = "$([ "$RETRY_SIGNAL" = second ] && echo 2 || echo 1)"
  retry_check "signal result replayed" grep -q 'kind=interrupted reason=signal' <<< "$out"
  retry_check "signal fixture triggered" test -f "$RETRY_LOG/$([ "$RETRY_SIGNAL" = second ] && echo dispatched || echo signalled)"
  if [ "$RETRY_SIGNAL" = before ]; then
    retry_check 'edits kept after signal' grep -q first "$retry_path/tracked.txt"
    retry_check 'new file kept after signal' test -f "$retry_path/new.txt"
  else
    first_patch=$(printf '%s\n' "$out" | sed -n 's/^DISPATCH=fail:.*; patch: //p' | head -n 1)
    note="Retry interrupted: the tree may be partly reset"
    [ "$RETRY_SIGNAL" != second ] || note="Second attempt failed"
    retry_check 'interruption names first patch' grep -Fxq "$note; first attempt patch=$first_patch" <<< "$out"
  fi
  if [ "$RETRY_SIGNAL" != second ] && [[ "$out" = *PHASE_RETRY* ]]; then echo "FAIL: retry-$retry_case: retry after signal"; exit 1; fi
done
unset RETRY_REAL_GIT RETRY_DISPATCH RETRY_SHIM RETRY_SIGNAL
echo 'test silent stop retry and conservative refusals PASS'

# Real dispatch provisions once, refuses dirty reuse, and resumes the same worktree.
mkdir -p "$TMP/resume-worker"
cat > "$TMP/resume-worker/codex" <<'STUB'
#!/usr/bin/env bash
wd=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then wd="$2"; shift 2; else shift; fi
done
cat > "$RESUME_LOG/prompt"
printf '%s\n' "$wd" >> "$RESUME_LOG/paths"
n=0; [ ! -f "$RESUME_LOG/count" ] || n=$(cat "$RESUME_LOG/count")
n=$((n + 1)); echo "$n" > "$RESUME_LOG/count"
case "$RESUME_MODE:$n" in
  provision:1) ;;
  unfinished:2) echo unfinished >> "$wd/tracked.txt"; echo "STOPPED: fixture keeps edits"; exit 0 ;;
  unavailable:*) "$CODEX_LIMIT_FIXTURE"; echo 'Selected model is at capacity'; exit 0 ;;
  *) echo changed >> "$wd/tracked.txt" ;;
esac
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
cat > "$TMP/resume-worker/dispatch" <<'STUB'
#!/usr/bin/env bash
n=0; [ ! -f "$RESUME_LOG/calls" ] || n=$(cat "$RESUME_LOG/calls")
n=$((n + 1)); echo "$n" > "$RESUME_LOG/calls"
printf '%s\n' "$@" > "$RESUME_LOG/argv.$n"
exec "$REAL_DISPATCH" "$@"
STUB
chmod +x "$TMP/resume-worker/codex" "$TMP/resume-worker/dispatch"
export REAL_DISPATCH="$SELF_DIR/coding-dispatch.sh" RESUME_LOG="$TMP/resume-log"
mkdir -p "$RESUME_LOG"
RESUME_REPO="$TMP/with space/resume-repo"; new_phase_repo "$RESUME_REPO"
creation_base=$(git -C "$RESUME_REPO" rev-parse HEAD)
git -C "$RESUME_REPO" branch creation-base "$creation_base"
echo caller >> "$RESUME_REPO/tracked.txt"; git -C "$RESUME_REPO" add -A; git -C "$RESUME_REPO" commit -qm caller
caller_head=$(git -C "$RESUME_REPO" rev-parse HEAD)
printf '### Task 1: first\nfirst\n### Task 2: second\nsecond\n### Task 3: third\nthird\n' > "$TMP/resume-plan"
run_resume() {
  out=$(PATH="$TMP/resume-worker:$PATH" CODING_BUILD_PHASE_DISPATCH="$TMP/resume-worker/dispatch" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/resume-plan" "$RESUME_REPO" "$@" --build-cmd true 2> "$RESUME_LOG/stderr"); rc=$?
  last=$(printf '%s\n' "$out" | tail -n 1)
}
export RESUME_MODE=provision
run_resume 1 2 --allow-stale-base --base creation-base --setup "echo setup >> '$RESUME_LOG/setup'"
[ "$rc" -eq 0 ] && [[ "$last" = PHASE=ok*'— land with:'* ]] || { echo "$out"; cat "$RESUME_LOG/stderr"; echo 'FAIL: provision'; exit 1; }
[ "$(wc -l < "$RESUME_LOG/setup" | tr -d ' ')" = 1 ] && [ "$(sort -u "$RESUME_LOG/paths" | wc -l | tr -d ' ')" = 1 ] || { echo 'FAIL: setup or worktree count'; exit 1; }
for flag in --base --setup --allow-stale-base; do
  grep -qx -- "$flag" "$RESUME_LOG/argv.1" || { echo "FAIL: first $flag"; exit 1; }
  if grep -qx -- "$flag" "$RESUME_LOG/argv.2"; then echo "FAIL: repeated $flag"; exit 1; fi
done
provision_path=$(head -n 1 "$RESUME_LOG/paths")
[ "$(git -C "$provision_path" rev-parse HEAD^)" = "$creation_base" ] && [ "$(git -C "$RESUME_REPO" rev-parse HEAD)" = "$caller_head" ] || { echo 'FAIL: base or caller moved'; exit 1; }
# A separate invocation creates a fresh branch, then leaves task two's edit uncommitted.
rm -f "$RESUME_LOG/count" "$RESUME_LOG/paths"
export RESUME_MODE=unfinished
run_resume 1 2
[ "$rc" -eq 10 ] && [[ "$last" = 'PHASE=stopped-at:2 kind=unfinished reason=no-marker branch='*' worktree='* ]] || { echo "$out"; echo 'FAIL: unfinished stop'; exit 1; }
kept_path=${last#* worktree=}
[ -d "$kept_path" ] && grep -q unfinished "$kept_path/tracked.txt" || { echo 'FAIL: stopped edits lost'; exit 1; }
slug=$(git -C "$kept_path" symbolic-ref --short HEAD)
export CODING_DISPATCH_WORKTREE="$slug"
count_before=$(cat "$RESUME_LOG/count")
run_resume 3
[ "$rc" -eq 2 ] && [[ "$last" = *'kind=error reason=worktree-dirty'* ]] && [ "$(cat "$RESUME_LOG/count")" = "$count_before" ] || { echo "$out"; echo 'FAIL: dirty resume'; exit 1; }
git -C "$kept_path" add -A; git -C "$kept_path" commit -qm salvage
run_resume 3 --base creation-base
[ "$rc" -eq 2 ] && [[ "$last" = *'kind=error reason=usage'* ]] && [ "$(cat "$RESUME_LOG/count")" = "$count_before" ] || { echo "$out"; echo 'FAIL: mismatched base'; exit 1; }
run_resume 3 --setup true
[ "$rc" -eq 0 ] && [ "$(tail -n 1 "$RESUME_LOG/paths")" = "$kept_path" ] && grep -q -- '--setup skipped' "$RESUME_LOG/stderr" || { echo "$out"; echo 'FAIL: clean resume'; exit 1; }
unset CODING_DISPATCH_WORKTREE
# First-task capacity leaves an empty owned worktree, so phase cleans it.
export RESUME_MODE=unavailable
run_resume 1
[ "$rc" -eq 6 ] && [[ "$last" = 'PHASE=blocked-unavailable:1 kind=unavailable reason=capacity branch='*' worktree=none' ]] || { echo "$out"; echo 'FAIL: capacity cleanup'; exit 1; }
removed_slug=${last#* branch=}; removed_slug=${removed_slug% worktree=*}
if git -C "$RESUME_REPO" show-ref --verify --quiet "refs/heads/$removed_slug"; then echo 'FAIL: empty branch retained'; exit 1; fi
# A caller-named empty worktree must survive even on capacity.
export CODING_DISPATCH_WORKTREE=caller-named
run_resume 1
[ "$rc" -eq 6 ] && [[ "$last" = *'branch=caller-named worktree='* ]] && [[ "$last" != *'worktree=none' ]] && [ -d "${last#* worktree=}" ] || { echo "$out"; echo 'FAIL: caller worktree removed'; exit 1; }
unset CODING_DISPATCH_WORKTREE
echo 'test first-call provisioning, dirty/base reuse, resume and owned cleanup PASS'


# Every requested id is validated before any dispatch.
: > "$CD_ARGS_FILE"
out=$("$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$NOOP" 1 missing --build-cmd true 2>&1); rc=$?
[ "$rc" = 2 ] && [ ! -s "$CD_ARGS_FILE" ] || { echo "$out"; echo 'FAIL: missing id dispatched earlier task'; exit 1; }
echo 'test missing id before dispatch PASS'

empty_repo="$TMP/empty-env-noop"; new_phase_repo "$empty_repo"
out=$(CODING_DISPATCH_WORKTREE='' CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" PATH="$TMP/outcome-worker:$PATH" OUTCOME=noop "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$empty_repo" 1 --build-cmd true 2>&1); rc=$?
[ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q 'PHASE=ok branch=none worktree=none' || { echo "$out"; exit 1; }
echo 'test empty worktree environment cleanup PASS'

# A post-dispatch branch move and a failed status cannot become commits.
mkdir "$TMP/phase-guard"
cat > "$TMP/phase-guard/coding-dispatch.sh" <<'DISPATCH'
#!/usr/bin/env bash
set -eu
repo=$2
. "$PHASE_GUARD_LIB/hash.sh"
. "$PHASE_GUARD_LIB/snapshot.sh"
root=$(git -C "$repo" rev-parse --show-toplevel)
snapshot_layout "$root" "$CODING_DISPATCH_WORKTREE"
mkdir -p "$(dirname "$SNAPSHOT_PATH")"
git -C "$repo" worktree add -qb "$CODING_DISPATCH_WORKTREE" "$SNAPSHOT_PATH" HEAD
printf '%s\n' "$SNAPSHOT_PATH" > "$PHASE_GUARD_SEEN"
state=$(git -C "$SNAPSHOT_PATH" rev-parse --absolute-git-dir)/coding-dispatch
mkdir -p "$state"
git -C "$SNAPSHOT_PATH" rev-parse HEAD > "$state/base"
case "$PHASE_GUARD_CASE" in
 unverified) echo 'DISPATCH_RESULT kind=build-unverified reason=no-gate'; exit 12 ;;
 head-tree)
  echo gated > "$SNAPSHOT_PATH/added"
  git -C "$SNAPSHOT_PATH" add added
  gated=$(git -C "$SNAPSHOT_PATH" write-tree)
  git -C "$SNAPSHOT_PATH" reset -q
  rm "$SNAPSHOT_PATH/added"
  echo "DISPATCH_EVIDENCE mode=worktree snapshot=$gated gated=$gated gate=given"
  echo 'DISPATCH_RESULT kind=ok reason=changes'
  exit 0 ;;
 rescue)
  git -C "$repo" update-ref "refs/coding-dispatch/rescue/$CODING_DISPATCH_WORKTREE/run" HEAD
  echo 'DISPATCH_RESULT kind=error reason=environment'; exit 2 ;;
esac
echo added > "$SNAPSHOT_PATH/added"
if [ "$PHASE_GUARD_CASE" = branch ]; then git -C "$SNAPSHOT_PATH" switch -qc other; fi
echo 'DISPATCH_EVIDENCE mode=worktree slug=fixture tool=codex rc=0 elapsed=0s limit=none marker=valid base=none head_after_worker=none snapshot=none gated=none gate=given gate_hash=none'
echo 'DISPATCH_RESULT kind=ok reason=changes'
DISPATCH
cat > "$TMP/phase-guard/git" <<'GIT'
#!/usr/bin/env bash
case " $* " in
 *' status --porcelain --untracked-files=all -- :/ '*)
  if [ "$PHASE_GUARD_CASE" = status ] && [ -f "$PHASE_GUARD_SEEN" ]; then exit 128; fi ;;
esac
exec "$PHASE_GUARD_GIT" "$@"
GIT
chmod +x "$TMP/phase-guard/"*
for guard in branch status unverified rescue head-tree; do
 guard_repo="$TMP/guard-$guard"; new_phase_repo "$guard_repo"
 guard_head=$(git -C "$guard_repo" rev-parse HEAD)
 out=$(PHASE_GUARD_GIT="$(command -v git)" PHASE_GUARD_CASE="$guard" PHASE_GUARD_LIB="$SELF_DIR/lib" PHASE_GUARD_SEEN="$TMP/seen-$guard" PATH="$TMP/phase-guard:$PATH" CODING_BUILD_PHASE_DISPATCH="$TMP/phase-guard/coding-dispatch.sh" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$guard_repo" 1 --build-cmd true 2>&1); rc=$?
 case "$guard" in
 head-tree)
   [ "$rc" -eq 2 ] &&
     printf '%s\n' "$out" | grep -Fxq '✗ Task 1 commit failed: HEAD differs from gated tree: added' &&
     printf '%s\n' "$out" | grep -q '^PHASE=stopped-at:1 kind=error reason=commit-failed ' &&
     [ "$(git -C "$(cat "$TMP/seen-$guard")" rev-parse HEAD)" = "$guard_head" ] ||
     { echo "$out"; echo 'FAIL: HEAD differs from gated tree refuses without a task commit'; exit 1; } ;;
 unverified) [ "$rc" = 12 ] || { echo "$out"; exit 1; } ;;
 rescue) [ "$rc" = 2 ] || { echo "$out"; exit 1; } ;;
 *) [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -q 'kind=error reason=commit-failed' || { echo "$out"; exit 1; } ;;
 esac
 if [ "$guard" = branch ]; then printf '%s\n' "$out" | grep -q 'HEAD is refs/heads/other' || exit 1; fi
 [ "$(git -C "$(cat "$TMP/seen-$guard")" rev-parse HEAD)" = "$guard_head" ] || exit 1
 echo "test phase $guard guard PASS"
done


mkdir "$TMP/tree-worker"
cat > "$TMP/tree-worker/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
case "$TREE_CASE" in
 rewrite) git reset --hard HEAD~1; printf '{"status":"complete"}' > _coding-result.json; exit 0 ;;
esac
echo worker > added.txt
case "$TREE_CASE" in
 unfinished|locked|inplace|gate-committed)
 git add added.txt; git commit -qm worker ;;
esac
case "$TREE_CASE" in
 unfinished) exit 1 ;;
 locked) git worktree lock "$(git rev-parse --show-toplevel)"; exit 1 ;;
esac
printf '{"status":"complete"}' > _coding-result.json
WORKER
chmod +x "$TMP/tree-worker/codex"
for tree_case in unfinished locked rewrite add gate gate-committed inplace delete hook; do
 tree_repo="$TMP/tree-$tree_case"; new_phase_repo "$tree_repo"
 git -C "$tree_repo" commit --allow-empty -qm caller
 tree_head=$(git -C "$tree_repo" rev-parse HEAD)
 if [ "$tree_case" = add ]; then git -C "$tree_repo" -c core.hooksPath=/dev/null config status.showUntrackedFiles no; fi
 if [ "$tree_case" = hook ]; then
   mkdir -p "$tree_repo/.git/hooks"
   printf '#!/bin/sh\necho hook > added.txt\ngit add added.txt\n' > "$tree_repo/.git/hooks/pre-commit"
   chmod +x "$tree_repo/.git/hooks/pre-commit"
 fi
 gate=true; mode=--worktree
 case "$tree_case" in delete) gate="rm added.txt" ;; gate|gate-committed|inplace) gate='echo gate > gate-extra';; esac
 [ "$tree_case" != inplace ] || mode=--in-place
 env_args=(env -u CODING_DISPATCH_WORKTREE)
 case "$tree_case" in add|inplace) env_args=(env CODING_DISPATCH_WORKTREE=) ;; esac
 out=$("${env_args[@]}" CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" PATH="$TMP/tree-worker:$PATH" TREE_CASE="$tree_case" "$SELF_DIR/coding-build-phase.sh" codex "$TMP/plan.md" "$tree_repo" 1 "$mode" --build-cmd "$gate" 2>&1); rc=$?
 case "$tree_case" in
 unfinished|locked|rewrite)
   expected=10; [ "$tree_case" != rewrite ] || expected=13
   path=$(printf '%s\n' "$out" | sed -n 's/^PHASE=stopped-at:.* worktree=//p')
   [ "$rc" = "$expected" ] && [ -d "$path" ] || { echo "$out"; echo "FAIL: recovery tree $tree_case"; exit 1; }
   if [ "$tree_case" != rewrite ]; then [ "$(git -C "$path" log -1 --format=%s)" = worker ] || exit 1; fi ;;
 add)
   [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -q 'Task 1 committed (' || { echo "$out"; exit 1; } ;;
 delete|hook)
   [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -q 'kind=error reason=commit-failed' && printf '%s\n' "$out" | grep -q added.txt || { echo "$out"; exit 1; }
   path=$(printf '%s\n' "$out" | sed -n 's/^PHASE=stopped-at:.* worktree=//p')
   if [ "$tree_case" = delete ]; then [ "$(git -C "$path" rev-parse HEAD)" = "$tree_head" ] || exit 1
   else printf '%s\n' "$out" | grep -F "commit $(git -C "$path" rev-parse HEAD) is not the gated tree" || exit 1; fi ;;
 gate|gate-committed|inplace)
   [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -q 'kind=error reason=commit-failed' && printf '%s\n' "$out" | grep -q gate-extra || { echo "$out"; exit 1; }
   if [ "$tree_case" != inplace ]; then
     printf '%s\n' "$out" | grep -q 'worker staging was reset; ignore gate outputs or remove them in the gate' || { echo "$out"; exit 1; }
     path=$(printf '%s\n' "$out" | sed -n 's/^PHASE=stopped-at:.* worktree=//p')
     if [ "$tree_case" = gate ]; then [ "$(git -C "$path" rev-parse HEAD)" = "$tree_head" ] || exit 1
     else [ "$(git -C "$path" log -1 --format=%s)" = worker ] || exit 1; fi
     [ -z "$(git -C "$path" diff --cached --name-only)" ] || exit 1
   else [ "$(git -C "$tree_repo" log -1 --format=%s)" = worker ] || exit 1; fi ;;
 esac
 echo "test gated tree $tree_case PASS"
done



# A settings-only rejection must retain even an otherwise empty phase worktree.
# shellcheck source=lib/timeout-bin.sh
. "$SELF_DIR/lib/timeout-bin.sh"
shared_phase_timer=$(dispatch_timeout_bin)
mkdir "$TMP/shared-bin"
cat > "$TMP/shared-bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
cat >/dev/null
echo worker >> "$SHARED_PHASE_COUNT"
git config user.name shared-phase-identity
printf '{"status":"complete"}' > _coding-result.json
STUB
chmod +x "$TMP/shared-bin/codex"
shared_phase_repo="$TMP/shared-phase"
new_phase_repo "$shared_phase_repo"
printf '### Task 1: Settings\nComplete task.\n### Task 2: Later\nComplete task.\n' > "$TMP/shared-plan.md"
export SHARED_PHASE_COUNT="$TMP/shared-count"
shared_output=$(PATH="$TMP/shared-bin:$PATH" CODING_BUILD_PHASE_DISPATCH="$SELF_DIR/coding-dispatch.sh" \
  "$shared_phase_timer" -k 2 85 "$SELF_DIR/coding-build-phase.sh" codex "$TMP/shared-plan.md" "$shared_phase_repo" 1 2 --worktree --build-cmd true 2>&1); shared_rc=$?
[ "$shared_rc" = 13 ] &&
  printf '%s\n' "$shared_output" | grep -q 'PHASE=stopped-at:1 kind=rejected reason=shared-config' &&
  [ "$(wc -l < "$SHARED_PHASE_COUNT" | tr -d ' ')" = 1 ] &&
  [ "$(git -C "$shared_phase_repo" worktree list --porcelain | grep -c '^worktree ')" = 2 ] ||
  { printf '%s\n' "$shared_output"; echo 'FAIL: shared-config phase stop retains worktree'; exit 1; }
echo 'test shared-config phase stop and retention PASS'

echo "ALL PASS"
