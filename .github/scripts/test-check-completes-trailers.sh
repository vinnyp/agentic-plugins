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
while IFS=$'\t' read -r encoded expected; do
  printf -v line '%b' "$encoded"
  classify "$line"
  if [ "$CLASS" != "$expected" ]; then
    printf 'FAIL corpus: %s: expected %s, got %s\n' "$encoded" "$expected" "$CLASS"
    exit 1
  fi
done < "$here/testdata/completes-trailer-corpus.tsv"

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
export PR_TITLE='fix: trailers' PR_BODY='Completes: owner/repo#1'
unset COMPLETES_TRACKERS
expect 0 'unset trackers' bash "$check" --pr-env
grep -qF '::warning::COMPLETES_TRACKERS is not set; validating trailer structure only' "$tmp/output"
COMPLETES_TRACKERS='' expect 0 'empty trackers' bash "$check" --pr-env
export COMPLETES_TRACKERS=owner/repo
PR_BODY='Completes: #1' expect 1 malformed bash "$check" --pr-env
PR_BODY='Refs: owner/repo#1' expect 1 'Refs: owner/repo#1' bash "$check" --pr-env
PR_BODY='Completes: other/repo#1' expect 1 'unknown tracker' bash "$check" --pr-env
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

git -C "$tmp" init -q
fixture_commit() {
  git -C "$tmp" -c user.name='Test Author' -c user.email='test@example.invalid' -c core.hooksPath=/dev/null commit -q --allow-empty -m "$1"
}
fixture_commit 'fix: start'
base=$(git -C "$tmp" rev-parse HEAD)
fixture_commit $'fix: middle\n\nRefs: owner/repo#1'
middle=$(git -C "$tmp" rev-parse HEAD)
fixture_commit 'fix: end'
(cd "$tmp"; expect 1 'middle commit refs' bash "$check" --range "$base..HEAD")
grep -qF "$middle: refs: Refs: owner/repo#1" "$tmp/output"
printf '%s\n' 'PASS trailer corpus and modes'
