#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
filter_stderr() {
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$1" > "$1.filtered" || fail 'stderr: filter'
  mv "$1.filtered" "$1" || fail 'stderr: replace captured file'
}
assert_same() {
  cmp "$1" "$2" || {
    od -c "$1" >&2
    od -c "$2" >&2
    fail "$3"
  }
}
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work=$(set -eu; scratch=$(mktemp -d "${TMPDIR:-/tmp}/repo-state-sockets.XXXXXX"); [ -n "$scratch" ] || fail 'scratch: empty temporary directory'; printf '%s\n' "$scratch")
[ -n "$work" ] || fail 'scratch: empty path'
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
    [ "$n" -lt 400 ] || fail 'socket: bind readiness timeout'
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
  local snapshot_rc=0
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/$1" > "$case_dir/snapshot-out" 2> "$case_dir/snapshot-err" || snapshot_rc=$?
  filter_stderr "$case_dir/snapshot-err"
  [ "$snapshot_rc" = 0 ] || fail "snapshot $1: exit $snapshot_rc"
  if [ -s "$case_dir/snapshot-out" ] || [ -s "$case_dir/snapshot-err" ]; then
    cat "$case_dir/snapshot-out" "$case_dir/snapshot-err" >&2
    fail "snapshot $1: unexpected output"
  fi
  if [ "${2:-readable}" = readable ]; then
    ! grep -q $'^tree\t[^\t]*\tunreadable$' "$case_dir/$1" || fail "snapshot $1: unreadable tree"
  fi
}
state_compare() {
  rc=0
  "$interpreter" "$state_bin" compare "$case_dir/before" "$case_dir/after" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  filter_stderr "$case_dir/err"
  [ "$rc" = "$1" ] || {
    cat "$case_dir/out" "$case_dir/err" >&2
    fail "compare: expected $1, got $rc"
  }
}
case_number=0
for interpreter in "$BASH" /bin/bash; do
  [ -x "$interpreter" ] || continue
  iteration_path=$PATH
  if [ "$interpreter" = /bin/bash ]; then
    mkdir -p "$work/bash32-$case_number"
    ln -s /bin/bash "$work/bash32-$case_number/bash"
    PATH="$work/bash32-$case_number:$PATH"
    if [ "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ]; then
      [ "$(bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ] || fail 'Bash 3.2: PATH shim not effective'
    else
      echo 'NOTE: /bin/bash is not 3.x; skipping Bash 3.x assertion'
    fi
  fi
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
  [ ! -s "$case_dir/out" ] && [ ! -s "$case_dir/err" ] || fail 'unchanged socket: stdout or stderr not empty'
  grep -q $'^socket\t' "$case_dir/before" || fail 'unchanged socket: missing socket record'
  ! grep -q $'^unsafe\t' "$case_dir/before" || fail 'unchanged socket: unexpected unsafe record'
  echo 'PASS: unchanged live fsmonitor socket is silent'

  # The socket-only pre-sweep must retain the timeout advice.
  mkdir "$case_dir/slow"
  real_git=$(command -v git)
  cat > "$case_dir/slow/git" <<'SHIM'
#!/bin/bash
case " $* " in
  *' --show-toplevel '*|*' --absolute-git-dir '*|*' --git-common-dir '*) exec /bin/sleep 30 ;;
esac
exec "$REAL_SOCKET_GIT" "$@"
SHIM
  chmod +x "$case_dir/slow/git"
  rc=0
  REAL_SOCKET_GIT=$real_git PATH="$case_dir/slow:$PATH" DISPATCH_SNAPSHOT_TIMEOUT_SECS=1 \
    "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/timeout" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  filter_stderr "$case_dir/err"
  [ "$rc" = 3 ] || fail 'socket-only timeout: exit status'
  grep -q 'raise DISPATCH_SNAPSHOT_TIMEOUT_SECS' "$case_dir/err" || fail 'socket-only timeout: missing timeout advice'
  ! grep -q 'special files found' "$case_dir/err" || fail 'socket-only timeout: false special files advice'
  echo 'PASS: socket-only timeout retains advice'

  mkdir "$case_dir/failed-find"
  real_find=$(command -v find)
  cat > "$case_dir/failed-find/find" <<'SHIM'
#!/bin/bash
"$REAL_SOCKET_FIND" "$@"
exit 1
SHIM
  chmod +x "$case_dir/failed-find/find"
  rc=0
  REAL_SOCKET_FIND=$real_find REAL_SOCKET_GIT=$real_git PATH="$case_dir/failed-find:$case_dir/slow:$PATH" DISPATCH_SNAPSHOT_TIMEOUT_SECS=1 \
    "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/failed-sweep" > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  filter_stderr "$case_dir/err"
  [ "$rc" = 3 ] || fail 'socket-only failed pre-sweep: exit status'
  [ ! -s "$case_dir/out" ] || fail 'socket-only failed pre-sweep: stdout'
  printf 'repo-state-check: snapshot timed out; pre-sweep failed; cause unknown\n' > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'socket-only failed pre-sweep: exact diagnostic'
  ! grep -q 'special files' "$case_dir/err" || fail 'socket-only failed pre-sweep: false special files advice'
  echo 'PASS: socket-only failed pre-sweep reports unknown cause'

  stop_socket
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ] && [ ! -s "$case_dir/err" ] || fail 'disappearing socket: stdout or stderr not empty'
  echo 'PASS: disappearing socket is silent'
  mkfifo "$socket_bind_dir/$socket_name"
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/after" > "$case_dir/out" 2> "$case_dir/err"
  filter_stderr "$case_dir/err"
  state_compare 2
  printf 'nonregular %s/%s: critical\ntree %s: unreadable\n' "$socket_bind_dir" "$socket_name" "$socket_repo" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/out" 'socket replaced by FIFO: critical output'
  [ ! -s "$case_dir/err" ] || fail 'socket replaced by FIFO: stderr not empty'
  rm "$socket_bind_dir/$socket_name"
  echo 'PASS: socket replaced by FIFO is critical'

  # A FIFO alone must make the tree unreadable, independent of find order.
  mkfifo "$socket_bind_dir/fifo-only"
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/fifo-only" > "$case_dir/out" 2> "$case_dir/err"
  filter_stderr "$case_dir/err"
  grep -Fxq "$(printf 'tree\t%s\tunreadable' "$socket_repo")" "$case_dir/fifo-only" || fail 'FIFO only: unreadable tree record'
  grep -Fxq "$(printf 'unsafe\t%s/fifo-only' "$socket_bind_dir")" "$case_dir/fifo-only" || fail 'FIFO only: unsafe record'
  ! grep -q $'^socket\t' "$case_dir/fifo-only" || fail 'FIFO only: unexpected socket record'
  rm "$socket_bind_dir/fifo-only"
  echo 'PASS: FIFO-only snapshot is unreadable and unsafe'

  socket_bind_dir=$socket_repo/.git/info
  socket_name=exclude
  rm -f "$socket_bind_dir/$socket_name"
  state_snapshot before
  start_socket
  state_snapshot after unreadable
  state_compare 1
  printf 'metadata info/exclude: <changed>\ntree %s: unreadable\n' "$socket_repo" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/out" 'hashed metadata socket: exact changes'
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'hashed metadata socket: exact warning'
  grep -Fxq "$(printf 'tree\t%s\tunreadable' "$socket_repo")" "$case_dir/after" || fail 'hashed metadata socket: unreadable tree'
  stop_socket

  socket_bind_dir=$socket_repo/.git/hooks
  socket_name=pre-commit
  printf '#!/bin/sh\nexit 0\n' > "$socket_bind_dir/$socket_name"
  state_snapshot before
  rm "$socket_bind_dir/$socket_name"
  start_socket
  state_snapshot after
  state_compare 2
  printf 'hooks pre-commit: removed\n' > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/out" 'replaced hook socket: exact removal'
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'replaced hook socket: exact warning'
  stop_socket

  socket_name=new-socket
  state_snapshot before
  start_socket
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ] || fail 'new hook socket: stdout not empty'
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'new hook socket: exact warning'
  stop_socket
  echo 'PASS: hashed metadata, replaced hook and new hook sockets match documented verdicts'
  socket_bind_dir=$socket_repo/.git
  socket_name=fsmonitor--daemon.ipc

  state_snapshot before
  start_socket
  state_snapshot after
  state_compare 0
  [ ! -s "$case_dir/out" ] || fail 'new socket: stdout not empty'
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'new socket: exact warning'
  printf '#!/bin/sh\nexit 0\n' > "$socket_repo/.git/hooks/new-hook"
  state_snapshot after
  state_compare 2
  assert_same "$case_dir/expected" "$case_dir/err" 'socket with critical change: exact warning'
  rm "$socket_repo/.git/hooks/new-hook"
  echo 'PASS: socket warning preserves critical exit'

  fifo_name=$'fifo with space\nand\ttab'
  mkfifo "$socket_bind_dir/$fifo_name"
  "$interpreter" "$state_bin" snapshot "$socket_repo" "$case_dir/mixed" > "$case_dir/out" 2> "$case_dir/err"
  filter_stderr "$case_dir/err"
  [ "$(awk -F '\t' '$1=="unsafe" {n++} END {print n+0}' "$case_dir/mixed")" = 1 ] || fail 'mixed socket and FIFO: unsafe record count'
  [ "$(awk -F '\t' '$1=="socket" {n++} END {print n+0}' "$case_dir/mixed")" = 1 ] || fail 'mixed socket and FIFO: socket record count'
  encoded=$(awk -F '\t' '$1=="unsafe" {print $2}' "$case_dir/mixed")
  decoded=${encoded//%09/$'\t'}
  decoded=${decoded//%0A/$'\n'}
  decoded=${decoded//%25/%}
  [ "$decoded" = "$socket_bind_dir/$fifo_name" ] || fail 'mixed socket and FIFO: path round trip'
  printf 'tree\t%s\tunreadable\n' "$socket_repo" > "$case_dir/tree"
  grep -Fxq "$(cat "$case_dir/tree")" "$case_dir/mixed" || fail 'mixed socket and FIFO: missing unreadable tree'
  grep -Fq 'baseline contains special files' "$case_dir/err" || fail 'mixed socket and FIFO: missing baseline warning'
  grep -Fq 'fifo with space' "$case_dir/err" || fail 'mixed socket and FIFO: missing FIFO path'
  ! grep -Fq "$socket_name" "$case_dir/err" || fail 'mixed socket and FIFO: socket listed as unsafe'
  rm "$socket_bind_dir/$fifo_name"
  stop_socket
  echo 'PASS: mixed socket and FIFO classify and round-trip'

  state_snapshot before
  socket_name=$'socket\n\033name'
  start_socket
  state_snapshot after
  state_compare 0
  printf 'warning: socket %s/socket\\x0a\\x1bname: appeared\n' "$socket_bind_dir" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'escaped socket path: exact warning'
  mkdir "$case_dir/fail-escape"
  printf '#!/bin/sh\nexit 1\n' > "$case_dir/fail-escape/perl"
  chmod +x "$case_dir/fail-escape/perl"
  PATH="$case_dir/fail-escape:$PATH" state_compare 3
  printf 'state: compare could not complete (escape failed)\n' > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/out" 'escape failure: exact stdout'
  [ ! -s "$case_dir/err" ] || fail 'escape failure: stderr not empty'
  stop_socket
  echo 'PASS: socket warning escapes newline and ESC and fails closed'

  git -C "$socket_repo" worktree add -qb linked "$case_dir/linked"
  socket_repo=$case_dir/linked
  socket_bind_dir=$(git -C "$socket_repo" rev-parse --absolute-git-dir)
  socket_name=fsmonitor--daemon.ipc
  state_snapshot before
  start_socket
  state_snapshot after
  [ "$(awk -F '\t' '$1=="socket" {n++} END {print n+0}' "$case_dir/after")" = 2 ] || fail 'linked worktree: socket record count'
  state_compare 0
  [ ! -s "$case_dir/out" ] || fail 'linked worktree: stdout not empty'
  printf 'warning: socket %s/%s: appeared\n' "$socket_bind_dir" "$socket_name" > "$case_dir/expected"
  assert_same "$case_dir/expected" "$case_dir/err" 'linked worktree: exact warning'
  stop_socket
  PATH=$iteration_path
  echo 'PASS: linked worktree socket warns byte-for-byte once'
done
