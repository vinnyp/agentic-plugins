#!/usr/bin/env bash
# All runtime names resolve to owned stubs; never launch a real agent.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
. "$SELF_DIR/lib/test-dispatch-worker-lib.sh"
export CODING_DISPATCH_PASS_ENV="$CODING_DISPATCH_PASS_ENV PG_CASE PG_PID PG_CHILD PG_GROUP"
export PG_PID="$TMP/runtime.pid" PG_CHILD="$TMP/child.pid" PG_GROUP="$TMP/group.pid"
mkdir "$TMP/repo"
git -C "$TMP/repo" init -q
printf 'fixture\n' > "$TMP/repo/tracked"
git -C "$TMP/repo" add tracked
git -C "$TMP/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
cat > "$TMP/runtime" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
 models) printf 'fixture\tFixture\n'; exit 0 ;;
 agent) printf 'peer-code-reviewer\n'; exit 0 ;;
esac
cat >/dev/null
printf '%s\n' $$ > "$PG_PID"
ps -o pgid= -p $$ | tr -d ' ' > "$PG_GROUP"
[ "$PG_CASE" != ignore ] || trap '' TERM
if [ "$PG_CASE" = escaped ]; then
  perl -e 'setpgrp(0,0) or die $!; open my $f, ">", $ENV{PG_CHILD} or die $!; print $f "$$\n"; close $f; sleep 600' &
else
  sleep 600 &
fi
if [ "$PG_CASE" = escaped ]; then
  while [ ! -s "$PG_CHILD" ]; do sleep .02; done
else
  printf '%s\n' $! > "$PG_CHILD"
fi
echo 'R1 ALIGN: review body preserved'
echo 'runtime stderr preserved' >&2
case "$PG_CASE" in normal|escaped) exit 0 ;; esac
wait
STUB
chmod +x "$TMP/runtime"
for runtime in codex agy claude; do cp "$TMP/runtime" "$TMP/bin/$runtime"; done
for runtime in codex agy claude; do
  for PG_CASE in hang ignore normal escaped signal; do
    export PG_CASE
    rm -f "$PG_PID" "$PG_CHILD" "$PG_GROUP"
    start=$(date +%s)
    rc=0
    KILL_AFTER=2s "$DW" --review --runtime "$runtime" --model fixture --brief "$BRIEF" --workdir "$TMP/repo" --timeout 3 > "$TMP/out" 2> "$TMP/err" &
    worker=$!
    if [ "$PG_CASE" = signal ]; then
      # Only signal the worker this test launched, after runtime readiness.
      attempt=0
      while [ ! -s "$PG_CHILD" ] && [ "$attempt" -lt 200 ]; do
        sleep .05; attempt=$((attempt + 1))
      done
      kill -TERM "$worker"
    fi
    wait "$worker" || rc=$?
    elapsed=$(( $(date +%s) - start ))
    sed '/^.*: child setpgid ([0-9][0-9]* to [0-9][0-9]*): Operation not permitted$/d' "$TMP/err" > "$TMP/clean-err"
    expected=124; result='kind=hung reason=bound'
    case "$PG_CASE" in normal|escaped) expected=0; result='kind=ok reason=review' ;; signal) expected=143; result='kind=interrupted reason=signal' ;; esac
    [ "$rc" = "$expected" ] || { cat "$TMP/clean-err"; fail "$runtime $PG_CASE status $rc"; }
    [ "$elapsed" -le 10 ] || fail "$runtime $PG_CASE took $elapsed seconds"
    grep -q "^DISPATCH_RESULT $result$" "$TMP/clean-err" || fail "$runtime $PG_CASE result"
    grep -q 'R1 ALIGN: review body preserved' "$TMP/out" || fail "$runtime $PG_CASE lost output"
    grep -q 'runtime stderr preserved' "$TMP/clean-err" || fail "$runtime $PG_CASE lost stderr"
    if [ -s "$PG_PID" ]; then
      pid=$(cat "$PG_PID")
      [ "$(cat "$PG_GROUP")" = "$pid" ] || fail "$runtime was not its own group leader"
      if kill -0 -- "-$pid" 2>/dev/null; then
        fail "$runtime $PG_CASE runtime group survived"
        kill -KILL -- "-$pid" 2>/dev/null || :
      fi
    else fail "$runtime $PG_CASE never started"; fi
    if [ -s "$PG_CHILD" ]; then
      child=$(cat "$PG_CHILD")
      if kill -0 "$child" 2>/dev/null; then
        [ "$PG_CASE" = escaped ] || fail "$runtime $PG_CASE child survived"
        kill -KILL "$child" 2>/dev/null || :
      fi
    fi
    echo "checked $runtime $PG_CASE (${elapsed}s)"
  done
done
[ "$FAILS" = 0 ]
echo 'PASS: review process groups and bounded output readers'
