#!/usr/bin/env python3
"""Check executable fixture setup, following sourced fixture dependencies.

Shell callers assign both seams and write getconf/uname stubs, or call the
shared helper. Python fixtures assign both seams in env.update/dict and write
stubs through their executable/stub functions. Hand-written stubs remain valid;
sourcing the function-only helper does not install it.
"""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
files = list((root/'bin').glob('test-*.sh')) + list((root/'bin/lib').glob('test-*.sh')) + list((root/'test').rglob('*.sh'))
texts = {p: '\n'.join(line for line in p.read_text().splitlines() if not line.lstrip().startswith('#')) for p in files}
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
    helper = r'^\s*setup_codex_review_isolation\s+\S'
    patterns = [
        rf'^\s*(?:export\s+)?{name}=\S|\b{name}=str\('
        for name in ('DISPATCH_CODEX_REVIEW_CACHE_DIR', 'DISPATCH_CODEX_USER_TEMP_DIR')
    ]
    patterns += [
        rf'>\s*[^\n]*?/{name}[\'\"]?(?:\s|$)|(?:stub|executable)\([\'\"]{name}[\'\"]\s*,'
        for name in ('getconf', 'uname')
    ]
    valid = bool(re.search(helper, expanded, re.MULTILINE)) or all(
        re.search(pattern, expanded, re.MULTILINE) for pattern in patterns
    )
    # Inspect the caller's execution order, not appended helper definitions.
    lines = text.splitlines()
    setups = [i for i, line in enumerate(lines) if re.search(helper, line) or any(
        re.search(pattern, line) for pattern in patterns[:2]
    ) or re.search(r'^\s*(?:\.|source)\s.*fixture\.sh', line)]
    if setups:
        for line in lines[max(setups)+1:]:
            if re.search(r'^\s*reset_dispatch_env(?:\s|$)', line) or (
                re.search(r'^\s*unset\s', line) and re.search(
                    r'\bDISPATCH_CODEX_(?:REVIEW_CACHE|USER_TEMP)_DIR\b', line
                )
            ):
                valid = False
    if not valid:
        bad.append(p.relative_to(root))
for p in sorted(bad):
    print(f'FAIL codex review isolation: {p}', file=sys.stderr)
sys.exit(bool(bad))
