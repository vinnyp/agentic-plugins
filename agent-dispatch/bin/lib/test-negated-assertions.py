"""Test-only lexical guard for unchecked shell pipeline negation.

Quoted data, comments and heredoc bodies are skipped. Conditions and explicitly
consumed statuses are allowed; a checked case arm may return its final pipeline.
This includes case arms that ShellCheck SC2251 does not diagnose.
"""
import re
import sys
from pathlib import Path


def tokens(source):
    pattern = re.compile(r"\\\n|\\.|'[^']*'|\"(?:\\.|[^\"\\])*\"|\$\{[^}]*\}|\$\#|#[^\n]*|&&|\|\||;;|<<<|<<-?|[\n;|(){}]|[^\s;|(){}'\"\\#]+", re.S)
    pending = []
    skip_until = 0
    result = []
    # Consume parameter expansions as one token, including nested expansions.
    matches = []
    cursor = 0
    while cursor < len(source):
        match = pattern.match(source, cursor)
        if match is None:
            cursor += 1
            continue
        start, end = match.span()
        if source.startswith('${', start):
            depth = 1
            end = start + 2
            while end < len(source) and depth:
                if source[end] == '\\':
                    end += 2
                    continue
                if source[end] == '{':
                    depth += 1
                elif source[end] == '}':
                    depth -= 1
                end += 1
        matches.append((source[start:end], start, end))
        cursor = end
    for i, (t, start, token_end) in enumerate(matches):
        if start < skip_until:
            continue
        if t.startswith('#') or t == '\\\n':
            continue
        if t in ('<<', '<<-'):
            delimiter = matches[i + 1][0].strip("'\"")
            pending.append((delimiter, t == '<<-'))
        if t == '\n' and pending:
            end = token_end
            for delimiter, tabs in pending:
                for line in source[end:].splitlines(True):
                    end += len(line)
                    if (line.lstrip('\t') if tabs else line).rstrip('\n') == delimiter:
                        break
            skip_until = end
            pending = []
        result.append((t, start, token_end))
    return result


def violations(source):
    ts = tokens(source)
    bad = []
    condition = False
    bracket = 0
    cases = []
    braces = []
    boundaries = ('\n', ';', ';;', '&&', '||', '(', ')', '{', 'then', 'do', 'else')
    for i, (t, start, _) in enumerate(ts):
        command_start = not i or ts[i - 1][0] in boundaries
        if command_start and t in ('if', 'elif', 'while', 'until'):
            condition = True
        elif t in ('then', 'do'):
            condition = False
        if t in ('[', '[['):
            bracket += 1
        elif t in (']', ']]'):
            bracket = max(0, bracket - 1)
        if t == '{':
            braces.append(i >= 2 and ts[i - 1][0] == ')' and ts[i - 2][0] == '(')
        elif t == '}' and braces:
            braces.pop()
        if t == 'case':
            cases.append(i)
        elif t == 'esac' and cases:
            cases.pop()
        if t != '!' or bracket or condition or not command_start:
            continue
        j = i + 1
        while j < len(ts) and ts[j][0] not in ('\n', ';', ';;', '&&', '||', ')', '}'):
            j += 1
        end = ts[j][0] if j < len(ts) else ''
        if end in ('&&', '||'):
            continue
        # Final function pipeline returns its status to the caller.
        k = j
        while k < len(ts) and ts[k][0] == '\n':
            k += 1
        if k < len(ts) and ts[k][0] == '}' and braces and braces[-1]:
            continue
        # Last pipeline of a case arm whose case status is explicitly consumed.
        if end == ';;' and cases:
            depth = 1
            k = cases[-1] + 1
            while k < len(ts) and depth:
                if ts[k][0] == 'case':
                    depth += 1
                if ts[k][0] == 'esac':
                    depth -= 1
                k += 1
            if k < len(ts) and ts[k][0] in ('&&', '||'):
                continue
        bad.append(source.count('\n', 0, start) + 1)
    return bad


if __name__ == '__main__':
    rejected = False
    for name in sys.argv[1:]:
        for line in violations(Path(name).read_text()):
            print(f'{name}:{line}: unchecked negated command skips errexit')
            rejected = True
    sys.exit(1 if rejected else 0)
