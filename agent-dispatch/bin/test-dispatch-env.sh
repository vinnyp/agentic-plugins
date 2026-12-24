#!/usr/bin/env bash
set -euo pipefail
BIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env
unset OPENAI_API_KEY CODEX_API_KEY
scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-env.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
mkdir -p "$scratch/bin" "$scratch/repo"
git -C "$scratch/repo" init -q -b main
printf 'base\n' > "$scratch/repo/file"
printf '_coding-result.json\n' > "$scratch/repo/.gitignore"
git -C "$scratch/repo" add .
git -C "$scratch/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
printf 'Complete a no-op.\n' > "$scratch/brief"
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
out=$(cd "$(dirname "$0")/.." && pwd)
printf '%s\n' "$@" > "$out/argv"
perl -e 'print "$_\n" for sort keys %ENV' > "$out/agent"
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
if [ -f "$out/change" ]; then
  printf 'changed\n' >> file
  printf '{"status":"complete"}' > _coding-result.json
else
  printf '{"status":"complete","files_written":[]}' > _coding-result.json
fi
STUB
cp "$scratch/bin/codex" "$scratch/bin/agy"
chmod +x "$scratch/bin/codex" "$scratch/bin/agy"
export PATH="$scratch/bin:$PATH"
export FAKE_API_KEY=dummy OAUTH_CLIENT_SECRET=dummy ZZ_PLAIN_CANARY=dummy FAKE_DB_URL=dummy
fake_function() { :; }
export -f fake_function
# The gate locates its capture beside the repository, without a passed control.
gate="perl -e 'print \"\$_\\n\" for sort keys %ENV' > '$scratch/gate'"
runtime=codex
run() {
  local rc=0
  bash "$BIN_DIR/coding-dispatch.sh" --in-place "$@" "$runtime" "$scratch/repo" "$scratch/brief" "$gate" > "$scratch/out" 2> "$scratch/err" || rc=$?
  [ "$rc" = 0 ] || fail "dispatch exit $rc"
}
has() { grep -qxF "$2" "$scratch/$1" || fail "$1 missing $2"; }
lacks() { if grep -qxF "$2" "$scratch/$1"; then fail "$1 leaked $2"; fi; }
run
for capture in agent gate; do
  options=()
  [ "$capture" != agent ] || options=(--runtime codex)
  "$BIN_DIR/lib/scrub-env.pl" ${options[@]+"${options[@]}"} --list > "$scratch/allowed"
  # Bash initializes these itself after exec; the gate also receives the base.
  printf '%s\n' PWD SHLVL _ >> "$scratch/allowed"
  [ "$capture" != gate ] || echo CODING_DISPATCH_BASE_SHA >> "$scratch/allowed"
  LC_ALL=C sort -u "$scratch/allowed" > "$scratch/allowed.sorted"
  LC_ALL=C sort "$scratch/$capture" > "$scratch/observed.sorted"
  LC_ALL=C comm -23 "$scratch/observed.sorted" "$scratch/allowed.sorted" > "$scratch/unexpected"
  [ ! -s "$scratch/unexpected" ] || fail 'unexpected environment names'
  has "$capture" HOME; has "$capture" PATH
  for name in FAKE_API_KEY OAUTH_CLIENT_SECRET ZZ_PLAIN_CANARY FAKE_DB_URL; do lacks "$capture" "$name"; done
  if grep -q fake_function "$scratch/$capture"; then fail 'exported function leaked'; fi
done
run --pass-env=FAKE_API_KEY --pass-env-gate=FAKE_DB_URL
has agent FAKE_API_KEY; has gate FAKE_API_KEY; has gate FAKE_DB_URL; lacks agent FAKE_DB_URL
grep -q 'env=allowlist pass_env=FAKE_API_KEY,gate:FAKE_DB_URL' "$scratch/out" || fail evidence
export CODING_DISPATCH_PASS_ENV=FAKE_API_KEY CODING_DISPATCH_PASS_ENV_GATE=FAKE_DB_URL
run
has agent FAKE_API_KEY; has gate FAKE_DB_URL; lacks agent FAKE_DB_URL
unset CODING_DISPATCH_PASS_ENV CODING_DISPATCH_PASS_ENV_GATE
export CODING_DISPATCH_CHILD_ENV=MYREPO_LEDGER=off
run
has agent MYREPO_LEDGER; has gate MYREPO_LEDGER
lacks agent CODING_DISPATCH_CHILD_ENV; lacks gate CODING_DISPATCH_CHILD_ENV
unset CODING_DISPATCH_CHILD_ENV
export OPENAI_API_KEY=dummy
run
has agent OPENAI_API_KEY; lacks gate OPENAI_API_KEY
grep -qxF 'shell_environment_policy.exclude=["OPENAI_API_KEY"]' "$scratch/argv" || fail 'missing codex shell exclusion'
export CODEX_API_KEY=dummy
run
has agent CODEX_API_KEY; lacks gate CODEX_API_KEY
grep -qxF 'shell_environment_policy.exclude=["OPENAI_API_KEY","CODEX_API_KEY"]' "$scratch/argv" || fail 'missing combined exclusion'
unset OPENAI_API_KEY CODEX_API_KEY
run
if grep -q shell_environment_policy "$scratch/argv"; then fail 'unexpected codex shell policy'; fi
export CODING_DISPATCH_INHERIT_ENV=1
run
has agent ZZ_PLAIN_CANARY; has gate FAKE_DB_URL
[ "$(grep -c '^⚠ environment inherited in full' "$scratch/err")" = 1 ] || fail 'warning count'
grep -q 'env=inherit pass_env=none' "$scratch/out" || fail 'inherit evidence'
export CODING_DISPATCH_INHERIT_ENV=0
run
lacks agent ZZ_PLAIN_CANARY
# Exercise both worker launch forms without changing production timer discovery.
cat > "$scratch/no-timer" <<'NO_TIMER'
trap 'case "$BASH_COMMAND" in TIMEOUT_BIN=*) dispatch_timeout_bin() { return 1; }; trap - DEBUG ;; esac' DEBUG
NO_TIMER
export GEMINI_API_KEY=dummy OPENAI_API_KEY=dummy
for runtime in codex agy; do
  run
  lacks agent ZZ_PLAIN_CANARY
  if [ "$runtime" = agy ]; then has agent GEMINI_API_KEY; lacks agent OPENAI_API_KEY; else has agent OPENAI_API_KEY; lacks agent GEMINI_API_KEY; fi
  BASH_ENV="$scratch/no-timer" run
  lacks agent ZZ_PLAIN_CANARY
  grep -q 'limit=none' "$scratch/out" || fail 'fallback timer branch not exercised'
done
unset GEMINI_API_KEY OPENAI_API_KEY
runtime=codex
# Gate-scope passes reach setup as well. Captures live outside the worktree.
mkdir -p "$scratch/repo/hooks"
cat > "$scratch/repo/hooks/post-checkout" <<HOOK
#!/usr/bin/env bash
perl -e 'print "\$_\\n" for sort keys %ENV' > "$scratch/checkout-names"
HOOK
chmod +x "$scratch/repo/hooks/post-checkout"
git -C "$scratch/repo" config core.hooksPath hooks
git -C "$scratch/repo" add hooks
git -C "$scratch/repo" -c core.hooksPath=/dev/null -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm checkout-hook
setup="perl -e 'print \"\$_\\n\" for sort keys %ENV' > '$scratch/setup'"
bash "$BIN_DIR/coding-dispatch.sh" --pass-env-gate FAKE_DB_URL --setup "$setup" codex "$scratch/repo" "$scratch/brief" "$gate" > "$scratch/out" 2> "$scratch/err" || fail setup
has checkout-names FAKE_DB_URL; lacks checkout-names FAKE_API_KEY; lacks checkout-names ZZ_PLAIN_CANARY
has setup FAKE_DB_URL; lacks setup FAKE_API_KEY; lacks setup ZZ_PLAIN_CANARY
mkdir -p "$scratch/repo/.venv/bin"
printf '.venv/\n' >> "$scratch/repo/.git/info/exclude"
venv_gate='case "$PATH" in "$PWD/.venv/bin:"*) exit 1 ;; esac'
DISPATCH_NO_VENV=yes bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$scratch/repo" "$scratch/brief" "$venv_gate" > "$scratch/out" 2> "$scratch/err" || fail 'no-venv translation'
before_worktrees=$(git -C "$scratch/repo" worktree list --porcelain)
export CODING_DISPATCH_INHERIT_ENV=yes
rc=0
bash "$BIN_DIR/coding-dispatch.sh" codex "$scratch/repo" "$scratch/brief" true > "$scratch/out" 2> "$scratch/err" || rc=$?
[ "$rc" = 2 ] || fail 'invalid inherit status'
[ "$(git -C "$scratch/repo" worktree list --porcelain)" = "$before_worktrees" ] || fail 'invalid inherit created worktree'
unset CODING_DISPATCH_INHERIT_ENV
# A changed worktree produces the ordinary gate failure and its scoped hint.
touch "$scratch/change"
for inherit in 0 1; do
  rc=0
  CODING_DISPATCH_INHERIT_ENV="$inherit" bash "$BIN_DIR/coding-dispatch.sh" --no-venv codex "$scratch/repo" "$scratch/brief" false > "$scratch/out" 2> "$scratch/err" || rc=$?
  [ "$rc" = 1 ] || fail "gate failure status $rc"
  if [ "$inherit" = 0 ]; then
    grep -q 'the gate ran with an allowlisted environment' "$scratch/err" || fail 'missing gate hint'
  elif grep -q 'the gate ran with an allowlisted environment' "$scratch/err"; then fail 'inherit gate hint'; fi
done
rm "$scratch/change"
for inherit in 0 1; do
  rc=0
  CODING_DISPATCH_INHERIT_ENV="$inherit" bash "$BIN_DIR/coding-dispatch.sh" --no-venv --setup false codex "$scratch/repo" "$scratch/brief" true > "$scratch/out" 2> "$scratch/err" || rc=$?
  [ "$rc" -ne 0 ] || fail 'setup should fail'
  if [ "$inherit" = 0 ]; then
    grep -q 'the setup ran with an allowlisted environment' "$scratch/err" || fail 'missing setup hint'
  elif grep -q 'the setup ran with an allowlisted environment' "$scratch/err"; then fail 'inherit setup hint'; fi
done
# Our own missing binary fixture exercises scrub exec failure classification.
mv "$scratch/bin/codex" "$scratch/bin/codex.saved"
# Retain needed tools while excluding any installed runtime from PATH.
for tool in jq perl git; do ln -s "$(command -v "$tool")" "$scratch/bin/$tool"; done
rc=0
PATH="$scratch/bin:/usr/bin:/bin" BASH_ENV="$scratch/no-timer" bash "$BIN_DIR/coding-dispatch.sh" --no-venv --in-place codex "$scratch/repo" "$scratch/brief" true > "$scratch/out" 2> "$scratch/err" || rc=$?
grep -q 'DISPATCH_RESULT kind=error reason=worker-exec-failed' "$scratch/out" || { sed -n '/^DISPATCH_RESULT /p' "$scratch/out"; fail 'exec failure classification'; }
echo 'PASS: scrubbed dispatch scopes, setup, runtimes, codex policy and inherit'

mv "$scratch/bin/codex.saved" "$scratch/bin/codex"

# The phase's own commit must scrub tracked repository hooks as well.
mkdir -p "$scratch/repo/hooks"
cat > "$scratch/repo/hooks/pre-commit" <<HOOK
#!/usr/bin/env bash
perl -e 'print "\$_\\n" for sort keys %ENV' > "$scratch/hook"
HOOK
chmod +x "$scratch/repo/hooks/pre-commit"
git -C "$scratch/repo" config core.hooksPath hooks
git -C "$scratch/repo" add hooks
# Initial fixture commit does not exercise the phase.
git -C "$scratch/repo" -c core.hooksPath=/dev/null -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm hooks
printf '### Task 1: environment\nChange file.\n' > "$scratch/plan"
touch "$scratch/change"
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
unset CODING_DISPATCH_PASS_ENV
CODING_DISPATCH_WORKTREE=phase-env bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --setup true --pass-env-gate FAKE_DB_URL --build-cmd true > "$scratch/phase.out" 2> "$scratch/phase.err" || { cat "$scratch/phase.out" "$scratch/phase.err"; fail 'phase hook dispatch'; }
has hook FAKE_DB_URL
lacks hook FAKE_API_KEY; lacks hook ZZ_PLAIN_CANARY
lacks agent FAKE_DB_URL
# Identity is retained without a pass list, and an alternate caller index is ignored.
[ "$(git -C "$scratch/repo" show -s --format='%an <%ae>|%cn <%ce>' phase-env)" = 'Fixture <fixture@example.invalid>|Fixture <fixture@example.invalid>' ] || fail 'phase identity'
GIT_INDEX_FILE="$scratch/foreign-index" CODING_DISPATCH_WORKTREE=phase-index bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --setup true --build-cmd true > "$scratch/index.out" 2> "$scratch/index.err" || { cat "$scratch/index.out" "$scratch/index.err"; fail 'phase index isolation'; }
[ ! -e "$scratch/foreign-index" ] || fail 'phase wrote caller index'
# A stub returns a silent stop once, then a no-op, to exercise phase reset/clean.
cat > "$scratch/retry-dispatch" <<'STUB'
#!/usr/bin/env bash
set -eu
out=$(cd "$(dirname "$0")" && pwd)
. "$out/phase-layout"
snapshot_layout "$(git -C "$2" rev-parse --show-toplevel)" "$CODING_DISPATCH_WORKTREE"
if [ ! -d "$SNAPSHOT_PATH" ]; then git -C "$2" worktree add -qb "$CODING_DISPATCH_WORKTREE" "$SNAPSHOT_PATH"; fi
if [ ! -e "$out/retry-seen" ]; then
  touch "$out/retry-seen"
  echo 'DISPATCH=fail: empty diff (agent changed nothing, rc=0)'
  echo 'WORKER_MESSAGE none'
  printf 'DISPATCH_EVIDENCE mode=worktree base=%s\n' "$(git -C "$SNAPSHOT_PATH" rev-parse HEAD)"
  echo 'DISPATCH_RESULT kind=unfinished reason=no-marker'
  exit 10
fi
echo 'DISPATCH_RESULT kind=ok reason=noop'
STUB
printf '. %q\n. %q\n' "$BIN_DIR/lib/hash.sh" "$BIN_DIR/lib/snapshot.sh" > "$scratch/phase-layout"
chmod +x "$scratch/retry-dispatch"
mkdir "$scratch/other"
git -C "$scratch/other" init -q -b main
echo base > "$scratch/other/file"
git -C "$scratch/other" add file
git -C "$scratch/other" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
echo keep > "$scratch/other/untracked"
other_head=$(git -C "$scratch/other" rev-parse HEAD)
for inherit in 0 1; do
  rm -f "$scratch/retry-seen"
  GIT_DIR="$scratch/other/.git" GIT_WORK_TREE="$scratch/other" CODING_DISPATCH_INHERIT_ENV="$inherit" CODING_DISPATCH_WORKTREE="phase-retry-$inherit" CODING_BUILD_PHASE_DISPATCH="$scratch/retry-dispatch" bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --build-cmd true > "$scratch/retry.out" 2> "$scratch/retry.err" || { cat "$scratch/retry.out" "$scratch/retry.err"; fail 'isolated retry'; }
  grep -q '^PHASE_RETRY ' "$scratch/retry.out" || fail 'retry path not exercised'
  [ "$(git -C "$scratch/other" rev-parse HEAD)" = "$other_head" ] || fail 'foreign HEAD changed'
  [ "$(cat "$scratch/other/untracked")" = keep ] || fail 'foreign untracked file changed'
done
# Dispatch must ignore foreign Git redirects in both environment modes.
foreign_branches=$(git -C "$scratch/other" for-each-ref)
foreign_worktrees=$(git -C "$scratch/other" worktree list --porcelain)
rm "$scratch/change"
for inherit in 0 1; do
  GIT_DIR="$scratch/other/.git" GIT_WORK_TREE="$scratch/other" CODING_DISPATCH_INHERIT_ENV="$inherit" CODING_DISPATCH_WORKTREE="dispatch-redirect-$inherit" bash "$BIN_DIR/coding-dispatch.sh" --setup true --no-venv codex "$scratch/repo" "$scratch/brief" true > "$scratch/redirect.out" 2> "$scratch/redirect.err" || { cat "$scratch/redirect.out" "$scratch/redirect.err"; fail 'dispatch foreign redirects'; }
  grep -q 'DISPATCH_RESULT kind=ok' "$scratch/redirect.out" || fail 'redirect dispatch result'
  [ "$(git -C "$scratch/other" for-each-ref)" = "$foreign_branches" ] || fail 'foreign branches changed'
  [ "$(git -C "$scratch/other" worktree list --porcelain)" = "$foreign_worktrees" ] || fail 'foreign worktrees changed'
  [ "$(git -C "$scratch/other" rev-parse HEAD)" = "$other_head" ] || fail 'foreign HEAD changed'
  [ "$(cat "$scratch/other/untracked")" = keep ] || fail 'foreign untracked changed'
done
touch "$scratch/change"
# Phase Git must scrub executable config, including clean filters and fsmonitor.
cat > "$scratch/filter" <<'STUB'
#!/usr/bin/env bash
set -eu
out=$(cd "$(dirname "$0")" && pwd)
perl -e 'print "$_\n" for sort keys %ENV' >> "$out/filter-names"
cat
STUB
cat > "$scratch/fsmonitor" <<'STUB'
#!/usr/bin/env bash
set -eu
out=$(cd "$(dirname "$0")" && pwd)
perl -e 'print "$_\n" for sort keys %ENV' >> "$out/fsmonitor-names"
printf 'token\0/\0'
STUB
chmod +x "$scratch/filter" "$scratch/fsmonitor"
git -C "$scratch/repo" config filter.envcap.clean "$scratch/filter"
git -C "$scratch/repo" config core.fsmonitor "$scratch/fsmonitor"
printf 'file filter=envcap\n' > "$scratch/repo/.gitattributes"
git -C "$scratch/repo" -c core.fsmonitor=false add .gitattributes
git -C "$scratch/repo" -c core.hooksPath=/dev/null -c core.fsmonitor=false -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm attributes
cat > "$scratch/capture-dispatch" <<'STUB'
#!/usr/bin/env bash
set -eu
out=$(cd "$(dirname "$0")" && pwd)
. "$out/phase-layout"
snapshot_layout "$(git -C "$2" rev-parse --show-toplevel)" "$CODING_DISPATCH_WORKTREE"
git -C "$2" -c core.hooksPath=/dev/null -c core.fsmonitor=false worktree add -qb "$CODING_DISPATCH_WORKTREE" "$SNAPSHOT_PATH"
echo capture >> "$SNAPSHOT_PATH/file"
git -C "$SNAPSHOT_PATH" -c core.fsmonitor=false -c filter.envcap.clean=cat add -A
tree=$(git -C "$SNAPSHOT_PATH" write-tree)
git -C "$SNAPSHOT_PATH" -c core.fsmonitor=false reset -q
: > "$out/filter-names"
: > "$out/fsmonitor-names"
printf 'DISPATCH_EVIDENCE mode=worktree snapshot=%s\n' "$tree"
echo 'DISPATCH_RESULT kind=ok reason=changes'
STUB
chmod +x "$scratch/capture-dispatch"
CODING_DISPATCH_WORKTREE=phase-capture CODING_BUILD_PHASE_DISPATCH="$scratch/capture-dispatch" bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --pass-env-gate=FAKE_DB_URL --build-cmd true > "$scratch/capture.out" 2> "$scratch/capture.err" || fail 'phase executable config'
for capture in filter-names fsmonitor-names; do
  has "$capture" FAKE_DB_URL
  lacks "$capture" FAKE_API_KEY; lacks "$capture" ZZ_PLAIN_CANARY
done
git -C "$scratch/repo" config --unset core.fsmonitor
git -C "$scratch/repo" config --unset filter.envcap.clean
: > "$scratch/repo/.gitattributes"
git -C "$scratch/repo" add .gitattributes
git -C "$scratch/repo" -c core.hooksPath=/dev/null commit -qm clear-filter-fixture
# Invalid names must be rejected before dispatch or worktree creation.
rc=0
CODING_DISPATCH_WORKTREE=phase-invalid bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --pass-env BAD-NAME --build-cmd true > "$scratch/invalid.out" 2>&1 || rc=$?
[ "$rc" = 2 ] || fail 'phase invalid pass name status'
if git -C "$scratch/repo" show-ref --verify --quiet refs/heads/phase-invalid; then fail 'invalid pass created branch'; fi
echo 'PASS: phase commit hook environment and early pass validation'

# Every public readiness launch must use the runtime-specific agent allowlist.
mkdir "$scratch/probe-bin"
cat > "$scratch/probe-bin/codex" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
out=$(cd "$(dirname "$0")/.." && pwd)
perl -e 'print "$_\n" for sort keys %ENV' > "$out/probe-codex-${1:-stdin}-names"
case "${1:-}" in
  --version) echo 'codex fixture'; exit 0 ;;
  login) echo 'Logged in'; exit 0 ;;
esac
printf '%s\n' "$@" > "$out/probe-codex-argv"
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
sed 's/^Using only your shell tool, run exactly: //' | bash -e
STUB
cat > "$scratch/probe-bin/agy" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
out=$(cd "$(dirname "$0")/.." && pwd)
perl -e 'print "$_\n" for sort keys %ENV' > "$out/probe-agy-${1:-stdin}-names"
if [ "${1:-}" = models ]; then
  printf 'gemini-4-neon-medium\tCoding\n'
else
  cat
fi
STUB
chmod +x "$scratch/probe-bin/codex" "$scratch/probe-bin/agy"
export PATH="$scratch/probe-bin:$PATH"
export OPENAI_API_KEY=dummy GEMINI_API_KEY=dummy
unset CODEX_SANDBOX CODEX_SESSION_ID AGY_SESSION_ID ANTIGRAVITY_SESSION
for probe in codex agy; do
  bash "$BIN_DIR/coding-preflight.sh" "$probe" > "$scratch/probe.out" 2> "$scratch/probe.err" || fail "$probe preflight"
done
for capture in probe-codex---version-names probe-codex-login-names probe-codex-exec-names probe-agy-models-names probe-agy-stdin-names; do
  lacks "$capture" FAKE_API_KEY; lacks "$capture" ZZ_PLAIN_CANARY
  if [[ "$capture" = probe-codex-* ]]; then
    has "$capture" OPENAI_API_KEY; lacks "$capture" GEMINI_API_KEY
  else
    has "$capture" GEMINI_API_KEY; lacks "$capture" OPENAI_API_KEY
  fi
done
grep -Fxq 'shell_environment_policy.exclude=["OPENAI_API_KEY"]' "$scratch/probe-codex-argv" || fail 'Codex probe shell key policy'
echo 'PASS: preflight, auth, print-form and exec runtime environments'
# Initialization must fail closed, even when a runtime is available.
for probe in codex agy; do
  rc=0
  DISPATCH_PERL=/nonexistent/scrub-perl bash "$BIN_DIR/coding-preflight.sh" "$probe" > "$scratch/closed.out" 2> "$scratch/closed.err" || rc=$?
  [ "$rc" = 1 ] || fail "$probe unusable scrub environment"
done
# dispatch-worker shares the allowlist for one-shot work and review bodies.
export PATH="$scratch/bin:$PATH"
reset_dispatch_env
. "$BIN_DIR/lib/test-codex-isolation.sh"
setup_codex_review_isolation "$scratch"
unset CODEX_API_KEY
export OPENAI_API_KEY=dummy GEMINI_API_KEY=dummy ANTHROPIC_API_KEY=dummy
cat > "$scratch/bin/worker-runtime" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
out=$(cd "$(dirname "$0")/.." && pwd)
runtime=${0##*/}
capture="$out/worker-$runtime"
case "${1:-}" in models|agent) capture="$capture-$1" ;; esac
perl -e 'print "$_\n" for sort keys %ENV' > "$capture"
printf '%s\n' "$@" > "$capture-argv"
case "${1:-}" in
  models) printf 'custom-id\tCustom Model\n'; exit 0 ;;
  agent) printf 'fixture-reviewer\n'; exit 0 ;;
esac
if [ "$runtime" = agy ] && [ -n "${GIT_CONFIG_GLOBAL:-}" ]; then
  [ -f "$GIT_CONFIG_GLOBAL" ] || exit 90
  case "$GIT_CONFIG_GLOBAL" in */dispatch-review-state.*/global.gitconfig) : > "$out/private-config-checked" ;; esac
fi
cat >/dev/null
printf 'Minor: file:1 checked; R1 ALIGN\n'
STUB
for runtime in codex agy claude; do
  cp "$scratch/bin/worker-runtime" "$scratch/bin/$runtime"
  chmod +x "$scratch/bin/$runtime"
done
worker_run() {
  local rc=0
  (cd "$scratch/repo"; "$BIN_DIR/dispatch-worker" --brief "$scratch/brief" --runtime "$runtime" --model custom-id --timeout 5s "$@") > "$scratch/worker.out" 2> "$scratch/worker.err" || rc=$?
  if [ "$rc" != 0 ]; then
    cat "$scratch/worker.err" >&2
    fail "worker $runtime ${mode:-edit} exit $rc"
  fi
}
for runtime in codex agy claude; do
  for mode in edit review; do
    options=()
    [ "$mode" != review ] || options=(--review)
    [ "$runtime" != agy ] || options+=(--agent fixture-reviewer)
    worker_run ${options[@]+"${options[@]}"}
    capture="worker-$runtime"
    has "$capture" HOME; has "$capture" PATH
    for name in FAKE_API_KEY OAUTH_CLIENT_SECRET ZZ_PLAIN_CANARY; do lacks "$capture" "$name"; done
    if grep -q fake_function "$scratch/$capture"; then fail 'worker function leaked'; fi
    case "$runtime" in
      codex) has "$capture" OPENAI_API_KEY
        grep -Fxq 'shell_environment_policy.exclude=["OPENAI_API_KEY"]' "$scratch/$capture-argv" || fail 'worker shell key policy' ;;
      agy) has "$capture" GEMINI_API_KEY
        for probe in agent models; do
          lacks "$capture-$probe" ZZ_PLAIN_CANARY
          lacks "$capture-$probe" FAKE_API_KEY
          if grep -q fake_function "$scratch/$capture-$probe"; then fail 'probe function leaked'; fi
        done
        if [ "$mode" = review ]; then
          grep -qxF GIT_CONFIG_GLOBAL "$scratch/$capture" || { cat "$scratch/worker.err"; fail 'private review config missing'; }
          [ -f "$scratch/private-config-checked" ] || fail 'private review config'
        fi ;;
      claude) has "$capture" ANTHROPIC_API_KEY ;;
    esac
    grep -qx 'DISPATCH_ENV env=allowlist pass_env=none' "$scratch/worker.err" || fail 'worker evidence'
    if grep -q DISPATCH_ENV "$scratch/worker.out"; then fail 'worker stdout evidence'; fi
    worker_run ${options[@]+"${options[@]}"} --pass-env=FAKE_API_KEY
    has "$capture" FAKE_API_KEY
    grep -qx 'DISPATCH_ENV env=allowlist pass_env=FAKE_API_KEY' "$scratch/worker.err" || fail 'worker pass evidence'
    CODING_DISPATCH_PASS_ENV=FAKE_API_KEY CODING_DISPATCH_PASS_ENV_GATE='invalid-name' worker_run ${options[@]+"${options[@]}"}
    has "$capture" FAKE_API_KEY
    CODING_DISPATCH_INHERIT_ENV=1 worker_run ${options[@]+"${options[@]}"}
    has "$capture" ZZ_PLAIN_CANARY
    grep -q fake_function "$scratch/$capture" || fail 'worker inherit function'
    [ "$(grep -c '^⚠ environment inherited in full' "$scratch/worker.err")" = 1 ] || fail 'worker inherit warning count'
    grep -qx 'DISPATCH_ENV env=inherit pass_env=none' "$scratch/worker.err" || fail 'worker inherit evidence'
  done
done
# Preserve native timeout exit classifications, including exec failure codes.
runtime=claude
cat > "$scratch/bin/claude" <<'STUB'
#!/usr/bin/env bash
exit "${WORKER_TEST_RC:-0}"
STUB
for expected in 124 125 126 127 137; do
  rc=0
  WORKER_TEST_RC=$expected CODING_DISPATCH_PASS_ENV=WORKER_TEST_RC "$BIN_DIR/dispatch-worker" --runtime claude --brief "$scratch/brief" --timeout 5s > "$scratch/worker.out" 2> "$scratch/worker.err" || rc=$?
  [ "$rc" = "$expected" ] || fail "worker classification $expected returned $rc"
done
mv "$scratch/bin/claude" "$scratch/bin/claude-hidden"
# Hide any installed runtime as well by checking lookup in a controlled PATH.
mkdir "$scratch/missing-bin"
for command in bash dirname perl od tr sort rm git stat; do
  ln -s "$(command -v "$command")" "$scratch/missing-bin/$command"
done
rc=0
PATH="$scratch/missing-bin" "$BIN_DIR/dispatch-worker" --runtime claude --brief "$scratch/brief" > "$scratch/worker.out" 2> "$scratch/worker.err" || rc=$?
[ "$rc" = 3 ] || fail 'missing worker runtime exit'
grep -q 'dispatch-worker: claude not on PATH' "$scratch/worker.err" || fail 'missing worker runtime message'
echo 'PASS: dispatch-worker runtime and roster environments'

# Doctor warns when the operator explicitly chooses full inheritance.
mkdir -p "$scratch/doctor-home" "$scratch/doctor-bin"
# shellcheck source=lib/agy-models.sh
. "$BIN_DIR/lib/agy-models.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$scratch/doctor-bin/codex"
cp "$scratch/doctor-bin/codex" "$scratch/doctor-bin/shellcheck"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s" "%s"\n' "$AGY_MODEL_CODING_DEFAULT" "$AGY_MODEL_REVIEW_DEFAULT" > "$scratch/doctor-bin/agy"
chmod +x "$scratch/doctor-bin/"*
rc=0
HOME="$scratch/doctor-home" ZDOTDIR="$scratch/doctor-home" CLAUDE_CONFIG_DIR="$scratch/doctor-home/config" \
  PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" CODING_DISPATCH_INHERIT_ENV=1 "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2>/dev/null || rc=$?
grep -q 'WARN.*8. CODING_DISPATCH_INHERIT_ENV=1: dispatches from this shell inherit everything' "$scratch/doctor.out" || fail 'doctor inherit warning'
[ "$rc" = 2 ] || fail 'doctor inherit warning exit'

error_case() {
  local expected=$1 line=$2 rc=0
  shift 2
  "$@" > "$scratch/error.out" 2> "$scratch/error.err" || rc=$?
  [ "$rc" = "$expected" ] || fail "error status: expected $expected got $rc"
  if [ -n "$line" ]; then grep -Fxq "$line" "$scratch/error.out" || fail 'missing stdout error contract';
  else [ ! -s "$scratch/error.out" ] || fail 'error polluted deliverable'; fi
}
error_case 2 'DISPATCH_RESULT kind=error reason=usage' bash "$BIN_DIR/coding-dispatch.sh" --pass-env BAD-NAME
error_case 2 'PHASE=error: invalid environment configuration' env CODING_DISPATCH_PASS_ENV=BAD-NAME bash "$BIN_DIR/coding-build-phase.sh" codex "$scratch/plan" "$scratch/repo" 1 --build-cmd true
error_case 2 'PREFLIGHT=error: invalid environment configuration' env CODING_DISPATCH_PASS_ENV=BAD-NAME bash "$BIN_DIR/coding-preflight.sh" codex
error_case 2 '' bash "$BIN_DIR/dispatch-worker" --pass-env BAD-NAME
error_case 2 '' env CODING_DISPATCH_PASS_ENV=BAD-NAME bash "$BIN_DIR/dispatch-worker" --runtime codex --brief "$scratch/brief"
error_case 3 '' env CODING_DISPATCH_PASS_ENV=BAD-NAME bash -c '. "$1/agy-auth-probe.sh"; agy_auth_probe' _ "$BIN_DIR"
for runtime in codex agy; do
  PATH="$scratch/probe-bin:$PATH" CODING_DISPATCH_PASS_ENV_GATE=BAD-NAME bash "$BIN_DIR/coding-preflight.sh" "$runtime" > "$scratch/gateless.out" 2> "$scratch/gateless.err" || fail 'gateless preflight rejected gate names'
done
mkdir "$scratch/profile-home"
for profile in .bash_profile .zprofile .zshrc; do : > "$scratch/profile-home/$profile"; done
printf 'export ZZ_PROFILE_SECRET=dummy\n' > "$scratch/profile-home/.bashrc"
rc=0
PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" HOME="$scratch/profile-home" ZDOTDIR="$scratch/profile-home" CLAUDE_CONFIG_DIR="$scratch/profile-home/config" CODING_DISPATCH_INHERIT_ENV=1 bash "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2> "$scratch/doctor.err" || rc=$?
grep -q 'WARN.*bash interactive.*ZZ_PROFILE_SECRET' "$scratch/doctor.out" || fail 'doctor inherited environment hid profile leak'
# Failure to generate the base set cannot produce a profile PASS.
cat > "$scratch/list-failure-perl" <<'STUB'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = --list ]; then exit 1; fi
done
exec perl "$@"
STUB
chmod +x "$scratch/list-failure-perl"
HOME="$scratch/doctor-home" ZDOTDIR="$scratch/doctor-home" CLAUDE_CONFIG_DIR="$scratch/doctor-home/config" PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" DISPATCH_PERL="$scratch/list-failure-perl" bash "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2> "$scratch/doctor.err" || :
grep -q '8. not evaluated:.*cannot list base environment names' "$scratch/doctor.out" || fail 'doctor base list failure'
if grep -q '^PASS[[:space:]]*8[.]' "$scratch/doctor.out"; then fail 'failed base list passed'; fi
# Explicit system Bash exercises empty arrays on macOS Bash 3.2.
if [ -x /bin/bash ]; then
  HOME="$scratch/doctor-home" ZDOTDIR="$scratch/doctor-home" CLAUDE_CONFIG_DIR="$scratch/doctor-home/config" PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" CODING_DISPATCH_INHERIT_ENV=1 /bin/bash "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2> "$scratch/doctor.err" || :
  grep -q 'PASS.*5. agy models: OK' "$scratch/doctor.out" || fail 'doctor Bash inherit models'
fi
HOME="$scratch/doctor-home" ZDOTDIR="$scratch/doctor-home" CLAUDE_CONFIG_DIR="$scratch/doctor-home/config" PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" CODING_DISPATCH_INHERIT_ENV=yes bash "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2> "$scratch/doctor.err" || :
grep -q 'WARN.*8. invalid environment setting: CODING_DISPATCH_INHERIT_ENV must be 0 or 1' "$scratch/doctor.out" || fail 'doctor invalid inherit'
if grep -q '^PASS[[:space:]]*8[.]' "$scratch/doctor.out"; then fail 'invalid inherit probed profiles'; fi
# Rejected input is never echoed, on either stream, by any launcher.
for launcher in coding-dispatch.sh coding-build-phase.sh coding-preflight.sh dispatch-worker; do
  for source in flag attached gate-attached unknown environment; do
    args=()
    case "$launcher" in
      coding-build-phase.sh) args=(codex "$scratch/plan" "$scratch/repo" 1 --build-cmd true) ;;
      coding-preflight.sh) args=(codex) ;;
    esac
    if [ "$source" != environment ]; then
      # Preflight accepts environment names through its environment only.
      [ "$launcher" != coding-preflight.sh ] || continue
      case "$source" in
        flag) args+=(--pass-env 'FAKE_API_KEY=dummy-secret-value') ;;
        attached) args+=(--pass-env=FAKE_API_KEY=dummy-secret-value) ;;
        gate-attached)
          [ "$launcher" != dispatch-worker ] || continue
          args+=(--pass-env-gate=FAKE_API_KEY=dummy-secret-value) ;;
        unknown) args+=(--bogus=dummy-secret-value) ;;
      esac
      line=''
      case "$launcher" in
        coding-dispatch.sh) line='DISPATCH_RESULT kind=error reason=usage' ;;
        dispatch-worker)
          if [ "$source" = unknown ]; then line='dispatch-worker — dispatch a worker brief to a runtime.'; fi ;;
        coding-build-phase.sh)
          if [ "$source" = unknown ]; then line='PHASE=error: unknown option: --bogus'
          else line='PHASE=error: invalid environment name'; fi ;;
      esac
      error_case 2 "$line" bash "$BIN_DIR/$launcher" ${args[@]+"${args[@]}"}
    else
      line=''
      case "$launcher" in
        coding-dispatch.sh) line='DISPATCH_RESULT kind=error reason=usage' ;;
        coding-build-phase.sh) line='PHASE=error: invalid environment configuration' ;;
        coding-preflight.sh) line='PREFLIGHT=error: invalid environment configuration' ;;
      esac
      error_case 2 "$line" env CODING_DISPATCH_PASS_ENV='OK dummy-secret-value' bash "$BIN_DIR/$launcher" ${args[@]+"${args[@]}"}
      grep -q 'entry 2 is not a valid environment name' "$scratch/error.err" || fail 'bad entry position'
    fi
    if grep -q 'dummy-secret-value' "$scratch/error.out" "$scratch/error.err"; then fail 'rejected token echoed'; fi
  done
done
HOME="$scratch/doctor-home" ZDOTDIR="$scratch/doctor-home" CLAUDE_CONFIG_DIR="$scratch/doctor-home/config" PATH="$scratch/doctor-bin:$BIN_DIR:$PATH" CODING_DISPATCH_PASS_ENV='OK dummy-secret-value' bash "$BIN_DIR/agent-dispatch-doctor" > "$scratch/doctor.out" 2> "$scratch/doctor.err" || :
grep -q 'WARN.*8. invalid environment setting: CODING_DISPATCH_PASS_ENV: entry 2' "$scratch/doctor.out" || fail 'doctor rejected entry position'
if grep -q 'dummy-secret-value' "$scratch/doctor.out" "$scratch/doctor.err"; then fail 'doctor rejected token echoed'; fi
# Internal scope failures take precedence over name validation.
error_case 2 '' bash -c '. "$1/lib/worker-env.sh"; worker_env_add_keep invalid VALID_NAME' _ "$BIN_DIR"
grep -q 'scope must be agent or gate' "$scratch/error.err" || fail 'invalid scope diagnosis'
# A prefix error must never be mistaken for an inconclusive probe (2).
for probe in agy-auth agy-print-form codex-exec; do
  function_name=${probe//-/_}_probe
  error_case 3 '' bash -c '. "$1/$2-probe.sh"; worker_env_init() { return 0; }; worker_env_prefix() { return 2; }; "$3"' _ "$BIN_DIR" "$probe" "$function_name"
done
echo 'PASS: error contracts, gateless settings and doctor inherit policy'

# Keep entries have independent labels and counters for both scopes.
for scope in agent gate; do
  error_case 2 '' bash -c '
    . "$1/lib/worker-env.sh"
    worker_env_add_pass "$2" VALID
    worker_env_add_keep "$2" VALID
    worker_env_add_keep "$2" "BAD=dummy-secret-value"
  ' _ "$BIN_DIR" "$scope"
  grep -q "keep-$scope: entry 2 is not a valid environment name" "$scratch/error.err" || fail 'keep source and position'
  if grep -q dummy-secret-value "$scratch/error.out" "$scratch/error.err"; then fail 'keep value echoed'; fi
  error_case 2 '' bash -c '
    . "$1/lib/worker-env.sh"
    worker_env_add_keep "$2" VALID
    worker_env_add_pass "$2" "BAD=dummy-secret-value"
  ' _ "$BIN_DIR" "$scope"
  grep -q 'entry 1 is not a valid environment name' "$scratch/error.err" || fail 'keep advanced pass counter'
done
