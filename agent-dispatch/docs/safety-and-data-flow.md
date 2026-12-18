# Safety and data flow

What the revert net does and does not cover, what leaves your machine and to whom, and where the
local artifacts land. Read the [What this does NOT protect](#what-this-does-not-protect) section
before you point agent-dispatch at code you did not write.

## Safety contract

**Don't hand-roll `codex exec` / `agy < brief` / `claude -p`.** Go through these tools so the bound
and the classification actually run — and know which tool you are using, because they do not offer
the same thing:

* **`coding-dispatch.sh` / `coding-build-phase.sh` (codex, agy)** give you the whole sequence:
  preflight → external timeout → worker completion marker → policy/build gates →
  failure recovery. Everything in the numbered list below is theirs.
* **`dispatch-worker` (all runtimes, and the only path for `claude`)** gives you the external
  timeout, the runtime's read-only/permission posture, the agy auth preflight and the agy
  review-evidence gate, and the dedicated exit codes. **It has no build gate and no revert net.**

Bypassing a step voids what guarantee there is, and can leave a dirty tree that corrupts a
concurrent session.

What the `coding-dispatch.sh` net covers:

1. **A dirty tree is refused.** With `--in-place`, `coding-dispatch.sh` exits 2 if
   `git status --porcelain` is non-empty, because the revert hard-resets to HEAD and would take
   your uncommitted work with it.
2. **An external timeout owns the clock.** The bound uses `timeout`, `gtimeout`, or the bundled `perl` helper, never the
   agent's own `--print-timeout` (agy has hung hours past its own setting). coding-dispatch returns 11 (`hung`) only for timer-bound rc 124/137 with elapsed
   seconds reaching the whole-second limit (one second of slack) with or without changes. Other worker exits
   without changes are unfinished unless classified as execution errors. The run is unbounded only if none is usable, and
   the script says so. Coreutils is not required for a bound.
3. **In-place failures restore the tree after saving the patch.** Capture or write
   failures leave the tree intact; worktree and keep-on-fail failures preserve work. Worker commits remain on the branch. The revert is `git reset --hard HEAD` +
   `git clean -fd -- :/` — **not** `git checkout -- .`, and note there is no `-x`, so ignored files
   (build caches, `.env`, `.venv`) are left alone. Worktree failure cleanup cannot reach
   the parent checkout.
4. **Completion instructions depend on mode.** Worktree workers leave changes uncommitted;
   in-place workers commit on the caller's branch. A successful phase commits per task
   only on kind=ok and exit 0. Repository hooks run for worker and phase commits.
5. **Failures preserve recovery evidence.** A nonempty, successfully captured diff is written to
   `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch` in both modes and the path is printed. It is
   never written into your working tree. If capture or writing fails, the diagnostic
   identifies that failure and the work is retained for manual recovery.
6. **Reviews cannot silently pass.** Empty, short, or evidence-free agy reviews are exit 8.

agy review clones share no config, refs or branches with the source; global Git config is a
private copy and origin's fetch and push URLs point at a disabled path. Other remotes and
the operator's credential helper remain reachable, so the drift check, not the clone,
detects source changes. Unsuitable repos fall back to the live workspace
with permissions enforced. All review runtimes compare source state before and after:
critical config, hooks or committer drift exits 10; refs and tree movement only warn.

## What this does NOT protect

Read this before pointing agent-dispatch at code you did not write.

* **The agents run as you, unsandboxed, with network.** `coding-dispatch.sh` invokes
  `codex exec --dangerously-bypass-approvals-and-sandbox` and
  `agy --dangerously-skip-permissions`. Those are the only forms it uses; there is no opt-out
  flag. The agy `--review` lane in `dispatch-worker` also passes
  `--dangerously-skip-permissions` when it has a disposable private clone to run in. The agent has your
  full user privileges, your filesystem, your credentials on disk, and your network.
* **The revert net covers the git working tree of the target repo. Nothing else.** Files written
  outside the repo, packages installed, credentials read, requests sent, and anything a
  `.gitignore`d path holds are not restored and not detected.
* **`dispatch-worker` has no revert net.** That includes every `claude` dispatch and any
  `--ceremony` edit: a partial or failed edit is **not** undone. Only `coding-dispatch.sh` and
  `coding-build-phase.sh` revert. If you want a failed edit rolled back, use those, and dispatch
  into a `--worktree`.
* **A worktree isolates files, not refs.** `--worktree` guarantees a hard revert cannot delete a
  concurrent session's uncommitted work in the shared checkout. It does **not** isolate the shared
  `.git` object store or refs: an agent inside the worktree can still move branches and tags
  visible everywhere.
* **Detection is end-of-run.** Source changes are detected after execution, not in real time;
  concurrent commits during the window can still take a changed identity. An orphaned process
  can write after the final check. No check automatically restores the source.
* **A review is still an agent execution.** `--review` prompts the model to stay read-only; it is
  a prompt, not a sandbox. Content in a repo or PR under review can attempt to instruct the agent
  (prompt injection), and an agent with permissions can act on it.
* **The completion marker is a claim, not proof.** It is written by the agent. That is why the
  build gate and scope gate are authoritative; the worker marker is also required.

**If the repo or PR is untrusted, run agent-dispatch inside a VM or container**, with credentials
it doesn't mind losing and a network it doesn't mind being used. Nothing here substitutes for
that.

## Limits of ok

Ignored files the gate could see are not part of the delivered change. A gate that
rewrites the tree it checks is not compared with what was delivered. `ok noop`
means the worker reported done and changed nothing.

## Data flow

The plugin sends no telemetry and phones nothing home. What leaves your machine is what the agent
CLI you chose sends, on your account:

| Runtime | Goes to | Content |
|---|---|---|
| `codex` | OpenAI | the brief (plus the injected scope constraint, if `--allow-path`) and whatever codex reads in the repo while working |
| `agy` | Google | the brief plus the injected preamble, and whatever agy reads in the repo (the private review clone, in `--review`) |
| `claude` | Anthropic | the brief on stdin, and whatever claude reads while working |

`coding-preflight.sh agy` additionally sends one **sentinel prompt** ("Reply with exactly this
token and nothing else: …") to verify the invocation form still round-trips. `agent-dispatch-doctor`
runs `agy models`, which contacts the agy backend. `coding-preflight.sh codex` sends
one short prompt to OpenAI asking its shell tool to run
`shasum -a 256 nonce.in > nonce.out`. The probe uses a random nonce in a disposable
local git repository. Codex also sends its standard context: system prompt, global
`AGENTS.md`, and environment context including the home path. It probably leaves
a rollout under `~/.codex/sessions`. The probe ignores a relative `XDG_CACHE_HOME`
and requires its cache parent to be owned by the current user without group/world
write permission. Cleanup cannot survive SIGKILL; probe directories older than
one day are removed on a later probe.

Local artifacts, where they land, and how long they live:

| Artifact | Path | Lifetime |
|---|---|---|
| Codex exec probe repository, prompt and output | `${XDG_CACHE_HOME:-~/.cache}/agent-dispatch/codex-probe.*` | removed on return or INT/TERM; SIGKILL leftovers removed after a day |
| Codex probe rollout | `~/.codex/sessions` | probably retained by codex; not removed by probe cleanup |
| Dispatch results | `<git-common-dir>/coding-dispatch-results.log` | evidence, gate command text and result per run; grows without rotation |
| Failure diff | `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch` | unique per run; existing archives are never replaced; empty or failed captures preserve earlier files. Scripts must use the patch path from their own run line, never assume this file belongs to the latest run; delete when done |
| Failure diff (worktree mode: salvage or RM_ON_FAIL) | `<common git dir>/coding-dispatch-fail-patches/<slug>-<ts>-<pid>.patch` | kept, with a unique per-run filename |
| Gate advisory marker | `<git-dir>/gate-advisory` | rewritten; TTL-based dedupe only |
| Review pin | `<git-dir>/review-pinned` | released on exit; auto-expires (4h default) |
| Dispatch worktrees | `<repo>/../.worktrees/<repo>_<hash>/<slug>/` | left for you on success and on salvage |
| Review clone | `<repo>/../.worktrees/dispatch-review-wt.XXXXXX` | removed on exit; stale clones (>6h) reaped on the next review, including sibling repos under a shared parent |
| Review tee file | `$TMPDIR/dispatch-review.XXXXXX.md` | deleted on exit, unless you set `REVIEW_OUTFILE` |
| Gate log | `${TMPDIR:-/tmp}/<label>-gate.XXXXXX` (or your `--log`) | kept — it is the record you poll |
| Gate lock | `${TMPDIR:-/tmp}/run-long-gate-<key>.lock` | removed when the gate finishes |
| Completion marker | `<workdir>/_coding-result.json` | transient; removed on success and failure unless tracked at the base or committed by the worker |

Recommended `.gitignore` in any repo you dispatch into:

```gitignore
_coding-result.json
```

Other artifacts live under `.git/`, `$TMPDIR`, or the cache directory, outside the working tree, so nothing else needs
ignoring.

A failed patch capture or write leaves the worker tree intact and prevents failure removal.
`nothing to revert` (in place) and `nothing to save` (salvage, keep-on-fail, TDD,
RM_ON_FAIL) both require a successful empty capture. `revert FAILED` means reset or
clean failed, so the tree may be partly reverted; the printed patch is the recovery source.

Failure patches use Git's binary-safe `--binary` format with pinned diff settings and apply with `git apply`.

Before any revert or removal, the binary-safe patch is checked with `git apply --cached --check` against the base in a throwaway index.

## Environment boundary

The agent, gate, setup commands, build-phase Git operations (including phase
commit hooks), probes and `dispatch-worker` runtimes start in an allowlisted
environment. `bin/lib/scrub-env.pl --list` prints the base names: home and PATH,
locale, terminal, toolchain, proxy, certificate and related runtime settings.
Runtime login names are additionally kept for the selected runtime: Codex's
OPENAI_API_KEY, CODEX_API_KEY, OPENAI_BASE_URL and CODEX_HOME; agy's
GEMINI_API_KEY, GOOGLE_API_KEY, GOOGLE_APPLICATION_CREDENTIALS,
GOOGLE_CLOUD_PROJECT, GOOGLE_CLOUD_LOCATION and GOOGLE_GENAI_USE_VERTEXAI;
Claude's ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, ANTHROPIC_BASE_URL,
ANTHROPIC_MODEL, ANTHROPIC_SMALL_FAST_MODEL, CLAUDE_CODE_OAUTH_TOKEN,
CLAUDE_CONFIG_DIR, CLAUDE_CODE_USE_BEDROCK, CLAUDE_CODE_USE_VERTEX,
ANTHROPIC_VERTEX_PROJECT_ID, CLOUD_ML_REGION, GOOGLE_APPLICATION_CREDENTIALS,
AWS_REGION, AWS_PROFILE, AWS_CONFIG_FILE and AWS_SHARED_CREDENTIALS_FILE.
The exact runtime lists live in `bin/lib/scrub-env.pl`. Codex API keys are excluded
from its tool shells by its shell environment policy.

The two pass scopes are `--pass-env NAME` (or `--pass-env=NAME`) (agent, gate and setup) and
`--pass-env-gate NAME` (or `--pass-env-gate=NAME`) (gate, setup, `git worktree add` and phase Git only). Their whitespace-separated
aliases are CODING_DISPATCH_PASS_ENV and CODING_DISPATCH_PASS_ENV_GATE. Evidence
records names only in `pass_env=`, with `gate:` for gate-only names.
CODING_DISPATCH_INHERIT_ENV=1 temporarily restores full inheritance and warns;
empty or 0 keeps the allowlist, and other settings are rejected.

This boundary stops accidental disclosure, not a hostile agent. An agent running
as the same user can still read ancestor process environments (`ps -E` on macOS),
the login keychain (`git credential fill`, `gh auth token`), `launchctl getenv`,
credential files under the home directory, and anything its own shell profile
exports. These are residual channels, not suggested diagnostic commands. The
preamble forbids credential output and reading another process's environment.
Doctor check 8 detects names reintroduced by bash/zsh login and interactive
profiles; credential-like keywords label severity only. Move exports into a file
only interactive terminals source, or guard them so non-interactive and agent
shells skip them. A profile timeout or launch failure is reported as not evaluated.

Outside this boundary: the dispatcher's post-worker Git plumbing (guarded by
the shared-config check), and these operator tools: `drive-cold-session.sh`,
`drive-cmux-session.sh`, direct `gate-run.sh` calls, `mutation-verify.sh`,
`mutation-sweep.sh`, `run-stock-gate.sh`, and `run-long-gate.sh`.

Gate-scope names are readable by any code the agent writes or changes because
the gate runs that code. The scope keeps names out of the agent's own shell,
not out of reach. Pass only low-privilege, test-scoped credentials to gates.

Residual channels include agy and Claude login keys in their tool shells; only
Codex has a shell exclusion. Codex's `-c shell_environment_policy.exclude=[…]`
replaces any configured exclude array: array overrides replace rather than
merge, and we have not verified a merge. Kept proxies such as `http_proxy`,
`HTTPS_PROXY` and `GOPROXY` can embed credentials in their values.
`SSH_AUTH_SOCK` lets the agent sign as the user.
