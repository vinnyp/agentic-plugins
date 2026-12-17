#!/usr/bin/env bash
# shellcheck disable=SC2016
set -eu
BIN=$(cd "$(dirname "$0")" && pwd)
. "$BIN/lib/timeout-bin.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-bounded-run.XXXXXX")
[ -n "$TMP" ] || exit 1
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cases" <<'CASES'
set -u
. "$1/lib/bounded-run.sh"
bounded_signal=0
value=visible
check() {
  [ "$value" = visible ] && [ "$(cat)" = "" ] || return 1
  case $- in *m*) return 9;; esac
  [ "$PWD" = "$original_cwd" ] && shopt -q nullglob
}
original_cwd=$PWD
shopt -s nullglob
bounded_run 2 0 check || exit 1
case $- in *m*) exit 1;; esac
set -m
bounded_run 0 0 check || exit 1
case $- in *m*) :;; *) exit 1;; esac
set +m
[ "$bounded_timed_out" = 0 ] || exit 1
for rc in 124 137; do
  bounded_run 0 0 sh -c "exit $rc"
  [ "$?" = "$rc" ] && [ "$bounded_timed_out" = 0 ] || exit 1
done
# A finished leader must leave its background child alone.
leftover() { sleep 3 & echo $! > "$2/leftover"; }
bounded_run 1 0 leftover "$@"
kill -0 "$(cat "$2/leftover")" || exit 1
sleep 4
# Both generations ignore TERM; the leader exits on TERM in the second case.
for leader in ignore exit; do
  stubborn() {
    if [ "$leader" = ignore ]; then trap '' TERM; else trap 'exit 0' TERM; fi
    ( trap '' TERM; sleep 15 ) &
    echo $! > "$2/child"
    wait
  }
  bounded_run 1 0 stubborn "$@"
  [ "$bounded_timed_out" = 1 ] || exit 1
  # Killed children may remain zombies briefly; they must not be running.
  state=$(ps -o stat= -p "$(cat "$2/child")" 2>/dev/null || :)
  case "$state" in ''|*Z*) :;; *) exit 1;; esac
done
for sig in INT TERM; do
  bounded_signal=0
  trap 'bounded_signal=1' "$sig"
  self_signal() { kill -s "$sig" "$$"; sleep 15; }
  bounded_run 0 0 self_signal
  [ "$bounded_signal" = 1 ] && [ "$bounded_timed_out" = 0 ] || exit 1
  trap - "$sig"
done
# A trap installed after startup can be reset for the command.
bounded_signal=0
trap '' INT
# Bash 3.2 has no BASHPID, so an external child probes the inherited disposition.
bounded_run 2 0 sh -c 'kill -INT $$; exit 9'
[ "$?" = 130 ] || exit 1
CASES
for shell in /bin/bash "$(command -v bash)"; do
  if ! "$(dispatch_timeout_bin)" -k 2 60 "$shell" "$TMP/cases" "$BIN" "$TMP" > "$TMP/output" 2>&1; then
    cat "$TMP/output"; exit 1
  fi
  [ ! -s "$TMP/output" ] || { cat "$TMP/output"; exit 1; }
  "$(dispatch_timeout_bin)" -k 2 10 perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' "$shell" -c '
    . "$1/lib/bounded-run.sh"
    bounded_signal=0
    trap "" INT TERM HUP
    bounded_run 2 0 perl -MPOSIX -e '\''for (SIGINT, SIGTERM, SIGHUP) { sigaction($_, undef, my $action = POSIX::SigAction->new) or die "sigaction"; die "not default" unless $action->handler eq "DEFAULT"; }'\'' || exit 1
  ' bounded-default "$BIN"
  "$(dispatch_timeout_bin)" -k 2 15 perl -e '$SIG{INT}="IGNORE"; exec @ARGV' "$shell" -c '
    . "$1/lib/bounded-run.sh"
    bounded_signal=0
    bounded_run 2 0 perl -MPOSIX -e '\''sigaction(SIGINT, undef, my $action = POSIX::SigAction->new) or die "sigaction"; die "not ignored" unless $action->handler eq "IGNORE";'\'' || exit 1
    bounded_run 2 0 perl -e '\''$SIG{INT}="DEFAULT"; exec @ARGV'\'' perl -MPOSIX -e '\''sigaction(SIGINT, undef, my $action = POSIX::SigAction->new) or die "sigaction"; exit($action->handler eq "DEFAULT" ? 0 : 1)'\'' || exit 1
    bounded_run 1 0 sleep 15
    [ "$bounded_timed_out" = 1 ] || exit 1
    trap '\''bounded_signal=1'\'' TERM
    signal_parent() { kill -TERM "$$"; sleep 15; }
    bounded_run 0 0 signal_parent
    [ "$bounded_signal" = 1 ] && [ "$bounded_timed_out" = 0 ] || exit 1
  ' bounded-inherited "$BIN"
done
echo 'bounded-run PASS'
