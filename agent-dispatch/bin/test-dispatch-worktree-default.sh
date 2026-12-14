#!/usr/bin/env bash
set -eu
BIN=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=lib/test-env-reset.sh
. "$BIN/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-default.XXXXXX")
[ -n "$scratch" ]
trap 'rm -rf "$scratch"' EXIT
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
mkdir "$scratch/bin"
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
wd=$PWD
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then wd=$2; shift 2; else shift; fi; done
cd "$wd"
printf '%s\n' "$PWD" > "$SEEN"
printf 'edited\n' >> file
printf '{"status":"complete"}' > _coding-result.json
STUB
cp "$scratch/bin/codex" "$scratch/bin/agy"
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" SEEN="$scratch/seen"
printf 'edit file\n' > "$scratch/prompt"
fail() { echo "FAIL: $*" >&2; exit 1; }
new_repo() {
 repo="$scratch/repo-$1"
 mkdir -p "$repo/pkg"
 git -C "$repo" init -q
 printf '_coding-result.json\n.venv/\nnode_modules/\n' > "$repo/.gitignore"
 printf 'base\n' > "$repo/pkg/file"
 git -C "$repo" add .
 git -C "$repo" commit -qm fixture
}
run() {
 bash "$BIN/coding-dispatch.sh" "$@" > "$scratch/out" 2> "$scratch/err" || :
}
pair() { grep -q "DISPATCH_RESULT kind=$1 reason=$2" "$scratch/out" || { cat "$scratch/out" "$scratch/err"; fail "$1 $2"; }; }
absent() {
 if git -C "$repo" show-ref --verify --quiet "refs/heads/$CODING_DISPATCH_WORKTREE"; then fail 'branch survived'; fi
 [ "$(git -C "$repo" worktree list --porcelain | sed -n '/^worktree /p' | wc -l | tr -d ' ')" = 1 ] || fail 'worktree survived'
}
for agent in codex agy; do
 new_repo "$agent"
 run "$agent" "$repo/pkg" "$scratch/prompt" 'test "$PWD" = "$(git rev-parse --show-toplevel)/pkg"'
 pair ok changes
 grep -q 'DISPATCH=ok worktree_ns=' "$scratch/out" || fail namespace
 target=$(cat "$SEEN")
 [ "$target" != "$repo/pkg" ] && [ "${target##*/}" = pkg ] || fail target
 done
new_repo options
for option in --worktree '--base HEAD' --allow-stale-base '--setup true'; do
 # Intentional word splitting of fixed fixture options.
  # shellcheck disable=SC2086
 run --in-place $option codex "$repo" "$scratch/prompt" true
 pair error usage
done
for option in --keep-on-fail '--commit-subject subject' --inplace; do
 run $option codex "$repo" "$scratch/prompt" true
 pair error usage
done
run codex "$repo" "$scratch/prompt" true fifth; pair error usage
CODING_DISPATCH_WORKTREE=bad run --in-place codex "$repo" "$scratch/prompt" true; pair error usage
new_repo missing
mkdir "$repo/missing"
export CODING_DISPATCH_WORKTREE=missing
run codex "$repo/missing" "$scratch/prompt" true; pair error worktree-failed; absent
new_repo setup
export CODING_DISPATCH_WORKTREE=setup
mkdir "$repo/pkg/.venv"
run codex "$repo/pkg" "$scratch/prompt" true; pair error needs-setup; absent
for setup in false 'sleep 3' 'touch untracked' "ln -s '$repo/pkg/.venv' .venv"; do
 CODING_DISPATCH_SETUP_TIMEOUT=1s run --setup "$setup" codex "$repo/pkg" "$scratch/prompt" true
 pair error setup-failed; absent
done
run --setup "printf x >> '$scratch/count'" codex "$repo/pkg" "$scratch/prompt" true; pair ok changes
wt=$(dirname "$(cat "$SEEN")")
state=$(git -C "$wt" rev-parse --absolute-git-dir)/coding-dispatch
[ -f "$state/base" ] && [ -f "$state/setup-done" ] || fail state
run --setup true codex "$repo/pkg" "$scratch/prompt" true; pair error worktree-dirty
git -C "$wt" add pkg/file; git -C "$wt" commit -qm worker
run --setup false --base "$(cat "$state/base")" codex "$repo/pkg" "$scratch/prompt" true; pair ok changes
grep -q -- '--setup skipped' "$scratch/err" || fail 'reuse setup note'
[ "$(cat "$scratch/count")" = x ] || fail 'setup reran'
git -C "$wt" add pkg/file; git -C "$wt" commit -qm worker
run --base "$CODING_DISPATCH_WORKTREE" codex "$repo/pkg" "$scratch/prompt" true; pair error usage
recorded_base=$(cat "$state/base")
rm "$state/base"
run --base "$recorded_base" codex "$repo/pkg" "$scratch/prompt" true; pair error usage
printf '%s\n' "$recorded_base" > "$state/base"
rm "$state/setup-done"
run codex "$repo/pkg" "$scratch/prompt" true; pair error needs-setup
unset CODING_DISPATCH_WORKTREE
for exemption in flag env true; do
 new_repo "exempt-$exemption"; mkdir "$repo/pkg/.venv"
 case "$exemption" in
 flag) run --no-venv codex "$repo/pkg" "$scratch/prompt" true ;;
 env) DISPATCH_NO_VENV=1 run codex "$repo/pkg" "$scratch/prompt" true ;;
 true) run --setup true codex "$repo/pkg" "$scratch/prompt" true ;;
 esac
 pair ok changes
done
new_repo modules
mkdir "$repo/node_modules"
run --no-venv codex "$repo/pkg" "$scratch/prompt" true; pair error needs-setup
[ "$(git -C "$repo" branch --list | wc -l | tr -d ' ')" = 1 ] || fail 'needs-setup branch created'
new_repo branch
export CODING_DISPATCH_WORKTREE=orphan
git -C "$repo" branch orphan
run codex "$repo" "$scratch/prompt" true; pair error branch-exists
grep -q 'git .*worktree add' "$scratch/err" || fail reattach
echo 'worktree default and setup PASS'
