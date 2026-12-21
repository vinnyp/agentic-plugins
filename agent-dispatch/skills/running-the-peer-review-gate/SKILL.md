---
name: running-the-peer-review-gate
description: Capture the dirty baseline before the build when possible. Use after any code build or before committing a non-trivial change/spec to run the tiered peer-review gate consistently across any project — assemble per-persona briefs, dispatch Claude Agent-tool reviewers (with a required different-model agy/codex pass for public PRs), verify-the-reviewer, and keep a review log (a working record — verify where it landed with `review-log-status`) with a disposition table in the caller repo. Use in BUILD mode for a diff (post-build, pre-merge) or DESIGN mode for a spec/design doc (pre-build, the spec gate), or REQUIREMENTS mode for a PRD/requirements doc — one round per invocation; the multi-round PRD loop belongs to the caller — operator-agents:writing-prds, or operator-agents:writing-agent-prds for an agent-audience PRD. Trigger phrases - "run the peer-review gate", "peer-review this build", "review gate", "get peer reviewers on this", "spec gate", "requirements gate", "review this diff before merge", "gate this change".
---

# running-the-peer-review-gate

Runs a **tiered peer-review gate** over a diff or a spec: pick the lenses the change warrants,
brief each one identically, dispatch them, check every finding against the real code, and leave a
review log (a working record — verify where it landed with `review-log-status`).

The mechanical parts — brief assembly, the different-model run, the log scaffold with its
disposition table — are handled by the `review-gate` helper CLI. The **judgment** — which tiers
fire, verify-the-reviewer, commit-then-review — stays here.

This skill writes the review log into the reviewed repo's `docs/agent-reviews/` as a working
record. Some repos ignore that directory; verify its state before claiming it is in a PR. See
[references/review-log-convention.md](references/review-log-convention.md).

**The single source of *who* reviews is the tier reference, not this file.**
[references/peer-review-tiers.md](references/peer-review-tiers.md) defines the tiers (Tier 1 always;
Tier 2 by trigger; Tier 3 by change-shape) and the measurement-lens trigger. This skill points to it
— it does not restate the tier rules. The `review-gate` CLI is persona-agnostic and never decides
who reviews.

## Setup

Build the helper CLI (build-from-source, hash-keyed — needs a Go toolchain; see the plugin README):

```bash
"${CLAUDE_PLUGIN_ROOT}/bin/ensure-review-gate.sh" \
  || echo "review-gate unavailable — install a Go toolchain, then reinstall or re-run the plugin's doctor"
RG="${CLAUDE_PLUGIN_ROOT}/.bin/review-gate"
```

`review-gate` resolves persona bodies from the **installed** `peer-reviewer-agents` plugin
(marketplace `agentic-plugins`) — the same source the Claude Agent tool loads — and stamps the
resolved persona version into every brief and log header, so any skew is visible.

## The phases (judgment flow)

### 1. Resolve mode + target

- **`build`** (post-build, pre-merge): reviews a **diff** — a `--range <base..head>`, and/or paths.
- **`design`** (pre-build, the spec gate): reviews a **spec/design doc** — a `--spec <path>`.
- **`requirements`** (the PRD gate, one round per invocation): reviews a **requirements/PRD
  document** — a `--spec <path>` (pass the OQ results file as a second `--spec` when it exists).
  Persona set: the PRD tier in the tier reference. The multi-round loop (fences, owner
  adjudication, fix passes, delta verification, lock) belongs to the caller —
  `operator-agents:writing-prds`, or `operator-agents:writing-agent-prds` for an agent-audience
  PRD; this skill runs exactly one round: brief → dispatch → verify → log. Before running
  phases 6–7 in this mode, read **Requirements-mode specifics** below.

The mode sets the brief preamble and which input is expected: `design` and `requirements` require
`--spec`, `build` requires `--range`.

### BUILD mode: commit the declared change before briefing

Before starting the task, set the Bash array `DECLARED_PATHS` to the task's declared
repo-relative files, then capture the dirty baseline in the reviewed checkout:

```bash
set -eu
_tmp="${TMPDIR:-/tmp}"
case "$_tmp" in /*) ;; *) echo "TMPDIR must be absolute" >&2; exit 1 ;; esac
BUILD_INPUT_DIR="$(mktemp -d "${_tmp%/}/review-build-inputs.XXXXXX")"
[ -n "$BUILD_INPUT_DIR" ] || exit 1
PATHS_FILE="$BUILD_INPUT_DIR/declared-paths"
PREEXISTING_FILE="$BUILD_INPUT_DIR/preexisting-paths"
[ "${#DECLARED_PATHS[@]}" -gt 0 ] || exit 1
printf '%s\n' "${DECLARED_PATHS[@]}" > "$PATHS_FILE"
"${CLAUDE_PLUGIN_ROOT}/bin/review-build-commit.sh" --baseline "$PREEXISTING_FILE"
printf 'PATHS_FILE=%s\nPREEXISTING_FILE=%s\n' "$PATHS_FILE" "$PREEXISTING_FILE"
```

Both files contain one repo-relative path per line, including both names of renames;
an empty status means an empty preexisting file. Save the printed paths across Bash
calls. Never reconstruct this baseline from status after editing. Do not add foreign
changes to the declared list. Remove this run's input directory after the gate ends.

If no baseline was captured (for example, an agent arrives after the build), omit
`--preexisting-file` from the command below. The helper then refuses every undeclared
dirty path. Declare only work owned by this task, or have its owner clean it; never
commit or remove foreign work to get past the refusal.

After the build, run this from the reviewed checkout on a feature branch:

```bash
BUILD_RESULT="$("${CLAUDE_PLUGIN_ROOT}/bin/review-build-commit.sh" \
  --paths-file "$PATHS_FILE" --preexisting-file "$PREEXISTING_FILE" \
  --message "feat: describe the declared change")" || { rc=$?; printf '%s\n' "$BUILD_RESULT" >&2; exit "$rc"; }
REVIEW_HEAD="$(printf '%s\n' "$BUILD_RESULT" | sed -n 's/^REVIEW_HEAD=//p')"
REVIEW_RANGE="$(printf '%s\n' "$BUILD_RESULT" | sed -n 's/^REVIEW_RANGE=//p')"
[ -n "$REVIEW_HEAD" ] && [ -n "$REVIEW_RANGE" ] || exit 1
RANGE="$REVIEW_RANGE"
```

The helper stages and commits only declared changes, refuses preexisting dirty declared
paths and undeclared changes, and never pushes. Pass `--base <rev>` if no default base
resolves. Fix a refusal before reviewing; do not bypass it by editing a brief.
Use `REVIEW_RANGE` for every build `brief --range` and `REVIEW_HEAD` for
`cross-model --expect-head`. Save these values for subsequent Bash calls.
Scaffold the log before dispatch with `"$RG" log-new --topic <slug> --mode build
--persona peer-code-reviewer --persona peer-test-reviewer`; set `LOG` to its emitted path.
On a public repo this log must be local and git-ignored. Before launching, with
`LOG` set to the repo-relative log path, run:

```bash
printf '/%s\n' "$LOG" >> "$(git rev-parse --git-path info/exclude)"
log_rc=0
log_state=$("${CLAUDE_PLUGIN_ROOT}/bin/review-log-status" "$LOG") || log_rc=$?
[ "$log_rc" -eq 4 ] && [ "${log_state%% *}" = ignored ] || exit 1
```
 If a design round already
created it, reuse that log instead. Assemble the briefs and their preambles below,
then launch with `--log "$LOG"`; no hand edits to generated briefs are needed.

### 2. Select personas per the tier reference — and RECORD the choice

Read [references/peer-review-tiers.md](references/peer-review-tiers.md) and select:

- **Tier 1 — always in `build` mode:** `peer-code-reviewer` + `peer-test-reviewer` (no discretion).
  These review a diff and its green suite, so they apply in `build` mode only — see the
  requirements-mode PRD tier for the retargeted exception. **In `design` mode
  the baseline is instead the spec-gate checks plus `peer-staff-software-engineer-reviewer` on the
  spec or plan** (end-to-end soundness — no discretion), with the Tier-3 lenses the spec warrants
  stacked on top (architecture for a structural design) — there is no diff for the Tier-1 pair to review.
- **Tier 2 — by trigger:** security / privacy / database (at a release door) / plan (unattended) /
  Apps Script (alongside `peer-code-reviewer`) —
  and the **measurement-lens trigger**: a measurement-shaped change (a new or changed gate,
  threshold, metric, or verdict, or what a check proves) pulls in a measurement-methodology lens. If you are unsure whether
  a trigger fires, **it fires.**
- **Tier 3 — by change-shape:** architecture / performance / interface / reliability / devops /
  release / standards / retrieval / the product lenses, per the reference.

**State which Tier-2 and Tier-3 lenses ran and why (or why none applied).** The choice is yours, but
it is **recorded, not silent** — it goes in the log header (Phase 7).

For a measurement-shaped change, before the build: write a short design note (what each verdict means, how a failure is attributed to its cause, what each check proves and does not prove, and the known false-pass and false-fail routes), then run the gate in **design** mode on that note with the measurement lens, and build only after that round resolves (no Blocker/Major remains). The note also states what the check emits when it could not evaluate its subject (never PASS), and the positive control or known-verdict set that shows it can fire.

The note lives as the `## Round 1 (design)` section of the change's single review log; later build rounds append `## Round N` and never re-run `log-new`. Create the log with `log-new --design-round "Round 1 (design)"`; a measurement-shaped change logged with `--design-round none` is a recorded deviation and must state its reason in the log.

The log header's `**Design round:**` field, written by `log-new --design-round`, records which round reviewed the design note.

### 3. Build briefs

Create one directory per gate run, before writing any brief:

```bash
_tmp="${TMPDIR:-/tmp}"
case "$_tmp" in /*) ;; *) echo "TMPDIR must be absolute" >&2; exit 1 ;; esac
BRIEF_DIR="$(mktemp -d "${_tmp%/}/review-briefs.XXXXXX")" && [ -n "$BRIEF_DIR" ] || exit 1
printf '%s\n' "$BRIEF_DIR"
```

Each Bash call is a fresh shell, so print `$BRIEF_DIR` and re-assign `BRIEF_DIR=<that literal path>` at the top of every later call (briefs, preamble snippet, cross-model, cleanup).

This run owns `$BRIEF_DIR`. Remove it with step 8 before the run ends, on every exit path: finished,
halted at a Blocker, a re-dispatch abandoned, or the gate stopped early.

One brief per persona. For the Claude route, omit the persona body (the subagent auto-loads it);
for the different-model route, include it:

```bash
# Claude Agent-tool route (default) — persona body omitted:
"$RG" brief --persona peer-code-reviewer --mode build --for claude \
  --range "$RANGE" --source path/to/contract.go --what "<what the change should do>" > "$BRIEF_DIR"/brief-code.md

# Different-model route — persona body prepended:
"$RG" brief --persona peer-code-reviewer --mode build --for cross-model \
  --range "$RANGE" --source path/to/contract.go --what "..." > "$BRIEF_DIR"/brief-code-xm.md
```

For `design` mode, pass `--spec <path>` instead of `--range`. The closing (the "return exactly this
structure" instruction plus the file:line clause) comes from the shared template — do not hand-write
it.

**Context that is not a path goes in `--what`.** Some lenses need runtime facts no file in the repo
carries — the clearest case is `peer-apps-script-reviewer`, whose highest-value check is the web-app
deployment posture (`executeAs` x `access`), which for an editor-deployed web app is deployment-time
state absent from `appsscript.json`. Pass the manifest as a `--source` and put the rest in `--what`:

```bash
"$RG" brief --persona peer-apps-script-reviewer --mode build --for claude \
  --range "$RANGE" --source appsscript.json \
  --what "<what the change should do>. Deployment: web app, executeAs=USER_DEPLOYING, access=ANYONE; 2 installable triggers installed by the sheet owner; ~40k rows/run"
```

This is a documented workaround, not a designed slot — `review-gate brief` has no `--context` flag
yet. A lens not given these facts must report them unverified rather than infer them.

**Every brief carries the dispatch preamble.** Before dispatching, concatenate the block from
[../../docs/dispatch-preamble.md](../../docs/dispatch-preamble.md) onto the top of each brief file —
both routes, every persona. It is concatenated, not cited: a reviewer who is only pointed at a rule
is the shape that left two correct rules unreachable.

```bash
# BRIEF_DIR guard:start
GUARD_OK=0
refuse_brief_dir() {
  echo 'preamble: BRIEF_DIR must be an absolute, non-symlink directory named review-briefs.*; no brief was changed; nothing was removed' >&2
  exit 1
}
[ -n "${BRIEF_DIR:-}" ] || refuse_brief_dir
case "$BRIEF_DIR" in /*) ;; *) refuse_brief_dir ;; esac
[ -d "$BRIEF_DIR" ] && [ ! -L "$BRIEF_DIR" ] || refuse_brief_dir
case "${BRIEF_DIR##*/}" in review-briefs.?*) ;; *) refuse_brief_dir ;; esac
case "$BRIEF_DIR" in */../*|*/..|*/./*|*/.) refuse_brief_dir ;; esac
case "$BRIEF_DIR" in *[\*\?\[]*) refuse_brief_dir ;; esac
GUARD_OK=1
# BRIEF_DIR guard:end
PRE="${CLAUDE_PLUGIN_ROOT:-}/docs/dispatch-preamble.md"
TOK='{{DIRTY_PATHS}}'
SUF=".tmp.$$"
NOTE='no brief was changed'
die() { [ "${GUARD_OK:-0}" != 1 ] || rm -f -- "$BRIEF_DIR"/brief-*.md"$SUF"; echo "preamble: $1; $NOTE" >&2; exit 1; }
STATUS="$(git status --porcelain)" || die "git status failed"
DIRTY="$(printf '%s\n' "$STATUS" | sed -n 's/^...\(.*\)$/`\1`/p' | paste -sd ' ' -)"
[ -n "$DIRTY" ] || DIRTY='none'
BLOCK="$(sed -n '/<!-- PREAMBLE:START -->/,/<!-- PREAMBLE:END -->/p' "$PRE" | sed '1d;$d')"
[ -n "$BLOCK" ] || die "no preamble block in $PRE"
case "$BLOCK" in *"$TOK"*) ;; *) die "the preamble block has no dirty-paths token" ;; esac
HEAD=${BLOCK%%"$TOK"*}
TAIL=${BLOCK#*"$TOK"}
RENDERED="$HEAD$DIRTY$TAIL"
case "$RENDERED" in *"$TOK"*) die "the preamble still carries the dirty-paths token" ;; esac
FIRST="$(printf '%s\n' "$RENDERED" | sed -n 1p)"
for b in "$BRIEF_DIR"/brief-*.md; do
  [ -f "$b" ] || die "no brief matched"
  CURRENT="$(cat "$b")" || die "could not read $b"
  case "$CURRENT" in "$RENDERED"*) continue ;; esac
  [ "$(sed -n 1p "$b")" != "$FIRST" ] || die "$b has a partial or stale preamble; re-create it"
  { printf '%s\n\n' "$RENDERED"; cat "$b"; } > "$b$SUF" || die "could not write $b$SUF"
  case "$(cat "$b$SUF")" in "$RENDERED"*) ;; *) die "$b$SUF does not carry the block" ;; esac
done
NOTE='some briefs may already carry it; fix this and re-run, which skips those'
for b in "$BRIEF_DIR"/brief-*.md; do
  [ ! -e "$b$SUF" ] || mv "$b$SUF" "$b" || die "could not replace $b"
  case "$(cat "$b")" in "$RENDERED"*) ;; *) die "$b does not carry the block" ;; esac
done
```

Run it against the tree the reviewers will read — a worktree's dirty paths, not your cwd's.
The snippet refuses to ship a brief without the block; a nonzero exit means stop and do not dispatch.
A re-run skips a brief only when it already starts with exactly this block; a partial or stale block is refused, and that brief must be re-created. A refusal runs `exit`, so run the snippet through the Bash tool or as a script, not pasted into an interactive shell.
The five clauses are:

- **Never touch a file you did not create.** `rm`, `git checkout`, `git restore`, `git reset`, `git clean` and `git stash` are forbidden against any path outside your task's declared files. Treat unknown files as foreign and leave them. This binds every dispatched agent — a coding worker, a reviewer, a research or archival subagent, any runtime — not only a `coding-dispatch.sh` run. If your task is to change files, the files it declares are yours to edit, even if they already exist, unless the next clause lists them.
- **These paths are already dirty and are not yours:** {{DIRTY_PATHS}}. Reverting or deleting one of them is the failure this rule exists to prevent.
- **You do not run the long gate.** Run every command in the foreground and let it finish. A subagent cannot receive a completion notification, so a backgrounded command hangs forever with nothing to wake it; if you catch yourself writing "I'll wait for the notification", that IS the violation. Never kill or signal a process you did not start. Bound any load generator you start (`yes`, `node -e 'for(;;);'`, a spin loop) with `timeout -k`, and make sure it is gone before you return: a burner left behind holds a shared machine's cores for hours.
- **Scratch repos fail closed.** Create a throwaway repo only under an absolute `mktemp -d "${TMPDIR:-/tmp}/<name>.XXXXXX"`, in a script running `set -eu`, and abort if the path is empty. Every `git config`, `checkout`, `branch`, `merge`, `commit` or `push` in it carries `-C <that path>`. Pass an identity per command (`-c user.name=… -c user.email=…`, or `GIT_AUTHOR_*`/`GIT_COMMITTER_*` env), never with `git config`, and never `--global`. `git -C ""` silently runs in the current directory, and in a linked worktree `git config` rewrites the shared repository's config. One exception: a new case in an existing test suite may follow that suite's fixture idiom, inside that suite's own temporary directory. Everything else stays under this clause, whether typed or scripted.
- **Keep credentials out of your output.** Never print, echo, log, commit or send the values of environment variables, credentials, tokens or the contents of credential files, and never read another process's environment (`ps e`, `ps -E`, `/proc/*/environ`). If a task needs a credential, report its name and stop.

The third clause matters most here: a reviewer given Bash will otherwise background the suite it was
asked to run and then wait for a notification that has no channel to arrive on.

**Never hand-roll a brief out of pasted excerpts.** `review-gate brief` emits PATHS (`--spec`,
`--range`, `--source`) plus a `repo root:` line, and tells the reviewer to open them. That is the
point: an excerpt-briefed review is a consistency check on the brief, not a correctness gate on the
code, and does **not** count as a lens having run. Measured — four different-model rounds briefed
with the author's own excerpts found zero of the two Blockers a single path-briefed round found, and
a brief truncated above a table definition produced a wrong finding that had to be rejected. If the
target is uncommitted, commit it (or write it to a real path under the repo root) and pass the path.
Pass `--repo-root <dir>` when the review runs against a worktree other than your cwd — `agy` does
not load worktrees, so a bare relative path can silently resolve against the wrong tree.

**Standing rule — the author of a fix must not be the last party to test it.** When one pass writes
both a fix and the tests that verify it, those tests can pass for a reason unrelated to the fix (a
guarded path that exits before ever reaching the guard), and the mutant that should catch it can
survive every subsequent pass. Whenever a `build`-mode brief covers a range where the same pass
authored both, say so **in the brief** — it is a slot, not an orchestrator's in-the-moment idea:

> Author-wrote-both overlap: the same pass authored the fix in `<file>` AND the tests in
> `<test-file>`. Treat those tests as UNPROVEN. Re-run the specific mutant that should catch a
> regression in `<file>` (via `mutation-verify.sh --syntax-cmd '<parse check>' --expect-fail-output
> '<hazard failure text>' --knockout-cmd '<the test command with only the hazard test deselected>'`,
> plus a recommended control mutant) before accepting any of them as evidence. A mutant run
> without both, or whose knock-out or control is refused, stays UNPROVEN.

A fix that ships with **no** new tests does not satisfy this rule by default — "nobody tested it" is
not "an independent party tested it". Call it out in the brief the same way.

**Personas outside `peer-reviewer-agents`.** The `review-gate` CLI resolves persona bodies from the
installed `peer-reviewer-agents` plugin only. For a persona owned by another plugin — a
measurement-methodology reviewer, if you have one installed — `brief --persona <name>` returns
empty, because the body lives elsewhere. Use the **Agent-tool direct-dispatch fallback**:

```bash
# Direct dispatch for personas outside peer-reviewer-agents:
# 1. Hand-author the brief (use the shared template at templates/review-brief-closing.md):
#    - the brief preamble + the range/spec context + the closing template
#    - omit the persona body (the Agent tool auto-loads the subagent)
# 2. Dispatch via the Agent tool:
#    subagent_type: <owning-plugin>:<persona-name>
#    prompt: <contents of the hand-authored brief>
```

The different-model (`cross-model`) path cannot run personas outside `peer-reviewer-agents` — they
are unavailable to `dispatch-worker`. For those lenses the **Claude Agent-tool pass is the only
pass**; say so in the tier-rationale log entry (Phase 2).

### 4. Dispatch

- **Claude Agent-tool reviewers (default, parallel):** dispatch each as
  `subagent_type` = the plugin-qualified persona name (`peer-reviewer-agents:peer-code-reviewer`,
  `peer-reviewer-agents:peer-test-reviewer`, and so on), **pasting the contents of that
  persona's `--for claude` brief file** into the prompt. Never re-summarize — the brief file is the
  shared contract that keeps both routes consistent.

  **Parallel Bash-capable reviewers must be isolated.** When dispatching multiple reviewers (say
  `peer-code-reviewer` + `peer-test-reviewer`) in parallel and either can run the test suite or
  issue file mutations, give each an **isolated clone**, or serialize the test-executing lenses.
  Concurrent bytecode recompilation and file-mutation churn from two processes in the same worktree
  produce non-deterministic test failures that surface as false code-defect findings. Use
  `review-clone.sh <repo> <abs parent>/dispatch-review-wt.<slug>` per reviewer, or run code-reviewer and test-reviewer
  sequentially. Remove it afterwards with
  `review-clone.sh --remove <abs parent> <that path>`. A linked worktree shares the
  repository's config and refs.

  Around each Claude reviewer round, run `repo-state-check snapshot <abs-repo-dir> <before>`
  before dispatching; a relative path is refused with exit 64. Afterwards run `repo-state-check snapshot <abs-repo-dir> <after-snapshot>`
  and `repo-state-check compare <before> <after-snapshot>`. Run these with a Bash tool
  timeout of at least `(limit + 30)` seconds, where the limit is `DISPATCH_SNAPSHOT_TIMEOUT_SECS`
  (default 60). Compare exit 2 whose output is only `state:` lines or
  `config: <unreadable after review>` means "not evaluated": stop and investigate, do not
  re-run. Exit 2 whose only lines are `nonregular` lines for paths already named in the
  before-snapshot's `baseline contains special files` warning is a pre-existing condition:
  stop, do not re-run. A `special files` line names what was found, not a proven cause.
  Otherwise treat compare exit 2 as
  rc 10: inspect and restore the named changes before committing, discard the review body
  unless every change is known concurrent work, and re-run. An unreadable after-snapshot
  also requires stopping and inspection. Exits 3/64 mean "check failed: stop and investigate",
  never clean; stop on snapshot failure too.

- **Different-model pass (serialized; required when the Tier-2 public-PR trigger fires)** for independence on load-bearing lenses (code,
  security and privacy are capability-confirmed on `agy`; standards and interface for public-bound
  specs). See [references/different-model-reviews.md](references/different-model-reviews.md).

  **Egress:** this pass sends the brief — and the repo content it names — to the external model
  provider behind the runtime you choose, via `dispatch-worker`. Choose the lens and the runtime
  accordingly for a private or sensitive repo.

  **Pre-flight for a build-gate cross-model run:** verify the branch is rebased on `origin/main`
  first. A stale branch makes `cross-model` diff against unrelated upstream churn, generating false
  Blockers ("guts the framework") that are staleness artifacts, not real defects:

  ```bash
  git fetch origin
  git rebase origin/main   # or: git log --oneline origin/main..HEAD to confirm it's current
  ```

  The review clone mirrors the source's refs at dispatch time; origin's fetch and push URLs
  point at a disabled path. Other remotes and the operator's credential helper remain reachable,
  so the drift check, not the clone, detects source changes. Rebase or fetch in the source
  *before* dispatching. When in doubt, rebase first.

  ```bash
  "$RG" cross-model --runtime agy --brief "$BRIEF_DIR"/brief-code-xm.md \
    --timeout 15m --expect-head "$REVIEW_HEAD" --log "$LOG"
  ```

  For design/requirements rounds, omit `--expect-head` unless a committed target is pinned;
  scaffold or reuse their log before dispatch too.

  `cross-model` runs `dispatch-worker` serialized (never concurrent) and captures the review from
  STDOUT. It prints each brief's review (framed by a `===== review: brief N =====` header) followed
  by a run summary listing **each brief's worker rc**, then trusted `CROSS_MODEL_RESULT` lines.
  The default timeout is 15m. Read the gate's `CROSS_MODEL_RESULT` lines and its exit
  (0/16/17), never worker rcs, to decide what happens next. Usage/setup validation
  can exit 1/2 without outcomes: fix the invocation before proceeding.

  - **ran (0)** — record the runtime that produced the review.
  - **not-run (16)** — record `NOT RUN — <reason>` in the log and PR body. The PR
    still opens; the owner decides at the attended merge. A Claude review may be
    added for coverage, recorded as a same-model review; it never changes the outcome.
  - **error (17)** — the PR waits: fix source drift, head movement, refused brief,
    outcome/log write failure or another reported cause and re-run. `error` is not `NOT RUN`.
    Invalid usage may instead fail before outcomes with exit 1/2; that also holds the PR.
  - agy rc 9 (model not offered): fix the model pin or pass `--model`.
    agy rc 7 (sign-in): sign in to agy. These remain operator fixes, even if the
    gate supplied coverage through its permitted handover.

  **Never re-run codex yourself after the gate**: the gate already decided the handover.
  The sole exception is a private repo: the operator may re-run the gate with
  `--codex-approved` after approving egress for this repo.
  Codex egress needs public visibility or `--codex-approved`.
  For private or unknown repos it is denied unless the operator approves this repo.
  On a public repo the gate's codex backup runs by default after an agy failure
  (opt out with `REVIEW_GATE_CODEX_BACKUP=disabled`). Unset or `enabled`
  enables backup; `disabled` disables it; empty or any other value exits 1 before a worker runs.
  The gate's brief path scan must pass.
  Approval never bypasses that scan.

  These brief checks guard against accidentally naming the live checkout or home secrets;
  they are not a security boundary. Codex's read-only sandbox does not restrict reads.
  The bounded worker check covers glued roots (including spaces), lexical and resolved
  symlinks, dangling targets, clone-relative paths and common shell home/environment
  spellings. Internal errors or timeouts refuse before launch as exit 2 `brief-check-failed`;
  that and `brief-names-live` record `not-run`. The scan checks the whole Git toplevel
  under subdirectory workdirs, embedded outside/home paths, paths after URL delimiters,
  local `file:` URLs and terminal parent paths wrapped in emphasis or sentence punctuation.
  See the command reference for exact extraction rules and system/prose exemptions.
  Known limits: `\u002f`, Unicode slash look-alikes, HTML entities, double-percent-encoding, zero-width characters and plain prose descriptions of a location are not caught.


  Record every lens in the **per-lens runtime block** under Reviewers, with the
  runtime, gate outcome line, attempts and reason, even without Blocker/Major findings.
  Label a codex review `codex (not capability-tested)` unless that lens has been
  capability-confirmed on codex.
  A same-model Claude substitution must never be reported as a cross-model pass in the log or a PR body.

  A dirty-path refusal points back to the BUILD-mode commit step above. Use
  `--allow-dirty` only for paths outside the reviewed change, never to review
  an uncommitted target as though it were in HEAD. `cross-model` does not expose this
  worker flag; do not bypass its gate to force a reviewed dirty path through.

### Public PR outcome

Run `"$RG" pr-body` and paste its output into the public PR body, including a
`NOT RUN — <reason>` outcome when applicable. Before reporting the PR done, run
`review-gate pr-check --repo <owner/name> --pr <n>` (using `$RG` for the executable).
Exit 16 means the PR is `NOT RUN (no-outcome)` and is not done; add the validated
outcome block and re-check. An `error` holds the PR until its cause is fixed.

### 5. Verify-the-reviewer

Check **every Blocker/Major** against the real code or spec **before accepting it** — both
same-model and different-model reviewers occasionally cross-attribute or hallucinate a line. Record
each as accept / reject / correct, with the reason. A false-alarm Blocker costs more to refute than
to address; a missed real one is worse. This is judgment — the CLI never resolves a finding.

### 6. Resolve

Resolve all **Blocker/Major** findings (Minor is deferrable, but say so). Multi-file fixes are
CODING — dispatch them, don't hand-edit inline. In requirements mode, resolution belongs to the
caller's owner-adjudicated loop — stop after verify-the-reviewer and hand the findings back (see
Requirements-mode specifics).

For **`build`** mode, enforce **commit-then-review** ordering: commit the build *before* dispatching
build-reviewers. A Bash-capable reviewer's mutation cycle issues `git restore` / `git checkout`,
which silently reverts uncommitted work — see
[references/peer-review-tiers.md](references/peer-review-tiers.md) § sequencing rules. And
**re-check any cross-repo follow-up** a review calls "open" against the other repo before trusting
it.

**Every mutation cycle runs through `mutation-verify.sh` — no exceptions, and regardless of WHO runs
it.** The rule binds the orchestrator exactly as it binds a reviewer subagent: hand-rolling the
dance as `sed` plus `git restore` / `git checkout` has silently destroyed uncommitted work four
times, once with the orchestrator as the actor. This plugin's `bin/mutation-verify.sh` is
**snapshot-backed**: mutates the real file in place and restores it from a `mktemp` snapshot;
never run two in-place mutants concurrently in one tree — use `--copy-root` /
`mutation-sweep.sh` for parallel mutants. It never invokes git in any form, so it is immune to
commit state and safe on a dirty tree. Do not eyeball a diff; use its applied-verification flags:

```bash
mutation-verify.sh --file <path> --test-cmd "<the gate>" --mutate-sed '<expr>' \
  --expect-anchor '<text that must be present BEFORE mutation>' \
  --expect-marker '<text that must be present AFTER mutation>' \
  --syntax-cmd "bash -n <path>" \
  --expect-fail-output '<text only the hazard assertion prints when it fails>' \
  --knockout-cmd '<the same test command with only the hazard test deselected>'
# --syntax-cmd alternatives: python -m py_compile <path>, go build ./...
# Recommended in addition: --control-sed '<expr>' (or --control-cmd) with
#   --control-expect-fail-output '<the control test's failure line>'.
```

**Every mutation check the gate relies on carries BOTH `--expect-fail-output` and
`--knockout-cmd`** — orchestrator and reviewer alike, in an isolated copy or worktree, and every
build-mode brief `review-gate` emits says so. The knock-out is the same test command with only
the hazard test deselected, plus its required scope proof, and it is supported for **cargo, go and
pytest only**, in the exact forms of `docs/commands.md`: `cargo test -q` (no positional filter) +
`-- --exact --skip <path::name>` with `--knockout-expect-output '1 filtered out'`; `go test -v
-count=1 <one package>` + `-skip '^TestName$'` (or `'^TestName$/^row$'` for one table row) with
`--knockout-delta-line '=== RUN '`; `pytest -q <path>` + `--deselect <full node id>` with
`--knockout-expect-output '1 deselected'`. **For any other runner (node included), record the
mutant as UNPROVEN until a verified exact form exists.** The default deselect forms match by
substring, regex or prefix and also remove a sibling with a common name prefix, the sibling the
knock-out exists to keep; the tool's own checks (every count line summed, absent from the full run;
exactly one fewer RUN line) are what show exactly one test went. The knock-out must start with
the test command, pass green on the unmutated file, and print something different from the full
run; on the same mutant the expected text must disappear, or another test prints it (or the
deselect missed) and the mutant is refused (exit 2). The verdict names the command, its exit code
on the mutant, and the scope proof. A
control mutant (`--control-sed` / `--control-cmd` with `--control-expect-fail-output`, verified
only with `--syntax-cmd`) is recommended, not required in place: it shows only that one other failure does
not print the text; a control refusal stands; record every control you tried, including refused
ones. **Every CAUGHT row quotes the verdict's `matched:` text and
its knock-out and control clauses; a CAUGHT whose knock-out did not run, or whose deselect is not
one of the documented exact forms, is UNPROVEN.** **Fallback: when mutation-verify.sh is unavailable, the runner cannot deselect the
single hazard test, or no hazard-specific text exists, record the mutant as UNPROVEN, never
CAUGHT** — in the disposition row, with the reason. `docs/commands.md` covers both checks.

In copy mode (`--copy-root`) a control is required, which runs first as a canary; a copy-mode or parallel exit 1 or 3 is INCONCLUSIVE until a serial in-place run confirms it. In place, a control remains recommended, not required.

A survivor found against a subset suite is inconclusive until re-run against the full suite. Give mutants a suite directly, never `run-tests.sh --only` (a partial run exits 4).

`--syntax-cmd` is the leg that matters most and the one hand-rolling always omits: a malformed
mutant produces a syntax error, the test "fails" (or "passes") for the wrong reason, and the result
is indistinguishable from a genuine verdict. Pass the test runner's own exit status as `--test-cmd`
(never pipe into `grep -q` or `head` — `mutation-verify.sh` runs under `pipefail`, so an early pipe
close kills the runner with `SIGPIPE` / exit 141 and fails the unmutated baseline). **Never add a
git-state check to `mutation-verify.sh`** — being git-free is precisely what makes it safe on
uncommitted work.

**A mutant proves a hazard only when the hazard assertion catches it.** A RED run caused by an
incidental change (an error message, a needle, an unrelated assertion) is not a catch.
`mutation-verify.sh` exit 3 (not the dispatch-worker rc 3 above) means the failing run lacked the
hazard's failure text; in a serial in-place run, record it as a surviving mutant, not a harness error to retry. Choose the
text before the run, from the line the runner prints when the hazard assertion fails, including
the runner's own framing (pytest's `AssertionError: <message>`, Go's `<file>_test.go:<line>:
<message>`): a bare message literal is also in the test source, and pytest prints source on any
failure. The text must be unique at run time: only the hazard test can make it appear. A literal
found once by `grep -rF` is not enough inside a shared helper, a loop or a parametrized test; then
name the hazard test or its call site (pytest's `FAILED <file>::<test> - <message>` summary line;
Go helpers must call `t.Helper()`). Never use a message several assertions share, runner-wide
text alone (`FAILED`, `AssertionError`, `panicked`), the product's error text, or a test name
alone. After an exit 3, replace the text only when that output shows the hazard test itself
failing at its own call site, not a shared helper's line (the rendering was wrong); cite that
location and both runs. Otherwise the exit 3 stands as a survivor. See `docs/commands.md` for per-runner
renderings. Quote the verdict's `matched:` text in the disposition row. The check is a presence check, so it cannot split
one snapshot or diff assertion by cause. A mutant written to show that a fix
closes a hazard must reproduce that hazard's real trigger (the fail-open input itself, not a
neighbouring input the old code already refused).

**A surviving mutant is a test gap by default.** Dismissing one needs a written reason it cannot
matter (no input reaches the code, or the mutant is behaviorally equivalent), recorded in the review
log's disposition table. "Defense in depth" or "possibly harmless" is not a reason: prove it, or add
the test. (foundry#259: a survivor waved off as defense in depth was load-bearing at five call
sites, and a "caught" snapshot mutant had failed only because a message changed.)

For each fix round, repeat the BUILD commit step with the same ownership checks.
On non-public repos pass `--log "$LOG"` to `review-build-commit.sh` so the existing
log is included. On public repos keep the log excluded using the exact ignore/check
step above and verify `review-log-status` prints `ignored` before launching again.

### 7. Keep the review log (a working record — verify where it landed with `review-log-status`)

In requirements mode, log-new runs only on round 1 — later rounds append to the recorded log (see
Requirements-mode specifics).

Reuse the log scaffolded before dispatch; do not run `log-new` twice. If this is
a same-model-only round without a log yet, scaffold it before dispatch, then fill it:

```bash
"$RG" log-new --topic <slug> --mode build --persona peer-code-reviewer --persona peer-test-reviewer
# -> docs/agent-reviews/YYYY-MM-DD-<topic>-peer-reviews.md
#    (refuses to overwrite an existing file unless --force; refuses outside a git repo;
#     writes repo-root-relative only)
```

Fill the scaffold with each reviewer's findings, the **verify-the-reviewer disposition table**
(`# | finding | raised-by | verify | disposition`), and the recorded tier rationale from Phase 2.
After writing the log, and again after committing it, run
`review-log-status --archive <log-path>`; the CLI handles an unset archive variable. Quote the CLI's
first stdout word in the completion report. Only `committed` permits a shipped claim or repo link.
On a public repo keep the log local and git-ignored; carry its outcome with `pr-body`.
The following staging guidance applies only to non-public repos.
`staged` means commit it, then re-run. For `untracked`, run `git add` and re-run unless the caller
deliberately keeps the log uncommitted (for example, a design-mode draft); say so explicitly in the
report. For `ignored`, use the archive or local-only PR wording in the convention. Correct `missing`
or usage errors before completion. A clean `git status` or successful `git add` does not prove the
log was included.

**PII redaction is a hard precondition.** Record the *finding*, not the raw personal data — if a
review quotes real personal data (a privacy review citing real names, say), redact it in the log.
On a **public-bound** repo this is load-bearing: **the author** refuses to write a finding that
would carry personal data into a repo headed for publication — authoring judgment, not a tool
guarantee. `log-new` only scaffolds an empty file and never sees the findings, so the CLI cannot
scan or strip anything. See
[references/review-log-convention.md](references/review-log-convention.md) for the guard and
[references/peer-review-tiers.md](references/peer-review-tiers.md) for the gate — this skill points
to them, it does not restate them.

### 8. Clean up briefs

Required. Run this guarded block once the last reviewer has returned and no re-dispatch is pending —
and also whenever the run stops early (Blocker halt, abandoned re-dispatch, gate stopped):

```bash
# BRIEF_DIR cleanup:start
# BRIEF_DIR guard:start
GUARD_OK=0
refuse_brief_dir() {
  echo 'preamble: BRIEF_DIR must be an absolute, non-symlink directory named review-briefs.*; no brief was changed; nothing was removed' >&2
  exit 1
}
[ -n "${BRIEF_DIR:-}" ] || refuse_brief_dir
case "$BRIEF_DIR" in /*) ;; *) refuse_brief_dir ;; esac
[ -d "$BRIEF_DIR" ] && [ ! -L "$BRIEF_DIR" ] || refuse_brief_dir
case "${BRIEF_DIR##*/}" in review-briefs.?*) ;; *) refuse_brief_dir ;; esac
case "$BRIEF_DIR" in */../*|*/..|*/./*|*/.) refuse_brief_dir ;; esac
case "$BRIEF_DIR" in *[\*\?\[]*) refuse_brief_dir ;; esac
GUARD_OK=1
# BRIEF_DIR guard:end
rm -rf -- "$BRIEF_DIR"
# BRIEF_DIR cleanup:end
```

Never remove a glob or a parent directory.

## Requirements-mode specifics (one round)

- **Brief inputs.** The CLI emits the requirements preamble INCLUDING the per-row
  disposition return contract (ALIGN / OBJECT (finding-id) / ABSTAIN over the document's row IDs
  (Req-IDs, and any E-/M-family rows §2 defines)).
  `--what` carries only the lens's retargeting line (tier reference). The caller's cumulative
  fence file and the prior round's log are passed by PATH as `--source` entries — never inlined
  (paths are fail-closed validated; a missing fence file kills the brief instead of silently
  producing a fence-free round).
- **Brief directory.** Each round creates its own `BRIEF_DIR` and removes it in step 8 before handing
  back to the caller. Never carry a brief dir across rounds.
- **Flip rule.** A row is flip-eligible only when every non-abstaining lens ALIGNs and at least
  one lens opined. Owner-locked rows are listed in the brief as out of scope; a reviewer may flag
  one only if a later edit changed it.
- **Non-conforming reviewer.** A lens that returns no per-row and no per-finding verdicts has not
  run — re-dispatch it; never interpret prose as a verdict. The body is the trigger, not the exit
  code.
- **Verify-the-reviewer applies unchanged**, including to per-row OBJECTs.
- **Log.** `log-new` runs exactly ONCE per PRD, at round 1; the caller records the created path
  and every later round APPENDS a `## Round N` section to it (see the multi-round subsection of
  the review-log convention). Re-running `log-new` for the same PRD is the defect — a second file
  splits the fresh-lens ledger.
- **Runtime.** The Claude route is the default; a cross-model pass is opt-in (callers decide
  cadence — `writing-prds` and `writing-agent-prds` each offer it once, on their first full round).

## Gate

Resolve every **Blocker/Critical** before proceeding and every **Major/High** before merge;
Minor/Low can be resolved or explicitly deferred. "The build passes" is **not** a substitute — a
green suite has shipped a non-functional layer behind it, which is why the Tier-1 test lens exists.

Completion checklist: run `review-log-status --archive <log-path>`, quote its first stdout word,
and use the matching PR-body wording from the review-log convention.

Also confirm step 8 ran: `$BRIEF_DIR` no longer exists. A run is not complete while its brief
directory remains.

## Out of scope (deliberate)

- **Tier selection is not automated** — it stays in
  [references/peer-review-tiers.md](references/peer-review-tiers.md) plus the judgment above.
- **Findings are never auto-applied** — verify-the-reviewer is judgment; the CLI never resolves.
- **The agy/codex invocation is not re-implemented** — `cross-model` only orchestrates
  `dispatch-worker`, captures STDOUT, and aggregates outcomes to exits 0/16/17. Read runtime-specific
  operator fixes (agy rc 9 model selection or rc 7 sign-in) from the run summary; decide
  whether to proceed from the gate's outcome lines.

## References

- [references/peer-review-tiers.md](references/peer-review-tiers.md) — which reviewers fire, when,
  the spec gate, and the sequencing rules.
- [../../docs/review-lane-measurements.md](../../docs/review-lane-measurements.md) — the
  measurements behind the review-lane defaults.
- [references/different-model-reviews.md](references/different-model-reviews.md) — running a persona
  on `agy` or `codex`, and the file:line clause.
- [references/review-log-convention.md](references/review-log-convention.md) — where the log lives,
  its shape, and its guard.
- CLI source: `tools/review-gate/`, built by `bin/ensure-review-gate.sh`. The shared closing
  template lives at `templates/review-brief-closing.md`.
