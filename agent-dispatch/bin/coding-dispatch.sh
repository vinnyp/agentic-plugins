#!/usr/bin/env bash
# coding-dispatch.sh — deterministic snapshot → delegate → validate → revert cycle
# for ONE coding task. The PROMPT (real code + constraints + marker instruction) is
# authored by the caller (Opus); this script owns only the mechanics + safety net.
#
# Usage: coding-dispatch.sh [--in-place|--worktree] [--commit-subject <text>] [--pass-env NAME|--pass-env=NAME] [--pass-env-gate NAME|--pass-env-gate=NAME] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--keep-on-fail] [--no-venv] [--allow-path <glob>] [--require-file <path>] <codex|agy> <workdir> <prompt-file> [build-cmd]
#   --in-place: opt into the original checkout; conflicts with --worktree and CODING_DISPATCH_WORKTREE.
#     The worker commits on the caller's current branch and runs repository hooks on
#     unchecked work, including any post-commit hook that pushes.
#   --commit-subject <text>: in-place completion instruction; single line, at most 200 characters.
#   --worktree: default mode; run the whole cycle inside an isolated git worktree placed OUTSIDE the
#     parent checkout (<repo>/../.worktrees/<repo-name>_<8-hex>/<slug>), so the hard-revert can NEVER touch a
#     concurrent session's uncommitted work in the shared checkout. The parent need NOT be
#     clean. On success the worktree + branch are LEFT for the caller to land (no auto-merge).
#     Slug = $CODING_DISPATCH_WORKTREE (default cd-<ts>-$$); a worktree with that slug is
#     REUSED across calls so a multi-task phase accumulates commits on one branch.
#   --pass-env NAME: pass a variable to the agent, gate and setup (repeatable).
#   --pass-env-gate NAME: pass a variable only to the gate and setup (repeatable).
#   --setup <cmd>: provision a new worktree once in the workdir target; skipped on reuse.
#   --base <ref>: in --worktree mode, create the isolated branch from <ref> instead of HEAD.
#     The ref is checked against its existing local upstream tracking ref when one is present.
#   --allow-stale-base: in --worktree mode, permit a base behind its local tracking ref while
#     still printing the staleness.
#   --keep-on-fail: skip the hard-revert on a gate failure entirely (non-worktree mode only —
#     worktree failures are already left in place for salvage). Leaves the tree exactly as
#     the agent left it for inspection; the caller is responsible for cleaning it up afterward.
#   --no-venv: don't prepend <workdir>/.venv/bin to the gate's PATH — run the build-cmd gate
#     with the inherited PATH exactly as the launching shell had it (see #180). Same effect as
#     env DISPATCH_NO_VENV=1.
#   build-cmd: the gate; if given it ALWAYS runs. With none, falls back to "go build ./... && go vet ./..." only when go.mod is present.
#     When <workdir>/.venv/bin exists, the gate runs with it prepended to PATH (unless
#     --no-venv/DISPATCH_NO_VENV) and prints a "gate-env: python=... ruff=..." disclosure line
#     to stderr naming the resolved tools before the gate runs (#180) — the interpreter/tool
#     mismatch that caused a false-red hard-revert of a clean build is now visible up front.
#   env CODING_DISPATCH_GATE_TIMEOUT (default 30m) — build gate limit; 0 disables.
#   env CODING_DISPATCH_SETUP_TIMEOUT (default 10m) — new-worktree setup timeout.
#   env CODING_DISPATCH_TIMEOUT    (default 15m) — internal per-dispatch agent timeout.
#   env CODING_DISPATCH_WORKTREE   (worktree mode) — stable per-phase branch/worktree slug.
#   env CODING_DISPATCH_RM_ON_FAIL (worktree mode) — 1 = remove the worktree on build failure
#     instead of salvaging the diff IN the worktree; the patch itself still survives (written
#     under the PARENT repo's git dir, keyed by slug) — see #118 (FINDING 3 fix).
#   env CODING_DISPATCH_MUT_EXEMPT whitespace-separated path globs skipped by the mutation-marker
#     guard (default *test-mutants*): mutation suites carry "# MUT" by design (foundry#236).
#   env CODING_DISPATCH_CHILD_ENV  whitespace-separated KEY=VALUE pairs exported into the
#     dispatched agent and gate environments (e.g. CODING_DISPATCH_CHILD_ENV="MYREPO_LEDGER=off").
#     Values cannot contain whitespace (the format is whitespace-separated); malformed
#     entries are reported on stderr and skipped.
#   env AGY_MODEL                  overrides agy model for agy dispatches (default in bin/lib/agy-models.sh)
#   env DISPATCH_NO_VENV           any non-empty value = same as --no-venv (see above; #180)
#
# The prompt MUST instruct the agent to complete the task successfully. The final
# injected completion block requires a worker-written marker as its last step,
# after committing in place, or leaving changes uncommitted in worktree mode.
#
# Exit 0   = success: worker completed with a valid marker and passing policy/gates.
#            Also covers a legitimate no-op — DISPATCH=ok-noop — see below.
# Exit 1   = build gate failure. A verified binary patch from BASE to the full
#            working tree is saved under the common git directory in
#            coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch before discard.
#            In place, reset uncommitted changes to HEAD; keep worker commits.
#            Worktrees remain unless removal was requested; committed branches stay.
# Empty captures save nothing. Capture/write failures preserve work in place.
# revert FAILED means the tree may be partly reverted and the saved patch is needed.
# gate=given names the command source; gated=none means the gate never ran.
# Final signal demotion appends reached=<kind>/<reason> to the logged result only.
# Exit 2   = usage / environment error; it can follow worker edits.
#            Worker execution failures use report_fail.
# Exit 6   = agent unavailable (capacity/rate limit), no work attempted.
# Exit 9   = review pin active or undetermined.
# Exit 10  = unfinished worker (with or without changes).
# Exit 11  = worker timeout (with or without changes).
# Exit 12  = build unverified: uncommitted, no-gate, untrusted-tree, snapshot-failed, restore-failed, head-moved or gate-timeout;
#            tree disposition as 1.
# Exit 13  = marker, scope, required-file, mutation-marker, branch-switched, history-rewritten, or shared-config rejection; tree disposition as 1.
#
# DISPATCH=ok-noop (exit 0): rc=0, no changes, and a valid worker completion
# marker, after policy checks and the noop build gate pass.
# Exit 143 = interrupted by HUP/INT/TERM. Stop the worker before reverting in-place
#            changes or salvaging worktree changes; remove a fresh empty worktree.
#            Signals stop the build gate group before restoring the snapshot.
#            Internal agent timeouts instead follow the normal failure/salvage exits.
#
# Count strikes by kind AND reason using docs/commands.md, "The 3-strike rule".
# This includes hung and build-unverified uncommitted; other exit 12 reasons stop retries.
# History rewrites and branch switches stop retries until recovered.
# Shared/worktree settings are recorded after setup and compared after worker/gate.
# Critical drift rejects the run, keeps worktrees and saves original config bytes.
# Settings are never restored; another session may have changed the shared state.
# After 3 consecutive strikes, stop delegating and finish the task yourself.
set -uo pipefail

_src="${BASH_SOURCE[0]}"
while [ -L "$_src" ]; do
  _dir="$(cd -P "$(dirname "$_src")" && pwd)"
  _src="$(readlink "$_src")"
  case "$_src" in /*) ;; *) _src="$_dir/$_src" ;; esac
done
SCRIPT_DIR="$(cd -P "$(dirname "$_src")" && pwd)"
[ -r "$SCRIPT_DIR/lib/timeout-bin.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/timeout-bin.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/perl-bin.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/perl-bin.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/agy-models.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/agy-models.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/hash.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/hash.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/snapshot.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/snapshot.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/result-kinds.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/result-kinds.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/guards.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/guards.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/agent-unavailable.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/agent-unavailable.sh" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/bounded-run.sh" ] || { echo "coding-dispatch.sh: broken install: cannot read $SCRIPT_DIR/lib/bounded-run.sh" >&2; exit 3; }
# shellcheck source=lib/bounded-run.sh
. "$SCRIPT_DIR/lib/bounded-run.sh"
[ -r "$SCRIPT_DIR/lib/worker-env.sh" ] || { echo "worker-env: broken install: worker-env.sh is unreadable" >&2; exit 3; }
[ -r "$SCRIPT_DIR/lib/scrub-env.pl" ] || { echo "worker-env: broken install: scrub-env.pl is unreadable" >&2; exit 3; }
# shellcheck source=lib/worker-env.sh
. "$SCRIPT_DIR/lib/worker-env.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/timeout-bin.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/agy-models.sh"
# shellcheck disable=SC1091  # dynamic source path ($SCRIPT_DIR); resolved at runtime
. "$SCRIPT_DIR/lib/hash.sh"
# shellcheck source=lib/snapshot.sh
. "$SCRIPT_DIR/lib/snapshot.sh"
# shellcheck source=lib/result-kinds.sh
. "$SCRIPT_DIR/lib/result-kinds.sh"
# shellcheck source=lib/guards.sh
. "$SCRIPT_DIR/lib/guards.sh"
# shellcheck source=lib/repo-state.sh
. "$SCRIPT_DIR/lib/repo-state.sh"
SNAPSHOT_SHA=none
SNAPSHOT_REF=""
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/agent-unavailable.sh"

# Allowed result pairs. Phase-only reasons are shared with the phase contract.
_result_pairs='ok changes noop
build-failed gate noop-gate
error usage environment stale-base partial-gate marker-tracked worktree-dirty worktree-failed branch-exists snapshot-stranded needs-setup setup-failed worker-exec-failed guard-failed internal no-result commit-failed
unavailable capacity
refused review-pin review-pin-unknown
unfinished worker-exit no-marker invalid-marker
hung timeout
build-unverified uncommitted no-gate untrusted-tree snapshot-failed restore-failed head-moved gate-timeout
rejected marker-committed mutation-marker scope missing-file history-rewritten branch-switched shared-config
interrupted signal'
_result_printed=0
_evidence_printed=0
_worker_reached=0
_worker_observed=0
_sig_pending=0
_pipe_broken=0
_compat=""
_compat_stream=out
_gated=none
_gate_kind=none
_gate_hash=none
_head_after_worker=none
_marker_state=none
_elapsed=0
_results_log=""
_run_start=$(date +%s)
_evidence_slug="cd-$(date +%Y%m%d%H%M%S)-$$"
_run_id=""
dispatch_status() {
  local status_output status_git=${1:-git}
  if status_output=$("$status_git" status --porcelain --untracked-files=all -- :/); then
    printf '%s' "$status_output"
  else
    printf '%s' 'status unavailable'
    return 1
  fi
}

_limit=none
_failure_patch_path=""
_failure_label=""
_reached_pending=""
_capture_tmp=""
_cap_dir=""
_output_collected=0
_injected_prompt=""
_worktree_cleanup=""
_worktree_removed=0
unset agent_rc
_fresh_slug=0
ADD_SUCCEEDED=0
CREATED_HERE=0

note() { printf '%s\n' "$*" >&2; }
_log_line() {
  [ "$_worker_reached" -eq 1 ] || return 0
  if [ -z "$_results_log" ] || ! printf 'v=1 run=%s ts=%s %s\n' "$_run_id" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$_results_log"; then
    note 'coding-dispatch: could not append results log'
  fi
}
_stdout_line() {
  printf '%s\n' "$1" || _pipe_broken=1
  if [ "$_pipe_broken" -eq 1 ]; then
    # Bash 3.2 retains failed stdio output. Drain it away from the results log.
    exec >/dev/null
    printf '\n'
  fi
}
observe_worker() {
  [ "$_worker_observed" -eq 0 ] || return 0
  local sha
  if sha=$(git rev-parse HEAD); then _head_after_worker=$sha; else die internal "cannot resolve post-worker HEAD"; fi
  if git cat-file -e "$_head_after_worker:./_coding-result.json" 2>/dev/null && ! git cat-file -e "$BASE:./_coding-result.json" 2>/dev/null; then
    _marker_state=committed
  elif [ -L _coding-result.json ]; then
    _marker_state=invalid
  elif [ ! -e _coding-result.json ]; then
    _marker_state=absent
  elif [ -f _coding-result.json ] && jq -e 'type == "object" and .status == "complete"' _coding-result.json >/dev/null 2>&1; then
    _marker_state=valid
  else
    _marker_state=invalid
  fi
  _worker_observed=1
}
print_evidence() {
  [ "$_worker_reached" -eq 1 ] && [ "$_evidence_printed" -eq 0 ] || return 0
  local line mode=in-place command_text
  [ "$WORKTREE" -eq 0 ] || mode=worktree
  printf -v line 'DISPATCH_EVIDENCE mode=%s slug=%s tool=%s rc=%s elapsed=%ss limit=%s marker=%s base=%s head_after_worker=%s snapshot=%s gated=%s gate=%s gate_hash=%s env=%s pass_env=%s' \
    "$mode" "${_evidence_slug:-none}" "$agent" "${agent_rc:-none}" "$_elapsed" "${_limit:-none}" "${_marker_state:-none}" "${BASE:-none}" "${_head_after_worker:-none}" "${SNAPSHOT_SHA:-none}" "${_gated:-none}" "${_gate_kind:-none}" "${_gate_hash:-none}" "${WORKER_ENV_MODE:-allowlist}" "${WORKER_ENV_PASS_FIELD:-none}"
  _stdout_line "$line"
  _evidence_printed=1
  _log_line "$line"
  command_text=$(printf '%s' "${build_cmd:-none}" | tr '\n' ' ')
  _log_line "DISPATCH_GATE_CMD ${command_text:-none}"
}
dispatch_snapshot_evidence() {
  _gated=$SNAPSHOT_SHA
  print_evidence
}
_restore_attempted=0
_recovery_printed=0
dispatch_recovery() {
  [ "$_recovery_printed" = 0 ] || return 0
  printf 'recover with: %s\n' "$SNAPSHOT_RECOVERY" >&2
  _recovery_printed=1
}
dispatch_restore_snapshot() {
  [ -n "${SNAPSHOT_REF:-}" ] || return 0
  [ "$_restore_attempted" = 0 ] || return 0
  [ "${SNAPSHOT_SHA:-none}" != none ] || return 0
  _restore_attempted=1
  local rc=0
  snapshot_restore || rc=$?
  if [ "$rc" = 1 ]; then dispatch_recovery; fi
  return "$rc"
}
print_worker_message() {
  [ "$_output_collected" -eq 1 ] || return 0
  local line
  while IFS= read -r line; do
    _stdout_line "$line"
  done < <(worker_text_clean block "$_cap_dir/out.log")
}
finish() {
  trap '' HUP INT TERM
  [ "$_result_printed" -eq 0 ] || return 0
  local kind="$1" reason="$2" row candidate allowed=0 line reached=""
  local final_restore=0
  dispatch_restore_snapshot || final_restore=$?
  if [ "$final_restore" = 1 ]; then
    kind=build-unverified reason=restore-failed
    _compat="DISPATCH=fail: build unverified: snapshot restore failed; worktree kept at ${WT_DIR:-unknown}${_failure_patch_path:+; patch: $_failure_patch_path}"
    _compat_stream=err
  fi
  if [ "$kind" = ok ] && [ "$WORKTREE" = 1 ] && [ "${SNAPSHOT_SHA:-none}" != none ] && [ -n "${SNAPSHOT_SHA:-}" ]; then
    local actual_saved verify_dir expected_saved
    expected_saved=$(cat "$SNAPSHOT_STATE/head.saved") || expected_saved=unreadable
    actual_saved=$(snapshot_git -C "$SNAPSHOT_WT" symbolic-ref -q HEAD) || actual_saved=$(snapshot_git -C "$SNAPSHOT_WT" rev-parse HEAD)
    verify_dir=$(snapshot_git -C "$SNAPSHOT_WT" rev-parse --absolute-git-dir) || verify_dir=/unreadable
    if [ "$actual_saved" != "$expected_saved" ] || [ -f "$verify_dir/locked" ] || [ ! -d "$verify_dir" ]; then
      kind=build-unverified reason=restore-failed
      dispatch_recovery
      _compat="DISPATCH=fail: snapshot restore failed; worktree kept at $SNAPSHOT_WT until recovered"
      _compat_stream=err
    fi
  fi
  while read -r row candidate; do
    [ "$row" = "$kind" ] || continue
    for row in $candidate; do
      [ "$row" != "$reason" ] || allowed=1
    done
  done <<< "$_result_pairs"
  if [ "$allowed" -ne 1 ]; then
    kind=error reason=internal
  fi
  if [ "$_sig_pending" -eq 1 ] && [ "$kind" != interrupted ]; then
    local prior=${_compat%$'\n'}
    case "${prior%% *}" in DISPATCH=*) prior=${prior#* } ;; esac
    _compat="DISPATCH=fail: interrupted (signal) after the run reached $kind $reason; tree left as that outcome left it${prior:+: $prior}"
    _compat_stream=err
    reached=" reached=$kind/$reason"
    kind=interrupted reason=signal
  fi
  if [ "$kind" = interrupted ] && [ -z "$reached" ] && [ -n "$_reached_pending" ]; then
    while read -r row candidate; do
      for candidate in $candidate; do
        [ "$_reached_pending" != "$row/$candidate" ] || reached=" reached=$_reached_pending"
      done
    done <<< "$_result_pairs"
  fi
  print_evidence
  print_worker_message
  [ -z "$_cap_dir" ] || rm -rf "$_cap_dir"
  _cap_dir=""
  _compat=${_compat%$'\n'}
  if [ -n "$_compat" ]; then
    if [ "$_compat_stream" = err ]; then printf '%s\n' "$_compat" >&2
    else _stdout_line "$_compat"; fi
  fi
  line="DISPATCH_RESULT kind=$kind reason=$reason"
  _stdout_line "$line"
  _result_printed=1
  _log_line "$line$reached"
  local code
  # Preserve the old case fallthrough for an unknown kind.
  code=$(result_kind_code "$kind") || return 0
  exit "$code"
}
die() {
  _compat="DISPATCH=error: $2"
  if [ "$ADD_SUCCEEDED" -eq 1 ] && [ "$_worktree_removed" -eq 0 ]; then
    _compat="$_compat; worktree kept at $WT_DIR (branch $SLUG)"
  fi
  _compat_stream=err
  finish error "$1"
}
# shellcheck disable=SC2329 # called by EXIT trap
_dispatch_exit() {
  [ -z "$_capture_tmp" ] || rm -rf "$_capture_tmp"
  [ -z "${_injected_prompt:-}" ] || rm -f "$_injected_prompt"
  [ "$_result_printed" -eq 1 ] || finish error internal
  [ -z "${_cap_dir:-}" ] || rm -rf "$_cap_dir"
}
trap _dispatch_exit EXIT
trap '_compat="DISPATCH=fail: interrupted (signal) before worker launch"; _compat_stream=err; finish interrupted signal' HUP INT TERM
trap '_pipe_broken=1' PIPE

# Only discard a branch created by this run while it still names its base.
remove_empty_worktree() {
  local branch_count
  if git -C "$PARENT_ROOT" worktree remove --force --force "$WT_DIR" >/dev/null 2>&1; then
    _worktree_removed=1
    branch_count=$(git -C "$PARENT_ROOT" rev-list --count "$WORKTREE_BASE_SHA..refs/heads/$SLUG" 2>/dev/null) || branch_count=unknown
    if [ "$CREATED_HERE" -eq 1 ] && { [ "$ADD_SUCCEEDED" -eq 1 ] || [ "$_fresh_slug" -eq 1 ]; } && [ "$branch_count" = 0 ]; then
      git -C "$PARENT_ROOT" branch -D "$SLUG" >/dev/null 2>&1 || true
    fi
    _worktree_cleanup="worktree cleaned"
    if git -C "$PARENT_ROOT" show-ref --verify --quiet "refs/heads/$SLUG"; then
      _worktree_cleanup="$_worktree_cleanup; branch $SLUG kept ($branch_count commits)"
    fi
    return 0
  fi
  printf -v _worktree_cleanup 'could not remove worktree %s; branch %s kept; remove with: git -C %q worktree remove --force --force %q; then: git -C %q branch -d %q' "$WT_DIR" "$SLUG" "$PARENT_ROOT" "$WT_DIR" "$PARENT_ROOT" "$SLUG"
  return 1
}

shared_config_guard_failed() {
  if [ "$WORKTREE" = 1 ] && [ "$CREATED_HERE" = 1 ]; then
    # Git cannot safely read an unreadable config, even to remove this fresh tree.
    case "$_shared_gitdir" in
      "$_shared_common"/worktrees/*)
        if cd "$PARENT_ROOT" && rm -rf "$WT_DIR" "$_shared_gitdir"; then
          _worktree_removed=1
          note "removed newly created worktree; branch $SLUG kept for recovery"
        fi ;;
    esac
  fi
  die guard-failed 'cannot record shared config; worker did not start'
}

resolve_worktree_base() {
  WORKTREE_BASE_REF="${BASE_REF:-HEAD}"
  WORKTREE_BASE_SHA="$(git rev-parse --verify "${WORKTREE_BASE_REF}^{commit}" 2>/dev/null)" \
    || die usage "invalid --base ref: $WORKTREE_BASE_REF"
  WORKTREE_BASE_SHORT="$(git rev-parse --short "$WORKTREE_BASE_SHA")" \
    || die internal "cannot shorten resolved base: $WORKTREE_BASE_REF"
  note "DISPATCH_BASE base_ref=$WORKTREE_BASE_REF base_sha=$WORKTREE_BASE_SHORT"
}

worktree_base_branch() {
  case "$WORKTREE_BASE_REF" in
    HEAD)
      git symbolic-ref --quiet --short HEAD 2>/dev/null || true
      ;;
    refs/heads/*)
      if git show-ref --verify --quiet "$WORKTREE_BASE_REF"; then
        printf '%s\n' "${WORKTREE_BASE_REF#refs/heads/}"
      fi
      ;;
    *)
      if git show-ref --verify --quiet "refs/heads/$WORKTREE_BASE_REF"; then
        printf '%s\n' "$WORKTREE_BASE_REF"
      fi
      ;;
  esac
}

check_worktree_base_freshness() {
  local branch upstream_short upstream_full remote merge_ref tracking_sha behind_count
  local comparison="last-fetched" timeout_bin="" fetch_rc
  branch="$(worktree_base_branch)"
  if [ -z "$branch" ]; then
    note "DISPATCH_BASE_TRACKING base_ref=$WORKTREE_BASE_REF status=no-upstream"
    return 0
  fi
  upstream_short="$(git for-each-ref --format='%(upstream:short)' "refs/heads/$branch")"
  if [ -z "$upstream_short" ]; then
    upstream_full="refs/remotes/origin/$branch"
    if git show-ref --verify --quiet "$upstream_full"; then
      upstream_short="origin/$branch"
      remote="origin"
      merge_ref="refs/heads/$branch"
    else
      note "DISPATCH_BASE_TRACKING base_ref=$WORKTREE_BASE_REF branch=$branch status=no-upstream"
      return 0
    fi
  else
    upstream_full="$(git rev-parse --symbolic-full-name "$upstream_short" 2>/dev/null)"
    remote="$(git config --get "branch.$branch.remote" || true)"
    merge_ref="$(git config --get "branch.$branch.merge" || true)"
  fi

  timeout_bin=$(dispatch_timeout_bin) || timeout_bin=""
  if [ -n "$timeout_bin" ] && [ -n "$remote" ] && [ "$remote" != "." ] \
     && [ -n "$merge_ref" ] && [ -n "$upstream_full" ]; then
    "$timeout_bin" 5s git fetch --quiet "$remote" "$merge_ref:$upstream_full" </dev/null
    fetch_rc=$?
    if [ "$fetch_rc" -eq 0 ]; then
      comparison="fetched"
    else
      note "DISPATCH""_BASE_FETCH base_ref=$WORKTREE_BASE_REF tracking_ref=$upstream_short status=failed rc=$fetch_rc; continuing with last-fetched tracking ref"
    fi
  else
    note "DISPATCH""_BASE_FETCH base_ref=$WORKTREE_BASE_REF tracking_ref=$upstream_short status=failed reason=bounded-fetch-unavailable; continuing with last-fetched tracking ref"
  fi
  tracking_sha="$(git rev-parse --verify "${upstream_short}^{commit}" 2>/dev/null)" || {
    note "DISPATCH_BASE_TRACKING base_ref=$WORKTREE_BASE_REF branch=$branch tracking_ref=$upstream_short status=tracking-ref-absent"
    return 0
  }
  behind_count="$(git rev-list --count "$WORKTREE_BASE_SHA..$tracking_sha" 2>/dev/null || printf '0')"
  if [ "$behind_count" -gt 0 ]; then
    note "DISPATCH_BASE_STALE base_ref=$WORKTREE_BASE_REF base_sha=$WORKTREE_BASE_SHORT tracking_ref=$upstream_short tracking_sha=$(git rev-parse --short "$tracking_sha") behind=$behind_count comparison=$comparison"
    if [ "$ALLOW_STALE_BASE" -ne 1 ]; then
      die stale-base "worktree base $WORKTREE_BASE_REF ($WORKTREE_BASE_SHORT) is behind last fetched $upstream_short by $behind_count commit(s) (comparison=$comparison); fetch+rebase, pass --base, or pass --allow-stale-base"
    fi
    return 0
  fi
  note "DISPATCH_BASE_TRACKING base_ref=$WORKTREE_BASE_REF tracking_ref=$upstream_short status=not-behind comparison=$comparison"
}

refuse_if_review_pinned() {
  local dir="$1" status sha="" pinned_at="" label="" line key value now age
  local pin_rc=0
  status="$("$SCRIPT_DIR/review-pin.sh" status "$dir" 2>/dev/null)" || pin_rc=$?
  case "$pin_rc" in
    0) ;;
    3) printf 'DISPATCH=refused: could not determine review pin status for %s; refusing edits\n' "$dir" >&2; _review_reason=review-pin-unknown; return 9 ;;
    *) return 0 ;;
  esac
  while IFS= read -r line || [ -n "$line" ]; do
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
      sha) sha="$value" ;;
      pinned_at) pinned_at="$value" ;;
      label) label="$value" ;;
    esac
  done <<< "$status"
  now="$(date +%s)"
  case "$pinned_at" in
    ''|*[!0-9]*) age="unknown" ;;
    *) age="$((now - pinned_at))s" ;;
  esac
  printf 'DISPATCH=refused: review pin active on %s (sha=%s label=%s age=%s)\n' "$dir" "${sha:-unknown}" "${label:-}" "$age" >&2
  printf 'Clear it with: %s/review-pin.sh release %q\n' "$SCRIPT_DIR" "$dir" >&2
  _review_reason=review-pin
  return 9
}

matches_allowlist() {
  local f="$1"; shift
  for _pat in "$@"; do
    # SC2254: unquoted intentional — we want glob semantics (e.g. "bin/**" matches "bin/foo.sh")
    # shellcheck disable=SC2254
    case "$f" in $_pat) return 0 ;; esac
  done
  return 1
}

WORKTREE=1
WORKTREE_EXPLICIT=0
SETUP=""
SETUP_SET=0
IN_PLACE=0
COMMIT_SUBJECT=""
COMMIT_SUBJECT_SET=0
_marker_handled=0
KEEP_ON_FAIL=0
BASE_REF=""
ALLOW_STALE_BASE=0
NO_VENV=0
allow_paths=()
require_files=()
_args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --pass-env=*|--pass-env-gate=*) set -- "${1%%=*}" "${1#*=}" "${@:2}" ;;
  esac
  case "$1" in
    --worktree) WORKTREE_EXPLICIT=1; shift ;;
    --in-place) IN_PLACE=1; shift ;;
    --commit-subject)
      [ $# -ge 2 ] || die usage "--commit-subject requires text"
      COMMIT_SUBJECT=$2; COMMIT_SUBJECT_SET=1
      [[ "$COMMIT_SUBJECT" = *[![:space:]]* ]] || die usage "--commit-subject must not be blank"
      case "$COMMIT_SUBJECT" in *$'\n'*|*$'\r'*) die usage "--commit-subject must be a single line" ;; esac
      [ "${#COMMIT_SUBJECT}" -le 200 ] || die usage "--commit-subject exceeds 200 characters"
      shift 2 ;;

    --pass-env|--pass-env-gate)
      [ $# -ge 2 ] || die usage "$1 requires a name"
      _pass_scope=agent
      [ "$1" != --pass-env-gate ] || _pass_scope=gate
      worker_env_add_pass "$_pass_scope" "$2" || die usage "invalid environment name"
      shift 2 ;;
    --setup) [ $# -ge 2 ] || die usage "--setup requires a command"; SETUP=$2; SETUP_SET=1; shift 2 ;;
    --base) [ $# -ge 2 ] || die usage "--base requires a ref argument"; BASE_REF="$2"; shift 2 ;;
    --allow-stale-base) ALLOW_STALE_BASE=1; shift ;;
    --keep-on-fail) KEEP_ON_FAIL=1; shift ;;
    --no-venv) NO_VENV=1; shift ;;
    --allow-path) [ $# -ge 2 ] || die usage "--allow-path requires a pattern argument"; allow_paths+=("$2"); shift 2 ;;
    --require-file) [ $# -ge 2 ] || die usage "--require-file requires a path argument"; require_files+=("$2"); shift 2 ;;
    --*) die usage "unknown option: ${1%%=*}" ;;
    *) _args+=("$1"); shift ;;
  esac
done
# Clear repository redirects before any Git operation, including under inherit.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_PREFIX
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null)
_env_init_rc=0
worker_env_init || _env_init_rc=$?
case "$_env_init_rc" in
  0) ;;
  2) die usage "invalid environment options" ;;
  *) die environment "Perl is required for environment scrubbing" ;;
esac

if [ "$IN_PLACE" -eq 1 ]; then
  [ "$WORKTREE_EXPLICIT" -eq 0 ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ] && [ "$SETUP_SET" -eq 0 ] && [ -z "$BASE_REF" ] && [ "$ALLOW_STALE_BASE" -eq 0 ] || die usage "--in-place conflicts with worktree options"
  WORKTREE=0
fi
[ "$COMMIT_SUBJECT_SET" -eq 0 ] || [ "$WORKTREE" -eq 0 ] || die usage "--commit-subject requires in-place mode"
[ "$KEEP_ON_FAIL" -eq 0 ] || [ "$WORKTREE" -eq 0 ] || die usage "--keep-on-fail requires --in-place"
[ "${#_args[@]}" -le 4 ] || die usage "too many positional arguments"
set -- ${_args[@]+"${_args[@]}"}

agent="${1:-}"; workdir="${2:-}"; prompt_file="${3:-}"
build_cmd="${4:-}"
duration_seconds() {
  printf '%s\n' "$1" | awk '{ n=$0; unit=substr(n,length(n)); factor=1; if (unit ~ /[smhd]/) { n=substr(n,1,length(n)-1); if(unit=="m") factor=60; if(unit=="h") factor=3600; if(unit=="d") factor=86400 }; n*=factor; rounded=int(n+0.000001); if(n-rounded>0.000001) rounded++; if(n>0 && rounded<1) rounded=1; printf "%d\n",rounded }'
}
GATE_TIMEOUT="${CODING_DISPATCH_GATE_TIMEOUT:-30m}"
[[ "$GATE_TIMEOUT" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$ ]] || die usage "invalid CODING_DISPATCH_GATE_TIMEOUT: $GATE_TIMEOUT"
_gate_limit=$(duration_seconds "$GATE_TIMEOUT")
TIMEOUT="${CODING_DISPATCH_TIMEOUT:-15m}"
[[ "$TIMEOUT" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$ ]] || die usage "invalid CODING_DISPATCH_TIMEOUT: $TIMEOUT"

SETUP_TIMEOUT="${CODING_DISPATCH_SETUP_TIMEOUT:-10m}"
[[ "$SETUP_TIMEOUT" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$ ]] || die usage "invalid CODING_DISPATCH_SETUP_TIMEOUT: $SETUP_TIMEOUT"
command -v jq >/dev/null 2>&1 || die environment "jq is required"
[ -n "$agent" ] && [ -n "$workdir" ] && [ -n "$prompt_file" ] || die usage "usage: coding-dispatch.sh [--in-place|--worktree] [--commit-subject <text>] [--pass-env NAME|--pass-env=NAME] [--pass-env-gate NAME|--pass-env-gate=NAME] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--keep-on-fail] [--no-venv] [--allow-path <glob>] [--require-file <path>] <codex|agy> <workdir> <prompt-file> [build-cmd]; --in-place workers commit on the caller's current branch; repository hooks run on unchecked work, including a post-commit hook that pushes"
case "$agent" in codex|agy) ;; *) die usage "unknown agent '$agent' (use: codex|agy)";; esac
[ "$WORKTREE" -eq 1 ] || [ -z "$BASE_REF" ] || die usage "--base requires --worktree"
[ "$WORKTREE" -eq 1 ] || [ "$ALLOW_STALE_BASE" -eq 0 ] || die usage "--allow-stale-base requires --worktree"

# Dispatch preamble: the five clauses in docs/dispatch-preamble.md are
# CONCATENATED into every brief (see the assembly below), not cited from it.
# They used to be a rule each assembling path was expected to reference, which
# is how two correct rules ended up unreachable — a citation register is not
# joined by the next path that assembles a brief. This is the primary assembly
# site in the system.
#
# Resolved and validated HERE, before anything with a side effect: a broken
# install must refuse before it creates a worktree and a branch it will then
# abandon. A missing or empty block is a hard failure, never a silently shorter
# brief — that is the exact defect this replaces, since the dispatch would look
# successful while the agent was never told not to delete files it did not
# create.
_preamble_file="${CODING_DISPATCH_PREAMBLE:-$SCRIPT_DIR/../docs/dispatch-preamble.md}"
[ -r "$_preamble_file" ] || die environment "dispatch preamble not found at $_preamble_file — refusing to send a brief without it"
_preamble="$(sed -n '/<!-- PREAMBLE:START -->/,/<!-- PREAMBLE:END -->/p' "$_preamble_file" | sed '1d;$d')"
[ -n "$_preamble" ] || die environment "the dispatch preamble block in $_preamble_file is empty or its markers moved"

if [ -z "${CODING_DISPATCH_TIMEOUT:-}" ]; then
  if [ "$agent" = "agy" ]; then TIMEOUT="25m"; else TIMEOUT="15m"; fi
fi

# #128a: a --build-cmd matching a known slow-gate shape commonly outruns the default internal
# timeout (observed: `make test` ~14m alone blew the 15m default and surfaced as two rc=124
# rounds, reported only as a generic empty-diff fail). Warn loudly whenever the timeout is
# STILL the default — an explicit CODING_DISPATCH_TIMEOUT means the caller already accounted
# for it, so stay quiet.
_is_slow_gate_cmd() {
  case "$1" in
    *"make test"*|*"make check"*) return 0 ;;
  esac
  case "$1" in
    *"go test ./..."*) case "$1" in *-run*) return 1 ;; esac; return 0 ;;
  esac
  case "$1" in
    *pytest*) case "$1" in *::*) return 1 ;; esac; return 0 ;;
  esac
  return 1
}
if [ -n "$build_cmd" ] && [ -z "${CODING_DISPATCH_TIMEOUT:-}" ] && _is_slow_gate_cmd "$build_cmd"; then
  note "⚠ WARNING: --build-cmd '$build_cmd' matches a slow-gate heuristic and CODING_DISPATCH_TIMEOUT is still the default ($TIMEOUT) — this shape commonly exceeds the default cap (#128a); raise CODING_DISPATCH_TIMEOUT if the dispatch times out."
fi

[ -d "$workdir" ] || die environment "workdir not found: $workdir"
[ -f "$prompt_file" ] || die environment "prompt file not found: $prompt_file"

cd "$workdir" || die environment "cd failed: $workdir"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die environment "$workdir is not a git repo (the snapshot/revert net requires git)"
refuse_if_review_pinned "$workdir" || finish refused "${_review_reason:-review-pin}"

# Check if build command is weaker than the repository's own canonical gate (issues 155, 169)
if [ -n "$build_cmd" ]; then
  _found_targets=""
  _makefile=""
  for _m in Makefile makefile GNUmakefile; do
    if [ -f "$workdir/$_m" ]; then
      _makefile="$workdir/$_m"
      break
    fi
  done
  if [ -n "$_makefile" ]; then
    # Target-line shapes handled: `lint:`, `lint : deps` (space before the colon),
    # `pr-ready lint check:` (several targets on one line), `lint: $(DEPS)`,
    # `lint: # comment`, `test::` (double-colon rule). Deliberately NOT matched:
    # `LINT := ruff` and `LINT:= ruff` (the `[^=]` after the colon is what rejects
    # them — a naive target regex reads a variable assignment as a target), and
    # `.PHONY:` / `%.o:` (the first character class excludes `.` and `%`).
    _targets=$(sed -n -E 's/^([A-Za-z0-9_-][A-Za-z0-9_.-]*([[:space:]]+[A-Za-z0-9_.-]+)*)[[:space:]]*:([^=].*)?$/\1/p' "$_makefile" 2>/dev/null | tr -s '[:space:]' '\n')
    _makefile_targets=""
    for _t in pr-ready check ci gate lint test; do
      if grep -x "$_t" <<< "$_targets" >/dev/null; then
        _makefile_targets="${_makefile_targets:+$_makefile_targets }$_t"
      fi
    done
    if [ -n "$_makefile_targets" ]; then
      _invoked=0
      for _t in $_makefile_targets; do
        if grep -E "(^|[^A-Za-z0-9_.-])make([^A-Za-z0-9_.-]+|[^A-Za-z0-9_.-].*[^A-Za-z0-9_.-])$_t([^A-Za-z0-9_.-]|$)" <<< "$build_cmd" >/dev/null; then
          _invoked=1
          break
        fi
      done
      if [ "$_invoked" -eq 0 ]; then
        _found_targets="${_found_targets:+$_found_targets }$_makefile_targets"
      fi
    fi
  fi

  _runner=""
  for _r in bin/run-tests.sh run-tests.sh scripts/test.sh; do
    if [ -f "$workdir/$_r" ]; then
      _runner="$_r"
      break
    fi
  done
  _partial_runner=
  _partial_advisory=
  if [ -n "$_runner" ]; then
    _runner_base="$(basename "$_runner")"
    case "$build_cmd" in
      *"$_runner_base"*) ;;
      *) _found_targets="${_found_targets:+$_found_targets }$_runner" ;;
    esac
  fi
  # Inspect each simple command independently: flags on a later command or
  # pipeline destination do not select suites in the runner.
  while IFS= read -r _simple; do
    printf '%s\n' "$_simple" | tr -d "\"'" | grep -E '(^|[[:space:]])--(only|changed|shard)([=[:space:]]|$)' >/dev/null || continue
    _command_runner=
    # Tokenize without glob expansion or evaluating the caller's shell code.
    while IFS= read -r _token; do
      # Attached shell punctuation is not part of the runner path.
      _token=${_token%;}
      case "$_token" in
        */run-tests.sh|run-tests.sh|scripts/test.sh|./scripts/test.sh)
          if [ -f "$workdir/$_token" ]; then
            _command_runner=$_token
            if grep -qFx '# agent-dispatch-run-tests: partial runs exit 4' "$workdir/$_token"; then
              _partial_runner=$_token
            fi
          fi ;;
      esac
    done < <(printf '%s\n' "$_simple" | tr '[:space:]' '\n')
    [ -z "$_command_runner" ] || _partial_advisory=$_command_runner
  # Drop only unquoted shell comments; keep literal and escaped hash signs.
  done < <(printf '%s\n' "$build_cmd" | awk '
    { quote = ""; escaped = 0
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (escaped) { escaped = 0; continue }
        if (c == "\\" && quote != sprintf("%c", 39)) { escaped = 1; continue }
        if (quote != "") { if (c == quote) quote = ""; continue }
        if (c == "\"" || c == sprintf("%c", 39)) { quote = c; continue }
        if (c == "#" && (i == 1 || substr($0, i - 1, 1) ~ /[[:space:]]/)) {
          $0 = substr($0, 1, i - 1); break
        }
      }
      print
    }' | sed -E 's/&&|\|\||;|(^|[^|])\|([^|]|$)/\1\
\2/g')

  if [ -n "$_partial_runner" ]; then
    die partial-gate "--build-cmd runs a partial gate (this runner's --only/--changed/--shard do not constitute the full gate); use the full runner as the build gate"
  fi
  emit_gate_advisories() {
    if [ -n "$_partial_advisory" ]; then
      note "gate-target advisory: --build-cmd '$build_cmd' may run a partial gate via $_partial_advisory"
    fi
    if [ -n "$_found_targets" ]; then
      note "Advisory: --build-cmd '$build_cmd' skips gate-target(s): $_found_targets"
    fi
  }
  if [ -n "$_found_targets$_partial_advisory" ]; then
    # Marker dedupes to one advisory per (workdir, build-cmd) per TTL. If the
    # workdir has no resolvable git dir we cannot dedupe — warn anyway. The
    # advisory's whole purpose is visibility, so every failure path here
    # errs toward emitting, never toward silence.
    _git_dir="$(git -C "$workdir" rev-parse --absolute-git-dir 2>/dev/null)"
    if [ -z "$_git_dir" ]; then
      emit_gate_advisories
    else
      _advisory_marker="$_git_dir/gate-advisory"
      _should_warn=1
      _now="$(date +%s)"
      _cmd_hash=$(printf '%s' "$build_cmd" | md5_hex)
      if [ -f "$_advisory_marker" ]; then
        _stored_hash=""
        _stored_ts=""
        while IFS= read -r _line || [ -n "$_line" ]; do
          _key="${_line%%=*}"
          _value="${_line#*=}"
          case "$_key" in
            cmd_hash) _stored_hash="$_value" ;;
            timestamp) _stored_ts="$_value" ;;
          esac
        done < "$_advisory_marker"
        # A non-numeric TTL or a corrupt/truncated marker (cmd_hash present,
        # timestamp missing) must not crash the dispatch or silently
        # suppress — both fall through with _should_warn still 1.
        if [ -n "$_cmd_hash" ] && [ "$_stored_hash" = "$_cmd_hash" ]; then
          DISPATCH_GATE_ADVISORY_TTL_SECS="${DISPATCH_GATE_ADVISORY_TTL_SECS:-3600}"
          case "$DISPATCH_GATE_ADVISORY_TTL_SECS:$_stored_ts" in
            *[!0-9:]*|:*|*:) ;;
            *)
              _age=$((_now - _stored_ts))
              if [ "$_age" -ge 0 ] && [ "$_age" -lt "$DISPATCH_GATE_ADVISORY_TTL_SECS" ]; then
                _should_warn=0
              fi
              ;;
          esac
        fi
      fi
      if [ "$_should_warn" -eq 1 ]; then
        printf 'cmd_hash=%s\ntimestamp=%s\n' "$_cmd_hash" "$_now" > "$_advisory_marker" 2>/dev/null || true
        emit_gate_advisories
      fi
    fi
  fi
fi

PARENT_ROOT="$(git rev-parse --show-toplevel)" || die environment "cannot resolve parent repo root"
PARENT_WORKDIR=$PWD
WORKDIR_PREFIX=$(git rev-parse --show-prefix) || die environment "cannot resolve workdir prefix"
_scan_slug=""
[ "$WORKTREE" -eq 0 ] || _scan_slug=${CODING_DISPATCH_WORKTREE:-}
snapshot_scan "$PARENT_ROOT" "$_scan_slug" || die internal "snapshot scan failed: ${SNAPSHOT_SCAN_CONTEXT:-unknown record}"
[ "$SNAPSHOT_BLOCKED" = 0 ] || die snapshot-stranded "snapshot-stranded: recover the worktree before reuse"

if [ "$WORKTREE" -eq 1 ]; then
  # Isolated-worktree mode: the parent may be DIRTY (a concurrent session's uncommitted
  # work) and must survive untouched. Resolve the worktree path the SAME way the caller
  # (coding-build-phase.sh) does — physical (pwd -P) off the repo toplevel — or a symlinked
  # repo path diverges and strands the work (B2).
  SLUG="${CODING_DISPATCH_WORKTREE:-cd-$(date +%Y%m%d%H%M%S)-$$}"
  snapshot_layout "$PARENT_ROOT" "$SLUG" || die internal "cannot resolve worktree layout"
  WT_DIR=$SNAPSHOT_PATH
  git worktree prune
  CREATED_HERE=0
  ADD_SUCCEEDED=0
  _worktree_list=$(git worktree list --porcelain)
  if grep -Fxq -- "worktree $WT_DIR" <<< "$_worktree_list"; then
    # Reuse (a prior task this phase). Fixed-string match (B1).
    pending_rescues=$(git -C "$PARENT_ROOT" for-each-ref --format='%(refname)' "refs/coding-dispatch/rescue/$SLUG/") || die internal "cannot list rescue refs"
    if [ -n "$pending_rescues" ]; then
      rescue_list=
      current_ref=$(git -C "$WT_DIR" symbolic-ref -q HEAD) || current_ref=detached
      if [ "$current_ref" != "refs/heads/$SLUG" ]; then
        printf 'recover with: git -C %q switch %q\n' "$WT_DIR" "$SLUG" >&2
      fi
      while IFS= read -r rescue; do
        rescue_list="${rescue_list:+$rescue_list }$rescue"
        case "$rescue" in
          */history) printf 'recover with: git -C %q reset --keep %q\n' "$WT_DIR" "$rescue" >&2 ;;
          */branch)
            ancestry_rc=0
            git -C "$WT_DIR" merge-base --is-ancestor "$rescue" "refs/heads/$SLUG" || ancestry_rc=$?
            case "$ancestry_rc" in
              0)
                printf 'inspect with: git -C %q log -1 %q\n' "$WT_DIR" "$rescue" >&2
                note "$rescue is already contained in refs/heads/$SLUG; nothing is missing"
                continue ;;
              1) ;;
              *) die internal "cannot check rescue ancestry for $rescue" ;;
            esac
            ancestry_rc=0
            git -C "$WT_DIR" merge-base --is-ancestor "refs/heads/$SLUG" "$rescue" || ancestry_rc=$?
            case "$ancestry_rc" in
              0) printf 'recover with: git -C %q merge --ff-only %q\n' "$WT_DIR" "$rescue" >&2 ;;
              1) printf 'recover with: git -C %q cherry-pick %q\n' "$WT_DIR" "refs/heads/$SLUG..$rescue" >&2 ;;
              *) die internal "cannot check rescue ancestry for $rescue" ;;
            esac ;;
          *)
            printf 'inspect with: git -C %q log -1 %q\n' "$WT_DIR" "$rescue" >&2
            note "$rescue is of unknown kind; inspect it before recovery" ;;
        esac
      done <<< "$pending_rescues"
      die worktree-failed "pending rescue ref(s): $rescue_list; recover the saved work with the printed command, then delete each ref with git update-ref -d <ref>"
    fi
    cd "$WT_DIR" || die internal "cannot enter reused worktree $WT_DIR"
    reuse_head=$(git symbolic-ref -q HEAD) || reuse_head=$(git rev-parse HEAD)
    [ "$reuse_head" = "refs/heads/$SLUG" ] || die worktree-failed "reused worktree $WT_DIR has HEAD $reuse_head; expected refs/heads/$SLUG"
    reuse_dir=$(git rev-parse --absolute-git-dir) || die internal "cannot resolve reused worktree git directory"
    if [ -f "$reuse_dir/locked" ]; then
      reuse_lock=$(cat "$reuse_dir/locked") || die internal "cannot read worktree lock"
      die worktree-failed "reused worktree $WT_DIR was already locked (reason: '$reuse_lock'); unlock it after checking no dispatch is running in it"
    fi
    [ -z "$(dispatch_status)" ] || die worktree-dirty "reused worktree $WT_DIR is dirty (salvaged failure?) — inspect/clean before reuse"
    STATE_DIR="$(git rev-parse --absolute-git-dir)/coding-dispatch"
    if [ -n "$BASE_REF" ]; then
      requested_base=$(git -C "$PARENT_ROOT" rev-parse --verify "${BASE_REF}^{commit}" 2>/dev/null) || die usage "invalid --base ref: $BASE_REF"
      [ -f "$STATE_DIR/base" ] || die usage "reused worktree has no recorded creation base; omit --base when resuming"
      recorded_base=$(cat "$STATE_DIR/base") || die internal "cannot read recorded creation base"
      [ "$requested_base" = "$recorded_base" ] || die usage "--base differs from recorded creation base $recorded_base; omit --base when resuming"
    fi
    [ ! -f "$STATE_DIR/setup" ] || [ -f "$STATE_DIR/setup-done" ] || die needs-setup "worktree setup did not complete; remove the worktree and branch, or finish setup and create $STATE_DIR/setup-done"
    [ "$SETUP_SET" -eq 0 ] || note "--setup skipped for reused worktree $WT_DIR"
    WORKTREE_BASE_REF="reused-worktree"
    WORKTREE_BASE_SHA="$(git rev-parse HEAD)" || die internal "cannot resolve reused worktree HEAD"
    WORKTREE_BASE_SHORT="$(git rev-parse --short "$WORKTREE_BASE_SHA")" || die internal "cannot shorten reused worktree HEAD"
    note "DISPATCH_BASE base_ref=$WORKTREE_BASE_REF base_sha=$WORKTREE_BASE_SHORT"
  elif [ -e "$WT_DIR" ] || git show-ref --verify --quiet "refs/heads/$SLUG"; then
    printf -v reattach 'git -C %q worktree add %q %q' "$PARENT_ROOT" "$WT_DIR" "$SLUG"
    die branch-exists "worktree path or branch '$SLUG' exists; re-attach with: $reattach"
  else
    if [ "$SETUP_SET" -eq 0 ]; then
      for dependency_dir in "$PARENT_WORKDIR" "$PARENT_ROOT"; do
        for dependency in .venv node_modules; do
          if [ "$dependency" = .venv ] && { [ "$NO_VENV" -eq 1 ] || [ -n "${DISPATCH_NO_VENV:-}" ]; }; then continue; fi
          if [ -e "$dependency_dir/$dependency" ] && git -C "$dependency_dir" check-ignore -q -- "$dependency"; then
            die needs-setup "ignored $dependency_dir/$dependency requires --setup \"<cmd>\"; use --setup true to opt out"
          fi
        done
      done
    fi
    mkdir -p "$(dirname "$WT_DIR")"
    resolve_worktree_base
    check_worktree_base_freshness
    child=""
    # shellcheck disable=SC2329 # invoked by the early signal trap
    cleanup_early_worktree() {
      trap '' HUP INT TERM
      cd "$PARENT_ROOT" || { _compat="DISPATCH=fail: interrupted (signal) — cannot enter parent; worktree left at $WT_DIR"; _compat_stream=err; finish interrupted signal; }
      local early_status early_list branch_count
      early_list=$(git worktree list --porcelain)
      if [ "$_fresh_slug" -eq 1 ] && grep -Fxq "worktree $WT_DIR" <<< "$early_list" && early_status=$(git -C "$WT_DIR" status --porcelain --untracked-files=all -- :/) && [ -z "$early_status" ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ]; then
        if remove_empty_worktree; then _worktree_cleanup="removed empty worktree $WT_DIR${_worktree_cleanup#worktree cleaned}"; fi
      else
        if grep -Fxq "worktree $WT_DIR" <<< "$early_list"; then
          branch_count=$(git rev-list --count "$WORKTREE_BASE_SHA..refs/heads/$SLUG" 2>/dev/null) || branch_count=unknown
          _worktree_cleanup="worktree kept at $WT_DIR; branch $SLUG kept ($branch_count commits); save its work before removing it"
        else
          _worktree_cleanup="no worktree was registered"
          branch_count=$(git rev-list --count "$WORKTREE_BASE_SHA..refs/heads/$SLUG" 2>/dev/null) || branch_count=unknown
          if [ "$_fresh_slug" -eq 1 ] && [ "$branch_count" = 0 ]; then
            git branch -D "$SLUG" >/dev/null 2>&1 || true
          fi
          if git show-ref --verify --quiet "refs/heads/$SLUG"; then
            printf -v _worktree_cleanup "%s; branch %s kept ($branch_count commits); delete with: git -C %q branch -d %q" "$_worktree_cleanup" "$SLUG" "$PARENT_ROOT" "$SLUG"
          fi
        fi
      fi
      _compat_stream=err; _compat="DISPATCH=fail: interrupted (signal) — $_worktree_cleanup"
      finish interrupted signal
    }
    if [ -e "$WT_DIR" ] || git show-ref --verify --quiet "refs/heads/$SLUG"; then
      printf -v reattach 'git -C %q worktree add %q %q' "$PARENT_ROOT" "$WT_DIR" "$SLUG"
      die branch-exists "worktree path or branch '$SLUG' exists; re-attach with: $reattach"
    fi
    _fresh_slug=1
    trap cleanup_early_worktree HUP INT TERM
    CREATED_HERE=1
    # Use scrub_run's prefix directly: redirect only the child, not signal-trap
    # output, and preserve the dispatcher's parent relationship to Git/hooks.
    worker_env_prefix gate || die guard-failed "worktree environment prefix failed"
    ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} git worktree add -b "$SLUG" "$WT_DIR" "$WORKTREE_BASE_SHA" >&2 || die worktree-failed "git worktree add failed"
    ADD_SUCCEEDED=1
    cd "$WT_DIR" || die worktree-failed "cannot enter new worktree $WT_DIR"
    STATE_DIR="$(git rev-parse --absolute-git-dir)/coding-dispatch"
    mkdir -p "$STATE_DIR" || die worktree-failed "cannot create worktree state"
    printf '%s\n' "$WORKTREE_BASE_SHA" > "$STATE_DIR/base"
    [ "$SETUP_SET" -eq 0 ] || : > "$STATE_DIR/setup"
  fi
  target="$WT_DIR/${WORKDIR_PREFIX%/}"
  if [ ! -d "$target" ]; then
    if [ "$CREATED_HERE" -eq 1 ]; then cd "$PARENT_ROOT" && { remove_empty_worktree || true; }; fi
    die worktree-failed "workdir target missing: $target"
  fi
  cd "$target" || die worktree-failed "cannot enter target $target"
  _shared_common=$(git rev-parse --path-format=absolute --git-common-dir) || die guard-failed 'cannot locate shared config'
  _shared_gitdir=$(git rev-parse --absolute-git-dir) || die guard-failed 'cannot locate worktree config'
  if [ "$CREATED_HERE" -eq 1 ] && [ "$SETUP_SET" -eq 1 ]; then
    setup_timer=$(dispatch_timeout_bin || true)
    worker_env_prefix gate || die guard-failed "environment prefix failed"
    setup_rc=0
    if [ -n "$setup_timer" ]; then
      "$setup_timer" -k 30s "$SETUP_TIMEOUT" ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} bash -c "$SETUP" >&2 || setup_rc=$?
    else
      ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} bash -c "$SETUP" >&2 || setup_rc=$?
    fi
    if [ "$setup_rc" -ne 0 ] && [ "$WORKER_ENV_MODE" = allowlist ]; then
      note "▶ the setup ran with an allowlisted environment; a setup that needs a variable gets it with --pass-env-gate NAME"
    fi
    setup_problem=""
    case "$setup_rc" in
      0) ;;
      124|137)
        if [ -n "$setup_timer" ]; then setup_problem="setup timed out after $SETUP_TIMEOUT (rc=$setup_rc)"
        else setup_problem="setup command exited nonzero (rc=$setup_rc)"; fi ;;
      *) setup_problem="setup command exited nonzero (rc=$setup_rc)" ;;
    esac
    repo_state_dispatch_files_safe "$_shared_common" "$_shared_gitdir" || shared_config_guard_failed
    setup_status=$(dispatch_status) || setup_problem="git status failed"
    [ -z "$setup_status" ] || setup_problem="setup left changed paths: $setup_status"
    for dependency_dir in "$target" "$WT_DIR"; do
      for dependency in .venv node_modules; do
        if [ -d "$dependency_dir/$dependency" ]; then
          physical_dependency=$(cd "$dependency_dir/$dependency" && pwd -P) || physical_dependency="unresolved"
          case "$physical_dependency" in "$WT_DIR"/*) ;; *) setup_problem="dependency outside worktree: $dependency_dir/$dependency -> $physical_dependency" ;; esac
        fi
      done
    done
    if [ -n "$setup_problem" ]; then
      cd "$PARENT_ROOT" && { remove_empty_worktree || true; }
      die setup-failed "$setup_problem; $_worktree_cleanup"
    fi
    : > "$STATE_DIR/setup-done"
  fi
  repo_state_dispatch_files_safe "$_shared_common" "$_shared_gitdir" || shared_config_guard_failed
  BASE="$(git rev-parse HEAD)" || shared_config_guard_failed

else
  # In-place mode: require a clean tree — the revert net hard-resets to HEAD, which would
  # also nuke pre-existing uncommitted work. Plan execution commits per task, so this holds.
  if [ -n "$(dispatch_status)" ]; then
    die worktree-dirty "working tree not clean — commit or stash before dispatch (the revert net hard-resets to HEAD), or use --worktree"
  fi
  BASE="$(git rev-parse HEAD)"
  _shared_common=$(git rev-parse --path-format=absolute --git-common-dir) || die guard-failed 'cannot locate shared config'
  _shared_gitdir=$(git rev-parse --absolute-git-dir) || die guard-failed 'cannot locate worktree config'
fi
if git cat-file -e "$BASE:./_coding-result.json" 2>/dev/null; then
  if [ "$WORKTREE" -eq 1 ] && [ "$CREATED_HERE" -eq 1 ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ]; then
    cd "$PARENT_ROOT" && { remove_empty_worktree || true; }
  fi
  die marker-tracked "the completion marker _coding-result.json is tracked in the repository — untrack it (git rm --cached _coding-result.json) and add it to .gitignore"
fi
rm -f _coding-result.json
unset REPO_STATE_SALT
# shellcheck disable=SC2034 # Used by the sourced config redactor.
REPO_STATE_SALT=$("$DISPATCH_PERL" -e 'open my $r, "<", "/dev/urandom" or die; read($r, my $s, 16) == 16 or die; print unpack("H*", $s)') || shared_config_guard_failed
_shared_bad=0 _shared_unreadable=0 _shared_saved=0 _shared_phase=worker
if ! repo_state_dispatch_record "$PWD" "$_shared_common" "$_shared_gitdir" "${WT_DIR:-$PARENT_ROOT}"; then
  shared_config_guard_failed
fi
_shared_initial=$REPO_STATE_DISPATCH_OUT
_shared_before=$_shared_initial

# The preamble was read and validated during argument checking, above. Only the
# {{DIRTY_PATHS}} substitution happens here, because it must be read from the
# TARGET tree — a brief dispatched into a worktree must name that worktree's
# files, not the caller's. We are already inside it.
_dirty="$(git status --porcelain --untracked-files=all -- :/ 2>/dev/null | sed 's/^...//' | sed 's/^/`/; s/$/`/' | paste -sd ' ' -)"
[ -n "$_dirty" ] || _dirty='none'
_preamble="${_preamble//\{\{DIRTY_PATHS\}\}/$_dirty}"
case "$_preamble" in
  *'{{DIRTY_PATHS}}'*) die environment "the dispatch preamble still carries an unsubstituted {{DIRTY_PATHS}} token" ;;
esac

# Builder disclosure injection: every coding-dispatch brief carries the
# author-wrote-both declaration. The scope block remains conditional.
_injected_prompt="$(mktemp -t coding-dispatch-brief.XXXXXX)"
{
  echo "## Ground rules for every dispatched agent (REQUIRED)"
  printf '%s\n' "$_preamble"
  echo ""
  echo "## Builder self-declaration (REQUIRED)"
  echo "If you authored both the fix and the tests that verify it, say so explicitly and name the mutation that should catch a regression in the changed code."
  echo "If you shipped no new tests, say so explicitly."
  echo ""
  if [ ${#allow_paths[@]} -gt 0 ]; then
    echo "## Scope constraint (REQUIRED)"
    echo "ONLY touch files matching these patterns (relative to repo root):"
    for _p in "${allow_paths[@]}"; do echo "  - $_p"; done
    echo "Do NOT create, edit, or delete any file outside these patterns, even if it seems helpful."
    echo ""
  fi
  cat "$prompt_file"
  printf '\n## Completion (REQUIRED — this overrides any earlier instruction about committing or the completion marker)\n'
  printf 'Write the completion marker only if the task succeeded, and as the very last step: create %s/_coding-result.json containing exactly {"status":"complete"}. If the task did not succeed, do not write it.\n' "$(pwd -P)"
  if [ "$WORKTREE" -eq 1 ]; then
    echo 'Leave your changes uncommitted: do not run git commit.'
  else
    _subject=""
    [ "$COMMIT_SUBJECT_SET" -eq 0 ] || _subject=" with the commit subject: $COMMIT_SUBJECT"
    printf 'Commit your work before writing the marker%s. Never stage or commit the marker itself.\n' "$_subject"
  fi
} > "$_injected_prompt"
_effective_prompt="$_injected_prompt"

if command -v shasum >/dev/null 2>&1; then
  _brief_hash="$(shasum -a 256 "$prompt_file" 2>/dev/null | cut -c1-12)"
else
  _brief_hash="$(cksum "$prompt_file" 2>/dev/null | awk '{print $1}' | cut -c1-12)"
fi
note "▶ brief fingerprint: $_brief_hash ($(wc -c < "$prompt_file" | tr -d ' ')B); first line: $(head -1 "$prompt_file")"

TIMEOUT_BIN="$(dispatch_timeout_bin || true)"
target="$PWD"   # the worktree in --worktree mode, else == $workdir (we cd'd there above)
# Child-environment hook: CODING_DISPATCH_CHILD_ENV is a whitespace-separated list of
# KEY=VALUE pairs exported into the dispatched agent and gate environments. Use it when the target
# repo's own tooling needs a variable pinned for the duration of a dispatch — the motivating
# case was a repo whose test runner appends to a shared results ledger, which an ad-hoc
# dispatch must not write to (an earlier incident polluted that ledger twice, and the rows
# had to be removed by hand). Repo-specific knowledge belongs to the caller, so the caller
# names the variables; the dispatcher only forwards them.
if [ -n "${CODING_DISPATCH_CHILD_ENV:-}" ]; then
  # Split with `read -ra`, NOT `for _kv in $VAR`. An unquoted expansion in a for-list is
  # subject to PATHNAME EXPANSION, so the caller's value is rewritten by whatever happens to
  # be in the workdir: with a file named `MSG=hi` present, `MSG=h?` silently becomes `MSG=hi`,
  # and a stray `*` fans out into one bogus entry per file. `read -ra` splits on IFS only.
  # `-d ''` (read to NUL, which a here-string has none of, hence `|| true`) means a value
  # spanning newlines is still split in full rather than truncated at the first line.
  _child_env_pairs=()
  read -ra _child_env_pairs -d '' <<< "$CODING_DISPATCH_CHILD_ENV" || true
  _child_env_last_key=""
  _child_env_position=0
  for _kv in ${_child_env_pairs[@]+"${_child_env_pairs[@]}"}; do
    _child_env_position=$((_child_env_position + 1))
    _k="${_kv%%=*}"
    case "$_kv" in
      *=*) ;;
      *)
        # A bare word right after a well-formed pair is almost always a value with a space in
        # it (`MSG=hello world`), which the whitespace-separated format cannot carry. Say that,
        # and name the KEY whose value was cut — "ignoring 'world'" alone hides the real damage.
        if [ -n "$_child_env_last_key" ]; then
          note "⚠ CODING_DISPATCH_CHILD_ENV: entry $_child_env_position ignored (expected KEY=VALUE) — values cannot contain whitespace, so $_child_env_last_key was set to the text before the space and the rest was dropped"
        else
          note "⚠ CODING_DISPATCH_CHILD_ENV: entry $_child_env_position ignored (expected KEY=VALUE)"
        fi
        continue ;;
    esac
    case "$_k" in
      ''|*[!A-Za-z0-9_]*|[0-9]*)
        note "⚠ CODING_DISPATCH_CHILD_ENV: entry $_child_env_position has an invalid variable name"; _child_env_last_key=""; continue ;;
    esac
    export "${_k}=${_kv#*=}"
    worker_env_add_keep agent "$_k"
    worker_env_add_keep gate "$_k"
    _child_env_last_key="$_k"
    note "▶ child env: $_k set from CODING_DISPATCH_CHILD_ENV"
  done
fi
agy_model="${AGY_MODEL:-$AGY_MODEL_CODING_DEFAULT}"
if [ "$agent" = "agy" ]; then
  note "agy model: $agy_model"
  case "$agy_model" in
    *[Pp][Rr][Oo]*|*[Aa][Rr][Gg][Oo][Nn]*) note "⚠ a deep/slow agy model (Pro/Argon) often exceeds the default watchdog — raise CODING_DISPATCH_TIMEOUT if it times out" ;;
  esac
fi
note "▶ dispatching to $agent in $target (timeout $TIMEOUT, base ${BASE:0:12})…"


revert() { git reset --hard HEAD >/dev/null 2>&1 && git clean -fd -- :/ >/dev/null 2>&1; }

# Capture against BASE in a private scratch directory, never in shell text or the tree.
# Pin diff formatting, prefixes, context and submodule output; preserve binary bytes.
# Verify applicability against BASE in a second index before reverting or removing work.
# Worktree patches live in the common git directory so removal cannot delete them.
report_fail() {
  local label="$1" stream="${2:-out}" from_signal="${3:-0}" patch_nonempty=0 write_dir patch_path
  [ -z "$_capture_tmp" ] || rm -rf "$_capture_tmp"
  _capture_tmp=""
  label=${label%$'\n'}
  _failure_label=$label
  # Stage the full working tree in a private index; preserve the real index.
  local _fail_git_dir _fail_top
  # The scratch completion marker is a dispatch artifact, not the agent's deliverable: remove it
  # before the snapshot so it never reaches the patch, and never survives into a salvaged tree
  # for a caller's `git add -A` to commit.
  if [ "${_marker_handled:-0}" -ne 1 ] && ! git cat-file -e HEAD:./_coding-result.json 2>/dev/null; then
    rm -rf _coding-result.json
  fi
  _fail_git_dir="$(git rev-parse --absolute-git-dir 2>/dev/null)"
  [ -n "$_fail_git_dir" ] || _fail_git_dir="$PWD/.git"
  local capture_ok=1 capture_step="" capture_error="" saved_patch="$_failure_patch_path"
  if [ -n "$saved_patch" ]; then
    patch_nonempty=1
  else
    capture_step=verify
    _fail_top=$(git rev-parse --show-toplevel 2>/dev/null) || capture_ok=0
    if [ "$capture_ok" -eq 0 ]; then capture_error="cannot resolve repository top level"; fi
    [ "$capture_ok" -eq 0 ] || capture_step=mktemp
    _capture_tmp=$(mktemp -d "${TMPDIR:-/tmp}/coding-dispatch-capture.XXXXXX" 2>/dev/null) || capture_ok=0
    [ -n "$_capture_tmp" ] || capture_ok=0
    if [ "$capture_ok" -eq 1 ]; then
      if [ -f "$_fail_git_dir/index" ]; then
        capture_step="index copy"
        cp -p "$_fail_git_dir/index" "$_capture_tmp/index" 2>"$_capture_tmp/err" || capture_ok=0
      fi
      if [ "$capture_ok" -eq 1 ]; then
        capture_step=add
        if [ "$WORKTREE" = 1 ] && { [ "$_reached_pending" = build-unverified/head-moved ] || [ "$_reached_pending" = build-unverified/restore-failed ]; }; then
          local patch_head=${SNAPSHOT_SHA:-none}
          [ "$patch_head" != none ] || patch_head=$_head_after_worker
          GIT_INDEX_FILE="$_capture_tmp/index" git -c core.hooksPath=/dev/null read-tree "$patch_head" 2>"$_capture_tmp/err" || capture_ok=0
        else
          GIT_INDEX_FILE="$_capture_tmp/index" git add -A -- :/ > /dev/null 2>"$_capture_tmp/err" || capture_ok=0
        fi
      fi
      if [ "$capture_ok" -eq 1 ]; then
        capture_step="diff"
        GIT_INDEX_FILE="$_capture_tmp/index" git -c diff.relative=false -c diff.noprefix=false -c diff.mnemonicPrefix=false diff --cached --binary --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --submodule=short -U3 "$BASE" >"$_capture_tmp/patch" 2>"$_capture_tmp/err" || capture_ok=0
      fi
      if [ "$capture_ok" -eq 1 ] && [ ! -s "$_capture_tmp/patch" ]; then
        local captured_tree base_tree
        capture_step="empty patch verification"
        captured_tree=$(GIT_INDEX_FILE="$_capture_tmp/index" git write-tree) &&
          base_tree=$(git rev-parse "$BASE^{tree}") &&
          [ "$captured_tree" = "$base_tree" ] || capture_ok=0
      fi
      if [ "$capture_ok" -eq 1 ] && [ -s "$_capture_tmp/patch" ]; then
        patch_nonempty=1
        capture_step=verify
        GIT_INDEX_FILE="$_capture_tmp/verify-index" git -C "$_fail_top" read-tree "$BASE" 2>"$_capture_tmp/err" &&
          GIT_INDEX_FILE="$_capture_tmp/verify-index" git -C "$_fail_top" -c apply.whitespace=nowarn apply --cached --check --whitespace=nowarn "$_capture_tmp/patch" 2>"$_capture_tmp/err" || capture_ok=0
      fi
      capture_error=$(grep -m1 -E '^(error|fatal):' "$_capture_tmp/err" 2>/dev/null)
      [ -n "$capture_error" ] || capture_error=$(sed -n '1p' "$_capture_tmp/err")
    fi
  fi
  local common_dir patch_note commits="" count shas uncommitted=0
  common_dir=$(git rev-parse --git-common-dir) || capture_ok=0
  case "$common_dir" in /*) ;; *) common_dir="$PWD/$common_dir" ;; esac
  write_dir="$common_dir/coding-dispatch-fail-patches"
  patch_path="$write_dir/$_evidence_slug-$(date +%Y%m%d%H%M%S)-$$.patch"
  local commits_head=HEAD
  case "$_reached_pending" in
    build-unverified/head-moved|build-unverified/restore-failed) commits_head=$_head_after_worker ;;
  esac
  if [ "$(git rev-parse "$commits_head")" != "$BASE" ]; then
    count=$(git rev-list --count "$BASE..$commits_head")
    shas=$(git rev-list --abbrev-commit "$BASE..$commits_head" | sed -n '1,5p' | paste -sd ',' - | sed 's/,/, /g')
    [ "$count" -le 5 ] || shas="$shas, …"
    [ "$count" = 0 ] || commits="; worker commits kept: $count ($shas)"
  fi
  [ -z "$(dispatch_status)" ] || uncommitted=1
  _save_patch() {
    local tmp candidate counter=1
    if [ -n "$saved_patch" ]; then patch_note="patch: $saved_patch"; return 0; fi
    if [ "$capture_ok" -ne 1 ]; then patch_note="patch not saved: patch capture FAILED ($capture_step: ${capture_error:-failed})"; return 1; fi
    if [ "$patch_nonempty" -eq 0 ]; then patch_note="nothing to save"; [ "${_history_rewritten:-0}" = 0 ] || patch_note="starting commit dropped; rescue ref: $_rescue_ref"; return 0; fi
    if (umask 077; mkdir -p "$write_dir") && tmp=$(mktemp "$write_dir/.patch.XXXXXX") &&
       cp "$_capture_tmp/patch" "$tmp" && cmp -s "$_capture_tmp/patch" "$tmp"; then
      candidate=$patch_path
      while [ -e "$candidate" ]; do
        counter=$((counter + 1)); candidate="${patch_path%.patch}-$counter.patch"
      done
      if [ ! -e "$candidate" ] && mv -n "$tmp" "$candidate" && [ ! -e "$tmp" ] && cmp -s "$_capture_tmp/patch" "$candidate"; then
        _failure_patch_path=$candidate
        patch_note="patch: $candidate"
        return 0
      fi
    fi
    [ -z "${tmp:-}" ] || rm -f "$tmp"
    patch_note="patch not saved: patch write FAILED ($patch_path)"
    return 1
  }
  _emit() { _compat="$1$commits"; _compat_stream="$stream"; }
  if [ "$WORKTREE" -eq 1 ]; then
    local recovery_needed=0
    case "$_reached_pending" in
      build-unverified/head-moved|build-unverified/restore-failed|rejected/branch-switched|rejected/shared-config) recovery_needed=1 ;;
    esac
    [ "${_history_rewritten:-0}" = 0 ] || recovery_needed=1
    [ ! -f "$_fail_git_dir/locked" ] || recovery_needed=1
    if [ -n "${SNAPSHOT_SHA:-}" ] && [ "${SNAPSHOT_SHA:-none}" != none ] &&
       [ "$(git rev-parse HEAD)" = "$SNAPSHOT_SHA" ]; then recovery_needed=1; fi
    [ "$from_signal" = 1 ] || trap '_sig_pending=1' HUP INT TERM
    if _save_patch; then
      if [ "${CODING_DISPATCH_RM_ON_FAIL:-0}" = 1 ] && [ "$CREATED_HERE" -eq 1 ] && [ "$recovery_needed" = 0 ]; then
        if cd "$PARENT_ROOT" && remove_empty_worktree; then
          _emit "DISPATCH=fail: $label — worktree removed (RM_ON_FAIL); $_worktree_cleanup; $patch_note"
        else
          _emit "DISPATCH=fail: $label — $_worktree_cleanup; $patch_note"
        fi
      else
        if [ "$recovery_needed" = 1 ]; then
          _emit "DISPATCH=fail: $label — $patch_note; worktree kept at $WT_DIR until recovered"
        else
          local salvage_hint
          printf -v salvage_hint 'remove with: git -C %q worktree remove --force --force %q; then: git -C %q branch -d %q' "$PARENT_ROOT" "$WT_DIR" "$PARENT_ROOT" "$SLUG"
          _emit "DISPATCH=fail: $label — diff SALVAGED in $WT_DIR (branch $SLUG); $salvage_hint; $patch_note"
        fi
      fi
    else
      _emit "DISPATCH=fail: $label — $patch_note; worktree left at $WT_DIR (branch $SLUG), NOT removed; worktree kept; save its work before removing it"
    fi
  elif [ "$KEEP_ON_FAIL" -eq 1 ]; then
    _save_patch || true
    local keep_note="--keep-on-fail: tree left intact (not reverted)"
    _emit "DISPATCH=fail: $label — $keep_note; $patch_note"
  elif _save_patch; then
    if [ "$uncommitted" -eq 0 ]; then
      _emit "DISPATCH=fail: $label — nothing to revert; $patch_note"
    elif ! revert; then
      _emit "DISPATCH=fail: $label — revert FAILED; tree may be partly reverted; $patch_note"
    else
      _emit "DISPATCH=fail: $label — uncommitted changes reverted to HEAD $(git rev-parse --short=12 HEAD); $patch_note"
    fi
  else
    _emit "DISPATCH=fail: $label — $patch_note; tree left intact, NOT reverted"
  fi
}


shared_config_save() {
  [ "$_shared_saved" = 0 ] || return 0
  _shared_saved=1
  local dir="$_shared_common/coding-dispatch-fail-patches" stem kind name value
  stem="$_evidence_slug-$(date +%Y%m%d%H%M%S)-$$"
  [ -z "$_failure_patch_path" ] || stem=${_failure_patch_path##*/}
  stem=${stem%.patch}
  (umask 077; mkdir -p "$dir") || return 1
  while IFS=$'\t' read -r kind name value; do
    [ "$kind" = bytes ] && [ "$value" != '(absent)' ] || continue
    if (umask 077; printf '%s' "$value" | base64 -d > "$dir/$stem.patch.$name" && chmod 600 "$dir/$stem.patch.$name"); then
      note "saved config: $dir/$stem.patch.$name; can hold credentials; delete it after repair"
    else note 'could not save recorded config'; fi
  done <<< "$_shared_initial"
}
shared_config_cleanup_overrides() {
  [ "${_shared_overrides:-0}" = 0 ] || return 0
  _shared_overrides=1
  # Only dispatch cleanup inherits these overrides; a rejected run has no gate.
  export GIT_NO_REPLACE_OBJECTS=1
  local config_count=${GIT_CONFIG_COUNT:-0}
  export "GIT_CONFIG_KEY_$config_count=core.fsmonitor" "GIT_CONFIG_VALUE_$config_count=false"
  config_count=$((config_count+1))
  export "GIT_CONFIG_KEY_$config_count=core.hooksPath" "GIT_CONFIG_VALUE_$config_count=/dev/null"
  export GIT_CONFIG_COUNT=$((config_count+1))
}
shared_config_check() {
  local phase=$1 rc=0 kind key value
  _shared_phase=$phase
  [ "$_sig_pending" = 0 ] || return 0
  _shared_bad=0
  if repo_state_dispatch_record "$PWD" "$_shared_common" "$_shared_gitdir" "${WT_DIR:-$PARENT_ROOT}"; then
    [ "$_sig_pending" = 0 ] || cleanup_signal
    repo_state_dispatch_compare "$_shared_before" "$REPO_STATE_DISPATCH_OUT" "$PWD" || rc=$?
    [ "$rc" -le 2 ] || _shared_unreadable=1
    if [ "$rc" = 2 ]; then
      while IFS=$'\t' read -r kind key value; do
        [ "$kind" = metadata ] || continue
        case "$value" in type:*)
          if ! grep -Fxq "$kind"$'\t'"$key"$'\t'"$value" <<< "$_shared_before"; then _shared_unreadable=1; fi ;; esac
      done <<< "$REPO_STATE_DISPATCH_OUT"
    fi
  else
    rc=3
    REPO_STATE_DISPATCH_DIFF='config: <unreadable after run>'
    _shared_unreadable=1
  fi
  _shared_before=$REPO_STATE_DISPATCH_OUT
  [ "$_sig_pending" = 0 ] || cleanup_signal
  if [ "$rc" -gt 1 ]; then
    shared_config_cleanup_overrides
  fi
  if [ "$rc" != 0 ]; then
    [ "$rc" = 1 ] || _shared_bad=1
    if [ "$rc" = 1 ]; then
      printf '%s\n' "note: shared config changed after the $phase: $REPO_STATE_DISPATCH_DIFF" | _repo_state_escape_output >&2
    else
      note "shared config changed after the $phase; another session using the same repository may have made the change"
      printf '%s\n' "${REPO_STATE_DISPATCH_DIFF:-state: comparison failed}" | _repo_state_escape_output >&2
    fi
  fi
}
shared_config_fail() {
  local replaced=$1 phase=${2:-worker}
  local message="shared git settings changed (found after the $phase; the run would have ended $replaced)"
  _reached_pending=rejected/shared-config
  if [ "$_shared_unreadable" = 1 ]; then
    message="shared git settings could not be read after the $phase; result is unknown"
    if [ "$phase" = gate ] && [ -n "${SNAPSHOT_RECOVERY:-}" ]; then
      message="$message; recover with: $SNAPSHOT_RECOVERY"
    fi
    _worker_observed=1 _head_after_worker=none
    _compat="DISPATCH=fail: $message; no patch could be saved; tree was left as it is"
    _compat_stream=out
  else
    report_fail "$message"
  fi
  shared_config_save || true
  finish rejected shared-config
}


run_final_gates() {
  local mode="$1" sha gate_rc=0 verdict="$_cap_dir/gate-verdict" reason="" label="" line=""
  if [ -z "$build_cmd" ] && [ -f go.mod ]; then
    build_cmd="go build ./... && go vet ./..."
  fi
  if [ "$mode" != noop ] && [ -z "$build_cmd" ]; then
    _reached_pending=build-unverified/no-gate
    report_fail "build unverified: changes but no build gate"
    finish build-unverified no-gate
  fi
  if [ -z "$build_cmd" ]; then note "no build gate ran"; return; fi
  _gate_run_args=(--expect-root "$target" --verdict-file "$verdict")
  { [ "$NO_VENV" -eq 1 ] || [ -n "${DISPATCH_NO_VENV:-}" ]; } && _gate_run_args+=(--no-venv)
  if sha=$(git rev-parse HEAD); then _gated=$sha; else die internal "cannot resolve gate HEAD"; fi
  [ "$_gate_kind" != none ] || _gate_kind=inferred
  _gate_hash=$(printf '%s' "$build_cmd" | md5_hex)
  case "$build_cmd" in
    *"git diff"*|*"git status --porcelain"*|*"pre-commit run"*)
      if { [[ "$build_cmd" = *"git diff"* ]] && [[ "$build_cmd" != *CODING_DISPATCH_BASE_SHA* ]]; } ||
         [[ "$build_cmd" = *"git diff --cached"* ]] || [[ "$build_cmd" = *"git status --porcelain"* ]] ||
         { [[ "$build_cmd" = *"pre-commit run"* ]] && [[ "$build_cmd" != *--all-files* ]]; }; then
        note "⚠ WARNING: the build command selects changed files without CODING_DISPATCH_BASE_SHA and may check nothing: $build_cmd"
      fi ;;
  esac
  # Defer signals through preparation so a lock without its record cannot escape.
  trap '_sig_pending=1' HUP INT TERM
  if [ "$WORKTREE" -eq 1 ] && [ -n "$(dispatch_status snapshot_git)" ]; then
    _gated=none
    local make_rc=0
    snapshot_make "$WT_DIR" "$PARENT_ROOT" "$SLUG" dispatch_snapshot_evidence || make_rc=$?
    if [ "$make_rc" != 0 ]; then
      if [ "$make_rc" = 3 ]; then
        _restore_attempted=1
        _reached_pending=build-unverified/restore-failed
        dispatch_recovery
        report_fail "build unverified: snapshot restore failed"
        finish build-unverified restore-failed
      fi
      _reached_pending=build-unverified/snapshot-failed
      report_fail "build unverified: snapshot failed"
      finish build-unverified snapshot-failed
    fi
  else
    print_evidence
  fi
  [ "$_sig_pending" -eq 0 ] || cleanup_signal
  rm -f "$verdict"
  local gate_locks=""
  bounded_signal=0
  bounded_stopped=0
  bounded_timed_out=0
  # shellcheck disable=SC2034 # Read by bounded_run in the sourced helper.
  bounded_signal_grace=15
  trap '_sig_pending=1; bounded_signal=1' HUP INT TERM
  bounded_signal=$_sig_pending
  worker_env_add_keep gate CODING_DISPATCH_BASE_SHA
  worker_env_prefix gate || die guard-failed "environment prefix failed"
  # shellcheck disable=SC2016 # Perl owns these signal variables.
  CODING_DISPATCH_BASE_SHA="$BASE" bounded_run "$_gate_limit" 30 "$DISPATCH_PERL" -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; $SIG{HUP}="DEFAULT"; exec @ARGV' \
    ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$SCRIPT_DIR/gate-run.sh" "${_gate_run_args[@]}" -- "$build_cmd" >&2 || gate_rc=$?
  # Require one complete record, including its final newline; reject trailing bytes.
  local trusted=0 verdict_moved=0
  local verdict_re='^GATE_VERDICT tree=(trusted|untrusted) code=([0-9]+) pre_head=([0-9a-f]{40}|[0-9a-f]{64}|<none>) post_head=([0-9a-f]{40}|[0-9a-f]{64}|<none>)$'
  if [ "$bounded_timed_out" = 0 ] && [ -f "$verdict" ] && [ -r "$verdict" ] &&
     [ "$(wc -l < "$verdict" | tr -d ' ')" = 1 ] &&
     IFS= read -r line < "$verdict" && [[ "$line" =~ $verdict_re ]] &&
     [ "$(wc -c < "$verdict" | tr -d ' ')" = "$((${#line} + 1))" ] &&
     [ "${BASH_REMATCH[1]}" = trusted ] && [ "${BASH_REMATCH[2]}" = "$gate_rc" ] &&
     [ "${BASH_REMATCH[3]}" = "$_gated" ]; then
    trusted=1
    [ "${BASH_REMATCH[4]}" = "$_gated" ] || verdict_moved=1
  fi
  local gate_replaced=ok/changes
  [ "$mode" != noop ] || gate_replaced=ok/noop
  if [ "$bounded_timed_out" = 1 ]; then gate_replaced=build-unverified/gate-timeout
  elif [ "$trusted" = 0 ]; then gate_replaced=build-unverified/untrusted-tree
  elif [ "$gate_rc" -ne 0 ]; then
    gate_replaced=build-failed/gate
    [ "$mode" != noop ] || gate_replaced=build-failed/noop-gate
  fi
  if [ "$bounded_stopped" = 1 ]; then
    local lock git_dir
    git_dir=$_shared_gitdir
    for lock in index.lock HEAD.lock; do
      if [ -f "$git_dir/$lock" ]; then
        gate_locks="$gate_locks $git_dir/$lock"
        note "stopped gate left git lock: $git_dir/$lock"
      fi
    done
  fi
  shared_config_check gate
  if [ "$_shared_unreadable" = 1 ]; then _restore_attempted=1; shared_config_fail "$gate_replaced" gate; fi
  if [ "$bounded_stopped" = 1 ]; then
    rm -f "$verdict"
    if [ "$bounded_signal" = 1 ]; then
      _reached_pending=
      [ -z "$gate_locks" ] || _failure_label="gate stopped; git lock:$gate_locks"
      cleanup_signal
    fi
  fi
  local live_head restore_rc=0
  live_head=$(git rev-parse HEAD 2>/dev/null) || live_head=none
  dispatch_restore_snapshot || restore_rc=$?
  # Keep result precedence here, including HEAD checks without a snapshot.
  if [ "$restore_rc" != 0 ] && [ "$restore_rc" != 2 ]; then reason=restore-failed
  elif [ "$restore_rc" = 2 ] || [ "$live_head" != "$_gated" ] || [ "$verdict_moved" = 1 ]; then reason="head-moved"
  elif [ "$_shared_bad" = 1 ]; then reason=shared-config
  elif [ "$bounded_timed_out" = 1 ]; then reason=gate-timeout
  elif [ "$trusted" = 0 ]; then reason=untrusted-tree
  elif [ "$gate_rc" -ne 0 ]; then
    reason=gate
    [ "$mode" != noop ] || reason=noop-gate
  fi
  if [ "$reason" = shared-config ]; then
    shared_config_fail "$gate_replaced" gate
  fi
  if { [ "$reason" = gate ] || [ "$reason" = noop-gate ]; } && [ "$WORKER_ENV_MODE" = allowlist ]; then
    note "▶ the gate ran with an allowlisted environment; a gate that needs a variable gets it with --pass-env-gate NAME"
  fi
  if [ "$reason" = gate ] || [ "$reason" = noop-gate ]; then
    label="build/vet failed ($build_cmd)"
    _reached_pending="build-failed/$reason"
  elif [ -n "$reason" ]; then
    label="build unverified: the gate's tree could not be trusted ($build_cmd)"
    [ "$reason" != head-moved ] || label="build unverified: the gate moved HEAD ($build_cmd)"
    [ "$reason" != restore-failed ] || label="build unverified: snapshot restore failed"
    [ "$reason" != gate-timeout ] || label="build unverified: gate exceeded $GATE_TIMEOUT (CODING_DISPATCH_GATE_TIMEOUT)"
    if [ "$reason" = head-moved ] || [ "$reason" = restore-failed ]; then
      if [ "$WORKTREE" = 1 ]; then
        if [ "${SNAPSHOT_SHA:-none}" = none ]; then
          note "the gate moved HEAD from $_gated to $(git rev-parse HEAD), and the worker's head was $_head_after_worker"
        else
          dispatch_recovery
        fi
      fi
    fi
    _reached_pending="build-unverified/$reason"
  fi
  [ -z "$gate_locks" ] || label="$label; stopped gate left git lock:$gate_locks"
  _failure_label=$label
  if [ "$_sig_pending" = 1 ] && [ -z "$reason" ]; then
    if [ "$mode" = noop ]; then _reached_pending=ok/noop; else _reached_pending=ok/changes; fi
  fi
  [ "$_sig_pending" -eq 0 ] || cleanup_signal
  trap cleanup_signal HUP INT TERM
  if [ -n "$reason" ]; then
    report_fail "$label"
    if [ "$_shared_bad" = 1 ]; then shared_config_save || true; fi
    case "$reason" in gate|noop-gate) finish build-failed "$reason" ;; *) finish build-unverified "$reason" ;; esac
  fi
}

check_required_files() {
  local mode="$1"
  # FM4: a no-op must already contain each required file as a tracked blob.
  if [ "$mode" = noop ]; then
    for _req in ${require_files[@]+"${require_files[@]}"}; do
      if [[ "$(git cat-file -t "HEAD:${_req}" 2>/dev/null || true)" != blob ]]; then
        printf -v _compat 'DISPATCH=fail: FM4: required file %q not present as a tracked blob in HEAD\n' "$_req"
        _reached_pending=rejected/missing-file
        report_fail "${_compat#DISPATCH=fail: }" err
        finish rejected missing-file
      fi
    done
    return 0
  fi

  # FM4: partial-delivery check — verify all required files were delivered
  if [ ${#require_files[@]} -gt 0 ]; then
    _fm4_changed=$( { git -c diff.relative=false diff --name-only "$BASE" -- :/; git ls-files --others --exclude-standard --full-name -- :/; } | sed '/^$/d' | sort -u)
    for _req in "${require_files[@]}"; do
      if ! grep -xF "$_req" <<< "$_fm4_changed" >/dev/null; then
        printf -v _compat 'DISPATCH=fail: FM4: required file %q not delivered (not in diff since %s)\n' "$_req" "${BASE:0:12}"
        _reached_pending=rejected/missing-file
        report_fail "${_compat#DISPATCH=fail: }" err
        finish rejected missing-file
      fi
    done
  fi
}

# Bash runs signal traps promptly while waiting on an asynchronous worker. Keep the
# EXIT prompt-file cleanup installed, and stop the worker before inspecting its tree.
child=""
_cap_dir=""
_tee_out=""
_tee_err=""
_human_writer=""
# shellcheck disable=SC2329 # invoked by the signal trap
cleanup_signal() {
  local signal_restore=0
  # Recover the worker if a signal arrived between its fork and child assignment.
  if [ -z "$child" ] && [ -n "$_tee_err" ] && [ "${!:-}" != "$_tee_err" ]; then child=$!; fi
  if [ "$_worker_reached" = 1 ] || [ -n "$child" ]; then shared_config_cleanup_overrides; fi
  dispatch_restore_snapshot || signal_restore=$?
  if [ "$signal_restore" = 2 ]; then
    _reached_pending=build-unverified/head-moved
    dispatch_recovery
  fi
  if [ "$signal_restore" = 1 ]; then
    _reached_pending=build-unverified/restore-failed
    report_fail "build unverified: snapshot restore failed" err 1
    finish build-unverified restore-failed
  fi
  trap '' HUP INT TERM
  if [ -n "$child" ]; then
    _worker_reached=1
    _elapsed=$((SECONDS - _worker_start))
    if [ -n "$TIMEOUT_BIN" ]; then
      kill -TERM -- -"$child" 2>/dev/null || kill -TERM "$child" 2>/dev/null || true
    else
      kill -TERM "$child" 2>/dev/null || true
    fi
    for _ in 1 2 3 4 5; do
      if [ -n "$TIMEOUT_BIN" ]; then
        kill -0 -- -"$child" 2>/dev/null || break
      else
        kill -0 "$child" 2>/dev/null || break
      fi
      sleep 1
    done
    if [ -n "$TIMEOUT_BIN" ]; then
      kill -KILL -- -"$child" 2>/dev/null || kill -KILL "$child" 2>/dev/null || true
    else
      kill -KILL "$child" 2>/dev/null || true
    fi
    if wait "$child" 2>/dev/null; then agent_rc=0; else agent_rc=$?; fi
  fi
  if [ "$_worker_reached" -eq 1 ]; then
    if [ "${_shared_phase:-worker}" = gate ]; then
      note "interrupted: shared settings were not compared after the gate"
    else
      note "interrupted: worker had started; shared settings were not compared"
    fi
    if [ -z "${agent_rc+x}" ]; then
      agent_rc=none
      _elapsed=$((SECONDS - _worker_start))
    fi
    observe_worker
  fi
  [ -z "$_tee_out" ] || kill "$_tee_out" 2>/dev/null || true
  [ -z "$_tee_err" ] || kill "$_tee_err" 2>/dev/null || true
  [ -z "$_human_writer" ] || kill "$_human_writer" 2>/dev/null || true
  if [ "$WORKTREE" -eq 1 ] && [ "$CREATED_HERE" -eq 1 ] \
     && [ -z "$(dispatch_status 2>/dev/null)" ] && [ "$(git rev-parse HEAD)" = "$BASE" ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ]; then
    cd "$PARENT_ROOT" || { _compat="DISPATCH=fail: interrupted (signal) — cannot enter parent; worktree left at $WT_DIR"; _compat_stream=err; finish interrupted signal; }
    if remove_empty_worktree; then _worktree_cleanup="removed empty worktree $WT_DIR${_worktree_cleanup#worktree cleaned}"; fi
    _compat_stream=err; _compat="DISPATCH=fail: interrupted (signal) — $_worktree_cleanup"
  elif [ "$_worker_reached" -eq 1 ]; then
    report_fail "interrupted (signal)${_failure_label:+ during $_failure_label}" err 1
  elif [ "$WORKTREE" -eq 1 ] && [ "$CREATED_HERE" -eq 1 ]; then
    _compat="DISPATCH=fail: interrupted (signal) — worktree $WT_DIR (branch $SLUG) kept; save its work before removing it"; _compat_stream=err
  else
    _compat="DISPATCH=fail: interrupted (signal) before worker launch"; _compat_stream=err
  fi
  finish interrupted signal
}
trap cleanup_signal HUP INT TERM

_cap_dir="$(mktemp -d -t coding-dispatch-cap.XXXXXX)"
mkfifo "$_cap_dir/out.fifo" "$_cap_dir/err.fifo" "$_cap_dir/human.fifo" || {
  rm -rf "$_cap_dir"
  die internal "could not create capture FIFOs"
}
# Open both ends of each FIFO here, before forking either side: a read-write open never
# blocks on Linux/macOS (not guaranteed by POSIX), so neither side waits in a FIFO
# open. A reader whose writer
# never arrived (the launch failed first, or this script was killed between the forks)
# used to block forever, hanging the dispatch or outliving it in the caller's process
# group. Each FIFO now behaves as a pipe: its reader sees EOF once every writer closes.
exec 9<>"$_cap_dir/out.fifo" 5<"$_cap_dir/out.fifo" 6>"$_cap_dir/out.fifo" 9>&-
exec 9<>"$_cap_dir/err.fifo" 7<"$_cap_dir/err.fifo" 8>"$_cap_dir/err.fifo" 9>&-
exec 9<>"$_cap_dir/human.fifo" 3<"$_cap_dir/human.fifo" 4>"$_cap_dir/human.fifo" 9>&-
# Only this reader writes the human copy to stderr. Concurrent tees must write to
# a pipe, since splicing into a shared regular-file offset can overwrite output.
cat <&3 >&2 3<&- 4>&- 5<&- 6>&- 7<&- 8>&- & _human_writer=$!
tee -a "$_cap_dir/out.log" <&5 >&4 2>&4 3<&- 4>&- 5<&- 6>&- 7<&- 8>&- & _tee_out=$!
tee -a "$_cap_dir/err.log" <&7 >&4 2>&4 3<&- 4>&- 5<&- 6>&- 7<&- 8>&- & _tee_err=$!
exec 3<&- 4>&-

[ "$WORKTREE" -eq 0 ] || _evidence_slug=$SLUG
_run_id="$_evidence_slug-$$-$_run_start"
_starting_ref=$(git symbolic-ref -q HEAD) || _starting_ref=$(git rev-parse HEAD)
[ "$WORKTREE" -eq 0 ] || [ "$_starting_ref" = "refs/heads/$SLUG" ] || die worktree-failed "worktree HEAD is $_starting_ref; expected refs/heads/$SLUG"
_results_common=$(git rev-parse --git-common-dir) || _results_common=""
if [ -n "$_results_common" ]; then
case "$_results_common" in /*) ;; *) _results_common="$PWD/$_results_common" ;; esac
if _results_common=$(cd -P "$_results_common" && pwd -P); then
  _results_log="$_results_common/coding-dispatch-results.log"
else
  _results_log=""
fi
fi
if [ -n "$TIMEOUT_BIN" ]; then
  _limit=$(duration_seconds "$TIMEOUT")
  if [ "$_limit" = 0 ]; then _limit=none; else _limit="${_limit}s"; fi
fi
if [ -n "$build_cmd" ]; then
  _gate_kind=given
  _gate_hash=$(printf '%s' "$build_cmd" | md5_hex)
fi
_worker_start=$SECONDS
# Back up the startup trap if it recorded a signal before launch.
[ "$_sig_pending" -eq 0 ] || cleanup_signal
trap cleanup_signal HUP INT TERM
case "$agent" in
  codex)
    worker_env_prefix agent --runtime codex || die guard-failed "environment prefix failed"
    worker_env_codex_args
    if [ -n "$TIMEOUT_BIN" ]; then
      ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$TIMEOUT_BIN" -k 30s "$TIMEOUT" codex exec ${WORKER_ENV_CODEX_ARGS[@]+"${WORKER_ENV_CODEX_ARGS[@]}"} --dangerously-bypass-approvals-and-sandbox -C "$target" - < "$_effective_prompt" >&6 2>&8 5<&- 6>&- 7<&- 8>&- &
      child=$!
    else
      note "⚠ no timeout/gtimeout binary — codex hang cannot be externally bounded (brew install coreutils); no perl helper was usable either"
      ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} codex exec ${WORKER_ENV_CODEX_ARGS[@]+"${WORKER_ENV_CODEX_ARGS[@]}"} --dangerously-bypass-approvals-and-sandbox -C "$target" - < "$_effective_prompt" >&6 2>&8 5<&- 6>&- 7<&- 8>&- &
      child=$!
    fi
    ;;
  agy)
    worker_env_prefix agent --runtime agy || die guard-failed "environment prefix failed"
    # BARE STDIN is the only form agy 1.1.22 accepts. Do NOT reintroduce --print: it now
    # takes the NEXT TOKEN as its prompt, so `--print --dangerously-skip-permissions` makes
    # agy treat the flag as the prompt and IGNORE stdin entirely (rc=2). `exec` and a bare
    # `-` are rejected as unexpected positionals. Verified against agy 1.1.22, 2026-08-27.
    # The _coding-result.json marker (not stdout) is the success signal — this sidesteps
    # agy's empty-stdout caveat in restricted environments. agy's OWN --print-timeout has
    # proven UNRELIABLE (observed hanging 6.5h past a 15m setting) and is tied to --print,
    # so the EXTERNAL timeout (separate process, own clock) is the real bound, as for codex.
    if [ -n "$TIMEOUT_BIN" ]; then
      ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$TIMEOUT_BIN" -k 30s "$TIMEOUT" agy --model "$agy_model" --dangerously-skip-permissions --add-dir "$target" < "$_effective_prompt" >&6 2>&8 5<&- 6>&- 7<&- 8>&- &
      child=$!
    else
      note "⚠ no timeout/gtimeout binary — agy hang cannot be externally bounded (brew install coreutils); no perl helper was usable either"
      ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} agy --model "$agy_model" --dangerously-skip-permissions --add-dir "$target" < "$_effective_prompt" >&6 2>&8 5<&- 6>&- 7<&- 8>&- &
      child=$!
    fi
    ;;
esac
_worker_reached=1
# Drop this script's ends so the readers see EOF when the agent's side closes.
exec 5<&- 6>&- 7<&- 8>&-
wait "$child"
agent_rc=$?
_elapsed=$((SECONDS - _worker_start))
if [ -n "$TIMEOUT_BIN" ] && { [ "$agent_rc" -eq 124 ] || [ "$agent_rc" -eq 137 ]; }; then
  kill -KILL -- "-$child" 2>/dev/null || :
fi
wait "$_tee_out" "$_tee_err" 2>/dev/null || true
wait "$_human_writer" 2>/dev/null || true
_output_collected=1
child=""
_tee_out=""
_tee_err=""
_human_writer=""
if { [ "$agent_rc" -eq 124 ] || [ "$agent_rc" -eq 137 ]; }; then
  if [ "$_limit" != none ] && [ $((_elapsed + 1)) -ge "${_limit%s}" ]; then
    if [ "$agent" = agy ]; then
      note "agy timed out (rc=$agent_rc) — switch to a faster agy model (AGY_MODEL='$AGY_MODEL_CODING_DEFAULT') or raise CODING_DISPATCH_TIMEOUT (current $TIMEOUT); a wedged agy may need: pkill -9 -f agy"
    fi
  else
    if [ "$_limit" = none ]; then
      note "$agent exited rc=$agent_rc with no time limit in effect"
    else
      note "$agent exited rc=$agent_rc (killed or exited $agent_rc itself) before the limit"
    fi
  fi
fi

shared_config_check worker
if [ "$_shared_unreadable" = 1 ]; then shared_config_fail guard-failed; fi
observe_worker
_worker_ref=$(git symbolic-ref -q HEAD) || _worker_ref=$(git rev-parse HEAD)
_branch_switched=0
case "$_starting_ref" in
  refs/*) [ "$_worker_ref" = "$_starting_ref" ] || _branch_switched=1 ;;
  *) case "$_worker_ref" in refs/*) _branch_switched=1 ;; esac ;;
esac
_history_rewritten=0
_history_rc=0
if [ "$_branch_switched" -eq 0 ]; then
  git merge-base --is-ancestor "$BASE" HEAD || _history_rc=$?
fi
case "$_history_rc" in
  0) ;;
  1) _history_rewritten=1 ;;
  *) die internal "cannot check ancestry of starting commit $BASE (rc=$_history_rc)" ;;
esac

# Observe once, then remove only uncommitted marker artifacts before inspecting changes.
if [ "$_marker_state" != committed ]; then
  rm -rf _coding-result.json
  git rm --cached -q --ignore-unmatch -- ./_coding-result.json
fi
_marker_handled=1
_has_changes=0
if [ "$(git rev-parse HEAD)" != "$BASE" ] || [ -n "$(dispatch_status)" ]; then
  _has_changes=1
fi
_kind=unfinished _reason=worker-exit
_label="worker exited rc=$agent_rc without completing"
_empty_reason="empty diff (agent changed nothing, rc=$agent_rc)"
if [ -n "$TIMEOUT_BIN" ] && [ "$_limit" != none ] && { [ "$agent_rc" -eq 124 ] || { [ "$agent_rc" -eq 137 ] && [ $((_elapsed + 1)) -ge "${_limit%s}" ]; }; }; then
  _kind=hung _reason=timeout
  _label="TIMEOUT — agent exceeded the $TIMEOUT cap (CODING_DISPATCH_TIMEOUT), rc=$agent_rc"
  _empty_reason="$_label, no changes produced"
elif { [ -n "$TIMEOUT_BIN" ] && [ "$agent_rc" -eq 125 ]; } || [ "$agent_rc" -eq 126 ] || [ "$agent_rc" -eq 127 ]; then
  _kind=error _reason=worker-exec-failed
  _label="worker could not be executed (rc=$agent_rc)"
  _empty_reason=$_label
elif [ "$agent_rc" -ne 0 ]; then
  :
else
  case "$_marker_state" in
    committed) _kind=rejected _reason=marker-committed
      _label="completion marker committed by the worker — remove it from the commit and add _coding-result.json to .gitignore" ;;
    absent) _reason=no-marker; _label="no completion marker (the worker did not report success)" ;;
    invalid) _reason=invalid-marker; _label="invalid completion marker" ;;
    valid) _kind=ok ;;
  esac
fi
# History loss overrides marker and worker-exit classification.
if [ "$_branch_switched" -eq 1 ]; then
  _kind=rejected _reason=branch-switched
  _rescue_ref="refs/coding-dispatch/rescue/$_evidence_slug/$_run_id/branch"
  _rescue_note="rescue ref: $_rescue_ref"
  git update-ref "$_rescue_ref" "$_head_after_worker" '' || _rescue_note="could not create rescue ref $_rescue_ref"
  _label="worker left HEAD at $_worker_ref commit $_head_after_worker; $_rescue_note"
  note "$_label"
  _recovery_top=$(git rev-parse --show-toplevel) || die internal "cannot resolve recovery directory"
  case "$_starting_ref" in
    refs/heads/*) printf 'recover with: git -C %q switch %q\n' "$_recovery_top" "${_starting_ref#refs/heads/}" >&2 ;;
    *) printf 'recover with: git -C %q switch --detach %q\n' "$_recovery_top" "$_starting_ref" >&2 ;;
  esac
  _reached_pending=rejected/branch-switched
  _empty_reason=$_label
elif [ "$_history_rewritten" -eq 1 ]; then
  _kind=rejected _reason=history-rewritten
  _rescue_ref="refs/coding-dispatch/rescue/$_evidence_slug/$_run_id/history"
  _rescue_note="rescue ref: $_rescue_ref"
  git update-ref "$_rescue_ref" "$BASE" '' || _rescue_note="could not create rescue ref $_rescue_ref"
  _label="starting commit $BASE was dropped; $_rescue_note"
  note "$_label"
  _recovery_top=$(git rev-parse --show-toplevel) || die internal "cannot resolve recovery directory"
  printf 'recover with: git -C %q reset --keep %q\n' "$_recovery_top" "$BASE" >&2
  _reached_pending=rejected/history-rewritten
  _empty_reason=$_label
fi
if [ "$_shared_bad" = 1 ]; then
  case "$_reason" in
    branch-switched|history-rewritten) : ;;
    *) if [ "$_kind" = ok ]; then
         if [ "$_has_changes" = 0 ]; then _reason=noop; else _reason=changes; fi
       fi
       shared_config_fail "$_kind/$_reason" ;;
  esac
fi
# Capacity applies only to an otherwise unfinished run without changes.
if [ "$_kind" = unfinished ] && [ "$_has_changes" -eq 0 ] && { [ -z "$TIMEOUT_BIN" ] || [ "$agent_rc" -ne 137 ]; }; then
  if [ "$agent" = codex ] && _unavail_line="$(agent_unavailable_proof "$_cap_dir/err.log")"; then
    _kind=unavailable _reason=capacity
    _empty_reason="agent unavailable (capacity/rate limit) — rc=$agent_rc, no work attempted: $_unavail_line"
  elif _unavail_line="$(AGENT_UNAVAILABLE_PROMPT="$_effective_prompt" agent_unavailable_match "$_cap_dir/out.log" "$_cap_dir/err.log")"; then
    _empty_reason="$_empty_reason; possible limit, not confirmed: $_unavail_line"
  fi
fi
if [ "$_kind" != ok ]; then
  if [ "$_has_changes" -eq 1 ]; then
    report_fail "$_label"
  else
    trap '_sig_pending=1' HUP INT TERM
    _worktree_cleanup="nothing to revert"
    if [ "$WORKTREE" -eq 1 ]; then
      _worktree_cleanup="worktree kept at $WT_DIR"
      if [ "$CREATED_HERE" -eq 1 ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ] && [ "$_branch_switched" -eq 0 ]; then cd "$PARENT_ROOT" && { remove_empty_worktree || true; }; fi
    fi
    _compat_stream=out
    _compat="DISPATCH=fail: $_empty_reason — $_worktree_cleanup"
  fi
  if [ "$_shared_bad" = 1 ]; then shared_config_save || true; fi
  finish "$_kind" "$_reason"
fi

guard_mutation_markers

# 2. Scope gate: verify all changed files match the --allow-path allowlist.
# This runs BEFORE the build gate on purpose: it is pure `git status`/`git diff` with no
# execution, while the build gate runs the agent's code. An out-of-scope change must be
# refused without first executing what the agent wrote.
guard_scope

if [ "$_has_changes" -eq 0 ]; then
  check_required_files noop
  run_final_gates noop
  if [ "$WORKTREE" -eq 1 ]; then
    trap '_sig_pending=1' HUP INT TERM
    _worktree_cleanup="worktree kept at $WT_DIR"
    if [ "$CREATED_HERE" -eq 1 ] && [ -z "${CODING_DISPATCH_WORKTREE:-}" ]; then
      cd "$PARENT_ROOT" && { remove_empty_worktree || true; }
    fi
    _compat_stream=out; printf -v _compat 'DISPATCH=ok-noop base_sha=%s: %s found prior work already complete (no changes needed) — %s\n' "${WORKTREE_BASE_SHORT:-unknown}" "$agent" "$_worktree_cleanup"
    finish ok noop
  fi
  trap '_sig_pending=1' HUP INT TERM
  _compat_stream=out; printf -v _compat 'DISPATCH=ok-noop: %s found prior work already complete (no changes needed)\n' "$agent"
  finish ok noop
fi
check_required_files diff

if [ "$WORKTREE" -eq 0 ] && [ -n "$(dispatch_status)" ]; then
  _reached_pending=build-unverified/uncommitted
  report_fail "build unverified: changes left uncommitted in place; the worker must commit its work"
  finish build-unverified uncommitted
fi

# Capture worker paths before a gate can create its own artifacts.
files="$( { git -c diff.relative=false diff --name-only "$BASE" -- :/; git ls-files --others --exclude-standard --full-name -- :/; } | sed '/^$/d' | sort -u | awk 'BEGIN { sep="" } { printf "%s%s", sep, $0; sep=", " }')"

run_final_gates diff


if [ "$WORKTREE" -eq 1 ]; then
  trap '_sig_pending=1' HUP INT TERM
  _compat_stream=out; printf -v _compat 'DISPATCH=ok worktree_ns=%s worktree=%s branch=%s base_sha=%s head=%s files=%s\n' "$WT_DIR" "$WT_DIR" "$SLUG" "${WORKTREE_BASE_SHORT:-unknown}" "$(git rev-parse HEAD)" "${files:-unknown}"
  finish ok changes
fi
trap '_sig_pending=1' HUP INT TERM
_compat_stream=out
printf -v _compat 'DISPATCH=ok: %s completed; files: %s; work committed by the worker at %s\n' "$agent" "${files:-unknown}" "$(git rev-parse --short=12 HEAD)"
finish ok changes
