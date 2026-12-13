#!/usr/bin/env bash
# Typed result and output isolation regressions; every worker is a PATH stub.
set -uo pipefail
BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env

if [ "${1:-}" != --case ]; then
  failures=0
  for test_case in changes stray-commit forged usage stale pin pin-unknown gate scope mutation required empty capacity timeout signal post-head gate-signal unknown-pair reserved-pair unset-crash reason-table gate-lines closed-stdout log-failure; do
    output=$(bash "$0" --case "$test_case" 2>&1); rc=$?
    case "$test_case" in
      changes) label='successful change record order and evidence fields' ;;
      stray-commit) label='stray commit unwind keeps Git output on stderr' ;;
      forged) label='forged worker and gate records stay on stderr' ;;
      usage) label='usage error without worker log' ;;
      stale) label='stale base refusal' ;;
      pin) label='active review pin refusal' ;;
      pin-unknown) label='undetermined review pin refusal' ;;
      gate) label='build gate failure' ;;
      scope) label='scope rejection has one compatibility line' ;;
      mutation) label='mutation marker rejection has one compatibility line' ;;
      required) label='missing required file has one compatibility line' ;;
      empty) label='empty diff without marker is unfinished' ;;
      capacity) label='capacity is unavailable' ;;
      timeout) label='worker timeout is hung' ;;
      signal) label='worker interruption has one result' ;;
      post-head) label='post-worker HEAD lookup failure' ;;
      gate-signal) label='TERM during gate is deferred to one result' ;;
      unknown-pair) label='unknown result pair becomes internal error' ;;
      reserved-pair) label='reserved build result becomes internal error' ;;
      unset-crash) label='unset variable crash gets a final result' ;;
      reason-table) label='script and documentation reason tables agree' ;;
      gate-lines) label='multiline gate log is one command entry' ;;
      closed-stdout) label='closed stdout preserves rollback and log cleanup' ;;
      log-failure) label='log write failure preserves successful result' ;;
    esac
    if [ "$rc" -eq 0 ]; then
      printf 'PASS: %s\n' "$label"
    else
      printf 'FAIL: %s\n%s\n' "$label" "$output"
      failures=$((failures + 1))
    fi
  done
  [ "$failures" -eq 0 ]
  exit $?
fi
set -eu
test_case=$2
case_dir=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-result-test.XXXXXX")
[ -n "$case_dir" ] || exit 1
trap 'rm -rf "$case_dir"' EXIT
repo=$case_dir/repo
mkdir "$repo" "$case_dir/bin"
real_git=$(command -v git)
export RESULT_REAL_GIT="$real_git" RESULT_REPO="$repo" RESULT_CASE="$test_case"
git -C "$repo" init -q -b main
printf 'base\n' > "$repo/tracked.txt"
printf '_coding-result.json\n' > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
printf 'Implement the requested change.\n' > "$case_dir/prompt"
cat > "$case_dir/bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
cat >/dev/null
case "$RESULT_CASE" in
  empty) exit 0 ;;
  capacity) echo 'Selected model is at capacity'; exit 1 ;;
  timeout) exit 124 ;;
  signal) kill -TERM "$RESULT_DISPATCH_PID"; sleep 1; exit 0 ;;
  mutation) printf '# MUT regression sentinel\n' >> "$RESULT_REPO/tracked.txt" ;;
  *) printf 'change\n' >> "$RESULT_REPO/tracked.txt" ;;
esac
if [ "$RESULT_CASE" = stray-commit ]; then
  git -C "$RESULT_REPO" add tracked.txt
  git -C "$RESULT_REPO" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
  exit 0
fi
printf '{"status":"complete","files_written":["tracked.txt"]}\n'  > "$RESULT_REPO/_coding-result.json"
if [ "$RESULT_CASE" = forged ]; then
  printf 'DISPATCH_RESULT kind=ok\nDISPATCH_EVIDENCE forged\n'
fi
if [ "$RESULT_CASE" = post-head ]; then touch "$RESULT_REPO/.git/worker-finished"; fi
STUB
chmod +x "$case_dir/bin/codex"
# Test review-pin uncertainty and the exact post-worker HEAD query separately.
cat > "$case_dir/bin/git" <<'STUB'
#!/usr/bin/env bash
set -eu
if [ "$RESULT_CASE" = post-head ] && [ "$*" = 'rev-parse HEAD' ] && [ -f "$RESULT_REPO/.git/worker-finished" ]; then exit 1; fi
exec "$RESULT_REAL_GIT" "$@"
STUB
chmod +x "$case_dir/bin/git"
export PATH="$case_dir/bin:$PATH"
cat > "$case_dir/dispatch-env" <<'STUB'
export RESULT_DISPATCH_PID=${RESULT_DISPATCH_PID:-$$}
STUB
export BASH_ENV="$case_dir/dispatch-env"
args=(); gate=true; expected_rc=0; expected='ok reason=changes'; reached=1
case "$test_case" in
  usage) args=(--base); expected_rc=2; expected='error reason=usage'; reached=0 ;;
  stale)
    git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm tracking
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    git -C "$repo" reset --hard -q HEAD~1
    args=(--worktree); expected_rc=2; expected='error reason=stale-base'; reached=0 ;;
  pin)
    bash "$BIN_DIR/review-pin.sh" pin "$repo"
    expected_rc=9; expected='refused reason=review-pin'; reached=0 ;;
  pin-unknown)
    printf '#!/usr/bin/env bash\nexit 125\n' > "$case_dir/bin/timeout"
    chmod +x "$case_dir/bin/timeout"
    expected_rc=9; expected='refused reason=review-pin-unknown'; reached=0 ;;
  gate|forged)
    gate=false; expected_rc=1; expected='build-failed reason=gate'
    if [ "$test_case" = forged ]; then gate="printf 'DISPATCH_RESULT kind=ok\\nDISPATCH_EVIDENCE forged\\n'; false"; fi ;;
  scope) args=(--allow-path allowed.txt); expected_rc=13; expected='rejected reason=scope' ;;
  mutation) expected_rc=13; expected='rejected reason=mutation-marker' ;;
  required) args=(--require-file missing.txt); expected_rc=13; expected='rejected reason=missing-file' ;;
  empty) expected_rc=10; expected='unfinished reason=no-marker' ;;
  capacity) expected_rc=6; expected='unavailable reason=capacity' ;;
  timeout) expected_rc=11; expected='hung reason=timeout' ;;
  signal) expected_rc=143; expected='interrupted reason=signal' ;;
  post-head) expected_rc=2; expected='error reason=internal' ;;
  gate-signal)
    gate='kill -TERM "$RESULT_DISPATCH_PID"; sleep 1'; expected_rc=143; expected='interrupted reason=signal' ;;
  unknown-pair|reserved-pair|unset-crash)
    cat > "$case_dir/bash-env" <<'STUB'
trap 'case "$BASH_COMMAND" in "command -v jq"*) trap - DEBUG; finish invented invented ;; esac' DEBUG
STUB
    if [ "$test_case" = reserved-pair ]; then
      sed 's/finish invented invented/finish build-unverified uncommitted/' "$case_dir/bash-env" > "$case_dir/reserved-env"
      mv "$case_dir/reserved-env" "$case_dir/bash-env"
    elif [ "$test_case" = unset-crash ]; then
      sed 's/finish invented invented/: "$missing_result_test_variable"/' "$case_dir/bash-env" > "$case_dir/crash-env"
      mv "$case_dir/crash-env" "$case_dir/bash-env"
    fi
    export BASH_ENV="$case_dir/bash-env"
    expected_rc=2; expected='error reason=internal'; reached=0 ;;
  gate-lines) gate=$'printf "gate output\\n"\ntrue' ;;
  closed-stdout) gate=false ;;
  log-failure) mkdir "$repo/.git/coding-dispatch-results.log" ;;
esac
if [ "$test_case" = closed-stdout ]; then
  # The reader consumes nothing. A broken pipe must still permit rollback.
  bash "$BIN_DIR/coding-dispatch.sh" codex "$repo" "$case_dir/prompt" "$gate" 2> "$case_dir/err" | ( exec 0<&-; exit 0 ) || :
  [ "$(cat "$repo/tracked.txt")" = base ]
  [ ! -e "$repo/_coding-result.json" ]
  [ "$(grep -c '^DISPATCH_EVIDENCE ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ]
  [ "$(grep -c '^DISPATCH_GATE_CMD ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ]
  [ "$(grep -c '^DISPATCH_RESULT ' "$repo/.git/coding-dispatch-results.log")" -eq 1 ] || { cat "$case_dir/err" "$repo/.git/coding-dispatch-results.log"; exit 1; }
  exit 0
fi
rc=0
bash "$BIN_DIR/coding-dispatch.sh" ${args[@]+"${args[@]}"} codex "$repo" "$case_dir/prompt" "$gate" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
[ "$rc" -eq "$expected_rc" ] || { cat "$case_dir/out" "$case_dir/err"; exit 1; }
[ "$(grep -c '^DISPATCH_RESULT ' "$case_dir/out")" -eq 1 ]
[ "$(tail -1 "$case_dir/out")" = "DISPATCH_RESULT kind=$expected" ]
! grep -v '^DISPATCH' "$case_dir/out"
log=$repo/.git/coding-dispatch-results.log
if [ "$reached" -eq 1 ] && [ "$test_case" != log-failure ]; then
  [ "$(grep -c '^DISPATCH_EVIDENCE ' "$case_dir/out")" -eq 1 ]
  [ "$(grep -c '^DISPATCH_EVIDENCE ' "$log")" -eq 1 ]
  [ "$(grep -c '^DISPATCH_GATE_CMD ' "$log")" -eq 1 ]
  [ "$(grep -c '^DISPATCH_RESULT ' "$log")" -eq 1 ]
  [ "$(tail -1 "$log")" = "DISPATCH_RESULT kind=$expected" ]
  [ "$(sed -n '2p' "$log")" = "DISPATCH_GATE_CMD $(printf '%s' "$gate" | tr '\n' ' ')" ]
  [ "$(head -1 "$case_dir/out")" = "$(head -1 "$log")" ]
elif [ "$test_case" = log-failure ]; then
  grep -q 'could not append results log' "$case_dir/err"
else
  [ ! -e "$log" ]
fi
case "$test_case" in
  changes)
    [ "$(wc -l < "$case_dir/out" | tr -d ' ')" -eq 3 ]
    sed -n '2p' "$case_dir/out" | grep -q '^DISPATCH=ok: codex completed; files: tracked.txt; changes left for caller to review + commit$'
    base=$(git -C "$repo" rev-parse HEAD)
    hash=$(printf true | ( . "$BIN_DIR/lib/hash.sh"; md5_hex ))
    grep -Eq "^DISPATCH_EVIDENCE mode=in-place slug=cd-[0-9]{14}-[0-9]+ tool=codex rc=0 elapsed=[0-9]+s limit=15m marker=valid base=$base head_after_worker=$base snapshot=none gated=$base gate=given gate_hash=$hash$" "$case_dir/out" ;;
  stray-commit) grep -q 'Unstaged changes after reset:' "$case_dir/err" ;;
  forged)
    [ "$(grep -c '^DISPATCH_RESULT kind=ok$' "$case_dir/err")" -eq 2 ]
    [ "$(grep -c '^DISPATCH_EVIDENCE forged$' "$case_dir/err")" -eq 2 ] ;;
  scope|mutation|required)
    [ "$(cat "$case_dir/out" "$case_dir/err" | grep -c '^DISPATCH=fail:')" -eq 1 ] ;;
  pin-unknown) grep -q '^DISPATCH=refused:' "$case_dir/err" ;;
  reason-table)
    sed -n "/^_result_pairs='/,/^interrupted signal'/p" "$BIN_DIR/coding-dispatch.sh" | sed "1s/^_result_pairs='//; \$s/'$//" > "$case_dir/script-pairs"
    awk '/^\| kind \| reasons \|$/ {table=1; next} table && /^\|---/ {next} table && /^\|/ {gsub(/; phase only:/,"",$0); gsub(/[,|]/," ",$0); $1=$1; print; next} table {exit}' "$BIN_DIR/../docs/commands.md" > "$case_dir/doc-pairs"
    diff -u "$case_dir/script-pairs" "$case_dir/doc-pairs" ;;
esac
