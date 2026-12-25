# Command reference

Every entrypoint agent-dispatch installs, with its synopsis, the flags that matter, exit codes,
environment variables, and artifact paths. For the one-message overview and the safety contract,
start at the [README](../README.md); before pointing any of these at code you did not write, read
[Safety and data flow](safety-and-data-flow.md).

## Requirements

| | Needed for | Notes |
|---|---|---|
| `bash` 3.2+ | everything | macOS's system bash is fine; Linux bash works too |
| `git` | every dispatch command | the snapshot/revert net is git-based |
| usable Perl with core `MIME::Base64` and `Digest::SHA` | every launcher, the probes and doctor, even under inherit | Shared resolver prefers `/usr/bin/perl`, then PATH. |
| `jq` | `coding-dispatch.sh`, `dispatch-worker --runtime workflow` | `coding-dispatch.sh` exits 2 without it |
| `python3` | `run-long-gate.sh` (launch mode) | used to detach the gate into its own session |
| `timeout`, `gtimeout`, or `perl` | bounding agent runs | The bundled Perl helper supplies a bound without coreutils. Reviews refuse launch if none is usable; non-review runs warn and run unbounded. |
| `codex` | codex dispatches | optional; the doctor WARNs if absent |
| `agy` | agy dispatches and agy reviews | optional; the doctor WARNs if absent |
| `claude` | `dispatch-worker --runtime claude` | optional |
| `tmux` | `drive-cold-session.sh` | optional |
| `cmux` | `drive-cmux-session.sh` | optional; must be invoked from **inside** a live cmux instance |
| `shellcheck` | the test suite's lint stage, doctor check 6 | optional; skipped with a notice when absent |
| a Go toolchain | `bin/ensure-review-gate.sh`, and so the `review-gate` CLI | optional; nothing else in the plugin needs it. No binary is committed — `ensure-review-gate.sh` compiles `tools/review-gate/` on demand and exits 2 if `go` is absent |

macOS and Linux are both supported. Two portability notes are baked in: `md5` (BSD-only) is
resolved through a portable helper, and every `mktemp` use is template-based rather than relying
on GNU-only flags. `run-long-gate.sh` needs `python3` on both.

## `coding-preflight.sh`

Preflight environment configuration errors print `PREFLIGHT=error: invalid environment configuration` on stdout and exit 2. Auth probe environment initialization errors return 3 (fatal); return 2 remains inconclusive.

```
coding-preflight.sh <codex|agy>
```

Deterministic readiness check for one runtime. Emits `KEY=VALUE` contract lines on stdout and
human notes on stderr. Run it once when you opt into a runtime, before delegating anything.

* **codex**: binary present; not already inside a codex sandbox (`CODEX_SANDBOX` /
  `CODEX_SESSION_ID`); `codex login status` reports logged in; reports the model from
  `~/.codex/config.toml`. A one-turn exec probe verifies that its shell tool hashes a
  nonce in a disposable git repository before reporting ready. Shell failures and timeouts
  fail closed; unavailable probe prerequisites are inconclusive and proceed with a note.
* **agy**: binary present; not already inside an agy session (`ANTIGRAVITY_SESSION` /
  `AGY_SESSION_ID`); a live auth probe; and a *prompt-form* probe that sends a sentinel prompt
  through the exact invocation form the dispatch path uses, so a new agy version that changes that
  form is caught here rather than mid-dispatch.

Stdout on success ends with `PREFLIGHT=ok`. Exit codes: `0` ready, `1` not ready
(`PREFLIGHT=error: <reason>` on stdout), `2` unknown agent or invalid environment configuration.
During the codex probe, TERM/INT/HUP to the preflight PID stops the codex child
and removes the probe directory. Preflight exits `143`/`130`/`129`, respectively.

Env: `AGY_FORM_PROBE_TIMEOUT` (default `30s`) bounds the live prompt-form probe.
`CODEX_EXEC_PROBE_TIMEOUT` (default `75s`, with a `10s` kill grace) bounds the codex probe.
The probe usually takes tens of seconds. Allow at least 120s in the calling agent's
tool timeout; when raising the probe bound, also allow its 10s kill grace and preflight overhead.
The bound must match `^[1-9][0-9]*[smh]?$`; invalid values (including zero)
fall back to 75s with a stderr note. Stdout reports
`CODEX_EXEC_PROBE=ok|inconclusive|skipped`.
Only `CODING_PREFLIGHT_CODEX_PROBE=0` skips it, for repeated scripted preflights.
If the probe reports a code-mode host error, run `codex-code-mode-host --help` once
and check macOS quarantine/Gatekeeper on the codex cask binaries.

## `coding-dispatch.sh`

```
coding-dispatch.sh [--in-place|--worktree] [--commit-subject <text>] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--keep-on-fail]
                   [--no-venv] [--pass-env NAME]... [--pass-env-gate NAME]... [--allow-path <glob>]... [--require-file <path>]...
                   <codex|agy> <workdir> <prompt-file> [build-cmd]
```

Worktree mode is the default; `--worktree` remains accepted. Use `--in-place` to
run in the original checkout. In place, the worker commits on the caller's current branch. These commits run
the repository's hooks on unchecked work, including a post-commit hook that pushes.
The build phase's own commit in its worktree also runs repository hooks, as before.
Unknown options beginning with `--` and more than
four positional arguments produce `error usage`. Options may appear among positionals.

| Option | In place | Reused worktree | New worktree |
|---|---|---|---|
| `--worktree` | usage error | accepted | accepted |
| `--base <ref>` | usage error | must resolve to recorded creation base | used |
| `--allow-stale-base` | usage error | accepted | accepted |
| `--setup <cmd>` | usage error | skipped with a stderr note | runs once |
| `CODING_DISPATCH_WORKTREE` | usage error | names worktree | names worktree |
| `--keep-on-fail` | accepted | usage error | usage error |
| `--commit-subject <text>` | accepted | usage error | usage error |

The target preserves the workdir's repository-relative prefix: a workdir `pkg/`
runs in `<worktree>/pkg/`. Worker, setup, marker, virtual environment lookup and
gate use that target. A missing prefix directory returns `error worktree-failed`
and removes the worktree and branch created by this run.

Before creation without setup, an existing ignored `.venv` or `node_modules` in
the workdir or repository root returns `error needs-setup` without creating anything.
Use lockfile-exact setup commands such as `--setup "npm ci"` or
`--setup "uv sync --frozen"`; use `--setup true` to opt out.
`--no-venv` or `DISPATCH_NO_VENV=1` exempts only the virtual environment check.

Setup runs in the target before the worker; both output streams go to stderr.
`CODING_DISPATCH_SETUP_TIMEOUT` defaults to `10m`, with the same duration syntax as
the worker timeout; without a timer binary setup is unbounded. Nonzero exit,
timeout, tracked or untracked changes anywhere in the worktree, or a dependency
directory whose physical path escapes it returns `error setup-failed`. The error
names the cause and paths. Failed setup removes even a named worktree and its branch.

Creation records `base` and optional `setup` under the worktree git directory's
`coding-dispatch/`; successful setup writes `setup-done`. The run base and
`CODING_DISPATCH_BASE_SHA` still use HEAD at run start. Reuse checks stranded
snapshots first, then the slug branch, then whole-tree cleanliness, then an explicit
base against the recorded creation base (missing records are a usage error), then
incomplete setup marks (`error needs-setup`). Setup is never rerun on reuse.
A branch without a worktree returns `error branch-exists` and prints the exact
reattach command: `git -C <toplevel> worktree add <WT_DIR> <slug>`.

One task: snapshot → delegate → validate → revert. **You** author the prompt; this owns the
mechanics. Dispatch appends a completion block last in every prompt that tells the worker when and
how to write `_coding-result.json`, and whether to commit. This final completion
block overrides conflicting caller instructions; your prompt need not repeat it.

| Flag | Effect |
|---|---|
| `--worktree` | run the cycle in an isolated worktree at `<repo>/../.worktrees/<repo>_<hash>/<slug>`, outside the parent checkout. The parent need not be clean. On success the worktree and branch are left for you to land. |
| `--base <ref>` | (worktree mode) branch from `<ref>` instead of `HEAD`; refuses a base behind its local tracking ref |
| `--allow-stale-base` | permit that stale base, still printing the staleness |
| `--keep-on-fail` | (non-worktree) skip the hard revert; leave the tree exactly as the agent left it |
| `--pass-env NAME` (or `--pass-env=NAME`) | repeatable; pass a named variable to the agent, gate and setup |
| `--pass-env-gate NAME` (or `--pass-env-gate=NAME`) | repeatable; pass a named variable to the gate and setup only |
| `--no-venv` | don't prepend `<workdir>/.venv/bin` to the gate's PATH |
| `--allow-path <glob>` | repeatable scope allowlist. The globs are injected into the brief AND enforced afterwards: any changed path outside them fails the dispatch. |
| `--require-file <path>` | repeatable. Fail if the named file was not delivered. |
| `build-cmd` | the gate. If given it always runs. With none, falls back to `go build ./... && go vet ./...` only when `go.mod` is present. |

**Validation order:** worker exit code → completion marker → mutation-marker guard →
scope → required files → build gate. A clean tree with HEAD past the base has changes.

The worker must write `_coding-result.json` containing `{"status":"complete"}` as its
very last step, after committing in place or leaving changes uncommitted in worktree mode.
Dispatch never synthesizes it. Dispatch removes the marker before launch and reads it once
when the worker exits. A marker tracked at the base is an error (`marker-tracked`);
a marker committed by the worker is rejected (`marker-committed`) and left intact.
Other markers are removed and unstaged before policy checks or gates. A gate cannot
rescue a missing marker. Changed paths in `files=` come from Git, never the marker.

| Option | Meaning |
|---|---|
| `--in-place` | Select the original checkout; conflicts with `--worktree` and non-empty `CODING_DISPATCH_WORKTREE`. |
| `--commit-subject <text>` | Single line of at most 200 characters, quoted into the final completion instruction. In-place only. |

| Exit | Meaning |
|---|---|
| `0` | success: worker committed in place, worktree changes left for review, or a valid no-op |
| `1` | build gate failed; tree disposition below |
| `2` | can follow worker edits: usage, environment, guard, worker-exec-failed or internal error; worker execution failures use the existing failure handling; a tracked base marker removes a freshly created unnamed clean worktree; empty-run cleanup removes a fresh unnamed empty worktree; post-worker `die internal` leaves changes intact |
| `3` | broken installation before libraries load; no result record |
| `6` | agent unavailable: capacity/rate limit confirmed by Codex’s session log |
| `9` | review pin active or its status could not be determined |
| `10` | worker unfinished: non-zero exit or missing/invalid marker |
| `11` | worker timed out, with or without changes |
| `12` | build unverified: uncommitted, no-gate, untrusted-tree, snapshot-failed, restore-failed, head-moved or gate-timeout; tree disposition below |
| `13` | marker, scope, required-file, mutation-marker, branch-switched, history-rewritten or shared-config rejection |
| `143` | interrupted by HUP, INT or TERM; tree disposition below |

For exits 1, 10, 11, 12, 13 and post-worker 143, in-place uncommitted changes revert to HEAD with a patch
under `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch`, or left intact by
`--keep-on-fail`. Worker commits stay on the branch and are named in the failure line. Worktree changes are retained, or removed with `CODING_DISPATCH_RM_ON_FAIL=1`; the patch path
under `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch` is printed.
If a non-empty patch cannot be saved, the tree or worktree is left intact. Empty
patches do not overwrite an earlier patch. In place, a successful empty capture says
`nothing to revert`; salvage, keep-on-fail and RM_ON_FAIL say `nothing to save`.
Both phrases mean capture succeeded and the diff was empty.
`patch capture FAILED (<step>: <first stderr line or failed>)` means the snapshot could not be read reliably; the tree stays intact.
`patch write FAILED (<path>)` means saving failed; the tree stays intact and no `patch: `
token is emitted. `revert FAILED` means reset or clean failed; the tree may be partly reverted,
so recover from the printed patch. Removal is claimed only after Git confirms it.
Only a branch this run created that still points at its base is deleted on empty cleanup.
A pre-worker signal removes a fresh empty worktree once the worktree-add signal trap is installed and writes no evidence or log; a pre-launch `die` does not remove it.
A signal during failure cleanup re-enters with `interrupted (signal) during <label>`.
A pending signal after the final tree action demotes the outcome; its single compatibility line on stderr is
`DISPATCH=fail: interrupted (signal) after the run reached <kind> <reason>; tree left as that outcome left it: <prior compatibility line without its leading DISPATCH prefix>`.
Both forms log `reached=<kind>/<reason>` for the observed outcome; stdout remains the interrupted signal result.
An undetermined review pin starts its compatibility line with `DISPATCH=refused:`.

Every normal exit except exit 3 (broken installation) ends stdout with exactly one
`DISPATCH_RESULT kind=<kind> reason=<reason>`. A pending signal takes precedence.
Compatibility success messages use stdout. Ordinary `DISPATCH=fail:` dispositions
use stdout; scope and required-file rejections, interruption, and final snapshot restore failures use stderr. Each failure prints one line: rejection causes are folded into the disposition, a saved non-empty patch is named `patch: <path>`, and signal demotion carries the prior line. Worker output streams live to stderr; the final worker message is also quoted on stdout. Gate output goes to stderr. Worker stdout and stderr retain separate capture logs and feed a shared FIFO through their tees; a single reader writes the human copy to stderr, including when stderr is redirected with `2>`. Dispatch waits for that reader before reporting the result.

In worktree mode, uncommitted worker changes are temporarily committed for a gate.
The snapshot uses a private index and fixed identity and dates, bypasses hooks and
signing, and leaves working files untouched. Evidence records `snapshot=<sha>` and
`gated=<sha>` before HEAD moves. After the gate, dispatch restores the saved HEAD
form and exact index bytes. Worker commits remain on their branch. In-place stays
available with `--in-place` and still requires the worker to commit.

Before moving HEAD, dispatch locks the linked worktree and records the snapshot in
`refs/coding-dispatch/snapshots/<slug>`. Stderr prints a shell-quoted recovery
command. If no `DISPATCH_RESULT` appears, inspect the worktree and use that command.
Its `reset -q` keeps working files but returns the index to HEAD, losing worker
staging. State backups live in the worktree's own Git directory under
`coding-dispatch/` and survive signal cleanup.

Every dispatch scans records against every registered checkout's layout. If the
creating checkout is gone, it also recognizes linked entries detached at the
recorded SHA, or locked with coding-dispatch/head.saved in their Git directory. Both fallback matches require coding-dispatch/slug to equal the record slug exactly. It lists stranded or still
running snapshots with recovery commands, and lists locked records whose HEAD moved
with the saved patch directory. It clears stale records for missing worktree
directories or unlocked worktrees off their snapshot. It never matches the main
checkout entry. Reusing a locked recorded worktree, or one detached at its recorded
snapshot, returns `error snapshot-stranded` before launching the worker.

Restore uses this run's in-memory snapshot SHA even if its ref was deleted.
Ref and unlock operations use the snapshot worktree, so removal of the caller's
checkout does not prevent restore. Success requires the saved HEAD form and an
unlocked worktree. Record deletion uses compare-and-swap.

`snapshot-failed` means preparation failed and the gate did not run. A pre-existing
lock is reported as already locked with `gated=none`. Evidence is emitted after
the lock and record succeed, before moving HEAD. If moving HEAD then fails,
evidence names the snapshot although the gate never ran. Failure after HEAD moves
that cannot restore returns `restore-failed`, retaining the record, lock and
worktree even under `CODING_DISPATCH_RM_ON_FAIL=1`.
`restore-failed` preserves the record, lock and worktree for recovery. A gate that
moves HEAD returns `head-moved` and also preserves the worktree, even under
`CODING_DISPATCH_RM_ON_FAIL=1`. Failure patches for these outcomes cover base to
snapshot, or base to the worker's final HEAD when no snapshot was needed.
Worker commit counts stop at the worker's final HEAD and omit zero counts.
These outcomes name the patch and keep the worktree until recovered; stderr prints
this run's unconditional `recover with:` line. Without a snapshot, a gate that
moves HEAD prints the gated, current and worker SHAs without snapshot recovery.
Reuse requires HEAD on `refs/heads/<slug>`.

Allowed result pairs (phase-only reasons are reserved for the phase command):

| kind | reasons |
|---|---|
| ok | changes, noop |
| build-failed | gate, noop-gate |
| error | usage, environment, stale-base, partial-gate, marker-tracked, worktree-dirty, worktree-failed, branch-exists, snapshot-stranded, needs-setup, setup-failed, worker-exec-failed, guard-failed, internal; phase only: no-result, commit-failed |
| unavailable | capacity |
| refused | review-pin, review-pin-unknown |
| unfinished | worker-exit, no-marker, invalid-marker |
| hung | timeout |
| build-unverified | uncommitted, no-gate, untrusted-tree, snapshot-failed, restore-failed, head-moved, gate-timeout |
| rejected | marker-committed, mutation-marker, scope, missing-file, history-rewritten, branch-switched, shared-config |
| interrupted | signal |

After setup and before worker launch, dispatch records the shared config and
worktree config bytes, effective config with scopes and origins, shared hooks,
and repository-configured hooks outside the worker tree. It also records shared
`info/exclude`, `info/attributes`, `info/grafts`, `shallow`,
`objects/info/alternates` and `refs/replace/*`. Records stay in memory. It compares after the worker
and again after the gate against the post-worker state, including no-op runs.
Local and worktree settings can reject the run. New remotes, branch tracking,
`gc.*`, `maintenance.*`, added submodule URL and active settings, regular exclude and attributes changes print one note.
Metadata links to existing nonregular files reject the run as unreadable settings.
Global `user.*`, `credential.*`, `url.*`, `core.fsmonitor`, `core.hooksPath`, `core.sshCommand`, `include.path`, and
`includeIf.*.path` changes print a warning with values hidden; other global and
system changes are silent. Hooks named only by global config are ignored.

A critical change is `rejected shared-config` (exit 13). Settings are never
restored automatically. The worktree stays, including with removal requested;
in-place uncommitted edits are reverted after saving a patch. Recorded config
copies are saved beside failure patches with mode 0600. They can contain
credentials: delete them after repair. An unreadable post-run config keeps the
tree intact and reports that no patch could be saved. Interrupted workers skip
the comparison and report that settings were not compared.

### The 3-strike rule

Count consecutive strikes for the same task. After three, stop delegating and finish
the task yourself. Every other non-ok result means stop and fix; do not re-dispatch.
For `unavailable`, finish the task yourself; do not retry the agent. Exit 12 alone
means stop and fix unless its reason is `uncommitted`.

| kind | reason | Action |
|---|---|---|
| ok | changes | ok |
| ok | noop | ok |
| build-failed | gate | **strike** |
| build-failed | noop-gate | **stop and fix**; do not re-dispatch |
| error | usage | **stop and fix**; do not re-dispatch |
| error | environment | **stop and fix**; do not re-dispatch |
| error | stale-base | **stop and fix**; do not re-dispatch |
| error | partial-gate | `--only/--changed/--shard` cannot be the build gate; **stop and fix**; do not re-dispatch |
| error | marker-tracked | **stop and fix**; do not re-dispatch |
| error | worktree-dirty | **stop and fix**; do not re-dispatch |
| error | worktree-failed | **stop and fix**; do not re-dispatch |
| error | branch-exists | **stop and fix**; do not re-dispatch |
| error | snapshot-stranded | **stop and fix**; do not re-dispatch |
| error | needs-setup | **stop and fix**; do not re-dispatch |
| error | setup-failed | **stop and fix**; do not re-dispatch |
| error | worker-exec-failed | **stop and fix**; do not re-dispatch |
| error | guard-failed | **stop and fix**; do not re-dispatch |
| error | internal | **stop and fix**; do not re-dispatch |
| error | no-result | **stop and fix**; do not re-dispatch |
| error | commit-failed | **stop and fix**; do not re-dispatch |
| unavailable | capacity | finish the task yourself; do not retry the agent |
| refused | review-pin | **stop and fix**; do not re-dispatch |
| refused | review-pin-unknown | **stop and fix**; do not re-dispatch |
| unfinished | worker-exit | **strike**; check the agent’s limits first if the line says `possible limit, not confirmed` |
| unfinished | no-marker | **strike**; check the agent’s limits first if the line says `possible limit, not confirmed` |
| unfinished | invalid-marker | **strike**; check the agent’s limits first if the line says `possible limit, not confirmed` |
| hung | timeout | **strike** |
| build-unverified | uncommitted | **strike** |
| build-unverified | no-gate | **stop and fix**; do not re-dispatch |
| build-unverified | untrusted-tree | **stop and fix**; do not re-dispatch |
| build-unverified | snapshot-failed | **stop and fix**; do not re-dispatch |
| build-unverified | restore-failed | **stop and fix**; do not re-dispatch |
| build-unverified | head-moved | **stop and fix**; do not re-dispatch |
| build-unverified | gate-timeout | **stop and fix**; do not re-dispatch; raise the limit or fix the gate |
| rejected | marker-committed | **strike** |
| rejected | mutation-marker | **strike** |
| rejected | scope | **strike** |
| rejected | missing-file | **strike** |
| rejected | shared-config | **stop and fix**; repair settings before dispatching again, because the next run records them as its starting point |
| rejected | history-rewritten | **stop and fix**; recover before re-dispatch |
| rejected | branch-switched | **stop and fix**; recover before re-dispatch |
| interrupted | signal | **stop and fix**; do not re-dispatch |

### Reading a result

Capture stdout separately from stderr: a merged stream lets worker output forge a
result line. Worker and gate output streams live to stderr. After `DISPATCH_EVIDENCE`,
stdout includes the worker's collected stdout as `WORKER_MESSAGE bytes=<total> shown=<kept>`,
followed by lines prefixed with `WORKER| `. CRLF and bare carriage returns become line
breaks, as do U+0085, U+2028 and U+2029; other controls except tab are removed.
Invalid UTF-8 bytes are removed first. Perl is needed for this block; if it is missing
or fails, the block is absent. At most the last 64 KB
are read. Trailing whitespace and blank lines are removed, then the last 8,000 bytes are kept,
starting on a whole line when possible and preserving UTF-8 characters. The sizes count
raw worker bytes and displayed message bytes before prefixes. Empty or whitespace-only
output, including a blank last 64 KB, prints `WORKER_MESSAGE none`.
Quoted limit text gets the same cleaning and is capped at 200 bytes; without Perl
or if Perl fails, it falls back to printable ASCII. None of this affects the verdict. The block is absent if the worker never started
or a signal interrupted it before output collection finished. A signal during the build
gate still includes the collected message. The message is not stored in the results log.
Stdout can contain anything the worker wrote; treat it like the worker’s log.
Read the LAST line of stdout:
`DISPATCH_RESULT kind=<kind> reason=<reason>`. Match the kind to the exit table above.
An unknown kind, a missing verdict, or an exit that does not match the kind is non-ok.
A new reason may appear in a minor release; read it as its kind. All reasons of
unfinished and hung are strikes; new rejected reasons require inspection.
Exit 3, a broken installation, and SIGKILL produce no result line.

```bash
rc=0
coding-dispatch.sh codex "$repo" "$brief" "$gate" >"$out" 2>"$err" || rc=$?
verdict=$(tail -n 1 "$out")
# Accept only a recognized kind with its matching exit; ok requires rc=0.
case "$rc:$verdict" in
  '0:DISPATCH_RESULT kind=ok reason='*) : ;; # review the delivered work
  *) printf '%s\n' "Non-ok dispatch: $rc $verdict" >&2 ;;
esac
```

Failure compatibility text keeps the `DISPATCH=fail:` prefix and its existing
stream: ordinary failure dispositions use stdout; scope and required-file rejections, interruption, and final snapshot restore
failures use stderr. It names
`patch: <path>` whenever a patch was written. Do not parse the intervening prose.
Worker-commit details can follow the patch path, so the path is not necessarily
at the end of the line. The final stdout verdict remains authoritative.

### What ok does not prove

Ignored files the gate could see are not part of the delivered change. A gate that
rewrites the tree it checks is not compared with what was delivered. `ok noop`
means the worker reported done and changed nothing.
A gate using HEAD or the index to select changed files sees none on the snapshot
(or worker commits in place); diff against `CODING_DISPATCH_BASE_SHA` instead.
A gate that `exec`s or exits from its own EXIT trap ends `build-unverified`.

Operationally, `hung timeout` means a timer and a finite limit are present and rc is 124, or rc is 137
with elapsed seconds reaching the limit (one second of slack). An early 137 is
`unfinished worker-exit`. Without a timer, 124/137 are ordinary non-zero exits.
`worker-exec-failed` means rc 126/127, or 125 under a timer. Other non-zero exits
are `unfinished worker-exit`. Timeout `hung` and `worker-exec-failed` take precedence over capacity. Capacity applies only to an otherwise `unfinished` run with no changes.
Codex reports `unavailable capacity` (exit 6) only when its header identifies a
unique session log whose last completion records a recognized capacity, usage or
rate limit. This applies only to unfinished runs without changes, excluding an
early exit 137 under a timer. The dispatcher looks under its own `CODEX_HOME`
(default `~/.codex`). A Codex that keeps logs elsewhere can never report exit 6.
Printed error text alone is not proof.
Agy limits and unproven Codex limits stay `unfinished` (exit 10), with
`; possible limit, not confirmed: <line>` after the normal reason. The last
matching stdout line wins, otherwise the last matching stderr line; echoed
prompt lines are ignored. Check the agent's limits before dispatching again
when this text appears.
A starting commit removed from branch history is `rejected history-rewritten`; worker commits remain on HEAD and failure recovery saves a patch.
A worker branch switch is `rejected branch-switched`, taking precedence over a history rewrite.
It saves the worker HEAD in `refs/coding-dispatch/rescue/<slug>/<run id>/branch` and prints a `switch` recovery command
returning to the starting branch. A history rewrite overrides other worker classifications except `interrupted`.
Dispatch preserves the starting commit in `refs/coding-dispatch/rescue/<slug>/<run id>/history`
(create-only), reports if creation fails, and prints a `reset --keep` recovery command.
A rewritten or branch-switched worktree stays available even when removal on failure was requested.
Reuse refuses while any rescue ref for the slug exists: recover the saved work using the printed
commands: switch to the slug branch once before recovering any refs if HEAD is elsewhere.
For `/history`, run `git -C <wt> reset --keep <ref>`.
For `/branch`, if the ref is already an ancestor of `refs/heads/<slug>`, nothing is missing:
inspect it with `git -C <wt> log -1 <ref>`; no recovery command is needed.
Otherwise, run `git -C <wt> merge --ff-only <ref>` when `refs/heads/<slug>` is an ancestor
of the ref, or `git -C <wt> cherry-pick refs/heads/<slug>..<ref>` for divergent history.
An ancestry-check error stops dispatch with an internal error. Unknown ref kinds print
`git -C <wt> log -1 <ref>` for inspection and a note identifying the unknown kind.
Only after recovery, delete each ref with `git update-ref -d <ref>` before re-dispatch.
Exit zero requires a regular JSON object marker with status `complete`:
missing is `no-marker`, directories, symlinks and malformed objects are `invalid-marker`.
These outcomes apply with or without changes. Worker commits are always preserved.
`noop-gate` means the gate failed on a run with no changes.

Unknown pairs passed internally to `finish` become
`kind=error reason=internal`.

Every launched worker produces exactly one stdout evidence record, before the
build gate if one runs, otherwise before the compatibility and result lines:

```text
DISPATCH_EVIDENCE mode=<worktree|in-place> slug=<slug> tool=<codex|agy> rc=<worker rc|none> elapsed=<N>s limit=<seconds>s|none marker=<none|valid|absent|invalid|committed> base=<full sha> head_after_worker=<full sha|none> snapshot=<full sha or none> gated=<full sha or none> gate=<given|inferred|none> gate_hash=<md5 hex or none> env=<allowlist|inherit> pass_env=<sorted names or none>
```

After an interruption, `rc` is the timer's own status for a signal: 143 under GNU `timeout` and the bundled helper, 124 under uutils `timeout`; `kind`/`reason` are the verdict.

Fields appear in this order without spaces in values. In-place slugs use
`cd-<YYYYmmddHHMMSS>-<pid>`. Elapsed seconds measure the worker wait. Marker state
is read once after the worker: newly tracked in HEAD is
committed, a regular JSON object with status complete is valid, missing is absent,
symlinks and everything else are invalid; none means not observed. Timeout values matching `^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$` are converted to seconds
with fractional values rounded up (within 1e-6 of an integer uses that integer); positive values always have a minimum limit of 1s; limit is none for zero or without a timer binary.
Invalid values fail with usage exit 2 before launch. The gate
hash covers the exact command text and falls back to a non-md5 checksum where md5
is unavailable. `gate=given` identifies the command source even if it never ran. `gated=` identifies HEAD when the gate started. `gated=none` means the gate never started: no gate command, an empty run without a valid marker, timeout/capacity/exec-failed empty runs, or mutation-marker and scope rejections. Gated no-ops (`ok noop`, `build-failed noop-gate`) carry the gated SHA; required-file rejection precedes the gate. Preparation failure before the snapshot lock and record succeed leaves `gated=none`. After those succeed, evidence names the snapshot even if moving HEAD fails before the gate runs.

A launched worker also appends its evidence, a `DISPATCH_GATE_CMD` line containing
the gate text with newlines replaced by spaces (or none), and its result to
`coding-dispatch-results.log` in the workdir's absolute Git common directory.
Every log line starts `v=1 run=<slug>-<pid>-<start epoch seconds> ts=<UTC YYYY-MM-DDTHH:MM:SSZ> `.
Re-entry and demotion append ` reached=<kind>/<reason>` in the log only. It records the outcome observed before the signal, not what happened to the tree, and is absent when the signal interrupted the gate.
A gate reads `/dev/null`. Its limit sends TERM to the process group, then KILL
after 30 seconds. The result is `build-unverified gate-timeout`.
HUP, INT or TERM during the gate stops its group with TERM, then KILL after a
grace period of 15 seconds. Dispatch restores the snapshot and returns `interrupted signal`.
A signal observed after the gate finishes retains the classified `reached=` outcome.
Direct calls to `gate-run.sh` remain unlimited.
The run ID is minted once. The gate command text is logged, so it must not carry secrets.
A run ID with evidence but no result (for example SIGKILL during the gate) has no verdict and must not be counted.
Pre-worker failures append nothing. Log write failures produce a stderr note
without changing the result. If no build gate runs, stderr reports
`no build gate ran` for a valid no-op. No-op required files must be tracked blobs
in HEAD; other required files must have been delivered in the change.

Refusal applies only to runner files containing the exact signature line
`# agent-dispatch-run-tests: partial runs exit 4`. A simple command (split on
`&&`, `||`, `;`, or `|`) must invoke that runner and contain a whole `--only`
or `--changed` or `--shard` token (including `--only=…` and `--shard=…`). Nested paths such as
`agent-dispatch/bin/run-tests.sh` are checked relative to the workdir too.
The refusal exits 2 before agent launch and is never deduplicated. Other
runners receive a non-blocking, TTL-deduped `gate-target advisory` when their
command selects a partial gate. Quoted flag tokens are also recognized.
Whitespace-preceded shell comments are ignored. Flags on other commands do not
trigger refusal or a partial-gate advisory.
Use the full runner as the build gate.

Every failure snapshots the pre-revert diff directly to a private scratch file using a throwaway
index copy. The binary diff pins relative paths, prefixes, context, color, external diff, textconv
and submodule output. A second index checks `git apply --cached --check` against the base
before any revert or removal. This covers untracked files and per-task commits without mutating
your real index. Worktree patches live under `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch`
and survive worktree removal; the result prints the saved path.

One dispatch with a build gate, in an isolated worktree:

```bash
coding-preflight.sh codex          # once per session, when you opt into a runtime

cat > /tmp/task.md <<'EOF'
Add a --json flag to cmd/report that prints the same summary as JSON.
Write the test first.
EOF

coding-dispatch.sh --worktree codex ~/code/myrepo /tmp/task.md "go test ./..."
```

```
DISPATCH_BASE base_ref=HEAD base_sha=1a0d56f2c1b8
▶ brief fingerprint: 9f1c4b2ae0d1 (92B); first line: Add a --json flag to cmd/report…
▶ dispatching to codex in ~/code/.worktrees/myrepo_3f2a91cc/cd-20260830… (timeout 15m, base 1a0d56f2c1b8)…
DISPATCH_EVIDENCE mode=worktree slug=cd-20260830131500-4821 tool=codex rc=0 elapsed=20s limit=900s marker=valid base=… head_after_worker=… snapshot=… gated=… gate=given gate_hash=… env=allowlist pass_env=none
WORKER_MESSAGE bytes=5 shown=4
WORKER| Done
DISPATCH=ok worktree_ns=… worktree=… branch=cd-20260830131500-4821 base_sha=1a0d56f2c1b8 head=… files=cmd/report/json.go, cmd/report/json_test.go
DISPATCH_RESULT kind=ok reason=changes
```

On failure instead:

```
DISPATCH=fail: build/vet failed (go test ./...) — diff SALVAGED in ~/code/.worktrees/myrepo_a1b2c3d4/cd-20260830131500-4821 (branch cd-20260830131500-4821); remove with: git -C ~/code/myrepo worktree remove --force --force ~/code/.worktrees/myrepo_a1b2c3d4/cd-20260830131500-4821; then: git -C ~/code/myrepo branch -d cd-20260830131500-4821; patch: ~/code/myrepo/.git/coding-dispatch-fail-patches/cd-20260830131500-4821-<timestamp>-<pid>.patch
DISPATCH_RESULT kind=build-failed reason=gate
```

The changes are **not committed**. Review the diff, then commit them yourself, or land the branch
(see [Worktree isolation](worktree-isolation.md)).

After marker, mutation, scope and required-file checks, in-place work must be
committed by the worker. Uncommitted work returns `build-unverified uncommitted`
without running a gate. Changes require an explicit gate or the existing `go.mod`
inference; otherwise the result is `build-unverified no-gate`. A clean tree at
the base commit is a no-op: its gate, if present, must also pass and provide a
trusted verdict. Any worker commit counts as a change, including an undo commit.

Every gate receives `CODING_DISPATCH_BASE_SHA`, the full base commit, in its
environment. Gates selecting changed files should diff against that commit.
A missing, malformed or untrusted verdict, mismatched exit status or wrong
pre-gate HEAD returns `build-unverified untrusted-tree`. A trusted verdict with
a different post-gate HEAD returns `build-unverified head-moved`.

Before a gate runs, commands containing `git diff` without
`CODING_DISPATCH_BASE_SHA`, `git diff --cached`, `git status --porcelain`, or
`pre-commit run` without `--all-files` print this advisory on stderr:
`⚠ WARNING: the build command selects changed files without CODING_DISPATCH_BASE_SHA and may check nothing: <cmd>`.
In both modes, after a worktree snapshot or an in-place worker commit, `git diff`, `git diff --cached`, `git status --porcelain` and `pre-commit run` without `--all-files` see no changes. A gate selecting changed files must diff against `$CODING_DISPATCH_BASE_SHA`. This advisory is the only warning and does not affect the verdict.


Failure recovery saves a checked binary patch from the run's base commit to the full
working tree, including untracked files, before discarding anything. Both modes use
`<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch`;
collisions add `-2`, `-3`, and so on. Each failure prints its own patch path.
In place, uncommitted changes revert to HEAD, while worker commits remain and
are listed (newest first, up to five hashes). Capture or write failures leave work intact.
With `--keep-on-fail`, the working tree stays intact.
Worktree removal deletes a branch created by the run only when it has zero commits
since its worktree base. Otherwise the branch is kept with its commit count.
Named worktrees stay after empty failures and successful no-ops; unnamed empty
runs are cleaned. A gate that moves HEAD always leaves the worktree intact.

Migration note: per-run archives replaced `coding-dispatch-last-fail.patch`.

### Environment

Agents, gates, setup, build-phase Git operations and probes start with an
allowlisted environment. `bin/lib/scrub-env.pl --list` prints the base names;
`--list --runtime codex`, `--runtime agy` or `--runtime claude` also lists the
selected runtime's login names. These include `OPENAI_API_KEY` and `CODEX_API_KEY`
for Codex, `GEMINI_API_KEY` and `GOOGLE_API_KEY` for agy, and
`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN` for Claude.
The [environment boundary](safety-and-data-flow.md#environment-boundary) lists
the remaining runtime configuration names. Codex receives its login API keys with a shell
policy excluding them from tool shells. Review mode retains its private
`GIT_CONFIG_GLOBAL`, overriding the caller's value.

Pass names, never values. Rejected entries are identified by source and 1-based
position; diagnostics never echo the rejected token or any part of it.

Use repeatable `--pass-env NAME` (or `--pass-env=NAME`) (or whitespace-separated
`CODING_DISPATCH_PASS_ENV`) for the agent and all gate scope operations.
Use `--pass-env-gate NAME` (or `--pass-env-gate=NAME`) (or `CODING_DISPATCH_PASS_ENV_GATE`) for gate scope:
the gate, `--setup`, `git worktree add` and build-phase Git operations.
A gate-scope name is readable by any code the agent writes or changes, because
the gate runs that code. This scope keeps a name out of the agent's own shell,
not out of reach. Pass only low-privilege, test-scoped credentials to gates.
Gateless workers, preflight and probes ignore gate-only names.
Accepted `CODING_DISPATCH_CHILD_ENV` keys reach agent and gate; the control
variable itself is removed.

Evidence records names only: `pass_env=` sorts agent names first, then sorts
gate-only names with a `gate:` prefix. Unset requested names warn and are skipped.
`dispatch-worker` emits `DISPATCH_ENV` on stderr; stdout remains the deliverable.

`CODING_DISPATCH_INHERIT_ENV=1` restores full inheritance, warns once and records
`env=inherit pass_env=none`. Empty or `0` selects the allowlist; other settings
are errors before side effects. Perl is required even under inherit.

Doctor check 8 runs the user's real bash/zsh login and interactive profiles with
the allowlist even under inherit. Each probe is bounded to 10 seconds with stdin
closed; profile side effects happen. Added credential-like names WARN; other
names, including base allowlist names, produce NOTE. Failures and timeouts are
not evaluated. A failed gate (including a no-op gate) or setup prints a hint to
use `--pass-env-gate NAME` (or `--pass-env-gate=NAME`).

The boundary prevents accidental disclosure. It does not block an agent running
as the same user from reading files, keychain entries or other processes.
The credential-output clause reaches coding workers through the preamble;
a hand-written worker brief must include it explicitly. See the
[environment boundary](safety-and-data-flow.md#environment-boundary).
Outside this boundary: the dispatcher's post-worker Git plumbing (guarded by
the shared-config check), `drive-cold-session.sh`, `drive-cmux-session.sh`, direct
`gate-run.sh`, `mutation-verify.sh`, `mutation-sweep.sh`, `run-stock-gate.sh`
and `run-long-gate.sh`.


## `coding-build-phase.sh`

Repeatable `--pass-env NAME` (or `--pass-env=NAME`) forwards a name to the agent and gate;
`--pass-env-gate NAME` (or `--pass-env-gate=NAME`) forwards it only to gate, setup and phase Git operations.
Invalid names and unusable scrub tooling exit 2 before side effects.
The latter prints the helper diagnostic followed by:

```text
PHASE=error: Perl unusable for the scrub
```

```
coding-build-phase.sh <codex|agy> <plan.md> <repo-dir> <task-id...> [--in-place|--worktree] [--setup <cmd>] [--base <ref>] [--allow-stale-base] [--pass-env NAME] [--pass-env-gate NAME] --build-cmd "<gate>"
```

Drives a coding agent through a set of plan tasks. For each id it extracts that task's block
verbatim from `### Task <id>:` up to the next `### Task ` or level-2 (`## `) heading, wraps it in
the delegation contract, dispatches it, and commits on success. A `## ` line inside a code fence
is task content and does not end the block, so a task can quote a whole document while a section
after the last task stays out of the prompt. Inside a fence, a heredoc also hides what follows up
to its end word, so a quoted document's own fences do not end the task; only `### Task ` still
does. Plan-wide rules belong above the first task. A block that stops at a `## ` heading names it
on stderr, and a block that ends inside an open fence or heredoc warns, because later sections
may then have reached the worker. A shift such as `1 <<bits` reads as a heredoc and warns the same
way, which is the safe direction: a missed heredoc would cut the task. Every task prompt also
carries the plan's preamble (everything above the first `### Task ` heading: goal, spec path,
global constraints) under a `PLAN CONTEXT` banner ahead of the task spec, so plan-wide rules
reach the worker without being restated per task. The superpowers `> **For agentic workers:**`
banner has only orchestrator boilerplate removed; spec references and other worker guidance
are kept. Leading YAML frontmatter is dropped, and whitespace-only preambles produce no
context block. The block is capped at `CODING_BUILD_PLAN_CONTEXT_MAX` characters, with a
truncation note naming the absolute plan path and one stdout warning per phase. The prompt
clarifies that orchestrator instructions are not for the worker. Workers may change files
named for changes in their task, including required steps and file-list folders or patterns,
and files the shared introduction permits for their work. They may add tests in the repository's
test folders and needed support files beside task files. Read-only files, plan prohibitions,
and changes assigned to other tasks remain excluded. Workers stop for conflicting instructions,
required changes outside that scope, missing prerequisites, explicit stop conditions, unclear
task ownership, or checks they cannot pass. A stop reports every blocker and the permission or
prerequisite needed; a file permission request gives a `Possibly modify: <path> (<why>)` line
to add to the plan. Stops at the first failure
(the dispatch has already reverted or salvaged). `--build-cmd` is required — set `CODING_BUILD_CMD`
instead if you prefer. Commit scope defaults to the repo directory's basename
(`CODING_COMMIT_SCOPE` overrides). The default runs the entire invocation in one isolated
worktree; `--worktree` remains accepted and `--in-place` selects the original checkout.
Dispatch owns completion-marker instructions and in-place worker commits; the phase commits
remaining changes only after a validated `kind=ok` result. A no-op advances without a commit.
The phase replays dispatch stdout, validates its final typed result against the exit code,
and exits with the printed kind's code; see the [dispatch exit table](#coding-dispatchsh).
A missing, malformed or mismatched result stops as `kind=error reason=no-result`;
a phase commit failure stops as `kind=error reason=commit-failed`.

The phase validates all task ids before dispatching. In worktree mode it commits only the gated
snapshot tree on the run’s branch, even when the gate leaves status empty. A gate must not write
non-ignored paths: ignore its outputs or remove them in the gate. Differing staged paths cause
`error commit-failed` and worker staging is reset. After its own commit the phase checks the tree
again; a hook that changes it stops the phase, naming the commit and paths without undoing the commit.
In place the worker commits; any remaining paths cause `error commit-failed` without a phase commit.

Options follow the positionals. `--in-place` conflicts with `--worktree`, `--setup`, `--base`,
`--allow-stale-base`, and a non-empty `CODING_DISPATCH_WORKTREE` (clear it with
`env -u CODING_DISPATCH_WORKTREE`). Unknown `--options` and contradictions are usage errors
before any task runs. `--setup <cmd>`, `--base <ref>` and `--allow-stale-base` are passed only
to the first dispatch of each invocation, including resumed worktrees. Resume by setting
`CODING_DISPATCH_WORKTREE` to the previous slug: dispatch requires a clean worktree, checks
that `--base` resolves in the parent to its recorded creation base, and skips `--setup` on reuse with a note.
A mismatch reports that recorded SHA; omit `--base` when resuming if no comparison is needed.

The final stdout line is the phase result, except review-pin refusals, which print `PHASE=refused: …`
on stderr. Stopped and unavailable results put the worktree path last, so it may contain spaces:

```text
PHASE=error: <message>
PHASE=stopped-at:<tid> kind=<kind> reason=<reason> branch=<branch> worktree=<path>
PHASE=blocked-unavailable:<tid> kind=unavailable reason=<reason> branch=<branch> worktree=<path>
PHASE=ok worktree=<path> branch=<branch> tasks=[…] — land with: …
PHASE=ok branch=<branch|none> worktree=none tasks=[…]
```

HUP, INT, or TERM records an interruption and forwards TERM to a running dispatch; the phase stops with `kind=interrupted reason=signal`, status 143, only at the start of a task, immediately before dispatch launch, after replaying all dispatch output, or before and after a retry reset. A signal to the phase lets a running reset finish. A signal after the replay check lets that task’s commit finish and stops at the next task; after the last task’s commit it leaves the result unchanged.

`PHASE=error: <message>` on stdout means a usage, configuration, or installation error: the phase did nothing and exits 2.

In worktree mode the run’s branch is the `DISPATCH_EVIDENCE` `slug=` value.
In place, branch is the current branch and worktree is `none`. A removed worktree also prints
`worktree=none`. Worktree success prints the path and a land command as shown below.
On success or stop, the phase removes its own worktree and branch only if no task succeeded
with changes, the worktree exists, is unlocked, has no snapshot or rescue record, has a readable creation
base, the stopping kind is neither `rejected` nor `build-unverified`, has a successful empty status including untracked files, and has no commits beyond that
base. Branch deletion follows successful worktree removal and another commit-count check.
Caller-named worktrees are always kept; stopped edits and commits are kept.
Dispatch is resolved beside the phase script. `CODING_BUILD_PHASE_DISPATCH` is a test-only
executable override; setting it prints a stderr note naming the override.

A silent unfinished stop gets one retry in worktree mode when the full worker message
has no STOPPED:, BLOCKED: or NEEDED: report and dispatch shows no possible limit.
The phase requires the original branch and start commit, no worktree lock or changed
.gitignore (in any letter case), and either a clean empty diff or a nonempty saved
patch in this repository.
It quietly resets tracked changes and cleans untracked files without recursing into
submodules before trying again. Ignored files stay. Setup and base options apply only to the first attempt. A failed reset stops
with the first result and names its patch. A second failure names the first patch too.
Before the second attempt it prints:

```text
PHASE_RETRY task=<id> attempt=2 reason=no-marker patch=<path|none>
```

The phase's two attempts count as one strike. A retried task shows the first attempt's
DISPATCH_RESULT earlier in the output; only the last stdout line is the verdict,
except review-pin refusals, whose patch note and phase result go to stderr.

Given a plan with `### Task 1: …`, `### Task 2: …` headings, run a whole phase — one task at a time,
each committed in the worktree on success, stopping at the first failure:

```bash
coding-build-phase.sh codex ~/plans/retry.md ~/code/myrepo 1 2 3 \
  --worktree --build-cmd "make lint && make test"
```

```
════════ dispatching Task 1 → codex ════════
✓ Task 1 committed (4c9ab12)
════════ dispatching Task 2 → codex ════════
✓ Task 2 committed (8ee01f7)
PHASE=ok worktree=… branch=phase-myrepo-20260830131500-4821 tasks=[1 2 3] — land with: git -C '…' merge --ff-only 'phase-…' && git -C '…' worktree remove '…'
```

**Flags go after the positionals.** `coding-build-phase.sh --worktree codex …` fails with a
misleading "plan not found: codex"; the script refuses a leading flag with an explicit message.

Set `--build-cmd` to the repo's **full** ship gate (lint *and* tests), not just tests. A
tests-only gate merges lint debt the repo enforces at ship. There is no auto-detection.

## `dispatch-worker`

```
dispatch-worker --brief <path> [--runtime codex|agy|claude|workflow|a2a-endpoint]
                [--review] [--ceremony] [--model M] [--agent NAME] [--pass-env NAME] [--workdir D] [--timeout T]
                [--require-dep M]... [--module-dir D] [--allow-dirty] [--shape S]
```

The general brief-to-runtime entrypoint: peer reviews, non-coding one-shots, and anything that
isn't the in-repo edit cycle `coding-dispatch.sh` owns. Run `dispatch-worker --help` for the
authoritative text.

| Runtime | Invocation | Default posture |
|---|---|---|
| `codex` (default) | `codex exec [-m M] [-C D] --sandbox <mode> -` , brief on stdin | `--sandbox read-only` (no network, no writes). `--workdir` is passed as `-C` when it names an existing directory. `--ceremony` → `--sandbox danger-full-access` + `--skip-git-repo-check`. |
| `agy` | `agy [--model M] [--agent=NAME] < brief` (bare stdin — never `agy exec -`, `agy -`, or `agy --print "…"`) | auth-preflighted; `--agent NAME` is checked against `agy agent` before dispatch; an autonomous-execution preamble for edits, a read-only preamble for `--review` |
| `claude` | `claude -p [--model M] < brief` | brief on stdin. `--ceremony` → `--dangerously-skip-permissions`; `--review` → `--permission-mode plan` (read-only, and it ignores `--ceremony`). |
| `workflow` | emits a JSON hand-off marker on stdout | for a workflow the calling session launches itself |
| `a2a-endpoint` | not wired yet | returns 3 |

Default agy models are defined by role in `bin/lib/agy-models.sh`: review under `--review`, coding for
edits. Multi-word overrides stay one argument.
Preflight validates the effective coding model; dispatch-worker validates its effective
role model (exit 9 if missing); the doctor fails if either pinned default is missing.
If any gate reports drift, run `agy models` and edit `bin/lib/agy-models.sh`, or use
`--model`/`MODEL` (dispatch-worker) or `AGY_MODEL` (coding) for a one-off override.
Inconclusive auth probes and unparseable lists skip model validation with a warning.
Agy preflight emits `AGY_MODEL_CHECK=ok` or `AGY_MODEL_CHECK=skipped:<reason>`;
its `CODING_INVOKE` includes the effective `--model`. Matching ignores case; tierless
IDs warn that agy chooses a tier. Missing-model remedies name the absolute pin file.
`--pass-env NAME` (or `--pass-env=NAME`) passes an additional environment variable by name to the runtime and its probes; repeat it for multiple names.

Before runtime launch, stderr prints `DISPATCH_ENV env=<allowlist|inherit> pass_env=<field>`
with names only. Review bodies remain on stdout.

`--agent NAME` is agy-only and rejects an unknown or unavailable persona roster with exit 2 before
the brief is dispatched. After its smoke probe, a review makes exactly one runtime attempt.

Reviews (agy, codex and claude only) default to a 15m bound. Empty `TIMEOUT` or
`--timeout ''` means the default. Both `TIMEOUT` and `KILL_AFTER` use
`^([0-9]+(\.[0-9]*)?|\.[0-9]+)[smhd]?$`; zero and malformed durations are usage
errors (exit 2), naming `--timeout`, `TIMEOUT` or `KILL_AFTER` as appropriate.
Reviews require readable `lib/review-runtime`, resolved Perl loading POSIX and
Time::HiRes, and `tee`; missing dependencies exit 3 before launch. Non-review runs retain unbounded operation with
0/none or a warning when no timer is usable.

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
Glob prefixes are checked before prose and glued suffixes, including Markdown
brackets, pipes, underscores, Unicode punctuation, NBSP, `#readme`, `:42` and
commas without a space. Original patterns are retained alongside stripped ones.
`glob too large to check: <original brief excerpt>` refuses partial oversized
expansions. Before the first glob character, the fallback judges existing literals after
unquoting and judging every cut in trailing punctuation and `_` runs, then checks existing prefixes at
non-path bytes when the stripped literal is missing.
Known fail-closed refusals include `"<P>/repo? copy/a.md"` when its
sibling name globs to the live root, and `Did you mean "<P>/repo"?` when the
trailing question mark matches a sibling.
A sibling glob whose glob component has `+ @ ( = # ~` or a UTF-8 byte after
the wildcard (for example, `<parent>/repo*+old/x`) is also a known fail-closed
refusal: prefix checks cut at those bytes.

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

**`--review`** is read-only peer review: the brief is a reviewer persona and the review is the
deliverable **on stdout**. What "read-only" is enforced by, and whether a *bad* review is caught,
differ by runtime. The byte floor and evidence gate apply to agy, codex and claude:

* **agy** — the full treatment. The review runs in a disposable private clone, detached at the pinned HEAD, at
  `<repo>/../.worktrees/dispatch-review-wt.XXXXXX` (falling back to
  `${XDG_CACHE_HOME:-~/.cache}/dispatch-review-worktrees/`, then `$TMPDIR`), removed on exit. Two
  gates decide whether the review counts: a byte backstop (`DISPATCH_MIN_REVIEW_BYTES`, default
  1200, waived by both a labelled severity and file:line citation when the evidence
  gate is enabled) and an evidence gate requiring a case-insensitive severity label
  (Blocker/Major/Minor/Nit/Critical/High/Medium/Low/Info) or a `file:line` citation. Severity labels
  must start a line or table cell, optionally after heading,
  numbered/list, bold or bracket prefixes, and end with `:`, `]`, `**`, `|`, `)`, or a spaced
  dash (` — ` / ` - `). Explicit `Severity:` fields (including `**Severity:**`) may also end
  at the line boundary; prose such as “Low risk overall” does not count. Failing either is
  exit 8 — **not** a pass. A timeout returns exit 124 (`hung/bound`) without an internal retry.
  And if the real tree is dirty *and* the brief names
  one of the uncommitted paths, it refuses (exit 2) before launching, because a review of a tree
  missing the file it was briefed on is worse than no review — a dirty tree whose dirty files are
  not named in the brief only warns, and `--allow-dirty` (`DISPATCH_ALLOW_DIRTY=1`) opts out.
* **codex** — a permission profile extending `:read-only` is forced (an explicit `--ceremony` is overridden, and it says
  so) and the post-dispatch dep gate is skipped. The same byte floor and evidence gate apply
  after auth/limit checks. Reviews run in a minimal private clone of the reviewed
  commit's history, with detached HEAD, no branches, tags, remotes, object alternates,
  submodule checkouts or live-tree ignored files. Codex receives `-C <clone>` and
  `DISPATCH_REVIEW_COMMIT` identifies that commit. The original brief's logical and
  physical repository roots, plus their `~/`, `$HOME/` and `${HOME}/` spellings
  when under `$HOME`, are replaced with the clone path wherever the root is not
  followed by `[A-Za-z0-9_-]`. A trailing slash on HOME is ignored, and both logical
  and physical HOME paths are included.
  Codex is given only the clone through cwd, `-C` and rewritten brief, and is told
  to stay inside it. The review permission profile enforces the OS read restriction described above.
  Rewrite roots include the validated `repo root:` value only when absolute (`/` prefix), workdir spellings and
  physical source root. Every root loses trailing slashes before replacement, preserving
  the slash before hidden components such as `.claude-plugin`. Relative declared roots resolve
  against the clone and add no rewrite spelling; empty spellings are skipped.
  After rewriting, a bounded identity check scans the final brief before any codex
  smoke probe or launch. It guards against accidentally naming the live checkout (home
  secrets are checked only by the review-gate scan); it is not a security boundary. The OS permission profile supplies the read restriction described above. The check decodes `\/` and `%XX`, caps candidates at 1024
  bytes, de-duplicates candidates and caches each path's judgement (also breaking symlink cycles). Its bound
  uses `repo_state_snapshot_limit dispatch-worker 120`.
  Candidates include embedded absolute paths, `./` and `../` anywhere, and relative
  symlink paths resolved against the clone workdir. At the first missing component,
  existing prefixes before characters outside `[A-Za-z0-9._-]` are checked through
  end of line within the cap, including spaces in roots and roots glued to prose,
  compact JSON, attributes or PATH values. Both lexical ancestry and resolved targets
  are checked; dangling links include their parent and target's longest existing ancestor.
  Private clone/state ancestry is exempt, including nested state directories.
  A symlink is not followed only when this user can neither read nor follow it.
  If reading is denied but following succeeds or fails for another reason, the check fails closed.
  Candidate stat errors ENOENT, ENOTDIR, ENAMETOOLONG, EACCES, EPERM and ELOOP
  walk to the parent; denied paths inside the live root still refuse at that root.
  The live root, clone workdir and state directory must stat successfully; other
  stat errors end with `brief-check-failed`. That reason also covers the diagnostics
  `brace glob with wildcards is not checked`, `brace expansion too large to check`,
  and `glob too large to check`.
  Shell spellings include quoted `$HOME`, `${HOME%/}`, `${HOME:-...}`, real `~user/`
  homes and environment expansions of USER, LOGNAME, TMPDIR, PWD and OLDPWD (also
  braced). Unknown variables stay literal; home forms without HOME and `$(...)`
  substitutions ending immediately before `/` refuse because they cannot be judged.
  Backticks delimit Markdown candidates; quoted braced HOME forms are normalised
  before quotes are stripped.
  Shell metacharacter paths check existing glob/brace prefixes and quote/backslash
  spellings without invoking a shell; matching live ancestors refuse. Glob errors
  mean no expansion for that prefix. Relative
  `src/*.go`, `{a,b}` prose and private clone/state paths remain available.
  Adjacent Markdown code spans separated by `/` remain prose.
  Refusal prints `dispatch-worker: codex brief names the live checkout: <candidate>`
  on stderr, trimming terminal `”` / `】` then slicing the original bytes up to 200 bytes without UTF-8 re-encoding,
  and exits 2 with reason `brief-names-live` and `skipped(not-launched)`.
  A timeout, internal check error, or could-not-check diagnostic
  (`brace glob with wildcards is not checked`, `brace expansion too large to check`,
  or `glob too large to check`) instead exits 2 with `brief-check-failed` and
  `skipped(not-launched)`; it never launches codex. Bound statuses 124 and 125 print
  `dispatch-worker: final brief identity check failed (timeout)` and
  `dispatch-worker: final brief identity check failed (setup)`, respectively.
  Known limits: `\u002f`, Unicode slash look-alikes, HTML entities, double-percent-encoding, zero-width characters and plain prose descriptions of a location are not caught.
  Immediately after entering the clone, before the smoke probe, `OLDPWD` is unset.
  A `repo root:` line must identify the source top-level, and each range endpoint
  must resolve to an ancestor of HEAD; violations exit 2 before cloning. Ranges
  become full SHAs; only HEAD history exists and symbolic refs do not. Setup
  refusals report `skipped(not-launched)`. Clone failures retain Git diagnostics;
  clone timeouts explicitly name the bound. If isolation cannot be built (including LFS or a
  non-work-tree target), exit 3 `no-isolated-clone` occurs before codex launches.
  There is no live-tree fallback or `REVIEW_OUTFILE`.
* **claude** — `--permission-mode plan` is forced (`--ceremony` ignored). The same byte floor
  and evidence gate apply when the runtime otherwise succeeds.

Both agy and codex check the original brief before cloning or rewriting. Naming an
uncommitted or untracked path refuses with exit 2 `dirty-path`: commit the build
first (the peer-review gate's commit-then-review step) and re-run, or use
`--allow-dirty`. The parser ignores the dispatch clauses from the line starting
`- **Never touch a file you did not create.**` through the first blank line after
those clauses, the `repo root:` line, and the closing template from the line
starting `<!-- Review-brief closing` only when it is an exact tail, optionally
followed by the shared requirements addendum. Appended text, persona text and all other
text remain subject to refusal.

All review runtimes buffer stdout privately during execution; stderr continues streaming.
The EXIT path prints the body once after final classification, before the state, commit and result
lines on stderr. Exit 0 prints the exact original bytes. A non-zero exit with a non-empty body prints
`[TRUNCATED: <reason>]` on the first line, the unchanged body, a newline if needed, then
`[END TRUNCATED]` on the last line. The reason matches the final `DISPATCH_RESULT`, including
`bound`, `thin-review`, `runtime-exit`, `source-drift` and `signal`. Empty or unreadable buffers print
nothing; printing preserves the exit code. This changes behaviour for direct callers that read
stdout live: review body bytes are available only after classification. Coding runs keep streaming.

The agy clone mirrors the source's local branches, remote-tracking refs and tags at dispatch time.
Origin's fetch and push URLs point at a disabled path; fetch or rebase in the source before dispatching.

Other remotes and the operator's credential helper remain reachable, so the drift check,
not the clone, detects source changes. Git config,
refs and branches are private, and the reviewer gets a mode-0600 flattened copy of global Git
config via `GIT_CONFIG_GLOBAL`. Unsuitable repos (partial clones, filters, LFS or an invalid
HEAD) on agy fall back to the live workspace, naming the reason and enforcing permissions instead of
passing `--dangerously-skip-permissions`. Allocation refusal remains exit 3.
`GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY` and
`GIT_PREFIX` are cleared for repository operations and the review child.

Snapshots and change lists stay in dispatcher shell memory and reach the parent through an unlinked result channel. The drift check also detects changes
to `info/exclude`, `info/attributes`, and `objects/info/alternates`.

Every runtime's `--review`, including fallback, snapshots source state before and after.
Unexpected config changes, hook changes, foreign committers on new local commits, or an
unreadable after-snapshot exit 10, overriding every post-launch result. A compare that
cannot complete is also critical (rc 10). Exclude and attributes changes warn; alternates and replace-ref changes are critical.
Other ref, worktree and working-tree movement warns unless new branch commits
have a foreign identity. Commits reachable from baseline refs or the after snapshot's `refs/remotes/*`
are exempt.
Changing a branch remote to `.` together with its merge target is critical. stderr reports
`DISPATCH_REVIEW_STATE=clean|warn(<n>)|critical(<n>)|skipped(<reason>) original_rc=<n>`:
clean means no drift; `<n>` in both `warn(<n>)` and `critical(<n>)` counts all change lines.
The closed skipped-reason set is `not-launched`, `not-a-git-repo`, `snapshot-failed`,
and `not-checked`. `original_rc` is the exit the run would otherwise have produced before a
source-drift override. The native runtime exit is shown on the `runtime exited`
diagnostic line when normalization changes it. Runtime exits are normalized at launch: 124 stays 124; supervisor failure 125
and exec failures 126 or 127 become 3 (environment); 137 and every other
nonzero runtime exit becomes 15 (runtime-exit). Direct callers now receive 15
for a runtime's native 10, rather than a pass-through status. Worker setup and
review checks retain their own exit meanings.

A review pin is taken on the workdir for every `--review` regardless of runtime, and released on
exit (see [`review-pin.sh`](#review-pinsh)).

A single briefed review looks like this:

```bash
dispatch-worker --runtime agy --review \
  --brief ~/briefs/security-lens.md \
  --workdir ~/code/myrepo \
  --timeout 20m > review.md
```

The review is on **stdout** — that is the deliverable; capture it. (`REVIEW_OUTFILE=…` on stderr
is a convenience path for a human.) An empty, short, or evidence-free review fails closed
with exit 8 for every review runtime when it would otherwise succeed. Codex auth/limit exits
remain 5/6. For a whole round of lenses, see [the peer-review gate](peer-review-gate.md).

A row ID (R, AE, E, or M plus a number and optional .n) followed on the same line
by the whole word ALIGN, OBJECT, or ABSTAIN counts as evidence and exempts a complete short
review from the byte floor for every review runtime; one separator is enough, and other text may intervene.

| Exit | Meaning |
|---|---|
| `0` | the runtime returned success |
| `2` | usage error, unreadable brief, unknown runtime, dirty-tree refusal, or pre-launch `brief-names-live` / `brief-check-failed` refusal |
| `3` | runtime binary unavailable, isolated workspace allocation failed, or launch-time git setup timed out/could not complete (including a bound’s `mktemp` failure); no reviewer launched for setup failures. Fix the environment; do not fall back on the same repo. |
| `4` | `--require-dep` gate failed — a promised module is missing from `go.mod` |
| `5` | codex rejected every model at the auth/config layer. Fix auth; **do not** retry as a build. |
| `6` | codex hit a usage/rate limit. It can exit 0 on a zero-edit no-op, so this is detected from the limit signature *plus* an absence of substantive output. Treat as blocked. |
| `7` | agy is not authenticated (`agy` and sign in). Do not retry as a build. |
| `8` | review ran but output is below the byte floor or lacks evidence |
| `9` | effective agy model missing from live `agy models`; update `bin/lib/agy-models.sh` or the override |
| `10` | source repo changed during the review window or compare could not complete; inspect and restore named changes before committing, discard the body unless every change is known concurrent work, then re-run. Known residual: a review run can still execute a planted `filter.*.clean` during the after-snapshot's `git status`. |
| `124` | blocked (review timeout; one runtime attempt) |
| `15` | runtime failure; native nonzero exits are normalized at launch |

Artifacts (agy `--review` only): the review is also tee'd to a file whose path is printed on
stderr as `REVIEW_OUTFILE=<path> (rc=<n>)`. If **you** set `REVIEW_OUTFILE`, that file is yours and
is kept; otherwise the file is an `$TMPDIR` temp and is deleted when `dispatch-worker` exits. The
codex and claude review paths write no such file. Capture stdout, not the path.

For every review, trust only the last stderr line,
`DISPATCH_RESULT kind=<kind> reason=<reason>`, and the exit code. Kinds are the
portable field: review exit numbers do not follow coding-dispatch’s result-kinds
table. The result line is on stderr; stdout is the review body. Help emits no
review metadata or result line. The trap writes
`DISPATCH_REVIEW_COMMIT=<sha>` beside the state line: the private clone commit
for hermetic agy and codex reviews, the starting directory HEAD for claude, otherwise the
workdir launch probe HEAD (empty if unavailable).

| Exit | kind | reason |
|---|---|---|
| 0 | ok | review |
| 14 | unavailable | smoke-probe-failed / smoke-probe-timeout (review never launched) |
| 7 | unavailable | agy-auth |
| 9 | unavailable | model-not-offered |
| 3 | unavailable | runtime-missing |
| 3 | error | environment / no-isolated-clone / other or missing reason |
| 5 | unavailable | codex-auth |
| 6 | unavailable | codex-limit |
| 8 | rejected | thin-review |
| 124 | hung | bound |
| 15 | unavailable | runtime-exit |
| 1 | error | internal |
| 130, 143 | interrupted | signal |
| 2 | error | usage / dirty-path / brief-names-live / brief-check-failed |
| 10 | rejected | source-drift |
| other | error | exit-<n> |

### Limits

The drift gate is detective. Under a same-user reviewer, these known limits are
not detected as critical:

- commits made with the operator's own identity;
- a commit exempted by a forged `refs/remotes/*` ref (warning, because concurrent pulls must not exit 10);
- foreign commits only on a detached HEAD or a tag (warning);
- untracked files hidden by an `info/exclude` change (an opaque warning);
- a pre-existing `branch.X.remote=.` combined with a `merge` change (warning);
- writes to ignored paths;
- a 0300 `dispatch-codex-review/` directory adds no protection against codex running as the same uid, and a sibling clone of another repository is not refused because entries created after policy construction remain readable;
- a detached process acting after the final snapshot;
- same-user `/proc/<pid>/fd` or ptrace inspection of dispatcher memory or descriptors;
- tampering in the instant between creating and unlinking the result file;
- tampering with the standalone CLI's own snapshot files or its salt file
  (`<snapshot dir>/.repo-state-private/salt`).

Bash may back here-strings with short-lived, randomly named temp files under
`TMPDIR`; these also share the same-user boundary.

The remedy for all of these is OS-level containment: a sandbox profile, a
separate user, or a container that does not mount the source repository or the operator's
`TMPDIR` writable.
This boundary is not provided. Do not rely on the gate to block concurrent
integration; a concurrent pull or rebase during a review is reported as a warning.

Every review snapshot, and every `repo-state-check` snapshot or compare, has a
wall-clock bound, overridden with `DISPATCH_SNAPSHOT_TIMEOUT_SECS` (1-86400 decimal
seconds; anything else uses the default with a warning). The default is 120 seconds
for the dispatcher and 60 for `repo-state-check`. The dispatcher uses
`timeout -k`, `gtimeout -k`, or the bundled `perl` helper; bounded state operations
also retain a watchdog fallback. Review runtime launches use the dedicated Perl supervisor.
Group signals, including Ctrl-C, reach the agent on every path within `KILL_AFTER`.
Agy and codex reviews run one shell-tool smoke probe after workspace allocation and before
launching the review. Claude reviews are not probed. The probe uses the review command's
model, agent, permissions, scrubbed environment and working directory (including non-hermetic
agy). Its prompt starts with `SMOKE PROBE`, followed by `NONCE_PATH=<absolute path>`.
It asks the shell tool to run `shasum -a 256` on a random private nonce file outside any
repository. Codex keeps its review permission profile and must print a stdout line starting with
the exact SHA-256 digest. Agy must write the hash output to `nonce.out` beside `nonce.in`;
its first token must match. Echoing the prompt or path cannot pass. Probe output stays
private and its mode-700 directory is removed on success, failure, timeout and interruption.
Only the probe directory is read for agy's response.

`DISPATCH_PROBE_TIMEOUT_SECS` is a positive integer bound in seconds (default 35;
invalid values exit 2). The review supervisor applies TERM then KILL to the probe group.
Timeout exits 14 with `unavailable/smoke-probe-timeout`; a wrong or missing digest or
nonzero runtime exit gives 14 (codex auth/config and usage-limit classifiers retain
exits 5 and 6 instead) with `unavailable/smoke-probe-failed`. Stderr reports the
reason and probe exit code, with a tail of at most five stderr lines redacting the
digest and nonce. The exact digest may be wrapped in Markdown and must have non-hex
boundaries. Agy nonce output is opened without following symlinks or blocking and
must be a regular file no larger than 4 KiB. The supervisor signals the group before
best-effort exclusive creation of its private timeout marker outside the prompt directory.
Failed agy probes still run the after-snapshot and compare source drift. A failed probe leaves the review not launched;
it cannot satisfy the review floor or produce a successful review result.

`--probe-cache <file>` optionally caches passes and ordinary failures by the full
probe argv (including runtime, model, agent, permissions and sandbox flags) plus
clone/non-clone cwd kind. Generated clone paths and temporary clone/state read
exceptions are normalized; permission-profile deny entries remain in the key.
The local OS read self-test runs even on cache hits. Timeouts, environment
failures (125/126/127), signal deaths and auth/limit failures are never cached.
Coding runs and claude reviews ignore both probe settings.
Stderr reports hit or miss. A hit skips the probe; a cached failure returns 14 with its
recorded reason. The cache must be a current-user-owned regular file, never a symlink
or group/world-writable file. Unsafe paths exit 2; cache read failures exit 3
`environment`. Cache write failures warn and continue.
Body buffers and probe directories live under the reaped private review state
directory. EXIT removes clones and heavy state before printing the body and final
stderr result lines. A nonzero output-reader exit is an environment failure (3).
New cache files use mode 600 and updates use a temporary file plus atomic rename. Omit the flag or choose a fresh file to force another probe.

Stubbed reviews answer the probe as one numbered runtime step. Source
`bin/lib/test-review-probe.sh` in a shell stub to hash the supplied path; the shared helper
ignores auth/model/roster calls and preserves non-probe stdin. Conformance recordings mark
that numbered step with a `probe` file; absent or mismatched steps still exit 97.

Review runtimes join an anchor process group whose pgid stays reserved through final cleanup. At the bound the whole
group receives TERM, then KILL after `KILL_AFTER` (default 30s). A worker INT or
TERM sends TERM to its supervisor, which TERMs the runtime group; the worker reports 130 or 143. Output
readers run as background processes; after the runtime exits they may drain
until the kill grace expires, then are abandoned (killed if still running).
This also bounds output held open by descendants that escape the runtime group.
Launch-time setup, including the before snapshot, fails closed with exit 3 on timeout
or inability to complete; `DISPATCH_REVIEW_STATE=skipped(not-launched)` is emitted.
The single launch probe runs before runtime temporary files or auth checks.
A clone timeout names `DISPATCH_CLONE_TIMEOUT_SECS` in the launch refusal message.
`DISPATCH_CLONE_TIMEOUT_SECS` bounds the entire clone operation (default 600 seconds;
same 1-86400 validation). Clone timeout never falls back to a non-hermetic review.
After launch, snapshot timeouts are unreadable state and critical (exit 10).
The separate bounded metadata sweep preserves special-file names even on timeout.
Metadata that Git can read without blocking, such as a `FETCH_HEAD` FIFO, still
launches and is reported as critical after review. Cancellation is best-effort;
expiry within the configured limit plus five seconds of kill grace is guaranteed.
The compare runs under the same bound; a compare timeout is critical. While an
interim or after snapshot or the compare is running, the exit status line reads
`DISPATCH_REVIEW_STATE=critical(incomplete)`, so a run killed in that window never
reports `skipped`.

## `gate-run.sh`

```
gate-run.sh [--expect-root <path>] [--no-venv] [--verdict-file <path>] -- <command...>
```

Runs a build gate with two guarantees the dispatcher depends on. It prepends
`<cwd>/.venv/bin` to `PATH` when that directory exists (unless `--no-venv` / `DISPATCH_NO_VENV`)
and prints a `gate-env: python=… ruff=…` line naming the tools it actually resolved — so a gate
that fails because it ran the wrong interpreter is diagnosable instead of just a mystery revert.
It also stamps `GATE_TREE_PRE`/`GATE_TREE_POST` (pwd, toplevel, HEAD) around the command, and with
`--expect-root` exits `2` with `GATE_TREE_UNTRUSTWORTHY` if the gate ended up in a different repo
than expected. Otherwise it passes the gate command's exit code through unchanged.

With `--verdict-file <path>`, the epilogue truncates that file and writes one line:
`GATE_VERDICT tree=trusted|untrusted code=<rc> pre_head=<sha> post_head=<sha>`.
The code is the command's own status even if the runner exits 2 for a root
mismatch. A changed top-level or an unexpected root makes the tree untrusted;
HEAD stamps are `<none>` outside a repository. Epilogue inputs and functions
are readonly before command evaluation. `exec` can bypass the epilogue, leaving
no verdict. Without this option, output and exit behavior are unchanged.

## `run-long-gate.sh`

```
run-long-gate.sh --cmd <shell-command> [--log <path>] [--workdir <dir>] [--label <name>] [--allow-concurrent]
run-long-gate.sh --status --log <path>
run-long-gate.sh --wait   --log <path> [--timeout-secs N] [--poll-secs N]
```

Runs a long gate detached in its own session so a session-length timeout can't kill it, then lets
you poll or wait. Launch prints `LOG_PATH=…` and `PID=…`; the log ends with `GATE_EXIT=<n>`.

With no `--log`, the log is created with `mktemp` under `${TMPDIR:-/tmp}`, mode 0600, unique per
launch. A `--log` you supply is appended to — unless it is a **symlink**, which is refused (exit
2) rather than written through.

A per-workdir lockfile (`${TMPDIR:-/tmp}/run-long-gate-<key>.lock`) serialises full-suite runs:
two gates for the same working directory can't race for the same port or singleton lock.
`--allow-concurrent` overrides it; a dead holder is treated as a stale lock, not a conflict.

Exit codes: launch `0` (or `2` launch failure, `4` a gate is already running for that workdir);
`--status` `0` finished (prints `GATE_EXIT=<n>`), `2` no/missing log, `3` still running; `--wait`
the gate's own exit code, `124` on timeout, `2` without `--log`.

## `wrap-merge-body.sh`

```
wrap-merge-body.sh --subject <subject> --body-file <file|-> [--out <file>]
                   [--config <commitlint.config.cjs>] [--wrap-only]
```

Wraps and lints a merge body **before** it becomes a squash commit. A squash merge composes the
landing commit from the PR title and body, which no per-commit lint has seen — so a violation
surfaces only on the push run after it has landed, where the message can no longer be rewritten.

The body arrives by file or stdin and is **never** a command-line word: `gh` reads a body whose
first line begins with `-` as options, and one carrying `-R owner/repo` would retarget the merge.
For the same reason this command accepts no repository or PR selector at all. Feed `--out` to
`gh pr merge --squash --body-file "$OUT" -- <pr>`, never `--body "$(…)"`.

Rules come from the committed `commitlint.config.cjs` — `--config`, else the invoking
repository's, else the copy shipped with this plugin. It never carries its own copy of the limit,
so what it wraps to and what the gate enforces cannot drift.

Trailers (`Completes:`, `Progresses:`, `Co-Authored-By:`, `Claude-Session:`,
`Signed-off-by:` and friends) pass through unfolded, because folding breaks
trailer parsing. An over-long trailer is reported with its remedy — split it
across several trailer lines — and still fails lint. A single token longer than
the limit (a bare URL) is refused rather than emitted as an over-long line.
Folding that creates a line starting with `Completes:`, `Progresses:`, or `Refs:`
(case insensitive, allowing spaces or tabs) is refused with exit code `1`;
put the trailer on its own line, with the exact key `Completes:`/`Progresses:`,
or reword the prose.

Exit codes: `0` wrapped and clean; `1` a commitlint violation or an unwrappable token; `2` a
usage error, or commitlint/its config unavailable — an absent linter is a refusal, never a pass.

`--wrap-only` wraps and exits without linting, for the environments where commitlint is not
installed; it never claims a lint it did not perform.

## Trailer checks in CI

A fix lands with its PR body as the squash message through `wrap-merge-body.sh`.
The PR body carries the `Completes: <owner>/<repo>#<N>` line(s). Use several
`Completes:` lines rather than one long one: commitlint fails a footer line
longer than 100 characters. Other commits carry `Progresses: <owner>/<repo>#<N>`
to link ongoing work. `Refs:` is rejected by CI. The check reads the known
trackers from the `COMPLETES_TRACKERS` repository secret, as whitespace/newline
separated `owner/repo` values. It is a secret, not a variable, so the list is
masked in public CI logs. Unset or empty (as in pull requests from forks, which
receive no secrets), the check validates structure only and prints a warning.
Each trailer line must use one tracker. Malformed `Progresses:` is deliberately
classified as `other` because it closes nothing. GitHub closing keywords such
as `Fixes #N` are outside this check's scope.

The check refuses empty or invalid ranges and empty PR titles. Push checks use
`before..sha` when before is an ancestor and differs from sha; otherwise they
check only sha and warn. Successful range checks report the commit count.

## `mutation-verify.sh`

`--timeout <seconds>` overrides `MUTATION_VERIFY_TIMEOUT` (default 1800).
Use `0` to disable it. Each command reads `/dev/null` and has its own limit.
A timeout exits 2 with the stable marker `mutation-verify.sh: TIMED OUT`;
the result is neither caught nor survived. A background process left by a
finished command is not stopped. Limits use whole seconds: a limit of N stops
the command between N and N+2 seconds. Evaluated commands have no positional
parameters. A process that deliberately leaves its process group is not stopped.
INT, TERM and HUP are default only when default at script startup.
If INT was ignored at startup, launch an external command through
`perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' command` to reset it.

```
mutation-verify.sh [--copy-root <dir>] [--timeout <seconds>] --file <path> --test-cmd <cmd>
                   (--mutate-sed <expr> | --mutate-cmd <cmd>)
                   [--expect-anchor <str>]... [--expect-marker <str>]...
                   [--syntax-cmd <cmd>] [--cover-check <line-or-symbol>]
                   [--expect-fail-output <str>]...
                   [--knockout-cmd <cmd> (--knockout-expect-output <str>... | --knockout-delta-line <prefix>)]
                   [(--control-sed <expr> | --control-cmd <cmd>)
                    --control-expect-fail-output <str>...
                    [--control-anchor <str>]... [--control-marker <str>]...]
```

Proves a test is load-bearing: break the code, confirm the test goes red, restore. It is
snapshot-backed: mutates the real file in place and restores it from a `mktemp` snapshot;
never run two in-place mutants concurrently in one tree — use `--copy-root` /
`mutation-sweep.sh` for parallel mutants. It **never** invokes git — the pass this exists to protect against is
`git checkout -- <file>` on an uncommitted diff, which restores the last commit and throws away
the in-flight fix while reporting a clean "mutation-proof" result.

A restore refreshes the file's mtime, forcing one rebuild of dependents. After a mutation,
it waits up to ~1s for the clock to pass the restore's start second before touching the file
(with a bounded wait and warning if the clock does not advance). This assumes 1-second mtime
granularity; 2-second FAT/exFAT timestamps are not covered.

`--test-cmd` runs **twice**: once as a baseline against the unmutated file (if that fails, the
instrument is invalid and it aborts before mutating anything) and once under mutation. The
applied-verification flags close the other false-pass route: `--expect-anchor` asserts the text
you intend to mutate is present *before* mutating, `--expect-marker` asserts your mutation
actually landed, `--syntax-cmd` rejects a mutation that merely broke the parse, and
`--cover-check` asserts the mutated function was actually executed (a mutation no test reaches is
`MUTANT-UNREACHABLE`, not a survivor).

`--expect-fail-output` checks the cause of a red run: the mutated run's combined output must
contain each given text, or the run failed for an unrelated reason, such as a changed error
message, and it exits `3` instead of reporting a catch. Treat exit `3` as a surviving mutant (a
test gap). Fix the text before the run. Replacing it after an exit `3` is legitimate only when
that run's output shows the hazard test itself failing at its own call site (not a shared
helper's line) (pytest's `>`
marker or `<file>.py:<line>` on the hazard assertion's line; Go's `<file>_test.go:<line>` of
that assertion), so only the rendering of the text was wrong. Then cite that location and both
runs in the review log. Otherwise the exit `3` stands as a survivor: a text copied from a red
run's output passes a rerun of the same deterministic mutant by construction.

Choosing the text: it must identify the hazard assertion uniquely and as it fails.
- **Unique at run time:** only the hazard test can make the text appear. A message literal that
  appears once in the test sources (`grep -rF '<message>' <test dirs>`) is not enough when it sits
  in a shared helper, a loop, or a parametrized test that other tests or cases reach: one literal,
  many places that fire it. A message several assertions share ("command failed") passes every
  other guard. Then the text must name the hazard test or its call site: pytest's short-summary
  line `FAILED <file>::<test>[<param>] - <rendered message>` (pytest cuts it at the terminal width,
  80 columns without a terminal, so keep the message short or set `COLUMNS`), or the caller's
  `<file>.py:<line>:` traceback line; in Go, the helper must call `t.Helper()` so the printed
  `<file>_test.go:<line>:` is the caller's line. A message built at run time (an f-string) has
  no literal to grep, so the same rule applies to its rendered form.
- **As it fails:** use the line the runner renders for a failure, not the bare literal, which is
  also in the test source; pytest's traceback prints the failing test function's source,
  including the message of a passing assertion above the failing one. The rendering depends on
  the assertion type: pytest shows a bare `assert x, msg` as `AssertionError: msg`, a
  unittest-style assert as `AssertionError: <detail> : msg`, and `pytest.fail` as `Failed: msg`.
  Go prints `<file>_test.go:<line>: msg` for `t.Fatal`.
- **Not:** runner-wide failure text alone (`FAILED`, `AssertionError`, `panicked`, `not ok`), the
  product's error text, or a test name alone; a failing run prints them for any cause. It is a presence check over all output, so it cannot
separate causes inside one snapshot or diff assertion. Empty, whitespace-only or multi-line text is
refused, and so is text the passing baseline already prints (exit `2`; with `--cover-check`, the
baseline runs with `-coverprofile` too). A caught verdict names the matched text, so the review
log can quote it. With the flag, each run's stdout and stderr are captured to a file and printed
together on stdout once the run finishes. Without the flag, a caught verdict says its cause was
not checked.

**Knock-out.** `--knockout-cmd` (only with `--expect-fail-output`) is the same test command with
only the hazard test deselected, plus a required scope proof: `--knockout-expect-output` (the
runner's deselection count) and/or `--knockout-delta-line` (a per-test line prefix). The deselect
must match exactly one test, and the default forms do not (pytest `--deselect` matches a node-id
prefix, cargo `--skip` a substring, go `-skip` an unanchored regex): a sibling with a common name
prefix is the very test the knock-out exists to keep. The knock-out is supported for three runners
only, in these exact forms:

| Runner | `--test-cmd` | append to make `--knockout-cmd` | scope proof |
|---|---|---|---|
| cargo | `cargo test -q`, no positional filter and no `--` section | `-- --exact --skip <path::name>` | `--knockout-expect-output '1 filtered out'` |
| go | `go test -v -count=1 <one package>` | `-skip '^TestName$'`, or `-skip '^TestName$/^row$'` for one table row | `--knockout-delta-line '=== RUN '` |
| pytest | `pytest -q <path>` | `--deselect <full node id, including any [param] id>` | `--knockout-expect-output '1 deselected'` |

The tool enforces these shapes: the part of `--knockout-cmd` after `--test-cmd` must be exactly
one of `-- --exact --skip <path::name>`, `-skip '^Name$'` / `-skip '^Name$/^row$'` (names of
letters, digits and `_`), or `--deselect <path::id>` (optionally single-quoted; the id may use only
letters, digits, `_ . / = , + @ - [ ]` and `::`), with nothing before or after it. For the cargo
shape, `--test-cmd` must not contain its own `--` section (such as `-- --nocapture`): the appended
`-- --exact --skip` would become a second `--`, and libtest would read every word after it as a name
filter that runs only the hazard test. An extra runner flag (`--lib`, `--ignore`), an
unanchored or unquoted go pattern, a cargo `--skip` without `--exact`, or anything chained after the
deselect is refused (exit `2`) before any test runs.

How the tool checks the scope proof, on the unmutated file and again on the mutant:
- `--knockout-expect-output '<n><rest>'` must start with its number, and `<n>` must be `1` (the
  knock-out removes only the hazard test; `0` would prove nothing). The tool sums the number in
  front of every `<rest>` in the output (the whole digit run, so `11 filtered out` counts as 11, and
  a digit right after `<rest>` disqualifies it). The full run's sum must be 0; the knock-out's sum
  must equal `<n>`. So two cargo test binaries that each print `1 filtered out` (a lib test and an
  integration test sharing a path, or two workspace members) sum to 2 and are refused.
- `--knockout-delta-line` must be exactly `'=== RUN '` (the go `-v` per-test line); it counts
  lines starting with that prefix: the knock-out must
  have exactly one fewer than the full run. For go `-v`, every test and subtest prints one
  `=== RUN ` line, so a name defined in both the internal and the external test package, a whole
  table skipped by its parent name, or a skip that reaches several packages all remove more than
  one line and are refused.
- cargo: `--exact` applies to any positional filter as well, and the count adds to tests the
  command already filters out, so keep `--test-cmd` free of positional filters (a full run that
  already prints a count is refused) and of a `--` section (refused).
- go: `-skip` applies in every package the command runs; name one package, never `./...`. To
  isolate one table row, skip the row, not the table.
- pytest: `-q` keeps the count to the one summary line (without it pytest prints `deselected` in
  the header too, and the sum is refused). `--deselect` is a prefix match (`test_x[1]` also removes
  `test_x[10]`); the summed count is what shows exactly one test went.

For any other runner (node included) there is no verified exact form: record the mutant as
UNPROVEN, never CAUGHT, until one exists.

Refusals, all exit `2`: an empty command; one that does not start with `--test-cmd` (the same
command plus a deselect) or is identical to it; a suffix that is not one documented deselect; a
cargo `--test-cmd` with its own `--` section; no
scope proof; a count line that does not start with its number, declares a count other than `1`, or
is empty or multi-line; a delta line other than `'=== RUN '`; one that is red on the unmutated file (a bad flag or
runner error would otherwise "confirm" by printing nothing); one whose baseline prints an expected
text, prints nothing, or prints exactly what the full baseline printed (a weak check: runners that
print timings never trip it); a scope proof that fails on the unmutated file or on the mutant (a
knock-out that crashes on the mutant cannot show its scope). It runs on the same mutated file only
when the main run would be CAUGHT (a RED run without the expected text stays exit `3`; a GREEN one
stays exit `1`). If its output still contains any expected text, another test prints it, or the
deselect missed the hazard test (unknown ids are often silently ignored): the run is refused (exit
`2`, naming the text). Only when the text disappears does CAUGHT stand; the verdict names the
command, its exit code on the mutant and the scope proof, and attributes the text to the test(s)
that command deselects. Without a knock-out it says "knock-out NOT run".

What it shows: with that command's one test removed and everything else the same, this mutant no
longer produces the text. What it does not show: which test was removed (a wrong but valid id that
removes exactly one other test passes; check the id against the hazard test); that the hazard test
failed for the reason its message names; or anything beyond one run. A sibling that prints the text
only sometimes (flaky), or only because of state the hazard test leaves behind (order dependence),
can vanish without the hazard test having printed it. Use a deterministic order, and prefer a
run-all command: a fail-fast run stops at the first failure, so the knock-out can stop before a
later test that would print the text (the verdict shows the knock-out's exit code on the mutant
for that reason); never combine fail-fast with a randomized order (`pytest -p randomly -x`,
`go test -shuffle=on -failfast`). The review gate requires the knock-out; a CAUGHT whose deselect
is not one of the forms above is UNPROVEN.

**Control mutant (recommended, not required).** `--control-sed` / `--control-cmd` (only with `--expect-fail-output`, and
always with `--control-expect-fail-output`, the line the control's own test prints when it fails)
uses the real file restored from the snapshot, then the control mutation, with the same no-op and
`--syntax-cmd` checks; `--control-anchor` / `--control-marker` verify it the way
`--expect-anchor` / `--expect-marker` verify the main mutation. It must edit only `--file`
(changes to other files are not restored). Its output is captured the same way. The control runs
only when the main run would be CAUGHT: a RED main run without the expected text stays exit `3`
and a GREEN one stays exit `1`, whatever the control is. Refusals, all exit `2`:
- the control's text already appears in the main run (the two failures cannot be told apart);
- the control leaves the test green (inert);
- the control's red run lacks its own text (a build break, crash or import error is not a control);
- the control's red run prints ANY expected text (with several texts, drop the generic one).

Otherwise the verdict says the control "went RED for its own reason without the expected text",
flagged `[UNVERIFIED CONTROL]` unless `--syntax-cmd` checked the control-mutated file (a marker proves
the edit landed, not that the file is valid). The main mutant keeps its older rule: a marker or a
`--syntax-cmd` clears `[UNVERIFIED APPLICATION]`, because a broken main mutant shows up as a RED
run the expected text then has to explain, while a broken control would pass its check by
crashing. Without a control, a caught verdict says the control did not run. Without any
control flag, behavior is otherwise unchanged.

What one passing control shows, and what it does not: it shows that this one other failure does
not print the expected text. It does not show that the text in the main run came from the hazard
test rather than another test that shares its helper, loop or parametrization. A control that
breaks such a sibling, with a `--control-expect-fail-output` that names that sibling's test, rules
out that one sibling only (its text in the main run is refused); other siblings stay unexcluded.
The knock-out is the direct check. A control red for a value-bearing message (`6 != 5` vs `4 != 5`)
passes by construction, so expected texts must not embed mutant-specific values. A refusal is
evidence that the text is not specific, not a bad pick: it stands, unless the refused run's output
shows the hazard test itself failing at its own call site. Record every control you tried, with
its verdict, in the disposition row.

Picking a control: a mutation that breaks a **different** behavior a test checks, preferably one
whose test shares the hazard test's helper, loop or parametrization, since that is the sibling
whose failure could otherwise print the same text. Flip a neighbouring condition, change another
return value, or drop a different guard that the sibling test asserts. A scoped single-test
`--test-cmd` makes every different-behavior control inert; use the whole suite or file the hazard
test lives in. The review gate requires `--expect-fail-output` and `--knockout-cmd` for every
mutation check it relies on and recommends a control; when the runner cannot deselect the single
hazard test, or no hazard-specific text exists, or a refusal stands, the mutant is UNPROVEN, never
CAUGHT. Every CAUGHT row in a review log quotes `matched:` and the knock-out and control clauses.

Exit codes: `0` the test caught the mutation, `1` false green, `2` harness error (bad args,
failing baseline, no-op mutation, failed verification, failed restore, an
`--expect-fail-output` or `--control-expect-fail-output` text that is empty, multi-line or printed
by the passing baseline, a refused knock-out, or a refused control), `3` a
red run without the `--expect-fail-output` text (the hazard assertion is not shown to have caught
the mutant).

### Copy mode

In copy mode (`--copy-root`) a control is required, which runs first as a canary; a copy-mode or parallel exit 1 or 3 is INCONCLUSIVE until a serial in-place run confirms it. In place, a control remains recommended, not required.

`--copy-root <dir>` canonicalises the root and subject's parent directory with
physical paths, accepting `--copy-root .` and roots reached through symlinked
paths. The subject must be under the root; a symlink subject is refused. A
`TMPDIR` inside the root is refused to prevent recursive copying. Copy failures
abort with exit `2` and clean up partial copies. `--cover-check` is refused in
copy mode. A control and its own expected failure text are required.

One pristine snapshot excludes the root's `.git` entry. Three independent phase
copies come from that snapshot: baseline (shared with the baseline knock-out),
then the control as a canary, then the main mutant (shared with the mutant knock-out).
Commands run with the caller's cwd mirrored into each copy; a caller cwd outside
`--copy-root` is refused with exit `2`. The real subject is
never written or restored by the tool.

Write subject paths relative to the cwd or as `'$MUTATION_VERIFY_FILE'`.
A command that names the root literally aborts (including canonical `/var` and
`/private/var` spellings); other escapes (aliases, env, PATH) are caught by the canary.
Single-quote commands at the calling shell so variables expand inside the copy.
`MUTATION_VERIFY_COPY_ROOT` and `MUTATION_VERIFY_FILE` are output-only variables
provided to commands, naming the current phase root and absolute copied subject;
caller values are never read as inputs.

A green canary exits `2` with:

```text
mutation-verify.sh: CONTROL STAYED GREEN IN THE COPY — the test did not read the copy, or the control is inert; run the control in place to tell which tree=<h>
```

A red control without its own expected text exits `2` with
`CONTROL RED FOR AN UNRELATED REASON`. A CAUGHT verdict retains the control clause
and adds `; control ran first (canary)`. Exit `1` or `3` also records that the
control ran first, and ends with
`; INCONCLUSIVE in copy mode — confirm with a serial in-place run tree=<h>`.
Confirm these outcomes serially in place before treating them as test gaps.
The scope is narrow: the canary proves only that the control's test path reads the copy; a hazard-only
escape yields a false survivor, which is why exit 1/3 are INCONCLUSIVE.

The verdict-line marker is `mutation-verify.sh: `: select the LAST line starting
with it, excluding `mutation-verify.sh: hint: ` lines, which are advice.
Every terminal verdict or refusal after the pristine snapshot exists ends with
` tree=<h>`, a checksum of sorted relative paths, file contents, file modes and symlink targets
(excluding mtimes and the snapshot location). Pre-snapshot refusals have no hash;
in-place output has no `tree=`. Copy-mode messages retain the caller's `--file`
spelling.

Baseline and control copies are deleted as soon as their phases finish. On a
non-APFS `TMPDIR`, allow disk space for the pristine tree plus the live phase
copy and capture output per worker; a sweep also retains its shared snapshot.
APFS clonefile may reduce physical use but is not assumed.
The post-command capture probe detects storage write failures. A residual limit:
if a test fills the disk and frees it before the probe, truncated capture output
may go undetected.

**Changed:** in-place advice lines now use the `mutation-verify.sh: hint: ` prefix;
terminal verdict text keeps its existing meaning.

Copy mode isolates only the source tree, not `$HOME`/ports/caches. Tests must avoid
shared external state or allocate their own resources. A concurrent in-place run
in the same tree is unsupported.

## mutation-sweep.sh

```text
mutation-sweep.sh --copy-root <dir> --mutants <file> [-j N] [--timeout S] [--out <dir>]
```

Run from inside the root (including a subdirectory). The sweep snapshots the tree
once, excluding `.git`, then runs every mutant from that snapshot with the cwd
mirrored. Edits to the live tree during the sweep do not change the tested tree.
Keep `TMPDIR` outside the root. Each mutant uses copy mode and must supply a
control; the copy-mode restrictions and canary checks above apply.

The mutants file contains one shell-quoted argument list for `mutation-verify.sh`
per line, without the command name or `--copy-root` (supplied by the sweep).
Blank lines and lines whose first non-whitespace character is `#` are ignored.
Use a relative `--file`; absolute values of `--file` and references to the real
root are refused. Other arguments may begin with `/`, including sed expressions.
Executable command substitutions (`$(...)` and backticks outside single quotes)
and process substitutions (`<(` and `>(`) are refused. Unquoted shell operators
(`; & | < >`), newlines, and ANSI-C quoting (`$'…'`) are also refused.
Argument parsing runs in an empty scratch directory. This check is a guard,
not a sandbox. Single-quote command strings and
variables such as `'$MUTATION_VERIFY_FILE'` so they expand in the phase copy.
Treat the file as trusted shell input, not a sandboxed data format.

The sweep disables the inner verifier limit with `--timeout 0` and uses its own limit.
A `--timeout` on a mutants line is ignored.

Concurrency defaults to min(cores, 8). `MUTATION_VERIFY_SWEEP_JOBS` supplies the
default; `-j N` overrides it. Both require a positive decimal integer. Each worker
sets `RUN_TESTS_JOBS=1` to avoid nested suite parallelism.
`--timeout S` overrides `MUTATION_VERIFY_SWEEP_TIMEOUT` (default `600`); both
require a positive decimal integer. Each mutant uses `timeout -k 20`, then
`gtimeout` if available, otherwise a poll-loop watchdog. A watchdog timeout or rc `124`
is reported as `TIMEOUT` and counts as an error. Other rc `137` exits are
labelled `killed (rc 137)`. A leftover-process mutant is counted as an error
(rc 4), after a 50-poll (about five-second) leader-exit grace. `-h` / `--help` prints
usage, line rules, environment variables and exit codes.

`Sweep dir: <path>` identifies retained results, either `--out` or a temporary
results directory. For each mutant's original line number `<n>`, `<n>.out` holds
combined output, `<n>.rc` the mutation exit code and `<n>.verdict` the extracted
verdict line. Existing result files are refused rather than overwritten.
Per-mutant lines and the final summary appear in input order:

```text
MUTANT <n> rc=<rc> <verdict line>
SWEEP: <c> caught, <u1> unconfirmed-survived, <u3> unconfirmed-unrelated, <e> errors, <m> missing of <N> tree=<h>
```

Counts classify mutation exit `0` as caught, `1` as unconfirmed-survived, `3`
as unconfirmed-unrelated, and other codes as errors. Every copy-mode exit `1`
or `3` is INCONCLUSIVE. Missing rc or verdict files and `not-run` results count as missing.
Exit precedence: missing (1) wins over errors (4). The summary
hash identifies the single sweep snapshot.

| Exit | Meaning |
|---|---|
| `0` | All N results present, no errors; every mutant measured |
| `1` | Missing results |
| `4` | Errors: refusals, canary, TIMEOUT, or rc ≥ 2 except 3 |
| `2` | Usage or setup failure |
| `130` / `143` / `129` | INT / TERM / HUP |

One progress line per finished mutant is printed to stderr. On a signal, the
sweep stops workers, prints partial `MUTANT` lines and a summary, and retains
results. Workers stop launching mutants if the parent dies, terminate their own
mutant group, and record `not-run`. Startup reaps stale sweep and copy directories
owned by dead processes. Finished groups are never signalled. Unfinished groups
receive TERM then KILL after 20 seconds; a mutant leaving processes behind gets
`left processes running` in its verdict. Inspect individual verdicts as well as
the sweep exit code.

Never run two in-place mutants in one tree. Confirm serial-equal verdicts once
for your suite before relying on parallel runs: a parallel exit 0 is only as trustworthy as the suite's parallel-safety; the one-time serial-equal confirmation must include caught mutants. A copy-mode or parallel exit `1`
or `3` is inconclusive until confirmed by a serial in-place run. Source copies
do not isolate `$HOME`, ports or caches: avoid shared state and bound concurrency
to the suite's resource budget; do not overlap an in-place run in the same tree.

## `review-pin.sh`

```
review-pin.sh pin <workdir> [--label <text>] | release <workdir> | status <workdir>
review-pin.sh pin --marker <path> --sha <sha> [--label <text>]
```

Marks a working tree as pinned to its current HEAD while a review of it is in flight, so a
concurrent dispatch can't move the code out from under the reviewer. The marker is
`<git-dir>/review-pinned`. `coding-dispatch.sh` and `coding-build-phase.sh` refuse with exit `9`
while a pin is active, naming the pinned SHA, label, age, and the release command.
`dispatch-worker --review` pins automatically and releases on exit. Its resolved-marker
interface (`pin --marker ... --sha ...`) writes without running Git and records the
invoking script PID. An agy or codex review refuses with exit `3` if its dirty-status probe fails inside a Git work tree.
Agy targets outside Git repositories continue non-hermetically; codex refuses with exit 3 `no-isolated-clone`.

Pins expire: `DISPATCH_REVIEW_PIN_TTL_SECS` (default 14400 = 4h). A stale pin is removed on the
next `status`/`pin`, so a SIGKILLed review does not wedge the repo forever. Exit codes: `0` ok,
`1` no pin (or a stale one, now removed), `2` usage/error, `3` bounded setup could not
complete. Edit dispatch refuses with exit `9` when status returns `3`.

If `review-pin.sh release <repo>` itself exits 3, remove the marker by hand at
`<git dir>/review-pinned` after checking that the review has ended.

## `ensure-review-gate.sh`

```
bin/ensure-review-gate.sh
```

Builds `tools/review-gate/` into `<plugin>/.bin/review-gate` if that binary is missing or stale.
No compiled artifact is committed, so this needs a **Go toolchain** — it looks for `go` on `PATH`
and then in the usual install locations (`/opt/homebrew/bin`, `/usr/local/bin`, `/usr/local/go/bin`,
`~/go/bin`, `/opt/go/bin`). Idempotent: it keys on a hash of the `.go` sources and exits immediately
when the binary is current, so a skill can call it before every run.

Output lands in `.bin/` rather than `bin/` because `bin/` holds shell entrypoints only — the
doctor's entrypoint registry and the suite's shellcheck sweep both walk it, and a compiled binary
belongs to neither. Everything resolves relative to the script's own location, so it works from a
marketplace install, a git checkout, or a symlink, with no environment set.

Exit codes: `0` the binary is present and current (built if it was not), `2` no Go toolchain,
missing sources, or a failed build.

### Behaviour changes for direct callers

- 2.x treated every `REVIEW_GATE_CODEX_BACKUP` value other than `enabled` as
  disabled. 3.0 exits 1 for any set value except `enabled` or `disabled`, including
  empty. Use `disabled` to opt out; leaving it unset enables backup.
- Immediately before launching codex, stderr reports
  `review-gate: brief N codex egress head=<sha> pushed=yes|no|unknown`.
- After an agy failure eligible for handover, codex backup now runs by default for
  public repos. Opt out with `REVIEW_GATE_CODEX_BACKUP=disabled`, or use
  `--visibility private` without `--codex-approved`.
- Every default run now looks up visibility with `gh repo view` before agy starts,
  bounded at 30 seconds. A failed lookup only withholds codex.
- The smoke-probe bound defaults to 35 seconds. On slow machines, raise
  `DISPATCH_PROBE_TIMEOUT_SECS`.
- `dispatch-worker --review` refuses `--timeout 0`, `--timeout none` and the
  unbounded path; its default bound moves from 14 to 15 minutes (`15m`).
- Worker exit 124 means one bounded attempt, no longer "after one retry".
  A thin codex review exits 8, not 0; worker evidence checks govern all runtimes.
- Codex reviews committed HEAD in a minimal clone and refuses a dirty-path brief.
  Commit the reviewed change first. Reserve `--allow-dirty` for paths outside it.
- Every agy/codex review pays a shell-tool smoke probe unless an identical probe
  result is cached; Claude reviews are not probed. The gate shares a per-run cache.
- For `--review`, the verdict is the last `DISPATCH_RESULT` line on stderr, together
  with the exit. Stdout never carries a trusted result footer; it carries the review
  body, buffered until classification, with truncation framing on nonzero exits.
- `cross-model` exits 0/16/17 for aggregate ran/not-run/error, instead of the worst
  worker rc. Usage/setup failures still exit 1/2 without outcome lines. Flag value
  errors exit 1. Error-class worker exit 3 is `not-run`, with no handover;
  it is not aggregate `error` merely because its worker kind is `error`.
- `--runtime` reorders rather than pins: `--runtime codex` may run agy when codex
  is withheld or eligible for handover. The gate owns handover, not the caller.
- Per-brief and aggregate `CROSS_MODEL_RESULT` lines, the `--log` outcome block and
  the atomic per-checkout outcome file replace worker-rc inference.
- `brief` writes full SHA ranges and treats an empty endpoint as HEAD.
- Review bodies retain the `===== review: brief N (<path>) rc=<n> =====` header.
  The gate's 400-byte backstop is removed: worker byte/evidence checks decide.
  The former stop-on-10 behaviour is replaced by explicit `error/skipped-after-drift`
  outcomes for remaining briefs, with persistence and aggregate exit 17.

## `review-gate`

```
review-gate brief       --persona <peer-X-reviewer> --mode <design|build|requirements> --for <claude|cross-model>
                        (--range <A..B> | --spec <path>...) [--source <path>]... [--what <text>]
                        [--repo-root <dir>] [--closing-template <path>]
review-gate cross-model [--runtime <agy|codex>] [--timeout <dur>] [--workdir <dir>] [--log <path>]
                        [--pr-target <owner/name>] [--visibility <auto|private|unknown>]
                        [--codex-approved] [--probe-cache <file>] [--expect-head <sha>] --brief <path>...
review-gate pr-body     [--outcome <file>]
review-gate pr-check    --repo <owner/name> --pr <n>
review-gate log-new     --topic <slug> [--mode <design|build|requirements>] [--persona <name>]...
                        [--project <slug>] [--design-round <label|none>] [--stdout] [--force]
```

The mechanical half of the [peer-review gate](peer-review-gate.md). Built by
`ensure-review-gate.sh`; not installed on `PATH` by the doctor.

**`brief`** assembles one review brief. It emits **paths** — the `--range` or `--spec` under review,
the `--source` contracts to read — plus a `repo root:` line they resolve against, and tells the
reviewer to open them. That is the point: a brief built from pasted excerpts cannot contain what the
truncation removed, so it yields a consistency check on the brief rather than a review of the code.
Pass `--repo-root` when the review targets a worktree other than your cwd — `agy` does not load
worktrees, so a bare relative path can silently resolve against the wrong tree.

Because the brief is a promise that its targets are real, it **fails closed on a target it cannot
resolve**: every `--spec` and `--source` must exist (tried against `--repo-root`, then your cwd),
and when the root is a git repo both `--range` endpoints must resolve there.
Empty endpoints (`A..`, `..B`, `A...`) mean `HEAD`; a bare revision fails with
`range must be A..B or A...B`. The brief pins each endpoint to a full commit SHA, preserving `..` or `...`, so ref-less review
clones can resolve the range. A brief naming a moved spec or a
stale range otherwise renders byte-identically to a correct one, and the only thing left to catch it
is the reviewer's own self-report. The probe is skipped when the root is not a git repo, so a brief
authored outside one is never failed for a check that could not run. `--mode design`
requires `--spec` and forbids `--range`; `--mode build` is the reverse; `--mode requirements`
behaves like `design` (requires `--spec`). `--for cross-model` prepends
the full persona body (another runtime cannot auto-load it); `--for claude` omits it. Both append
`templates/review-brief-closing.md`, which carries the "return exactly this structure" instruction
and the file:line requirement — one source for both routes. Requirements mode also
reads `review-brief-requirements-addendum.md` beside the resolved closing template;
a missing addendum refuses assembly.


**`cross-model`** runs each `--brief` through `dispatch-worker --runtime <agy|codex> --review`,
serialized, at most once per runtime. `REVIEW_GATE_RUNTIME_ORDER` is a comma list (default
`agy,codex`) of distinct `agy` / `codex` entries; invalid lists exit 1 before any brief runs.
An explicit `--runtime` moves that runtime to the front; the flag default does not override
the environment order. The default `--timeout` is
`15m`. The worker is resolved relative to the symlink-resolved gate executable:
`<plugin>/.bin/review-gate` uses `<plugin>/bin/dispatch-worker`, never `PATH`.
Pass `--workdir <dir>` to override every brief's checkout; otherwise each brief's `repo root:`
is used, falling back to the current directory.

Each worker attempt has an end-to-end deadline: `DISPATCH_PROBE_TIMEOUT_SECS`
(default 35 seconds) + `--timeout` (default 15m) + `KILL_AFTER` (default 30s) +
`REVIEW_GATE_SETUP_HEADROOM_SECS` (default 1000 seconds). The seconds knobs require
positive integers; review and kill bounds accept positive integer or decimal durations
with optional `s`, `m`, `h`, or `d` suffix. Invalid or explicitly empty values exit 1 before any brief runs.
The worker starts in its own process group. On deadline the gate sends group SIGTERM,
bounds pipe draining by kill grace + 10 seconds, then sends group SIGKILL. This produces
`hung` / `gate-deadline`, outcome `not-run`, and allows handover under the usual codex
gate. Partial stdout retains the `review` header; the worker marks truncated bodies.
The deadline summary distinguishes the gate deadline from a worker bound (exit 124).
Stderr reports `review-gate: gate deadline <seconds>s reached for brief <n> on <runtime>;
sent TERM then KILL to the worker group`.
Deadline-killed attempts discard commit/state metadata; subsequent briefs skip that runtime
with `skipped:runtime-wedged:0:0:<model>` and a stderr diagnostic. A worker that exits
before a pipe-holding descendant drains keeps its trusted result; the group is killed and
stderr reports `worker exited but descendants held its output; group killed`.
SIGINT, SIGTERM and SIGHUP follow the same group cleanup path, record
`interrupted/signal`, skip remaining work, persist results and remove private temporary files.

`--log <path>` appends one fenced `text` block headed by
`<!-- review-gate cross-model outcome -->`, containing exactly the final validated
`CROSS_MODEL_RESULT` lines, with no review prose or raw stderr. The log must already
exist as a regular, non-symlink file inside a git work tree; invalid paths exit 2 before
any brief runs. The append uses `O_APPEND`, starts on its own line, and checks close errors.
The log append precedes the final aggregate and the single outcome-file write; append or close
failure makes the stdout and persisted aggregate `error` (exit 17).

After all briefs, the gate atomically replaces
`${XDG_STATE_HOME:-$HOME/.local/state}/agent-dispatch/review-gate/<repo-slug>/<checkout-key>/outcome`
and reports `review-gate: outcome file <path>` on stderr. The slug is the first brief's
resolved push remote `owner__name`, lowercased with characters outside `[a-z0-9._-]`
replaced by `-`; otherwise it is `local-` plus the first 12 SHA-256 hex characters of
the symlink-resolved checkout root. The checkout key is the first 12 SHA-256 hex characters of the symlink-resolved checkout
root, `-`, and the current branch sanitised to `[a-z0-9._-]` (`detached` without a branch).
Relative `XDG_STATE_HOME` is ignored. Missing directories are created 0700; existing shared
parents retain their modes. The file is 0600; symlinks at any state-directory component or
the target are refused. After validation, the previous record is removed before workers run.
All briefs must resolve to one checkout; mixed checkouts are a validation error (exit 1). The key=value record contains
`aggregate`, UTC RFC 3339 `written_at`, `checkout`, `branch`, `head`, `briefs`,
and `brief.<i>.path`, `.outcome`, `.runtime`,
`.reason`, `.commit`, `.range`, `.attempts` for each 1-based brief. Values match the
validated stdout fields. A write failure reports `no-outcome` on stderr, changes the
aggregate to `error` and exits 17, while still printing all outcome lines last on stdout.

Before **any** brief runs, the gate snapshots brief bytes to private 0600 files, scans those
snapshots and passes the same snapshot to every attempt. It resolves each checkout's HEAD.
All preflight Git calls have a 10s context bound and bounded pipe draining; failures fail closed. Its push
remote is `branch.<current>.pushRemote`, then `remote.pushDefault`, then
`branch.<current>.remote`, then `origin`. GitHub HTTPS, `git@github.com:owner/name.git`
and `ssh://git@github.com/owner/name.git` URLs resolve to `owner/name`; other URLs are unknown.
`--pr-target owner/name` requires a case-insensitive match and can only narrow visibility.
The gate looks up each distinct repo once using
`gh repo view github.com/owner/name --json visibility --jq .visibility`, with a 30s context
timeout, kill on expiry, null stdin and `GH_REPO`, `GH_HOST`, `GH_ENTERPRISE_TOKEN` removed.
Owners and names starting with `-` or `.` are refused. Lookup runs on every default run,
before agy starts: codex occurs in the default order and its backup is enabled by default.
With an explicit order, lookup runs only if codex is first or its backup is enabled
(unset or `enabled`). An explicit visibility cap skips lookup. Diagnostics identify `lookup`, `lookup-failed`, `pr-target-mismatch`, `capped`
or `no-remote` (`not-needed` when codex cannot run), and are printed before any codex attempt.
Only exactly `PUBLIC` after trimming is public; `PRIVATE` is private; `INTERNAL`, errors,
timeouts and all other answers are unknown. `--visibility auto|private|unknown` defaults to
`auto`; the other values cap the answer and cannot assert public visibility. Before any worker
call, stderr reports `review-gate: brief N visibility=public|private|unknown repo=owner/name|none why=<cause>`.
Immediately before each codex attempt (first or backup), stderr also reports
`review-gate: brief N codex egress head=<sha> pushed=yes|no|unknown`.
The head is the short SHA, or `unknown` when lookup returns empty. The notice is
printed only after the worker path resolves.
The pushed state comes from `git merge-base --is-ancestor HEAD @{push}`: exit 0 means yes,
exit 1 means no, and any other result (including no push ref) means unknown.
This notice is informational and changes no decision.

Codex, whether first or backup, requires public visibility or `--codex-approved` (operator
approval for this run), and a cleared brief scan. Private without approval is withheld as
`codex-not-approved`; unknown without approval is `visibility-unknown`. Approval does not
bypass the scan. If first-choice codex is withheld, the next runtime may run without a codex
attempt. Codex backup is enabled when `REVIEW_GATE_CODEX_BACKUP` is unset or `enabled`;
`disabled` disables it; empty or any other value exits 1 before a worker runs. Withholding precedence is
`codex-backup-disabled`, then `codex-not-approved` / `visibility-unknown`, then
`brief-cites-outside`. A withheld backup yields `not-run` with that reason and retains the
first attempt and the last runtime that actually ran (`none` when no runtime ran); a backup that runs supplies the final outcome, runtime, reason and commit.

Handover rows (only to the second runtime, never a retry):

| First runtime | Worker exits eligible for handover |
|---|---|
| agy | 14, 7, 9, 3 only with trusted `runtime-missing`, 8, 124, 15, 1, and unlisted exits |
| codex | 14, 3 only with trusted `runtime-missing`, 5, 6, 8, 124, 15, 1, and unlisted exits |

A worker refusal with exit 2 `brief-names-live` or `brief-check-failed` records `not-run`
with that distinct reason: codex never reached its probe or review launch. Other exit 2 reasons remain errors.
Never hand over on 0, 2, 10, error-class 3, 130 or 143. The worker's trusted result remains
authoritative for these exits; a missing worker is an error rather than a handover.

The gate's brief path scan guards against accidentally naming the live checkout or home
secrets in a brief. It is not a security boundary: the text checks do not restrict
reads. Known limits: `\u002f`, Unicode slash look-alikes, HTML entities, double-percent-encoding, zero-width characters and plain prose descriptions of a location are not caught.
The scan exempts the preamble only when its Never-touch clause opens the brief
(with only blank lines before it), through the first blank line, and every line
matches an installed clause. Each decoded dirty-slot entry must match current
Git porcelain status and pass the plain-path allowlist and literal top-level
symlink checks described above, with rename parts kept separate;
`none` names no path and clears even on a dirty tree. A mismatched dirty slot,
a status failure, or an unmatched preamble refuses the brief with a note;
re-assemble with the installed plugin. Older, shorter clause blocks are accepted. Only the first `repo root:`
line with a single path token resolving to the scan checkout's Git top-level is
exempt. Both checks exempt only a tail byte-identical
to the resolved closing template or that template followed by the requirements-mode
addendum, allowing one trailing newline. Earlier markers and appended text are
scanned. The Go gate reports mismatched preamble and closing regions on stderr.
The scan exempts the exact installed persona
body only when followed by the standard separator and its matching review header
(after any dispatch preamble and blank lines). Changed bodies and text from the header
onward receive the full scan. Slash-only tokens and bare, unanchored names of non-ignored
untracked directories inside the repo are treated as prose only when their raw whitespace
field contains no backtick, `](` or `[[` and is outside a backtick span on that line.
Local `file:` URLs, including single-slash `file:/etc/passwd`, refuse after trimming
quotes, brackets, parentheses, angle brackets and `**` / `__` emphasis.
Explicit citations never receive these exemptions.
For a plain slash-free word, an exact root entry wins; otherwise a case-folded entry
supplies its on-disk name. The resulting path resolves symlinks before the tracked
and ignore checks, both relative to the real Git root. Thus `license` can cite
tracked `LICENSE` when no exact `license` exists, and ignored `secrets/` withholds
codex even when spelled `Secrets`, under either `core.ignorecase` setting.
A bare untracked directory qualifies as prose only when the ignore check exits 1.
Explicit citations, including words inside single- or double-backtick spans, never
receive that directory exemption; the opening backtick-run length determines the close.
Tokens include Markdown link targets `](…)`, wiki targets `[[…]]`, whitespace fields
and the part after the first `=`. Every field is searched for path candidates beginning
with `/`, `~`, `$HOME` or `${HOME` at its start or after a character other than
`[A-Za-z0-9._~$-/]`. Candidates include local URL paths: the case-insensitive `file`
scheme, or any scheme with empty, `localhost` or `file` authority. Remote URL matches end at whitespace or comma, semicolon, parentheses, square
brackets, angle brackets, quotes or backticks, so a glued local path is scanned separately. Trailing ASCII and Unicode closing punctuation is trimmed.
Within path candidates, `//`, `/./` and `/../` refuse; plain slash-only `/` and `//`
remain prose. A final path element exactly `.` or `..` refuses after stripping
non-dot trailing punctuation and a `:line` / `:line-line` suffix; three or more dots, such as `go test ./...`, are prose.
The scanner also strips `:line` / `:line-line` suffixes.
Anchored tokens start with `/`, `~`, `$HOME` or `${HOME`; `~` followed by a digit
(such as `~35`) is prose. Anchored glob characters, `~user`, and HOME default-value
forms refuse. HOME expansion uses both logical and symlink-resolved HOME paths,
with trailing slashes removed.
A field-start candidate is judged after trimming backticks, quotes, brackets and
closing `**` / `__`; sentence punctuation after emphasis is removed first.
Trailing sentence punctuation is stripped before `:line` suffixes, and `**` / `__`
emphasis with following punctuation is removed before judging terminal `/..` or `/.`.
Field-start and embedded candidates both use the longest existing ancestor:
after HOME expansion and delimiter removal, walk upward until `os.Lstat` succeeds,
then resolve symlinks. Root membership compares directory identities with
`os.SameFile` up the parent chain, including case variants and filesystem aliases.
Explicit field-start `file://` citations keep the field-start rules.
Embedded candidates outside the root refuse when their longest existing ancestor is
neither `/`, a system path nor a strict ancestor of logical or physical HOME.
Thus embedded home-secret paths and existing outside directories refuse, while
shebangs, regex prose, system-temp paths and Windows-style paths whose ancestor
is a strict HOME ancestor remain prose.
For an ancestor inside the repo, the expanded candidate as written must equal or
start with `<root spelling>/`: the absolute declared `repo root:`, Git toplevel derived from the workdir (including a subdirectory), or
physical Git toplevel, each stripped of trailing slashes. Empty spellings are excluded;
identity alone does not authorize another spelling, even for a nonexistent suffix.
With a literal spelling, the full candidate receives the in-root tracked and
ignored checks. This rule also applies to field-start candidates, so an alias
with a missing child refuses. Outside-root field-start paths still refuse except
for the system exemptions below. A `.git` element refuses case-insensitively,
including relative paths and the bare word. Glob, `~user`, `//`, `/./` and `/../`
refusals apply to embedded candidates whose ancestor is inside the root.
Only `/dev/`, `/tmp/` (including resolved `/private/tmp/`), `/proc/` and absolute
cleaned `$TMPDIR` other than `/` are system exemptions, comparing resolved forms.
Root identity is checked before those exemptions, so a case variant of a root
under a temporary directory cannot be exempted. HOME and its resolved form, and
the root directory entries, are read once per scan.
Relative scan paths resolve against the workdir; nonexistent relative paths are ignored. Existing
relative paths outside the root or absent from the reviewed commit withhold codex as
`brief-cites-outside`. Root identity, rewrite spellings and the tracked check use Git's top-level checkout,
including when the workdir is a subdirectory.

Every worker receives the same `--probe-cache` file, so each runtime probes once per run.
By default it is mode 0600 in a private temporary directory removed on exit.
`--probe-cache <file>` overrides this cache; the caller owns the supplied file's lifecycle.

Reviews retain the `===== review: brief N =====` framing and a run summary with each worker's
rc and body byte count. The last stdout lines are one result per brief in input order, then an
aggregate result:

```text
CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=<sha|none> range=<a..b|none> attempts=ok:review:elapsed_s:bytes:default
CROSS_MODEL_RESULT aggregate=ran
```

Attempts are comma-separated in runtime order, or `none` if no worker ran.
Each attempt records trusted kind, reason, whole elapsed seconds, stdout body bytes and model
(`--model` for the first runtime only; backups use and record `default`); commas, colons and whitespace within fields become `-`. Commit metadata
is accepted only as a 40-hex `DISPATCH_REVIEW_COMMIT` value; range comes from the brief's
`- range:` line (design mode uses `none`). Worker stdout and forwarded stderr lines starting with
`CROSS_MODEL_RESULT` after optional whitespace receive a `| ` prefix to prevent forged outcomes.

The exit number determines kind; only the last `DISPATCH_RESULT kind=... reason=...` stderr line
can supply a reason, and only when its kind matches the exit and its reason is in that exit's
allowed set and matches `[a-z0-9-]+`. Otherwise the reason is `no-result`. Exit 3 is unavailable
only for valid `unavailable/runtime-missing`, otherwise kind `error` with outcome `not-run` and no handover. Exit 124 records
`hung/bound` only for a valid result; a missing or invalid line records `hung/no-result`. Exit 0 is `ran` only with valid `ok/review`.
Exits 2 and 10 yield outcome `error`, except exit 2 `brief-names-live` and
`brief-check-failed` yield `not-run`; all remaining worker exits yield `not-run`.
A missing, non-executable or unstartable sibling yields `error/worker-missing`, rc `-1`,
meaning `worker could not be started`, plus a `review-gate: worker missing: <path>: <err>`
stderr diagnostic. After exit 10, remaining briefs record `error/skipped-after-drift`
with `attempts=none` and are not dispatched.

Aggregate precedence is `error`, then `not-run`, then `ran`. Gate exits are **0** (`ran`),
**16** (`not-run`) and **17** (`error`). Usage/setup exits 1 and 2 emit no outcome lines.
Review body evidence checks belong to
`dispatch-worker`; the gate trusts its exit and validated result rather than reclassifying bodies.

`log-new --design-round <label|none>` records the design review round in the log header; `none` records a deviation for a measurement-shaped change.

**`log-new`** scaffolds `docs/agent-reviews/YYYY-MM-DD-<topic>-peer-reviews.md` in the repo you are
in: a header stamped with the resolved persona version, a section per `--persona`, and the empty
verify-the-reviewer disposition table. It refuses to run outside a git repo, writes repo-root-
relative only, and refuses to overwrite an existing dated log without `--force` — prefer a new
`--topic` for a genuinely separate pass. `--topic` must be a single path segment matching
`[A-Za-z0-9._-]+`: the output path is built from it, and this command is driven by agents on slugs
derived from branch names and issue titles, so an unconstrained topic would be an arbitrary file
write. `--project` likewise may not contain a newline, since it is written into YAML frontmatter. It only scaffolds; it never sees findings, so redacting
personal data out of what you paste in is the author's job, not the CLI's. If the target repo is an
Obsidian vault (a `.obsidian/` directory at its root) the scaffold grows a YAML frontmatter block so
it passes a vault's note validation; `--project` adds a project key to it. Inert in any other repo.

Persona bodies are resolved from the installed `peer-reviewer-agents` plugin, in this order:
`REVIEW_GATE_PERSONA_DIR` if set, then relative to `CLAUDE_PLUGIN_ROOT` (which covers the
personas living in a different marketplace than this plugin), then the newest version in
`~/.claude/plugins/cache/<marketplace>/<plugin>/`, then a `~/Projects/<plugin>/agents` checkout as a
last resort. The resolved version is stamped into every brief and log header — `persona-version:
cache/1.0.0` — so a skew between the same-model and different-model routes is visible in the record.
The persona *set* is read by glob, never from a hardcoded list, so a lens added to the plugin is
available without rebuilding this CLI.

| Variable | Effect |
|---|---|
| `REVIEW_GATE_PERSONA_DIR` | an `agents/` directory to use verbatim; highest priority |
| `REVIEW_GATE_PERSONA_MARKETPLACE` | marketplace owning the personas (default `agentic-plugins`) |
| `REVIEW_GATE_PERSONA_PLUGIN` | plugin owning the personas (default `peer-reviewer-agents`) |

Exit codes: `0` ok, `1` a validation failure (unknown persona, wrong flags for the mode, an
unresolvable `--spec`/`--source`/`--range`, a `--topic` that is not a bare slug, an existing log
without `--force`), `2` an I/O or system error, `3` for `log-new` when the log was written but the
persona provenance is `UNRESOLVED`. `cross-model` uses the aggregate exits 0/16/17 described
above; its worker exit numbers remain visible in the run summary.

**`cross-model --expect-head <sha>`** accepts a full or abbreviated hexadecimal
commit name. It invalidates the previous outcome first, then requires every brief's
checkout HEAD to equal the resolved commit before launching a worker. Invalid names or
a preflight mismatch exit 1. A worker reporting a different commit records
`error/head-moved`, holds the PR, prevents runtime handover, and skips later briefs as
`error/skipped-after-head-moved`. Without the flag, the existing behavior is unchanged.

**`pr-body`** renders only validated outcome fields for the current checkout and branch.
The default address is the same `outcomePath` state file written by `cross-model`.
`--outcome <file>` selects an explicit file; checkout/branch mismatches, unknown keys,
duplicate keys, malformed lines or invalid values exit 1. Review prose and stderr are
never copied. Output is:

```text
<!-- cross-model-outcome -->
**Different-model review:** RAN (different model, agy)
- brief 1: RAN (different model, agy) on `<12-hex commit>` — 1 commit beyond it
```

A non-ancestor reviewed commit sets the headline to
`STALE — reviewed commit is not an ancestor of HEAD`; `pr-check` prints `stale=yes`.
Multiple successful runtimes are all named, for example `RAN (different model, agy, codex)`.
Record-level log append/close errors carry `aggregate_reason` and render
`ERROR — <aggregate_reason> (holds the PR)`, even when every brief ran.
`pr-body --help` and `pr-check --help` print usage with exit 0; stray arguments exit 1.

Verdicts are `RAN (different model, <runtime>)`, `NOT RUN — <reason>`, or
`ERROR — <reason> (holds the PR)`. Every brief reports the reviewed commit and the
number of commits the PR head carries beyond it (`git rev-list --count <commit>..HEAD`).
A `none` commit prints `no reviewed commit`; a commit outside HEAD's ancestry prints
`reviewed commit is not an ancestor of HEAD`. A missing default file renders the block
with `NOT RUN — no-outcome` and exits 16: a required trigger without a recorded outcome
has not run. Exits: 0 rendered (including ERROR or NOT RUN), 1 validation, 2 I/O,
16 missing default outcome. An ERROR verdict holds the PR even though rendering exits 0.

**`pr-check`** confirms the published PR body carries the outcome block. It validates
`--repo` as GitHub owner/name (neither component may start with `-` or `.`) and `--pr`
as a positive integer (exit 1 on invalid input). It runs
`gh pr view <n> --repo github.com/<owner>/<name> --json body -q .body`, bounded to 30s,
with stdin from /dev/null and `GH_REPO`, `GH_HOST`, `GH_ENTERPRISE_TOKEN` removed.
An exact marker line followed immediately by a parsable verdict prints
`PR_OUTCOME_CHECK result=present verdict=<ran|not-run|error|stale> runtime=<agy|codex|agy,codex|codex,agy|none> reason=<token> stale=<yes|no>`
and exits 0. Absent or malformed blocks print `PR_OUTCOME_CHECK result=no-outcome`
and exit 16. A failure or timeout prints `PR_OUTCOME_CHECK result=error reason=gh-failed`
or `reason=gh-timeout`, exit 17. This checks presence and shape, **not authenticity**:
a PR author can paste a block. A present NOT RUN or ERROR block remains that verdict.

Before reporting a public PR done, run `pr-check`; exit 16 means
`NOT RUN (no-outcome)` and the PR is not done. Keep the public review log local
and git-ignored, and carry the outcome into the PR with `pr-body`.

For an uncommitted BUILD change, keep the task path list and generated brief outside
the checkout. Populate the list with only the task's declared paths before running:

```sh
set -eu
plugin_root=${CLAUDE_PLUGIN_ROOT:?set to the agent-dispatch plugin directory}
"$plugin_root/bin/ensure-review-gate.sh"
review_gate=$plugin_root/.bin/review-gate
brief=$(mktemp "${TMPDIR:-/tmp}/review-build-brief.XXXXXX")
BUILD_RESULT=$("$plugin_root/bin/review-build-commit.sh" --paths-file "$TASK_PATHS_FILE" \
  --message 'feat: describe the change' --preexisting-file "$PREEXISTING_PATHS_FILE") \
  || { rc=$?; printf '%s\n' "$BUILD_RESULT" >&2; exit "$rc"; }
review_head=$(printf '%s\n' "$BUILD_RESULT" | sed -n 's/^REVIEW_HEAD=//p')
review_range=$(printf '%s\n' "$BUILD_RESULT" | sed -n 's/^REVIEW_RANGE=//p')
"$review_gate" brief --persona peer-code-reviewer --mode build --for cross-model \
  --range "$review_range" --repo-root "$PWD" > "$brief"
# Scaffold or reuse the log before launch; set REVIEW_LOG to its emitted path.
# Assemble the dispatch preamble using the skill's guarded snippet before launch.
review_rc=0
"$review_gate" cross-model --brief "$brief" --workdir "$PWD" --expect-head "$review_head" \
  --log "$REVIEW_LOG" || review_rc=$?
case "$review_rc" in 0|16) ;; *) exit "$review_rc" ;; esac
# Add any verified fix commits, then render the final count beyond the review.
pr_body=$(mktemp "${TMPDIR:-/tmp}/review-pr-body.XXXXXX")
body_rc=0
"$review_gate" pr-body > "$pr_body" || body_rc=$?
case "$body_rc" in 0|16) ;; *) exit "$body_rc" ;; esac
# Use this file as --body-file when creating or updating the PR.
# After publication, confirm the block is actually present:
"$review_gate" pr-check --repo "$PR_REPO" --pr "$PR_NUMBER"
```

The external runtime still needs to be available and authenticated. Keep any additional
PR narrative in the body file alongside the generated block. Resolve an ERROR verdict
before publishing; re-render after fix commits so the count reflects the PR head.

## `drive-cold-session.sh`

```
drive-cold-session.sh [--model M] [--approve] [--timeout S] <claude|codex|agy> <workdir> <prompt-file> [session-name]
```

Creates a **detached tmux session** running the agent in `<workdir>`, waits for boot to settle,
pastes the prompt as one bracketed-paste block, submits it with a single Enter, polls until the
screen stops changing, prints the transcript, and **leaves a live session running** for you to
inspect or continue. Dead sessions are removed after their last screen is printed. `--approve` auto-approves tool calls so an unattended run doesn't stall on a
permission prompt (claude/agy: `--dangerously-skip-permissions`; codex:
`--dangerously-bypass-approvals-and-sandbox`) and best-effort accepts agy's folder-trust prompt.
Env: `DCS_BOOT_MAX` (60), `DCS_SETTLE_MAX` (240), `DCS_STABLE` (3), `DCS_INTERVAL` (2),
`DCS_COLS` (200), `DCS_ROWS` (200), `DCS_KILL=1` to kill the session after printing,
`DCS_DEBUG=1` to print the alternate-screen state after boot. The agent pane history limit is at least 50000 lines, preserving larger local or inherited limits;
codex launches with `--no-alt-screen` and Claude Code with `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1`.
Codex daemon-settings, update-choice, model-offer, and folder-trust screens, plus Claude folder-trust and bypass-permissions screens, stop before the prompt is pasted; the session stays up
for a human to answer unless `DCS_KILL=1`.
agy has a user-selectable altscreen display mode; the driver cannot switch it, so agy must be in inline mode or runs end with exit 6.

Exit codes: `0` complete transcript; `1` unexpected error; `2` usage or missing prerequisite;
`3` did not settle (stdout holds the transcript so far); `4` boot interstitial needs a human;
`5` agent exited (stdout holds the full transcript if it exited after replying);
`6` alternate-screen mode prevents transcript completeness verification. Only `0` confirms completeness.

```bash
# headless, over tmux — leaves the session running for you to inspect
drive-cold-session.sh --approve --timeout 300 claude ~/code/myrepo /tmp/prompt.txt my-task
```

## `drive-cmux-session.sh`

```
drive-cmux-session.sh <claude|codex|agy> <workdir> <prompt-file> [workspace-name]
```

The cmux sibling. **It creates a new cmux workspace** running the agent (it does not attach to an
already-running one), drives it with the same paste/confirm/settle discipline, surfaces progress
through `cmux notify` / `set-status` / `set-progress`, prints the scrollback transcript, and
leaves the workspace open (`DCS_CLOSE=1` closes it). Name the workspace after its task — that name
is the handle you reopen it by.

It must be run from **inside** the live cmux instance: cmux grants socket trust only to processes
running within it, and `Failed to write to socket (Broken pipe)` means you are outside it. Long
prompts (>1000 bytes or >8 lines) are delivered as a short file-pointer instead of a paste,
because cmux's paste buffer has been observed to silently truncate the middle of a large paste.
Env: `DCS_BOOT_MAX`, `DCS_SETTLE_MAX`, `DCS_STABLE`, `DCS_INTERVAL`, `DCS_CLOSE`. Exit `2` on
usage or a missing prerequisite.

```bash
# visible, over cmux — creates a workspace a human can watch and take over
drive-cmux-session.sh claude ~/code/myrepo /tmp/prompt.txt my-task
```

Use the drive scripts when you need a *real, persistent, context-loaded* session — validating what
a cold session auto-loads, watching an agent work, steering something interactive. For batch code
you will review from a diff, use the dispatch commands instead.

## `review-log-status`

```bash
review-log-status [--archive] <path>
```

Checks a review log from any current directory, resolving its Git work tree from the path's
directory. Prints `committed` (exit 0) only when the path exists in HEAD and its index and working
tree match HEAD; this is the state that permits a shipped claim or repo link. `staged` (exit 6)
means the path is in the index but new or changed: commit it, then re-run. `untracked` (exit 3)
means run `git add` and re-run, unless deliberately keeping a draft uncommitted; say so in the
report. `ignored` (exit 4) names the matching ignore rule on stderr and gives local-only guidance.
`missing` exits 5, including when the parent directory is absent. Bad usage, a path outside a Git
work tree, or a Git error exits 2. A clean `git status` is not evidence that an ignored log was
included.

`--archive` must precede the path and only acts on `ignored` logs. It reads
`PEER_REVIEW_LOG_ARCHIVE`; if that variable is unset or does not name an existing directory, the
log stays local-only. An archive directory inside the log's repository is refused. Otherwise the
command prints `archived <dest-path>` on a second stdout line and still exits 4. The copy is
written without overwriting, using a short content hash before the original extension. Repeating
an archive of identical content reuses its path. Requirements-mode logs append rounds; archiving
after a new round creates a new hashed snapshot. File modification time identifies the newest
snapshot. For any ignored log, include the gate's rounds, reviewers, and disposition counts in
the PR body, whether archived or local-only.

## `agent-dispatch-doctor`

```
agent-dispatch-doctor              # verify
agent-dispatch-doctor --install    # symlink entrypoints into ~/.local/bin
agent-dispatch-doctor --help
agent-dispatch-doctor --live       # attended runtime smoke checks
```

`--install` symlinks every entrypoint into `~/.local/bin`. It is idempotent. It refuses to
overwrite a real file, and it refuses to re-point a same-named symlink unless that symlink already
points into an agent-dispatch checkout — so it cannot silently hijack another tool's command.
`--live` runs five bounded runtime checks using `agy`, `codex`, and `claude` from
PATH: agy output in a clone, its auth response
(using the failure vocabulary in `agy-auth-probe.sh`), codex read-only refusal,
codex workspace-write inside/outside boundaries, and claude plan-mode refusal.
This mode makes real agent calls and is attended. Each call has a 20-second
budget and a one-second kill grace. Fixtures are disposable clones under
`$HOME/.cache/agent-dispatch-live`, physically outside TMPDIR; only the deliberate
agy observation runs in a linked git worktree under TMPDIR with a prompt requiring
shell command execution. It reports `INFO agy-tmpdir: output present` or
`INFO agy-tmpdir: no output (denial trap active)`, plus the return code. A timeout
or non-zero return code reports `INFO agy-tmpdir: inconclusive`. INFO never affects
status and is not counted as a check. The linked worktree is removed on exit.
A HOME cache inside TMPDIR is refused.
Each result is `PASS`, `FAIL`, or `NOT RUN`; missing agents are `NOT RUN`.
Live mode exits `0` only when all five pass, otherwise `1`. Only a fully green
run atomically updates `${XDG_STATE_HOME:-$HOME/.local/state}/agent-dispatch/last-live.json`;
a failed or incomplete run preserves the previous success. Agent output stays
in disposable fixtures and is removed after the run.

`--print-entrypoints` lists the installed command names.

Verify checks Perl with `MIME::Base64` and `Digest::SHA` and prints a per-check report:

```
agent-dispatch-doctor: verify

PASS    1. all 13 entrypoints on PATH + executable
PASS    2. lib/ is not on PATH (…/agent-dispatch/bin/../lib)
PASS    3. codex on PATH (/usr/local/bin/codex)
PASS    4. agy on PATH (/usr/local/bin/agy)
PASS    5. agy models: OK
PASS    5. coding default model present: <coding pin>
PASS    5. review default model present: <review pin>
PASS    6. shellcheck clean (entrypoints, severity>=warning)
NOTE    7. not evaluated: no plugin record

Summary: 0 fail, 0 warn, 1 not evaluated
```

Check 7 compares each linked PATH source tree's manifest version with the enabled
Claude Code installation in `plugins/installed_plugins.json` under
`CLAUDE_CONFIG_DIR` (default `~/.claude`). Project/local records override user
records for the deepest matching project; local wins over project at the same folder.
Settings precedence is project local,
project shared, then user; the first setting for a key decides whether it is enabled.
A non-release record version falls back to the installed manifest.

| Check 7 result | Report |
|---|---|
| Versions match | PASS; versions compared, not code |
| Versions differ, or required paths/manifests are broken | FAIL with a repair command |
| Broken record or settings JSON | FAIL |
| No record, unlisted or disabled plugin | NOTE, not evaluated |
| Missing jq or enabled keys with different versions | WARN, not evaluated |
| Matching versions with different bin files (excluding tests) | PASS plus a code-difference NOTE |

The verify summary counts comparisons that could not run as `not evaluated`.
Exit 0 does not mean check 7 ran; read the `not evaluated` count.
NOTE changes neither failures nor warnings. Each distinct checkout behind its
upstream also gets a WARN with its commit count, using existing refs without fetching.
The install summary is unchanged.

Exit codes, in **both** verify and `--install` mode: `0` all pass, `1` any FAIL, `2` any WARN and no
FAIL. So an `--install` that skipped an entrypoint (a foreign symlink it refused to replace) exits
2, not 0 — an installer script must not read that as "done". If `~/.local/bin` is not on your
`PATH`, `--install` tells you and prints the line to add to your shell profile.

## run-stock-gate.sh

```text
bash bin/run-stock-gate.sh [--shard I/N]
```

Runs the full test gate or the selected shard and audits kept logs against `bin/lib/stock-skip-manifest.txt`.
Requires Bash 3 and stock tools with neither GNU timer on PATH. From the repository root:

```bash
stock_home="$(mktemp -d)"
env -i HOME="$stock_home" TMPDIR="$TMPDIR" PATH=/usr/bin:/bin \
  /bin/bash agent-dispatch/bin/run-stock-gate.sh
```

The gate prints the kept run directory and audits it even when tests fail. Exit 1
means an environment, test, or audit failure. `test-audit-test-skips.sh` exercises
the audit's kept-log fixtures and validates the manifest. Exit 2 reports invalid arguments.
A pass requires both runner and audit exit 0 in either mode.

`audit-test-skips.sh <rundir> <manifest>` audits executed suites from `ordered`
when present, otherwise `suites`; an empty executed list fails. With `discovered`,
manifest owners must name an executed or discovered suite for both `require` and `skip` rows.
Required lines for discovered owners outside this shard are skipped; executed
owners are checked normally. Older run directories without `ordered` and
`discovered` retain the full-run audit rules.

## run-tests.sh

```text
bash bin/run-tests.sh [--list] [-h|--help] [-j <jobs>] [--timeout <seconds>]
bash bin/run-tests.sh [--list] [-h|--help] [-j <jobs>] [--timeout <seconds>] --only <suite>[,<suite>...]
bash bin/run-tests.sh [--list] [-h|--help] [-j <jobs>] [--timeout <seconds>] --changed [<base>]
bash bin/run-tests.sh [--list] [-h|--help] [-j <jobs>] [--timeout <seconds>] --shard I/N
```

Run from the plugin directory, or use `bash agent-dispatch/bin/run-tests.sh` from the
repository root. The full gate discovers `bin/test-*.sh` and `test/*.sh`, sorts them,
and runs suites in parallel through `xargs -0 -P N`. Each suite receives stdin from
`/dev/null`; failures do not stop the remaining suites. Timing failures may receive
one serial retry after the batch.
After a full run, shellcheck checks executable non-test `bin/` entrypoints at
`--severity=warning` when installed. Zero discovered suites is a failure.

`-j` overrides `RUN_TESTS_JOBS`; `--timeout` overrides `RUN_TESTS_TIMEOUT`.
Jobs default to min(cores, 12), using `nproc` (honors CPU affinity/cpuset), then
`getconf _NPROCESSORS_ONLN`, then `sysctl -n hw.ncpu`, then 2.
On quota-limited containers set `RUN_TESTS_JOBS` explicitly, because core counts may not reflect a CPU quota.
The per-suite timeout defaults to 420 seconds, with a 900-second floor for
`bin/test-dispatch-worker-codex-clone.sh`; larger caller limits take precedence. It uses
`timeout -k 15` (or `gtimeout -k 15`) giving a 15-second kill grace. Jobs, timeout, and
retry budget settings, including environment values, must match `^[1-9][0-9]*$`;
invalid values exit 2. When neither timeout executable is available, the worker poll loop enforces
the same limit and 15-second kill grace:

```text
run-tests.sh: NOTICE: no timeout/gtimeout found; enforcing timeout in worker poll loop
```

After the batch, at most four qualifying suites in run order are retried once,
serially. Runner `.why` reasons `timeout` and `killed` qualify for every suite.
A line starting with `FAIL: scenario budget exceeded` qualifies for any suite whose basename matches `test-conformance-*.sh`;
`test/conformance/run.sh` emits this marker only when a scenario’s final attempt times out.
Ordinary failures, missing results, process leaks, and standalone `harness timeout:`
notices do not qualify. Each retry uses the smaller of the effective suite timeout
and remaining retry budget, and doubles `DISPATCH_CONFORMANCE_BUDGET_SCALE` (inherited default 1, capped at 99).
`RUN_TESTS_RETRY_BUDGET` defaults to 900 seconds and must be a positive decimal integer.
Admission requires at least 1 second remaining and the first attempt’s seconds, capped
at the effective suite timeout for `timeout` or `killed` results;
otherwise the runner prints `RETRY SKIPPED` with the admission requirement. Actual retry seconds reduce the budget.
When the budget cuts the retry below its effective timeout, the RETRY line includes
`capped at <N>s`. Total retry time is bounded by the budget plus one kill grace.

`test/conformance/run.sh` caps each scenario at max(2x listed budget, 60 s).
Doubling the scale adds no time for scenarios already at that cap; running alone
is the retry’s main relief.

`--only` accepts comma-separated bare basenames or exact plugin-relative suite paths.
Repeated `--only` values append to the selection. Repository-relative paths such as
`agent-dispatch/bin/test-x.sh` are also accepted. Unknown, empty, or ambiguous names
are selection errors; duplicates are removed. `-h` / `--help` prints usage and exits 0.
Usage errors print a `run-tests.sh: <reason>` and one-line usage to stderr before
creating a run directory.
`--only`, `--changed`, and `--shard` are mutually exclusive.

The four-suite retry bound and `RUN_TESTS_RETRY_BUDGET` apply per invocation;
each CI shard has its own limits to bound its wall time.
`--shard I/N` (also `--shard=I/N`) requires integers without signs or leading zeros,
with `2 <= N <= 9` and `1 <= I <= N`. Suites are assigned greedily in descending
recorded duration order (ties: ascending path), to the shard with the lowest total
(ties: lowest shard index). Execution within each shard stays in basename order.
`test/suite-durations.tsv` affects balance only; refresh it from CI's
`PASS <suite> (<N>s)` lines, preferring macOS measurements and using Linux for
missing suites. Map basenames to discovered paths and sort rows by path. Add a
row for every new suite. Missing measurements use the median of valid rows for discovered suites only (mean of the
two middle values for an even count), or 1 second for an empty/unreadable table,
and print `SHARD NOTE: <suite> has no recorded duration; using <N>s`.
Stale rows affect neither selection nor the median. Duplicate paths count once; the last valid row wins.
`--list` prints selected suite paths and exits 0 without running suites or
shellcheck; it can be combined with any selection mode. Stdout contains paths alone;
all diagnostics go to stderr, and no run directory is left behind. This is a selection preview, not a passing gate.
It prints `Shard I/N: <k> of <discovered> suites` and the notice
`SHARD RUN: one of N shards; all N together make the gate`. A shard is not the gate.
Only shard 1 runs entrypoint shellcheck; others print `shellcheck not run (shard I/N)`.
Success exits 0 with `SHARD PASS I/N: all <k> suites passed; shellcheck <state>`.
Failure exits 1 with `SHARD FAIL I/N: <f> of <k> suites failed`, appending
`; shellcheck failed` when applicable. Shards never print `GATE PASS` or `GATE FAIL`.

`--changed [<base>]` combines committed changes (`<base>...HEAD`), staged changes,
unstaged changes, and untracked files. Without a base it uses the merge base of
`HEAD` and the remote default branch (`refs/remotes/origin/HEAD`), so already-pushed
branch commits remain visible. Changed discovered suites select themselves. Other
files select suites mentioning their repository-relative path, plugin-relative path,
or basename. A deleted suite, another `bin/` or `tools/` change
(`FULL GATE: code change`), or a file whose basename is referenced by a non-test file under `bin/` forces the full gate. So do a file with
no matching suite, no changed files, an unavailable Git repository or base, or a
failed Git change listing. Each fallback prints `FULL GATE: <reason>` and restores
full-gate semantics. An explicit invalid base exits 2 with
`run-tests.sh: unknown base: <base>`; only default-base resolution failure falls back.

Iterate with `--changed`/`--only`; run the full gate before each review round and
before handing back; a partial run exits 4 and is never the gate. A
`coding-dispatch.sh` build command invoking a signature-bearing runner with a
whole `--only`, `--changed`, or `--shard` token in the same simple command is refused with
exit 2 before agent launch; use the full runner. Other runners get an advisory. Give
`mutation-verify.sh --test-cmd` a suite directly, never `run-tests.sh --only`.
Use **one tree, one runner**: do not overlap runners in the same checkout.

| Exit | Meaning |
|---|---|
| `0` | Full run or shard: all selected suites passed; shellcheck passed, is not installed, or is omitted for shards 2..N |
| `1` | Zero suites; any suite FAIL, TIMEOUT, KILLED, or missing/invalid result; or shellcheck failed |
| `2` | Usage or selection error |
| `4` | PARTIAL-PASS: every selected suite passed |
| `130` / `143` / `129` | Interrupted by INT / TERM / HUP |

The first output line is `Run dir: <path>`. The directory is created outside the
tree with `mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX"`. It holds per-suite logs,
exit codes (`<key>.rc`), and durations (`<key>.secs`); `<key>` is the plugin-relative
path with `/` replaced by `__`. Exit codes and durations are written atomically
through temporary files and `mv`. The directory is retained on failure and
interruption; passing full, partial, and shard runs remove it unless `RUN_TESTS_KEEP_LOGS=1`.
In every mode, `discovered` holds the full NUL-separated discovered suite list;
`ordered` holds exactly the executed selection in basename order. `suites` remains
the full discovery input used by changed-file selection.

Suite starts stream immediately; the summary prints one result per suite sorted by
name, using the bare suite basename and integer elapsed seconds:

```text
RUN  <suite>
RETRY <suite> (first: <reason>)
RETRY <suite> (first: <reason>, capped at <N>s)
RETRY SKIPPED <suite> (retry budget: <N>s left, needs <M>s)
First attempt log: <path>
FLAKY-UNDER-LOAD <suite> (first: <reason>, retry passed)
PASS <suite> (<s>s)
FAIL <suite> (exit <rc>, <s>s)
TIMEOUT <suite> (<s>s)
KILLED <suite> (<s>s)
```

A passing retry counts as passed and prints `FLAKY-UNDER-LOAD`, followed by the
last 20 first-attempt log lines, each prefixed with `  | ` to protect result parsers.
Retries preserve `.first.log`, `.first.rc`, `.first.secs`, and optional `.first.why`; a passing
retry also writes `.flaky` with its first reason (`timeout`, `killed`, or `budget`).
When both attempts fail, `First attempt log:` names `.first.log`, followed by its last
20 lines prefixed with `  | `.
An interrupted retry keeps the first failure in the summary, for example
`TIMEOUT <suite> (retry interrupted)`, counted as finished and failed.

TIMEOUT and KILLED mean the runner enforced the limit (TERM and KILL respectively).
A suite returning 124 or 137 itself is an ordinary FAIL. Enforcement reasons are
stored in `<key>.why` as `timeout` or `killed`. If a suite exits but leaves its
process group running, the runner waits at least 50 polls of 0.1 seconds (a true
5-second grace), terminates the leftovers, and
prints `FAIL <suite> (exited N; left processes running)` both live and in the
summary. Its `.rc` is `leaked` and its `.why` contains `leaked`; the result
alone counts as failed even if the diagnostic sidecar is absent.
The summary block is authoritative and computes every verdict from result files
only. A missing or unrecognised result (other than `leaked`) appears as `FAIL <suite> (no result)`.
Interrupted suites without a result or with `not-run` appear as `NOT RUN <suite>`:

```text
FAIL <suite> (no result)
Summary: <p> passed, <f> failed, <n> total
```

After execution, full, partial, and shard runs print in this order:

1. Per-suite summary lines, sorted by name.
2. `Summary: <p> passed, <f> failed, <n> total`.
3. `Slowest suites:` and up to five timing lines.
4. Failed-suite log tails (last 20 lines); `CI=true` prints full logs. Missing logs and their `Log tail:` headers are omitted.
5. `SKIP <suite>: <text>` for every log line starting with `SKIP`, sorted by suite; `<text>` is the full log line.
6. Shellcheck output, for full runs and shard 1 only.
7. `Total wall: <s>s`.
8. The final line:

```text
GATE PASS: all <n> suites passed; shellcheck passed
GATE PASS: all <n> suites passed; shellcheck skipped (not installed)
GATE FAIL: <f> of <n> suites failed
GATE FAIL: <f> of <n> suites failed; shellcheck failed
```

Missing shellcheck prints this notice before the total wall time:

```text
run-tests.sh: NOTICE: shellcheck not found; skipping shellcheck --severity=warning
```

A partial run ends with `PARTIAL RUN: <k> of <n> suites — NOT the gate`, where
`<k>` is the selected count and `<n>` is the discovered count. Failed partial runs
exit 1 rather than 4.

On INT, TERM, or HUP the runner stops dispatch, sends TERM to recorded process
groups, allows a 10-second interrupt grace, then sends KILL to those groups.
The parent signals only recorded live groups without a result; a wrapper may
signal both the group and its bare child PID, guarded by `kill -0` before reaping.
It never uses `pkill` or `killall`.
It ends with `INTERRUPTED: <d> finished, <k> not run` then `Total wall: <s>s`,
with no verdict line, and retains the run directory.
A runner started as a background `&` job of a non-interactive script ignores INT
(POSIX); stop it with TERM. Suite TERM traps must be idempotent because GNU timeout
can deliver TERM more than once.
A suite counts as finished if its `.rc` was written before the `INTERRUPTED`
sentinel, regardless of whether it passed.

If `ps` is unavailable, the runner prints
`run-tests.sh: NOTICE: ps not found; runner identity check disabled (liveness only)`.
Wrappers then use PID liveness alone. Empty or failed `ps` output is also treated
as unknown identity; only a definite parent mismatch stops a wrapper.

### Changed from the previous runner

- Suites run in parallel by default, so shared global state can now race.
- Suite stdin is `/dev/null`.
- The default per-suite timeout is 420 s, with a 900 s codex-clone floor.
- Unknown arguments exit 2; previously they were ignored.
- No fail-fast: all selected suites run.
- Failure/usage/partial-pass exits are now 1/2/4 rather than the failing suite's rc.
- Per-suite lines carry timing; suite output goes to per-suite logs.
- The `failing suite:` line is replaced by the summary block and `GATE FAIL:`.

## Environment variables

| Variable | Read by | Default / effect |
|---|---|---|
| `MUTATION_VERIFY_COPY_ROOT` | commands in `mutation-verify.sh` copy mode | output-only current phase root; caller values are not inputs |
| `MUTATION_VERIFY_FILE` | commands in `mutation-verify.sh` copy mode | output-only absolute copied subject path; caller values are not inputs |
| `MUTATION_VERIFY_TIMEOUT` | `mutation-verify.sh` | 1800 seconds per command; 0 disables; overridden by `--timeout` |
| `MUTATION_VERIFY_SWEEP_TIMEOUT` | `mutation-sweep.sh` | 600 seconds; positive decimal integer; overridden by `--timeout` |
| `MUTATION_VERIFY_SWEEP_JOBS` | `mutation-sweep.sh` | min(cores, 8); positive decimal integer; overridden by `-j` |
| `RUN_TESTS_JOBS` | `run-tests.sh` | min(cores, 12), detected via `nproc`, then `getconf _NPROCESSORS_ONLN`, then `sysctl -n hw.ncpu`, then 2; positive decimal integer; overridden by `-j` |
| `RUN_TESTS_RETRY_BUDGET` | `run-tests.sh` | `900` cumulative retry seconds; positive decimal integer; actual retry time is deducted |
| `RUN_TESTS_TIMEOUT` | `run-tests.sh` | `420` seconds per suite (codex-clone floor 900 s); positive decimal integer; overridden by `--timeout`; kill grace 15 seconds |
| `RUN_TESTS__TEST_KILL_GRACE` | `run-tests.sh` | test-only TERM-to-KILL grace override; positive integer seconds (default `15`) |
| `RUN_TESTS_KEEP_LOGS` | `run-tests.sh` | `1` retains logs after a passing full, partial, or shard run; failure and interruption always retain them |
| `DISPATCH_SNAPSHOT_TIMEOUT_SECS` | review setup and snapshots, `review-pin.sh`, `repo-state-check` | 1–86400 decimal seconds; default 120 for dispatcher/pins, 60 for `repo-state-check`; invalid values warn and use the default |
| `DISPATCH_CLONE_TIMEOUT_SECS` | review clone setup | 1–86400 decimal seconds; default 600; invalid values warn and use the default; timeout refuses launch without fallback |
| `CODING_DISPATCH_GATE_TIMEOUT` | `coding-dispatch.sh` | `30m` — build gate limit; 0 disables; same duration syntax and rounding as `CODING_DISPATCH_TIMEOUT` |
| `CODING_DISPATCH_TIMEOUT` | `coding-dispatch.sh` | `15m` (codex) / `25m` (agy) — the external bound on the agent |
| `CODING_DISPATCH_WORKTREE` | `coding-dispatch.sh`, `coding-build-phase.sh` | the worktree/branch slug; a worktree with that slug is reused so a multi-task phase accumulates on one branch |
| `CODING_DISPATCH_RM_ON_FAIL` | `coding-dispatch.sh` | `1` = remove the worktree on failure instead of salvaging it; the patch still survives under the parent repo's git dir |
| `CODING_DISPATCH_MUT_EXEMPT` | `coding-dispatch.sh` | whitespace-separated basename globs (default `test-mutants*`), split without pathname expansion. Only dedicated mutation-suite files are exempt by default; directories never confer exemption. Each exempt file containing added marker lines prints its path, matching glob, and marker-line count (all marker lines for untracked files). Setting the variable prints an override-in-effect line including its value; an empty value scans every file. Globs matching any probe basename (`zz9-probe.x`, `main.go`, or `README`), including `*`, `**`, and `?*`, are refused with a stderr warning and do not exempt files. Globs containing `/` are also warned about and ignored because globs match basenames only. Leftover mutants must be removed; refusals name the tracked or untracked file. |
| `CODING_DISPATCH_PASS_ENV` | `dispatch-worker`, `coding-dispatch.sh`, `coding-build-phase.sh`, `coding-preflight.sh`, `codex-exec-probe.sh`, `agy-auth-probe.sh`, `agy-print-form-probe.sh` | whitespace-separated names passed to agent, gate and setup |
| `CODING_DISPATCH_PASS_ENV_GATE` | `coding-dispatch.sh`, `coding-build-phase.sh` | whitespace-separated gate-scope names; ignored by gateless tools |
| `CODING_DISPATCH_INHERIT_ENV` | `dispatch-worker`, `coding-dispatch.sh`, `coding-build-phase.sh`, `coding-preflight.sh`, `codex-exec-probe.sh`, `agy-auth-probe.sh`, `agy-print-form-probe.sh` | `1` inherits the full environment; empty or `0` uses the allowlist |
| `CODING_DISPATCH_CHILD_ENV` | `coding-dispatch.sh` | whitespace-separated `KEY=VALUE` pairs exported into the dispatched agent and gate environments, e.g. `"MYREPO_LEDGER=off CI=1"`. Malformed entries are reported on stderr and skipped. |
| `PEER_REVIEW_LOG_ARCHIVE` | `review-log-status --archive` | existing directory outside the log repository for ignored-log snapshots; unset leaves the log local-only |
| `CODING_DISPATCH_PREAMBLE` | `coding-dispatch.sh` | path to the file holding the dispatch-preamble block (default: the plugin's `docs/dispatch-preamble.md`). A missing or empty block is a hard refusal (exit 2) before any side effect — a brief without the ground rules is the failure this exists to prevent. |
| `CODING_BUILD_PHASE_DISPATCH` | `coding-build-phase.sh` | test-only dispatch executable override; stderr names it |
| `CODING_BUILD_CMD` | `coding-build-phase.sh` | default for `--build-cmd` |
| `CODING_BUILD_PLAN_CONTEXT_MAX` | `coding-build-phase.sh` | `12000` — character cap on the plan-preamble `PLAN CONTEXT` block sent with every task; positive decimal integer (leading zeros accepted; zero rejected with exit 2). A longer preamble is cut with a worker note naming the absolute plan path and one stdout warning per phase |
| `CODING_COMMIT_SCOPE` | `coding-build-phase.sh` | conventional-commit scope (default: repo dir basename) |
| `AGY_MODEL` | `coding-dispatch.sh` | agy model for edit dispatches (default: coding pin in `bin/lib/agy-models.sh`) |
| `DISPATCH_NO_VENV` | `gate-run.sh` via `lib/gate-env.sh` | any non-empty value (including `0`) = same as `--no-venv` |
| `DISPATCH_GATE_ADVISORY_TTL_SECS` | `coding-dispatch.sh` | `3600` — how long skipped gate-target advisories are deduplicated; partial-runner refusals are never deduplicated |
| `DISPATCH_REVIEW_PIN_TTL_SECS` | `review-pin.sh` | `14400` — after this a pin is stale and auto-removed |
| `RUNTIME`, `MODEL`, `WORKDIR`, `MODULE_DIR`, `CEREMONY`, `REVIEW` | `dispatch-worker` | env twins of the matching flags |
| `TIMEOUT` | `dispatch-worker` | `15m`; reviews require a finite bound; `0` or `none` disables it only for non-review runs |
| `KILL_AFTER` | `dispatch-worker` | `30s` grace before SIGKILL (`timeout -k`) |
| `REVIEW_OUTFILE` | `dispatch-worker` | where to tee the review. Supplying it means **you** own the file and it is retained. |
| `REVIEW_GATE_CODEX_BACKUP` | `review-gate cross-model` | Unset = enabled; `enabled` enables, `disabled` disables; empty or other values exit 1 |
| `DISPATCH_PROBE_TIMEOUT_SECS` | `dispatch-worker`, `review-gate` | `35` — positive integer shell-tool probe bound in seconds |
| `DISPATCH_MIN_REVIEW_BYTES` | `dispatch-worker` | `1200` byte backstop for `--review` |
| `DISPATCH_REVIEW_REQUIRE_EVIDENCE` | `dispatch-worker` | exactly `0` disables the labelled-severity / `file:line` evidence gate |
| `DISPATCH_REVIEW_WT_DIR` | `dispatch-worker` | preferred parent directory for private review clones; stale clones older than six hours may be reaped across sibling repos |
| `GIT_CONFIG_GLOBAL` | agy review child | private flattened global config copy in hermetic mode; writes stay in the run |
| `DISPATCH_REVIEW_STATE` | stderr output, not an input knob | `clean`, `warn(<n>)`, `critical(<n>)`, or `skipped(<reason>)`, followed by `original_rc=<n>` |
| `DISPATCH_ALLOW_DIRTY` | `dispatch-worker` | `1` = warn instead of refusing when a review brief names an uncommitted path |
| `DISPATCH_LIMIT_NOOP_BYTES` | `dispatch-worker` | `200` — stdout below this, plus a rate-limit signature, is read as a limit no-op (exit 6) |
| `CODING_PREFLIGHT_CODEX_PROBE`, `CODEX_EXEC_PROBE_TIMEOUT` | `coding-preflight.sh codex` | enabled unless exactly `0`; `75s` timeout |
| `AGY_FORM_PROBE_TIMEOUT`, `AGY_BIN` | `coding-preflight.sh` probes | `30s`; the agy binary to probe |
| `DCS_BOOT_MAX`, `DCS_SETTLE_MAX`, `DCS_STABLE`, `DCS_INTERVAL`, `DCS_COLS`, `DCS_ROWS`, `DCS_KILL`, `DCS_CLOSE` | the drive scripts | see above |
| `TMPDIR`, `XDG_CACHE_HOME` | several | honoured for temp files, gate logs, and review-clone fallbacks |

`review-gate cross-model --model <id>` forwards a one-off model override to the first runtime; backups use their defaults.
Exit 9 means model not offered in `dispatch-worker`; in `coding-dispatch.sh` and
`coding-build-phase.sh` it means review-pin refusal.

## review-clone.sh

```text
review-clone.sh <src> <dest> [<sha>]
review-clone.sh --remove <abs parent> <that path>
review-clone.sh --help | -h
```

Builds a disposable local clone detached at the supplied SHA (default source HEAD), with
hardlinked objects where possible and no alternates. Mirrors local branches, remote-tracking
refs and tags; origin's fetch and push URLs point at a disabled path. Other remotes and the
operator's credential helper remain reachable, so the drift check, not the clone, detects
source changes. Config and refs are private. On success it prints `<dest> <resolved-sha>`
to stdout. It verifies a
clean checkout and matching refs. Exit 0 means success; 3 refuses an unsuitable path or source;
4 means a faithful checkout is unavailable (including filters, LFS, partial clones or invalid
HEAD), allowing the dispatcher's non-hermetic fallback. Invalid CLI arguments exit 64.
Source must be an absolute work-tree path. Destination must be absolute, not symlinked, without a trailing slash, and named
`dispatch-review-wt.*` under an existing parent. It may be absent or an existing empty
directory owned by the current user with mode 700.
Guarded removal requires an absolute,
non-symlink path directly under the resolved parent, with no trailing slash and a basename
matching `dispatch-review-wt.*`. Failed builds use guarded cleanup too.
The clone does not mirror branch upstream config (`@{upstream}`), `stash@{n}`,
`refs/notes/*`, `refs/replace/*` or reflog forms; brief authors should use explicit
`origin/<x>` ranges.

## repo-state-check

```text
repo-state-check snapshot <abs-repo-dir> <file>
repo-state-check compare <before> <after>
```

Snapshot records effective config (including worktree config), hook hashes and modes, refs,
worktrees, dirty paths and configured identity. Files are mode 0600; keep them in a private
temp directory and remove them after inspection. Snapshot exits 0 on success or 3 for an
nonexistent or unreadable absolute repository path, a missing hasher, unreadable config or metadata files, or a hash failure in config.
Snapshot exit 3 also means "not evaluated": a timeout, a missing completion record or an
unexpected failure of the bounded git reads. The output file is replaced with `unreadable`
before any other work, so a stale or partial snapshot is never left readable (any special
files found in git metadata are listed after it). The snapshot is published by rename only
once complete. The git reads are killed after `DISPATCH_SNAPSHOT_TIMEOUT_SECS`
(1-86400 decimal seconds; default 60 for this command, 120 for `dispatch-worker`; an
invalid value uses the default with a warning) plus a 5 second kill grace; raise the
limit and the calling tool's own timeout for very large repositories.
A timeout message lists special files found in git metadata (what was found, not a proven
cause), or says none were found, or that the pre-sweep failed (naming any special files it
found before failing) or was skipped; the pre-sweep only runs when `.git` is a real directory,
never a symlink. Partial results from a failed pre-sweep remain in the unreadable snapshot. If
the `unreadable` pre-mark cannot be made by rename, snapshot exits 3 without writing to the
output path. A `repo-state-check` killed with SIGKILL cannot clean up and can leave empty
`repo-state-*` directories in `TMPDIR` (they hold no secrets). A successful snapshot
whose baseline already holds FIFOs or devices warns on stderr and still exits 0.
A socket at a hashed metadata path counts as changed metadata, and a socket that replaces
an existing hook counts as a removed hook; a new socket anywhere else, `hooks/` included,
only warns. FIFOs, character devices and block devices remain critical.
A non-absolute or empty `<abs-repo-dir>` exits 64 with
`repo-state-check: snapshot: <repo> must be an absolute path`, after the `unreadable` pre-mark.
If the pre-mark itself fails (for example an unusable `<file>`), snapshot exits 3 first.
Invalid CLI arguments exit 64.
Snapshots also hash `info/exclude`, `info/attributes`, and
`objects/info/alternates`; exclude and attributes changes are notes, while alternates changes are critical.

In `dispatch-worker` review runs, snapshots and changes stay in shell memory.
The dispatcher never reopens snapshot or changes paths to decide the verdict.
Results use an unlinked channel with a checked exit status and byte count; payloads
over 64 MiB are not evaluated and produce exit 3 before launch or exit 10 afterwards.

Compare prints named change lines and exits 0 for clean, 1 for warn-only drift or 2 for
critical drift. Exit 2 also means "not evaluated" when the output is a `state:` line
(`state: compare timed out` or `state: compare could not complete (<reason>)`) or
`config: <unreadable after review>`; stop and investigate, do not re-run. Compare
runs under the same bound and limit as snapshot. A helper that fails during compare (a
`sort`, `comm` or `awk` that exits abnormally or is killed) is never read as a verdict:
compare writes `state: compare could not complete (<helper> failed)` and exits 3. Config changes are critical except these benign keys: `branch.*.*`
except `branch.*.pushremote`; `branch.*.remote` is benign only when it names a remote
present before the review or is `.` (the local repository);
`remote.*.fetch`; `remote.*.gh-resolved`; a new remote's `url`/`fetch`/`gh-resolved`;
`gc.*`; `maintenance.*`; `extensions.worktreeconfig`; `core.sparsecheckout`; and
`core.sparsecheckoutcone`. Existing remote URL changes stay critical.
Hook changes and new local-only commits with a committer different from the initial identity
are critical. Ref, worktree and working-tree movement warn. Sensitive values are hashed in
snapshots and output is redacted. Treat compare exit 2 as review rc 10; exits 3/64 mean
check failed: stop and investigate, never clean. `dispatch-worker` treats a compare
that cannot complete as critical and returns rc 10.

| Exit | Meaning |
| --- | --- |
| `0` | Snapshot succeeded, compare clean, or help printed |
| `1` | Compare found warn-only drift |
| `2` | Compare found critical drift (including an unreadable after-snapshot), or not evaluated |
| `3` | Snapshot failure, broken install, unreadable before-snapshot, internal temp failure, a failed compare helper, or not evaluated |
| `64` | Usage error or a non-absolute snapshot repository path; unlike the usual house exit 2, which here means critical drift |

Conformance capture (`test/conformance/record.sh`) bounds each runtime to 20
seconds, uses Codex read-only and Claude plan mode, and refuses unsanitized
transcripts. Its default root under `$HOME` makes real Codex recordings refused
by design; set `DISPATCH_CONFORMANCE_ROOT` to a neutral path outside HOME and
TMPDIR. `DISPATCH_CONFORMANCE_TIMEOUT` and `DISPATCH_LIVE_TIMEOUT` can shorten
capture and live-probe bounds for stub tests. Live probes inspect stdout only,
require explicit reply markers, and ignore global/system Git configuration.

## Conformance checks

The attended conformance probe
`bash agent-dispatch/test/conformance/live-smoke.sh --models-only` checks live
model metadata without launching an agent: agy's coding and review defaults
come from `bin/lib/agy-models.sh`; Codex's configured default is checked against
its app-server model roster. The ordinary live smoke also runs these probes.

Codex uses the app-server `config/read` and `model/list` metadata requests, not
a standalone model-list command. If that interface is unavailable, the probe
reports `INFO codex-models` rather than claiming a roster match. An available
roster lacking the configured default reports `FAIL`; a missing agy `models`
command also reports `FAIL`.

Conformance tests accept `DISPATCH_CONFORMANCE_BUDGET_SCALE` (integer 1–99, default 1).
Each scenario budget is `min(listed * scale, max(2 * listed, 60))` seconds.
Each timed-out attempt reports its scenario ID, effective budget, listed budget, and scale to stderr.

## `review-build-commit.sh`

Commit a BUILD task's declared paths from the current Git work tree without pushing:

```sh
review-build-commit.sh --paths-file task-paths.txt --message 'feat: describe the change' \
  --preexisting-file preexisting-paths.txt
```

`--paths-file` is required: repo-relative paths, one per line, ignoring blank lines and
lines starting `# ` or exactly `#`. A trailing `/` covers a directory subtree; other entries match
exact paths. Absolute paths, `.`, `./x`, `x/./y`, `x/.`, `..` components, `//`,
newlines, tabs, and an empty list are usage errors.
`--message` is required. Optional `--preexisting-file` uses the same format and identifies
changes owned by someone else; those paths are reported and left uncommitted and unstaged.
An overlap with changed declared paths refuses. Any other dirty path refuses before
staging, as does any already-staged entry outside the declared set. Detached HEAD,
`main`, `master`, and the configured default branch refuse.

Only changed declared paths are staged explicitly, including deletions. Commit hooks
run. A failed commit restores the prior index and leaves working files untouched,
showing the hook output tail. `--log <path>` uses `review-log-status`: changed or
untracked logs are included, committed logs need no action, ignored logs stay local
and produce `REVIEW_LOG=local-only`, and missing logs refuse.

`--base <rev>` is reduced to `git merge-base HEAD <rev>`: the range starts at the
branch point even when the named upstream has advanced. Otherwise the helper finds the merge-base of
HEAD and the origin default branch (or its local branch). The default is origin/HEAD,
falling back to init.defaultBranch. If no base resolves, pass `--base` explicitly.
`--help` prints usage and exits 0.

Success prints `REVIEW_HEAD=<full sha>`, `REVIEW_RANGE=<base>..<head>`, optional
`REVIEW_LOG=local-only`, then `REVIEW_BUILD_COMMIT kind=ok reason=committed` (or
`reason=no-change`). A no-change result still includes the current HEAD and range.
`--baseline <file>` captures current dirty paths, including both names of renames,
using the same status parser as the commit path. Run it before editing; it requires
no commit flags. An empty status produces an empty file. Newlines, tabs and leading
`#` cannot be represented safely and refuse with exit 2. A reader still accepts
`#autosave#` as a path. If no baseline was captured before the build, omit
`--preexisting-file`; undeclared dirt then refuses. Never commit foreign work.

Errors write `REVIEW_BUILD_COMMIT kind=error reason=<token>` to both stdout and stderr.
The full error reason set is `usage`, `not-work-tree`, `refused-branch`, `no-base`,
`temporary-directory`, `status-failed`, `baseline-write-failed`, `log-status-missing`,
`log-outside-repo`, `log-missing`, `index-not-clean`, `declared-path-was-dirty`,
`undeclared-change`, `stage-failed`, `commit-failed`, and `internal` (unexpected system failure).
Exits: 0 success, 2 usage, 17 refusal or commit failure.
