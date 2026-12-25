#!/usr/bin/env bash
# Hostile timeout markers must never prevent termination of this suite's group.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/timeout-bin.sh"
. "$SELF_DIR/lib/perl-bin.sh"
DISPATCH_PERL=$(dispatch_perl_bin)
timer=$(dispatch_timeout_bin)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-runtime-status.XXXXXX")
[ -n "$scratch" ] || exit 1
export TMPDIR="$scratch"
# Only recorded fixture children may be killed, including on assertion failure.
cleanup() {
  for record in "$scratch/"*.anchor-pid; do
    [ -f "$record" ] || continue
    pid=$(sed -n 's/^anchor-pid=//p' "$record")
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    state=$(ps -o stat= -p "$pid" 2>/dev/null || :)
    case "$state" in
      ''|*Z*) ;;
      *)
        kill -KILL "$pid" 2>/dev/null || :
        tries=0
        while [ "$tries" -lt 100 ]; do
          state=$(ps -o stat= -p "$pid" 2>/dev/null || :)
          case "$state" in ''|*Z*) echo "CLEANUP recorded anchor $pid gone or zombie"; break ;; esac
          sleep .02
          tries=$((tries+1))
        done ;;
    esac
  done
  rm -rf "$scratch"
}
trap cleanup EXIT
assert_anchor_gone() {
  record=$1
  pid=$(sed -n 's/^anchor-pid=//p' "$record")
  case "$pid" in ''|*[!0-9]*) echo 'FAIL missing recorded anchor pid'; exit 1 ;; esac
  tries=0
  while [ "$tries" -lt 100 ]; do
    state=$(ps -o stat= -p "$pid" 2>/dev/null || :)
    case "$state" in ''|*Z*) rm -f "$record"; return ;; esac
    sleep .02
    tries=$((tries+1))
  done
  echo "FAIL $failure left live anchor"
  exit 1
}
rc=0
"$timer" -k 1 8 "$DISPATCH_PERL" -MPOSIX -e 'defined(POSIX::setsid()) or die "setsid: $!"; exec @ARGV' "$DISPATCH_PERL" "$SELF_DIR/lib/review-runtime" 1 .2 - - sh -c 'echo continued' > "$scratch/session.out" 2> "$scratch/session.err" || rc=$?
if [ "$rc" != 125 ] || ! grep -q 'review supervisor setpgid:' "$scratch/session.err" || grep -q continued "$scratch/session.out"; then
  echo "FAIL session leader supervisor setpgid did not fail closed ($rc)"; exit 1
fi
# This refusal precedes fork: no anchor exists in the session-leader row.
echo 'PASS session leader supervisor setpgid fails closed'
mkdir "$scratch/no-tee"
rc=0
PATH="$scratch/no-tee" "$DISPATCH_PERL" "$SELF_DIR/lib/review-runtime" 1 .2 - - /bin/sh -c 'exit 0' > "$scratch/no-tee.out" 2> "$scratch/no-tee.err" || rc=$?
if [ "$rc" != 125 ] || ! grep -q 'review-runtime: reader exec tee:' "$scratch/no-tee.err"; then
  echo "FAIL reader exec tee diagnostic ($rc)"; exit 1
fi
echo 'PASS reader exec tee failure diagnostic'
# Inject failures before the runtime imports setpgid. The original supervisor PID
# distinguishes its required (0,0) call from any forbidden child call.
for failure in anchor anchor-exit runtime parent-killed parent-eperm; do
  rm -f "$scratch/runtime-ran"
  rc=0
  REVIEW_SETPGID_FAILURE="$failure" "$timer" -k 1 8 "$DISPATCH_PERL" -MPOSIX -MErrno=EPERM -e '
    BEGIN {
      no warnings "redefine";
      my $real = \&POSIX::setpgid;
      my $supervisor = $$;
      my $mode = $ENV{REVIEW_SETPGID_FAILURE};
      if ($mode eq "anchor-exit") {
        *CORE::GLOBAL::sysread = sub {
          select undef, undef, undef, .01 until -e "$ENV{TMPDIR}/runtime-ran";
          die "fixture anchor exit\n";
        };
      }
      *CORE::GLOBAL::setpgrp = sub {
        if ($$ != $supervisor && $mode eq "anchor") {
          open my $marker, ">", "$ENV{TMPDIR}/child-setpgid" or die $!;
          close $marker;
        }
        return CORE::setpgrp($_[0], $_[1]);
      };
      *POSIX::setpgid = sub {
        my ($pid, $group) = @_;
        my $mode = $ENV{REVIEW_SETPGID_FAILURE};
        if ($$ != $supervisor && $mode eq "anchor" &&
            ($pid == 0 || $pid == $$) && ($group == 0 || $group == $$)) {
          open my $marker, ">", "$ENV{TMPDIR}/child-setpgid" or die $!;
          close $marker;
          $! = EPERM; return undef;
        }
        if ($pid == 0 && $group == 0) {
          if ($$ == $supervisor && $mode eq "anchor") {
            my $result = $real->(@_);
            print STDERR "supervisor-group=$supervisor\n";
            return $result;
          }
        }
        my $parent = $pid > 0 && $pid == $group;
        if ($$ == $supervisor && $parent) {
          open my $record, ">", "$ENV{TMPDIR}/$mode.anchor-pid" or die $!;
          print $record "anchor-pid=$pid\n";
          close $record;
        }
        if ($mode eq "parent-killed" && $parent) {
          kill "KILL", $pid or die "fixture kill: $!";
          waitpid($pid, 0) == $pid or die "fixture wait: $!";
          return $real->(@_);
        }
        if (($mode eq "runtime" && $pid == 0 && $group > 0) ||
            ($mode eq "parent-eperm" && $parent)) {
          $! = EPERM;
          return undef;
        }
        return $real->(@_);
      };
    }
    $0 = shift; do $0; die $@ if $@;
  ' "$SELF_DIR/lib/review-runtime" 1 .2 - - sh -c 'echo continued; ps -o pgid= -p $$; touch "$TMPDIR/runtime-ran"' > "$scratch/$failure.out" 2> "$scratch/$failure.err" || rc=$?
  case "$failure" in
    anchor)
      supervisor=$(sed -n 's/^supervisor-group=//p' "$scratch/$failure.err")
      anchor=$(sed -n 's/^anchor-pid=//p' "$scratch/$failure.anchor-pid")
      actual=$(tail -1 "$scratch/$failure.out" | tr -d ' ')
      if [ -e "$scratch/child-setpgid" ] || [ "$rc" != 0 ] || [ -z "$actual" ] || [ -z "$supervisor" ] || [ "$actual" = "$supervisor" ] || [ "$actual" != "$anchor" ] || ! grep -q continued "$scratch/$failure.out" || grep -q 'anchor setpgid:' "$scratch/$failure.err"; then
        echo "FAIL anchor child setpgid independence ($rc)"; exit 1
      fi ;;
    anchor-exit)
      if [ "$rc" != 125 ] || ! grep -q continued "$scratch/$failure.out" || [ "$(cat "$scratch/$failure.err")" != 'review-runtime: anchor exited 125' ]; then
        echo "FAIL anchor nonzero exit diagnostic ($rc)"; exit 1
      fi ;;
    parent-killed)
      if [ "$rc" != 125 ] || ! grep -q 'anchor setpgid:' "$scratch/$failure.err" || grep -q continued "$scratch/$failure.out"; then
        echo "FAIL killed anchor did not fail closed ($rc)"; exit 1
      fi ;;
    parent-eperm)
      if [ "$rc" != 125 ] || ! grep -q 'anchor setpgid:' "$scratch/$failure.err" || grep -q continued "$scratch/$failure.out"; then
        echo "FAIL parent EPERM did not fail closed ($rc)"; exit 1
      fi ;;
    runtime)
      if [ "$rc" != 125 ] || ! grep -q "review-runtime: runtime setpgid:" "$scratch/$failure.err" || grep -q continued "$scratch/$failure.out"; then
        echo "FAIL runtime EPERM did not fail closed ($rc)"; exit 1
      fi ;;
  esac
  assert_anchor_gone "$scratch/$failure.anchor-pid"
  echo "PASS forced setpgid failure $failure"
done
for kind in fifo directory file symlink; do
  case "$kind" in
    fifo) mkfifo "$scratch/$kind" ;;
    directory) mkdir "$scratch/$kind" ;;
    file) printf 'original\n' > "$scratch/$kind" ;;
    symlink) printf 'original\n' > "$scratch/target"; ln -s "$scratch/target" "$scratch/$kind" ;;
  esac
  rc=0
  started=$SECONDS
  "$timer" -k 1 8 "$DISPATCH_PERL" "$SELF_DIR/lib/review-runtime" --timeout-status-file "$scratch/$kind" .2 .2 - - sh -c 'ps -o pgid= -p $$; trap "" TERM; sleep 30 & wait' > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  group=$(tr -d ' \n' < "$scratch/out")
  if [ "$rc" != 124 ] || [ "$((SECONDS-started))" -ge 6 ]; then
    # The pgid came from this suite's own runtime before its long sleep.
    case "$group" in ''|*[!0-9]*) ;; *) kill -KILL -- "-$group" 2>/dev/null || : ;; esac
    echo "FAIL $kind prevented runtime termination ($rc)"; exit 1
  fi
  alive=$(ps -A -o pgid= -o stat= | awk -v g="$group" '$1==g && $2 !~ /^Z/ {print}')
  [ -z "$alive" ] || { echo "FAIL $kind left process group"; exit 1; }
  grep -q 'probe timeout status:' "$scratch/err" || { echo 'FAIL marker warning missing'; exit 1; }
  case "$kind" in file|symlink) [ "$(cat "$scratch/$kind")" = original ] || { echo "FAIL $kind overwritten"; exit 1; } ;; esac
  [ -z "$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' \) -print)" ] || { echo 'FAIL runtime capture residue'; exit 1; }
  echo "PASS $kind marker cannot block TERM/KILL or overwrite existing data"
done
