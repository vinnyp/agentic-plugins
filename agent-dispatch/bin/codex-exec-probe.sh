#!/usr/bin/env bash
# Runtime launches use worker-env's agent allowlist and runtime login names.
# CODING_DISPATCH_PASS_ENV adds names; CODING_DISPATCH_PASS_ENV_GATE stays gate-only.
# See docs/commands.md for the explicit full-environment escape hatch.
# Invalid environment configuration returns 3; unusable scrub tooling fails closed.
# Source-able shell-tool readiness probe. The last stdout line is the reason;
# diagnostics stay on stderr. Subshell traps cannot overwrite the caller's traps.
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

# _codex_exec_probe_run installs traps and uses non-local dir/child (a brace function
# unwinds locals before the EXIT trap): run it backgrounded or in a subshell only.
# Under preflight a & job starts with SIGINT ignored, so its INT trap is inert there;
# preflight's own INT trap sends TERM instead.
_codex_exec_probe_run() {
  local env_rc=0
  CODING_DISPATCH_PASS_ENV_GATE='' worker_env_init || env_rc=$?
  [ "$env_rc" -eq 0 ] || return 3
  worker_env_prefix agent --runtime codex || return 3

  local codex_bin="${CODEX_BIN:-codex}"
  local probe_timeout="${CODEX_EXEC_PROBE_TIMEOUT-75s}"
  local timeout_bin rc nonce digest digest_bin digest_command cache owner_mode
  dir=""
  child=""
  if ! [[ "$probe_timeout" =~ ^[1-9][0-9]*[smh]?$ ]]; then
    printf '%s\n' "codex exec probe: invalid timeout '$probe_timeout'; using 75s" >&2
    probe_timeout=75s
  fi
  trap '[ -z "${dir:-}" ] || rm -rf "$dir"' EXIT
  # Bash 3.2 can unwind locals before EXIT on a signal: clean up here too.
  trap 'trap "" INT TERM HUP; [ -n "${child:-}" ] || child=$(jobs -r -p); [ -z "${child:-}" ] || { kill -TERM "$child" 2>/dev/null; wait "$child" 2>/dev/null; }; [ -z "${dir:-}" ] || rm -rf "$dir"; exit 130' INT
  trap 'trap "" INT TERM HUP; [ -n "${child:-}" ] || child=$(jobs -r -p); [ -z "${child:-}" ] || { kill -TERM "$child" 2>/dev/null; wait "$child" 2>/dev/null; }; [ -z "${dir:-}" ] || rm -rf "$dir"; exit 143' TERM
  trap 'trap "" INT TERM HUP; [ -n "${child:-}" ] || child=$(jobs -r -p); [ -z "${child:-}" ] || { kill -TERM "$child" 2>/dev/null; wait "$child" 2>/dev/null; }; [ -z "${dir:-}" ] || rm -rf "$dir"; exit 129' HUP
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

  if ! command -v "$codex_bin" >/dev/null 2>&1; then
    printf '%s\n' "codex exec probe: '$codex_bin' not found — cannot probe"
    return 2
  fi
  if timeout_bin=$(dispatch_timeout_bin); then
    :
  else
    printf '%s\n' 'codex exec probe: no timeout/gtimeout — install coreutils to bound the probe; no perl helper was usable either'
    return 2
  fi
  if command -v shasum >/dev/null 2>&1; then
    digest_bin=shasum
  elif command -v sha256sum >/dev/null 2>&1; then
    digest_bin=sha256sum
  else
    printf '%s\n' 'codex exec probe: no shasum/sha256sum — cannot probe'
    return 2
  fi
  case "${XDG_CACHE_HOME:-}" in
    /*) cache="$XDG_CACHE_HOME/agent-dispatch" ;;
    *) cache="$HOME/.cache/agent-dispatch" ;;
  esac
  # Only the agent-dispatch parent needs private creation permissions.
  # shellcheck disable=SC2174
  if ! mkdir -p -m 700 "$cache"; then
    printf '%s\n' 'codex exec probe: cannot create cache directory'
    return 2
  fi
  owner_mode="$(stat -c '%u %a' "$cache" 2>/dev/null)" ||
    owner_mode="$(stat -f '%u %Lp' "$cache")"
  local owner mode
  read -r owner mode <<< "$owner_mode"
  if [ "$owner" != "$(id -u)" ] || ! [[ "$mode" =~ ^[0-7]{3,4}$ ]] ||
     (( (8#$mode & 8#022) != 0 )); then
    printf '%s\n' "codex exec probe: cache must be owned by current user and not group/world-writable; run: chmod 700 '$cache'"
    return 2
  fi
  find "$cache" -name 'codex-probe.*' -type d -mmin +1440 -prune -exec rm -rf {} +
  if ! dir="$(mktemp -d "$cache/codex-probe.XXXXXX")"; then
    printf '%s\n' 'codex exec probe: cannot create probe directory'
    return 2
  fi
  if ! git -C "$dir" init -q; then
    printf '%s\n' 'codex exec probe: cannot initialize probe repository'
    rm -rf "$dir"
    dir=""
    return 2
  fi
  if [ "$digest_bin" = shasum ]; then
    digest_command='shasum -a 256'
  else
    digest_command=sha256sum
  fi
  nonce="CODEX_PROBE_$$_${RANDOM}_${RANDOM}"
  if ! printf '%s\n' "$nonce" > "$dir/nonce.in" ||
     ! printf '%s\n' "Using only your shell tool, run exactly: $digest_command nonce.in > nonce.out" > "$dir/.prompt"; then
    printf '%s\n' 'codex exec probe: cannot write probe inputs'
    rm -rf "$dir"
    dir=""
    return 2
  fi
  if [ "$digest_bin" = shasum ]; then
    digest="$(shasum -a 256 "$dir/nonce.in")" || { rm -rf "$dir"; dir=""; return 2; }
  else
    digest="$(sha256sum "$dir/nonce.in")" || { rm -rf "$dir"; dir=""; return 2; }
  fi
  digest="${digest%% *}"
  worker_env_codex_args
  # A regular file avoids waiting on a leaked helper holding a capture pipe open.
  ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$timeout_bin" -k 10s "$probe_timeout" "$codex_bin" exec ${WORKER_ENV_CODEX_ARGS[@]+"${WORKER_ENV_CODEX_ARGS[@]}"} --dangerously-bypass-approvals-and-sandbox -C "$dir" - < "$dir/.prompt" > "$dir/.probe.out" 2>&1 &
  child=$!
  wait "$child"
  rc=$?
  child=""
  if grep -q 'code-mode host' "$dir/.probe.out"; then
    tail -5 "$dir/.probe.out" >&2
    printf '%s\n' "codex shell tool cannot reach its code-mode host — common after a codex upgrade; run 'codex-code-mode-host --help' once to warm it, and check macOS quarantine/Gatekeeper on the codex cask binaries"
    rm -rf "$dir"
    dir=""
    return 1
  fi
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    tail -5 "$dir/.probe.out" >&2
    printf '%s\n' "codex exec probe timed out after $probe_timeout (rc=$rc) — codex or its shell helper hung; check codex-code-mode-host / Gatekeeper, or raise CODEX_EXEC_PROBE_TIMEOUT"
    rm -rf "$dir"
    dir=""
    return 1
  fi
  if [ -f "$dir/nonce.out" ] && [ "$(awk 'NR == 1 { print $1; exit }' "$dir/nonce.out")" = "$digest" ]; then
    printf '%s\n' 'codex exec probe: shell tool hashed the nonce — OK' >&2
    printf '%s\n' 'codex exec probe: OK'
    rm -rf "$dir"
    dir=""
    return 0
  fi
  tail -5 "$dir/.probe.out" >&2
  if grep -qiE 'usage limit|rate limit(ed)?|too many requests|you.?ve (hit|reached) your|reached (the|your) (usage|rate) limit|quota (exceeded|reached)|resets? (at|in)|try again (after|in|later)|limit will reset' "$dir/.probe.out"; then
    printf '%s\n' "codex exec usage/rate limit (rc=$rc): $(tail -1 "$dir/.probe.out")"
  elif [ "$rc" -ne 0 ]; then
    printf '%s\n' "codex exec failed (rc=$rc): $(tail -1 "$dir/.probe.out")"
  else
    printf '%s\n' "codex shell tool did not execute (rc=$rc)"
  fi
  rm -rf "$dir"
  dir=""
  return 1
}

codex_exec_probe() ( _codex_exec_probe_run )
