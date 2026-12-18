#!/usr/bin/env bash
# shellcheck disable=SC2016
set -eu
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env

# Explicit fixture controls for scrubbed dispatch children.
export CODING_DISPATCH_PASS_ENV="CASE_DIR GATE_DISPATCH_PID GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM MUTATION_BIN WORKER_MODE"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/gate-limit.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=lib/timeout-bin.sh
. "$BIN_DIR/lib/timeout-bin.sh"
timer=$(dispatch_timeout_bin)
mkdir "$scratch/bin"
cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
cat >/dev/null
touch "$CASE_DIR/worker"
if [ "$WORKER_MODE" != noop ]; then
  echo edited >> file
  if [ "$WORKER_MODE" = commit ]; then
    git add file
    git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm edit
  fi
fi
printf '{"status":"complete"}' > _coding-result.json
WORKER
chmod +x "$scratch/bin/codex"
export PATH="$scratch/bin:$PATH"
run_case() (
  set -euE
  trap 'echo "FAIL: $name: line $LINENO: $BASH_COMMAND" >&2' ERR
  name=$1
  export GATE_TEST_INT=DEFAULT
  case "$name" in sigdefault|sigdefault-system) GATE_TEST_INT=IGNORE;; esac
  CASE_DIR=$scratch/$name
  export CASE_DIR
  mkdir "$CASE_DIR" "$CASE_DIR/repo"
  repo=$CASE_DIR/repo
  git -C "$repo" init -q
  printf 'base\n' > "$repo/file"
  printf '_coding-result.json\n' > "$repo/.gitignore"
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  printf 'Edit file.\n' > "$CASE_DIR/prompt"
  WORKER_MODE=edit
  export WORKER_MODE
  args=(--worktree)
  export CODING_DISPATCH_WORKTREE=fixture
  export CODING_DISPATCH_GATE_TIMEOUT=1s
  expected='build-unverified reason=gate-timeout'
  expected_rc=12
  gate='echo $$ > "$CASE_DIR/gate-pid"; sleep 60 & echo $! > "$CASE_DIR/child-pid"; wait'
  signal=
  # Gates that should end by themselves, or act before the limit, need room on a busy machine.
  case "$name" in
    exit124|exit137|stdin|sigdefault|sigdefault-system|phase-path|phase-system|leftover) export CODING_DISPATCH_GATE_TIMEOUT=30s ;;
    stubborn|moved|moved-noop|moved-place|lock|index-lock|unreadable-lock) export CODING_DISPATCH_GATE_TIMEOUT=5s ;;
  esac
  case "$name" in
    fractional) export CODING_DISPATCH_GATE_TIMEOUT=0.3s ;;
    noop) WORKER_MODE=noop ;;
    inplace-noop) args=(--in-place); WORKER_MODE=noop ;;
    inplace) args=(--in-place); WORKER_MODE=commit ;;
    stubborn) gate='trap "" TERM; echo $$ > "$CASE_DIR/gate-pid"; bash -c '\''trap "" TERM; sleep 60'\'' & echo $! > "$CASE_DIR/child-pid"; wait' ;;
    moved|moved-noop|moved-place)
      gate='git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm moved; sleep 60'
      expected='build-unverified reason=head-moved'
      [ "$name" != moved-noop ] || WORKER_MODE=noop
      if [ "$name" = moved-place ]; then args=(--in-place); WORKER_MODE=commit; fi ;;
    exit124|exit137)
      gate="exit ${name#exit}"; expected='build-failed reason=gate'; expected_rc=1 ;;
    hup|int|term|first-signal|first-hup|first-int|signal-stubborn)
      export CODING_DISPATCH_GATE_TIMEOUT=60s
      expected='interrupted reason=signal'; expected_rc=143
      case "$name" in hup) signal=HUP;; int) signal=INT;; *) signal=TERM;; esac
      if [ "$name" = first-hup ]; then gate='kill -HUP "$GATE_DISPATCH_PID"; sleep 60'; signal=; fi
      if [ "$name" = first-int ]; then gate='kill -INT "$GATE_DISPATCH_PID"; sleep 60'; signal=; fi
      if [ "$name" = first-signal ]; then gate='kill -TERM "$GATE_DISPATCH_PID"; sleep 60'; signal=; fi
      if [ "$name" = signal-stubborn ]; then gate='trap "" TERM; echo $$ > "$CASE_DIR/gate-pid"; sleep 60'; fi ;;
    invalid)
      export CODING_DISPATCH_GATE_TIMEOUT=30x
      gate=true; expected='error reason=usage'; expected_rc=2 ;;
    stdin)
      gate='cat'; expected='ok reason=changes'; expected_rc=0 ;;
    sigdefault|sigdefault-system|phase-path|phase-system)
      gate="perl -MPOSIX -e 'POSIX::sigaction(POSIX::SIGINT(), undef, my \$a = POSIX::SigAction->new()) or die; exit(\$a->handler() eq q(DEFAULT) ? 0 : 1)'"
      expected='ok reason=changes'; expected_rc=0 ;;
    phase-term)
      export CODING_DISPATCH_GATE_TIMEOUT=60s
      signal=TERM; expected='interrupted reason=signal'; expected_rc=143 ;;
    default|disabled)
      gate='sleep 3'
      unset CODING_DISPATCH_GATE_TIMEOUT
      if [ "$name" = disabled ]; then export CODING_DISPATCH_GATE_TIMEOUT=0; expected='ok reason=changes'; expected_rc=0; fi ;;
    leftover)
      gate='sleep 60 </dev/null >/dev/null 2>&1 & echo $! > "$CASE_DIR/leftover"'
      expected='ok reason=changes'; expected_rc=0 ;;
    mutation)
      export CODING_DISPATCH_GATE_TIMEOUT=60s MUTATION_BIN="$BIN_DIR"
      printf 'original\000bytes\n' > "$CASE_DIR/subject"
      cp "$CASE_DIR/subject" "$CASE_DIR/expected-subject"
      gate=$(cat <<'GATE'
"$MUTATION_BIN/mutation-verify.sh" --file "$CASE_DIR/subject" --mutate-cmd 'printf mutated > "$CASE_DIR/subject"' --test-cmd 'if grep -q mutated "$CASE_DIR/subject"; then echo "$GATE_DISPATCH_PID" > "$CASE_DIR/dispatch-pid"; trap "" TERM; sleep 60; fi'
GATE
)

      signal=TERM; expected='interrupted reason=signal'; expected_rc=143 ;;
    unreadable-lock|unreadable-signal)
      expected='rejected reason=shared-config'; expected_rc=13
      gate='dir=$(git rev-parse --absolute-git-dir); common=$(git rev-parse --git-common-dir); touch "$dir/index.lock" "$dir/HEAD.lock"; printf "[broken" > "$common/config"; sleep 60'
      if [ "$name" = unreadable-signal ]; then
        export CODING_DISPATCH_GATE_TIMEOUT=60s
        expected='interrupted reason=signal'; expected_rc=143
        gate=${gate%'; sleep 60'}'; kill -TERM "$GATE_DISPATCH_PID"; sleep 60'
      fi ;;
    lock|index-lock)
      lock_name=HEAD.lock
      if [ "$name" = index-lock ]; then lock_name=index.lock; else expected='build-unverified reason=restore-failed'; fi
      gate="touch \"\$(git rev-parse --absolute-git-dir)/$lock_name\"; sleep 60" ;;
  esac
  if [ -n "$signal" ] && [ "$name" != mutation ]; then gate='echo "$GATE_DISPATCH_PID" > "$CASE_DIR/dispatch-pid"; '"$gate"; fi
  if [ "${args[0]}" = --in-place ]; then unset CODING_DISPATCH_WORKTREE; fi
  command=(bash "$BIN_DIR/coding-dispatch.sh" "${args[@]}" codex "$repo" "$CASE_DIR/prompt" "$gate")
  case "$name" in
    sigdefault-system) command[0]=/bin/bash ;;
    phase-* )
      export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
      export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
      printf '### Task 1: edit\nEdit file.\n' > "$CASE_DIR/plan"
      export CODING_BUILD_PHASE_DISPATCH="$BIN_DIR/coding-dispatch.sh"
      command=(bash "$BIN_DIR/coding-build-phase.sh" codex "$CASE_DIR/plan" "$repo" 1 --worktree --build-cmd "$gate")
      [ "$name" != phase-system ] || command[0]=/bin/bash ;;
    default|disabled)
      export CODING_DISPATCH_PREAMBLE="$BIN_DIR/../docs/dispatch-preamble.md"
      cp -R "$BIN_DIR" "$CASE_DIR/bin"
      perl -pi -e 's/CODING_DISPATCH_GATE_TIMEOUT:-30m/CODING_DISPATCH_GATE_TIMEOUT:-1s/' "$CASE_DIR/bin/coding-dispatch.sh"
      command[1]="$CASE_DIR/bin/coding-dispatch.sh" ;;
  esac
  if [ "$name" = stdin ]; then
    mkfifo "$CASE_DIR/input"
    exec 9<>"$CASE_DIR/input"
  else
    exec 9</dev/null
  fi
  rc=0
  if [ -n "$signal" ]; then
    # Reset signals on both sides: background jobs ignore INT and timers may change it.
    perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' \
      "$timer" -k 5s 80s perl -e '$SIG{INT}=$ENV{GATE_TEST_INT}; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' bash -c 'export GATE_DISPATCH_PID=$$; exec "$@"' _ "${command[@]}" <&9 > "$CASE_DIR/out" 2> "$CASE_DIR/err" &
    supervisor=$!
    # The wrapper records dispatch itself, never a process group.
    for ((n=0; n<800; n++)); do
      [ ! -s "$CASE_DIR/dispatch-pid" ] || break
      sleep .05
    done
    # gate-run's command shell inherits the dispatch PID from the wrapper.
    dispatch_pid=$(cat "$CASE_DIR/dispatch-pid")
    start=$SECONDS
    kill -"$signal" "$dispatch_pid"
    wait "$supervisor" || rc=$?
  else
    # Reset signals on both sides: background jobs ignore INT and timers may change it.
    perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' \
      "$timer" -k 5s 80s perl -e '$SIG{INT}=$ENV{GATE_TEST_INT}; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' bash -c 'export GATE_DISPATCH_PID=$$; exec "$@"' _ "${command[@]}" <&9 > "$CASE_DIR/out" 2> "$CASE_DIR/err" || rc=$?
  fi
  [ "$rc" = "$expected_rc" ] || { cat "$CASE_DIR/out" "$CASE_DIR/err"; echo "FAIL: $name: exit $rc, expected $expected_rc" >&2; exit 1; }
  if [[ "$name" = phase-* ]]; then
    grep -q "DISPATCH_RESULT kind=$expected" "$CASE_DIR/out"
    if [ "$name" = phase-term ]; then tail -1 "$CASE_DIR/out" | grep -q 'kind=interrupted reason=signal';
    else tail -1 "$CASE_DIR/out" | grep -q '^PHASE=ok'; fi
  else
    [ "$(tail -1 "$CASE_DIR/out")" = "DISPATCH_RESULT kind=$expected" ]
  fi
  # The gate's own shell may report its killed child; dispatch's scripts must not.
  if grep -E 'Terminated|Killed' "$CASE_DIR/err" | grep -Eq '(coding-dispatch|bounded-run)\.sh: '; then echo "FAIL: $name: unexpected signal diagnostic" >&2; exit 1; fi
  if [ -n "$signal" ]; then
    max=10; [ "$name" != mutation ] || max=25; [ "$name" != signal-stubborn ] || max=25
    [ $((SECONDS-start)) -lt "$max" ]
  fi
  if [ "$expected_rc" = 143 ] && [ "$name" != unreadable-signal ]; then if grep -q 'reached=' "$repo/.git/coding-dispatch-results.log"; then echo "FAIL: $name: interrupted result contains reached=" >&2; exit 1; fi; fi
  for pidfile in gate-pid child-pid; do
    if [ -s "$CASE_DIR/$pidfile" ]; then if kill -0 "$(cat "$CASE_DIR/$pidfile")" 2>/dev/null; then echo "FAIL: $name: $pidfile still running" >&2; exit 1; fi; fi
  done
  if [ "$name" = leftover ]; then
    leftover_pid=$(cat "$CASE_DIR/leftover")
    kill -0 "$leftover_pid"
    kill -TERM "$leftover_pid"
  fi
  if [ "$name" = mutation ]; then cmp "$CASE_DIR/subject" "$CASE_DIR/expected-subject"; fi
  if [ "$name" = invalid ]; then [ ! -e "$CASE_DIR/worker" ]; fi
  case "$name" in unreadable-lock|unreadable-signal)
    for lock_name in index.lock HEAD.lock; do
      grep -q "stopped gate left git lock:.*$lock_name" "$CASE_DIR/err"
    done ;;
  esac
  if [ "$name" = lock ] || [ "$name" = index-lock ]; then
    grep -q "stopped gate left git lock:.*$lock_name" "$CASE_DIR/err"
    wt=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1)
    [ -f "$(git -C "$wt" rev-parse --absolute-git-dir)/$lock_name" ]
  fi
  if [ "$name" = noop ] || [ "$name" = inplace-noop ]; then [ "$(git -C "$repo" rev-parse HEAD)" = "$base" ]; fi
  if [ "${args[0]}" = --worktree ] && [[ "$name" != phase-* ]] && [ "$WORKER_MODE" = edit ] && \
     { [ "$expected" = 'build-unverified reason=gate-timeout' ] || [ "$expected_rc" = 143 ]; } && [ "$name" != unreadable-signal ]; then
    wt=$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p' | tail -1)
    [ "$(git -C "$wt" symbolic-ref HEAD)" = refs/heads/fixture ]
    [ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
    [ -z "$(git -C "$wt" diff --cached)" ]
    grep -q edited "$wt/file"
  fi
  echo "PASS: $name"
)
# Record the exact dispatch PID before signalling from the test.
# Each fixture is bounded separately, including the 30-second escalation case.
grep -q 'CODING_DISPATCH_GATE_TIMEOUT:-30m' "$BIN_DIR/coding-dispatch.sh"
grep -q 'CODING_DISPATCH_GATE_TIMEOUT.*30m' "$BIN_DIR/../docs/commands.md"
pids=()
for name in fractional timeout noop inplace inplace-noop stubborn moved moved-noop moved-place exit124 exit137 hup int term first-signal first-hup first-int signal-stubborn invalid stdin sigdefault sigdefault-system phase-path phase-system phase-term default disabled leftover mutation lock index-lock unreadable-lock unreadable-signal; do
  run_case "$name" > "$scratch/$name.log" 2>&1 &
  pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
for name in fractional timeout noop inplace inplace-noop stubborn moved moved-noop moved-place exit124 exit137 hup int term first-signal first-hup first-int signal-stubborn invalid stdin sigdefault sigdefault-system phase-path phase-system phase-term default disabled leftover mutation lock index-lock unreadable-lock unreadable-signal; do cat "$scratch/$name.log"; done
[ "$failed" = 0 ]
