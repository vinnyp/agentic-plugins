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
mkdir -p "$scratch/review-cache" "$scratch/user-temp"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$scratch/review-cache"
export DISPATCH_CODEX_USER_TEMP_DIR="$scratch/user-temp"
printf '#!/usr/bin/env bash\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$scratch/bin/uname"
chmod +x "$scratch/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; *) exit 1 ;; esac\n' "$scratch" > "$scratch/bin/getconf"
chmod +x "$scratch/bin/getconf"
export TMPDIR="$scratch/temp"
export PROBE_TEST_CAPTURE="$scratch/capture" PROBE_TEST_MODE=hash
export PROBE_TEST_BODY="$SELF_DIR/../test/fixtures/review-valid.txt"
export PROBE_TEST_SOURCE="$scratch/repo"
export CODING_DISPATCH_PASS_ENV='PROBE_TEST_CAPTURE PROBE_TEST_MODE PROBE_TEST_BODY PROBE_TEST_SOURCE'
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
if [ "${1:-}" = sandbox ]; then
  . test-review-probe.sh
fi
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
  perl -MTime::HiRes=time -e 'print time' > "$PROBE_TEST_CAPTURE/ready"
  case "$PROBE_TEST_MODE" in
    bad) printf '%s\n' "$path"; exit 0 ;;
    token) echo 'token'; exit 0 ;;
    leak) cat "$path"; cat "$path" >&2; exit 1 ;;
    nonzero) exit 19 ;;
    environment) exit 125 ;;
    environment-126) exit 126 ;;
    environment-127) exit 127 ;;
    signal-death) kill -KILL $$ ;;
    native-timeout) exit 124 ;;
    drift) printf '\n[probe]\n\tdrift = true\n' >> "$PROBE_TEST_SOURCE/.git/config"; exit 1 ;;
    auth) echo 'not supported when using Codex with a ChatGPT account' >&2; exit 1 ;;
    limit) echo 'usage limit; try again later' >&2; exit 0 ;;
    fifo-output) mkfifo "${path%/*}/nonce.out"; exit 0 ;;
    directory-output) mkdir "${path%/*}/nonce.out"; exit 0 ;;
    symlink-output) ln -s "$path" "${path%/*}/nonce.out"; exit 0 ;;
    oversized-output) shasum -a 256 "$path" > "${path%/*}/nonce.out"; dd if=/dev/zero bs=4096 count=2 >> "${path%/*}/nonce.out" 2>/dev/null; exit 0 ;;
    marker-fifo|marker-directory|marker-file)
      case "$PROBE_TEST_MODE" in
        marker-fifo) mkfifo "${path%/*}/timed-out" ;;
        marker-directory) mkdir "${path%/*}/timed-out" ;;
        marker-file) echo timeout > "${path%/*}/timed-out" ;;
      esac
      trap '' TERM; sleep 60 & wait ;;
    sleep) cat "$path"; shasum -a 256 "$path"; trap '' TERM; sleep 60 & wait ;;
  esac
  if [ "$PROBE_TEST_MODE" = markdown ]; then
    digest=$(shasum -a 256 "$path"); digest=${digest%% *}
    case "${0##*/}" in
      agy) printf 'SHA-256: **%s**\n' "$digest" > "${path%/*}/nonce.out" ;;
      *) printf 'SHA-256: `%s`\n' "$digest" ;;
    esac
    exit 0
  fi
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
  residue=$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' -o -name 'dispatch-review-wt.*' \) -print)
  [ -z "$residue" ] || fail "review residue: $residue"
  [ "$rc" = "$expected" ] || { cat "$scratch/err" >&2; fail "$runtime: expected $expected got $rc"; }
}
# Trace the actual bound passed to the probe without waiting for it to expire.
rc=0
bash -x "$SELF_DIR/dispatch-worker" --review --runtime codex --model fixture --brief "$scratch/brief" --workdir "$scratch/repo" > "$scratch/out" 2> "$scratch/default-bound" || rc=$?
[ "$rc" = 0 ] || { cat "$scratch/default-bound" >&2; fail "default probe run: expected 0 got $rc"; }
residue=$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' -o -name 'dispatch-review-wt.*' \) -print)
[ -z "$residue" ] || fail "review residue: $residue"
# Assert the supervisor argument rather than a shell variable's implementation name.
grep -E 'lib/review-runtime .* 35s 1s ' "$scratch/default-bound" >/dev/null || fail 'default probe bound is not 35 seconds'
clean_capture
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
  if [ "$runtime" = codex ]; then
    grep -qx 'permissions.agent_dispatch_review.extends=":read-only"' "$scratch/capture/probe.argv" || fail 'sandbox profile'
    ! grep -qx -- --sandbox "$scratch/capture/probe.argv" || fail 'sandbox override';
  else grep -qx -- --agent=peer-code-reviewer "$scratch/capture/probe.argv" || fail 'agent'; fi
  assert_private
  echo "PASS $runtime hash passes, identical argv/cwd, nonce private and removed"
  clean_capture; export PROBE_TEST_MODE=sleep
  DISPATCH_PROBE_TIMEOUT_SECS=2 run 14 "$runtime"
  perl -MTime::HiRes=time -e 'exit(time - $ARGV[0] >= 2 + 1 + 9)' "$(cat "$scratch/capture/ready")" || fail 'probe timeout exceeded bounded slack'
  [ ! -s "$scratch/out" ] || fail 'probe timeout disclosed stdout'
  assert_reason smoke-probe-timeout; assert_no_review; assert_private; assert_group_gone
  grep -q 'smoke-probe-timeout (probe exit code 124)' "$scratch/err" || fail 'timeout diagnostic'
  echo "PASS $runtime timeout maps to 14, terminates process group and cleans nonce"
  for signal in TERM INT; do
    clean_capture
    rc=0
    perl -MPOSIX=:sys_wait_h,setsid -MTime::HiRes=time,sleep -e '
      my ($ready,$signal,@command)=@ARGV;
      my $pid=fork(); die $! unless defined $pid;
      if (!$pid) { setsid(); $SIG{INT}=$SIG{TERM}="DEFAULT"; exec @command; exit 125; }
      my $end=time()+30; my $sent=0;
      while (1) {
        if (waitpid($pid,WNOHANG)==$pid) { exit(WIFEXITED($?) ? WEXITSTATUS($?) : 128+WTERMSIG($?)); }
        if (!$sent && -f $ready) { kill $signal,$pid; $sent=1; $end=time()+8; }
        if (time()>$end) { kill "KILL",$pid; waitpid($pid,0); exit 125; }
        sleep .02;
      }
    ' "$scratch/capture/ready" "$signal" "$SELF_DIR/dispatch-worker" --review --runtime "$runtime" --model fixture --brief "$scratch/brief" --workdir "$scratch/repo" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
    sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
    expected=143; [ "$signal" != INT ] || expected=130
    [ "$rc" = "$expected" ] || fail "signal exit $rc"
    [ "$(grep -c '^DISPATCH_RESULT kind=interrupted reason=signal$' "$scratch/err")" = 1 ] || fail 'signal result line count'
    [ ! -s "$scratch/out" ] || fail 'probe signal disclosed stdout'
    assert_no_review; assert_private; assert_group_gone
    echo "PASS $runtime worker SIG$signal exits $expected, one result, empty stdout and cleans probe"
  done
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
  for failure_rc in 125 126 127 137; do
    mode=environment
    case "$failure_rc" in 126|127) mode=environment-$failure_rc ;; 137) mode="signal-death" ;; esac
    clean_capture; export PROBE_TEST_MODE=$mode
    environment_cache="$scratch/$runtime.environment-$failure_rc.cache"
    run 14 "$runtime" --probe-cache "$environment_cache"
    assert_reason smoke-probe-failed; assert_no_review
    grep -q "smoke-probe-failed (probe exit code $failure_rc)" "$scratch/err" || fail "environment probe diagnostic $failure_rc"
    [ ! -s "$environment_cache" ] || fail "environment probe cached $failure_rc"
    clean_capture
    run 14 "$runtime" --probe-cache "$environment_cache"
    [ "$(cat "$scratch/capture/calls")" = probe ] || fail "environment probe not retried $failure_rc"
    echo "PASS $runtime environment probe failure $failure_rc is not cached"
  done
  # Obtain the exact launch key from a successful probe, then seed a legacy failure.
  legacy_cache="$scratch/$runtime.legacy.cache"
  clean_capture; export PROBE_TEST_MODE=hash
  run 0 "$runtime" --probe-cache "$legacy_cache"
  key=$(awk 'NR==1 {print $1}' "$legacy_cache")
  for failure_rc in 125 126 127 137; do
    perl "$SELF_DIR/lib/review-probe-cache" "$legacy_cache" put "$key" "smoke-probe-failed $failure_rc"
    clean_capture
    run 0 "$runtime" --probe-cache "$legacy_cache"
    [ "$(cat "$scratch/capture/calls")" = "$(printf 'probe\nreview')" ] || fail "legacy environment cache did not re-probe $failure_rc"
    echo "PASS $runtime legacy environment failure $failure_rc cache is ignored"
  done
  perl "$SELF_DIR/lib/review-probe-cache" "$legacy_cache" put "$key" 'smoke-probe-failed 19'
  clean_capture
  run 14 "$runtime" --probe-cache "$legacy_cache"
  [ ! -e "$scratch/capture/calls" ] || fail 'legacy ordinary failure invoked runtime'
  assert_reason smoke-probe-failed; assert_no_review
  grep -q 'probe exit code 19; cached' "$scratch/err" || fail 'legacy ordinary failure not cached'
  echo "PASS $runtime legacy ordinary failure remains cached"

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

for runtime in codex agy; do
  clean_capture; export PROBE_TEST_MODE=markdown
  run 0 "$runtime"
  cmp "$PROBE_TEST_BODY" "$scratch/out" || fail "$runtime exit-0 body changed"
  for mode in marker-fifo marker-directory marker-file; do
    clean_capture; export PROBE_TEST_MODE=$mode
    DISPATCH_PROBE_TIMEOUT_SECS=2 run 14 "$runtime"
    # Model the 2s probe deadline + 1s kill grace + fixed scheduler slack,
    # measured after startup; the TERM-immune fixture lasts a fixed 60s at every scale.
    perl -MTime::HiRes=time -e 'exit(time - $ARGV[0] >= 2 + 1 + 9)' "$(cat "$scratch/capture/ready")" || fail "$mode exceeded bound"
    assert_reason smoke-probe-timeout; assert_group_gone; assert_no_review
  done
  mkdir -p "$scratch/repo/tmp"
  clean_capture; export PROBE_TEST_MODE=hash
  TMPDIR="$scratch/repo/tmp" run 3 "$runtime"
  [ ! -e "$scratch/capture/calls" ] || fail 'TMPDIR in repository launched runtime'
done
for mode in fifo-output directory-output symlink-output oversized-output; do
  clean_capture; export PROBE_TEST_MODE=$mode
  run 14 agy
  assert_no_review
 done
for mode in auth limit; do
  clean_capture; export PROBE_TEST_MODE=$mode
  expected=5; [ "$mode" != limit ] || expected=6
  run "$expected" codex --probe-cache "$scratch/$mode.cache"
  [ ! -s "$scratch/$mode.cache" ] || fail 'auth/limit cached'
  assert_no_review
done
chmod 0666 "$scratch/codex.cache"
run 2 codex --probe-cache "$scratch/codex.cache"
clean_capture; export PROBE_TEST_MODE=hash
DISPATCH_PROBE_TIMEOUT_SECS=invalid run 0 claude --probe-cache "$scratch/symlink"
for body in '[Minor] src/file.sh:12 - Handle the error.' '[Minor] Handle the error.' 'src/file.sh:12 - Handle the error.'; do
  printf '%s\n' "$body" > "$scratch/short-body"
  export PROBE_TEST_BODY="$scratch/short-body"
  expected=8
  case "$body" in '[Minor] src/'*) expected=0 ;; esac
  run "$expected" claude
done
DISPATCH_REVIEW_REQUIRE_EVIDENCE=0 run 8 claude
export PROBE_TEST_BODY="$SELF_DIR/../test/fixtures/review-valid.txt"
real_tee=$(command -v tee)
printf '#!/usr/bin/env bash\n"%s" "$@"\n[ "$#" = 0 ] || exit 1\n' "$real_tee" > "$scratch/bin/tee"
chmod +x "$scratch/bin/tee"
run 3 codex
echo 'PASS marker attacks, unsafe nonce files, auth/limit, markdown, TMPDIR, cache mode, floor and reader failures'

rm -f "$scratch/bin/tee"
cp "$scratch/repo/.git/config" "$scratch/config.before"
clean_capture; export PROBE_TEST_MODE=drift
run 10 agy
grep -q 'SOURCE REPO CHANGED' "$scratch/err" || fail 'failed agy probe lost drift report'
assert_no_review
cp "$scratch/config.before" "$scratch/repo/.git/config"
echo 'PASS failed agy probe checks drift'
