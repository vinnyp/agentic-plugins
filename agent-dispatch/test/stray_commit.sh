#!/usr/bin/env bash
# Worker commits remain on the branch for both success and failure.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-commits.XXXXXX")
[ -n "$TMP" ] || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
export PATH="$TMP/bin:$PATH"
cat > "$TMP/bin/codex" <<'STUB'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
printf edited > changed.txt
case "$COMMIT_MODE" in
  uncommitted) ;;
  multiple)
    for n in 1 2 3; do
      printf '%s' "$n" >> changed.txt
      git add changed.txt
      git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "worker $n"
    done ;;
  *) git add changed.txt; git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker ;;
esac
case "$COMMIT_MODE" in
  missing|multiple) exit 0 ;;
esac
printf '{"status":"complete"}' > _coding-result.json
if [ "$COMMIT_MODE" = marker ]; then
  git add _coding-result.json
  git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm marker
fi
STUB
chmod +x "$TMP/bin/codex"
printf task > "$TMP/prompt"
for mode in missing multiple complete uncommitted marker; do
  repo=$TMP/$mode
  mkdir "$repo"
  git -C "$repo" init -q
  printf base > "$repo/base.txt"
  git -C "$repo" add .
  git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base
  base=$(git -C "$repo" rev-parse HEAD)
  rc=0
  COMMIT_MODE=$mode bash "$ROOT/bin/coding-dispatch.sh" --pass-env COMMIT_MODE --in-place codex "$repo" "$TMP/prompt" true > "$TMP/out" 2>&1 || rc=$?
  expected=0
  case "$mode" in missing|multiple) expected=10 ;; uncommitted) expected=12 ;; marker) expected=13 ;; esac
  [ "$rc" -eq "$expected" ] || { cat "$TMP/out"; exit 1; }
  if [ "$mode" = uncommitted ]; then
    [ "$(git -C "$repo" rev-parse HEAD)" = "$base" ]
    [ -z "$(git -C "$repo" status --porcelain)" ]
    grep -q 'kind=build-unverified reason=uncommitted' "$TMP/out"
  else
    [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ]
    [ -z "$(git -C "$repo" status --porcelain)" ]
    [ "$mode" != multiple ] || [ "$(git -C "$repo" rev-list --count "$base..HEAD")" -eq 3 ]
    [ "$mode" != marker ] || [ -f "$repo/_coding-result.json" ]
    [ "$mode" != complete ] || grep -q 'work committed by the worker at' "$TMP/out"
  fi
  echo "PASS: worker commits: $mode"
done
