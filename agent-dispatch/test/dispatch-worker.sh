#!/usr/bin/env bash
set -uo pipefail
unset RUN_TESTS_JOBS RUN_TESTS_TIMEOUT RUN_TESTS_KEEP_LOGS RUN_TESTS__PS_AVAILABLE
for run_tests_hook in ${!RUN_TESTS__TEST_@}; do unset "$run_tests_hook"; done
unset run_tests_hook

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DW_SRC="$ROOT/bin/dispatch-worker"
. "$ROOT/bin/lib/test-env-reset.sh"
reset_dispatch_env
TMP="$(mktemp -d)"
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
ci_error=$(awk '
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
    if (run && $0 ~ /^          /) body = body $0 "\n"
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
    need(index(body, lint_test " && " linux_test) || index(body, linux_test " && " lint_test),
         "validate requires both successes on one run line")
}
' "$ROOT/../.github/workflows/ci.yml" 2>&1) || fail "$ci_error"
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

echo "ALL PASS"
