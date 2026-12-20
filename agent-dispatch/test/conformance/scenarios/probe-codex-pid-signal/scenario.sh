#!/usr/bin/env bash
set -euo pipefail
export CODING_DISPATCH_PASS_ENV="PROBE_PID_FILE PROBE_DIR_FILE"
fail() { echo "FAIL: $*"; exit 1; }
cleanup() {
  [ -z "${pid:-}" ] || { kill -TERM "$pid" 2>/dev/null || :; }
  for recorded in "$SCN_TMP"/*-pid; do
    [ ! -s "$recorded" ] || { kill -TERM "$(cat "$recorded")" 2>/dev/null || :; }
  done
}
trap cleanup EXIT
mkdir "$SCN_TMP/tools"
export PROBE_PID_FILE="$SCN_TMP/stub-pid" PROBE_DIR_FILE="$SCN_TMP/stub-dir"
cat > "$SCN_TMP/tools/codex" <<'SH'
#!/usr/bin/env bash
case "$1" in
  --version) echo 'codex stub'; exit 0 ;;
  login) echo 'Logged in'; exit 0 ;;
esac
/bin/sleep 30 &
sleeper=$!
trap 'trap "" TERM INT HUP; kill "$sleeper" 2>/dev/null || :; wait "$sleeper" 2>/dev/null || :; /bin/sleep 1; exit 143' TERM INT HUP
echo "$4" > "$PROBE_DIR_FILE"
echo $$ > "$PROBE_PID_FILE"
wait "$sleeper"
SH
chmod +x "$SCN_TMP/tools/codex"
# Coupled to the literal child=$! statement in codex-exec-probe.sh.
# Wait for the armed stub so both the fallback and synchronous reap are observable.
rm -f "$PROBE_PID_FILE" "$PROBE_DIR_FILE"
cat > "$SCN_TMP/child-signal-env" <<'SH'
set -T
trap 'if [ "$BASH_COMMAND" = '\''child=$!'\'' ]; then
  echo "$!" > "$SCN_TMP/child-job-pid"
  touch "$SCN_TMP/child-trigger"
  deadline=$((SECONDS + 5))
  while [ ! -s "$PROBE_PID_FILE" ] && [ "$SECONDS" -lt "$deadline" ]; do /bin/sleep 0.1; done
  /bin/sh -c '\''kill -TERM $PPID'\''
fi' DEBUG
SH
BASH_ENV="$SCN_TMP/child-signal-env" PATH="$SCN_TMP/tools:$PATH" CODEX_EXEC_PROBE_TIMEOUT=20s perl -e '$SIG{INT}="DEFAULT"; $SIG{HUP}=$SIG{TERM}="DEFAULT"; exec @ARGV' bash "$IMPL_BIN/coding-preflight.sh" codex </dev/null > "$SCN_TMP/out" 2> "$SCN_TMP/err" &
pid=$!
rc=0
wait "$pid" 2>/dev/null || rc=$?
[ -e "$SCN_TMP/child-trigger" ] || fail 'child: trigger did not fire at child=$! in codex-exec-probe.sh'
! kill -0 "$(cat "$SCN_TMP/child-job-pid")" 2>/dev/null || fail "child: timeout job still alive when preflight exited"
[ -s "$PROBE_PID_FILE" ] || fail "child: stub did not publish its PID before deadline"
! kill -0 "$(cat "$PROBE_PID_FILE")" 2>/dev/null || fail "child: stub still alive when preflight exited"
[ "$rc" = 1 ] || fail "child: expected 1, got $rc"
grep -q 'PREFLIGHT=error: codex exec probe terminated (rc=143)' "$SCN_TMP/out" || fail "child: missing probe termination reason"
[ ! -e "$(cat "$PROBE_DIR_FILE")" ] || fail "child: probe directory survived cleanup"
for output in "${TMPDIR:-/tmp}"/codex-probe-out.* "$XDG_CACHE_HOME"/agent-dispatch/codex-probe.*; do
  [ ! -e "$output" ] || fail "child: probe artifact survived cleanup"
done
for signal in INT TERM HUP; do
  rm -f "$PROBE_PID_FILE" "$PROBE_DIR_FILE"
  PATH="$SCN_TMP/tools:$PATH" CODEX_EXEC_PROBE_TIMEOUT=20s perl -e '$SIG{INT}="DEFAULT"; $SIG{HUP}=$SIG{TERM}="DEFAULT"; exec @ARGV' bash "$IMPL_BIN/coding-preflight.sh" codex </dev/null > "$SCN_TMP/out" 2> "$SCN_TMP/err" &
  pid=$!
  deadline=$((SECONDS + 5))
  while [ ! -s "$PROBE_PID_FILE" ]; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$signal: stub did not publish its PID before deadline"
    /bin/sleep 0.1
  done
  stub=$(cat "$PROBE_PID_FILE")
  probe_dir=$(cat "$PROBE_DIR_FILE")
  [ -d "$probe_dir" ] || fail "$signal: recorded probe directory absent before signal: $probe_dir"
  kill -"$signal" "$pid"
  # Poll until exit (including a waitable zombie) before the bounded reap.
  deadline=$((SECONDS + 5))
  while kill -0 "$pid" 2>/dev/null; do
    state=$(ps -o stat= -p "$pid" 2>/dev/null || :)
    case "$state" in *Z*) break ;; esac
    [ "$SECONDS" -lt "$deadline" ] || fail "$signal: preflight survived cancellation deadline"
    /bin/sleep 0.1
  done
  rc=0
  wait "$pid" 2>/dev/null || rc=$?
  case "$signal" in INT) [ "$rc" = 130 ] || fail "INT: expected 130, got $rc" ;; TERM) [ "$rc" = 143 ] || fail "TERM: expected 143, got $rc" ;; HUP) [ "$rc" = 129 ] || fail "HUP: expected 129, got $rc" ;; esac
  if kill -0 "$pid" 2>/dev/null; then fail "$signal: preflight still exists after wait"; fi
  # Preflight must reap the child and clean up before it exits, not leave it to a race.
  [ ! -s "$SCN_TMP/err" ] || fail "$signal: preflight wrote to stderr: $(cat "$SCN_TMP/err")"
  ! kill -0 "$stub" 2>/dev/null || fail "$signal: child still alive when preflight exited"
  [ ! -e "$probe_dir" ] || fail "$signal: probe directory present when preflight exited"
  deadline=$((SECONDS + 5))
  while kill -0 "$stub" 2>/dev/null; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$signal: child survived PID cancellation deadline"
    /bin/sleep 0.1
  done
  # Probe cleanup follows child exit, so give directory removal its own deadline.
  deadline=$((SECONDS + 5))
  while [ -e "$probe_dir" ]; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$signal: probe directory survived cleanup deadline: $probe_dir"
    /bin/sleep 0.1
  done
  for output in "${TMPDIR:-/tmp}"/codex-probe-out.*; do
    [ ! -e "$output" ] || fail "$signal: probe output file survived cleanup"
  done
done
# Coupled to the literal probe_pid=$! statement in coding-preflight.sh.
# Interrupt before the background job's PID is assigned in the parent.
rm -f "$PROBE_PID_FILE" "$PROBE_DIR_FILE"
cat > "$SCN_TMP/early-signal-env" <<'SH'
trap 'if [ "$BASH_COMMAND" = '\''probe_pid=$!'\'' ]; then echo "$!" > "$SCN_TMP/early-job-pid"; touch "$SCN_TMP/early-trigger"; kill -TERM $$; fi' DEBUG
SH
BASH_ENV="$SCN_TMP/early-signal-env" PATH="$SCN_TMP/tools:$PATH" CODEX_EXEC_PROBE_TIMEOUT=20s perl -e '$SIG{INT}="DEFAULT"; $SIG{HUP}=$SIG{TERM}="DEFAULT"; exec @ARGV' bash "$IMPL_BIN/coding-preflight.sh" codex </dev/null > "$SCN_TMP/out" 2> "$SCN_TMP/err" &
pid=$!
rc=0
wait "$pid" 2>/dev/null || rc=$?
[ -e "$SCN_TMP/early-trigger" ] || fail 'early: trigger did not fire at probe_pid=$! in coding-preflight.sh'
! kill -0 "$(cat "$SCN_TMP/early-job-pid")" 2>/dev/null || fail "early: probe job still alive when preflight exited"
if [ -s "$PROBE_PID_FILE" ]; then
  ! kill -0 "$(cat "$PROBE_PID_FILE")" 2>/dev/null || fail "early: child still alive when preflight exited"
fi
[ "$rc" = 143 ] || fail "early: expected 143, got $rc"
[ ! -s "$SCN_TMP/err" ] || fail "early: preflight wrote to stderr: $(cat "$SCN_TMP/err")"
# Allow the probe subshell time to start and publish any surviving child.
/bin/sleep 3
[ ! -s "$PROBE_PID_FILE" ] || fail "early: probe reached codex after preflight exited"
if [ -s "$PROBE_DIR_FILE" ]; then
  probe_dir=$(cat "$PROBE_DIR_FILE")
  [ ! -e "$probe_dir" ] || fail "early: probe directory survived cleanup"
fi
for output in "${TMPDIR:-/tmp}"/codex-probe-out.*; do
  [ ! -e "$output" ] || fail "early: probe output file survived cleanup"
done
for probe_dir in "$XDG_CACHE_HOME"/agent-dispatch/codex-probe.*; do
  [ ! -e "$probe_dir" ] || fail "early: cache probe directory survived cleanup"
done
# Passed: every recorded pid is dead and may be reused, so signal none of them.
trap - EXIT
echo 'PASS: INT, TERM and HUP to the preflight PID, including an early signal, stop the codex child and remove the probe directory'
