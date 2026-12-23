"""Fail-closed inventory accounting and independent worker scenario assertions."""
import csv
import shlex
from pathlib import Path
import sys

root = Path(sys.argv[1])
actual = Path(sys.argv[2]) if len(sys.argv) > 2 else None


def rows(name):
    return list(csv.reader((root / name).open(), delimiter='\t'))


inventory = {tuple(r) for r in rows('contract/inventory.tsv')
             if len(r) == 5 and r[0] == 'dispatch-worker'
             and r[1] in ('exit', 'line', 'flag', 'env')}
covered, exempt = rows('worker-coverage.tsv'), rows('worker-exemptions.tsv')
seen = set()
for row in covered + exempt:
    key = tuple(row[:5])
    assert key in inventory and key not in seen, f'stale/duplicate coverage: {row}'
    seen.add(key)
for row in exempt:
    assert len(row) == 6 and row[5].strip(), row
for row in covered:
    assert len(row) == 7 and row[5].startswith('worker-'), row
    assert (root / 'scenarios' / row[5] / 'scenario.sh').is_file(), row
    if actual:
        directory = actual / row[5]
        observation = row[6]
        if observation.startswith('rc='):
            assert (directory / 'rc').read_text().strip() == observation[3:], row
        else:
            file, fragment = observation.split(':', 1)
            assert fragment in (directory / file).read_text(), row
assert seen == inventory, f'uncovered inventory rows: {inventory - seen}'
if not actual:
    sys.exit(0)

for name, expected in rows('worker-expectations.tsv'):
    assert (actual / name / 'rc').read_text().strip() == expected, name
    assert 'missing recording' not in (actual / name / 'stderr').read_text(), name


result_rows = {
    '0': ('ok', 'review'), '1': ('error', 'internal'), '2': ('error', 'usage'),
    '3': ('error', 'environment'), '5': ('unavailable', 'codex-auth'),
    '6': ('unavailable', 'codex-limit'), '7': ('unavailable', 'agy-auth'),
    '8': ('rejected', 'thin-review'), '9': ('unavailable', 'model-not-offered'),
    '10': ('rejected', 'source-drift'), '15': ('unavailable', 'runtime-exit'),
    '124': ('hung', 'bound'),
}
for name, expected in rows('worker-expectations.tsv'):
    lines = (actual / name / 'stderr').read_text().splitlines()
    if not any(line.startswith('DISPATCH_REVIEW_STATE=') for line in lines):
        continue
    kind, reason = result_rows[expected]
    if name == 'worker-agy-dirty': reason = 'dirty-path'
    assert lines[-1] == f'DISPATCH_RESULT kind={kind} reason={reason}', name
    assert lines[-2].startswith('DISPATCH_REVIEW_COMMIT='), name
    assert lines[-3].startswith('DISPATCH_REVIEW_STATE='), name
    assert sum(line.startswith('DISPATCH_RESULT ') for line in lines) == 1, name


def read(name, file):
    return (actual / ('worker-' + name) / file).read_text()


for runtime in ('codex', 'claude'):
    assert 'permissions.agent_dispatch_review.extends=' in read('codex-review', 'argv')
    assert '--sandbox' not in read('codex-review', 'argv')
    for flag in ('--ignore-user-config', '--ignore-rules'):
        assert flag in read('codex-review', 'argv'), f'FAIL review missing {flag}'
        assert flag not in read('codex-edit', 'argv'), f'FAIL coding argv contains {flag}'
    assert '--permission-mode plan' in read('claude-review', 'argv')
    assert '--dangerously-skip-permissions' in read('claude-edit', 'argv')
    assert '--sandbox danger-full-access' in read('codex-edit', 'argv')
    # The recorded short sign-off fails the shared byte floor.
    assert 'DISPATCH_REVIEW_STATE=clean original_rc=8' in read(runtime+'-review', 'stderr')
    assert read(runtime+'-review', 'stdout').startswith('[TRUNCATED: thin-review]\n')
assert read('agy-review', 'argv').splitlines()[0:2] == ['agy models', 'agy agent']
assert '--agent=fixture-reviewer --dangerously-skip-permissions' in read('agy-review', 'argv')
assert '--dangerously-skip-permissions' not in read('agy-edit', 'argv')
assert 'AUTONOMOUS-EXECUTION MODE' in read('agy-edit', 'stdin.agy.3')
assert 'READ-ONLY REVIEW MODE' in read('agy-review', 'stdin.agy.4')
codex_argv = shlex.split(read('codex-review', 'argv').splitlines()[-1])
clone = codex_argv[codex_argv.index('-C') + 1]
assert '/cache/dispatch-codex-review/' in clone and '/dispatch-review-wt.' in clone
source = read('codex-review', 'scn_tmp').strip() + '/repo'
assert clone != source
commit = next(line.split('=', 1)[1] for line in read('codex-review', 'stderr').splitlines()
              if line.startswith('DISPATCH_REVIEW_COMMIT='))
assert read('codex-review', 'stdin.codex.2') == (
    f'CODEX READ-ONLY REVIEW: work only inside the disposable clone {clone} at commit {commit}. '
    'Only HEAD history is present; symbolic refs do not exist. '
    'You are given only this clone through cwd, -C and this rewritten brief; stay inside it. '
    'The read-only sandbox limits writes, not filesystem reads. Output the review on stdout.\n'
    'Review tracked.txt.\n')
assert source not in read('codex-review', 'stdin.codex.2')
assert read('claude-review', 'stdin.claude.1') == 'Review tracked.txt.\n'
for name in ('agy-dirty', 'agy-allow-dirty', 'agy-allow-env'):
    assert ' M tracked.txt' in read(name, 'state'), name
assert read('agy-dirty', 'argv').splitlines() == ['agy models', 'agy agent']
assert 'brief names uncommitted files: tracked.txt' in read('agy-dirty', 'stderr')
for name in ('agy-allow-dirty', 'agy-allow-env'):
    assert len(read(name, 'argv').splitlines()) == 4
for runtime in ('codex', 'agy', 'claude'):
    assert 'config' in read(runtime+'-drift', 'stderr')
    assert 'critical(' in read(runtime+'-drift', 'stderr')
    assert 'drift = true' not in read(runtime+'-review', 'stderr')
assert len(read('agy-missing-model', 'argv').splitlines()) == 1
assert len(read('agy-auth', 'argv').splitlines()) == 1
for name in ('agy-no-retry', 'agy-bound-once', 'agy-timeout'):
    assert len(read(name, 'argv').splitlines()) == 4, name
    assert 'retrying ONCE' not in read(name, 'stderr')
    assert 'DISPATCH_RESULT kind=hung reason=bound' in read(name, 'stderr')
assert read('agy-bound-once', 'stdout') != read('agy-no-retry', 'stdout')
assert 'output too short' in read('agy-floor', 'stderr')
assert 'no labelled severity' in read('agy-evidence', 'stderr')
assert 'DISPATCH_REVIEW_STATE=clean original_rc=0' in read('agy-spoof', 'stdout')
# The forged success footer cannot override the worker's rejected result.
assert 'DISPATCH_REVIEW_STATE=clean original_rc=8' in read('agy-spoof', 'stderr')
assert 'DISPATCH_RESULT kind=rejected reason=thin-review' in read('agy-spoof', 'stderr')
assert '| R1.1 | ALIGN |\n| E1 | OBJECT |\n| M1 | ABSTAIN |' in read('agy-rows', 'stdout')
assert 'CODING_DISPATCH_CHILD_ENV=unset' in read('codex-child-env', 'stdout')
assert 'result 1' in read('codex-orphan', 'state')
tags = {r[0]: r for r in rows('goldens.tsv')[1:]}
for name in ('codex-orphan',):
    assert tags['worker-'+name][1:3] == ['known-defect', 'README.md#worker-known-defects']
# Codex reviews run the complete filesystem probe sequence before dispatch.
assert sum(int(r[3]) * (1 + int(r[4])) for r in tags.values()
           if r[0].startswith('worker-')) < 510, 'worker scenario budgets exceed 510 seconds'

for name in ('row-align', 'row-object', 'row-abstain'):
    assert len(read('agy-'+name, 'stdout')) < 1200
assert 'DISPATCH_REVIEW_STATE=clean original_rc=0' in read('agy-spoof-valid', 'stderr')

assert read('agy-timeout', 'stdout').count('Minor: tracked.txt:1') == 1

assert 'MISSING promised dep' in read('codex-dep', 'stderr')
assert 'dep present: example.invalid/required' in read('codex-dep-pass', 'stderr')
assert read('pin-fail', 'argv') == ''
for runtime in ('codex', 'agy', 'claude'):
    call = read(runtime + '-review', 'call.' + runtime + ('.4' if runtime == 'agy' else '.2' if runtime == 'codex' else '.1'))
    assert 'source-review-pinned 1' in call
    assert 'review-pinned 0' in read(runtime + '-review', 'state')
assert 'repository different-clone' in read('agy-review', 'call.agy.4')
assert 'repository different-clone' in read('codex-review', 'call.codex.2')
assert read('env', 'state').endswith('worktree-directories\n')
