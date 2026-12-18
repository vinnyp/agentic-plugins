#!/usr/bin/env bash
# Variables assigned here are consumed by the sourced library.
# shellcheck disable=SC2034
set -euo pipefail
BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
# shellcheck source=lib/timeout-bin.sh
. "$BIN_DIR/lib/timeout-bin.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/scrub-env.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
helper="$BIN_DIR/lib/scrub-env.pl"
perl_bin=$(command -v perl)
for policy in base codex agy claude; do
  options=()
  [ "$policy" = base ] || options=(--runtime "$policy")
  "$perl_bin" "$helper" --list ${options[@]+"${options[@]}"} > "$scratch/policy"
  cmp "$BIN_DIR/../test/fixtures/scrub-env/$policy.txt" "$scratch/policy"
done
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "PASS: $*"; }
names() { "$perl_bin" "$helper" "$@" -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV'; }
has() { grep -qxF "$1" "$scratch/names" || fail "missing name $1"; }
lacks() { if grep -qxF "$1" "$scratch/names"; then fail "unexpected name $1"; fi; }
status() {
 local expected=$1 actual=0; shift
 "$@" > "$scratch/out" 2> "$scratch/err" || actual=$?
 [ "$actual" = "$expected" ] || fail "expected status $expected, got $actual"
}
export FAKE_API_KEY=dummy OAUTH_CLIENT_SECRET=dummy ZZ_PLAIN_CANARY=dummy HOMEBREW_GITHUB_API_TOKEN=dummy HOMEBREW_PREFIX=/dummy
export OPENAI_API_KEY=dummy ANTHROPIC_API_KEY=dummy GEMINI_API_KEY=dummy
names > "$scratch/names"
"$perl_bin" "$helper" --list > "$scratch/base-list"
LC_ALL=C sort "$scratch/names" > "$scratch/sorted-names"
LC_ALL=C sort "$scratch/base-list" > "$scratch/sorted-base"
LC_ALL=C comm -23 "$scratch/sorted-names" "$scratch/sorted-base" > "$scratch/unexpected"
[ ! -s "$scratch/unexpected" ] || fail 'non-allowlisted name survived'
has HOME; has PATH; has HOMEBREW_PREFIX
for name in FAKE_API_KEY OAUTH_CLIENT_SECRET ZZ_PLAIN_CANARY HOMEBREW_GITHUB_API_TOKEN OPENAI_API_KEY ANTHROPIC_API_KEY; do lacks "$name"; done
names --keep FAKE_API_KEY > "$scratch/names"; has FAKE_API_KEY; lacks OAUTH_CLIENT_SECRET
names --runtime codex > "$scratch/names"; has OPENAI_API_KEY; lacks ANTHROPIC_API_KEY
names --runtime claude > "$scratch/names"; has ANTHROPIC_API_KEY; lacks OPENAI_API_KEY
names --runtime agy > "$scratch/names"; has GEMINI_API_KEY; lacks OPENAI_API_KEY
pass 'allowlist, exact keeps and runtime isolation'
dummy_function() { :; }
export -f dummy_function
env 'BAD-NAME=x' "$perl_bin" "$helper" -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
lacks BAD-NAME
if grep -q 'dummy_function' "$scratch/names"; then fail 'exported function survived'; fi
# A native execve fixture supplies an entry without an equals sign.
cat > "$scratch/malformed.py" <<'PY'
import ctypes, os, sys
libc = ctypes.CDLL(None)
args = [os.fsencode(x) for x in sys.argv[1:]]
argv = (ctypes.c_char_p * (len(args)+1))(*args, None)
envp = (ctypes.c_char_p * 2)(b'MALFORMED', None)
libc.execve(args[0], argv, envp)
raise SystemExit(1)
PY
timeout_bin=$(dispatch_timeout_bin) || fail 'no timeout helper available'
"$timeout_bin" -k 5 20 python3 "$scratch/malformed.py" "$perl_bin" "$helper" -- "$perl_bin" -e 'exit(exists $ENV{MALFORMED} ? 1 : 0)' || fail 'malformed environment hung or survived'
export SCRUB_MULTILINE=$'dummy spaces\ndummy second line' SCRUB_EMPTY=''
expected=$("$perl_bin" -MDigest::SHA=sha256_hex -e 'print sha256_hex($ENV{SCRUB_MULTILINE})')
actual=$("$perl_bin" "$helper" --keep SCRUB_MULTILINE -- "$perl_bin" -MDigest::SHA=sha256_hex -e 'print sha256_hex($ENV{SCRUB_MULTILINE})')
[ "$actual" = "$expected" ] || fail 'value checksum changed'
"$perl_bin" "$helper" --keep SCRUB_EMPTY -- "$perl_bin" -e 'exit(exists $ENV{SCRUB_EMPTY} && $ENV{SCRUB_EMPTY} eq "" ? 0 : 1)' || fail 'empty value lost'
status 127 "$perl_bin" "$helper" -- "$scratch/missing"
[ "$(wc -l < "$scratch/err" | tr -d ' ')" = 1 ] || fail 'exec error must be one line'
printf 'dummy\n' > "$scratch/nonexec"
status 126 "$perl_bin" "$helper" -- "$scratch/nonexec"
for option in --bogus '--runtime unknown' '--keep BAD-NAME'; do
 read -ra opts <<< "$option"
 status 2 "$perl_bin" "$helper" "${opts[@]}" -- true
done
status 2 "$perl_bin" "$helper" true
status 2 "$perl_bin" "$helper" --
"$perl_bin" "$helper" --list > "$scratch/list"
LC_ALL=C sort -c "$scratch/list"
grep -qx SSH_AUTH_SOCK "$scratch/list" || fail 'list missing allowed name'
# Deliberately kept signing socket, Go private-module scope, and author identity
# contain credential keywords; runtime login names are pinned separately.
if grep -Ev '^(SSH_AUTH_SOCK|GOPRIVATE|GIT_AUTHOR_NAME|GIT_AUTHOR_EMAIL)$' "$scratch/list" | grep -Eiq 'KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|PRIVATE|AUTH|_PAT($|_)|DSN|DATABASE_URL'; then fail 'login name in base list'; fi
pass 'malformed entries, values, exit codes and list'
# shellcheck source=lib/worker-env.sh
. "$BIN_DIR/lib/worker-env.sh"
status 2 bash -c '. "$1"; CODING_DISPATCH_INHERIT_ENV=bad; worker_env_init' _ "$BIN_DIR/lib/worker-env.sh"
status 3 bash -c '. "$1"; DISPATCH_PERL=/nonexistent/dummy-perl; worker_env_init' _ "$BIN_DIR/lib/worker-env.sh"
worker_env_init
[ "$WORKER_ENV_MODE:$WORKER_ENV_PASS_FIELD" = allowlist:none ] || fail 'empty defaults'
(
 . "$BIN_DIR/lib/worker-env.sh"
 export CODING_DISPATCH_INHERIT_ENV=0 CODING_DISPATCH_PASS_ENV=$'ZZ_PLAIN_CANARY FAKE_API_KEY\nFAKE_API_KEY UNSET_DUMMY' CODING_DISPATCH_PASS_ENV_GATE='OAUTH_CLIENT_SECRET FAKE_API_KEY UNSET_DUMMY' CODING_DISPATCH_CHILD_ENV=dummy
 worker_env_add_keep agent CODING_DISPATCH_CHILD_ENV
 worker_env_add_pass agent CODING_DISPATCH_PASS_ENV
 worker_env_init 2> "$scratch/warnings"
 [ "$WORKER_ENV_PASS_FIELD" = 'FAKE_API_KEY,ZZ_PLAIN_CANARY,gate:OAUTH_CLIENT_SECRET' ] || fail 'field ordering/deduplication'
 [ "$(grep -c 'UNSET_DUMMY is not set; skipped' "$scratch/warnings")" = 1 ] || fail 'unset warning count'
 scrub_run agent -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
 has FAKE_API_KEY; lacks OAUTH_CLIENT_SECRET
 for name in CODING_DISPATCH_CHILD_ENV CODING_DISPATCH_PASS_ENV CODING_DISPATCH_PASS_ENV_GATE CODING_DISPATCH_INHERIT_ENV; do lacks "$name"; done
 worker_env_prefix agent --runtime codex
 ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
 has OPENAI_API_KEY; has FAKE_API_KEY; lacks OAUTH_CLIENT_SECRET
 scrub_run gate -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
 has OAUTH_CLIENT_SECRET
 # Capture argv with a dummy Perl wrapper: only option names and env names.
 cat > "$scratch/perl-wrapper" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@"
SH
 chmod +x "$scratch/perl-wrapper"
 DISPATCH_PERL="$scratch/perl-wrapper"
 worker_env_prefix agent
 printf '%s\n' ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} > "$scratch/prefix"
 grep -qx FAKE_API_KEY "$scratch/prefix" || fail 'prefix missing name'
 if grep -qx dummy "$scratch/prefix"; then fail 'value in prefix'; fi
 scrub_run agent -- /dummy/command > "$scratch/argv"
 if grep -qx dummy "$scratch/argv"; then fail 'value in argv'; fi
 grep -qx FAKE_API_KEY "$scratch/argv" || fail 'name absent from argv'
 printf '%s\n' "$helper" --keep ZZ_PLAIN_CANARY --keep FAKE_API_KEY --keep FAKE_API_KEY --keep UNSET_DUMMY -- /dummy/command > "$scratch/expected-argv"
 cmp -s "$scratch/argv" "$scratch/expected-argv" || fail 'unexpected scrub argv'
)
(
 . "$BIN_DIR/lib/worker-env.sh"
 export CODING_DISPATCH_INHERIT_ENV=1
 worker_env_init
 worker_env_init
 worker_env_prefix gate
 [ "${#WORKER_ENV_PREFIX[@]}" -eq 0 ] || fail 'inherit prefix not empty'
 [ "$WORKER_ENV_PASS_FIELD" = none ] || fail 'inherit evidence'
 for i in 1 2 3; do scrub_run agent -- "$perl_bin" -e 'exit(exists $ENV{FAKE_API_KEY} ? 0 : 1)'; done
) 2> "$scratch/inherit"
[ "$(grep -c '^⚠ environment inherited in full (CODING_DISPATCH_INHERIT_ENV=1)$' "$scratch/inherit")" = 1 ] || fail 'inherit warning count'
status 2 worker_env_add_pass agent 'BAD-NAME'
status 2 worker_env_add_keep invalid VALID_NAME
status 2 bash -c '. "$1"; export CODING_DISPATCH_PASS_ENV="BAD-NAME"; worker_env_init' _ "$BIN_DIR/lib/worker-env.sh"
(
 . "$BIN_DIR/lib/worker-env.sh"
 export DUMMY_AGENT_KEEP=dummy DUMMY_GATE_KEEP=dummy
 worker_env_add_keep agent DUMMY_AGENT_KEEP
 worker_env_add_keep gate DUMMY_GATE_KEEP
 worker_env_init
 scrub_run agent --runtime codex -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
 has DUMMY_AGENT_KEEP; has OPENAI_API_KEY; lacks DUMMY_GATE_KEEP
 scrub_run gate -- "$perl_bin" -e 'print "$_\n" for sort keys %ENV' > "$scratch/names"
 has DUMMY_GATE_KEEP; lacks DUMMY_AGENT_KEEP
)
cat > "$scratch/exec-caller" <<'SH'
#!/usr/bin/env bash
. "$1"
worker_env_init
scrub_run agent -- "$2" -e 'exit 0'
SH
status 0 bash -c 'exec bash "$1" "$2" "$3"' _ "$scratch/exec-caller" "$BIN_DIR/lib/worker-env.sh" "$perl_bin"
pass 'library initialization, scopes, argv and inherit mode'

(
 . "$BIN_DIR/lib/worker-env.sh"
 worker_env_init
 worker_env_codex_args
 [ "${WORKER_ENV_CODEX_ARGS[*]}" = '-c shell_environment_policy.exclude=["OPENAI_API_KEY"]' ] || fail 'single Codex key filter'
 export CODEX_API_KEY=dummy
 worker_env_codex_args
 [ "${WORKER_ENV_CODEX_ARGS[*]}" = '-c shell_environment_policy.exclude=["OPENAI_API_KEY","CODEX_API_KEY"]' ] || fail 'both Codex key filters'
 unset OPENAI_API_KEY CODEX_API_KEY
 worker_env_codex_args
 [ "${#WORKER_ENV_CODEX_ARGS[@]}" = 0 ] || fail 'absent keys changed argv'
 export OPENAI_API_KEY=dummy
 WORKER_ENV_MODE=inherit
 worker_env_codex_args
 [ "${#WORKER_ENV_CODEX_ARGS[@]}" = 0 ] || fail 'inherit changed argv'
)
pass 'shared Codex shell key filter'
