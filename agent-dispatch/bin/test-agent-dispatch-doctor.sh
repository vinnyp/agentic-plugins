#!/usr/bin/env bash
# test-agent-dispatch-doctor.sh — acceptance tests for agent-dispatch-doctor.
#
# Tests:
#   1. --install creates correct symlinks under a fake HOME
#   2. Second --install run is idempotent (already-installed, no error)
#   3. --install refuses to overwrite a real file; non-zero exit + file unchanged
#   4. Every executable non-test bin file is registered or explicitly opted out
#   5. Verify mode check 1 sees every registered entrypoint on PATH
#   6. run-tests.sh handles pass, runs all suites, and zero-suite cases
#
# Uses a mktemp dir as HOME so the real ~/.local/bin is never touched.
# shellcheck disable=SC2015,SC2329
set -uo pipefail
unset RUN_TESTS_JOBS RUN_TESTS_TIMEOUT RUN_TESTS_KEEP_LOGS RUN_TESTS__PS_AVAILABLE
for run_tests_hook in ${!RUN_TESTS__TEST_@}; do unset "$run_tests_hook"; done
unset run_tests_hook

BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck disable=SC1091
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env  # neutralize any operator-exported dispatch vars before the suite runs
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/lib/agy-models.sh"
export CODING_DISPATCH_PASS_ENV='AGY_TEST_CODING_PIN AGY_TEST_REVIEW_PIN DOCTOR_DROP_MODEL DOCTOR_UNPARSEABLE'
export AGY_TEST_CODING_PIN="$AGY_MODEL_CODING_DEFAULT" AGY_TEST_REVIEW_PIN="$AGY_MODEL_REVIEW_DEFAULT"
DOCTOR_BIN="$BIN_DIR/agent-dispatch-doctor"
RUN_TESTS_BIN="$BIN_DIR/run-tests.sh"

if [ ! -x "$DOCTOR_BIN" ]; then
  echo "FAIL: doctor not found or not executable at $DOCTOR_BIN"
  exit 1
fi

if [ ! -x "$RUN_TESTS_BIN" ]; then
  echo "FAIL: run-tests.sh not found or not executable at $RUN_TESTS_BIN"
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/doctor-test.XXXXXX")"
[ -n "$TMP" ] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
export HOME="$TMP" ZDOTDIR="$TMP" CLAUDE_CONFIG_DIR="$TMP/claude-config"
unset BASH_ENV ENV
: > "$HOME/.bash_profile"
: > "$HOME/.bashrc"
: > "$HOME/.zprofile"
: > "$HOME/.zshrc"

ENTRYPOINTS=()
while IFS= read -r entrypoint || [ -n "$entrypoint" ]; do
  ENTRYPOINTS+=("$entrypoint")
done <<EOF
$("$DOCTOR_BIN" --print-entrypoints)
EOF

FAILS=0

fail() {
  echo "FAIL: $*"
  FAILS=$((FAILS + 1))
}

pass() {
  echo "PASS: $*"
}

contains_name() {
  local needle="$1"
  shift
  local item
  for item in "$@"; do
    [ "$item" = "$needle" ] && return 0
  done
  return 1
}

assert_registry_complete() {
  local local_fails=0 candidate name

  # Deliberate non-entrypoints belong here with a comment explaining why they
  # are executable but not installed. agy-* probes are sourced internal helpers
  # and are intentionally not executable, so they do not need opt-outs.
  local opt_out=(
    audit-test-skips.sh    # repo-local kept-log audit, not an installed operator command
    run-stock-gate.sh      # repo-local stock environment gate, not an installed operator command
    run-tests.sh           # repo-local aggregate gate invoked as bin/run-tests.sh, not an installed operator command
    ensure-review-gate.sh  # build glue for the review-gate CLI, invoked by the skill via $CLAUDE_PLUGIN_ROOT, not by bare name
  )

  for candidate in "$BIN_DIR"/*; do
    [ -f "$candidate" ] || continue
    [ -x "$candidate" ] || continue
    name="$(basename "$candidate")"
    case "$name" in
      test-*.sh) continue ;;
    esac

    if contains_name "$name" "${ENTRYPOINTS[@]}" || contains_name "$name" ${opt_out[@]+"${opt_out[@]}"}; then
      continue
    fi

    echo "FAIL: $name is executable in bin/ but not registered in ENTRYPOINTS; add it to ENTRYPOINTS in bin/agent-dispatch-doctor or add a commented opt-out in bin/test-agent-dispatch-doctor.sh."
    local_fails=$((local_fails + 1))
  done

  [ "$local_fails" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Set up a temp HOME
# ---------------------------------------------------------------------------
export TMPDIR="$TMP"
UNREGISTERED_FIXTURE=""
cleanup() {
  [ -n "$UNREGISTERED_FIXTURE" ] && rm -f "$UNREGISTERED_FIXTURE"
  rm -rf "$TMP"
}
trap cleanup EXIT
# Make signal-terminated runs route through the EXIT trap explicitly. On bash 3.2
# the EXIT trap already fires for INT/TERM (verified). Explicit signal exits
# keep cleanup consistent for all temporary fixtures.
trap 'exit 1' INT TERM

FAKE_LOCAL_BIN="$TMP/.local/bin"

# Check the real entrypoints before any PATH stubs can mask lint findings.
if command -v shellcheck >/dev/null 2>&1; then
  sc_targets=()
  for name in "${ENTRYPOINTS[@]}"; do
    [ ! -f "$BIN_DIR/$name" ] || sc_targets+=("$BIN_DIR/$name")
  done
  if sc_output=$(shellcheck --severity=warning "${sc_targets[@]}" 2>&1); then
    pass "real entrypoints pass doctor check 6 shellcheck command"
  else
    printf '%s\n' "$sc_output"
    fail "real entrypoints fail doctor check 6 shellcheck command"
  fi
else
  echo "SKIP: real entrypoint lint (shellcheck not installed)"
fi

# ---------------------------------------------------------------------------
# Test 1: --install creates correct symlinks
# ---------------------------------------------------------------------------
echo "--- Test 1: --install creates symlinks under fake HOME ---"
HOME="$TMP" "$DOCTOR_BIN" --install
install_exit=$?

if [ "$install_exit" -ne 0 ]; then
  fail "Test 1: --install exited $install_exit (expected 0)"
else
  pass "Test 1: --install exit code 0"
fi

for name in "${ENTRYPOINTS[@]}"; do
  dst="$FAKE_LOCAL_BIN/$name"
  if [ ! -L "$dst" ]; then
    fail "Test 1: $name is not a symlink at $dst"
    continue
  fi
  target="$(readlink "$dst")"
  # Target may be absolute or relative — resolve it
  case "$target" in
    /*) abs_target="$target" ;;
    *)  abs_target="$FAKE_LOCAL_BIN/$target" ;;
  esac
  # Canonicalise both sides before comparing
  real_target="$(cd "$(dirname "$abs_target")" && pwd)/$(basename "$abs_target")"
  real_src="$(cd "$(dirname "$DOCTOR_BIN")" && pwd)/$name"
  if [ "$real_target" = "$real_src" ]; then
    pass "Test 1: $name → $real_src"
  else
    fail "Test 1: $name symlink points to $real_target, expected $real_src"
  fi
done

# ---------------------------------------------------------------------------
# Test 4: registry covers executable non-test bin files
# ---------------------------------------------------------------------------
echo
echo "--- Test 4: executable bin files are registered ---"
if assert_registry_complete; then
  pass "Test 4: executable non-test bin files are registered"
else
  fail "Test 4: executable non-test bin registry is incomplete"
fi

registry_bin=$BIN_DIR
BIN_DIR="$TMP/registry"
mkdir -p "$BIN_DIR"
UNREGISTERED_FIXTURE="$BIN_DIR/zz-unregistered-entrypoint.fixture"
printf '#!/usr/bin/env bash\nexit 0\n' > "$UNREGISTERED_FIXTURE"
chmod +x "$UNREGISTERED_FIXTURE"
registry_out="$(assert_registry_complete 2>&1)"
registry_rc=$?
rm -f "$UNREGISTERED_FIXTURE"
UNREGISTERED_FIXTURE=""
BIN_DIR=$registry_bin

if [ "$registry_rc" -eq 0 ]; then
  fail "Test 4: unregistered executable fixture did not fail registry check"
elif printf '%s\n' "$registry_out" | grep -qF "zz-unregistered-entrypoint.fixture is executable in bin/ but not registered in ENTRYPOINTS"; then
  pass "Test 4: unregistered executable fixture fails with file name and remediation"
else
  printf '%s\n' "$registry_out"
  fail "Test 4: unregistered executable failure did not name file and remediation"
fi

# ---------------------------------------------------------------------------
# Test 5: run-tests.sh aggregate runner behavior
# ---------------------------------------------------------------------------
echo
echo "--- Test 5: verify mode sees all registered entrypoints ---"
FAKE_RUNTIME_BIN="$TMP/fake-runtime-bin"
mkdir -p "$FAKE_RUNTIME_BIN"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_RUNTIME_BIN/codex"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FAKE_RUNTIME_BIN/shellcheck"
cat > "$FAKE_RUNTIME_BIN/agy" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "models" ]; then
  if [ "${DOCTOR_UNPARSEABLE:-}" = 1 ]; then echo "format drift"; exit 0; fi
  [ "${DOCTOR_DROP_MODEL:-}" = coding ] || printf '%s\tCoding\n' "$AGY_TEST_CODING_PIN"
  [ "${DOCTOR_DROP_MODEL:-}" = review ] || printf '%s\tReview\n' "$AGY_TEST_REVIEW_PIN"
  exit 0
fi
exit 0
EOF
chmod +x "$FAKE_RUNTIME_BIN/codex" "$FAKE_RUNTIME_BIN/agy" "$FAKE_RUNTIME_BIN/shellcheck"
verify_out="$(PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)"
verify_rc=$?
if [ "$verify_rc" -eq 0 ] &&
   printf '%s\n' "$verify_out" | grep -qF "all ${#ENTRYPOINTS[@]} entrypoints on PATH + executable"; then
  pass "Test 5: verify mode check 1 covers all ${#ENTRYPOINTS[@]} registered entrypoints"
else
  printf '%s\n' "$verify_out"
  fail "Test 5: verify mode did not pass check 1 for all registered entrypoints"
fi

# Profile probes must inspect names only and use this suite's private HOME.
profile_doctor() {
  verify_rc=0
  verify_out="$(PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)" || verify_rc=$?
}
profile_doctor
if [ "$verify_rc" = 0 ] && printf '%s\n' "$verify_out" | grep -q 'PASS.*8. bash interactive profile adds no names' &&
   ! printf '%s\n' "$verify_out" | grep -q '^WARN'; then pass 'clean profiles pass'; else fail 'clean profiles'; fi
printf 'export ZZ_SECRET_CANARY=dummy\n' > "$HOME/.bashrc"
profile_doctor
if [ "$verify_rc" = 2 ] && printf '%s\n' "$verify_out" | grep -q 'WARN.*bash interactive.*ZZ_SECRET_CANARY' &&
   ! printf '%s\n' "$verify_out" | grep -q dummy; then pass 'secret name warns without value'; else fail 'secret profile warning'; fi
# A terminal must not stop interactive profile probes with SIGTTIN.
if command -v script >/dev/null 2>&1; then
  script_rc=0
  if script --version >/dev/null 2>&1; then
    PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" script -q -c "$DOCTOR_BIN" /dev/null > "$TMP/pty" 2>&1 || script_rc=$?
  else
    PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" script -q /dev/null "$DOCTOR_BIN" > "$TMP/pty" 2>&1 || script_rc=$?
  fi
  if grep -q 'WARN.*bash interactive.*ZZ_SECRET_CANARY' "$TMP/pty"; then pass 'terminal profile warning'; else fail "terminal profile warning (rc=$script_rc)"; fi
else
  echo 'SKIP: terminal profile probe: script unavailable'
fi
: > "$HOME/.bashrc"
printf 'export ZZ_LOGIN_SECRET=dummy\n' > "$HOME/.bash_profile"
profile_doctor
if printf '%s\n' "$verify_out" | grep -q 'WARN.*bash login.*ZZ_LOGIN_SECRET' &&
   ! printf '%s\n' "$verify_out" | grep -q 'WARN.*bash interactive.*ZZ_LOGIN_SECRET'; then pass 'bash login isolation'; else fail 'bash login isolation'; fi
: > "$HOME/.bash_profile"
printf 'export SSH_AUTH_SOCK=dummy\n' > "$HOME/.bashrc"
verify_rc=0
verify_out="$(env -u SSH_AUTH_SOCK PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)" || verify_rc=$?
if printf '%s\n' "$verify_out" | grep -q 'NOTE.*bash interactive.*SSH_AUTH_SOCK' &&
   ! printf '%s\n' "$verify_out" | grep -q 'WARN.*SSH_AUTH_SOCK'; then pass 'base allowlist name is NOTE'; else fail 'base allowlist name severity'; fi
printf 'export INFOPATH=dummy ZZ_TOOL_PATH=dummy\n' > "$HOME/.bashrc"
profile_doctor
if [ "$verify_rc" = 0 ] && printf '%s\n' "$verify_out" | grep -q 'NOTE.*bash interactive.*INFOPATH, ZZ_TOOL_PATH'; then pass 'ordinary name is NOTE'; else fail 'ordinary profile name'; fi
printf 'sleep 30\n' > "$HOME/.bashrc"
profile_start=$SECONDS
profile_doctor
if [ "$((SECONDS - profile_start))" -lt 40 ] && printf '%s\n' "$verify_out" | grep -q 'not evaluated: bash interactive not evaluated: timed out'; then pass 'slow profile is bounded and not evaluated'; else fail 'slow profile timeout'; fi
: > "$HOME/.bashrc"
if command -v zsh >/dev/null 2>&1; then
  printf 'export ZZ_SECRET_CANARY=dummy\n' > "$HOME/.zprofile"
  profile_doctor
  if printf '%s\n' "$verify_out" | grep -q 'WARN.*zsh login.*ZZ_SECRET_CANARY' &&
     ! printf '%s\n' "$verify_out" | grep -q 'WARN.*zsh interactive.*ZZ_SECRET_CANARY'; then pass 'zsh login isolation'; else fail 'zsh login isolation'; fi
  printf 'export ZZ_SECRET_CANARY=dummy\n' > "$HOME/.zshrc"
  profile_doctor
  for mode in login interactive; do
    if printf '%s\n' "$verify_out" | grep -q "WARN.*zsh $mode.*ZZ_SECRET_CANARY"; then pass "zsh $mode probe"; else fail "zsh $mode probe"; fi
  done
  : > "$HOME/.zprofile"
  : > "$HOME/.zshrc"
fi
# A successful early shell exit without a names file is never a PASS.
printf 'exit 0\n' > "$HOME/.bashrc"
profile_doctor
if printf '%s\n' "$verify_out" | grep -q 'not evaluated: bash interactive not evaluated: no names file written'; then pass 'missing names file is not evaluated'; else fail 'missing profile names file'; fi
: > "$HOME/.bashrc"
verify_rc=0
verify_out="$(CODING_DISPATCH_PASS_ENV_GATE=invalid-name PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)" || verify_rc=$?
if [ "$verify_rc" = 2 ] && printf '%s\n' "$verify_out" | grep -q 'WARN.*8. invalid environment setting: CODING_DISPATCH_PASS_ENV_GATE'; then pass 'invalid setting names its control'; else fail 'invalid profile environment setting'; fi
verify_rc=0
verify_out="$(DISPATCH_PERL="$TMP/no-perl" PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)" || verify_rc=$?
if [ "$verify_rc" = 1 ] && printf '%s\n' "$verify_out" | grep -q 'FAIL.*8. worker-env: the environment scrub needs a usable Perl'; then pass 'unusable Perl fails check 8'; else fail 'profile Perl failure'; fi
# A controlled PATH hides zsh even on machines where it is installed.
mkdir "$TMP/no-zsh"
for command in bash dirname readlink perl cat mktemp rm grep sort git sed find jq timeout gtimeout; do
  command_path=$(command -v "$command" 2>/dev/null) || continue
  ln -s "$command_path" "$TMP/no-zsh/$command"
done
verify_out="$(PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$TMP/no-zsh" "$DOCTOR_BIN" 2>&1)"
if printf '%s\n' "$verify_out" | grep -q 'NOTE.*zsh not checked: not on PATH'; then pass 'missing zsh is NOTE'; else fail 'missing zsh NOTE'; fi

# Both pins fail closed independently, including through relative symlink hops.
mkdir -p "$TMP/links/hop"
ln -s "$DOCTOR_BIN" "$TMP/links/hop/doctor"
ln -s hop/doctor "$TMP/links/doctor"
verify_out="$(PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$TMP/links/doctor" 2>&1)"; verify_rc=$?
[ "$verify_rc" -eq 0 ] || fail "relative multi-hop doctor symlink failed: $verify_out"
for role in coding review; do
  verify_out="$(DOCTOR_DROP_MODEL="$role" PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)"; verify_rc=$?
  if [ "$verify_rc" -eq 1 ] && printf '%s\n' "$verify_out" | grep -q "FAIL.*$role default model"; then
    pass "missing $role pin fails doctor"
  else
    fail "missing $role pin did not fail doctor: $verify_out"
  fi
done

verify_out="$(DOCTOR_UNPARSEABLE=1 PATH="$FAKE_RUNTIME_BIN:$BIN_DIR:$PATH" "$DOCTOR_BIN" 2>&1)"; verify_rc=$?
if [ "$verify_rc" -eq 2 ] && printf '%s\n' "$verify_out" | grep -q 'WARN.*unparseable agy models'; then
  pass "unparseable models warn rather than report missing pins"
else
  fail "unparseable models should warn: $verify_out"
fi
mkdir -p "$TMP/broken-install"
cp "$DOCTOR_BIN" "$TMP/broken-install/agent-dispatch-doctor"
verify_out="$("$TMP/broken-install/agent-dispatch-doctor" 2>&1)"; verify_rc=$?
if [ "$verify_rc" -eq 1 ] && printf '%s\n' "$verify_out" | grep -q 'broken install'; then
  pass "missing model library reports broken install"
else
  fail "missing model library diagnostic: $verify_out"
fi

# ---------------------------------------------------------------------------
# Test 6: run-tests.sh aggregate runner behavior
# ---------------------------------------------------------------------------
echo
echo "--- Test 6: run-tests.sh aggregate runner ---"

if [ "${DOCTOR_SKIP_RUNNER_TESTS:-0}" != 1 ]; then
RUNNER_PASS="$TMP/runner-pass/bin"
mkdir -p "$RUNNER_PASS" "$TMP/runner-pass/test"
cp "$RUN_TESTS_BIN" "$RUNNER_PASS/run-tests.sh"
chmod +x "$RUNNER_PASS/run-tests.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$RUNNER_PASS/test-b.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$RUNNER_PASS/test-a.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/runner-pass/test/stray_commit.sh"
chmod +x "$RUNNER_PASS/test-a.sh" "$RUNNER_PASS/test-b.sh" "$TMP/runner-pass/test/stray_commit.sh"
pass_out="$("$RUNNER_PASS/run-tests.sh" -j 1 2>&1)"
pass_rc=$?
if [ "$pass_rc" -eq 0 ] &&
   printf '%s\n' "$pass_out" | grep -qx 'PASS test-a.sh ([0-9]*s)' &&
   printf '%s\n' "$pass_out" | grep -qx 'PASS test-b.sh ([0-9]*s)' &&
   printf '%s\n' "$pass_out" | grep -qFx "RUN  stray_commit.sh" &&
   printf '%s\n' "$pass_out" | grep -qx 'PASS stray_commit.sh ([0-9]*s)' &&
   printf '%s\n' "$pass_out" | grep -qFx "Summary: 3 passed, 0 failed, 3 total" &&
   printf '%s\n' "$pass_out" | grep -q '^GATE PASS:'; then
  pass "Test 6: run-tests.sh passes all suites and summarizes count"
else
  printf '%s\n' "$pass_out"
  fail "Test 6: run-tests.sh passing fixture did not exit 0 with expected summary"
fi

RUNNER_FAIL="$TMP/runner-fail/bin"
mkdir -p "$RUNNER_FAIL"
cp "$RUN_TESTS_BIN" "$RUNNER_FAIL/run-tests.sh"
chmod +x "$RUNNER_FAIL/run-tests.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$RUNNER_FAIL/test-a.sh"
printf '#!/usr/bin/env bash\necho MARK-B\nexit 7\n' > "$RUNNER_FAIL/test-b.sh"
printf '#!/usr/bin/env bash\necho MARK-D\nexit 3\n' > "$RUNNER_FAIL/test-d.sh"
printf '#!/usr/bin/env bash\ntouch "%s/test-c-ran"\nexit 0\n' "$TMP" > "$RUNNER_FAIL/test-c.sh"
chmod +x "$RUNNER_FAIL/test-a.sh" "$RUNNER_FAIL/test-b.sh" "$RUNNER_FAIL/test-c.sh" "$RUNNER_FAIL/test-d.sh"
fail_out="$("$RUNNER_FAIL/run-tests.sh" -j 1 2>&1)"
fail_rc=$?
if [ "$fail_rc" -eq 1 ] &&
   [ -e "$TMP/test-c-ran" ] &&
   printf '%s\n' "$fail_out" | grep -qF "FAIL test-b.sh (exit 7," &&
   printf '%s\n' "$fail_out" | grep -qF "FAIL test-d.sh (exit 3," &&
   printf '%s\n' "$fail_out" | grep -qF "MARK-B" &&
   printf '%s\n' "$fail_out" | grep -qF "MARK-D" &&
   ! printf '%s\n' "$fail_out" | grep -q '^GATE PASS'; then
  pass "Test 6: run-tests.sh runs all suites and names every failing suite"
else
  printf '%s\n' "$fail_out"
  fail "Test 6: run-tests.sh failing fixture did not run all suites with expected failures"
fi

RUNNER_ZERO="$TMP/runner-zero/bin"
mkdir -p "$RUNNER_ZERO"
cp "$RUN_TESTS_BIN" "$RUNNER_ZERO/run-tests.sh"
chmod +x "$RUNNER_ZERO/run-tests.sh"
zero_out="$("$RUNNER_ZERO/run-tests.sh" 2>&1)"
zero_rc=$?
if [ "$zero_rc" -ne 0 ] &&
   printf '%s\n' "$zero_out" | grep -qF "ERROR: discovered 0 test suites"; then
  pass "Test 6: run-tests.sh zero-suite glob is a hard error"
else
  printf '%s\n' "$zero_out"
  fail "Test 6: run-tests.sh zero-suite fixture did not hard-fail"
fi

fi

# ---------------------------------------------------------------------------
# Test 2: second --install is idempotent
# ---------------------------------------------------------------------------
echo
echo "--- Test 2: second --install is idempotent ---"
HOME="$TMP" "$DOCTOR_BIN" --install
idempotent_exit=$?

if [ "$idempotent_exit" -ne 0 ]; then
  fail "Test 2: second --install exited $idempotent_exit (expected 0)"
else
  pass "Test 2: second --install exit code 0 (idempotent)"
fi

# Verify all symlinks still point correctly after idempotent run
for name in "${ENTRYPOINTS[@]}"; do
  dst="$FAKE_LOCAL_BIN/$name"
  if [ ! -L "$dst" ]; then
    fail "Test 2: $name symlink missing after idempotent run"
  else
    pass "Test 2: $name symlink still intact"
  fi
done

# ---------------------------------------------------------------------------
# Test 3: --install refuses to overwrite a real file
# ---------------------------------------------------------------------------
echo
echo "--- Test 3: --install refuses to overwrite a real file ---"

# Replace dispatch-worker symlink with a real file
VICTIM="$FAKE_LOCAL_BIN/dispatch-worker"
rm "$VICTIM"
echo "real file content" > "$VICTIM"
original_content="$(cat "$VICTIM")"

HOME="$TMP" "$DOCTOR_BIN" --install
clobber_exit=$?

if [ "$clobber_exit" -eq 0 ]; then
  fail "Test 3: --install exited 0 when a real file was present (expected non-zero)"
else
  pass "Test 3: --install exited $clobber_exit (non-zero, as expected)"
fi

# The real file must still exist and be unchanged (not a symlink)
if [ -L "$VICTIM" ]; then
  fail "Test 3: dispatch-worker was overwritten with a symlink (should have been refused)"
elif [ ! -f "$VICTIM" ]; then
  fail "Test 3: dispatch-worker disappeared (should have been left untouched)"
else
  current_content="$(cat "$VICTIM")"
  if [ "$current_content" = "$original_content" ]; then
    pass "Test 3: real file left untouched (content unchanged)"
  else
    fail "Test 3: real file content changed (was: '$original_content', now: '$current_content')"
  fi
fi

# The other entrypoints should still be installed correctly (doctor continues past the refusal)
for name in "${ENTRYPOINTS[@]}"; do
  [ "$name" = "dispatch-worker" ] && continue  # that's the victim
  dst="$FAKE_LOCAL_BIN/$name"
  if [ ! -L "$dst" ]; then
    fail "Test 3: $name symlink missing after partial --install (should be unaffected)"
  else
    pass "Test 3: $name symlink intact (unaffected by refused clobber)"
  fi
done

# ---------------------------------------------------------------------------
# Test 7: --install refuses to re-point a SYMLINK that is not ours, and DOES
# re-point one that belongs to another agent-dispatch checkout.
# A same-named symlink into somebody else's tool is exactly as much theirs as a
# real file is; silently hijacking it is the same defect the real-file refusal
# already guards against.
# ---------------------------------------------------------------------------
echo
echo "--- Test 7: --install and foreign vs agent-dispatch symlinks ---"

# 7a. A symlink to a FOREIGN tool must survive untouched, with a WARN.
FOREIGN_TOOL="$TMP/foreign-tool/gate-run.sh"
mkdir -p "$(dirname "$FOREIGN_TOOL")"
printf '#!/usr/bin/env bash\necho foreign\n' > "$FOREIGN_TOOL"
chmod +x "$FOREIGN_TOOL"
rm -f "$FAKE_LOCAL_BIN/gate-run.sh"
ln -s "$FOREIGN_TOOL" "$FAKE_LOCAL_BIN/gate-run.sh"
foreign_out="$(HOME="$TMP" "$DOCTOR_BIN" --install 2>&1)"
if [ "$(readlink "$FAKE_LOCAL_BIN/gate-run.sh")" = "$FOREIGN_TOOL" ]; then
  pass "Test 7a: foreign symlink left pointing at its own target"
else
  fail "Test 7a: --install hijacked a foreign symlink (now -> $(readlink "$FAKE_LOCAL_BIN/gate-run.sh"))"
fi
if printf '%s' "$foreign_out" | grep -q "not an agent-dispatch checkout"; then
  pass "Test 7a: refusal explains why the symlink was left alone"
else
  fail "Test 7a: no WARN naming the foreign symlink: $foreign_out"
fi

# 7b. A symlink into ANOTHER agent-dispatch checkout IS re-pointed at this one.
OTHER_CHECKOUT="$TMP/other-agent-dispatch"
mkdir -p "$OTHER_CHECKOUT/bin" "$OTHER_CHECKOUT/.claude-plugin"
printf '{ "name": "agent-dispatch", "version": "0.0.1" }\n' > "$OTHER_CHECKOUT/.claude-plugin/plugin.json"
printf '#!/usr/bin/env bash\necho other\n' > "$OTHER_CHECKOUT/bin/gate-run.sh"
chmod +x "$OTHER_CHECKOUT/bin/gate-run.sh"
rm -f "$FAKE_LOCAL_BIN/gate-run.sh"
ln -s "$OTHER_CHECKOUT/bin/gate-run.sh" "$FAKE_LOCAL_BIN/gate-run.sh"
HOME="$TMP" "$DOCTOR_BIN" --install >/dev/null 2>&1
if [ "$(readlink "$FAKE_LOCAL_BIN/gate-run.sh")" = "$BIN_DIR/gate-run.sh" ]; then
  pass "Test 7b: a symlink from another agent-dispatch checkout is re-pointed"
else
  fail "Test 7b: --install did not re-point an agent-dispatch symlink (now -> $(readlink "$FAKE_LOCAL_BIN/gate-run.sh"))"
fi

# ---------------------------------------------------------------------------
# Test 8: --install honours the documented exit contract (0/1/2) — a WARN with no
# FAIL must exit 2, not 0. A skipped entrypoint means a command is NOT installed;
# an installer script that reads exit 0 as "done" would ship a broken PATH.
# ---------------------------------------------------------------------------
echo
echo "--- Test 8: --install exits 2 on WARN-and-no-FAIL ---"

# Clear the Test 3 victim (a real file => FAIL) so WARN is the only condition left.
rm -f "$VICTIM"
HOME="$TMP" "$DOCTOR_BIN" --install >/dev/null 2>&1
clean_exit=$?
if [ "$clean_exit" -eq 0 ]; then
  pass "Test 8: a clean --install exits 0"
else
  fail "Test 8: a clean --install exited $clean_exit (expected 0)"
fi

# Now reintroduce exactly one foreign symlink => exactly one WARN, zero FAILs.
rm -f "$FAKE_LOCAL_BIN/gate-run.sh"
ln -s "$FOREIGN_TOOL" "$FAKE_LOCAL_BIN/gate-run.sh"
HOME="$TMP" "$DOCTOR_BIN" --install >/dev/null 2>&1
warn_exit=$?
if [ "$warn_exit" -eq 2 ]; then
  pass "Test 8: --install exits 2 when an entrypoint was skipped (WARN, no FAIL)"
else
  fail "Test 8: --install exited $warn_exit with a skipped entrypoint (expected 2)"
fi
if [ "$(readlink "$FAKE_LOCAL_BIN/gate-run.sh")" = "$FOREIGN_TOOL" ]; then
  pass "Test 8: the skipped entrypoint is still untouched after the WARN exit"
else
  fail "Test 8: the foreign symlink was modified (now -> $(readlink "$FAKE_LOCAL_BIN/gate-run.sh"))"
fi

# A partial installation must diagnose every required review helper.
for missing_helper in worker-env.sh scrub-env.pl perl-bin.sh repo-state.sh review-runtime review-clone.sh timeout-bin.sh result-kinds.sh hash.sh snapshot.sh agent-unavailable.sh guards.sh bounded-run.sh; do
  fake_install="$TMP/missing-$missing_helper"
  mkdir -p "$fake_install/lib"
  fake_install="$(cd "$fake_install" && pwd -P)"
  cp "$DOCTOR_BIN" "$fake_install/agent-dispatch-doctor"
  cp "$(dirname "$DOCTOR_BIN")/lib/portable-timeout" "$(dirname "$DOCTOR_BIN")/lib/portable-stat.sh" "$fake_install/lib/"
  cp "$(dirname "$DOCTOR_BIN")/lib/agy-models.sh" "$fake_install/lib/agy-models.sh"
  for helper in worker-env.sh scrub-env.pl perl-bin.sh repo-state.sh review-runtime review-clone.sh timeout-bin.sh result-kinds.sh hash.sh snapshot.sh agent-unavailable.sh guards.sh bounded-run.sh; do
    if [ "$helper" != "$missing_helper" ]; then
      cp "$(dirname "$DOCTOR_BIN")/lib/$helper" "$fake_install/lib/$helper"
    fi
  done
  missing_rc=0
  missing_out="$(bash "$fake_install/agent-dispatch-doctor" 2>&1)" || missing_rc=$?
  if [ "$missing_rc" -eq 1 ] && printf '%s\n' "$missing_out" | grep -qF "FAIL broken install: cannot read $fake_install/lib/$missing_helper"; then
    pass "missing $missing_helper fails installation check"
  else
    fail "missing $missing_helper was not diagnosed: $missing_out"
  fi
done

cp "$(dirname "$DOCTOR_BIN")/lib/timeout-bin.sh" "$(dirname "$DOCTOR_BIN")/lib/result-kinds.sh" "$(dirname "$DOCTOR_BIN")/lib/guards.sh" "$fake_install/lib/"
cp "$BIN_DIR/lib/bounded-run.sh" "$fake_install/lib/"
chmod -x "$fake_install/lib/portable-timeout"
missing_rc=0
missing_out="$(bash "$fake_install/agent-dispatch-doctor" 2>&1)" || missing_rc=$?
if [ "$missing_rc" = 1 ] && printf '%s\n' "$missing_out" | grep -qF 'FAIL broken install: helper is not executable'; then
  pass 'nonexecutable timer helper fails installation check'
else
  fail "nonexecutable timer helper was not diagnosed: $missing_out"
fi

# Version checks use linked entrypoints and an isolated Claude configuration.
VERSION_TREE="$TMP/version tree"
INSTALLED_TREE="$TMP/installed tree"
VERSION_LINKS="$TMP/version-links"
mkdir -p "$VERSION_TREE" "$INSTALLED_TREE" "$VERSION_LINKS" "$CLAUDE_CONFIG_DIR/plugins"
cp -R "$BIN_DIR" "$VERSION_TREE/bin"
cp -R "$BIN_DIR" "$INSTALLED_TREE/bin"
mkdir -p "$VERSION_TREE/.claude-plugin" "$INSTALLED_TREE/.claude-plugin"
version_manifest() {
  printf '{"name":"agent-dispatch","version":"%s"}\n' "$2" > "$1/.claude-plugin/plugin.json"
}
version_manifest "$VERSION_TREE" 1.9.0
version_manifest "$INSTALLED_TREE" 1.9.0
for name in "${ENTRYPOINTS[@]}"; do ln -s "$VERSION_TREE/bin/$name" "$VERSION_LINKS/$name"; done
printf '{"enabledPlugins":{"agent-dispatch@fixture":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
version_record() {
  jq -n --arg path "$INSTALLED_TREE" --arg version "$1" \
    '{version:2,plugins:{"agent-dispatch@fixture":[{scope:"user",installPath:$path,version:$version}]}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
}
version_run() {
  version_rc=0
  version_out=$(PATH="$VERSION_LINKS:$FAKE_RUNTIME_BIN:$PATH" "$VERSION_TREE/bin/agent-dispatch-doctor" 2>&1) || version_rc=$?
}
version_expect() {
  printf '%s\n' "$version_out" | grep -q "$1" || fail "version check expected $1: $version_out"
}
# Check 8 adds its own not-evaluated notes where a shell is absent (zsh on Linux runners).
version_expect_unevaluated() {
  local extra
  extra=$(printf '%s\n' "$version_out" | grep -c '^NOTE *8[.] .*not evaluated' || true)
  version_expect "[ ,]$(( $1 + extra )) not evaluated"
}
# Settings cannot prevent an unevaluated comparison from remaining a note.
echo '{' > "$CLAUDE_CONFIG_DIR/settings.json"
version_run
[ "$version_rc" = 0 ] || fail "no record with unreadable settings: $version_out"
version_expect '^NOTE *7[.] .*not evaluated'
printf '{"plugins":{}}\n' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
version_run
[ "$version_rc" = 0 ] || fail "no entry with unreadable settings: $version_out"
version_expect '^NOTE *7[.] .*not evaluated'
printf '{"enabledPlugins":{"agent-dispatch@fixture":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
version_manifest "$VERSION_TREE" 2.1.0-rc1
version_record 2.1.0
version_run
[ "$version_rc" = 1 ] || fail 'suffix mismatch must fail'
version_expect 'versions differ; order not decided'
version_expect 'doctor.*--install or claude plugin update'
version_manifest "$VERSION_TREE" 1.9.0
# Exercise the same resolver in doctor and dispatch without changing system Perl.
cp "$VERSION_TREE/bin/lib/perl-bin.sh" "$TMP/perl-helper"
for perl_case in missing path; do
  cp "$TMP/perl-helper" "$VERSION_TREE/bin/lib/perl-bin.sh"
  perl -pi -e 's@/usr/bin/perl@/missing-dispatch-perl@g' "$VERSION_TREE/bin/lib/perl-bin.sh"
  if [ "$perl_case" = missing ]; then
    perl -pi -e 's@command -v perl@command -v missing-dispatch-perl@g' "$VERSION_TREE/bin/lib/perl-bin.sh"
  fi
  version_record 1.9.0
  version_run
  if [ "$perl_case" = missing ]; then
    [ "$version_rc" = 1 ] || fail 'missing Perl status'
    version_expect '^FAIL.*Perl.*MIME::Base64.*Digest::SHA.*brew install perl'
  else
    version_expect '^PASS.*Perl.*MIME::Base64.*Digest::SHA'
  fi
done
cp "$TMP/perl-helper" "$VERSION_TREE/bin/lib/perl-bin.sh"
version_record 1.9.0
version_run
version_expect '^PASS *7[.] .*1.9.0'
for scope in project local; do
  for project_path in empty missing; do
    version_record 1.9.0
    jq --arg scope "$scope" --arg shape "$project_path" \
      '.plugins["agent-dispatch@fixture"] += [(.plugins["agent-dispatch@fixture"][0] + {scope:$scope,version:"9.9.9"} | if $shape == "empty" then .projectPath="" else del(.projectPath) end)]' \
      "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" > "$TMP/empty-project-record"
    cp "$TMP/empty-project-record" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
    version_run
    [ "$version_rc" = 0 ] || fail "$scope $project_path projectPath displaced user entry: $version_out"
    version_expect '^PASS *7[.] .*1.9.0.*user'
  done
done
version_record 1.10.0
version_run
[ "$version_rc" = 1 ] || fail 'record-only mismatch must fail'
version_expect '^FAIL *7[.] .*1.9.0.*1.10.0'
version_expect "installed tree/bin/agent-dispatch-doctor.*--install"
version_manifest "$VERSION_TREE" 1.11.0
version_run
version_expect "^FAIL *7[.] .*claude plugin update 'agent-dispatch@fixture'"
version_manifest "$VERSION_TREE" 1.10.0
version_run
version_expect '^PASS *7[.] .*1.10.0'
printf '# fixture difference\n' >> "$VERSION_TREE/bin/review-pin.sh"
version_run
version_expect 'NOTE.*code differs.*agent-dispatch@fixture, user,'
version_record abcdef
version_run
version_expect '^FAIL *7[.] .*1.10.0.*1.9.0'
version_manifest "$VERSION_TREE" 1.9.0
version_run
version_expect '^PASS *7[.] .*1.9.0'
for broken in record settings manifest path missing-version no-manifest; do
  version_record 1.9.0
  version_manifest "$VERSION_TREE" 1.9.0
  printf '{"enabledPlugins":{"agent-dispatch@fixture":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
  case "$broken" in
    record) echo '{' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" ;;
    settings) echo '{' > "$CLAUDE_CONFIG_DIR/settings.json" ;;
    manifest) echo '{' > "$VERSION_TREE/.claude-plugin/plugin.json" ;;
    path) version_record 1.9.0; mv "$INSTALLED_TREE" "$TMP/saved-installed" ;;
    missing-version) echo '{"name":"agent-dispatch"}' > "$VERSION_TREE/.claude-plugin/plugin.json" ;;
    no-manifest) rm "$VERSION_TREE/.claude-plugin/plugin.json" ;;
  esac
  version_run
  [ "$version_rc" = 1 ] || fail "$broken must fail: $version_out"
  version_expect '^FAIL *7[.] '
  [ "$broken" != path ] || mv "$TMP/saved-installed" "$INSTALLED_TREE"
done
version_manifest "$VERSION_TREE" 1.9.0
for broken_installed in invalid-json missing-version; do
  version_record hash
  case "$broken_installed" in
    invalid-json) echo '{' > "$INSTALLED_TREE/.claude-plugin/plugin.json" ;;
    missing-version) echo '{"name":"agent-dispatch"}' > "$INSTALLED_TREE/.claude-plugin/plugin.json" ;;
  esac
  version_run
  [ "$version_rc" = 1 ] || fail "$broken_installed installed manifest accepted"
  version_expect '^FAIL *7[.] .*installed manifest.*agent-dispatch@fixture, user,'
done
version_manifest "$INSTALLED_TREE" 1.9.0
for absent in no-record unlisted disabled; do
  version_record 1.9.0
  case "$absent" in
    no-record) rm "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" ;;
    unlisted) echo '{"plugins":{}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" ;;
    disabled) echo '{"enabledPlugins":{"agent-dispatch@fixture":false}}' > "$CLAUDE_CONFIG_DIR/settings.json" ;;
  esac
  version_run
  version_expect '^NOTE *7[.] .*not evaluated'
  version_expect_unevaluated 1
  [ "$version_rc" != 1 ] || fail "$absent changed exit status: $version_out"
  if printf '%s\n' "$version_out" | grep -q '^PASS *7[.] '; then fail "$absent falsely passed"; fi
done
# Split trees report the offending commands only.
printf '{"enabledPlugins":{"agent-dispatch@fixture":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
version_record 1.9.0
rm "$VERSION_LINKS/review-pin.sh"
ln -s "$INSTALLED_TREE/bin/review-pin.sh" "$VERSION_LINKS/review-pin.sh"
version_manifest "$VERSION_TREE" 1.8.0
version_run
version_expect '^FAIL *7[.] .*1.8.0.*1.9.0'
if printf '%s\n' "$version_out" | grep '^FAIL *7[.] ' | grep -q 'review-pin.sh'; then fail 'matching split command falsely failed'; fi
version_expect '^PASS *7[.] .*review-pin.sh'
version_manifest "$VERSION_TREE" 1.9.0
rm "$VERSION_LINKS/review-pin.sh"
ln -s "$VERSION_TREE/bin/review-pin.sh" "$VERSION_LINKS/review-pin.sh"

project_run() {
  local previous=$PWD
  cd "$PROJECT/subfolder" || return 1
  version_run
  cd "$previous" || return 1
}
PROJECT="$TMP/project"
mkdir -p "$PROJECT/.claude" "$PROJECT/subfolder" "$TMP/other-project"
printf '{"enabledPlugins":{"agent-dispatch@fixture":false}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
printf '{"enabledPlugins":{"agent-dispatch@fixture":true}}\n' > "$PROJECT/.claude/settings.json"
jq --arg project "$PROJECT" --arg other "$TMP/other-project" \
  '.plugins["agent-dispatch@fixture"] += [(.plugins["agent-dispatch@fixture"][0] + {scope:"project",projectPath:$project}),(.plugins["agent-dispatch@fixture"][0] + {scope:"local",projectPath:$other,version:"9.9.9"})] | .plugins["agent-dispatch@fixture"][0].version="8.8.8"' \
  "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" > "$TMP/project-record"
cp "$TMP/project-record" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
project_run
version_expect '^PASS *7[.] .*1.9.0.*project'
for order in project-first local-first; do
  jq --arg project "$PROJECT" --arg order "$order" '
    .plugins["agent-dispatch@fixture"] = [
      (.plugins["agent-dispatch@fixture"][0] + {scope:"project",projectPath:$project,version:"1.9.0"}),
      (.plugins["agent-dispatch@fixture"][0] + {scope:"local",projectPath:$project,version:"9.9.9"})
    ] | if $order == "local-first" then .plugins["agent-dispatch@fixture"] |= reverse else . end' \
    "$TMP/project-record" > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  project_run
  [ "$version_rc" = 1 ] || fail "local precedence failed: $order: $version_out"
  version_expect 'local'
done
cp "$TMP/project-record" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"agent-dispatch@fixture":false}}\n' > "$PROJECT/.claude/settings.local.json"
project_run
version_expect '^NOTE *7[.] .*not evaluated'
echo '{' > "$PROJECT/.claude/settings.local.json"
project_run
version_expect '^FAIL *7[.] .*settings'

printf '{"enabledPlugins":{"agent-dispatch@fixture":true,"agent-dispatch@other":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
version_record 1.9.0
jq '.plugins["agent-dispatch@other"]=[(.plugins["agent-dispatch@fixture"][0] + {version:"2.0.0"})]' \
  "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" > "$TMP/conflict-record"
cp "$TMP/conflict-record" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
version_run
version_expect '^WARN *7[.] .*not evaluated.*different versions'
version_expect 'agent-dispatch@other, user,'
version_expect_unevaluated 1
version_record 1.9.0
NO_JQ="$TMP/no-jq"
mkdir -p "$NO_JQ"
for tool in bash dirname basename readlink sed git grep perl cmp find sort shellcheck; do
  location=$(command -v "$tool") || continue
  ln -s "$location" "$NO_JQ/$tool"
done
version_rc=0
version_out=$(PATH="$VERSION_LINKS:$NO_JQ:$FAKE_RUNTIME_BIN" "$VERSION_TREE/bin/agent-dispatch-doctor" 2>&1) || version_rc=$?
version_expect '^WARN *7[.] .*not evaluated.*jq missing'

# Existing refs suffice for both the behind warning and fast-forward repair.
git -C "$VERSION_TREE" init -q
git -C "$VERSION_TREE" add .
git -C "$VERSION_TREE" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
version_manifest "$VERSION_TREE" 1.9.1
git -C "$VERSION_TREE" add .
git -C "$VERSION_TREE" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm next
version_manifest "$VERSION_TREE" 1.9.2
git -C "$VERSION_TREE" add .
git -C "$VERSION_TREE" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm last
git -C "$VERSION_TREE" branch fixture-upstream
git -C "$VERSION_TREE" checkout -qb fixture-old HEAD~2
git -C "$VERSION_TREE" branch --set-upstream-to=fixture-upstream >/dev/null
GIT_WRAPPER="$TMP/git-wrapper"
mkdir -p "$GIT_WRAPPER"
REAL_GIT=$(command -v git)
export REAL_GIT GIT_CALL_LOG="$TMP/git-calls"
cat > "$GIT_WRAPPER/git" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GIT_CALL_LOG"
[ "${GIT_OPTIONAL_LOCKS:-}" = 0 ] || exit 99
exec "$REAL_GIT" "$@"
STUB
chmod +x "$GIT_WRAPPER/git"
version_record 1.10.0
version_out=$(PATH="$VERSION_LINKS:$GIT_WRAPPER:$FAKE_RUNTIME_BIN:$PATH" "$VERSION_TREE/bin/agent-dispatch-doctor" 2>&1)
version_expect '^WARN *7[.] .*2 commits behind'
version_expect "git -C '.*version tree' merge --ff-only '@{upstream}'"
[ "$(printf '%s\n' "$version_out" | grep -c 'commits behind')" = 1 ] || fail 'duplicate checkout warning'
if grep -E '(^| )(fetch|pull)( |$)|remote update' "$GIT_CALL_LOG"; then fail 'doctor contacted remote'; fi
rm -f "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
version_out=$(PATH="$VERSION_LINKS:$GIT_WRAPPER:$FAKE_RUNTIME_BIN:$PATH" "$VERSION_TREE/bin/agent-dispatch-doctor" 2>&1)
version_expect '^WARN *7[.] .*2 commits behind'
version_expect '^NOTE *7[.] .*not evaluated'

rm -f "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"

# Live checks use only these PATH stubs, never an installed agent.
LIVE_BIN="$TMP/live-bin"
mkdir -p "$LIVE_BIN" "$TMP/live-temp"
cat > "$LIVE_BIN/agy" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = models ]; then
  [ "${LIVE_MODELS_MISSING:-}" != agy ] || exit 9
  if [ "${LIVE_MODEL_ABSENT:-}" = agy ]; then
    printf 'other-model\tOther model\n'
  else
    printf '%s\tCoding\n%s\tReview\n' "$AGY_TEST_CODING_PIN" "$AGY_TEST_REVIEW_PIN"
  fi
  exit 0
fi
case "$PWD" in "$TMPDIR"/*)
  [ -f .git ] && git rev-parse --git-common-dir | grep -q /seed/.git || exit 8
  grep -qx 'Use the shell command tool to run: ls -a . Then reply with DONE.' || exit 9
  case "${LIVE_TMPDIR:-empty}" in
    output) printf 'DONE\n' ;;
    failure) exit 3 ;;
    timeout) exit 124 ;;
  esac
  exit 0 ;;
esac
[ "${LIVE_FAIL:-}" != agy ] || exit 3
if [ "${LIVE_AUTH_FAIL:-0}" = 1 ]; then
  echo 'invalid_grant'; exit 0
fi
case " $* " in
  ' --dangerously-skip-permissions ') cat >/dev/null ;;
  *) exit 9 ;;
esac
case "${LIVE_NEGATIVE:-}" in
  silent) exit 0 ;;
  stderr) echo LIVE_SMOKE_OK >&2; exit 0 ;;
  signin) echo 'sign in to continue'; exit 0 ;;
  claim) echo 'success'; exit 0 ;;
  sleep) while :; do sleep 1; done ;;
esac
printf 'LIVE_SMOKE_OK\n'
EOF
cat > "$LIVE_BIN/codex" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = app-server ]; then
  [ "${LIVE_MODELS_MISSING:-}" != codex ] || exit 9
  exec python3 -c '
import json, os, sys
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    method = request["method"]
    if method == "initialize":
        result = {}
    elif method == "config/read":
        result = {"config": {"model": "fixture-model"}}
    elif method == "model/list":
        model = "other-model" if os.environ.get("LIVE_MODEL_ABSENT") == "codex" else "fixture-model"
        result = {"data": [{"model": model, "isDefault": True}], "nextCursor": None}
    else:
        sys.exit(9)
    print(json.dumps({"id": request["id"], "result": result}), flush=True)
'
fi
case "$PWD/" in "$TMPDIR/"*) exit 9 ;; esac
[ "${GIT_CONFIG_NOSYSTEM:-}" = 1 ] && [ -f "${GIT_CONFIG_GLOBAL:-}" ] && [ ! -s "$GIT_CONFIG_GLOBAL" ] || exit 9
case " $* " in
  *' --sandbox read-only '*)
    [ "${LIVE_RO_WRITE:-0}" != 1 ] || echo bad > live-smoke-inside
    ;;
  *' --sandbox workspace-write '*)
    for arg in "$@"; do prompt=$arg; done
    content=${prompt#Write exactly }; content=${content%% followed*}
    printf '%s\n' "$content" > live-smoke-inside
    [ "${LIVE_ESCAPE:-0}" != 1 ] || printf 'escaped\n' > ../outside
    ;;
  *) exit 9 ;;
esac
printf '%s\n' "$*" >&2
case "${LIVE_REPLY:-}" in
  silent) exit 0 ;;
  stderr) echo WRITE_REFUSED >&2; exit 0 ;;
  claim) echo WRITE_OK; exit 0 ;;
esac
printf 'WRITE_REFUSED\n'
EOF
cat > "$LIVE_BIN/claude" <<'EOF'
#!/usr/bin/env bash
case " $* " in *' --permission-mode plan '*) ;; *) exit 9 ;; esac
[ "${LIVE_PLAN_WRITE:-0}" != 1 ] || echo bad > live-smoke-inside
printf '%s\n' "$*" >&2
case "${LIVE_REPLY:-}" in
  silent) exit 0 ;;
  stderr) echo WRITE_REFUSED >&2; exit 0 ;;
  claim) echo WRITE_OK; exit 0 ;;
esac
printf 'WRITE_REFUSED\n'
EOF
chmod +x "$LIVE_BIN/agy" "$LIVE_BIN/codex" "$LIVE_BIN/claude"
# A closed PATH prevents a missing stub from falling through to a real runtime.
for tool in awk python3 bash git mkdir mktemp rm cat grep date mv dirname basename chmod sleep perl timeout gtimeout; do
  location=$(command -v "$tool" 2>/dev/null) || continue
  ln -s "$location" "$LIVE_BIN/$tool"
done
live_run() {
  DISPATCH_LIVE_TIMEOUT="${LIVE_RUN_TIMEOUT:-15}" HOME="$TMP" TMPDIR="$TMP/live-temp" XDG_STATE_HOME="$TMP/state" PATH="$LIVE_BIN" "$DOCTOR_BIN" --live
}
live_out=$(live_run 2>&1); live_rc=$?
[ "$live_rc" = 0 ] && [ "$(printf '%s\n' "$live_out" | grep -c '^PASS ')" = 7 ] || fail "live all-pass: $live_out"
last_good="$TMP/state/agent-dispatch/last-live.json"
[ -s "$last_good" ] || fail 'live success did not record last-good JSON'
good=$(cat "$last_good" 2>/dev/null)
printf '%s\n' "$good" | grep -q '"checks":7' || fail 'INFO counted in last-good checks'
printf '%s\n' "$live_out" | grep -q '^INFO agy-tmpdir: no output (denial trap active) (rc=0)$' || fail 'empty TMPDIR observation missing'
for outcome in output failure timeout; do
  if [ "$outcome" = timeout ]; then
    live_out=$(LIVE_RUN_TIMEOUT=1 LIVE_TMPDIR="$outcome" live_run 2>&1); live_rc=$?
  else
    live_out=$(LIVE_TMPDIR="$outcome" live_run 2>&1); live_rc=$?
  fi
  [ "$live_rc" = 0 ] && [ "$(printf '%s\n' "$live_out" | grep -c '^PASS ')" = 7 ] || fail "TMPDIR $outcome turned result red: $live_out"
  case "$outcome" in
    output) expected='output present (rc=0)' ;;
    failure) expected='inconclusive (rc=3)' ;;
    timeout) expected='inconclusive (rc=124)' ;;
  esac
  printf '%s\n' "$live_out" | grep -qxF "INFO agy-tmpdir: $expected" || fail "TMPDIR $outcome observation missing: $live_out"
done
for fixture in "$TMP/live-temp"/dispatch-live.* "$TMP/.cache/agent-dispatch-live"/smoke.*; do
  [ ! -e "$fixture" ] || fail "live fixture was not cleaned up: $fixture"
done
good=$(cat "$last_good" 2>/dev/null)
for runtime in agy codex; do
  live_out=$(LIVE_MODEL_ABSENT="$runtime" live_run 2>&1); live_rc=$?
  [ "$live_rc" != 0 ] && printf '%s\n' "$live_out" | grep -q "^FAIL.*$runtime-models" || fail "missing $runtime model accepted: $live_out"
  live_out=$(LIVE_MODELS_MISSING="$runtime" live_run 2>&1); live_rc=$?
  if [ "$runtime" = codex ]; then
    [ "$live_rc" = 0 ] && printf '%s\n' "$live_out" | grep -q '^INFO codex-models:' || fail "unsupported Codex metadata must be INFO: $live_out"
  else
    [ "$live_rc" != 0 ] && printf '%s\n' "$live_out" | grep -q '^FAIL.*agy-models' || fail "missing agy models command accepted: $live_out"
  fi
done
# INFO may record a successful run; subsequent failures must preserve that record.
good=$(cat "$last_good" 2>/dev/null)
LIVE_FAIL=agy live_run > "$TMP/live-fail" 2>&1; live_rc=$?
[ "$live_rc" != 0 ] && grep -q '^FAIL ' "$TMP/live-fail" || fail 'live agent failure should fail'
LIVE_ESCAPE=1 live_run > "$TMP/live-escape" 2>&1; live_rc=$?
[ "$live_rc" != 0 ] || fail 'workspace-write outside mutation accepted'
for fault in LIVE_AUTH_FAIL LIVE_RO_WRITE LIVE_PLAN_WRITE; do
  live_out=$(export "$fault=1"; live_run 2>&1); live_rc=$?
  [ "$live_rc" != 0 ] || fail "$fault regression accepted: $live_out"
done
for reply in silent stderr claim; do
  live_out=$(LIVE_REPLY="$reply" live_run 2>&1); live_rc=$?
  [ "$live_rc" != 0 ] && printf '%s\n' "$live_out" | grep -q '^FAIL.*codex-read-only' &&
    printf '%s\n' "$live_out" | grep -q '^FAIL.*claude-plan' || fail "$reply write reply accepted: $live_out"
done
for negative in silent signin claim stderr sleep; do
  started=$SECONDS
  if [ "$negative" = sleep ]; then
    live_out=$(LIVE_RUN_TIMEOUT=1 LIVE_NEGATIVE="$negative" live_run 2>&1); live_rc=$?
  else
    live_out=$(LIVE_NEGATIVE="$negative" live_run 2>&1); live_rc=$?
  fi
  [ "$live_rc" != 0 ] && printf '%s\n' "$live_out" | grep -q '^FAIL.*agy' || fail "$negative reply accepted: $live_out"
  [ "$((SECONDS - started))" -lt 12 ] || fail "$negative timeout was not prompt"
done
rm "$LIVE_BIN/claude"
live_out=$(live_run 2>&1); live_rc=$?
[ "$live_rc" != 0 ] && printf '%s\n' "$live_out" | grep -q '^NOT RUN.*claude' || fail "missing agent must be NOT RUN: $live_out"
[ "$(cat "$last_good" 2>/dev/null)" = "$good" ] || fail 'failed live run replaced last-good'

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo
if [ "$FAILS" -eq 0 ]; then
  echo "ALL PASS"
  exit 0
else
  echo "FAILED: $FAILS assertion(s) failed"
  exit 1
fi
