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

# one brief per lens — paths, never pasted excerpts
"$RG" brief --persona peer-code-reviewer --mode build --for claude \
  --range main..HEAD --source internal/store/schema.go \
  --what "add a --json flag without changing the text output" > "$BRIEF_DIR"/brief-code.md

# assemble the different-model brief in the same run directory
"$RG" brief --persona peer-code-reviewer --mode build --for cross-model \
  --range main..HEAD --source internal/store/schema.go \
  --what "add a --json flag without changing the text output" > "$BRIEF_DIR"/brief-code-xm.md

# optionally run the same lens on a different model, serialized
"$RG" cross-model --runtime agy --brief "$BRIEF_DIR"/brief-code-xm.md --timeout 15m

# scaffold the review log (a working record), then fill in findings + dispositions
"$RG" log-new --topic json-flag --mode build \
  --persona peer-code-reviewer --persona peer-test-reviewer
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

**Two things leave your machine, and one thing lands in your repo:**

- A **cross-model pass sends the brief — and the repo content it names — to the external model
  provider** behind the runtime you pick (`agy` → Google, `codex` → OpenAI), through
  `dispatch-worker`. Same disclosure as any other dispatch; see
  [Data flow](safety-and-data-flow.md#data-flow).
- **`log-new` writes into the repo you are standing in.** Run `review-log-status --archive <path>`
  to verify where the log landed. Only `committed` means it shipped; `staged` means commit it and
  re-run. For an ignored log, report the gate summary in the PR body, whether archived or local-only.
  The CLI only scaffolds an empty file — it never sees the findings, so it cannot scan or strip
  anything. **On a public repo, redact any personal data a reviewer quoted before committing the
  log.** That is authoring judgment, not a guarantee the tool provides.

`cross-model` defaults to a 15m timeout and resolves `bin/dispatch-worker` beside the plugin's
`.bin/review-gate` executable after resolving symlinks; it never searches PATH. Each brief runs
at most once per runtime in `REVIEW_GATE_RUNTIME_ORDER` (default `agy,codex`); explicit
`--runtime` moves a runtime first. Invalid orders exit 2 before any brief runs. The worker exit determines the result class; only its last valid,
exit-compatible `DISPATCH_RESULT` stderr line supplies a reason. Missing/invalid results cannot
turn exit 0 into a completed review. Build briefs pin range endpoints to full commit SHAs.

The last stdout lines are per-brief `CROSS_MODEL_RESULT outcome=... runtime=... reason=...
commit=... range=... attempts=kind:reason:elapsed_s:bytes:model` records and a final
`CROSS_MODEL_RESULT aggregate=...`. Worker output impersonating these lines is prefixed `| `.
Aggregate `ran` exits 0, `not-run` exits 16, and `error` exits 17 (error takes precedence).
Usage/setup errors retain exits 1/2 without outcome records. See [commands.md](commands.md)
for the exit-specific trust rules, including source drift, missing workers and hung reviews.

Before any worker starts, every brief's checkout (declared `repo root:` or `--workdir` override)
has its HEAD and visibility resolved and its visibility logged to stderr. Push-remote precedence
is branch pushRemote, remote.pushDefault, branch remote, origin. GitHub HTTPS, SCP-style SSH
and ssh:// URLs yield owner/name. `--pr-target owner/name` must match case-insensitively;
a mismatch is unknown. Each repo is looked up once through `gh repo view` (30s timeout, kill
on expiry, null stdin, no `GH_REPO`). Only trimmed `PUBLIC` is public; `PRIVATE` is private;
INTERNAL, errors and timeouts are unknown. `--visibility auto|private|unknown` defaults to auto
and can only narrow, never declare a repo public.

Codex requires public visibility or operator `--codex-approved` for this run, plus a cleared
brief scan. Without approval, private yields `codex-not-approved`, unknown yields
`visibility-unknown`. A codex backup also requires `REVIEW_GATE_CODEX_BACKUP=enabled`;
it defaults to disabled (all other values also disable it). Withholding precedence is
`codex-backup-disabled`, then visibility/approval, then `brief-cites-outside`. If codex first
is withheld, agy can still run. If a backup is withheld, the brief is `not-run` with the
withheld reason and its first attempt preserved. A running backup supplies the final
outcome, runtime and reason, with both attempts retained.

Handover from agy is allowed for 14, 7, 9, 3 with trusted runtime-missing, 8, 124, 15, 1,
and unlisted exits. From codex it is allowed for 14, 3 with trusted runtime-missing, 5, 6,
8, 124, 15, 1, and unlisted exits. Never hand over on 0, 2, 10, error-class 3, 130 or 143.

The R22 scan skips the dispatch preamble from its Never-touch clause to the first blank line,
repo-root lines and the closing template from `<!-- Review-brief closing` to EOF. Persona
bodies remain subject to scanning. Backtick spans and bare whitespace tokens containing `/`
are trimmed of surrounding quotes/brackets and trailing punctuation; line-number suffixes are
removed and URLs ignored. Existing paths outside the symlink-resolved root and in-repo paths
not tracked at the preflight HEAD (including directories) withhold codex. Nonexistent paths
and system prefixes `/dev/`, `/tmp/`, `/private/tmp/`, `/var/folders/`, `/proc/`, `/etc/` and
`$TMPDIR` are ignored. Operator approval does not bypass this scan.

The gate passes a single mode-0600 private probe-cache file to all workers and removes its
temporary directory on exit. `--probe-cache <file>` supplies a caller-managed alternative.
See [the command reference](commands.md#review-gate) for the full flags and result contract.


Each worker attempt has an end-to-end deadline: `DISPATCH_PROBE_TIMEOUT_SECS`
(default 90 seconds) + `--timeout` (default 15m) + `KILL_AFTER` (default 30s) +
`REVIEW_GATE_SETUP_HEADROOM_SECS` (default 1000 seconds). The seconds knobs require
positive integers; review and kill bounds accept positive integer or decimal durations
with optional `s`, `m`, `h`, or `d` suffix. Invalid values exit 2 before any brief runs.
The worker starts in its own process group. On deadline the gate sends group SIGTERM,
bounds pipe draining by kill grace + 10 seconds, then sends group SIGKILL. This produces
`hung` / `gate-deadline`, outcome `not-run`, and allows handover under the usual codex
gate. Partial stdout is framed as a truncated review.

`--log <path>` appends one fenced `text` block headed by
`<!-- review-gate cross-model outcome -->`, containing exactly the final validated
`CROSS_MODEL_RESULT` lines, with no review prose or raw stderr. The log must already
exist as a regular, non-symlink file inside a git work tree; invalid paths exit 2 before
any brief runs. The append uses `O_APPEND`.

After all briefs, the gate atomically replaces
`${XDG_STATE_HOME:-$HOME/.local/state}/agent-dispatch/review-gate/<repo-slug>/outcome`
and reports `review-gate: outcome file <path>` on stderr. The slug is the first brief's
resolved push remote `owner__name`, lowercased with characters outside `[a-z0-9._-]`
replaced by `-`; otherwise it is `local-` plus the first 12 SHA-256 hex characters of
the symlink-resolved checkout root. Application directories are mode 0700 and the file
is 0600; a symlinked final component is refused. The key=value record contains
`aggregate`, UTC RFC 3339 `written_at`, `briefs`, and `brief.<i>.outcome`, `.runtime`,
`.reason`, `.commit`, `.range`, `.attempts` for each 1-based brief. Values match the
validated stdout fields. A write failure reports `no-outcome` on stderr, changes the
aggregate to `error` and exits 17, while still printing all outcome lines last on stdout.
