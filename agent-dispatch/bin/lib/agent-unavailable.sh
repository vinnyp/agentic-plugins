# shellcheck shell=bash
# Shared capacity and limit diagnostic matcher. Sourced, not executed.
AGENT_UNAVAILABLE_RE='at capacity|overloaded|resource.?exhausted|too many requests|(http|status|error)[^a-z0-9]{0,12}429([^0-9]|$)|rate.?limit(ed)?|usage limit|quota (exceeded|reached)'

# Raw bytes keep locale and PERL_UNICODE from changing terminal sanitization.
worker_text_clean() (
  local input output
  input=/dev/null
  if [ "$1" = line ]; then
    input=$(mktemp "${TMPDIR:-/tmp}/worker-text.XXXXXX") || return 1
    trap 'rm -f "$input"' EXIT
    cat > "$input"
  fi
  if ! command -v perl >/dev/null 2>&1; then
    [ "$1" != line ] || LC_ALL=C tr -cd '\11\40-\176' < "$input" | head -c 200
    return 0
  fi
  if output=$(perl -e '
    binmode STDIN, ":raw"; binmode STDOUT, ":raw";
    my ($mode, $path) = @ARGV;
    my ($text, $bytes);
    if (defined $path) {
      open my $fh, "<:raw", $path or exit 1;
      $bytes = -s $fh;
      my $start = $bytes > 65536 ? $bytes - 65536 : 0;
      seek $fh, $start, 0 or exit 1;
      read($fh, $text, 65536);
    } else { local $/; $text = <STDIN> // ""; }
    $text = join "", $text =~ /(
      [\x00-\x7f] | [\xc2-\xdf][\x80-\xbf]
      | \xe0[\xa0-\xbf][\x80-\xbf]
      | [\xe1-\xec\xee\xef][\x80-\xbf]{2}
      | \xed[\x80-\x9f][\x80-\xbf]
      | \xf0[\x90-\xbf][\x80-\xbf]{2}
      | [\xf1-\xf3][\x80-\xbf]{3}
      | \xf4[\x80-\x8f][\x80-\xbf]{2}
    )/gx;
    $text =~ s/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]//g;
    $text =~ s/\xc2[\x80-\x84\x86-\x9f]//g;
    $text =~ s/\r\n?|\xc2\x85|\xe2\x80[\xa8\xa9]/\n/g;
    if ($mode eq "line") {
      $text =~ s/\n/ /g;
      $text =~ s/^[ \t]+|[ \t]+$//g;
      $text = substr($text, 0, 200);
      # Remove an incomplete UTF-8 suffix without decoding arbitrary bytes.
      $text =~ s/[\xc0-\xdf]$|[\xe0-\xef][\x80-\xbf]{0,1}$|[\xf0-\xf7][\x80-\xbf]{0,2}$//;
      print $text;
      exit;
    }
    $text =~ s/[ \t\n]+$//;
    if ($text !~ /\S/) { print "WORKER_MESSAGE none\n"; exit; }
    if (length($text) > 8000) {
      my $cut = length($text) - 8000;
      my $line_start = substr($text, $cut - 1, 1) eq "\n";
      $text = substr($text, $cut);
      $text =~ s/^[^\n]*\n// if !$line_start && $text =~ /\n[^\n]*\S/s;
      $text =~ s/^[\x80-\xbf]+//;
    }
    print "WORKER_MESSAGE bytes=$bytes shown=", length($text), "\n";
    print "WORKER| $_\n" for split /\n/, $text, -1;
  ' "$@" < "$input"); then
    printf '%s' "$output"
    [ "$1" != block ] || [ -z "$output" ] || printf '\n'
  elif [ "$1" = line ]; then
    LC_ALL=C tr -cd '\11\40-\176' < "$input" | head -c 200
  fi
  return 0
)

agent_unavailable_match() {
  local f line
  for f in "$@"; do
    [ -f "$f" ] || continue
    if line="$(awk 'BEGIN { prompt=ENVIRON["AGENT_UNAVAILABLE_PROMPT"]; if (prompt != "") while ((getline p < prompt) > 0) if (p != "") echo[p]=1 } !($0 in echo)' < "$f" | grep -iaE "$AGENT_UNAVAILABLE_RE")"; then
      printf '%s\n' "$line" | tail -n 1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | worker_text_clean line
      return 0
    fi
  done
  return 1
}

# Only the header identifies the session whose completion can prove a limit.
agent_unavailable_proof() (
  set -o pipefail
  local id files proof kind message
  id=$(awk '
    /^OpenAI Codex v/ && !seen { seen=1; next }
    seen && block == 0 && !/^--------$/ { exit }
    seen && /^--------$/ { block++; if (block == 2) { if (count == 1) print id; exit }; next }
    seen && block == 1 && /^session id: / { id=substr($0,13); count++ }
  ' "$1" 2>/dev/null) || return 1
  printf '%s\n' "$id" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || return 1
  files=$(find "${CODEX_HOME:-$HOME/.codex}/sessions/." -type f -name "rollout-*-$id.jsonl" -print 2>/dev/null) || return 1
  [ -n "$files" ] || return 1
  [ "$(printf '%s\n' "$files" | wc -l | tr -d ' ')" = 1 ] || return 1
  proof=$(jq -Rren '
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
    ($kind | if type == "string" then . else keys[0] end),
    ((if (.message | type) == "string" then .message else "" end) |
    gsub("[[:space:]]+"; " ") | sub("^ +"; "") | sub(" +$"; "") |
    if . == "" then ($kind | if type == "string" then . else keys[0] end) else . end |
    .[0:200])
  ' "$files" 2>/dev/null) || return 1
  kind=${proof%%'
'*}
  message=$(printf '%s' "${proof#*'
'}" | worker_text_clean line)
  printf '%s' "${message:-$kind}"
)
