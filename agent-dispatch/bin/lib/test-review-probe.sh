# shellcheck shell=bash
# Local sandbox probes never consume a model request or stdin.
if [ "${1:-}" = sandbox ]; then
  _probe_kind=""
  _probe_table=''
  for _probe_arg in "$@"; do
    case "$_probe_arg" in
      /bin/cat) _probe_kind="cat" ;;
      /bin/ls) _probe_kind="ls" ;;
      /bin/sh) _probe_kind="sh" ;;
      permissions.agent_dispatch_review.filesystem=*) _probe_table=${_probe_arg#*=} ;;
    esac
    _probe_path=$_probe_arg
  done
  [ -n "$_probe_kind" ] || { echo "probe stub: no command" >&2; exit 98; }
  _probe_capture=$_probe_kind
  case "$_probe_path" in */dispatch-review-read.*/usertemp-probe) _probe_capture=usertemp ;; */dispatch-review-read.*/probe) _probe_capture=temp ;; /Volumes) _probe_capture=volumes ;; esac
  if [ -n "${CAPTURE:-}" ]; then
    printf '%s\n' "$@" > "$CAPTURE/sandbox-$_probe_capture.argv"
    printf '%s\n' "${CODEX_HOME:-}" > "$CAPTURE/sandbox-$_probe_capture.home"
    find "$CODEX_HOME" -mindepth 1 -print > "$CAPTURE/sandbox-$_probe_capture.contents"
    printf '%s\n' "$_probe_capture" >> "$CAPTURE/probe-kinds"
  fi
  case "${CODEX_TEST_SANDBOX:-deny}" in
    fail-sh) [ "$_probe_kind" != sh ] || exit 1 ;;
    sh-wrong-pwd) [ "$_probe_kind" != sh ] || { echo /different/path; exit 0; } ;;
    allow-temp) [ "$_probe_capture" != temp ] || exit 0 ;;
    allow-cat|allow-ls) [ "${CODEX_TEST_SANDBOX#allow-}" != "$_probe_kind" ] || exit 0 ;;
    fail1) echo 'Error: bad config' >&2; exit 1 ;;
    wrong-path) echo "$_probe_kind: /different/path: Operation not permitted" >&2; exit 1 ;;
    hang) echo "$$" > "$CAPTURE/hang.pid"; exec sleep 600 ;;
    allow) exit 0 ;;
    usage) echo 'unsupported sandbox usage' >&2; exit 2 ;;
    deny) ;;
    *) echo 'unknown CODEX_TEST_SANDBOX' >&2; exit 99 ;;
  esac
  if perl - "$_probe_table" "$_probe_path" "$_probe_kind" <<'POLICY'
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname basename);
use JSON::PP qw(decode_json);
use Encode qw(encode_utf8);
sub physical {
    my ($p) = @_;
    my $real = abs_path($p);
    return $real if defined $real;
    my $parent = dirname($p);
    die "unresolvable probe" if $parent eq $p;
    return physical($parent) . '/' . basename($p);
}
my ($table, $target, $kind) = @ARGV;
my $denied_ancestor = 0;
my $path = physical($target);
my ($length, $access) = (-1, 'read');
while ($table =~ /("(?:[^"\\]|\\.)*")\s*=\s*("(?:deny|read)")/g) {
    my ($prefix, $mode) = (encode_utf8(decode_json($1)), decode_json($2));
    $denied_ancestor = 1 if $mode eq 'deny' && ($prefix eq '/' || index($path, "$prefix/") == 0);
    if (($prefix eq '/' || $path eq $prefix || index($path, "$prefix/") == 0) && length($prefix) > $length) {
        ($length, $access) = (length($prefix), $mode);
    }
}
if ($kind eq 'sh' && $denied_ancestor) {
    print STDERR "sh: line 0: cd: $path: Not a directory\n";
    exit 0;
}
exit($access eq 'deny' ? 0 : 1);
POLICY
  then
    [ "$_probe_kind" = sh ] || echo "$_probe_kind: $_probe_path: Operation not permitted" >&2
    exit 1
  fi
  while [ "$#" -gt 0 ] && [ "$1" != "/bin/$_probe_kind" ]; do shift; done
  exec "$@"
fi
# Source once at a runtime stub's entry. Auth/roster calls do not consume stdin.
case "${1:-}" in models|agent) return 0 ;; esac
_dispatch_probe_first=''
IFS= read -r _dispatch_probe_first || :
if [ "$_dispatch_probe_first" = 'SMOKE PROBE' ]; then
  IFS= read -r _dispatch_probe_path
  _dispatch_probe_path=${_dispatch_probe_path#NONCE_PATH=}
  case "${1:-}" in
    exec) shasum -a 256 "$_dispatch_probe_path" ;;
    *) shasum -a 256 "$_dispatch_probe_path" > "${_dispatch_probe_path%/*}/nonce.out" ;;
  esac
  exit 0
fi
# Preserve the remainder for the review step, including its original final newline.
exec < <(printf '%s\n' "$_dispatch_probe_first"; cat)
unset _dispatch_probe_first
