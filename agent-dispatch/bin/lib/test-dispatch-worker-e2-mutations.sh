#!/usr/bin/env bash
# Explicit E2 mutants, always applied to a private copy, never the checkout.
set -eu
SELF_DIR=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-e2-mutants.XXXXXX")
[ -n "$scratch" ] || exit 1
export TMPDIR="$scratch"
trap 'rm -rf "$scratch"' EXIT
for mutant in ${E2_MUTANTS:-M1 M4 M5 M6 P1 P2 M3 B1 B2}; do
  copy="$scratch/$mutant"
  mkdir "$copy"
  cp -R "$SELF_DIR/.." "$copy/agent-dispatch"
  plugin="$copy/agent-dispatch"
  perl - "$mutant" "$plugin" <<'PERL'
use strict;
use warnings;
my ($mutant,$plugin)=@ARGV;
my $path="$plugin/bin/dispatch-worker";
$path="$plugin/bin/lib/review-clone.sh" if $mutant eq 'M1';
open my $f,'<',$path or die $!; local $/; my $s=<$f>; close $f;
my $changed=0;
if ($mutant eq 'M1') { $changed=($s =~ s/bundle create "\$bundle" HEAD/bundle create "\$bundle" --all/); }
if ($mutant eq 'M4') { $changed=($s =~ s/  if \[ -n "\$suffix" \]; then logical=.*?; fi/  : # mutant: omit subdirectory stripping/); }
if ($mutant eq 'M5') {
  $changed=($s =~ s/  review_refuse_named_dirty \|\| return \$\?\n//);
  $changed &&= ($s =~ s/(  BRIEF=\$REVIEW_STATE_DIR\/codex-brief)/$1\n  review_refuse_named_dirty || return \$?/);
}
if ($mutant eq 'M6') {
  $changed=($s =~ s{      /\*\)\n        case "\$tok" in.*?        esac\n        ;;\n}{}s);
}
if ($mutant eq 'P1') { $changed=($s =~ s/ && \[ -z "\$PROBE_DIR" \] &&/ \&\&/); }
if ($mutant eq 'P2') { $changed=($s =~ s/(1\) echo 'dispatch-worker: smoke probe TMPDIR must be outside a repository' >&2); return 3/$1/); }
if ($mutant eq 'M3') { $changed=($s =~ s/"\$physical" "\$logical" "\$logical_normal"/"\$physical" "\$logical_normal"/); }
# Body and probe captures now share one reaped state directory. Removing its
# cleanup is the corresponding leak mutation for either capture type.
if ($mutant eq 'B1' || $mutant eq 'B2') { $changed=($s =~ s/rm -rf "\$REVIEW_STATE_DIR"/: # mutant: omit reaped capture cleanup/); }
die "mutation $mutant did not apply\n" unless $changed;
open my $out,'>',$path or die $!; print $out $s; close $out or die $!;
PERL
  suite=test-dispatch-worker-codex-clone.sh
  case "$mutant" in P1|P2|B2) suite=test-dispatch-worker-probe.sh ;; esac
  rc=0
  bash "$plugin/bin/$suite" > "$copy/output" 2>&1 || rc=$?
  [ "$rc" != 0 ] || { echo "SURVIVED $mutant"; exit 1; }
  assertion=$(sed -n '/FAIL/{p;q;}' "$copy/output")
  [ -n "$assertion" ] || { cat "$copy/output"; echo "FAIL $mutant failed without an assertion"; exit 1; }
  printf 'KILLED %s: %s\n' "$mutant" "$assertion"
done
