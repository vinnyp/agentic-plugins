#!/usr/bin/env bash
# Exercise aggregate host listing checks entirely inside owned fixtures.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-host-residue.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/shim"
cat > "$scratch/shim/getconf" <<'STUB'
#!/usr/bin/env bash
[ "$RESIDUE_CASE" != empty ] || exit 0
case "$1" in
  DARWIN_USER_CACHE_DIR) echo "$HOST_FIXTURE/cache" ;;
  DARWIN_USER_TEMP_DIR) echo "$HOST_FIXTURE/temp" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$scratch/shim/getconf"
for case_name in empty preexisting cache temp; do
  root=$scratch/$case_name
  mkdir -p "$root/bin" "$root/test" "$root/temp" "$root/cache/dispatch-codex-review/preexisting" "$root/temp/dispatch-review-read.preexisting"
  cp "$here/run-tests.sh" "$root/bin/run-tests.sh"
  cat > "$root/bin/test-a.sh" <<'SUITE'
#!/usr/bin/env bash
case "$RESIDUE_CASE" in
  cache) mkdir "$HOST_FIXTURE/cache/dispatch-codex-review/added" ;;
  temp) mkdir "$HOST_FIXTURE/temp/dispatch-review-read.added" ;;
esac
SUITE
  rc=0
  HOST_FIXTURE="$root" RESIDUE_CASE="$case_name" PATH="$scratch/shim:$PATH" TMPDIR="$root/temp" \
    bash "$root/bin/run-tests.sh" --only bin/test-a.sh -j 1 --timeout 10 > "$root/out" 2>&1 || rc=$?
  case "$case_name" in
    cache|temp)
      [ "$rc" = 1 ] && grep -F "FAIL host codex review $case_name gained entries:" "$root/out" >/dev/null || {
        cat "$root/out"; echo "FAIL host residue $case_name"; exit 1;
      } ;;
    *) [ "$rc" = 4 ] && ! grep -F 'FAIL host codex review' "$root/out" >/dev/null || {
        cat "$root/out"; echo "FAIL host residue $case_name"; exit 1;
      } ;;
  esac
  [ -d "$root/cache/dispatch-codex-review/preexisting" ] && [ -d "$root/temp/dispatch-review-read.preexisting" ] || exit 1
  echo "PASS host residue $case_name"
done
