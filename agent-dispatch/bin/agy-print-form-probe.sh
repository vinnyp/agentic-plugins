#!/usr/bin/env bash
# Runtime launches use worker-env's agent allowlist and runtime login names.
# CODING_DISPATCH_PASS_ENV adds names; CODING_DISPATCH_PASS_ENV_GATE stays gate-only.
# See docs/commands.md for the explicit full-environment escape hatch.
# Invalid environment configuration returns 3; unusable scrub tooling fails closed.
# Source-able agy prompt-form version-drift probe. Defines agy_print_form_probe only.
#
# agy 1.1.22 rejects both `agy exec - < prompt` and
# `agy - < prompt`. The validated headless form is now bare stdin:
# `agy < prompt`. This probe checks that exact form against the installed binary
# so version drift is caught before dispatch-worker relies on it.
#
# Every attempt is bounded by a short external timeout: the positional form
# historically hung (#32); no longer reproduces on agy 1.1.15 as of 2026-08-19 —
# the </dev/null + timeout guards stay as cheap hardening against a future
# regression, so an unbounded attempt here could still wedge preflight itself,
# which is exactly the failure this probe exists to prevent.

_probe_source=${BASH_SOURCE[0]}
case "$_probe_source" in */*) _probe_dir=${_probe_source%/*} ;; *) _probe_dir=. ;; esac
# shellcheck disable=SC1091
. "$_probe_dir/lib/timeout-bin.sh"
if ! declare -F worker_env_init >/dev/null; then
  [ -r "$_probe_dir/lib/worker-env.sh" ] || { echo "worker-env: broken install: worker-env.sh is unreadable" >&2; return 3; }
  [ -r "$_probe_dir/lib/scrub-env.pl" ] || { echo "worker-env: broken install: scrub-env.pl is unreadable" >&2; return 3; }
  # shellcheck disable=SC1091
  . "$_probe_dir/lib/worker-env.sh"
fi
unset _probe_source _probe_dir

agy_print_form_probe() {
  local env_rc=0
  CODING_DISPATCH_PASS_ENV_GATE='' worker_env_init || env_rc=$?
  [ "$env_rc" -eq 0 ] || return 3
  worker_env_prefix agent --runtime agy || return 3

  local agy_bin="${AGY_BIN:-agy}"
  # Default calibrated from live agy 1.1.15 single-turn latency (~12-18s observed);
  # 30s is ~2x the worst observed round trip. env override (AGY_FORM_PROBE_TIMEOUT)
  # stays available for a slower environment or a future model. An earlier 10s
  # default was itself the bug — both invocation forms round-trip correctly on
  # agy 1.1.15, they just take longer than 10s to answer.
  local probe_timeout="${AGY_FORM_PROBE_TIMEOUT:-30s}"
  local sentinel="AGY_FORM_PROBE_$$_${RANDOM:-0}"
  local prompt="Reply with exactly this token and nothing else: $sentinel"
  local timeout_bin=""

  if ! command -v "$agy_bin" >/dev/null 2>&1; then
    printf '%s\n' "agy prompt-form probe: '$agy_bin' not on PATH — cannot probe" >&2
    return 2
  fi

  if timeout_bin=$(dispatch_timeout_bin); then
    :
  else
    printf '%s\n' "agy prompt-form probe: no timeout/gtimeout on PATH — SKIPPING (cannot bound the live prompt-form probe; install coreutils); no perl helper was usable either" >&2
    return 2
  fi

  # BARE STDIN FORM — `agy < prompt` (validated against agy 1.1.22).
  local stdin_out stdin_rc stdin_ok=0
  stdin_out="$(printf '%s\n' "$prompt" | ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$timeout_bin" "$probe_timeout" "$agy_bin" 2>&1)"
  stdin_rc=$?
  case "$stdin_out" in *"$sentinel"*) stdin_ok=1 ;; esac
  if [ "$stdin_ok" -eq 1 ]; then
    printf '%s\n' "agy prompt-form probe: bare-stdin form round-trips the sentinel — OK" >&2
    return 0
  else
    printf '%s\n' "agy prompt-form probe: bare-stdin form did NOT round-trip the sentinel (rc=$stdin_rc)" >&2
  fi

  printf '%s\n' "agy prompt-form probe: FAIL CLOSED — bare stdin did not round-trip the sentinel. agy may be broken, misconfigured, or a new version changed the invocation form; do not trust an agy dispatch until this is resolved." >&2
  return 1
}
