# shellcheck shell=bash
# test-env-reset.sh — shared test-harness helper for agent-dispatch. Sourced,
# not executed directly (no shebang / not chmod +x on purpose).
#
# PROBLEM: dispatch environment variables an operator has exported in their
# shell (e.g. raising CODING_DISPATCH_TIMEOUT for a slow model, exactly as the
# playbook advises) leak into these test suites when they shell out to
# coding-dispatch.sh / coding-build-phase.sh / dispatch-worker, turning a
# suite red with nothing wrong in the code — and the red shows up in a suite
# unrelated to the reason the operator set the variable.
#
# FIX: source this file and call reset_dispatch_env BEFORE any test body
# runs, in every bin/test-*.sh that shells one of those three entrypoints.
# reset_dispatch_env unsets knobs and disables session lookup without creating files.
# It must NOT be sourced by (or its list
# copied into) coding-dispatch.sh / coding-build-phase.sh / dispatch-worker
# themselves; neutralising the operator's own knobs belongs to the test
# harness, not to the scripts under test.
#
# DISPATCH_ENV_VARS is the single authoritative list — kept in sync with the
# vars those three entrypoints actually read (grep bin/ for CODING_*, DISPATCH_*
# and AGY_MODEL). test-dispatch-env-reset.sh's completeness check asserts every
# such var it finds is covered here (directly or via an explicit opt-out) —
# extend this list first if that check ever fails.
DISPATCH_ENV_VARS=(
  MUTATION_VERIFY_TIMEOUT
  DISPATCH_PERL
  DISPATCH_PROBE_TIMEOUT_SECS
  DISPATCH_CLONE_TIMEOUT_SECS
  DISPATCH_SNAPSHOT_TIMEOUT_SECS
  DISPATCH_TEST_PASSWD_HOME
  DISPATCH_TEST_FAIL_PROBE_SETUP
  DISPATCH_CODEX_MANAGED_CONFIG
  DISPATCH_CODEX_USER_TEMP_DIR
  DISPATCH_CODEX_REVIEW_CACHE_DIR
  DISPATCH_CODEX_SYSTEM_CONFIG
  CODING_PREFLIGHT_CODEX_PROBE
  CODEX_EXEC_PROBE_TIMEOUT
  AGY_FORM_PROBE_TIMEOUT
  CODING_DISPATCH_SETUP_TIMEOUT
  CODING_DISPATCH_TIMEOUT
  CODING_DISPATCH_GATE_TIMEOUT
  CODING_DISPATCH_BASE_SHA
  CODING_DISPATCH_WORKTREE
  CODING_DISPATCH_RM_ON_FAIL
  CODING_DISPATCH_CHILD_ENV
  # Environment scrub controls must not leak into test launches.
  CODING_DISPATCH_PASS_ENV
  CODING_DISPATCH_PASS_ENV_GATE
  CODING_DISPATCH_INHERIT_ENV
  # Registered 2026-10-20. coding-dispatch.sh reads it to skip mutation-suite paths in the marker guard (foundry#236); an operator value would change which tests fail.
  CODING_DISPATCH_MUT_EXEMPT
  # Registered 2026-10-20. coding-build-phase.sh reads it to cap the PLAN CONTEXT block (foundry#237); an operator value would change every generated task prompt.
  CODING_BUILD_PLAN_CONTEXT_MAX
  # Registered with the dispatch preamble. coding-dispatch.sh reads it to locate
  # docs/dispatch-preamble.md, so an operator value pointing at a stale or empty
  # copy would change what every brief in a test run carries.
  CODING_DISPATCH_PREAMBLE
  CODING_BUILD_CMD
  CODING_BUILD_PHASE_DISPATCH
  CODING_COMMIT_SCOPE
  AGY_MODEL
  AGENT
  DISPATCH_GATE_ADVISORY_TTL_SECS
  # Registered 2026-08-27. A real operator knob, not a label: dispatch-worker:340
  # reads ${DISPATCH_LIMIT_NOOP_BYTES:-200} as the byte floor below which a
  # limit-signature stdout counts as a no-op. It was never on this list, so an
  # operator value leaked into every test run.
  DISPATCH_LIMIT_NOOP_BYTES
  # Registered 2026-08-17. These two predate this list and
  # were never on it: #148's completeness scan only matched CODING_* plus two
  # literals, so the whole DISPATCH_* family was invisible to it. Measured, not
  # assumed — DISPATCH_REVIEW_PIN_TTL_SECS=0 reddens test-coding-dispatch.sh
  # (#140's pin guard stops firing), which is exactly the leak #148 set out to
  # close. The scan in test-dispatch-env-reset.sh now matches DISPATCH_[A-Z_]+
  # generically so the next one cannot hide the same way.
  DISPATCH_REVIEW_PIN_TTL_SECS
  DISPATCH_MIN_REVIEW_BYTES
  DISPATCH_REVIEW_REQUIRE_EVIDENCE
  DISPATCH_REVIEW_WT_DIR
  # Registered 2026-08-29. lib/gate-env.sh reads DISPATCH_NO_VENV as the
  # opt-out for prepending <workdir>/.venv/bin to the gate child's PATH.
  DISPATCH_NO_VENV
  # Registered 2026-08-29. --allow-dirty's env twin:
  # dispatch-worker reads ${DISPATCH_ALLOW_DIRTY:-0} to keep the old
  # warn-and-proceed behavior when a brief names an uncommitted/untracked path
  # in a dirty review tree, instead of refusing (exit 2).
  DISPATCH_ALLOW_DIRTY
)

DISPATCH_TEST_HELPER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
reset_dispatch_env() {
  export PATH="$DISPATCH_TEST_HELPER_DIR:$PATH"
  local var
  export CODEX_HOME=/nonexistent/agent-dispatch-codex-home
  for var in "${DISPATCH_ENV_VARS[@]}"; do
    unset "$var"
  done
}

# Stubbed workers use captured completion events rather than invented envelopes.
DISPATCH_TEST_LIMIT_EVENT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../test/conformance/recordings/codex/limit-overloaded" && pwd)/session-event.jsonl"
export DISPATCH_TEST_LIMIT_EVENT
fixture_codex_limit() {
  if [ "${CODEX_HOME:-/nonexistent/agent-dispatch-codex-home}" = /nonexistent/agent-dispatch-codex-home ]; then
    echo 'fixture_codex_limit: set CODEX_HOME inside the suite scratch directory' >&2
    return 1
  fi
  local id=01a28247-4a1b-76b2-bc73-d643123a3425
  mkdir -p "$CODEX_HOME/sessions"
  if [ "$#" -gt 0 ]; then
    jq -c --arg message "$1" '.payload.error.message=$message' "$DISPATCH_TEST_LIMIT_EVENT" > "$CODEX_HOME/sessions/rollout-fixture-$id.jsonl"
  else
    cp "$DISPATCH_TEST_LIMIT_EVENT" "$CODEX_HOME/sessions/rollout-fixture-$id.jsonl"
  fi
  printf 'OpenAI Codex v0.167.0\n--------\nsession id: %s\n--------\n' "$id" >&2
}
export -f fixture_codex_limit
