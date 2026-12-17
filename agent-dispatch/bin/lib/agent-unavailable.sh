# shellcheck shell=bash
# Shared capacity and limit diagnostic matcher. Sourced, not executed.
AGENT_UNAVAILABLE_RE='at capacity|overloaded|resource.?exhausted|too many requests|(http|status|error)[^a-z0-9]{0,12}429([^0-9]|$)|rate.?limit(ed)?|usage limit|quota (exceeded|reached)'

agent_unavailable_match() {
  local f line
  for f in "$@"; do
    [ -f "$f" ] || continue
    if line="$(awk 'BEGIN { prompt=ENVIRON["AGENT_UNAVAILABLE_PROMPT"]; if (prompt != "") while ((getline p < prompt) > 0) if (p != "") echo[p]=1 } !($0 in echo)' < "$f" | grep -iaE "$AGENT_UNAVAILABLE_RE")"; then
      printf '%s\n' "$line" | tail -n 1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c1-200
      return 0
    fi
  done
  return 1
}

# Only the header identifies the session whose completion can prove a limit.
agent_unavailable_proof() (
  set -o pipefail
  local id files log
  id=$(awk '
    /^OpenAI Codex v/ && !seen { seen=1; next }
    seen && /^--------$/ { block++; if (block == 2) { if (count == 1) print id; exit }; next }
    seen && block == 1 && /^session id: / { id=substr($0,13); count++ }
  ' "$1" 2>/dev/null) || return 1
  printf '%s\n' "$id" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || return 1
  files=$(find "${CODEX_HOME:-$HOME/.codex}/sessions/." -type f -name "rollout-*-$id.jsonl" -print 2>/dev/null) || return 1
  [ -n "$files" ] || return 1
  [ "$(printf '%s\n' "$files" | wc -l | tr -d ' ')" = 1 ] || return 1
  log=$files
  cat "$log" 2>/dev/null | jq -Rren '
    reduce inputs as $line ({last:null, valid:false};
      ($line | try {event:fromjson, valid:true} catch {event:null, valid:false}) as $parsed |
      $parsed.event as $event | .valid=$parsed.valid |
      if (try $event.type catch null) == "event_msg" and (try $event.payload.type catch null) == "task_complete"
      then .last=$event.payload else . end) |
    select(.valid) | .last.error |
    .codex_error_info as $kind |
    select((($kind | type) == "string" and
      (["server_overloaded","usage_limit_exceeded","rate_limit_exceeded",
        "policy_capacity_unavailable","flex_unavailable"] | index($kind)) != null)
      or (($kind | type) == "object" and
        $kind == {"response_too_many_failed_attempts":{"http_status_code":429}})) |
    (if (.message | type) == "string" then .message else "" end) |
    gsub("[[:space:]]+"; " ") | sub("^ +"; "") | sub(" +$"; "") |
    if . == "" then ($kind | if type == "string" then . else keys[0] end) else . end |
    .[0:200]
  ' 2>/dev/null
)
