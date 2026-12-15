#!/usr/bin/env bash
set -eu
umask 022
here=$(CDPATH='' cd -P -- "$(dirname -- "$0")" && pwd)
usage() { echo 'usage: rerecord.sh --only <id>[,<id>...] (exact scenario ids required)' >&2; exit 2; }
[ "$#" = 2 ] && [ "$1" = --only ] && [ -n "$2" ] || usage
# Validate the entire request before creating scratch or running any scenario.
python3 - "$here" "$2" <<'PY' || usage
from pathlib import Path
import sys
root = Path(sys.argv[1])
ids = sys.argv[2].split(',')
rows = [line.split('\t')[0] for line in (root / 'goldens.tsv').read_text().splitlines()]
for ident in ids:
    if (not ident or ident in ('.', '..') or '/' in ident or
            not (root / 'scenarios' / ident / 'scenario.sh').is_file() or rows.count(ident) != 1):
        print("invalid scenario id: " + repr(ident), file=sys.stderr)
        sys.exit(1)
PY
impl=$(CDPATH='' cd -P -- "$here/../../bin" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-rerecord.XXXXXX")
[ -n "$work" ] || exit 1
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$work/staged"
printf '%s\n' "$2" | tr ',' '\n' | awk '!seen[$0]++' > "$work/ids"
n=0
while IFS= read -r id; do
  n=$((n + 1))
  # run.sh selects prefixes. Discard any additional matches, including their files.
  bash "$here/run.sh" --impl "$impl" --out "$work/run-$n" --only "$id"
  python3 - "$here" "$work/run-$n/$id" "$work/staged/$id" <<'PY'
from pathlib import Path
import subprocess
import sys
root, source, target = map(Path, sys.argv[1:])
target.mkdir(mode=0o755)
paths = [(source.joinpath(key).read_bytes().rstrip(b'\n'), token)
         for key, token in [('impl_bin', b'<IMPL_BIN>'), ('scn_tmp', b'<SCN_TMP>'), ('run_dir', b'<RUN>')]]
assert all(path for path, _ in paths)
for file in source.iterdir():
    if file.name == "retry.log":
        continue
    data = file.read_bytes()
    for path, token in paths:
        data = data.replace(path, token)
    # Preserve empty files and missing final newlines, as compare.sh does.
    data = subprocess.run(['sed', '-E', '-f', str(root / 'normalise.sed')],
                          input=data + b'\n\x01\n', stdout=subprocess.PIPE, check=True).stdout
    assert data.endswith(b'\n\x01\n')
    target.joinpath(file.name).write_bytes(data[:-3])
    target.joinpath(file.name).chmod(0o644)
PY
done < "$work/ids"
# All attempts and transformations succeeded. Replace the complete file sets.
while IFS= read -r id; do
  rm -rf "$here/goldens/$id"
  mv "$work/staged/$id" "$here/goldens/$id"
  printf 'rerecorded %s\n' "$id"
done < "$work/ids"
