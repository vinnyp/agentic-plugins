# shellcheck shell=bash disable=SC2034
# bounded_run LIMIT GRACE COMMAND [ARG...]: LIMIT and GRACE use whole seconds;
# 0 disables LIMIT. A limit of N stops the command between N and N+2 seconds.
# Sets bounded_pid while running, bounded_stopped and bounded_timed_out (0 or 1).
# Optional bounded_signal_grace overrides GRACE for caller-requested stops.
# Caller initializes bounded_signal=0 and sets it to 1 to request a stop.
# The command reads /dev/null. On a stop or limit, send its group TERM,
# then KILL if it survives GRACE. Send nothing after the command finishes itself.
# INT, TERM and HUP are default only if default when the caller started.
# Bash cannot reset inherited ignored signals. For an external command use:
# perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' COMMAND [ARG...]
# Fall back to the process itself: if its group was never made, it must still stop.
bounded_kill() {
  kill "-$1" -- "-$bounded_pid" 2>/dev/null || kill "-$1" "$bounded_pid" 2>/dev/null
}
bounded_stop() {
  local bounded_grace=$1 bounded_start=$SECONDS bounded_polls=0
  bounded_kill TERM || return 0
  while bounded_kill 0; do
    if [ "${bounded_signal:-0}" = 1 ] && [ "${bounded_signal_grace:-$bounded_grace}" -lt "$bounded_grace" ]; then
      bounded_grace=${bounded_signal_grace:-$bounded_grace}
    fi
    if [ "$bounded_polls" -gt 0 ] || [ $((SECONDS-bounded_start)) -ge "$bounded_grace" ]; then
      # Bound post-KILL polling even when the kernel cannot reap the group.
      [ "$bounded_polls" -gt 0 ] || bounded_kill KILL || return 0
      bounded_polls=$((bounded_polls+1))
      [ "$bounded_polls" -lt 50 ] || return 137
    fi
    sleep 0.1
  done
}
bounded_run() {
  local bounded_limit=$1 bounded_grace=$2 bounded_start=$SECONDS
  local bounded_nap=0.02 bounded_n=0 bounded_monitor=0 bounded_rc=0
  shift 2
  bounded_timed_out=0
  bounded_still_running=0
  bounded_stopped=0
  case $- in *m*) bounded_monitor=1;; esac
  set -m
  # The forked shell can report a harmless setpgid race before the command starts.
  { ( set +m; trap - INT TERM HUP; "$@" ) </dev/null 2>&29 29>&- & } 29>&2 2>/dev/null
  bounded_pid=$!
  [ "$bounded_monitor" = 1 ] || set +m
  # Bash reports a reaped job on stderr at any later command, so hide the whole wait.
  {
  while kill -0 "$bounded_pid" 2>/dev/null; do
    if [ "${bounded_signal:-0}" = 1 ]; then bounded_stopped=1; bounded_stop "${bounded_signal_grace:-$bounded_grace}" || bounded_still_running=1; break; fi
    if [ "$bounded_limit" -gt 0 ] && [ $((SECONDS-bounded_start)) -gt "$bounded_limit" ]; then
      if bounded_kill 0; then
        bounded_stopped=1
        bounded_timed_out=1
        bounded_stop "$bounded_grace" || bounded_still_running=1
      fi
      break
    fi
    bounded_n=$((bounded_n+1))
    [ "$bounded_n" -lt 25 ] || bounded_nap=0.2
    sleep "$bounded_nap"
  done
  if [ "$bounded_still_running" = 1 ] && kill -0 "$bounded_pid" 2>/dev/null; then
    bounded_rc=137
  else
    bounded_still_running=0
    wait "$bounded_pid" || bounded_rc=$?
  fi
  } 2>/dev/null
  [ "$bounded_still_running" = 0 ] || echo "bounded_run: process $bounded_pid is still running after KILL" >&2
  bounded_pid=
  return "$bounded_rc"
}
