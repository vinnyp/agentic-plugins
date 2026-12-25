#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
python3 - "$SELF_DIR/dispatch-worker" <<'PY'
import os, pathlib, pwd, re, shutil, signal, subprocess, sys, tempfile, time
source = pathlib.Path(sys.argv[1]).read_text()
check = source.split("<<'IDENTITY'", 1)[1].split('\nIDENTITY', 1)[0].split('\n', 1)[1]
def patched(old, new, count=-1, program=None):
    original = check if program is None else program
    changed = original.replace(old, new, count)
    if changed == original: print('FAIL replace-applied assert failed: '+old, flush=True)
    assert changed != original, 'replace-applied assert failed: '+old
    return changed

with tempfile.TemporaryDirectory(prefix='worker-identity-', dir=os.environ.get('TMPDIR') or '/tmp') as tmp:
    base = pathlib.Path(tmp).resolve()
    live = base/'My Repos'/'repo2'; live.mkdir(parents=True)
    (live/'src').mkdir()
    (live/'src'/'a.go').write_text('fixture')
    state = live/'tmp'/'state'; state.mkdir(parents=True)
    clone = state/'clone'; clone.mkdir()
    alias = base/'alias'; alias.symlink_to(live)
    (base/'repo').symlink_to(live)
    (live/'dangling').symlink_to(base/'absent')
    (base/'outside-link').symlink_to(live/'missing')
    (live/'extlink').symlink_to(base)
    (live/'private-link').symlink_to(clone)
    (live/'sub').mkdir()
    (live/'sub'/'y').write_text('fixture')
    (base/'sublink').symlink_to(live/'sub')
    brief = base/'brief'
    env = dict(os.environ, HOME=str(base), USER=base.name, LOGNAME=base.name, TMPDIR=str(base), PWD=str(clone), OLDPWD=str(live))
    failures = []
    def row(name, text, want, overrides=None, shown=None, program=None, paths=None, limit=5, brace=False, cap=False, glob_error=False):
        brief.write_bytes(text if isinstance(text, bytes) else text.encode())
        started = time.monotonic()
        try:
            p = subprocess.run(['perl', '-', str(brief), *map(str, paths or (live, clone, state))], input=(program or check).encode(), cwd=clone, env={k:v for k,v in dict(env, **(overrides or {})).items() if v is not None}, capture_output=True, timeout=limit)
            elapsed = time.monotonic()-started
            if elapsed >= limit: failures.append(f'{name}: exceeded {limit}s')
            expected_error = b'dispatch-worker: final brief identity check failed\n' if want == 3 else b'dispatch-worker: codex brief names the live checkout: '
            if glob_error: expected_error = b'dispatch-worker: glob too large to check: '
            if cap: expected_error = b'dispatch-worker: brace expansion too large to check: '
            if brace: expected_error = b'dispatch-worker: brace glob with wildcards is not checked: '
            if p.returncode != want or ((bool(p.stderr) if want == 0 else not p.stderr.startswith(expected_error) or p.stderr.count(b'\n') != 1)):
                failures.append(f'{name}: rc={p.returncode} want={want} stderr={p.stderr!r}')
            if shown is not None and p.stderr != expected_error+shown[:200]+b'\n':
                failures.append(f'{name}: diagnostic byte slice differs: {p.stderr!r}')
            if name.startswith('large'): print(f'{name}: {elapsed:.3f}s', flush=True)
        except subprocess.TimeoutExpired:
            failures.append(f'{name}: exceeded {limit}s')
    # R4 fixtures keep punctuation that is itself part of a live name.
    repos = base/'repos'; repos.mkdir()
    b2 = base/'b2'; b2.mkdir()
    for name in ('repo_', 'q"k_', 'copy (2)', 'ln.'):
        (repos/name).symlink_to(live)
    proj = b2/'proj_'; proj.mkdir()
    copy2 = b2/'copy (2)'; copy2.mkdir()
    for name, text, target in (
        ('link underscore dot quote', 'Edit '+str(repos/'repo_')+'." now', live),
        ('live underscore dot quote', 'Edit '+str(proj)+'." now', proj),
        ('embedded quote underscore', 'see '+str(repos/'q"k_')+".'", live),
        ('leading underscore spaced live', 'Open "_'+str(copy2)+'_".', copy2),
        ('quoted spaced link', 'see "'+str(repos/'copy (2)')+"_'", live),
        ('midword spaced link', 'x'+str(repos/'copy (2)')+"_'", live),
        ('link dot quote', '('+str(repos/'ln.')+"_'", live),
        ('glob live underscore', str(base)+'/b*/proj__.', proj),
        ('before quote glob', 'Edit "'+str(repos/'repo_')+'.?".', live),
        ('before quote glob child', 'Edit "'+str(repos/'repo_')+'.?/missing".', live),
    ):
        row('R4 '+name, text, 2, paths=(target, clone, state))
    underscore = base/'My Names'/'name_'; underscore.mkdir(parents=True)
    row('R4 glob name underscore', str(base)+'/My*/name__.', 2, paths=(underscore, clone, state))
    for name, text in (
        ('double split', 'see "'+str(base)+'/My" Repos/repo2'),
        ('double split dot', 'see "'+str(base)+'/My" Repos/repo2.'),
        ('contraction split', "It's '"+str(base)+"/My' Repos/repo2"),
        ('backtick split', "Use `'` and '"+str(base)+"/My' Repos/repo2"),
        ('sibling then split', "It's '"+str(live)+"-copy', not '"+str(base)+"/My' Repos/repo2"),
    ):
        row('R4 '+name, text, 2)
    sibling = live.parent/'repo2-copy'; sibling.mkdir()
    row('R4 quoted sibling punctuation', 'Read "'+str(sibling)+'", then stop.', 0)
    row('R4 quoted sibling single punctuation', "Read '"+str(sibling)+"', then stop.", 0)
    contraction_copy = live.parent/'repo2 copy-r4'; contraction_copy.mkdir()
    row('R4 spaced sibling punctuation', 'Read "'+str(contraction_copy)+'", then stop.', 0)
    row('R4 spaced sibling single punctuation', "Read '"+str(contraction_copy)+"', then stop.", 0)
    for name, text in (
        ('escape reset alias', 'see '+str(base)+r'/a\lia* now'),
        ('escape reset spaces', 'see '+str(base)+r'/My Repos/re?o\2 now'),
        ('contraction left', "'abc' "+str(contraction_copy)+"', then stop."),
        ('contraction spaced', "x 'a b' "+str(contraction_copy)+"', then stop."),
        ('contraction right', '"a"b '+str(contraction_copy)+'", then stop.'),
        ('contraction backtick', 'Use `x`\nsay `"` '+str(contraction_copy)+'", then stop.'),
        ('caller unquote mapping', 'see '+str(base)+'/My" "Repos/repo2,x/missing'),
        ('pre stop mapped', 'see '+str(base)+'/"My "Rep*/"repo2"/missing'),
    ):
        row('R4 '+name, text, 2)
    for lead, tail in (('i.e.', ''), ('**', ' now')):
        targeted = '/'+ '/'.join('*'+c[1:] if len(c)>1 else '*' for c in live.parts[1:])
        row('R4 glob led '+lead, lead+targeted+tail, 2)
    # Darwin's physical temp root has a logical alias after its first component.
    # Exercise the exact glob-led relative spelling as well as the absolute one.
    if pathlib.Path('/', *live.parts[2:]).resolve() == live:
        targeted = '/'.join('*'+c[1:] if len(c)>1 else '*' for c in live.parts[1:])
        row('R4 glob led relative i.e.', 'i.e.'+targeted, 2)
        row('R4 glob led relative **', '**'+targeted+' now', 2)
    race = base/'vanish-sentinel'; race.mkdir()
    race_link = base/'vanish-link-sentinel'; race_link.symlink_to(base/'missing')
    for name, target, resolved, current, want in (
        ('absent after abs path', race, True, False, 0),
        ('present after abs path', race, True, True, 3),
        ('absent after readlink', race_link, False, False, 0),
    ):
        program = patched('my $resolved = abs_path($ancestor);',
            'my $resolved = index($ancestor, "vanish-") >= 0 ? undef : abs_path($ancestor);')
        program = patched('my @current = lstat($ancestor);',
            'my @current = index($ancestor, "vanish-") >= 0 ? '+
            ('(1)' if current else 'do { $! = ENOENT; () }')+' : lstat($ancestor);', program=program)
        if not resolved:
            program = patched('my $target = readlink($ancestor);',
                'my $target = index($ancestor, "vanish-") >= 0 ? do { $! = ENOENT; undef } : readlink($ancestor);', program=program)
        row('R4 vanished '+name, 'Review '+str(target)+'/x', want, program=program)
    row('large R4 trailing cuts', str(base/'absent-live-prefix')+'.'*5000, 0, limit=5)
    root_expansion_check = patched('my ($prefix) = @_;',
        r'my ($prefix) = @_; failed() if $prefix =~ m{^/[*?\[\]{}]};', 1)
    # Exercise prose before adding the clone-relative live-link fixture.
    for text in ('Review */*/*/* in the vault', 'Review **/*/*/* in the vault'):
        row('R2 Markdown root '+text, text, 0)
        row('R2d no root expansion '+text, text, 0, program=root_expansion_check)
    for text in ('Review e.g./*/*.go now', '**/*/* text'):
        row('R2d all-glob prose '+text, text, 0)
    (clone/'live').symlink_to(live)
    root_component = pathlib.Path('/')/base.parts[1]
    root_state = base/'root-state'; root_state.mkdir()
    root_clone = root_state/'clone'; root_clone.mkdir()
    assert re.fullmatch(r'[A-Za-z0-9._/-]+', str(root_clone))
    root_paths = (root_component, root_clone, root_state)
    for suffix in ('?', '?./child'):
        row('R2 root glob punctuation '+suffix, str(root_component)+suffix, 2, paths=root_paths)
    head = str(root_component)
    stem = head[:-3] if len(head) > 5 else head[:-1]
    quoted_glob = (head[:3]+'*'+head[-4:-3]+'"'+head[-3:]+'"/child'
                   if len(head) > 5 else head[:-1]+'*"'+head[-1:]+'"/child')
    for pattern in ('/*/*/*', '/*/*.go', '/*/*/* in the vault', '/*'):
        for lead in ('i.e.', '**'):
            row('R3 non-specific '+lead+pattern, 'Review '+lead+pattern, 0,
                paths=root_paths, program=root_expansion_check)
    root_briefs = ('see '+stem+'*.', 'see '+stem+'*_',
                   'see '+head[:-1]+'?.', '"'+head+'*x"',
                   'see '+quoted_glob,
                   'see '+head[:-1]+'?/child', 'see /* now')
    for text in root_briefs:
        row('R3 root-level '+text, text, 2, paths=root_paths)
    row('R3 duplicate tolerance', 'e.g./* now\nsee /* now', 2, paths=root_paths)
    row('R3 root-level clone control', 'see ./child', 0, paths=root_paths)
    row('R3 alias missing deeper raw punctuation', 'see '+str(alias)+'./missing/deeper"x"', 2)
    row('R3 alias missing deeper', 'see '+str(alias)+'/missing/deeper', 2)
    for index, root in enumerate((alias, live, pathlib.Path(str(live).replace("/private/var/", "/var/")))):
        for suffix in ('.', '_', ',', '—dirty', "'s .env", ':42', '(live)', ','+str(base), '|x', '#readme', '@HEAD', '=x', '+x', '\\x', '"x', '…'):
            row(f'W2 root {index} '+suffix, 'see:'+str(root)+suffix, 2)
    for index, text in enumerate((str(live)+'/.env', '"'+str(live)+'/.env"')):
        row(f'W2 spaces {index}', text, 2)
    if pathlib.Path(str(live).upper()).exists(): row('W2 case', str(live).upper()+'/.env', 2)
    for index, text in enumerate((str(alias)+'/dangling', str(base/'outside-link'), str(alias)+'/extlink/x', str(live/'private-link'))):
        row(f'W3 symlink {index}', text, 2)
    for index, text in enumerate(('Also read ../../../.env', 'see:live/.env', 'read:./live/.env')):
        row(f'W4 relative {index}', text, 2)
    row('W3 subdir link', str(base/'sublink'/'y'), 2)
    unreadable = base/'unreadable-link-sentinel'; unreadable.symlink_to(live)
    unreadable_brief = 'Review '+str(unreadable/'x')+' now'
    # Avoid early resolution and chain-follow hits so readlink policy is isolated.
    for errno, follow, want in (('EACCES', True, 3), ('EACCES', False, 0), ('ENOENT', False, 3),
                                ('EPERM', False, 0), ('EIO', False, 3)):
        denied_check = patched('my $resolved = abs_path($ancestor);',
            'my $resolved = index($ancestor, "unreadable-link-sentinel") >= 0 ? undef : abs_path($ancestor);', 1)
        stat_before = 'my ($path, $follow, $required) = @_;'
        denied_check = patched(stat_before, stat_before+
            '\n    return [] if $follow && index($path, "unreadable-link-sentinel") >= 0;', 1, program=denied_check)
        before = 'my $target = readlink($ancestor);'
        after = ('my $target = index($ancestor, "unreadable-link-sentinel") >= 0 '
                 '? do { $! = Errno::'+('EACCES' if errno == 'ENOENT' else errno)+'(); undef } : readlink($ancestor);')
        denied_check = patched(before, after, 1, program=denied_check)
        before = 'my @followed = stat($ancestor);'
        after = ('my @followed = index($ancestor, "unreadable-link-sentinel") >= 0 ? '
                 + ('(1)' if follow else 'do { $! = Errno::'+errno+'(); () }')
                 + ' : stat($ancestor);')
        denied_check = patched(before, after, 1, program=denied_check)
        row('R3 unreadable symlink '+errno+' follow='+str(follow), unreadable_brief, want, program=denied_check)
    row('W2a readable symlink twin', unreadable_brief, 2)
    if sys.platform == 'darwin':
        mode_link = base/'mode-link'; mode_link.symlink_to(live/'sub')
        try:
            subprocess.run(['chmod', '-h', '000', str(mode_link)], check=True)
            row('R3 chmod unreadable symlink', 'Review '+str(mode_link)+'/x', 3)
        finally:
            subprocess.run(['chmod', '-h', '700', str(mode_link)], check=True)
        dangling_mode = base/'mode-dangling'; dangling_mode.symlink_to(live/'missing')
        try:
            subprocess.run(['chmod', '-h', '000', str(dangling_mode)], check=True)
            row('R4 chmod denied dangling', 'Review '+str(dangling_mode)+'/x', 3)
        finally:
            subprocess.run(['chmod', '-h', '700', str(dangling_mode)], check=True)
        row('R3 chmod readable twin', 'Review '+str(mode_link)+'/x', 2)
    else:
        print('SKIP chmod -h symlink modes: Darwin only', flush=True)
    outside_denied = base/'denied'
    inside_denied = live/'denied'
    outside_denied.mkdir(); inside_denied.mkdir()
    try:
        outside_denied.chmod(0); inside_denied.chmod(0)
        if os.getuid() == 0:
            print('SKIP denied candidate permissions: running as uid 0', flush=True)
        else:
            row('denied outside root', str(outside_denied/'x'/'y'), 0)
            row('denied inside root', str(inside_denied/'x'), 2)
            for index, name in enumerate(('live root', 'clone workdir', 'state directory')):
                paths = [live, clone, state]
                paths[index] = outside_denied/'x'
                row('required denied '+name, 'Review src/x', 3, paths=paths)
    finally:
        outside_denied.chmod(0o700); inside_denied.chmod(0o700)
    (base/'loop-a').symlink_to('loop-b')
    (base/'loop-b').symlink_to('loop-a')
    row('symlink loop outside root', str(base/'loop-a'/'x'), 0)
    row('W4 clone', './src/x', 0)
    for index, text in enumerate(('"$HOME"/alias/.env', "'$HOME'/alias/.env", '${HOME%/}/alias/.env', '${HOME:-/unused}/alias/.env', str(base.parent)+'/$USER/alias/.env', '$(echo ~)/alias/.env', '$OLDPWD/.env')):
        row(f'W5 shell {index}', text, 2)
    # Read-only named-home coverage: no fixture is written into the passwd home.
    user = pwd.getpwuid(os.getuid())
    row('W5 named home', '~'+user.pw_name+'/.identity-missing', 2,
        paths=(pathlib.Path(user.pw_dir), clone, state))
    row('R8 preamble', '(`ps e`, `ps -E`, `/proc/*/environ`)', 0)
    row('R8 substitution', '`$(echo ~)/x`', 2)
    row('R8 glob error', '/'+('x'*300)+'?', 0)
    ordinary_dir = base/'glob-ordinary'; ordinary_dir.mkdir()
    (ordinary_dir/'ordinary').write_text('fixture')
    row('R8 glob error flag nonempty', str(ordinary_dir)+'/*', 3, program=patched('File::Glob::GLOB_ERROR()', '1'), glob_error=True)
    row('R8 glob error flag empty', str(base)+'/absent*/.env', 0, program=patched('File::Glob::GLOB_ERROR()', '1'))
    glob_dir = base/'glob-error'; glob_dir.mkdir()
    # GLOB_LIMIT returns partial matches once their bytes exceed ARG_MAX.
    # Unreadable directories alone are ignored without GLOB_ERR on some systems.
    count = max(2048, os.sysconf('SC_ARG_MAX') // (len(str(glob_dir)) + 181) + 1024)
    for index in range(count):
        (glob_dir/(str(index).zfill(8)+'x'*172)).symlink_to(live)
    pattern = str(glob_dir)+'/*'
    probe = subprocess.run(['perl', '-MFile::Glob=:bsd_glob', '-e',
        'my @x=bsd_glob($ARGV[0], GLOB_BRACE|GLOB_QUOTE|GLOB_NOSORT|GLOB_LIMIT); exit !(File::Glob::GLOB_ERROR() && @x)', pattern], capture_output=True, timeout=5)
    if probe.returncode: failures.append('partial glob fixture did not produce an error and live hit')
    row('R8 glob partial error', pattern, 2)
    row('R3 prewalk partial live', 'Review '+pattern+'/x', 2)
    row('R3 tolerant prewalk partial live', 'Review e.g.'+pattern+'/x now', 2)
    row('R3 duplicate walk', 'e.g.'+pattern+'\nsee '+pattern, 2)
    row('R3 duplicate prewalk', 'Review e.g.'+pattern+'/x now\nReview '+pattern+'/y now', 2)
    late_dir = base/'glob-late'; late_dir.mkdir()
    for index in range(count):
        (late_dir/(str(index).zfill(8)+'x'*172)).touch()
    # Only non-live entries: refusal must come from the partial-expansion error,
    # independent of directory order.
    late_pattern = str(late_dir)+'/*'
    probe = subprocess.run(['perl', '-MFile::Glob=:bsd_glob', '-e',
        'my @x=bsd_glob($ARGV[0], GLOB_BRACE|GLOB_QUOTE|GLOB_NOSORT|GLOB_LIMIT); exit !(File::Glob::GLOB_ERROR() && @x)', late_pattern], capture_output=True, timeout=5)
    if probe.returncode: failures.append('truncated glob fixture did not set the error with matches')
    row('R8 glob truncated non-live', late_pattern, 3, glob_error=True)
    row('R3 prewalk partial outside', 'Review '+late_pattern+'/x', 3, glob_error=True)
    row('R3 tolerant prewalk partial outside', 'Review e.g.'+late_pattern+'/x', 3, glob_error=True)
    row('R4 tolerant real judge overflow', 'e.g.'+late_pattern, 3, glob_error=True)
    # Every partial match carries the sentinel, independent of readdir order.
    # Keep the directory itself ordinary so judging literal prefixes still works.
    sentinel = 'partial-judge-sentinel'
    for entry in late_dir.iterdir():
        entry.rename(entry.with_name(entry.name+sentinel))
    partial_judge = patched('sub judge {\n    my ($path) = @_;\n',
        'sub judge {\n    my ($path) = @_;\n    failed() if index($path, "'+sentinel+'") >= 0;\n', 1)
    overflow_clone = base/'overflow-clone'; overflow_clone.mkdir()
    for name, prefix in (('midword', 'e.g.'), ('Markdown', '**')):
        row('W2a tolerant overflow '+name, prefix+late_pattern, 3, program=partial_judge,
            paths=(live, overflow_clone, state))
    row('W2a strict overflow sentinel', 'Review '+late_pattern, 3, program=partial_judge)
    mixed_memo = patched('brace_glob($_) for split',
        'shell_path($original, $original, 0, 1); shell_path($original, $original, 0, 0); exit 0;\nbrace_glob($_) for split', 1)
    row('R2 tolerant then strict memo', late_pattern, 3, program=mixed_memo, glob_error=True)
    row('brace truncation', '{'+str(late_dir)+'/0*,/nonexistent}', 3, brace=True)
    row('brace encoded delimiters', '%7B'+str(late_dir)+'/0*,/nonexistent%7D', 3, brace=True,
        shown=('{'+str(late_dir)+'/0*,/nonexistent}').encode())
    row('brace encoded comma', '{'+str(late_dir)+'/0*%2C/nonexistent}', 3, brace=True)
    row('brace encoded lowercase', '%7b'+str(late_dir)+'/0*%2c/nonexistent%7d', 3, brace=True)
    row('brace clone relative', 'bin/*.{sh,go}', 3, brace=True)
    for name, suffix in [
        ('alternative spaced', '/{0*, x}'), ('touching suffix', '/{0, x}*'),
        ('touching prefix', '/0*{x, y}'), ('touching trailing space', '/0*{x,y }'),
        ('double quote', '/{*,"a b"}'), ('single quote', "/{*,'a b'}"),
        ('escaped space', '/{*,a\\ b}'), ('quoted suffix', '/{"a b",0}*'),
        ('vertical tab', '/0*{x,\v y}'), ('vertical tab touching', '/0*\v{x, y}'),
    ]:
        candidate = str(late_dir)+suffix
        shown = candidate.encode().replace(b'\v', b'?')
        row('brace '+name, 'Review '+candidate+' now' if name == 'quoted suffix' else candidate, 3, brace=True,
            shown=shown)
        if ' ' in suffix:
            vertical = (str(late_dir)+suffix.replace(' ', '\v')).encode()
            row('brace vertical '+name, vertical, 3, brace=True, shown=vertical.replace(b'\v', b'?'))
            carriage = (str(late_dir)+suffix.replace(' ', '\r')).encode()
            row('brace carriage '+name, carriage, 3, brace=True, shown=carriage.replace(b'\r', b' ').replace(b'\v', b'?'))
    for name, suffix in [
        ('escaped prefix space', '/0*\\ {x,y}'),
        ('double prefix space', '/0*" "{x,y}'),
        ('quoted prefix space', '/"0* "{x,y}'),
        ('single prefix space', "/'0* '{x,y}"),
        ('escaped suffix space', '/{x,y}\\ 0*'),
        ('double suffix space', '/{x,y}" "0*'),
        ('quoted suffix space', '/{x,y}" 0*"'),
        ('single suffix space', "/{x,y}' 0*'"),
        ('CR touching', '/0*\r{x, y}'),
    ]:
        candidate = str(late_dir)+suffix
        row('brace '+name, candidate, 3, brace=True, shown=candidate.encode().replace(b'\r', b' '))
    row('brace beyond candidate', '{x/'+ 'a'*1100+','+str(late_dir)+'/0*}', 3, brace=True)
    row('brace bare prefix', '0*{x, y}', 3, brace=True, shown=b'0*{x, y}')
    row('brace prose prefix', 'Review 0*{x,y}/sub now', 3, brace=True, shown=b'0*{x,y}/sub')
    row('brace regex', '[0-9]{1,3}', 3, brace=True)
    row('brace apostrophe', "Don't change {a,b} here", 0)
    for label, separator in (('space', ' '), ('tab', '\t')):
        row('W1 final glob '+label, str(base)+'/ali*'+separator+'now', 2)
    for spelling in ('li*e', 'liv?', '[l]ive', '*ive', '?ive'):
        row('W1 relative glob '+spelling, spelling+'/.env', 2)
    spaced = base/'space dir'; spaced.mkdir()
    (spaced/'alias').symlink_to(live)
    row('W1 final glob spaced directory', str(spaced)+'/ali* now', 2)
    protected = base/'space name'; protected.mkdir()
    (protected/'alias').symlink_to(live)
    for spelling in ('"space name"', "'space name'", 'space\\ name', '"space dir"', "'space dir'", 'space\\ dir'):
        row('W1 final glob protected '+spelling, str(base)+'/'+spelling+'/ali* now', 2)
    for text in ('Review "'+str(base)+'/ali*" now', "Review '"+str(base)+"/ali*' now", 'Review "'+str(base)+'/ali*".', '"'+str(base)+'"/ali* now', '"'+str(spaced)+'"/ali* now'):
        row('W1 quoted before '+text, text, 2)
    copy = live.parent/(live.name+' copy'); copy.mkdir(); (copy/'a.md').touch()
    for text in ('Read "'+str(copy)+'/a.md" please', 'Read '+str(copy)+"/a.md, it is the user's copy", str(copy.parent)+'/"'+copy.name+'"/*.md'):
        row('W1 literal copy '+text, text, 0)
    # Run before alias x exists: otherwise ali*x has a nonempty expansion and
    # masks the early-return regression at the raw quote cut.
    for suffix in ('/ali*"x"/y', '/ali*\\n/y', "/My*/repo2's/notes"):
        row('W2a prewalk '+suffix, str(base)+suffix, 2)
    (base/'alias x'/'foo').mkdir(parents=True)
    for quote in ('"', "'"):
        row('W1 literal alias '+quote, str(base)+'/'+quote+'alias x'+quote+'/foo', 0)
    for suffix in ('.', ', now', ') now', ': now'):
        row('W1 punctuation '+suffix, ('(' if suffix.startswith(')') else '')+str(base)+'/ali*'+suffix, 2)
    apostrophe = base/"it's"; apostrophe.mkdir(); (apostrophe/'alias').symlink_to(live)
    for spelling in ("it\\'s", '"it\'s"'):
        row('W1 apostrophe '+spelling, str(base)+'/'+spelling+'/ali* now', 2)
    for text in ('Specs live in projects/*/*/* in the vault', 'see src/*/*.go and docs/*/*'):
        row('W2a midword '+text, text, 0)
        if text == 'Specs live in projects/*/*/* in the vault':
            row('R2d no root expansion '+text, text, 0, program=root_expansion_check)
    for text in ('cd "'+str(live)+'"/src', '--root='+str(base)+'/ali*', '('+str(base)+'/ali*)', 'x:'+str(base)+'/ali*'):
        row('W2a absolute '+text, text, 2)
    double = base/'a"b'; double.mkdir(); (double/'alias').symlink_to(live)
    for directory in (apostrophe, double):
        row('W2a raw quote '+directory.name, str(directory)+'/ali* now', 2)
    for text in ('Read "'+str(copy)+'", then stop.', '"'+str(copy)+'".', '("'+str(copy)+'")', '"'+str(copy)+'":', "'"+str(copy)+"'."):
        row('W2a quoted sibling '+text, text, 0)
        row('R2 quoted live twin '+text, text.replace(str(copy), str(live)), 2)
    for text in ('Read "'+str(live)+'", then stop.', '("'+str(live)+'")', "'"+str(alias)+"'."):
        row('W2a quoted live '+text, text, 2)
    for index, text in enumerate(('"a" '+str(live)+'_" b',
            "It's Bob's "+str(live)+"_' ok", '"a" '+str(live)+'_." b',
            "It's Bob's "+str(alias)+"_.' ok")):
        row('R3 even-parity underscore '+str(index), text, 2)
    for index, text in enumerate(('He said "hi\nRead '+str(copy)+'", then stop.',
            'He said "hi\r\nRead '+str(copy)+'", then stop.',
            "It's at "+str(copy)+"', then stop.",
            'Use `"x` then '+str(copy)+'", then stop.')):
        row('R3 quote parity '+str(index), text, 2)
    row('R3 raw stop', 'Review '+str(double)+'/alias./x', 2)
    for wildcard in ('?', '**'):
        targeted = '/'.join(component[:1]+wildcard+component[2:] if len(component)>1 else '['+component+']'
                            for component in live.parts[1:])
        row('R3 targeted all-glob '+wildcard, 'i.e./'+targeted, 2)
    row('W2a ambiguous copy', str(copy)+'. It is fine', 2)
    for suffix in ('/My*/repo2.*', '/My*/repo2.**', '/My*/repo2_*', '/My*/repo2?'):
        row('W2a trailing run '+suffix, str(base)+suffix, 2)
    for markup in ('_', '*', '**'):
        row('W2a markup '+markup, markup+'Never edit '+str(base)+'/ali*.'+markup, 2)
    backslash = base/'x\\y'; backslash.mkdir(); (backslash/'alias').symlink_to(live)
    for directory in (apostrophe, double, backslash):
        for suffix in (' now', ', next', '. Then'):
            row('R2 raw prefix '+directory.name+suffix, 'Review '+str(directory)+'/alias'+suffix, 2)
    for text in ('Read '+str(copy)+'", then stop.', "'"+str(copy)+'", then stop.', 'Read '+str(copy)+'"), see x'):
        row('R2 unbalanced quote '+text, text, 2)
    row('R2 balanced then unbalanced duplicate',
        'Read "'+str(copy)+'", then stop.\nRead '+str(copy)+'", then stop.', 2)
    for lead, tail in (('*', '**'), ('**', '***')):
        row('R2 Markdown lead '+lead, 'Review '+lead+str(base)+'/ali'+tail+' now', 2)
        # Both the inner absolute candidate and clone-relative wildcard can
        # find this hit. Gate those out to pin leading Markdown independently.
        markdown_check = patched('my ($path, $shown, $raw, $tolerant) = @_;',
            'my ($path, $shown, $raw, $tolerant) = @_; return 0 unless $shown =~ /^\\*/ && index($path, '+repr(str(base)+'/ali')+') == 0;')
        row('R2 Markdown branch '+lead, 'Review '+lead+str(base)+'/ali'+tail+' now', 2, program=markdown_check)
    glued = ('-C'+str(base)+'/ali*/src', 'git -C'+str(base)+'/ali*',
        '-I'+str(base)+'/My*/repo2/src', '${UNSET}'+str(base)+'/ali*',
        '...'+str(base)+'/ali*', 'e.g.'+str(base)+'/My*/repo2',
        'i.e.'+str(base)+'/alias/s*', 'x'+str(base)+'/My*/repo2',
        '[x]'+str(base)+'/ali*', '1.'+str(base)+'/ali*',
        'cp x.txt'+str(base)+'/ali*', 'build-'+str(base)+'/ali*',
        'path_'+str(base)+'/ali*', 'a]'+str(base)+'/My*/repo2',
        '{{a}}'+str(base)+'/ali*', '**bold**'+str(base)+'/ali*',
        'src/*'+str(base)+'/ali*', '-C'+str(base)+'/My Repos/rep*/src',
        'x'+str(base)+'/alias/sr?/a.go',
        'e.g./*/'+'/'.join(base.parts[2:])+'/alias')
    for text in glued:
        row('R2 glued '+text, 'Review '+text+' now', 2)
    row('W2a literal backslash judge', str(backslash)+'/alias/m*', 2)
    # A sentinel makes an inappropriate literal call produce a live verdict.
    gated = str(copy)+'*'
    literal_sentinel = patched('sub judge {',
        'sub judge { return 1 if $_[0] eq '+repr(gated)+';')
    row('W2a glob literal judge gated', gated, 0, program=literal_sentinel)
    encoded = str(late_dir).replace('/', '%2F')+'/*/child'
    row('W2a prewalk excerpt', encoded, 3, glob_error=True, shown=encoded.encode())
    open_brace = ('{'+', '.join(f'a{i}longsegment/b*' for i in range(1000)))[:16384]
    assert len(open_brace) == 16384
    row('large open brace', open_brace, 0, limit=4)
    # Pin repeated prefix queries directly, independently of glob-cache pruning.
    # The memo is defensive: no real brief found slow without it; this row pins its existence.
    memo_check = patched('brace_glob($_) for split',
        'brace_limit($original, $original) for 1 .. 50000; exit 0;\nbrace_glob($_) for split', 1)
    row('large open brace memo', open_brace, 0, program=memo_check, limit=4)
    for control in (b'\x01', b'\x07', b'\x08', b'\x0b', b'\x0c', b'\x1f', b'\x7f', b'\xc2\x9b', b'\t', b'\0'):
        text = str(alias).encode()+b'/'+control+b'note'
        row('W1 mask '+repr(control), text, 2, shown=text.replace(control, b' ' if control == b'\t' else b'?'))
    (spaced/'ali\"as').symlink_to(live)
    row('W1 closing double quote', str(base)+"/\"space dir\"/'ali\"as'/.env", 2)
    text = str(alias).encode()+b'/\xc3\x9bnote'
    row('W1 UTF8 continuation', text, 2, shown=text)
    # Refusal catches the old-lookbehind mutant here, rather than timing:
    # ???? matches the fixture's four-letter clone/live link.
    row('large R3 root comma tail', '/A*'+', '*450+'/x', 0, limit=4)
    row('large R3 distinct root comma tails',
        '\n'.join('/A'+str(i)+'*'+', '*450+'/x' for i in range(10)), 0, limit=4)
    row('large W1 glob run', '?'*4000+'/file', 0, limit=4)
    row('large W1 prose', ('Does a/b work? Or the c/d case? See e/f and g/h. '*92), 0, limit=4)
    row('large W1 question', '?/? '*256, 0, limit=4)
    row('large W1 table', '| '+' | '.join(f'src{j}/*' for j in range(150))+' |', 0, limit=4)
    for name, text in (
        ('middle', 'Read '+str(base)+'/My*/repo2 now'),
        ('middle space', 'Read '+str(base)+'/My Rep*/repo2 for context'),
        ('middle tab', str(base)+'/My*/repo2\tnow'),
        ('middle alias', 'See '+str(base)+'/space d*/alias now'),
        ('bracket literal link', 'See [live/.env](x) now'),
        ('bracket literal', 'See [live/.env] now'),
        ('bracket glob', 'See [liv*/.env](x)'),
    ): row('R3 '+name, text, 2)
    for name, text in (
        ('wrapped live', 'See ('+str(live)+')/src/*.go now'),
        ('comma live', 'See '+str(live)+',/src/*.go now'),
        ('closing live', 'See '+str(live)+')/x*'),
        ('closing alias', 'See '+str(alias)+')/src/*.go'),
        ('comma alias', 'See '+str(alias)+',src/*.go'),
    ): row('R3b glued glob '+name, text, 2)
    for index, text in enumerate((
        f'Read "{live}" please', f"Read '{live}' please", f'Read "{alias}" please',
        f'"{live}"\tplease', f'cd "{live}" && make', f"git -C '{alias}' status",
        f'Is it "{live}" or not', f'Is it ({live})?',
        f'Should I read the live checkout ({live})?', f'Is it the symlink ({alias})?',
        f'*Never edit {live}.*', f'**Never edit {live}.**',
        f'**Live checkout ({live})** is off limits.', f'*Do not edit {live}!*',
        f'Repo {alias}:* only', f'See {live},{{a,b}}', f'Avoid {live}_*',
    )):
        row(f'R4 literal {index}', text, 2)
    row('R4 escaped offset', str(base)+'/zz*\\) now', 0)
    notes = base/'notes [v2] x'; notes.mkdir(); (notes/'alias').symlink_to(live)
    row('R4 literal spaced glob directory', str(notes/'alias'/'missing'), 2)
    row('R3b glued glob missing', 'See '+str(base/'nope')+')/src/*.go', 0)
    row('R3 markdown safe', '[src/a.md](src/a.md)', 0)
    for suffix in ('_', '] now', '](x)', '|', '} now', '—now', '…', '” now', '\u00a0now', '#readme', ':42', ',now'):
        row('R3 suffix '+repr(suffix), str(base)+'/ali*'+suffix, 2)
    row('R3 bracket wrapper', '['+str(base)+'/ali*](x)', 2)
    row('R3 quote wrapper', '“'+str(base)+'/ali*” now', 2)
    row('R3 underscore wrapper', '_'+str(base)+'/ali*_', 2)
    for text in ('Read "'+str(copy)+'" please', '"'+str(copy)+'"/a.md', "'"+str(copy)+"'/a.md", str(copy).replace(' ', '\\ ' )+'/a.md'):
        row('R3 quoted sibling '+text, text, 0)
        row('R4 quoted live twin '+text, text.replace(str(copy), str(live)).replace(str(copy).replace(' ', '\\ '), str(live).replace(' ', '\\ ')), 2)
    for directory, spelling in [('x"y', '"x\\"y"'), ('single\\"x', "'single\\\"x'"), ('double\\x', '"double\\x"')]:
        target = base/directory; target.mkdir(); (target/'alias').symlink_to(live)
        row('R3 unquote '+directory, str(base)+'/'+spelling+'/ali* now', 2)
    for name in ('literal[live]', 'literal{one,two}'):
        (base/name).symlink_to(live)
        row('R3 literal glob link '+name, str(base/name)+'/missing', 2)
    literal = base/'outside[dirs]'; literal.mkdir(); (literal/'alias').symlink_to(live)
    row('R3 literal glob directory', str(literal/'alias'/'missing'), 2)
    row('R3 literal glob safe', str(literal/'ordinary'), 0)
    c1 = b'bin/\xc2\x9b/*.{sh,go}'
    row('R3 brace C1', c1, 3, brace=True, shown=c1.replace(b'\xc2\x9b', b'?'))
    encoded = str(ordinary_dir).replace('/', '%2f')+'/*'
    row('R3 original glob diagnostic', encoded, 3, program=patched('File::Glob::GLOB_ERROR()', '1'), glob_error=True, shown=encoded.encode())
    # Alone: 0.13–0.32s, below 10% of the 4s timeout. Distinct suffixes
    # prevent candidate deduplication from hiding repeated prefix work.
    for name, text in (
        ('unique questions', ' '.join(f'?/?{i}' for i in range(300))),
        ('unique packages', ', '.join(f'pkg/m{i}/*.go' for i in range(200))),
        ('unique sources', ' '.join(f'src{i}/*' for i in range(300))),
        ('unique tails', ' '.join(f'x/{i}?' for i in range(600))),
    ): row('large R3 '+name, text, 0, limit=4)
    # Distinct prose fragments exercise quote offsets without glob expansion.
    # Baseline must stay below 10% of the bound; per-byte unquoting exceeds it.
    prose = ' '.join(f'chapter{i}/ '+ ' '.join(f'"{i*j}" isn\'t' for j in range(30)) for i in range(120))
    assert len(prose.encode()) >= 12000
    row('large R4 quote offsets', prose, 0, limit=5)
    # Empty quote pairs share one unquoted prefix: baseline <0.2s; reverting
    # the linear scan must exceed 6s (three times this row's bound).
    row('large R3 quoted boundaries', '\n'.join('/missing'+str(i)+'*'+('""'*450) for i in range(120)), 0, limit=2)
    # The shared empty glob precedes many slash prefixes. Without pruning each
    # prefix enumerates the populated outside directory again. Baseline <0.8s
    # (10% of the bound); the pruning mutant must exceed 24s.
    row('large R3 empty subtree', '\n'.join(str(late_dir)+'/absent*/n'+str(i)+'/'+('x/'*350)+'file' for i in range(60)), 0, limit=8)
    escaped = str(alias).encode()+b'/\x1bnote'
    row('W1 diagnostic ESC', escaped, 2, shown=escaped.replace(b'\x1b', b'?'))
    row('CRLF live glob', str(base)+'/ali*\r\nReview changes.\r\n', 2)
    row('CR live glob note', str(base)+'/ali*\rnote', 2)
    row('brace expansion cap', 'See '+''.join('{a%d,b}'%i for i in range(20))+' now', 3, cap=True, limit=2)
    row('brace expansion 256', 'See '+''.join('{a%d,b}'%i for i in range(8))+' now', 0)
    capped = b'bin/'+b'x'*220+b'/*.{sh,go}'
    row('brace exact capped', capped, 3, brace=True, shown=capped[:200])
    row('brace exact relative', 'bin/*.{sh,go}', 3, brace=True, shown=b'bin/*.{sh,go}')
    row('brace exact absolute', str(late_dir)+'/{0*, x}', 3, brace=True, shown=(str(late_dir)+'/{0*, x}').encode())
    row('brace live relative', str(live)+'/bin/*.{sh,go}', 3, brace=True)
    dirty_function = '_review_brief_named_dirty_paths() {' + source.split('_review_brief_named_dirty_paths() {',1)[1].split('\n}\n',1)[0] + '\n}\n'
    dirty_name = 'skills/running-the-peer-review-gate/references/different-model-reviews.md'
    (clone/dirty_name).parent.mkdir(parents=True)
    (clone/dirty_name).write_text('dirty')
    plugin_dir = pathlib.Path(sys.argv[1]).resolve().parent.parent
    tail = (plugin_dir/'templates'/'review-brief-closing.md').read_text()
    addendum = (plugin_dir/'templates'/'review-brief-requirements-addendum.md').read_text()
    # 20,000 long lines discriminate the quadratic suffix-copy mutation:
    # baseline < 2.4s; removing the early exit exceeds 36s (24s bound).
    for name, ending, want in [('build', tail, ''), ('requirements', tail+addendum, ''), ('large', tail, ''), ('appended', tail+'Read '+dirty_name+'\n', dirty_name), ('requirements-appended', tail+addendum+'Read '+dirty_name+'\n', dirty_name)]:
        brief.write_text((('a'*2048+'\n')*20000 if name == 'large' else 'Review changes.\n')+ending)
        started = time.monotonic()
        script = dirty_function+'\nSCRIPT_DIR=$1; WORKDIR=$2; _review_brief_named_dirty_paths "$3" "$2" " M '+dirty_name+'"\n'
        with subprocess.Popen(['bash', '-eu', '-c', script, 'dirty-test', str(plugin_dir/'bin'), str(clone), str(brief)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True) as child:
            try:
                stdout, stderr = child.communicate(timeout=24)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.communicate()
                failures.append(f'closing dirty {name}: exceeded 24s')
                continue
            result = subprocess.CompletedProcess(child.args, child.returncode, stdout, stderr)
        if name == 'large': print(f'closing dirty large: {time.monotonic()-started:.3f}s', flush=True)
        if result.returncode or result.stdout.decode().strip() != want:
            failures.append(f'closing dirty {name}: rc={result.returncode} got={result.stdout!r} want={want!r} stderr={result.stderr!r}')

    for spelling in ('"${HOME}"', "'${HOME}'", '"${HOME%/}"'):
        row('R8 quoted '+spelling, spelling+'/alias/.env', 2)
    row('W5 unset HOME', '$HOME/alias/.env', 2, {'HOME':None})
    for variable in ('USER','LOGNAME','TMPDIR','PWD','OLDPWD'):
        value = str(live) if variable != 'PWD' else str(alias)
        row('W5 '+variable, '${'+variable+'}/.env', 2, {variable:value})
    for index, text in enumerate(('{"root":"'+str(alias)+'","b":1}', '{"root":"'+str(alias).replace('/', '\\/')+'","b":1}', 'PATH='+str(alias)+':/usr/bin', '<a href="'+str(alias)+'">x</a>')):
        row(f'W6 compact {index}', text, 2)
    row('W7 invalid', b'\xff '+str(alias).encode()+b'/\xff', 2)
    row('W7 percent', '%FF '+str(alias)+'/%FF', 2)
    encoded = str(alias).replace('/', '%2f')+'/x'
    row('W7 offsets', 'é%FF '+encoded, 2, shown=encoded.encode())
    row('W8 prose', '#!/usr/bin/env bash\n/tmp/output.log\n$TMPDIR/x\nC:/Users/foo\n^/api/(v1|v2)/.*$\nhttps://example.com/a/b', 0)
    row('W8 clone', str(clone)+'/src/x', 0)
    for spelling in ('ali*', '{alias,x}', '"alias"', "'/alias'", 'ali\\as', 'alia?', '[a]lias'):
        row('A '+spelling, str(base)+('' if spelling.startswith("'/") else '/')+spelling+'/.env', 2)
    for spelling in ('rep*', '{repo,x}', '"repo"', "'/repo'", 're\\po'):
        row('A requested '+spelling, str(base)+('' if spelling.startswith("'/") else '/')+spelling+'/.env', 2)
    row('A already live', str(live)+'/missing*/.env', 2)
    row('A prose', 'Review src/*.go and {a,b} in prose', 0)
    row('brace question wildcard', '{'+str(late_dir)+'/0?,/nonexistent}', 3, brace=True)
    row('brace bracket wildcard', 'bin/[ab].{sh,go}', 3, brace=True)
    row('brace home wildcard', '{~*,x}', 3, brace=True)
    row('brace spaced prose question', 'Does the {x, y} case work?', 0)
    row('brace JSON prose', 'Return {"rows": [1, 2]} from the API', 0)
    row('brace fields prose', 'Fields {name, type} - see [docs](x)', 0)
    row('brace bold prose', 'Check {a,b} and **bold**', 0)
    row('brace source prose', 'Does src/a.go handle the {a,b} pair correctly?', 0)
    row('A clone', str(clone)+'/src/*.go', 0)
    for closer in ('”', '】'):
        candidate = str(alias)+'/missing'
        row('E closer '+closer, candidate+closer, 2, shown=candidate.encode())
    encoded_upper = str(alias).replace('/', '%2F')+'/x'
    row('C uppercase percent', encoded_upper, 2, shown=encoded_upper.encode())
    long_candidate = str(alias)+'/'+('x'*(249-len(str(alias))))
    assert len(long_candidate.encode()) == 250
    row('C 250 bytes', long_candidate, 2, shown=long_candidate.encode())
    for index, spelling in enumerate((str(alias).replace('/', '%2f'), str(alias).replace('/', '%2F', 1), str(alias).replace('/', '\\/', 1))):
        row(f'E partial escaping {index}', spelling+'/x', 2, shown=(spelling+'/x').encode())
    row('W8 Markdown', 'Check `aud`/`iss` pinning and language(s)/platform(s).', 0)
    for lens in ('code','security','test'):
        persona = pathlib.Path(sys.argv[1]).resolve().parents[2]/'peer-reviewer-agents'/'agents'/('peer-'+lens+'-reviewer.md')
        row('W8 persona '+lens, persona.read_bytes(), 0)
    deep = base.joinpath(*('d'+str(i) for i in range(12)))
    deep.mkdir(parents=True)
    row('large distinct outside prefix', '\n'.join(str(deep/('f'+str(i))) for i in range(2000)), 0, limit=20)
    row('large JSON', '{"x":"'+'ab\\/'*4200+'"}', 0)
    row('large deep', '/'+ 'ab/'*2000, 0)
    if shutil.which('go') is None:
        print('SKIP persona availability: go not installed', flush=True)
    else:
        # Availability covers every shipped persona, including Apps Script.
        plugin = pathlib.Path(sys.argv[1]).resolve().parents[2]
        personas = plugin/'peer-reviewer-agents'/'agents'
        print('Availability uses repository persona bodies read-only (fixture HOME has no installed plugin).', flush=True)
        gate = base/'review-gate'
        subprocess.run(['go', 'build', '-o', str(gate), '.'], cwd=plugin/'agent-dispatch'/'tools'/'review-gate', env=dict(env, GOCACHE=str(base/'go-cache'), GOPATH=str(base/'go-path'), GOENV='off'), check=True)
        fixture = base/'fixture'; fixture.mkdir()
        def git(*args):
            subprocess.run(['git', '-C', str(fixture), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', *args], check=True, capture_output=True)
        git('init', '-q')
        for text in ('first', 'second'):
            (fixture/'tracked').write_text(text)
            git('add', 'tracked'); git('commit', '-qm', text)
        preamble = (plugin/'agent-dispatch'/'docs'/'dispatch-preamble.md').read_text().split('<!-- PREAMBLE:START -->',1)[1].split('<!-- PREAMBLE:END -->',1)[0].strip().replace('{{DIRTY_PATHS}}', 'none')
        persona_files = sorted(personas.glob('*.md'))
        assert persona_files and any(p.stem == 'peer-apps-script-reviewer' for p in persona_files)
        for persona in persona_files:
            generated = subprocess.run([str(gate), 'brief', '--persona', persona.stem, '--mode', 'build', '--for', 'cross-model', '--range', 'HEAD~1..HEAD', '--repo-root', str(fixture), '--closing-template', str(plugin/'agent-dispatch'/'templates'/'review-brief-closing.md')], env=dict(env, REVIEW_GATE_PERSONA_DIR=str(personas)), capture_output=True, check=True)
            row('R8 availability '+persona.stem, preamble+'\n\n'+generated.stdout.decode(), 0)
            print('Checked availability '+persona.stem, flush=True)
    # Inject a runtime exception to exercise the production Perl die handler.
    died = subprocess.run(['perl', '-', str(brief), str(live), str(clone), str(state)],
        input=patched("open my $fh", 'die "identity fixture failure\\n";\nopen my $fh', 1).encode(),
        capture_output=True, timeout=5)
    if died.returncode != 3 or died.stderr != b'dispatch-worker: final brief identity check failed\n':
        failures.append(f'W1 Perl die: rc={died.returncode} want=3 stderr={died.stderr!r}')
    # Internal errors must not inherit errno=2 and masquerade as a live citation.
    p = subprocess.run(['perl', '-', str(base/'absent'), str(live), str(clone), str(state)], input=check.encode(), capture_output=True)
    if p.returncode in (0, 2): failures.append(f'W1 internal: rc={p.returncode}, expected explicit non-2 error')
    # Exercise the production bounded call and its status mapping with stub runtimes.
    function = 'review_codex_identity_child() {' + source.split('review_codex_identity_child() {',1)[1].split('\nIDENTITY\n}',1)[0] + '\nIDENTITY\n}\n'
    status = source.split('  local identity_rc=0',1)[1].split('  BRIEF=$REVIEW_STATE_DIR/codex-brief',1)[0]
    lib = pathlib.Path(sys.argv[1]).parent/'lib'/'repo-state.sh'
    fake = base/'fake-perl'
    refusals = ['brace glob with wildcards is not checked', 'brace expansion too large to check', 'glob too large to check']
    for name,body in [(reason, 'printf \'dispatch-worker: '+reason+': excerpt\\n\' >&2; exit 3') for reason in refusals]+[('internal','exit 3'),('internal255','exit 255'),('timeout','exec sleep 10'),('setup','exit 125')]:
        fake.write_text('#!/bin/bash\n'+body+'\n'); fake.chmod(0o700)
        script = 'source "$1"\n'+function+'\nrun_check() { local identity_rc=0\n'+status+'\n}\nrun_check; rc=$?\n[ "$rc" = 2 ] && [ "$DISPATCH_REASON" = brief-check-failed ]\n'
        check_env = dict(env, DISPATCH_PERL=str(fake), REVIEW_STATE_DIR=str(state), REVIEW_SRC_TOP=str(live), REVIEW_WT=str(clone), DISPATCH_SNAPSHOT_TIMEOUT_SECS='3')
        # Isolate the stub and all descendants so a timeout cannot leak sleep.
        with subprocess.Popen(['bash','-c',script,'identity-test',str(lib)],
                env=check_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True) as child:
            try:
                stdout, stderr = child.communicate(timeout=8)
            except subprocess.TimeoutExpired:
                failures.append(f'W1 bounded {name}: timeout')
                os.killpg(child.pid, signal.SIGKILL)
                child.communicate()
                continue
            p = subprocess.CompletedProcess(child.args, child.returncode, stdout, stderr)
        p = subprocess.CompletedProcess(p.args, p.returncode, p.stdout,
            re.sub(rb'^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted\n', b'', p.stderr, flags=re.M))
        if name in ('timeout', 'setup') and p.stderr.count(('dispatch-worker: final brief identity check failed ('+name+')\n').encode()) != 1:
            failures.append(f'R8 {name} diagnostic missing: {p.stderr!r}')
        if name in refusals and p.stderr != ('dispatch-worker: '+name+': excerpt\n').encode():
            failures.append(f'W2a refusal caller {name}: {p.stderr!r}')
        if name == 'internal' and p.stderr:
            failures.append(f'W2a internal caller extra diagnostic: {p.stderr!r}')
        if p.returncode: failures.append(f'W1 bounded {name}: {p.returncode} {p.stderr!r}')
    for failure in failures: print('FAIL '+failure)
    if not failures: print("PASS worker identity spellings, availability, byte diagnostics and bounded failures")
    sys.exit(bool(failures))
PY
