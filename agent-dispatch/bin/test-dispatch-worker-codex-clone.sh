#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/codex-clone-test.XXXXXX")
[ -n "$scratch" ] || exit 1
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
mkdir "$repo" "$scratch/bin" "$scratch/capture" "$scratch/temp"
export TMPDIR="$scratch/temp"
git -C "$repo" init -q
printf 'base\n' > "$repo/tracked.txt"
printf '.env\n' > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
printf 'second\n' >> "$repo/tracked.txt"
mkdir "$repo/sub"
printf 'sub\n' > "$repo/sub/x"
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm second
main_branch=$(git -C "$repo" symbolic-ref --short HEAD)
git -C "$repo" checkout -qb unrelated
printf 'unrelated unique blob\n' > "$repo/unrelated-only"
git -C "$repo" add unrelated-only
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm unrelated
unrelated_blob=$(git -C "$repo" rev-parse HEAD:unrelated-only)
git -C "$repo" checkout -q "$main_branch"
printf 'stash unique blob\n' > "$repo/stash-only"
git -C "$repo" add stash-only
stash_blob=$(git -C "$repo" rev-parse :stash-only)
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid stash push -qm fixture
printf 'secret\n' > "$repo/.env"
ln -s "$repo" "$scratch/logical"
physical=$(cd -P "$repo" && pwd -P)
logical_normal=$(cd "$scratch/logical" && pwd -L)
cat > "$scratch/bin/codex-body" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
env > "$CAPTURE/environment"
printf '%s\n' "$@" > "$CAPTURE/argv"
cat > "$CAPTURE/stdin"
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then shift; clone=$1; break; fi
  shift
done
printf '%s\n' "$clone" > "$CAPTURE/clone"
git -C "$clone" cat-file --batch-all-objects --batch-check > "$CAPTURE/objects"
git -C "$clone" rev-parse --verify HEAD~1 > "$CAPTURE/parent"
pwd -P > "$CAPTURE/cwd"
git -C "$clone" for-each-ref > "$CAPTURE/refs"
git -C "$clone" remote > "$CAPTURE/remotes"
git -C "$clone" rev-parse HEAD > "$CAPTURE/head"
[ ! -e "$clone/.git/objects/info/alternates" ] || touch "$CAPTURE/alternates"
[ ! -e "$clone/.env" ] || touch "$CAPTURE/env"
cat "$VALID_REVIEW"
STUB
# Capture before Bash starts: Bash 3.2 clears inherited OLDPWD on startup.
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/perl
use strict;
use warnings;
open my $out, '>>', "$ENV{CAPTURE}/probe-environment" or die $!;
print $out "$_=$ENV{$_}\n" for sort keys %ENV;
close $out or die $!;
(my $body = $0) =~ s{codex$}{codex-body};
exec 'bash', $body, @ARGV or die $!;
STUB
cat > "$scratch/bin/agy" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
# PERSONA_ROSTER_STUB
case "${1:-}" in
  agent)
    printf '%s\n' peer-security-reviewer peer-code-reviewer
    exit 0 ;;
  models) echo 'fixture'; exit 0 ;;
esac
cat > "$CAPTURE/stdin"
touch "$CAPTURE/agy-launched"
cat "$VALID_REVIEW"
STUB
chmod +x "$scratch/bin/codex" "$scratch/bin/agy"
export PATH="$scratch/bin:$PATH" CAPTURE="$scratch/capture" VALID_REVIEW="$SELF_DIR/../test/fixtures/review-valid.txt"
export CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW'
export DISPATCH_REVIEW_WT_DIR="$scratch/reviews"
# Ensure Bash preserves the exported attribute when cd updates OLDPWD.
export OLDPWD="$repo"
run() {
  expected=$1; runtime=$2; shift 2
  rm -f "$CAPTURE/argv" "$CAPTURE/agy-launched"
  rc=0
  "$SELF_DIR/dispatch-worker" --review --runtime "$runtime" --workdir "$scratch/logical" --brief "$scratch/brief" --timeout 20s "$@" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  residue=$(find "$TMPDIR" \( -name 'dispatch-review-body.*' -o -name 'dispatch-smoke-probe.*' -o -name 'dispatch-review-state.*' -o -name 'dispatch-review-wt.*' \) -print)
  [ -z "$residue" ] || { echo "FAIL review residue: $residue"; exit 1; }
  if [ "$rc" != "$expected" ]; then cat "$scratch/err"; echo "FAIL runtime=$runtime expected=$expected actual=$rc"; exit 1; fi
}
printf 'repo root: %s\nReview %s/tracked.txt and %s/tracked.txt and %s/tracked.txt\n' "$scratch/logical" "$physical" "$scratch/logical" "$logical_normal" > "$scratch/brief"
# Exercise every punctuation boundary and home-relative spelling under a fixture HOME.
export HOME="$scratch"
# shellcheck disable=SC2088 # literal ~ and $HOME spellings are the rewrite inputs under test
for root in "$physical" "$scratch/logical" '~/repo' '$HOME/repo' '${HOME}/repo' '~/logical' '$HOME/logical' '${HOME}/logical'; do
  printf '%s. %s, %s: %s; %s\n' "$root" "$root" "$root" "$root" "$root" >> "$scratch/brief"
done
# Pass OLDPWD through the allowlist so only the worker's own unset can remove it.
CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW OLDPWD'
run 0 codex
CODING_DISPATCH_PASS_ENV='CAPTURE VALID_REVIEW'
grep -F 'pass_env=' "$scratch/err" | grep -F OLDPWD >/dev/null || { echo 'FAIL OLDPWD not passed through'; exit 1; }
clone=$(cat "$CAPTURE/clone")
[ ! -e "$clone" ]
[ "$(cat "$CAPTURE/head")" = "$(git -C "$repo" rev-parse HEAD)" ]
[ "$clone" != "$repo" ] && [ "$clone" != "$scratch/logical" ] || { echo 'FAIL codex clone argv'; exit 1; }
[ ! -s "$CAPTURE/refs" ] && [ ! -s "$CAPTURE/remotes" ] && [ ! -e "$CAPTURE/alternates" ] && [ ! -e "$CAPTURE/env" ] || { echo 'FAIL minimal clone contents'; exit 1; }
! grep -F "$physical" "$CAPTURE/stdin" && ! grep -F "$scratch/logical" "$CAPTURE/stdin" && ! grep -F "$logical_normal" "$CAPTURE/stdin" || { echo 'FAIL brief rewrite'; exit 1; }
grep -F "$clone" "$CAPTURE/stdin" >/dev/null
grep -F 'CODEX READ-ONLY REVIEW' "$CAPTURE/stdin" >/dev/null
grep -F "DISPATCH_REVIEW_COMMIT=$(cat "$CAPTURE/head")" "$scratch/err" >/dev/null
! grep -q "$unrelated_blob\|$stash_blob" "$CAPTURE/objects" || { echo 'FAIL clone imported unrelated or stash blob'; exit 1; }
[ -s "$CAPTURE/parent" ] || { echo 'FAIL HEAD history missing'; exit 1; }
[ "$(cat "$CAPTURE/cwd")" = "$clone" ] || { echo 'FAIL codex process cwd'; exit 1; }
# shellcheck disable=SC2088 # literal ~ and $HOME spellings are the rewrite inputs under test
for root in "$physical" "$scratch/logical" '~/repo' '$HOME/repo' '${HOME}/repo' '~/logical' '$HOME/logical' '${HOME}/logical'; do
  ! grep -F "$root" "$CAPTURE/stdin" || { echo 'FAIL punctuation/home root rewrite'; exit 1; }
done
grep -F "$clone. $clone, $clone: $clone; $clone" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL rewritten boundaries'; exit 1; }
[ "$(grep -c '^CAPTURE=' "$CAPTURE/probe-environment")" = 2 ] || { echo 'FAIL expected probe and review environments'; exit 1; }
! grep '^OLDPWD=' "$CAPTURE/probe-environment" "$CAPTURE/environment" || { echo 'FAIL OLDPWD exposes live checkout'; exit 1; }
echo 'PASS codex clone argv, contents, brief rewrite and commit'
printf 'repo root: .\nSentence ends.\n' > "$scratch/brief"
run 0 codex
grep -Fx 'Sentence ends.' "$CAPTURE/stdin" >/dev/null || { echo 'FAIL relative declared root rewrites periods'; exit 1; }
printf 'Review %s/sub/x\n' "$scratch/logical" > "$scratch/brief"
run 0 codex --workdir "$scratch/logical/sub/"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL trailing subdirectory slash'; exit 1; }
# Strip root slashes before substitution, including hidden path components.
printf 'repo root: %s/\nReview %s/.claude-plugin/x\n' "$scratch/logical" "$scratch/logical" > "$scratch/brief"
run 0 codex --workdir "$scratch/logical/"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/.claude-plugin/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL trailing root slash'; exit 1; }
ln -s "$repo" "$scratch/brief-alias"
printf 'repo root: %s\nReview %s/tracked.txt\n' "$scratch/brief-alias" "$scratch/brief-alias" > "$scratch/brief"
run 0 codex
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL declared alias root'; exit 1; }
# HOME spellings must survive a trailing slash and a logical HOME alias.
ln -s "$scratch" "$scratch/home-alias"
for fixture_home in "$scratch/" "$scratch/home-alias"; do
  export HOME="$fixture_home"
  printf '%s\n' 'Review ~/repo/tracked.txt $HOME/repo/tracked.txt ${HOME}/repo/tracked.txt' > "$scratch/brief"
  run 0 codex
  clone=$(cat "$CAPTURE/clone")
  # shellcheck disable=SC2088 # literal home spellings are rewrite inputs
  for spelling in '~/repo' '$HOME/repo' '${HOME}/repo'; do
    ! grep -F "$spelling" "$CAPTURE/stdin" >/dev/null || { echo "FAIL HOME root rewrite: $fixture_home"; exit 1; }
  done
  grep -F "Review $clone/tracked.txt $clone/tracked.txt $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL HOME clone paths'; exit 1; }
done
export HOME="$scratch/home-alias/"
printf '%s\n' 'Review ~/logical/tracked.txt $HOME/logical/tracked.txt ${HOME}/logical/tracked.txt' > "$scratch/brief"
run 0 codex --workdir "$scratch/home-alias/logical"
clone=$(cat "$CAPTURE/clone")
grep -F "Review $clone/tracked.txt $clone/tracked.txt $clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL logical HOME trailing slash'; exit 1; }
export HOME="$scratch"
# Root replacement requires a path boundary and preserves the supplied spelling.
for work in "$scratch/logical/sub" "$scratch//logical"; do
  printf 'Review %s/tracked.txt and %s/sub/x and %s-old/tracked.txt and %s/normal.txt\n' "${work%/sub}" "$physical" "${work%/sub}" "$logical_normal" > "$scratch/brief"
  run 0 codex --workdir "$work"
  clone=$(cat "$CAPTURE/clone")
  grep -F "$clone/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL logical root rewrite'; exit 1; }
  grep -F "$clone/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL subdirectory rewrite'; exit 1; }
  grep -F "${work%/sub}-old/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL root boundary'; exit 1; }
  ! grep -F "${work%/sub}/tracked.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live logical form'; exit 1; }
  ! grep -F "$physical/sub/x" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live physical form'; exit 1; }
  ! grep -F "$logical_normal/normal.txt" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL live normalised form'; exit 1; }
done
for range in "$main_branch..HEAD" "$main_branch...HEAD"; do
  printf '%s\n' "- range: $range" > "$scratch/brief"
  run 0 codex
  sha=$(git -C "$repo" rev-parse HEAD)
  grep -F -- "- range: $sha" "$CAPTURE/stdin" >/dev/null || { echo 'FAIL symbolic range not resolved'; exit 1; }
done
printf '%s\n' '- range: unrelated..HEAD' > "$scratch/brief"
run 2 codex
grep -q 'unrelated' "$scratch/err"
grep -q 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err"
[ ! -e "$CAPTURE/argv" ]
printf 'repo root: %s\n' "$scratch" > "$scratch/brief"
run 2 codex
grep -q 'repo root mismatch' "$scratch/err"
[ ! -e "$CAPTURE/argv" ]
# A caller filename ending in pipe must remain a plain file open.
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$scratch/shell-ran" > "$scratch/payload"
chmod +x "$scratch/payload"
printf 'Review tracked.txt\n' > "$scratch/payload |"
run 0 codex --brief "$scratch/payload |"
[ ! -e "$scratch/shell-ran" ] || { echo 'FAIL pipe brief executed a shell command'; exit 1; }
printf 'Review tracked.txt\n' > "$scratch/brief"
echo 'PASS subdirectory, non-normalized roots, boundaries, range and root refusals, pipe filename'
mkdir "$repo/.git/lfs"
run 3 codex
grep -F 'reason=no-isolated-clone' "$scratch/err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
rmdir "$repo/.git/lfs"
mkdir "$scratch/non-git"
rc=0
"$SELF_DIR/dispatch-worker" --review --runtime codex --workdir "$scratch/non-git" --brief "$scratch/brief" > "$scratch/out" 2> "$scratch/non-git.err" || rc=$?
[ "$rc" = 3 ]
grep -F 'reason=no-isolated-clone' "$scratch/non-git.err" >/dev/null
[ ! -e "$CAPTURE/argv" ]
echo 'PASS codex isolation fails closed for LFS and non-git'
printf 'changed\n' >> "$repo/tracked.txt"
printf 'untracked\n' > "$repo/new.txt"
for runtime in codex agy; do
  for path in tracked.txt new.txt "$scratch/logical/tracked.txt" "$physical/tracked.txt" "$scratch/logical/new.txt" "$physical/new.txt"; do
    printf 'Review %s\n' "$path" > "$scratch/brief"
    run 2 "$runtime"
    grep -F 'DISPATCH_REVIEW_STATE=skipped(not-launched)' "$scratch/err" >/dev/null
    grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
    grep -F 'commit the build first' "$scratch/err" >/dev/null
    grep -F -- '--allow-dirty' "$scratch/err" >/dev/null
    [ ! -e "$CAPTURE/argv" ] && [ ! -e "$CAPTURE/agy-launched" ]
    run 0 "$runtime" --allow-dirty
  done
  cat > "$scratch/brief" <<'BRIEF'
- **Never touch a file you did not create.** Leave foreign files.
- **These paths are already dirty and are not yours:** tracked.txt new.txt
- **You do not run the long gate.**
- **Scratch repos fail closed.**

repo root: tracked.txt
Review committed code.
<!-- Review-brief closing
tracked.txt new.txt
BRIEF
  if [ "$runtime" = codex ]; then sed "s|repo root: tracked.txt|repo root: $repo|" "$scratch/brief" > "$scratch/brief.fixed"; mv "$scratch/brief.fixed" "$scratch/brief"; fi
  run 0 "$runtime"
  for body in 'Persona: inspect tracked.txt' 'Review new.txt'; do
    printf '%s\n\n%s\n' '- **Never touch a file you did not create.**' "$body" > "$scratch/brief"
    run 2 "$runtime"
    grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
  done
  echo "PASS $runtime dirty body, exemptions, persona, untracked and override"
done
