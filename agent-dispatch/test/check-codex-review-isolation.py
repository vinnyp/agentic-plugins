#!/usr/bin/env python3
"""Search review callers and follow their shared fixture dependencies."""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
files = list((root/'bin').glob('test-*.sh')) + list((root/'bin/lib').glob('test-*.sh')) + list((root/'test').rglob('*.sh'))
texts = {p: p.read_text() for p in files}
by_name = {}
for p in files:
    by_name.setdefault(p.name, []).append(p)

def setup(p, seen):
    if p in seen:
        return ''
    seen.add(p)
    text = texts[p]
    result = text
    for line in text.splitlines():
        if re.search(r'^\s*(?:\.|source)\s', line):
            for name, paths in by_name.items():
                if name in line:
                    for source in paths:
                        # This helper defines a function; sourcing alone does not
                        # install platform stubs or export either seam.
                        if source.name == 'test-codex-isolation.sh' and not re.search(
                            r'^\s*setup_codex_review_isolation\s+', text, re.MULTILINE
                        ):
                            continue
                        result += '\n' + setup(source, seen)
    return result

bad = []
for p, text in texts.items():
    calls = '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith('#') and not re.search(r'--runtime[ =]+agy\b', line))
    if '--review' not in calls or 'codex' not in calls or not ('--runtime' in calls or 'worker_run' in calls):
        continue
    if not re.search(r'dispatch-worker|\$DW\b|worker_run', text):
        continue
    expanded = setup(p, set())
    if not all(re.search(pattern, expanded) for pattern in (
        r'DISPATCH_CODEX_REVIEW_CACHE_DIR\s*[=\'\"]',
        r'DISPATCH_CODEX_USER_TEMP_DIR\s*[=\'\"]',
        r'(?:uname.*Darwin|Darwin.*uname)',
        r'getconf',
    )):
        bad.append(p.relative_to(root))
for p in sorted(bad):
    print(f'FAIL codex review isolation: {p}', file=sys.stderr)
sys.exit(bool(bad))
