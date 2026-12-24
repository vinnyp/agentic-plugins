# shellcheck shell=bash
set -eu
: "${id:?}" "${runtime:?}" "${mode:?}"
here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$SCN_REPO" "$SCN_TMP/bin" "$SCN_TMP/cache"
mkdir -p "$SCN_TMP/cache" "$SCN_TMP/platform/T"
export DISPATCH_CODEX_USER_TEMP_DIR="$SCN_TMP/platform/T"
printf '#!/usr/bin/env bash\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$SCN_TMP/bin/uname"
chmod +x "$SCN_TMP/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/platform/T" ;; *) exit 1 ;; esac\n' "$SCN_TMP" > "$SCN_TMP/bin/getconf"
chmod +x "$SCN_TMP/bin/getconf"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$SCN_TMP/cache"
git -C "$SCN_REPO" init -q -b main
printf 'base\n' > "$SCN_REPO/tracked.txt"
case "$id" in
  worker-codex-dep|worker-codex-dep-pass)
    printf 'module example.invalid/fixture\n\ngo 1.22\n' > "$SCN_REPO/go.mod"
    [ "$id" != worker-codex-dep-pass ] || printf '\nrequire example.invalid/required v1.0.0\n' >> "$SCN_REPO/go.mod"
    ;;
esac
git -C "$SCN_REPO" add .
git -C "$SCN_REPO" -c user.name=Conformance -c user.email=conformance@example.invalid commit -qm fixture
printf 'Review tracked.txt.\n' > "$SCN_TMP/brief"
# Runtime auth probes use the same explicit fixture controls as dispatch.
export CODING_DISPATCH_PASS_ENV="WORKER_REPLAY WORKER_CASE WORKER_SOURCE STUB_RECORDING SCN_TMP SCN_REPO GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM"
export STUB_RECORDING="$here/scenarios/$id/recording"
export WORKER_CASE="$id" WORKER_REPLAY="$here/stubs" WORKER_SOURCE="$SCN_REPO"
cat > "$SCN_TMP/bin/runtime-stub" <<'STUB'
#!/usr/bin/env bash
set -eu
runtime=${0##*/}
case "${1:-}" in models|agent|sandbox) exec bash "$WORKER_REPLAY/$runtime" "$@" ;; esac
input_file=$(mktemp "$SCN_TMP/worker-input.XXXXXX")
trap 'rm -f "$input_file"' EXIT
cat > "$input_file"
if [ "$(head -n 1 "$input_file")" = 'SMOKE PROBE' ]; then
  bash "$WORKER_REPLAY/$runtime" "$@" < "$input_file"
  exit $?
fi
case "$WORKER_CASE" in
  *-drift) printf '\n[conformance]\n\tdrift = true\n' >> "$WORKER_SOURCE/.git/config" ;;
  *-orphan) printf '{"status":"complete","files_written":[]}' > "$WORKER_SOURCE/_coding-result.json" ;;
  *-child-env) printf 'CODING_DISPATCH_CHILD_ENV=%s\n' "${CODING_DISPATCH_CHILD_ENV-unset}" ;;
esac
case "$WORKER_CASE" in
  worker-agy-bound-once) printf 'R1 ALIGN: partial review body before bound\n' ;;
esac
rc=0
bash "$WORKER_REPLAY/$runtime" "$@" < "$input_file" || rc=$?
case "$WORKER_CASE" in *-timeout) exec sleep 3 ;; esac
exit "$rc"
STUB
for command in codex agy claude; do
  cp "$SCN_TMP/bin/runtime-stub" "$SCN_TMP/bin/$command"
  chmod +x "$SCN_TMP/bin/$command"
done
export PATH="$SCN_TMP/bin:$PATH"
export KILL_AFTER=1s
flags=(--runtime "$runtime" --brief "$SCN_TMP/brief" --workdir "$SCN_REPO" --timeout 5s)
[ "$mode" != review ] || flags+=(--review)
case "$id" in
  *-dirty|*-allow-env)
    printf 'dirty\n' >> "$SCN_REPO/tracked.txt"
    git -C "$SCN_REPO" diff --quiet && exit 99
    ;;
esac
case "$id" in
  *-allow-dirty) flags+=(--allow-dirty) ;;
  *-allow-env) export DISPATCH_ALLOW_DIRTY=1 ;;
  *-timeout) flags+=(--timeout 1s) ;;
  *-dep|*-dep-pass) flags+=(--require-dep example.invalid/required --module-dir "$SCN_REPO") ;;
  *-review|*-edit) flags+=(--model 'fixture model' --ceremony) ;;
  *-evidence-off) export DISPATCH_REVIEW_REQUIRE_EVIDENCE=0 ;;
  *-floor-env) export DISPATCH_MIN_REVIEW_BYTES=10 ;;
  *-child-env) export CODING_DISPATCH_CHILD_ENV=fixture ;;
  *-env)
    export RUNTIME="$runtime" MODEL='fixture model' WORKDIR="$SCN_REPO" TIMEOUT=5s REVIEW=1 CEREMONY=1
    export DISPATCH_REVIEW_WT_DIR="$SCN_TMP/reviews" REVIEW_OUTFILE="$SCN_TMP/review.md"
    printf '%s\n' "$DISPATCH_REVIEW_WT_DIR" > "$SCN_TMP/review-state-dir"
    flags=(--brief "$SCN_TMP/brief")
    ;;
  *-recall) flags+=(--recall-project synthetic --no-recall --network) ;;
  *-help) flags=(--help) ;;
esac
[ "$runtime" != agy ] || flags+=(--agent fixture-reviewer)
if [ "$id" = worker-pin-fail ]; then
  mkdir -p "$SCN_TMP/impl"
  cp -R "$IMPL_BIN/." "$SCN_TMP/impl/"
  printf '#!/usr/bin/env bash\nexit 3\n' > "$SCN_TMP/impl/review-pin.sh"
  IMPL_BIN=$SCN_TMP/impl
fi
cd "$SCN_REPO"
"$IMPL_BIN/dispatch-worker" "${flags[@]}"
