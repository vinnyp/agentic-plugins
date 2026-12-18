# Operating rules and troubleshooting

The conventions the exit codes assume you follow, and how to read the failures when they don't.
The per-command exit-code tables live in the [command reference](commands.md).

A HUP, INT, or TERM to `coding-dispatch.sh` stops the worker before reverting or
salvaging changes and exits 143. With timeout available, escalation kills the worker's
process group after about five seconds. Without timeout, only the worker PID is signalled.
During a build gate, these signals stop the gate's process group with TERM and
KILL after 15 seconds, then restore the snapshot and exit 143.

## Operating rules

These are the rules the exit codes assume you are following. They are not enforced by code.

**The 3-strike rule.** Use the complete [kind/reason action table](commands.md#the-3-strike-rule).
After three consecutive strikes on the same task, finish it yourself. For unavailable
capacity, finish it yourself without retrying the agent.

**The dirty-tree rule.** Keep the default worktree mode for a shared checkout. Only
`--in-place` uses the caller's checkout and requires it to be clean.

**Verify the delivered work.** Read the final stdout `DISPATCH_RESULT` and matching
exit code as described in [Reading a result](commands.md#reading-a-result).
In-place workers commit; worktree workers leave edits uncommitted. Worker commits
are preserved even on failure. A phase commits only after kind=ok and exit 0.
Inspect the branch log and status before landing it.

**Set the full ship gate.** `--build-cmd` should be what the repo enforces at ship: lint *and*
tests. `coding-dispatch.sh` prints an advisory when your build command skips a `Makefile` target
named `pr-ready`/`check`/`ci`/`gate`/`lint`/`test`, or a `bin/run-tests.sh`-style runner it finds
at `bin/run-tests.sh`, `run-tests.sh`, or `scripts/test.sh` in the workdir.
Refusal applies only to runner files containing the exact signature line
`# agent-dispatch-run-tests: partial runs exit 4`. A simple command (split on
`&&`, `||`, `;`, or `|`) must invoke that runner and contain a whole `--only`
or `--changed` token (including `--only=…`). Nested paths such as
`agent-dispatch/bin/run-tests.sh` are checked relative to the workdir too.
The refusal exits 2 before agent launch and is never deduplicated. Other
runners receive a non-blocking, TTL-deduped `gate-target advisory` when their
command selects a partial gate. Quoted flag tokens are also recognized.
Whitespace-preceded shell comments are ignored. Flags on other commands do not
trigger refusal or a partial-gate advisory.
Use the full runner as the build gate.
It will not pick a gate for you.

**Respect the review pin.** While a review is pinned, dispatches into that repo refuse with exit
9. That is the point — the reviewer is reading a specific HEAD. If a pin is left behind by a
killed review, `review-pin.sh release <workdir>` clears it, and it expires on its own after
`DISPATCH_REVIEW_PIN_TTL_SECS` (4h).

## Troubleshooting

**Start with the doctor.** `agent-dispatch-doctor` checks that every entrypoint is on PATH and
executable, that `lib/` is *not* on PATH, that codex and agy are present, that `agy models` works,
that both pinned agy role models still exist (missing models fail loudly), and that the
entrypoints are shellcheck-clean. If preflight, dispatch-worker or the doctor reports a
missing model, run `agy models` and update `bin/lib/agy-models.sh`. Use `--model`/`MODEL`
on dispatch-worker or `AGY_MODEL` for coding as a validated one-off override.

When doctor check 7 fails, use the repair command it prints: fast-forward a
checkout that is behind upstream, relink PATH commands with the installed
plugin's full doctor path, or update the installed plugin when PATH is newer.
A checkout kept ahead on purpose still fails until the plugin is updated.
A doctor from before check 7 cannot report this mismatch; run the installed
plugin's doctor to diagnose an older PATH copy. The comparison checks versions;
a code-difference NOTE can accompany matching versions.

**"agy not authenticated" (exit 7) when agy looks signed in.** Auth freshness is probed by a *live
call*, not by reading a token expiry — a token file can look valid while the session is not. Run
`agy` once interactively and sign in.

**agy headless appears to hang.** Headless agy settings must live at
`~/.gemini/antigravity-cli/settings.json`; `~/.gemini/settings.json` is silently ignored, and the
usual symptom is a headless run that never returns. Also check the model: a deep/slow model often
exceeds the default watchdog — raise `CODING_DISPATCH_TIMEOUT` or use a faster model. A wedged agy
may need `pkill -9 -f agy`.

**`DISPATCH=error: working tree not clean`.** The in-place revert net hard-resets to HEAD, so it
refuses a dirty in-place checkout or reused worktree. Preserve the existing work
before retrying; a fresh default worktree does not require a clean parent checkout.

**`DISPATCH=refused: review pin active` (exit 9).** A review is pinned to this repo's HEAD. Wait
for it, or `review-pin.sh release <workdir>`. A pin left behind by a SIGKILLed review expires
after 4h, and any `status`/`pin` call removes a stale one.

**`DISPATCH=fail: empty diff` / `DISPATCH_RESULT kind=unfinished reason=no-marker` (exit 10).**
In worktree mode, a phase can retry a silent stop once after removing its changes.
The first attempt's patch stays in the repository's common git directory under
`coding-dispatch-fail-patches`; the retry line names it, or says `patch=none` for
an empty diff. Ignored files from the first attempt stay, including setup outputs.
Read the `WORKER|` lines first for the worker’s final message. The agent changed nothing and, if it exited zero, wrote no completion marker. An unfinished
run can also report `reason=worker-exit` for a non-zero worker exit or `reason=invalid-marker`
for an invalid completion marker, both with exit 10. Common causes: the brief was
unactionable, or the agent planned and stopped (the agy preamble exists to prevent this).
Codex reports `unavailable capacity` (exit 6) only when its header identifies a
unique session log whose last completion records a recognized capacity, usage or
rate limit. This applies only to unfinished runs without changes, excluding an
early exit 137 under a timer. Printed error text alone is not proof.
Agy limits and unproven Codex limits stay `unfinished` (exit 10), with
`; possible limit, not confirmed: <line>` after the normal reason. The last
matching stdout line wins, otherwise the last matching stderr line; echoed
prompt lines are ignored. Check the agent's limits before dispatching again
when this text appears.

**A build gate fails that passes by hand.** Read the `gate-env: python=… ruff=…` line. The gate
runs with `<workdir>/.venv/bin` prepended when that directory exists; a global tool of a different
version is the usual culprit. `--no-venv` runs the gate with the PATH you launched with.

**`GATE_TREE_UNTRUSTWORTHY` (exit 2 from the gate).** Your build command `cd`'d into a different
repository, so its result says nothing about the one under dispatch.

**Where did my work go?** `git -C <repo> worktree list`. A failed dispatch salvages the diff in
the worktree by default; a removed worktree still leaves the patch under
`<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch`. See the rc table in each command's
section of the [command reference](commands.md) for which path applies.

**cmux: `Failed to write to socket (Broken pipe)`.** You are running outside the live cmux
instance. cmux grants socket trust only to processes running inside it — open a terminal inside
the running instance and invoke from there.

**A TUI drive reads stale or empty output.** That is render lag, not an empty reply. Both drive
scripts re-capture until the screen stabilises; if you are scripting a TUI yourself, never act on
the first capture after a keystroke, and never send prompt text and Enter in a single call.

**codex empty diff / code-mode host timeout.** If even shell commands fail with
`timed out negotiating with the code-mode host`, codex may still exit zero and leave
an empty diff. Preflight now tests a real shell command and fails closed on this error,
including when a fallback writes the expected file. Run `codex-code-mode-host --help`
once to warm the helper, and check macOS quarantine/Gatekeeper on the codex cask
binaries. A recent reinstall may be involved, but quarantine is an unconfirmed cause.
`CODEX_EXEC_PROBE_TIMEOUT` raises the default `75s` bound for slow environments;
`CODING_PREFLIGHT_CODEX_PROBE=0` skips the probe for repeated scripted preflights.

Exit 9 is binary-specific: `dispatch-worker` means the agy model is not offered
(fix `bin/lib/agy-models.sh` or pass `--model`, then re-run);
`coding-dispatch.sh` and `coding-build-phase.sh` mean review-pin refusal.
An unparseable model list warns and skips validation. Model names are matched
case-insensitively; tierless IDs warn that agy chooses the tier.

**dispatch-worker broken install (exit 3).** Every runtime exits 3 when
`lib/repo-state.sh` or `lib/review-clone.sh` is missing. Run `agent-dispatch-doctor`
and repair the installation before retrying.

## Exit 10: the source repo changed during a review

Stop before committing. Read the named `config`, `hooks`, `commit`, `ref`, `worktree` and
`tree` change lines and the `DISPATCH_REVIEW_STATE` stderr line. Critical changes override
the runtime result; attribution to the reviewer or a concurrent session is not assumed.
A compare that cannot complete is also critical (rc 10).
Discard the review body unless every change is known concurrent work, restore unexpected
changes, and re-run. Values may be redacted, so compare with your known intended settings.

A `branch.*.remote` change is benign only when it names a remote present before the
review, or is `.` (the local repository). Known residual: a review run can still execute a planted `filter.*.clean`
during the after-snapshot's `git status`.

Known false-positive sources include `submodule.*` keys from a concurrent
`git submodule update --init`, `core.repositoryformatversion`/`extensions.*` writes,
a global write by `gh auth setup-git`, `gh pr checkout` of a fork PR (which writes a URL
into `branch.*.remote`), and a branch fetched directly from a URL or
fork PR (`gh pr checkout`) whose commits have another committer. Known blind spots
are commits pushed to a remote during the window and commits on a detached HEAD
in a source worktree.

For an accidental local key, use `git -C <repo> config --local --unset <key>` if it did not
previously exist, or `git -C <repo> config --local --replace-all <key> <intended-value>` to
restore it. Select the scope and origin named in the change line; restore all intended values
for multivalued keys. Inspect hooks separately and restore only known unintended edits.
After correcting identity, repair affected **unpushed** commits, from a clean feature branch:

```bash
git -C <repo> rebase --exec 'git commit --amend --no-edit --reset-author' <base>
```

This rewrites authors and commit IDs; identify the affected range and coordinate before
rewriting any shared history. Verify the resulting author and committer identities.

The clone reaper removes stale `dispatch-review-wt.*` clones older than six hours under the
resolved parent. The default `<repo-parent>/.worktrees` parent is shared by sibling repos,
so their stale clones may be removed too. Legacy linked worktrees are removed only through
the source repo's worktree command and left alone if that fails.

## Failure recovery for coding dispatch

| Diagnostic | Meaning and recovery |
|---|---|
| `patch capture FAILED (<step>: ...)` | Snapshot creation or reading failed; the step is mktemp, index copy, add, diff, or verify, the verify check ignores whitespace config and runs from the repository top level, preferring the first `error:` or `fatal:` line when available. Known triggers include unreadable files and a worker running `git init` in a subdirectory: an embedded repo without a commit can make Git fail with "cannot hash". The tree stays intact; repair the cause and save its work before cleanup. |
| `no worktree was registered` | The add was interrupted before registration. A kept branch is named with its deletion command only if it exists. |
| `worktree <dir> (branch <slug>) kept; save its work before removing it` | A signal before launch found a fresh worktree that is not clean and at its base. Nothing was saved, so no removal command is printed; save its work, then remove the worktree and branch. |
| `worktree kept; save its work before removing it` | Saving the failure patch failed. The worktree holds the only copy; save its work before removal. |
| `patch write FAILED (<path>)` | The snapshot could not be saved. The tree stays intact; repair the destination or disk space and save the diff before cleanup. No `patch: ` token is emitted. |
| `revert FAILED` | Reset or clean failed and the tree may be partly reverted. Inspect status and recover using the printed patch before retrying. |
| `worker could not be executed (rc=N)` | Check the worker executable, permissions and timer installation, then retry. Empty-run cleanup may remove a fresh worktree. |
| `could not remove worktree` | The worktree and branch remain. Inspect them, run the quoted removal command, then independently try the printed `git branch -d` command. |

`nothing to revert` is the in-place branch; `nothing to save` is used by salvage,
keep-on-fail and RM_ON_FAIL when capture succeeds with an empty diff. A run
with worker commits alone has nothing uncommitted to revert, but still saves its
non-empty patch from the base.

Salvage and RM_ON_FAIL patches live under `<common git dir>/coding-dispatch-fail-patches/` and survive worktree removal.

### Completion failures

- `error marker-tracked`: untrack `_coding-result.json` with `git rm --cached _coding-result.json` and add it to `.gitignore` before retrying.
- `rejected marker-committed`: remove the marker from the worker commit and ignore it. Dispatch preserves the commit, marker and index.
- `unfinished no-marker`: the worker did not report success. A passing build cannot supply its completion marker.
- `unfinished invalid-marker`: the marker must be a regular file containing a JSON object with status `complete`; directories and symlinks are invalid.
- `unfinished worker-exit`: the worker exited non-zero. Even a valid marker cannot turn this into success. Inspect `rc=` in the evidence line.

The injected completion block is last in the brief. In-place workers commit before writing
the marker; worktree workers leave changes uncommitted. The marker is always written last.

## Unverified builds

Exit 12 means dispatch could not verify the worker's changes. For `uncommitted`,
have the in-place worker commit its deliverables before writing the completion
marker. For `no-gate`, provide a build command that checks the delivered work.
For `untrusted-tree`, keep the gate in the dispatched repository and use the
installed runner without replacing its shell or changing its verdict inputs.
For `head-moved`, move commit creation out of the gate: the gate must check the
worker's recorded commit. Inspect the printed patch or salvaged tree using the
same recovery steps as a failed build before retrying.

Use the `patch:` path printed by the failed run. Archives from both modes live in
`$(git rev-parse --git-common-dir)/coding-dispatch-fail-patches/` and are never
replaced by later failures. Apply an archive to a clean checkout of the reported
base with `git apply --check <patch>` followed by `git apply <patch>`.
In-place failures keep worker commits and reset only uncommitted changes to HEAD.
If the patch could not be captured or saved, inspect the retained working tree.
After recovering a kept worktree branch, remove its worktree with
`git worktree remove <path>` and drop the branch with `git branch -d <slug>`.
Use `git branch -D <slug>` only after deciding its unmerged commits can be discarded.
Named empty worktrees are retained; unnamed empty runs are cleaned automatically.

### Recovering a gate snapshot

A worktree gate temporarily sees a snapshot commit of the worker's uncommitted
files. Dispatch normally restores the original branch (or detached commit) and
index after the gate. If dispatch crashes, find the `recover with:` command in
stderr. For `head-moved` or `restore-failed`, use this run's line starting
`recover with:`. Scan lines beginning `stranded snapshot in <worktree>` name
other worktrees and their recovery commands; those dispatches may still be running.
Confirm the original run has stopped before recovering; a locked snapshot may
still be running its gate.

The printed recovery command requires the snapshot worktree directory. If that
directory is gone, the next dispatch scan clears the record.

Run the printed commands in order. They restore HEAD's saved form, run `reset -q`,
delete the snapshot record and unlock the worktree. Working files are kept;
`reset -q` discards staging and rebuilds the index from HEAD. The exact saved index
is also available as `coding-dispatch/index.saved` in the linked worktree's own Git
directory if staging must be preserved. A detached starting HEAD stays detached.

For `head-moved`, inspect the gate's new commit before recovery. Dispatch keeps the
worktree and saves a binary patch of the worker's tree in the common Git directory's
`coding-dispatch-fail-patches/`. For `restore-failed`, fix the reported Git or file
error and run the recovery command. Without a snapshot, a gate that moved HEAD
prints the gated, current and worker SHAs instead; inspect those commits without
deleting a snapshot ref or unlocking the worktree.
Do not remove a live run's record or lock.
Stale records for missing worktrees are cleared on the next dispatch; their branch
is retained and may cause `error branch-exists` when the same slug is requested.

## Hung gates, housekeeping and rollback

Build gates default to a 30-minute limit. After `gate-timeout`, stop and fix the
gate or raise `CODING_DISPATCH_GATE_TIMEOUT`; do not re-dispatch unchanged.
Use 0 to disable the limit. To cancel a running gate, signal dispatch itself.
The gate's group receives TERM, then KILL after 15 seconds if needed.
Check any named `index.lock` or `HEAD.lock` before recovering the worktree.

Prune old patches under `<git common dir>/coding-dispatch-fail-patches/` and old
lines of `<git common dir>/coding-dispatch-results.log` when no longer needed.
An old `coding-dispatch-last-fail.patch` is stale and can be deleted; it is no
longer written. After recovering dropped history, delete its rescue ref with
`git update-ref -d refs/coding-dispatch/rescue/<slug>/<run id>/history`; these refs are never removed
automatically. Reuse refuses while a rescue ref for the slug exists. Recover the saved work
with the printed command, then delete the ref before re-dispatch. For `branch-switched`,
the rescue ref preserves the worker HEAD; the printed `switch` command returns to the run’s
branch (or the caller’s starting branch in place). Branch refs end in `<run id>/branch`;
history refs end in `<run id>/history`. On reuse, switch to the slug branch once before recovering any refs if HEAD is elsewhere.
For `/history`, run `git -C <wt> reset --keep <ref>`.
For `/branch`, if the ref is already an ancestor of `refs/heads/<slug>`, nothing is missing:
inspect it with `git -C <wt> log -1 <ref>`; no recovery command is needed.
Otherwise, run `git -C <wt> merge --ff-only <ref>` when `refs/heads/<slug>` is an ancestor
of the ref, or `git -C <wt> cherry-pick refs/heads/<slug>..<ref>` for divergent history.
An ancestry-check error stops dispatch with an internal error. Unknown ref kinds print
`git -C <wt> log -1 <ref>` for inspection and a note identifying the unknown kind.
Delete each ref only after recovering its commits.

The phase commits exactly the gated snapshot tree, including when status becomes empty.
A gate must not write non-ignored paths: ignore its outputs or remove them in the gate.
A staging mismatch resets worker staging and stops with `error commit-failed`.
A hook that changes the phase commit also stops the phase; the diagnostic names the commit
and differing paths. The commit is retained because a post-commit hook may have published it.

A stranded snapshot refuses reuse with `DISPATCH_RESULT kind=error reason=snapshot-stranded`
and a `stranded snapshot in <worktree>` diagnostic. Once the original run has stopped,
run its printed `recover with:` command before dispatching to that worktree again.

Before rolling back to 1.9.7, run every printed recovery command. That release
treats a stranded worktree as clean and would reuse it on a detached HEAD.
The refs, state directories and patch directory are otherwise inert under 1.9.7.

### Shared config rejection

`rejected shared-config` stops retries. Read the changed setting names and check
whether another session using the repository made the change. A first
`npm install` or `pre-commit install` can write hooks or `core.hooksPath`; run
that provisioning in `--setup`, before dispatch records settings.

Repair the settings before dispatching again: the next run records the current
settings as its starting point. Dispatch names saved config copies beside the
failure patches. Compare the saved copy with the current shared `config` (or
worktree `config.worktree`), then copy back the saved bytes only after checking
that doing so will not overwrite another session's intended changes. Repair
hooks and metadata separately; their contents are not backed up. Nothing is
restored automatically. Saved config copies have mode 0600 and can contain
credentials; delete them after repair. If config became unreadable, the tree
stays intact and no patch can be saved until Git works again.

The shared settings check reports changes; it is not a sandbox. If settings
cannot be read after a run, its result is unknown. Repair settings before
retrying and use any printed snapshot recovery command.

A stopped gate reports leftover `index.lock` and `HEAD.lock` paths even when
settings are unreadable. Check that no git process owns a lock before removing it.

A gate process that survives KILL is reported on stderr as still running, can still write to the worktree, and must be checked before the changes are used.

## Migrating to the allowlisted environment

The major-version environment change replaces caller-environment inheritance
with an allowlist for agents, gates, setup, build-phase Git and probes, including
`dispatch-worker` runtimes. Gates that read caller variables, setup commands,
hooks run by the phase commit, and wrappers that exported control variables to a
stub are affected. Pass required names with repeatable `--pass-env NAME` (or `--pass-env=NAME`) for
agent and gate, or `--pass-env-gate NAME` (or `--pass-env-gate=NAME`) for gate, setup, `git worktree add` and phase Git only.
The corresponding whitespace-separated aliases are CODING_DISPATCH_PASS_ENV and
CODING_DISPATCH_PASS_ENV_GATE. Pass names, never credential values in arguments.
CODING_DISPATCH_INHERIT_ENV=1 is a temporary migration escape hatch: it restores
full inheritance, warns, and records `env=inherit pass_env=none`. Remove it after
identifying the required names.

### A gate or setup fails after upgrading because a variable is missing

Look for the allowlist hint on stderr. Pass the required name with
`--pass-env-gate NAME` (or `--pass-env-gate=NAME`), then check `DISPATCH_EVIDENCE` for `pass_env=` (gate-only
names have a `gate:` prefix). An unset requested name is skipped with a warning;
evidence never records values.

### The agent cannot authenticate

Runtime login names are kept for the selected runtime; the exact lists are in
`bin/lib/scrub-env.pl`. Anything else needs `--pass-env NAME` (or `--pass-env=NAME`). Report the required
name and stop if the task needs a credential; never print a value or read another
process's environment to diagnose authentication.

### The doctor warns about a shell profile

Check 8 starts scrubbed bash/zsh login and interactive shells and compares only
variable names. A WARN means the profile added a credential-like name; the
keywords label severity rather than proving the value is a credential. Move the
exports out of the profile into a file only interactive terminals source, or
guard them so non-interactive and agent shells skip them. Other new names are
NOTE only. A shell that fails or times out is not evaluated. A separate WARN for
CODING_DISPATCH_INHERIT_ENV=1 means dispatches from this shell inherit everything.

Gate-scope names are readable by any code the agent writes or changes because
the gate runs that code. The scope keeps names out of the agent's own shell,
not out of reach. Pass only low-privilege, test-scoped credentials to gates.

Git identity (`GIT_AUTHOR_*` and `GIT_COMMITTER_*`) and `GIT_CONFIG_GLOBAL` /
`GIT_CONFIG_NOSYSTEM` are kept. `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_*`,
`GIT_CONFIG_VALUE_*` and `GIT_SSH_COMMAND` are not. Post-commit push hooks that
relied on `GH_TOKEN` or `GIT_SSH_COMMAND` need explicit passes.
Bedrock users must pass `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and
`AWS_SESSION_TOKEN` with `--pass-env`. Common additional toolchain names include
`RBENV_ROOT`, individual `ASDF_*`, `MISE_*` and `UV_*` names, `CONDA_PREFIX`,
`PKG_CONFIG_PATH`, `PYTHONPATH` and `NODE_OPTIONS`; flags accept names, not globs.

Manual Codex shell check: export a dummy `OPENAI_API_KEY` and run a real Codex
dispatch whose brief asks its shell to run
`perl -e 'print "$_\n" for sort keys %ENV'`. Confirm `OPENAI_API_KEY` is absent
from the tool-shell names. Never use a real key for this diagnostic.
