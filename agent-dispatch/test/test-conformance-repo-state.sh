#!/usr/bin/env bash
set -euo pipefail
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
c=$here/conformance
work=$(set -eu; scratch=$(mktemp -d "${TMPDIR:-/tmp}/conformance-repo-state.XXXXXX"); [ -n "$scratch" ]; printf '%s\n' "$scratch")
[ -n "$work" ] || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
# Live sockets use a relative bind path to avoid macOS AF_UNIX path limits.
socket_pid=''
cleanup_socket_cases() {
  if [ -n "$socket_pid" ]; then
    kill "$socket_pid" 2>/dev/null || :
    wait "$socket_pid" 2>/dev/null || :
  fi
  rm -rf "$work"
}
trap cleanup_socket_cases EXIT
socket_repo=$work/socket-repo
mkdir "$socket_repo"
git -C "$socket_repo" init -q
printf 'base\n' > "$socket_repo/tracked"
git -C "$socket_repo" add tracked
git -C "$socket_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
state_bin=${IMPL_BIN:-$here/../bin}/repo-state-check
start_socket() {
  (cd "$socket_repo"; exec python3 -c '
import signal,socket,time
signal.alarm(60)
s=socket.socket(socket.AF_UNIX)
s.bind(".git/fsmonitor--daemon.ipc")
s.listen(1)
time.sleep(600)
') &
  socket_pid=$!
  local n=0
  while [ ! -S "$socket_repo/.git/fsmonitor--daemon.ipc" ]; do
    n=$((n + 1))
    [ "$n" -lt 100 ] || return 1
    sleep .05
  done
}
state_snapshot() {
  "$state_bin" snapshot "$socket_repo" "$work/$1" > "$work/snapshot-out" 2> "$work/snapshot-err"
  [ ! -s "$work/snapshot-out" ]
  [ ! -s "$work/snapshot-err" ]
}
start_socket
state_snapshot before
state_snapshot after
"$state_bin" compare "$work/before" "$work/after" > "$work/out" 2> "$work/err"
[ ! -s "$work/out" ]
[ ! -s "$work/err" ]
grep -q $'^socket\t' "$work/before"
! grep -q $'^unsafe\t' "$work/before" || exit 1
echo 'PASS: unchanged live fsmonitor socket is silent'
kill "$socket_pid"
wait "$socket_pid" 2>/dev/null || :
socket_pid=''
rm "$socket_repo/.git/fsmonitor--daemon.ipc"
state_snapshot before
start_socket
state_snapshot after
"$state_bin" compare "$work/before" "$work/after" > "$work/out" 2> "$work/err"
[ ! -s "$work/out" ]
printf 'warning: socket %s/.git/fsmonitor--daemon.ipc: appeared\n' "$socket_repo" > "$work/expected-warning"
cmp "$work/expected-warning" "$work/err"
echo 'PASS: new live fsmonitor socket warns exactly once'
kill "$socket_pid"
wait "$socket_pid" 2>/dev/null || :
socket_pid=''
rm "$socket_repo/.git/fsmonitor--daemon.ipc"
mkfifo "$socket_repo/.git/fsmonitor--daemon.ipc"
"$state_bin" snapshot "$socket_repo" "$work/fifo" > "$work/out" 2> "$work/err"
grep -q 'baseline contains special files' "$work/err"
rc=0
"$state_bin" compare "$work/fifo" "$work/fifo" > "$work/out" 2> "$work/err" || rc=$?
[ "$rc" = 2 ]
printf 'nonregular %s/.git/fsmonitor--daemon.ipc: critical\n' "$socket_repo" > "$work/expected-fifo"
cmp "$work/expected-fifo" "$work/out"
[ ! -s "$work/err" ]
echo 'PASS: fsmonitor FIFO remains critical'
python3 - "$c" <<'PY'
import csv
from pathlib import Path
import sys
root = Path(sys.argv[1])
with (root / 'rewrite-map.tsv').open() as f:
    rows = list(csv.DictReader(f, delimiter='\t'))
assert {r['source_test'] for r in rows} >= {'bin/test-repo-state.sh', 'bin/test-repo-state-cli.sh', 'bin/test-repo-state-memory.sh'}
assert rows and set(rows[0]) == {'source_test', 'behaviour', 'scenario_id', 'reason'}
with (root / 'source-allowlist.tsv').open() as f:
    retained = {r['source_test']: r['reason'] for r in csv.DictReader(f, delimiter='\t')}
for row in rows:
    assert all(row.values()), row
    if row['scenario_id'] == row['source_test']:
        assert retained.get(row['source_test']), row
        assert (root.parent.parent / row['source_test']).is_file(), row
    elif row['scenario_id'] != 'dropped':
        assert (root / 'scenarios' / row['scenario_id'] / 'scenario.sh').is_file(), row
for path in list((root / 'scenarios').glob('repo-state-*/scenario.sh')) + list(root.glob('repo-state*fixture.sh')):
    text = path.read_text()
    assert 'lib/' not in text, path
    assert 'repo_state_' not in text, path
PY
export DISPATCH_CONFORMANCE_ROOT="$work/root"
bash "$c/run.sh" --impl "${IMPL_BIN:-$here/../bin}" --out "$work/actual" --only repo-state-
mkdir "$work/expected"
for dir in "$c"/goldens/repo-state-*; do
  [ -d "$dir" ] || { echo 'FAIL: repo-state goldens absent'; exit 1; }
  ln -s "$dir" "$work/expected/${dir##*/}"
done
python3 - "$work/actual" <<'PY'
from pathlib import Path
import sys
for path in Path(sys.argv[1]).iterdir():
    if path.is_dir():
        assert (path / 'rc').read_text().strip() == '0', (path.name, (path / 'stderr').read_text())
        assert 'PASS:' in (path / 'stdout').read_text(), path.name
        assert not (path / 'argv').read_text(), path.name
PY
bash "$c/compare.sh" "$work/expected" "$work/actual"
grep -qx 'PASS: case_relative_repo' "$work/actual/repo-state-cli-relative-repo/stdout"
# Publish case tokens only after every observation matches its golden.
for dir in "$work/actual"/*; do
  grep -E '^(PASS:|hostile metadata types PASS$)' "$dir/stdout"
done
echo 'PASS: repo-state public-command rewrite and complete mapping'
