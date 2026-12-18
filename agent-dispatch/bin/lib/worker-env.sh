# shellcheck shell=bash
# Public outputs are consumed by the sourcing launcher.
# shellcheck disable=SC2034
# Source once per launcher, add passes/keeps, then initialize before side effects.
_WORKER_ENV_DIR="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=perl-bin.sh
. "$_WORKER_ENV_DIR/perl-bin.sh"
_worker_env_agent_pass=()
_worker_env_gate_pass=()
_worker_env_agent_keep=()
_worker_env_gate_keep=()
_worker_env_initialized=0
_worker_env_sources=()
_worker_env_positions=()

_worker_env_valid() {
  case "$1" in agent|gate) ;; *) return 2 ;; esac
  [[ "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}
_worker_env_add() {
  local kind=$1 scope=$2 name=$3 source=${4:-} i position=1
  case "$scope" in agent|gate) ;; *) echo 'worker-env: usage: scope must be agent or gate' >&2; return 2 ;; esac
  if [ -z "$source" ]; then
    if [ "$kind" = keep ]; then source=keep-$scope
    elif [ "$scope" = gate ]; then source=--pass-env-gate
    else source=--pass-env; fi
  fi
  for ((i=0; i<${#_worker_env_sources[@]}; i++)); do
    if [ "${_worker_env_sources[$i]}" = "$source" ]; then
      position=$(( ${_worker_env_positions[$i]} + 1 )); break
    fi
  done
  _worker_env_sources[i]=$source
  _worker_env_positions[i]=$position
  if ! _worker_env_valid "$scope" "$name"; then
    printf 'worker-env: %s: entry %s is not a valid environment name (letters, digits and underscore, not starting with a digit); pass names, never values\n' "$source" "$position" >&2
    return 2
  fi
  case "$name" in
    CODING_DISPATCH_CHILD_ENV|CODING_DISPATCH_PASS_ENV|CODING_DISPATCH_PASS_ENV_GATE|CODING_DISPATCH_INHERIT_ENV) return 0 ;;
  esac
  case "$kind:$scope" in
    pass:agent) _worker_env_agent_pass+=("$name") ;;
    pass:gate) _worker_env_gate_pass+=("$name") ;;
    keep:agent) _worker_env_agent_keep+=("$name") ;;
    keep:gate) _worker_env_gate_keep+=("$name") ;;
  esac
}
worker_env_add_pass() { _worker_env_add pass "${1:-}" "${2:-}" "${3:-}"; }
worker_env_add_keep() { _worker_env_add keep "${1:-}" "${2:-}" "${3:-}"; }
worker_env_init() {
  [ "$_worker_env_initialized" = 0 ] || return 0
  local name_source scope name names source_names missing='' agent_names='' gate_names=''
  local parsed=()
  case "${CODING_DISPATCH_INHERIT_ENV:-}" in
    ''|0) WORKER_ENV_MODE=allowlist ;;
    1) WORKER_ENV_MODE=inherit ;;
    *) echo 'worker-env: usage: CODING_DISPATCH_INHERIT_ENV must be 0 or 1' >&2; return 2 ;;
  esac
  if [ -z "${DISPATCH_PERL:-}" ]; then
    DISPATCH_PERL=$(dispatch_perl_bin) || { echo 'worker-env: the environment scrub needs a usable Perl with the core modules MIME::Base64 and Digest::SHA; install Perl (brew install perl)' >&2; return 3; }
  fi
  if ! "$DISPATCH_PERL" -MMIME::Base64 -MDigest::SHA -e 'exit 0' >/dev/null 2>&1; then
    echo 'worker-env: the environment scrub needs a usable Perl with the core modules MIME::Base64 and Digest::SHA; install Perl (brew install perl)' >&2
    return 3
  fi
  for scope in agent gate; do
    if [ "$scope" = agent ]; then source_names=${CODING_DISPATCH_PASS_ENV:-}; else source_names=${CODING_DISPATCH_PASS_ENV_GATE:-}; fi
    # read consumes one line; normalize all whitespace first, without globbing.
    source_names=${source_names//$'\n'/ }
    source_names=${source_names//$'\r'/ }
    source_names=${source_names//$'\v'/ }
    source_names=${source_names//$'\f'/ }
    IFS=$' \t\n' read -ra parsed <<< "$source_names"
    for name in ${parsed[@]+"${parsed[@]}"}; do
      if [ "$scope" = agent ]; then name_source=CODING_DISPATCH_PASS_ENV; else name_source=CODING_DISPATCH_PASS_ENV_GATE; fi
      worker_env_add_pass "$scope" "$name" "$name_source" || return 2
    done
  done
  WORKER_ENV_PASS_FIELD=none
  for scope in agent gate; do
    if [ "$scope" = agent ]; then names=(${_worker_env_agent_pass[@]+"${_worker_env_agent_pass[@]}"}); else names=(${_worker_env_gate_pass[@]+"${_worker_env_gate_pass[@]}"}); fi
    for name in ${names[@]+"${names[@]}"}; do
      if ! "$DISPATCH_PERL" -e 'exit(exists $ENV{$ARGV[0]} ? 0 : 1)' "$name"; then
        case " $missing " in *" $name "*) ;; *) printf '▶ pass-env: %s is not set; skipped\n' "$name" >&2; missing="$missing $name" ;; esac
      elif [ "$scope" = agent ]; then agent_names="${agent_names}${name}"$'\n'
      else gate_names="${gate_names}${name}"$'\n'; fi
    done
  done
  if [ "$WORKER_ENV_MODE" = inherit ]; then
    echo '⚠ environment inherited in full (CODING_DISPATCH_INHERIT_ENV=1)' >&2
  else
    local field='' prefix
    for scope in agent gate; do
      prefix=''
      if [ "$scope" = agent ]; then source_names=$agent_names; else source_names=$gate_names; prefix=gate:; fi
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        if [ "$scope" = gate ]; then case $'\n'"$agent_names" in *$'\n'"$name"$'\n'*) continue ;; esac; fi
        field="${field}${field:+,}${prefix}${name}"
      done < <(printf '%s' "$source_names" | LC_ALL=C sort -u)
    done
    WORKER_ENV_PASS_FIELD=${field:-none}
  fi
  _worker_env_initialized=1
}
worker_env_prefix() {
  local scope=${1:-} name
  shift || return 2
  case "$scope" in agent|gate) ;; *) echo 'worker-env: usage: scrub_run <agent|gate> [--runtime R] -- command' >&2; return 2 ;; esac
  [ "$_worker_env_initialized" = 1 ] || { worker_env_init || return "$?"; }
  local options=() names=()
  if [ "${1:-}" = --runtime ]; then options+=(--runtime "${2:-}"); shift 2 || return 2; fi
  [ "$#" -eq 0 ] || return 2
  WORKER_ENV_PREFIX=()
  if [ "$WORKER_ENV_MODE" = inherit ]; then return 0; fi
  names=(${_worker_env_agent_pass[@]+"${_worker_env_agent_pass[@]}"})
  if [ "$scope" = agent ]; then names+=(${_worker_env_agent_keep[@]+"${_worker_env_agent_keep[@]}"}); else names+=(${_worker_env_gate_pass[@]+"${_worker_env_gate_pass[@]}"} ${_worker_env_gate_keep[@]+"${_worker_env_gate_keep[@]}"}); fi
  for name in ${names[@]+"${names[@]}"}; do options+=(--keep "$name"); done
  WORKER_ENV_PREFIX=("$DISPATCH_PERL" "$_WORKER_ENV_DIR/scrub-env.pl" ${options[@]+"${options[@]}"} --)
}
scrub_run() {
  local scope=${1:-}
  shift || return 2
  local runtime=()
  if [ "${1:-}" = --runtime ]; then runtime=(--runtime "${2:-}"); shift 2 || return 2; fi
  [ "${1:-}" = -- ] && [ "$#" -gt 1 ] || return 2
  shift
  worker_env_prefix "$scope" ${runtime[@]+"${runtime[@]}"} || return "$?"
  ${WORKER_ENV_PREFIX[@]+"${WORKER_ENV_PREFIX[@]}"} "$@"
}

# Codex login keys reach the runtime, but must not reach its shell children.
worker_env_codex_args() {
  local key exclude=''
  WORKER_ENV_CODEX_ARGS=()
  [ "$WORKER_ENV_MODE" = allowlist ] || return 0
  for key in OPENAI_API_KEY CODEX_API_KEY; do
    if "$DISPATCH_PERL" -e 'exit(exists $ENV{$ARGV[0]} ? 0 : 1)' "$key"; then
      exclude="${exclude}${exclude:+,}\"${key}\""
    fi
  done
  [ -z "$exclude" ] || WORKER_ENV_CODEX_ARGS=(-c "shell_environment_policy.exclude=[$exclude]")
  return 0
}
