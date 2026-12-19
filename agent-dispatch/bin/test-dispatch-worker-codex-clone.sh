#!/usr/bin/env bash
set -eu
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
. "$SELF_DIR/lib/test-env-reset.sh"
reset_dispatch_env
scratch=$(mktemp -d "${TMPDIR:-/tmp}/codex-clone-test.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
mkdir "$repo" "$scratch/bin" "$scratch/capture"
git -C "$repo" init -q
printf 'base\n' > "$repo/tracked.txt"
printf '.env\n' > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
git -C "$repo" branch unrelated
git -C "$repo" tag unrelated
printf 'secret\n' > "$repo/.env"
ln -s "$repo" "$scratch/logical"
physical=$(cd -P "$repo" && pwd -P)
logical_normal=$(cd "$scratch/logical" && pwd -L)
cat > "$scratch/bin/codex" <<'STUB'
#!/usr/bin/env bash
. test-review-probe.sh
set -eu
printf '%s\n' "$@" > "$CAPTURE/argv"
cat > "$CAPTURE/stdin"
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then shift; clone=$1; break; fi
  shift
done
printf '%s\n' "$clone" > "$CAPTURE/clone"
git -C "$clone" for-each-ref > "$CAPTURE/refs"
git -C "$clone" remote > "$CAPTURE/remotes"
git -C "$clone" rev-parse HEAD > "$CAPTURE/head"
[ ! -e "$clone/.git/objects/info/alternates" ] || touch "$CAPTURE/alternates"
[ ! -e "$clone/.env" ] || touch "$CAPTURE/env"
cat "$VALID_REVIEW"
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
run() {
  expected=$1; runtime=$2; shift 2
  rm -f "$CAPTURE/argv" "$CAPTURE/agy-launched"
  rc=0
  "$SELF_DIR/dispatch-worker" --review --runtime "$runtime" --workdir "$scratch/logical" --brief "$scratch/brief" --timeout 20s "$@" > "$scratch/out" 2> "$scratch/err.raw" || rc=$?
  sed -E '/^.*: child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$/d' "$scratch/err.raw" > "$scratch/err"
  if [ "$rc" != "$expected" ]; then cat "$scratch/err"; echo "FAIL runtime=$runtime expected=$expected actual=$rc"; exit 1; fi
}
printf 'repo root: %s\nReview %s/tracked.txt and %s/tracked.txt and %s/tracked.txt\n' "$scratch/logical" "$physical" "$scratch/logical" "$logical_normal" > "$scratch/brief"
run 0 codex
clone=$(cat "$CAPTURE/clone")
[ ! -e "$clone" ]
[ "$(cat "$CAPTURE/head")" = "$(git -C "$repo" rev-parse HEAD)" ]
[ "$clone" != "$repo" ] && [ "$clone" != "$scratch/logical" ] || { echo 'FAIL codex clone argv'; exit 1; }
[ ! -s "$CAPTURE/refs" ] && [ ! -s "$CAPTURE/remotes" ] && [ ! -e "$CAPTURE/alternates" ] && [ ! -e "$CAPTURE/env" ] || { echo 'FAIL minimal clone contents'; exit 1; }
! grep -F "$physical" "$CAPTURE/stdin" && ! grep -F "$scratch/logical" "$CAPTURE/stdin" && ! grep -F "$logical_normal" "$CAPTURE/stdin" || { echo 'FAIL brief rewrite'; exit 1; }
grep -F "$clone" "$CAPTURE/stdin" >/dev/null
grep -F 'CODEX READ-ONLY REVIEW' "$CAPTURE/stdin" >/dev/null
grep -F "DISPATCH_REVIEW_COMMIT=$(cat "$CAPTURE/head")" "$scratch/err" >/dev/null
echo 'PASS codex clone argv, contents, brief rewrite and commit'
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
  for path in tracked.txt new.txt; do
    printf 'Review %s\n' "$path" > "$scratch/brief"
    run 2 "$runtime"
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
  run 0 "$runtime"
  for body in 'Persona: inspect tracked.txt' 'Review new.txt'; do
    printf '%s\n\n%s\n' '- **Never touch a file you did not create.**' "$body" > "$scratch/brief"
    run 2 "$runtime"
    grep -F 'reason=dirty-path' "$scratch/err" >/dev/null
  done
  echo "PASS $runtime dirty body, exemptions, persona, untracked and override"
done
