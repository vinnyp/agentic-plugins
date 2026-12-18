# The dispatch preamble

Four clauses that every dispatched brief carries, whatever the runtime and
whatever the agent is for — a coding worker, a reviewer, a research or archival
subagent. They are concatenated into the brief at assembly time, not cited from
it: a hand-maintained register of "places that cite this rule" is exactly what
fails, because the next assembling path does not join the register.

**Provenance.** These clauses are vendored from the maintainer's private
dispatch-standards collection, which is their upstream (`vinnyp/foundry#197`,
`vinnyp/foundry#203`). A public repository cannot read a private source at
runtime, so this file is the copy `agent-dispatch` ships and the only one its
own tooling reads. A change to a clause belongs in both places.

`{{DIRTY_PATHS}}` is a **named substitutable token**, not prose in angle
brackets. The assembling path replaces it with the paths `git status
--porcelain` reports in the tree the agent will work in, or with the literal
`none`. An unsubstituted token reaching a real brief leaves the second clause
inert, so an assembling path substitutes it or does not ship the brief.

<!-- PREAMBLE:START -->
- **Never touch a file you did not create.** `rm`, `git checkout`, `git restore`, `git reset`, `git clean` and `git stash` are forbidden against any path outside your task's declared files. Treat unknown files as foreign and leave them. This binds every dispatched agent — a coding worker, a reviewer, a research or archival subagent, any runtime — not only a `coding-dispatch.sh` run. If your task is to change files, the files it declares are yours to edit, even if they already exist, unless the next clause lists them.
- **These paths are already dirty and are not yours:** {{DIRTY_PATHS}}. Reverting or deleting one of them is the failure this rule exists to prevent.
- **You do not run the long gate.** Run every command in the foreground and let it finish. A subagent cannot receive a completion notification, so a backgrounded command hangs forever with nothing to wake it; if you catch yourself writing "I'll wait for the notification", that IS the violation. Never kill or signal a process you did not start. Bound any load generator you start (`yes`, `node -e 'for(;;);'`, a spin loop) with `timeout -k`, and make sure it is gone before you return: a burner left behind holds a shared machine's cores for hours.
- **Scratch repos fail closed.** Create a throwaway repo only under an absolute `mktemp -d "${TMPDIR:-/tmp}/<name>.XXXXXX"`, in a script running `set -eu`, and abort if the path is empty. Every `git config`, `checkout`, `branch`, `merge`, `commit` or `push` in it carries `-C <that path>`. Pass an identity per command (`-c user.name=… -c user.email=…`, or `GIT_AUTHOR_*`/`GIT_COMMITTER_*` env), never with `git config`, and never `--global`. `git -C ""` silently runs in the current directory, and in a linked worktree `git config` rewrites the shared repository's config. One exception: a new case in an existing test suite may follow that suite's fixture idiom, inside that suite's own temporary directory. Everything else stays under this clause, whether typed or scripted.
- **Keep credentials out of your output.** Never print, echo, log, commit or send the values of environment variables, credentials, tokens or the contents of credential files, and never read another process's environment (`ps e`, `ps -E`, `/proc/*/environ`). If a task needs a credential, report its name and stop.
<!-- PREAMBLE:END -->

## Who concatenates it

- `bin/coding-dispatch.sh` — the primary brief-assembly site. It reads the block
  out of this file at dispatch time, substitutes `{{DIRTY_PATHS}}` from the
  target tree, and prepends it to the brief the agent receives. A missing or
  empty block is a hard failure, not a silently shorter brief.
- `skills/running-the-peer-review-gate/SKILL.md` — every reviewer brief, on both
  the Claude Agent-tool route and the different-model route. A missing or empty
  block is a hard failure here too, leaving every brief untouched.

`bin/test-dispatch-preamble.sh` asserts the clauses reach a **generated** brief,
so deleting one from this file turns that suite red. Grepping for a citation
could never do that.

## Why each clause is here

1. **Cleanup.** A read-only sweep once reverted and deleted pre-existing
   uncommitted files it believed it had created. The prohibition existed, but
   every mechanism naming it was a coding-dispatch run, so a reviewer or a
   research subagent found no hook.
   The lead sentence is broader than the rule, and a worker stopped with an empty
   diff on a task whose declared files already existed, so the clause says those
   files are the task's to edit (`vinnyp/foundry#262`).
2. **Dirty paths.** The prohibition above is unenforceable if the agent cannot
   tell which files were already there. Naming them turns a rule into a check
   the agent can actually perform.
3. **The long gate.** A subagent has no channel on which a completion
   notification could arrive, so a backgrounded command never returns and the
   agent waits for a wake-up that cannot come. The orchestrator-side half of
   this rule — that the orchestrator drives long gates itself — is the
   caller's, and is not part of the dispatched brief. Its last sentence covers load generators: a reviewer checking a timeout or contention path has a real reason to start a CPU burner, and once eight orphaned burners from dispatched agents held 8 of 18 cores for about 8.5 hours on a machine that is also a CI runner, causing two false CI timeouts.

4. **Scratch repos.** An empty scratch path once turned a reviewer's experiment into a write to the shared repository's identity; every later commit by any session took the throwaway author. A worker also read the clause as forbidding a new test that follows its suite's fixtures, so the clause states that one exception and keeps everything else, typed or scripted, under the rule (`vinnyp/foundry#262`).
