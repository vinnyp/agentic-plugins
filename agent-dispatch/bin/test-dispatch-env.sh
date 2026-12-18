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
  printf '%s\n' PWD SHLVL _ CODING_DISPATCH_BASE_SHA >> "$scratch/allowed"
  LC_ALL=C sort -u "$scratch/allowed" > "$scratch/allowed.sorted"
  LC_ALL=C sort "$scratch/$capture" > "$scratch/observed.sorted"
  LC_ALL=C comm -23 "$scratch/observed.sorted" "$scratch/allowed.sorted" > "$scratch/unexpected"
  [ ! -s "$scratch/unexpected" ] || fail 'unexpected environment names'
  has "$capture" HOME; has "$capture" PATH
  for name in FAKE_API_KEY OAUTH_CLIENT_SECRET ZZ_PLAIN_CANARY FAKE_DB_URL; do lacks "$capture" "$name"; done
  if grep -q fake_function "$scratch/$capture"; then fail 'exported function leaked'; fi
done
run --pass-env FAKE_API_KEY --pass-env-gate FAKE_DB_URL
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
for runtime in codex agy; do
  run
  lacks agent ZZ_PLAIN_CANARY
  BASH_ENV="$scratch/no-timer" run
  lacks agent ZZ_PLAIN_CANARY
  grep -q 'limit=none' "$scratch/out" || fail 'fallback timer branch not exercised'
done
runtime=codex
# Gate-scope passes reach setup as well. Captures live outside the worktree.
setup="perl -e 'print \"\$_\\n\" for sort keys %ENV' > '$scratch/setup'"
bash "$BIN_DIR/coding-dispatch.sh" --pass-env-gate FAKE_DB_URL --setup "$setup" codex "$scratch/repo" "$scratch/brief" "$gate" > "$scratch/out" 2> "$scratch/err" || fail setup
has setup FAKE_DB_URL; lacks setup FAKE_API_KEY; lacks setup ZZ_PLAIN_CANARY
mkdir -p "$scratch/repo/.venv/bin"
printf '.venv/\n' >> "$scratch/repo/.git/info/exclude"
venv_gate='case "$PATH" in "$PWD/.venv/bin:"*) exit 1 ;; esac'
DISPATCH_NO_VENV=1 bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$scratch/repo" "$scratch/brief" "$venv_gate" > "$scratch/out" 2> "$scratch/err" || fail 'no-venv translation'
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
