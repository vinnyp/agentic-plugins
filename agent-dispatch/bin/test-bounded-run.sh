#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031
set -eu
BIN=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=agent-dispatch/bin/lib/timeout-bin.sh
. "$BIN/lib/timeout-bin.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-bounded-run.XXXXXX")
[ -n "$TMP" ] || { echo "FAIL: temporary directory missing" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cases" <<'CASES'
set -u
. "$1/lib/bounded-run.sh"
bounded_signal=0
value=visible
check() {
  [ "$value" = visible ] && [ "$(cat)" = "" ] || { echo "FAIL: variables or stdin" >&2; return 1; }
  case $- in *m*) echo "FAIL: command monitor mode" >&2; return 9;; esac
  [ "$PWD" = "$original_cwd" ] && shopt -q nullglob || { echo "FAIL: cwd or shell options" >&2; return 1; }
}
original_cwd=$PWD
shopt -s nullglob
bounded_run 2 0 check || { echo "FAIL: command environment with deadline" >&2; exit 1; }
case $- in *m*) echo "FAIL: monitor mode not restored to off" >&2; exit 1;; esac
set -m
bounded_run 0 0 check || { echo "FAIL: command environment without deadline" >&2; exit 1; }
case $- in *m*) :;; *) echo "FAIL: monitor mode not restored to on" >&2; exit 1;; esac
set +m
[ "$bounded_stopped" = 0 ] && [ "$bounded_timed_out" = 0 ] || { echo "FAIL: unlimited command marked timed out" >&2; exit 1; }
for rc in 124 137; do
  bounded_run 0 0 sh -c "exit $rc"
  [ "$?" = "$rc" ] && [ "$bounded_timed_out" = 0 ] || { echo "FAIL: exit status $rc changed or marked timed out" >&2; exit 1; }
done
# A finished leader must leave its background child alone.
leftover() { sleep 3 & echo $! > "$2/leftover"; }
bounded_run 1 0 leftover "$@"
kill -0 "$(cat "$2/leftover")" || { echo "FAIL: finished leader killed background child" >&2; exit 1; }
sleep 4
# Both generations ignore TERM; the leader exits on TERM in the second case.
for leader in ignore exit; do
  stubborn() {
    if [ "$leader" = ignore ]; then trap '' TERM; else trap 'exit 0' TERM; fi
    ( trap '' TERM; sleep 15 ) &
    echo $! > "$2/child"
    wait
  }
  bounded_run 1 0 stubborn "$@"
  [ "$bounded_timed_out" = 1 ] || { echo "FAIL: stubborn leader $leader not timed out" >&2; exit 1; }
  # Zombies and macOS exiting processes can no longer run code.
  state=$(ps -o stat= -p "$(cat "$2/child")" 2>/dev/null || :)
  case "$state" in ''|*Z*|*E*) :;; *) echo "FAIL: child of $leader still running: $state" >&2; exit 1;; esac
done
for sig in INT TERM; do
  bounded_signal=0
  trap 'bounded_signal=1' "$sig"
  self_signal() { kill -s "$sig" "$$"; sleep 15; }
  bounded_run 0 0 self_signal
  [ "$bounded_signal" = 1 ] && [ "$bounded_timed_out" = 0 ] || { echo "FAIL: signal $sig not handled correctly" >&2; exit 1; }
  trap - "$sig"
done
# Cancellation shortens timeout grace from the first TERM. Scale the grace
# and cancellation delay together; measure return from USR1 delivery.
scale=${DISPATCH_CONFORMANCE_BUDGET_SCALE:-1}
case "$scale" in [1-9]|[1-9][0-9]) ;; *) scale=1 ;; esac
cancel_stamp=$2/cancel-stamp
for delay in 0 2; do
  bounded_signal=0
  bounded_signal_grace=$scale
  trap 'bounded_signal=1; perl -MTime::HiRes=time -e '\''print time'\'' > "$cancel_stamp"' USR1
  cancel_timeout() {
    trap '' TERM
    (
      sleep $(((4+delay)*scale))
      # Deliver just after a SECONDS tick so restarting a whole-second grace
      # cannot hide in the clock's fractional remainder at scale 1.
      tick=$SECONDS
      while [ "$SECONDS" = "$tick" ]; do sleep .01; done
      kill -USR1 "$$"
    ) &
    wait
    sleep 15
  }
  SECONDS=0
  bounded_run "$scale" "$((8*scale))" cancel_timeout
  # The shortened grace, measured from first TERM, has already expired at USR1.
  # Model only delivery-to-return polling and KILL/reap slack, independent of startup.
  [ "$bounded_timed_out" = 1 ] && perl -MTime::HiRes=time -e 'exit(time-$ARGV[0] >= .8)' "$(cat "$2/cancel-stamp")" || { echo "FAIL: cancellation did not shorten timeout grace" >&2; exit 1; }
  trap - USR1
done
unset bounded_signal_grace
# A trap installed after startup can be reset for the command.
bounded_signal=0
trap '' INT
# Bash 3.2 has no BASHPID, so an external child probes the inherited disposition.
bounded_run 2 0 sh -c 'kill -INT $$; exit 9'
[ "$?" = 130 ] || { echo "FAIL: installed INT trap not reset" >&2; exit 1; }
# Simulate an unkillable group without leaving a live child behind.
bounded_signal=1
kill() { return 0; }
sleep() { :; }
wait() { echo 'FAIL: waited for an unkillable process'; return 99; }
bounded_run 0 0 true 2> "$2/unkillable.err"
[ "$?" = 137 ] || { echo 'FAIL: unkillable status'; exit 1; }
grep -q 'still running' "$2/unkillable.err" || { echo 'FAIL: unkillable diagnostic'; exit 1; }
unset -f kill sleep wait
CASES
budget_scale=${DISPATCH_CONFORMANCE_BUDGET_SCALE:-1}
case "$budget_scale" in [1-9]|[1-9][0-9]) ;; *) budget_scale=1 ;; esac
pids=()
index=0
for shell in /bin/bash "$(command -v bash)"; do
  index=$((index+1))
  (
  mkdir "$TMP/$index"
  cp "$TMP/cases" "$TMP/$index/cases"
  TMP="$TMP/$index"
  (
  # Background Bash inherits ignored INT; restore it before startup.
  if ! "$(dispatch_timeout_bin)" -k 2 "$((60*budget_scale))" perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' "$shell" "$TMP/cases" "$BIN" "$TMP" <<< 'must not reach the command' > "$TMP/output" 2>&1; then
    echo "FAIL: main case execution ($shell)"; cat "$TMP/output"; exit 1
  fi
  [ ! -s "$TMP/output" ] || { echo "FAIL: main case execution ($shell)"; cat "$TMP/output"; exit 1; }
  ) &
  cases_pid=$!
  cat > "$TMP/stress" <<'STRESS'
set -u
. "$1"
bounded_signal=0
trap 'bounded_signal=1' USR1
bounded_run 0 0 sh -c 'echo command-stderr >&2; kill -USR1 "$1"; exec sleep 15' stress "$$"
[ "$bounded_signal" = 1 ] && [ "$bounded_timed_out" = 0 ] || { echo 'FAIL: stress stop request'; exit 1; }
STRESS
  printf 'command-stderr\n' > "$TMP/expected-stderr"
  stress_pids=()
  for ((run=0; run<64; run++)); do
    "$(dispatch_timeout_bin)" -k 2 12 "$shell" "$TMP/stress" "$BIN/lib/bounded-run.sh" > "$TMP/stress-$run.out" 2> "$TMP/stress-$run.err" &
    stress_pids+=("$!")
  done
  for pid in "${stress_pids[@]}"; do
    wait "$pid" || { echo "FAIL: stress worker $pid"; exit 1; }
  done
  for ((run=0; run<64; run++)); do
    cmp -s "$TMP/expected-stderr" "$TMP/stress-$run.err" && [ ! -s "$TMP/stress-$run.out" ] || {
      echo "FAIL: stress stderr run $run ($shell)"
      cat "$TMP/stress-$run.err" "$TMP/stress-$run.out"
      exit 1
    }
  done
  "$(dispatch_timeout_bin)" -k 2 10 "$shell" -c '
    . "$1/lib/bounded-run.sh"
    bounded_signal=0
    bounded_run 2 0 sh -c '\''echo own-stderr >&2; if ( : >&29 ) 2>/dev/null; then exit 9; fi'\'' 2> "$2/own-stderr"
    [ "$?" = 0 ] || { echo "FAIL: descriptor 29 leaked"; exit 1; }
    printf "own-stderr\n" > "$2/expected-own-stderr"
    cmp -s "$2/expected-own-stderr" "$2/own-stderr" || { echo "FAIL: own stderr changed"; exit 1; }
    kill() {
      for arg in "$@"; do
        case "$arg" in -[1-9][0-9]*) echo refused >> "$refusals"; return 1;; esac
      done
      builtin kill "$@"
    }
    refusals=$2/refusals
    stubborn() { exec sh -c '\''echo $$ > "$1/fallback-pid"; trap "" TERM; exec sleep 15'\'' fallback "$2"; }
    bounded_run 1 0 stubborn "$@"
    [ "$bounded_timed_out" = 1 ] && [ -s "$refusals" ] || { echo "FAIL: fallback not exercised"; exit 1; }
    state=$(ps -o stat= -p "$(cat "$2/fallback-pid")" 2>/dev/null || :)
    case "$state" in ""|*Z*|*E*) :;; *) echo "FAIL: fallback child running: $state"; exit 1;; esac
  ' bounded-extra "$BIN" "$TMP" || { echo "FAIL: stderr, descriptor or fallback case ($shell)"; exit 1; }
  "$(dispatch_timeout_bin)" -k 2 10 perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' "$shell" -c '
    . "$1/lib/bounded-run.sh"
    bounded_signal=0
    trap "" INT TERM HUP
    bounded_run 2 0 perl -MPOSIX -e '\''for (SIGINT, SIGTERM, SIGHUP) { sigaction($_, undef, my $action = POSIX::SigAction->new) or die "sigaction"; die "not default" unless $action->handler eq "DEFAULT"; }'\'' || { echo "FAIL: startup default signal dispositions" >&2; exit 1; }
  ' bounded-default "$BIN" || { echo "FAIL: default dispositions case ($shell)"; exit 1; }
  "$(dispatch_timeout_bin)" -k 2 15 perl -e '$SIG{INT}="IGNORE"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' "$shell" -c '
    . "$1/lib/bounded-run.sh"
    bounded_signal=0
    bounded_run 2 0 perl -MPOSIX -e '\''sigaction(SIGINT, undef, my $action = POSIX::SigAction->new) or die "sigaction"; die "not ignored" unless $action->handler eq "IGNORE";'\'' || { echo "FAIL: inherited ignored INT disposition" >&2; exit 1; }
    bounded_run 2 0 perl -e '\''$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV'\'' perl -MPOSIX -e '\''sigaction(SIGINT, undef, my $action = POSIX::SigAction->new) or die "sigaction"; exit($action->handler eq "DEFAULT" ? 0 : 1)'\'' || { echo "FAIL: external INT reset" >&2; exit 1; }
    bounded_run 1 0 sleep 15
    [ "$bounded_timed_out" = 1 ] || { echo "FAIL: inherited ignored INT timeout" >&2; exit 1; }
    trap '\''bounded_signal=1'\'' TERM
    signal_parent() { kill -TERM "$$"; sleep 15; }
    bounded_run 0 0 signal_parent
    [ "$bounded_signal" = 1 ] && [ "$bounded_timed_out" = 0 ] || { echo "FAIL: inherited ignored INT parent signal" >&2; exit 1; }
  ' bounded-inherited "$BIN" || { echo "FAIL: inherited dispositions case ($shell)"; exit 1; }
  wait "$cases_pid" || { echo "FAIL: main cases ($shell)"; exit 1; }
  ) > "$TMP/shell-$index" 2>&1 &
  pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do
  wait "$pid" || failed=1
done
for output in "$TMP"/shell-*; do cat "$output"; done
[ "$failed" = 0 ] || { echo 'FAIL: shell cases'; exit 1; }
echo 'bounded-run PASS'
