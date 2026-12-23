#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-frame-test.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/repo" "$scratch/bin" "$scratch/temp"
mkdir -p "$scratch/review-cache" "$scratch/user-temp"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$scratch/review-cache"
export DISPATCH_CODEX_USER_TEMP_DIR="$scratch/user-temp"
printf '#!/usr/bin/env bash\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$scratch/bin/uname"
chmod +x "$scratch/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; *) exit 1 ;; esac\n' "$scratch" > "$scratch/bin/getconf"
chmod +x "$scratch/bin/getconf"
export TMPDIR="$scratch/temp" KILL_AFTER=1s
git -C "$scratch/repo" init -q
printf 'fixture\n' > "$scratch/repo/tracked.txt"
git -C "$scratch/repo" add .
git -C "$scratch/repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
printf 'Review tracked.txt\n' > "$scratch/brief"
export FRAME_READY="$scratch/ready" FRAME_BODY="$SELF_DIR/../test/fixtures/review-valid.txt"
export CODING_DISPATCH_PASS_ENV='FRAME_READY FRAME_BODY'
export PATH="$scratch/bin:$PATH"
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
cat >/dev/null
cat "$FRAME_BODY"
: > "$FRAME_READY"
trap '' TERM
sleep 30 & wait
STUB
chmod +x "$scratch/bin/codex"
rc=0
perl -MPOSIX=:sys_wait_h,setsid -MTime::HiRes=time,sleep -e '
  my ($ready,@command)=@ARGV; my $pid=fork(); die $! unless defined $pid;
  if (!$pid) { setsid(); $SIG{INT}="DEFAULT"; exec @command; exit 125; }
  my $end=time()+30; my $sent=0;
  while (1) {
    if (waitpid($pid,WNOHANG)==$pid) { exit(WIFEXITED($?) ? WEXITSTATUS($?) : 128+WTERMSIG($?)); }
    if (!$sent && -f $ready) { kill "INT",$pid; $sent=1; $end=time()+8; }
    if (time()>$end) { kill "KILL",$pid; waitpid($pid,0); exit 125; }
    sleep .02;
  }
' "$FRAME_READY" "$SELF_DIR/dispatch-worker" --review --runtime codex --brief "$scratch/brief" --workdir "$scratch/repo" --timeout 15s > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
[ "$rc" = 130 ] || { cat "$scratch/err"; echo "FAIL SIGINT frame exit $rc"; exit 1; }
{ printf '[TRUNCATED: signal]\n'; cat "$FRAME_BODY"; printf '[END TRUNCATED]\n'; } > "$scratch/expected"
cmp "$scratch/expected" "$scratch/out" || { echo 'FAIL SIGINT body frame'; exit 1; }
[ "$(grep -c '^DISPATCH_RESULT kind=interrupted reason=signal$' "$scratch/err")" = 1 ] || { echo 'FAIL SIGINT result count'; exit 1; }
[ -z "$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' \) -print)" ] || { echo 'FAIL SIGINT capture residue'; exit 1; }
echo 'PASS SIGINT frame preserves body bytes, one result and no capture residue'
