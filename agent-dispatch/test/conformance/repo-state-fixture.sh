# shellcheck shell=bash
# Public-command fixtures; no implementation functions are loaded.
set -euo pipefail
BIN=$IMPL_BIN
TMP=$SCN_TMP
mkdir -p "$TMP/platform/bin" "$TMP/platform/review-cache" "$TMP/platform/user-temp"
export DISPATCH_CODEX_REVIEW_CACHE_DIR="$TMP/platform/review-cache"
export DISPATCH_CODEX_USER_TEMP_DIR="$TMP/platform/user-temp"
printf '#!/usr/bin/env bash\necho Darwin\n' > "$TMP/platform/bin/uname"
printf '#!/usr/bin/env bash\ncase "$1" in DARWIN_USER_TEMP_DIR) echo "%s/platform/user-temp" ;; *) exit 1 ;; esac\n' "$TMP" > "$TMP/platform/bin/getconf"
chmod +x "$TMP/platform/bin/uname" "$TMP/platform/bin/getconf"
export PATH="$TMP/platform/bin:$PATH"
export GIT_CONFIG_GLOBAL="$TMP/global" GIT_CONFIG_NOSYSTEM=1
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
printf '[user]\n name = Fixture\n email = fixture@example.invalid\n' > "$GIT_CONFIG_GLOBAL"
fail() { echo "FAIL: $*" >&2; exit 1; }
rc_is() {
  local want=$1 rc=0
  shift
  "$@" || rc=$?
  [ "$rc" = "$want" ] || fail "expected $want, got $rc: $*"
}
# Use only fixture-owned template content. Hashing the platform's many sample
# hooks in every before/after snapshot adds unrelated work to every case. Hook
# tests install their own payloads, including fixture.sample in hooks-history.
fixture_template="$TMP/template"
mkdir -p "$fixture_template/hooks" "$fixture_template/info"
: > "$fixture_template/info/exclude"
fixture_number=0
# shellcheck disable=SC2120 # Optional repo name is supplied by sourced scenarios.
fixture() {
  fixture_number=$((fixture_number + 1))
  R="$TMP/${1:-repo}.$fixture_number"
  mkdir "$R"
  git -C "$R" init -q --template="$fixture_template" -b main
  git -C "$R" init -q --template="$fixture_template" --bare "$R.git"
  git -C "$R" remote add origin "$R.git"
  git -C "$R" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm initial --allow-empty
  git -C "$R" push -q origin main
}
snap() { "$BIN/repo-state-check" snapshot "$R" "$1"; }
compare() { "$BIN/repo-state-check" compare "$1" "$2" > "$3"; }
check_key() {
  fixture
  snap "$TMP/before"
  git -C "$R" config "$1" "$2"
  snap "$TMP/after"
  rc_is "$3" compare "$TMP/before" "$TMP/after" "$TMP/changes"
}
digest() { shasum -a 256 | cut -d ' ' -f 1; }
