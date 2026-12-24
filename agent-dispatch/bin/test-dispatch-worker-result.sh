#!/usr/bin/env bash
# Public CLI result contract; all runtimes and timer failure modes are synthetic.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$here/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/worker-result.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
python3 - "$here" "$scratch" <<'PY'
import os
import re
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

bin_dir, root = map(Path, sys.argv[1:])
repo = root / 'repo'
repo.mkdir()
env = {k: v for k, v in os.environ.items() if k in ('PATH', 'SYSTEMROOT', 'LANG')}
env.update(HOME=str(root/'home'), GIT_CONFIG_GLOBAL=str(root/'global'), GIT_CONFIG_NOSYSTEM='1',
           TMPDIR=str(root/'temp'), XDG_CACHE_HOME=str(root/'cache'),
           DISPATCH_CODEX_REVIEW_CACHE_DIR=str(root/'review-cache'), DISPATCH_CODEX_USER_TEMP_DIR=str(root/'user-temp'))
for folder in ('home', 'temp', 'review-cache', 'user-temp'): (root/folder).mkdir()
(root/'global').touch()
def git(*args):
    return subprocess.check_output(['git', '-C', str(repo), *args], env=env, text=True).strip()
git('init', '-q')
(repo/'tracked').write_text('fixture\n')
git('add', '.')
git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'fixture')
sha = git('rev-parse', 'HEAD')
(root/'brief').write_text('Review the change.\n')
stubs = root/'bin'
stubs.mkdir()
def executable(name, body):
    p = stubs/name
    p.write_text('#!/usr/bin/env bash\n'+body+'\n')
    p.chmod(0o755)
executable('uname', 'echo Darwin')
executable('getconf', 'case "$1" in DARWIN_USER_TEMP_DIR) echo "'+str(root/'user-temp')+'" ;; *) exit 1 ;; esac')
for runtime in ('codex', 'agy', 'claude'):
    executable(runtime, '''. test-review-probe.sh
case "${1:-}" in
models) [ "$CASE" != agy-auth ] || { echo 'sign in to Antigravity' >&2; exit 1; }
        [ "$CASE" != model ] || { printf 'other\\tOther\\n'; exit 0; }
        printf 'fixture\\tFixture\\n'; exit 0 ;;
esac
cat >/dev/null
case "$CASE" in
 ok|cleanup) echo 'R1 ALIGN' ;;
 thin) : ;;
 auth) echo 'all models are rejected' >&2; exit 1 ;;
 limit) echo 'usage limit reached' >&2 ;;
 drift) printf '\\n[fixture]\\n drift = true\\n' >> "$SOURCE/.git/config" ;;
 killed) kill -9 $$ ;;
 signal) printf 'partial signal body'; : > "$READY"; exec sleep 600 ;;
 short|noevidence|full) cat "$BODY" ;;
 hang) printf 'partial bounded body'; exec sleep 600 ;;
 ordered) cat "$BODY"; : > "$READY"; while [ ! -f "$RELEASE" ]; do sleep .02; done ;;
 driftbody) cat "$BODY"; printf '\\n[fixture]\\n drift = true\\n' >> "$SOURCE/.git/config" ;;
 *) exit "$CASE" ;;
esac''')
# Real command names: these timer stubs distinguish runtime launch from setup.
real_timer = str(bin_dir/'lib'/'portable-timeout')
for name in ('timeout', 'gtimeout'):
    executable(name, '''args=("$@")
[ "${1:-}" != -k ] || shift 2
shift
case "${1:-}" in codex|agy|claude) [ "$CASE" != timer ] || exit 125 ;; esac
exec "'''+real_timer+'''" "${args[@]}"''')
real_mktemp = shutil.which('mktemp')
executable('mktemp', '''case "$*" in *dispatch-review-wt*) [ "$CASE" != clone ] || exit 1 ;; esac
case "$*" in *dispatch-codex-out*) [ "$CASE" != internal ] || exit 1 ;; esac
exec "'''+real_mktemp+'''" "$@"''')
real_rm = shutil.which('rm')
executable('rm', '''if [ "$CASE" = cleanup ] && [ "$#" = 2 ] && [ "$1" = -f ] && [ -z "$2" ]; then
  echo 'synthetic cleanup failure' >&2
  exit 1
fi
exec "'''+real_rm+'''" "$@"''')
env.update(_DW_RESULT_KIND='forged', _DW_RESULT_REASON='forged', PATH=str(stubs)+':'+env['PATH'], CASE='ok', SOURCE=str(repo), READY=str(root/'ready'),
           BODY=str(root/'body'), RELEASE=str(root/'release'),
           CODING_DISPATCH_PASS_ENV='CASE SOURCE READY BODY RELEASE', KILL_AFTER='1s')
worker = str(bin_dir/'dispatch-worker')
def check(case, expected_rc, kind, reason, runtime='codex', extra=(), commit=True):
    runenv = dict(env, CASE=case)
    args = [worker, '--review', '--runtime', runtime, '--brief', str(root/'brief'),
            '--workdir', str(repo), '--model', 'fixture', '--timeout', '4s', *extra]
    p = subprocess.run(args, cwd=repo, env=runenv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=120)
    p.stderr = re.sub(r'^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted\n', '', p.stderr, flags=re.M)
    expected = f'DISPATCH_RESULT kind={kind} reason={reason}'
    assert p.returncode == expected_rc, (case, p.returncode, p.stderr)
    if case in ('2', '10'):
        diagnostic = f'dispatch-worker: runtime exited {case}; reported as 15 (runtime-exit)'
        assert diagnostic in p.stderr.splitlines(), (case, p.stderr)
        assert p.stderr.index(diagnostic) < p.stderr.index(expected), (case, p.stderr)
        assert ' original_rc=15\n' in p.stderr, (case, p.stderr)
    if case == 'cleanup':
        assert 'synthetic cleanup failure' in p.stderr
    if case == 'auth':
        diagnostics = [x for x in p.stderr.splitlines() if 'runtime exited' in x]
        assert diagnostics == ['dispatch-worker: runtime exited 1; reported as 5 (codex-auth)'], diagnostics
    lines = p.stderr.splitlines()
    assert lines[-1] == expected, (case, p.stderr)
    assert sum(x.startswith('DISPATCH_RESULT ') for x in lines) == 1, (case, p.stderr)
    assert lines[-3].startswith('DISPATCH_REVIEW_STATE='), (case, p.stderr)
    assert lines[-2] == 'DISPATCH_REVIEW_COMMIT='+ (sha if commit else ''), (case, p.stderr)
    assert (root/'temp').is_dir(), 'FAIL capture TMPDIR missing'
    assert not list((root/'temp').glob('dispatch-codex-*')), ('FAIL capture files leaked', case)
    if p.stdout and expected_rc and commit:
        assert p.stdout.startswith(f'[TRUNCATED: {reason}]\n'), (case, 'frame header', p.stdout)
        assert p.stdout.endswith('\n[END TRUNCATED]\n'), (case, 'frame footer', p.stdout)
    print('PASS:', case, runtime, expected_rc, expected, flush=True)
    return p

# A runtime writes before blocking; the worker must keep stdout empty until exit.
body = root/'body'
expected_body = b'Major: fixture.c:12 checked\r\n' + b'x'*1300 + b'\n\nlast byte'
body.write_bytes(expected_body)
ready, release = root/'ready', root/'release'
with (root/'ordered.out').open('wb') as out, (root/'ordered.err').open('wb') as err:
    p = subprocess.Popen([worker, '--review', '--runtime', 'codex', '--brief', str(root/'brief'),
                          '--workdir', str(repo), '--timeout', '20s'], cwd=repo,
                         env=dict(env, CASE='ordered'), stdout=out, stderr=err)
    try:
        deadline = time.monotonic()+15
        while not ready.exists() and p.poll() is None and time.monotonic() < deadline:
            time.sleep(.02)
        assert ready.exists(), 'ordered runtime never ready'
        time.sleep(.2)
        assert (root/'ordered.out').read_bytes() == b'', 'body printed live before runtime exit'
        release.touch()
        assert p.wait(timeout=15) == 0
    finally:
        release.touch()
        if p.poll() is None:
            p.terminate(); p.wait(timeout=10)
assert (root/'ordered.out').read_bytes() == expected_body, 'ordered body changed'
ready.unlink()
print('PASS: body buffered until runtime exits', flush=True)
for runtime in ('codex', 'claude'):
    p = check('full', 0, 'ok', 'review', runtime)
    # subprocess text mode translates CRLF, so compare raw files in the ordering
    # case above and use a byte capture for each runtime here.
    p = subprocess.run([worker, '--review', '--runtime', runtime, '--brief', str(root/'brief'),
                        '--workdir', str(repo)], cwd=repo, env=dict(env, CASE='full'), capture_output=True, timeout=20)
    assert p.returncode == 0 and p.stdout == expected_body, (runtime, 'successful body changed', p)
with (root/'combined').open('wb') as combined:
    p = subprocess.run([worker, '--review', '--runtime', 'claude', '--brief', str(root/'brief'),
                        '--workdir', str(repo)], cwd=repo, env=dict(env, CASE='full'),
                       stdout=combined, stderr=combined, timeout=20)
assert p.returncode == 0
combined = (root/'combined').read_bytes()
assert combined.count(expected_body) == 1
assert combined.index(expected_body) < combined.index(b'DISPATCH_REVIEW_STATE=')
body.write_bytes(b'x'*300)
for runtime in ('codex', 'agy', 'claude'):
    p = check('short', 8, 'rejected', 'thin-review', runtime)
    assert p.stdout == '[TRUNCATED: thin-review]\n' + 'x'*300 + '\n[END TRUNCATED]\n'
    assert f'short {runtime} review' in p.stderr
    assert 'labelled severity AND file:line citation' in p.stderr
body.write_bytes(b'x'*1600)
for runtime in ('codex', 'agy', 'claude'):
    p = check('noevidence', 8, 'rejected', 'thin-review', runtime)
    assert f'do NOT retry the wedged {runtime}.' in p.stderr
p = check('thin', 8, 'rejected', 'thin-review', 'claude')
assert p.stdout == ''
p = check('hang', 124, 'hung', 'bound', extra=('--timeout', '1s'))
assert p.stdout == '[TRUNCATED: bound]\npartial bounded body\n[END TRUNCATED]\n'
body.write_bytes(expected_body)
p = check('driftbody', 10, 'rejected', 'source-drift')
assert 'original_rc=0' in p.stderr

# Invalid durations and missing values fail before the stub can launch.
for source, value in [('--timeout', x) for x in ('0s', '0.0', '15min', '15x', '1h30m', '1e2', '-5', '15 m', 'none', '00')] + [('TIMEOUT', '15min'), ('KILL_AFTER', '1min'), ('KILL_AFTER', '0'), ('KILL_AFTER', '')]:
    args = [worker, '--review', '--brief', str(root/'brief')]
    runenv = dict(env)
    if source == '--timeout': args += ['--timeout', value]
    else: runenv[source] = value
    p = subprocess.run(args, cwd=repo, env=runenv, capture_output=True, text=True, timeout=15)
    assert p.returncode == 2 and source in p.stderr, (source, value, p.stderr)
    assert p.stderr.splitlines()[-1] == 'DISPATCH_RESULT kind=error reason=usage', p.stderr
    assert 'DISPATCH_ENV' not in p.stderr, p.stderr
for runtime in ('workflow', 'a2a-endpoint'):
    check('ok', 2, 'error', 'usage', runtime, commit=False)
check('ok', 2, 'error', 'usage', 'claude', extra=('--timeout',), commit=False)
p = subprocess.run([worker, '--review', '--help'], env=env, capture_output=True, text=True)
assert p.returncode == 0 and 'DISPATCH_RESULT' not in p.stderr and 'DISPATCH_REVIEW_' not in p.stderr, p.stderr
for extraenv, extraargs in [({'TIMEOUT': ''}, []), ({}, ['--timeout', '']), ({'REVIEW_TEE_ERR': str(root/'foreign')}, [])]:
    p = subprocess.run([worker, '--review', '--runtime', 'claude', '--brief', str(root/'brief'), *extraargs], cwd=repo, env=dict(env, **extraenv), capture_output=True, text=True, timeout=20)
    assert p.returncode == 0, p.stderr
assert not (root/'foreign').exists()
# No launched runtime can earn a successful review footer.
no_launch = root/'no-launch'
shutil.copytree(bin_dir, no_launch)
copy_worker = no_launch/'dispatch-worker'
copy_worker.write_text(copy_worker.read_text().replace('codex)         dispatch_codex || rc=$? ;;', 'codex)         : ;;'))
p = subprocess.run([str(copy_worker), '--review', '--brief', str(root/'brief')], cwd=repo, env=env, capture_output=True, text=True, timeout=20)
assert p.returncode == 1 and p.stderr.splitlines()[-1] == 'DISPATCH_RESULT kind=error reason=internal', p.stderr
# Claude reviews cwd even when --workdir points to a different commit.
other = root/'other'
subprocess.run(['git', '-C', str(root), 'clone', '-q', str(repo), str(other)], env=env, check=True)
(other/'tracked').write_text('different HEAD\n')
subprocess.run(['git', '-C', str(other), 'add', 'tracked'], env=env, check=True)
subprocess.run(['git', '-C', str(other), '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-qm', 'other'], env=env, check=True)
p = subprocess.run([worker, '--review', '--runtime', 'claude', '--brief', str(root/'brief'), '--workdir', str(other)], cwd=repo, env=env, capture_output=True, text=True, timeout=20)
assert p.returncode == 0 and 'DISPATCH_REVIEW_COMMIT='+sha in p.stderr, p.stderr
p = subprocess.run([worker, '--review', '--runtime', 'claude', '--brief', str(root/'brief'), '--workdir', str(repo)], cwd=root, env=dict(env, REVIEW_SOURCE_HEAD='foreign'), capture_output=True, text=True, timeout=20)
assert p.returncode == 0 and 'DISPATCH_REVIEW_COMMIT=\n' in p.stderr, p.stderr
# Broken-install bootstrap paths still end with the public result footer.
bootstrap = root/'bootstrap'
(bootstrap/'lib').mkdir(parents=True)
shutil.copy2(worker, bootstrap/'dispatch-worker')
for name in ('agy-models.sh', 'perl-bin.sh', 'timeout-bin.sh'):
    shutil.copy2(bin_dir/'lib'/name, bootstrap/'lib'/name)
original_worker = worker
worker = str(bootstrap/'dispatch-worker')
(bootstrap/'lib'/'timeout-bin.sh').write_text('exit 42\n')
check('ok', 42, 'error', 'exit-42', commit=False)
(bootstrap/'lib'/'timeout-bin.sh').unlink()
check('ok', 3, 'error', 'environment', commit=False)
worker = original_worker
check('ok', 0, 'ok', 'review')
check('cleanup', 0, 'ok', 'review')
check('ok', 0, 'ok', 'review', 'agy')
check('agy-auth', 7, 'unavailable', 'agy-auth', 'agy')
check('model', 9, 'unavailable', 'model-not-offered', 'agy')
# Missing runtime, with PATH still containing every required system helper.
(stubs/'codex').rename(stubs/'codex.saved')
# A host runtime must never be found or invoked.
missing = root/'missing'
missing.mkdir()
for folder in env['PATH'].split(':'):
    if not Path(folder).is_dir():
        continue
    for p in Path(folder).iterdir():
        if p.name in ('codex', 'agy', 'claude') or (missing/p.name).exists():
            continue
        try:
            if p.is_file() and os.access(p, os.X_OK):
                (missing/p.name).symlink_to(p)
        except PermissionError:
            pass
saved_path = env['PATH']
env['PATH'] = str(missing)
check('ok', 3, 'unavailable', 'runtime-missing')
env['PATH'] = saved_path
(stubs/'codex.saved').rename(stubs/'codex')
p = subprocess.run([shutil.which('perl'), str(bin_dir/'lib/review-runtime'), '15min', '1', '-', '-', 'true'], capture_output=True)
assert p.returncode == 125, p
broken = root/'broken'
shutil.copytree(bin_dir, broken)
(broken/'lib/review-runtime').unlink()
worker = str(broken/'dispatch-worker')
check('ok', 3, 'error', 'environment', commit=False)
worker = original_worker
check('clone', 3, 'error', 'no-isolated-clone', 'agy')
check('killed', 15, 'unavailable', 'runtime-exit')
check('auth', 5, 'unavailable', 'codex-auth')
check('limit', 6, 'unavailable', 'codex-limit')
check('thin', 8, 'rejected', 'thin-review', 'agy')
check('124', 124, 'hung', 'bound')
for status in ('125', '126', '127'):
    check(status, 3, 'error', 'environment')
check('137', 15, 'unavailable', 'runtime-exit')
for status in ('1', '2', '10', '14', '15', '42'):
    check(status, 15, 'unavailable', 'runtime-exit')
for runtime in ('agy', 'claude'):
    for status in ('2', '10'):
        check(status, 15, 'unavailable', 'runtime-exit', runtime)
check('2', 15, 'unavailable', 'runtime-exit', extra=('--timeout', '60'))
# Non-review runs retain native exits through both bounded and unbounded paths.
for runtime in ('codex', 'agy', 'claude'):
    for status in ('2', '10'):
        for bound in ('4s', '0'):
            p = subprocess.run([worker, '--runtime', runtime, '--brief', str(root/'brief'),
                                '--workdir', str(repo), '--model', 'fixture', '--timeout', bound],
                               cwd=repo, env=dict(env, CASE=status), stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, text=True, timeout=120)
            assert p.returncode == int(status), (runtime, status, bound, p.stderr)
            assert 'reported as' not in p.stderr, p.stderr
            print('PASS: non-review', runtime, status, bound)
check('internal', 1, 'error', 'internal')
check('ok', 2, 'error', 'usage', extra=('--unknown',), commit=False)
check('drift', 10, 'rejected', 'source-drift')
# Pin SIGTERM to the running claude phase; signal only the worker we started.
ready = root/'ready'
with (root/'signal.out').open('w') as out, (root/'signal.err').open('w') as err:
    p = subprocess.Popen([worker, '--review', '--runtime', 'claude', '--brief', str(root/'brief'),
                          '--workdir', str(repo), '--timeout', '60'], cwd=repo,
                         env=dict(env, CASE='signal'), stdout=out, stderr=err)
    try:
        deadline = time.monotonic()+15
        while not ready.exists() and p.poll() is None and time.monotonic() < deadline:
            time.sleep(.02)
        assert ready.exists(), 'worker never reached runtime phase'
        p.send_signal(signal.SIGTERM)
        assert p.wait(timeout=10) == 143
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()
signal_stderr = re.sub(r'^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted\n', '', (root/'signal.err').read_text(), flags=re.M)
lines = signal_stderr.splitlines()
assert lines[-1] == 'DISPATCH_RESULT kind=interrupted reason=signal', lines
assert sum(x.startswith('DISPATCH_RESULT ') for x in lines) == 1
assert (root/'signal.out').read_text() == '[TRUNCATED: signal]\npartial signal body\n[END TRUNCATED]\n'
print('PASS: runtime-phase SIGTERM -> 143 interrupted/signal')
PY
