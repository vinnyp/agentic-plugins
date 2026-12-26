#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154
# Shared fixture setup and assertions; helper is intentionally not executable.
TEST_BIN="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/run-tests-testlib.sh
. "$TEST_BIN/lib/run-tests-testlib.sh"
check test -f "$TEST_BIN/test-dispatch-worker-codex-clone.sh"
test_groups="retry changed only basics shard"
for g in $test_groups; do
 grep -q "group $g" "$0" || { echo "FAIL stale test group: $g"; exit 1; }
done
case "${RUN_TESTS__TEST_GROUP:-}" in
 *[[:space:]]*) echo "FAIL unknown test group: $RUN_TESTS__TEST_GROUP"; exit 1 ;;
esac
case " $test_groups " in
 *" ${RUN_TESTS__TEST_GROUP:-} "*) ;;
 *) if [ -n "${RUN_TESTS__TEST_GROUP:-}" ]; then echo "FAIL unknown test group: $RUN_TESTS__TEST_GROUP"; exit 1; fi ;;
esac
# Adjacent valid names used to pass the substring membership check.
if [ -z "${RUN_TESTS__TEST_GROUP:-}" ]; then
 for invalid_group in "${test_groups%% *} ${test_groups#* }" $'changed\tbasics' $'portable\naccounting'; do
  selector_rc=0
  RUN_TESTS__TEST_GROUP_EXPLICIT=1 RUN_TESTS__TEST_GROUP="$invalid_group" bash "$0" > "$TMP/selector-out" 2>&1 || selector_rc=$?
  [ "$selector_rc" = 1 ] && grep -qFx "FAIL unknown test group: $invalid_group" "$TMP/selector-out" || { echo 'FAIL whitespace test group accepted'; exit 1; }
 done
fi
if group retry; then
# shellcheck source=lib/timeout-bin.sh
. "$TEST_BIN/lib/timeout-bin.sh"
parent_timeout=$(dispatch_timeout_bin)
export RUN_TESTS_KEEP_LOGS=1
# Extract the real harness traps without running its expensive body.
harness="$TEST_BIN/../test/test-conformance-harness.sh"
# Exercise the real function in shells that preserve each call's own status.
mkdir "$TMP/rerecord-parent"
printf 'touch "${0%%/*}/started"\n' > "$TMP/rerecord-parent/rerecord.sh"
{
 echo 'set -o pipefail; real=$1'
 sed -n '/^rerecord_owner=/p; /^rerecord() /p' "$harness"
 cat <<'SH'
case "$2" in
 pipeline) rerecord --only edit-ok | cat ;;
 subshell) ( cd . ; rerecord --only edit-ok ) ;;
 while-pipeline) while rerecord --only edit-ok || exit $?; do break; done | cat ;;
 assignment-pipeline) x="a b" rerecord --only edit-ok | cat ;;
 brace-pipeline)
  {
   rerecord --only edit-ok
  } | cat ;;
 background) rerecord --only edit-ok & child=$!; wait "$child" ;;
 fresh-interpreter) export -f rerecord; export real; bash -c 'rerecord --only edit-ok' ;;
 process-substitution)
  cat > >(cd . ; rerecord --only edit-ok; echo $? > "$real/settled") </dev/null
  child=$!
  # Bash 3.2 wait may omit process substitutions; bound the settle externally.
  while [ ! -f "$real/settled" ]; do sleep .05; done
  wait "$child"
  read -r child_status < "$real/settled"
  exit "$child_status" ;;
 substitution) output=$(rerecord --only edit-ok) ;;
 plain) rerecord --only edit-ok ;;
 conditional) if rerecord --only edit-ok; then exit 0; else exit $?; fi ;;
 assignment) VAR=value rerecord --only edit-ok ;;
esac
SH
} > "$TMP/harness-parent.sh"
parent_failures=0
for shape in pipeline subshell while-pipeline assignment-pipeline brace-pipeline background substitution fresh-interpreter process-substitution plain conditional assignment; do
 rm -f "$TMP/rerecord-parent/started"
 parent_rc=0
 "$parent_timeout" -k 2 30 /bin/bash "$TMP/harness-parent.sh" "$TMP/rerecord-parent" "$shape" </dev/null > "$TMP/parent-out" 2> "$TMP/parent-err" || parent_rc=$?
 case "$shape" in
 plain|conditional|assignment)
  if [ "$parent_rc" != 0 ] || [ ! -f "$TMP/rerecord-parent/started" ]; then
   echo "FAIL: harness rerecord parent positive $shape"; parent_failures=1
  fi ;;
 *)
  if [ "$parent_rc" != 2 ] || ! grep -Fxq 'rerecord must run in the parent shell' "$TMP/parent-err" || [ -f "$TMP/rerecord-parent/started" ]; then
   echo "FAIL: harness rerecord parent refuses $shape"; parent_failures=1
  fi ;;
 esac
done
check test "$parent_failures" = 0
echo 'PASS harness-rerecord-parent-controls'
{
 echo 'work=$1; exec 3>&1'
 sed -n '/^trap .* EXIT$/p; /^trap .* TERM$/p; /^trap .* INT$/p; /^trap .* HUP$/p; /^trap .* USR1$/p' "$harness"
 echo 'echo harness-before-TERM > "$work/suite-output"'
 echo 'kill -TERM "$$"'
} > "$TMP/harness-term.sh"
for term_status in 143 0; do
 # Also verify the incomplete-body contract independently of the exit status.
 # The production TERM handler is unchanged for the 143 case.
 if [ "$term_status" = 0 ]; then
  sed "s/exit 143/exit 0/" "$TMP/harness-term.sh" > "$TMP/harness-term-zero.sh"
  term_script="$TMP/harness-term-zero.sh"
 else
  term_script="$TMP/harness-term.sh"
 fi
 mkdir "$TMP/harness-term"
 term_rc=0
 bash "$term_script" "$TMP/harness-term" > "$TMP/harness-term.out" 2>&1 || term_rc=$?
 check test "$term_rc" = "$term_status"
 harness_term_output() { grep -qx 'harness-before-TERM' "$TMP/harness-term.out"; }
 check harness_term_output
done
echo 'PASS harness-TERM-output'
# Observe the state passed from reaping to scratch removal, without signaling a PID.
mkdir "$TMP/harness-reaped"
{
 echo 'work=$1; exec 3>&1; body_done=1; rerecord_pid=fixture'
 echo 'kill() { return 1; }; wait() { return 0; }'
 echo 'rm() { [ -z "$rerecord_pid" ] || { echo "FAIL: harness EXIT stale rerecord pid"; exit 1; }; touch "$work/../harness-reaped-rm"; command rm "$@"; }'
 sed -n '/^trap .* EXIT$/p' "$harness"
} > "$TMP/harness-reaped.sh"
check bash "$TMP/harness-reaped.sh" "$TMP/harness-reaped"
check test -f "$TMP/harness-reaped-rm"
echo 'PASS harness-EXIT-clears-reaped-pid'

# Exercise the production rerecord command and traps with a blocked child.
if [ -n "$PERL" ]; then
 for blocked_signal in TERM INT INT-pid; do
 mkdir "$TMP/harness-blocked-$blocked_signal" "$TMP/rerecord-stub-$blocked_signal"
 cat > "$TMP/rerecord-stub-$blocked_signal/rerecord.sh" <<'SH'
echo harness-before-signal > "$work/suite-output"
trap 'touch "$real/term-seen"; exit 143' TERM
bash <<'CHILD'
 trap 'touch "$real/int-seen"; exit 0' INT
 trap "" TERM
 touch "$work/ready"
 sleep 2
 mkdir -p "$work/late"
 touch "$real/child-done"
CHILD
SH
 {
  echo 'work=$1; real=$2; export work real; exec 3>&1'
  sed -n '/^trap .* EXIT$/p; /^trap .* TERM$/p; /^trap .* INT$/p; /^trap .* HUP$/p; /^trap .* USR1$/p' "$harness"
  # The extracted call names fail, which is not defined here: a failed helper
  # must still produce a nonzero shell exit and trigger the extracted EXIT trap.
  sed -n '/^rerecord_owner=/p; /^rerecord() /p; /^rerecord --only edit-ok > /p' "$harness"
 } > "$TMP/harness-blocked.sh"
 start_bg bash "$TMP/harness-blocked.sh" "$TMP/harness-blocked-$blocked_signal" "$TMP/rerecord-stub-$blocked_signal"
 await_file "$TMP/harness-blocked-$blocked_signal/ready"
 if [ "$blocked_signal" = INT ]; then
  kill -INT -- "-$bgpgid"
  expected_status=130
 else
  case "$blocked_signal" in INT-pid) kill -INT "$bgpid"; expected_status=130 ;; *) kill -TERM "$bgpid"; expected_status=143 ;; esac
 fi
 wait_bounded "$bgpid" 5
 check test "$rc" = "$expected_status"
 check grep -qx harness-before-signal "$TMP/out"
 if [ "$blocked_signal" != INT ]; then
  await_file "$TMP/rerecord-stub-$blocked_signal/child-done"
  await_file "$TMP/rerecord-stub-$blocked_signal/term-seen"
  harness_cleanup_waited() { [ ! -e "$TMP/harness-blocked-$blocked_signal" ]; }
  check harness_cleanup_waited
 else
  harness_grandchild_saw_int() { [ -f "$TMP/rerecord-stub-INT/int-seen" ]; }
  check harness_grandchild_saw_int
 fi
 echo "PASS harness-$blocked_signal-blocked-output"
 done
 # EXIT cleanup must survive another signal while reaping the live helper.
 for cleanup_signal in INT TERM HUP USR1; do
  mkdir "$TMP/harness-exit-$cleanup_signal" "$TMP/rerecord-exit-$cleanup_signal"
  cat > "$TMP/rerecord-exit-$cleanup_signal/rerecord.sh" <<'SH'
trap 'trap "" TERM; touch "$real/term-seen"; end=$((SECONDS+10)); while [ ! -f "$real/release" ]; do [ "$SECONDS" -lt "$end" ] || exit 124; sleep .05; done; exit 143' TERM
touch "$real/ready"
while :; do sleep .05; done
SH
  {
   echo 'work=$1; real=$2; export work real; exec 3>&1; wait_calls=0'
   echo 'wait() { wait_calls=$((wait_calls+1)); if [ "$wait_calls" -gt 1 ]; then touch "$real/exit-wait"; fi; builtin wait "$@"; }'
   sed -n '/^trap .* EXIT$/p; /^trap .* TERM$/p; /^trap .* INT$/p; /^trap .* HUP$/p; /^trap .* USR1$/p; /^rerecord_owner=/p; /^rerecord() /p' "$harness"
   echo 'rerecord'
  } > "$TMP/harness-exit.sh"
  start_bg bash "$TMP/harness-exit.sh" "$TMP/harness-exit-$cleanup_signal" "$TMP/rerecord-exit-$cleanup_signal"
  await_file "$TMP/rerecord-exit-$cleanup_signal/ready"
  kill -TERM "$bgpid"
  await_file "$TMP/rerecord-exit-$cleanup_signal/exit-wait"
  await_file "$TMP/rerecord-exit-$cleanup_signal/term-seen"
  kill -"$cleanup_signal" "$bgpid"
  touch "$TMP/rerecord-exit-$cleanup_signal/release"
  wait_bounded "$bgpid" 10
  harness_second_signal_cleaned() { [ ! -e "$TMP/harness-exit-$cleanup_signal" ]; }
  check harness_second_signal_cleaned
  check test "$rc" = 143
 done
 echo 'PASS harness-EXIT-second-signal'
 # A signal during output replay must see the EXIT re-arm already installed.
 mkdir "$TMP/harness-replay" "$TMP/rerecord-replay"
 cp "$TMP/rerecord-exit-INT/rerecord.sh" "$TMP/rerecord-replay/rerecord.sh"
 {
  echo 'work=$1; real=$2; export work real; exec 3>&1'
  echo 'cat() { touch "$real/release"; kill -USR1 "$$"; command cat "$@"; }'
  sed -n '/^trap .* EXIT$/p; /^trap .* TERM$/p; /^trap .* INT$/p; /^rerecord_owner=/p; /^rerecord() /p' "$harness"
  echo 'echo replay > "$work/suite-output"; rerecord'
 } > "$TMP/harness-replay.sh"
 start_bg bash "$TMP/harness-replay.sh" "$TMP/harness-replay" "$TMP/rerecord-replay"
 await_file "$TMP/rerecord-replay/ready"
 kill -TERM "$bgpid"
 wait_bounded "$bgpid" 10
 harness_replay_cleaned() { [ ! -e "$TMP/harness-replay" ] && [ "$rc" = 143 ]; }
 check harness_replay_cleaned
 echo 'PASS harness-EXIT-rearm-before-output'

 # HUP and USR1 must also terminate a helper when they initiate the exit.
 for exit_signal in HUP USR1; do
  mkdir "$TMP/harness-first-$exit_signal" "$TMP/rerecord-first-$exit_signal"
  cat > "$TMP/rerecord-first-$exit_signal/rerecord.sh" <<'SH'
trap 'touch "$real/term-seen"; exit 143' TERM
touch "$real/ready"
while :; do sleep .05; done
SH
  start_bg bash "$TMP/harness-exit.sh" "$TMP/harness-first-$exit_signal" "$TMP/rerecord-first-$exit_signal"
  await_file "$TMP/rerecord-first-$exit_signal/ready"
  kill -"$exit_signal" "$bgpid"
  wait_bounded "$bgpid" 10
  expected_status=$((128 + $(kill -l "$exit_signal")))
  check test "$rc" = "$expected_status"
  check test -e "$TMP/rerecord-first-$exit_signal/term-seen"
  harness_exit_signal_cleaned() { [ ! -e "$TMP/harness-first-$exit_signal" ]; }
  check harness_exit_signal_cleaned
 done
 echo 'PASS harness-EXIT-forwards-TERM'
 # An exec failure must report a diagnostic and return nonzero.
 mkdir "$TMP/no-exec" "$TMP/exec-fixture"
 printf 'unavailable\n' > "$TMP/no-exec/bash"
 {
  echo 'real=$1'
  sed -n '/^rerecord_owner=/p; /^rerecord() /p' "$harness"
  echo 'rerecord'
 } > "$TMP/harness-exec.sh"
 # Supply perl while leaving bash unexecutable in the helper PATH.
 ln -s "$PERL" "$TMP/no-exec/perl"
 ln -s /bin/sh "$TMP/no-exec/sh"
 exec_rc=0
 PATH="$TMP/no-exec" /bin/bash "$TMP/harness-exec.sh" "$TMP/exec-fixture" > "$TMP/exec-out" 2>&1 || exec_rc=$?
 harness_exec_failed() {
  [ "$exec_rc" != 0 ] &&
   grep -q '^exec: .* at -e line 1\.$' "$TMP/exec-out" &&
   ! grep -q 'rerecord must run in the parent shell' "$TMP/exec-out"
 }
 check harness_exec_failed
 echo 'PASS harness-exec-failure'
 # A completed helper must clear its pid even when wait reports failure.
 mkdir "$TMP/rerecord-immediate"
 printf 'exit 7\n' > "$TMP/rerecord-immediate/rerecord.sh"
 {
  echo 'set -eu; real=$1'
  sed -n '/^rerecord_owner=/p; /^rerecord() /p' "$harness"
  echo 's=0; DISPATCH_CONFORMANCE_BUDGET_SCALE=3 rerecord || s=$?; [ "$s" = 7 ]; [ -z "$rerecord_pid" ] || { echo "FAIL: harness stale rerecord pid"; exit 1; }'
 } > "$TMP/harness-stale.sh"
 check bash "$TMP/harness-stale.sh" "$TMP/rerecord-immediate"
 printf 'test "$DISPATCH_CONFORMANCE_BUDGET_SCALE" = 3 || exit 1\n: > "${0%%/*}/scale-seen"\n' > "$TMP/rerecord-immediate/rerecord.sh"
 {
  echo 'set -eu; real=$1'
  sed -n '/^rerecord_owner=/p; /^rerecord() /p' "$harness"
  sed -n '/^outer_scale_set=/,/^unset DISPATCH_CONFORMANCE_BUDGET_SCALE/p' "$harness"
  echo 'fail() { echo "FAIL: harness real scale call"; exit 1; }'
  sed -n '/^if \[ "$outer_scale_set" = x \]; then$/,/^fi$/p' "$harness"
  echo '[ "${DISPATCH_CONFORMANCE_BUDGET_SCALE+x}" != x ]'
 } > "$TMP/harness-scale.sh"
 # Exercise the actual restore block, including its child-only scale assignment.
check env DISPATCH_CONFORMANCE_BUDGET_SCALE=3 bash "$TMP/harness-scale.sh" "$TMP/rerecord-immediate"
check test -f "$TMP/rerecord-immediate/scale-seen"

fi
# Advisory lint only; the runtime guard in rerecord() is authoritative.
harness_single_rerecord_site() {
 python3 - "$harness" <<'PYTHON'
import re, sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
lines = [line for line in text.splitlines() if '"$real/rerecord.sh"' in line]
assert len(lines) == 1 and re.match(r'^rerecord\(\) \{.*\bbash "\$real/rerecord.sh"', lines[0]), 'rerecord must use its bash helper'
assert not re.search(r'\(\s*rerecord(?:\s|[;)])', text), 'rerecord must run in the parent shell'
# Inspect logical lines so continuations cannot hide shell operators.
text = re.sub(r'\\\n', '', text)
for line in text.splitlines():
    if re.match(r'^\s*(?:#|rerecord\(\))', line):
        continue
    if re.search(r'(?:^\s*|[;({|&`]\s*|\b(?:if|then|elif|else|do)\s+)'
                 r'(?:[A-Za-z_]\w*=[^\s;]*\s+)*rerecord(?=\s|[;)}|&`]|$)', line):
        assert not re.search(r'(?<!\|)\|(?!\|)|(?<![&>])&(?![&>])|`', line), 'rerecord must run directly in the parent shell'
PYTHON
}
check harness_single_rerecord_site
saved_harness=$harness
for bypass in subshell non-bash pipeline pipe-stderr if-pipeline input-pipeline brace-pipeline and-pipeline backtick background continued-pipeline; do
 harness="$TMP/harness-$bypass.sh"
 cat "$saved_harness" > "$harness"
 case "$bypass" in
 subshell) echo '(rerecord --only edit-ok)' >> "$harness" ;;
 non-bash) echo 'sh "$real/rerecord.sh" --only edit-ok' >> "$harness" ;;
 pipeline) echo 'rerecord --only edit-ok | cat' >> "$harness" ;;
 pipe-stderr) echo 'rerecord --only edit-ok |& cat' >> "$harness" ;;
 if-pipeline) echo 'if rerecord --only edit-ok | cat; then :; fi' >> "$harness" ;;
 input-pipeline) echo 'cat /dev/null | rerecord --only edit-ok' >> "$harness" ;;
 brace-pipeline) echo '{ rerecord --only edit-ok; } | cat' >> "$harness" ;;
 and-pipeline) echo 'true && rerecord --only edit-ok | cat' >> "$harness" ;;
 backtick) echo 'x=`rerecord --only edit-ok`' >> "$harness" ;;
 background) echo 'rerecord --only edit-ok &' >> "$harness" ;;
 continued-pipeline) printf '%s\n' 'rerecord --only edit-ok \' '| cat' >> "$harness" ;;
 esac
 if harness_single_rerecord_site > "$TMP/site-out" 2>&1; then
  echo "FAIL: harness single-call-site accepted $bypass"; exit 1
 fi
done
harness="$TMP/harness-redirections.sh"
cat "$saved_harness" > "$harness"
printf '%s\n' 'rerecord --only edit-ok 2>&1' 'rerecord --only edit-ok &>/dev/null' >> "$harness"
check harness_single_rerecord_site
harness=$saved_harness
echo 'PASS harness-single-call-site-controls'
# Drive the actual output tail and EXIT trap without the expensive body.
mkdir "$TMP/harness-leak"
{
 echo 'work=$1; exec 3>&1 4>&2'
 sed -n '/^trap .* EXIT$/p' "$harness"
 echo 'echo "FAIL: scenario budget exceeded: fixture" > "$work/suite-output"'
 sed -n '/^if grep -q '\''\^FAIL: scenario budget exceeded/,$p' "$harness"
} > "$TMP/harness-leak.sh"
leak_rc=0
bash "$TMP/harness-leak.sh" "$TMP/harness-leak" > "$TMP/harness-leak.out" 2>&1 || leak_rc=$?
check test "$leak_rc" = 1
harness_prefixed_budget_marker() { grep -qFx '  | FAIL: scenario budget exceeded: fixture' "$TMP/harness-leak.out"; }
check harness_prefixed_budget_marker
check grep -qx 'FAIL: budget marker leaked into suite output' "$TMP/harness-leak.out"
harness_no_raw_budget_marker() {
 ! grep -q '^FAIL: scenario budget exceeded' "$TMP/harness-leak.out"
}
check harness_no_raw_budget_marker
echo 'PASS harness-budget-marker-contained'

for scale in unset 3 60 abc 0 150; do
 fixture "retry-scale-$scale"
 suite test/test-conformance-scale.sh 'if [ ! -e "$TMPDIR/attempt-$DISPATCH_RETRY_CASE" ]; then
 touch "$TMPDIR/attempt-$DISPATCH_RETRY_CASE"; echo "FAIL: scenario budget exceeded: x"; exit 1
 else echo "scale=${DISPATCH_CONFORMANCE_BUDGET_SCALE:-missing}"; fi'
 export DISPATCH_RETRY_CASE=$scale
 unset DISPATCH_CONFORMANCE_BUDGET_SCALE
 [ "$scale" = unset ] || export DISPATCH_CONFORMANCE_BUDGET_SCALE=$scale
 run --timeout 30
 rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
 check test "$rc" = 0
 check grep -q '^FLAKY-UNDER-LOAD test-conformance-scale.sh (first: budget, retry passed)' "$TMP/out"
 check test -f "$rd/test__test-conformance-scale.sh.flaky"
 check test -f "$rd/test__test-conformance-scale.sh.first.log"
 check test "$(cat "$rd/test__test-conformance-scale.sh.first.rc")" = 1
 check test ! -e "$rd/test__test-conformance-scale.sh.first.why"
 check test ! -e "$rd/test__test-conformance-scale.sh.why"
 check test ! -e "$rd/test__test-conformance-scale.sh.termed"
 case "$scale" in unset|abc|0|150) expected=2 ;; 3) expected=6 ;; 60) expected=99 ;; esac
 check grep -qx "scale=$expected" "$rd/test__test-conformance-scale.sh.log"
done
unset DISPATCH_CONFORMANCE_BUDGET_SCALE DISPATCH_RETRY_CASE
fixture retry-twice
suite bin/test-a.sh 'trap "echo TERM-ran; exit 0" TERM; while :; do sleep .05 & wait $!; done'
start=$SECONDS
run --timeout 1
check test "$rc" = 1
check test "$((SECONDS - start))" -le 14
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check grep -q TERM-ran "$rd/bin__test-a.sh.log"
check grep -qFx "  | TERM-ran" "$TMP/out"
check test -f "$rd/bin__test-a.sh.first.log"
check test "$(cat "$rd/bin__test-a.sh.why")" = timeout
check grep -qFx "First attempt log: $rd/bin__test-a.sh.first.log" "$TMP/out"
fixture retry-ordinary
suite bin/test-a.sh 'echo assertion-failed; exit 7'
suite test/test-conformance-notice.sh 'echo "harness timeout: example exceeded 5s"; echo "retry example"; echo assertion-failed; exit 7'
run
check test "$rc" = 1
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test ! -e "$rd/bin__test-a.sh.first.log"
retry_harness_notice_negative() { [ ! -e "$rd/test__test-conformance-notice.sh.first.log" ]; }
check retry_harness_notice_negative
check test "$(grep -c '^RUN  test-conformance-notice.sh' "$TMP/out")" = 1
echo "PASS retry-harness-notice-negative"
fixture retry-bound
suite bin/test-z-pass.sh 'exit 0'
suite bin/test-z-fail.sh 'exit 7'
for name in a b c d e; do
 suite "bin/test-$name.sh" 'sleep 10'
done
run --timeout 1
check test "$rc" = 1
check test "$(grep -c '^RUN  test-' "$TMP/out")" = 11
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test "$(find "$rd" -name '*.first.log' | wc -l | tr -d ' ')" = 4
check test ! -e "$rd/bin__test-e.sh.first.log"
retry_limit_reported() { grep -qx 'RETRY SKIPPED test-e.sh (retry limit: 4 suites)' "$TMP/out"; }
check retry_limit_reported
check test "$(grep -c '^RETRY SKIPPED .* (retry limit: 4 suites)$' "$TMP/out")" = 1
check test "$(grep -c '^RETRY test-' "$TMP/out")" = 4
check test "$(cat "$rd/bin__test-e.sh.rc")" = 124
check test "$(cat "$rd/bin__test-e.sh.why")" = timeout

fixture retry-classifier
suite bin/test-a.sh 'echo "FAIL: scenario budget exceeded: fixture output"; exit 1'
run
check test "$rc" = 1
check test "$(grep -c '^RUN  test-a.sh' "$TMP/out")" = 1
fixture retry-conformance-marker
suite test/test-conformance-example.sh 'if [ ! -e "$TMPDIR/conformance-once" ]; then touch "$TMPDIR/conformance-once"; echo "FAIL: scenario budget exceeded: sample" >&2; exit 1; fi'
run
check test "$rc" = 0
check test "$(grep -c '^RUN  test-conformance-example.sh' "$TMP/out")" = 2
check grep -q '^FLAKY-UNDER-LOAD test-conformance-example.sh (first: budget, retry passed)' "$TMP/out"
fixture retry-conformance-bin-marker
suite bin/test-conformance-wrapper.sh 'if [ ! -e "$TMPDIR/conformance-bin-once" ]; then touch "$TMPDIR/conformance-bin-once"; echo "FAIL: scenario budget exceeded: sample" >&2; exit 1; fi'
run
check test "$rc" = 0
check test "$(grep -c '^RUN  test-conformance-wrapper.sh' "$TMP/out")" = 2
check grep -q '^FLAKY-UNDER-LOAD test-conformance-wrapper.sh (first: budget, retry passed)' "$TMP/out"
echo 'PASS retry-classifier'
fixture retry-budget
for name in a b; do
 suite "test/test-conformance-$name.sh" 'if [ "${DISPATCH_CONFORMANCE_BUDGET_SCALE:-1}" = 1 ]; then sleep 3; echo "FAIL: scenario budget exceeded: sample"; exit 1; fi; sleep 4'
done
RUN_TESTS_RETRY_BUDGET=6 run --timeout 30
retry_cumulative_budget() { [ "$(grep -c '^RETRY test-' "$TMP/out")" = 1 ]; }
check retry_cumulative_budget
check test "$rc" = 1
check test "$(grep -c '^RETRY SKIPPED ' "$TMP/out")" = 1
check grep -qE '^RETRY SKIPPED test-conformance-b.sh \(retry budget: [0-9]+s left, needs [0-9]+s\)$' "$TMP/out"
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test "$(find "$rd" -name '*.first.log' | wc -l | tr -d ' ')" = 1
check test -f "$rd/test__test-conformance-a.sh.first.secs"
check grep -q 'first: budget, retry passed' "$TMP/out"
check grep -Fq '"$retry_budget" "$admission_secs"' "$SOURCE"
echo 'PASS retry-cumulative-budget'
fixture retry-anchor
suite test/test-conformance-anchor.sh 'echo "note: FAIL: scenario budget exceeded"; exit 7'
run
retry_marker_anchor() { [ "$(grep -c '^RUN  test-conformance-anchor.sh' "$TMP/out")" = 1 ]; }
check retry_marker_anchor
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test ! -e "$rd/test__test-conformance-anchor.sh.first.log"
echo 'PASS retry-marker-anchor'
check grep -Fq 'FAIL: scenario budget exceeded' "$TEST_BIN/../test/conformance/run.sh"
check grep -Fq "grep -q '^FAIL: scenario budget exceeded'" "$SOURCE"
check grep -Fq 'echo "FAIL: scenario budget exceeded: $id" >&2' "$TEST_BIN/../test/conformance/run.sh"
for value in 0 -1 abc; do
 RUN_TESTS_RETRY_BUDGET=$value run
 check test "$rc" = 2
done
fixture retry-no-result
suite test/test-conformance-no-result.sh 'echo "FAIL: scenario budget exceeded"; exit 1'
for drop in test__test-conformance-no-result.sh junk:test__test-conformance-no-result.sh; do
 RUN_TESTS__TEST_DROP_RC=$drop run
 check test "$rc" = 1
 check test "$(grep -c '^RUN  test-' "$TMP/out")" = 1
 rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
 check test ! -e "$rd/test__test-conformance-no-result.sh.first.log"
done
fixture retry-leaked
suite bin/test-a.sh 'sleep 20 & exit 0'
run
check test "$rc" = 1
check test "$(grep -c '^RUN  test-' "$TMP/out")" = 1
if [ -n "$PERL" ]; then
 fixture retry-disposition
 # Native timeout may reset ignored signals; pin the portable launch path.
 mkdir "$TMP/disposition-path"
 for tool in "$shim"/*; do
  case "${tool##*/}" in timeout|gtimeout) continue ;; esac
  ln -s "$tool" "$TMP/disposition-path/${tool##*/}"
 done
 export RUN_TESTS_TEST_PERL=$PERL
 cat > "$TMP/disposition-probe" <<'PL'
print defined($SIG{INT}) ? $SIG{INT} : "DEFAULT", "\n";
PL
 suite test/test-conformance-disposition.sh '"$RUN_TESTS_TEST_PERL" "$TMPDIR/disposition-probe" >> "$TMPDIR/disposition"; if [ ! -e "$TMPDIR/disposition-once" ]; then touch "$TMPDIR/disposition-once"; echo "FAIL: scenario budget exceeded: sample"; exit 1; fi'
 PATH="$TMP/disposition-path" run --timeout 30
 check test "$rc" = 0
 check test "$(cat "$TMP/disposition")" = "$(printf 'DEFAULT\nDEFAULT')"
 unset RUN_TESTS_TEST_PERL
 echo 'PASS retry-disposition'
 for reason in timeout killed budget; do
 rm -f "$TMP/interrupt-once" "$TMP/retry-ready"
 fixture "retry-interrupt-$reason"
 suite test/test-conformance-interrupt.sh 'if [ ! -e "$TMPDIR/interrupt-once" ]; then touch "$TMPDIR/interrupt-once"; echo "FAIL: scenario budget exceeded: sample"; exit 1; fi; touch "$TMPDIR/retry-ready"; sleep 60'
 # For timeout/killed, the shim injects the first result immediately.
 mkdir "$TMP/interrupt-$reason"
 cat > "$TMP/interrupt-$reason/timeout" <<'SH'
#!/usr/bin/env bash
if [ ! -e "$TMPDIR/interrupt-once" ] && [ "$INTERRUPT_REASON" != budget ]; then
 touch "$TMPDIR/interrupt-once"
 for dir in "$TMPDIR"/run-tests.*; do
  [ -d "$dir" ] || continue
  printf '%s\n' "$INTERRUPT_REASON" > "$dir/test__test-conformance-interrupt.sh.why"
 done
 if [ "$INTERRUPT_REASON" = killed ]; then exit 137; else exit 124; fi
fi
shift 3
exec "$@"
SH
 chmod +x "$TMP/interrupt-$reason/timeout"
 export INTERRUPT_REASON=$reason
 PATH="$TMP/interrupt-$reason:$PATH" start_bg bash "$ROOT/bin/run-tests.sh" --timeout 30
 await_file "$TMP/retry-ready"
 kill -INT "$bgpid"
 wait_bounded "$bgpid" 20
 check test "$rc" = 130
 case "$reason" in timeout) label=TIMEOUT ;; killed) label=KILLED ;; budget) label=FAIL ;; esac
 check grep -qFx "$label test-conformance-interrupt.sh (retry interrupted)" "$TMP/out"
 check grep -qFx 'Summary: 0 passed, 1 failed, 1 total' "$TMP/out"
 check grep -qFx 'INTERRUPTED: 1 finished, 0 not run' "$TMP/out"
 done
 unset INTERRUPT_REASON
 echo 'PASS retry-interrupt'
fi
# A timeout shim records the passed budget and deterministically injects a kill.
fixture retry-killed
suite bin/test-a.sh 'exit 0'
mkdir "$TMP/retry-timer"
cat > "$TMP/retry-timer/timeout" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$3" >> "$TMPDIR/limits"
if [ ! -e "$TMPDIR/killed-once" ]; then
 touch "$TMPDIR/killed-once"
 case "$5" in
 *test-dispatch-worker-codex-clone.sh)
  # Inject killed metadata to exercise the 900s floor without a 900s wait.
  for dir in "$TMPDIR"/run-tests.*; do
   [ -f "$dir/bin__test-dispatch-worker-codex-clone.sh.log" ] || continue
   [ ! -f "$dir/bin__test-dispatch-worker-codex-clone.sh.rc" ] || continue
   echo killed > "$dir/bin__test-dispatch-worker-codex-clone.sh.why"
  done ;;
 *) if [ "${RETRY_TIMEOUT_STUB:-0}" = 1 ]; then trap "sleep 1.5; exit 124" TERM; sleep 3; exit 124; fi
    trap "exit 137" TERM; sleep "$3" ;;
 esac
 exit 137
fi
# Passing retries deliberately have no timer: the small limits below test
# budget forwarding and admission, independent of scheduling delays.
shift 3
exec "$@"
SH
chmod +x "$TMP/retry-timer/timeout"
PATH="$TMP/retry-timer:$PATH" run --timeout 1
check test "$rc" = 0
check grep -q 'first: killed, retry passed' "$TMP/out"
check test "$(cat "$TMP/limits")" = "$(printf '1\n1')"
fixture retry-timeout-admission
suite bin/test-a.sh 'exit 0'
rm "$TMP/killed-once"
RUN_TESTS_RETRY_BUDGET=2 RETRY_TIMEOUT_STUB=1 PATH="$TMP/retry-timer:$PATH" run --timeout 2
check test "$rc" = 0
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test "$(cat "$rd/bin__test-a.sh.first.secs")" -ge 3
check grep -q '^RETRY test-a.sh (first: timeout)$' "$TMP/out"
echo 'PASS retry-timeout-admission'
# The suite floor applies to the first attempt; retry must obey remaining budget.
fixture retry-floor
suite bin/test-dispatch-worker-codex-clone.sh 'exit 0'
rm "$TMP/killed-once"
: > "$TMP/limits"
RUN_TESTS_RETRY_BUDGET=5 PATH="$TMP/retry-timer:$PATH" run --timeout 1
check test "$rc" = 0
check test "$(cat "$TMP/limits")" = "$(printf '900\n5')"
check grep -q '^RETRY test-dispatch-worker-codex-clone.sh (first: killed, capped at 5s)$' "$TMP/out"
: > "$TMP/limits"
RUN_TESTS_TIMEOUT=1200 PATH="$TMP/retry-timer:$PATH" run
check test "$rc" = 0
check test "$(cat "$TMP/limits")" = 1200
unset RUN_TESTS_KEEP_LOGS
fi
if group changed; then
ROOT=$(make_repo)
printf '\n' >> "$ROOT/bin/test-b.sh"
run --changed
changed_selected test-b.sh
for scenario in committed pushed untracked outside lib tools rename union self explicitdiff entry runtime unmentioned empty nobase nogit deleted parsing exclusive explicit; do
 ROOT=$(make_repo)
 case "$scenario" in
 committed|pushed)
  echo edit >> "$ROOT/docs/a.md"
  git -C "$ROOT/.." add .
  git -C "$ROOT/.." -c user.name=Fixture -c user.email=fixture@example.com commit -qm edit
  if [ "$scenario" = pushed ]; then git -C "$ROOT/.." push -qu origin feat; fi ;;
 untracked) echo new > "$ROOT/docs/new.md" ;;
 outside) echo edit >> "$ROOT/../other/x.md" ;;
 lib) echo edit >> "$ROOT/bin/lib/h.sh" ;;
 tools) mkdir -p "$ROOT/tools"; echo code > "$ROOT/tools/tool.sh" ;;
 rename) git -C "$ROOT/.." mv agent-dispatch/bin/lib/h.sh agent-dispatch/docs/h.sh
  git -C "$ROOT/.." -c user.name=Fixture -c user.email=fixture@example.com commit -qm rename ;;
 self) suite test/extra.sh 'exit 0' ;;
 union) echo edit >> "$ROOT/docs/a.md"; echo edit >> "$ROOT/../other/x.md" ;;
 explicitdiff)
  echo edit >> "$ROOT/docs/a.md"; git -C "$ROOT/.." add .
  git -C "$ROOT/.." -c user.name=Fixture -c user.email=fixture@example.com commit -qm first
  explicit_base=$(git -C "$ROOT/.." rev-parse HEAD)
  echo edit >> "$ROOT/../other/x.md"; git -C "$ROOT/.." add .
  git -C "$ROOT/.." -c user.name=Fixture -c user.email=fixture@example.com commit -qm second
  run --changed; check test "$rc" = 4; check test "$(grep -c '^RUN  ' "$TMP/out")" = 2 ;;
 entry) echo edit >> "$ROOT/bin/tool.sh" ;;
 runtime) echo edit >> "$ROOT/docs/pre.md" ;;
 unmentioned) echo edit >> "$ROOT/README.md" ;;
 nobase) git -C "$ROOT/.." symbolic-ref --delete refs/remotes/origin/HEAD ;;
 nogit) mkdir "$TMP/no-git"; cp -R "$ROOT" "$TMP/no-git/agent-dispatch"; ROOT="$TMP/no-git/agent-dispatch" ;;
 deleted) rm "$ROOT/bin/test-c.sh" ;;
 parsing|exclusive|explicit) echo edit >> "$ROOT/docs/a.md" ;;
 esac
 case "$scenario" in
 explicitdiff) run --changed "$explicit_base" ;;
 parsing) run --changed -j 2 ;;
 exclusive) run --only test-a.sh --changed ;;
 explicit) run --changed origin/main ;;
 nogit) export GIT_CEILING_DIRECTORIES="$TMP"; run --changed; unset GIT_CEILING_DIRECTORIES ;;
 *) run --changed ;;
 esac
 case "$scenario" in
 committed|pushed|untracked|parsing|explicit) changed_selected test-a.sh ;;
 outside|explicitdiff) changed_selected test-b.sh ;;
 self) changed_selected extra.sh ;;
 union) check test "$rc" = 4; check test "$(grep -c '^RUN  ' "$TMP/out")" = 2 ;;
 lib|entry|tools|rename) changed_full 'code change' ;;
 runtime) changed_full 'runtime input of bin/' ;;
 empty) changed_full 'no changed files' ;;
 nobase) changed_full 'no base available' ;;
 nogit) changed_full 'git repository unavailable'
  export GIT_CEILING_DIRECTORIES="$TMP"
  run --changed nonexistent-ref
  unset GIT_CEILING_DIRECTORIES
  check test "$rc" = 2
  check grep -qFx 'run-tests.sh: not a git checkout' "$TMP/out" ;;
 deleted) changed_full 'suite deleted' 2 ;;
 unmentioned) changed_full 'changed file has no matching suite' ;;
 exclusive) check test "$rc" = 2 ;;
 esac
done
fi
if group only; then
fixture only
suite bin/test-a.sh 'exit 0'; suite bin/test-b.sh 'exit 7'; suite test/stray_commit.sh 'exit 0'
run --only test-a.sh
output_order
check test "$rc" = 4
check test "$(grep -c '^RUN  ' "$TMP/out")" = 1
check grep -qFx 'RUN  test-a.sh' "$TMP/out"
check test "$(tail -1 "$TMP/out")" = 'PARTIAL RUN: 1 of 3 suites — NOT the gate'
check test "$(grep -c '^GATE PASS' "$TMP/out")" = 0
rd=$(sed -n 's/^Run dir: //p' "$TMP/out"); check test ! -e "$rd"
run --only only/bin/test-a.sh --only test/stray_commit.sh
check test "$rc" = 4
check test "$(grep -c '^RUN  ' "$TMP/out")" = 2
check grep -qFx 'RUN  stray_commit.sh' "$TMP/out"
run --only nope.sh
check test "$rc" = 2; check grep -q 'no suite matches' "$TMP/out"
run --only test-a
check test "$rc" = 2; check grep -q 'no suite matches' "$TMP/out"
run --only test-b.sh
check test "$rc" = 1
check grep -qFx 'PARTIAL RUN: 1 of 3 suites — NOT the gate' "$TMP/out"
fixture ambiguous
suite bin/test-x.sh 'exit 0'; suite test/test-x.sh 'exit 0'
run --only test-x.sh
check test "$rc" = 2; check grep -q ambiguous "$TMP/out"
run --only test/test-x.sh
check test "$rc" = 4
check test "$(grep -c '^RUN  ' "$TMP/out")" = 1
if command -v shellcheck >/dev/null 2>&1; then
 fixture only-lint
 suite bin/test-a.sh 'exit 0'; suite bin/tool.sh 'unused_var=1'; chmod +x "$ROOT/bin/tool.sh"
 run --only test-a.sh
 check test "$rc" = 4
 check test "$(grep -c shellcheck "$TMP/out")" = 0
fi
fi
if group shard; then
# Prove list mode executes nothing before any preview over the real tree.
fixture weighted
for name in a b c d e; do suite "bin/test-$name.sh" 'exit 99'; done
list_run() {
 rc=0
 bash "$ROOT/bin/run-tests.sh" --list "$@" > "$TMP/list-out" 2> "$TMP/list-err" || rc=$?
 check test "$rc" = 0
 rd=$(sed -n 's/^Run dir: //p' "$TMP/list-err")
 check test -n "$rd"
 check test ! -e "$rd"
}
list_run --only test-a.sh
printf 'bin/test-a.sh\n' > "$TMP/weighted-expected"
check cmp "$TMP/weighted-expected" "$TMP/list-out"
# Four valid rows: even median 6.5; stale, duplicate and invalid rows cannot shift it.
printf 'bin/test-a.sh\t8\nbin/test-b.sh\t7\nbin/test-c.sh\t6\nbin/test-d.sh\t5\n' > "$ROOT/test/suite-durations.tsv"
for variant in clean invalid stale duplicate; do
 case "$variant" in
 invalid) printf '# comment\nbin/test-e.sh\t0\textra\nbin/test-e.sh\t0.5\n' >> "$ROOT/test/suite-durations.tsv" ;;
 stale) printf 'bin/test-gone.sh\t1\n' >> "$ROOT/test/suite-durations.tsv" ;;
 duplicate)
  cp "$ROOT/test/suite-durations.tsv" "$TMP/table-before-duplicate"
  { printf 'bin/test-a.sh\t0\n'; cat "$TMP/table-before-duplicate"; } > "$ROOT/test/suite-durations.tsv" ;;
 esac
 for i in 1 2; do
  list_run --shard "$i/2"
  grep -qFx 'SHARD NOTE: bin/test-e.sh has no recorded duration; using 6.5s' "$TMP/list-err" || { echo "FAIL: $variant median must remain 6.5s"; cat "$TMP/list-err"; exit 1; }
  if [ "$i" = 1 ]; then
   printf 'bin/test-a.sh\nbin/test-c.sh\n' > "$TMP/weighted-expected"
  else
   printf 'bin/test-b.sh\nbin/test-d.sh\nbin/test-e.sh\n' > "$TMP/weighted-expected"
  fi
  check cmp "$TMP/weighted-expected" "$TMP/list-out"
 done
done
# Real discovery: complete, disjoint, deterministic partitions, raw stdout only.
real_list() {
 if ! bash "$SOURCE" --list "$@" 2> "$TMP/real-err"; then
  cat "$TMP/real-err" >&2
  echo "FAIL: --list $*" >&2
  exit 1
 fi
}
real_list > "$TMP/real-full"
check awk -F '\t' '
 FILENAME == ARGV[1] { discovered[$0]=1; next }
 /^#/ || NF == 0 { next }
 NF != 2 || $2 !~ /^[0-9]+$/ { print "invalid duration row: " $0; bad=1; next }
 { if (!($1 in discovered) || seen[$1]++) { print "stale or duplicate duration: " $1; bad=1 } }
 END { for (path in discovered) if (!seen[path]) { print "missing duration: " path; bad=1 }; exit bad }
' "$TMP/real-full" "$TEST_BIN/../test/suite-durations.tsv"
for n in 2 3 4 9; do
 : > "$TMP/real-union"
 for ((i=1; i<=n; i++)); do
  real_list --shard "$i/$n" > "$TMP/real-first"
  real_list --shard "$i/$n" > "$TMP/real-second"
  check cmp "$TMP/real-first" "$TMP/real-second"
  cat "$TMP/real-first" >> "$TMP/real-union"
 done
 sort "$TMP/real-full" > "$TMP/real-expected"
 sort "$TMP/real-union" > "$TMP/real-actual"
 check cmp "$TMP/real-expected" "$TMP/real-actual"
done
# Empty and missing tables default to one second and still place every suite.
: > "$ROOT/test/suite-durations.tsv"
run --list --shard 1/2
check grep -qFx 'SHARD NOTE: bin/test-a.sh has no recorded duration; using 1s' "$TMP/out"
rm "$ROOT/test/suite-durations.tsv"
run --list --shard 1/2
check test "$rc" = 0
check grep -qFx 'SHARD NOTE: bin/test-e.sh has no recorded duration; using 1s' "$TMP/out"
fixture shards
for name in a b c d e f; do suite "bin/test-$name.sh" 'exit 0'; done
suite test/aaa.sh 'exit 0'
# Equal weights retain the hand-computed path-order round robin for this fixture.
for name in a b c d e f; do printf 'bin/test-%s.sh\t1\n' "$name"; done > "$ROOT/test/suite-durations.tsv"
printf 'test/aaa.sh\t1\n' >> "$ROOT/test/suite-durations.tsv"
export RUN_TESTS_KEEP_LOGS=1
: > "$TMP/shard-union"
for i in 1 2 3; do
 run --shard "$i/3"
 check test "$rc" = 0
 check grep -q "^Shard $i/3: " "$TMP/out"
 check grep -q "^SHARD PASS $i/3: " "$TMP/out"
 check test "$(grep -c '^GATE ' "$TMP/out")" = 0
 check grep -qFx 'SHARD RUN: one of 3 shards; all 3 together make the gate' "$TMP/out"
 rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
 tr '\0' '\n' < "$rd/discovered" > "$TMP/discovered-$i"
 check test "$(wc -l < "$TMP/discovered-$i" | tr -d ' ')" = 7
 if [ "$i" -gt 1 ]; then
  check cmp "$TMP/discovered-1" "$TMP/discovered-$i"
  check grep -qFx "shellcheck not run (shard $i/3)" "$TMP/out"
  check test "$(grep -c '^RUN  shellcheck' "$TMP/out")" = 0
 elif command -v shellcheck >/dev/null 2>&1; then
  check grep -qFx 'RUN  shellcheck --severity=warning' "$TMP/out"
 fi
 # ordered is the runner's execution list; suites remains the discovery input.
 tr '\0' '\n' < "$rd/ordered" >> "$TMP/shard-union"
 sort "$TMP/discovered-$i" | awk -v i="$i" '((NR-1)%3)+1 == i' | sort -t / -k2,2 > "$TMP/expected-shard"
 tr '\0' '\n' < "$rd/ordered" > "$TMP/actual-shard"
 check cmp "$TMP/expected-shard" "$TMP/actual-shard"
 sed 's|.*/||' "$TMP/expected-shard" | sort > "$TMP/expected-runs"
 sed -n 's/^RUN  //p' "$TMP/out" | sed '/^shellcheck /d' | sort > "$TMP/actual-runs"
 check cmp "$TMP/expected-runs" "$TMP/actual-runs"
done
sort "$TMP/shard-union" > "$TMP/shard-sorted"
sort "$TMP/discovered-1" > "$TMP/discovered-sorted"
check cmp "$TMP/discovered-sorted" "$TMP/shard-sorted"
check test "$(sort "$TMP/shard-union" | uniq -d | wc -l | tr -d ' ')" = 0
suite bin/test-a.sh 'exit 7'
run --shard=1/3
check test "$rc" = 1
check grep -qFx 'SHARD FAIL 1/3: 1 of 3 suites failed' "$TMP/out"
run --shard 2/3
check test "$rc" = 0
check grep -q '^SHARD PASS 2/3:' "$TMP/out"
unset RUN_TESTS_KEEP_LOGS
for value in 0/3 4/3 1/1 1/10 01/3 a/3 +1/3 1/03 1/-3; do
 run --shard "$value"
 check test "$rc" = 2
 check grep -q '^run-tests.sh: ' "$TMP/out"
 check grep -q '^usage: ' "$TMP/out"
done
for args in '--shard' '--shard=' '--shard 1/3 --only x' '--shard 1/3 --changed'; do
 # Intentional splitting of argument tuples.
 # shellcheck disable=SC2086
 run $args
 check test "$rc" = 2
done
fi
if group basics; then
fixture tmpdir-warning
suite bin/test-a.sh 'exit 0'
mkdir -p "$TMP/fake-home/temp" "$TMP/outside-home" "$TMP/fake-passwd-home/temp" "$TMP/passwd-shim" "$TMP/fake-home-sibling"
# Keep the passwd root deterministic, independent of the host account layout.
printf '#!/usr/bin/env bash\nprintf "%%s" %q\n' "$TMP/fake-passwd-home" > "$TMP/passwd-shim/perl"
chmod +x "$TMP/passwd-shim/perl"
ln -s "$TMP/fake-home/temp" "$TMP/home-link"
# System roots stay untested; no test-only seam for their locations.
ln -s "$TMP/fake-home" "$TMP/home-root-link"
for warning_case in home passwd symlink symlink-home outside sibling; do
 warning_home="$TMP/fake-home"
 case "$warning_case" in
 symlink-home) warning_home="$TMP/home-root-link"; warning_tmp="$TMP/fake-home/temp"; warning_root="$TMP/fake-home" ;;
 home) warning_tmp="$TMP/fake-home/temp"; warning_root="$TMP/fake-home" ;;
 passwd) warning_tmp="$TMP/fake-passwd-home/temp"; warning_root="$TMP/fake-passwd-home" ;;
 symlink) warning_tmp="$TMP/home-link"; warning_root="$TMP/fake-home" ;;
 outside) warning_tmp="$TMP/outside-home"; warning_root= ;;
 sibling) warning_tmp="$TMP/fake-home-sibling"; warning_root= ;;
 esac
 PATH="$TMP/passwd-shim:$PATH" HOME="$warning_home" TMPDIR="$warning_tmp" run
 check test "$rc" = 0
 check grep -q '^GATE PASS' "$TMP/out"
 if [ -n "$warning_root" ]; then
  warning_physical=$(cd -P "$warning_tmp" && pwd -P)
  tmpdir_warning_reported() { grep -Fq "run-tests.sh: WARNING: TMPDIR $warning_physical is under $warning_root;" "$TMP/out"; }
  check tmpdir_warning_reported
  check grep -Fq 'Use a TMPDIR outside HOME, the passwd home, /private/tmp, /private/var/tmp and /Volumes, such as getconf DARWIN_USER_TEMP_DIR on macOS.' "$TMP/out"
 else
  tmpdir_warning_absent() {
   ! grep -Fq " is under $TMP/fake-home;" "$TMP/out" && ! grep -Fq " is under $TMP/fake-passwd-home;" "$TMP/out"
  }
  check tmpdir_warning_absent
 fi
done

full default
failures default
# Observe the effective concurrency passed to xargs without timing assertions.
fixture default-jobs
suite bin/test-a.sh 'exit 0'
jobs_shim="$TMP/jobs-shim"
mkdir -p "$jobs_shim"
export RUN_TESTS_TEST_REAL_XARGS
RUN_TESTS_TEST_REAL_XARGS=$(command -v xargs)
cat > "$jobs_shim/xargs" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$TMPDIR/xargs-args"
exec "$RUN_TESTS_TEST_REAL_XARGS" "$@"
SH
for core_source in nproc getconf sysctl; do
 cat > "$jobs_shim/$core_source" <<'SH'
#!/usr/bin/env bash
[ "$RUN_TESTS_TEST_CORE_SOURCE" = "${0##*/}" ] || exit 1
printf '%s\n' "$RUN_TESTS_TEST_CORES"
SH
done
chmod +x "$jobs_shim/"*
# Alternate expected values so stale xargs arguments cannot satisfy the next case.
for core_case in nproc:4:4 getconf:11:11 sysctl:12:12 none:0:2 nproc:13:12 getconf:4:4 sysctl:32:12; do
 IFS=: read -r core_source cores expected_jobs <<< "$core_case"
 PATH="$jobs_shim:$PATH" RUN_TESTS_TEST_CORE_SOURCE="$core_source" RUN_TESTS_TEST_CORES="$cores" run
 check test "$rc" = 0
 check test "$(sed -n '/^-P$/{n;p;}' "$TMP/xargs-args")" = "$expected_jobs"
done
unset RUN_TESTS_TEST_REAL_XARGS
fixture exit255
suite bin/test-0.sh 'exit 255'; suite bin/test-1.sh 'touch "$TMPDIR/one"'; suite bin/test-2.sh 'touch "$TMPDIR/two"'
run -j 1
check test "$rc" = 1; check test -e "$TMP/one"; check test -e "$TMP/two"
check grep -q 'FAIL test-0.sh (exit 255,' "$TMP/out"
fixture missing
suite bin/test-b.sh 'exit 0'
export RUN_TESTS__TEST_DROP_RC=bin__test-b.sh
run
unset RUN_TESTS__TEST_DROP_RC
check test "$rc" = 1; check grep -qFx 'FAIL test-b.sh (no result)' "$TMP/out"
export RUN_TESTS__TEST_DROP_RC=junk:bin__test-b.sh
run
unset RUN_TESTS__TEST_DROP_RC
check test "$rc" = 1; check grep -qFx 'FAIL test-b.sh (no result)' "$TMP/out"
for args in '-j 0' '-j x' '--timeout 0' '--bogus' '-j' '--timeout' '--only'; do
 before_dirs=$(find "$TMP" -maxdepth 1 -name 'run-tests.*' -type d | wc -l | tr -d ' ')
 # Intentional word splitting for the argument pairs above.
 # shellcheck disable=SC2086
 rc=0; bash "$ROOT/bin/run-tests.sh" $args > "$TMP/usage-stdout" 2> "$TMP/out" || rc=$?
 check test ! -s "$TMP/usage-stdout"
 check test "$rc" = 2
 check test "$(find "$TMP" -maxdepth 1 -name 'run-tests.*' -type d | wc -l | tr -d ' ')" = "$before_dirs"
 check grep -q '^run-tests.sh: ' "$TMP/out"
 check grep -q '^usage: ' "$TMP/out"
 check test "$(grep -c '^Run dir:' "$TMP/out")" = 0
done
run -h; check test "$rc" = 0; check grep -q '^usage: ' "$TMP/out"
export RUN_TESTS_JOBS=-1
run; check test "$rc" = 2
export RUN_TESTS_JOBS=x
run -j 2; check test "$rc" = 0
unset RUN_TESTS_JOBS
fixture no-log
suite bin/test-a.sh 'rm "$TMPDIR"/run-tests.*/bin__test-a.sh.log; exit 7'
run
check test "$rc" = 1
check test "$(grep -c '^Log tail:' "$TMP/out")" = 0
check test "$(grep -c '^tail: ' "$TMP/out")" = 0
fixture sorted
suite bin/test-z.sh 'exit 0'; suite test/a.sh 'exit 0'
run
check test "$rc" = 0
check test "$(grep '^PASS ' "$TMP/out" | head -1 | sed 's/ ([0-9]*s)$//')" = 'PASS a.sh'
run --only bin/test-z.sh,test/a.sh
check test "$rc" = 4
check test "$(grep '^PASS ' "$TMP/out" | head -1 | sed 's/ ([0-9]*s)$//')" = 'PASS a.sh'
fixture serial
for name in a b c; do
 suite "bin/test-$name.sh" '[ -e "$TMPDIR/lock" ] && exit 9; touch "$TMPDIR/lock"; sleep 1; rm "$TMPDIR/lock"'
done
printf '%s\n' 'exit 7' >> "$ROOT/bin/test-b.sh"
printf '%s\n' 'touch "$TMPDIR/serial-c"' >> "$ROOT/bin/test-c.sh"
run -j 1
check test "$rc" = 1; check test -e "$TMP/serial-c"
check test "$(grep -c 'exit 9,' "$TMP/out")" = 0
rd=$(sed -n 's/^Run dir: //p' "$TMP/out")
check test -d "$rd"
case "$rd" in "$ROOT"/*) exit 1;; esac
fixture cleanup
suite bin/test-a.sh 'exit 0'
run; rd=$(sed -n 's/^Run dir: //p' "$TMP/out"); check test ! -e "$rd"
export RUN_TESTS_KEEP_LOGS=1
run; rd=$(sed -n 's/^Run dir: //p' "$TMP/out"); check test -d "$rd"
check test "$(find "$rd" -name '*.pid' | wc -l | tr -d ' ')" = 0
unset RUN_TESTS_KEEP_LOGS
zero default
if command -v shellcheck >/dev/null 2>&1; then
 fixture lint; suite bin/test-a.sh 'exit 0'; suite bin/tool.sh 'unused_var=1'; chmod +x "$ROOT/bin/tool.sh"
 run; check test "$rc" = 1; check test "$(grep -c '^GATE PASS' "$TMP/out")" = 0
else echo 'SKIP shellcheck failure'; fi
fi
if [ -n "${RUN_TESTS__TEST_GROUP:-}" ]; then echo "SKIP runner-basics: only group $RUN_TESTS__TEST_GROUP ran"; fi
echo 'PASS runner basics tests'

# Test-source lint belongs with the runner's existing lint regression checks.
negation_guard="$TEST_BIN/lib/test-negated-assertions.py"
cat > "$TMP/dead-negation.sh" <<'CONTROL'
#!/usr/bin/env bash
set -e
cat <<< "input"
echo if
! cmd
echo reached
true; ! cmd; echo reached
case x in x) ! cmd ;; esac
! cmd | other
echo reached
{ ! cmd
}
echo reached
echo ${arr[@]+"${arr[@]}"}
! cmd
echo "reached"
echo $#; ! cmd; echo reached
CONTROL
if python3 "$negation_guard" "$TMP/dead-negation.sh" > "$TMP/negation.out"; then
 echo 'FAIL negation guard accepted a dead assertion'; exit 1
fi
check grep -q 'dead-negation.sh:5:' "$TMP/negation.out"
check test "$(wc -l < "$TMP/negation.out" | tr -d ' ')" = 7
cat > "$TMP/checked-negation.sh" <<'CONTROL'
#!/usr/bin/env bash
set -e
! cmd || fail
if ! cmd; then :; fi
while ! cmd; do break; done
! cmd && fail
case x in x) ! cmd ;; esac || fail
CONTROL
check python3 "$negation_guard" "$TMP/checked-negation.sh"
negation_targets=("$TEST_BIN"/test-*.sh "$TEST_BIN"/lib/*test*.sh)
while IFS= read -r target; do negation_targets+=("$target"); done < <(find "${TEST_BIN%/bin}/test" -type f -name '*.sh')
check python3 "$negation_guard" "${negation_targets[@]}"
echo 'PASS test negated assertion lint and controls'
