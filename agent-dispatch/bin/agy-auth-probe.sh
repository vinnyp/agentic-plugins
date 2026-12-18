#!/usr/bin/env bash
# Runtime launches use worker-env's agent allowlist and runtime login names.
# CODING_DISPATCH_PASS_ENV adds names; CODING_DISPATCH_PASS_ENV_GATE stays gate-only.
# See docs/commands.md for the explicit full-environment escape hatch.
# Invalid environment configuration returns 3; unusable scrub tooling fails closed.
# Source-able agy OAuth freshness probe; retains successful output for model checks.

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

agy_auth_probe() {
  local env_rc=0
  CODING_DISPATCH_PASS_ENV_GATE='' worker_env_init || env_rc=$?
  [ "$env_rc" -eq 0 ] || return 3
  worker_env_prefix agent --runtime agy || return 3

  AGY_AUTH_PROBE_OUTPUT=""
  local agy_bin="${AGY_BIN:-agy}"
  local output rc timeout_bin output_file

  timeout_bin=""
  timeout_bin=$(dispatch_timeout_bin) || timeout_bin=""

  output_file="$(mktemp)" || return 2
  if [ -n "$timeout_bin" ]; then
    ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$timeout_bin" -k 2s 5s "$agy_bin" models </dev/null >"$output_file" 2>&1
    rc=$?
  else
    printf '%s\n' 'agy auth probe: no timeout binary — probe is unbounded; no perl helper was usable either' >&2
    ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$agy_bin" models </dev/null >"$output_file" 2>&1
    rc=$?
  fi
  output="$(cat "$output_file")"
  rm -f "$output_file"

  if [ "$rc" -eq 0 ]; then
    # shellcheck disable=SC2034  # consumed by sourcing callers
    AGY_AUTH_PROBE_OUTPUT="$output"
    printf '%s\n' 'agy auth probe healthy' >&2
    return 0
  fi

  if [ "$rc" -eq 124 ]; then
    printf '%s\n' 'agy auth probe timed out — proceeding' >&2
    return 2
  fi

  if printf '%s\n' "$output" | grep -qiE 'sign in to|not logged into antigravity|launch the cli without arguments|invalid_grant|oauth2|cannot fetch token|expired or revoked'; then
    printf '%s\n' "agy authentication required — re-authenticate agy: run \`agy\` and sign in" >&2
    return 7
  fi

  if printf '%s\n' "$output" | grep -qiE 'dial|connection refused|no such host|network|timeout|temporar|unreachable|EOF'; then
    printf '%s\n' 'agy auth probe inconclusive: network error — proceeding' >&2
    return 2
  fi

  printf '%s\n' 'agy auth probe inconclusive — proceeding' >&2
  return 2
}
