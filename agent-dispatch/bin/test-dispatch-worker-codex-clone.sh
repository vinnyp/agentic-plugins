#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/codex-clone-test.XXXXXX")
[ -n "$scratch" ] || exit 1
scratch=$(cd "$scratch" && pwd -P)
cache_root=$(mktemp -d "${TMPDIR:-/tmp}/codex-cache-test.XXXXXX")
[ -n "$cache_root" ] || exit 1
cache_root=$(cd "$cache_root" && pwd -P)
real_user_temp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR 2>/dev/null) || real_user_temp=''
real_user_cache=$(/usr/bin/getconf DARWIN_USER_CACHE_DIR 2>/dev/null) || real_user_cache=''
observe_real_temp() {
  python3 - "$real_user_temp" "$real_user_cache" "$scratch" "$cache_root" "${1:-before}" <<'HOST_TEMP'
import json, os, pathlib, sys
try:
    temp, cache, scratch, cache_root, phase = sys.argv[1:]
    current = {}
    for label, path in [('temp', temp), ('cache', cache.rstrip('/')+'/dispatch-codex-review' if cache else '')]:
        if not path.startswith('/'):
            continue
        exists = os.path.isdir(path)
        names = set(os.listdir(path)) if exists else set()
        names = {n for n in names if n.startswith('dispatch-review-read.')} if label == 'temp' else names
        current[label] = {'exists': exists, 'names': sorted(names)}
    snapshot = pathlib.Path(scratch)/'host-temp-before'
    if phase == 'before':
        snapshot.write_text(json.dumps(current))
    elif snapshot.exists():
        before = json.loads(snapshot.read_text())
        for label, state in current.items():
            old = before.get(label, {'exists': False, 'names': []})
            added = sorted(set(state['names']) - set(old['names']))
            removed = sorted(set(old['names']) - set(state['names']))
            if added or removed or state['exists'] != old['exists']:
                print(f"WARN real per-user {label} changed: exists {old['exists']} -> {state['exists']}; added={added}; removed={removed}", file=sys.stderr)
except BaseException:
    pass
HOST_TEMP
  return 0
}
observe_real_temp before || :
# PATH stubs cover inherited environments; env -i descendants can bypass them.
trap '(observe_real_temp after) || :; rm -rf "$scratch" "$cache_root"' EXIT
repo=$scratch/repo
mkdir "$repo" "$scratch/bin" "$scratch/capture" "$scratch/temp"
mkdir "$scratch/user-temp"
export DISPATCH_CODEX_USER_TEMP_DIR="$scratch/user-temp"
printf '#!/usr/bin/env bash\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$scratch/bin/uname"
chmod +x "$scratch/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; *) exit 1 ;; esac\n' "$scratch" > "$scratch/bin/getconf"
chmod +x "$scratch/bin/getconf"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$cache_root"
export TMPDIR="$scratch/temp"
git -C "$repo" init -q
printf 'base\n' > "$repo/tracked.txt"
printf '.env\n' > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
printf 'second\n' >> "$repo/tracked.txt"
mkdir "$repo/sub"
printf 'sub\n' > "$repo/sub/x"
ln -s "$repo" "$repo/live"
ln -s "$scratch/absent" "$repo/dangling"
ln -s "$scratch" "$repo/extlink"
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm second
main_branch=$(git -C "$repo" symbolic-ref --short HEAD)
git -C "$repo" checkout -qb unrelated
printf 'unrelated unique blob\n' > "$repo/unrelated-only"
git -C "$repo" add unrelated-only
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm unrelated
unrelated_blob=$(git -C "$repo" rev-parse HEAD:unrelated-only)
git -C "$repo" checkout -q "$main_branch"
printf 'stash unique blob\n' > "$repo/stash-only"
git -C "$repo" add stash-only
stash_blob=$(git -C "$repo" rev-parse :stash-only)
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid stash push -qm fixture
printf 'secret\n' > "$repo/.env"
ln -s "$repo" "$scratch/logical"
physical=$(cd -P "$repo" && pwd -P)
logical_normal=$(cd "$scratch/logical" && pwd -L)
cat > "$scratch/bin/codex-body" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
env > "$CAPTURE/environment"
printf '%s\n' "$@" > "$CAPTURE/argv"
cat > "$CAPTURE/stdin"
if [ "${TEST_CODING_TERM:-}" = 1 ]; then
  find "$TMPDIR" -maxdepth 1 -name 'dispatch-codex-*' -print > "$CAPTURE/runtime-temp-files"
  kill -TERM "$TEST_WORKER_PID"
  sleep 0.2
  exit 0
fi
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then shift; clone=$1; break; fi
  shift
done
printf '%s\n' "$clone" > "$CAPTURE/clone"
perl -e 'printf "%o\n", (stat $ARGV[0])[2] & 0777' "$clone" > "$CAPTURE/clone-mode"
perl -e 'printf "%o\n", (stat $ARGV[0])[2] & 0777' "${clone%/*}" > "$CAPTURE/clone-parent-mode"
git -C "$clone" cat-file --batch-all-objects --batch-check > "$CAPTURE/objects"
git -C "$clone" rev-parse --verify HEAD~1 > "$CAPTURE/parent" 2>/dev/null || :
pwd -P > "$CAPTURE/cwd"
git -C "$clone" for-each-ref > "$CAPTURE/refs"
git -C "$clone" remote > "$CAPTURE/remotes"
git -C "$clone" rev-parse HEAD > "$CAPTURE/head"
[ ! -e "$clone/.git/objects/info/alternates" ] || touch "$CAPTURE/alternates"
[ ! -e "$clone/.env" ] || touch "$CAPTURE/env"
find "$TMPDIR" -maxdepth 1 -name 'dispatch-codex-*' -print > "$CAPTURE/runtime-temp-files"
if [ "${CODEX_TEST_REVIEW_FAIL:-}" = term ]; then
  kill -TERM "$TEST_WORKER_PID"
  sleep 0.2
  exit 0
fi
case "${CODEX_TEST_REVIEW_FAIL:-}" in
  auth) echo 'all models are rejected' >&2; exit 1 ;;
  limit) echo 'usage limit reached' >&2; exit 0 ;;
  timeout) exit 124 ;;
esac
[ "${CODEX_TEST_REVIEW_FAIL:-0}" != 1 ] || exit 1
cat "$VALID_REVIEW"
STUB
# Capture before Bash starts: Bash 3.2 clears inherited OLDPWD on startup.
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/perl
use strict;
use warnings;
open my $out, '>>', "$ENV{CAPTURE}/probe-environment" or die $!;
print $out "$_=$ENV{$_}\n" for sort keys %ENV;
close $out or die $!;
open my $calls, '>>', "$ENV{CAPTURE}/calls" or die $!;
print $calls join("\t", $ARGV[0], ($ENV{CODEX_HOME} // '<unset>'), @ARGV), "\n";
close $calls or die $!;
open my $call, '>', "$ENV{CAPTURE}/$ARGV[0]-policy" or die $!;
print $call "$_=", ($ENV{$_} // '<unset>'), "\n"
    for qw(HOME CODEX_HOME CODEX_READ_ENV_SENTINEL);
for my $i (0 .. $#ARGV - 1) {
    print $call "$ARGV[$i + 1]\n"
        if $ARGV[$i] eq '-c' && $ARGV[$i + 1] =~ /^(?:permissions\.|default_permissions=|shell_environment_policy\.)/;
}
close $call or die $!;
(my $body = $0) =~ s{codex$}{codex-body};
exec 'bash', $body, @ARGV or die $!;
STUB
cat > "$scratch/bin/agy" <<'STUB'
#!/usr/bin/env bash
set -eu
# PERSONA_ROSTER_STUB
case "${1:-}" in
  agent)
    printf '%s\n' peer-security-reviewer peer-code-reviewer
    exit 0 ;;
  models) echo 'fixture'; exit 0 ;;
esac
printf 'agy invocation\n' >> "$CAPTURE/calls"
. test-review-probe.sh
cat > "$CAPTURE/stdin"
touch "$CAPTURE/agy-launched"
find "$TMPDIR" -maxdepth 1 \( -name 'dispatch-agy-brief.*' -o -name 'dispatch-review.*' \) -print > "$CAPTURE/agy-temp-files"
if [ "${CODEX_TEST_REVIEW_FAIL:-}" = term ]; then
  kill -TERM "$TEST_WORKER_PID"
  sleep 0.2
  exit 0
fi

cat "$VALID_REVIEW"
STUB
chmod +x "$scratch/bin/codex" "$scratch/bin/agy"
export PATH="$scratch/bin:$PATH" CAPTURE="$scratch/capture" VALID_REVIEW="$SELF_DIR/../test/fixtures/review-valid.txt"
export CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW CODEX_TEST_SANDBOX DISPATCH_CODEX_SYSTEM_CONFIG DISPATCH_CODEX_MANAGED_CONFIG CODEX_TEST_REVIEW_FAIL TEST_WORKER_PID TEST_CODING_TERM'
export DISPATCH_REVIEW_WT_DIR="$scratch/reviews"
# Ensure Bash preserves the exported attribute when cd updates OLDPWD.
export OLDPWD="$repo"
run() {
  local READ_GAP_ROW=${READ_GAP_ROW:?each invocation must name its row}
  expected=$1; runtime=$2; shift 2
  local review_args=(--review)
  [ "${TEST_CODING_TERM:-}" != 1 ] || review_args=()
  rm -f "$CAPTURE/argv" "$CAPTURE/agy-launched"
  : > "$CAPTURE/runtime-temp-files"
  : > "$CAPTURE/agy-temp-files"
  : > "$CAPTURE/calls"
  rc=0
  bash -c 'export TEST_WORKER_PID=$$; exec "$@"' _ "$SELF_DIR/dispatch-worker" ${review_args[@]+"${review_args[@]}"} --runtime "$runtime" --workdir "$scratch/logical" --brief "$scratch/brief" --timeout 20s "$@" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  if [ "$rc" = 2 ] && grep -Eq 'reason=(usage|review-read-config|dirty-path|brief-names-live|brief-check-failed)($| )' "$scratch/err"; then
    [ ! -s "$CAPTURE/calls" ] || { echo "FAIL $READ_GAP_ROW refusal launched runtime"; exit 1; }
  fi
  if [ "$rc" != "$expected" ]; then
    # Keep supervisor failures (including a mapped exit 125) as raw evidence.
    cat "$scratch/err.raw" >&2
    echo "FAIL $READ_GAP_ROW expected=$expected actual=$rc"
    exit 1
  fi
  residue=$(find "$scratch/temp" "$scratch/user-temp" "$cache_root" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' -o -name 'dispatch-review-wt.*' ! -name 'dispatch-review-wt.sibling' -o -name 'dispatch-review-read.*' \) -print)
  [ -z "$residue" ] || { echo "FAIL $READ_GAP_ROW review residue: $residue"; exit 1; }
}
# Unexpected status must retain raw stderr even when cleanup also failed.
mkdir "$scratch/diagnostic-bin"
cat > "$scratch/diagnostic-bin/dispatch-worker" <<'DIAGNOSTIC'
#!/usr/bin/env bash
printf 'raw diagnostic sentinel\n' >&2
: > "$TMPDIR/dispatch-review-state.planted"
exit 125
DIAGNOSTIC
chmod +x "$scratch/diagnostic-bin/dispatch-worker"
if (SELF_DIR="$scratch/diagnostic-bin"; READ_GAP_ROW='unexpected rc raw evidence'; run 0 codex) > "$scratch/diagnostic-log" 2>&1; then
  echo 'FAIL unexpected rc diagnostic accepted'; exit 1
fi
if [ "$(grep -c '^raw diagnostic sentinel$' "$scratch/diagnostic-log")" != 1 ] ||
   ! grep -Fx 'FAIL unexpected rc raw evidence expected=0 actual=125' "$scratch/diagnostic-log" >/dev/null; then
  echo 'FAIL unexpected rc prints err.raw once before residue'; exit 1
fi
rm "$TMPDIR/dispatch-review-state.planted"
echo 'PASS unexpected rc prints err.raw once before residue'
# A selected row keeps mutation proofs focused on the changed contract.
read_gap_cases() {
  READ_GAP_ROW=${1:-all}
  withheld() {
    grep -Fx "codex withheld: the OS read restriction could not be enforced on this host ($1); text checks alone do not bound reads" "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW withheld $1"; exit 1; }
  }
  if [ "${1:-all}" = all ] || [ "$1" = discovery ]; then
    READ_GAP_ROW='discovery policy controls'
    python3 - "$SELF_DIR" "$scratch" "$repo" "$cache_root" <<'DISCOVERY'
import os, pathlib, subprocess, sys
bin_dir, root, repo, cache = map(pathlib.Path, sys.argv[1:])
policy = bin_dir/'lib/review-codex-read-policy'
clone = cache/'dispatch-codex-review/dispatch-review-wt.fixture'
clone.parent.mkdir(exist_ok=True)
args = ['perl', str(policy), str(repo), str(repo/'.git'), str(clone), str(root/'temp/state')]
stub = root/'bin/getconf'
original = stub.read_bytes()
try:
    for answer in ('relative-temp', ''):
        stub.write_text("#!/usr/bin/env bash\nprintf '%s\\n' "+repr(answer)+"\n")
        row = 'getconf temp '+('relative' if answer else 'empty')
        result = subprocess.run(args, capture_output=True, text=True)
        if result.returncode == 0 or 'cannot resolve per-user temp directory from getconf' not in result.stderr:
            raise SystemExit('FAIL '+row+' refusal')
        print('PASS '+row+' refusal')
    stub.write_bytes(original)
    bad_parent = cache/'wrong-parent'; bad_parent.mkdir()
    result = subprocess.run(args[:4]+[str(bad_parent/'clone'), args[5]], capture_output=True, text=True)
    if result.returncode == 0 or 'review clone parent must be dispatch-codex-review' not in result.stderr:
        raise SystemExit('FAIL bad clone parent refusal')
    print('PASS bad clone parent refusal')
finally:
    stub.write_bytes(original)
DISCOVERY
    cp "$scratch/bin/getconf" "$scratch/discovery-getconf.saved"
    for answer in relative-cache ''; do
      READ_GAP_ROW="getconf cache ${answer:-empty}"
      printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; DARWIN_USER_CACHE_DIR) echo "%s" ;; *) exit 1 ;; esac\n' "$scratch" "$answer" > "$scratch/bin/getconf"
      (unset DISPATCH_CODEX_REVIEW_CACHE_DIR; run 2 codex
       grep -Fx 'dispatch-worker: review cache unavailable or not absolute' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW refusal"; exit 1; }
       [ ! -s "$CAPTURE/calls" ] || { echo "FAIL $READ_GAP_ROW reviewer called"; exit 1; })
      echo "PASS $READ_GAP_ROW refusal"
    done
    cp "$scratch/discovery-getconf.saved" "$scratch/bin/getconf"
    cmp "$scratch/discovery-getconf.saved" "$scratch/bin/getconf" || exit 1
  fi
  for mode in allow-temp fail-sh sh-wrong-pwd; do
    [ "${1:-all}" = all ] || [ "$1" = "$mode" ] || continue
    READ_GAP_ROW=$mode
    export CODEX_TEST_SANDBOX=$mode
    run 2 codex
    case "$mode" in
      allow-temp) reason=review-read-unenforced; line='temp-sibling self-test allowed a denied read' ;;
      fail-sh|sh-wrong-pwd) reason=review-read-probe-failed; line='positive sh cd self-test failed' ;;
    esac
    grep -F "$line" "$scratch/err" >/dev/null || { echo "FAIL $mode self-test diagnostic"; exit 1; }
    withheld "$reason"
    echo "PASS $mode self-test refusal"
  done
  unset CODEX_TEST_SANDBOX
  if [ "${1:-all}" = all ] || [ "$1" = contract ]; then
    READ_GAP_ROW='deny ancestor refusal'
    HOME=$cache_root run 2 codex
    withheld review-read-config
    grep -F "deny ancestor of review clone: $cache_root" "$scratch/err" >/dev/null || { echo 'FAIL deny ancestor refusal'; exit 1; }
    echo 'PASS deny ancestor refusal'
    # A read exception permits files, but cannot make a denied cwd ancestor usable.
    mkdir "$scratch/stub-cwd"
    table="{\"$scratch\"=\"deny\",\"$scratch/stub-cwd\"=\"read\"}"
    probe_rc=0
    codex sandbox -c "permissions.agent_dispatch_review.filesystem=$table" /bin/sh -c 'cd "$1" && pwd -P' _ "$scratch/stub-cwd" > "$scratch/direct.out" 2> "$scratch/direct.err" || probe_rc=$?
    [ "$probe_rc" != 0 ] && [ ! -s "$scratch/direct.out" ] || { echo 'FAIL cache-under-denied-root stub'; exit 1; }
    echo 'PASS cache-under-denied-root stub'
    for duration in 330m 19800s 331m 19801s 5.6h 0.25d; do
      READ_GAP_ROW="timeout boundary $duration"
      case "$duration" in 330m|19800s) expected=0 ;; *) expected=2 ;; esac
      run "$expected" codex --timeout "$duration"
      if [ "$expected" = 2 ]; then
        grep -F 'codex review timeout exceeds 330 minutes' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW ceiling"; exit 1; }
        grep -E 'reason=usage($| )' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW usage"; exit 1; }
      else
        ! grep -F 'exceeds 330 minutes' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW accepted"; exit 1; }
      fi
      echo "PASS $READ_GAP_ROW"
    done
    for grace in 300s 301s 6m; do
      READ_GAP_ROW="KILL_AFTER boundary $grace"
      expected=2; [ "$grace" != 300s ] || expected=0
      KILL_AFTER=$grace run "$expected" codex
      if [ "$expected" = 2 ]; then
        grep -F 'codex review KILL_AFTER exceeds 300 seconds' "$scratch/err" >/dev/null && grep -E 'reason=usage($| )' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW ceiling"; exit 1; }
      else
        ! grep -F 'KILL_AFTER exceeds' "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW accepted"; exit 1; }
      fi
      echo "PASS $READ_GAP_ROW"
    done
    READ_GAP_ROW='agy KILL_AFTER 301s'
    KILL_AFTER=301s run 0 agy
    [ -e "$CAPTURE/agy-launched" ] || { echo "FAIL $READ_GAP_ROW reviewer missing"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    READ_GAP_ROW='getconf temp failure'
    cp "$scratch/bin/getconf" "$scratch/getconf.saved"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$scratch/bin/getconf"
    run 2 codex
    withheld review-read-config
    cp "$scratch/getconf.saved" "$scratch/bin/getconf"
    cmp "$scratch/getconf.saved" "$scratch/bin/getconf" || exit 1
    echo 'PASS getconf temp failure'
    READ_GAP_ROW='absent usertemp seam'
    DISPATCH_CODEX_USER_TEMP_DIR=$scratch/absent-temp run 2 codex
    withheld review-read-probe-failed
    grep -F 'cannot resolve per-user temp read self-test directory' "$scratch/err" >/dev/null || { echo 'FAIL absent usertemp diagnostic'; exit 1; }
    echo 'PASS absent usertemp seam'
    READ_GAP_ROW='unreadable per-user root'
    mkdir -p "$scratch/unreadable-root/T"
    (
      trap 'chmod 700 "$scratch/unreadable-root"; cp "$scratch/getconf.saved" "$scratch/bin/getconf"' EXIT
      printf '#!/usr/bin/env bash\necho "%s/unreadable-root/T"\n' "$scratch" > "$scratch/bin/getconf"
      chmod 000 "$scratch/unreadable-root"
      run 2 codex
      withheld review-read-config
      grep -F 'cannot inspect per-user root' "$scratch/err" >/dev/null || { echo 'FAIL unreadable per-user root'; exit 1; }
    )
    echo 'PASS unreadable per-user root'
    READ_GAP_ROW='root deny refusal'
    DISPATCH_CODEX_USER_TEMP_DIR=/ run 2 codex
    withheld review-read-config
    grep -F 'deny ancestor of review clone: /' "$scratch/err" >/dev/null || { echo 'FAIL root deny refusal'; exit 1; }
    echo 'PASS root deny refusal'
    READ_GAP_ROW='invalid usertemp seam'
    for value in '' relative; do
      DISPATCH_CODEX_USER_TEMP_DIR=$value run 2 codex
      withheld review-read-config
    done
    echo 'PASS invalid usertemp seam'
    READ_GAP_ROW="usertemp probe"
    rm -f "$CAPTURE/probe-kinds"
    run 0 codex
    grep -Fx usertemp "$CAPTURE/probe-kinds" >/dev/null || { echo 'FAIL missing usertemp sandbox probe'; exit 1; }
    echo 'PASS usertemp sandbox probe'
    mkdir -p "$scratch/contract-home" "$scratch/user-root/0" "$scratch/user-root/X" "$scratch/user-root/T" "$scratch/user-root/C"
    READ_GAP_ROW='cache ancestor children'
    mkdir -p "$scratch/user-root/C/unrelated-app" "$scratch/user-root/C/dispatch-codex-review"
    chmod 700 "$scratch/user-root/C/dispatch-codex-review"
    mkdir "$scratch/user-root/C/dispatch-codex-review/unrelated-entry"
    printf fixture > "$scratch/user-root/file"
    HOME=$scratch/contract-home DISPATCH_CODEX_USER_TEMP_DIR=$scratch/user-root/T DISPATCH_CODEX_REVIEW_CACHE_DIR=$scratch/user-root/C run 0 codex
    for name in 0 X T file; do
      grep -F "\"$scratch/user-root/$name\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL non-ancestor child deny'; exit 1; }
    done
    ! grep -F "\"$scratch/user-root/C\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL clone ancestor denied'; exit 1; }
    grep -F "\"$scratch/user-temp\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL real getconf deny with seam'; exit 1; }
    for child in "$scratch/user-root/C/unrelated-app" "$scratch/user-root/C/dispatch-codex-review/unrelated-entry"; do
      grep -F "\"$child\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL cache ancestor children deny'; exit 1; }
    done
    clone=$(cat "$CAPTURE/clone")
    for parent in "$clone" "${clone%/*}" "$scratch/user-root/C"; do
      ! grep -F "\"$parent\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL cache ancestor denied'; exit 1; }
    done
    echo 'PASS cache ancestor children deny'
    echo 'PASS non-ancestor children and real getconf deny with seam'
    READ_GAP_ROW='state-parent usertemp probe deduplication'
    rm -f "$CAPTURE/probe-kinds"
    DISPATCH_CODEX_USER_TEMP_DIR=$scratch/temp run 0 codex
    ! grep -Fx usertemp "$CAPTURE/probe-kinds" >/dev/null || { echo 'FAIL duplicate usertemp probe'; exit 1; }
    grep -Fx temp "$CAPTURE/probe-kinds" >/dev/null || { echo 'FAIL state-parent temp probe'; exit 1; }
    grep -F "\"$scratch/temp\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL state-parent deny'; exit 1; }
    echo 'PASS state-parent usertemp probe deduplication'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = contract ] || [ "$1" = configs ]; then
    python3 - "$SELF_DIR" "$scratch" "$repo" <<'REALCONFIG'
import os, pathlib, subprocess, sys
bin_dir, root, repo = map(pathlib.Path, sys.argv[1:])
# Redirect the fixed OS files into owned fixtures; seams stay distinct.
source = (bin_dir/'lib/review-codex-read-policy').read_text()
assert '/etc/codex/' in source, 'FAIL real config source path'
source = source.replace('/etc/codex/', str(root/'system-files')+'/')
assert str(root/'system-files')+'/' in source, 'FAIL rewritten real config fixture path'
policy = root/'policy-system-copy'; policy.write_text(source)
folder = root/'system-files'; folder.mkdir()
(pathlib.Path(os.environ['DISPATCH_CODEX_REVIEW_CACHE_DIR'])/'dispatch-codex-review').mkdir(exist_ok=True)
seam = root/'safe-system-seam'; seam.write_text('model = "safe"\n')
for kind, name in [('system', 'config.toml'), ('managed', 'managed_config.toml'), ('requirements', 'requirements.toml')]:
    config = folder/name; config.write_text('permissions = "unsafe"\n')
    env = dict(os.environ, **{'DISPATCH_CODEX_'+kind.upper()+'_CONFIG': str(seam)})
    result = subprocess.run(['perl', str(policy), str(repo), str(repo/'.git'), str(pathlib.Path(os.environ['DISPATCH_CODEX_REVIEW_CACHE_DIR'])/'dispatch-codex-review'/'dispatch-review-wt.fixture'), str(root/'temp/state')], env=env, text=True, capture_output=True)
    assert result.returncode != 0 and 'unsafe '+kind+' config' in result.stderr, 'FAIL real '+kind+' scan with seam'
    print('PASS real '+kind+' scan with seam')
    config.unlink()
config = folder/'requirements.toml'
for text, refused, row in [
    ('allowed_sandbox_modes = ["read-only"]\n', True, 'real requirements sandbox'),
    ('allowed_approval_policies = ["never"]\n', False, 'real requirements harmless'),
]:
    config.write_text(text)
    result = subprocess.run(['perl', str(policy), str(repo), str(repo/'.git'), str(pathlib.Path(os.environ['DISPATCH_CODEX_REVIEW_CACHE_DIR'])/'dispatch-codex-review'/'dispatch-review-wt.fixture'), str(root/'temp/state')], text=True, capture_output=True)
    if (refused and (result.returncode == 0 or 'unsafe requirements config' not in result.stderr)) or (not refused and result.returncode != 0):
        raise SystemExit('FAIL '+row)
    print('PASS '+row)
    config.unlink()
REALCONFIG
  fi
  if [ "${1:-all}" = all ] || [ "$1" = cache ]; then
    READ_GAP_ROW=cache
    ln -s "$TMPDIR" "$scratch/temp-cache-alias"
    ln -s /private/tmp "$scratch/private-temp-cache-alias"
    for cache in "$TMPDIR" relative "$scratch/unavailable" '' "$scratch/temp-cache-alias" "$scratch/private-temp-cache-alias"; do
      READ_GAP_ROW="cache override refusal ${cache:-empty}"
      DISPATCH_CODEX_REVIEW_CACHE_DIR=$cache run 2 codex
      withheld review-read-probe-failed
      grep -F 'review cache' "$scratch/err" >/dev/null || { echo 'FAIL cache refusal'; exit 1; }
    done
    (
      unset DISPATCH_CODEX_REVIEW_CACHE_DIR
      for getconf_status in 0 1; do
        printf '#!/usr/bin/env bash\nexit %s\n' "$getconf_status" > "$scratch/bin/getconf"
        chmod +x "$scratch/bin/getconf"
        READ_GAP_ROW="getconf cache status $getconf_status refusal"
        run 2 codex
        withheld review-read-probe-failed
        grep -F 'review cache' "$scratch/err" >/dev/null || { echo 'FAIL getconf cache diagnostic'; exit 1; }
      done
      printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/user-temp" ;; *) exit 1 ;; esac\n' "$scratch" > "$scratch/bin/getconf"
      chmod +x "$scratch/bin/getconf"
    )
    # Re-exports satisfy the lint's subshell-blind reset rule.
    export DISPATCH_CODEX_REVIEW_CACHE_DIR="$cache_root"
    export DISPATCH_CODEX_USER_TEMP_DIR="$scratch/user-temp"
    READ_GAP_ROW="cache clone location mode and cleanup"
    run 0 codex
    clone=$(cat "$CAPTURE/clone")
    case "$clone" in "$cache_root/dispatch-codex-review/dispatch-review-wt."*) ;; *) echo 'FAIL cache-dir clone location'; exit 1 ;; esac
    [ "$(cat "$CAPTURE/clone-mode")" = 700 ] && [ ! -e "$clone" ] || { echo 'FAIL cache-dir clone mode or cleanup'; exit 1; }
    [ "$(cat "$CAPTURE/clone-parent-mode")" = 700 ] || { echo 'FAIL cache-dir parent mode'; exit 1; }
    echo 'PASS cache-dir clone location mode and cleanup'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = managed ]; then
    READ_GAP_ROW="managed permissions fixture"
    export DISPATCH_CODEX_MANAGED_CONFIG="$scratch/managed.toml"
    for value in '[permissions.agent_dispatch_review.filesystem]' 'Default_Permissions = "unrestricted"' 'name = "\u0061"' '"default_permi\x73sions" = "x"' 'name = "\e"' 'sandbox_mode = "danger-full-access"'; do
      printf '%s\n' "$value" > "$DISPATCH_CODEX_MANAGED_CONFIG"
      READ_GAP_ROW="managed config refusal $value"
      run 2 codex
      grep -F 'reason=review-read-config' "$scratch/err" >/dev/null || { echo 'FAIL managed permissions fixture'; exit 1; }
      withheld review-read-config
      echo 'PASS managed permissions fixture'
    done
    chmod 000 "$DISPATCH_CODEX_MANAGED_CONFIG"
    READ_GAP_ROW="unreadable managed config refusal"
    run 2 codex
    withheld review-read-config
    chmod 600 "$DISPATCH_CODEX_MANAGED_CONFIG"
    printf 'model = "safe"\n' > "$DISPATCH_CODEX_MANAGED_CONFIG"
    READ_GAP_ROW="harmless managed config accepted"
    run 0 codex
    unset DISPATCH_CODEX_MANAGED_CONFIG
  fi
  if [ "${1:-all}" = all ] || [ "$1" = linux ]; then
    READ_GAP_ROW="non-Darwin refusal"
    cat > "$scratch/bin/uname" <<'STUB'
#!/usr/bin/env bash
echo Linux
STUB
    chmod +x "$scratch/bin/uname"
    rm -f "$CAPTURE/probe-kinds"
    run 2 codex
    [ ! -e "$CAPTURE/probe-kinds" ] || { echo 'FAIL non-Darwin launched sandbox'; exit 1; }
    withheld review-read-probe-failed
    grep -Fx 'codex reviews are macOS-only: the OS read restriction is not verified on Linux' "$scratch/err" >/dev/null || { echo 'FAIL non-Darwin refusal'; exit 1; }
    READ_GAP_ROW="agy review on non-Darwin stub"
    run 0 agy
    printf '#!/usr/bin/env bash\necho Darwin\n' > "$scratch/bin/uname"
    echo 'PASS non-Darwin refusal'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = policy ]; then
    READ_GAP_ROW="policy-table temp roots"
    run 0 codex
    for deny in "$TMPDIR" "$DISPATCH_CODEX_USER_TEMP_DIR" /private/tmp /private/var/tmp /Volumes; do
      grep -F "\"$deny\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL policy-table temp roots'; exit 1; }
    done
    clone=$(cat "$CAPTURE/clone")
    [ "$(tail -n 1 "$CAPTURE/sandbox-sh.argv")" = "$clone/sub" ] || { echo 'FAIL positive first tracked subdirectory'; exit 1; }
    echo 'PASS policy-table temp roots'
    python3 - "$SELF_DIR" "$scratch" <<'POLICYTEST'
import json, os, pathlib, subprocess, sys
bin_dir, root = map(pathlib.Path, sys.argv[1:])
folder = root/'policy-é'; folder.mkdir()
read = folder/'read'; read.mkdir()
for target in (folder/'secret', read/'secret', root/'allowed'):
    target.write_text('fixture')
def physical(path):
    return subprocess.check_output(['perl', '-MCwd=abs_path', '-e', 'print abs_path($ARGV[0])', str(path)]).decode()
table = '{'+json.dumps(physical(folder))+'="deny",'+json.dumps(physical(read))+'="read"}'
env = dict(os.environ); env.pop('CAPTURE', None)
for target, expected in ((folder/'secret', 1), (read/'secret', 0), (root/'allowed', 0)):
    result = subprocess.run(['bash', '-c', 'helper=$1; shift; . "$helper"', '_', str(bin_dir/'lib/test-review-probe.sh'), 'sandbox', '-c', 'permissions.agent_dispatch_review.filesystem='+table, '/bin/cat', str(target)], env=env, capture_output=True, text=True)
    assert result.returncode == expected, 'FAIL stub longest-prefix Unicode policy'
    assert ('Operation not permitted' in result.stderr) if expected else result.stdout == 'fixture', 'FAIL stub command execution'
result = subprocess.run(['bash', '-c', 'helper=$1; shift; . "$helper"', '_', str(bin_dir/'lib/test-review-probe.sh'), 'sandbox', '-c', 'unused'], env=env, capture_output=True, text=True)
assert result.returncode == 98 and result.stdout == '' and result.stderr.strip() == 'probe stub: no command', 'FAIL stub missing command'
print('PASS stub missing command')
print('PASS stub longest-prefix Unicode policy and unmatched reads')
POLICYTEST
    mkdir -p "$cache_root/dispatch-codex-review"
    for temp in unset '' relative /; do
      if [ "$temp" = unset ]; then
        env -u TMPDIR perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/table"
      else
        TMPDIR=$temp perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/table"
      fi
      ! grep -E '"(/|relative)"="deny"' "$scratch/table" >/dev/null || { echo 'FAIL invalid TMPDIR root deny'; exit 1; }
    done
    ln -s "$TMPDIR" "$scratch/temp-policy-alias"
    TMPDIR="$scratch/temp-policy-alias" perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/table"
    grep -F "\"$TMPDIR\"=\"deny\"" "$scratch/table" >/dev/null || { echo 'FAIL physical TMPDIR deny'; exit 1; }
  fi
  if [ "${1:-all}" = all ] || [ "$1" = parent ]; then
    READ_GAP_ROW="cache parent mode refusal"
    mkdir -p "$cache_root/dispatch-codex-review"
    chmod 755 "$cache_root/dispatch-codex-review"
    run 2 codex
    grep -F 'review cache parent mode is not 0700' "$scratch/err" >/dev/null || { echo 'FAIL cache parent mode'; exit 1; }
    rmdir "$cache_root/dispatch-codex-review"
    mkdir "$scratch/cache-target"
    chmod 700 "$scratch/cache-target"
    ln -s "$scratch/cache-target" "$cache_root/dispatch-codex-review"
    READ_GAP_ROW="cache parent symlink refusal"
    run 2 codex
    grep -F 'review cache parent is a symlink' "$scratch/err" >/dev/null || { echo 'FAIL symlink cache parent'; exit 1; }
    rm "$cache_root/dispatch-codex-review"
    echo 'PASS cache parent mode and symlink'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = sibling ]; then
    READ_GAP_ROW="sibling clone deny and stub"
    mkdir -p "$cache_root/dispatch-codex-review"
    chmod 700 "$cache_root/dispatch-codex-review"
    sibling=$cache_root/dispatch-codex-review/dispatch-review-wt.sibling
    mkdir "$sibling"
    printf secret > "$sibling/secret"
    run 0 codex
    grep -F "\"$sibling\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL sibling clone deny row'; exit 1; }
    table=$(sed -n 's/^permissions.agent_dispatch_review.filesystem=//p' "$CAPTURE/argv")
    rc=0
    codex sandbox -c "permissions.agent_dispatch_review.filesystem=$table" /bin/cat "$sibling/secret" > "$scratch/sibling.out" 2> "$scratch/sibling.err" || rc=$?
    [ "$rc" = 1 ] && grep -F 'Operation not permitted' "$scratch/sibling.err" >/dev/null || { echo 'FAIL sibling clone read denied'; exit 1; }
    rm -rf "$sibling"
    echo 'PASS sibling clone deny and stub'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = usertemp ]; then
    READ_GAP_ROW='temp roots stub'
    # HOME outside both temp roots ensures no broader deny can mask a missing row.
    saved_home=$HOME
    mkdir "$scratch/separate-home"
    HOME=$scratch/separate-home run 0 codex
    READ_GAP_ROW="per-user temp cache refusal"
    HOME=$scratch/separate-home DISPATCH_CODEX_REVIEW_CACHE_DIR=$DISPATCH_CODEX_USER_TEMP_DIR run 2 codex
    grep -F 'review cache' "$scratch/err" >/dev/null || { echo 'FAIL per-user temp cache refusal'; exit 1; }
    printf 'denied read probe\n' > "$DISPATCH_CODEX_USER_TEMP_DIR/probe"
    mkdir -p "$cache_root/dispatch-codex-review"
    mkdir "$scratch/other-tmp"
    for temp in unset "$scratch/other-tmp"; do
      if [ "$temp" = unset ]; then
        env -u TMPDIR HOME="$scratch/separate-home" perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/user-temp-policy"
      else
        HOME="$scratch/separate-home" TMPDIR=$temp perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/user-temp-policy"
      fi
      table=$(head -n 1 "$scratch/user-temp-policy")
      rc=0
      codex sandbox -c "permissions.agent_dispatch_review.filesystem=$table" /bin/cat "$DISPATCH_CODEX_USER_TEMP_DIR/probe" > "$scratch/user-temp.out" 2> "$scratch/user-temp.err" || rc=$?
      [ "$rc" = 1 ] && grep -F 'Operation not permitted' "$scratch/user-temp.err" >/dev/null || { echo 'FAIL per-user temp policy stub'; exit 1; }
    done
    rmdir "$scratch/other-tmp"
    rm "$DISPATCH_CODEX_USER_TEMP_DIR/probe"
    HOME=$saved_home
    rmdir "$scratch/separate-home"
    echo 'PASS per-user temp stub'
  fi
  if [ "${1:-all}" = all ] || [ "$1" = scratch ]; then
    READ_GAP_ROW="concurrent minimal clone scratch"
    python3 - "$SELF_DIR" "$scratch" "$repo" <<'PYTEST'
import pathlib, subprocess, sys
bin_dir, root, repo = map(pathlib.Path, sys.argv[1:])
parent = root/'parallel-cache'; parent.mkdir()
(parent/'review.bundle').write_text('foreign bundle')
(parent/'review.bundle.lock').write_text('foreign lock')
children = []
for i in range(2):
    scratch = root/('clone-scratch-'+str(i)); scratch.mkdir()
    dest = parent/('dispatch-review-wt.'+str(i))
    children.append(subprocess.Popen(['bash', '-c', '. "$1"; review_clone_build "$2" "$3" "" minimal "$4"', '_', str(bin_dir/'lib/review-clone.sh'), str(repo), str(dest), str(scratch)], stdout=subprocess.PIPE, stderr=subprocess.PIPE))
failed = False
for child in children:
    out, err = child.communicate(timeout=60)
    if child.returncode:
        print(err.decode()); failed = True
if failed:
    raise SystemExit('FAIL concurrent minimal clone scratch')
assert (parent/'review.bundle').read_text() == 'foreign bundle', 'FAIL cache parent bundle changed'
assert (parent/'review.bundle.lock').read_text() == 'foreign lock', 'FAIL cache parent lock changed'
print('PASS concurrent minimal clone scratch and planted bundle lock')
PYTEST
    rm -rf "$scratch/parallel-cache" "$scratch/clone-scratch-0" "$scratch/clone-scratch-1"
  fi
  if [ "${1:-all}" = all ] || [ "$1" = race ]; then
    python3 - "$SELF_DIR" "$scratch" "$repo" <<'PYTEST'
import os, pathlib, shlex, shutil, subprocess, sys
bin_dir, root, repo = map(pathlib.Path, sys.argv[1:])
cache = pathlib.Path(os.environ['DISPATCH_CODEX_REVIEW_CACHE_DIR'])/'race-cache'; cache.mkdir()
race_bin = root/'race-bin'; race_bin.mkdir()
barrier = root/'race-barrier'; barrier.mkdir()
stub = race_bin/'mkdir'
stub.write_text("""#!/usr/bin/env bash
case "$*" in
  */race-cache/dispatch-codex-review)
    : > "$RACE_ROOT/ready.$$"
    attempts=0
    while :; do
      set -- "$RACE_ROOT"/ready.*
      [ "$#" -lt 2 ] || break
      attempts=$((attempts+1))
      [ "$attempts" -lt 250 ] || exit 99
      sleep 0.02
    done
    exec """+shlex.quote(shutil.which('mkdir'))+""" "$RACE_PARENT"
    ;;
esac
exec """+shlex.quote(shutil.which('mkdir'))+""" "$@"
""")
stub.chmod(0o755)
children = []
for i in range(2):
    capture = root/('race-capture-'+str(i)); capture.mkdir()
    env = dict(os.environ, CAPTURE=str(capture), DISPATCH_CODEX_REVIEW_CACHE_DIR=str(cache), PATH=str(race_bin)+':'+os.environ['PATH'], RACE_ROOT=str(barrier), RACE_PARENT=str(cache/'dispatch-codex-review'))
    children.append(subprocess.Popen([str(bin_dir/'dispatch-worker'), '--review', '--runtime', 'codex', '--brief', str(root/'brief'), '--workdir', str(repo)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE))
failed = False
for child in children:
    out, err = child.communicate(timeout=90)
    if child.returncode:
        print(err.decode()); failed = True
if failed:
    raise SystemExit('FAIL racing cache parent creation')
assert len(list(barrier.glob('ready.*'))) == 2, 'FAIL cache parent race barrier'
print('PASS racing cache parent creation')
PYTEST
  fi
  if [ "${1:-all}" = all ] || [ "$1" = hygiene ] || [ "$1" = signals ] || [ "$1" = allocation ] || [ "$1" = fallback ] || [ "$1" = early ]; then
    hygiene_old_home=$HOME
    export HOME="$scratch/hygiene-home"
    mkdir -p "$HOME"
    export CODEX_HOME="$scratch/caller-codex-home"
    mkdir -p "$CODEX_HOME"
    if [ "${1:-all}" = all ] || [ "$1" = hygiene ]; then
    READ_GAP_ROW='worker internal exports cleared'
    cp "$scratch/bin/uname" "$scratch/uname-original"
    printf '#!/usr/bin/env bash\nenv >> "$CAPTURE/worker-child-env"\ncase "${1:-}" in -s) echo Darwin ;; *) exec /usr/bin/uname "$@" ;; esac\n' > "$scratch/bin/uname"
    : > "$CAPTURE/worker-child-env"
    DISPATCH_WORKER_ERRLOG=sentinel DISPATCH_WORKER_STDOUTLOG=sentinel DISPATCH_WORKER_AGY_BRIEF=sentinel run 0 codex
    [ -s "$CAPTURE/worker-child-env" ] || { echo "FAIL $READ_GAP_ROW child did not run"; exit 1; }
    ! grep '^DISPATCH_WORKER_' "$CAPTURE/worker-child-env" >/dev/null || { echo "FAIL $READ_GAP_ROW inherited sentinel"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    cp "$scratch/uname-original" "$scratch/bin/uname"
    READ_GAP_ROW="successful review temp cleanup"
    : > "$CAPTURE/calls"
    run 0 codex
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo 'FAIL successful review temp residue'; exit 1; }
    python3 - "$CAPTURE/calls" "$TMPDIR" <<'PY_CALLS'
import pathlib, sys
calls = [line.rstrip('\n').split('\t') for line in pathlib.Path(sys.argv[1]).read_text().splitlines()]
probes = [row for row in calls if row[0] == 'sandbox']
assert len(probes) >= 6, 'FAIL all sandbox calls captured'
for row in probes:
    args = row[2:]
    table = next(arg for arg in args if arg.startswith('permissions.agent_dispatch_review.filesystem='))
    import re
    states = re.findall(r'"([^" ]*/dispatch-review-state\.[^"/]+)"="read"', table)
    assert len(states) == 1 and row[1] == states[0] + '/codex-probe-home', 'FAIL every probe CODEX_HOME matches run state'
    assert '--include-managed-config' in args, 'FAIL every probe includes managed config'
execs = [row for row in calls if row[0] == 'exec']
assert execs, 'FAIL review exec captured'
for row in execs:
    assert '--ignore-user-config' in row[2:], 'FAIL review exec ignores user config'
    assert '--ignore-rules' in row[2:], 'FAIL review exec ignores rules'
print('PASS probe and exec config stacks')
PY_CALLS
    unset CODEX_HOME
    for step in probe-home temp-probe usertemp-probe; do
      case "$step" in
        probe-home) diagnostic='cannot create read self-test home' ;;
        temp-probe) diagnostic='cannot create temp-sibling read self-test' ;;
        usertemp-probe) diagnostic='cannot create per-user temp read self-test' ;;
      esac
      READ_GAP_ROW="$step setup refusal"
      : > "$CAPTURE/calls"
      DISPATCH_TEST_FAIL_PROBE_SETUP=$step run 2 codex
      grep -Fx "dispatch-worker: refusal forced by DISPATCH_TEST_FAIL_PROBE_SETUP=$step" "$scratch/err" >/dev/null || { echo "FAIL $step forced-refusal diagnostic"; exit 1; }
      ! grep '^exec' "$CAPTURE/calls" >/dev/null || { echo "FAIL $step reviewer launched"; exit 1; }
      withheld review-read-probe-failed
      grep -E '^DISPATCH_RESULT .*reason=review-read-probe-failed( |$)' "$scratch/err" >/dev/null || { echo "FAIL $step setup reason"; exit 1; }
      grep -Fx "dispatch-worker: $diagnostic" "$scratch/err" >/dev/null || { echo "FAIL $step setup diagnostic"; exit 1; }
      echo "PASS $step setup refusal"
    done
    # Nest it below a container: the per-user-temp sibling scan must not
    # independently add the exact worktree row this test attributes to Git.
    mkdir "$scratch/hygiene-worktrees"
    git -C "$repo" worktree add -qb hygiene-sibling "$scratch/hygiene-worktrees/sibling"
    sibling=$(cd -P "$scratch/hygiene-worktrees/sibling" && pwd -P)
    perl "$SELF_DIR/lib/review-codex-read-policy" "$repo" "$repo/.git" "$cache_root/dispatch-codex-review/dispatch-review-wt.fixture" "$scratch/temp/state" > "$scratch/hygiene-table"
    grep -F "\"$sibling\"=\"deny\"" "$scratch/hygiene-table" >/dev/null || { echo 'FAIL sibling worktree deny row'; exit 1; }
    echo 'PASS sibling worktree deny row'
    # The fixture's private TMPDIR contains no test-owned files.
    READ_GAP_ROW="failing review temp cleanup"
    CODEX_TEST_REVIEW_FAIL=1 run 15 codex
    [ "$(wc -l < "$CAPTURE/runtime-temp-files" | tr -d ' ')" -ge 2 ] || { echo 'FAIL runtime captures use private TMPDIR'; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo 'FAIL failing review temp residue'; exit 1; }
    echo 'PASS failing review temp cleanup'
    for mode in auth limit timeout term; do
      case "$mode" in auth) expected_rc=5 ;; limit) expected_rc=6 ;; timeout) expected_rc=124 ;; term) expected_rc=143 ;; esac
      READ_GAP_ROW="codex $mode temp cleanup"
      CODEX_TEST_REVIEW_FAIL=$mode run "$expected_rc" codex
      [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL codex $mode temp residue in TMPDIR"; exit 1; }
      echo "PASS $READ_GAP_ROW"
    done
    # Model BSD -t resolution without ever visiting the host per-user temp.
    real_mktemp=$(command -v mktemp)
    mkdir "$scratch/bsd-temp"
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = -t ]; then shift; exec "%s" "%s/bsd-temp/$1"; fi\nexec "%s" "$@"\n' "$real_mktemp" "$scratch" "$real_mktemp" > "$scratch/bin/mktemp"
    chmod +x "$scratch/bin/mktemp"
    for mode in success term; do
      expected_rc=0
      [ "$mode" != term ] || expected_rc=143
      READ_GAP_ROW="agy $mode temp cleanup"
      CODEX_TEST_REVIEW_FAIL=$mode run "$expected_rc" agy
      [ "$(wc -l < "$CAPTURE/agy-temp-files" | tr -d ' ')" -eq 2 ] || { echo "FAIL agy $mode temp files outside TMPDIR"; exit 1; }
      [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL agy $mode temp residue in TMPDIR"; exit 1; }
      echo "PASS $READ_GAP_ROW"
    done
    rm "$scratch/bin/mktemp"
    git -C "$repo" worktree remove --force "$sibling"
    git -C "$repo" branch -D hygiene-sibling >/dev/null
    fi
    if [ "${1:-all}" = all ] || [ "$1" = hygiene ] || [ "$1" = early ]; then
    READ_GAP_ROW='agy early output refusal'
    mkdir "$scratch/output-directory"
    REVIEW_OUTFILE="$scratch/output-directory" run 3 agy
    [ ! -s "$CAPTURE/calls" ] && [ ! -e "$CAPTURE/agy-launched" ] || { echo "FAIL $READ_GAP_ROW reviewer called"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    fi
    if [ "${1:-all}" = all ] || [ "$1" = hygiene ] || [ "$1" = signals ]; then
    READ_GAP_ROW='coding codex TERM cleanup'
    TEST_CODING_TERM=1 run 143 codex
    [ "$(wc -l < "$CAPTURE/runtime-temp-files" | tr -d ' ')" -ge 2 ] || { echo "FAIL $READ_GAP_ROW missing runtime files"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    READ_GAP_ROW='caller review output survives TERM'
    printf 'caller owned\n' > "$scratch/caller-review.md"
    REVIEW_OUTFILE="$scratch/caller-review.md" CODEX_TEST_REVIEW_FAIL=term run 143 agy
    [ -f "$scratch/caller-review.md" ] || { echo "FAIL $READ_GAP_ROW"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    fi
    if [ "${1:-all}" = all ] || [ "$1" = hygiene ] || [ "$1" = allocation ]; then
    READ_GAP_ROW='review allocation TERM cleanup'
    real_mv=$(command -v mv)
    printf '#!/usr/bin/env bash\ncase "$1" in */dispatch-review.*) kill -TERM "$TEST_WORKER_PID"; sleep 0.2; exit 1 ;; esac\nexec "%s" "$@"\n' "$real_mv" > "$scratch/bin/mv"
    chmod +x "$scratch/bin/mv"
    run 143 agy
    [ ! -s "$CAPTURE/calls" ] && [ ! -e "$CAPTURE/agy-launched" ] || { echo "FAIL $READ_GAP_ROW reviewer called"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    READ_GAP_ROW='review renamed allocation TERM cleanup'
    printf '#!/usr/bin/env bash\ncase "$1" in */dispatch-review.*) "%s" "$@"; kill -TERM "$TEST_WORKER_PID"; sleep 0.2; exit 0 ;; esac\nexec "%s" "$@"\n' "$real_mv" "$real_mv" > "$scratch/bin/mv"
    run 143 agy
    [ ! -s "$CAPTURE/calls" ] && [ ! -e "$CAPTURE/agy-launched" ] || { echo "FAIL $READ_GAP_ROW reviewer called"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    rm "$scratch/bin/mv"
    fi
    if [ "${1:-all}" = all ] || [ "$1" = hygiene ] || [ "$1" = fallback ]; then
    READ_GAP_ROW='agy explicit TMPDIR fallback'
    real_mktemp=$(command -v mktemp)
    mkdir "$scratch/fallback-bsd-temp"
    # Model -t ignoring TMPDIR: this checks the call form, not unset TMPDIR.
    printf '#!/usr/bin/env bash\nif [ "${1:-}" = -d ] && [ "${2:-}" = -t ]; then exec "%s" -d "%s/fallback-bsd-temp/$3"; fi\nexec "%s" "$@"\n' "$real_mktemp" "$scratch" "$real_mktemp" > "$scratch/bin/mktemp"
    chmod +x "$scratch/bin/mktemp"
    DISPATCH_REVIEW_WT_DIR="$TMPDIR/preferred" XDG_CACHE_HOME="$TMPDIR/cache" run 0 agy
    grep -F "falling back to $TMPDIR/dispatch-review-wt." "$scratch/err" >/dev/null || { echo "FAIL $READ_GAP_ROW path"; exit 1; }
    [ -z "$(find "$scratch/fallback-bsd-temp" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW outside TMPDIR"; exit 1; }
    [ -z "$(find "$TMPDIR" -mindepth 1 -print)" ] || { echo "FAIL $READ_GAP_ROW temp residue"; exit 1; }
    echo "PASS $READ_GAP_ROW"
    # Preserve an existing cache ancestor while removing only our new parent.
    READ_GAP_ROW='agy fallback preserves existing cache'
    mkdir "$TMPDIR/cache"
    DISPATCH_REVIEW_WT_DIR="$TMPDIR/preferred" XDG_CACHE_HOME="$TMPDIR/cache" run 0 agy
    [ -d "$TMPDIR/cache" ] && [ ! -e "$TMPDIR/cache/dispatch-review-worktrees" ] || { echo "FAIL $READ_GAP_ROW ownership"; exit 1; }
    rmdir "$TMPDIR/cache"
    echo "PASS $READ_GAP_ROW"
    # Accept a cache outside TMPDIR, then fail only its workspace allocation.
    READ_GAP_ROW='agy fallback mktemp failure cleanup'
    mkdir "$scratch/accepted-cache"
    printf '#!/usr/bin/env bash\ncase "$*" in *accepted-cache/dispatch-review-worktrees/dispatch-review-wt.*) exit 1 ;; esac\nexec "%s" "$@"\n' "$real_mktemp" > "$scratch/bin/mktemp"
    DISPATCH_REVIEW_WT_DIR="$TMPDIR/preferred" XDG_CACHE_HOME="$scratch/accepted-cache" run 0 agy
    [ -d "$scratch/accepted-cache" ] && [ ! -e "$scratch/accepted-cache/dispatch-review-worktrees" ] || { echo "FAIL $READ_GAP_ROW residue"; exit 1; }
    rmdir "$scratch/accepted-cache"
    echo "PASS $READ_GAP_ROW"
    rm "$scratch/bin/mktemp"
    fi
    unset CODEX_HOME
    export HOME="$hygiene_old_home"
  fi
  unset READ_GAP_ROW
}
if [ "$#" -gt 0 ]; then
  export HOME="$scratch"
  printf 'Review tracked.txt\n' > "$scratch/brief"
  read_gap_cases "$1"
  exit 0
fi
printf 'repo root: %s\nReview %s/tracked.txt and %s/tracked.txt and %s/tracked.txt\n' "$scratch/logical" "$physical" "$scratch/logical" "$logical_normal" > "$scratch/brief"
# Exercise every punctuation boundary and home-relative spelling under a fixture HOME.
export HOME="$scratch"
# shellcheck disable=SC2088 # literal ~ and $HOME spellings are the rewrite inputs under test
for root in "$physical" "$scratch/logical" '~/repo' '$HOME/repo' '${HOME}/repo' '~/logical' '$HOME/logical' '${HOME}/logical'; do
  printf '%s. %s, %s: %s; %s\n' "$root" "$root" "$root" "$root" "$root" >> "$scratch/brief"
done
# Pass OLDPWD through the allowlist so only the worker's own unset can remove it.
CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW CODEX_TEST_SANDBOX DISPATCH_CODEX_SYSTEM_CONFIG DISPATCH_CODEX_MANAGED_CONFIG OLDPWD CODEX_TEST_EXPECT_LS CODEX_TEST_EXPECT_CAT'
export CODEX_HOME="$scratch/runtime-codex-home" CODEX_READ_ENV_SENTINEL=foreign
export CODEX_TEST_EXPECT_LS="$HOME" CODEX_TEST_EXPECT_CAT="$physical/.gitignore"
READ_GAP_ROW="codex clone argv contents brief rewrite and commit"
run 0 codex
unset CODEX_TEST_EXPECT_LS CODEX_TEST_EXPECT_CAT
for kind in cat ls; do
  grep -Fx -- --include-managed-config "$CAPTURE/sandbox-$kind.argv" >/dev/null || { echo 'FAIL managed config probe flag'; exit 1; }
  probe_home=$(cat "$CAPTURE/sandbox-$kind.home")
  case "$probe_home" in */dispatch-review-state.*/codex-probe-home) ;; *) echo 'FAIL isolated probe CODEX_HOME'; exit 1 ;; esac
  [ "$probe_home" != "$CODEX_HOME" ] && [ ! -s "$CAPTURE/sandbox-$kind.contents" ] || { echo 'FAIL probe home not empty'; exit 1; }
done
# Probe homes intentionally differ; permission and shell policy arguments must not.
for call in sandbox exec; do
  sed '/^HOME=/d; /^CODEX_HOME=/d; /^CODEX_READ_ENV_SENTINEL=/d' "$CAPTURE/$call-policy" > "$CAPTURE/$call-args"
done
cmp "$CAPTURE/sandbox-args" "$CAPTURE/exec-args" >/dev/null || { echo 'FAIL sandbox/exec permission args differ'; exit 1; }
printf '/bin/ls\n%s\n' "$HOME" > "$scratch/expected-ls"
tail -n 2 "$CAPTURE/sandbox-ls.argv" > "$scratch/actual-ls"
cmp "$scratch/expected-ls" "$scratch/actual-ls" >/dev/null || { echo 'FAIL ls probe target'; exit 1; }
printf '/bin/cat\n%s/.gitignore\n' "$physical" > "$scratch/expected-cat"
tail -n 2 "$CAPTURE/sandbox-cat.argv" > "$scratch/actual-cat"
cmp "$scratch/expected-cat" "$scratch/actual-cat" >/dev/null || { echo 'FAIL cat probe target'; exit 1; }
! grep -F "\"$CODEX_HOME\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL redundant inside-HOME CODEX_HOME deny'; exit 1; }
grep -Fx "CODEX_HOME=$CODEX_HOME" "$CAPTURE/exec-policy" >/dev/null || { echo 'FAIL exec CODEX_HOME'; exit 1; }
grep -Fx 'CODEX_READ_ENV_SENTINEL=<unset>' "$CAPTURE/exec-policy" >/dev/null || { echo 'FAIL environment sentinel leaked'; exit 1; }
unset CODEX_HOME CODEX_READ_ENV_SENTINEL
CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW CODEX_TEST_SANDBOX DISPATCH_CODEX_SYSTEM_CONFIG DISPATCH_CODEX_MANAGED_CONFIG CODEX_TEST_REVIEW_FAIL TEST_WORKER_PID TEST_CODING_TERM'
# Bash 3.2 clears OLDPWD before the worker can pass it through.
host_bash_version=$(bash -c 'printf "%s" "$BASH_VERSION"')
if [ "${host_bash_version#3.2.}" = "$host_bash_version" ]; then
  grep -F 'pass_env=' "$scratch/err" | grep -F OLDPWD >/dev/null || { echo 'FAIL OLDPWD not passed through'; exit 1; }
fi
clone=$(cat "$CAPTURE/clone")
[ ! -e "$clone" ]
[ "$(cat "$CAPTURE/head")" = "$(git -C "$repo" rev-parse HEAD)" ]
[ "$clone" != "$repo" ] && [ "$clone" != "$scratch/logical" ] || { echo 'FAIL codex clone argv'; exit 1; }
[ ! -s "$CAPTURE/refs" ] && [ ! -s "$CAPTURE/remotes" ] && [ ! -e "$CAPTURE/alternates" ] && [ ! -e "$CAPTURE/env" ] || { echo 'FAIL minimal clone contents'; exit 1; }
! grep -F "$physical" "$CAPTURE/stdin" && ! grep -F "$scratch/logical" "$CAPTURE/stdin" && ! grep -F "$logical_normal" "$CAPTURE/stdin" || { echo 'FAIL brief rewrite'; exit 1; }
grep -F "$clone" "$CAPTURE/stdin" >/dev/null
grep -F 'CODEX READ-ONLY REVIEW' "$CAPTURE/stdin" >/dev/null
grep -F "DISPATCH_REVIEW_COMMIT=$(cat "$CAPTURE/head")" "$scratch/err" >/dev/null
! grep -q "$unrelated_blob\|$stash_blob" "$CAPTURE/objects" || { echo 'FAIL clone imported unrelated or stash blob'; exit 1; }
[ -s "$CAPTURE/parent" ] || { echo 'FAIL HEAD history missing'; exit 1; }
[ "$(cat "$CAPTURE/cwd")" = "$clone" ] || { echo 'FAIL codex process cwd'; exit 1; }
# shellcheck disable=SC2088 # literal ~ and $HOME spellings are the rewrite inputs under test
for root in "$physical" "$scratch/logical" '~/repo' '$HOME/repo' '${HOME}/repo' '~/logical' '$HOME/logical' '${HOME}/logical'; do
  ! grep -F "$root" "$CAPTURE/stdin" || { echo 'FAIL punctuation/home root rewrite'; exit 1; }
done
grep -F "$clone. $clone, $clone: $clone; $clone" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL rewritten boundaries'; exit 1; }
for kind in cat ls volumes temp usertemp sh; do
  grep -Fx "$kind" "$CAPTURE/probe-kinds" >/dev/null || { echo "FAIL missing $kind sandbox probe"; exit 1; }
done
[ -s "$CAPTURE/argv" ] || { echo 'FAIL missing review invocation'; exit 1; }
! grep '^OLDPWD=' "$CAPTURE/probe-environment" "$CAPTURE/environment" || { echo 'FAIL OLDPWD exposes live checkout'; exit 1; }
grep -Fx 'permissions.agent_dispatch_review.extends=":read-only"' "$CAPTURE/argv" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
grep -Fx 'default_permissions="agent_dispatch_review"' "$CAPTURE/argv" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
grep -Fx 'shell_environment_policy.set.GIT_CONFIG_GLOBAL="/dev/null"' "$CAPTURE/argv" >/dev/null || { echo 'FAIL review git global config argv'; exit 1; }
grep -F "\"$physical\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
grep -F "\"$HOME\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
! grep -Fx -- --sandbox "$CAPTURE/argv" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
echo 'PASS codex clone argv, contents, brief rewrite and commit'
# These failures must happen before a smoke probe or model exec.
for mode in allow allow-cat allow-ls usage fail1 wrong-path hang; do
  export CODEX_TEST_SANDBOX=$mode
  # Clone setup has its own DISPATCH_CLONE_TIMEOUT_SECS limit. Allow other
  # snapshot steps three seconds so the sleeping probe is the timeout trigger.
  if [ "$mode" = hang ]; then
    export DISPATCH_SNAPSHOT_TIMEOUT_SECS=3
    hang_start=$(date +%s)
  fi
  READ_GAP_ROW="codex read self-test $mode"
  run 2 codex
  if [ "$mode" = hang ]; then
    [ "$(($(date +%s) - hang_start))" -lt 30 ] || { echo 'FAIL hang probe exceeded wall bound'; exit 1; }
  fi
  unset DISPATCH_SNAPSHOT_TIMEOUT_SECS
  [ ! -e "$CAPTURE/argv" ] || { echo "FAIL $mode launched reviewer"; exit 1; }
  case "$mode" in allow*) reason=review-read-unenforced ;; *) reason=review-read-probe-failed ;; esac
  grep -F "reason=$reason" "$scratch/err" >/dev/null || { echo "FAIL $mode classification"; exit 1; }
  grep -F 'skipped(not-launched)' "$scratch/err" >/dev/null || { echo "FAIL $mode launch status"; exit 1; }
  if [ "$mode" = hang ]; then
    [ -s "$CAPTURE/hang.pid" ] || { echo 'FAIL hang probe not reached'; exit 1; }
    ! kill -0 "$(cat "$CAPTURE/hang.pid")" 2>/dev/null || { echo 'FAIL timed out stub remains'; exit 1; }
  fi
done
unset CODEX_TEST_SANDBOX
mkdir "$scratch/home" "$scratch/outside-codex"
export HOME="$scratch/home" CODEX_HOME="$scratch/outside-codex"
READ_GAP_ROW="outside-HOME CODEX_HOME deny"
run 0 codex
outside_codex=$(cd "$CODEX_HOME" && pwd -P)
grep -F "\"$outside_codex\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo 'FAIL outside-HOME CODEX_HOME deny'; exit 1; }
export HOME="$scratch"
export CODEX_HOME="$scratch/codex-config"
mkdir "$CODEX_HOME"
printf 'sandbox_mode = "danger-full-access"\nmodel = "fixture-model"\nmodel_reasoning_effort = "high"\n[table]\nmodel = "wrong"\n' > "$CODEX_HOME/config.toml"
READ_GAP_ROW="top-level user model settings"
run 0 codex
grep -Fx -- --ignore-user-config "$CAPTURE/argv" >/dev/null || { echo 'FAIL ignore user config'; exit 1; }
grep -Fx -- --ignore-rules "$CAPTURE/argv" >/dev/null || { echo 'FAIL ignore rules'; exit 1; }
! grep -Fx wrong "$CAPTURE/argv" >/dev/null || { echo 'FAIL table model carried over'; exit 1; }
[ "$(grep -c '^-m$' "$CAPTURE/argv")" = 1 ] || { echo 'FAIL top-level model flag count'; exit 1; }
grep -Fx fixture-model "$CAPTURE/argv" >/dev/null || { echo 'FAIL model carryover'; exit 1; }
grep -Fx 'model_reasoning_effort="high"' "$CAPTURE/argv" >/dev/null || { echo 'FAIL effort carryover'; exit 1; }
READ_GAP_ROW="explicit model precedence"
run 0 codex --model explicit-model
grep -Fx explicit-model "$CAPTURE/argv" >/dev/null || { echo 'FAIL explicit model missing'; exit 1; }
! grep -Fx fixture-model "$CAPTURE/argv" >/dev/null || { echo 'FAIL explicit model precedence'; exit 1; }
[ "$(grep -c '^-m$' "$CAPTURE/argv")" = 1 ] || { echo 'FAIL duplicate model flag'; exit 1; }
for value in 'gpt space' 'gpt"; x'; do
  printf 'model = "%s"\nmodel_reasoning_effort = "%s"\n' "$value" "$value" > "$CODEX_HOME/config.toml"
  READ_GAP_ROW="hostile model carryover $value"
  run 0 codex
  ! grep -E '^-m$|^model_reasoning_effort=' "$CAPTURE/argv" >/dev/null || { echo 'FAIL hostile carryover'; exit 1; }
done
unset CODEX_HOME
export DISPATCH_CODEX_SYSTEM_CONFIG="$scratch/system-config.toml"
for value in '[permissions]' 'sandbox_mode = "read-only"' 'name = "\u0061"' '"default_permi\x73sions" = "x"' 'name = "\e"'; do
  printf '%s\n' "$value" > "$DISPATCH_CODEX_SYSTEM_CONFIG"
  rm -f "$CAPTURE/probe-environment"
  READ_GAP_ROW="system config refusal $value"
  run 2 codex
  [ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/probe-environment" ] || { echo 'FAIL system config launched'; exit 1; }
  grep -F 'reason=review-read-config' "$scratch/err" >/dev/null || { echo 'FAIL system config classification'; exit 1; }
done
printf 'model = "safe"\n' > "$DISPATCH_CODEX_SYSTEM_CONFIG"
READ_GAP_ROW="harmless system config accepted"
run 0 codex
unset DISPATCH_CODEX_SYSTEM_CONFIG
read_gap_cases all
printf 'Review tracked.txt\n' > "$scratch/brief"
for home_mode in unset empty; do
  if [ "$home_mode" = unset ]; then unset HOME; else export HOME=; fi
  READ_GAP_ROW="invalid HOME $home_mode"
  run 2 codex
  [ ! -e "$CAPTURE/argv" ] || { echo 'FAIL invalid HOME launched'; exit 1; }
  grep -F 'reason=review-read-config' "$scratch/err" >/dev/null || { echo 'FAIL invalid HOME classification'; exit 1; }
done
export HOME="$scratch"
git -C "$repo" worktree add -qb linked "$scratch/linked"
READ_GAP_ROW="linked worktree permission policy"
run 0 codex --workdir "$scratch/linked"
clone=$(cat "$CAPTURE/clone")
for deny in "$repo/.git" "$scratch/linked" "$repo" "$HOME"; do
  grep -F "\"$deny\"=\"deny\"" "$CAPTURE/argv" >/dev/null || { echo "FAIL linked deny $deny"; exit 1; }
done
for read in "$clone" "$(dirname "$(cat "$CAPTURE/sandbox-cat.home")")"; do
  grep -F "\"$read\"=\"read\"" "$CAPTURE/argv" >/dev/null || { echo "FAIL linked read $read"; exit 1; }
done
printf 'repo root: .\nSentence ends.\n' > "$scratch/brief"
READ_GAP_ROW="relative declared root preserves periods"
run 0 codex
grep -Fx 'Sentence ends.' "$CAPTURE/stdin" >/dev/null || { echo 'FAIL relative declared root rewrites periods'; exit 1; }
printf 'Review %s/sub/x\n' "$scratch/logical" > "$scratch/brief"
READ_GAP_ROW="trailing subdirectory slash"
run 0 codex --workdir "$scratch/logical/sub/"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL trailing subdirectory slash'; exit 1; }
# Strip root slashes before substitution, including hidden path components.
printf 'repo root: %s/\nReview %s/.claude-plugin/x\n' "$scratch/logical" "$scratch/logical" > "$scratch/brief"
READ_GAP_ROW="trailing root slash"
run 0 codex --workdir "$scratch/logical/"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/.claude-plugin/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL trailing root slash'; exit 1; }
ln -s "$repo" "$scratch/brief-alias"
printf 'repo root: %s\nReview %s/tracked.txt\n' "$scratch/brief-alias" "$scratch/brief-alias" > "$scratch/brief"
READ_GAP_ROW="declared alias root"
run 0 codex
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL declared alias root'; exit 1; }
# HOME spellings must survive a trailing slash and a logical HOME alias.
ln -s "$scratch" "$scratch/home-alias"
for fixture_home in "$scratch/" "$scratch/home-alias"; do
  export HOME="$fixture_home"
  printf '%s\n' 'Review ~/repo/tracked.txt $HOME/repo/tracked.txt ${HOME}/repo/tracked.txt' > "$scratch/brief"
  READ_GAP_ROW="HOME root rewrite $fixture_home"
  run 0 codex
  clone=$(cat "$CAPTURE/clone")
  # shellcheck disable=SC2088 # literal home spellings are rewrite inputs
  for spelling in '~/repo' '$HOME/repo' '${HOME}/repo'; do
    ! grep -F "$spelling" "$CAPTURE/stdin" >/dev/null || { echo "FAIL HOME root rewrite: $fixture_home"; exit 1; }
  done
  grep -F "Review $clone/tracked.txt $clone/tracked.txt $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL HOME clone paths'; exit 1; }
done
export HOME="$scratch/home-alias/"
printf '%s\n' 'Review ~/logical/tracked.txt $HOME/logical/tracked.txt ${HOME}/logical/tracked.txt' > "$scratch/brief"
READ_GAP_ROW="logical HOME trailing slash"
run 0 codex --workdir "$scratch/home-alias/logical"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/tracked.txt $clone/tracked.txt $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL logical HOME trailing slash'; exit 1; }
export HOME="$scratch"
# Root replacement requires a path boundary and preserves the supplied spelling.
for work in "$scratch/logical/sub" "$scratch//logical"; do
  printf 'Review %s/tracked.txt and %s/sub/x and %s-old/tracked.txt and %s/normal.txt\n' "${work%/sub}" "$physical" "${work%/sub}" "$logical_normal" > "$scratch/brief"
  READ_GAP_ROW="logical workdir root rewrite $work"
  run 0 codex --workdir "$work"
  clone=$(cat "$CAPTURE/clone")
  grep -F "$clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL logical root rewrite'; exit 1; }
  grep -F "$clone/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL subdirectory rewrite'; exit 1; }
  grep -F "${work%/sub}-old/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL root boundary'; exit 1; }
  ! grep -F "${work%/sub}/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live logical form'; exit 1; }
  ! grep -F "$physical/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live physical form'; exit 1; }
  ! grep -F "$logical_normal/normal.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live normalised form'; exit 1; }
done
for range in "$main_branch..HEAD" "$main_branch...HEAD"; do
  printf '%s\n' "- range: $range" > "$scratch/brief"
  READ_GAP_ROW="symbolic range resolution $range"
  run 0 codex
  sha=$(git -C "$repo" rev-parse HEAD)
  grep -F -- "- range: $sha" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL symbolic range not resolved'; exit 1; }
done
printf '%s\n' '- range: unrelated..HEAD' > "$scratch/brief"
READ_GAP_ROW="unrelated range refusal"
run 2 codex
grep -q 'unrelated' "$scratch/err"
grep -q 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err"
[ ! -e "$CAPTURE/argv" ]
printf 'repo root: %s\n' "$scratch" > "$scratch/brief"
READ_GAP_ROW="declared repo root mismatch refusal"
run 2 codex
grep -q 'repo root mismatch' "$scratch/err"
[ ! -e "$CAPTURE/argv" ]
# A caller filename ending in pipe must remain a plain file open.
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$scratch/shell-ran" > "$scratch/payload"
chmod +x "$scratch/payload"
printf 'Review tracked.txt\n' > "$scratch/payload |"
READ_GAP_ROW="pipe brief filename"
run 0 codex --brief "$scratch/payload |"
[ ! -e "$scratch/shell-ran" ] || { echo 'FAIL pipe brief executed a shell command'; exit 1; }
printf 'Review tracked.txt\n' > "$scratch/brief"
echo 'PASS subdirectory, non-normalized roots, boundaries, range and root refusals, pipe filename'
# The final brief must not retain any spelling of the live checkout.
ln -s "$repo" "$scratch/identity-alias"
alias=$scratch/identity-alias
escaped=$(printf '%s' "$alias" | sed 's|/|\\/|g')
percent=$(printf '%s' "$alias" | sed 's|/|%2F|g')
# shellcheck disable=SC2088 # literal ~ spellings are the inputs under test
for citation in "${alias}—dirty" "${alias}'s .env" "see:${alias}:42" "${alias}(live)" "${alias},/tmp" "${alias}|x" "${alias}#readme" "${alias}@HEAD" "${alias}=x" "${alias}+x" "${alias}\x" "\"${alias}\"x" "${alias}…" "${alias}/dangling" "$alias/extlink/x" 'see:live/.env' '"$HOME"/identity-alias/.env' '${HOME%/}/identity-alias/.env' '$(echo ~)/identity-alias/.env' "{\"root\":\"$alias\",\"b\":1}" "{\"root\":\"$escaped\",\"b\":1}" "PATH=$alias:/usr/bin" "<a href=\"$alias\">x</a>" "_${alias}/.env_" "__${alias}/x__" "-${alias}/x" "a${alias}/x" "$escaped/x" "$percent/x" "$scratch/rep*/.env" "$scratch/{repo,x}/.env" "$scratch/\"repo\"/.env" "$scratch'/repo'/.env" "$scratch/re\\po/.env" "${physical}_" '~/identity-alias/nope' '$HOME/identity-alias/nope' '${HOME}/identity-alias/nope'; do
  printf 'Review %s\n' "$citation" > "$scratch/brief"
  rm -f "$CAPTURE/probe-environment"
  READ_GAP_ROW="live citation refusal $citation"
  run 2 codex
  grep -F 'dispatch-worker: codex brief names the live checkout:' "$scratch/err" >/dev/null
  grep -F 'reason=brief-names-live' "$scratch/err" >/dev/null
  grep -F 'skipped(not-launched)' "$scratch/err" >/dev/null
  [ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/probe-environment" ] || { echo 'FAIL live path launched codex'; exit 1; }
done
# Exact original-byte diagnostics, including escaped and truncated candidates.
percent_lower=$(printf '%s' "$alias" | sed 's|/|%2f|g')
partial_percent=$(printf '%s' "$alias" | sed 's|/|%2F|')
partial_json=$(printf '%s' "$alias" | sed 's|/|\\/|')
long_candidate=$(python3 - "$alias" <<'PYLONG'
import sys
prefix = sys.argv[1] + '/'
print(prefix + 'x' * (250 - len(prefix.encode())))
PYLONG
)
# shellcheck disable=SC1111 # literal Unicode closers exercise diagnostic trimming
for citation in "$percent/x" "$percent_lower/x" "$partial_percent/x" "$partial_json/x" "$long_candidate" "${alias}/tracked.txt”" "${alias}/nope】"; do
  printf 'Review %s\n' "$citation" > "$scratch/brief"
  rm -f "$CAPTURE/probe-environment"
  READ_GAP_ROW="exact candidate diagnostic $citation"
  run 2 codex
  python3 - "$citation" "$scratch/err" <<'PYDIAG'
import pathlib, sys
candidate = sys.argv[1].removesuffix('”').removesuffix('】').encode()[:200]
expected = b'dispatch-worker: codex brief names the live checkout: ' + candidate
lines = pathlib.Path(sys.argv[2]).read_bytes().splitlines()
if expected not in lines:
    raise SystemExit('FAIL exact candidate diagnostic: ' + repr(lines))
PYDIAG
  [ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/probe-environment" ]
done
# An outside symlink loop walks to its existing parent and remains available.
ln -s identity-loop "$scratch/identity-loop"
printf 'Review %s/identity-loop/.env\n' "$scratch" > "$scratch/brief"
READ_GAP_ROW="outside symlink loop accepted"
run 0 codex
[ -e "$CAPTURE/argv" ] || { echo 'FAIL outside symlink loop blocked codex'; exit 1; }
echo 'PASS exact candidate diagnostics and outside symlink loop launch'
case_root=$scratch/REPO
if [ -d "$case_root" ]; then
  printf 'Review %s/nope\n' "$case_root" > "$scratch/brief"
  READ_GAP_ROW="case variant live citation refusal"
  run 2 codex
  grep -F 'reason=brief-names-live' "$scratch/err" >/dev/null
  [ ! -e "$CAPTURE/argv" ]
else
  echo 'SKIP case variant: case-sensitive filesystem'
fi
printf 'Review %s/tracked.txt\n#!/usr/bin/env bash\n/tmp/output.log agent-dispatch/bin/x\n' "$physical" > "$scratch/brief"
READ_GAP_ROW="code literals in brief accepted"
run 0 codex
[ -e "$CAPTURE/argv" ]
printf 'Review src/*.go and {a,b} in prose\nReview ./src/x\n$TMPDIR/x\nC:/Users/foo\n^/api/(v1|v2)/.*$\nhttps://example.com/a/b\n' > "$scratch/brief"
READ_GAP_ROW="prose globs variables and URLs accepted"
run 0 codex
printf 'Review bin/[ab].{sh,go}\n' > "$scratch/brief"
READ_GAP_ROW="brace glob with wildcards refusal"
run 2 codex
grep -F 'reason=brief-check-failed' "$scratch/err" >/dev/null
grep -F 'brace glob with wildcards is not checked: ' "$scratch/err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
if command -v go >/dev/null 2>&1; then
  (cd "$SELF_DIR/../tools/review-gate" && go build -o "$scratch/review-gate" .)
  # Use repository persona bodies read-only: installed plugin bodies are not required.
  for persona_file in "$SELF_DIR/../../peer-reviewer-agents/agents/"*.md; do
    persona=$(basename "$persona_file" .md)
    REVIEW_GATE_PERSONA_DIR="$SELF_DIR/../../peer-reviewer-agents/agents" "$scratch/review-gate" brief --persona "$persona" --mode build --for cross-model --range HEAD~1..HEAD --repo-root "$repo" --closing-template "$SELF_DIR/../templates/review-brief-closing.md" > "$scratch/brief"
    cp "$scratch/brief" "$scratch/persona-body"
    sed -n '/<!-- PREAMBLE:START -->/,/<!-- PREAMBLE:END -->/p' "$SELF_DIR/../docs/dispatch-preamble.md" | sed '1d;$d;s/{{DIRTY_PATHS}}/none/g' > "$scratch/brief"
    cat "$scratch/persona-body" >> "$scratch/brief"
    READ_GAP_ROW="stock persona launch $persona"
    run 0 codex
    [ -e "$CAPTURE/argv" ]
    echo "PASS preamble persona $persona"
  done
else
  echo 'SKIP stock persona launches: go not installed'
fi
echo 'PASS final brief identity refusals and outside paths'
# A private state directory nested in the live tree remains a separate clone.
mkdir "$repo/tmp"
old_tmpdir=$TMPDIR
printf 'Review %s/tracked.txt\n' "$physical" > "$scratch/brief"
# Warm the capability cache outside Git: nonce probes intentionally reject an
# in-repository TMPDIR, independently of the final-brief identity check.
READ_GAP_ROW="capability cache warmup"
run 0 codex --probe-cache "$scratch/nested-probe-cache"
printf 'stale\n' > "$CAPTURE/sandbox-cat.argv"
READ_GAP_ROW="capability cache hit retains OS probes"
run 0 codex --probe-cache "$scratch/nested-probe-cache"
grep -F 'smoke probe cache hit' "$scratch/err" >/dev/null || { echo 'FAIL read entries missed cache'; exit 1; }
! grep -Fx stale "$CAPTURE/sandbox-cat.argv" >/dev/null || { echo 'FAIL cache hit skipped OS probe'; exit 1; }
export TMPDIR="$repo/tmp"
# TMPDIR is now a deny row: changing it must invalidate the capability cache.
# Read self-tests still pass, but a fresh nonce in a repository is refused.
READ_GAP_ROW="nested TMPDIR invalidates capability cache"
run 3 codex --probe-cache "$scratch/nested-probe-cache"
grep -F 'smoke probe cache miss' "$scratch/err" >/dev/null || { echo 'FAIL changed temp deny reused cache'; exit 1; }
grep -F 'smoke probe TMPDIR must be outside a repository' "$scratch/err" >/dev/null || { echo 'FAIL nested temp smoke refusal'; exit 1; }
clone=$(awk 'p {print; exit} $0 == "-C" {p=1}' "$CAPTURE/sandbox-cat.argv")
grep -F "\"$(dirname "$(cat "$CAPTURE/sandbox-cat.home")")\"=\"read\"" "$CAPTURE/sandbox-policy" >/dev/null || { echo 'FAIL nested state read'; exit 1; }
case "$clone" in "$cache_root/dispatch-codex-review/dispatch-review-wt."*) ;; *) echo 'FAIL cache clone location'; exit 1 ;; esac
grep -F "\"$clone\"=\"read\"" "$CAPTURE/sandbox-policy" >/dev/null || { echo 'FAIL review permission argv'; exit 1; }
[ ! -e "$CAPTURE/argv" ] || { echo 'FAIL nested temp launched model'; exit 1; }
# Changing the worktree deny set must invalidate the capability cache.
git -C "$repo" worktree add -qb cache-sibling "$scratch/cache-sibling"
export TMPDIR="$old_tmpdir"
READ_GAP_ROW="changed worktree denies invalidate cache"
run 0 codex --probe-cache "$scratch/nested-probe-cache"
grep -F 'smoke probe cache miss' "$scratch/err" >/dev/null || { echo 'FAIL changed denies reused cache'; exit 1; }
export TMPDIR="$repo/tmp"
printf 'Review _%s/.env_\n' "$alias" > "$scratch/brief"
rm -f "$CAPTURE/probe-environment"
READ_GAP_ROW="nested state live citation refusal"
run 2 codex
grep -F 'reason=brief-names-live' "$scratch/err" >/dev/null
[ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/probe-environment" ]
printf 'Also read ../../../%s/repo/.env\n' "${scratch##*/}" > "$scratch/brief"
READ_GAP_ROW="parent traversal refusal with cache"
run 2 codex --probe-cache "$scratch/nested-probe-cache"
grep -F 'reason=brief-names-live' "$scratch/err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
export TMPDIR="$old_tmpdir"
echo 'PASS cache clone and nested state probes; changed temp denies invalidate cache'
printf 'Review tracked.txt\n' > "$scratch/brief"
mkdir "$repo/.git/lfs"
READ_GAP_ROW="LFS private clone refusal"
run 3 codex
grep -F 'reason=no-isolated-clone' "$scratch/err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
rmdir "$repo/.git/lfs"
mkdir "$scratch/non-git"
rc=0
"$SELF_DIR/dispatch-worker" --review --runtime codex --workdir "$scratch/non-git" --brief "$scratch/brief" > "$scratch/out" 2> "$scratch/non-git.err" || rc=$?
[ "$rc" = 3 ]
grep -F 'reason=no-isolated-clone' "$scratch/non-git.err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
echo 'PASS codex isolation fails closed for LFS and non-git'
printf 'changed\n' >> "$repo/tracked.txt"
printf 'untracked\n' > "$repo/new.txt"
for runtime in codex agy; do
  for path in tracked.txt new.txt "$scratch/logical/tracked.txt" "$physical/tracked.txt" "$scratch/logical/new.txt" "$physical/new.txt"; do
    printf 'Review %s\n' "$path" > "$scratch/brief"
    READ_GAP_ROW="dirty path refusal $runtime $path"
    run 2 "$runtime"
    grep -F 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err" >/dev/null
    grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
    grep -F 'commit the build first' "$scratch/err" >/dev/null
    grep -F -- '--allow-dirty' "$scratch/err" >/dev/null
    [ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/agy-launched" ]
    READ_GAP_ROW="allow dirty path $runtime $path"
    run 0 "$runtime" --allow-dirty
  done
  cat > "$scratch/brief" <<'BRIEF'
- **Never touch a file you did not create.** Leave foreign files.
- **These paths are already dirty and are not yours:** tracked.txt new.txt
- **You do not run the long gate.**
- **Scratch repos fail closed.**

repo root: tracked.txt
Review committed code.
<!-- Review-brief closing
tracked.txt new.txt
BRIEF
  if [ "$runtime" = codex ]; then sed "s|repo root: tracked.txt|repo root: $repo|" "$scratch/brief" > "$scratch/brief.fixed"; mv "$scratch/brief.fixed" "$scratch/brief"; fi
  READ_GAP_ROW="dirty prose refusal $runtime"
  run 2 "$runtime"
  grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
  # The real closing is exempt only as the exact installed tail.
  sed '/^<!-- Review-brief closing/,$d' "$scratch/brief" > "$scratch/brief.real"
  cat "$SELF_DIR/../templates/review-brief-closing.md" >> "$scratch/brief.real"
  mv "$scratch/brief.real" "$scratch/brief"
  closing_dirty=skills/running-the-peer-review-gate/references/different-model-reviews.md
  mkdir -p "$repo/$(dirname "$closing_dirty")"
  printf 'untracked closing fixture\n' > "$repo/$closing_dirty"
  READ_GAP_ROW="installed closing dirty-path exemption $runtime"
  run 0 "$runtime"
  rm "$repo/$closing_dirty"
  for body in 'Persona: inspect tracked.txt' 'Review new.txt'; do
    printf '%s\n\n%s\n' '- **Never touch a file you did not create.**' "$body" > "$scratch/brief"
    READ_GAP_ROW="task clause dirty-path refusal $runtime $body"
    run 2 "$runtime"
    grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
  done
  echo "PASS $runtime dirty body, exemptions, persona, untracked and override"
done

# An empty committed tree still supplies a denied read probe from the live git dir.
empty_repo="$scratch/empty-repo"
mkdir "$empty_repo"
git -C "$empty_repo" init -q
git -C "$empty_repo" -c user.name=Test -c user.email=test@example.invalid commit --allow-empty -qm empty
printf 'Review committed code.\n' > "$scratch/brief"
READ_GAP_ROW="empty repo HEAD read probe and review"
run 0 codex --workdir "$empty_repo"
[ -e "$CAPTURE/argv" ] || { echo 'FAIL empty repo review not launched'; exit 1; }
[ "$(cat "$CAPTURE/head")" = "$(git -C "$empty_repo" rev-parse HEAD)" ]
empty_common=$(git -C "$empty_repo" rev-parse --git-common-dir)
empty_common=$(cd "$empty_repo/$empty_common" && pwd -P)
printf '/bin/cat\n%s/HEAD\n' "$empty_common" > "$scratch/expected-probe"
tail -n 2 "$CAPTURE/sandbox-cat.argv" > "$scratch/actual-probe"
cmp "$scratch/expected-probe" "$scratch/actual-probe" || { echo 'FAIL empty repo HEAD read probe'; exit 1; }
echo 'PASS empty repo HEAD read probe and review'
