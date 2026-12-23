# Running a reviewer persona on a different model

The Claude Agent tool loads a `peer-*-reviewer` persona automatically. Another runtime does not —
`agy` and `codex` have no idea those persona files exist. The **persona-in-brief recipe** below is
how you run any of the same lenses through a different model, for a genuinely independent second
opinion (or to keep a review off the main session's token budget).

`agy` is **capability-confirmed** for `peer-code-reviewer`, `peer-security-reviewer`, and
`peer-privacy-reviewer` by a planted-issue test: one self-contained Go snippet per persona, each
with a planted domain-appropriate defect, fed to `agy` as a brief. Each run was checked for four
things — it ran clean, it adopted the persona and its exact output structure, it caught the planted
issue with `file:line` plus a fix, and it did the false-positive reduction (credited genuinely
correct code). All three passed. The recipe is persona-agnostic, so the other lenses *should* run
the same way, but they have not been through that test; re-run it before trusting a different model
on an untested lens at a high-stakes gate. Through the Claude Agent tool, every lens works today.

---

## The recipe

Keep all brief files under `"$BRIEF_DIR"`, the per-run directory created in
[SKILL.md § Build briefs](../SKILL.md#3-build-briefs); remove it with the guarded block in
[step 8](../SKILL.md#8-clean-up-briefs) when the run ends.

```bash
cd <the worktree holding the branch under review>   # load-bearing — see below
dispatch-worker --runtime agy --review --brief "$BRIEF_DIR"/brief-code-xm.md --timeout 15m > review.md 2> review.err
# Direct worker verdict: last DISPATCH_RESULT on stderr; prefer the gate below.
```

`review-gate cross-model` wraps exactly this, serialized across briefs, and translates the exit
codes. Use it rather than calling `dispatch-worker` by hand.

## Which tree gets reviewed — run it from the right cwd

An `agy` review runs inside a throwaway private clone detached at the HEAD of the repo resolved
from the **launch cwd** (`--workdir`, defaulting to `$PWD`). Launch it from a shared checkout and
you review the shared checkout's branch: the feature branch and its spec are invisible, and the
reviewer returns confident false Blockers about work it never saw. So `cd` into the feature worktree
first, or pass it as `--workdir`.

Because only **committed HEAD** is snapshotted, an uncommitted artifact — a spec or design doc —
must be committed first. The stderr warning about a dirty tree tells you changes are excluded; it
does **not** tell you the whole repo is the wrong one.

`--runtime codex` reviews committed HEAD in a minimal private clone, using `-C <clone>`;
it refuses a brief naming a dirty target. Commit that target before briefing.
`--runtime claude` runs in the caller's cwd, and the drift check watches that repo.

## Three load-bearing rules

### 1. The persona goes INTO the brief — as paths, never excerpts

`agy` does not auto-load Claude's agent files. Build the brief from: the full persona body (copy
from the installed `peer-reviewer-agents` plugin's `agents/peer-<lens>-reviewer.md`, minus its YAML
frontmatter) + the concrete target (a SHA range, or **file paths plus the repo root they resolve
against**) + what the change should do + the real contract sources to read + the persona's "return
exactly this structure, nothing else" closing + the file:line clause.

**Prefer `review-gate brief` over hand-assembling this.** It emits paths only (`--spec`, `--range`,
`--source`), stamps the `repo root:` line, instructs the reviewer to open the paths, and appends the
shared closing — so the excerpt failure mode is structurally unavailable. Pass `--repo-root <dir>`
when the review targets a worktree other than your cwd: **`agy` does not load worktrees**, so a bare
relative path can silently resolve against the wrong tree.

> **"Or embed its full text in the brief" is not an equal option.** Measured: four `agy` rounds
> briefed with the authoring agent's own excerpts found **zero** of the two Blockers that a single
> path-briefed round found, and one brief truncated immediately above a table definition produced a
> wrong finding that had to be read back against the source and rejected. An excerpt cannot contain
> what the truncation removed, whichever model reads it — so an excerpt-briefed review is a
> **consistency check on the brief**, never a correctness gate on the code, and must not be counted
> as a lens having run. For this lane, commit the artifact inside the
> reviewed repo before briefing; a real but uncommitted path is still refused.

**The file:line requirement** — this clause belongs in every review brief's closing, and
`review-gate brief` appends it automatically from `templates/review-brief-closing.md`:

> For every **Blocker** or **Critical** finding, you MUST provide: (a) `file:line` — the exact file
> and line number, and (b) the mutation that would make the test or behavior fail. A severity claim
> without a location is unverifiable and will be treated as a non-finding. Do not emit
> Blocker/Critical without both.

It exists because a reviewer without location evidence produces false-alarm Blockers that cost more
to refute than to address — in one observed run all three Blockers were wrong and none had a
`file:line`. The persona's own structure already requires it, but restating it in the closing anchors
it when the model compresses output under token pressure.

### 2. Pass `--review` — it is load-bearing, not optional

`dispatch-worker --runtime agy --review` runs `agy exec - < brief` under an external
`timeout -k 30s` watchdog with a **read-only review preamble**: no edit instructions, no completion
marker, stdout is the deliverable. The review lands on **stdout** — redirect it to a file.

**Without `--review`** the agy path injects the autonomous-**edit** preamble ("implement the change…
write the marker… your narration output is IGNORED"), which silently corrupts a review by telling
the reviewer its findings do not count. That was a real latent bug, and `--review` is what makes the
"no completion-marker requirement" promise true.

Do **not** use `coding-dispatch.sh` for a review either — that path is edit-oriented (clean-tree
check, build gate, hard revert), so a zero-diff review looks like a failed edit. For codex,
`--review` forces a read-only sandbox and skips the dependency gate; codex needs no preamble swap
because it injects none.

### 3. Serialize, and trust only the external timeout

Run reviewers one at a time — `agy` has a wedged-shared-session risk, so never run multiple
`agy exec` concurrently. `agy`'s own `--print-timeout` is untrustworthy (observed hanging six and a
half hours past a fifteen-minute setting), so the external `timeout` is the real bound, and worker rc 124
means the attempt was bounded; the gate determines the final outcome. Always use the STDIN `agy exec -` form; `agy --print "<prompt>"` hangs headless.

These brief checks guard against accidentally naming the live checkout or home secrets;
they are not a security boundary. The OS permission profile supplies the read restriction described below.
The bounded worker check covers glued roots (including spaces), lexical and resolved
symlinks, dangling targets, clone-relative paths and common shell home/environment
spellings. Internal errors or timeouts refuse before launch as exit 2 `brief-check-failed`;
that and `brief-names-live` record `not-run`. The scan checks the whole Git toplevel
under subdirectory workdirs, embedded outside/home paths, paths after URL delimiters,
local `file:` URLs and terminal parent paths wrapped in emphasis or sentence punctuation.
See the command reference for exact extraction rules and system/prose exemptions.
Known limits: `\u002f`, Unicode slash look-alikes, HTML entities, double-percent-encoding, zero-width characters and plain prose descriptions of a location are not caught.

Codex reviews ignore user config and rules (`--ignore-user-config --ignore-rules`):
MCP servers, plugins, hooks, apps and rules do not load. Only simple top-level
`model` and `model_reasoning_effort` strings carry over; an explicit model wins.
The `agent_dispatch_review` profile extends `:read-only` and denies the physical
HOME, passwd home, external CODEX_HOME, live checkout, common Git directory and
all linked worktrees. Clone and state directories receive read exceptions.
Review shells run git with `GIT_CONFIG_GLOBAL=/dev/null`, so the user's global git config is not applied.
HOME must be set to an absolute existing directory, or exit 2 `review-read-config`
refuses launch. A system config containing sandbox text or Unicode escapes also
refuses. MDM/cloud-managed layers are unchecked beyond `--include-managed-config`
on the bounded self-test, which uses an empty CODEX_HOME under the state directory.
Both a live file read (tracked file, or Git HEAD for an empty tree) and a physical
HOME listing must fail at exit 1 with an exact permission-denied diagnostic.
Either read succeeding refuses as `review-read-unenforced`; other failures,
including timeouts, refuse as `review-read-probe-failed`. All three report
`skipped(not-launched)`. The OS self-test runs on cache hits too.
Coding runs keep their existing config and sandbox flags. Existing brief and
identity checks remain a second layer; these text checks are not a security boundary.

The Go gate exempts opening preamble lines only when they match installed clauses;
dirty declarations must contain repo-relative paths without parent traversal.
The first single-token `repo root:` value is exempt only when it resolves to the
scan checkout's Git top-level. Mismatched preambles and closing tails emit a note
and are scanned in full. Both closing checks use the installed template and the
shared `templates/review-brief-requirements-addendum.md` when present.

Known limits of the TEXT checks are a path glued to a short flag (`-i~/.ssh/x`),
a code span splitting a path on a direct worker launch, and no home-secret check
on direct worker launches. On macOS, the OS read restriction on codex review runs
denies all of HOME, CODEX_HOME, the live checkout and its worktrees and covers
these gaps for codex. agy and Claude reviewers, and codex on Linux (where codex
reviews refuse), rely on the text checks alone.
Brace alternatives combined with wildcards refuse with
`brace glob with wildcards is not checked`, including clone-relative patterns
such as `bin/*.{sh,go}`, because a partial brace expansion can hide a glob error.

## Diff-scale reviews use the different-model lane

For a public human or agent PR, run one different-model pass over the full diff.
Use `review-gate cross-model` with agy first, a 15m bound, `--expect-head` from
`review-build-commit.sh`, and `--log` pointing to the existing log. The gate owns
one codex handover: public visibility or operator `--codex-approved` and the gate's brief path scan govern whether it can run.
Codex backup is enabled when `REVIEW_GATE_CODEX_BACKUP` is unset or `enabled`; `disabled` disables it; empty or any other value exits 1 before a worker runs.
The defaults (35 s probe bound, 15m review bound, agy first, codex backup on) come from the
measurements in [docs/review-lane-measurements.md](../../../docs/review-lane-measurements.md).
When neither runtime can complete, record `NOT RUN — <reason>`; a Claude review
can add same-model coverage but cannot turn this outcome into a cross-model pass.
An `error` holds the PR until fixed. Never launch a manual codex retry afterward;
only the private-repo operator approval exception in the skill permits a gate re-run.

## When to use which route

- **The Claude Agent tool** — dispatch the plugin-qualified persona as `subagent_type`
  (`peer-reviewer-agents:peer-code-reviewer`, and so on): in-session, same-model peer, lowest
  friction. The default.
- **A different-model runtime, `agy` or `codex`** — a genuine-independence second opinion, or a way
  to keep the review off the main session's token budget. The recipe is runtime-agnostic: swap
  `--runtime agy` ↔ `--runtime codex`, keeping `--review` on either. Pairs well with
  verify-the-reviewer for a high-stakes pre-merge or pre-publish gate. (The capability test above
  was run on `agy`; codex-as-reviewer rides the same recipe but has not been capability-tested.)

  [SKILL.md § Dispatch](../SKILL.md#4-dispatch) is the authority for gate outcomes and the private-repo approval exception.

Exit **10** means the source repo changed during the review window. Inspect and restore the
named changes before committing; discard the body unless every change is known concurrent
work, then re-run. The clone mirrors refs at dispatch time; origin's fetch and push URLs
point at a disabled path. Other remotes and the operator's credential helper remain reachable,
so the drift check, not the clone, detects source changes. Fetch or rebase in the source
before dispatching.
