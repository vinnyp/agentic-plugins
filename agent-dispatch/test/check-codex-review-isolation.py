#!/usr/bin/env python3
"""Lexical lint over this repository's shell suites, not a security boundary.

Scope: join trailing backslash/newline pairs as spaces and preserve original
line numbers. Include the legacy file-wide codex/--review/--runtime (or
worker_run) test OR direct per-line review matches. Always check both seams
and both platform stubs (or the setup helper). Check command segments naming
dispatch-worker, $DW, ${DW} or worker_run with
--review (except explicit non-codex runtimes), and calls to same-file shell function wrappers
whose bodies name the worker and contain --review (including arrays) or
forward "$@"; forwarding wrappers require --review at the call. Exclude explicit
agy/claude runtimes per segment. Check ordering at calls, not definitions, but
check environment stripping throughout bodies and taint their wrappers. Ignore
quoted braces when collecting bodies; reject unclosed functions by name.
Reject env -u NAME, -uNAME, --unset NAME and --unset=NAME for either seam.
Reject env -i, option clusters containing i (such as -iv), env - and
--ignore-environment unless that joined command assigns both seams.
At line start or after (, {, ;, &&, ||, then, do, else, elif or !, reset_dispatch_env, unset of a seam,
export -n of a seam and local of a seam reset setup. Subshell resets also reset
the enclosing stream (conservatively subshell-blind). Restore with standalone
assignment/export lines (including multiple NAME=value tokens) or the setup
helper called in order; sourcing its function alone never restores seams. Prefix assignments carry seams for that call only. Fixtures also need
getconf/uname stubs. This is lexical matching, not shell execution or parsing.
Main's reset-after-last-setup rule is kept as a floor, so the lint never
accepts a file main rejects.
Out of scope: Python callers (subprocess with env=), runtimes held in variables,
and forms built at run time. These are not parsed.
"""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1]).resolve()
files = list((root/'bin').glob('test-*.sh')) + list((root/'bin/lib').glob('test-*.sh')) + list((root/'test').rglob('*.sh'))
def joined(source):
    lines, numbers = [], []
    pending = ''
    start = 1
    for number, line in enumerate(source.splitlines(), 1):
        if not pending:
            start = number
        if line.endswith('\\'):
            pending += line[:-1] + ' '
            continue
        lines.append(pending + line if not (pending + line).lstrip().startswith('#') else '')
        numbers.append(start)
        pending = ''
    if pending:
        lines.append(pending)
        numbers.append(start)
    return '\n'.join(lines), numbers

joined_files = {p: joined(p.read_text()) for p in files}
texts = {p: value[0] for p, value in joined_files.items()}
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
    calls = '\n'.join(segment for line in text.splitlines() for segment in re.split(r';|&&|\|\|', line) if not line.lstrip().startswith('#') and not re.search(r'--runtime[ =]+(?:agy|claude)\b', segment))
    if '--review' not in calls:
        continue
    if not re.search(r'dispatch-worker|\$DW\b|\$\{DW\}|worker_run', text):
        continue
    legacy = '--review' in calls and 'codex' in calls and ('--runtime' in calls or 'worker_run' in calls)
    current = any(re.search(r'dispatch-worker|\$DW\b|\$\{DW\}|worker_run', line) and '--review' in line for line in calls.splitlines())
    if not (legacy or current):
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
    # Keep main's reset-after-last-setup rule over the original caller text.
    lines = '\n'.join(line for line in p.read_text().splitlines()
                      if not line.lstrip().startswith('#')).splitlines()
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
    # Inspect the caller's execution order, not appended helper definitions.
    lines = text.splitlines()
    seams = ('DISPATCH_CODEX_REVIEW_CACHE_DIR', 'DISPATCH_CODEX_USER_TEMP_DIR')
    boundary = r'(?:^|[({;!]|&&|\|\||\b(?:then|do|else|elif)\b)\s*'
    direct = r'(?:dispatch-worker|\$DW\b|\$\{DW\}|worker_run)'
    def is_call(line):
        return bool(re.search(direct, line) and '--review' in line and
                    not re.search(r'--runtime[ =]+(?:agy|claude)\b', line))
    def stripping(line):
        command = re.search(r'\benv\s+([^;|&]+)', line)
        if not command:
            return False
        options = command[1]
        removed = any(re.search(r'(?:-u\s*|--unset(?:=|\s+))' + name + r'\b', options) for name in seams)
        clean = re.search(r'(?:^|\s)(?:-[a-zA-Z]*i[a-zA-Z]*\b|-(?=\s)|--ignore-environment\b)', options)
        return removed or bool(clean and not all(re.search(r'\b'+name+r'=\S+', options) for name in seams))
    def wrapper_call(name, line):
        # Match a literal function command token, including env/prefix and
        # conditional invocations, but not its name() declaration.
        return bool(re.search(r'(?<![A-Za-z_0-9/.-])'+re.escape(name)+r'(?=\s|[;)&|]|$)', line))
    # Lexically collect same-file wrappers, including nested brace blocks.
    wrappers, tainted, body_review = set(), set(), set()
    definitions = list(re.finditer(r'^\s*(?:function\s+([A-Za-z_][A-Za-z_0-9]*)\s*(?:\(\))?|([A-Za-z_][A-Za-z_0-9]*)\s*\(\))\s*[({]', text, re.MULTILINE))
    bodies = {}
    body_lines = set()
    for definition in definitions:
        name = definition[1] or definition[2]
        start = definition.end()
        opener = text[start-1]
        closer = '}' if opener == '{' else ')'
        depth, end = 1, start
        quote = None
        while end < len(text) and depth:
            char = text[end]
            if char == '\\' and quote != "'":
                end += 2
                continue
            if quote:
                if char == quote:
                    quote = None
            elif char in ("'", '"'):
                quote = char
            else:
                depth += (char == opener) - (char == closer)
            end += 1
        if depth:
            valid = False
            print(f'unclosed function {name} in {p.relative_to(root)}', file=sys.stderr)
        bodies[name] = text[start:end-1]
        body_lines.update(range(text[:start].count('\n'), text[:end].count('\n')+1))
    changed = True
    while changed:
        changed = False
        for name, body in bodies.items():
            review_lines = [line for line in body.splitlines() if is_call(line) or any(wrapper_call(w, line) for w in wrappers)]
            worker_body = bool(re.search(direct, body))
            if worker_body and '--review' in body:
                body_review.add(name)
            detected = bool(review_lines or (worker_body and ('--review' in body or '"$@"' in body)))
            if detected and name not in wrappers:
                wrappers.add(name)
                changed = True
            if detected and (any(stripping(line) or re.search(boundary+r'(?:local)\s', line) and any(seam in line for seam in seams) for line in body.splitlines()) or any(wrapper_call(w, body) for w in tainted)) and name not in tainted:
                tainted.add(name)
                changed = True
    failure_line = None
    last_reset = -1
    inherited_setup = expanded[len(text):]
    # Function-only helper definitions cannot seed execution state.
    if 'test-codex-isolation.sh' in text:
        inherited_setup = ''
    restored = set(seams) if (re.search(helper, inherited_setup, re.MULTILINE) or all(
        re.search(pattern, inherited_setup, re.MULTILINE) for pattern in patterns[:2]
    )) else set()
    carried_call = False
    for i, whole_line in enumerate(lines):
        for line in re.split(r";|&&|\|\|", whole_line):
            if stripping(line):
                valid = False
                failure_line = joined_files[p][1][i]
            if i in body_lines:
                continue
            if re.search(boundary+r'reset_dispatch_env(?:\s|$)', line) or (
                re.search(boundary+r'(?:unset|export\s+-n|local)\s', line) and any(re.search(r'\b'+name+r'\b', line) for name in seams)
            ):
                last_reset = i
                restored.clear()
                carried_call = False
            if re.search(helper, line):
                restored.update(seams)
            assignments = {name for name in seams if re.search(r'\b'+name+r'=\S+', line)}
            standalone = bool(re.fullmatch(r'\s*(?:export\s+)?(?:[A-Za-z_][A-Za-z_0-9]*=\S+\s*)+', line))
            if standalone:
                restored.update(assignments)
            called = {w for w in wrappers if wrapper_call(w, line) and (w in body_review or '--review' in line) and not re.search(r'--runtime[ =]+(?:agy|claude)\b', line)}
            if is_call(line) or called:
                positions = [match.start() for match in re.finditer(direct, line)] if is_call(line) else []
                for name in called:
                    positions.extend(match.start() for match in re.finditer(
                        r'(?<![A-Za-z_0-9/.-])'+re.escape(name)+r'(?=\s|[;)&|]|$)', line))
                prefix = re.split(r';|&&|\|\||[({]', line[:min(positions)])[-1]
                carried = {name for name in seams if re.search(r'\b'+name+r'=\S+', prefix)}
                carried_call = carried == set(seams)
                if len(restored | carried) != 2:
                    valid = False
                    failure_line = joined_files[p][1][i]
                if (i not in body_lines and stripping(line)) or called & tainted:
                    valid = False
                    failure_line = joined_files[p][1][i]
    if last_reset >= 0 and len(restored) != 2 and not carried_call and any(is_call(line) for line in lines):
        valid = False
    if not valid:
        bad.append(p.relative_to(root))
        if failure_line is not None:
            print(f'isolation violation at {p.relative_to(root)}:{failure_line}', file=sys.stderr)
for p in sorted(bad):
    print(f'FAIL codex review isolation: {p}', file=sys.stderr)
sys.exit(bool(bad))
