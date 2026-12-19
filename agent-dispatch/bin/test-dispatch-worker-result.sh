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
env.update(HOME=str(root), GIT_CONFIG_GLOBAL=str(root/'global'), GIT_CONFIG_NOSYSTEM='1',
           TMPDIR=str(root), XDG_CACHE_HOME=str(root/'cache'))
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
for runtime in ('codex', 'agy', 'claude'):
    executable(runtime, '''case "${1:-}" in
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
 signal) : > "$READY"; exec sleep 2 ;;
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
# Reviews now use a dedicated Perl supervisor instead of the timeout process.
real_perl = shutil.which('perl')
executable('perl', '''case "${1:-}" in
*/review-runtime) [ "$CASE" != timer ] || exit 125 ;;
esac
exec "'''+real_perl+'''" "$@"''')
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
env.update(PATH=str(stubs)+':'+env['PATH'], CASE='ok', SOURCE=str(repo), READY=str(root/'ready'),
           CODING_DISPATCH_PASS_ENV='CASE SOURCE READY', KILL_AFTER='1s')
worker = str(bin_dir/'dispatch-worker')
def check(case, expected_rc, kind, reason, runtime='codex', extra=(), commit=True):
    runenv = dict(env, CASE=case)
    args = [worker, '--review', '--runtime', runtime, '--brief', str(root/'brief'),
            '--workdir', str(repo), '--model', 'fixture', '--timeout', '4s', *extra]
    p = subprocess.run(args, cwd=repo, env=runenv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=120)
    expected = f'DISPATCH_RESULT kind={kind} reason={reason}'
    assert p.returncode == expected_rc, (case, p.returncode, p.stderr)
    if case in ('2', '10'):
        diagnostic = f'dispatch-worker: runtime exited {case}; reported as 15 (runtime-exit)'
        assert diagnostic in p.stderr.splitlines(), (case, p.stderr)
        assert p.stderr.index(diagnostic) < p.stderr.index(expected), (case, p.stderr)
        assert ' original_rc=15\n' in p.stderr, (case, p.stderr)
    if case == 'cleanup':
        assert 'synthetic cleanup failure' in p.stderr
    lines = p.stderr.splitlines()
    assert lines[-1] == expected, (case, p.stderr)
    assert sum(x.startswith('DISPATCH_RESULT ') for x in lines) == 1, (case, p.stderr)
    assert lines[-3].startswith('DISPATCH_REVIEW_STATE='), (case, p.stderr)
    assert lines[-2] == 'DISPATCH_REVIEW_COMMIT='+ (sha if commit else ''), (case, p.stderr)
    print('PASS:', case, runtime, expected_rc, expected)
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
check('timer', 3, 'error', 'environment')
check('clone', 3, 'error', 'no-isolated-clone', 'agy')
check('auth', 5, 'unavailable', 'codex-auth')
check('limit', 6, 'unavailable', 'codex-limit')
check('thin', 8, 'rejected', 'thin-review', 'agy')
for status in ('124', '137'):
    check(status, 124, 'hung', 'bound')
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
                          '--workdir', str(repo), '--timeout', '4s'], cwd=repo,
                         env=dict(env, CASE='signal'), stdout=out, stderr=err)
    try:
        deadline = time.monotonic()+15
        while not ready.exists() and p.poll() is None and time.monotonic() < deadline:
            time.sleep(.02)
        assert ready.exists(), 'worker never reached runtime phase'
        p.send_signal(signal.SIGTERM)
        assert p.wait(timeout=60) == 143
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()
lines = (root/'signal.err').read_text().splitlines()
assert lines[-1] == 'DISPATCH_RESULT kind=interrupted reason=signal', lines
assert sum(x.startswith('DISPATCH_RESULT ') for x in lines) == 1
print('PASS: runtime-phase SIGTERM -> 143 interrupted/signal')
PY
