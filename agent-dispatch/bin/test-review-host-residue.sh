#!/usr/bin/env bash
# Exercise run-scoped host shims entirely inside owned fixtures.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/review-host-residue.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/shim"
cat > "$scratch/shim/getconf" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  DARWIN_USER_CACHE_DIR) echo "$HOST_FIXTURE/cache" ;;
  DARWIN_USER_TEMP_DIR) echo "$HOST_FIXTURE/temp" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$scratch/shim/getconf"
for case_name in read cache cleaned temp; do
  [ "${1:-all}" = all ] || [ "$1" = "$case_name" ] || continue
  root=$scratch/$case_name
  mkdir -p "$root/bin" "$root/test" "$root/temp" "$root/cache" "$root/runner-temp"
  cp "$here/run-tests.sh" "$root/bin/run-tests.sh"
  cat > "$root/bin/test-a.sh" <<'SUITE'
#!/usr/bin/env bash
set -eu
cache=$(getconf DARWIN_USER_CACHE_DIR)
temp=$(getconf DARWIN_USER_TEMP_DIR)
case "$cache" in "$HOST_FIXTURE/runner-temp/run-tests."*/host-cache) ;; *) echo 'FAIL host shim answer'; exit 1 ;; esac
printf 'cache answer: %s\n' "$cache"
case "$RESIDUE_CASE" in
  cache) [ ! -e "$cache/dispatch-codex-review" ]; mkdir "$cache/dispatch-codex-review" ;;
  cleaned) mkdir -p "$cache/dispatch-codex-review/dispatch-review-wt.x"; rmdir "$cache/dispatch-codex-review/dispatch-review-wt.x" ;;
  temp) mkdir "$temp/dispatch-review-read.x" ;;
esac
SUITE
  rc=0
  HOST_FIXTURE="$root" RESIDUE_CASE="$case_name" PATH="$scratch/shim:$PATH" TMPDIR="$root/runner-temp" RUN_TESTS_KEEP_LOGS=1 \
    bash "$root/bin/run-tests.sh" --only bin/test-a.sh -j 1 --timeout 10 > "$root/out" 2>&1 || rc=$?
  case "$case_name" in
    cache|cleaned|temp)
      kind=cache; [ "$case_name" != temp ] || kind=temp
      [ "$rc" = 1 ] && grep -F "FAIL host codex review $kind reached by a suite:" "$root/out" >/dev/null || {
        cat "$root/out"; echo "FAIL host residue $case_name"; exit 1;
      } ;;
    read) [ "$rc" = 4 ] && ! grep -F 'FAIL host codex review' "$root/out" >/dev/null || {
        cat "$root/out"; echo "FAIL host residue read"; exit 1;
      }
      grep -F 'cache answer:' "$root"/runner-temp/run-tests.*/bin__test-a.sh.log || { echo 'FAIL host residue read answer'; exit 1; } ;;
  esac
  [ -z "$(find "$root/cache" -mindepth 1 -print)" ] &&
    [ -z "$(find "$root/temp" -mindepth 1 -print)" ] || { echo 'FAIL outer host fixture touched'; exit 1; }
  echo "PASS host residue $case_name"
done
