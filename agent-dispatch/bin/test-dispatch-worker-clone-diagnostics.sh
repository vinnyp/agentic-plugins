#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-clone-diagnostics.XXXXXX")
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
export TMPDIR="$scratch/temp"
export REAL_GIT DIAG_MODE=failure DIAG_PID="$scratch/git.pid"
REAL_GIT=$(command -v git)
export CODING_DISPATCH_PASS_ENV='REAL_GIT DIAG_MODE DIAG_PID'
git -C "$scratch/repo" init -q
printf 'fixture\n' > "$scratch/repo/tracked.txt"
git -C "$scratch/repo" add .
git -C "$scratch/repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
printf 'Review tracked.txt\n' > "$scratch/brief"
cat > "$scratch/bin/git" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *' bundle create '*)
    printf '%s\n' $$ > "$DIAG_PID"
    if [ "$DIAG_MODE" = timeout ]; then exec sleep 30; fi
    printf 'fatal: fixture bundle diagnostic\n' >&2
    exit 1 ;;
esac
exec "$REAL_GIT" "$@"
STUB
printf '#!/usr/bin/env bash\nexit 99\n' > "$scratch/bin/codex"
chmod +x "$scratch/bin/git" "$scratch/bin/codex"
export PATH="$scratch/bin:$PATH"
for DIAG_MODE in failure timeout; do
  export DIAG_MODE
  rc=0
  DISPATCH_CLONE_TIMEOUT_SECS=3 "$SELF_DIR/dispatch-worker" --review --runtime codex --brief "$scratch/brief" --workdir "$scratch/repo" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  [ "$rc" = 3 ] || { cat "$scratch/err"; echo "FAIL clone $DIAG_MODE exit $rc"; exit 1; }
  case "$DIAG_MODE" in
    failure) grep -qx 'fatal: fixture bundle diagnostic' "$scratch/err" || { cat "$scratch/err"; echo 'FAIL clone Git stderr lost'; exit 1; } ;;
    timeout) grep -q 'isolated clone timed out' "$scratch/err" || { echo 'FAIL clone timeout diagnostic'; exit 1; } ;;
  esac
  [ ! -s "$scratch/out" ] || { echo 'FAIL refused clone printed a body'; exit 1; }
  grep -q 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err" || { echo 'FAIL clone refusal state'; exit 1; }
  [ -z "$(find "$TMPDIR" \( -name 'review.bundle' -o -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' \) -print)" ] || { echo 'FAIL clone failure residue'; exit 1; }
  echo "PASS clone $DIAG_MODE diagnostics and cleanup"
done
