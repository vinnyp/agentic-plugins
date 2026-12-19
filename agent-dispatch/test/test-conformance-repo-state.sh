#!/usr/bin/env bash
set -euo pipefail
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
c=$here/conformance
work=$(set -eu; scratch=$(mktemp -d "${TMPDIR:-/tmp}/conformance-repo-state.XXXXXX"); [ -n "$scratch" ]; printf '%s\n' "$scratch")
[ -n "$work" ] || exit 1
work=$(cd "$work" && pwd -P)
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
state_bin=${IMPL_BIN:-$here/../bin}/repo-state-check
start_socket() {
  (cd "$socket_bind_dir"; exec python3 - "$socket_name" <<'PY_SOCKET'
import signal,socket,sys,time
signal.alarm(120)
s=socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
s.listen(1)
time.sleep(120)
PY_SOCKET
  ) &
  socket_pid=$!
  local n=0
  while [ ! -S "$socket_bind_dir/$socket_name" ]; do
    n=$((n + 1))
    [ "$n" -lt 400 ] || return 1
    sleep .05
  done
}
stop_socket() {
  kill "$socket_pid"
  wait "$socket_pid" 2>/dev/null || :
  socket_pid=''
  rm "$socket_bind_dir/$socket_name"
}
state_snapshot() {
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/$1" > "$case_dir/snapshot-out" 2> "$case_dir/snapshot-err" || {
    cat "$case_dir/snapshot-out" "$case_dir/snapshot-err" >&2; return 1;
  }
  if [ -s "$case_dir/snapshot-out" ] || [ -s "$case_dir/snapshot-err" ]; then
    cat "$case_dir/snapshot-out" "$case_dir/snapshot-err" >&2; return 1
  fi
  ! grep -q $'^tree\t[^\t]*\tunreadable$' "$case_dir/$1" || exit 1
}
state_compare() {
  rc=0
  "$interpreter" "$state_bin" compare "$case_dir/before" "$case_dir/after" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  [ "$rc" = "$1" ] || {
    cat "$case_dir/out" "$case_dir/err" >&2
    printf 'FAIL: compare expected %s, got %s\n' "$1" "$rc" >&2
    return 1
  }
}
case_number=0
for interpreter in "$BASH" /bin/bash; do
  [ -x "$interpreter" ] || continue
  case_number=$((case_number + 1))
  case_dir=$work/$case_number
  socket_repo=$case_dir/repo
  mkdir -p "$socket_repo"
  git -C "$socket_repo" init -q
  printf 'base\n' > "$socket_repo/tracked"
  git -C "$socket_repo" add tracked
  git -C "$socket_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  socket_bind_dir=$socket_repo/.git
  socket_name=fsmonitor--daemon.ipc
  start_socket
  state_snapshot before
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ] && [ ! -s "$case_dir/err" ]
  grep -q $'^socket\t' "$case_dir/before"
  ! grep -q $'^unsafe\t' "$case_dir/before" || exit 1
  echo 'PASS: unchanged live fsmonitor socket is silent'

  # The socket-only pre-sweep must retain the timeout advice.
  mkdir "$case_dir/slow"
  real_git=$(command -v git)
  cat > "$case_dir/slow/git" <<'SHIM'
#!/bin/bash
case " $* " in *' --show-toplevel '*) exec /bin/sleep 30 ;; esac
exec "$REAL_SOCKET_GIT" "$@"
SHIM
  chmod +x "$case_dir/slow/git"
  rc=0
  REAL_SOCKET_GIT=$real_git PATH="$case_dir/slow:$PATH" DISPATCH_SNAPSHOT_TIMEOUT_SECS=1 \
    "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/timeout" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  [ "$rc" = 3 ]
  grep -q 'raise DISPATCH_SNAPSHOT_TIMEOUT_SECS' "$case_dir/err"
  ! grep -q 'special files found' "$case_dir/err" || exit 1
  echo 'PASS: socket-only timeout retains advice'

  stop_socket
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ] && [ ! -s "$case_dir/err" ]
  echo 'PASS: disappearing socket is silent'
  mkfifo "$socket_bind_dir/$socket_name"
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/after" > "$case_dir/out" 2> "$case_dir/err"
  state_compare 2
  printf 'nonregular %s/%s: critical\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  grep -Fxq "$(cat "$case_dir/expected")" "$case_dir/out"
  [ ! -s "$case_dir/err" ]
  rm "$socket_bind_dir/$socket_name"
  echo 'PASS: socket replaced by FIFO is critical'

  state_snapshot before
  start_socket
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ]
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  cmp "$case_dir/expected" "$case_dir/err"
  printf '#!/bin/sh\nexit 0\n' > "$socket_repo/.git/hooks/new-hook"
  state_snapshot after
  state_compare 2
  cmp "$case_dir/expected" "$case_dir/err"
  rm "$socket_repo/.git/hooks/new-hook"
  echo 'PASS: socket warning preserves critical exit'

  fifo_name=$'fifo with space\nand\ttab'
  mkfifo "$socket_bind_dir/$fifo_name"
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/mixed" > "$case_dir/out" 2> "$case_dir/err"
  [ "$(awk -F '\t' '$1=="unsafe" {n++} END {print n+0}' "$case_dir/mixed")" = 1 ]
  [ "$(awk -F '\t' '$1=="socket" {n++} END {print n+0}' "$case_dir/mixed")" = 1 ]
  encoded=$(awk -F '\t' '$1=="unsafe" {print $2}' "$case_dir/mixed")
  decoded=${encoded//%09/$'\t'}
  decoded=${decoded//%0A/$'\n'}
  decoded=${decoded//%25/%}
  [ "$decoded" = "$socket_bind_dir/$fifo_name" ]
  printf 'tree\t%s\tunreadable\n' "$socket_repo" > "$case_dir/tree"
  grep -Fxq "$(cat "$case_dir/tree")" "$case_dir/mixed"
  grep -Fq 'baseline contains special files' "$case_dir/err"
  grep -Fq 'fifo with space' "$case_dir/err"
  ! grep -Fq "$socket_name" "$case_dir/err" || exit 1
  rm "$socket_bind_dir/$fifo_name"
  stop_socket
  echo 'PASS: mixed socket and FIFO classify and round-trip'

  state_snapshot before
  socket_name=$'socket\n\033name'
  start_socket
  state_snapshot after
  state_compare 0
  printf 'warning: socket %s/socket\\x0a\\x1bname: appeared\n' "$socket_bind_dir" > "$case_dir/expected"
  cmp "$case_dir/expected" "$case_dir/err"
  mkdir "$case_dir/fail-escape"
  printf '#!/bin/sh\nexit 1\n' > "$case_dir/fail-escape/perl"
  chmod +x "$case_dir/fail-escape/perl"
  PATH="$case_dir/fail-escape:$PATH" state_compare 3
  grep -Fxq 'state: compare could not complete (escape failed)' "$case_dir/out"
  ! grep -q 'warning: socket' "$case_dir/err" || exit 1
  stop_socket
  echo 'PASS: socket warning escapes newline and ESC and fails closed'

  git -C "$socket_repo" worktree add -qb linked "$case_dir/linked"
  socket_repo=$case_dir/linked
  socket_bind_dir=$(git -C "$socket_repo" rev-parse --absolute-git-dir)
  socket_name=fsmonitor--daemon.ipc
  state_snapshot before
  start_socket
  state_snapshot after
  [ "$(awk -F '\t' '$1=="socket" {n++} END {print n+0}' "$case_dir/after")" = 2 ]
  state_compare 0
  [ ! -s "$case_dir/out" ]
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  cmp "$case_dir/expected" "$case_dir/err"
  stop_socket
  echo 'PASS: linked worktree socket warns byte-for-byte once'
done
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
