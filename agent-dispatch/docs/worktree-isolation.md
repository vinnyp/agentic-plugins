# Worktree isolation

Why `--worktree` exists, where the worktrees land, and how to land, salvage, or prune them.

**Why.** The `--in-place` path requires a clean tree and hard-reverts on failure. If another
session (or you, in another terminal) has uncommitted work in the same checkout, that revert
deletes it. `--worktree` moves the entire cycle somewhere that cannot happen.

**What `--worktree` does.** It creates `<repo>/../.worktrees/<repo-basename>_<hash>/<slug>` —
one level *above* the repo, resolved to a physical absolute path — checks out the base commit
there, and runs everything inside it. A `git clean -fd` at the parent level cannot reach it.
`coding-build-phase.sh --worktree` reuses one worktree for the whole phase so the tasks accumulate
on a single branch.

**Landing the work.** Nothing merges automatically. Single-task worktree edits are uncommitted: review and commit them in the worktree
first. A successful phase already committed its tasks. When you are happy with the branch:

```bash
git -C <repo> fetch                                    # your base may have moved
git -C <repo> merge --ff-only <slug>
git -C <repo> worktree remove <worktree-path>
```

**Salvage on failure.** By default a failed dispatch leaves the worktree in place with the diff
intact, and prints the removal command. `CODING_DISPATCH_RM_ON_FAIL=1` removes it instead — the
failure patch is still written under the parent repo's git dir so the failure stays inspectable.

**Finding and pruning.**

```bash
git -C <repo> worktree list                     # what exists, and on what branch
git -C <repo> worktree prune                    # drop orphaned registrations
git -C <repo> worktree remove --force <path>    # drop a salvaged one after inspecting it
```

## Untracked content is NOT shared

A worktree shares commits, branches and objects with the source checkout, but has
its own index and working files. `git worktree add` checks out tracked files; it
does not copy the source checkout's untracked or ignored files. Use lockfile-exact
`--setup` installs such as `npm ci` or `uv sync --frozen` for dependencies.

**If a dispatched task needs to delete untracked content from the source checkout, that deletion
must run against the source checkout directly — never inside the worktree.** A deletion run in
the worktree removes the worktree's own disconnected copy and leaves the source checkout's
untracked files fully intact: the "deletion" silently does nothing to the content it was meant to
remove. After any such deletion, verify against the source path itself, not the worktree.

Worktree mode is the default; `--worktree` remains accepted. Use `--in-place` to
run in the original checkout. Unknown options beginning with `--` and more than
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
