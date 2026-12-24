#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-probe-options.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/temp" "$scratch/repo"
mkdir -p "$scratch/review-cache" "$scratch/user-temp"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$scratch/review-cache"
export DISPATCH_CODEX_USER_TEMP_DIR="$scratch/user-temp"
printf '#!/usr/bin/env bash\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$scratch/bin/uname"
chmod +x "$scratch/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; *) exit 1 ;; esac\n' "$scratch" > "$scratch/bin/getconf"
chmod +x "$scratch/bin/getconf"
export TMPDIR="$scratch/temp" PATH="$scratch/bin:$PATH"
export BODY="$SELF_DIR/../test/fixtures/review-valid.txt" CALLS="$scratch/calls" CACHE_WRITE_FAIL=''
export CODING_DISPATCH_PASS_ENV='BODY CALLS CACHE_WRITE_FAIL'
printf 'Review tracked.txt\n' > "$scratch/brief"
git -C "$scratch/repo" init -q
printf 'fixture\n' > "$scratch/repo/tracked.txt"
git -C "$scratch/repo" add .
git -C "$scratch/repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
if [ "${1:-}" = sandbox ]; then
  . test-review-probe.sh
fi
prompt=$(cat)
printf 'runtime\n' >> "$CALLS"
case "$prompt" in 'SMOKE PROBE
'*)
  path=$(printf '%s\n' "$prompt" | sed -n 's/^NONCE_PATH=//p')
  shasum -a 256 "$path"
  if [ -n "$CACHE_WRITE_FAIL" ]; then rm -f "$CACHE_WRITE_FAIL"; mkdir "$CACHE_WRITE_FAIL"; fi
  exit 0 ;;
esac
cat "$BODY"
STUB
cp "$scratch/bin/codex" "$scratch/bin/claude"
chmod +x "$scratch/bin/codex" "$scratch/bin/claude"
fail() { echo "FAIL: $*"; exit 1; }
run() {
  expected=$1; shift
  rc=0
  "$SELF_DIR/dispatch-worker" --brief "$scratch/brief" --workdir "$scratch/repo" "$@" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  [ "$rc" = "$expected" ] || { cat "$scratch/err"; fail "expected $expected got $rc"; }
  residue=$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' \) -print)
  [ -z "$residue" ] || fail "review residue: $residue"
}
printf 'unchanged\n' > "$scratch/cache-target"
ln -s "$scratch/cache-target" "$scratch/cache-link"
DISPATCH_PROBE_TIMEOUT_SECS=invalid run 0 --runtime codex --probe-cache "$scratch/cache-link"
cmp "$BODY" "$scratch/out" || fail 'coding body'
DISPATCH_PROBE_TIMEOUT_SECS=invalid run 0 --review --runtime claude --probe-cache "$scratch/cache-link"
cmp "$BODY" "$scratch/out" || fail 'claude body'
[ "$(cat "$scratch/cache-target")" = unchanged ] || fail 'ignored cache changed'
rm -f "$CALLS"
run 3 --review --runtime codex --probe-cache "$scratch/absent/cache"
grep -qx 'DISPATCH_RESULT kind=error reason=environment' "$scratch/err" || fail 'cache read/create environment result'
[ ! -e "$CALLS" ] || fail 'cache failure launched runtime'
export CACHE_WRITE_FAIL="$scratch/write-cache"
run 0 --review --runtime codex --probe-cache "$CACHE_WRITE_FAIL"
grep -q 'warning: could not write probe cache' "$scratch/err" || fail 'cache write warning missing'
cmp "$BODY" "$scratch/out" || fail 'cache write failure changed review'
echo 'PASS probe options ignored outside agy/codex reviews; cache IO errors and warning-only writes'
