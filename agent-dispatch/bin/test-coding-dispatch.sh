#!/usr/bin/env bash
set -uo pipefail
# Gate stubs read stdin to EOF, so an inherited open stdin would hang them.
exec </dev/null
unset RUN_TESTS_JOBS RUN_TESTS_TIMEOUT RUN_TESTS_KEEP_LOGS RUN_TESTS__PS_AVAILABLE
for run_tests_hook in ${!RUN_TESTS__TEST_@}; do unset "$run_tests_hook"; done
unset run_tests_hook
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
TMP="$(set -eu; scratch=$(mktemp -d "${TMPDIR:-/tmp}/coding-tests.XXXXXX"); [ -n "$scratch" ]; cd "$scratch"; pwd -P)"; trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP"
# shellcheck disable=SC1091
. "$SELF_DIR/lib/test-env-reset.sh"
# shellcheck disable=SC1091
. "$SELF_DIR/lib/hash.sh"
# shellcheck disable=SC1091
. "$SELF_DIR/lib/agy-models.sh"
reset_dispatch_env  # neutralize any operator-exported dispatch vars before the suite runs

# Explicit fixture controls for scrubbed dispatch children.
CODEX_LIMIT_FIXTURE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../test" && pwd)/fixture-codex-limit"
export CODEX_LIMIT_FIXTURE
export CODING_DISPATCH_PASS_ENV="CODEX_HOME CODEX_LIMIT_FIXTURE AGENT234 AGENT_INVOKED_FILE AGY_BRIEF_CAPTURE AGY_INVOKE_FILE CAPTURE_ENV CASE234 CD_TEST_AGENT_MARKER CD_TEST_WAVE5_ONLY EARLY_MARKER EARLY_PID GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GUARD_NAME GUARD_REAL_GIT GUARD_SCENARIO HUMAN_COPY_REAL_CAT MESSAGE_FILE MESSAGE_OUTCOME MESSAGE_REAL_PERL MODE234 PID234 REAL_TEE234 SIGNAL_COMMIT SIGNAL_GRACE_FILE SIGNAL_HELPER_FILE SIGNAL_PID_FILE SIGNAL_STUBBORN STUB_COMMIT TIMEOUT_ARGS_FILE"
export CODEX_HOME="$TMP/codex-home"
CD="$SELF_DIR/coding-dispatch.sh"
fail() { echo "FAIL: $1"; exit 1; }

# A stub agent on PATH that "does work": writes a file into the workdir, mimicking codex/agy.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
# args: exec --dangerously-... -C <workdir> -   ; find the workdir after -C
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
[ -z "${CD_TEST_AGENT_MARKER:-}" ] || touch "$CD_TEST_AGENT_MARKER"
echo "changed line" > "$wd/agent_made_this.txt"
if [ "${STUB_COMMIT:-0}" = 1 ] && [ -d "$wd/.git" ]; then
  git -C "$wd" add agent_made_this.txt
  git -C "$wd" commit -qm worker
fi
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"; export PATH="$TMP/bin:$PATH"

if [ "${CD_TEST_WAVE5_ONLY:-}" = 1 ]; then
 printf 'do the task\n' > "$TMP/prompt"
 eval "$(sed -n '/^# W5 scoped runner pins/,/^# W5 pins end/p' "$0")" || exit $?
 exit 0
fi

if [ "${1:-}" = --case ] && [ "${2:-}" = human-copy ]; then
  export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
  printf 'task\n' > "$TMP/prompt"
  mkdir "$TMP/cap234"
  eval "$(sed -n '/^new_parent() {/,/^}/p' "$0")"
  eval "$(sed -n '/^# Human-copy scoped cases begin/,/^# Human-copy scoped cases end/p' "$0")"
  exit $?
fi

# Worker-message scoped cases begin
# shellcheck disable=SC2030,SC2031 # Fixture environment changes stay in this subshell.
worker_message_cases() (
  export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
  mkdir -p "$TMP/message-bin"
  cat > "$TMP/message-bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=$PWD
while [ $# -gt 0 ]; do
  if [ "$1" = -C ]; then wd=$2; shift 2; else shift; fi
done
cat "$MESSAGE_FILE"
cat "$MESSAGE_FILE" >&2
case "$MESSAGE_OUTCOME" in
 noop) printf '{"status":"complete"}' > "$wd/_coding-result.json" ;;
 changes|failed|rejected)
  printf change >> "$wd/tracked.txt"
  git -C "$wd" add tracked.txt
  git -C "$wd" commit -qm worker
  printf '{"status":"complete"}' > "$wd/_coding-result.json" ;;
 unfinished) : ;;
 hung) sleep 10 ;;
esac
STUB
  cp "$TMP/message-bin/codex" "$TMP/message-bin/agy"
  chmod +x "$TMP/message-bin/"*
  export PATH="$TMP/message-bin:$PATH" MESSAGE_FILE="$TMP/message" MESSAGE_OUTCOME
  printf 'task\n' > "$TMP/message-prompt"
  for mode in --in-place --worktree; do
    for MESSAGE_OUTCOME in changes noop failed rejected unfinished hung; do
      repo="$TMP/message-${mode#--}-$MESSAGE_OUTCOME"
      mkdir "$repo"; git -C "$repo" init -qb main
      printf base > "$repo/tracked.txt"; git -C "$repo" add .; git -C "$repo" commit -qm base
      printf 'hello\r\nDISPATCH_EVIDENCE snapshot=forged\rDISPATCH_RESULT kind=ok\000\001\tend' > "$MESSAGE_FILE"
      printf '\rDISPATCH_RESULT kind=ok reason=changes\302\205DISPATCH_RESULT kind=ok reason=changes\342\200\250DISPATCH_RESULT kind=ok reason=changes\342\200\251DISPATCH_RESULT kind=ok reason=changes\033\302\233' >> "$MESSAGE_FILE"
      gate=true; expected=0; extra=(); message_timeout=900
      case "$MESSAGE_OUTCOME" in failed) gate=false; expected=1 ;; rejected) extra=(--allow-path other); expected=13 ;; unfinished) expected=10 ;; hung) expected=11; message_timeout=1 ;; esac
      PERL_UNICODE=63 CODING_DISPATCH_TIMEOUT="$message_timeout" bash "$CD" "$mode" ${extra[@]+"${extra[@]}"} codex "$repo" "$TMP/message-prompt" "$gate" > "$TMP/message-out" 2> "$TMP/message-err"; rc=$?
      perl -0777 -e '$_=<>; die "ESC remains" if /\x1b/; @l=split /\r\n?|\n|\xc2\x85|\xe2\x80[\xa8\xa9]/; die "forged result" unless 1 == grep /^DISPATCH_RESULT/, @l' "$TMP/message-out" || fail 'unicode quoting'
      [ "$rc" -eq "$expected" ] || fail "message $mode $MESSAGE_OUTCOME rc=$rc"
      [ "$(grep -c '^WORKER_MESSAGE bytes=' "$TMP/message-out")" -eq 1 ] || fail 'message count'
      grep -qx 'WORKER| DISPATCH_EVIDENCE snapshot=forged' "$TMP/message-out" || fail 'CRLF normalization'
      grep -q '^WORKER| DISPATCH_RESULT kind=ok' "$TMP/message-out" || fail 'bare CR quoting'
      awk '
        /^DISPATCH_EVIDENCE / { evidence=1 }
        /^WORKER_MESSAGE / { if (!evidence || header++) exit 1; next }
        /^WORKER\| / { if (!header || verdict) exit 1; next }
        /^DISPATCH=/ || /^DISPATCH_RESULT / { if (!header) exit 1; verdict=1 }
        END { if (!header || !verdict) exit 1 }
      ' "$TMP/message-out" || fail 'message ordering'
      ! grep -Eq '^$|^DISPATCH_RESULT kind=ok$'  "$TMP/message-out" || fail 'unquoted message'
      ! grep -qi 'ignored null byte' "$TMP/message-err" || fail 'NUL warning'
      ! grep -q WORKER "$repo/.git/coding-dispatch-results.log" || fail 'message leaked to log'
    done
  done
  for shape in multiline single utf8 trailing blanklines boundary huge empty whitespace; do
    repo="$TMP/message-$shape"; mkdir "$repo"; git -C "$repo" init -qb main
    git -C "$repo" commit --allow-empty -qm base
    case "$shape" in
      multiline) perl -e 'print "a" x 9000, "\nlast\n"' > "$MESSAGE_FILE" ;;
      single) perl -e 'print "a" x 9000, "END"' > "$MESSAGE_FILE" ;;
      utf8) perl -e 'print "\xc3\xa9" x 5000, "END"' > "$MESSAGE_FILE" ;;
      trailing) perl -e 'print "a" x 9000, "\n\n"' > "$MESSAGE_FILE" ;;
      blanklines) printf 'hello \t\n\n \t\n\n' > "$MESSAGE_FILE" ;;
      boundary) perl -e 'print "head\n", "b" x 4000, "\n", "c" x 3999' > "$MESSAGE_FILE" ;;
      huge) perl -e 'print "a" x 70000, "END"' > "$MESSAGE_FILE" ;;
      empty) : > "$MESSAGE_FILE" ;;
      whitespace) printf ' \t\n' > "$MESSAGE_FILE" ;;
    esac
    MESSAGE_OUTCOME=noop
    for agent in codex agy; do
      bash "$CD" --in-place "$agent" "$repo" "$TMP/message-prompt" true > "$TMP/message-out" 2> "$TMP/message-err" || fail "message $shape $agent"
      case "$shape" in
        multiline) grep -qx 'WORKER_MESSAGE bytes=9006 shown=4' "$TMP/message-out" || fail 'multiline sizes'; grep -qx 'WORKER| last' "$TMP/message-out" || fail 'multiline tail' ;;
        trailing) grep -qx 'WORKER_MESSAGE bytes=9002 shown=8000' "$TMP/message-out" || fail 'trailing blank sizes' ;;
        blanklines) grep -qx 'WORKER_MESSAGE bytes=13 shown=5' "$TMP/message-out" || fail 'trailing whitespace sizes'; grep -qx 'WORKER| hello' "$TMP/message-out" || fail 'trailing whitespace text' ;;
        boundary) grep -qx 'WORKER_MESSAGE bytes=8005 shown=8000' "$TMP/message-out" || fail 'line boundary sizes' ;;
        huge) grep -qx 'WORKER_MESSAGE bytes=70003 shown=8000' "$TMP/message-out" || fail 'huge sizes' ;;
        single) grep -qx 'WORKER_MESSAGE bytes=9003 shown=8000' "$TMP/message-out" || fail 'single sizes'; grep -q 'END$' "$TMP/message-out" || fail 'single tail' ;;
        utf8) grep -qx 'WORKER_MESSAGE bytes=10003 shown=7999' "$TMP/message-out" || fail 'UTF8 boundary' ;;
        *) grep -qx 'WORKER_MESSAGE none' "$TMP/message-out" || fail 'empty message' ;;
      esac
    done
  done
  mkdir "$TMP/no-perl"
  for command in bash git jq mkfifo paste cksum awk grep tail sed cut tr wc cat tee mktemp mkdir rm rmdir date sleep timeout md5 md5sum shasum head find sort uniq dirname basename touch chmod cp mv readlink stat dd env xargs expr ps kill; do
    executable=$(command -v "$command") || continue
    [ -f "$executable" ] || continue
    ln -s "$executable" "$TMP/no-perl/$command"
  done
  ln -s "$TMP/message-bin/codex" "$TMP/no-perl/codex"
  printf 'hello\n' > "$MESSAGE_FILE"
  PATH="$TMP/no-perl" bash "$CD" --in-place codex "$repo" "$TMP/message-prompt" true > "$TMP/message-out" 2> "$TMP/message-err" || { cat "$TMP/message-err"; fail 'no perl verdict'; }
  grep -q 'DISPATCH_RESULT kind=ok reason=noop' "$TMP/message-out" || fail 'no perl result'
  ! grep -q WORKER_MESSAGE "$TMP/message-out" || fail 'no perl block'
  ! grep -q 'perl.*not found' "$TMP/message-err" || fail 'no perl diagnostic'
  printf 'usage limit\033 reached\n' > "$MESSAGE_FILE"
  MESSAGE_OUTCOME=unfinished
  PATH="$TMP/no-perl" bash "$CD" --in-place codex "$repo" "$TMP/message-prompt" true > "$TMP/message-out" 2> "$TMP/message-err"; rc=$?
  [ "$rc" -eq 10 ] || fail 'no perl limit verdict'
  grep -q 'possible limit, not confirmed: usage limit reached' "$TMP/message-out" || fail 'no perl limit text'
  ! LC_ALL=C grep -q "$(printf '\033')" "$TMP/message-out" || fail 'no perl ESC remains'
  ! grep -q WORKER_MESSAGE "$TMP/message-out" || fail 'no perl limit block'
  echo 'test worker message quoting, outcomes and limits PASS'
)
worker_message_cases || exit $?
# Worker-message scoped cases end
if [ "${1:-}" = --case ] && [ "${2:-}" = worker-message ]; then exit 0; fi

# Build a NON-Go git repo (no go.mod).
REPO="$TMP/repo"; mkdir -p "$REPO"; git -C "$REPO" init -q
# shellcheck disable=SC2031 # The message fixture has its own environment.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
echo "base" > "$REPO/existing.txt"; git -C "$REPO" add -A; git -C "$REPO" commit -qm base
printf 'do the task\n' > "$TMP/prompt"

# Uncommitted in-place work is refused before the build and reverted.
bash "$CD" --in-place codex "$REPO" "$TMP/prompt" "false" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 12 ] || fail "uncommitted work on non-Go repo should exit 12, got $rc"
[ -f "$REPO/agent_made_this.txt" ] && fail "failing build should have reverted the agent's file"
echo "test 1 (uncommitted in-place work is reverted) PASS"

# 2. A passing build on a non-Go repo keeps completed worker changes.
git -C "$REPO" reset --hard -q HEAD; git -C "$REPO" clean -fdq
STUB_COMMIT=1 bash "$CD" --in-place codex "$REPO" "$TMP/prompt" "true" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail "passing --build-cmd should exit 0, got $rc"
[ -f "$REPO/agent_made_this.txt" ] || fail "passing build should KEEP the agent's file"
echo "test 2 (non-Go passing gate keeps work) PASS"

export STUB_COMMIT=1

# ============================ --worktree mode ============================
# Helper: a fresh parent repo with one tracked file + one commit (physical path).
new_parent() {
  local p="$1"; mkdir -p "$p"; git -C "$p" init -q
  echo base > "$p/tracked.txt"; git -C "$p" add -A; git -C "$p" commit -qm base
}

review_pin_marker() {
  printf '%s/review-pinned\n' "$(git -C "$1" rev-parse --absolute-git-dir)"
}

write_review_pin_marker() {
  local workdir="$1" label="$2" marker sha
  marker="$(review_pin_marker "$workdir")"
  sha="$(git -C "$workdir" rev-parse HEAD)"
  {
    printf 'sha=%s\n' "$sha"
    printf 'pinned_at=%s\n' "$(date +%s)"
    printf 'pid=%s\n' "$$"
    printf 'label=%s\n' "$label"
  } > "$marker"
}

expected_wt() {
  local p="$1" slug="$2"
  # Compute expected namespaced worktree path (matches new coding-dispatch.sh formula)
  local p_real p_bn p_hash
  p_real="$(cd "$p" && git rev-parse --show-toplevel)"
  p_bn=$(basename "$p_real" | tr -cs 'A-Za-z0-9_-' '_')
  p_hash=$(printf '%s' "$p_real" | md5_hex | cut -c1-8)
  printf '%s/.worktrees/%s_%s/%s\n' "$(cd "$p_real/.." && pwd -P)" "$p_bn" "$p_hash" "$slug"
}

new_parent_with_local_remote() {
  local p="$1" remote="$2"
  new_parent "$p"
  git -C "$p" branch -M main
  git init --bare -q "$remote"
  git -C "$p" remote add origin "$remote"
  git -C "$p" push -q -u origin main
  git --git-dir="$remote" symbolic-ref HEAD refs/heads/main
}

advance_local_remote_main() {
  local remote="$1" clone="$2"
  git clone -q "$remote" "$clone"
  git -C "$clone" config user.email t@t
  git -C "$clone" config user.name t
  printf 'remote ahead\n' >> "$clone/tracked.txt"
  git -C "$clone" add -A
  git -C "$clone" commit -qm "remote ahead"
  git -C "$clone" push -q origin main
}

make_invocation_codex_stub() {
  local d="$1"; mkdir -p "$d"
  cat > "$d/codex" <<'STUB'
#!/usr/bin/env bash
printf 'invoked\n' >> "$AGENT_INVOKED_FILE"
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "pin guard change" > "$wd/pin_guard_change.txt"
if [ -d "$wd/.git" ]; then git -C "$wd" add pin_guard_change.txt; git -C "$wd" commit -qm worker; fi
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
  chmod +x "$d/codex"
}

# #140: active review pins refuse dispatch before the agent can mutate the tree.
P_pin="$TMP/pin_active_parent"; new_parent "$P_pin"
pin_sha="$(git -C "$P_pin" rev-parse HEAD)"
write_review_pin_marker "$P_pin" "review one"
make_invocation_codex_stub "$TMP/pin_active_bin"
# shellcheck disable=SC2031 # The message fixture changes PATH only in its subshell.
old_path="$PATH"
AGENT_INVOKED_FILE="$TMP/pin_active.invoked" PATH="$TMP/pin_active_bin:$old_path" bash "$CD" --in-place codex "$P_pin" "$TMP/prompt" "true" >"$TMP/out_pin_active" 2>&1; rc=$?
PATH="$old_path"
[ "$rc" -eq 9 ] || { cat "$TMP/out_pin_active"; fail "#140 active review pin should exit 9, got $rc"; }
grep -q "$pin_sha" "$TMP/out_pin_active" || { cat "$TMP/out_pin_active"; fail "#140 active pin refusal should name pinned SHA $pin_sha"; }
grep -q "label=review one" "$TMP/out_pin_active" || { cat "$TMP/out_pin_active"; fail "#140 active pin refusal should name label"; }
grep -q "age=" "$TMP/out_pin_active" || { cat "$TMP/out_pin_active"; fail "#140 active pin refusal should name age"; }
grep -q "review-pin.sh release" "$TMP/out_pin_active" || { cat "$TMP/out_pin_active"; fail "#140 active pin refusal should print release command"; }
[ ! -e "$TMP/pin_active.invoked" ] || fail "#140 active pin should refuse before invoking the agent"
[ ! -e "$P_pin/pin_guard_change.txt" ] || fail "#140 active pin should refuse before mutating the tree"
echo "test #140 active review pin refuses dispatch before agent PASS"

# #140 negative: the same dispatch shape succeeds when no review pin exists.
P_unpin="$TMP/pin_negative_parent"; new_parent "$P_unpin"
make_invocation_codex_stub "$TMP/pin_negative_bin"
old_path="$PATH"
AGENT_INVOKED_FILE="$TMP/pin_negative.invoked" PATH="$TMP/pin_negative_bin:$old_path" bash "$CD" --in-place codex "$P_unpin" "$TMP/prompt" "true" >"$TMP/out_pin_negative" 2>&1; rc=$?
PATH="$old_path"
[ "$rc" -eq 0 ] || { cat "$TMP/out_pin_negative"; fail "#140 unpinned dispatch should succeed, got $rc"; }
[ -e "$TMP/pin_negative.invoked" ] || fail "#140 unpinned dispatch should invoke the agent"
[ -f "$P_unpin/pin_guard_change.txt" ] || fail "#140 unpinned dispatch should keep the agent change"
echo "test #140 unpinned dispatch still succeeds PASS"

# A packaged caller without review-pin.sh retains the optional pin check.
missing_pin_bin="$TMP/missing-pin-bin"; mkdir -p "$missing_pin_bin"
cp "$CD" "$SELF_DIR/gate-run.sh" "$missing_pin_bin/"
cp -R "$SELF_DIR/lib" "$missing_pin_bin/lib"
[ ! -e "$missing_pin_bin/review-pin.sh" ] || fail "missing-pin fixture unexpectedly has helper"
P_missing_pin="$TMP/missing_pin_parent"; new_parent "$P_missing_pin"
CODING_DISPATCH_PREAMBLE="$SELF_DIR/../docs/dispatch-preamble.md" AGENT_INVOKED_FILE="$TMP/missing_pin.invoked" PATH="$TMP/pin_negative_bin:$PATH" bash "$missing_pin_bin/coding-dispatch.sh" --in-place codex "$P_missing_pin" "$TMP/prompt" true >"$TMP/out_missing_pin" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_missing_pin"; fail "missing review-pin.sh should proceed, got $rc"; }
[ -e "$TMP/missing_pin.invoked" ] && [ -f "$P_missing_pin/pin_guard_change.txt" ] || fail "missing review-pin.sh should allow agent changes"
echo "test missing review-pin.sh dispatch proceeds PASS"

# #140 stale pins fall through: status removes the stale marker and dispatch proceeds.
P_stale="$TMP/pin_stale_parent"; new_parent "$P_stale"
stale_marker="$(review_pin_marker "$P_stale")"
stale_sha="$(git -C "$P_stale" rev-parse HEAD)"
stale_time="$(( $(date +%s) - 10 ))"
{
  printf 'sha=%s\n' "$stale_sha"
  printf 'pinned_at=%s\n' "$stale_time"
  printf 'pid=%s\n' "$$"
  printf 'label=%s\n' "stale review"
} > "$stale_marker"
make_invocation_codex_stub "$TMP/pin_stale_bin"
old_path="$PATH"
DISPATCH_REVIEW_PIN_TTL_SECS=1 AGENT_INVOKED_FILE="$TMP/pin_stale.invoked" PATH="$TMP/pin_stale_bin:$old_path" bash "$CD" --in-place codex "$P_stale" "$TMP/prompt" "true" >"$TMP/out_pin_stale" 2>&1; rc=$?
PATH="$old_path"
[ "$rc" -eq 0 ] || { cat "$TMP/out_pin_stale"; fail "#140 stale pin should not block dispatch, got $rc"; }
[ -e "$TMP/pin_stale.invoked" ] || fail "#140 stale pin should allow agent invocation"
[ ! -e "$stale_marker" ] || fail "#140 stale pin marker should be removed by status"
echo "test #140 stale review pin is removed and dispatch proceeds PASS"

# #140: --worktree mode is also refused against a pinned parent before any worktree is created.
P_pin_wt="$TMP/pin_worktree_parent"; new_parent "$P_pin_wt"
pin_wt_sha="$(git -C "$P_pin_wt" rev-parse HEAD)"
write_review_pin_marker "$P_pin_wt" "worktree review"
make_invocation_codex_stub "$TMP/pin_worktree_bin"
old_path="$PATH"
AGENT_INVOKED_FILE="$TMP/pin_worktree.invoked" PATH="$TMP/pin_worktree_bin:$old_path" CODING_DISPATCH_WORKTREE="pinWt" bash "$CD" --worktree codex "$P_pin_wt" "$TMP/prompt" "true" >"$TMP/out_pin_worktree" 2>&1; rc=$?
PATH="$old_path"
[ "$rc" -eq 9 ] || { cat "$TMP/out_pin_worktree"; fail "#140 --worktree active pin should exit 9, got $rc"; }
grep -q "$pin_wt_sha" "$TMP/out_pin_worktree" || { cat "$TMP/out_pin_worktree"; fail "#140 --worktree refusal should name pinned SHA $pin_wt_sha"; }
[ ! -e "$TMP/pin_worktree.invoked" ] || fail "#140 --worktree active pin should refuse before invoking the agent"
WT_PIN="$(expected_wt "$P_pin_wt" pinWt)"
[ ! -e "$WT_PIN" ] || fail "#140 --worktree active pin should refuse before creating worktree $WT_PIN"
echo "test #140 --worktree active review pin refuses dispatch PASS"

make_env_codex_stub() {
  local d="$1"; mkdir -p "$d"
  cat > "$d/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
env > "$CAPTURE_ENV"
echo "env capture change $(date +%s)$RANDOM" >> "$wd/env_capture.txt"
if [ -d "$wd/.git" ]; then git -C "$wd" add env_capture.txt; git -C "$wd" commit -qm worker; fi
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
  chmod +x "$d/codex"
}

# The variable NAMES the child saw, minus the ones that legitimately differ between two runs
# in two different directories. Used to prove the dispatcher injects nothing of its own.
child_env_names() {
  sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)=.*/\1/p' "$1" \
    | grep -Ev '^(PWD|OLDPWD|SHLVL|_|CAPTURE_ENV|PATH|TMPDIR)$' | sort -u
}

# CODING_DISPATCH_CHILD_ENV: the caller names the variables, the dispatcher only forwards them.
P_ce1="$TMP/childenv_one"; new_parent "$P_ce1"
make_env_codex_stub "$TMP/childenv_one_bin"
env -u REPO_LEDGER -u REPO_MODE CAPTURE_ENV="$TMP/childenv_one.env" PATH="$TMP/childenv_one_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV="REPO_LEDGER=off REPO_MODE=ci" \
  bash "$CD" --in-place codex "$P_ce1" "$TMP/prompt" "true" >"$TMP/out_childenv_one" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_one"; fail "child-env: dispatch should exit 0, got $rc"; }
grep -q '^REPO_LEDGER=off$' "$TMP/childenv_one.env" || { cat "$TMP/out_childenv_one"; fail "child-env: REPO_LEDGER=off did not reach the dispatched agent"; }
grep -q '^REPO_MODE=ci$' "$TMP/childenv_one.env" || { cat "$TMP/out_childenv_one"; fail "child-env: the second KEY=VALUE pair did not reach the dispatched agent"; }
echo "test child-env 1 (CODING_DISPATCH_CHILD_ENV reaches the dispatched agent) PASS"

# Unset hook => the child environment is untouched.
P_ce2="$TMP/childenv_two"; new_parent "$P_ce2"
make_env_codex_stub "$TMP/childenv_two_bin"
env -u REPO_LEDGER -u REPO_MODE CAPTURE_ENV="$TMP/childenv_two.env" PATH="$TMP/childenv_two_bin:$PATH" \
  bash "$CD" --in-place codex "$P_ce2" "$TMP/prompt" "true" >"$TMP/out_childenv_two" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_two"; fail "child-env: control dispatch should exit 0, got $rc"; }
! grep -q '^REPO_LEDGER=' "$TMP/childenv_two.env" || fail "child-env: nothing should be exported when CODING_DISPATCH_CHILD_ENV is unset"
echo "test child-env 2 (no hook set => child environment untouched) PASS"

# No per-repo auto-detection survives: two repos with different names and different contents
# must hand the agent the SAME set of environment variable names. A hard-coded "if this repo
# looks like X, pin variable Y" branch (the retired special case) shows up here as a diff.
P_ce3="$TMP/childenv_shaped_repo"; new_parent "$P_ce3"
mkdir -p "$P_ce3/run"; printf '# a runner\n' > "$P_ce3/run/audit.py"
git -C "$P_ce3" add -A; git -C "$P_ce3" commit -qm "add a runner-shaped file"
make_env_codex_stub "$TMP/childenv_three_bin"
env -u REPO_LEDGER -u REPO_MODE CAPTURE_ENV="$TMP/childenv_three.env" PATH="$TMP/childenv_three_bin:$PATH" \
  bash "$CD" --in-place codex "$P_ce3" "$TMP/prompt" "true" >"$TMP/out_childenv_three" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_three"; fail "child-env: shaped-repo dispatch should exit 0, got $rc"; }
child_env_names "$TMP/childenv_two.env" > "$TMP/childenv_names_plain"
child_env_names "$TMP/childenv_three.env" > "$TMP/childenv_names_shaped"
diff -u "$TMP/childenv_names_plain" "$TMP/childenv_names_shaped" >"$TMP/childenv_names.diff" 2>&1 \
  || { cat "$TMP/childenv_names.diff"; fail "child-env: the dispatcher injected a repo-specific variable — per-repo auto-detection is back"; }
echo "test child-env 3 (no per-repo auto-detection remains) PASS"

# Malformed entries are reported and skipped; well-formed ones in the same list still land.
P_ce4="$TMP/childenv_four"; new_parent "$P_ce4"
make_env_codex_stub "$TMP/childenv_four_bin"
env -u REPO_LEDGER CAPTURE_ENV="$TMP/childenv_four.env" PATH="$TMP/childenv_four_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV="NOTAPAIR 9BAD=x REPO_LEDGER=off" \
  bash "$CD" --in-place codex "$P_ce4" "$TMP/prompt" "true" >"$TMP/out_childenv_four" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_four"; fail "child-env: a malformed entry must not fail the dispatch, got rc=$rc"; }
grep -qF "entry 1 ignored (expected KEY=VALUE)" "$TMP/out_childenv_four" || { cat "$TMP/out_childenv_four"; fail "child-env: a non-KEY=VALUE entry should be reported"; }
grep -qF "entry 2 has an invalid variable name" "$TMP/out_childenv_four" || { cat "$TMP/out_childenv_four"; fail "child-env: an invalid variable name should be reported"; }
grep -q '^REPO_LEDGER=off$' "$TMP/childenv_four.env" || { cat "$TMP/out_childenv_four"; fail "child-env: a well-formed pair alongside malformed ones should still be exported"; }
echo "test child-env 4 (malformed entries reported + skipped) PASS"

# child-env 5: the split must NOT be subject to pathname expansion. `for _kv in $VAR` globs,
# so the repo's own contents rewrite the caller's value: with a file named `MSG=hi` in the
# workdir, `MSG=h?` silently becomes `MSG=hi`, and a bare `*` fans out into one bogus entry
# per file. Assert on what the CHILD saw, and on the absence of the fan-out warnings.
P_ce5="$TMP/childenv_glob"; new_parent "$P_ce5"
: > "$P_ce5/MSG=hi"; : > "$P_ce5/decoy_one"; : > "$P_ce5/decoy_two"
git -C "$P_ce5" add -A; git -C "$P_ce5" commit -qm "files that a glob would match"
make_env_codex_stub "$TMP/childenv_five_bin"
env -u MSG CAPTURE_ENV="$TMP/childenv_five.env" PATH="$TMP/childenv_five_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV="MSG=h?" \
  bash "$CD" --in-place codex "$P_ce5" "$TMP/prompt" "true" >"$TMP/out_childenv_five" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_five"; fail "child-env glob: dispatch should exit 0, got $rc"; }
grep -q '^MSG=h?$' "$TMP/childenv_five.env" || { grep '^MSG=' "$TMP/childenv_five.env" || true; fail "child-env glob: the value was rewritten by pathname expansion (a file in the workdir changed what the agent saw)"; }
echo "test child-env 5 (no pathname expansion: value survives a matching filename) PASS"

# A bare glob must stay one malformed entry, not one per file in the workdir.
git -C "$P_ce5" reset --hard -q HEAD; git -C "$P_ce5" clean -fdq
env -u MSG CAPTURE_ENV="$TMP/childenv_six.env" PATH="$TMP/childenv_five_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV="KEEP=1 *" \
  bash "$CD" --in-place codex "$P_ce5" "$TMP/prompt" "true" >"$TMP/out_childenv_six" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_six"; fail "child-env glob: bare-glob dispatch should exit 0, got $rc"; }
grep -q '^KEEP=1$' "$TMP/childenv_six.env" || fail "child-env glob: the well-formed pair alongside a bare glob was lost"
grep -qF "ignoring 'decoy_one'" "$TMP/out_childenv_six" && { cat "$TMP/out_childenv_six"; fail "child-env glob: a bare '*' fanned out into the workdir's filenames"; }
[ "$(grep -c "CODING_DISPATCH_CHILD_ENV: entry" "$TMP/out_childenv_six")" -eq 1 ] || { cat "$TMP/out_childenv_six"; fail "child-env glob: expected exactly one malformed-entry warning for the bare glob"; }
echo "test child-env 6 (bare glob stays one entry, no fan-out) PASS"

# child-env 7: a value with a space is truncated at the space by the format. The warning must
# say so AND name the key whose value was cut — "ignoring 'world'" alone hides the real damage.
git -C "$P_ce5" reset --hard -q HEAD; git -C "$P_ce5" clean -fdq
env -u MSG CAPTURE_ENV="$TMP/childenv_seven.env" PATH="$TMP/childenv_five_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV="MSG=hello world" \
  bash "$CD" --in-place codex "$P_ce5" "$TMP/prompt" "true" >"$TMP/out_childenv_seven" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_childenv_seven"; fail "child-env truncation: dispatch should exit 0, got $rc"; }
grep -q '^MSG=hello$' "$TMP/childenv_seven.env" || fail "child-env truncation: MSG should have been set to the text before the space"
grep -qF "values cannot contain whitespace" "$TMP/out_childenv_seven" || { cat "$TMP/out_childenv_seven"; fail "child-env truncation: the warning does not explain that the value was cut at whitespace"; }
grep -qF "MSG was set to" "$TMP/out_childenv_seven" || { cat "$TMP/out_childenv_seven"; fail "child-env truncation: the warning does not name the KEY whose value was truncated"; }
echo "test child-env 7 (truncated value names the key it belonged to) PASS"

# Rejected keys and a cut value must never reach either diagnostic stream.
P_ce8="$TMP/childenv_redacted"; new_parent "$P_ce8"
env CAPTURE_ENV="$TMP/childenv_eight.env" PATH="$TMP/childenv_five_bin:$PATH" \
  CODING_DISPATCH_CHILD_ENV='GOOD=1 BAD-KEY=dummy-secret-value =dummy-secret-value TOKEN=Bearer dummy-secret-value' \
  bash "$CD" --in-place codex "$P_ce8" "$TMP/prompt" true >"$TMP/out_childenv_eight" 2>"$TMP/err_childenv_eight"; rc=$?
[ "$rc" -eq 0 ] || fail 'child-env redaction dispatch failed'
for position in 2 3; do
  grep -qF "CODING_DISPATCH_CHILD_ENV: entry $position has an invalid variable name" "$TMP/out_childenv_eight" "$TMP/err_childenv_eight" || fail 'child-env invalid position missing'
done
grep -qF 'entry 5 ignored (expected KEY=VALUE)' "$TMP/out_childenv_eight" "$TMP/err_childenv_eight" || fail 'child-env tail position missing'
grep -qF 'TOKEN was set to' "$TMP/out_childenv_eight" "$TMP/err_childenv_eight" || fail 'child-env cut key missing'
if grep -qE 'dummy-secret-value|BAD-KEY|Bearer' "$TMP/out_childenv_eight" "$TMP/err_childenv_eight"; then fail 'child-env input echoed'; fi
echo 'test child-env 8 (source and position without rejected input) PASS'

# (a) worktree created OUTSIDE the parent checkout; agent's file lands INSIDE it; contract emitted.
P="$TMP/wtA"; new_parent "$P"
CODING_DISPATCH_WORKTREE="slugA" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >"$TMP/outA" 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail "(a) --worktree success should exit 0, got $rc"
WT="$(expected_wt "$P" slugA)"
[ -d "$WT" ] || fail "(a) worktree should exist at $WT (sibling .worktrees, outside the checkout)"
[ ! -e "$P/.worktrees" ] || fail "(a) .worktrees must NOT be inside the parent checkout"
[ -f "$WT/agent_made_this.txt" ] || fail "(a) agent's file should be inside the worktree"
[ ! -f "$P/agent_made_this.txt" ] || fail "(a) agent's file must NOT be in the parent checkout"
# Output now emits both worktree_ns= (new) and worktree= (deprecation alias); check both
grep -q "DISPATCH=ok worktree_ns=$WT" "$TMP/outA" || { cat "$TMP/outA"; fail "(a) worktree_ns= missing from success contract"; }
grep -q "worktree=$WT" "$TMP/outA" || { cat "$TMP/outA"; fail "(a) worktree= deprecation alias missing from success contract"; }
grep -qE "branch=slugA .*head=[0-9a-f]" "$TMP/outA" || { cat "$TMP/outA"; fail "(a) branch/head missing from success contract"; }
grep -qE "base_sha=[0-9a-f]{7,}" "$TMP/outA" || { cat "$TMP/outA"; fail "(a) base_sha missing from success contract"; }
grep -qE "head=[0-9a-f]{7,}" "$TMP/outA" || fail "(a) contract should carry a real SHA"
grep -q "DISPATCH_BASE base_ref=HEAD base_sha=" "$TMP/outA" || { cat "$TMP/outA"; fail "(a) resolved base line should print on --worktree run"; }
echo "test (a) worktree created outside + dispatch inside PASS"

# (c) success leaves the branch (no auto-merge): branch ref exists, parent HEAD unchanged.
git -C "$P" show-ref --verify --quiet refs/heads/slugA || fail "(c) branch slugA should exist after success"
echo "test (c) success leaves branch, no auto-merge PASS"

# (a2) --base <ref> creates the isolated worktree from that ref, not the parent HEAD.
P_base="$TMP/wt_base_parent"; new_parent "$P_base"
base_sha="$(git -C "$P_base" rev-parse HEAD)"
git -C "$P_base" branch base_for_dispatch "$base_sha"
printf 'newer local head\n' >> "$P_base/tracked.txt"
git -C "$P_base" add -A
git -C "$P_base" commit -qm "advance parent head"
CODING_DISPATCH_WORKTREE="slugBase" bash "$CD" --worktree --base base_for_dispatch codex "$P_base" "$TMP/prompt" "true" >"$TMP/out_base" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_base"; fail "--base dispatch should succeed, got $rc"; }
WT_BASE="$(expected_wt "$P_base" slugBase)"
[ "$(git -C "$WT_BASE" rev-parse HEAD)" = "$base_sha" ] || fail "--base worktree HEAD should be $base_sha, got $(git -C "$WT_BASE" rev-parse HEAD)"
grep -q "DISPATCH_BASE base_ref=base_for_dispatch" "$TMP/out_base" || { cat "$TMP/out_base"; fail "--base should print resolved base ref"; }
grep -q "base_sha=$(git -C "$P_base" rev-parse --short "$base_sha")" "$TMP/out_base" || { cat "$TMP/out_base"; fail "--base short SHA missing from output/contract"; }
echo "test --base creates worktree at requested ref PASS"

# (a2b) Invalid --base dies with a clear ref-resolution error.
P_bad_base="$TMP/wt_bad_base_parent"; new_parent "$P_bad_base"
CODING_DISPATCH_WORKTREE="slugBadBase" bash "$CD" --worktree --base does-not-exist codex "$P_bad_base" "$TMP/prompt" "true" >"$TMP/out_bad_base" 2>&1; rc=$?
[ "$rc" -eq 2 ] || { cat "$TMP/out_bad_base"; fail "invalid --base should exit 2, got $rc"; }
grep -q "invalid --base ref: does-not-exist" "$TMP/out_bad_base" || { cat "$TMP/out_bad_base"; fail "invalid --base should name the bad ref"; }
[ ! -e "$(expected_wt "$P_bad_base" slugBadBase)" ] || fail "invalid --base should fail before creating a worktree"
echo "test invalid --base ref fails clearly PASS"

# (a3) A base behind its existing local upstream tracking ref fails closed and names the count.
P_stale_base="$TMP/wt_stale_base_parent"; R_stale_base="$TMP/wt_stale_base_remote.git"
new_parent_with_local_remote "$P_stale_base" "$R_stale_base"
advance_local_remote_main "$R_stale_base" "$TMP/wt_stale_base_remote_clone"
git -C "$P_stale_base" fetch -q origin main
CODING_DISPATCH_WORKTREE="slugStaleBase" bash "$CD" --worktree codex "$P_stale_base" "$TMP/prompt" "true" >"$TMP/out_stale_base" 2>&1; rc=$?
[ "$rc" -eq 2 ] || { cat "$TMP/out_stale_base"; fail "stale local base should fail closed with rc 2, got $rc"; }
grep -q "behind last fetched origin/main by 1 commit" "$TMP/out_stale_base" || { cat "$TMP/out_stale_base"; fail "stale local base message should name count and last-fetched ref"; }
grep -q "fetch+rebase, pass --base, or pass --allow-stale-base" "$TMP/out_stale_base" || { cat "$TMP/out_stale_base"; fail "stale local base message should name remediations"; }
[ ! -e "$(expected_wt "$P_stale_base" slugStaleBase)" ] || fail "stale base refusal should happen before worktree creation"
echo "test stale worktree base fails closed against local tracking ref PASS"

# (a4) --allow-stale-base permits the same stale base but still reports staleness.
CODING_DISPATCH_WORKTREE="slugStaleAllowed" bash "$CD" --worktree --allow-stale-base codex "$P_stale_base" "$TMP/prompt" "true" >"$TMP/out_stale_allowed" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_stale_allowed"; fail "--allow-stale-base should proceed on stale base, got $rc"; }
grep -q "DISPATCH_BASE_STALE" "$TMP/out_stale_allowed" || { cat "$TMP/out_stale_allowed"; fail "--allow-stale-base should still print staleness"; }
grep -q "behind=1" "$TMP/out_stale_allowed" || { cat "$TMP/out_stale_allowed"; fail "--allow-stale-base staleness should name commit count"; }
grep -q "DISPATCH=ok" "$TMP/out_stale_allowed" || { cat "$TMP/out_stale_allowed"; fail "--allow-stale-base should complete dispatch"; }
echo "test --allow-stale-base proceeds but reports staleness PASS"

# (a5) No upstream configured is stated plainly and proceeds without claiming freshness.
P_no_upstream="$TMP/wt_no_upstream_parent"; new_parent "$P_no_upstream"
CODING_DISPATCH_WORKTREE="slugNoUpstream" bash "$CD" --worktree codex "$P_no_upstream" "$TMP/prompt" "true" >"$TMP/out_no_upstream" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_no_upstream"; fail "no-upstream worktree dispatch should proceed, got $rc"; }
grep -q "status=no-upstream" "$TMP/out_no_upstream" || { cat "$TMP/out_no_upstream"; fail "no-upstream dispatch should state no upstream"; }
! grep -qi "fresh" "$TMP/out_no_upstream" || { cat "$TMP/out_no_upstream"; fail "no-upstream dispatch must not claim freshness"; }
echo "test no-upstream worktree base proceeds without freshness claim PASS"

# (b) a tracked-but-uncommitted change in the PARENT survives a FAILED dispatch, byte-identical.
P="$TMP/wtB"; new_parent "$P"
echo "uncommitted edit" >> "$P/tracked.txt"     # dirty parent (a concurrent session's work)
before_status="$(git -C "$P" status --porcelain)"; before_head="$(git -C "$P" rev-parse HEAD)"
before_file="$(cat "$P/tracked.txt")"
bash "$CD" --in-place codex "$P" "$TMP/prompt" true >"$TMP/out_dirty" 2>"$TMP/err_dirty"; rc=$?
[ "$rc" -eq 2 ] && [ "$(tail -1 "$TMP/out_dirty")" = "DISPATCH_RESULT kind=error reason=worktree-dirty" ] || fail "dirty tree result reason"
CODING_DISPATCH_WORKTREE="slugB" bash "$CD" --worktree codex "$P" "$TMP/prompt" "false" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] || fail "(b) failing gate should exit 1, got $rc"
[ "$(git -C "$P" status --porcelain)" = "$before_status" ] || fail "(b) parent status changed across a failed dispatch"
[ "$(git -C "$P" rev-parse HEAD)" = "$before_head" ] || fail "(b) parent HEAD moved across a failed dispatch"
[ "$(cat "$P/tracked.txt")" = "$before_file" ] || fail "(b) parent's uncommitted edit was clobbered"
echo "test (b) parent uncommitted work survives failed dispatch PASS"

# build failure SALVAGES the worktree diff (does not remove it).
WT="$(expected_wt "$P" slugB)"
[ -d "$WT" ] || fail "(salvage) failed dispatch should leave the worktree for salvage"
[ -f "$WT/agent_made_this.txt" ] || fail "(salvage) salvaged diff should remain in worktree"
echo "test (salvage on failure) PASS"

# (clobber) a pre-existing branch that is NOT our active worktree → fail-loud (exit 2).
P="$TMP/wtC"; new_parent "$P"
git -C "$P" branch slugX
CODING_DISPATCH_WORKTREE="slugX" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >"$TMP/out_clobber" 2>"$TMP/err_clobber"; rc=$?
[ "$(tail -1 "$TMP/out_clobber")" = "DISPATCH_RESULT kind=error reason=branch-exists" ] || fail "clobber result reason"
[ "$rc" -eq 2 ] || fail "(clobber) pre-existing branch should fail-loud (exit 2), got $rc"
echo "test (clobber guard fails loud) PASS"

# The fingerprint runs after worktree creation, before the main signal trap.
mkdir -p "$TMP/earlybin"
cat > "$TMP/earlybin/shasum" <<'STUB'
#!/usr/bin/env bash
echo "$$" > "$EARLY_PID"
touch "$EARLY_MARKER"
# Bash defers the trap until the foreground fingerprint completes.
exec sleep 3
STUB
chmod +x "$TMP/earlybin/shasum"
P="$TMP/early-parent"; new_parent "$P"
WT="$(expected_wt "$P" early-worker)"
PATH="$TMP/earlybin:$PATH" EARLY_PID="$TMP/early.pid" EARLY_MARKER="$TMP/early.marker"   CODING_DISPATCH_WORKTREE=early-worker bash "$CD" --worktree codex "$P" "$TMP/prompt" true >"$TMP/early.out" 2>&1 &
disp_pid=$!
for ((i=0; i<100; i++)); do
  [ ! -f "$TMP/early.marker" ] || break
  sleep 0.1
done
[ -f "$TMP/early.marker" ] || fail "early fingerprint did not start"
kill -TERM "$disp_pid"
early_deadline=$((SECONDS + 24))
while kill -0 "$disp_pid" 2>/dev/null; do
  if [ "$SECONDS" -ge "$early_deadline" ]; then
    kill -KILL "$disp_pid" "$(cat "$TMP/early.pid")" 2>/dev/null || true
    wait "$disp_pid" 2>/dev/null
    fail "early interruption hung"
  fi
  sleep 0.1
done
wait "$disp_pid"; rc=$?
early_orphan=0
if kill -0 "$(cat "$TMP/early.pid")" 2>/dev/null; then
  kill -KILL "$(cat "$TMP/early.pid")" 2>/dev/null || true
  early_orphan=1
fi
[ "$early_orphan" = 0 ] || fail "early interruption orphaned fingerprint"
[ "$rc" -eq 143 ] || fail "early signal exit was $rc"
[ -d "$WT" ] || fail "named early worktree must remain"
git -C "$P" worktree list --porcelain | grep -Fxq "worktree $WT" || fail "named registration missing"
grep -Fq "worktree kept at $WT" "$TMP/early.out" || fail "early retention message missing"
echo "test early-window TERM keeps named empty worktree PASS"

# Private PATH deliberately excludes timeout/gtimeout on every platform.
mkdir -p "$TMP/no-timeout-bin"
# Bounded pin status must remain available on the timeout-free PATH.
for utility in chmod mkfifo tee git bash basename dirname tr cut mkdir rm sed paste mktemp cat cksum awk wc head sleep cp cmp mv diff grep find date tail sort uniq touch jq; do
  ln -s "$(command -v "$utility")" "$TMP/no-timeout-bin/$utility"
done
for utility in md5 md5sum openssl; do
  utility_path="$(command -v "$utility" || true)"
  [ -z "$utility_path" ] || ln -s "$utility_path" "$TMP/no-timeout-bin/$utility"
done
# Disable only the timer probe; message rendering still needs stock Perl.
MESSAGE_REAL_PERL=$(command -v perl); export MESSAGE_REAL_PERL
cat > "$TMP/no-timeout-bin/perl" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != -MPOSIX ] || exit 1
exec "$MESSAGE_REAL_PERL" "$@"
STUB
chmod +x "$TMP/no-timeout-bin/perl"
signal_launcher=()
if command -v perl >/dev/null 2>&1; then
  signal_launcher=("$(command -v perl)" -e '$SIG{INT}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV')
fi

# (d) a TERM to the dispatch SCRIPT mid-run fires the trap and removes the fresh empty worktree.
mkdir -p "$TMP/slowbin"
printf '#!/usr/bin/env bash\nsleep 5\n' > "$TMP/slowbin/codex"; chmod +x "$TMP/slowbin/codex"
P="$TMP/wtD"; new_parent "$P"
PATH="$TMP/slowbin:$PATH" CODING_DISPATCH_WORKTREE="slugD" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >"$TMP/out_wtD" 2>&1 &
disp_pid=$!
WT="$(expected_wt "$P" slugD)"
for _ in $(seq 1 100); do [ -d "$WT" ] && break; sleep 0.1; done
[ -d "$WT" ] || fail "(d) worktree should be created before signaling"
for _ in $(seq 1 100); do grep -q "dispatching to codex" "$TMP/out_wtD" 2>/dev/null && break; sleep 0.1; done
grep -q "dispatching to codex" "$TMP/out_wtD" || { cat "$TMP/out_wtD"; fail "(d) dispatch should reach agent invocation before signaling"; }
kill -TERM "$disp_pid" 2>/dev/null
wait "$disp_pid"; rc=$?
[ "$rc" -eq 143 ] || fail "(d) dispatch should exit 143 on TERM, got $rc"
[ -d "$WT" ] || fail "(d) named empty worktree must remain"
echo "test (d) TERM fires trap, keeps named empty worktree PASS"

# TERM must stop the live worker before reverting or salvaging its output.
mkdir -p "$TMP/signalbin"
cat > "$TMP/signalbin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""
while [ $# -gt 0 ]; do
  if [ "$1" = -C ]; then wd="$2"; shift 2; else shift; fi
done
cd "$wd" || exit 1
if [ "${SIGNAL_STUBBORN:-0}" = 4 ]; then
  trap 'exit 0' TERM
  bash -c 'trap "" TERM INT HUP; echo "$$" > "$SIGNAL_HELPER_FILE"; while :; do sleep .1; done' &
  echo "$$" > "$SIGNAL_PID_FILE"
  while :; do sleep .1; done
fi
echo interrupted > signal-work.txt
if [ "${SIGNAL_COMMIT:-0}" = 1 ]; then
  git add signal-work.txt
  git commit -qm 'worker checkpoint'
fi
if [ "${SIGNAL_STUBBORN:-0}" = 3 ]; then
  trap 'sleep 1; echo finished > "$SIGNAL_GRACE_FILE"; exit 0' TERM
  echo "$$" > "$SIGNAL_PID_FILE"
  while :; do sleep 0.1; done
fi
echo "$$" > "$SIGNAL_PID_FILE"
if [ "${SIGNAL_STUBBORN:-0}" = 1 ]; then
  trap '' TERM
  bash -c 'trap "" TERM; echo "$$" > "$SIGNAL_HELPER_FILE"; while :; do echo helper >> signal-helper.txt; sleep 0.1; done' &
  while :; do echo worker >> signal-work.txt; sleep 0.1; done
fi
if [ "${SIGNAL_STUBBORN:-0}" = 2 ]; then
  trap '' TERM
  while :; do echo worker >> signal-work.txt; sleep 0.1; done
fi
exec sleep 30
STUB
chmod +x "$TMP/signalbin/codex"
for signal_mode in inplace worktree tdd worktree-commit fallback worktree-commit-clean grace grace-fallback int; do
  if [ "${#signal_launcher[@]}" -eq 0 ] && { [ "$signal_mode" = int ] || [ "$signal_mode" = worktree ]; }; then
    echo "SKIP $signal_mode signal reset requires perl"
    continue
  fi
  P="$TMP/signal-$signal_mode"; new_parent "$P"
  signal_args=(--in-place)
  signal_slug=""
  signal_target="$P"
  if [ "$signal_mode" = worktree ] || [ "$signal_mode" = worktree-commit ] || [ "$signal_mode" = worktree-commit-clean ]; then
    signal_args=(--worktree)
    signal_slug=signal-worker
    signal_target="$(expected_wt "$P" signal-worker)"
  fi
  signal_commit=0
  [ "$signal_mode" != tdd ] && [ "$signal_mode" != worktree-commit ] && [ "$signal_mode" != worktree-commit-clean ] || signal_commit=1
  signal_stubborn=1
  [ "$signal_mode" != worktree-commit-clean ] || signal_stubborn=0
  signal_path="$TMP/signalbin:$PATH"
  if [ "$signal_mode" = fallback ] || [ "$signal_mode" = grace-fallback ]; then
    signal_stubborn=2
    signal_path="$TMP/signalbin:$TMP/no-timeout-bin"
  fi
  mkdir -p "$TMP/signal-tmp"
  signal_base="$(git -C "$P" rev-parse HEAD)"
  case "$signal_mode" in grace|grace-fallback) signal_stubborn=3 ;; esac
  rm -f "$TMP/grace.marker"
  PATH="$signal_path" TMPDIR="$TMP/signal-tmp" SIGNAL_STUBBORN="$signal_stubborn" SIGNAL_HELPER_FILE="$TMP/helper.pid" SIGNAL_PID_FILE="$TMP/worker.pid" SIGNAL_COMMIT="$signal_commit" SIGNAL_GRACE_FILE="$TMP/grace.marker" \
    CODING_DISPATCH_WORKTREE="$signal_slug" ${signal_launcher[@]+"${signal_launcher[@]}"} bash "$CD" ${signal_args[@]+"${signal_args[@]}"} codex "$P" "$TMP/prompt" true >"$TMP/signal.out" 2>&1 &
  disp_pid=$!
  for _ in $(seq 1 100); do [ -s "$TMP/worker.pid" ] && break; sleep 0.1; done
  [ -s "$TMP/worker.pid" ] || fail "$signal_mode worker did not start"
  worker_pid="$(cat "$TMP/worker.pid")"
  helper_pid=""
  if [ "$signal_stubborn" = 1 ]; then
    for _ in $(seq 1 100); do [ -s "$TMP/helper.pid" ] && break; sleep 0.1; done
    [ -s "$TMP/helper.pid" ] || fail "helper did not start"
    helper_pid="$(cat "$TMP/helper.pid")"
  fi
  signal_name=TERM
  [ "$signal_mode" != worktree ] || signal_name=HUP
  [ "$signal_mode" != int ] || signal_name=INT
  started_at=$SECONDS
  kill -"$signal_name" "$disp_pid"
  signal_deadline=$((started_at + 24))
  while kill -0 "$disp_pid" 2>/dev/null; do
    if [ "$SECONDS" -ge "$signal_deadline" ]; then
      kill -KILL "$disp_pid" 2>/dev/null || true
      for pid_file in "$TMP/worker.pid" "$TMP/helper.pid"; do
        if [ -s "$pid_file" ]; then
          kill -KILL "$(cat "$pid_file")" 2>/dev/null || true
        fi
      done
      wait "$disp_pid" 2>/dev/null
      fail "$signal_mode interruption hung"
    fi
    sleep 0.1
  done
  wait "$disp_pid"; rc=$?
  [ "$rc" -eq 143 ] || fail "$signal_mode signal exit was $rc"
  ! grep -q '^WORKER_MESSAGE ' "$TMP/signal.out" || fail 'running worker message leaked'
  # Stubborn modes loop forever; bound the dispatcher's five-second TERM grace.
  [ "$((SECONDS - started_at))" -le 12 ] || fail "$signal_mode interruption waited for worker sleep"
  orphaned=0
  for pid in "$worker_pid" ${helper_pid:+"$helper_pid"}; do
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL "$pid" 2>/dev/null || true
      orphaned=1
    fi
  done
  [ "$orphaned" = 0 ] || fail "$signal_mode orphaned worker/helper"
  if [ "$signal_stubborn" = 3 ]; then
    [ -f "$TMP/grace.marker" ] || fail "$signal_mode TERM grace marker missing"
  fi
  case "$signal_mode" in fallback|grace-fallback)
    grep -q 'no timeout/gtimeout binary' "$TMP/signal.out" || fail "$signal_mode used timeout"
    ;;
  esac
  [ -z "$(find "$TMP/signal-tmp" -name 'coding-dispatch-brief.*' -print)" ] || fail "TERM leaked prompt file"
  grep -q 'DISPATCH=fail: interrupted (signal)' "$TMP/signal.out" || fail "$signal_mode missing interrupted line"
  if [ "$signal_mode" = inplace ] || [ "$signal_mode" = fallback ] || [ "$signal_mode" = grace ] || [ "$signal_mode" = grace-fallback ] || [ "$signal_mode" = int ]; then
    sleep 5
    [ -z "$(git -C "$P" status --porcelain)" ] || fail "signal did not keep in-place tree clean"
  else
    [ -f "$signal_target/signal-work.txt" ] || fail "$signal_mode lost worker output"
  fi
  if [ "$signal_mode" = worktree-commit-clean ]; then
    [ -d "$signal_target" ] || fail "$signal_mode lost worktree"
    [ -z "$(git -C "$signal_target" status --porcelain)" ] || fail "$signal_mode tree is dirty"
    [ "$(git -C "$signal_target" rev-parse HEAD)" != "$signal_base" ] || fail "$signal_mode worker commit lost"
    [ "$(git -C "$signal_target" log -1 --format=%s)" = 'worker checkpoint' ] || fail "$signal_mode checkpoint missing"
    if grep -q 'removed empty worktree' "$TMP/signal.out"; then
      fail "$signal_mode removed committed worktree"
    fi
  else
    signal_patch=$(sed -n '/; patch: / { s/.*; patch: //; s/; worker commits kept:.*//; p; }' "$TMP/signal.out" | tail -1)
    grep -q '+interrupted' "$signal_patch" || fail "$signal_mode missing salvaged patch"
    if [ "$signal_mode" = worktree ] || [ "$signal_mode" = worktree-commit ]; then
      git -C "$signal_target" add -N .
      git -C "$signal_target" diff "$signal_base" > "$TMP/final.patch"
      diff -u "$TMP/final.patch" "$signal_patch" || fail "salvaged patch differs from final tree"
    fi
    if [ "$signal_mode" = worktree-commit ]; then
      [ "$(git -C "$signal_target" rev-parse HEAD)" != "$signal_base" ] || fail "worker commit lost"
      grep -q 'diff SALVAGED' "$TMP/signal.out" || fail "worker commit salvage line missing"
    fi
  fi
  rm -f "$TMP/worker.pid" "$TMP/helper.pid"
  echo "test TERM stops worker and handles $signal_mode tree PASS"
done

# (d2) SIGKILL the script (untrappable) → orphan dir remains → next same-slug run REUSES (not die).
mkdir -p "$TMP/slowbin2"
printf '#!/usr/bin/env bash\nsleep 5\n' > "$TMP/slowbin2/codex"; chmod +x "$TMP/slowbin2/codex"
P="$TMP/wtK"; new_parent "$P"
PATH="$TMP/slowbin2:$PATH" CODING_DISPATCH_WORKTREE="slugK" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >/dev/null 2>&1 &
k_pid=$!
WT="$(expected_wt "$P" slugK)"
for _ in $(seq 1 100); do [ -d "$WT" ] && break; sleep 0.1; done
[ -d "$WT" ] || fail "(d2) worktree should be created before SIGKILL"
kill -KILL "$k_pid" 2>/dev/null; wait "$k_pid" 2>/dev/null
[ -d "$WT" ] || fail "(d2) SIGKILL should leave the orphan worktree dir (untrappable)"
CODING_DISPATCH_WORKTREE="slugK" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail "(d2) next run should REUSE the orphaned worktree, got rc=$rc (die/clobber?)"
echo "test (d2) SIGKILL orphan self-heals via reuse PASS"

# (reuse) two dispatches with the SAME slug accumulate on ONE branch; parent main untouched.
# Distinct-content stub so the second dispatch is not an empty diff.
mkdir -p "$TMP/uniqbin"
cat > "$TMP/uniqbin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "change $(date +%s)$RANDOM" >> "$wd/agent_made_this.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/uniqbin/codex"
P="$TMP/wtR"; new_parent "$P"; parent_head="$(git -C "$P" rev-parse HEAD)"
PATH="$TMP/uniqbin:$PATH" CODING_DISPATCH_WORKTREE="slugR" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >/dev/null 2>&1 || fail "(reuse) first dispatch failed"
WT="$(expected_wt "$P" slugR)"
( cd "$WT" && git add -A && git commit -qm task1 )     # caller commits in the worktree
t1="$(git -C "$WT" rev-parse HEAD)"
PATH="$TMP/uniqbin:$PATH" CODING_DISPATCH_WORKTREE="slugR" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail "(reuse) second dispatch into existing worktree should exit 0, got $rc"
[ "$(git -C "$WT" rev-parse HEAD)" = "$t1" ] || fail "(reuse) second dispatch should build on task1 (no commit by dispatch)"
[ "$(git -C "$P" rev-parse HEAD)" = "$parent_head" ] || fail "(reuse) parent main must stay untouched"
echo "test (reuse accumulates on one branch) PASS"

# (reuse-noop) a genuine no-op on a REUSED worktree must FAIL (empty diff), not falsely
# succeed — guards the marker-leak regression (a committed marker would make rm -f churn the tree).
mkdir -p "$TMP/noopbin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/noopbin/codex"; chmod +x "$TMP/noopbin/codex"
P="$TMP/wtN"; new_parent "$P"
PATH="$TMP/uniqbin:$PATH" CODING_DISPATCH_WORKTREE="slugN" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >/dev/null 2>&1 || fail "(reuse-noop) first dispatch failed"
WTN="$(expected_wt "$P" slugN)"
( cd "$WTN" && git add -A && git commit -qm task1 )
git -C "$WTN" status --porcelain | grep -q "_coding-result.json" && fail "(reuse-noop) marker leaked into the worktree commit"
PATH="$TMP/noopbin:$PATH" CODING_DISPATCH_WORKTREE="slugN" bash "$CD" --worktree codex "$P" "$TMP/prompt" "true" >"$TMP/reuse-noop.out" 2>&1; rc=$?
[ "$rc" -eq 10 ] || { cat "$TMP/reuse-noop.out"; fail "(reuse-noop) no-op on reused worktree should exit 10 (empty diff), got $rc"; }
[ -z "$(git -C "$WTN" status --porcelain)" ] || fail "(reuse-noop) no-op left churn in the worktree"
echo "test (reuse no-op correctly rejected) PASS"

# (e) regression: the non-worktree path (tests 1-2 above) is unchanged.
echo "test (e) non-worktree path unchanged (tests 1-2) PASS"

# Test: --allow-path gate PASS — agent edits only an allowed file
P_ap="$TMP/ap_parent"
new_parent "$P_ap" 2>/dev/null || { mkdir -p "$P_ap"; git -C "$P_ap" init -q; git -C "$P_ap" config user.email t@t; git -C "$P_ap" config user.name t; echo base > "$P_ap/allowed.txt"; git -C "$P_ap" add -A; git -C "$P_ap" commit -qm base; }
# Stub that only writes agent_made_this.txt (which is in the allowlist)
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "allowed" > "$wd/agent_made_this.txt"
git -C "$wd" add agent_made_this.txt; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place --allow-path "agent_made_this.txt" codex "$P_ap" "$TMP/prompt" "true" >"$TMP/out_ap" 2>/dev/null; rc=$?
[ "$rc" -eq 0 ] || fail "--allow-path gate PASS test: should exit 0 when only allowed file changed, got $rc"
grep -q "DISPATCH=ok" "$TMP/out_ap" || { cat "$TMP/out_ap"; fail "--allow-path gate PASS: DISPATCH=ok missing from output"; }
echo "test --allow-path gate PASS PASS"

# Test: --allow-path gate FAIL — agent edits a file NOT in allowlist
P_deny="$TMP/deny_parent"
mkdir -p "$P_deny"; git -C "$P_deny" init -q; git -C "$P_deny" config user.email t@t; git -C "$P_deny" config user.name t
echo base > "$P_deny/ok.txt"; git -C "$P_deny" add -A; git -C "$P_deny" commit -qm base
# Stub that writes an out-of-scope file
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "out of scope" > "$wd/sneaky.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place --allow-path "allowed_only.txt" codex "$P_deny" "$TMP/prompt" "true" 2>/dev/null; rc=$?
[ "$rc" -eq 13 ] || fail "--allow-path gate FAIL test: should exit 13 when out-of-scope file changed, got $rc"
# non-worktree scope gate must revert (exit-13 contract: non-worktree → tree reset to HEAD)
[ -z "$(git -C "$P_deny" status --porcelain)" ] || fail "--allow-path gate FAIL: tree not clean after scope gate trip (revert missing)"
echo "test --allow-path gate FAIL (out-of-scope) PASS"

# Test: two repos with same basename at different paths produce distinct worktree paths
P_r1="$TMP/repos/app"; P_r2="$TMP/repos2/app"
mkdir -p "$P_r1" "$P_r2"
for _p in "$P_r1" "$P_r2"; do
  git -C "$_p" init -q; git -C "$_p" config user.email t@t; git -C "$_p" config user.name t
  echo base > "$_p/f.txt"; git -C "$_p" add -A; git -C "$_p" commit -qm base
done
_r1_real="$(cd "$P_r1" && git rev-parse --show-toplevel)"
_r1_bn=$(basename "$_r1_real" | tr -cs 'A-Za-z0-9_-' '_')
_r1_hash=$(printf '%s' "$_r1_real" | md5_hex | cut -c1-8)
_r2_real="$(cd "$P_r2" && git rev-parse --show-toplevel)"
_r2_bn=$(basename "$_r2_real" | tr -cs 'A-Za-z0-9_-' '_')
_r2_hash=$(printf '%s' "$_r2_real" | md5_hex | cut -c1-8)
[ "${_r1_bn}_${_r1_hash}" != "${_r2_bn}_${_r2_hash}" ] || fail "same-basename repos must produce different namespace components; got identical: ${_r1_bn}_${_r1_hash}"
echo "test same-basename repos produce distinct namespace components PASS"

# #48: brief fingerprint is content-derived and changes across different briefs.
P_fp="$TMP/fingerprint_parent"; new_parent "$P_fp"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "fingerprint $(date +%s)$RANDOM" >> "$wd/fingerprint.txt"
git -C "$wd" add fingerprint.txt; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
printf 'first brief line\nbody\n' > "$TMP/prompt-fp-a"
printf 'different brief line\nbody\n' > "$TMP/prompt-fp-b"
bash "$CD" --in-place codex "$P_fp" "$TMP/prompt-fp-a" "true" >"$TMP/out_fp_a" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_fp_a"; fail "#48 first fingerprint dispatch should pass"; }
git -C "$P_fp" reset --hard -q HEAD; git -C "$P_fp" clean -fdq
bash "$CD" --in-place codex "$P_fp" "$TMP/prompt-fp-b" "true" >"$TMP/out_fp_b" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_fp_b"; fail "#48 second fingerprint dispatch should pass"; }
grep -qE 'brief fingerprint: [0-9a-f]{12} \([0-9]+B\); first line: first brief line' "$TMP/out_fp_a" || { cat "$TMP/out_fp_a"; fail "#48 first fingerprint line missing or malformed"; }
grep -qE 'brief fingerprint: [0-9a-f]{12} \([0-9]+B\); first line: different brief line' "$TMP/out_fp_b" || { cat "$TMP/out_fp_b"; fail "#48 second fingerprint line missing or malformed"; }
fp_a="$(sed -n 's/.*brief fingerprint: \([0-9a-f]\{12\}\).*/\1/p' "$TMP/out_fp_a" | head -1)"
fp_b="$(sed -n 's/.*brief fingerprint: \([0-9a-f]\{12\}\).*/\1/p' "$TMP/out_fp_b" | head -1)"
[ -n "$fp_a" ] && [ -n "$fp_b" ] && [ "$fp_a" != "$fp_b" ] || fail "#48 different briefs should produce different fingerprints"
echo "test #48 brief fingerprint content-derived PASS"

# A timed-out parent must not leave pipe-holding descendants alive.
mkdir -p "$TMP/helper-timer-bin"
ln -s "$(command -v perl)" "$TMP/helper-timer-bin/perl"
for timer_mode in GNU helper; do
  timed_path="$TMP/signalbin:$PATH"
  if [ "$timer_mode" = helper ]; then timed_path="$TMP/signalbin:$TMP/helper-timer-bin:$TMP/no-timeout-bin"; fi
  if [ "$timer_mode" = GNU ] && ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
    echo 'SKIP: GNU timer not installed'
    continue
  fi
  P="$TMP/timed-$timer_mode"; new_parent "$P"
  rm -f "$TMP/helper.pid" "$TMP/worker.pid"
  started_at=$SECONDS
  PATH="$timed_path" SIGNAL_STUBBORN=4 SIGNAL_HELPER_FILE="$TMP/helper.pid" SIGNAL_PID_FILE="$TMP/worker.pid" CODING_DISPATCH_TIMEOUT=2 \
    bash "$CD" --in-place codex "$P" "$TMP/prompt" true > "$TMP/timed.out" 2>&1 &
  disp_pid=$!
  while kill -0 "$disp_pid" 2>/dev/null; do
    if [ "$((SECONDS - started_at))" -gt 15 ]; then
      kill -KILL "$disp_pid" 2>/dev/null || true
      for pid_file in "$TMP/helper.pid" "$TMP/worker.pid"; do
        [ ! -s "$pid_file" ] || kill -KILL "$(cat "$pid_file")" 2>/dev/null || true
      done
      wait "$disp_pid" 2>/dev/null
      fail "$timer_mode timed descendant hung"
    fi
    sleep .1
  done
  wait "$disp_pid"; rc=$?
  [ "$rc" = 11 ] && grep -q TIMEOUT "$TMP/timed.out" || fail "$timer_mode timeout verdict rc=$rc"
  [ "$((SECONDS - started_at))" -lt 10 ] || fail "$timer_mode timeout too slow"
  [ -s "$TMP/helper.pid" ] || fail 'timed descendant did not start'
  pid=$(cat "$TMP/helper.pid")
  state=$(ps -o stat= -p "$pid" 2>/dev/null || true)
  case "$state" in ''|*Z*) ;; *) kill -KILL "$pid" 2>/dev/null || true; fail 'timed descendant survived' ;; esac
  echo "$timer_mode timed descendant cleanup PASS"
done

# #20: agy gets 25m default, explicit timeout wins, and timeout hint is agy-only.
mkdir -p "$TMP/timeoutbin"
cat > "$TMP/timeoutbin/timeout" <<'STUB'
#!/usr/bin/env bash
# Let pin-status bounds run normally; only the agent invocation times out.
if [ "${4:-}" = bash ]; then shift 3; exec "$@"; fi
printf '%s\n' "$*" >> "$TIMEOUT_ARGS_FILE"
exit 124
STUB
chmod +x "$TMP/timeoutbin/timeout"
cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$TMP/bin/agy"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$TMP/bin/codex"
P_to="$TMP/timeout_parent"; new_parent "$P_to"
export TIMEOUT_ARGS_FILE="$TMP/timeout-args"
: > "$TIMEOUT_ARGS_FILE"
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_agy" 2>&1; rc=$?
[ "$rc" -eq 11 ] || fail "timer defaults: agy timeout/no-op path should report timeout with rc 11, got $rc"
grep -q -- '-k 30s 25m agy' "$TIMEOUT_ARGS_FILE" || { cat "$TIMEOUT_ARGS_FILE"; fail "timer defaults: agy default timeout should be 25m"; }
grep -q "agy model: $AGY_MODEL_CODING_DEFAULT" "$TMP/out_to_agy" || { cat "$TMP/out_to_agy"; fail "timer defaults: agy model note missing"; }
grep -q "agy exited rc=124 (killed or exited 124 itself) before the limit" "$TMP/out_to_agy" || { cat "$TMP/out_to_agy"; fail "timer defaults: agy timeout hint missing"; }
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" CODING_DISPATCH_TIMEOUT=1s bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_agy_hung" 2>&1; rc=$?
[ "$rc" -eq 11 ] || fail "agy hung classification"
grep -q 'agy timed out (rc=124)' "$TMP/out_to_agy_hung" || fail "agy hung note missing"
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" CODING_DISPATCH_TIMEOUT=0 bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_agy_unlimited" 2>&1; rc=$?
[ "$rc" -eq 10 ] || fail "agy unlimited classification"
grep -q 'kind=unfinished reason=worker-exit' "$TMP/out_to_agy_unlimited" || fail "agy unlimited result pair"
grep -q 'agy exited rc=124 with no time limit in effect' "$TMP/out_to_agy_unlimited" || fail "agy unlimited note missing"
: > "$TIMEOUT_ARGS_FILE"
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" CODING_DISPATCH_TIMEOUT=10m bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_agy_explicit" 2>&1; rc=$?
[ "$rc" -eq 11 ] || fail "timer defaults: explicit timeout agy path should report timeout with rc 11, got $rc"
grep -q -- '-k 30s 10m agy' "$TIMEOUT_ARGS_FILE" || { cat "$TIMEOUT_ARGS_FILE"; fail "timer defaults: explicit CODING_DISPATCH_TIMEOUT should override agy default"; }
: > "$TIMEOUT_ARGS_FILE"
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" bash "$CD" --in-place codex "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_codex" 2>&1; rc=$?
[ "$rc" -eq 11 ] || fail "timer defaults: codex timeout/no-op path should report timeout with rc 11, got $rc"
grep -q -- '-k 30s 15m codex' "$TIMEOUT_ARGS_FILE" || { cat "$TIMEOUT_ARGS_FILE"; fail "timer defaults: codex default timeout should remain 15m"; }
! grep -q "agy timed out" "$TMP/out_to_codex" || { cat "$TMP/out_to_codex"; fail "timer defaults: codex run must not print agy timeout hint"; }
for slow_model in gemini-pro-test gemini-argon-test; do
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" AGY_MODEL="$slow_model" bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/out_to_pro" 2>&1; rc=$?
[ "$rc" -eq 11 ] || fail "timer defaults: Pro warning run should report timeout with rc 11, got $rc"
grep -q "deep/slow agy model (Pro/Argon)" "$TMP/out_to_pro" || { cat "$TMP/out_to_pro"; fail "timer defaults: Pro model warning missing"; }
done
echo "test timer defaults: agy timeout defaults, hint, and model surfacing PASS"

# #21 (regression): the agy invocation must use BARE STDIN, in BOTH dispatch branches.
# agy 1.1.22 rejects `exec` and a bare `-` as unexpected positionals, and `--print` takes the
# NEXT TOKEN as its prompt -- so `--print --dangerously-skip-permissions` makes agy treat the
# flag as the prompt and IGNORE stdin entirely (rc=2).
#
# The two branches must be asserted through DIFFERENT recorders: the timeout stub exits 124
# without ever exec'ing agy, so branch 1 is only visible in the wrapper's argv; the no-timeout
# fallback never touches the wrapper, so it is only visible in agy's own argv. Asserting just
# one of them would leave the other branch free to regress silently.
#
# Patterns are space-padded on BOTH sides so a forbidden token is caught even when it is the
# FIRST or LAST argument (an unpadded *" --print"* misses `--print` in position 1).
assert_agy_bare_stdin() {
  local branch="$1" argv="$2" padded
  [ -n "$argv" ] || fail "#21 ($branch) no agy invocation recorded"
  padded=" $argv "
  case "$padded" in
    *" --print "*|*" --print="*|*" -p "*)
      fail "#21 ($branch) agy must not use --print/-p (it consumes the next token as the prompt and ignores stdin): $argv" ;;
  esac
  case "$padded" in
    *" exec "*) fail "#21 ($branch) agy must not receive the 'exec' positional: $argv" ;;
  esac
  case "$padded" in
    *" - "*) fail "#21 ($branch) agy must not receive a bare '-' positional: $argv" ;;
  esac
  case "$padded" in
    *" --dangerously-skip-permissions "*) : ;;
    *) fail "#21 ($branch) agy lost --dangerously-skip-permissions: $argv" ;;
  esac
  case "$padded" in
    *" --add-dir "*) : ;;
    *) fail "#21 ($branch) agy lost --add-dir: $argv" ;;
  esac
}

# Branch 1: timeout wrapper present -> assert the command line handed to the wrapper.
: > "$TIMEOUT_ARGS_FILE"
PATH="$TMP/timeoutbin:$TMP/bin:$PATH" bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >/dev/null 2>&1 || true
t21_argv="$(grep -m1 -- ' agy ' "$TIMEOUT_ARGS_FILE" || true)"
assert_agy_bare_stdin "with timeout" "$t21_argv"

# Branch 2: no timeout/gtimeout on PATH -> coding-dispatch invokes agy directly, so record
# agy's OWN argv. A stub that merely exits would prove nothing; this one reports what it got.
export AGY_INVOKE_FILE="$TMP/agy-invoke-args"
: > "$AGY_INVOKE_FILE"
cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$AGY_INVOKE_FILE"
exit 0
STUB
chmod +x "$TMP/bin/agy"
PATH="$TMP/bin:$TMP/no-timeout-bin" bash "$CD" --in-place agy "$P_to" "$TMP/prompt" "true" >"$TMP/21b.out" 2>&1 || true
grep -q "no timeout/gtimeout binary" "$TMP/21b.out" || fail "#21b used timeout"
[ -s "$AGY_INVOKE_FILE" ] || fail "#21b no-timeout fallback never invoked agy — that branch is unasserted"
assert_agy_bare_stdin "no-timeout fallback" "$(tail -n1 "$AGY_INVOKE_FILE")"
echo "test #21 agy invocation uses bare stdin in both branches (no --print/exec/bare-dash) PASS"

# #53: mutation markers fail before build for tracked added lines and untracked files.
P_mut="$TMP/mut_parent"; new_parent "$P_mut"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; printf '%s\n' 'x := 1 // MUT: collide' >> "$wd/tracked.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_mut" "$TMP/prompt" "true" >"$TMP/out_mut_tracked" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_mut_tracked"; fail "#53 tracked mutation marker should fail rc 13, got $rc"; }
grep -q "mutation marker" "$TMP/out_mut_tracked" || { cat "$TMP/out_mut_tracked"; fail "#53 tracked mutation marker message missing"; }
[ -z "$(git -C "$P_mut" status --porcelain)" ] || fail "#53 tracked mutation marker should revert non-worktree tree"
P_mut_u="$TMP/mut_untracked_parent"; new_parent "$P_mut_u"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; printf '%s\n' '# MUT: untracked sentinel' > "$wd/new_mutation.py"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_mut_u" "$TMP/prompt" "true" >"$TMP/out_mut_untracked" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_mut_untracked"; fail "#53 untracked mutation marker should fail rc 13, got $rc"; }
grep -q "mutation marker" "$TMP/out_mut_untracked" || { cat "$TMP/out_mut_untracked"; fail "#53 untracked mutation marker message missing"; }
[ -z "$(git -C "$P_mut_u" status --porcelain)" ] || fail "#53 untracked mutation marker should clean non-worktree tree"
P_mut_w="$TMP/mut_worktree_parent"; new_parent "$P_mut_w"
CODING_DISPATCH_WORKTREE="mutSlug" bash "$CD" --worktree codex "$P_mut_w" "$TMP/prompt" "true" >"$TMP/out_mut_wt" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_mut_wt"; fail "#53 worktree mutation marker should fail rc 13, got $rc"; }
grep -q "mutation marker" "$TMP/out_mut_wt" || { cat "$TMP/out_mut_wt"; fail "#53 worktree mutation marker message missing"; }
WTM="$(expected_wt "$P_mut_w" mutSlug)"
[ -d "$WTM" ] || fail "#53 worktree mutation failure should salvage the worktree"
[ -f "$WTM/new_mutation.py" ] || fail "#53 worktree mutation failure should leave sentinel file for salvage"
git -C "$P_mut_w" worktree remove --force "$WTM" 2>/dev/null || true
P_perm="$TMP/permutation_parent"; new_parent "$P_perm"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; printf '%s\n' 'normal permutation logic with MUTEX wording' > "$wd/permutation.txt"
git -C "$wd" add permutation.txt; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_perm" "$TMP/prompt" "true" >"$TMP/out_perm" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_perm"; fail "#53 permutation/MUTEX non-regression (untracked) should pass, got $rc"; }
# tracked-diff non-regression: benign permutation/MUTEX text APPENDED to a committed file (exercises the git-diff scan branch, not just the untracked scan)
P_perm_t="$TMP/permutation_tracked_parent"; new_parent "$P_perm_t"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; printf '%s\n' 'normal permutation logic with MUTEX wording' >> "$wd/tracked.txt"
git -C "$wd" add tracked.txt; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_perm_t" "$TMP/prompt" "true" >"$TMP/out_perm_t" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_perm_t"; fail "#53 permutation/MUTEX non-regression (tracked-diff) should pass, got $rc"; }
echo "test #53 mutation marker guard PASS"

# foundry#236: a mutation SUITE carries "# MUT" in its mutant definitions by design.
# Adding a mutant to a test-mutants* basename passes; a sentinel elsewhere still fails
# and the failure names the file; an empty CODING_DISPATCH_MUT_EXEMPT scans every file.
mut_suite_parent() {
  new_parent "$1"; mkdir -p "$1/hooks"
  printf '%s\n' "mutant 'old' body.sh 's/a/b # MUT old/'" > "$1/hooks/test-mutants.sh"
  printf '%s\n' 'echo body' > "$1/hooks/body.sh"
  git -C "$1" add -A; git -C "$1" commit -qm suite
}
grep -qE '(//|#)[[:space:]]*MUT([[:space:]:]|$)' <<< "mutant 'new' body.sh 's/echo/true # MUT echo/'" || fail "#236 fixture mutant line must match the marker regex"
P_ms="$TMP/mut_suite_parent"; mut_suite_parent "$P_ms"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf '%s\n' "mutant 'new' body.sh 's/echo/true # MUT echo/'" >> "$wd/hooks/test-mutants.sh"
printf '%s\n' "mutant 'x' body.sh 's/b/c # MUT b/'" > "$wd/hooks/test-mutants-extra.sh"
git -C "$wd" add hooks/test-mutants.sh hooks/test-mutants-extra.sh; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_ms" "$TMP/prompt" "true" >"$TMP/out_ms" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_ms"; fail "#236 mutants added to a mutation suite should pass, got $rc"; }
grep -q "mutation marker" "$TMP/out_ms" && { cat "$TMP/out_ms"; fail "#236 mutation suite tripped the marker guard"; }
P_ms2="$TMP/mut_suite_body_parent"; mut_suite_parent "$P_ms2"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf '%s\n' "mutant 'new' body.sh 's/echo/true # MUT echo/'" >> "$wd/hooks/test-mutants.sh"
printf '%s\n' 'true || : # MUT' >> "$wd/hooks/body.sh"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_ms2" "$TMP/prompt" "true" >"$TMP/out_ms2" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_ms2"; fail "#236 sentinel left in a hook body should fail rc 13, got $rc"; }
grep -q "mutation marker.*(hooks/body.sh)" "$TMP/out_ms2" || { cat "$TMP/out_ms2"; fail "#236 failure should name hooks/body.sh"; }
P_ms3="$TMP/mut_suite_noexempt_parent"; mut_suite_parent "$P_ms3"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf '%s\n' "mutant 'new' body.sh 's/echo/true # MUT echo/'" >> "$wd/hooks/test-mutants.sh"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
CODING_DISPATCH_MUT_EXEMPT="" bash "$CD" --in-place codex "$P_ms3" "$TMP/prompt" "true" >"$TMP/out_ms3" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_ms3"; fail "#236 empty exempt list should scan the suite and fail, got $rc"; }
grep -q "mutation marker.*(hooks/test-mutants.sh)" "$TMP/out_ms3" || { cat "$TMP/out_ms3"; fail "#236 empty exempt failure should name the suite"; }
# Exercise each guard boundary independently so a baseline run reports every regression.
mut_guard_failures=0
guard_real_git=$(command -v git)
mkdir -p "$TMP/guard-bin"
cat > "$TMP/guard-bin/git" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = --no-textconv ]; then
    echo 'injected git diff failure' >&2
    exit 128
  fi
done
exec "$GUARD_REAL_GIT" "$@"
STUB
chmod +x "$TMP/guard-bin/git"
for scenario in diff_failure quote tab rename subdir subdir_relative untracked untracked_quote untracked_tab directory custom star double_star question_star slash; do
  P_guard=$(set -eu; p=$(mktemp -d "${TMPDIR:-/tmp}/mut-guard.XXXXXX"); [ -n "$p" ]; printf '%s' "$p")
  git -C "$P_guard" init -q
  mkdir -p "$P_guard/sub" "$P_guard/test-mutants"
  guard_name=code.sh
  case "$scenario" in
    quote) guard_name='we"ird.sh' ;;
    tab) guard_name=$'tab\tname.sh' ;;
    directory) guard_name=test-mutants/real.sh ;;
  esac
  printf 'base\n' > "$P_guard/$guard_name"
  [ "$scenario" != rename ] || printf '# MUT old\n' >> "$P_guard/$guard_name"
  git -C "$P_guard" add -A
  git -C "$P_guard" -c user.name=Test -c user.email=test@example.com commit -qm base
  cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
root=$(git -C "${wd:=$PWD}" rev-parse --show-toplevel)
case "$GUARD_SCENARIO" in
  rename) git -C "$root" mv code.sh renamed.sh ;;
  custom)
    touch "$root/suite-a*"
    printf '# MUT a\n' > "$root/suite-alpha.sh"
    printf '# MUT b\n' > "$root/suite-beta.sh" ;;
  *) printf '# MUT new\n' >> "$root/$GUARD_NAME" ;;
esac
case "$GUARD_SCENARIO" in rename|custom) git -C "$root" add -A; git -C "$root" commit -qm worker ;; esac
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
  chmod +x "$TMP/bin/codex"
  guard_workdir="$P_guard"
  case "$scenario" in subdir|subdir_relative) guard_workdir="$P_guard/sub" ;; esac
  [ "$scenario" != untracked ] || guard_name=new-marker.sh
  case "$scenario" in
    untracked_quote) guard_name='new"marker.sh' ;;
    untracked_tab) guard_name=$'new\tmarker.sh' ;;
  esac
  expected=13
  [ "$scenario" != diff_failure ] || expected=2
  case "$scenario" in rename|custom) expected=0 ;; esac
  if [ "$scenario" = custom ]; then
    GUARD_SCENARIO="$scenario" GUARD_NAME="$guard_name" CODING_DISPATCH_MUT_EXEMPT='suite-a* suite-b*' bash "$CD" --in-place codex "$guard_workdir" "$TMP/prompt" true > "$TMP/out_guard_$scenario" 2>&1; rc=$?
  elif [ "$scenario" = diff_failure ]; then
    GUARD_REAL_GIT="$guard_real_git" PATH="$TMP/guard-bin:$PATH" GUARD_SCENARIO="$scenario" GUARD_NAME="$guard_name" bash "$CD" --in-place codex "$guard_workdir" "$TMP/prompt" true > "$TMP/out_guard_$scenario" 2>&1; rc=$?
  elif [ "$scenario" = subdir_relative ]; then
    GUARD_SCENARIO="$scenario" GUARD_NAME="$guard_name" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.relative GIT_CONFIG_VALUE_0=true bash "$CD" --in-place codex "$guard_workdir" "$TMP/prompt" true > "$TMP/out_guard_$scenario" 2>&1; rc=$?
  elif [[ "$scenario" = star || "$scenario" = double_star || "$scenario" = question_star || "$scenario" = slash ]]; then
    case "$scenario" in
      star) guard_glob='*' ;;
      double_star) guard_glob='**' ;;
      question_star) guard_glob='?*' ;;
      slash) guard_glob='suites/*' ;;
    esac
    GUARD_SCENARIO="$scenario" GUARD_NAME="$guard_name" CODING_DISPATCH_MUT_EXEMPT="$guard_glob" bash "$CD" --in-place codex "$guard_workdir" "$TMP/prompt" true > "$TMP/out_guard_$scenario" 2>&1; rc=$?
  else
    GUARD_SCENARIO="$scenario" GUARD_NAME="$guard_name" bash "$CD" --in-place codex "$guard_workdir" "$TMP/prompt" true > "$TMP/out_guard_$scenario" 2>&1; rc=$?
  fi
  guard_ok=1
  [ "$rc" -eq "$expected" ] || guard_ok=0
  if [ "$scenario" = diff_failure ]; then
    [ "$(tail -1 "$TMP/out_guard_$scenario")" = "DISPATCH_RESULT kind=error reason=guard-failed" ] || guard_ok=0
    grep -qF 'mutation-marker guard: git diff failed; refusing dispatch' "$TMP/out_guard_$scenario" || guard_ok=0
  elif [ "$expected" -eq 13 ]; then
    grep -qF "($guard_name)" "$TMP/out_guard_$scenario" || guard_ok=0
  fi
  case "$scenario" in
    star|double_star|question_star)
      grep -qF "mutation-marker guard: refusing broad exemption '$guard_glob'; scanning those files" "$TMP/out_guard_$scenario" || guard_ok=0 ;;
    slash)
      grep -qF "mutation-marker guard: refusing exemption '$guard_glob' containing '/'; globs match basenames only" "$TMP/out_guard_$scenario" || guard_ok=0 ;;
  esac
  if [ "$scenario" = custom ]; then
    for suite in suite-alpha.sh suite-beta.sh; do
      grep -qF "mutation-marker guard: exempted $suite (glob suite-${suite:6:1}*) — 1 marker line(s) not scanned" "$TMP/out_guard_$scenario" || guard_ok=0
    done
    grep -qF "override in effect: suite-a* suite-b*" "$TMP/out_guard_$scenario" || guard_ok=0
  fi
  if [ "$guard_ok" -eq 0 ]; then
    echo "FAIL: #236 guard scenario $scenario (rc $rc, expected $expected)"
    cat "$TMP/out_guard_$scenario"
    mut_guard_failures=$((mut_guard_failures + 1))
  fi
  # Only this fixture, created above, is removed.
  rm -rf "$P_guard"
done
grep -qF 'mutation-marker guard: exempted hooks/test-mutants.sh (glob test-mutants*) — 1 marker line(s) not scanned' "$TMP/out_ms" || mut_guard_failures=$((mut_guard_failures + 1))
grep -qF 'override in effect: ' "$TMP/out_ms3" || mut_guard_failures=$((mut_guard_failures + 1))
[ "$mut_guard_failures" -eq 0 ] || fail "#236 guard regressions: $mut_guard_failures"
echo "test #236 mutation-suite exemption PASS"

# ============================ #118: pre-revert patch snapshot + --keep-on-fail ============================

# (A1) failing gate, UNCOMMITTED shape: patch file is non-empty and its path is printed;
# without --keep-on-fail the tree is still reverted.
P_patchA="$TMP/patch_uncommitted_parent"; new_parent "$P_patchA"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "uncommitted change" > "$wd/agent_made_this.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_patchA" "$TMP/prompt" "false" >"$TMP/out_patchA" 2>&1; rc=$?
[ "$rc" -eq 12 ] || { cat "$TMP/out_patchA"; fail "uncommitted patch capture should exit 12, got $rc"; }
# The patch is stashed inside .git/ on EVERY path (invisible to `git status`, never in the
# working tree — see coding-dispatch.sh report_fail comment).
PATCH_A=$(printf '%s\n' "$(git -C "$P_patchA" rev-parse --absolute-git-dir)/coding-dispatch-fail-patches"/*.patch)
[ -s "$PATCH_A" ] || fail "#118 patch file missing or empty (uncommitted shape): $PATCH_A"
grep -q "agent_made_this.txt" "$PATCH_A" || fail "#118 patch file (uncommitted) should contain the agent's change"
grep -qF "$PATCH_A" "$TMP/out_patchA" || { cat "$TMP/out_patchA"; fail "#118 fail message should print the patch path (uncommitted shape)"; }
[ -z "$(git -C "$P_patchA" status --porcelain)" ] || fail "#118 without --keep-on-fail the tree should still be reverted"
echo "test #118 pre-revert patch snapshot (uncommitted shape) PASS"

# (A2) failing gate, COMMITTED/TDD shape: the worker commits per-task AND leaves the marker
# uncommitted (the real per-task TDD contract — see the "stray commit" comment in
# coding-dispatch.sh: without the uncommitted marker this is indistinguishable from a stray
# self-commit and gets soft-reset instead). A bare `git diff` would show nothing for the
# committed part — the patch must be captured via `git diff "$BASE"` to cover it.
P_patchB="$TMP/patch_committed_parent"; new_parent "$P_patchB"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "committed change" > "$wd/agent_made_this.txt"
git -C "$wd" add -A
git -C "$wd" commit -qm "tdd task commit"
printf '{"status":"complete","files_written":["agent_made_this.txt"],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_patchB" "$TMP/prompt" "false" >"$TMP/out_patchB" 2>&1; rc=$?
[ "$rc" -eq 1 ] || { cat "$TMP/out_patchB"; fail "#118 patch test (TDD/committed) failing gate should exit 1, got $rc"; }
PATCH_B=$(printf '%s\n' "$(git -C "$P_patchB" rev-parse --absolute-git-dir)/coding-dispatch-fail-patches"/*.patch)
[ ! -e "$P_patchB/.failure-patch" ] || fail "TDD/committed salvage must not leave the patch in the working tree"
[ ! -e "$(printf '%s\n' "$P_patchB/coding-dispatch-fail-patches"/*.patch)" ] || fail "TDD/committed salvage must not leave the patch in the working tree"
[ ! -e "$P_patchB/_coding-result.json" ] || fail "TDD/committed salvage must not leave the scratch marker in the working tree"
[ -s "$PATCH_B" ] || fail "#118 patch file missing or empty (TDD/committed shape): $PATCH_B — a bare 'git diff' would show nothing for committed work"
grep -q "agent_made_this.txt" "$PATCH_B" || fail "#118 patch file (TDD/committed) should contain the committed change"
grep -q "worker commits kept:" "$TMP/out_patchB" || { cat "$TMP/out_patchB"; fail "#118 TDD-mode fail message should still say SALVAGED (commits must NOT be reverted)"; }
grep -qF "$PATCH_B" "$TMP/out_patchB" || { cat "$TMP/out_patchB"; fail "#118 fail message should print the patch path (TDD/committed shape)"; }
echo "test #118 pre-revert patch snapshot (TDD/committed shape) PASS"

# (A3) --keep-on-fail skips the revert entirely and leaves the tree intact.
P_keep="$TMP/keep_on_fail_parent"; new_parent "$P_keep"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "keep me" > "$wd/agent_made_this.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place --keep-on-fail codex "$P_keep" "$TMP/prompt" "false" >"$TMP/out_keep" 2>&1; rc=$?
[ "$rc" -eq 12 ] || { cat "$TMP/out_keep"; fail "--keep-on-fail uncommitted work should exit 12, got $rc"; }
[ -f "$P_keep/agent_made_this.txt" ] || fail "#118 --keep-on-fail should leave the agent's file (no revert)"
grep -q "keep-on-fail" "$TMP/out_keep" || { cat "$TMP/out_keep"; fail "#118 --keep-on-fail fail message should mention keep-on-fail"; }
# FINDING 2: the patch-capture must not leave a mutated index behind. `report_fail` used to run
# a bare `git add -N -A .` against the REAL index to make the untracked file visible to
# `git diff "$BASE"`, which permanently flips the file's status from `?? file` to ` A file` on
# every salvage path (this one included) — breaking the --keep-on-fail promise to leave the tree
# EXACTLY as the agent left it, and changing the `git status` shape scripts/agents parse.
[ "$(git -C "$P_keep" status --porcelain -- agent_made_this.txt)" = "?? agent_made_this.txt" ] || fail "FINDING2 --keep-on-fail must leave a pristine index: untracked file should stay '?? agent_made_this.txt', got: $(git -C "$P_keep" status --porcelain -- agent_made_this.txt)"
git -C "$P_keep" reset --hard -q HEAD >/dev/null 2>&1; git -C "$P_keep" clean -fdq >/dev/null 2>&1   # test cleanup only
echo "test #118 --keep-on-fail leaves tree intact PASS"

# ============================ #128a: slow-gate timeout warning + rc=124 TIMEOUT wording ============================

# (B1) a slow --build-cmd under the still-default timeout emits a WARNING naming the env var.
P_slow="$TMP/slow_gate_parent"; new_parent "$P_slow"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_slow" "$TMP/prompt" "make test" >"$TMP/out_slow" 2>&1
grep -q "WARNING" "$TMP/out_slow" || { cat "$TMP/out_slow"; fail "#128a slow --build-cmd under default timeout should print a WARNING"; }
grep -q "CODING_DISPATCH_TIMEOUT" "$TMP/out_slow" || { cat "$TMP/out_slow"; fail "#128a warning should name CODING_DISPATCH_TIMEOUT"; }
echo "test #128a slow-gate warning fires under default timeout PASS"

# (B2) the warning does NOT fire once CODING_DISPATCH_TIMEOUT is raised explicitly.
P_slow2="$TMP/slow_gate_explicit_parent"; new_parent "$P_slow2"
CODING_DISPATCH_TIMEOUT=30m bash "$CD" --in-place codex "$P_slow2" "$TMP/prompt" "make test" >"$TMP/out_slow2" 2>&1
! grep -q "WARNING" "$TMP/out_slow2" || { cat "$TMP/out_slow2"; fail "#128a warning should NOT fire when CODING_DISPATCH_TIMEOUT is explicitly set"; }
echo "test #128a slow-gate warning suppressed when timeout explicit PASS"

# (B3) rc=124 (the external timeout tripped) must say TIMEOUT explicitly and name the cap,
# never a generic empty-diff fail.
mkdir -p "$TMP/timeoutbin2"
printf '#!/usr/bin/env bash\nif [ "${4:-}" = bash ]; then shift 3; exec "$@"; fi\nsleep 2\nexit 124\n' > "$TMP/timeoutbin2/timeout"; chmod +x "$TMP/timeoutbin2/timeout"
P_rc124="$TMP/rc124_parent"; new_parent "$P_rc124"
PATH="$TMP/timeoutbin2:$TMP/bin:$PATH" CODING_DISPATCH_TIMEOUT=1s bash "$CD" --in-place codex "$P_rc124" "$TMP/prompt" "true" >"$TMP/out_rc124" 2>&1; rc=$?
[ "$rc" -eq 11 ] || { cat "$TMP/out_rc124"; fail "#128a rc=124 should report a worker timeout, got $rc"; }
grep -q "TIMEOUT" "$TMP/out_rc124" || { cat "$TMP/out_rc124"; fail "#128a rc=124 fail message must say TIMEOUT explicitly"; }
grep -qi "15m\|CODING_DISPATCH_TIMEOUT" "$TMP/out_rc124" || { cat "$TMP/out_rc124"; fail "#128a TIMEOUT message should name the cap that was hit"; }
! grep -q "empty diff (agent changed nothing" "$TMP/out_rc124" || { cat "$TMP/out_rc124"; fail "#128a rc=124 must not surface as a generic empty-diff fail"; }
echo "test #128a rc=124 fail message says TIMEOUT and names the cap PASS"

# ============================ #128b: DISPATCH=ok-noop marker ============================

# Real repos gitignore _coding-result.json (so git status never sees it) — reproduce that here,
# since the whole bug is that the marker is invisible to the empty-diff check.
new_parent_gitignoring_marker() {
  local p="$1"; mkdir -p "$p"; git -C "$p" init -q
  echo base > "$p/tracked.txt"
  echo "_coding-result.json" > "$p/.gitignore"
  git -C "$p" add -A; git -C "$p" commit -qm base
}

# (C1) legitimate no-op: rc=0, empty diff, but a present+parseable marker ⇒ DISPATCH=ok-noop, exit 0.
P_noop="$TMP/legit_noop_parent"; new_parent_gitignoring_marker "$P_noop"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf '{"status":"complete","files_written":[],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
# Final gates also apply to marker-backed no-ops.
for scenario in gate_fails gate_passes require_present require_absent require_ignored require_directory require_subdir worktree_fails no_gate; do
  P_noop_gate="$TMP/noop_$scenario"; new_parent_gitignoring_marker "$P_noop_gate"
  noop_workdir="$P_noop_gate"
  noop_args=(--in-place)
  noop_slug=""
  noop_gate=true
  noop_expected=0
  case "$scenario" in
    gate_fails) noop_gate=false; noop_expected=1 ;;
    require_present) noop_args=(--in-place --require-file tracked.txt) ;;
    require_ignored)
      echo ignored.txt >> "$P_noop_gate/.gitignore"
      echo present > "$P_noop_gate/ignored.txt"
      git -C "$P_noop_gate" add .gitignore; git -C "$P_noop_gate" commit -qm ignore
      noop_args=(--in-place --require-file ignored.txt); noop_expected=13 ;;
    require_absent) noop_args=(--in-place --require-file missing.txt); noop_expected=13 ;;
    require_directory|require_subdir)
      mkdir -p "$P_noop_gate/sub"
      echo base > "$P_noop_gate/sub/nested.txt"
      git -C "$P_noop_gate" add -A; git -C "$P_noop_gate" commit -qm subdir
      if [ "$scenario" = require_directory ]; then
        noop_args=(--in-place --require-file sub); noop_expected=13
      else
        noop_args=(--in-place --require-file sub/nested.txt); noop_workdir="$P_noop_gate/sub"
      fi
      ;;
    worktree_fails) noop_args=(--worktree); noop_slug=noop-gate; noop_gate=false; noop_expected=1 ;;
    no_gate) noop_gate="" ;;
  esac
  CODING_DISPATCH_WORKTREE="$noop_slug" bash "$CD" ${noop_args[@]+"${noop_args[@]}"} codex "$noop_workdir" "$TMP/prompt" "$noop_gate" >"$TMP/noop_out" 2>"$TMP/noop_err"; rc=$?
  noop_label="noop ${scenario//_/ }"
  [ "$rc" -eq "$noop_expected" ] || { cat "$TMP/noop_out" "$TMP/noop_err"; fail "$noop_label: expected rc $noop_expected, got $rc"; }
  if [ "$noop_expected" -eq 0 ]; then
    grep -q 'DISPATCH=ok-noop' "$TMP/noop_out" || fail "$noop_label: missing ok-noop"
  else
    ! grep -q 'DISPATCH=ok-noop' "$TMP/noop_out" "$TMP/noop_err" || fail "$noop_label: reported ok-noop"
  fi
  case "$scenario" in
    gate_fails|worktree_fails)
      grep -q 'DISPATCH=fail: build/vet failed' "$TMP/noop_out" || fail "$noop_label: missing build failure" ;;
    require_absent) grep -q 'required file' "$TMP/noop_err" || fail "$noop_label: missing required file diagnostic" ;;
    no_gate) grep -q 'no build gate ran' "$TMP/noop_err" || fail "$noop_label: missing no-gate diagnostic" ;;
  esac
  if [ "$scenario" = worktree_fails ]; then
    [ -d "$(expected_wt "$P_noop_gate" noop-gate)" ] || fail "$noop_label: worktree was removed"
  fi
  echo "test $noop_label PASS"
done

mkdir -p "$TMP/cap128b"
TMPDIR="$TMP/cap128b" bash "$CD" --in-place codex "$P_noop" "$TMP/prompt" "true" >"$TMP/out_noop" 2>&1; rc=$?
[ -z "$(find "$TMP/cap128b" -name 'coding-dispatch-cap.*')" ] || fail "#128b leaked capture dir"
[ "$rc" -eq 0 ] || { cat "$TMP/out_noop"; fail "#128b legit no-op (gitignored marker, rc=0, valid marker) should exit 0, got $rc"; }
grep -q "DISPATCH=ok-noop" "$TMP/out_noop" || { cat "$TMP/out_noop"; fail "#128b legit no-op should emit DISPATCH=ok-noop"; }
echo "test #128b DISPATCH=ok-noop on legitimate no-op PASS"

# (C2) genuine rc=0 failure with NO marker file must still fail (not be mistaken for ok-noop).
P_genuine="$TMP/genuine_fail_parent"; new_parent_gitignoring_marker "$P_genuine"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/codex"; chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_genuine" "$TMP/prompt" "true" >"$TMP/out_genuine" 2>&1; rc=$?
[ "$rc" -eq 10 ] || { cat "$TMP/out_genuine"; fail "#128b genuine no-marker failure should still exit 10, got $rc"; }
grep -q "DISPATCH=fail" "$TMP/out_genuine" || { cat "$TMP/out_genuine"; fail "#128b genuine failure should emit DISPATCH=fail"; }
! grep -q "ok-noop" "$TMP/out_genuine" || { cat "$TMP/out_genuine"; fail "#128b genuine failure must NOT be marked ok-noop"; }
echo "test #128b DISPATCH=fail still on genuine rc=0 no-marker failure PASS"

P_tdd="$TMP/tdd_legit_parent"; new_parent_gitignoring_marker "$P_tdd"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "tdd committed change" > "$wd/tdd_task.txt"
git -C "$wd" add -A
git -C "$wd" commit -qm "tdd task commit"
printf '{"status":"complete","files_written":["tdd_task.txt"],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
before_head="$(git -C "$P_tdd" rev-parse HEAD)"
bash "$CD" --in-place codex "$P_tdd" "$TMP/prompt" "true" >"$TMP/out_tdd_legit" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_tdd_legit"; fail "FINDING1 legit TDD commit + gitignored marker should exit 0, got $rc"; }
after_head="$(git -C "$P_tdd" rev-parse HEAD)"
[ "$after_head" != "$before_head" ] || fail "FINDING1 the TDD commit should still be at HEAD (must not be unwound)"
[ "$(git -C "$P_tdd" rev-list --count "$before_head".."$after_head")" -eq 1 ] || fail "FINDING1 exactly one TDD commit should remain on top of BASE (a soft-reset would collapse it away)"
git -C "$P_tdd" log -1 --format=%s "$after_head" | grep -q "tdd task commit" || fail "FINDING1 the original TDD commit message must be preserved"
! grep -q "stray commit" "$TMP/out_tdd_legit" || { cat "$TMP/out_tdd_legit"; fail "FINDING1 legitimate TDD commit must not be reported/treated as a stray commit"; }
echo "test FINDING1 legitimate TDD commit with gitignored marker is not unwound PASS"

# A worker commit without a marker is unfinished, and its commit stays on the branch.
P_stray="$TMP/stray_commit_parent"; new_parent "$P_stray"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "stray change" > "$wd/stray.txt"
git -C "$wd" add -A
git -C "$wd" commit -qm "oops committed without being asked"
STUB
chmod +x "$TMP/bin/codex"
before_head="$(git -C "$P_stray" rev-parse HEAD)"
bash "$CD" --in-place codex "$P_stray" "$TMP/prompt" "true" >"$TMP/out_stray" 2>&1; rc=$?
[ "$rc" -eq 10 ] || { cat "$TMP/out_stray"; fail "worker commit without a marker must be unfinished, got rc=$rc"; }
[ "$(git -C "$P_stray" rev-parse HEAD)" != "$before_head" ] || fail "worker commit without a marker must remain past BASE"
grep -q "no completion marker" "$TMP/out_stray" || { cat "$TMP/out_stray"; fail "missing marker must be reported"; }
[ -f "$P_stray/stray.txt" ] || fail "worker content must survive in its commit"
git -C "$P_stray" reset --hard -q HEAD >/dev/null 2>&1; git -C "$P_stray" clean -fdq >/dev/null 2>&1   # test cleanup only
echo "test worker commit without a marker preserved PASS"

# ============================ FINDING 3 + 4: --worktree report_fail patch survives
# CODING_DISPATCH_RM_ON_FAIL, in both settings ============================
P_wtfail0="$TMP/wt_fail_rm0_parent"; new_parent "$P_wtfail0"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "wt fail change" > "$wd/wt_fail.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
CODING_DISPATCH_WORKTREE="slugFailRM0" bash "$CD" --worktree codex "$P_wtfail0" "$TMP/prompt" "false" >"$TMP/out_wtfail_rm0" 2>&1; rc=$?
[ "$rc" -eq 1 ] || { cat "$TMP/out_wtfail_rm0"; fail "FINDING4 --worktree report_fail RM_ON_FAIL=0 should exit 1, got $rc"; }
WT_FAIL0="$(expected_wt "$P_wtfail0" slugFailRM0)"
[ -d "$WT_FAIL0" ] || fail "FINDING4 --worktree report_fail RM_ON_FAIL=0 should salvage (leave) the worktree"
PATCH_WT0=$(printf '%s\n' "$P_wtfail0/.git/coding-dispatch-fail-patches/"slugFailRM0-*.patch)
[ ! -e "$WT_FAIL0/.failure-patch" ] || fail "worktree salvage must not leave the patch in the worktree's working tree"
[ ! -e "$(printf '%s\n' "$WT_FAIL0/coding-dispatch-fail-patches"/*.patch)" ] || fail "worktree salvage must not leave the patch in the worktree's working tree"
[ -s "$PATCH_WT0" ] || fail "FINDING4 --worktree report_fail RM_ON_FAIL=0 patch missing or empty: $PATCH_WT0"
grep -q "wt_fail.txt" "$PATCH_WT0" || fail "FINDING4 --worktree RM_ON_FAIL=0 patch should contain the agent's change"
# FINDING2 also applies to the worktree salvage path: the untracked file's status must stay `??`.
[ "$(git -C "$WT_FAIL0" status --porcelain -- wt_fail.txt)" = "?? wt_fail.txt" ] || fail "FINDING2 --worktree salvage must leave a pristine index for wt_fail.txt, got: $(git -C "$WT_FAIL0" status --porcelain -- wt_fail.txt)"
git -C "$P_wtfail0" worktree remove --force "$WT_FAIL0" 2>/dev/null || true
echo "test FINDING4 --worktree report_fail RM_ON_FAIL=0 patch retrievable + pristine index PASS"

P_wtfail1="$TMP/wt_fail_rm1_parent"; new_parent "$P_wtfail1"
# codex stub from the RM0 case above is still on PATH and still writes wt_fail.txt — reuse it.
CODING_DISPATCH_WORKTREE="slugFailRM1" CODING_DISPATCH_RM_ON_FAIL=1 bash "$CD" --worktree codex "$P_wtfail1" "$TMP/prompt" "false" >"$TMP/out_wtfail_rm1" 2>&1; rc=$?
[ "$rc" -eq 1 ] || { cat "$TMP/out_wtfail_rm1"; fail "FINDING3 --worktree report_fail RM_ON_FAIL=1 should exit 1, got $rc"; }
WT_FAIL1="$(expected_wt "$P_wtfail1" slugFailRM1)"
[ ! -d "$WT_FAIL1" ] || fail "FINDING3 RM_ON_FAIL=1 should still remove the worktree"
PATCH_PATH_RM1="$(sed -n 's/.*patch: \(.*\)$/\1/p' "$TMP/out_wtfail_rm1" | head -1)"
[ -n "$PATCH_PATH_RM1" ] || { cat "$TMP/out_wtfail_rm1"; fail "FINDING3 RM_ON_FAIL=1 fail message should print a retrievable patch path (previously the patch was NEVER written anywhere)"; }
[ -s "$PATCH_PATH_RM1" ] || fail "FINDING3 RM_ON_FAIL=1 patch missing or empty at $PATCH_PATH_RM1"
grep -q "wt_fail.txt" "$PATCH_PATH_RM1" || fail "FINDING3 RM_ON_FAIL=1 patch should contain the agent's change"
echo "test FINDING3 --worktree report_fail RM_ON_FAIL=1 patch survives worktree removal PASS"

# ============================ FINDING 4: --worktree + ok-noop removes the worktree ============================
P_wtnoop="$TMP/wt_noop_parent"; new_parent_gitignoring_marker "$P_wtnoop"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf '{"status":"complete","files_written":[],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
CODING_DISPATCH_WORKTREE="slugNoopWT" bash "$CD" --worktree codex "$P_wtnoop" "$TMP/prompt" "true" >"$TMP/out_wtnoop" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_wtnoop"; fail "FINDING4 --worktree ok-noop should exit 0, got $rc"; }
grep -q "DISPATCH=ok-noop" "$TMP/out_wtnoop" || { cat "$TMP/out_wtnoop"; fail "FINDING4 --worktree ok-noop should emit DISPATCH=ok-noop"; }
WT_NOOP="$(expected_wt "$P_wtnoop" slugNoopWT)"
[ -d "$WT_NOOP" ] || fail "named no-op worktree must remain"
git -C "$P_wtnoop" worktree list --porcelain | grep -Fq "worktree $WT_NOOP" || fail "named no-op registration missing"
git -C "$P_wtnoop" show-ref --verify --quiet refs/heads/slugNoopWT || fail "named no-op branch missing"
grep -q 'worktree kept at' "$TMP/out_wtnoop" || fail "named no-op retention message missing"
git -C "$P_wtnoop" worktree add -q -b reusedNoop "$(expected_wt "$P_wtnoop" reusedNoop)" HEAD
# Reuse requires the dispatcher's exact slug-derived path.

CODING_DISPATCH_WORKTREE=reusedNoop bash "$CD" --worktree codex "$P_wtnoop" "$TMP/prompt" true >"$TMP/out_reusednoop" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_reusednoop"; fail "FINDING4 reused no-op failed"; }
grep -q 'DISPATCH=ok-noop' "$TMP/out_reusednoop" || fail "FINDING4 reused no-op missing marker"
git -C "$P_wtnoop" show-ref --verify --quiet refs/heads/reusedNoop || fail "FINDING4 reused branch deleted"
echo "test FINDING4 --worktree + ok-noop keeps named worktree PASS"

# ============================ FINDING 5: slow-gate heuristic negative cases must NOT warn ============================
P_slowneg1="$TMP/slow_gate_neg1_parent"; new_parent "$P_slowneg1"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/codex"; chmod +x "$TMP/bin/codex"
bash "$CD" --in-place codex "$P_slowneg1" "$TMP/prompt" "go test ./... -run Foo" >"$TMP/out_slowneg1" 2>&1
! grep -q "WARNING" "$TMP/out_slowneg1" || { cat "$TMP/out_slowneg1"; fail "FINDING5 'go test ./... -run Foo' must NOT trigger the slow-gate warning"; }
echo "test FINDING5 'go test ./... -run Foo' does not warn PASS"

P_slowneg2="$TMP/slow_gate_neg2_parent"; new_parent "$P_slowneg2"
bash "$CD" --in-place codex "$P_slowneg2" "$TMP/prompt" "pytest tests/x.py::test_y" >"$TMP/out_slowneg2" 2>&1
! grep -q "WARNING" "$TMP/out_slowneg2" || { cat "$TMP/out_slowneg2"; fail "FINDING5 'pytest tests/x.py::test_y' must NOT trigger the slow-gate warning"; }
echo "test FINDING5 'pytest tests/x.py::test_y' does not warn PASS"

# ============================ ISSUE 155: gate advisory ============================
# Stub ruff and pytest to succeed
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/ruff"
chmod +x "$TMP/bin/ruff"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/pytest"
chmod +x "$TMP/bin/pytest"

# Restore codex stub that makes changes
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
[ -z "${CD_TEST_AGENT_MARKER:-}" ] || touch "$CD_TEST_AGENT_MARKER"
echo "changed line" > "$wd/agent_made_this.txt"
if [ "${STUB_COMMIT:-0}" = 1 ] && [ -d "$wd/.git" ]; then
  git -C "$wd" add agent_made_this.txt
  git -C "$wd" commit -qm worker
fi
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"

# Test 1: Makefile with lint, build-cmd ruff check . -> warns about lint and contains gate-target
P_adv1="$TMP/gate_adv1_parent"; new_parent "$P_adv1"
printf 'lint:\n\techo linting\n' > "$P_adv1/Makefile"
git -C "$P_adv1" add Makefile; git -C "$P_adv1" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv1" "$TMP/prompt" "ruff check ." >"$TMP/out_adv1" 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail "gate advisory test 1 should exit 0, got $rc"
grep -q "gate-target" "$TMP/out_adv1" || { cat "$TMP/out_adv1"; fail "Test 1: should contain gate-target token"; }
grep -q "lint" "$TMP/out_adv1" || { cat "$TMP/out_adv1"; fail "Test 1: warning should name lint"; }
occurrences=$(grep -c "gate-target" "$TMP/out_adv1")
[ "$occurrences" -eq 1 ] || fail "Test 1: should have exactly one warning, got $occurrences"
echo "test gate advisory 1 (warning printed once for skipped lint target) PASS"

# Test 2: Load-bearing negative: exit status is unchanged
P_adv2_with="$TMP/gate_adv2_with"; new_parent "$P_adv2_with"
printf 'lint:\n\techo linting\n' > "$P_adv2_with/Makefile"
git -C "$P_adv2_with" add Makefile; git -C "$P_adv2_with" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv2_with" "$TMP/prompt" "false" >"$TMP/out_adv2_with" 2>&1; rc_with=$?

P_adv2_without="$TMP/gate_adv2_without"; new_parent "$P_adv2_without"
bash "$CD" --in-place codex "$P_adv2_without" "$TMP/prompt" "false" >"$TMP/out_adv2_without" 2>&1; rc_without=$?

# The comparison only means anything if the advisory actually fired in the "with"
# arm. Without this assertion the test passes identically whether or not the
# feature exists at all — it would be comparing two runs that both did nothing.
grep -q "gate-target" "$TMP/out_adv2_with" || { cat "$TMP/out_adv2_with"; fail "Test 2: the 'with Makefile' arm must actually emit the advisory, or the exit-status comparison proves nothing"; }
! grep -q "gate-target" "$TMP/out_adv2_without" || { cat "$TMP/out_adv2_without"; fail "Test 2: the 'without Makefile' arm must not emit the advisory"; }
[ "$rc_with" -eq "$rc_without" ] || fail "Test 2: exit status with and without Makefile on failing build must be identical, got $rc_with vs $rc_without"
echo "test gate advisory 2 (exit status unchanged) PASS"

# Test 3: Build-cmd make lint -> silent
P_adv3="$TMP/gate_adv3_parent"; new_parent "$P_adv3"
printf 'lint:\n\techo linting\n' > "$P_adv3/Makefile"
git -C "$P_adv3" add Makefile; git -C "$P_adv3" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv3" "$TMP/prompt" "make lint" >"$TMP/out_adv3" 2>&1
! grep -q "gate-target" "$TMP/out_adv3" || { cat "$TMP/out_adv3"; fail "Test 3: build-cmd 'make lint' must be silent"; }
echo "test gate advisory 3 (build-cmd 'make lint' is silent) PASS"

# Test 4: No makefile in the workdir -> silent
P_adv4="$TMP/gate_adv4_parent"; new_parent "$P_adv4"
bash "$CD" --in-place codex "$P_adv4" "$TMP/prompt" "ruff check ." >"$TMP/out_adv4" 2>&1
! grep -q "gate-target" "$TMP/out_adv4" || { cat "$TMP/out_adv4"; fail "Test 4: no makefile must be silent"; }
echo "test gate advisory 4 (no makefile is silent) PASS"

# Test 5: Makefile with only non-gate targets (install, fmt) -> silent
P_adv5="$TMP/gate_adv5_parent"; new_parent "$P_adv5"
printf 'install:\n\techo install\nfmt:\n\techo fmt\n' > "$P_adv5/Makefile"
git -C "$P_adv5" add Makefile; git -C "$P_adv5" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv5" "$TMP/prompt" "ruff check ." >"$TMP/out_adv5" 2>&1
! grep -q "gate-target" "$TMP/out_adv5" || { cat "$TMP/out_adv5"; fail "Test 5: makefile with non-gate targets must be silent"; }
echo "test gate advisory 5 (non-gate targets is silent) PASS"

# Test 6: The parsing trap: LINT := ruff -> silent
P_adv6="$TMP/gate_adv6_parent"; new_parent "$P_adv6"
printf 'LINT := ruff\n' > "$P_adv6/Makefile"
git -C "$P_adv6" add Makefile; git -C "$P_adv6" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv6" "$TMP/prompt" "ruff check ." >"$TMP/out_adv6" 2>&1
! grep -q "gate-target" "$TMP/out_adv6" || { cat "$TMP/out_adv6"; fail "Test 6: variable assignment must not be parsed as a target"; }
echo "test gate advisory 6 (variable assignment trap is silent) PASS"

# Test 7: pr-ready and lint both present -> priority order
P_adv7="$TMP/gate_adv7_parent"; new_parent "$P_adv7"
printf 'lint:\n\techo linting\npr-ready:\n\techo pr-ready\n' > "$P_adv7/Makefile"
git -C "$P_adv7" add Makefile; git -C "$P_adv7" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv7" "$TMP/prompt" "ruff check ." >"$TMP/out_adv7" 2>&1
grep -q "pr-ready lint" "$TMP/out_adv7" || { cat "$TMP/out_adv7"; fail "Test 7: targets must be listed in priority order 'pr-ready lint'"; }
echo "test gate advisory 7 (priority order) PASS"

# Test 8: Deduplication on consecutive runs -> second is silent
P_adv8="$TMP/gate_adv8_parent"; new_parent "$P_adv8"
printf 'lint:\n\techo linting\n' > "$P_adv8/Makefile"
git -C "$P_adv8" add Makefile; git -C "$P_adv8" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv8" "$TMP/prompt" "ruff check ." >"$TMP/out_adv8_1" 2>&1
grep -q "gate-target" "$TMP/out_adv8_1" || { cat "$TMP/out_adv8_1"; fail "Test 8: first dispatch must warn"; }
git -C "$P_adv8" reset --hard HEAD -q && git -C "$P_adv8" clean -fdq
bash "$CD" --in-place codex "$P_adv8" "$TMP/prompt" "ruff check ." >"$TMP/out_adv8_2" 2>&1
! grep -q "gate-target" "$TMP/out_adv8_2" || { cat "$TMP/out_adv8_2"; fail "Test 8: second consecutive dispatch must be silent"; }
echo "test gate advisory 8 (deduplication on consecutive runs) PASS"

# Test 9: Deduplication does not over-suppress different command
P_adv9="$TMP/gate_adv9_parent"; new_parent "$P_adv9"
printf 'lint:\n\techo linting\n' > "$P_adv9/Makefile"
git -C "$P_adv9" add Makefile; git -C "$P_adv9" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv9" "$TMP/prompt" "ruff check ." >"$TMP/out_adv9_1" 2>&1
grep -q "gate-target" "$TMP/out_adv9_1" || { cat "$TMP/out_adv9_1"; fail "Test 9: first dispatch must warn"; }
git -C "$P_adv9" reset --hard HEAD -q && git -C "$P_adv9" clean -fdq
bash "$CD" --in-place codex "$P_adv9" "$TMP/prompt" "pytest" >"$TMP/out_adv9_2" 2>&1
grep -q "gate-target" "$TMP/out_adv9_2" || { cat "$TMP/out_adv9_2"; fail "Test 9: second dispatch with different command must warn again"; }
echo "test gate advisory 9 (different build-cmd re-warns) PASS"

# Test 10: DISPATCH_GATE_ADVISORY_TTL_SECS=0 warns on every run
P_adv10="$TMP/gate_adv10_parent"; new_parent "$P_adv10"
printf 'lint:\n\techo linting\n' > "$P_adv10/Makefile"
git -C "$P_adv10" add Makefile; git -C "$P_adv10" commit -qm "add Makefile"
DISPATCH_GATE_ADVISORY_TTL_SECS=0 bash "$CD" --in-place codex "$P_adv10" "$TMP/prompt" "ruff check ." >"$TMP/out_adv10_1" 2>&1
grep -q "gate-target" "$TMP/out_adv10_1" || { cat "$TMP/out_adv10_1"; fail "Test 10: first dispatch must warn"; }
git -C "$P_adv10" reset --hard HEAD -q && git -C "$P_adv10" clean -fdq
DISPATCH_GATE_ADVISORY_TTL_SECS=0 bash "$CD" --in-place codex "$P_adv10" "$TMP/prompt" "ruff check ." >"$TMP/out_adv10_2" 2>&1
grep -q "gate-target" "$TMP/out_adv10_2" || { cat "$TMP/out_adv10_2"; fail "Test 10: second dispatch with TTL=0 must warn again"; }
echo "test gate advisory 10 (TTL=0 disables suppression) PASS"

# Test 11: Warning goes to stderr, not stdout
P_adv11="$TMP/gate_adv11_parent"; new_parent "$P_adv11"
printf 'lint:\n\techo linting\n' > "$P_adv11/Makefile"
git -C "$P_adv11" add Makefile; git -C "$P_adv11" commit -qm "add Makefile"
bash "$CD" --in-place codex "$P_adv11" "$TMP/prompt" "ruff check ." >"$TMP/out_adv11_stdout" 2>"$TMP/out_adv11_stderr"
! grep -q "gate-target" "$TMP/out_adv11_stdout" || fail "Test 11: warning must not go to stdout"
grep -q "gate-target" "$TMP/out_adv11_stderr" || fail "Test 11: warning must go to stderr"
echo "test gate advisory 11 (warning goes to stderr) PASS"

# ============================ ISSUE 169: script-shaped gate advisory ============================
# Test 1: Runner detected, build-cmd skips it -> exactly one advisory naming bin/run-tests.sh
P_adv169_1="$TMP/gate_adv169_1_parent"; new_parent "$P_adv169_1"
mkdir -p "$P_adv169_1/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_1/bin/run-tests.sh"
git -C "$P_adv169_1" add bin/run-tests.sh; git -C "$P_adv169_1" commit -qm "add runner"
bash "$CD" --in-place codex "$P_adv169_1" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_1" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_adv169_1"; fail "Issue 169 Test 1: should exit 0, got $rc"; }
grep -q "gate-target" "$TMP/out_adv169_1" || { cat "$TMP/out_adv169_1"; fail "Issue 169 Test 1: should contain gate-target token"; }
grep -q "bin/run-tests.sh" "$TMP/out_adv169_1" || { cat "$TMP/out_adv169_1"; fail "Issue 169 Test 1: warning should name bin/run-tests.sh"; }
occurrences=$(grep -c "gate-target" "$TMP/out_adv169_1")
[ "$occurrences" -eq 1 ] || fail "Issue 169 Test 1: should have exactly one advisory, got $occurrences"
echo "test issue 169 gate advisory 1 (runner warning printed once) PASS"

# Test 2: Exit status is unchanged with and without the runner present.
P_adv169_2_with="$TMP/gate_adv169_2_with"; new_parent "$P_adv169_2_with"
mkdir -p "$P_adv169_2_with/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_2_with/bin/run-tests.sh"
git -C "$P_adv169_2_with" add bin/run-tests.sh; git -C "$P_adv169_2_with" commit -qm "add runner"
bash "$CD" --in-place codex "$P_adv169_2_with" "$TMP/prompt" "false" >"$TMP/out_adv169_2_with" 2>&1; rc_with=$?

P_adv169_2_without="$TMP/gate_adv169_2_without"; new_parent "$P_adv169_2_without"
bash "$CD" --in-place codex "$P_adv169_2_without" "$TMP/prompt" "false" >"$TMP/out_adv169_2_without" 2>&1; rc_without=$?

grep -q "gate-target" "$TMP/out_adv169_2_with" || { cat "$TMP/out_adv169_2_with"; fail "Issue 169 Test 2: the 'with runner' arm must actually emit the advisory, or the exit-status comparison proves nothing"; }
! grep -q "gate-target" "$TMP/out_adv169_2_without" || { cat "$TMP/out_adv169_2_without"; fail "Issue 169 Test 2: the 'without runner' arm must not emit the advisory"; }
[ "$rc_with" -eq "$rc_without" ] || fail "Issue 169 Test 2: exit status with and without runner on failing build must be identical, got $rc_with vs $rc_without"
echo "test issue 169 gate advisory 2 (exit status unchanged) PASS"

# Test 3: Build-cmd references run-tests.sh -> silent
P_adv169_3="$TMP/gate_adv169_3_parent"; new_parent "$P_adv169_3"
mkdir -p "$P_adv169_3/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_3/bin/run-tests.sh"
git -C "$P_adv169_3" add bin/run-tests.sh; git -C "$P_adv169_3" commit -qm "add runner"
bash "$CD" --in-place codex "$P_adv169_3" "$TMP/prompt" "bash bin/run-tests.sh" >"$TMP/out_adv169_3" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_adv169_3"; fail "full runner build command should exit 0, got $rc"; }
! grep -q "gate-target" "$TMP/out_adv169_3" || { cat "$TMP/out_adv169_3"; fail "Issue 169 Test 3: build-cmd referencing run-tests.sh must be silent"; }
echo "test issue 169 gate advisory 3 (build-cmd references runner is silent) PASS"

# Test 4: No makefile and no runner -> silent
P_adv169_4="$TMP/gate_adv169_4_parent"; new_parent "$P_adv169_4"
bash "$CD" --in-place codex "$P_adv169_4" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_4" 2>&1
! grep -q "gate-target" "$TMP/out_adv169_4" || { cat "$TMP/out_adv169_4"; fail "Issue 169 Test 4: no makefile and no runner must be silent"; }
echo "test issue 169 gate advisory 4 (no makefile and no runner is silent) PASS"

# Test 5: Regression pin for the runner-only shape: no Makefile, bin/run-tests.sh present, skipped -> warns
P_adv169_5="$TMP/gate_adv169_5_parent"; new_parent "$P_adv169_5"
mkdir -p "$P_adv169_5/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_5/bin/run-tests.sh"
git -C "$P_adv169_5" add bin/run-tests.sh; git -C "$P_adv169_5" commit -qm "add runner"
[ ! -f "$P_adv169_5/Makefile" ] || fail "Issue 169 Test 5 fixture must not have a Makefile"
bash "$CD" --in-place codex "$P_adv169_5" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_5" 2>&1
grep -q "gate-target" "$TMP/out_adv169_5" || { cat "$TMP/out_adv169_5"; fail "Issue 169 Test 5: runner-only repo must warn"; }
grep -q "bin/run-tests.sh" "$TMP/out_adv169_5" || { cat "$TMP/out_adv169_5"; fail "Issue 169 Test 5: warning should name bin/run-tests.sh"; }
echo "test issue 169 gate advisory 5 (runner-only repo warns) PASS"

# Test 6: Makefile gate target plus runner, build-cmd skips both -> one advisory names both
P_adv169_6="$TMP/gate_adv169_6_parent"; new_parent "$P_adv169_6"
mkdir -p "$P_adv169_6/bin"
printf 'lint:\n\techo linting\n' > "$P_adv169_6/Makefile"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_6/bin/run-tests.sh"
git -C "$P_adv169_6" add Makefile bin/run-tests.sh; git -C "$P_adv169_6" commit -qm "add gates"
bash "$CD" --in-place codex "$P_adv169_6" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_6" 2>&1
grep -q "gate-target" "$TMP/out_adv169_6" || { cat "$TMP/out_adv169_6"; fail "Issue 169 Test 6: combined skipped gates must warn"; }
grep -q "lint bin/run-tests.sh" "$TMP/out_adv169_6" || { cat "$TMP/out_adv169_6"; fail "Issue 169 Test 6: warning should name lint and bin/run-tests.sh in one advisory"; }
occurrences=$(grep -c "gate-target" "$TMP/out_adv169_6")
[ "$occurrences" -eq 1 ] || fail "Issue 169 Test 6: should have exactly one advisory, got $occurrences"
echo "test issue 169 gate advisory 6 (combined makefile and runner warning) PASS"

# Test 7: TTL/dedupe still holds for runner-only case
P_adv169_7="$TMP/gate_adv169_7_parent"; new_parent "$P_adv169_7"
mkdir -p "$P_adv169_7/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$P_adv169_7/bin/run-tests.sh"
git -C "$P_adv169_7" add bin/run-tests.sh; git -C "$P_adv169_7" commit -qm "add runner"
bash "$CD" --in-place codex "$P_adv169_7" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_7_1" 2>&1
grep -q "gate-target" "$TMP/out_adv169_7_1" || { cat "$TMP/out_adv169_7_1"; fail "Issue 169 Test 7: first runner-only dispatch must warn"; }
git -C "$P_adv169_7" reset --hard HEAD -q && git -C "$P_adv169_7" clean -fdq
bash "$CD" --in-place codex "$P_adv169_7" "$TMP/prompt" "ruff check ." >"$TMP/out_adv169_7_2" 2>&1
! grep -q "gate-target" "$TMP/out_adv169_7_2" || { cat "$TMP/out_adv169_7_2"; fail "Issue 169 Test 7: second identical runner-only dispatch within TTL must be silent"; }
echo "test issue 169 gate advisory 7 (runner-only deduplication) PASS"

# W5 scoped runner pins (also runnable alone for mutation verification).
wave5_partial_pins() (
set -eu
grep -qFx '# agent-dispatch-run-tests: partial runs exit 4' "$SELF_DIR/run-tests.sh" || fail 'W5 runner signature missing'
mkdir -p "$TMP/wave5-tools"
export PATH="$TMP/wave5-tools:$PATH"
repo=$(mktemp -d "${TMPDIR:-/tmp}/scoped-gate.XXXXXX")
[ -n "$repo" ] || exit 1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.com
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.com
git -C "$repo" init -q
mkdir -p "$repo/bin" "$repo/plugin/bin" "$repo/scripts"
printf '#!/usr/bin/env bash\n# agent-dispatch-run-tests: partial runs exit 4\nexit 0\n' > "$repo/bin/run-tests.sh"
cp "$repo/bin/run-tests.sh" "$repo/plugin/bin/run-tests.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$repo/scripts/test.sh"
git -C "$repo" add .
git -C "$repo" commit -qm fixture
export CD_TEST_AGENT_MARKER="$repo/agent-marker"
cat > "$TMP/wave5-tools/codex" <<'STUB'
#!/usr/bin/env bash
[ -z "${CD_TEST_AGENT_MARKER:-}" ] || touch "$CD_TEST_AGENT_MARKER"
echo changed >> agent_made_this.txt
git add agent_made_this.txt agent-marker; git commit -qm worker
printf '{"status":"complete"}' > _coding-result.json
STUB
chmod +x "$TMP/wave5-tools/codex"
for cmd in 'bash bin/run-tests.sh --shard 1/3' 'bash bin/run-tests.sh --shard=2/3' 'bash bin/run-tests.sh "--shard" 1/3' "bash bin/run-tests.sh '--shard=2/3'" 'bash bin/run-tests.sh --only x' 'bash bin/run-tests.sh --changed' 'bash plugin/bin/run-tests.sh --only x' 'bash bin/run-tests.sh "--only" x' "bash bin/run-tests.sh '--changed'"; do
 rc=0
 bash "$CD" --in-place codex "$repo" "$TMP/prompt" "$cmd" > "$TMP/scoped-out" 2>&1 || rc=$?
 [ "$rc" = 2 ] || fail "W5 refusal: $cmd (rc=$rc)"
 grep -qFx "DISPATCH=error: --build-cmd runs a partial gate (this runner's --only/--changed/--shard do not constitute the full gate); use the full runner as the build gate" "$TMP/scoped-out" || { cat "$TMP/scoped-out"; fail "W5 refusal output: $cmd"; }
 [ ! -e "$CD_TEST_AGENT_MARKER" ] || fail "W5 refusal launched agent: $cmd"
done
# Stub unrelated commands so acceptance is measured by dispatch success.
for tool in npm pytest tee; do printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$TMP/wave5-tools/$tool"; chmod +x "$TMP/wave5-tools/$tool"; done
for cmd in 'bash bin/run-tests.sh && npm --shard 1/3' 'bash bin/run-tests.sh && npm ci --only=production' 'bash bin/run-tests.sh && pytest --only-rerun Flaky' 'bash bin/run-tests.sh -j 4 2>&1 | tee --changed' 'bash bin/run-tests.sh; npm ci --only=production' 'bash bin/run-tests.sh || pytest --only-rerun x' 'bash bin/run-tests.sh || npm ci --only=production' 'bash bin/run-tests.sh # --only x' 'bash scripts/test.sh --changed' 'bash scripts/test.sh "--only" x' 'bash bin/run-tests.sh --timeout 600' 'bash bin/run-tests.sh --only-rerun Flaky'; do
 rc=0
 bash "$CD" --in-place codex "$repo" "$TMP/prompt" "$cmd" > "$TMP/scoped-out" 2>&1 || rc=$?
 [ "$rc" = 0 ] || { cat "$TMP/scoped-out"; fail "W5 acceptance: $cmd (rc=$rc)"; }
 [ -e "$CD_TEST_AGENT_MARKER" ] || fail "W5 acceptance never launched agent: $cmd"
 git -C "$repo" add .
 git -C "$repo" commit -qm 'record fixture work' || :
 if [[ "$cmd" = 'bash scripts/test.sh '* ]]; then
  grep -qF "gate-target advisory: --build-cmd '$cmd' may run a partial gate via scripts/test.sh" "$TMP/scoped-out" || fail 'W5 non-signature advisory'
  bash "$CD" --in-place codex "$repo" "$TMP/prompt" "$cmd" > "$TMP/scoped-repeat" 2>&1
  if grep -q 'may run a partial gate' "$TMP/scoped-repeat"; then fail 'W5 advisory TTL'; fi
  git -C "$repo" add .
  git -C "$repo" commit -qm 'record repeat work' || :
 else
  if grep -q 'may run a partial gate' "$TMP/scoped-out"; then fail "W5 unexpected partial advisory: $cmd"; fi
 fi
done
echo 'PASS W5 scoped runner pins'
)
wave5_partial_pins || exit $?
# W5 pins end

check_partial_refusal() {
 grep -qFx "DISPATCH=error: --build-cmd runs a partial gate (this runner's --only/--changed/--shard do not constitute the full gate); use the full runner as the build gate" "$1"
}
# Test 8: Partial runner invocation (--only test-a.sh) must refuse before agent launch.
P_adv169_8="$TMP/gate_adv169_8_parent"; new_parent "$P_adv169_8"
mkdir -p "$P_adv169_8/bin"
printf '#!/usr/bin/env bash\n# agent-dispatch-run-tests: partial runs exit 4\nexit 4\n' > "$P_adv169_8/bin/run-tests.sh"
git -C "$P_adv169_8" add bin/run-tests.sh; git -C "$P_adv169_8" commit -qm "add runner"
export CD_TEST_AGENT_MARKER="$TMP/partial-agent-8"
bash "$CD" --in-place codex "$P_adv169_8" "$TMP/prompt" "bash bin/run-tests.sh --only test-a.sh" >"$TMP/out_adv169_8" 2>&1; rc=$?
[ "$rc" -eq 2 ] || { cat "$TMP/out_adv169_8"; fail "Issue 169 Test 8: should exit 2, got $rc"; }
check_partial_refusal "$TMP/out_adv169_8" || { cat "$TMP/out_adv169_8"; fail "Issue 169 Test 8: --only test-a.sh refusal should explain the partial-gate exit contract"; }
[ ! -e "$CD_TEST_AGENT_MARKER" ] || fail "partial gate launched agent"
unset CD_TEST_AGENT_MARKER
echo "test issue 169 gate refusal 8 (--only test-a.sh refuses partial gate) PASS"

# Test 9: Partial runner invocation (--changed) must refuse before agent launch.
P_adv169_9="$TMP/gate_adv169_9_parent"; new_parent "$P_adv169_9"
mkdir -p "$P_adv169_9/bin"
printf '#!/usr/bin/env bash\n# agent-dispatch-run-tests: partial runs exit 4\nexit 4\n' > "$P_adv169_9/bin/run-tests.sh"
git -C "$P_adv169_9" add bin/run-tests.sh; git -C "$P_adv169_9" commit -qm "add runner"
export CD_TEST_AGENT_MARKER="$TMP/partial-agent-9"
bash "$CD" --in-place codex "$P_adv169_9" "$TMP/prompt" "bash bin/run-tests.sh --changed" >"$TMP/out_adv169_9" 2>&1; rc=$?
[ "$rc" -eq 2 ] || { cat "$TMP/out_adv169_9"; fail "Issue 169 Test 9: should exit 2, got $rc"; }
check_partial_refusal "$TMP/out_adv169_9" || { cat "$TMP/out_adv169_9"; fail "Issue 169 Test 9: --changed refusal should explain the partial-gate exit contract"; }
[ ! -e "$CD_TEST_AGENT_MARKER" ] || fail "partial gate launched agent"
unset CD_TEST_AGENT_MARKER
echo "test issue 169 gate refusal 9 (--changed refuses partial gate) PASS"

# Combined partial runner and skipped Makefile target still refuse before launch.
(
set -eu
P_adv169_both=$(mktemp -d "${TMPDIR:-/tmp}/partial-gates.XXXXXX")
[ -n "$P_adv169_both" ] || exit 1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.com
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.com
git -C "$P_adv169_both" init -q
mkdir -p "$P_adv169_both/bin"
printf 'lint:\n\t@true\n' > "$P_adv169_both/Makefile"
printf '#!/usr/bin/env bash\n# agent-dispatch-run-tests: partial runs exit 4\nexit 4\n' > "$P_adv169_both/bin/run-tests.sh"
git -C "$P_adv169_both" add Makefile bin/run-tests.sh
git -C "$P_adv169_both" commit -qm "add gates"
export CD_TEST_AGENT_MARKER="$TMP/partial-agent-both"
rc=0
bash "$CD" --in-place codex "$P_adv169_both" "$TMP/prompt" "bash bin/run-tests.sh --only test-a.sh" > "$TMP/out_adv169_both" 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "combined partial gate must exit 2"
check_partial_refusal "$TMP/out_adv169_both" || fail "combined partial gate needs refusal message"
[ ! -e "$CD_TEST_AGENT_MARKER" ] || fail "combined partial gate launched agent"
) || fail "combined advisory fixture failed"

# A nested plugin runner is not the repo-root gate.
(
set -eu
repo=$(mktemp -d "${TMPDIR:-/tmp}/nested-gate.XXXXXX")
[ -n "$repo" ] || exit 1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.com
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.com
git -C "$repo" init -q
mkdir -p "$repo/plugin/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$repo/plugin/bin/run-tests.sh"
printf 'test:\n\t@true\n' > "$repo/Makefile"
git -C "$repo" add .
git -C "$repo" commit -qm fixture
bash "$CD" --in-place codex "$repo" "$TMP/prompt" 'make test' > "$TMP/out_nested_gate" 2>&1
if grep -q gate-target "$TMP/out_nested_gate"; then fail 'nested plugin runner must not trigger gate-target advisory'; fi
) || fail 'nested gate fixture failed'
echo 'test nested plugin runner advisory PASS'

# ============================ #180: venv-pinned gate + disclosure ============================
# A fake <workdir>/.venv/bin/ruff shim, distinct from anything else on PATH (including the
# stub codex this suite installs), so a resolve against it proves the gate ran pinned to the
# workdir's own venv rather than whatever ruff the launching shell had.
P_venv180="$TMP/venv180_parent"; new_parent "$P_venv180"
mkdir -p "$P_venv180/.venv/bin"
cat > "$P_venv180/.venv/bin/ruff" <<'RUFF'
#!/usr/bin/env bash
echo "ruff 0.15.16-fixture"
RUFF
chmod +x "$P_venv180/.venv/bin/ruff"
git -C "$P_venv180" add -A; git -C "$P_venv180" commit -qm "add venv ruff shim"

bash "$CD" --in-place codex "$P_venv180" "$TMP/prompt" "ruff --version" >"$TMP/out_venv180" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_venv180"; fail "180: build-cmd 'ruff --version' against the workdir venv shim should exit 0, got $rc"; }
grep -qF "gate-env: " "$TMP/out_venv180" || { cat "$TMP/out_venv180"; fail "180: gate-env disclosure line is missing"; }
grep -qF "ruff=$P_venv180/.venv/bin/ruff ruff 0.15.16-fixture" "$TMP/out_venv180" || { cat "$TMP/out_venv180"; fail "180: gate-env line did not name the workdir venv ruff shim with its version"; }
echo "test 180 (venv-pinned gate resolves + discloses the workdir ruff) PASS"

# --no-venv opts back out: the gate must NOT resolve to the workdir venv shim.
git -C "$P_venv180" reset --hard -q HEAD; git -C "$P_venv180" clean -fdq
bash "$CD" --in-place --no-venv codex "$P_venv180" "$TMP/prompt" 'p="$(command -v ruff || true)"; printf "ruff_path=%s" "$p"' >"$TMP/out_venv180_noflag" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_venv180_noflag"; fail "180: --no-venv build-cmd should exit 0, got $rc"; }
grep -qF "ruff_path=$P_venv180/.venv/bin/ruff" "$TMP/out_venv180_noflag" && { cat "$TMP/out_venv180_noflag"; fail "180: --no-venv should not resolve ruff via the workdir venv"; }
echo "test 180 (--no-venv restores the inherited PATH) PASS"

# ============ gate ORDER: the scope gate runs before the build gate ============
# The scope gate is pure `git status`/`git diff`; the build gate EXECUTES what the agent wrote.
# An out-of-scope change must be refused without first running the agent's code. The build-cmd
# below records that it ran, so the assertion is on execution, not just on the message.
P_order="$TMP/gate_order_parent"; new_parent "$P_order"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "out of scope" > "$wd/not_allowed.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
BUILD_RAN="$TMP/gate_order.build_ran"; rm -f "$BUILD_RAN"
bash "$CD" --in-place --allow-path "allowed_only.txt" codex "$P_order" "$TMP/prompt" "touch $BUILD_RAN" >"$TMP/out_order" 2>&1; rc=$?
[ "$rc" -eq 13 ] || { cat "$TMP/out_order"; fail "gate order: out-of-scope change should exit 13, got $rc"; }
grep -q "scope gate: out-of-scope file changed: not_allowed.txt" "$TMP/out_order" || { cat "$TMP/out_order"; fail "gate order: scope-gate message missing/changed"; }
[ ! -e "$BUILD_RAN" ] || { cat "$TMP/out_order"; fail "gate order: the build gate EXECUTED before the scope gate refused the change"; }
echo "test gate order (scope gate refuses before the build gate executes) PASS"

# A passing scope gate still reaches the build gate, and a failing build still fails.
P_order2="$TMP/gate_order2_parent"; new_parent "$P_order2"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"; echo "in scope" > "$wd/allowed_only.txt"
git -C "$wd" add allowed_only.txt; git -C "$wd" commit -qm worker
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
BUILD_RAN2="$TMP/gate_order2.build_ran"; rm -f "$BUILD_RAN2"
bash "$CD" --in-place --allow-path "allowed_only.txt" codex "$P_order2" "$TMP/prompt" "touch $BUILD_RAN2; false" >"$TMP/out_order2" 2>&1; rc=$?
[ "$rc" -eq 1 ] || { cat "$TMP/out_order2"; fail "gate order: in-scope change with a failing build should exit 1, got $rc"; }
[ -e "$BUILD_RAN2" ] || { cat "$TMP/out_order2"; fail "gate order: an in-scope change must still reach the build gate"; }
grep -q "build/vet failed" "$TMP/out_order2" || { cat "$TMP/out_order2"; fail "gate order: build-failure message missing/changed"; }
echo "test gate order (in-scope change still reaches the build gate) PASS"

# ============ fail artifacts never land in the consumer's working tree ============
# --keep-on-fail promises the tree is left exactly as the agent left it. That promise is only
# true if the dispatcher's own artifacts (the fail patch, the scratch marker) are not in it.
P_art="$TMP/fail_artifacts_parent"; new_parent "$P_art"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
echo "keep me" > "$wd/agent_made_this.txt"
printf '{"status":"complete","files_written":["agent_made_this.txt"],"timestamp":"2026-01-01T00:00:00Z"}\n' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
bash "$CD" --in-place --keep-on-fail codex "$P_art" "$TMP/prompt" "false" >"$TMP/out_art" 2>&1; rc=$?
[ "$rc" -eq 12 ] || { cat "$TMP/out_art"; fail "fail artifacts: uncommitted kept work should exit 12, got $rc"; }
[ -f "$P_art/agent_made_this.txt" ] || fail "fail artifacts: --keep-on-fail must still leave the agent's file"
[ ! -e "$P_art/.failure-patch" ] || fail "fail artifacts: the patch must not be written into the working tree"
[ ! -e "$(printf '%s\n' "$P_art/coding-dispatch-fail-patches"/*.patch)" ] || fail "fail artifacts: the patch must not be written into the working tree"
[ ! -e "$P_art/_coding-result.json" ] || fail "fail artifacts: the scratch marker must be removed from the working tree on failure"
PATCH_ART=$(printf '%s\n' "$(git -C "$P_art" rev-parse --absolute-git-dir)/coding-dispatch-fail-patches"/*.patch)
[ -s "$PATCH_ART" ] || fail "fail artifacts: the patch must still exist under the git dir: $PATCH_ART"
grep -qF "$PATCH_ART" "$TMP/out_art" || { cat "$TMP/out_art"; fail "fail artifacts: the fail message must print the patch path"; }
grep -q "_coding-result.json" "$PATCH_ART" && fail "fail artifacts: the scratch marker must not appear in the captured patch"
# The only untracked path left is the agent's own file — nothing of the dispatcher's.
[ "$(git -C "$P_art" status --porcelain)" = "?? agent_made_this.txt" ] || fail "fail artifacts: --keep-on-fail tree is not exactly as the agent left it: $(git -C "$P_art" status --porcelain)"
echo "test fail artifacts (patch + marker stay out of the consumer's tree) PASS"

# The same holds after a plain revert: the tree is byte-clean and the patch is under .git/.
P_art2="$TMP/fail_artifacts_revert_parent"; new_parent "$P_art2"
bash "$CD" --in-place codex "$P_art2" "$TMP/prompt" "false" >"$TMP/out_art2" 2>&1; rc=$?
[ "$rc" -eq 12 ] || { cat "$TMP/out_art2"; fail "fail artifacts (revert): uncommitted work should exit 12, got $rc"; }
[ -z "$(git -C "$P_art2" status --porcelain)" ] || fail "fail artifacts (revert): tree should be byte-clean, got: $(git -C "$P_art2" status --porcelain)"
[ -s "$(printf '%s\n' "$(git -C "$P_art2" rev-parse --absolute-git-dir)/coding-dispatch-fail-patches"/*.patch)" ] || fail "fail artifacts (revert): patch missing under the git dir"
echo "test fail artifacts (revert path leaves a byte-clean tree) PASS"

# ============ md5_hex is portable and agrees across the two path-deriving callers ============
h="$(printf '%s' "abc" | md5_hex)"
[ "$h" = "900150983cd24fb0d6963f7d28e17f72" ] || fail "md5_hex: wrong digest for 'abc': $h"
case "$h" in [0-9a-f][0-9a-f]*) ;; *) fail "md5_hex: digest is not lowercase hex: $h";; esac
[ "${#h}" -eq 32 ] || fail "md5_hex: digest is not 32 chars: $h (${#h})"
echo "test md5_hex (portable bare hex digest) PASS"

# #185: coding-dispatch itself generates the builder-facing declaration in the
# effective brief. Exercise non-review agy and assert the stdin bytes it receives.
P_185="$TMP/author_overlap_parent"; new_parent "$P_185"
export AGY_BRIEF_CAPTURE="$TMP/author-overlap.brief"
cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
cat > "$AGY_BRIEF_CAPTURE"
printf 'agent change\n' > agent_made_this.txt
git add agent_made_this.txt; git commit -qm worker
printf '{"status":"complete","files_written":["agent_made_this.txt"],"timestamp":"2026-01-01T00:00:00Z"}\n' > _coding-result.json
STUB
chmod +x "$TMP/bin/agy"
PATH="$TMP/bin:/usr/bin:/bin" CODING_DISPATCH_TIMEOUT=0 bash "$CD" --in-place agy "$P_185" "$TMP/prompt" "true" >"$TMP/out_185" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_185"; fail "#185 agy dispatch should succeed, got rc $rc"; }
grep -qFx "If you authored both the fix and the tests that verify it, say so explicitly and name the mutation that should catch a regression in the changed code." "$AGY_BRIEF_CAPTURE" \
  || fail "#185 generated agy brief lacks the author-wrote-both declaration"
grep -qFx "If you shipped no new tests, say so explicitly." "$AGY_BRIEF_CAPTURE" \
  || fail "#185 generated agy brief does not explicitly cover shipping no new tests"
echo "test #185 generated non-review agy brief declares author/test overlap PASS"

# Snapshot-backed gates can materialize HEAD or inspect working files.
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
: "${wd:=$PWD}"
printf 'changed line\n' > "$wd/agent_made_this.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
STUB
chmod +x "$TMP/bin/codex"
P_187_head="$TMP/head_gate_parent"; new_parent "$P_187_head"
bash "$CD" --worktree codex "$P_187_head" "$TMP/prompt" "git archive HEAD >/dev/null" >"$TMP/out_187_head" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_187_head"; fail "#187 HEAD-derived gate should still run, got rc $rc"; }

P_187_working="$TMP/working_gate_parent"; new_parent "$P_187_working"
bash "$CD" --worktree codex "$P_187_working" "$TMP/prompt" "true # make test" >"$TMP/out_187_working" 2>&1; rc=$?
[ "$rc" -eq 0 ] || { cat "$TMP/out_187_working"; fail "#187 working-tree gate should succeed, got rc $rc"; }
echo "test snapshot-backed archive and working-tree gates PASS"


# #234: capacity verdict, stream capture, timeout priority and signal cleanup.
# BSD mktemp -t ignores TMPDIR; keep every fixture's brief and capture under its
# private directory so missing-brief injection and capture leak assertions work there.
real_mktemp234=$(command -v mktemp)
cat > "$TMP/bin/mktemp" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = -t ]; then
  exec "$real_mktemp234" "\$TMPDIR/\$2"
fi
exec "$real_mktemp234" "\$@"
STUB
chmod +x "$TMP/bin/mktemp"
mkdir -p "$TMP/cap234"

# Human-copy scoped cases begin
# Exercise a non-append regular-file destination with both streams busy.
# Stock macOS and Linux have no common process-fd inspection interface; this
# behavioural case also runs on Linux, where uutils tee exposes shared-offset loss.
# The two streams may interleave within a line, but no byte may be lost.
p_human="$TMP/parent-human-copy"; new_parent "$p_human"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
i=1
while [ "$i" -le 300 ]; do
  printf '\001\001\001\001\001\001\001\001\001\001\001\001\001\n'
  printf '\002\002\002\002\002\002\002\002\002\002\002\002\002\n' >&2
  i=$((i + 1))
done
exit 1
STUB
chmod +x "$TMP/bin/codex"
# Control bytes cannot occur in path diagnostics.
for ((run_human=1; run_human<=10; run_human++)); do
  TMPDIR="$TMP/cap234" bash "$CD" --in-place codex "$p_human" "$TMP/prompt" true > "$TMP/human-result" 2> "$TMP/human-stderr"; rc=$?
  [ "$rc" -eq 10 ] || fail "human copy run $run_human: expected empty worker result, got $rc"
  at_count=$(tr -cd '\001' < "$TMP/human-stderr" | wc -c)
  caret_count=$(tr -cd '\002' < "$TMP/human-stderr" | wc -c)
  [ "$at_count" -eq 3900 ] && [ "$caret_count" -eq 3900 ] || fail "human copy run $run_human: expected 3900 stdout and 3900 stderr control bytes, got $at_count and $caret_count"
done
echo 'test human copy (no payload bytes lost, ten non-append runs) PASS'
# The wrapper holds the writer's output until after its input closes, so the check fails whenever dispatch stops waiting for the writer.
p_order="$TMP/parent-human-order"; new_parent "$p_order"
real_cat=$(command -v cat)
mkdir "$TMP/order-bin"
cat > "$TMP/order-bin/cat" <<'WRAPPER'
#!/usr/bin/env bash
if [ -p /dev/stdin ]; then
  copy=$(mktemp "${TMPDIR:-/tmp}/human-copy.XXXXXX") || exit 1
  "$HUMAN_COPY_REAL_CAT" > "$copy"
  rc=$?
  sleep 2
  "$HUMAN_COPY_REAL_CAT" "$copy"
  output_rc=$?
  rm -f "$copy"
  [ "$rc" -eq 0 ] || exit "$rc"
  exit "$output_rc"
fi
exec "$HUMAN_COPY_REAL_CAT" "$@"
WRAPPER
chmod +x "$TMP/order-bin/cat"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
echo changed >> "$wd/tracked.txt"
printf '{"status":"complete"}' > "$wd/_coding-result.json"
dd if=/dev/zero bs=1024 count=64 2>/dev/null | tr '\000' '\002' >&2
STUB
chmod +x "$TMP/bin/codex"
# Drain stderr to EOF so even an unwaited writer finishes before inspection.
{
  HUMAN_COPY_REAL_CAT="$real_cat" PATH="$TMP/order-bin:$PATH" TMPDIR="$TMP/cap234" bash "$CD" --worktree codex "$p_order" "$TMP/prompt" 'echo HUMAN_COPY_GATE_MARKER >&2' > "$TMP/order-result"
} 2>&1 | "$real_cat" > "$TMP/order-stderr"; rc=$?
[ "$rc" -eq 0 ] || fail "human copy ordering dispatch: $rc"
python3 - "$TMP/order-stderr" <<'CHECK'
import pathlib, sys
payload = pathlib.Path(sys.argv[1]).read_bytes()
marker = b'HUMAN_COPY_GATE_MARKER\n'
if payload.count(marker) != 1 or b'\002' in payload.split(marker, 1)[-1]:
    sys.exit('FAIL: human copy payload after gate marker')
if payload.count(b'\002') != 64 * 1024:
    sys.exit('FAIL: human copy ordering payload lost')
CHECK
[ "$?" -eq 0 ] || fail 'human copy ordering'
echo 'test human copy ordering PASS'
# Human-copy scoped cases end
for case234 in a a-wt h b c d e f i j; do
  p234="$TMP/parent234-$case234"; new_parent "$p234"
  cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
wd=""; while [ $# -gt 0 ]; do [ "$1" = "-C" ] && { wd="$2"; shift 2; continue; }; shift; done
case "$CASE234" in
  a|a-wt|e|f|j) "$CODEX_LIMIT_FIXTURE" ;;
  c) "$CODEX_LIMIT_FIXTURE" '   Too many requests. Please try again later.   ' ;;
  i) "$CODEX_LIMIT_FIXTURE" "$(printf 'at capacity '; printf '%0288d' 0 | tr '0' x)" ;;
esac
case "$CASE234" in
  a|a-wt) echo 'Selected model is at capacity' >&2; exit 1 ;;
  h) echo 'session id: 0199f429-a1b2-4c3d'; echo 'HEAD is at a429b1c'; exit 1 ;;
  b) echo 'something broke'; exit 1 ;;
  c) printf '   Too many requests. Please try again later.   \nrate limited again\n'; exit 0 ;;
  d) echo OUT-LINE; echo ERR-LINE >&2; exit 1 ;;
  e) echo changed > "$wd/change.txt"; git -C "$wd" add change.txt; git -C "$wd" commit -qm worker; echo 'at capacity'; echo '{"status":"complete"}' > "$wd/_coding-result.json" ;;
  f) echo 'at capacity'; exit 1 ;;
  i) printf 'at capacity '; printf '%0288d\n' 0 | tr '0' x; exit 1 ;;
  j) printf 'garbage\0bytes\nSelected model is at capacity\n' >&2; exit 1 ;;
esac
STUB
  chmod +x "$TMP/bin/codex"
  extra234=(--in-place); [ "$case234" != a-wt ] || extra234=(--worktree)
  path234="$TMP/bin:$PATH"
  if [ "$case234" = f ]; then
    mkdir -p "$TMP/timeout234"
    printf '#!/usr/bin/env bash\nif [ "${4:-}" = bash ]; then shift 3; exec "$@"; fi\nshift 3\n"$@"\nsleep 2\nexit 124\n' > "$TMP/timeout234/timeout"
    chmod +x "$TMP/timeout234/timeout"
    path234="$TMP/timeout234:$path234"
  fi
  timeout234=15m; [ "$case234" != f ] || timeout234=1s
  : > "$TMP/err234"
  CODING_DISPATCH_TIMEOUT="$timeout234" TMPDIR="$TMP/cap234" CASE234="$case234" PATH="$path234" bash "$CD" codex "$p234" "$TMP/prompt" true ${extra234[@]+"${extra234[@]}"} > "$TMP/out234" 2>> "$TMP/err234"; rc=$?
  [ -z "$(find "$TMP/cap234" -name 'coding-dispatch-cap.*')" ] || fail "#234$case234 leaked capture dir"
  out="$(cat "$TMP/out234" "$TMP/err234")"
  case "$case234" in
    a|a-wt)
      [ "$rc" -eq 6 ] || fail "#234$case234 expected 6, got $rc: $out"
      suffix234='nothing to revert'; [ "$case234" != a-wt ] || suffix234='worktree cleaned'
      grep -qF "DISPATCH=fail: agent unavailable (capacity/rate limit) — rc=1, no work attempted: Selected model is at capacity. Please try a different model. — $suffix234" "$TMP/out234" || fail "#234$case234 verdict: $out"
      ! grep -qF 'empty diff (agent changed nothing' "$TMP/out234" || fail '#234 capacity labeled empty'
      if [ "$case234" = a-wt ]; then
        wt234="$(printf '%s\n' "$out" | sed -n 's/.*dispatching to codex in \(.*\) (timeout .*/\1/p' | head -1)"
        [ "$(git -C "$p234" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ] || fail '#234a-wt registration remains'
        [ -n "$wt234" ] && [ ! -d "$wt234" ] || fail '#234a-wt directory remains'
      fi ;;
    h|b) [ "$rc" -eq 10 ] && grep -qF 'empty diff (agent changed nothing, rc=1)' "$TMP/out234" || fail "#234$case234 negative: $out" ;;
    c) [ "$rc" -eq 6 ] || fail "#234c expected 6, got $rc"
      grep -qF 'rc=0, no work attempted: Too many requests. Please try again later. — nothing to revert' "$TMP/out234" || fail "#234c first trimmed diagnostic: $out" ;;

    d)
      grep -qx OUT-LINE "$TMP/err234" && ! grep -q ERR-LINE "$TMP/out234" && grep -qx ERR-LINE "$TMP/err234" && grep -qx 'WORKER| OUT-LINE' "$TMP/out234" && ! grep -v '^WORKER| ' "$TMP/out234" | grep -q OUT-LINE || fail '#234d streams crossed' ;;
    e) [ "$rc" -eq 0 ] && grep -q 'DISPATCH=ok' "$TMP/out234" || fail "#234e changes must win: $out" ;;
    f) [ "$rc" -eq 11 ] && grep -q TIMEOUT "$TMP/out234" && ! grep -q 'agent unavailable' "$TMP/out234" || fail '#234f timeout priority' ;;
    i) [ "$rc" -eq 6 ] || fail "#234i expected 6, got $rc"
      diagnostic234="$(sed -n 's/.*no work attempted: \(.*\) — nothing to revert/\1/p' "$TMP/out234")"
      [ "${#diagnostic234}" -eq 200 ] || fail "#234i diagnostic length: ${#diagnostic234}" ;;
    j) [ "$rc" -eq 6 ] && ! grep -aFq 'Binary file' "$TMP/out234" "$TMP/err234" || fail '#234j binary output verdict' ;;
  esac
  echo "test #234$case234 PASS"
done

mkdir -p "$TMP/cap234g"
p234="$TMP/parent234g"; new_parent "$p234"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
echo $$ > "$PID234"
sleep 30
STUB
chmod +x "$TMP/bin/codex"
TMPDIR="$TMP/cap234g" PID234="$TMP/pid234g" bash "$CD" --in-place codex "$p234" "$TMP/prompt" true > "$TMP/out234g" 2>&1 &
dispatch234=$!
for ((i234=0; i234<100; i234++)); do [ ! -f "$TMP/pid234g" ] || break; sleep 0.1; done
[ -f "$TMP/pid234g" ] || fail '#234g agent never started'
kill -TERM "$dispatch234"
for ((i234=0; i234<150; i234++)); do kill -0 "$dispatch234" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$dispatch234" 2>/dev/null || fail '#234g dispatch did not terminate'
wait "$dispatch234"; rc=$?
[ "$rc" -eq 143 ] && grep -qF 'DISPATCH=fail: interrupted (signal)' "$TMP/out234g" || fail '#234g interruption verdict'
! kill -0 "$(cat "$TMP/pid234g")" 2>/dev/null || fail '#234g agent survived'
[ -z "$(find "$TMP/cap234g" -name 'coding-dispatch-cap.*')" ] || fail '#234g capture remains'
! pgrep -f "tee.*$TMP/cap234g" >/dev/null || fail '#234g tee survived'
echo 'test #234g PASS'

# #234k: a capture reader must not wait for a writer that may never come. Here the agent
# launch dies before opening its output (the brief vanishes once capture is set up). A
# reader blocked in a FIFO open hung the dispatch; when the dispatcher was killed in that
# window, the blocked readers outlived it in the caller's process group.
mkdir -p "$TMP/cap234k" "$TMP/bin234k"
p234="$TMP/parent234k"; new_parent "$p234"
printf '#!/usr/bin/env bash\ntouch "$TMPDIR/agent-launched"\n' > "$TMP/bin/codex"
cat > "$TMP/bin234k/mkfifo" <<STUB
#!/usr/bin/env bash
"$(command -v mkfifo)" "\$@" || exit
rm -f "\$TMPDIR"/coding-dispatch-brief.*
STUB
chmod +x "$TMP/bin/codex" "$TMP/bin234k/mkfifo"
TMPDIR="$TMP/cap234k" PATH="$TMP/bin234k:$TMP/bin:$PATH" bash "$CD" --in-place codex "$p234" "$TMP/prompt" true > "$TMP/out234k" 2>&1 &
dispatch234=$!
for ((i234=0; i234<150; i234++)); do kill -0 "$dispatch234" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$dispatch234" 2>/dev/null; then
  # Reap only what this test launched: the dispatcher and its own children.
  kids234="$(pgrep -P "$dispatch234" || true)"
  kill -KILL "$dispatch234" ${kids234:+$kids234} 2>/dev/null
  wait "$dispatch234" 2>/dev/null
  fail '#234k dispatch hung on a capture reader with no writer'
fi
wait "$dispatch234"; rc=$?
[ "$rc" -eq 10 ] && grep -qFx 'DISPATCH=fail: empty diff (agent changed nothing, rc=1) — nothing to revert' "$TMP/out234k" || fail "#234k verdict rc=$rc: $(cat "$TMP/out234k")"
! pgrep -f "tee.*$TMP/cap234k" >/dev/null || fail '#234k tee survived'
[ ! -e "$TMP/cap234k/agent-launched" ] || fail '#234k agent launched'
[ -z "$(find "$TMP/cap234k" -name 'coding-dispatch-cap.*')" ] || fail '#234k capture remains'
echo 'test #234k PASS'

# #234l-n: exercise both capture streams in every remaining launch branch.
for branch234 in l m n; do
  agent234=agy; path234="$TMP/bin:$PATH"
  if [ "$branch234" != m ]; then
    path234="$TMP/bin:$TMP/no-timeout-bin"
  fi
  [ "$branch234" != l ] || agent234=codex
  for mode234 in capacity streams; do
    p234="$TMP/parent234-$branch234-$mode234"; new_parent "$p234"
    cat > "$TMP/bin/$agent234" <<'STUB'
#!/usr/bin/env bash
if [ "$MODE234" = capacity ]; then
  [ "${AGENT234:-}" != codex ] || "$CODEX_LIMIT_FIXTURE"
  echo 'Selected model is at capacity' >&2
else
  echo OUT-LINE; echo ERR-LINE >&2
fi
exit 1
STUB
    chmod +x "$TMP/bin/$agent234"
    : > "$TMP/err234"
    TMPDIR="$TMP/cap234" AGENT234="$agent234" MODE234="$mode234" PATH="$path234" bash "$CD" --in-place "$agent234" "$p234" "$TMP/prompt" true > "$TMP/out234" 2>> "$TMP/err234"; rc=$?
    if [ "$branch234" != m ]; then
      grep -q 'no timeout/gtimeout binary' "$TMP/err234" "$TMP/out234" || fail "#234$branch234 timeout present"
    fi
    if [ "$mode234" = capacity ]; then
      expected234=10; [ "$agent234" != codex ] || expected234=6
      [ "$rc" -eq "$expected234" ] || fail "#234$branch234 capacity rc=$rc"
      if [ "$agent234" = agy ]; then grep -q "possible limit, not confirmed: Selected model is at capacity" "$TMP/out234" || fail "agy possible limit missing"; fi
    else
      [ "$rc" -eq 10 ] || fail "#234$branch234 streams rc=$rc"
      grep -qx OUT-LINE "$TMP/err234" && ! grep -q ERR-LINE "$TMP/out234" && grep -qx ERR-LINE "$TMP/err234" && grep -qx 'WORKER| OUT-LINE' "$TMP/out234" && ! grep -v '^WORKER| ' "$TMP/out234" | grep -q OUT-LINE || fail "#234$branch234 streams crossed"
    fi
    [ -z "$(find "$TMP/cap234" -name 'coding-dispatch-cap.*')" ] || fail "#234$branch234 capture remains"
  done
  echo "test #234$branch234 PASS"
done

# #234o: kill the dispatcher from its err reader, before an agent can start.
mkdir -p "$TMP/cap234o" "$TMP/bin234o"
p234="$TMP/parent234o"; new_parent "$p234"
real_tee234=$(command -v tee)
cat > "$TMP/bin234o/tee" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *err.log*) echo $$ > "$TMPDIR/err.pid"; echo "$PPID" > "$TMPDIR/dispatch.pid"; kill -KILL "$PPID" ;;
  *) echo $$ > "$TMPDIR/out.pid" ;;
esac
exec "$REAL_TEE234" "$@"
STUB
cat > "$TMP/bin234o/codex" <<'STUB'
#!/usr/bin/env bash
touch "$TMPDIR/agent-launched"
exit 0
STUB
chmod +x "$TMP/bin234o/tee" "$TMP/bin234o/codex"
# Pause at the launch boundary so scheduling cannot let the agent beat the err tee.
cat > "$TMP/bin234o/env" <<'STUB'
trap 'if [ -n "${_tee_err:-}" ] && [ -z "${child:-}" ]; then sleep 1; fi' DEBUG
STUB
BASH_ENV="$TMP/bin234o/env" TMPDIR="$TMP/cap234o" REAL_TEE234="$real_tee234" PATH="$TMP/bin234o:$TMP/bin:$TMP/no-timeout-bin" bash "$CD" --in-place codex "$p234" "$TMP/prompt" true > "$TMP/out234o" 2>&1 &
dispatch234=$!
for ((i234=0; i234<30; i234++)); do
  [ ! -f "$TMP/cap234o/dispatch.pid" ] || break
  sleep 0.1
done
[ -f "$TMP/cap234o/dispatch.pid" ] || fail '#234o reader never started'
wait "$dispatch234" 2>/dev/null; rc=$?
[ "$rc" -eq 137 ] || fail "#234o expected SIGKILL, rc=$rc"
for ((i234=0; i234<30; i234++)); do
  pgrep -f "tee.*$TMP/cap234o" >/dev/null || break
  sleep 0.1
done
if pgrep -f "tee.*$TMP/cap234o" >/dev/null; then
  for pidfile234 in "$TMP/cap234o/out.pid" "$TMP/cap234o/err.pid"; do
    [ ! -f "$pidfile234" ] || kill -KILL "$(cat "$pidfile234")" 2>/dev/null || true
  done
  fail '#234o tee survived killed dispatcher'
fi
[ ! -e "$TMP/cap234o/agent-launched" ] || fail '#234o agent launched'
echo 'test #234o PASS'

# #234p: a daemonized child redirects its streams and cannot retain FIFO writers.
p234="$TMP/parent234p"; new_parent "$p234"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
sleep 20 >/dev/null 2>&1 & echo $! > "$PID234"
exit 0
STUB
chmod +x "$TMP/bin/codex"
TMPDIR="$TMP/cap234" PID234="$TMP/pid234p" bash "$CD" --in-place codex "$p234" "$TMP/prompt" true > "$TMP/out234p" 2>&1 &
dispatch234=$!
for ((i234=0; i234<50; i234++)); do
  kill -0 "$dispatch234" 2>/dev/null || break
  sleep 0.1
done
hung234=0
if kill -0 "$dispatch234" 2>/dev/null; then hung234=1; kill -KILL "$dispatch234"; fi
[ ! -f "$TMP/pid234p" ] || kill "$(cat "$TMP/pid234p")" 2>/dev/null || true
wait "$dispatch234" 2>/dev/null; rc=$?
[ "$hung234" -eq 0 ] && [ "$rc" -eq 10 ] || fail '#234p grandchild held capture open'
[ -f "$TMP/pid234p" ] || fail '#234p grandchild never started'
[ -z "$(find "$TMP/cap234" -name 'coding-dispatch-cap.*')" ] || fail '#234p capture remains'
echo 'test #234p PASS'

# #234q: FIFO creation failure must stop before descriptors or agents are opened.
mkdir -p "$TMP/bin234q" "$TMP/cap234q"
p234="$TMP/parent234q"; new_parent "$p234"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin234q/mkfifo"
printf '#!/usr/bin/env bash\ntouch "$TMPDIR/agent-launched"\n' > "$TMP/bin234q/codex"
chmod +x "$TMP/bin234q/mkfifo" "$TMP/bin234q/codex"
TMPDIR="$TMP/cap234q" PATH="$TMP/bin234q:$PATH" bash "$CD" --in-place codex "$p234" "$TMP/prompt" true > "$TMP/out234q" 2>&1; rc=$?
[ "$rc" -eq 2 ] && grep -qFx 'DISPATCH=error: could not create capture FIFOs' "$TMP/out234q" || fail '#234q did not fail closed'
[ ! -e "$TMP/cap234q/agent-launched" ] || fail '#234q agent launched'
[ -z "$(find "$TMP/cap234q" -name 'coding-dispatch-cap.*')" ] || fail '#234q capture remains'
echo 'test #234q PASS'

echo "ALL PASS"
