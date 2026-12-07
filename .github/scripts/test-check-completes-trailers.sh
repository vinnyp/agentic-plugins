#!/usr/bin/env bash
set -eu
here=$(cd "$(dirname "$0")" && pwd)
check=$here/check-completes-trailers.sh
# shellcheck source=check-completes-trailers.sh
source "$check"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/trailer-tests.XXXXXX")
[ -n "$tmp" ] || exit 1
trap 'rm -rf "$tmp"' EXIT
COMPLETES_TRACKERS=owner/repo
export COMPLETES_TRACKERS
corpus="$here/testdata/completes-trailer-corpus.tsv"
for mode in configured structure; do
  count=0
  if [ "$mode" = configured ]; then export COMPLETES_TRACKERS=owner/repo; else unset COMPLETES_TRACKERS; fi
  while IFS=$'\t' read -r encoded configured structure || [ -n "$encoded" ]; do
    count=$((count + 1))
    printf -v line '%b' "$encoded"
    expected=$configured
    [ "$mode" = configured ] || expected=$structure
    classify "$line"
    if [ "$CLASS" != "$expected" ]; then
      printf 'FAIL corpus %s: %s: expected %s, got %s\n' "$mode" "$encoded" "$expected" "$CLASS"
      exit 1
    fi
  done < "$corpus"
  rows=$(awk 'END {print NR}' "$corpus")
  [ "$count" -eq "$rows" ] && [ "$count" -ge 30 ] || { echo 'FAIL corpus row count'; exit 1; }
done
COMPLETES_TRACKERS=$'owner/repo\nother/repo' classify 'Completes: owner/repo#1 other/repo#2'
[ "$CLASS" = completes-malformed ] || { echo 'FAIL mixed trackers configured'; exit 1; }

expect() {
  local want=$1 label=$2 rc=0
  shift 2
  "$@" > "$tmp/output" 2>&1 || rc=$?
  if [ "$rc" -ne "$want" ]; then
    printf 'FAIL %s: expected exit %s, got %s\n' "$label" "$want" "$rc"
    cat "$tmp/output"
    exit 1
  fi
}
contains() {
  grep -qF -- "$1" "$tmp/output" || { printf 'FAIL expected diagnostic: %s\n' "$1"; cat "$tmp/output"; exit 1; }
}
export PR_TITLE='fix: trailers' PR_BODY='Completes: owner/repo#1'
unset COMPLETES_TRACKERS
expect 0 'unset trackers' bash "$check" --pr-env
contains '::warning::COMPLETES_TRACKERS is not set; validating trailer structure only'
COMPLETES_TRACKERS='' expect 0 'empty trackers' bash "$check" --pr-env
contains '::warning::COMPLETES_TRACKERS is not set'
PR_BODY='Refs: x/y#1' expect 1 'structure-only refs' env -u COMPLETES_TRACKERS bash "$check" --pr-env
PR_BODY='Completes: #1' expect 1 'structure-only malformed' env -u COMPLETES_TRACKERS bash "$check" --pr-env
PR_BODY='Completes: owner/repo#1 other/repo#2' expect 1 'structure-only mixed' env -u COMPLETES_TRACKERS bash "$check" --pr-env
PR_TITLE='' expect 2 'empty title' bash "$check" --pr-env
export COMPLETES_TRACKERS=owner/repo
PR_BODY='Completes: #1' expect 1 malformed bash "$check" --pr-env
contains '(bad structure)'
PR_BODY='Refs: owner/repo#1' expect 1 'Refs: owner/repo#1' bash "$check" --pr-env
PR_BODY='Completes: other/repo#1' expect 1 'unknown tracker' bash "$check" --pr-env
contains '(unknown tracker other/repo)'
PR_BODY='Completes: owner/repo#1 other/repo#2' expect 1 'configured mixed plus unknown' bash "$check" --pr-env
contains '(trackers mixed on one line)'
export PR_TITLE="\$(touch $tmp/title)" PR_BODY="- \$(touch $tmp/body) \`touch $tmp/backtick\`"
expect 0 'literal shell text' bash "$check" --pr-env
for f in title body backtick; do
  if [ -e "$tmp/$f" ]; then printf 'FAIL PR text was executed (%s created)\n' "$f" >&2; exit 1; fi
done
printf 'Completes:\towner/repo#1\r\n' > "$tmp/message"
expect 0 'message file' bash "$check" --message-file "$tmp/message"
expect 2 'missing argument' bash "$check" --message-file
expect 2 'extra argument' bash "$check" --pr-env extra
COMPLETES_TRACKERS=$'owner/repo\nother/repo' PR_BODY='Completes: other/repo#1' expect 0 'newline trackers' bash "$check" --pr-env

printf '%s\n' 'Completes: owner/repo#1 other/repo#2' > "$tmp/message"
expect 1 'mixed message unset' env -u COMPLETES_TRACKERS bash "$check" --message-file "$tmp/message"
contains '(trackers mixed on one line)'
COMPLETES_TRACKERS=$'owner/repo\nother/repo' expect 1 'mixed message both allowed' bash "$check" --message-file "$tmp/message"
contains '(trackers mixed on one line)'

git -C "$tmp" init -q
fixture_commit() {
  git -C "$tmp" -c user.name='Test Author' -c user.email='test@example.invalid' -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m "$1"
}
fixture_commit 'fix: start'
base=$(git -C "$tmp" rev-parse HEAD)
fixture_commit $'fix: middle\n\nRefs: owner/repo#1'
middle=$(git -C "$tmp" rev-parse HEAD)
fixture_commit 'fix: end'
(cd "$tmp"; expect 1 'middle commit refs' bash "$check" --range "$base..HEAD")
contains "$middle: refs: Refs: owner/repo#1"
(cd "$tmp"; expect 1 'normal push middle refs' bash "$check" --push "$base" HEAD)
contains "$middle: refs: Refs: owner/repo#1"
expect 2 'unknown flag' bash "$check" --unknown
expect 2 'no arguments' bash "$check"
printf 'fix: message\n\nRefs: o/r#1' > "$tmp/message"
expect 1 'unterminated refs' bash "$check" --message-file "$tmp/message"
printf 'Refs: bad\033[31m\001\177\000\r\n' > "$tmp/message"
expect 1 'sanitized controls' bash "$check" --message-file "$tmp/message"
contains 'Refs: bad?[31m??? (retired trailer)'
(
  cd "$tmp"
  expect 2 'empty range' bash "$check" --range "$base..$base"
  contains "::error::no commits in $base..$base; nothing evaluated"
  expect 2 'invalid range' bash "$check" --range nope..alsonope
  expect 2 'missing revision' bash "$check" --range nosuch..HEAD
  expect 2 'no dots' bash "$check" --range HEAD
  expect 2 'option injection' bash "$check" --range --all..HEAD
  expect 2 'output option injection' bash "$check" --range "--output=$tmp/injected..HEAD"
  [ ! -e "$tmp/injected..HEAD" ] || { echo 'FAIL option injection created output'; exit 1; }
  expect 2 'push before option injection' bash "$check" --push --all HEAD
  expect 2 'push sha option injection' bash "$check" --push HEAD --all
  expect 2 'nonexistent push tip' bash "$check" --push "$base" 1111111111111111111111111111111111111111
  if grep -qF 'checked ' "$tmp/output"; then echo 'FAIL nonexistent tip claimed checked'; exit 1; fi
  clean_b=$(printf 'fix: clean B\n' | git -C "$tmp" -c user.name='Test Author' -c user.email='test@example.invalid' commit-tree 'HEAD^{tree}' -p "$base")
  clean_c=$(printf 'fix: clean C\n' | git -C "$tmp" -c user.name='Test Author' -c user.email='test@example.invalid' commit-tree 'HEAD^{tree}' -p "$clean_b")
  expect 0 'normal push clean two commits' bash "$check" --push "$base" "$clean_c"
  contains 'checked 2 commit(s)'
  if grep -qF 'could not be determined' "$tmp/output"; then echo 'FAIL normal push used fallback'; exit 1; fi
  fixture_commit 'fix: clean tip'
  tip=$(git -C "$tmp" rev-parse HEAD)
  # commit-tree makes divergent and merge fixtures without switching branches.
  tree=$(git -C "$tmp" rev-parse 'HEAD^{tree}')
  make_commit() {
    printf '%s\n' "$1" | git -C "$tmp" -c user.name='Test Author' -c user.email='test@example.invalid' -c commit.gpgsign=false commit-tree "$tree" "${@:2}"
  }
  side=$(make_commit $'fix: side\n\nRefs: owner/repo#1' -p "$base")
  expect 1 'non-ancestor push checks sha' bash "$check" --push "$tip" "$side"
  contains "$side: refs:"
  contains "checking $side only"
  expect 0 'zero push checks only tip' bash "$check" --push 0000000000000000000000000000000000000000 "$tip"
  contains "checking $tip only"
  contains 'checked 1 commit(s)'
  expect 0 'root push' bash "$check" --push 0000000000000000000000000000000000000000 "$base"
  contains 'checked 1 commit(s)'
  expect 0 'equal push checks tip' bash "$check" --push "$tip" "$tip"
  merge=$(make_commit 'fix: merge' -p "$tip" -p "$side")
  expect 1 'second parent refs' bash "$check" --range "$tip..$merge"
  malformed=$(make_commit $'fix: malformed\n\nCompletes: #1' -p "$tip")
  expect 1 'range malformed Completes' bash "$check" --range "$tip..$malformed"
)
printf '%s\n' 'PASS trailer corpus and modes'
