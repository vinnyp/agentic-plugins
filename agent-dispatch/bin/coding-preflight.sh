#!/usr/bin/env bash
# Runtime launches use worker-env's agent allowlist and runtime login names.
# CODING_DISPATCH_PASS_ENV adds names; CODING_DISPATCH_PASS_ENV_GATE stays gate-only.
# See docs/commands.md for the explicit full-environment escape hatch.
# Invalid environment configuration returns 2; unusable scrub tooling fails closed.
# coding-preflight.sh — deterministic readiness check for a coding-dispatch agent.
#
# Usage: coding-preflight.sh <codex|agy>
# Emits KEY=VALUE contract lines on stdout; human notes on stderr.
# Exit 0 = ready (last line is PREFLIGHT=ok); non-zero = not ready (reason given).
#
# Run ONCE when the user opts into a coding agent ("use codex for coding" /
# "use agy for coding"), before delegating any task. Deterministic on purpose, and
# kept out of token-heavy inline prompt blocks.
set -uo pipefail

# Resolve through symlinks so a ~/.local/bin symlink still finds sibling helpers
# in the real checkout bin/ (BASH_SOURCE is the symlink path otherwise).
_src="${BASH_SOURCE[0]}"
while [ -L "$_src" ]; do
  _dir="$(cd -P "$(dirname "$_src")" && pwd)"
  _src="$(readlink "$_src")"
  case "$_src" in /*) ;; *) _src="$_dir/$_src" ;; esac
done
SCRIPT_DIR="$(cd -P "$(dirname "$_src")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/agy-models.sh"
agent="${1:-}"
note() { printf '%s\n' "$*" >&2; }
fail() { printf 'PREFLIGHT=error: %s\n' "$1"; note "✗ ${agent:-?} preflight: $1"; exit 1; }

[ -r "$SCRIPT_DIR/lib/worker-env.sh" ] || fail "broken install: worker-env.sh is unreadable"
[ -r "$SCRIPT_DIR/lib/scrub-env.pl" ] || fail "broken install: scrub-env.pl is unreadable"
# shellcheck source=lib/worker-env.sh
. "$SCRIPT_DIR/lib/worker-env.sh"
env_rc=0
CODING_DISPATCH_PASS_ENV_GATE='' worker_env_init || env_rc=$?
case "$env_rc" in
  0) ;;
  2) printf '%s\n' 'PREFLIGHT=error: invalid environment configuration'; note 'invalid environment configuration'; exit 2 ;;
  *) fail 'environment initialization failed' ;;
esac

case "$agent" in
  codex)
    bin="$(command -v codex || true)"
    [ -z "$bin" ] && [ -x "$HOME/.local/bin/codex" ] && bin="$HOME/.local/bin/codex"
    [ -z "$bin" ] && fail "codex binary not found (PATH or ~/.local/bin)"
    # Nesting guard: never delegate to codex from inside a codex sandbox.
    if [ -n "${CODEX_SANDBOX:-}" ] || [ -n "${CODEX_SESSION_ID:-}" ]; then
      fail "already inside a codex sandbox — do not nest; finish locally"
    fi
    worker_env_prefix agent --runtime codex || fail 'environment prefix failed'
    ver="$(${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$bin" --version 2>/dev/null | head -1)"
    auth="$(${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$bin" login status 2>&1 | head -1)"
    case "$auth" in *"Logged in"*) : ;; *) fail "codex not logged in ($auth) — run: codex login" ;; esac
    if [ "${CODING_PREFLIGHT_CODEX_PROBE:-}" = 0 ]; then
      echo "CODEX_EXEC_PROBE=skipped"
      note "codex exec probe: skipped (CODING_PREFLIGHT_CODEX_PROBE=0)"
    else
      # shellcheck disable=SC1091
      . "$SCRIPT_DIR/codex-exec-probe.sh"
      probe_pid=""
      probe_out=""
      _probe_cancel() {
        trap '' INT TERM HUP
        [ -n "$probe_pid" ] || probe_pid=$(jobs -r -p)
        [ -z "$probe_pid" ] || { kill -TERM "$probe_pid" 2>/dev/null; wait "$probe_pid" 2>/dev/null; }
        [ -z "$probe_out" ] || rm -f "$probe_out"
        exit "$1"
      }
      trap '_probe_cancel 130' INT
      trap '_probe_cancel 143' TERM
      trap '_probe_cancel 129' HUP
      trap '[ -z "${probe_out:-}" ] || rm -f "$probe_out"' EXIT
      if ! probe_out="$(mktemp "${TMPDIR:-/tmp}/codex-probe-out.XXXXXX")" || [ -z "$probe_out" ]; then
        probe_out=""
        trap - INT TERM HUP EXIT
        echo "CODEX_EXEC_PROBE=inconclusive"
        note "codex exec probe inconclusive, proceeding: cannot create probe output file"
      else
        CODEX_BIN="$bin" _codex_exec_probe_run >"$probe_out" 2>&2 &
        probe_pid=$!
        wait "$probe_pid"
        probe_rc=$?
        probe_pid=""
        CODEX_EXEC_PROBE_REASON="$(tail -n 1 "$probe_out")"
        [ -n "$CODEX_EXEC_PROBE_REASON" ] || CODEX_EXEC_PROBE_REASON="codex exec probe terminated (rc=$probe_rc)"
        rm -f "$probe_out"
        trap - INT TERM HUP EXIT
        case "$probe_rc" in
          0) echo "CODEX_EXEC_PROBE=ok" ;;
          2) echo "CODEX_EXEC_PROBE=inconclusive"; note "codex exec probe inconclusive, proceeding: $CODEX_EXEC_PROBE_REASON" ;;
          *) fail "$CODEX_EXEC_PROBE_REASON" ;;
        esac
      fi
    fi
    # Model + reasoning effort inherit from ~/.codex/config.toml; never pin -m / -c.
    model="$(grep -E '^[[:space:]]*model[[:space:]]*=' "$HOME/.codex/config.toml" 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*"?([^"]+)"?.*/\1/')"
    [ -z "$model" ] && model="codex default"
    echo "CODING_AGENT=codex"
    echo "CODING_BIN=$bin"
    echo "CODING_MODEL=$model"
    echo "CODING_INVOKE=codex exec --dangerously-bypass-approvals-and-sandbox -C <dir> -   (prompt on stdin)"
    echo "PREFLIGHT=ok"
    note "✓ codex ready — $ver, model: $model, $auth"
    ;;
  agy)
    bin="$(command -v agy || true)"
    [ -z "$bin" ] && [ -x "$HOME/.local/bin/agy" ] && bin="$HOME/.local/bin/agy"
    [ -z "$bin" ] && fail "agy binary not found (PATH or ~/.local/bin)"
    # Best-effort nesting guard (agy session markers, if present).
    if [ -n "${ANTIGRAVITY_SESSION:-}" ] || [ -n "${AGY_SESSION_ID:-}" ]; then
      fail "already inside an agy session — do not nest; finish locally"
    fi
    # shellcheck disable=SC1091  # dynamic source path ($SCRIPT_DIR); resolved at runtime
    . "$SCRIPT_DIR/agy-auth-probe.sh"
    AGY_BIN="$bin" agy_auth_probe
    auth_rc=$?
    case "$auth_rc" in
      0)
        agy_model="${AGY_MODEL:-$AGY_MODEL_CODING_DEFAULT}"
        model_rc=0
        agy_model_present "$AGY_AUTH_PROBE_OUTPUT" "$agy_model" || model_rc=$?
        case "$model_rc" in
          0) echo "AGY_MODEL_CHECK=ok" ;;
          1) fail "agy model '$agy_model' (coding) not offered by installed agy — update $SCRIPT_DIR/lib/agy-models.sh (or your AGY_MODEL override); run 'agy models' for current IDs" ;;
          2) echo "AGY_MODEL_CHECK=skipped:unparseable models"; note "unparseable agy models — skipping model check" ;;
          *) echo "AGY_MODEL_CHECK=skipped:rc=$model_rc" ;;
        esac
        ;;
      2) echo "AGY_MODEL_CHECK=skipped:inconclusive auth"; note "⚠ agy auth probe inconclusive — skipping model check; proceeding" ;;
      7) fail "agy not signed in — run: agy (launch once to sign in)" ;;
      *) fail "agy auth probe failed unexpectedly (rc=$auth_rc)" ;;
    esac
    # Prompt-form version-drift probe: agy 1.1.22
    # validates bare stdin as the working headless form. Re-check that exact form
    # against the installed binary before trusting a dispatch.
    # shellcheck disable=SC1091  # dynamic source path ($SCRIPT_DIR); resolved at runtime
    . "$SCRIPT_DIR/agy-print-form-probe.sh"
    AGY_BIN="$bin" agy_print_form_probe
    form_rc=$?
    case "$form_rc" in
      0) : ;;
      2) note "⚠ agy prompt-form probe could not run — proceeding" ;;
      *) fail "agy prompt-form probe failed — bare stdin did not round-trip the sentinel (agy may be broken or the invocation form drifted)" ;;
    esac
    echo "CODING_AGENT=agy"
    echo "CODING_BIN=$bin"
    echo "CODING_MODEL=${AGY_MODEL:-$AGY_MODEL_CODING_DEFAULT}"
    echo "CODING_INVOKE=agy --model ${AGY_MODEL:-$AGY_MODEL_CODING_DEFAULT} < brief   (prompt on bare stdin; use coding-dispatch.sh for the final DISPATCH_RESULT verdict; the worker marker alone is not success)"
    echo "PREFLIGHT=ok"
    note "✓ agy ready + authed — $bin"
    ;;
  *)
    printf 'PREFLIGHT=error: unknown agent %q (use: codex|agy)\n' "${agent:-}"
    note "usage: coding-preflight.sh <codex|agy>"
    exit 2
    ;;
esac
