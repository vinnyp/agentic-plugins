#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=agent-dispatch/test/conformance/repo-state-fixture.sh
source "$(cd "$(dirname "$0")/../.." && pwd)/repo-state-fixture.sh"
# shellcheck source=agent-dispatch/test/conformance/repo-state-cli-fixture.sh
source "$(cd "$(dirname "$0")/../.." && pwd)/repo-state-cli-fixture.sh"
export CASE_MODE=timeout
set -eu; setup_mode
declare d rc arg
fixture; d=$(outdir)
printf '%s\n' 'repo-state-check: snapshot: <repo> must be an absolute path' > "$d/expected.err"
for arg in . ""; do
  cli snapshot "$R" "$d/file"
  [ "$(first_line "$d/file")" = repo ] || fail 'valid seed missing'
  rc=0
  (cd "$R"; cli snapshot "$arg" "$d/file") 2> "$d/relative.err" || rc=$?
  [ "$rc" = 64 ] || fail "non-absolute repo expected 64, got $rc"
  cmp -s "$d/expected.err" "$d/relative.err" || fail 'non-absolute repo diagnostic differs'
  [ "$(first_line "$d/file")" = unreadable ] || fail 'non-absolute repo left stale snapshot'
  survivors; no_state_dir "$d"; no_bound_dir
done
rc=0
cli snapshot "$R" "$d/file" || rc=$?
[ "$rc" = 0 ] || fail "absolute repo expected 0, got $rc"
[ "$(first_line "$d/file")" = repo ] || fail 'absolute snapshot missing'
survivors; no_state_dir "$d"; no_bound_dir
rc=0
cli snapshot "$d/nope" "$d/file" 2> "$d/missing.err" || rc=$?
[ "$rc" = 3 ] || fail "missing absolute repo expected 3, got $rc"
[ "$(first_line "$d/file")" = unreadable ] || fail 'missing repo left stale snapshot'
grep -Fq 'repo-state-check: snapshot could not complete (status 3)' "$d/missing.err" || fail 'missing repo diagnostic absent'
! grep -Fq 'must be an absolute path' "$d/missing.err" || fail 'missing absolute repo got the relative-path message'
mkdir "$d/dirfile"
rc=0
cli snapshot relative "$d/dirfile" 2> /dev/null || rc=$?
[ "$rc" = 3 ] || fail "relative repo with unusable file expected 3, got $rc"
survivors; no_state_dir "$d"; no_bound_dir
echo "PASS: case_relative_repo"
