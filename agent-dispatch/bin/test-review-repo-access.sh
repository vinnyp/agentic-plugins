#!/usr/bin/env bash
# Enumerate repository-opening operations, including wrappers and file reads.
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
python3 - "$SELF_DIR" <<'PY'
import pathlib, re, sys, tempfile, shutil, subprocess
root = pathlib.Path(sys.argv[1])
files = ['dispatch-worker', 'review-pin.sh', 'lib/repo-state.sh', 'lib/review-clone.sh']
# These are child entrypoints or their transitive helpers. Adding a repository
# read to parent setup requires an explicit new bounded entrypoint here.
bounded_worker = {'review_launch_probe', 'review_reap_unbounded', 'review_reap_prune_child', 'review_read_output_child', 'review_probe_directory_child'}
bounded_library = {
    'lib/repo-state.sh': {
        '_repo_state_git', '_repo_state_configs', '_repo_state_hooks',
        '_repo_state_dirty', '_repo_state_tree', '_repo_state_nonregular_text',
        '_repo_state_worktree_configs', '_repo_state_snapshot_text',
        '_repo_state_salt', '_repo_state_read_file', 'repo_state_run_bounded', '_repo_state_compare_text',
    },
    'lib/review-clone.sh': {'_review_clone_git', '_review_clone_refs', 'review_clone_build'},
}
runtime_var = r'\$\{?(?:file|review_outfile|DISPATCH_WORKER_AGY_BRIEF|DISPATCH_WORKER_ERRLOG|DISPATCH_WORKER_STDOUTLOG)\}?\b'
metadata_var = r'\$\{?(?:file|before|after|marker|saltfile|common|review_outfile|DISPATCH_WORKER_AGY_BRIEF|DISPATCH_WORKER_ERRLOG|DISPATCH_WORKER_STDOUTLOG)\}?'
def runtime_read(line):
    return bool((re.search(r'\b(?:grep|head|tail|sed|awk|perl|wc)\b', line) and re.search(runtime_var, line)) or
                re.search(r'<\s*["\']?'+metadata_var, line))
pattern = re.compile(r'\b(?:git|_repo_state_git|_review_clone_git|find|cat)\b')
failed = False
for name in files:
    function = ''
    for number, line in enumerate((root / name).read_text().splitlines(), 1):
        definition = re.match(r'([a-zA-Z_][a-zA-Z_0-9]*)\(\)\s*[({]', line)
        if definition:
            function = definition[1]
        elif re.match(r'^[})]', line):
            function = ''
        if (not pattern.search(line) and not runtime_read(line)) or line.lstrip().startswith('#'):
            continue
        # Ignore prose and heredoc/prompt plumbing. Still enumerate those hits
        # below, but require that they contain no executable repository command.
        assignment = r"[a-zA-Z_][a-zA-Z_0-9]*=(?:\$\([^)]*\)|\"[^\"]*\"|'[^']*'|[^\s]+)\s+"
        command = re.search(r'(?:\$\(|[;|(&]|^|(?:then|if|elif|else|do)\s|!\s)\s*(?:' + assignment + r')*(git|_repo_state_git|_review_clone_git|find|cat)\s', line)
        metadata_read = runtime_read(line)
        if '<<<' in line:
            metadata_read = None
        if '--local-env-vars' in line:
            classification = 'exempt: rev-parse --local-env-vars'
        elif not command and not metadata_read:
            classification = 'text: no repository command'
        elif name in bounded_library and function in bounded_library[name] and (
                not command or command[1] != 'git' or function in {'_repo_state_git', '_review_clone_git'}):
            classification = 'bounded: allowlisted library function'
        elif name == 'review-pin.sh' and function in {'review_pin_operation', 'load_marker'}:
            classification = 'bounded: review_pin_operation child'
        elif name == 'dispatch-worker' and function in bounded_worker:
            classification = 'bounded: worker child'
        elif name == 'dispatch-worker' and function == 'review_private_config':
            if '-C "$REVIEW_STATE_DIR"' not in line or 'GIT_CEILING_DIRECTORIES=' not in line:
                sys.exit('FAIL private config isolation')
            classification = 'private: isolated config directory (also bounded)'
        elif name == 'dispatch-worker' and function == 'review_smoke_probe' and line.strip() in {
                'probe_stdout=$(cat "$REVIEW_BODY_FILE") || return 3',
                'probe_stderr=$(cat "$PROBE_DIR/stderr") || return 3'}:
            classification = 'private: supervisor-owned probe capture'
        elif command and command[1] == 'cat' and ('$BRIEF' in line or '<<' in line):
            classification = 'input: prompt or usage, no repository metadata'
        else:
            print(f'FAIL: unmarked repository access {name}:{number}: {line.strip()}')
            failed = True
            continue
        print(f'{name}:{number}: {classification}: {line.strip()}')
if failed:
    sys.exit(1)
if len(sys.argv) == 2:
    source = (root / 'test-review-repo-access.sh').read_text().split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
    with tempfile.TemporaryDirectory(prefix='review-access-selftest.') as directory:
        copy = pathlib.Path(directory)
        for name in files:
            (copy/name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root/name, copy/name)
        def check():
            return subprocess.run([sys.executable, '-c', source, str(copy), 'control'], capture_output=True, text=True)
        if check().returncode != 0:
            sys.exit('FAIL repo-access self-test baseline control')
        worker = copy/'dispatch-worker'
        original = worker.read_text()
        for name in ('file', 'review_outfile', 'DISPATCH_WORKER_ERRLOG', 'DISPATCH_WORKER_STDOUTLOG', 'DISPATCH_WORKER_AGY_BRIEF'):
            for planted in (f'grep sentinel "${name}"', f': < "${name}"',
                            f'grep sentinel ${name}', f': < ${{{name}}}',
                            f'grep sentinel "${{{name}}}"', f'head -c 1 "${{{name}}}"',
                            f'tail -n 1 "${name}"', f'awk 1 "${name}"',
                            f'perl -ne print "${name}"', f'wc -l "${name}"',
                            f'sed -n p "${name}"', f'value=$(< "${{{name}}}")'):
                worker.write_text(original+'\n'+planted+'\n')
                result = check()
                expected = f'FAIL: unmarked repository access dispatch-worker:{len(original.splitlines())+2}: {planted}'
                if not result.returncode or expected not in result.stdout:
                    sys.exit('FAIL repo-access self-test missed '+planted)
                print('PASS repo-access self-test rejects '+planted)
                worker.write_text(original)
        worker.write_text(re.sub(r'GIT_CEILING_DIRECTORIES=(?:\$\([^)]*\)|"[^"]*"|\'[^\']*\'|[^\s]+)\s+', '', original))
        result = check()
        if result.returncode != 1 or 'FAIL private config isolation' not in result.stderr:
            sys.exit('FAIL repo-access self-test missed private config isolation')
        print('PASS repo-access self-test rejects private config isolation')
        worker.write_text(original)
        if check().returncode != 0:
            sys.exit('FAIL repo-access self-test restored control')

PY
