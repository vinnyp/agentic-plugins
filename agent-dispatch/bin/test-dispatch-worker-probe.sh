#!/usr/bin/env bash
# Tool capability, launch ordering, cleanup and cache contract. No live agents.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/worker-probe-test.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/repo" "$scratch/capture" "$scratch/temp" "$scratch/plain"
export TMPDIR="$scratch/temp"
export PROBE_TEST_CAPTURE="$scratch/capture" PROBE_TEST_MODE=hash
export PROBE_TEST_BODY="$SELF_DIR/../test/fixtures/review-valid.txt"
export CODING_DISPATCH_PASS_ENV='PROBE_TEST_CAPTURE PROBE_TEST_MODE PROBE_TEST_BODY'
export GIT_CONFIG_GLOBAL="$scratch/global" GIT_CONFIG_NOSYSTEM=1
: > "$GIT_CONFIG_GLOBAL"
git -C "$scratch/repo" init -q
printf 'fixture\n' > "$scratch/repo/tracked"
git -C "$scratch/repo" add tracked
git -C "$scratch/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
printf 'Review tracked.\n' > "$scratch/brief"
cat > "$scratch/bin/runtime" <<'STUB'
#!/usr/bin/env bash
set -eu
case "${1:-}" in
  models) printf 'fixture\tFixture\nother\tOther\n'; exit 0 ;;
  agent) printf 'peer-code-reviewer\n'; exit 0 ;;
esac
prompt=$(cat)
kind=review
case "$prompt" in 'SMOKE PROBE
'*) kind=probe ;; esac
printf '%s\n' "$@" > "$PROBE_TEST_CAPTURE/$kind.argv"
pwd -P > "$PROBE_TEST_CAPTURE/$kind.cwd"
perl -e 'print "$_=$ENV{$_}\n" for sort keys %ENV' > "$PROBE_TEST_CAPTURE/$kind.env"
printf '%s\n' "$kind" >> "$PROBE_TEST_CAPTURE/calls"
if [ "$kind" = probe ]; then
  path=$(printf '%s\n' "$prompt" | sed -n 's/^NONCE_PATH=//p')
  printf '%s\n' "$path" > "$PROBE_TEST_CAPTURE/path"
  cp "$path" "$PROBE_TEST_CAPTURE/nonce"
  perl -e 'exit(((stat($ARGV[0]))[2]&0777) != 0700)' "${path%/*}" || exit 23
  ps -o pgid= -p $$ | tr -d ' ' > "$PROBE_TEST_CAPTURE/group"
  : > "$PROBE_TEST_CAPTURE/ready"
  case "$PROBE_TEST_MODE" in
    bad) printf '%s\n' "$path"; exit 0 ;;
    token) echo 'token'; exit 0 ;;
    leak) cat "$path"; cat "$path" >&2; exit 1 ;;
    nonzero) exit 19 ;;
    native-timeout) exit 124 ;;
    sleep) trap '' TERM; sleep 60 & wait ;;
  esac
  case "${0##*/}" in
    agy) shasum -a 256 "$path" > "${path%/*}/nonce.out" ;;
    *) shasum -a 256 "$path" ;;
  esac
  exit 0
fi
cat "$PROBE_TEST_BODY"
STUB
for runtime in codex agy claude; do cp "$scratch/bin/runtime" "$scratch/bin/$runtime"; chmod +x "$scratch/bin/$runtime"; done
export PATH="$scratch/bin:$PATH"
fail() { echo "FAIL: $*" >&2; exit 1; }
clean_capture() { rm -f "$scratch/capture/"*; }
run() {
  expected=$1; runtime=$2; shift 2
  rc=0
  "$SELF_DIR/dispatch-worker" --review --runtime "$runtime" --model fixture --brief "$scratch/brief" --workdir "$scratch/repo" "$@" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  [ "$rc" = "$expected" ] || { cat "$scratch/err" >&2; fail "$runtime: expected $expected got $rc"; }
}
assert_reason() { grep -qx "DISPATCH_RESULT kind=unavailable reason=$1" "$scratch/err" || fail "result $1"; }
assert_no_review() { [ ! -e "$scratch/capture/review.argv" ] || fail 'review launched after failed probe'; }
assert_private() {
  if [ -f "$scratch/capture/path" ]; then
    path=$(cat "$scratch/capture/path")
    [ ! -e "${path%/*}" ] || fail 'private nonce directory survived'
    perl -0777 -e 'my ($n,@streams)=@ARGV; open my $f,"<",$n or die $!; local $/; my $nonce=<$f>; for my $s (@streams) { open my $h,"<",$s or die $!; my $b=<$h>; exit 1 if index($b,$nonce)>=0 }' "$scratch/capture/nonce" "$scratch/out" "$scratch/err" || fail 'nonce disclosed'
  fi
}
assert_group_gone() {
  group=$(cat "$scratch/capture/group")
  # Zombies cannot execute or retain descriptors; allow the system reaper to collect them.
  alive=$(ps -A -o pgid= -o stat= | awk -v g="$group" '$1==g && $2 !~ /^Z/ {print}')
  [ -z "$alive" ] || fail 'probe process group survived'
}
for runtime in codex agy; do
  for mode in bad token nonzero native-timeout leak; do
    clean_capture; export PROBE_TEST_MODE=$mode
    run 14 "$runtime"
    assert_reason smoke-probe-failed; assert_no_review; assert_private
    grep -q 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err" || fail 'probe counted as review launch'
  done
  echo "PASS AE18 $runtime rejects unproved shell capability and never launches review"
  clean_capture; export PROBE_TEST_MODE=hash
  if [ "$runtime" = agy ]; then run 0 "$runtime" --agent peer-code-reviewer; else run 0 "$runtime" --ceremony; fi
  [ "$(cat "$scratch/capture/calls")" = "$(printf 'probe\nreview')" ] || fail 'probe/review order'
  cmp "$scratch/capture/probe.argv" "$scratch/capture/review.argv" || fail 'argv mismatch'
  cmp "$scratch/capture/probe.cwd" "$scratch/capture/review.cwd" || fail 'cwd mismatch'
  cmp "$scratch/capture/probe.env" "$scratch/capture/review.env" || fail 'environment mismatch'
  if [ "$runtime" = codex ]; then grep -qx read-only "$scratch/capture/probe.argv" || fail 'sandbox';
  else grep -qx -- --agent=peer-code-reviewer "$scratch/capture/probe.argv" || fail 'agent'; fi
  assert_private
  echo "PASS $runtime hash passes, identical argv/cwd, nonce private and removed"
  clean_capture; export PROBE_TEST_MODE=sleep
  started=$SECONDS
  DISPATCH_PROBE_TIMEOUT_SECS=2 run 14 "$runtime"
  [ "$((SECONDS-started))" -lt 12 ] || fail 'probe timeout exceeded bounded slack'
  assert_reason smoke-probe-timeout; assert_no_review; assert_private; assert_group_gone
  grep -q 'smoke-probe-timeout (probe exit code 124)' "$scratch/err" || fail 'timeout diagnostic'
  echo "PASS $runtime timeout maps to 14, terminates process group and cleans nonce"
  clean_capture
  "$SELF_DIR/dispatch-worker" --review --runtime "$runtime" --model fixture --brief "$scratch/brief" --workdir "$scratch/repo" > "$scratch/out" 2> "$scratch/err" &
  worker=$!
  n=0
  while [ ! -f "$scratch/capture/ready" ] && [ "$n" -lt 400 ]; do sleep .05; n=$((n+1)); done
  [ -f "$scratch/capture/ready" ] || fail 'signal probe did not start'
  kill -TERM "$worker"
  rc=0; wait "$worker" || rc=$?
  [ "$rc" = 143 ] || fail "signal exit $rc"
  assert_no_review; assert_private; assert_group_gone
  echo "PASS $runtime worker SIGTERM exits 143 and cleans probe"
  cache="$scratch/$runtime.cache"
  clean_capture; export PROBE_TEST_MODE=hash
  run 0 "$runtime" --probe-cache "$cache"
  grep -q 'cache miss' "$scratch/err" || fail 'cache miss diagnostic'
  [ "$(perl -e 'printf "%04o", (stat($ARGV[0]))[2]&0777' "$cache")" = 0600 ] || fail 'cache mode'
  clean_capture; export PROBE_TEST_MODE=bad
  run 0 "$runtime" --probe-cache "$cache"
  [ "$(cat "$scratch/capture/calls")" = review ] || fail 'cached pass did not skip probe'
  grep -q 'cache hit' "$scratch/err" || fail 'cache hit diagnostic'
  clean_capture
  run 14 "$runtime" --model other --probe-cache "$cache"
  assert_reason smoke-probe-failed; assert_no_review
  clean_capture
  run 14 "$runtime" --model other --probe-cache "$cache"
  [ ! -e "$scratch/capture/calls" ] || fail 'cached failure invoked runtime'
  assert_reason smoke-probe-failed
  echo "PASS $runtime pass/failure cache and model key separation"
done
clean_capture; export PROBE_TEST_MODE=hash
run 0 codex --probe-cache "$scratch/shared.cache"
clean_capture; run 0 agy --probe-cache "$scratch/shared.cache"
grep -q 'cache miss' "$scratch/err" || fail 'runtime cache key collision'
clean_capture; run 0 agy --agent peer-code-reviewer --probe-cache "$scratch/shared.cache"
grep -q 'cache miss' "$scratch/err" || fail 'agent cache key collision'
clean_capture; run 0 agy --agent peer-code-reviewer --probe-cache "$scratch/shared.cache"
[ "$(cat "$scratch/capture/calls")" = review ] || fail 'agent pass cache missed'
echo 'PASS cache separates runtime and agent keys'
clean_capture; export PROBE_TEST_MODE=hash
run 0 agy --workdir "$scratch/plain"
[ "$(cat "$scratch/capture/calls")" = "$(printf 'probe\nreview')" ] || fail 'non-hermetic agy skipped probe'
assert_private
echo 'PASS non-hermetic agy probes'
clean_capture; run 0 claude
[ "$(cat "$scratch/capture/calls")" = review ] || fail 'claude probed'
echo 'PASS claude reviews have no probe'
ln -s "$scratch/codex.cache" "$scratch/symlink"
run 2 codex --probe-cache "$scratch/symlink"
mkfifo "$scratch/fifo"
run 2 codex --probe-cache "$scratch/fifo"
mkdir "$scratch/directory"
run 2 codex --probe-cache "$scratch/directory"
for invalid in '' 0 00 -1 1.5 invalid; do
  DISPATCH_PROBE_TIMEOUT_SECS=$invalid run 2 codex
  grep -q DISPATCH_PROBE_TIMEOUT_SECS "$scratch/err" || fail 'invalid timeout diagnostic'
done
echo 'PASS unsafe cache and invalid timeout refused'
