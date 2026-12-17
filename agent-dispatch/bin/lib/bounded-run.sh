# shellcheck shell=bash disable=SC2034
# bounded_run LIMIT GRACE COMMAND [ARG...]: seconds, 0 disables LIMIT.
# Sets bounded_pid and bounded_timed_out; caller sets bounded_signal=1 to stop.
bounded_stop() {
  local bounded_grace=$1 bounded_start=$SECONDS
  kill -TERM -- "-$bounded_pid" 2>/dev/null || return 0
  while kill -0 -- "-$bounded_pid" 2>/dev/null; do
    if [ $((SECONDS-bounded_start)) -gt "$bounded_grace" ]; then
      kill -KILL -- "-$bounded_pid" 2>/dev/null || :
      return 0
    fi
    sleep 0.1
  done
}
bounded_run() {
  local bounded_limit=$1 bounded_grace=$2 bounded_start=$SECONDS
  local bounded_nap=0.02 bounded_n=0 bounded_monitor=0 bounded_rc=0
  shift 2
  bounded_timed_out=0
  case $- in *m*) bounded_monitor=1;; esac
  set -m
  ( set +m; trap - INT TERM; "$@" ) </dev/null &
  bounded_pid=$!
  [ "$bounded_monitor" = 1 ] || set +m
  while kill -0 "$bounded_pid" 2>/dev/null; do
    if [ "${bounded_signal:-0}" = 1 ]; then bounded_stop "$bounded_grace"; break; fi
    if [ "$bounded_limit" -gt 0 ] && [ $((SECONDS-bounded_start)) -gt "$bounded_limit" ]; then
      if kill -0 -- "-$bounded_pid" 2>/dev/null; then
        bounded_timed_out=1
        bounded_stop "$bounded_grace"
      fi
      break
    fi
    bounded_n=$((bounded_n+1))
    [ "$bounded_n" -lt 25 ] || bounded_nap=0.2
    sleep "$bounded_nap"
  done
  { wait "$bounded_pid"; } 2>/dev/null || bounded_rc=$?
  bounded_pid=
  return "$bounded_rc"
}
