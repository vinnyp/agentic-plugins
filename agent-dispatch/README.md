# agent-dispatch

**agent-dispatch hands a unit of work to another agent CLI and gives you back a verdict you can
trust.** You write a brief; it runs `codex`, `agy` (Antigravity/Gemini) or `claude` against a repo
under an external timeout, and hands back a classified result — with exit codes that tell an
out-of-credit account apart from a failing build. On the codex/agy coding path it wraps every run
in a preflight → timeout → completion-marker → **hard revert** safety net that hand-rolling
`codex exec` / `agy < brief` / `claude -p` does not give you. It can also *drive* a live agent TUI
over tmux or cmux when you need a real, persistent, watchable session instead of a one-shot.

It is for anyone who already runs coding agents from the shell and is tired of hand-rolling the
same safety wrapper: the timeout that the agent's own `--print-timeout` doesn't honour, the
"did it actually change anything?" check, the revert that doesn't eat a concurrent session's work,
and the exit code that tells an out-of-credit account apart from a failing build.

Coding dispatch refuses build commands that invoke a detected runner with `--only`
or `--changed` or `--shard` in the same simple command, exiting 2 before agent launch only
when the runner carries the `agent-dispatch-run-tests: partial runs exit 4` signature.
Other runners receive a TTL-deduped advisory for partial flags in the same simple
command. Quoted flags count; shell comments and flags on subsequent commands do
not select a partial gate. Use the full runner as the build gate.

**Review workspaces.** agy reviews use a disposable private clone with mirrored refs,
private global Git config; origin's fetch and push URLs point at a disabled path.
Other remotes and the operator's credential helper remain reachable, so the drift check,
not the clone, detects source changes. Unsuitable repos fall back to the live
workspace with permissions enforced; non-git directories are also supported with a warning.
Review output opens read-write to avoid blocking if a FIFO replaces the checked path;
each attempt truncates output before capture. Every runtime's review checks source state before and after;
critical drift exits 10 and stops the review gate. Inspect and restore the named changes before
committing, then re-run. See [the command reference](docs/commands.md#dispatch-worker).

Codex reviews run read-only in a minimal clone containing only the reviewed commit's
history, without unrelated refs, remotes, ignored files or submodule checkouts.
Codex is given only the clone through its cwd, `-C` and rewritten brief, and is told
to stay inside it. The review permission profile enforces the OS read restriction described below.
If an isolated clone cannot be built (including a non-Git target or LFS), they exit 3 with `no-isolated-clone`, without launching codex.
The brief's logical and physical repository roots are rewritten at path boundaries.
A `repo root:` line must identify the source top-level; range endpoints must resolve
to ancestors of HEAD. Violations exit 2 before cloning. Symbolic ranges are rewritten
to full SHAs because the clone contains only HEAD history and no symbolic refs.

The worker also checks glob prefixes before prose and glued suffixes, including
Markdown brackets, pipes, underscores, Unicode punctuation, NBSP, `#readme`,
`:42` and commas without a following space. It preserves the original pattern
while trying suffix-stripped alternatives. Diagnostics turn tab/CR/LF into spaces
and other C0, DEL and UTF-8-encoded C1 into `?`. Partial oversized expansions
refuse with `glob too large to check: <original brief excerpt>`.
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
spellings, glob/brace prefixes (including glob-first relative paths and final globs
followed by quoted or unquoted spaces, tabs, or sentence punctuation) and
quote/backslash segments. Live-checkout diagnostics turn tab/CR/LF into spaces and mask other C0, DEL
and UTF-8-encoded C1 controls as `?` before printing; oversized glob expansions refuse with a specific
diagnostic. Internal errors, timeouts, or the could-not-check diagnostics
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
Codex reviews are macOS-only; Linux refuses before any read probe with exit 2
`review-read-probe-failed`: the OS read restriction is not verified on Linux.
The `agent_dispatch_review` profile extends `:read-only` and denies the physical
HOME, passwd home, external CODEX_HOME, live checkout, common Git directory,
all linked worktrees, physical per-user temp (`getconf DARWIN_USER_TEMP_DIR`), physical absolute `$TMPDIR` (except `/`), `/private/tmp` and `/Volumes`.
The `/Volumes/Macintosh HD` alias targets are denied by their own home, checkout and temp rows.
State directories receive read exceptions under denied temp roots. Any deny row equal to or above the clone refuses the review, because entering the clone requires readable ancestors.
The clone lives in a private 0700 run directory under the physical per-user cache
(`getconf DARWIN_USER_CACHE_DIR`), in `dispatch-codex-review/` (created 0700).
Stale `dispatch-review-wt.*` clones older than six hours are reaped before allocation;
the run's clone is removed on exit. State stays under `$TMPDIR`.
Codex review timeouts above 330 minutes and `KILL_AFTER` above 300 seconds refuse with the existing `usage` reason.
That refusal exits 2 and keeps live reviews below the six-hour reap age.
`DISPATCH_CODEX_REVIEW_CACHE_DIR` overrides the cache for test/advanced use.
`DISPATCH_CODEX_USER_TEMP_DIR` adds a per-user temp deny directory for test/advanced use; the real getconf directory is always denied too. Empty or relative values refuse. A failed or non-absolute real temp getconf answer refuses with `review-read-config`.
The cache parent must be owned by the current user, have mode 0700 and not be a symlink.
Existing children of the cache directory and `dispatch-codex-review/` are denied except the clone and its ancestors. The clone also gets a redundant, harmless read row. Entries created after policy construction remain readable: denying any clone ancestor breaks `getcwd`, even with a read exception for the clone. Direct children of the physical per-user root that are not clone ancestors, including `0/`, `X/` and `T/` on macOS, are denied. `/private/var/tmp` is also denied.
Bundles and clone diagnostics stay in the private per-run state directory.
An unavailable, empty, relative or physically temp-root-nested cache refuses as
`review-read-probe-failed`; `/private/var/folders` as a whole is not denied.
Review shells run git with `GIT_CONFIG_GLOBAL=/dev/null`, so the user's global git config is not applied.
HOME must be set to an absolute existing directory, or exit 2 `review-read-config`
refuses launch. `/etc/codex/config.toml` refuses permissions, sandbox text or backslashes.
`/etc/codex/requirements.toml` is always scanned with the same refusal rules. Refusing even an administrative `allowed_sandbox_modes` setting is intentional: sandbox or permissions requirements can change the sandbox on which read denial relies; use agy for that review.
`/etc/codex/managed_config.toml` refuses permissions, default_permissions or sandbox
text anywhere (case-insensitive), backslashes, or an unreadable existing file.
`DISPATCH_CODEX_SYSTEM_CONFIG` and `DISPATCH_CODEX_MANAGED_CONFIG` add files to scan
for test/advanced use; the real system files are always scanned too.
macOS managed preferences delivered by MDM are not files
and are out of reach of this scan. The bounded self-test includes managed config
and uses an empty CODEX_HOME under the state directory. Cloud-delivered managed requirements need auth: the real run uses the real CODEX_HOME, so those requirements can apply to the run without applying to the self-test.
A live file read (tracked file, or Git HEAD for an empty tree), a physical HOME
listing, `/Volumes` listing, and regular files in per-user temp and beside the state directory must each fail at exit 1 with an
exact permission-denied diagnostic. An allowed read refuses as `review-read-unenforced`;
other failures, including timeouts, refuse as `review-read-probe-failed`.
A positive `/bin/sh` cd into the first tracked clone subdirectory (or the clone
root for a flat tree) must print its physical path; failure also refuses as
`review-read-probe-failed`. All three read refusal reasons report `skipped(not-launched)`
and print `codex withheld: the OS read restriction could not be enforced on this host (<reason>); text checks alone do not bound reads`.
The cross-model gate relays that explanation. The OS self-test runs on cache hits too.
Coding runs keep their existing config and sandbox flags. Existing brief and
identity checks remain a second layer; these text checks are not a security boundary.

The review-gate brief scan exempts the closing tail only when it matches the
resolved closing template, or the template followed by the requirements-mode
addendum, byte for byte, allowing one trailing newline.
In every mode, the worker identity check judges partial glob matches and refuses
nonempty expansions that report an error.
A symlink is not followed only when this user can neither read nor follow it.
If reading is denied but following succeeds or fails for another reason, the check fails closed.

The Go gate exempts opening preamble lines only when they match installed clauses.
Each decoded dirty entry must match current Git porcelain status, preserving
both rename parts separately. Each part must contain one or more components
separated by single `/` bytes, using only ASCII letters, digits, `.`, `_`, `-`.
Components cannot start with `-`, equal `.` or `..`, or equal `.git` in any case;
leading and trailing `/` are forbidden. Spaces and all other bytes are refused.
A violation prints `brief scan: dirty slot names a path outside the plain-path allowlist; refused`.
Parts resolve literally from the Git top-level, without trimming. Each existing
symlink prefix must resolve inside that top-level by filesystem identity; missing
later components are allowed. `none` names no path and clears even on a dirty tree.
Status is read only for a listed slot; a status failure keeps its own refusal note.
Other slot failures print `brief scan: dirty slot did not match the tree's dirty paths; refused`.
A mismatched dirty slot or a preamble that does not match the installed block
refuses the brief with a note; re-assemble it with the installed plugin.
The first single-token `repo root:` value is exempt only when it resolves to the
scan checkout's Git top-level. Mismatched closing tails emit a note and are
scanned in full. Both closing checks use the installed template and the shared
`templates/review-brief-requirements-addendum.md` when present.

Known limits of the TEXT checks are a path glued to a short flag (`-i~/.ssh/x`),
a code span splitting a path on a direct worker launch, and no home-secret check
on direct worker launches. On macOS, the OS read restriction on codex review runs
denies all of HOME, CODEX_HOME, the live checkout and its worktrees and covers
these gaps for codex. agy and Claude reviewers, and codex on Linux (where codex
reviews refuse), rely on the text checks alone.
A comma brace group refuses when any alternative (split on its top-level commas)
contains `*`, `?`, or a `[` followed later by `]`, or when either touching side
contains one of these forms, including quoted wildcards. Raw and decoded lines are scanned
independently of the 1024-byte path candidate window; only LF ends a line.
Touching text ends at space, tab or newline outside quotes and not escaped by an
odd number of backslashes. Backslash escapes a byte outside single quotes;
single quotes end only at another single quote. Unterminated quotes run to EOL.
CR, vertical tab and form feed are ordinary touching bytes. Separate prose such
as `Review src/*.go and {a,b} in prose` clears this rule.
The diagnostic is `brace glob with wildcards is not checked: <excerpt>` with
reason `brief-check-failed`, including clone-relative `bin/*.{sh,go}` patterns.
The excerpt spans the checked bytes (raw or decoded) from the left touching start through the
right touching end, capped at 200 bytes; tab/CR/LF become spaces; other C0, DEL and UTF-8-encoded C1 become `?`.
Known fail-closed refusals include `Is it {a,b}?`, regex `[0-9]{1,3}`, minified
JSON with arrays beside a group, and an unterminated quote with a wildcard
elsewhere on the line. `Don't change {a,b} here` clears without a wildcard.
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
The sibling exemption requires an unmatched opening quote of the same kind on that line.
The three diagnostics `brace glob with wildcards is not checked`,
`brace expansion too large to check`, and `glob too large to check` mean the
brief could not be checked: the child exits 3 with exactly one diagnostic and
the worker returns 2 with `brief-check-failed` (no reviewer launched).
Open-brace prefix cost is linear and memoized. Known fail-closed refusals include
an unquoted sibling `<copy>. It is fine`. Dense globs over a large real directory,
such as hundreds of `/usr/*/*/qN` tokens on one line, can take tens of seconds
and fail closed at the 120 s bound.

Before brace expansion, alternative counts are multiplied; a product above 256
refuses with `brace expansion too large to check: <excerpt>` using the same
excerpt and child exit 3. Eight two-way groups (256 patterns) are still checked.
This prevents partial brace expansion from hiding a glob error.

Both agy and codex refuse with exit 2 `dirty-path` when the original brief names
an uncommitted or untracked path. Commit the build first (the peer-review gate's
commit-then-review step) and re-run, or pass `--allow-dirty`. Exempt text consists
of the dispatch clauses starting at `- **Never touch a file you did not create.**`
through their first blank line, the `repo root:` line, and the closing template
only when it is an exact tail, optionally followed by the shared requirements
addendum. Text appended after it is scanned. Persona text is checked.

Comparison rejects malformed snapshot headers and NUL bytes, and reports failed input
feeds as input errors. Repository-state snapshots hash sensitive config values and replace URL userinfo
in config keys with the first 12 hex digits of its SHA-256 digest. Credentialed
keys remain distinct for change detection; change reports omit the userinfo.

Repository-state snapshots record sockets separately: existing sockets are silent,
a socket elsewhere in the git directory is never critical on its own, and new sockets
warn without changing the verdict. A socket at a hashed metadata path counts as changed
metadata, and a socket that replaces an existing hook counts as a removed hook; a new
socket anywhere else, `hooks/` included, only warns. FIFOs and devices remain critical.

Review drift checks hash Git exclude, attributes, and alternates files. Snapshots and change lists stay in dispatcher shell memory; on-disk
tampering cannot replace captured verdict data.

See the drift gate’s [limits](docs/commands.md#limits) for the write boundary it does not provide.

Installed Antigravity personas are reachable through
`dispatch-worker --runtime agy --agent NAME`. The wrapper validates `NAME` against `agy agent`
before launch, so a typo fails loudly instead of silently using the general assistant.

> ⚠️ **Read this before your first dispatch.** Dispatched agents run **as you — unsandboxed, with
> your filesystem, your on-disk credentials, and your network**. The coding path invokes
> `codex exec --dangerously-bypass-approvals-and-sandbox` / `agy --dangerously-skip-permissions`;
> there is no opt-out flag. The revert net covers the **git working tree of the target repo and
> nothing else** — files written outside it, packages installed, and requests sent are neither
> undone nor detected, and `dispatch-worker` (every `claude` dispatch) has no revert net at all.
> **If the repo is untrusted, run agent-dispatch inside a VM or container.** Full contract:
> [Safety and data flow](docs/safety-and-data-flow.md).

**How much net you get depends on the command.** This is the most important thing to know before
your first run:

| | `coding-dispatch.sh` / `coding-build-phase.sh`<br>(codex, agy) | `dispatch-worker`<br>(reviews, one-shots, `--ceremony` edits, **every** `claude` dispatch) |
|---|---|---|
| Runtime preflight | yes — `coding-preflight.sh` (codex and agy only; there is no claude branch) | agy only (an inline auth probe); none for codex or claude |
| External timeout | yes | yes |
| Build gate on the result | yes (`build-cmd`) | no |
| Completion marker checked | yes | no — the agy edit preamble asks the agent for one, but nothing reads it back |
| Scope gate (`--allow-path`) | yes | no |
| Hard revert on failure | yes | **no** |

Codex preflight now verifies a real shell-tool invocation in a disposable cache
repository before reporting ready. Shell failures and hangs fail closed; see the
[preflight command reference](docs/commands.md#coding-preflightsh) for timeout,
opt-out, and code-mode-host troubleshooting.

So an edit through `coding-dispatch.sh` either leaves reviewable changes in the tree (or a salvaged
diff in `--worktree` mode) or resets uncommitted changes to HEAD after saving a checked patch. Anything through
`dispatch-worker` is bounded and classified, but **never reverted**: a partial or failed edit stays
exactly where the agent left it. See
[What this does NOT protect](docs/safety-and-data-flow.md#what-this-does-not-protect) for what a
git-level revert cannot undo.

On INT/TERM, `coding-dispatch.sh` stops its worker before cleanup and reports
`DISPATCH=fail: interrupted (signal)`. HUP is handled alongside INT/TERM; with timeout
available, cleanup escalates TERM to KILL for the worker process group after about five seconds.
Foreground build gates defer trapped signals until they return. In-place uncommitted changes revert to HEAD unless
`--keep-on-fail` applies; worker commits remain and are named. Worktree changes
are retained with a failure patch. Fresh unnamed empty worktrees are removed.

It is **not** an agent, a model, or a sandbox. It does not write code, choose a model for you, or
contain the agent it launches.

## Requirements

`coding-dispatch.sh` also requires `/usr/bin/perl` with `MIME::Base64` and `Digest::SHA`.

`bash` 3.2+, `git`, and `jq` are needed for the core dispatch commands; `timeout`, `gtimeout`, or the bundled
`perl` helper bounds agent runs. Runs are unbounded only if none is usable; coreutils is
not required for a bound. The agent CLIs (`codex`, `agy`, `claude`), `tmux`/`cmux` for the drive scripts,
`python3` for `run-long-gate.sh`, `shellcheck`, and a Go toolchain (for the `review-gate` CLI) are
each optional and needed only for their own feature. macOS and Linux are both supported. Full
per-command table: [Command reference → Requirements](docs/commands.md#requirements).

## Install

```bash
claude plugin marketplace add vinnyp/agentic-plugins
claude plugin install agent-dispatch@agentic-plugins
```

Then put the entrypoints on your `PATH` — they are ordinary shell scripts and are meant to be
callable by bare name from any project:

```bash
agent-dispatch-doctor --install     # symlinks every entrypoint into ~/.local/bin
```

`--install` is idempotent: it refuses to overwrite a real file or hijack another tool's command.
Verify with `agent-dispatch-doctor`; check 7 compares PATH versions with the enabled
Claude Code plugin installation and reports a repair command for mismatches
(exit `0` all pass, `1` any FAIL, `2` any WARN). See
[`agent-dispatch-doctor`](docs/commands.md#agent-dispatch-doctor) for the full report and exit-code
contract.

## Quickstart

The single most common flow — one coding dispatch with a build gate, run in an isolated worktree:

```bash
coding-preflight.sh codex          # once per session, when you opt into a runtime

cat > /tmp/task.md <<'EOF'
Add a --json flag to cmd/report that prints the same summary as JSON.
Write the test first. Do not push.
Follow dispatch's appended completion instructions.
EOF

coding-dispatch.sh codex ~/code/myrepo /tmp/task.md "go test ./..."
```

Worktree mode is the default; `--in-place` opts into the caller's checkout.
In place, the worker commits on the caller's current branch. These commits run
the repository's hooks on unchecked work, including a post-commit hook that pushes.
The build phase's own commit in its worktree also runs repository hooks, as before.
Use lockfile-exact setup, for example `--setup "npm ci"` or `--setup "uv sync --frozen"`.
Read the [result and strike rules](docs/commands.md#the-3-strike-rule) before retrying.

On success the final stdout line is `DISPATCH_RESULT kind=ok reason=changes` or
`DISPATCH_RESULT kind=ok reason=noop` and the changes are left **uncommitted** in the worktree for you
to review and land; on failure the diff is salvaged (or the tree hard-reset) and the pre-revert
patch path is printed. The other flows — a plan-driven build phase, a briefed peer review, and
driving a live tmux/cmux session — are documented per command in the
[command reference](docs/commands.md).

Mutation sweeps refuse shell operators during argument parsing, allow a five-second
child-exit grace, and report leftover processes as errors. Missing results take
precedence over errors. See [command details](docs/commands.md#mutation-sweepsh)
for timeout, capture-storage, and isolation limits.

Mutation tree fingerprints use portable permission bits with GNU and BSD stat;
mtime and ownership checks use the same shared stat dialect detection. Special
permission bits are excluded from fingerprints. `mutation-verify.sh` supports
symlinked entrypoints and refuses to run when its required stat helper is missing.

## Documentation

- **[Command reference](docs/commands.md)** — every entrypoint (`coding-dispatch.sh`,
  `coding-build-phase.sh`, `coding-preflight.sh`, `dispatch-worker`, `drive-cold-session.sh`,
  `drive-cmux-session.sh`, `agent-dispatch-doctor`, `run-long-gate.sh`, `gate-run.sh`,
  `mutation-verify.sh`, `mutation-sweep.sh`, `review-pin.sh`, `review-log-status`, `review-build-commit.sh`, `ensure-review-gate.sh`, `review-gate`): synopsis, flags,
  exit codes, environment variables, artifact paths, plus the full requirements table.
  Copy-mode sweeps bound each mutant with `--timeout` and report errors separately
  from inconclusive exits 1/3; exit 0 means every mutant was measured without errors.
- **[Safety and data flow](docs/safety-and-data-flow.md)** — what the revert net covers and what it
  does not, the dirty-tree refusal, and exactly what leaves your machine to which provider.
- **[The peer-review gate](docs/peer-review-gate.md)** — the tiered-review capability: the
  `running-the-peer-review-gate` skill and the `review-gate` CLI (brief / cross-model / log-new),
  and the cross-model egress disclosure. Measurement-shaped changes require a design
  note and resolved design round before building, recorded with `log-new --design-round`.
  Three modes: `build` (a diff, post-build) and `design` (a
  spec/design doc, pre-build) each run to a single completed gate within this skill; `requirements`
  (a PRD/requirements doc) runs exactly **one round per invocation** — the multi-round loop
  (fences, owner adjudication, delta verification, lock) belongs to the caller:
  `operator-agents:writing-prds`, or `operator-agents:writing-agent-prds` for an agent PRD.
- **[Worktree isolation](docs/worktree-isolation.md)** — why `--worktree`, where worktrees land,
  landing the work, salvage on failure, and pruning.
- **[Operating rules and troubleshooting](docs/operating-and-troubleshooting.md)** — the 3-strike
  rule, the dirty-tree rule, verifying commits after `DISPATCH=ok`, the review pin, and the failure
  playbook.

### Skills

- **`dispatching-into-a-worktree`** — isolate a coding dispatch's hard-revert from a shared checkout.
- **`validating-agent-bootstrap`** — verify a repo's cold-start context is actually sufficient.
- **`stubbing-external-agents-in-tests`** — stub `agy`/`codex`/`claude` so tests never spawn a real agent.

## Testing

```bash
bash bin/run-tests.sh
# Stock macOS contract: bash bin/run-stock-gate.sh (see command reference)
```

Review output readers get a bounded EOF drain interval after runtime descendants
are killed. Readers still held open by escaped writers are stopped after that
interval. A nonzero reader exit still fails capture; EOF or a reader explicitly
stopped by the supervisor preserves the runtime result. A codex review refused
before launch reports
`DISPATCH_REVIEW_STATE=skipped(not-launched)`.

Repository-state conformance fixtures use an explicit minimal Git template. Hook
cases install their own payloads and sample hooks, so repeated snapshots avoid
hashing unrelated platform template files.

Each top-level runner checks `ps` availability against its own PATH, including
nested runs. Internal suite wrappers inherit that invocation’s cached result.

Runs every `bin/test-*.sh` and `test/*.sh` suite in parallel by default, then
`shellcheck --severity=warning` over the non-test entrypoints when installed. Use `-j <jobs>`
to set concurrency and `--changed` or `--only <suite>[,<suite>...]` to iterate on a subset.
`--shard I/N` balances discovered suites using greedy longest-duration-first
assignment from `test/suite-durations.tsv`, retaining basename execution order.
Refresh the table from CI `PASS <suite> (<N>s)` lines, preferring macOS seconds
and falling back to Linux; map basenames to discovered paths and sort by path.
Add every new suite to the table. Missing measurements use its median or 1 second
when unavailable, with a `SHARD NOTE:` diagnostic. `--list` previews selected
paths without executing suites or shellcheck. If discovery finds no suites, every
mode exits 1 and reports the error on stderr.
Timing failures beyond four retried suites report
`RETRY SKIPPED <suite> (retry limit: 4 suites)` and retain their first result.
The runner warns when the physical TMPDIR is under a root denied by codex review
(HOME, the passwd home, `/private/tmp`, `/private/var/tmp`, or `/Volumes`).
The warning does not change the exit code. Use a TMPDIR outside HOME, the passwd home,
`/private/tmp`, `/private/var/tmp` and `/Volumes`, such as
`getconf DARWIN_USER_TEMP_DIR` on macOS.
The four-suite retry bound and `RUN_TESTS_RETRY_BUDGET` apply per invocation;
each CI shard has its own limits to bound its wall time.
Run all N shards together to make the gate; only shard 1 runs shellcheck.
Each passing shard exits 0 with `SHARD PASS I/N`. A shard alone is not the gate.
A passing partial run exits 4 and is never the gate; run the full gate before each review
round and before handing back. Suites allow surviving children 5 seconds to exit
before reporting a process leak. See [run-tests.sh](docs/commands.md#run-testssh) for selection,
timeouts, exit codes, and reporting.

The full test runner retries timing failures serially once after the parallel batch,
including in CI, for at most four qualifying suites in run order. Only
runner timeouts/kills and failures of suites whose basename matches `test-conformance-*.sh` with a line starting with
`FAIL: scenario budget exceeded` qualify. The conformance `run.sh` emits this marker
when a scenario’s final attempt times out;
standalone `harness timeout:` notices do not. Ordinary failures, missing results,
and process leaks are never retried. Each retry uses the smaller of the effective
suite timeout and remaining retry budget, and doubles the inherited `DISPATCH_CONFORMANCE_BUDGET_SCALE` (default 1, capped at 99).
A passing retry reports `FLAKY-UNDER-LOAD` with the first attempt's reason and last
20 log lines (prefixed with `  | `), counts as passed, and retains `.first.log`,
`.first.rc`, `.first.secs`, optional `.first.why`, and `.flaky` in kept logs.
`RUN_TESTS_RETRY_BUDGET` defaults to 900 positive integer seconds: retries that
have less than the first attempt’s seconds (capped at the effective timeout for
timeout/killed results) or less than 1 second remaining are skipped, reporting
`RETRY SKIPPED <suite> (retry budget: <N>s left, needs <M>s)` with the admission requirement. A budget-capped
retry reports `RETRY <suite> (first: <reason>, capped at <N>s)`. Actual
retry seconds reduce the budget; total retry time is bounded by the budget plus one kill grace.
`test/conformance/run.sh` caps each scenario at max(2x listed budget, 60 s).
Doubling the scale adds no time for scenarios already at that cap; running alone
is the retry’s main relief.

The clone-worker suite (`bin/test-dispatch-worker-codex-clone.sh`) has a 900-second
first-attempt timeout floor; a larger `RUN_TESTS_TIMEOUT` or `--timeout` takes precedence.

The suites **stub `codex`, `agy` and `claude` on `PATH`** and never launch a real agent — no
network, no tokens, no OAuth prompt. If you add a suite that shells `coding-dispatch.sh`,
`coding-build-phase.sh` or `dispatch-worker`, source `bin/lib/test-env-reset.sh` and call
`reset_dispatch_env` before the body, so an operator's exported `CODING_DISPATCH_TIMEOUT` (or any
other knob) cannot redden your suite; a completeness check fails if a new knob is added without
being registered there.

Passing full and partial runs remove their run directory unless `RUN_TESTS_KEEP_LOGS=1`.
The runner prints sorted per-suite timings, counts, slowest suites, failure logs,
then lifted `SKIP` lines, shellcheck (full only), total wall time, and a final
`GATE PASS:`, `GATE FAIL:`, or `PARTIAL RUN:` line. See the command reference for
`NOT RUN`, `FAIL (no result)`, usage, and the changes from the previous runner.

See [changes from the previous runner](docs/commands.md#changed-from-the-previous-runner)
for the compatibility changes.

Interrupted runs end with `INTERRUPTED: …` then `Total wall:` and no verdict line.
TIMEOUT/KILLED indicate enforced limits; suites leaving children running fail with
`FAIL <suite> (exited N; left processes running)`.

## Contributing

Issues and pull requests are welcome. Keep `bin/run-tests.sh` green, keep shellcheck clean at
`--severity=warning`, and add a test that fails when your change is reverted — the suite's
convention is to assert the observable effect (what the child process saw, what is on disk, what
the exit code was), not that a line of code exists.

A change that alters behaviour captured by the conformance goldens re-records the affected
goldens deliberately and says so in the PR (see [`docs/freeze.md`](docs/freeze.md)).

agy role defaults live in [`bin/lib/agy-models.sh`](bin/lib/agy-models.sh): coding uses
Neon Medium and review uses Neon High. Preflight and dispatch-worker validate the
effective model against live `agy models`; the doctor checks both pins. On drift,
run `agy models` and edit that file, or use `--model`/`MODEL` on dispatch-worker or
`AGY_MODEL` for coding as a one-off override. Inconclusive auth probes warn and skip
the model check. See [commands](docs/commands.md) for details.

The codex preflight shell probe hashes a nonce in a private cache repository and
reports `CODEX_EXEC_PROBE=ok|inconclusive|skipped`. Its default bound is 75s plus
a 10s kill grace; see [commands](docs/commands.md) for overrides and
[data flow](docs/safety-and-data-flow.md) for provider context and retained artifacts.

The codex shell probe requests the digest tool available on PATH (`shasum -a 256`
or `sha256sum`) and cleans up on HUP, INT, or TERM. If its cache directory has
unsafe permissions, set that directory to mode 700 as shown in the diagnostic.
Model overrides may omit only the final hyphen segment of an offered ID (normally
its tier), e.g. `gemini-4-neon` for `gemini-4-neon-high` (agy then picks among the offered tiers). With today's IDs,
`gemini` or `gemini-4` match nothing.

## License

MIT.

The standalone command handles INT, TERM and HUP promptly, removes its temporary state,
and leaves interrupted snapshots unreadable. Completion records must agree with the
bounded child’s exit status; scripts reach the child through a pipe. Compare and
snapshot data stay in memory and return through an unlinked result channel.

`repo-state-check snapshot` requires an absolute repository directory; relative and empty
paths exit 64 with a named diagnostic after marking the output `unreadable`.

Review drift snapshots and the standalone `repo-state-check` are bounded
(`DISPATCH_SNAPSHOT_TIMEOUT_SECS` overrides the limit; default 120 seconds for
`dispatch-worker`, 60 for `repo-state-check`). Normal snapshots return immediately; the bound uses coreutils
`timeout`/`gtimeout` when available and an isolated watchdog otherwise. History metadata changes are critical; concurrent upstream pulls
remain warnings. See [commands and known limits](docs/commands.md#limits).

Review launch-time git setup fails closed with exit 3 before launching a reviewer.
`DISPATCH_CLONE_TIMEOUT_SECS` bounds clone creation (default 600 seconds);
`DISPATCH_SNAPSHOT_TIMEOUT_SECS` bounds the launch probe and state checks.

Review launch refuses when bounded setup fails or the agy/codex dirty-status probe fails
inside a Git work tree. Non-Git agy targets continue to run non-hermetically.
Every review runtime (agy, codex and claude) applies the same byte floor and evidence gate
before accepting success. With the evidence gate enabled, a body containing both a
labelled severity and a file:line citation waives the byte minimum. With evidence
checking disabled the byte minimum still applies. Review stdout is buffered privately
and printed once after final
classification, after removing the clone and heavy state; stderr streams during execution.
Body and probe files live under the reaped private state directory. Output-reader
failures exit 3 `environment` rather than accepting a truncated capture. Successful bodies retain their exact bytes.
Non-zero bodies are framed with `[TRUNCATED: <reason>]` and `[END TRUNCATED]`, using the
final `DISPATCH_RESULT` reason, including timeout, signal and source drift. Empty bodies print
nothing. This changes behaviour for direct callers that read review stdout live.

Agy review output replaces existing caller output and timeout attempts; capture
descriptors are closed in reviewer children. Snapshot failures retain their diagnostic reason.
Agy authentication refusals retain exit 7 before the dirty-status refusal.
Drift diagnostics retain every change even when the reviewer removes its state
directory, and omit empty change-list lines.
Interrupted runtimes report `skipped(not-checked)` until drift checking completes.
Temporary output reads are bounded even if a runtime replaces their paths with FIFOs.
Edit dispatch and build phases refuse when review pin status returns exit 3
(the bounded check timed out or could not complete). Other nonzero statuses,
including a missing or non-executable review-pin helper, allow edits to proceed.

For coding runs, timeout or interruption kills remaining descendants in the
timer’s process group; normal exits preserve background children. Review runs
clean up their anchored runtime group on normal exit too, and abandon output
readers after the grace even when escaped descendants hold streams open.
The stock gate streams its output while retaining a copy for the skip audit.
`run-stock-gate.sh --shard I/N` runs and audits one shard; CI requires all four macOS
shards to pass. Linux runs three balanced shards alongside a separate Lint job;
the required Validate check succeeds only when Lint and all Linux shards succeed. The audit checks executed suites and rejects manifest owners
absent from both the executed and full discovered suite lists.

Coding dispatch cancels before launching a worker when signalled and restores rollback
handling after gates. Failure compatibility lines include the patch or salvage location.
Results logs prefix each record with `v=1 run=<id> ts=<UTC timestamp>` to identify
concurrent runs. Timeout evidence uses rounded-up seconds.

Coding dispatch now ends stdout with a typed `DISPATCH_RESULT` record and records
worker evidence in the Git common directory. See [the command contract](docs/commands.md#coding-dispatchsh)
for the reason table, exit codes, output streams and results log.

Failure cleanup requires a successful patch capture and write. Capture or write failures
leave work intact; failed reverts and removals are reported explicitly. Interrupted final
results record the reached outcome in the results log. See [command details](docs/commands.md)
and [recovery steps](docs/operating-and-troubleshooting.md).

Failure patches are binary-safe and apply with `git apply`. A capture failure names the step that failed.

Before any revert or removal, the binary-safe patch is checked with `git apply --cached --check` against the base in a throwaway index.

Completion requires worker exit zero and a worker-written `_coding-result.json` with
`{"status":"complete"}`, written last. Dispatch never synthesizes completion. In-place
is selected with `--in-place`; its final prompt asks the worker to commit first,
optionally using `--commit-subject`. Worktree workers leave changes uncommitted.
See [commands](docs/commands.md) for marker rejection and exit-code details.

A successful coding dispatch requires a trusted build-gate verdict for changes.
In-place workers must commit before writing their completion marker; worktree
workers still leave changes uncommitted. Changes without a gate, uncommitted
in-place work, untrusted gate trees and gate HEAD movement return exit 12.
Gates receive `CODING_DISPATCH_BASE_SHA` for selecting the worker's changed files.
See [command contracts](docs/commands.md) for verdict records and advisories.

Failed coding runs save unique binary patches under the common Git directory's
`coding-dispatch-fail-patches/` directory before discarding uncommitted work.
In-place rollback targets HEAD and preserves worker commits, which the failure
line names. Worktree cleanup deletes only branches with no commits since their
base; named empty worktrees remain available for reuse. See
[commands](docs/commands.md) for the failure recovery contract.

Worktree gates see a temporary snapshot commit containing the worker's uncommitted
files, then restore HEAD and the index without changing working files. Dispatch
prints recovery commands before moving HEAD, keeps crashed snapshots locked, and
checks for stranded snapshots on every run across all registered checkouts. Dispatch
worktrees retain the namespace of the checkout that launched them. See [recovery guidance](docs/operating-and-troubleshooting.md#recovering-a-gate-snapshot).

Edit dispatch now defaults to an isolated worktree. Use `--in-place` for the
original checkout, and `--setup "<cmd>"` to provision ignored dependencies in a
new worktree. See [command reference](docs/commands.md) for reuse and setup rules.

The build phase uses one isolated worktree by default. In worktree mode, a task that stops without a marker and without a reason is tried once more after its changes are saved as a patch; see [docs/commands.md](docs/commands.md). Use `--in-place` for the original
checkout, or resume a kept worktree with `CODING_DISPATCH_WORKTREE`. Phase stops preserve
dispatch's typed result and exit code. HUP, INT, and TERM forward TERM to the running
dispatch, wait for it, and stop the phase as interrupted with exit 143. See [the phase command](docs/commands.md#coding-build-phasesh)
for provisioning options, result formats, and empty-worktree cleanup.

Conformance scenario budgets support `DISPATCH_CONFORMANCE_BUDGET_SCALE` (1–99, default 1),
capped at `max(2x listed, 60s)`. Each timed-out attempt reports its ID and budgets
to stderr; see [the conformance harness](test/conformance/README.md).
The conformance self-test forwards TERM to its active re-recording helper on exit,
reaps it before removing scratch files, and completes cleanup through repeated
TERM, INT, HUP, or USR1 signals. Initial HUP and USR1 use the host shell’s
signal-derived exit status. Timing regressions measure runtime cleanup after
readiness where possible; distinguishing grace bounds scale with the same budget knob.

Worker exit normalization applies only to `--review`; other runs preserve the runtime's
exit status. Review state reports the would-be exit before a source-drift override in
`original_rc`. When normalization changes the runtime exit, a stderr diagnostic names
the native exit, reported exit, and reason before `DISPATCH_RESULT`.

The coding dispatch and build-phase tools share their result-kind exit codes through
`bin/lib/result-kinds.sh`. Keep the whole `bin/lib/` directory beside the tools when copying an installation.

Dispatch requires Perl with MIME::Base64 and Digest::SHA. It uses a usable
`/usr/bin/perl`, then Perl on PATH. The settings check reports changes; it is
not a sandbox. New submodule URL and active keys are notes; changing existing
keys or replace refs rejects the run.

Agents, gates, setup, worktree creation, build-phase Git, probes and worker runtimes start with an allowlisted environment. Use `--pass-env NAME` (or `--pass-env=NAME`) for all scopes or `--pass-env-gate NAME` (or `--pass-env-gate=NAME`) for gate scope. Pass names, never values: invalid entries are reported by source and position without echoing the token. Dispatch also clears repository-local Git redirects before its own Git operations. Gate credentials are readable by code the agent writes; use low-privilege test credentials. See [Environment](docs/commands.md#environment) for the policy, runtime login names, evidence and migration escape hatch.

Every `dispatch-worker --review` run ends stderr with
`DISPATCH_RESULT kind=<kind> reason=<reason>`. Read only that final line and the
exit code; the adjacent `DISPATCH_REVIEW_COMMIT` identifies the reviewed commit.
Review kinds are the portable field; review exits do not follow coding-dispatch’s
result-kinds table. Stdout is the review body. Runtime 124 stays 124; supervisor
125 and exec failures 126/127 become 3; other nonzero statuses, including 137, become 15. See the [worker exit contract](docs/commands.md#dispatch-worker).

After its smoke probe, review dispatch makes one review attempt and requires an enforceable timeout
(default 15m). Empty `TIMEOUT` or `--timeout ''` means the default. Durations use
`^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$`; zero or malformed `TIMEOUT` and
`KILL_AFTER` return 2. Reviews support agy, codex and claude only. Missing readable
`lib/review-runtime`, resolved Perl with POSIX/Time::HiRes, or `tee` returns 3
before launch. `--review --help` is help only and emits no review footer.

An anchor reserves the review runtime group until the final signal. Bounds apply to the entire group: TERM at the
bound, then KILL after `KILL_AFTER` (default 30s). Output readers are abandoned
after the grace so inherited pipes cannot keep a completed review open.

A worker INT or TERM sends TERM to the supervisor, which TERMs the runtime group.

Agy and codex reviews first prove their shell tool works by hashing a private nonce with
the same runtime command, model, agent, environment and permissions as the review. This
also applies to non-hermetic agy; claude reviews are not probed. Set
`DISPATCH_PROBE_TIMEOUT_SECS` (positive integer, default 35) to bound the probe. Exit 14
reports `unavailable/smoke-probe-failed` or `unavailable/smoke-probe-timeout` and leaves the
review not launched. `--probe-cache <file>` caches passes and ordinary failures by full probe argv and clone/non-clone cwd kind;
the generated clone path is normalized in the key. Timeouts, environment failures (125/126/127),
signal deaths and codex auth/limit failures are never cached.
Only owned regular files are accepted, with mode-600 creation and atomic updates. See
[the probe contract](docs/commands.md#dispatch-worker) for prompts and stub steps.

Probe options apply only to agy/codex reviews; coding runs and claude reviews ignore
both the cache and probe timeout setting. Cache files must be owned regular files
without group/world write permission. Unsafe files exit 2; cache read failures exit
3 `environment`, and write failures warn and continue. Codex probe auth/config and
usage-limit banners retain exits 5 and 6. Failed probes print at most five stderr
lines with nonce and digest redacted. Markdown-wrapped digests pass; agy's nonce
output must be a regular, non-symlink file of at most 4 KiB. The timeout marker is
private to the dispatcher, outside the directory named in the prompt. A failed
agy probe still checks source drift. Setup refusals report `skipped(not-launched)`.

`review-gate cross-model` supports ordered agy/codex handover with per-brief visibility
checks and a path scan before codex egress. The scan exempts the exact installed persona
body only when followed by the standard separator and its matching review header
(after any dispatch preamble and blank lines). Changed bodies and text from the header
onward receive the full scan. Codex backup is enabled when
`REVIEW_GATE_CODEX_BACKUP` is unset or `enabled`; `disabled` disables it.
Empty or any other value exits 1 before a worker runs. See
[the command contract](docs/commands.md#review-gate) for approval, visibility caps,
runtime ordering and shared probe caches.

The runtime fails closed when the supervisor cannot establish its process group.

Cross-model review snapshots briefs before scanning, bounds attempts with a gate deadline,
and cleans worker process groups on deadlines or signals. It can append validated outcomes
with `--log`; every completed run writes a private atomic outcome record under the XDG
state directory. See [the review gate guide](docs/peer-review-gate.md) for bounds and recording
failures and [the command contract](docs/commands.md#review-gate) for path clearance,
handover, result persistence and validation exits.

BUILD mode can commit only its declared changes with `review-build-commit.sh`, launch
`review-gate cross-model --expect-head <sha>`, and render the validated outcome with
`review-gate pr-body`. Include that block in the PR body and confirm its presence with
`review-gate pr-check --repo owner/name --pr <n>`. The presence check validates shape,
not authenticity; a PR author can paste a block. See [commands](docs/commands.md).

The peer-review skill now carries BUILD mode from declared-path commit through pinned
cross-model review and PR outcome verification. Public human and agent PRs require a
full-diff different-model attempt (code-free bot release bumps are exempt). Keep public
review logs local and ignored; paste `review-gate pr-body` output into the PR and run
`review-gate pr-check` before reporting completion. See [the skill](skills/running-the-peer-review-gate/SKILL.md).

Test-only read-policy seams: `DISPATCH_TEST_FAIL_PROBE_SETUP=probe-home|temp-probe|usertemp-probe` forces the named setup refusal with `review-read-probe-failed`. The conformance comparator accepts `DISPATCH_TEST_PASSWD_HOME` to exercise passwd-home normalization independently of the host account. Leave both unset outside tests. The clone suite's `hygiene` rows pin probe/exec configuration, setup diagnostics, sibling worktree denies, and private temporary-directory cleanup on success, failure, timeout and signal.
Codex captures and agy temporary brief and review files use explicit `TMPDIR` templates, including on BSD; owned files are removed on success, failure, timeout and signal. Caller-supplied review output files remain caller-owned.
