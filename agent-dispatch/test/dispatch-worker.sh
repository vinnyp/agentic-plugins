#!/usr/bin/env bash
set -uo pipefail
unset RUN_TESTS_JOBS RUN_TESTS_TIMEOUT RUN_TESTS_KEEP_LOGS RUN_TESTS__PS_AVAILABLE
for run_tests_hook in ${!RUN_TESTS__TEST_@}; do unset "$run_tests_hook"; done
unset run_tests_hook

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DW_SRC="$ROOT/bin/dispatch-worker"
. "$ROOT/bin/lib/test-env-reset.sh"
reset_dispatch_env
TMP="$(mktemp -d "${TMPDIR:-/tmp}/worker-test.XXXXXX")"
[ -n "$TMP" ] || exit 1
export TMPDIR="$TMP"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $1"; exit 1; }

mkdir -p "$TMP/bin" "$TMP/plugin-bin" "$TMP/home"
export HOME="$TMP/home"
export PATH="$TMP/bin:$PATH"
export CODING_DISPATCH_PASS_ENV="CODEX_STDIN_FILE AGY_STDIN_FILE CLAUDE_ARGS_FILE RECALL_CAPTURE_FILE"
export CODEX_STDIN_FILE="$TMP/codex.stdin"
export AGY_STDIN_FILE="$TMP/agy.stdin"
export CLAUDE_ARGS_FILE="$TMP/claude.args"
recall_cmd="dispatch-recall"
export RECALL_CAPTURE_FILE="$TMP/$recall_cmd.capture"
cp "$DW_SRC" "$TMP/plugin-bin/dispatch-worker"
mkdir -p "$TMP/plugin-bin/lib"
cp "$ROOT/bin/lib/timeout-bin.sh" "$ROOT/bin/lib/portable-timeout" "$TMP/plugin-bin/lib/"
cp "$ROOT/bin/lib/agy-models.sh" "$TMP/plugin-bin/lib/agy-models.sh"
cp "$ROOT/bin/lib/review-clone.sh" "$TMP/plugin-bin/lib/review-clone.sh"
cp "$ROOT/bin/lib/repo-state.sh" "$TMP/plugin-bin/lib/repo-state.sh"
cp "$ROOT/bin/lib/perl-bin.sh" "$TMP/plugin-bin/lib/perl-bin.sh"
cp "$ROOT/bin/lib/worker-env.sh" "$ROOT/bin/lib/scrub-env.pl" "$TMP/plugin-bin/lib/"
cp "$ROOT/bin/lib/portable-stat.sh" "$TMP/plugin-bin/lib/portable-stat.sh"
DW_MUT="$TMP/plugin-bin/dispatch-worker"
DW="$DW_SRC"

cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
cat > "$CODEX_STDIN_FILE"
STUB

cat > "$TMP/bin/agy" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
case "${1:-}" in
  models) printf 'gemini-4-neon-medium\tCoding\ngemini-4-neon-high\tReview\n'; exit 0 ;;
esac
cat > "$AGY_STDIN_FILE"
STUB

cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$CLAUDE_ARGS_FILE"
STUB

cat > "$TMP/plugin-bin/$recall_cmd" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$RECALL_CAPTURE_FILE"
STUB

chmod +x "$TMP/bin/codex" "$TMP/bin/agy" "$TMP/bin/claude" "$TMP/plugin-bin/$recall_cmd"

BRIEF="$TMP/brief.md"
cat > "$BRIEF" <<'BRIEF'
# Implement Worker Seam

Original brief body.
BRIEF

rm -f "$CODEX_STDIN_FILE" "$RECALL_CAPTURE_FILE"
RECALL_PROJECT=agent-tooling TIMEOUT=0 "$DW_MUT" --runtime codex --brief "$BRIEF" >/dev/null 2>&1
grep -qF "Original brief body." "$CODEX_STDIN_FILE" || fail "codex brief body missing"
cmp -s "$BRIEF" "$CODEX_STDIN_FILE" || fail "codex brief should be byte-identical with recall env and stub present"
[ ! -f "$RECALL_CAPTURE_FILE" ] || fail "recall stub should not be invoked"
echo "test 1 (recall env and stub are ignored) PASS"

rm -f "$AGY_STDIN_FILE" "$RECALL_CAPTURE_FILE"
TIMEOUT=0 "$DW" --runtime agy --recall-project agent-tooling --brief "$BRIEF" --workdir "$TMP/repo" >/dev/null 2>&1
grep -qF "Original brief body." "$AGY_STDIN_FILE" || fail "agy brief body missing"
[ ! -f "$RECALL_CAPTURE_FILE" ] || fail "agy --recall-project should not call recall stub"
echo "test 2 (agy --recall-project is no-op) PASS"

rm -f "$RECALL_CAPTURE_FILE"
TIMEOUT=0 "$DW" --runtime workflow --recall-project agent-tooling --brief "$BRIEF" >/dev/null 2>&1
[ ! -f "$RECALL_CAPTURE_FILE" ] || fail "workflow should not call recall stub"
echo "test 3 (workflow --recall-project is no-op) PASS"

rm -f "$CODEX_STDIN_FILE" "$RECALL_CAPTURE_FILE"
TIMEOUT=0 "$DW" --runtime codex --recall-project agent-tooling --no-recall --brief "$BRIEF" >/dev/null 2>&1
cmp -s "$BRIEF" "$CODEX_STDIN_FILE" || fail "--no-recall codex brief should be byte-identical"
[ ! -f "$RECALL_CAPTURE_FILE" ] || fail "--no-recall should not call recall stub"
echo "test 4 (--no-recall byte-identical brief) PASS"

TIERS="$ROOT/skills/running-the-peer-review-gate/references/peer-review-tiers.md"
STUB_DOC="$ROOT/docs/peer-review-gate.md"
grep -qF "finding's own reproducer as a regression test in the same wave" "$TIERS" \
  || fail "peer-review tiers lacks the reproducer-on-close rule"
grep -qF "allow-list" "$TIERS" && grep -qF "deny-list" "$TIERS" \
  || fail "peer-review tiers lacks the allow-list/deny-list substitution rule"
grep -qF "peer-review-tiers.md" "$STUB_DOC" || fail "peer-review gate stub lacks its normative pointer"
! grep -qF "finding's own reproducer as a regression test in the same wave" "$STUB_DOC" \
  || fail "peer-review gate stub duplicated the normative rule body"
echo "test 5 (#186 rules live in normative tiers; stub remains pointer-only) PASS"

grep -qF "bash agent-dispatch/bin/run-tests.sh" "$ROOT/../.github/workflows/ci.yml" \
  || fail "CI does not execute the canonical agent-dispatch test gate"
# Deliberately parse only the checked-in indentation and flow-list layout.
# Missing, duplicate, or reformatted fields fail closed without a YAML dependency.
check_ci_wiring() {
awk '
function need(ok, message) {
    if (!ok) { print "CI-CHECK FAIL: " message; exit 1 }
}
function shards(key,    text, count, n, expected, i, token) {
    need(seen[key] == 1, key " job block must appear exactly once")
    text = blocks[key]
    token = "--shard \\$\\{\\{ matrix\\.shard \\}\\}/[1-9][0-9]*"
    while (match(text, token)) {
        n = substr(text, RSTART, RLENGTH)
        sub(/^.*\//, "", n)
        count++
        text = substr(text, RSTART + RLENGTH)
    }
    need(count == 1, key " must have exactly one shard command")
    need(names[key] == 1 && name[key] ~ ("\\$\\{\\{ matrix\\.shard \\}\\}/" n "([^0-9]|$)"),
         key " name and command denominators agree")
    expected = "        shard: [1"
    for (i = 2; i <= n; i++) expected = expected ", " i
    expected = expected "]"
    need(matrices[key] == 1 && matrix[key] == expected,
         key " matrix must be exactly 1.." n)
}
/^  [A-Za-z0-9_-]+:/ {
    job = $0; sub(/^  /, "", job); sub(/:.*/, "", job)
    seen[job]++
    env = 0; run = 0
}
{
    blocks[job] = blocks[job] $0 "\n"
    if ($0 ~ /^    name:/) { names[job]++; name[job] = $0 }
    if ($0 ~ /^        shard:/) { matrices[job]++; matrix[job] = $0 }
}
job == "validate" {
    if ($0 ~ /^[[:space:]]+(-[[:space:]]+)?continue-on-error:/) unsafe_continue++
    if ($0 ~ /^      ([[:space:]]+|-[[:space:]]+)if:/) step_conditions++
    if ($0 ~ /^    if:/) { conditions++; condition = $0 }
    if ($0 ~ /^    needs:/) { dependencies++; dependency = $0 }
    if ($0 !~ /^          / && $0 !~ /^[[:space:]]*(#.*)?$/) {
        env = ($0 == "        env:")
        run = ($0 == "        run: |")
    }
    if (env && $0 ~ /^          [A-Za-z_][A-Za-z0-9_]*: /) {
        variable = $0; sub(/^          /, "", variable); sub(/:.*/, "", variable)
        value = $0; sub(/^[^:]*: /, "", value)
        if (value == "${{ needs.lint.result }}") { lint_count++; lint_var = variable }
        if (value == "${{ needs.linux-tests.result }}") { linux_count++; linux_var = variable }
    }
    if (run && $0 ~ /^          /) {
        line = $0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
        body = body line "\n"
    }
}
END {
    if (NR == 0) { print "CI-CHECK FAIL: empty workflow"; exit 1 }
    shards("linux-tests")
    shards("stock-macos")
    need(seen["validate"] == 1, "validate job block must appear exactly once")
    need(conditions == 1 && condition == "    if: always()", "validate must run always()")
    need(dependencies == 1 && (dependency == "    needs: [lint, linux-tests]" ||
         dependency == "    needs: [linux-tests, lint]"), "validate needs lint and linux-tests")
    need(lint_count == 1, "validate reads lint.result")
    need(linux_count == 1, "validate reads linux-tests.result")
    lint_test = "[ \"$" lint_var "\" = success ]"
    linux_test = "[ \"$" linux_var "\" = success ]"
    need(!unsafe_continue, "validate forbids continue-on-error")
    need(!step_conditions, "validate forbids step-level if")
    expected_body = "echo \"lint result: $" lint_var "\"\n" \
                    "echo \"linux-tests result: $" linux_var "\"\n" \
                    lint_test " && " linux_test "\n"
    need(body == expected_body, "validate run body must be exactly the three expected lines")
}
' "$1"
}
ci_workflow="$ROOT/../.github/workflows/ci.yml"
ci_error=$(check_ci_wiring "$ci_workflow" 2>&1) || fail "$ci_error"
# Each fixture starts from the real workflow and introduces exactly one drift.
for drift in linux-matrix macos-denominator missing-always missing-needs masked-test extra-exit continue-error step-if; do
    case "$drift" in
        linux-matrix) expected='linux-tests matrix must be exactly 1..3' ;;
        macos-denominator) expected='stock-macos name and command denominators agree' ;;
        missing-always) expected='validate must run always()' ;;
        missing-needs) expected='validate needs lint and linux-tests' ;;
        masked-test|extra-exit) expected='validate run body must be exactly the three expected lines' ;;
        continue-error) expected='validate forbids continue-on-error' ;;
        step-if) expected='validate forbids step-level if' ;;
    esac
    cp "$ci_workflow" "$TMP/ci-original.yml"
    awk -v drift="$drift" '
        /^  [A-Za-z0-9_-]+:/ { job=$0; sub(/^  /, "", job); sub(/:.*/, "", job) }
        job == "linux-tests" && drift == "linux-matrix" { sub(/shard: \[1, 2, 3\]/, "shard: [1, 2]") }
        job == "stock-macos" && drift == "macos-denominator" && /--shard/ { sub(/\/4/, "/3") }
        job == "validate" {
            if (drift == "missing-always" && /^    if:/) next
            if (drift == "missing-needs") sub(/needs: \[lint, linux-tests\]/, "needs: [lint]")
            if (drift == "masked-test" && / = success /) $0=$0 " || true"
            if (drift == "continue-error" && /^        run:/) print "        continue-on-error: true"
            if (drift == "step-if" && /^        run:/) print "        if: false"
        }
        { print }
        job == "validate" && drift == "extra-exit" && / = success / { print "          exit 0" }
    ' "$TMP/ci-original.yml" > "$TMP/ci-drift.yml"
    if ci_error=$(check_ci_wiring "$TMP/ci-drift.yml" 2>&1); then
        fail "CI fixture $drift unexpectedly passed"
    fi
    printf '%s\n' "$ci_error" | grep -qFx "CI-CHECK FAIL: $expected" \
        || fail "CI fixture $drift missing expected diagnostic: $ci_error"
done
echo "CI-CHECK OK"
grep -qFx 'for legacy_suite in "$ROOT"/test/*.sh; do' "$ROOT/bin/run-tests.sh" \
  || fail "run-tests does not discover every test/*.sh suite via a directory glob"
grep -qF 'discovered 0 test suites' "$ROOT/bin/run-tests.sh" \
  || fail "run-tests lost its zero-suite failure guard"
# Assert DISCOVERY, not a count: a hardcoded total goes stale the moment a suite is
# added or removed, and an earlier revision of this gate passed against a stale constant
# while the suite it guarded went unrun. Pin the glob instead.
grep -qF '"$SCRIPT_DIR"/test-*.sh' "$ROOT/bin/run-tests.sh" \
  || fail "run-tests must GLOB bin/test-*.sh, not enumerate suites by name"
grep -qF '"$ROOT"/test/*.sh' "$ROOT/bin/run-tests.sh" \
  || fail "run-tests must GLOB test/*.sh, not enumerate suites by name"
[ -f "$ROOT/test/stray_commit.sh" ] || fail "#184 stray_commit.sh suite is missing"
echo "test 6 (CI and all 16 suites, including stray_commit.sh, are wired) PASS"

python3 "$ROOT/test/check-codex-review-isolation.py" "$ROOT" || fail "codex review isolation guard"
mkdir -p "$TMP/isolation-copy/bin/lib" "$TMP/isolation-copy/test"
cp "$ROOT/bin/test-dispatch-env.sh" "$TMP/isolation-copy/bin/"
cp "$ROOT/bin/lib/test-codex-isolation.sh" "$TMP/isolation-copy/bin/lib/"
cp "$TMP/isolation-copy/bin/test-dispatch-env.sh" "$TMP/isolation-original"
sed '/test-codex-isolation.sh/d; /setup_codex_review_isolation/d' "$TMP/isolation-original" > "$TMP/isolation-copy/bin/test-dispatch-env.sh"
if python3 "$ROOT/test/check-codex-review-isolation.py" "$TMP/isolation-copy" > "$TMP/isolation-error" 2>&1; then
  fail "codex isolation guard accepted missing setup"
fi
grep -Fx 'FAIL codex review isolation: bin/test-dispatch-env.sh' "$TMP/isolation-error" >/dev/null || fail "codex isolation guard lost caller name"
cp "$TMP/isolation-original" "$TMP/isolation-copy/bin/test-dispatch-env.sh"
cmp "$TMP/isolation-original" "$TMP/isolation-copy/bin/test-dispatch-env.sh" || fail "codex isolation fixture restore"
python3 "$ROOT/test/check-codex-review-isolation.py" "$TMP/isolation-copy" || fail "codex isolation fixture setup"
sed '/^setup_codex_review_isolation /d' "$TMP/isolation-original" > "$TMP/isolation-copy/bin/test-dispatch-env.sh"
if python3 "$ROOT/test/check-codex-review-isolation.py" "$TMP/isolation-copy" > "$TMP/isolation-error" 2>&1; then
  fail "codex isolation guard accepted an uncalled setup helper"
fi
grep -Fx 'FAIL codex review isolation: bin/test-dispatch-env.sh' "$TMP/isolation-error" >/dev/null || fail "codex uncalled setup guard lost caller name"
cp "$TMP/isolation-original" "$TMP/isolation-copy/bin/test-dispatch-env.sh"
cmp "$TMP/isolation-original" "$TMP/isolation-copy/bin/test-dispatch-env.sh" || fail "codex uncalled setup fixture restore"
python3 - "$ROOT" "$TMP" <<'ISOLATION'
import pathlib, subprocess, sys
root, tmp = map(pathlib.Path, sys.argv[1:])
caller = tmp/'isolation-copy/bin/test-dispatch-env.sh'
original = caller.read_bytes()
baseline = '\n'.join([
    'export DISPATCH_CODEX_REVIEW_CACHE_DIR="$fixture/cache"',
    'export DISPATCH_CODEX_USER_TEMP_DIR="$fixture/temp"',
    'printf stub > "$fixture/bin/getconf"',
    'printf stub > "$fixture/bin/uname"',
    'dispatch-worker --re'+'view --runtime codex',
])
# Reject environment stripping and incomplete setup after resets.
cases = {
    'baseline control': (baseline, True),
    'env -u seam': (baseline+'\nenv -u DISPATCH_CODEX_USER_TEMP_DIR dispatch-worker --re'+'view --runtime codex', False),
    'env -u cache seam': baseline+'\nenv -u DISPATCH_CODEX_REVIEW_CACHE_DIR dispatch-worker --re'+'view --runtime codex',
    'both reassigned after reset': (baseline+'\nreset_dispatch_env\n'+baseline, True),
    'partial reassignment after reset': (baseline+'\nreset_dispatch_env\nexport DISPATCH_CODEX_REVIEW_CACHE_DIR="$fixture/cache"', False),
    'env -i missing seams': baseline+'\nenv -i dispatch-worker --re'+'view --runtime codex',
    'env -i both seams': (baseline+'\nenv -i DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp dispatch-worker --re'+'view --runtime codex', True),
    'continuation env -i': baseline+"\n"+'env -i \\\ndispatch-worker --re'+'view --runtime codex',
    'env option cluster': baseline+"\n"+'env -iv dispatch-worker --re'+'view --runtime codex',
    'env dash': baseline+"\n"+'env - dispatch-worker --re'+'view --runtime codex',
    'env long ignore': baseline+"\n"+'env --ignore-environment dispatch-worker --re'+'view --runtime codex',
    'env short attached unset': baseline+"\n"+'env -uDISPATCH_CODEX_USER_TEMP_DIR dispatch-worker --re'+'view --runtime codex',
    'env long equals unset': baseline+"\n"+'env --unset=DISPATCH_CODEX_USER_TEMP_DIR dispatch-worker --re'+'view --runtime codex',
    'env long spaced unset': baseline+"\n"+'env --unset DISPATCH_CODEX_USER_TEMP_DIR dispatch-worker --re'+'view --runtime codex',
    'export unexport reset': baseline+"\n"+'export -n DISPATCH_CODEX_USER_TEMP_DIR\ndispatch-worker --re'+'view --runtime codex',
    'wrapper body reset': baseline+"\n"+'review_wrapper() {\nreset_dispatch_env\ndispatch-worker --re'+'view --runtime codex\n}\nreview_wrapper',
    'wrapper body unset': baseline+"\n"+'review_wrapper() {\nunset DISPATCH_CODEX_USER_TEMP_DIR\ndispatch-worker --re'+'view --runtime codex\n}\nreview_wrapper',
    'local function reset': baseline+"\n"+'review_wrapper() {\nlocal DISPATCH_CODEX_USER_TEMP_DIR\ndispatch-worker --re'+'view --runtime codex\n}\nreview_wrapper',
    'subshell unset reset': baseline+"\n"+'( unset DISPATCH_CODEX_USER_TEMP_DIR )\ndispatch-worker --re'+'view --runtime codex',
    'wrapper taint': baseline+"\n"+'review_wrapper() {\nenv -i dispatch-worker --re'+'view --runtime codex\n}\nexport DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp\nreview_wrapper',
    'call before restoration': baseline+"\n"+'reset_dispatch_env\ndispatch-worker --re'+'view --runtime codex\nexport DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp',
    'prefix both seams': (baseline+'\nreset_dispatch_env\n'+'DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp dispatch-worker --re'+'view --runtime codex', True),
    'prefix does not persist': baseline+'\nreset_dispatch_env\nDISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp dispatch-worker --re'+'view --runtime codex\ndispatch-worker --re'+'view --runtime codex\nexport DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp',
    'combined export restoration': (baseline+'\nreset_dispatch_env\nexport DISPATCH_CODEX_REVIEW_CACHE_DIR=cache DISPATCH_CODEX_USER_TEMP_DIR=temp\n'+'dispatch-worker --re'+'view --runtime codex', True),
    'comment seam': baseline.replace('export DISPATCH_CODEX_REVIEW_CACHE_DIR=', '# export DISPATCH_CODEX_REVIEW_CACHE_DIR='),
    'read seam': baseline.replace('export DISPATCH_CODEX_REVIEW_CACHE_DIR="$fixture/cache"', '[ -z "$DISPATCH_CODEX_REVIEW_CACHE_DIR" ] || :'),
    'unset seam': baseline+'\nunset DISPATCH_CODEX_USER_TEMP_DIR',
    'comment getconf stub': baseline.replace('printf stub > "$fixture/bin/getconf"', '# printf stub > "$fixture/bin/getconf"'),
    'reset after setup': baseline+'\nreset_dispatch_env',
}
seam_setup = '\n'.join(baseline.splitlines()[:2])
stubs = '\n'.join(baseline.splitlines()[2:4])
probe = 'run() {\n"$DW" "$@"\n}\n'
array = 'run() {\nlocal review_args=(--re'+'view)\n"$DW" "${review_args[@]}" --runtime "$1"\n}\n'
review = 'run 0 --re'+'view --runtime codex'
cases.update({
    'probe missing seam': (probe+'\n'.join(baseline.splitlines()[:4]).replace('export DISPATCH_CODEX_USER_TEMP_DIR=', '# export DISPATCH_CODEX_USER_TEMP_DIR=')+'\n'+review, False),
    'probe call before restoration': (probe+baseline+'\nreset_dispatch_env\n'+review+'\n'+seam_setup, False),
    'array call before restoration': (array+baseline+'\nreset_dispatch_env\nrun 0 codex\n'+seam_setup, False),
    'array helper at top': (array+stubs+'\n'+seam_setup+'\nrun 0 codex', True),
    'quoted brace followed by stripping': (baseline+'\nf() { echo "{"; }\nenv -i dispatch-worker --re'+'view --runtime codex', False),
    'unclosed function': (baseline+'\nf() {\necho open', False),
    'helper called too late': ('. "$fixture/test-codex-isolation.sh"\n"$DW" --re'+'view --runtime codex\nsetup_codex_review_isolation "$fixture"', False),
    'then unset seam': (baseline+'\nif true; then unset DISPATCH_CODEX_USER_TEMP_DIR\n"$DW" --re'+'view --runtime codex\nfi', False),
    'braced DW after reset': (baseline+'\nreset_dispatch_env\n"${DW}" --re'+'view --runtime codex\n'+seam_setup, False),
    'mixed runtime segments': (baseline+'\nreset_dispatch_env\ndispatch-worker --re'+'view --runtime agy; dispatch-worker --re'+'view --runtime codex\n'+seam_setup, False),
})
try:
    for name, case in cases.items():
        text, accepted = case if isinstance(case, tuple) else (case, False)
        caller.write_text(text)
        result = subprocess.run(['python3', str(root/'test/check-codex-review-isolation.py'), str(tmp/'isolation-copy')], capture_output=True, text=True)
        if accepted:
            if result.returncode:
                raise SystemExit('FAIL codex isolation guard rejected '+name)
            print('PASS codex isolation guard accepts '+name)
            continue
        if result.returncode == 0 or 'FAIL codex review isolation: bin/test-dispatch-env.sh' not in result.stderr:
            raise SystemExit('FAIL codex isolation guard accepted '+name)
        print('PASS codex isolation guard rejects '+name)
finally:
    caller.write_bytes(original)
ISOLATION
[ "$?" = 0 ] || fail "codex isolation negative cases"
cmp "$TMP/isolation-original" "$TMP/isolation-copy/bin/test-dispatch-env.sh" || fail "codex isolation negative fixture restore"
echo "PASS codex review caller isolation search and mutation"
echo "ALL PASS"
