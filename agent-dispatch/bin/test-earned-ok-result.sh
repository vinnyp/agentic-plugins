#!/usr/bin/env bash
# Earned-ok regressions are split across this suite and the -2/-3 wrappers.
# This file owns all case bodies and labels; --all runs all three shares.
set -uo pipefail
BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env

# Explicit fixture controls for scrubbed dispatch children.
export CODEX_LIMIT_FIXTURE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../test" && pwd)/fixture-codex-limit"
export CODING_DISPATCH_PASS_ENV="CODEX_LIMIT_FIXTURE EARNED_CASE EARNED_DISPATCH_SCRIPT EARNED_REAL_GIT EARNED_REPO EARNED_SCRATCH GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM LEFTOVER_CASE LEFTOVER_IMPL LEFTOVER_REAL_GIT RECOVERY_CASE RECOVERY_GIT RESULT_CASE RESULT_DISPATCH_PID RESULT_OUTSIDE RESULT_REAL_CP RESULT_REAL_GIT RESULT_REPO SAFETY_CASE TRUST_CASE TRUST_DISPATCH_SCRIPT TRUST_SCRATCH"

# Observe the selected timer under the dispatch case PATH, including group TERM.
signalled_timer_rc() (
  . "$BIN_DIR/lib/timeout-bin.sh"
  bin=$(dispatch_timeout_bin) || { printf '143\n'; exit 0; }
  "$bin" -k 30s 10s sleep 5 &
  pid=$!
  sleep 0.5
  kill -TERM -- -"$pid" 2>/dev/null || kill -TERM "$pid"
  rc=0
  wait "$pid" || rc=$?
  printf '%s\n' "$rc"
)

# Keep shard membership here and labels in the runner below. Timer and signal
# cases are spread by measured runtime, including the repeated timing probes.
list_cases() {
  case "$1" in
    1) printf '%s\n' \
      reuse-ahead reuse-diverged reuse-history-switch branch-ref-fail branch-place-detached \
      branch-switch-place scope-unmerged earned-ancestry-error earned-echo-capacity leftover-head-moved \
      leftover-empty-capture leftover-unwritable leftover-diff-worktree leftover-repeat trusted-no-gate \
      trusted-noop-fail trusted-missing trusted-directory trusted-pre trusted-required \
      trusted-advisory-cached trusted-advisory-precommit trusted-advisory-worktree earned-no-marker earned-gate-marker \
      earned-staged earned-directory earned-symlink earned-status earned-subject-newline \
      earned-subject-long pin-unknown scope mutation unknown-pair \
      reserved-pair closed-stdout final-signal timer-exec noop-gate \
      scope-remove limit patch-directory symlink-commit committed-subdir \
      remove-signal timer-late timer-126 no-timer limit-zero \
      limit-hours remove-fail remove-fail-pre ok-signal empty-keeps-patch \
      committed-symlink timer-fraction binary-patch-rm reentry-keeps-patch add-signal \
      rm-keeps-branch signal-grace stale-environment verify-fail salvage-hint-safe \
      prelaunch-dirty capture-index-copy add-fail-branch ;;
    2) printf '%s\n' \
      reuse-unknown branch-switch-rm branch-switch scope-rename-staged safety-stale-slug \
      earned-history earned-history-drop earned-unlimited124 earned-subject-empty leftover-head-inplace \
      leftover-reset-signal leftover-commit leftover-noop trusted-uncommitted trusted-make \
      trusted-untrusted trusted-code trusted-extra trusted-exec trusted-head \
      trusted-advisory trusted-noop-advisory trusted-all-files earned-committed earned-json \
      earned-exit earned-kill-late earned-kill-early earned-exec126 earned-commit-no-marker \
      earned-files earned-prompt-place earned-subject-worktree earned-env-mode branch-exists-first \
      prelaunch-signal-kept pin required capacity timeout \
      gate-signal gate-lines pre-signal after-gate-failure-signal worker-exit \
      committed-marker no-gate overlap env-slug symlink-marker \
      pre-worktree no-timer-capacity limit-invalid limit-fraction limit-no-timer \
      rm-patch-fail limit-tiny tdd-write-fail add-fail-signal add-signal-dirty \
      empty-common-dir salvage-write-fail binary-last binary-last-rm binary-only \
      config-pins gate-self-exit-signal missing-file-signal ;;
    3) printf '%s\n' \
      reuse-contained reuse-ancestry-error branch-clean branch-detach branch-switch-rewrite \
      rescue-reuse scope-rename-committed safety-untracked safety-scan earned-history-reuse \
      earned-history-fresh earned-history-timeout earned-echo earned-subject-blank leftover-unwritable-worktree \
      leftover-early-commit leftover-branch leftover-binary leftover-diff leftover-empty \
      leftover-empty-named trusted-untracked trusted-noop-none trusted-moved trusted-malformed \
      trusted-assign trusted-base trusted-undone trusted-advisory-status trusted-base-worktree \
      earned-tracked earned-hung earned-exec125 earned-exec127 earned-prompt-worktree \
      earned-modes verify-whitespace verify-subdir racy-index atomic-save \
      changes stray-commit forged usage stale \
      gate empty signal post-head unset-crash \
      reason-table log-failure gate-cancel-before-failure invalid-marker timer-kill \
      ignored-pipe scope-signal sequential timer-own125 capture-fail \
      capture-fail-rm keep-write-fail revert-fail binary-patch capture-step \
      rm-remove-fail binary-delete ;;
    all) list_cases 1; list_cases 2; list_cases 3 ;;
    *) printf 'usage: %s [--case NAME | --all | --list 1|2|3|all]\n' "$0" >&2; return 2 ;;
  esac
}

if [ "${1:-}" = --list ]; then
  list_cases "${2:-}"
  exit $?
fi

if [ "${1:-}" != --case ]; then
  case "${1:-}" in
    '') cases=$(list_cases 1) ;;
    --all) cases=$(list_cases all) ;;
    --report-case) cases=${2:?missing case name} ;;
    *) list_cases invalid; exit 2 ;;
  esac
  failures=0
  for test_case in $cases; do
    output=$(bash "$0" --case "$test_case" 2>&1); rc=$?
    # Three runs catch the no-slack mutant when launch and stub do not straddle a second boundary.
    if { [ "$test_case" = timer-fraction ] || [ "$test_case" = racy-index ]; } && [ "$rc" -eq 0 ]; then
      for _ in 2 3; do
        extra=$(bash "$0" --case "$test_case" 2>&1); extra_rc=$?
        if [ "$extra_rc" -ne 0 ]; then rc=$extra_rc; output="$output$extra"; fi
      done
    fi
    label="$test_case: typed result regression"
    case "$test_case" in
      capture-fail) label='capture-fail: unreadable file prevents rollback' ;;
      capture-fail-rm) label='capture-fail-rm: unreadable file prevents removal' ;;
      rm-patch-fail) label='rm-patch-fail: failed write preserves worktree and branch' ;;
      remove-fail) label='remove-fail: empty cleanup reports failed removal' ;;
      remove-fail-pre) label='remove-fail-pre: prelaunch cleanup reports failed removal' ;;
      ok-signal) label='ok-signal: success demotion retains reached outcome only in log' ;;
      empty-keeps-patch) label='empty-keeps-patch: empty failure preserves earlier patch bytes' ;;
      committed-symlink) label='committed-symlink: committed marker symlink is observed' ;;
      timer-fraction) label='timer-fraction: fractional timer expiry is hung on three runs' ;;
      keep-write-fail) label='keep-write-fail: failed write preserves kept tree' ;;
      tdd-write-fail) label='tdd-write-fail: failed write preserves committed HEAD' ;;
      revert-fail) label='revert-fail: failed reset is reported' ;;
      changes) label='successful change record order and evidence fields' ;;
      stray-commit) label='worker commit survives missing marker' ;;
      forged) label='forged worker and gate records stay on stderr' ;;
      usage) label='usage error without worker log' ;;
      stale) label='stale base refusal' ;;
      pin) label='active review pin refusal' ;;
      pin-unknown) label='undetermined review pin refusal' ;;
      gate) label='build gate failure' ;;
      scope) label='scope rejection has one compatibility line' ;;
      mutation) label='mutation marker rejection has one compatibility line' ;;
      required) label='missing required file has one compatibility line' ;;
      empty) label='empty diff without marker is unfinished' ;;
      capacity) label='capacity is unavailable' ;;
      timeout) label='worker timeout is hung' ;;
      signal) label='worker interruption has one result' ;;
      post-head) label='post-worker HEAD lookup failure' ;;
      gate-signal) label='TERM during gate stops it with one result' ;;
      unknown-pair) label='unknown result pair becomes internal error' ;;
      reserved-pair) label='snapshot failure result is emitted' ;;
      unset-crash) label='unset variable crash gets a final result' ;;
      reason-table) label='script and documentation reason tables agree' ;;
      gate-lines) label='multiline gate log is one command entry' ;;
      closed-stdout) label='closed stdout preserves rollback and log cleanup' ;;
      log-failure) label='log write failure preserves successful result' ;;
      patch-directory) label='patch-directory: failed patch write preserves tracked and untracked work' ;;
      symlink-marker) label='symlink-marker: outside complete marker is invalid' ;;
      symlink-commit) label='symlink-commit: unwind commits without trusting or changing target' ;;
      committed-subdir) label='committed-subdir: committed marker observed from subdirectory' ;;
      remove-signal) label='remove-signal: signal demotion preserves saved patch path' ;;
      scope-signal) label='scope-signal: rollback signal preserves out-of-scope patch' ;;
      pre-worktree) label='pre-worktree: prelaunch TERM removes worktree and branch' ;;
      sequential) label='sequential: empty worktree slug reusable with distinct run ids' ;;
      timer-late|timer-own125|timer-126|no-timer|limit-*) label="$test_case: timer classification and observed limit" ;;

    esac
    if [ "$rc" -eq 0 ]; then
      if [[ "$output" = *SKIP:* ]]; then printf '%s\n' "$output"; else printf 'PASS: %s\n' "$label"; fi
    else
      printf 'FAIL: %s\n%s\n' "$label" "$output"
      failures=$((failures + 1))
    fi
  done
  [ "$failures" -eq 0 ]
  exit $?
fi

if [[ "$2" = safety-* ]]; then
  set -eu
  safety_case=$2
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-safety.XXXXXX")
  [ -n "$scratch" ] || exit 1
  trap 'rm -rf "$scratch"' EXIT
  scratch=$(cd "$scratch" && pwd -P)
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  git -C "$repo" init -qb main
  echo base > "$repo/file"
  echo _coding-result.json > "$repo/.gitignore"
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  . "$BIN_DIR/lib/hash.sh"
  . "$BIN_DIR/lib/snapshot.sh"
  export SAFETY_SCRATCH=$scratch SAFETY_CASE=$safety_case
  cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
if [ "$SAFETY_CASE" = safety-untracked ]; then
  echo recoverable-content > new.txt
  kill -TERM "$RESULT_DISPATCH_PID"
  sleep 2
else
  echo edited >> file
  printf '{"status":"complete"}' > _coding-result.json
fi
WORKER
  chmod +x "$scratch/bin/codex"
  export PATH="$scratch/bin:$PATH"
  if [ "$safety_case" = safety-untracked ]; then
    git -C "$repo" config status.showUntrackedFiles no
    rc=0
    bash -c 'export RESULT_DISPATCH_PID=$$; exec bash "$@"' _ "$BIN_DIR/coding-dispatch.sh" --worktree codex "$repo" "$repo/file" true > "$scratch/out" 2> "$scratch/err" || rc=$?
    [ "$rc" = 143 ]
    if find "$scratch" -name new.txt -exec cat {} \; | grep -q recoverable-content; then :
    else
      grep -q recoverable-content "$repo/.git/coding-dispatch-fail-patches/"*.patch
    fi
  else
    # Each linked creator puts its dispatch worktree in a distinct namespace.
    for slug in alpha beta; do
      creator=$scratch/$slug/creator
      mkdir "$scratch/$slug"
      git -C "$repo" worktree add -qb "creator-$slug" "$creator" HEAD
      snapshot_layout "$creator" "$slug"
      case "$slug" in alpha) wt_alpha=$SNAPSHOT_PATH ;; beta) wt_beta=$SNAPSHOT_PATH ;; esac
      gate="git symbolic-ref HEAD refs/heads/$slug; touch '$scratch/ready-$slug'; sleep 3"
      CODING_DISPATCH_WORKTREE=$slug bash "$BIN_DIR/coding-dispatch.sh" --worktree codex "$creator" "$repo/file" "$gate" > "$scratch/out-$slug" 2> "$scratch/err-$slug" &
      pid=$!
      n=0
      while [ ! -f "$scratch/ready-$slug" ] && [ "$n" -lt 100 ]; do sleep .1; n=$((n+1)); done
      [ -f "$scratch/ready-$slug" ]
      kill -KILL "$pid"
      wait "$pid" 2>/dev/null || :
      git -C "$repo" worktree remove --force "$creator"
    done
    snapshot_scan "$repo" alpha 2> "$scratch/scan-alpha"
    [ "$SNAPSHOT_BLOCKED" = 1 ]
    grep -Fq "stranded snapshot in $wt_alpha" "$scratch/scan-alpha"
    grep -F "stranded snapshot in $wt_alpha " "$scratch/scan-alpha" | grep -Fq refs/coding-dispatch/snapshots/alpha
    grep -F "stranded snapshot in $wt_beta " "$scratch/scan-alpha" | grep -Fq refs/coding-dispatch/snapshots/beta
    [ "$(grep -Fc "stranded snapshot in $wt_alpha " "$scratch/scan-alpha")" -eq 1 ]
    [ "$(grep -Fc "stranded snapshot in $wt_beta " "$scratch/scan-alpha")" -eq 1 ]
    snapshot_scan "$repo" beta 2> "$scratch/scan-beta"
    [ "$SNAPSHOT_BLOCKED" = 1 ]
    grep -Fq "stranded snapshot in $wt_beta" "$scratch/scan-beta"
    if [ "$safety_case" = safety-stale-slug ]; then
      # Explicit in-place rejects an environment slug before snapshot scanning.
      cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
printf '{"status":"complete"}' > _coding-result.json
WORKER
      rc=0
      CODING_DISPATCH_WORKTREE=alpha bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$repo" "$repo/file" true > "$scratch/place-out" 2> "$scratch/place-err" || rc=$?
      [ "$rc" = 2 ]
      grep -q 'kind=error reason=usage' "$scratch/place-out"
    fi
    # The gate children were started by this case and finish within three seconds.
    sleep 4
  fi
  exit 0
fi

if [[ "$2" = leftover-* ]]; then
  set -eu
  test_case=$2
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-leftover.XXXXXX")
  [ -n "$scratch" ] || exit 1
  trap 'chmod -R u+w "$scratch"; rm -rf "$scratch"' EXIT
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  git -C "$repo" init -qb main
  printf base > "$repo/file.txt"
  printf '\000base' > "$repo/binary"
  echo _coding-result.json > "$repo/.gitignore"
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  LEFTOVER_REAL_GIT=$(command -v git)
  export LEFTOVER_CASE=$test_case LEFTOVER_REAL_GIT
  cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
case "$LEFTOVER_CASE" in leftover-empty|leftover-empty-named|leftover-noop) ;; *) printf edited >> file.txt ;; esac
case "$LEFTOVER_CASE" in
  leftover-commit|leftover-branch|leftover-head-inplace)
    git add file.txt
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
    [ "$LEFTOVER_CASE" != leftover-commit ] || printf uncommitted > other.txt ;;
  leftover-binary) printf '\000changed\377' > binary ;;
esac
case "$LEFTOVER_CASE" in leftover-commit|leftover-noop|leftover-head-moved|leftover-head-inplace) printf '{"status":"complete"}' > _coding-result.json ;; esac
WORKER
  chmod +x "$scratch/bin/codex"
  args=(--in-place); expected=10; leftover_gate=true
  case "$test_case" in
    leftover-commit) expected=12 ;;
    leftover-head-inplace)
      expected=12
      leftover_gate='git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm gate; printf gate > gate.txt' ;;
    leftover-head-moved)
      args=(--worktree); expected=12
      export CODING_DISPATCH_RM_ON_FAIL=1 CODING_DISPATCH_WORKTREE=fixed
      leftover_gate='git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm gate; printf gate > gate.txt' ;;
    leftover-early-commit) args=(--worktree); expected=143 ;;
    leftover-branch) args=(--worktree); export CODING_DISPATCH_RM_ON_FAIL=1 CODING_DISPATCH_WORKTREE=fixed ;;
    leftover-empty) args=(--worktree) ;;
    leftover-empty-named|leftover-noop|leftover-repeat|leftover-diff-worktree|leftover-unwritable-worktree) args=(--worktree); export CODING_DISPATCH_WORKTREE=fixed ;;
  esac
  [ "$test_case" != leftover-noop ] || expected=0
  [ "$test_case" != leftover-reset-signal ] || expected=143
  case "$test_case" in leftover-unwritable*) mkdir "$repo/.git/coding-dispatch-fail-patches"; chmod 500 "$repo/.git/coding-dispatch-fail-patches" ;; esac
  case "$test_case" in
    leftover-diff|leftover-diff-worktree|leftover-empty-capture)
      cat > "$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = diff ]; then
    [ "$LEFTOVER_CASE" != leftover-empty-capture ] || exit 0
    exit 128
  fi
done
exec "$LEFTOVER_REAL_GIT" "$@"
STUB
      chmod +x "$scratch/bin/git" ;;
  esac
  case "$test_case" in
    leftover-reset-signal|leftover-early-commit)
      cat > "$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
set -eu
if [ "$LEFTOVER_CASE" = leftover-reset-signal ] && [ "$1" = reset ]; then
  sleep 1
  kill -TERM "$PPID"
  sleep 2
fi
if [ "$LEFTOVER_CASE" = leftover-early-commit ] && [ "$1" = worktree ] && [ "$2" = add ]; then
  "$LEFTOVER_REAL_GIT" "$@"
  for tree in "$@"; do
    if [ -d "$tree" ] && [ -f "$tree/.git" ]; then
      printf retained > "$tree/retained"
      "$LEFTOVER_REAL_GIT" -C "$tree" add retained
      "$LEFTOVER_REAL_GIT" -C "$tree" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm retained
    fi
  done
  kill -TERM "$PPID"
  sleep 1
  exit 0
fi
exec "$LEFTOVER_REAL_GIT" "$@"
STUB
      chmod +x "$scratch/bin/git" ;;
  esac
  printf task > "$scratch/prompt"
  rc=0
  PATH="$scratch/bin:$PATH" bash "${LEFTOVER_IMPL:-$BIN_DIR/coding-dispatch.sh}" ${args[@]+"${args[@]}"} codex "$repo" "$scratch/prompt" "$leftover_gate" > "$scratch/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ] || { cat "$scratch/out"; exit 1; }
  patches=$repo/.git/coding-dispatch-fail-patches
  case "$test_case" in
    leftover-head-inplace)
      [ -z "$(git -C "$repo" status --porcelain)" ]
      [ "$(git -C "$repo" log -1 --format=%s)" = gate ]
      [ "$(git -C "$repo" rev-list --count "$base..HEAD")" = 2 ]
      grep -q gate.txt "$patches"/*.patch
      grep -q 'uncommitted changes reverted to HEAD' "$scratch/out" ;;
    leftover-head-moved)
      wt=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree \(.*\/fixed\)$/\1/p')
      [ -d "$wt" ]
      grep -q edited "$wt/file.txt"
      [ -f "$wt/gate.txt" ]
      ! grep -q gate.txt "$patches"/*.patch || exit 1
      grep -q edited "$patches"/*.patch
      grep -q 'DISPATCH_RESULT kind=build-unverified reason=head-moved' "$scratch/out" ;;
    leftover-commit)
      [ "$(git -C "$repo" log -1 --format=%s)" = worker ]
      [ -z "$(git -C "$repo" status --porcelain)" ]
      grep -q 'worker commits kept: 1' "$scratch/out"
      grep -q other.txt "$patches"/*.patch
      grep -q file.txt "$patches"/*.patch ;;
    leftover-branch)
      [ "$(git -C "$repo" rev-list --count "$base..fixed")" = 1 ]
      ! git -C "$repo" worktree list --porcelain | grep -q /fixed || exit 1
      grep -q 'branch fixed kept (1 commits)' "$scratch/out"
      test -s "$patches"/*.patch ;;
    leftover-binary)
      grep -q 'GIT binary patch' "$patches"/*.patch
      git -C "$repo" apply "$patches"/*.patch
      printf '\000changed\377' > "$scratch/expected"
      cmp "$scratch/expected" "$repo/binary" ;;
    leftover-diff*|leftover-unwritable*|leftover-empty-capture)
      grep -q 'patch not saved' "$scratch/out"
      if [ "$test_case" = leftover-diff ] || [ "$test_case" = leftover-unwritable ] || [ "$test_case" = leftover-empty-capture ]; then grep -q edited "$repo/file.txt"; else git -C "$repo" worktree list --porcelain | grep -q /fixed; fi ;;
    leftover-reset-signal)
      [ "$(find "$patches" -name '*.patch' | wc -l | tr -d ' ')" = 1 ]
      grep -q edited "$patches"/*.patch
      [ "$(grep -c '^DISPATCH=fail' "$scratch/out")" = 1 ]
      grep -q 'DISPATCH_RESULT kind=interrupted reason=signal' "$scratch/out" ;;
    leftover-early-commit)
      branch=$(git -C "$repo" branch --format='%(refname:short)' | sed '/^main$/d')
      [ "$(git -C "$repo" rev-list --count "$base..$branch")" = 1 ]
      grep -q "branch $branch kept (1 commits)" "$scratch/out" ;;
    leftover-empty)
      [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" = 1 ]
      [ "$(git -C "$repo" branch --list | wc -l | tr -d ' ')" = 1 ] ;;
    leftover-empty-named|leftover-noop)
      git -C "$repo" worktree list --porcelain | grep -q /fixed
      grep -q 'worktree kept at' "$scratch/out" ;;
    leftover-repeat)
      wt=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree \(.*\/fixed\)$/\1/p')
      # A clean retry preserves the first archive and reuses the named worktree.
      git -C "$wt" add file.txt
      git -C "$wt" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm retained
      rc=0
      PATH="$scratch/bin:$PATH" bash "${LEFTOVER_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$repo" "$scratch/prompt" true >> "$scratch/out" 2>&1 || rc=$?
      [ "$rc" = 10 ]
      [ "$(find "$patches" -name '*.patch' | wc -l | tr -d ' ')" = 2 ] ;;
  esac
  exit 0
fi
if [[ "$2" = trusted-* ]]; then
  set -eu
  test_case=$2
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/trusted-gate.XXXXXX")
  [ -n "$scratch" ] || exit 1
  trap 'rm -rf "$scratch"' EXIT
  scratch=$(cd "$scratch" && pwd -P)
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  git -C "$repo" init -qb main
  printf base > "$repo/file.txt"
  echo _coding-result.json > "$repo/.gitignore"
  printf 'test:\n\tfalse\n' > "$repo/Makefile"
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  export TRUST_CASE=$test_case TRUST_SCRATCH=$scratch
  cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
case "$TRUST_CASE" in
  trusted-noop*|trusted-untracked) ;;
  *) printf edited >> file.txt ;;
esac
if [ "$TRUST_CASE" = trusted-untracked ]; then printf new > new.txt; fi
case "$TRUST_CASE" in
  trusted-uncommitted|trusted-no-gate|trusted-untracked|trusted-noop*|trusted-advisory-worktree|trusted-base-worktree) ;;
  *)
    git add file.txt
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
    if [ "$TRUST_CASE" = trusted-undone ]; then
      git show HEAD^:file.txt > file.txt
      git add file.txt
      git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm undo
    fi ;;
esac
printf '{"status":"complete"}' > _coding-result.json
WORKER
  chmod +x "$scratch/bin/codex"
  gate='touch "$TRUST_SCRATCH/gate"'
  flags=(--in-place); expected=12; pair='build-unverified reason=untrusted-tree'
  case "$test_case" in
    trusted-uncommitted) pair='build-unverified reason=uncommitted' ;;
    trusted-no-gate|trusted-untracked) flags=(--worktree); gate=''; pair='build-unverified reason=no-gate' ;;
    trusted-noop-none) flags=(--worktree); gate=''; expected=0; pair='ok reason=noop' ;;
    trusted-noop-fail) gate=false; expected=1; pair='build-failed reason=noop-gate' ;;
    trusted-make) gate='make test'; expected=1; pair='build-failed reason=gate' ;;
    trusted-moved|trusted-assign)
      mkdir "$scratch/other"
      git -C "$scratch/other" init -q
      git -C "$scratch/other" -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm other
      gate='cd "$TRUST_SCRATCH/other" && true'
      [ "$test_case" != trusted-assign ] || gate='cd "$TRUST_SCRATCH/other"; _gate_expected_root="$PWD"; _gate_pre_top="$PWD"; expect_root="$PWD"; pre_top="$PWD"; true' ;;
    trusted-exec) gate='exec true' ;;
    trusted-base) gate='test -n "$(git diff --name-only "$CODING_DISPATCH_BASE_SHA")"'; expected=0; pair='ok reason=changes' ;;
    trusted-undone) expected=0; pair='ok reason=changes' ;;
    trusted-required) flags=(--in-place --require-file missing); expected=13; pair='rejected reason=missing-file' ;;
    trusted-head) gate='git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm gate'; pair='build-unverified reason=head-moved' ;;
    trusted-advisory|trusted-advisory-worktree|trusted-noop-advisory|trusted-advisory-cached|trusted-advisory-status|trusted-advisory-precommit|trusted-base-worktree|trusted-all-files)
      expected=0; pair='ok reason=changes'; gate='git diff --name-only HEAD | xargs true'
      case "$test_case" in
        trusted-advisory-worktree) flags=(--worktree) ;;
        trusted-noop-advisory) pair='ok reason=noop' ;;
        trusted-advisory-cached) gate='git diff --cached --name-only "$CODING_DISPATCH_BASE_SHA"' ;;
        trusted-advisory-status) gate='git status --porcelain' ;;
        trusted-advisory-precommit) gate='pre-commit() { :; }; pre-commit run' ;;
        trusted-base-worktree) flags=(--worktree); gate='test -n "$(git diff --name-only "$CODING_DISPATCH_BASE_SHA")"' ;;
        trusted-all-files) gate='pre-commit() { :; }; pre-commit run --all-files' ;;
      esac ;;

    trusted-missing|trusted-directory|trusted-untrusted|trusted-code|trusted-pre|trusted-malformed|trusted-extra)
      mkdir "$scratch/impl"
      cp -R "$BIN_DIR/lib" "$scratch/impl/lib"
      cp "${TRUST_DISPATCH_SCRIPT:-$BIN_DIR/coding-dispatch.sh}" "$scratch/impl/coding-dispatch.sh"
      cp "$BIN_DIR/review-pin.sh" "$scratch/impl/review-pin.sh"
      cat > "$scratch/impl/gate-run.sh" <<'RUNNER'
#!/usr/bin/env bash
set -eu
verdict=''
while [ $# -gt 0 ]; do
  case "$1" in --verdict-file) verdict=$2; shift 2 ;; --) break ;; *) shift ;; esac
done
[ -n "$verdict" ] || exit 0
case "$TRUST_CASE" in
  trusted-missing) exit 0 ;;
  trusted-directory) mkdir "$verdict"; exit 0 ;;
esac
tree=trusted; code=0; pre=$(git rev-parse HEAD)
case "$TRUST_CASE" in trusted-untrusted) tree=untrusted ;; trusted-code) code=2 ;; trusted-pre) pre=$(git rev-parse HEAD^) ;; esac
printf 'GATE_VERDICT tree=%s code=%s pre_head=%s post_head=%s\n' "$tree" "$code" "$pre" "$(git rev-parse HEAD)" > "$verdict"
case "$TRUST_CASE" in trusted-malformed) printf broken > "$verdict" ;; trusted-extra) printf extra >> "$verdict" ;; esac
RUNNER
      chmod +x "$scratch/impl/gate-run.sh"
      ;;
  esac
  printf "Add per-client rate limiting\n" > "$scratch/brief"
  script=${TRUST_DISPATCH_SCRIPT:-$BIN_DIR/coding-dispatch.sh}
  [ ! -d "$scratch/impl" ] || script=$scratch/impl/coding-dispatch.sh
  rc=0
  PATH="$scratch/bin:$PATH" CODING_DISPATCH_PREAMBLE="$BIN_DIR/../docs/dispatch-preamble.md" bash "$script" ${flags[@]+"${flags[@]}"} codex "$repo" "$scratch/brief" "$gate" > "$scratch/out" 2> "$scratch/err" || rc=$?
  if [ "$rc" -ne "$expected" ] || ! grep -qx "DISPATCH_RESULT kind=$pair" "$scratch/out"; then cat "$scratch/out" "$scratch/err"; exit 1; fi
  case "$test_case" in
    trusted-uncommitted|trusted-required) [ ! -e "$scratch/gate" ] ;;
    trusted-undone) [ -f "$scratch/gate" ]; ! grep -q 'ok-noop' "$scratch/out" || exit 1 ;;
    trusted-advisory*|trusted-noop-advisory) [ "$(grep -c 'WARNING: the build command selects changed files without CODING_DISPATCH_BASE_SHA and may check nothing:' "$scratch/err")" = 1 ] ;;
    trusted-base|trusted-base-worktree|trusted-all-files) ! grep -q 'WARNING: the build command selects changed files' "$scratch/err" || exit 1 ;;

  esac
  exit 0
fi

case "$2" in
  reuse-*)
  set -eu
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-reuse.XXXXXX")
  [ -n "$scratch" ] || exit 1
  scratch=$(cd "$scratch" && pwd -P)
  trap 'rm -rf "$scratch"' EXIT
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@invalid
  git -C "$repo" init -qb main
  echo base > "$repo/base"
  git -C "$repo" add .
  git -C "$repo" commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  . "$BIN_DIR/lib/hash.sh"
  . "$BIN_DIR/lib/snapshot.sh"
  snapshot_layout "$repo" recovery
  wt=$SNAPSHOT_PATH
  git -C "$repo" worktree add -qb recovery "$wt"
  echo slug > "$wt/slug"
  git -C "$wt" add .
  git -C "$wt" commit -qm slug
  ref=refs/coding-dispatch/rescue/recovery/saved/branch
  target=$base
  case "$2" in
    reuse-ahead|reuse-diverged)
      parent=$base
      [ "$2" != reuse-ahead ] || parent=$(git -C "$wt" rev-parse HEAD)
      git -C "$wt" checkout --detach -q "$parent"
      echo saved > "$wt/saved"
      git -C "$wt" add .
      git -C "$wt" commit -qm saved
      target=$(git -C "$wt" rev-parse HEAD)
      git -C "$wt" switch -q recovery ;;
    reuse-history-switch)
      ref=refs/coding-dispatch/rescue/recovery/saved/history
      git -C "$wt" switch -qc other ;;
    reuse-unknown) ref=refs/coding-dispatch/rescue/recovery/saved/other ;;
  esac
  git -C "$repo" update-ref "$ref" "$target"
  if [ "$2" = reuse-ahead ]; then
    tree=$(git -C "$repo" rev-parse "$target^{tree}")
    tag_tip=$(echo tag | git -C "$repo" commit-tree "$tree" -p "$target")
    git -C "$repo" tag recovery "$tag_tip"
  fi
  if [ "$2" = reuse-ancestry-error ]; then
    RECOVERY_GIT=$(command -v git)
    export RECOVERY_GIT
    cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
case "$*" in *'merge-base --is-ancestor'*) exit 128 ;; esac
exec "$RECOVERY_GIT" "$@"
GIT
    chmod +x "$scratch/bin/git"
  fi
  echo task > "$scratch/prompt"
  rc=0
  PATH="$scratch/bin:$PATH" CODING_DISPATCH_WORKTREE=recovery bash "$BIN_DIR/coding-dispatch.sh" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
  if [ "$2" = reuse-ancestry-error ]; then
    grep -q 'reason=internal' "$scratch/out" || { cat "$scratch/out" "$scratch/err"; exit 1; }
    exit 0
  fi
  [ "$rc" = 2 ] || { cat "$scratch/out" "$scratch/err"; exit 1; }
  case "$2" in
    reuse-contained)
      ! grep -q 'cherry-pick\|merge --ff-only' "$scratch/err" || exit 1
      grep -q 'nothing is missing' "$scratch/err" || exit 1
      printf -v expected 'inspect with: git -C %q log -1 %q' "$wt" "$ref" ;;
    reuse-ahead) printf -v expected 'recover with: git -C %q merge --ff-only %q' "$wt" "$ref" ;;
    reuse-diverged)
      printf -v expected 'recover with: git -C %q cherry-pick %q' "$wt" "refs/heads/recovery..$ref"
      grep -Fx "$expected" "$scratch/err" || exit 1
      eval "${expected#recover with: }"
      [ "$(cat "$wt/saved")" = saved ] && [ "$(cat "$wt/slug")" = slug ] || exit 1 ;;
    reuse-history-switch)
      printf -v expected 'recover with: git -C %q switch recovery' "$wt"
      [ "$(grep -Fc "$expected" "$scratch/err")" = 1 ] || exit 1
      switch_line=$(grep -nF "$expected" "$scratch/err" | cut -d: -f1)
      printf -v expected 'recover with: git -C %q reset --keep %q' "$wt" "$ref"
      reset_line=$(grep -nF "$expected" "$scratch/err" | cut -d: -f1)
      [ "$switch_line" -lt "$reset_line" ] || exit 1 ;;
    reuse-unknown)
      grep -q 'unknown kind' "$scratch/err" || exit 1
      printf -v expected 'inspect with: git -C %q log -1 %q' "$wt" "$ref" ;;
  esac
  grep -Fx "$expected" "$scratch/err" || exit 1
  exit 0 ;;
esac

case "$2" in
  branch-ref-fail|branch-switch-rm|branch-clean|branch-place-detached|branch-switch|branch-detach|branch-switch-place|branch-switch-rewrite|rescue-reuse|scope-rename-staged|scope-rename-committed|scope-unmerged)
  set -eu
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-recovery.XXXXXX")
  [ -n "$scratch" ] || exit 1
  scratch=$(cd "$scratch" && pwd -P)
  trap 'rm -rf "$scratch"' EXIT
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@invalid
  git -C "$repo" init -qb main
  echo _coding-result.json > "$repo/.gitignore"
  echo base > "$repo/outside"
  git -C "$repo" add .
  git -C "$repo" commit -qm base
  git -C "$repo" branch conflict
  echo caller > "$repo/outside"
  git -C "$repo" commit -qam caller
  base=$(git -C "$repo" rev-parse HEAD)
  export RECOVERY_CASE=$2
  cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
case "$RECOVERY_CASE" in
 branch-ref-fail|branch-switch|branch-switch-rm|branch-clean|branch-switch-place) git switch -qc other ;;
 branch-switch-rewrite) git switch -qc other HEAD~1 ;;
 branch-place-detached) git switch -qc x ;;
 branch-detach) git checkout --detach -q ;;
 rescue-reuse) git reset --hard HEAD~1 ;;
 scope-rename-staged|scope-rename-committed) git mv outside inside ;;
 scope-unmerged)
   git show conflict:outside > outside
   echo conflict > outside
   tree=$(git hash-object -w outside)
   base=$(git rev-parse conflict)
   idx=$(mktemp)
   GIT_INDEX_FILE="$idx" git read-tree "$base"
   GIT_INDEX_FILE="$idx" git update-index --cacheinfo "100644,$tree,outside"
   t=$(GIT_INDEX_FILE="$idx" git write-tree)
   c=$(echo conflict | git commit-tree "$t" -p "$base")
   rm "$idx"
   git restore outside
   git merge --no-edit "$c" || : ;;
esac
case "$RECOVERY_CASE" in
 branch-clean) ;;
 scope-rename-staged|scope-unmerged) ;;
 scope-rename-committed) git commit -qm worker ;;
 *) echo worker > inside; git add -A; git commit -qm worker ;;
esac
[ "$RECOVERY_CASE" != branch-switch-rm ] || echo dirty > dirty
printf '{"status":"complete"}' > _coding-result.json
WORKER
  chmod +x "$scratch/bin/codex"
  echo task > "$scratch/prompt"
  RECOVERY_GIT="$(command -v git)"
  export RECOVERY_GIT
  if [ "$2" = branch-ref-fail ]; then
    cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
case "$*" in 'update-ref refs/coding-dispatch/rescue/'*) exit 1 ;; esac
exec "$RECOVERY_GIT" "$@"
GIT
    chmod +x "$scratch/bin/git"
  fi
  export PATH="$scratch/bin:$PATH" CODING_DISPATCH_WORKTREE=recovery
  flags=(--worktree)
  case "$2" in branch-switch-rm|branch-clean) unset CODING_DISPATCH_WORKTREE; export CODING_DISPATCH_RM_ON_FAIL=1 ;; esac
  case "$2" in branch-place-detached) git -C "$repo" checkout --detach -q; flags=(--in-place); unset CODING_DISPATCH_WORKTREE ;; esac
  case "$2" in branch-switch-place) flags=(--in-place); unset CODING_DISPATCH_WORKTREE ;; esac
  case "$2" in scope-*) flags+=(--allow-path inside) ;; esac
  rc=0
  bash "$BIN_DIR/coding-dispatch.sh" "${flags[@]}" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
  reason='branch-switched'
  case "$2" in scope-*) reason=scope ;; rescue-reuse) reason=history-rewritten ;; esac
  [ "$rc" = 13 ] && grep -q "DISPATCH_RESULT kind=rejected reason=$reason" "$scratch/out" || { cat "$scratch/out" "$scratch/err"; exit 1; }
  case "$2" in
    branch-ref-fail)
      grep -q 'could not create rescue ref' "$scratch/err" || exit 1
      . "$BIN_DIR/lib/hash.sh"
      . "$BIN_DIR/lib/snapshot.sh"
      snapshot_layout "$repo" recovery
      printf -v expected 'recover with: git -C %q switch recovery' "$SNAPSHOT_PATH"
      grep -Fx "$expected" "$scratch/err" || exit 1
      grep -q 'worktree kept' "$scratch/out" || exit 1 ;;
    branch-*)
      ref=$(git -C "$repo" for-each-ref --format='%(refname)' refs/coding-dispatch/rescue/)
      [ -n "$ref" ]
      case "$ref" in */branch) ;; *) exit 1 ;; esac
      wt=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | tail -n 1)
      case "$2" in branch-switch-place|branch-place-detached) wt=$repo ;; esac
      slug=$(git -C "$repo" for-each-ref --format='%(refname:short)' refs/heads/ | sed '/^main$/d; /^conflict$/d; /^other$/d; /^x$/d')
      target=$slug
      case "$2" in branch-switch-place) target=main ;; branch-place-detached) target="--detach $base" ;; esac
      if [ "$2" = branch-place-detached ]; then printf -v expected 'recover with: git -C %q switch --detach %q' "$wt" "$base"
      else printf -v expected 'recover with: git -C %q switch %q' "$wt" "$target"; fi
      grep -Fx "$expected" "$scratch/err" || exit 1
      [ -d "$wt" ] || exit 1
      if [ "$2" = branch-switch-rm ]; then grep -q 'until recovered' "$scratch/out" && [ -f "$wt/dirty" ] || exit 1; fi
      case "$2" in
        branch-switch-rm|branch-clean) git -C "$repo" show-ref --verify "refs/heads/$slug"; grep -q 'worktree kept' "$scratch/out" || { cat "$scratch/out"; exit 1; } ;;
      esac
      if [ "$2" != branch-clean ]; then [ "$(git -C "$repo" log -1 --format=%s "$ref")" = worker ] || exit 1; fi
      if [ "$2" = branch-switch ] || [ "$2" = branch-switch-rewrite ]; then
        rc=0
        bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
        [ "$rc" = 2 ] || exit 1
        grep -Fx "$expected" "$scratch/err" || exit 1
        if [ "$2" = branch-switch ]; then printf -v expected 'recover with: git -C %q merge --ff-only %q' "$wt" "$ref"
        else printf -v expected 'recover with: git -C %q cherry-pick %q' "$wt" "refs/heads/$slug..$ref"; fi
        grep -Fx "$expected" "$scratch/err" || exit 1
        git -C "$wt" switch -q "$slug"
        rc=0
        bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
        [ "$rc" = 2 ] && [ "$(grep -c '^recover with:' "$scratch/err")" = 1 ] || exit 1
        grep -Fx "$expected" "$scratch/err" || exit 1
      fi ;;
    rescue-reuse)
      . "$BIN_DIR/lib/hash.sh"
      . "$BIN_DIR/lib/snapshot.sh"
      snapshot_layout "$repo" recovery
      wt=$SNAPSHOT_PATH
      first=$(git -C "$repo" for-each-ref --format='%(refname)' refs/coding-dispatch/rescue/recovery/)
      case "$first" in */history) ;; *) exit 1 ;; esac
      rc=0
      bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
      [ "$rc" = 2 ] && grep -q 'pending rescue ref' "$scratch/err" || { cat "$scratch/out" "$scratch/err"; exit 1; }
      printf -v expected 'recover with: git -C %q reset --keep %q' "$wt" "$first"
      grep -Fx "$expected" "$scratch/err" || exit 1
      git -C "$wt" reset --keep "$base"
      git -C "$repo" update-ref -d "$first"
      rc=0
      bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
      [ "$rc" = 13 ] && grep -q 'reason=history-rewritten' "$scratch/out" || { cat "$scratch/out" "$scratch/err"; exit 1; }
      second=$(git -C "$repo" for-each-ref --format='%(refname)' refs/coding-dispatch/rescue/recovery/)
      [ "$first" != "$second" ]
      # Retain both runs' refs to prove their names coexist.
      git -C "$repo" update-ref "$first" "$base" ''
      [ "$(git -C "$repo" for-each-ref --format='%(refname)' refs/coding-dispatch/rescue/recovery/ | wc -l | tr -d ' ')" = 2 ]
      rc=0
      bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
      [ "$rc" = 2 ] || exit 1
      [ "$(grep -c 'DISPATCH=error:' "$scratch/err")" = 1 ] || exit 1
      grep 'DISPATCH=error:' "$scratch/err" | grep -F "$first" | grep -F "$second" || exit 1 ;;
  esac
  exit 0 ;;
esac

if [[ "$2" = earned-* ]]; then
  set -eu
  test_case=$2
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/earned-contract.XXXXXX")
  [ -n "$scratch" ] || exit 1
  trap 'rm -rf "$scratch"' EXIT
  scratch=$(cd "$scratch" && pwd -P)
  export CODEX_HOME="$scratch/codex-home"
  repo=$scratch/repo
  mkdir "$repo" "$scratch/bin"
  git -C "$repo" init -qb main
  printf base > "$repo/file.txt"
  case "$test_case" in earned-committed|earned-staged|earned-files) ;; *) echo _coding-result.json > "$repo/.gitignore" ;; esac
  if [ "$test_case" = earned-tracked ]; then printf '{}' > "$repo/_coding-result.json"; git -C "$repo" add -f _coding-result.json; fi
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  case "$test_case" in
    earned-history*)
      git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm caller
      base=$(git -C "$repo" rev-parse HEAD) ;;
  esac
  export EARNED_CASE=$test_case EARNED_SCRATCH=$scratch EARNED_REPO=$repo
  cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat > "$EARNED_SCRATCH/prompt-seen"
touch "$EARNED_SCRATCH/ran"
case "$EARNED_CASE" in
  earned-echo*) cat "$EARNED_SCRATCH/prompt-seen" >&2; [ "$EARNED_CASE" != earned-echo-capacity ] || { "$CODEX_LIMIT_FIXTURE"; echo 'ERROR: stream error: 429 Too Many Requests' >&2; }; exit 0 ;;
  earned-unlimited124) exit 124 ;;
  earned-history*) git reset --hard HEAD~1
    if [ "$EARNED_CASE" = earned-history-drop ]; then printf '{"status":"complete"}' > _coding-result.json; exit 0; fi ;;

esac
printf edited >> file.txt
[ "$EARNED_CASE" != earned-files ] || printf other > "other,name.txt"
case "$EARNED_CASE" in
  earned-no-marker|earned-gate-marker) exit 0 ;;
  earned-commit-no-marker) git add file.txt; git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker; exit 0 ;;
  earned-directory) mkdir _coding-result.json; exit 0 ;;
  earned-symlink) ln -s file.txt _coding-result.json; exit 0 ;;
  earned-json) printf broken > _coding-result.json; exit 0 ;;
  earned-status) printf '{"status":"failed"}' > _coding-result.json; exit 0 ;;
esac
case "$EARNED_CASE" in
  earned-history*|earned-files|earned-staged|earned-prompt-place)
    git add file.txt
    [ "$EARNED_CASE" != earned-files ] || git add "other,name.txt"
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker ;;
esac
printf '{"status":"complete"}' > _coding-result.json
case "$EARNED_CASE" in
  earned-committed) git add -A; git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker ;;
  earned-staged) git add _coding-result.json ;;
  earned-history-timeout) exit 124 ;;
  earned-hung) sleep 3 ;;
  earned-exit) exit 1 ;;
esac
WORKER
  chmod +x "$scratch/bin/codex"
  flags=(--in-place)
  gate='touch "$EARNED_SCRATCH/gate"'
  expected=0; pair='ok reason=changes'
  case "$test_case" in
    earned-no-marker|earned-gate-marker|earned-commit-no-marker) expected=10; pair='unfinished reason=no-marker' ;;
    earned-directory|earned-symlink|earned-json|earned-status) expected=10; pair='unfinished reason=invalid-marker' ;;
    earned-committed) flags=(--in-place); expected=13; pair='rejected reason=marker-committed' ;;
    earned-tracked) expected=2; pair='error reason=marker-tracked' ;;
    earned-hung|earned-kill-late) export CODING_DISPATCH_TIMEOUT=1s; expected=11; pair='hung reason=timeout' ;;
    earned-exit|earned-kill-early) expected=10; pair='unfinished reason=worker-exit' ;;
    earned-exec*) expected=2; pair='error reason=worker-exec-failed' ;;
    earned-prompt-worktree) flags=(--worktree) ;;
    earned-prompt-place) flags+=(--commit-subject 'fix: earned completion') ;;
    earned-history*) expected=13; pair='rejected reason=history-rewritten'
      [ "$test_case" != earned-history-timeout ] || export CODING_DISPATCH_TIMEOUT=1s
      if [ "$test_case" = earned-history-fresh ]; then flags=(--worktree); export CODING_DISPATCH_RM_ON_FAIL=1; fi
      if [ "$test_case" = earned-history-reuse ]; then
        flags=(--worktree); export CODING_DISPATCH_WORKTREE=reused
        . "$BIN_DIR/lib/hash.sh"
        . "$BIN_DIR/lib/snapshot.sh"
        snapshot_layout "$repo" reused
        git -C "$repo" worktree add -b reused "$SNAPSHOT_PATH" HEAD
      fi ;;
    earned-ancestry-error) expected=2; pair='error reason=internal' ;;
    earned-echo) expected=10; pair='unfinished reason=no-marker' ;;
    earned-echo-capacity) expected=6; pair='unavailable reason=capacity' ;;
    earned-unlimited124) export CODING_DISPATCH_TIMEOUT=0; expected=10; pair='unfinished reason=worker-exit' ;;
    earned-subject-empty) flags+=(--commit-subject ""); expected=2; pair='error reason=usage' ;;
    earned-subject-blank) flags+=(--commit-subject '   '); expected=2; pair='error reason=usage' ;;
    earned-subject-newline) flags+=(--commit-subject $'bad\nsubject'); expected=2; pair='error reason=usage' ;;
    earned-subject-long) flags+=(--commit-subject "$(printf '%0201d' 0)"); expected=2; pair='error reason=usage' ;;
    earned-subject-worktree) flags=(--worktree --commit-subject subject); expected=2; pair='error reason=usage' ;;
    earned-modes) flags=(--in-place --worktree); expected=2; pair='error reason=usage' ;;
    earned-env-mode) flags=(--in-place); export CODING_DISPATCH_WORKTREE=conflict; expected=2; pair='error reason=usage' ;;
  esac
  if [ "$test_case" = earned-gate-marker ]; then gate='echo "{\"status\":\"complete\"}" > _coding-result.json; touch "$EARNED_SCRATCH/gate"'; fi
  if [ "$test_case" = earned-files ]; then gate='echo "{\"status\":\"complete\"}" > _coding-result.json; touch "$EARNED_SCRATCH/gate"'; fi
  case "$test_case" in
    earned-kill-*|earned-exec*)
      timer_rc=137; delay=0
      [ "$test_case" != earned-kill-late ] || delay=2
      case "$test_case" in earned-exec*) timer_rc=${test_case#earned-exec} ;; esac
      printf '#!/usr/bin/env bash\nif [ "$1" = -k ] && [ "$2" = 30s ]; then printf edited >> "$EARNED_REPO/file.txt"; printf "{\\\"status\\\":\\\"complete\\\"}" > "$EARNED_REPO/_coding-result.json"; sleep %s; exit %s; fi\nif [ "$1" = -k ]; then shift 2; fi\nshift; exec "$@"\n' "$delay" "$timer_rc" > "$scratch/bin/timeout"
      chmod +x "$scratch/bin/timeout" ;;
  esac
  printf "Add per-client rate limiting\n" > "$scratch/brief"
  if [ "$test_case" = earned-ancestry-error ]; then
    EARNED_REAL_GIT=$(command -v git)
    export EARNED_REAL_GIT
    cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
case " $* " in *' merge-base --is-ancestor '*) exit 128 ;; esac
exec "$EARNED_REAL_GIT" "$@"
GIT
    chmod +x "$scratch/bin/git"
  fi
  rc=0
  PATH="$scratch/bin:$PATH" bash "${EARNED_DISPATCH_SCRIPT:-$BIN_DIR/coding-dispatch.sh}" ${flags[@]+"${flags[@]}"} codex "$repo" "$scratch/brief" "$gate" > "$scratch/out" 2> "$scratch/err" || rc=$?
  if [ "$rc" -ne "$expected" ] || ! grep -q "DISPATCH_RESULT kind=$pair" "$scratch/out"; then cat "$scratch/out" "$scratch/err"; exit 1; fi
  case "$test_case" in
    earned-ancestry-error) grep -q "starting commit $base (rc=128)" "$scratch/err" ;;
    earned-history*)
      grep -q "starting commit $base was dropped" "$scratch/out" "$scratch/err"
      history_target=$repo
      [ "$test_case" != earned-history-reuse ] || history_target=$SNAPSHOT_PATH
      if [ "$test_case" = earned-history-fresh ]; then
        history_target=$(sed -n 's/.*worktree kept at \([^;]*\) until recovered.*/\1/p' "$scratch/out" | head -1)
        [ -d "$history_target" ]
      fi
      rescue=$(git -C "$repo" for-each-ref --format='%(objectname)' refs/coding-dispatch/rescue/)
      [ "$rescue" = "$base" ]
      [ "$(cat "$scratch/out" "$scratch/err" | grep -c '^recover with:')" = 1 ]
      if grep -q 'kept: 0' "$scratch/out" "$scratch/err"; then exit 1; fi
      if [ "$test_case" != earned-history-drop ]; then
        [ "$(git -C "$history_target" log -1 --format=%s)" = worker ]
        grep -q 'worker commits kept: 1 (' "$scratch/out" "$scratch/err"
        grep -q '+baseedited' "$repo/.git/coding-dispatch-fail-patches/"*.patch
      fi ;;

    earned-subject-newline) grep -q 'single line' "$scratch/err" ;;
    earned-subject-long) grep -q '200 characters' "$scratch/err" ;;
    earned-subject-worktree) grep -q 'requires in-place mode' "$scratch/err" ;;
    earned-modes|earned-env-mode) grep -q 'conflicts with' "$scratch/err" ;;
    earned-tracked) [ ! -e "$scratch/ran" ] ;;
    earned-committed) [ -f "$repo/_coding-result.json" ]; [ -z "$(git -C "$repo" status --porcelain)" ]; [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ] ;;
    earned-staged) if git -C "$repo" diff --cached --name-only | grep -q _coding-result.json; then exit 1; fi ;;
    earned-commit-no-marker) git -C "$repo" log -1 --format=%s | grep -qx worker ;;
    earned-exit) grep -q 'rc=1 .*marker=valid ' "$scratch/out" ;;
    earned-files) grep -q 'files: file.txt, other,name.txt;' "$scratch/out"; ! grep 'DISPATCH=ok' "$scratch/out" | grep -q _coding-result.json || exit 1 ;;
    earned-prompt-worktree)
      tail -1 "$scratch/prompt-seen" | grep -qx 'Leave your changes uncommitted: do not run git commit.'
      grep -q 'create /.*_coding-result.json containing exactly {"status":"complete"}' "$scratch/prompt-seen" ;;
    earned-prompt-place)
      tail -1 "$scratch/prompt-seen" | grep -qx 'Commit your work before writing the marker with the commit subject: fix: earned completion. Never stage or commit the marker itself.'
      grep -qF "create $repo/_coding-result.json containing exactly" "$scratch/prompt-seen" ;;
  esac
  if [ "$expected" -ne 0 ]; then [ ! -e "$scratch/gate" ]; ! grep -q '^DISPATCH=ok' "$scratch/out" || exit 1; fi
  exit 0
fi
set -eu
test_case=$2
if { [ "$test_case" = capture-fail ] || [ "$test_case" = capture-fail-rm ]; } && [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: $test_case: root bypasses unreadable file permissions"
  exit 0
fi
case_dir=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-result-test.XXXXXX")
[ -n "$case_dir" ] || exit 1
case_dir=$(cd "$case_dir" && pwd -P)
trap 'chmod 600 "$case_dir/repo/unreadable" "$case_dir"/.worktrees/*/*/unreadable 2>/dev/null || true; rm -rf "$case_dir"' EXIT
export CODEX_HOME="$case_dir/codex-home"
repo=$case_dir/repo
[ "$test_case" != rm-remove-fail ] || repo="$case_dir/repo with space"
mkdir "$repo" "$case_dir/bin" "$case_dir/tmp"
export TMPDIR="$case_dir/tmp"
real_git=$(command -v git)
export RESULT_REAL_GIT="$real_git" RESULT_REPO="$repo" RESULT_CASE="$test_case"
git -C "$repo" init -q -b main
printf 'base\n' > "$repo/tracked.txt"
printf '_coding-result.json\n' > "$repo/.gitignore"
case "$test_case" in
  binary-delete) printf '\000\001\002\377' > "$repo/zz-old.bin" ;;
  prelaunch-dirty|prelaunch-signal-kept) printf '{}' > "$repo/_coding-result.json"; git -C "$repo" add -f _coding-result.json ;;
esac
mkdir "$repo/pinsub"
printf 'base\n' > "$repo/pinsub/text.txt"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
printf 'Implement the requested change.\n' > "$case_dir/prompt"
cat > "$case_dir/bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
cat >/dev/null
if [ "$RESULT_CASE" = pre-signal ] || [ "$RESULT_CASE" = limit-invalid ]; then touch "$RESULT_REPO/.git/worker-ran"; fi
# Match the actual worktree selected by the dispatcher.
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then RESULT_REPO=$2; break; fi
  shift
done
case "$RESULT_CASE" in
  verify-whitespace) printf 'trailing  \n' >> "$RESULT_REPO/tracked.txt"; printf new > "$RESULT_REPO/new.txt" ;;
  verify-subdir) printf 'change\n' >> "$RESULT_REPO/../tracked.txt"; printf 'change\n' >> "$RESULT_REPO/tracked.txt" ;;
  racy-index)
    # Start just after a second boundary so status and the same-size write share it.
    python3 - <<'TIMER'
import time
while time.time() % 1 > 0.1:
    time.sleep(0.002)
TIMER
    printf 'base\n' > "$RESULT_REPO/tracked.txt"
    git -C "$RESULT_REPO" status --porcelain >/dev/null
    printf 'race\n' > "$RESULT_REPO/tracked.txt" ;;
  empty|sequential|noop-gate|final-signal|empty-keeps-patch|remove-fail|remove-fail-pre) { [ "$RESULT_CASE" = empty ] || [ "$RESULT_CASE" = sequential ]; } || printf '{"status":"complete"}' > "$RESULT_REPO/_coding-result.json"; exit 0 ;;
  capture-fail|capture-fail-rm)
    printf change >> "$RESULT_REPO/tracked.txt"
    printf unreadable > "$RESULT_REPO/unreadable"
    chmod 000 "$RESULT_REPO/unreadable"; printf '{"status":"complete"}' > "$RESULT_REPO/_coding-result.json"; exit 0 ;;
  committed-symlink)
    ln -s "$RESULT_OUTSIDE" "$RESULT_REPO/_coding-result.json"
    git -C "$RESULT_REPO" add -f _coding-result.json
    git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm marker
    printf change >> "$RESULT_REPO/tracked.txt"; exit 0 ;;
  binary-last|binary-last-rm|binary-only|config-pins|reentry-keeps-patch)
    printf '\000\001\002\377' > "$RESULT_REPO/zz-binary.dat"
    if [ "$RESULT_CASE" != binary-only ]; then printf 'change\n' >> "$RESULT_REPO/tracked.txt"; fi
    if [ "$RESULT_CASE" = config-pins ]; then printf 'change\n' >> "$RESULT_REPO/pinsub/text.txt"; fi
    if [ "$RESULT_CASE" = reentry-keeps-patch ]; then printf new > "$RESULT_REPO/new.txt"; fi ;;
  binary-delete) rm "$RESULT_REPO/zz-old.bin"; printf 'change\n' >> "$RESULT_REPO/tracked.txt" ;;
  binary-patch|binary-patch-rm) printf '\000\001\002\377' > "$RESULT_REPO/binary.dat"; printf 'change\n' >> "$RESULT_REPO/tracked.txt" ;;
  signal-grace) trap '' TERM; sleep 1; kill -TERM "$RESULT_DISPATCH_PID"; exec sleep 20 ;;
  worker-exit) exit 3 ;;
  invalid-marker) printf '{"status":"partial"}' > "$RESULT_REPO/_coding-result.json"; exit 0 ;;
  capacity) "$CODEX_LIMIT_FIXTURE"; echo 'Selected model is at capacity'; exit 1 ;;
  timer-fraction) exec sleep 3 ;;
  timeout) sleep 2; exit 124 ;;
  symlink-marker|symlink-commit)
    if [ "$RESULT_CASE" = symlink-commit ]; then
      printf "change\n" >> "$RESULT_REPO/tracked.txt"
      git -C "$RESULT_REPO" add tracked.txt
      git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
    fi
    ln -s "$RESULT_OUTSIDE" "$RESULT_REPO/_coding-result.json"; exit 0 ;;
  signal) kill -TERM "$RESULT_DISPATCH_PID"; sleep 1; exit 0 ;;
  mutation) printf '# MUT regression sentinel\n' >> "$RESULT_REPO/tracked.txt" ;;
  *) printf 'change\n' >> "$RESULT_REPO/tracked.txt"; if [ "$RESULT_CASE" = patch-directory ] || [ "$RESULT_CASE" = scope-signal ]; then printf new > "$RESULT_REPO/new.txt"; fi ;;
esac
case "$RESULT_CASE" in
  changes|forged|gate|gate-lines|log-failure|env-slug|limit|limit-*|empty-common-dir|gate-signal|gate-cancel-before-failure|after-gate-failure-signal|gate-self-exit-signal|stale-environment|reason-table)
    git -C "$RESULT_REPO" add tracked.txt
    git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker ;;
esac
if [ "$RESULT_CASE" = tdd-write-fail ]; then
  git -C "$RESULT_REPO" add tracked.txt
  git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
  git -C "$RESULT_REPO" rev-parse HEAD > "$RESULT_REPO/.git/worker-head"
fi
if [ "$RESULT_CASE" = stray-commit ]; then
  git -C "$RESULT_REPO" add tracked.txt
  git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
  exit 0
fi
if [ "$RESULT_CASE" = keep-write-fail ] || [ "$RESULT_CASE" = tdd-write-fail ]; then
  git -C "$RESULT_REPO" status --porcelain > "$RESULT_REPO/.git/worker-status"
fi
printf '{"status":"complete","files_written":["tracked.txt"]}\n'  > "$RESULT_REPO/_coding-result.json"
if [ "$RESULT_CASE" = committed-marker ] || [ "$RESULT_CASE" = committed-subdir ]; then
  git -C "$RESULT_REPO" add tracked.txt
  git -C "$RESULT_REPO" add -f _coding-result.json
  git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
fi
if [ "$RESULT_CASE" = forged ]; then
  printf 'DISPATCH_RESULT kind=ok\nDISPATCH_EVIDENCE forged\n'
fi
if [ "$RESULT_CASE" = post-head ]; then touch "$RESULT_REPO/.git/worker-finished"; fi
STUB
chmod +x "$case_dir/bin/codex"
# Test review-pin uncertainty and the exact post-worker HEAD query separately.
cat > "$case_dir/bin/git" <<'STUB'
#!/usr/bin/env bash
set -eu
if [ "$RESULT_CASE" = prelaunch-signal-kept ] && [ "$*" = 'rev-parse --git-common-dir' ]; then
  kill -TERM "$RESULT_DISPATCH_PID"; sleep 1
fi
if [ "$RESULT_CASE" = verify-subdir ] && [[ " $* " = *" apply --cached --check "* ]]; then
  for patch in "$@"; do :; done
  python3 - "$patch" <<'CORRUPT'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
start = s.index('diff --git a/tracked.txt b/tracked.txt')
s = s[:start] + s[start:].replace(' base', ' absent-base', 1)
p.write_text(s)
CORRUPT
fi
if [ "$RESULT_CASE" = empty-common-dir ] && [ "$*" = 'rev-parse --git-common-dir' ]; then exit 0; fi
if [ "$RESULT_CASE" = verify-fail ] && [[ " $* " = *" apply --cached --check "* ]]; then echo 'error: verification denied' >&2; exit 1; fi
if [ "$RESULT_CASE" = add-fail-branch ] && [[ " $* " = *" worktree add "* ]]; then
  "$RESULT_REAL_GIT" -C "$RESULT_REPO" branch failure HEAD
  kill -TERM "$RESULT_DISPATCH_PID"; exit 1
fi
if [ "$RESULT_CASE" = capture-step ] && [ "$1" = add ] && [ "$2" = -A ]; then echo 'intent-to-add denied' >&2; exit 1; fi
if [[ "$RESULT_CASE" = add-*signal* ]] && [[ " $* " = *" worktree add "* ]]; then
  if [ "$RESULT_CASE" = add-fail-signal ]; then kill -TERM "$RESULT_DISPATCH_PID"; exit 1; fi
  "$RESULT_REAL_GIT" "$@"
  if [ "$RESULT_CASE" = add-signal-dirty ]; then
    tree=$("$RESULT_REAL_GIT" -C "$RESULT_REPO" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1)
    printf foreign > "$tree/dirty.txt"
  fi
  kill -TERM "$RESULT_DISPATCH_PID"; exit 0
fi
if [ "$RESULT_CASE" = rm-remove-fail ] && [[ " $* " = *" worktree remove "* ]]; then exit 1; fi
if { [ "$RESULT_CASE" = reentry-keeps-patch ] || [ "$RESULT_CASE" = missing-file-signal ]; } && [ "$1" = reset ] && [ "$2" = --hard ] && [ ! -e "$RESULT_REPO/.git/first-patch" ]; then
  cp "$RESULT_REPO/.git/coding-dispatch-fail-patches"/*.patch "$RESULT_REPO/.git/first-patch"
  kill -TERM "$RESULT_DISPATCH_PID"
fi
if [ "$RESULT_CASE" = revert-fail ] && [ "$1" = reset ] && [ "$2" = --hard ]; then exit 1; fi
if { [ "$RESULT_CASE" = remove-fail ] || [ "$RESULT_CASE" = remove-fail-pre ]; } && [[ " $* " = *" worktree remove "* ]]; then exit 1; fi
if [ "$RESULT_CASE" = post-head ] && [ "$*" = 'rev-parse HEAD' ] && [ -f "$RESULT_REPO/.git/worker-finished" ]; then exit 1; fi
if { [ "$RESULT_CASE" = pre-signal ] || [ "$RESULT_CASE" = pre-worktree ] || [ "$RESULT_CASE" = prelaunch-dirty ] || [ "$RESULT_CASE" = remove-fail-pre ]; } && [ "$*" = 'status --porcelain --untracked-files=all -- :/' ]; then
  kill -TERM "$RESULT_DISPATCH_PID"; sleep 1
fi
if [ "$RESULT_CASE" = after-gate-failure-signal ] && [ -f "$RESULT_REPO/.git/gate-finished" ] && [ "$*" = 'add -A -- :/' ]; then
  rm -f "$RESULT_REPO/.git/gate-finished"
  kill -TERM "$RESULT_DISPATCH_PID"; sleep 1
fi
if { [ "$RESULT_CASE" = final-signal ] || [ "$RESULT_CASE" = remove-signal ]; } && [[ " $* " = *" worktree remove "* ]]; then
  kill -TERM "$RESULT_DISPATCH_PID"; sleep 1
fi
if [ "$RESULT_CASE" = scope-signal ] && [ "$1" = reset ] && [ "$2" = --hard ]; then
  # Revert first, then signal: a re-entered failure report must reuse the saved patch,
  # not re-diff the half-reverted tree (which still holds the untracked file).
  "$RESULT_REAL_GIT" "$@"; git_rc=$?
  kill -TERM "$RESULT_DISPATCH_PID"; sleep 1
  exit "$git_rc"
fi
exec "$RESULT_REAL_GIT" "$@"
STUB
chmod +x "$case_dir/bin/git"
export PATH="$case_dir/bin:$PATH"
cat > "$case_dir/dispatch-env" <<'STUB'
export RESULT_DISPATCH_PID=${RESULT_DISPATCH_PID:-$$}
STUB
export BASH_ENV="$case_dir/dispatch-env"
export RESULT_OUTSIDE="$case_dir/outside.json"
printf '{"status":"complete","files_written":["forged.txt"]}\n' > "$RESULT_OUTSIDE"
cp "$RESULT_OUTSIDE" "$case_dir/outside-before"
args=(--in-place); gate=true; expected_rc=0; expected='ok reason=changes'; reached=1
case "$test_case" in
  verify-whitespace|verify-subdir|racy-index|atomic-save|branch-exists-first|prelaunch-signal-kept)
    gate=false; expected_rc=1; expected='build-failed reason=gate'
    case "$test_case" in
      verify-whitespace) git -C "$repo" config apply.whitespace error ;;
      verify-subdir)
        repo="$repo/pinsub"; export RESULT_REPO="$repo"
        printf base > "$repo/tracked.txt"
        git -C "$repo" add tracked.txt
        git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm sub ;;
      racy-index)
        # Repeat at the gate boundary so intervening dispatcher diffs cannot refresh the index.
        gate='printf "base\n" > "$RESULT_REPO/tracked.txt"; git -C "$RESULT_REPO" status --porcelain >/dev/null; printf "race\n" > "$RESULT_REPO/tracked.txt"; false'
        RESULT_REAL_CP=$(command -v cp)
        export RESULT_REAL_CP
        cat > "$case_dir/bin/cp" <<'CP_RACY'
#!/usr/bin/env bash
for dest in "$@"; do :; done
case "$dest" in */index)
  # Copy in the next second: plain cp loses the original racy index timestamp.
  sleep 1 ;;
esac
exec "$RESULT_REAL_CP" "$@"
CP_RACY
        chmod +x "$case_dir/bin/cp" ;;
      atomic-save)
        mkdir -p "$repo/.git/coding-dispatch-fail-patches"; printf sentinel > "$repo/.git/coding-dispatch-fail-patches/sentinel.patch"
        cp "$repo/.git/coding-dispatch-fail-patches"/*.patch "$case_dir/patch-before"
        RESULT_REAL_CP=$(command -v cp)
        export RESULT_REAL_CP
        cat > "$case_dir/bin/cp" <<'CP_ATOMIC'
#!/usr/bin/env bash
for dest in "$@"; do :; done
case "$dest" in */.patch.*) printf damaged > "$dest"; exit 1 ;; esac
exec "$RESULT_REAL_CP" "$@"
CP_ATOMIC
        chmod +x "$case_dir/bin/cp" ;;
      branch-exists-first)
        git -C "$repo" branch failure
        args=(--worktree --base nonexistent-base); export CODING_DISPATCH_WORKTREE=failure
        expected_rc=2; expected='error reason=branch-exists'; reached=0 ;;
      prelaunch-signal-kept)
        args=(--worktree); export CODING_DISPATCH_WORKTREE=failure
        expected_rc=2; expected='error reason=marker-tracked'; reached=0 ;;
    esac ;;
  binary-last|binary-last-rm|binary-only|binary-delete|config-pins|verify-fail|salvage-hint-safe|gate-self-exit-signal|prelaunch-dirty|missing-file-signal|capture-index-copy|add-fail-branch|binary-patch|binary-patch-rm|capture-step|reentry-keeps-patch|rm-remove-fail|rm-keeps-branch|stale-environment|salvage-write-fail)
    gate=false; expected_rc=1; expected='build-failed reason=gate'
    case "$test_case" in
      binary-last-rm|binary-patch-rm|rm-remove-fail|rm-keeps-branch) args=(--worktree); export CODING_DISPATCH_RM_ON_FAIL=1 CODING_DISPATCH_WORKTREE=failure ;;
      config-pins)
        for setting in 'diff.srcPrefix=' 'diff.dstPrefix=' 'diff.context=0' 'color.ui=always' 'diff.noprefix=true' 'diff.mnemonicPrefix=true' 'diff.relative=true'; do
          git -C "$repo" config "${setting%%=*}" "${setting#*=}"
        done ;;
      salvage-hint-safe) args=(--worktree); export CODING_DISPATCH_WORKTREE=failure ;;
      gate-self-exit-signal) gate='kill -TERM "$RESULT_DISPATCH_PID"; kill -TERM $$'; expected_rc=143; expected='interrupted reason=signal' ;;
      prelaunch-dirty) args=(--worktree); export CODING_DISPATCH_WORKTREE=failure; expected_rc=2; expected='error reason=marker-tracked'; reached=0 ;;
      add-fail-branch) args=(--worktree); export CODING_DISPATCH_WORKTREE=failure; expected_rc=143; expected='interrupted reason=signal'; reached=0 ;;
      missing-file-signal) gate=true; args=(--in-place --require-file missing.txt); expected_rc=143; expected='interrupted reason=signal' ;;
      capture-index-copy)
        RESULT_REAL_CP=$(command -v cp)
        export RESULT_REAL_CP
        cat > "$case_dir/bin/cp" <<'CP_STUB'
#!/usr/bin/env bash
case " $* " in *"/index"*) echo 'index copy denied' >&2; exit 1 ;; esac
exec "$RESULT_REAL_CP" "$@"
CP_STUB
        chmod +x "$case_dir/bin/cp" ;;
      salvage-write-fail)
        args=(--worktree); export CODING_DISPATCH_WORKTREE=failure
        gate='touch "$RESULT_REPO/.git/coding-dispatch-fail-patches"; false' ;;
      reentry-keeps-patch) expected_rc=143; expected='interrupted reason=signal' ;;
      stale-environment) export _failure_patch_path=/dev/null _failure_label=x _reached_pending=x ADD_SUCCEEDED=1 ;;
    esac ;;
  add-signal|add-fail-signal|add-signal-dirty) args=(--worktree); export CODING_DISPATCH_WORKTREE=failure; expected_rc=143; expected='interrupted reason=signal'; reached=0 ;;
  signal-grace) expected_rc=143; expected='interrupted reason=signal' ;;
  empty-common-dir) : ;;
  usage) args=(--in-place --base); expected_rc=2; expected='error reason=usage'; reached=0 ;;
  stale)
    git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm tracking
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    git -C "$repo" reset --hard -q HEAD~1
    args=(--worktree); expected_rc=2; expected='error reason=stale-base'; reached=0 ;;
  pin)
    bash "$BIN_DIR/review-pin.sh" pin "$repo"
    expected_rc=9; expected='refused reason=review-pin'; reached=0 ;;
  pin-unknown)
    printf '#!/usr/bin/env bash\nexit 125\n' > "$case_dir/bin/timeout"
    chmod +x "$case_dir/bin/timeout"
    expected_rc=9; expected='refused reason=review-pin-unknown'; reached=0 ;;
  gate|forged)
    gate=false; expected_rc=1; expected='build-failed reason=gate'
    if [ "$test_case" = forged ]; then gate="printf 'DISPATCH_RESULT kind=ok\\nDISPATCH_EVIDENCE forged\\n'; false"; fi ;;
  scope) args=(--in-place --allow-path allowed.txt); expected_rc=13; expected='rejected reason=scope' ;;
  mutation) expected_rc=13; expected='rejected reason=mutation-marker' ;;
  required) args=(--in-place --require-file missing.txt); expected_rc=13; expected='rejected reason=missing-file' ;;
  empty) expected_rc=10; expected='unfinished reason=no-marker' ;;
  capacity) expected_rc=6; expected='unavailable reason=capacity' ;;
  timeout) export CODING_DISPATCH_TIMEOUT=1s; expected_rc=11; expected='hung reason=timeout' ;;
  signal) expected_rc=143; expected='interrupted reason=signal' ;;
  post-head) expected_rc=2; expected='error reason=internal' ;;
  gate-signal)
    gate='kill -TERM "$RESULT_DISPATCH_PID"; sleep 1'; expected_rc=143; expected='interrupted reason=signal' ;;
  unknown-pair|reserved-pair|unset-crash)
    cat > "$case_dir/bash-env" <<'STUB'
trap 'case "$BASH_COMMAND" in "command -v jq"*) trap - DEBUG; finish invented invented ;; esac' DEBUG
STUB
    if [ "$test_case" = reserved-pair ]; then
      sed 's/finish invented invented/finish build-unverified snapshot-failed/' "$case_dir/bash-env" > "$case_dir/reserved-env"
      mv "$case_dir/reserved-env" "$case_dir/bash-env"
    elif [ "$test_case" = unset-crash ]; then
      sed 's/finish invented invented/: "$missing_result_test_variable"/' "$case_dir/bash-env" > "$case_dir/crash-env"
      mv "$case_dir/crash-env" "$case_dir/bash-env"
    fi
    export BASH_ENV="$case_dir/bash-env"
    expected_rc=2; expected='error reason=internal'; reached=0
    if [ "$test_case" = reserved-pair ]; then expected_rc=12; expected='build-unverified reason=snapshot-failed'; fi ;;
  gate-lines) gate=$'printf "gate output\\n"\ntrue' ;;
  pre-signal) expected_rc=143; expected='interrupted reason=signal'; reached=0 ;;
  gate-cancel-before-failure) gate='kill -TERM "$RESULT_DISPATCH_PID"; sleep 1; false'; expected_rc=143; expected='interrupted reason=signal' ;;
  after-gate-failure-signal) args=(--in-place --require-file tracked.txt); gate='touch "$RESULT_REPO/.git/gate-finished"; false'; expected_rc=143; expected='interrupted reason=signal' ;;
  final-signal) args=(--worktree); expected_rc=143; expected='interrupted reason=signal' ;;
  worker-exit) expected_rc=10; expected='unfinished reason=worker-exit' ;;
  invalid-marker) expected_rc=10; expected='unfinished reason=invalid-marker' ;;
  timer-kill|timer-exec|timer-late|timer-own125|timer-126|timer-fraction)
    timer_rc=137; expected_rc=10; expected='unfinished reason=worker-exit'
    timer_sleep=0
    case "$test_case" in
      timer-late) timer_rc=124; timer_sleep=3; export CODING_DISPATCH_TIMEOUT=2s; expected_rc=11; expected='hung reason=timeout' ;;
      timer-fraction) timer_rc=124; timer_sleep=1.5; export CODING_DISPATCH_TIMEOUT=1.5s; expected_rc=11; expected="hung reason=timeout" ;;
      timer-own125|timer-126) timer_rc=125; [ "$test_case" != timer-126 ] || timer_rc=126; expected_rc=2; expected='error reason=worker-exec-failed' ;;
    esac
    if [ "$test_case" = timer-exec ]; then timer_rc=127; expected_rc=2; expected='error reason=worker-exec-failed'; fi
    # Only the worker invocation uses the 30s kill grace; pass preflight commands through.
    printf '#!/usr/bin/env bash\nif [ "$1" = -k ] && [ "$2" = 30s ]; then "$CODEX_LIMIT_FIXTURE"; echo "Selected model is at capacity" >&2; sleep %s; exit %s; fi\nif [ "$1" = -k ]; then shift 2; fi\nshift; exec "$@"\n' "$timer_sleep" "$timer_rc" > "$case_dir/bin/timeout"
    if [ "$test_case" = timer-fraction ]; then
      cat > "$case_dir/bin/timeout" <<'FRACTION_TIMER'
#!/usr/bin/env bash
set -eu
if [ "$1" = -k ] && [ "$2" = 30s ]; then
  shift 3
  "$@" & timer_child=$!
  # End just past the next whole second, so the dispatcher measures elapsed=1 against
  # limit=2s (1.5s rounded up): the boundary the one-second slack exists for.
  sleep "$(perl -MTime::HiRes=time -e 'printf "%.3f", 1.02 - (time - int(time))')"
  kill -TERM "$timer_child" 2>/dev/null || true
  wait "$timer_child" 2>/dev/null || true
  exit 124
fi
if [ "$1" = -k ]; then shift 2; fi
shift; exec "$@"
FRACTION_TIMER
    fi
    chmod +x "$case_dir/bin/timeout" ;;
  noop-gate) gate=false; expected_rc=1; expected='build-failed reason=noop-gate' ;;
  no-gate) gate=''; expected_rc=12; expected='build-unverified reason=uncommitted' ;;
  scope-remove) args=(--worktree --allow-path allowed.txt); export CODING_DISPATCH_RM_ON_FAIL=1; expected_rc=13; expected='rejected reason=scope' ;;
  env-slug) export SLUG='my phase' ;;
  patch-directory) touch "$repo/.git/coding-dispatch-fail-patches"; gate=false; expected_rc=1; expected='build-failed reason=gate' ;;
  symlink-marker) expected_rc=10; expected='unfinished reason=invalid-marker' ;;
  symlink-commit) expected_rc=10; expected='unfinished reason=invalid-marker' ;;
  committed-marker|committed-symlink) expected_rc=13; expected='rejected reason=marker-committed' ;;
  stray-commit) expected_rc=10; expected='unfinished reason=no-marker' ;;
  committed-subdir)
    expected_rc=13; expected='rejected reason=marker-committed'
    mkdir "$repo/sub"; printf base > "$repo/sub/tracked.txt"
    git -C "$repo" add sub
    git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm sub
    repo="$repo/sub"; export RESULT_REPO="$repo" ;;
  remove-signal) args=(--worktree); export CODING_DISPATCH_RM_ON_FAIL=1; gate=false; expected_rc=143; expected='interrupted reason=signal' ;;
  scope-signal) args=(--in-place --allow-path allowed.txt); expected_rc=143; expected='interrupted reason=signal' ;;
  pre-worktree) args=(--worktree); expected_rc=143; expected='interrupted reason=signal'; reached=0 ;;
  sequential) args=(--worktree); export CODING_DISPATCH_WORKTREE=repeat; expected_rc=10; expected='unfinished reason=no-marker' ;;
  capture-fail|capture-fail-rm|rm-patch-fail|keep-write-fail|tdd-write-fail|revert-fail|empty-keeps-patch)
    gate=false; expected_rc=1; expected='build-failed reason=gate'
    export CODING_DISPATCH_MUT_EXEMPT=unreadable
    case "$test_case" in
      empty-keeps-patch) expected='build-failed reason=noop-gate'; mkdir -p "$repo/.git/coding-dispatch-fail-patches"; printf sentinel > "$repo/.git/coding-dispatch-fail-patches/sentinel.patch"; cp "$repo/.git/coding-dispatch-fail-patches"/*.patch "$case_dir/patch-before" ;;
      capture-fail-rm|rm-patch-fail)
        args=(--worktree); export CODING_DISPATCH_RM_ON_FAIL=1 CODING_DISPATCH_WORKTREE=failure
        if [ "$test_case" = capture-fail-rm ]; then expected_rc=12; expected='build-unverified reason=snapshot-failed'; fi
        if [ "$test_case" = rm-patch-fail ]; then touch "$repo/.git/coding-dispatch-fail-patches"; fi ;;
      keep-write-fail) args=(--in-place --keep-on-fail); touch "$repo/.git/coding-dispatch-fail-patches" ;;
      tdd-write-fail) touch "$repo/.git/coding-dispatch-fail-patches" ;;
    esac ;;
  remove-fail) args=(--worktree); expected_rc=0; expected='ok reason=noop' ;;
  remove-fail-pre) args=(--worktree); expected_rc=143; expected='interrupted reason=signal'; reached=0 ;;
  ok-signal)
    args=(--worktree); expected_rc=143; expected='interrupted reason=signal'
    cat >> "$case_dir/dispatch-env" <<'FINAL_SIGNAL'
trap 'case "$BASH_COMMAND" in "finish ok changes") kill -TERM "$$"; trap - DEBUG ;; esac' DEBUG
FINAL_SIGNAL
    ;;
  limit-tiny) export CODING_DISPATCH_TIMEOUT=0.0000001s ;;
  limit-zero) export CODING_DISPATCH_TIMEOUT=0 ;;
  limit-invalid) export CODING_DISPATCH_TIMEOUT=bogus; expected_rc=2; expected="error reason=usage"; reached=0 ;;
  limit-fraction) export CODING_DISPATCH_TIMEOUT=1.5s ;;
  limit-hours) export CODING_DISPATCH_TIMEOUT=1.1h ;;
  no-timer|no-timer-capacity|limit-no-timer) : ;;
  limit) export CODING_DISPATCH_TIMEOUT=2m ;;
  closed-stdout|ignored-pipe) gate=false ;;
  log-failure) mkdir "$repo/.git/coding-dispatch-results.log" ;;
esac
case "$test_case" in
  limit-*)
    printf '#!/usr/bin/env bash\nif [ "$1" = -k ]; then shift 2; fi\nshift; exec "$@"\n' > "$case_dir/bin/timeout"
    chmod +x "$case_dir/bin/timeout" ;;
esac
case "$test_case" in
  no-timer|no-timer-capacity|limit-no-timer)
    # Override discovery via DEBUG only at the worker timer assignment.
    cat >> "$case_dir/dispatch-env" <<'NO_TIMER'
trap 'case "$BASH_COMMAND" in TIMEOUT_BIN=*) dispatch_timeout_bin() { return 1; }; trap - DEBUG ;; esac' DEBUG
NO_TIMER
    if [ "$test_case" = no-timer ]; then
      printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 124\n' > "$case_dir/bin/codex"
      expected_rc=10; expected='unfinished reason=worker-exit'
    fi
    if [ "$test_case" = no-timer-capacity ]; then
      printf '#!/usr/bin/env bash\ncat >/dev/null\n"$CODEX_LIMIT_FIXTURE"\necho "Selected model is at capacity"\nexit 137\n' > "$case_dir/bin/codex"
      expected_rc=6; expected='unavailable reason=capacity'
    fi ;;
esac
base=$(git -C "$repo" rev-parse HEAD)
if [ "$test_case" = overlap ]; then
  python3 - "$BIN_DIR/coding-dispatch.sh" "$repo" "$case_dir" <<'PYTHON'
import collections
import os
from pathlib import Path
import re
import subprocess
import sys
script, repo, scratch = sys.argv[1:]
children = []
for index in range(2):
    env = dict(os.environ, CODING_DISPATCH_WORKTREE='overlap-' + str(index))
    out = open(Path(scratch) / ('out-' + str(index)), 'w')
    err = open(Path(scratch) / ('err-' + str(index)), 'w')
    children.append((subprocess.Popen(['bash', script, '--worktree', 'codex', repo,
                    scratch + '/prompt', 'sleep 2' if index == 0 else 'true'],
                    stdout=out, stderr=err, env=env), out, err))
for child, out, err in children:
    assert child.wait() == 0
    out.close()
    err.close()
rows = (Path(repo) / '.git/coding-dispatch-results.log').read_text().splitlines()
runs = collections.defaultdict(collections.Counter)
for row in rows:
    match = re.fullmatch(r'v=1 run=(\S+) ts=\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z (DISPATCH_\S+) .*', row)
    assert match, row
    runs[match[1]][match[2]] += 1
assert len(runs) == 2
assert all(counts == {'DISPATCH_EVIDENCE': 1, 'DISPATCH_GATE_CMD': 1, 'DISPATCH_RESULT': 1}
           for counts in runs.values())
PYTHON
  exit 0
fi
if [ "$test_case" = closed-stdout ] || [ "$test_case" = ignored-pipe ]; then
  if [ "$test_case" = ignored-pipe ]; then trap '' PIPE; fi
  # The reader consumes nothing. A broken pipe must still permit rollback.
  set +e
  bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$repo" "$case_dir/prompt" "$gate" 2> "$case_dir/err" | ( exec 0<&-; exit 0 )
  pipe_status=("${PIPESTATUS[@]}")
  set -e
  [ "${pipe_status[0]}" -eq 12 ] || exit 1
  grep -q ' DISPATCH_RESULT kind=build-unverified reason=uncommitted$' "$repo/.git/coding-dispatch-results.log" || exit 1
  if grep -q 'DISPATCH=' "$repo/.git/coding-dispatch-results.log"; then exit 1; fi
  [ "$(cat "$repo/tracked.txt")" = base ]
  [ ! -e "$repo/_coding-result.json" ]
  [ "$(grep -c ' DISPATCH_EVIDENCE ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ]
  [ "$(grep -c ' DISPATCH_GATE_CMD ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ]
  [ "$(grep -c ' DISPATCH_RESULT ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ] || { cat "$case_dir/err" "$repo/.git/coding-dispatch-results.log"; exit 1; }
  exit 0
fi
case "$test_case" in
  verify-whitespace|verify-subdir|racy-index|atomic-save|patch-directory|capture-step|capture-fail|keep-write-fail|revert-fail|binary-patch|capture-index-copy|verify-fail|binary-last|binary-only|binary-delete|config-pins)
    expected_rc=12; expected='build-unverified reason=uncommitted' ;;
esac
rc=0
wall_start=$(date +%s)
bash "$BIN_DIR/coding-dispatch.sh" ${args[@]+${args[@]+"${args[@]}"}} codex "$repo" "$case_dir/prompt" "$gate" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
[ "$rc" -eq "$expected_rc" ] || { cat "$case_dir/out" "$case_dir/err"; exit 1; }
[ "$(grep -c '^DISPATCH_RESULT ' "$case_dir/out")" -eq 1 ]
case "$test_case" in
  changes|empty|gate|scope|worker-exit|timeout|post-head|gate-signal|gate-cancel-before-failure|after-gate-failure-signal)
    [ "$(grep -c '^WORKER_MESSAGE ' "$case_dir/out")" -eq 1 ] || exit 1 ;;
esac
if [ "$reached" -eq 0 ]; then
  ! grep -q '^WORKER_MESSAGE ' "$case_dir/out" || exit 1
fi
if [ "$test_case" = changes ]; then
  grep -qx 'WORKER_MESSAGE none' "$case_dir/out" || { echo 'missing worker message'; exit 1; }
fi
[ "$(tail -1 "$case_dir/out")" = "DISPATCH_RESULT kind=$expected" ]
if grep -Ev '^(DISPATCH|WORKER_MESSAGE |WORKER\| )' "$case_dir/out"; then echo 'unexpected stdout'; exit 1; fi
log=$(git -C "$repo" rev-parse --show-toplevel)/.git/coding-dispatch-results.log
if [ -f "$log" ]; then
  if grep -Ev '^v=1 run=[^ ]+ ts=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z DISPATCH_' "$log"; then exit 1; fi
  sed -E 's/^v=1 run=[^ ]+ ts=[^ ]+ //' "$log" > "$case_dir/plain-log"
fi
if [ "$reached" -eq 1 ] && [ "$test_case" != log-failure ] && [ "$test_case" != empty-common-dir ]; then
  [ "$(grep -c '^DISPATCH_EVIDENCE ' "$case_dir/out")" -eq 1 ]
  [ "$(grep -c ' DISPATCH_EVIDENCE ' "$log")" -eq 1 ]
  [ "$(grep -c ' DISPATCH_GATE_CMD ' "$log")" -eq 1 ]
  [ "$(grep -c ' DISPATCH_RESULT ' "$log")" -eq 1 ]
  case "$test_case" in
    gate-self-exit-signal) grep -Eq "^DISPATCH_RESULT kind=$expected( reached=build-unverified/untrusted-tree)?$" "$case_dir/plain-log" ;;
    final-signal|ok-signal|remove-signal|scope-signal|after-gate-failure-signal|reentry-keeps-patch|missing-file-signal) grep -q "DISPATCH_RESULT kind=$expected reached=" "$case_dir/plain-log" ;; *) [ "$(tail -1 "$case_dir/plain-log")" = "DISPATCH_RESULT kind=$expected" ] ;; esac
  [ "$(sed -n '2p' "$case_dir/plain-log")" = "DISPATCH_GATE_CMD $(printf '%s' "${gate:-none}" | tr '\n' ' ')" ]
  [ "$(head -1 "$case_dir/out")" = "$(head -1 "$case_dir/plain-log")" ]
elif [ "$test_case" = log-failure ]; then
  grep -q 'could not append results log' "$case_dir/err"
else
  [ ! -e "$log" ]
fi
case "$test_case" in
  verify-whitespace|racy-index)
    grep -q 'uncommitted changes reverted to HEAD' "$case_dir/out"
    patch=$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch); [ -s "$patch" ]
    [ "$(cat "$repo/tracked.txt")" = base ]
    git -C "$repo" worktree add --detach "$case_dir/apply" "$base" >/dev/null 2>&1
    git -C "$case_dir/apply" config apply.whitespace warn
    git -C "$case_dir/apply" apply "$patch"
    if [ "$test_case" = verify-whitespace ]; then
      grep -q '^trailing  $' "$case_dir/apply/tracked.txt"
      [ "$(cat "$case_dir/apply/new.txt")" = new ]
    else grep -q '^race$' "$case_dir/apply/tracked.txt"; fi
    exit 0 ;;
  verify-subdir)
    grep -q 'patch capture FAILED (verify:' "$case_dir/out"
    grep -q change "$repo/../tracked.txt"
    ! grep -q 'uncommitted changes reverted to HEAD' "$case_dir/out" || exit 1; exit 0 ;;
  atomic-save)
    grep -q 'patch write FAILED' "$case_dir/out"
    cmp "$case_dir/patch-before" "$repo/.git/coding-dispatch-fail-patches"/*.patch; exit 0 ;;
  branch-exists-first)
    [ ! -e "$case_dir/.worktrees" ]; exit 0 ;;
  prelaunch-signal-kept)
    [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" -eq 2 ]
    grep -q 'worktree kept at' "$case_dir/err"; exit 0 ;;
  binary-last|binary-last-rm|binary-only|binary-delete|config-pins|salvage-hint-safe)
    patch=$(sed -n '/; patch: / { s/.*; patch: //; s/; worker commits kept:.*//; p; }' "$case_dir/out")
    [ -s "$patch" ]
    if [ "$test_case" = salvage-hint-safe ]; then
      commands=$(sed -n 's/.*remove with: \(.*\); patch: .*/\1/p' "$case_dir/out" | sed 's/; then: /; /')
      eval "$commands"
      [ -s "$patch" ]
    else
      [ "$(cat "$repo/tracked.txt")" = base ]
      [ ! -e "$repo/zz-binary.dat" ]
    fi
    git -C "$repo" worktree add --detach "$case_dir/apply" "$base" >/dev/null 2>&1
    git -C "$case_dir/apply" apply "$patch" 2>"$case_dir/apply.err"
    [ ! -s "$case_dir/apply.err" ]
    if [ "$test_case" = binary-delete ]; then [ ! -e "$case_dir/apply/zz-old.bin" ]; else
      printf '\000\001\002\377' > "$case_dir/expected.bin"
      if [ "$test_case" != salvage-hint-safe ]; then cmp "$case_dir/expected.bin" "$case_dir/apply/zz-binary.dat"; fi
    fi
    if [ "$test_case" != binary-only ]; then grep -q change "$case_dir/apply/tracked.txt"; fi
    if [ "$test_case" = config-pins ]; then grep -q change "$case_dir/apply/pinsub/text.txt"; fi
    if [ "$test_case" = binary-last-rm ]; then if grep -q 'failure$' <<< "$(git -C "$repo" worktree list --porcelain)"; then exit 1; fi; fi ;;
  verify-fail) grep -q 'patch capture FAILED (verify: error: verification denied)' "$case_dir/out"; grep -q change "$repo/tracked.txt" ;;
  capture-index-copy) grep -q 'patch capture FAILED (index copy:' "$case_dir/out"; grep -q change "$repo/tracked.txt" ;;
  gate-self-exit-signal)
    # Self-termination may finish before the parent observes its pending signal.
    if grep -q 'reached=' "$log"; then grep -q 'reached=build-unverified/untrusted-tree$' "$log"; fi
    if grep -q 'during build/vet failed' "$case_dir/err"; then exit 1; fi ;;
  missing-file-signal) grep -q 'reached=rejected/missing-file$' "$log" ;;
  add-fail-branch) if git -C "$repo" show-ref --verify --quiet refs/heads/failure; then exit 1; fi; grep -q 'no worktree was registered' "$case_dir/err" ;;
  prelaunch-dirty)
    [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" -eq 2 ]
    grep -q 'worktree kept at' "$case_dir/err" ;;
  binary-patch|binary-patch-rm)
    patch=$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)
    [ "$test_case" != binary-patch-rm ] || patch=$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)
    [ -s "$patch" ]; grep -q "patch: $patch" "$case_dir/out"
    [ ! -e "$repo/binary.dat" ]; [ "$(cat "$repo/tracked.txt")" = base ]
    git -C "$repo" worktree add --detach "$case_dir/apply" "$base" >/dev/null 2>&1
    git -C "$case_dir/apply" apply "$patch"
    printf '\000\001\002\377' > "$case_dir/expected.bin"
    cmp "$case_dir/expected.bin" "$case_dir/apply/binary.dat"
    grep -q change "$case_dir/apply/tracked.txt" ;;
  capture-step) grep -q 'patch capture FAILED (add: intent-to-add denied)' "$case_dir/out"; grep -q change "$repo/tracked.txt" ;;
  reentry-keeps-patch)
    cmp "$repo/.git/first-patch" "$repo/.git/coding-dispatch-fail-patches"/*.patch
    grep -q "uncommitted changes reverted to HEAD.*patch: $repo/.git/coding-dispatch-fail-patches/" "$case_dir/err"
    if grep -q 'nothing to revert' "$case_dir/err"; then exit 1; fi
    git -C "$repo" worktree add --detach "$case_dir/apply" "$base" >/dev/null 2>&1
    git -C "$case_dir/apply" apply "$repo/.git/coding-dispatch-fail-patches"/*.patch 2>"$case_dir/apply.err"
    [ ! -s "$case_dir/apply.err" ]
    printf '\000\001\002\377' > "$case_dir/expected.bin"
    cmp "$case_dir/expected.bin" "$case_dir/apply/zz-binary.dat"
    [ "$(cat "$case_dir/apply/new.txt")" = new ]
    grep -q 'during build unverified: changes left uncommitted'  "$case_dir/err"
    grep -q 'reached=build-unverified/uncommitted$' "$log" ;;
  add-signal)
    [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" -eq 2 ]
    git -C "$repo" show-ref --verify --quiet refs/heads/failure
    grep -q 'worktree kept at' "$case_dir/err" ;;
  add-fail-signal) grep -q 'no worktree was registered' "$case_dir/err"; ! grep -q 'worktree remove' "$case_dir/err" || exit 1 ;;
  add-signal-dirty|rm-remove-fail)
    tree=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1)
    [ -d "$tree" ]; git -C "$repo" show-ref --verify --quiet refs/heads/failure
    if [ "$test_case" = rm-remove-fail ]; then grep -q 'branch failure kept; remove with:.*worktree remove.*; then:.*branch -d' "$case_dir/out"; else grep -q 'save its work before removing it' "$case_dir/err"; ! grep -q 'worktree remove' "$case_dir/err" || exit 1; fi
    if [ "$test_case" = rm-remove-fail ]; then
      grep -q 'could not remove worktree' "$case_dir/out"
      [ -s "$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)" ]
      hint=$(sed -n 's/.*remove with: git -C \(.*\) worktree remove.*/\1/p' "$case_dir/out")
      [ "$(eval "printf '%s' $hint")" = "$repo" ]
    else [ -f "$tree/dirty.txt" ]; fi ;;
  rm-keeps-branch) ! git -C "$repo" show-ref --verify --quiet refs/heads/failure || exit 1; grep -q 'worktree removed (RM_ON_FAIL)' "$case_dir/out" ;;
  signal-grace)
    elapsed=$(sed -n 's/.* elapsed=\([0-9]*\)s .*/\1/p' "$case_dir/out")
    [ "$elapsed" -lt 5 ]; [ "$(($(date +%s) - wall_start))" -ge 5 ] ;;
  empty-common-dir) [ -z "$(find "$repo" -name coding-dispatch-results.log -print)" ]; [ ! -e "$case_dir/coding-dispatch-results.log" ] ;;
  stale-environment)
    mkdir "$case_dir/canary-dir"; printf canary > "$case_dir/canary-file"
    usage_rc=0
    _cap_dir="$case_dir/canary-dir" _injected_prompt="$case_dir/canary-file" bash "$BIN_DIR/coding-dispatch.sh" --in-place --base > "$case_dir/usage.out" 2> "$case_dir/usage.err" || usage_rc=$?
    [ "$usage_rc" -eq 2 ]; [ -d "$case_dir/canary-dir" ]; [ -f "$case_dir/canary-file" ]
    RESULT_CASE=gate-self-exit-signal _reached_pending=ok/changes bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$repo" "$case_dir/prompt" 'kill -TERM "$RESULT_DISPATCH_PID"; sleep 2' > "$case_dir/interrupted.out" 2> "$case_dir/interrupted.err" || [ "$?" -eq 143 ]
    if [[ "$(tail -1 "$log")" = *reached=* ]]; then exit 1; fi
    [ "$(find "$repo/.git/coding-dispatch-fail-patches" -name '*.patch' | wc -l | tr -d ' ')" = 2 ]; grep -q '^+change' "$repo/.git/coding-dispatch-fail-patches"/*.patch; grep -q change "$repo/tracked.txt" ;;
  salvage-write-fail) grep -q 'worktree kept; save its work before removing it' "$case_dir/out"; ! grep -q 'worktree remove' "$case_dir/out" || exit 1 ;;
  timer-kill) grep -q 'exited rc=137 (killed or exited 137 itself) before the limit' "$case_dir/err" ;;
  signal) signalled_rc=$(signalled_timer_rc); printf 'signalled timer rc=%s\n' "$signalled_rc"; grep -q " rc=$signalled_rc " "$case_dir/out"; elapsed=$(sed -n "s/.* elapsed=\([0-9]*\)s .*/\1/p" "$case_dir/out"); [ "$elapsed" -lt 5 ] ;;
  capture-fail|capture-fail-rm|rm-patch-fail)
    tree=$repo
    if [ "$test_case" != capture-fail ]; then tree=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1); [ "$tree" != "$repo" ]; [ -d "$tree" ]; git -C "$repo" show-ref --verify --quiet refs/heads/failure; fi
    grep -q change "$tree/tracked.txt"
    if [ "$test_case" != rm-patch-fail ]; then
      chmod 600 "$tree/unreadable"; [ -f "$tree/unreadable" ]
      if [ "$test_case" = capture-fail ]; then
        grep -q 'patch capture FAILED (add:.*unreadable.*NOT reverted' "$case_dir/out"
      else
        grep -q 'patch capture FAILED (add:.*unreadable.*NOT removed' "$case_dir/out"
      fi
      if [ "$test_case" = capture-fail-rm ]; then [ ! -f "$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)" ]; else [ ! -f "$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)" ]; fi
    else grep -q 'patch write FAILED.*NOT removed' "$case_dir/out"; fi ;;
  keep-write-fail|tdd-write-fail)
    grep -q 'patch write FAILED' "$case_dir/out"
    if grep -q 'patch: ' "$case_dir/out"; then exit 1; fi
    grep -q change "$repo/tracked.txt"
    git -C "$repo" status --porcelain > "$case_dir/after-status"
    cmp "$repo/.git/worker-status" "$case_dir/after-status"
    if [ "$test_case" = tdd-write-fail ]; then [ "$(git -C "$repo" rev-parse HEAD)" = "$(cat "$repo/.git/worker-head")" ]; else [ "$(git -C "$repo" rev-parse HEAD)" = "$base" ]; fi ;;
  revert-fail) grep -q 'revert FAILED' "$case_dir/out" ;;
  empty-keeps-patch) cmp "$repo/.git/coding-dispatch-fail-patches"/*.patch "$case_dir/patch-before" ;;
  remove-fail|remove-fail-pre)
    grep -q 'could not remove worktree.*; then: .*branch -d' "$case_dir/out" "$case_dir/err"
    [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" -eq 2 ]
    [ "$(git -C "$repo" for-each-ref --format='%(refname)' refs/heads | wc -l | tr -d ' ')" -eq 2 ] ;;
  committed-symlink) grep -q 'marker=committed ' "$case_dir/out" ;;
  limit-invalid) [ ! -e "$repo/.git/worker-ran" ]; grep -q bogus "$case_dir/err" ;;
  limit-tiny) grep -q ' limit=1s ' "$case_dir/out" ;;
  no-timer) grep -q ' limit=none ' "$case_dir/out" ;;
  patch-directory)
    grep -q change "$repo/tracked.txt"; [ -f "$repo/new.txt" ]
    grep -q 'patch write FAILED.*NOT reverted' "$case_dir/out" ;;
  symlink-marker|symlink-commit)
    cmp "$RESULT_OUTSIDE" "$case_dir/outside-before"
    if [ "$test_case" = symlink-commit ]; then [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ]; else [ "$(git -C "$repo" rev-parse HEAD)" = "$base" ]; fi
    if grep -q 'files:.*forged.txt' "$case_dir/out"; then exit 1; fi ;;
  committed-subdir) grep -q 'marker=committed ' "$case_dir/out"; exit 0 ;;
  remove-signal)
    [ "$(grep -c '^DISPATCH=fail:' "$case_dir/err")" -eq 1 ]
    patch=$(sed -n '/patch: / { s/.*patch: //; s/; worker commits kept:.*//; p; }' "$case_dir/err"); [ -s "$patch" ] ;;
  scope-signal) grep -q "reached=rejected/scope$" "$log"; grep -q "during scope gate" "$case_dir/err"; grep -q "^+change" "$repo/.git/coding-dispatch-fail-patches"/*.patch && grep -q "new.txt" "$repo/.git/coding-dispatch-fail-patches"/*.patch ;;
  pre-worktree)
    [ "$(git -C "$repo" for-each-ref --format='%(refname)' refs/heads | wc -l | tr -d ' ')" -eq 1 ]
    [ "$(git -C "$repo" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ]
    grep -q 'DISPATCH=fail: interrupted (signal)' "$case_dir/err" ;;
  sequential)
    rc=0
    bash "$BIN_DIR/coding-dispatch.sh" --worktree codex "$repo" "$case_dir/prompt" true > "$case_dir/out2" 2> "$case_dir/err2" || rc=$?
    [ "$rc" -eq 10 ]; grep -q 'kind=unfinished reason=no-marker' "$case_dir/out2"
    sed -n 's/^v=1 run=\([^ ]*\).*/\1/p' "$log" | sort -u > "$case_dir/ids"
    [ "$(wc -l < "$case_dir/ids" | tr -d ' ')" -eq 2 ]
    [ "$(grep -Ec '^repeat-[0-9]+-[0-9]+$' "$case_dir/ids")" -eq 2 ] ;;
  timer-own125|timer-126|timer-exec) grep -q 'could not be executed' "$case_dir/out" ;;
  limit-zero|limit-no-timer) grep -q ' limit=none ' "$case_dir/out" ;;
  limit-fraction) grep -q ' limit=2s ' "$case_dir/out" ;;
  limit-hours) grep -q ' limit=3960s ' "$case_dir/out" ;;
  pre-signal) grep -q 'before worker launch' "$case_dir/err"; [ ! -e "$repo/.git/worker-ran" ]; if grep -q '^DISPATCH_EVIDENCE' "$case_dir/out"; then exit 1; fi ;;
  gate-signal|gate-cancel-before-failure|after-gate-failure-signal)
    [ "$test_case" != after-gate-failure-signal ] || grep -q "reached=build-failed/gate$" "$log"
    [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ]
    [ -z "$(git -C "$repo" status --porcelain)" ]
    [ -s "$(printf '%s\n' "$repo/.git/coding-dispatch-fail-patches"/*.patch)" ]
    grep -q 'interrupted (signal).*worker commits kept:' "$case_dir/err"
    if grep -q '^DISPATCH=ok' "$case_dir/out"; then exit 1; fi ;;
  final-signal) if [ "$(sed 's/.*left it: //' "$case_dir/err" | grep -c 'DISPATCH=ok')" -ne 0 ]; then exit 1; fi; grep -q 'left it: base_sha=' "$case_dir/err"; grep -qF 'DISPATCH=fail: interrupted (signal) after the run reached ok noop; tree left as that outcome left it' "$case_dir/err"; if grep -q '^DISPATCH=ok' "$case_dir/out"; then exit 1; fi ;;
  ok-signal)
    grep -q 'reached=ok/changes$' "$log"
    if [ "$(sed 's/.*left it: //' "$case_dir/err" | grep -c 'DISPATCH=ok')" -ne 0 ]; then exit 1; fi ;;
  invalid-marker) grep -q 'marker=invalid ' "$case_dir/out" ;;
  committed-marker) grep -q 'marker=committed ' "$case_dir/out" ;;
  no-gate) grep -q 'gate=none gate_hash=none env=allowlist pass_env=' "$case_dir/out" ;;
  scope-remove)
    [ "$(cat "$case_dir/out" "$case_dir/err" | grep -c '^DISPATCH=fail:')" -eq 1 ]
    patch=$(sed -n '/patch: / { s/.*patch: //; s/; worker commits kept:.*//; p; }' "$case_dir/err")
    [ -f "$patch" ] ;;
  env-slug) grep -Eq ' slug=cd-[0-9]{14}-[0-9]+ ' "$case_dir/out" ;;
  post-head) grep -q 'marker=none ' "$case_dir/out"; grep -q 'head_after_worker=none ' "$case_dir/out" ;;
  limit) grep -q ' limit=120s ' "$case_dir/out" ;;
  changes)
    [ "$(wc -l < "$case_dir/out" | tr -d ' ')" -eq 4 ]
    grep -q '^DISPATCH=ok: codex completed; files: tracked.txt; work committed by the worker at ' "$case_dir/out"
    worker_head=$(git -C "$repo" rev-parse HEAD)
    hash=$(printf true | ( . "$BIN_DIR/lib/hash.sh"; md5_hex ))
    grep -Eq "^DISPATCH_EVIDENCE mode=in-place slug=cd-[0-9]{14}-[0-9]+ tool=codex rc=0 elapsed=[0-9]+s limit=900s marker=valid base=$base head_after_worker=$worker_head snapshot=none gated=$worker_head gate=given gate_hash=$hash env=allowlist pass_env=" "$case_dir/out" ;;
  stray-commit) [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ]; git -C "$repo" log -1 --format=%s | grep -qx worker ;;
  forged)
    [ "$(grep -c '^DISPATCH_RESULT kind=ok$' "$case_dir/err")" -eq 2 ]
    [ "$(grep -c '^DISPATCH_EVIDENCE forged$' "$case_dir/err")" -eq 2 ] ;;
  scope|mutation|required)
    [ "$(cat "$case_dir/out" "$case_dir/err" | grep -c '^DISPATCH=fail:')" -eq 1 ] ;;
  pin-unknown) grep -q '^DISPATCH=refused:' "$case_dir/err" ;;
  reason-table)
    sed -n "/^_result_pairs='/,/^interrupted signal'/p" "$BIN_DIR/coding-dispatch.sh" | sed "1s/^_result_pairs='//; \$s/'$//" > "$case_dir/script-pairs"
    awk '/^\| kind \| reasons \|$/ {table=1; next} table && /^\|---/ {next} table && /^\|/ {gsub(/; phase only:/,"",$0); gsub(/ \(reserved\)/,"",$0); gsub(/[,|]/," ",$0); $1=$1; print; next} table {exit}' "$BIN_DIR/../docs/commands.md" > "$case_dir/doc-pairs"
    diff -u "$case_dir/script-pairs" "$case_dir/doc-pairs"
    awk '{for(i=2;i<=NF;i++) print $1, $i}' "$case_dir/script-pairs" | sort > "$case_dir/expected-strikes"
    awk '/^\| kind \| reason \|/ {table=1; next} table && /^\|---/ {next} table && /^\|/ {print $2, $4; next} table {exit}' "$BIN_DIR/../docs/commands.md" | sort > "$case_dir/doc-strikes"
    diff -u "$case_dir/expected-strikes" "$case_dir/doc-strikes"
    # Exercise the conversion code from both tools against the documented codes.
    # shellcheck source=lib/result-kinds.sh
    . "$BIN_DIR/lib/result-kinds.sh"
    for tool in coding-dispatch.sh coding-build-phase.sh; do
      grep -qF '. "$SCRIPT_DIR/lib/result-kinds.sh"' "$BIN_DIR/$tool"
    done
    eval "$(sed -n '/^kind_code() {/,/^}/p' "$BIN_DIR/coding-build-phase.sh")"
    # Run finish's actual exit tail without its tree/artifact side effects.
    sed -n '/^  _result_printed=1$/,/^}/p' "$BIN_DIR/coding-dispatch.sh" > "$case_dir/finish-tail"
    _log_line() { :; }
    # Name kinds from the documented kind/reason rows, then join by meaning
    # to the exit table. Neither table's row order determines the pairing.
    awk -F '|' '
      /^## / {active=($0=="## `coding-dispatch.sh`")}
      active && /^\| Exit \| Meaning \|/ {table=1; next}
      table && /^\|---/ {next}
      table && /^\|/ {
        code=$2; gsub(/[` ]/,"",code); meaning=$3
        if (meaning ~ /success:/) kind="ok"
        else if (meaning ~ /build gate failed/) kind="build-failed"
        else if (meaning ~ /usage, environment/) kind="error"
        else if (meaning ~ /agent unavailable/) kind="unavailable"
        else if (meaning ~ /review pin active/) kind="refused"
        else if (meaning ~ /worker unfinished/) kind="unfinished"
        else if (meaning ~ /worker timed out/) kind="hung"
        else if (meaning ~ /build unverified:/) kind="build-unverified"
        else if (meaning ~ /rejection/) kind="rejected"
        else if (meaning ~ /interrupted by/) kind="interrupted"
        else next
        print kind, code; next
      }
      table {exit}' "$BIN_DIR/../docs/commands.md" > "$case_dir/doc-codes"
    [ "$(wc -l < "$case_dir/doc-codes" | tr -d ' ')" -eq 10 ]
    awk 'NR==FNR {code[$1]=$2; next} !($1 in code) {exit 1} {print $1, code[$1]; seen++} END {if(seen!=10) exit 1}' \
      "$case_dir/doc-codes" "$case_dir/doc-pairs" > "$case_dir/kind-codes"
    while read -r kind expected_code; do
      [ "$(result_kind_code "$kind")" = "$expected_code" ]
      [ "$(kind_code "$kind")" = "$expected_code" ]
      actual_code=0
      (eval "finish_tail() { $(cat "$case_dir/finish-tail")"; export line='' reached=''; finish_tail) || actual_code=$?
      [ "$actual_code" -eq "$expected_code" ]
    done < "$case_dir/kind-codes"
    unknown_code=0
    unknown_output=$(result_kind_code unknown) || unknown_code=$?
    [ "$unknown_code" -ne 0 ] && [ -z "$unknown_output" ]
    [ -z "$(kind_code unknown)" ]
    kind_code unknown > "$case_dir/unknown"
    kind=unknown
    actual_code=0
    (eval "finish_tail() { $(cat "$case_dir/finish-tail")"; export line='' reached=''; finish_tail) || actual_code=$?
    [ "$actual_code" -eq 0 ]
    ;;
esac

case "$test_case" in
  capture-step|capture-fail|capture-fail-rm|reentry-keeps-patch|gate-cancel-before-failure)
    [ -z "$(find "$case_dir/tmp" -name 'coding-dispatch-index*' -o -name 'coding-dispatch-capture*')" ] ;;
esac
