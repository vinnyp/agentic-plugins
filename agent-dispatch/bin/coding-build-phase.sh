#!/usr/bin/env bash
# coding-build-phase.sh — drive a coding agent (codex/agy) through a set of plan tasks.
#
# Usage: coding-build-phase.sh <codex|agy> <plan.md> <repo-dir> <task-id...> [--in-place|--worktree] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--pass-env NAME|--pass-env=NAME] [--pass-env-gate NAME|--pass-env-gate=NAME] --build-cmd "<gate cmd>"
#   e.g. coding-build-phase.sh codex .../plan.md ~/Projects/myrepo 2 3 4 5 6 --build-cmd "pytest -q"
#
# For each task id: extract that task's block VERBATIM from the plan, wrap it with the
# delegation contract and the plan's preamble (text above the first task: goal, spec path,
# global constraints; capped by CODING_BUILD_PLAN_CONTEXT_MAX, default 12000 chars), dispatch via coding-dispatch.sh (build gate + git net), and on
# success commit. Stops on the first failure (dispatch already reverted/salvaged the tree).
# Honors phase-boundary checkpoints: the caller passes one phase's task ids per run.
#
#   Worktree mode is the default; --in-place selects the original checkout.
#   Typed dispatch results determine the phase exit code (see dispatch exit table).
#   --setup, --base and --allow-stale-base apply on the first dispatch, including reuse.
#   CODING_BUILD_PHASE_DISPATCH overrides the sibling dispatch for tests only.
#   --worktree: run the whole phase in ONE isolated worktree outside the checkout
#     (<repo>/../.worktrees/<repo-name>_<8-hex>/<slug>), so a hard-revert can't touch a concurrent session's
#     uncommitted work. Each task's commit lands IN the worktree (the branch accumulates);
#     parent main is untouched until the orchestrator lands the printed branch.
set -uo pipefail

_src="${BASH_SOURCE[0]}"
while [ -L "$_src" ]; do
  _dir="$(cd -P "$(dirname "$_src")" && pwd)"
  _src="$(readlink "$_src")"
  case "$_src" in /*) ;; *) _src="$_dir/$_src" ;; esac
done
SCRIPT_DIR="$(cd -P "$(dirname "$_src")" && pwd)"
usage_error() { echo "PHASE=error: $*"; exit 2; }
for helper in hash snapshot result-kinds worker-env; do
  [ -r "$SCRIPT_DIR/lib/$helper.sh" ] || usage_error "broken install: cannot read $SCRIPT_DIR/lib/$helper.sh"
done
# shellcheck disable=SC1091  # dynamic source path ($SCRIPT_DIR); resolved at runtime
. "$SCRIPT_DIR/lib/hash.sh"
# shellcheck source=lib/snapshot.sh
. "$SCRIPT_DIR/lib/snapshot.sh"
# shellcheck source=lib/result-kinds.sh
. "$SCRIPT_DIR/lib/result-kinds.sh"

[ -r "$SCRIPT_DIR/lib/scrub-env.pl" ] || usage_error "broken install: scrub-env.pl is unreadable"
# shellcheck source=lib/worker-env.sh
. "$SCRIPT_DIR/lib/worker-env.sh"

refuse_if_review_pinned() {
  local dir="$1" status sha="" pinned_at="" label="" line key value now age
  local pin_rc=0
  status="$("$SCRIPT_DIR/review-pin.sh" status "$dir" 2>/dev/null)" || pin_rc=$?
  case "$pin_rc" in
    0) ;;
    3) echo "could not determine review pin status for $dir; refusing edits" >&2; exit 9 ;;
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
  printf 'PHASE=refused: review pin active on %s (sha=%s label=%s age=%s)\n' "$dir" "${sha:-unknown}" "${label:-}" "$age" >&2
  printf 'Clear it with: %s/review-pin.sh release %q\n' "$SCRIPT_DIR" "$dir" >&2
  exit 9
}

[ $# -ge 3 ] || usage_error 'usage: <codex|agy> <plan.md> <repo-dir> <task-id...> [--in-place|--worktree] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--pass-env NAME|--pass-env=NAME] [--pass-env-gate NAME|--pass-env-gate=NAME] --build-cmd "<gate>"'
agent="$1"; plan="$2"; repo="$3"; shift 3
case "$agent" in --*) usage_error "flag '$agent' must come AFTER the positionals" ;; codex|agy) ;; *) usage_error "unknown agent: $agent" ;; esac
[ -f "$plan" ] || usage_error "plan not found: $plan"
plan="$(cd "$(dirname "$plan")" && pwd -P)/$(basename "$plan")"
# Commit scope: derive from the repo dir basename (override with CODING_COMMIT_SCOPE).
SCOPE="${CODING_COMMIT_SCOPE:-$(basename "$repo")}"

BUILD_CMD="${CODING_BUILD_CMD:-}"
WORKTREE=1
WORKTREE_EXPLICIT=0
IN_PLACE=0
SETUP_SET=0
BASE_SET=0
ALLOW_STALE_BASE=0
SETUP=""
BASE_REF=""
pass_args=()
task_ids=()
while [ $# -gt 0 ]; do
  case "$1" in
    --pass-env=*|--pass-env-gate=*) set -- "${1%%=*}" "${1#*=}" "${@:2}" ;;
  esac
  case "$1" in
    --pass-env|--pass-env-gate)
      [ $# -ge 2 ] || usage_error "$1 needs a value"
      pass_scope=agent
      [ "$1" != --pass-env-gate ] || pass_scope=gate
      worker_env_add_pass "$pass_scope" "$2" || usage_error 'invalid environment name'
      pass_args+=("$1" "$2")
      shift 2 ;;
    --build-cmd|--setup|--base|--recall-project)
      [ $# -ge 2 ] || usage_error "$1 needs a value"
      case "$1" in
        --build-cmd) BUILD_CMD="$2" ;;
        --setup) SETUP="$2"; SETUP_SET=1 ;;
        --base) BASE_REF="$2"; BASE_SET=1 ;;
        --recall-project) printf 'coding-build-phase: recall is retired; the flag is accepted and ignored.\n' >&2 ;;
      esac
      shift 2 ;;
    --worktree) WORKTREE_EXPLICIT=1; shift ;;
    --in-place) IN_PLACE=1; shift ;;
    --allow-stale-base) ALLOW_STALE_BASE=1; shift ;;
    --no-recall) shift ;;
    --*) usage_error "unknown option: ${1%%=*}" ;;
    *) task_ids+=("$1"); shift ;;
  esac
done
if [ "$IN_PLACE" -eq 1 ]; then
  [ -z "${CODING_DISPATCH_WORKTREE:-}" ] || usage_error '--in-place conflicts with CODING_DISPATCH_WORKTREE; use env -u CODING_DISPATCH_WORKTREE'
  [ "$WORKTREE_EXPLICIT" -eq 0 ] && [ "$SETUP_SET" -eq 0 ] && [ "$BASE_SET" -eq 0 ] && [ "$ALLOW_STALE_BASE" -eq 0 ] || usage_error '--in-place conflicts with worktree options'
  WORKTREE=0
fi
[ -n "$BUILD_CMD" ] || usage_error '--build-cmd "<cmd>" required (or set CODING_BUILD_CMD); no stack auto-detect'
[ "${#task_ids[@]}" -gt 0 ] || usage_error 'no task-ids given'
# Clear repository redirects even when full environment inheritance is requested.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_PREFIX
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null)
env_init_rc=0
worker_env_init || env_init_rc=$?
case "$env_init_rc" in
  0) ;;
  2) usage_error 'invalid environment configuration' ;;
  *) usage_error 'Perl unusable for the scrub' ;;
esac
scrub_run gate -- git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || usage_error "not a git repo: $repo"
refuse_if_review_pinned "$repo"
_phase_default_timeout="$([ "$agent" = agy ] && echo 25m || echo 20m)"
DISPATCH="${CODING_BUILD_PHASE_DISPATCH:-$SCRIPT_DIR/coding-dispatch.sh}"
[ -z "${CODING_BUILD_PHASE_DISPATCH:-}" ] || printf 'coding-build-phase: test-only dispatch override: %s\n' "$DISPATCH" >&2
CALLER_NAMED=0
[ -z "${CODING_DISPATCH_WORKTREE:-}" ] || CALLER_NAMED=1
CREATED=0
CHANGED=0
WT_DIR=""
if [ "$WORKTREE" -eq 1 ]; then
  CODING_DISPATCH_WORKTREE="${CODING_DISPATCH_WORKTREE:-phase-$(basename "$repo")-$(date +%Y%m%d%H%M%S)-$$}"
  export CODING_DISPATCH_WORKTREE
  _repo_root="$(scrub_run gate -- git -C "$repo" rev-parse --show-toplevel)"
  snapshot_layout "$_repo_root" "$CODING_DISPATCH_WORKTREE"
  WT_DIR="$SNAPSHOT_PATH"
  if [ "$CALLER_NAMED" -eq 0 ] && [ ! -e "$WT_DIR" ] && ! scrub_run gate -- git -C "$repo" show-ref --verify --quiet "refs/heads/$CODING_DISPATCH_WORKTREE"; then CREATED=1; fi
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/coding-build-phase.XXXXXX")" || usage_error "cannot create temporary directory"
trap 'rm -rf "$tmp"' EXIT
interrupted=0
dispatch_pid=""

tid="${task_ids[0]}"
handle_phase_signal() {
  interrupted=1
  if [ -n "$dispatch_pid" ]; then
    kill -TERM "$dispatch_pid" 2>/dev/null || :
  fi
}
trap handle_phase_signal HUP INT TERM

# extract_task <id>: print the plan block from "### Task <id>:" up to (not incl.) the next
# "### Task " or level-2 heading, so a plan's closing sections never reach the worker
# (vinnyp/foundry#261). Anchored colon distinguishes 13 from 13b. A "## " line inside a code fence
# is task content, not a heading: plans quote whole documents. Only "### Task " ignores fence
# state, so an unclosed fence or heredoc still stops at the next task. A heredoc opened inside a
# fence hides what follows up to its end word: a quoted document's own fences and headings are not
# the plan's. Detection leans towards opening, because a missed heredoc cuts a task mid-document
# while a false one leaks later sections up to the next task, and warns. A quoted or backslashed word
# opens at any spacing; a bare word needs a blank before "<<" and, after any blank, upper case, so
# "a << b" reads as a shift. Both ways a section can be lost or leak are reported on stderr: the
# heading that stopped a block, and a block ending inside an open fence or heredoc.
extract_task() {
  awk -v t="^### Task ${1}:" -v id="$1" '
    $0 ~ t {f=1; print; next}
    f && /^### Task / {exit}
    f && heredoc != "" {
      line=$0; sub(/\r$/, "", line); sub(/^[ \t]+/, "", line)
      if (line == heredoc) heredoc=""
      print; next
    }
    f && /^ ? ? ?(```|~~~)/ {
      line=$0; sub(/^ +/, "", line)
      match(line, /^(`+|~+)/); mark=substr(line, 1, RLENGTH); rest=substr(line, RLENGTH + 1)
      if (fence == "") {
        if (mark !~ /^`/ || rest !~ /`/) fence=mark
      } else if (substr(mark, 1, 1) == substr(fence, 1, 1) && length(mark) >= length(fence) && rest ~ /^[ \t\r]*$/) {
        fence=""
      }
    }
    f && fence != "" && /<</ && !/^[ \t]*#/ {
      line=$0; gsub(/<<</, "", line)
      if (match(line, /<<-?[ \t]*(\047[^\047]+\047|"[^"]+"|\\[A-Za-z_][A-Za-z0-9_]*)/) ||
          match(line, /[ \t]<<-?[A-Za-z_][A-Za-z0-9_]*([ \t]|\r?$)/) ||
          match(line, /[ \t]<<-?[ \t]+[A-Z_][A-Z0-9_]*([ \t]|\r?$)/)) {
        word=substr(line, RSTART, RLENGTH)
        sub(/^[ \t]*<<-?[ \t]*/, "", word); sub(/[ \t\r]+$/, "", word); gsub(/[\047"\\]/, "", word)
        heredoc=word
      }
    }
    f && fence == "" && /^## / {
      line=$0; sub(/\r$/, "", line)
      print "coding-build-phase: task " id " stops at heading: " line > "/dev/stderr"
      exit
    }
    f {print}
    END {
      if (heredoc != "") print "coding-build-phase: task " id " ends inside a heredoc that never reached " heredoc ": a quoted ### Task line may have cut it short, or later sections may have reached the worker; check the plan" > "/dev/stderr"
      else if (fence != "") print "coding-build-phase: task " id " ends inside an open code fence, so later sections may have reached the worker; check the plan for a stray fence" > "/dev/stderr"
    }
  ' "$plan"
}

# extract_preamble: print the plan text above the first "### Task " heading — the plan's
# Goal, spec path and Global Constraints, which no task block carries (vinnyp/foundry#237).
# In worker banners, remove driver instructions but preserve spec references and
# other worker guidance. Frontmatter is metadata, not worker context.
extract_preamble() {
  awk '
    function filter_line(line) {
      if (line ~ /^>/ && !quote) banner=(line ~ /^> \*\*For [Aa]gentic workers/)
      quote=(line ~ /^>/)
      if (!quote) banner=0
      if (banner && line ~ /REQUIRED SUB-SKILL|superpowers:|Executed unattended|coding-build-phase.sh|reaches the coding agent/) {
        # Rescue every reference on the dropped line, independent of prose casing.
        for (key in seen) delete seen[key]
        rest=line
        while (match(rest, /\[\[[^]]+\]\]/)) {
          token=substr(rest, RSTART, RLENGTH)
          if (!seen[token]++) print "> Spec: " token
          rest=substr(rest, RSTART + RLENGTH)
        }
        rest=line
        while (match(rest, /[^][()<>*"\047`[:space:]]+\.md(#[^][()<>*"\047`[:space:]]*)?/)) {
          token=substr(rest, RSTART, RLENGTH)
          rest=substr(rest, RSTART + RLENGTH)
          sub(/#.*/, "", token)
          if (token ~ /\// && !seen[token]++) print "> Spec: " token
        }
        return
      }
      print line
    }
    {sub(/\r$/, "")}
    NR == 1 && $0 == "---" {frontmatter=1; buffered=$0; next}
    frontmatter {
      if ($0 == "---") {frontmatter=0; buffered=""; next}
      if ($0 ~ /^### Task /) exit
      buffered=buffered ORS $0
      next
    }
    /^### Task / {exit}
    {filter_line($0)}
    END {
      if (buffered != "") {
        count=split(buffered, lines, ORS)
        for (i=1; i<=count; i++) filter_line(lines[i])
      }
    }
  ' "$plan"
}
PLAN_CONTEXT_MAX="${CODING_BUILD_PLAN_CONTEXT_MAX:-12000}"
case "$PLAN_CONTEXT_MAX" in ''|*[!0-9]*) echo "PHASE=error: CODING_BUILD_PLAN_CONTEXT_MAX must be a whole number of characters"; exit 2 ;; esac
PLAN_CONTEXT_MAX=$((10#$PLAN_CONTEXT_MAX))
[ "$PLAN_CONTEXT_MAX" -gt 0 ] || { echo "PHASE=error: CODING_BUILD_PLAN_CONTEXT_MAX must be a positive whole number of characters"; exit 2; }
plan_context="$(extract_preamble)"
# Whitespace-only preamble = no plan context block at all.
case "$plan_context" in *[![:space:]]*) ;; *) plan_context="" ;; esac
plan_context_note=""
if [ "${#plan_context}" -gt "$PLAN_CONTEXT_MAX" ]; then
  plan_context_note="[plan context truncated: first $PLAN_CONTEXT_MAX of ${#plan_context} characters shown — read the full plan at $plan]"
  echo "WARNING: ${plan_context_note#\[}" | sed 's/]$//'
  plan_context="${plan_context:0:$PLAN_CONTEXT_MAX}"
fi

strip_fences() {
  awk '
    /^```/ { in_fence = !in_fence; next }
    !in_fence { print }
  '
}

json_string() {
  jq -Rs .
}

check_task_head() {
  local dir="$1" tid="$2" ref
  ref=$(scrub_run gate -- git -C "$dir" symbolic-ref -q HEAD) || ref=detached
  [ "$ref" = "refs/heads/$CODING_DISPATCH_WORKTREE" ] || {
    echo "✗ Task $tid commit failed: HEAD is $ref; expected refs/heads/$CODING_DISPATCH_WORKTREE"; return 1;
  }
}

# A successful dispatch can leave changes, commit them itself, or do nothing.
commit_task_if_changed() {
  local dir="$1" subject="$2" tid="$3" pre_head="$4" head status gated staged paths
  if [ ! -d "$dir" ]; then
    echo "✓ Task $tid made no changes"
    return 0
  fi
  status=$(scrub_run gate -- git -C "$dir" status --porcelain --untracked-files=all -- :/) || {
    echo "✗ Task $tid commit failed: git status failed"; return 1;
  }
  if [ "$WORKTREE" -eq 0 ] && [ -n "$status" ]; then
    echo "✗ Task $tid commit failed: changes remain after in-place dispatch: $status"
    return 1
  fi
  if [ "$WORKTREE" -eq 1 ]; then
    check_task_head "$dir" "$tid" || return 1
  fi
  if [ "$WORKTREE" -eq 1 ]; then
    gated=$(sed -n 's/^DISPATCH_EVIDENCE .* snapshot=\([^ ]*\).*/\1/p' "$tmp/dispatch.out" | tail -n 1)
    if [ -n "$status" ] || { [ -n "$gated" ] && [ "$gated" != none ]; }; then
      [ "$gated" != none ] || gated=HEAD
      gated=$(scrub_run gate -- git -C "$dir" rev-parse --verify "${gated}^{tree}") || {
        echo "✗ Task $tid commit failed: missing gated tree"; return 1;
      }
      if [ -z "$status" ] && [ "$(scrub_run gate -- git -C "$dir" rev-parse 'HEAD^{tree}')" != "$gated" ]; then
        paths=$(scrub_run gate -- git -C "$dir" diff --no-renames --name-only HEAD "$gated" -- :/) || paths='paths unavailable'
        echo "✗ Task $tid commit failed: HEAD differs from gated tree: $paths"
        return 1
      fi
    fi
  fi
  if [ -n "$status" ]; then
    scrub_run gate -- git -C "$dir" add -A || { echo "✗ Task $tid commit failed: git add failed"; return 1; }
    staged=$(scrub_run gate -- git -C "$dir" write-tree) || { echo "✗ Task $tid commit failed: git write-tree failed"; return 1; }
    if [ "$staged" != "$gated" ]; then
      paths=$(scrub_run gate -- git -C "$dir" diff --cached --no-renames --name-only "$gated" -- :/) || paths='paths unavailable'
      scrub_run gate -- git -C "$dir" reset -q || { echo "✗ Task $tid commit failed: could not unstage $paths"; return 1; }
      echo "✗ Task $tid commit failed: paths differ from gated tree: $paths; worker staging was reset; ignore gate outputs or remove them in the gate"
      return 1
    fi
    check_task_head "$dir" "$tid" || return 1
    scrub_run gate -- git -C "$dir" commit -q -m "$subject" || { echo "✗ Task $tid commit failed"; return 1; }
    head=$(scrub_run gate -- git -C "$dir" rev-parse HEAD) || return 1
    if [ "$(scrub_run gate -- git -C "$dir" rev-parse 'HEAD^{tree}')" != "$gated" ]; then
      paths=$(scrub_run gate -- git -C "$dir" diff --no-renames --name-only "$gated" HEAD -- :/) || paths='paths unavailable'
      echo "✗ Task $tid commit failed: commit $head is not the gated tree: $paths"
      return 1
    fi
    echo "✓ Task $tid committed ($(scrub_run gate -- git -C "$dir" rev-parse --short HEAD))"
  else
    head="$(scrub_run gate -- git -C "$dir" rev-parse HEAD)"
    if [ "$head" != "$pre_head" ]; then
      echo "✓ Task $tid committed by the worker ($(scrub_run gate -- git -C "$dir" rev-parse --short HEAD))"
    else
      echo "✓ Task $tid made no changes"
    fi
  fi
}

kind_code() {
  # The phase historically accepts an unknown kind as an empty successful lookup.
  result_kind_code "$1" || :
}
phase_branch() {
  if [ "$WORKTREE" -eq 1 ]; then
    if scrub_run gate -- git -C "$repo" show-ref --verify --quiet "refs/heads/$CODING_DISPATCH_WORKTREE"; then printf '%s\n' "$CODING_DISPATCH_WORKTREE"; else echo none; fi
  else scrub_run gate -- git -C "$repo" symbolic-ref --quiet --short HEAD || scrub_run gate -- git -C "$repo" rev-parse HEAD; fi
}
cleanup_worktree() {
  local gd base status count
  [ "$WORKTREE" -eq 1 ] && [ "$CREATED" -eq 1 ] && [ "$CHANGED" -eq 0 ] && [ -d "$WT_DIR" ] || return 0
  case "${kind:-}" in rejected|build-unverified) return 0 ;; esac
  local rescues
  rescues=$(scrub_run gate -- git -C "$repo" for-each-ref --format='%(refname)' "refs/coding-dispatch/rescue/$CODING_DISPATCH_WORKTREE/") || return 0
  [ -z "$rescues" ] || return 0
  gd=$(scrub_run gate -- git -C "$WT_DIR" rev-parse --absolute-git-dir) || return 0
  [ ! -e "$gd/locked" ] && [ -f "$gd/coding-dispatch/base" ] || return 0
  if scrub_run gate -- git -C "$repo" show-ref --verify --quiet "refs/coding-dispatch/snapshots/$CODING_DISPATCH_WORKTREE"; then return 0; fi
  base=$(cat "$gd/coding-dispatch/base") || return 0
  status=$(scrub_run gate -- git -C "$WT_DIR" status --porcelain --untracked-files=all -- :/) || return 0
  [ -z "$status" ] || return 0
  count=$(scrub_run gate -- git -C "$WT_DIR" rev-list --count "$base..HEAD") || return 0
  [ "$count" = 0 ] || return 0
  if scrub_run gate -- git -C "$repo" worktree remove "$WT_DIR" >&2; then
    count=$(scrub_run gate -- git -C "$repo" rev-list --count "$base..refs/heads/$CODING_DISPATCH_WORKTREE") || return 0
    [ "$count" != 0 ] || scrub_run gate -- git -C "$repo" branch -D "$CODING_DISPATCH_WORKTREE" >&2
  fi
  return 0
}
stop_phase() {
  trap '' HUP INT TERM
  local tid="$1" kind="$2" reason="$3" path=none branch prefix=stopped-at code
  cleanup_worktree
  branch="$(phase_branch)"
  if [ "$WORKTREE" -eq 1 ] && [ -d "$WT_DIR" ]; then path="$WT_DIR"; fi
  case "$kind" in
    unavailable)
      echo "✗ Task $tid BLOCKED: agent unavailable (capacity/rate limit) — per AGENTS.md, finish this task locally, then resume the phase at the next task."
      prefix=blocked-unavailable ;;
    refused)
      [ -z "${stop_note:-}" ] || printf '%s\n' "$stop_note" >&2
      echo "PHASE=refused: review pin active on $repo" >&2 ;;
    *) echo "✗ Task $tid FAILED. Stopping phase — Opus takes this task." ;;
  esac
  if [ "$kind" != refused ]; then
    [ -z "${stop_note:-}" ] || printf '%s\n' "$stop_note"
    echo "PHASE=$prefix:$tid kind=$kind reason=$reason branch=$branch worktree=$path"
  fi
  code="$(kind_code "$kind")"
  exit "$code"
}
# Both attempts use the same dispatch contract and result validation.
run_attempt() {
  args=("$agent" "$repo" "$pf" "$BUILD_CMD" ${pass_args[@]+"${pass_args[@]}"})
  if [ "$WORKTREE" -eq 1 ]; then
    args+=(--worktree)
    task_dir="$WT_DIR"
    pre_head="$(scrub_run gate -- git -C "$repo" rev-parse --verify "refs/heads/$CODING_DISPATCH_WORKTREE" 2>/dev/null || scrub_run gate -- git -C "$repo" rev-parse HEAD)"
  else
    args+=(--in-place --commit-subject "$commit_subject")
    task_dir="$repo"
    pre_head="$(scrub_run gate -- git -C "$repo" rev-parse HEAD)"
  fi
  if [ "$FIRST" -eq 1 ]; then
    [ "$SETUP_SET" -eq 0 ] || args+=(--setup "$SETUP")
    [ "$BASE_SET" -eq 0 ] || args+=(--base "$BASE_REF")
    [ "$ALLOW_STALE_BASE" -eq 0 ] || args+=(--allow-stale-base)
    FIRST=0
  fi
  [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
  # Explicit stdin preserves the foreground invocation's input for overrides too.
  CODING_DISPATCH_TIMEOUT="${CODING_DISPATCH_TIMEOUT:-$_phase_default_timeout}" "$DISPATCH" "${args[@]}" <&0 > "$tmp/dispatch.out" &
  dispatch_pid=$!
  [ "$interrupted" -eq 0 ] || kill -TERM "$dispatch_pid" 2>/dev/null || :
  # A trap interrupts wait before the child exits. Keep waiting through signals;
  # dispatch owns its timeout, so no other pid or process group is signalled here.
  while :; do
    wait "$dispatch_pid"
    _dispatch_rc=$?
    kill -0 "$dispatch_pid" 2>/dev/null || break
  done
  dispatch_pid=""
  cat "$tmp/dispatch.out"
  [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
  result="$(tail -n 1 "$tmp/dispatch.out")"
  kind=error reason=no-result
  if [[ "$result" =~ ^DISPATCH_RESULT\ kind=([a-z-]+)\ reason=([a-z-]+)$ ]]; then
    candidate="${BASH_REMATCH[1]}"
    candidate_reason="${BASH_REMATCH[2]}"
    code="$(kind_code "$candidate")"
    if [ -n "$code" ] && [ "$_dispatch_rc" -eq "$code" ]; then kind="$candidate"; reason="$candidate_reason"; fi
  fi
}

worker_stopped() {
  LC_ALL=C perl -ne '$found=1 if /^WORKER\| [\s\d.()+>#*_\-]*(?:STOPPED|BLOCKED|NEEDED)[*_]*:/i; END { exit !$found }' "$tmp/dispatch.out"
}

silent_stop() {
  local message fail gd head branch status names common patch_dir expected_dir
  retry_patch=none
  # Worktree retries only.
  [ "$kind" = unfinished ] && [ "$reason" = no-marker ] &&
    [ "$WORKTREE" -eq 1 ] && [ "$interrupted" -eq 0 ] || return 1
  message=$(sed -n '/^WORKER_MESSAGE /p' "$tmp/dispatch.out") || return 1
  case "$message" in
    'WORKER_MESSAGE none') ;;
    *) [[ "$message" =~ ^WORKER_MESSAGE\ bytes=([0-9]+)\ shown=([0-9]+)$ ]] || return 1
       # Bound decimal strings before arithmetic, including leading zeroes.
       LC_ALL=C perl -e 'exit !($ARGV[0] <= 8000 && $ARGV[1] <= $ARGV[0])' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" || return 1 ;;
  esac
  fail=$(sed -n '/^DISPATCH=fail:/p' "$tmp/dispatch.out" | tail -n 1) || return 1
  case "$fail" in *'possible limit, not confirmed'*) return 1 ;; esac
  retry_base=$(sed -n 's/^DISPATCH_EVIDENCE .* base=\([^ ]*\).*/\1/p' "$tmp/dispatch.out") || return 1
  [[ "$retry_base" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
  [ -d "$WT_DIR" ] || return 1
  gd=$(snapshot_git -c core.fsmonitor=false -C "$WT_DIR" rev-parse --absolute-git-dir) || return 1
  [ ! -e "$gd/locked" ] || return 1
  branch=$(snapshot_git -c core.fsmonitor=false -C "$WT_DIR" symbolic-ref --quiet HEAD) || return 1
  [ "$branch" = "refs/heads/$CODING_DISPATCH_WORKTREE" ] || return 1
  head=$(snapshot_git -c core.fsmonitor=false -C "$WT_DIR" rev-parse HEAD) || return 1
  [ "$head" = "$retry_base" ] || return 1
  status=$(scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$WT_DIR" status --porcelain --untracked-files=all -- :/) || return 1
  # NUL paths keep unusual filenames from bypassing the ignore-file guard.
  names=$( { scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$WT_DIR" diff --no-renames --name-only -z HEAD -- :/ &&
    scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$WT_DIR" ls-files --others --exclude-standard -z -- :/; } |
    perl -0ne 'chomp; if (m{(?:^|/)\.gitignore\z}i) { print "ignore" }') || return 1
  [ -z "$names" ] || return 1
  case "$fail" in
    'DISPATCH=fail: empty diff (agent changed nothing'*) [ -z "$status" ] || return 1 ;;
    *'; patch: '*.patch)
      retry_patch=${fail##*; patch: }
      [ -f "$retry_patch" ] && [ ! -L "$retry_patch" ] && [ -s "$retry_patch" ] || return 1
      common=$(snapshot_git -c core.fsmonitor=false -C "$repo" rev-parse --git-common-dir) || return 1
      case "$common" in /*) ;; *) common="$repo/$common" ;; esac
      expected_dir=$(cd "$common/coding-dispatch-fail-patches" && pwd -P) || return 1
      patch_dir=$(cd "$(dirname "$retry_patch")" && pwd -P) || return 1
      [ "$patch_dir" = "$expected_dir" ] || return 1 ;;
    *) return 1 ;;
  esac
}

reset_attempt() {
  local status
  scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -c submodule.recurse=false -C "$WT_DIR" reset -q --hard "$retry_base" &&
    scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -c submodule.recurse=false -C "$WT_DIR" clean -qfd &&
    status=$(scrub_run gate -- git --no-optional-locks -c core.hooksPath=/dev/null -c core.fsmonitor=false -C "$WT_DIR" status --porcelain --untracked-files=all -- :/) &&
    [ -z "$status" ]
}
FIRST=1

# Validate and capture every task before the first worker can run.
task_bodies=()
for tid in "${task_ids[@]}"; do
  body="$(extract_task "$tid")"
  [ -n "$body" ] || usage_error "Task $tid not found in plan"
  task_bodies+=("$body")
done
task_index=0
for tid in ${task_ids[@]+"${task_ids[@]}"}; do
  [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
  body=${task_bodies[$task_index]}
  task_index=$((task_index + 1))
  pf="$tmp/task-$tid.prompt"
  {
    cat <<'RULES'
You are implementing ONE task from an implementation plan. Do every required step of the
task below. Read this whole prompt and check the task's prerequisites before you edit.
Write the test(s) first, then the implementation.

1. FILES YOU MAY CHANGE. You may read any file. You may change only the files below. They
   are what the ground rules above call your task's "declared files".
   a. A file the task names for a change, in its file list or in a required step. A folder
      or pattern in the file list covers the files in it. "Possibly modify" means: change
      it if the work needs it. A file that is marked read-only or "do not modify", or
      mentioned only to read, run or copy from, is not included.
   b. A file or folder for which the plan's shared introduction requires or permits a
      change. Make only that change, and only if it is addressed to this task or to every
      task, or a required step or check of this task needs it. A list of files the plan
      will touch is not permission.
   c. A new test file, where the repository keeps tests for that kind of code. If the
      existing test file is not one you may change, put your tests in a new file.
   d. A new support file this task needs, in the same folder as a file covered by a.
   If the plan forbids changing a file, or gives that change to another task, b, c and d
   do not apply to it. If one instruction requires a change without giving it to another
   task, and another instruction in the plan forbids this task to make it, that is a
   conflict: stop under rule 5. A file list that leaves out a file covered by a step or by b
   is incomplete, not a prohibition. Git-ignored output from commands you run is not a change.

2. DO IT OR REPORT IT. Never leave out a required edit silently. If the shared introduction
   requires an edit but names no task, and your task neither needs it nor forbids it, leave
   it and list it under NOTES as LEFT UNDONE. Skip steps marked (optional) or "NOT wired by default".
   Add no dependency that the required steps do not need.

3. IF THE PLAN'S CODE DOES NOT WORK. Use the plan's code as given. If it fails, make the
   smallest change, in files you may change, that gives the result the plan asks for, and
   list it under NOTES. Keep the names, interfaces and values the plan states. If the plan
   requires the failing method itself, stop. Never weaken, skip or delete a check, and
   never change what an existing check accepts, unless the task tells you to.

4. BUILD GATE. Before you finish, run this command in the foreground and fix the failures
RULES
    printf '   your work caused: %s\n' "$BUILD_CMD"
    cat <<'RULES'
   It is this task's own gate, not the "long gate" in the ground rules, so you do run it.
   If your environment forbids it or cuts it off, say so under NOTES. That alone is not a
   reason to stop, because the driver runs the gate again after you. If it runs and still
   fails, the task has not succeeded.

5. WHEN TO STOP. Stop only if one of these is true after you apply rules 1-4:
   - Two instructions cannot both be followed: stop and report the conflict.
   - A required step or check needs a change that rule 1 does not allow, or needs something
     that does not exist yet and that a different task is meant to create.
   - The plan or a project rules file says to stop in a certain case, and that case is true.
   - A tool, version, environment variable, credential or service the task needs is missing.
     Do not install, switch or invent one unless a required step tells you to.
   - You cannot tell which part of the task is yours. A detail the task leaves open is not a
     reason to stop: make a sensible choice and list it under NOTES.
   - You cannot get a required check, or the build gate, to pass within these rules.
   Missing or stale build output is not a missing prerequisite if the project already has a
   command that produces it. Run that command and continue, unless it installs packages or
   changes tracked files that rule 1 does not allow, or the plan says to stop for that
   output by name.
   Before you stop, look through the rest of the task for other blockers. Leave your
   finished edits in place.

6. FINAL MESSAGE. The task has succeeded only if every required step is done and every
   required check passes, apart from a gate your environment would not run.
   If it succeeded, end with:
     NOTES: each file added under 1c or 1d; each change from the plan's code; each detail you
     chose; each edit LEFT UNDONE; or "none".
   If you stopped, do not write the completion marker, and end with:
     DONE: what is finished, and which checks pass.
     STOPPED: every blocker, quoting the instruction or error that caused each one.
     NEEDED: for each blocker, the exact file permission, plan change, value or tool that
     would let this task finish. For a file, give the line to add to the plan:
     Possibly modify: <path> (<why>)
RULES
    echo
    if [ -n "$plan_context" ]; then
      echo "PLAN CONTEXT (shared by every task — goal, spec and global constraints):"
      echo "This is the plan's shared introduction."
      echo "Any instructions addressed to the orchestrator (which skill to run, how to invoke"
      echo "the build driver) are not for you."
      echo "======================================================================"
      printf '%s\n' "$plan_context"
      [ -z "$plan_context_note" ] || printf '%s\n' "$plan_context_note"
      echo
    fi
    echo "TASK SPEC (verbatim from the plan):"
    echo "======================================================================"
    printf '%s\n' "$body"
  } > "$pf"

  # Lower-case subject: config-conventional's subject-case rejects "Task N" (#242).
  commit_subject="feat($SCOPE): task $tid via $agent"
  echo "════════ dispatching Task $tid → $agent ════════"
  stop_note=""
  run_attempt
  if [ "$WORKTREE" -eq 1 ] && [ "$kind" = unfinished ] && [ "$reason" = no-marker ]; then
    if worker_stopped; then
      stop_note='Retry skipped: worker gave a reason; see WORKER| lines above.'
    elif silent_stop; then
      first_patch=$retry_patch
      [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
      stop_note="Retry interrupted: the tree may be partly reset; first attempt patch=$first_patch"
      if reset_attempt; then
        [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
        printf '\nAn earlier attempt ended without the completion marker and without a reason. Its changes were removed. Do every required step. If you must stop, end with the STOPPED: report.\n' >> "$pf"
        printf 'PHASE_RETRY task=%s attempt=2 reason=no-marker patch=%s\n' "$tid" "$first_patch"
        stop_note="Second attempt failed; first attempt patch=$first_patch"
        run_attempt
        if [ "$kind" = ok ]; then
          stop_note="Second attempt succeeded but its commit failed; first attempt patch=$first_patch"
        fi
      else
        [ "$interrupted" -eq 0 ] || stop_phase "$tid" interrupted signal
        stop_note="Retry stopped: the tree was partly reset; first attempt patch=$first_patch"
      fi
    fi
  fi
  if [ "$kind" != ok ]; then stop_phase "$tid" "$kind" "$reason"; fi
  [ "$reason" = noop ] || CHANGED=1
  commit_task_if_changed "$task_dir" "$commit_subject" "$tid" "$pre_head" || stop_phase "$tid" error commit-failed
  stop_note=""
done

cleanup_worktree
branch="$(phase_branch)"
if [ "$WORKTREE" -eq 1 ] && [ -d "$WT_DIR" ]; then
  echo "PHASE=ok worktree=$WT_DIR branch=$branch tasks=[${task_ids[*]}] — land with: git -C '$repo' merge --ff-only '$branch' && git -C '$repo' worktree remove '$WT_DIR'"
else
  echo "PHASE=ok branch=$branch worktree=none tasks=[${task_ids[*]}]"
fi
