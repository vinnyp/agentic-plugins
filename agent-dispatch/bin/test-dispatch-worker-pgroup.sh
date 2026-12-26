#!/usr/bin/env bash
# All agent command names are owned stubs. The watchdog signals only its worker.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-dispatch-worker-lib.sh"
export CODING_DISPATCH_PASS_ENV="$CODING_DISPATCH_PASS_ENV PG_CASE PG_ROOT"
export PG_ROOT="$TMP"
python3 - "$DW" "$TMP" "$BRIEF" <<'PY'
import os, re, signal, subprocess, sys, time
from pathlib import Path
worker, root, brief = sys.argv[1:]
root = Path(root)
repo = root/'repo'
repo.mkdir()
def git(*args):
    subprocess.run(['git', '-C', str(repo), *args], check=True, stdout=subprocess.DEVNULL)
git('init', '-q')
(repo/'tracked').write_text('fixture\n')
git('add', 'tracked')
git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'fixture')
stub = '''#!/usr/bin/env bash
. test-review-probe.sh
case "${1:-}" in
 models) printf 'fixture\\tFixture\\n'; exit 0 ;;
 agent) printf 'peer-code-reviewer\\n'; exit 0 ;;
esac
cat >/dev/null
perl -MTime::HiRes=time -e 'print time' > "$PG_ROOT/start"
printf '%s\\n' $$ > "$PG_ROOT/runtime"
ps -o pgid= -p $$ | tr -d ' ' > "$PG_ROOT/group"
case "$PG_CASE" in
 bound-term) trap 'echo term > "$PG_ROOT/term"; exit 0' TERM ;;
 ignore) trap '' TERM ;;
esac
case "$PG_CASE" in
 escaped)
   perl "$PG_ROOT/escape.pl" &
   while [ ! -s "$PG_ROOT/child" ]; do sleep .02; done ;;
 normal-term|normal-ignore)
   bash "$PG_ROOT/descendant" &
   while [ ! -s "$PG_ROOT/child" ]; do sleep .02; done ;;
 *) sleep 600 & sleeper=$! ;;
esac
echo 'R1 ALIGN: review body preserved'
echo 'runtime stderr preserved' >&2
# The harness signals as soon as the child file appears: publish it only after the body is
# written, or a slow runner can deliver the signal before there is a body to preserve.
if [ -n "${sleeper:-}" ]; then
  echo "$sleeper" > "$PG_ROOT/child.tmp" && mv "$PG_ROOT/child.tmp" "$PG_ROOT/child"
fi
case "$PG_CASE" in normal-term|normal-ignore|escaped)
  perl -MTime::HiRes=time -e 'print time' > "$PG_ROOT/exit"
  exit 0 ;; esac
if [ "$PG_CASE" = bound-term ]; then
  while :; do sleep .05; done
else wait; fi
'''
(root/'escape.pl').write_text('use POSIX qw(setpgid);\nsetpgid(0,0) == 0 or die $!;\nopen my $f, \'>\', "$ENV{PG_ROOT}/child" or die $!;\nprint $f "$$\\n"; close $f;\nsleep 600;\n')
(root/'descendant').write_text('''if [ "$PG_CASE" = normal-term ]; then
  stamp_term() { perl -MTime::HiRes=time -e 'print time' > "$PG_ROOT/term"; exit 0; }
  trap stamp_term TERM
else trap '' TERM; fi
echo $$ > "$PG_ROOT/child"
while :; do sleep .05; done
''')
for runtime in ('agy', 'codex', 'claude'):
    p = root/'bin'/runtime
    p.write_text(stub)
    p.chmod(0o755)
scale_text = os.environ.get('DISPATCH_CONFORMANCE_BUDGET_SCALE', '1')
scale = int(scale_text) if re.fullmatch(r'[1-9][0-9]?', scale_text) else 1
slack = 5 * max(1, scale)
for runtime in ('codex', 'agy', 'claude'):
    for case in ('hang', 'ignore', 'normal-term', 'normal-ignore', 'bound-term', 'escaped', 'signal-term', 'signal-int'):
        if os.environ.get('PG_ONLY') and case != os.environ['PG_ONLY']: continue
        for name in ('start', 'runtime', 'group', 'child', 'term', 'exit'):
            (root/name).unlink(missing_ok=True)
        bound = 60 if case.startswith('signal') else 2
        grace = min(300, 8 * max(1, scale)) if case == 'normal-term' else 1
        args = [worker, '--review', '--runtime', runtime, '--model', 'fixture', '--brief', brief,
                '--workdir', str(repo), '--timeout', str(bound)]
        with (root/'out').open('w') as out, (root/'err').open('w') as err:
            p = subprocess.Popen(args, env=dict(os.environ, PG_CASE=case, KILL_AFTER=str(grace)), stdout=out, stderr=err)
            try:
                deadline = time.monotonic() + 20 * max(1,scale)
                while not (root/'child').exists() and p.poll() is None and time.monotonic() < deadline:
                    time.sleep(.02)
                assert (root/'child').exists(), (runtime, case, 'never launched', (root/'err').read_text())
                group = int((root/'group').read_text())
                leader = int((root/'runtime').read_text())
                assert group != leader, 'runtime must join the reserved anchor group'
                os.kill(group, 0)  # anchor still reserves the pgid
                signaled = time.monotonic()
                if case.startswith('signal'):
                    p.send_signal(signal.SIGINT if case == 'signal-int' else signal.SIGTERM)
                # Every run has a watchdog, independent of the runtime's 600s sleep.
                rc = p.wait(timeout=10 if case.startswith('signal') else bound+grace+slack+20*max(1,scale))
                elapsed = time.time() - float((root/'start').read_text())
                assert elapsed <= bound+grace+slack, (runtime, case, elapsed)
                if case.startswith('signal'): assert time.monotonic()-signaled <= 10
            finally:
                if p.poll() is None:
                    p.terminate()
                    try: p.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        p.kill(); p.wait()
                    # A failed signal mutant may ignore the forwarded TERM. Its
                    # own 60s deadline still cleans its group; await that bound
                    # without signaling any process other than our worker.
                    if (root/'group').exists():
                        cleanup_deadline = time.monotonic()+bound+grace+2
                        while time.monotonic() < cleanup_deadline:
                            try: os.killpg(int((root/'group').read_text()), 0)
                            except ProcessLookupError: break
                            time.sleep(.05)
                        else: raise AssertionError('watchdog: runtime group failed to expire')
                if case == 'escaped' and (root/'child').exists():
                    try: os.kill(int((root/'child').read_text()), signal.SIGKILL)
                    except ProcessLookupError: pass
        expected = 130 if case == 'signal-int' else 143 if case == 'signal-term' else 0 if case.startswith('normal') or case == 'escaped' else 124
        text = re.sub(r'^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted\n', '', (root/'err').read_text(), flags=re.M)
        assert rc == expected, (runtime, case, rc, text)
        result = 'interrupted reason=signal' if case.startswith('signal') else 'ok reason=review' if expected == 0 else 'hung reason=bound'
        assert text.splitlines()[-1] == 'DISPATCH_RESULT kind='+result, text
        assert 'R1 ALIGN: review body preserved' in (root/'out').read_text()
        assert 'runtime stderr preserved' in text
        if case in ('normal-term', 'bound-term'): assert (root/'term').exists(), (case, 'TERM never delivered')
        if case == 'normal-term':
            # Model prompt group TERM after normal runtime exit, separately from cleanup.
            term_delay = float((root/'term').read_text()) - float((root/'exit').read_text())
            assert term_delay < 1 + .1*scale, ('normal-term TERM after exit', runtime, term_delay)
            # Model cleanup after observed TERM, excluding runtime startup.
            cleanup_elapsed = time.time() - float((root/'term').read_text())
            assert cleanup_elapsed < grace/2, ('normal-term cleanup after TERM', runtime, cleanup_elapsed)
        deadline = time.monotonic()+2
        while time.monotonic() < deadline:
            try: os.killpg(group, 0)
            except ProcessLookupError: break
            time.sleep(.02)
        else: raise AssertionError((runtime, case, 'runtime group survived'))
        print('PASS:', runtime, case, round(elapsed, 2), flush=True)
PY
