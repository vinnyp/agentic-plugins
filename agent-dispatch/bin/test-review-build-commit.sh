#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE CDPATH
export GIT_AUTHOR_NAME='Test Author' GIT_AUTHOR_EMAIL='test@example.invalid'
export GIT_COMMITTER_NAME='Test Author' GIT_COMMITTER_EMAIL='test@example.invalid'
bin_dir=$(cd "$(dirname "$0")" && pwd -P)
cli=$bin_dir/review-build-commit.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-build-test.XXXXXX")
[ -n "$tmp" ] || exit 1
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
new_repo() {
  repo=$tmp/repo-$1
  mkdir "$repo"
  git -C "$repo" init -q -b main
  printf 'original\n' > "$repo/task"
  printf 'foreign\n' > "$repo/foreign"
  git -C "$repo" add task foreign
  git -C "$repo" commit -qm initial
  base=$(git -C "$repo" rev-parse HEAD)
  git -C "$repo" checkout -qb topic
  printf 'task\n' > "$tmp/paths"
  : > "$tmp/preexisting"
}
check() {
  local expected=$1 reason=$2 rc=0
  shift 2
  (cd "$repo" && "$cli" --paths-file "$tmp/paths" --preexisting-file "$tmp/preexisting" --message change --base "$base" "$@") > "$tmp/out" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq "$expected" ] || fail "$reason: rc $rc $(cat "$tmp/err")"
  tail -n 1 "$tmp/out" | grep -q "reason=$reason$" || fail "wrong result: $(cat "$tmp/out")"
  if [ "$expected" -ne 0 ]; then grep -qx "REVIEW_BUILD_COMMIT kind=error reason=$reason" "$tmp/err" || fail "stderr reason missing: $reason"; fi
}
clean_index() { git -C "$repo" diff --cached --quiet || fail 'index changed'; }
new_repo declared-only
printf 'changed\n' >> "$repo/task"
printf 'someone else\n' >> "$repo/foreign"
echo foreign > "$tmp/preexisting"
check 0 committed
[ "$(git -C "$repo" show HEAD:foreign)" = foreign ] || fail 'foreign change committed'
git -C "$repo" diff --quiet -- foreign && fail 'foreign change lost'
clean_index
new_repo undeclared
printf 'changed\n' >> "$repo/foreign"
check 17 undeclared-change
clean_index
new_repo overlap
printf 'changed\n' >> "$repo/task"
echo task > "$tmp/preexisting"
check 17 declared-path-was-dirty
clean_index
new_repo index
printf 'changed\n' >> "$repo/foreign"
git -C "$repo" add foreign
before=$(git -C "$repo" write-tree)
check 17 index-not-clean
[ "$before" = "$(git -C "$repo" write-tree)" ] || fail 'foreign index changed'
for branch in main master release; do
  new_repo "branch-$branch"
  if [ "$branch" = main ]; then git -C "$repo" checkout -q main
  else git -C "$repo" checkout -qb "$branch"; fi
  if [ "$branch" = release ]; then
    git -C "$repo" update-ref refs/remotes/origin/release HEAD
    git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/release
  fi
  check 17 refused-branch
  clean_index
done
new_repo detached
git -C "$repo" checkout -q --detach
check 17 refused-branch
new_repo hook
printf 'changed\n' >> "$repo/task"
printf '#!/bin/sh\necho hook-refusal >&2\nexit 1\n' > "$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
check 17 commit-failed
clean_index
grep -q hook-refusal "$tmp/err" || fail 'hook output hidden'
[ "$(git -C "$repo" rev-parse HEAD)" = "$base" ] || fail 'hook commit advanced'
grep -q changed "$repo/task" || fail 'hook removed work'
# Preserve the task's own pre-staged content too.
git -C "$repo" add task
before=$(git -C "$repo" write-tree)
check 17 commit-failed
[ "$before" = "$(git -C "$repo" write-tree)" ] || fail 'pre-staged task index lost'
new_repo noop
check 0 no-change
grep -qx "REVIEW_HEAD=$base" "$tmp/out" || fail 'no-change head absent'
new_repo deletion
rm "$repo/task"
check 0 committed
if git -C "$repo" cat-file -e HEAD:task 2>/dev/null; then fail 'deletion not committed'; fi
new_repo subtree
mkdir "$repo/dir"
echo nested > "$repo/dir/file"
echo dir/ > "$tmp/paths"
check 0 committed
git -C "$repo" cat-file -e HEAD:dir/file || fail 'subtree not committed'
new_repo log
printf 'review\n' > "$repo/review.md"
check 0 committed --log review.md
git -C "$repo" cat-file -e HEAD:review.md || fail 'untracked log omitted'
printf 'round two\n' >> "$repo/review.md"
check 0 committed --log review.md
git -C "$repo" show HEAD:review.md | grep -q 'round two' || fail 'tracked log omitted'
printf 'local.md\n' > "$repo/.gitignore"
git -C "$repo" add .gitignore
git -C "$repo" commit -qm ignore
printf 'private\n' > "$repo/local.md"
check 0 no-change --log local.md
grep -qx 'REVIEW_LOG=local-only' "$tmp/out" || fail 'local-only missing'
if git -C "$repo" ls-files --error-unmatch local.md >/dev/null 2>&1; then fail 'ignored log staged'; fi
check 17 log-missing --log missing.md
new_repo range
printf 'change\n' >> "$repo/task"
check 0 committed
grep -qx "REVIEW_RANGE=$base..$(git -C "$repo" rev-parse HEAD)" "$tmp/out" || fail 'explicit base range'
# The fixture sets init.defaultBranch per invocation, never in shared config.
(cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=main "$cli" --paths-file "$tmp/paths" --message noop) > "$tmp/out"
grep -qx "REVIEW_RANGE=$base..$(git -C "$repo" rev-parse HEAD)" "$tmp/out" || fail 'merge-base range'
# origin/HEAD takes precedence over init.defaultBranch, including the range base.
new_repo origin-range
# Make the init.defaultBranch base observably different from origin/HEAD's target.
git -C "$repo" commit --allow-empty -qm topic-base
release_base=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" update-ref refs/remotes/origin/release "$release_base"
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/release
printf 'change\n' >> "$repo/task"
(cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=main "$cli" --paths-file "$tmp/paths" --message change) > "$tmp/out"
grep -qx "REVIEW_RANGE=$release_base..$(git -C "$repo" rev-parse HEAD)" "$tmp/out" || fail 'origin merge-base range'
new_repo init-default
git -C "$repo" checkout -qb release
rc=0
(cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=release "$cli" --paths-file "$tmp/paths" --message noop --base "$base") > "$tmp/out" || rc=$?
[ "$rc" -eq 17 ] || fail 'init default branch accepted'
grep -q 'reason=refused-branch' "$tmp/out" || fail 'default branch result'
new_repo no-base
rc=0
(cd "$repo" && GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=missing "$cli" --paths-file "$tmp/paths" --message noop) > "$tmp/out" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 17 ] || fail 'missing base accepted'
grep -q 'reason=no-base' "$tmp/out" || fail 'base result'
grep -q -- '--base' "$tmp/err" || fail 'base guidance missing'
new_repo literal
printf 'literal\n' > "$repo/task[1]"
printf 'other\n' > "$repo/task1"
printf 'task[1]\n' > "$tmp/paths"
printf 'task1\n' > "$tmp/preexisting"
check 0 committed
if git -C "$repo" cat-file -e HEAD:task1 2>/dev/null; then fail 'glob path staged sibling'; fi
new_repo rename
printf 'task\nrenamed\n' > "$tmp/paths"
git -C "$repo" mv task renamed
check 0 committed
git -C "$repo" cat-file -e HEAD:renamed || fail 'rename destination omitted'
if git -C "$repo" cat-file -e HEAD:task 2>/dev/null; then fail 'rename source retained'; fi
new_repo rename-outside
git -C "$repo" mv task renamed
check 17 index-not-clean
# Path lists ignore comments and blank lines.
new_repo comments
printf '# declared paths\n\ntask\n' > "$tmp/paths"
check 0 no-change
for entry in /absolute ../escape dir/../escape . ./x a//b x/. ''; do
  printf '%s\n' "$entry" > "$tmp/paths"
  check 2 usage
done
printf 'task\tother\n' > "$tmp/paths"
check 2 usage
new_repo rename-source
git -C "$repo" mv foreign moved
printf 'moved\n' > "$tmp/paths"
before=$(git -C "$repo" write-tree)
check 17 index-not-clean
[ "$before" = "$(git -C "$repo" write-tree)" ] || fail 'rename source index changed'
new_repo empty-message
printf 'change\n' >> "$repo/task"
before=$(git -C "$repo" write-tree)
check 2 usage --message ''
[ "$before" = "$(git -C "$repo" write-tree)" ] || fail 'usage staged work'
new_repo stage-failure
printf 'change\n' >> "$repo/task"
printf 'a-task\ntask\nignored\n' > "$tmp/paths"
printf 'initial\n' > "$repo/a-task"
git -C "$repo" add a-task
git -C "$repo" commit -qm fixture
printf 'first stage\n' >> "$repo/a-task"
printf 'ignored\n' > "$repo/.git/info/exclude"
echo ignored > "$repo/ignored"
git -C "$repo" add -N -f ignored
# Force add to fail after task has been staged, without relying on permissions/root.
real_git=$(command -v git)
mkdir "$tmp/stage-bin"
# Literal shell variables belong to the generated git fixture.
# shellcheck disable=SC2016
printf '#!/bin/bash\nif [ "$1" = add ] && [ "$3" = task ]; then exit 1; fi\nexec "%s" "$@"\n' "$real_git" > "$tmp/stage-bin/git"
chmod +x "$tmp/stage-bin/git"
before=$(git -C "$repo" write-tree)
PATH="$tmp/stage-bin:$PATH" check 17 stage-failed
[ "$before" = "$(git -C "$repo" write-tree)" ] || fail 'failed add changed index'
new_repo advanced-base
git -C "$repo" checkout -q main
git -C "$repo" commit --allow-empty -qm upstream
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" checkout -q topic
printf 'change\n' >> "$repo/task"
check 0 committed --base origin/main
grep -qx "REVIEW_RANGE=$base..$(git -C "$repo" rev-parse HEAD)" "$tmp/out" || fail 'explicit base must reduce to branch point'
new_repo baseline
(cd "$repo" && "$cli" --baseline "$tmp/baseline")
[ ! -s "$tmp/baseline" ] || fail 'clean baseline not empty'
git -C "$repo" mv foreign moved
printf 'dirty\n' >> "$repo/task"
(cd "$repo" && "$cli" --baseline "$tmp/baseline")
printf 'moved\nforeign\ntask\n' > "$tmp/expected-baseline"
cmp "$tmp/baseline" "$tmp/expected-baseline" || fail 'baseline rename paths'
printf '#autosave#\n' > "$tmp/preexisting"
printf 'autosave\n' > "$repo/#autosave#"
check 17 index-not-clean
# A leading hash path is read literally but cannot be captured by the writer.
rc=0
(cd "$repo" && "$cli" --baseline "$tmp/baseline") > "$tmp/out" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 2 ] || fail 'baseline leading hash accepted'
new_repo hash-reader
printf '#autosave#\n' > "$tmp/preexisting"
printf 'autosave\n' > "$repo/#autosave#"
check 0 no-change
for path in $'bad\ttab' $'bad\nnewline'; do
  new_repo "unsupported-${#path}"
  echo dirt > "$repo/$path"
  rc=0
  (cd "$repo" && "$cli" --baseline "$tmp/baseline") > "$tmp/out" 2> "$tmp/err" || rc=$?
  [ "$rc" -eq 2 ] || fail 'baseline unsupported path accepted'
done
new_repo no-baseline
printf 'foreign change\n' >> "$repo/foreign"
rc=0
(cd "$repo" && "$cli" --paths-file "$tmp/paths" --message change --base "$base") > "$tmp/out" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 17 ] || fail 'missing baseline must fail closed'
grep -q reason=undeclared-change "$tmp/out" || fail 'missing baseline reason'
clean_index
new_repo outside-log
echo log > "$tmp/outside.md"
check 17 log-outside-repo --log "$tmp/outside.md"
new_repo symlink-helper
mkdir "$tmp/links"
ln -s "$cli" "$tmp/links/helper"
ln -s helper "$tmp/links/entry"
echo log > "$repo/review.md"
original_cli=$cli
cli=$tmp/links/entry
check 0 committed --log review.md
cli=$original_cli
mkdir "$tmp/missing-sibling"
cp "$cli" "$tmp/missing-sibling/helper"
cli=$tmp/missing-sibling/helper
check 17 log-status-missing --log review.md
cli=$original_cli
"$cli" --help > "$tmp/out" || fail help
printf 'test-review-build-commit.sh PASS\n'
