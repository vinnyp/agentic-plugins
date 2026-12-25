# The peer-review gate

A **tiered peer-review gate** is a convention for reviewing a change with more than one lens before
it merges: a couple of reviewers always run, a few more run when their surface is touched, and the
specialist lenses are your call by change-shape. Every finding is then checked against the real code
before it is accepted, and the round leaves a dated review log (a working record — verify where
it landed with `review-log-status`).

The plugin ships two halves of that:

- **The `running-the-peer-review-gate` skill** (`skills/running-the-peer-review-gate/`) — the
  judgment: which lenses fire, how to brief them, how to verify a reviewer, and the ordering rules
  that stop a Bash-capable reviewer eating an uncommitted diff. Its `references/` carry the three
  normative pieces: the tier rules, the different-model recipe, and the review-log convention. It is
  written for a Claude Code session, but the references stand on their own for any orchestrator.
- **The `review-gate` CLI** (`tools/review-gate/`) — the mechanical parts: brief assembly, the
  serialized different-model run, and the log scaffold. It is persona-agnostic and never decides who
  reviews.

The reviewer personas themselves are **not** in this plugin. They come from
[`peer-reviewer-agents`](https://github.com/vinnyp/agentic-plugins) in the same marketplace, and
`review-gate` reads their bodies from wherever that plugin is installed — so a
different-model reviewer gets the same persona text the Claude Agent tool loads, and the resolved
version is stamped into every brief and log header.

```bash
bin/ensure-review-gate.sh            # compiles tools/review-gate → .bin/review-gate (needs Go)
RG=.bin/review-gate
_tmp="${TMPDIR:-/tmp}"
case "$_tmp" in /*) ;; *) echo "TMPDIR must be absolute" >&2; exit 1 ;; esac
BRIEF_DIR="$(mktemp -d "${_tmp%/}/review-briefs.XXXXXX")" && [ -n "$BRIEF_DIR" ] || exit 1
printf '%s\n' "$BRIEF_DIR"

# BUILD: first run review-build-commit.sh with the task paths and pre-task dirty baseline;
# take REVIEW_RANGE and REVIEW_HEAD from its output (see the skill for the full sequence).
# Scaffold the existing local log before dispatch; set LOG to its emitted path.
"$RG" log-new --topic json-flag --mode build \
  --persona peer-code-reviewer --persona peer-test-reviewer

# one brief per lens — paths, never pasted excerpts
"$RG" brief --persona peer-code-reviewer --mode build --for claude \
  --range "$REVIEW_RANGE" --source internal/store/schema.go \
  --what "add a --json flag without changing the text output" > "$BRIEF_DIR"/brief-code.md

# assemble the different-model brief in the same run directory
"$RG" brief --persona peer-code-reviewer --mode build --for cross-model \
  --range "$REVIEW_RANGE" --source internal/store/schema.go \
  --what "add a --json flag without changing the text output" > "$BRIEF_DIR"/brief-code-xm.md

# Assemble the dispatch preamble onto each brief using the skill's guarded snippet.
# Required for public human/agent PRs, except code-free bot release bumps.
"$RG" cross-model --runtime agy --brief "$BRIEF_DIR"/brief-code-xm.md \
  --timeout 15m --expect-head "$REVIEW_HEAD" --log "$LOG"

# Paste this validated outcome into the PR body, then verify before reporting done:
"$RG" pr-body
"$RG" pr-check --repo <owner/name> --pr <n>
```

Each Bash call is a fresh shell, so print `$BRIEF_DIR` and re-assign
`BRIEF_DIR=<that literal path>` at the top of every later call (briefs, preamble
snippet, cross-model, cleanup).

Required, including when the run stops early: once review finishes, run the self-contained guarded block in the skill's
[step 8, Clean up briefs](../skills/running-the-peer-review-gate/SKILL.md#8-clean-up-briefs)
to remove only this run's directory.

See [`review-gate` in the command reference](commands.md#review-gate) for the full command
contract, and the skill's own `references/` for the tier rules, the different-model recipe, and the
review-log convention. The actual rule bodies live in
[`peer-review-tiers.md`](../skills/running-the-peer-review-gate/references/peer-review-tiers.md);
this overview intentionally points there instead of duplicating them.

**Data flow and the local record:**

- A **cross-model pass sends the brief — and the repo content it names — to the external model
  provider** behind the runtime you pick (`agy` → Google, `codex` → OpenAI), through
  `dispatch-worker`. Same disclosure as any other dispatch; see
  [Data flow](safety-and-data-flow.md#data-flow).
- **`log-new` writes into the repo you are standing in.** On a public repo the log
  stays local and git-ignored. `cross-model --log` appends its validated outcome block;
  `pr-body` carries that outcome to the PR. Run `review-log-status --archive <path>`
  before claiming where a log landed. Record findings without quoted personal data.

Read the gate outcomes and exits: `ran` (0) records the runtime; `not-run` (16)
records `NOT RUN — <reason>` and the PR still opens for the owner's attended merge
choice; `error` (17) holds the PR until fixed. Same-model Claude coverage cannot
change the different-model outcome. Never re-run codex yourself after the gate;
the private-repo operator may approve a gate re-run with `--codex-approved`.
`pr-check` exit 16 means `NOT RUN (no-outcome)` and the PR is not done.

`cross-model` defaults to a 15m timeout and resolves `bin/dispatch-worker` beside the plugin's
`.bin/review-gate` executable after resolving symlinks; it never searches PATH. Each brief runs
at most once per runtime in `REVIEW_GATE_RUNTIME_ORDER` (default `agy,codex`); explicit
`--runtime` moves a runtime first. Invalid orders exit 1 before any brief runs. The worker exit determines the result class; its last
`DISPATCH_RESULT` stderr line supplies a reason only if valid and exit-compatible. Missing/invalid results cannot
turn exit 0 into a completed review. Build briefs pin range endpoints to full commit SHAs.

The last stdout lines are per-brief `CROSS_MODEL_RESULT outcome=... runtime=... reason=...
commit=... range=... attempts=kind:reason:elapsed_s:bytes:model` records and a final
`CROSS_MODEL_RESULT aggregate=...`. Worker output impersonating these lines is prefixed `| `.
Aggregate `ran` exits 0, `not-run` exits 16, and `error` exits 17 (error takes precedence).
Usage/setup errors retain exits 1/2 without outcome records. See [commands.md](commands.md)
for the exit-specific trust rules, including source drift, missing workers and hung reviews.

Before any worker starts, every brief's checkout (declared `repo root:` or `--workdir` override)
has its HEAD resolved; visibility is looked up only when codex could run and no cap is set,
and is logged before dispatch. Push-remote precedence
is branch pushRemote, remote.pushDefault, branch remote, origin. GitHub HTTPS, SCP-style SSH
and ssh:// URLs yield owner/name. `--pr-target owner/name` must match case-insensitively;
a mismatch is unknown. Each repo is looked up once through `gh repo view github.com/owner/name` (30s timeout, kill
on expiry, null stdin, no `GH_REPO`, `GH_HOST` or `GH_ENTERPRISE_TOKEN`). Only trimmed `PUBLIC` is public; `PRIVATE` is private;
INTERNAL, errors and timeouts are unknown. `--visibility auto|private|unknown` defaults to auto
and can only narrow, never declare a repo public.

Codex requires public visibility or operator `--codex-approved` for this run, plus a cleared
brief scan. Without approval, private yields `codex-not-approved`, unknown yields
`visibility-unknown`. Codex backup is enabled when `REVIEW_GATE_CODEX_BACKUP` is unset or `enabled`;
`disabled` disables it; empty or any other value exits 1 before a worker runs. Withholding precedence is
`codex-backup-disabled`, then visibility/approval, then `brief-cites-outside`. If codex first
is withheld, agy can still run. If a backup is withheld, the brief is `not-run` with the
withheld reason, its first attempt preserved and the last runtime that actually ran. A running backup supplies the final
outcome, runtime and reason, with both attempts retained.

Handover from agy is allowed for 14, 7, 9, 3 with trusted runtime-missing, 8, 124, 15, 1,
and unlisted exits. From codex it is allowed for 14, 3 with trusted runtime-missing, 5, 6,
8, 124, 15, 1, and unlisted exits. Never hand over on 0, 2, 10, error-class 3, 130 or 143.

The gate's brief path scan uses a private brief snapshot, canonicalises path spellings and resolves
existing symlinks. Absolute and home-anchored outside paths fail closed even when missing;
existing relative paths must stay inside the checkout and be tracked at the reviewed commit.
Only the opening preamble, first single-path repo-root line and last closing template are
exempt. Operator approval does not bypass the scan. See the command reference for exact tokens
and system exemptions.

The worker also checks glob prefixes before prose and glued suffixes, including
Markdown brackets, pipes, underscores, Unicode punctuation, NBSP, `#readme`,
`:42` and commas without a following space. It preserves the original pattern
while trying suffix-stripped alternatives. Diagnostics turn tab/CR/LF into spaces
and other C0, DEL and UTF-8-encoded C1 into `?`. Partial oversized expansions
refuse with `glob too large to check: <original brief excerpt>`.
Absolute path candidates beginning inside a word (a preceding byte in
`[A-Za-z0-9_.*?\]}-]`) and leading Markdown root globs skip expansion only
when every component under `/` is a pure `*`/`?` run, optionally followed
by an extension (`.[A-Za-z0-9]+`) and prose after a space or tab.
These spellings name a host-dependent set: `/*/*/*`, `/*/*.go`,
`/*/*/* in the vault`, and `/*`. Specific components such as `/pr?vate/v?r`
are still expanded. Strict candidates are always checked, including `see /* now`.
In every mode partial expansions are judged for live hits first; overflow
then refuses with `glob too large to check`.
Quoted absolute roots, `--root=`, parentheses and colon prefixes
remain checked. Raw quote or backslash bytes in directory names also use the slash-prefix
walk, alongside shell unquoting. Quote or backslash cuts after a glob, trailing
punctuation/glob runs, and quoted sibling paths followed by punctuation are covered.
A path that vanishes while it is checked is treated as absent.
A symlink is not followed only when this user can neither read nor follow it;
otherwise a denied read fails closed.
The sibling exemption requires an unmatched opening quote of the same kind on that line.
The three diagnostics `brace glob with wildcards is not checked`,
`brace expansion too large to check`, and `glob too large to check` mean the
brief could not be checked: the child exits 3 with exactly one diagnostic and
the worker returns 2 with `brief-check-failed` (no reviewer launched).
Open-brace prefix cost is linear and memoized. Known fail-closed refusals include
an unquoted sibling `<copy>. It is fine`. Dense globs over a large real directory,
such as hundreds of `/usr/*/*/qN` tokens on one line, can take tens of seconds
and fail closed at the 120 s bound.

Before the first glob character, the fallback judges existing literals after
unquoting and judging every cut in trailing punctuation and `_` runs, then checks existing prefixes at
non-path bytes when the stripped literal is missing.
Known fail-closed refusals include a quoted sibling whose name globs to the live
root (`"<P>/repo? copy/a.md"`) and a trailing question mark matching a sibling
(`Did you mean "<P>/repo"?`).

A sibling glob whose glob component has `+ @ ( = # ~` or a UTF-8 byte after
the wildcard (for example, `<parent>/repo*+old/x`) is also a known fail-closed
refusal: prefix checks cut at those bytes.

These brief checks guard against accidentally naming the live checkout or home secrets;
they are not a security boundary. The OS permission profile supplies the read restriction described below.
The bounded worker check covers glued roots (including spaces), lexical and resolved
symlinks, dangling targets, clone-relative paths and common shell home/environment
spellings. Internal errors, timeouts, or the could-not-check diagnostics
`brace glob with wildcards is not checked`, `brace expansion too large to check`,
and `glob too large to check` refuse before launch as exit 2 `brief-check-failed`;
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

The gate passes a single mode-0600 private probe-cache file to all workers and removes its
temporary directory on exit. `--probe-cache <file>` supplies a caller-managed alternative.
See [the command reference](commands.md#review-gate) for the full flags and result contract.
