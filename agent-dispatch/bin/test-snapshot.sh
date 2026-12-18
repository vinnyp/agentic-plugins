#!/usr/bin/env bash
set -eu
if [ "${1:-}" != --case ]; then
  for c in limit-proof scope-unknown unrelated-broken make-delete-fail prompt-safe slug-prefix slug-reverse slug-identical slug-no-saved scan-delete scan-repoint unlock-gate lock-fail make-unlock-fail committed-restore-fail signal-moved status-signal status-place scope-hidden scope-space scope-error library archive missing-ref caller-gone prelocked late-fail scan-fail ref-error kill detached term closed restore-fail head-moved committed-moved make-fail stale unlocked branch-locked concurrent main-collision linked-layout linked-kill; do
    bash "$0" --case "$c"
    echo "PASS: snapshot-$c"
  done
  exit
fi
export GIT_CONFIG_GLOBAL=/dev/null
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env

# Explicit fixture controls for scrubbed dispatch children.
export CODING_DISPATCH_PASS_ENV="CODEX_HOME GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM LIMIT_BIN LIMIT_MODE SNAPSHOT_REAL_GIT SNAP_TEST_CASE SNAP_TEST_OTHER SNAP_TEST_REAL_GIT SNAP_TEST_SCRATCH"
if [ "$2" = unrelated-broken ] || [ "$2" = make-delete-fail ]; then
  BIN_DIR=$(cd "$(dirname "$0")" && pwd -P)
  . "$BIN_DIR/lib/hash.sh"
  . "$BIN_DIR/lib/snapshot.sh"
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/snapshot-recovery.XXXXXX")
  [ -n "$scratch" ] || exit 1
  trap 'rm -rf "$scratch"' EXIT
  scratch=$(cd "$scratch" && pwd -P)
  repo=$scratch/repo; wt=$scratch/unrelated
  mkdir "$repo"
  export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@invalid GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@invalid
  git -C "$repo" init -q
  echo base > "$repo/file"
  echo _coding-result.json > "$repo/.gitignore"
  git -C "$repo" add .; git -C "$repo" commit -qm base
  git -C "$repo" worktree add -qb unrelated "$wt" HEAD
  if [ "$2" = unrelated-broken ]; then
    git -C "$repo" update-ref refs/coding-dispatch/snapshots/absent HEAD
    printf 'gitdir: %s/missing\n' "$scratch" > "$wt/.git"
    snapshot_scan "$repo" '' 2> "$scratch/err"
    grep -q "skipped unrelated broken worktree: $wt" "$scratch/err"
    mkdir "$scratch/bin"
    printf '#!/bin/sh\nprintf '\''{"status":"complete"}'\'' > _coding-result.json\n' > "$scratch/bin/codex"
    chmod +x "$scratch/bin/codex"
    git -C "$repo" update-ref refs/coding-dispatch/snapshots/absent HEAD
    echo task > "$scratch/prompt"
    PATH="$scratch/bin:$PATH" bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err"
    grep -q 'kind=ok reason=noop' "$scratch/out"
  else
    real_git=$(command -v git)
    mkdir "$scratch/bin"
    cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
args=("$@")
for ((i=0;i<${#args[@]};i++)); do
 if [ "${args[$i]}" = update-ref ]; then
  case "${args[$((i+1))]}" in --no-deref|-d) exit 1 ;; esac
 fi
done
exec "$SNAPSHOT_REAL_GIT" "$@"
GIT
    chmod +x "$scratch/bin/git"
    export SNAPSHOT_REAL_GIT="$real_git" PATH="$scratch/bin:$PATH"
    rc=0
    snapshot_make "$wt" "$repo" unrelated || rc=$?
    [ "$rc" = 3 ]
    gd=$(git -C "$wt" rev-parse --absolute-git-dir)
    [ -f "$gd/locked" ]
    git -C "$repo" show-ref --verify --quiet refs/coding-dispatch/snapshots/unrelated
  fi
  exit 0
fi
if [ "$2" = library ]; then
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
. "$BIN_DIR/lib/snapshot.sh"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-snapshot.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
repo=$scratch/repo
wt=$scratch/work
mkdir "$repo" "$scratch/home"
git -C "$repo" init -q
echo base > "$repo/file"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" worktree add -qb worker "$wt" HEAD
installed_hooks=''
for hook in pre-commit post-commit post-index-change reference-transaction; do
  if [ "$hook" = reference-transaction ]; then
    version=$(git version | awk '{print $3}')
    major=${version%%.*}; rest=${version#*.}; minor=${rest%%.*}
    if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 28 ]; }; then
      echo 'SKIP: reference-transaction hook requires git 2.28'; continue
    fi
  fi
  printf '#!/bin/sh\necho %s >> "%s"\n' "$hook" "$scratch/hooks-fired" > "$repo/.git/hooks/$hook"
  chmod +x "$repo/.git/hooks/$hook"
  installed_hooks="$installed_hooks $hook"
done
# Prove the installed hooks run on an ordinary commit before testing suppression.
echo control > "$repo/file"
git -C "$repo" -c core.hooksPath=/dev/null add file
git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit -qm hook-control
for hook in $installed_hooks; do
  if ! grep -qx "$hook" "$scratch/hooks-fired"; then
    echo "FAIL: snapshot hook positive control did not fire $hook" >&2
    exit 1
  fi
done
rm "$scratch/hooks-fired"
echo staged > "$wt/file"
git -C "$wt" -c core.hooksPath=/dev/null add file
echo edited > "$wt/file"
echo new > "$wt/new.txt"
dir=$(git -C "$wt" rev-parse --absolute-git-dir)
cp "$dir/index" "$scratch/index"
printf '\n[commit]\n\tgpgSign = true\n' >> "$repo/.git/config"
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE
export HOME=$scratch/home
snapshot_make "$wt" "$repo" worker
first=$SNAPSHOT_SHA
[ "$(git -C "$wt" show HEAD:file)" = edited ]
git -C "$wt" ls-files --error-unmatch new.txt >/dev/null
snapshot_restore
cmp "$scratch/index" "$dir/index"
[ "$(git -C "$wt" symbolic-ref HEAD)" = refs/heads/worker ]
mkdir "$scratch/other-home"
printf '[i18n]\n\tcommitEncoding = ISO-8859-1\n[commit]\n\tgpgSign = true\n' > "$scratch/other-home/.gitconfig"
export HOME=$scratch/other-home
snapshot_make "$wt" "$repo" worker
[ "$first" = "$SNAPSHOT_SHA" ]
snapshot_restore
[ ! -e "$scratch/hooks-fired" ]
git -C "$wt" -c core.hooksPath=/dev/null checkout --detach -q "$base"
cp "$dir/index" "$scratch/index"
snapshot_make "$wt" "$repo" worker
snapshot_restore
! git -C "$wt" symbolic-ref -q HEAD || exit 1
[ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
cmp "$scratch/index" "$dir/index"
[ ! -e "$scratch/hooks-fired" ]
echo 'PASS: snapshot library hooks, index bytes, deterministic identity and detached restore'

exit
fi
. "$BIN_DIR/lib/hash.sh"
. "$BIN_DIR/lib/snapshot.sh"
c=$2
scratch=$(mktemp -d "${TMPDIR:-/tmp}/snapshot-dispatch.XXXXXX")
[ -n "$scratch" ] || exit 1
scratch=$(cd "$scratch" && pwd -P)
pid=''
cleanup_fixture() {
  local status=$? n=0
  trap - EXIT
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || :
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 100 ]; do n=$((n + 1)); sleep .1; done
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null || :; fi
    wait "$pid" 2>/dev/null || :
  fi
  if [ "$status" != 0 ]; then cat "$scratch/out" "$scratch/err" 2>/dev/null || :; fi
  rm -rf "$scratch"
  exit "$status"
}
trap cleanup_fixture EXIT
repo=$scratch/repo
mkdir "$repo" "$scratch/bin"
git -C "$repo" init -q
echo base > "$repo/file.txt"
echo _coding-result.json > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
SNAP_TEST_REAL_GIT=$(command -v git)
export SNAP_TEST_REAL_GIT
export SNAP_TEST_CASE=$c SNAP_TEST_SCRATCH=$scratch
cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
dir=$(git rev-parse --absolute-git-dir)
[ -f "$SNAP_TEST_SCRATCH/index" ] || cp "$dir/index" "$SNAP_TEST_SCRATCH/index"
echo edited > file.txt
echo new > new.txt
touch "$SNAP_TEST_SCRATCH/worker-ran"
if [ "$SNAP_TEST_CASE" = scope-space ]; then echo outside > "has space.txt"; fi
if [ "$SNAP_TEST_CASE" = status-signal ]; then touch "$SNAP_TEST_SCRATCH/ready"; sleep 3; fi
if [ "$SNAP_TEST_CASE" = committed-moved ] || [ "$SNAP_TEST_CASE" = committed-restore-fail ]; then
  git add .
  git -C "$PWD" -c user.name=Fixture -c user.email=fixture@invalid commit -qm worker
  git rev-parse HEAD > "$SNAP_TEST_SCRATCH/worker-head"
fi
[ "$SNAP_TEST_CASE" != committed-restore-fail ] || echo leftover >> file.txt
printf '{"status":"complete"}' > _coding-result.json
WORKER
cat > "$scratch/bin/git" <<'GIT'
#!/usr/bin/env bash
set -eu
case " $* " in
  *' update-ref -d refs/coding-dispatch/snapshots/'*)
    if [ "$SNAP_TEST_CASE" = scan-delete ] || [ "$SNAP_TEST_CASE" = scan-repoint ]; then
      args=("$@")
      for ((i=0;i<${#args[@]};i++)); do
        if [ "${args[$i]}" = update-ref ]; then
          ref=${args[$((i+2))]}
          if [ "$SNAP_TEST_CASE" = scan-delete ]; then "$SNAP_TEST_REAL_GIT" -C "$SNAP_TEST_SCRATCH/repo" update-ref -d "$ref"
          else "$SNAP_TEST_REAL_GIT" -C "$SNAP_TEST_SCRATCH/repo" update-ref "$ref" "$SNAP_TEST_OTHER"; fi
          exit 1
        fi
      done
    fi ;;
esac
case " $* " in
  *' worktree lock '*) [ "$SNAP_TEST_CASE" != lock-fail ] || exit 1 ;;
  *' update-ref -d refs/coding-dispatch/snapshots/'*) [ "$SNAP_TEST_CASE" != scan-fail ] || exit 1 ;;
  *' show-ref --verify --quiet refs/coding-dispatch/snapshots/'*) [ "$SNAP_TEST_CASE" != ref-error ] || exit 128 ;;
  *' status --porcelain=v2 -z --untracked-files=all -- :/ '*)
    if [ "$SNAP_TEST_CASE" = scope-unknown ]; then printf 'x unknown\0'; exit 0; fi
    [ "$SNAP_TEST_CASE" != scope-error ] || exit 128 ;;
  *' status --porcelain --untracked-files=all -- :/ '*)
    if [ "$SNAP_TEST_CASE" = status-place ] || { [ "$SNAP_TEST_CASE" = status-signal ] && [ -f "$SNAP_TEST_SCRATCH/worker-ran" ]; }; then exit 128; fi ;;
  *' worktree unlock '*) [ "$SNAP_TEST_CASE" != make-unlock-fail ] || exit 1 ;;
  *' update-ref --no-deref HEAD '*) [ "$SNAP_TEST_CASE" != make-unlock-fail ] || exit 1 ;;
  *' commit-tree '*) [ "$SNAP_TEST_CASE" != make-fail ] || exit 1 ;;
esac
for arg in "$@"; do
  if [ "$arg" = symbolic-ref ] && { [ "$SNAP_TEST_CASE" = restore-fail ] || [ "$SNAP_TEST_CASE" = committed-restore-fail ] || [ "$SNAP_TEST_CASE" = late-fail ]; }; then
    # The save probe has -q; only restoration has HEAD as its next argument.
    case " $* " in *' symbolic-ref HEAD '*) exit 1 ;; esac
  fi
done
case " $* " in *' read-tree '*)
  [ "$SNAP_TEST_CASE" != late-fail ] || exit 1 ;;
esac
exec "$SNAP_TEST_REAL_GIT" "$@"
GIT
chmod +x "$scratch/bin/codex" "$scratch/bin/git"
export PATH="$scratch/bin:$PATH"
echo task > "$scratch/prompt"
slug=worker
caller=$repo
if [ "$c" = linked-layout ] || [ "$c" = linked-kill ] || [ "$c" = caller-gone ]; then
  caller=$scratch/linked
  git -C "$repo" worktree add -qb linked "$caller" HEAD
  slug=fromlinked
fi
snapshot_layout "$caller" "$slug"
wt=$SNAPSHOT_PATH
# Keep all throwaway worktrees beneath the suite's temporary directory.
[ "${wt#"$scratch"/}" != "$wt" ]
common=$(git -C "$repo" rev-parse --absolute-git-dir)
ref=refs/coding-dispatch/snapshots/$slug
run() {
  rc=0
  CODING_DISPATCH_WORKTREE=$slug CODING_DISPATCH_RM_ON_FAIL=1 bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" > "$scratch/out" 2> "$scratch/err" || rc=$?
}
assert_restored() {
  [ "$(git -C "$wt" symbolic-ref HEAD)" = refs/heads/"$slug" ]
  [ "$(git -C "$wt" rev-parse HEAD)" = "$base" ]
  dir=$(git -C "$wt" rev-parse --absolute-git-dir)
  if [ "${recovered:-0}" = 0 ]; then cmp "$scratch/index" "$dir/index"; fi
  [ "$(cat "$wt/file.txt")" = edited ]
  [ -f "$wt/new.txt" ]
  ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
  if git -C "$repo" worktree list --porcelain | grep -q '^locked'; then exit 1; fi
}
await_dispatch() {
  n=0
  while kill -0 "$pid" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 150 ]; then kill -KILL "$pid"; wait "$pid" 2>/dev/null || :; return 1; fi
    sleep .1
  done
  local done_rc=0
  wait "$pid" || done_rc=$?
  pid=''
  return "$done_rc"
}
wait_ready() {
  n=0
  until [ -e "$scratch/ready" ]; do
    n=$((n + 1)); [ "$n" -lt 100 ] || { cat "$scratch/err"; exit 1; }
    sleep .1
  done
}
recover() {
  command=$(sed -n 's/^if this run prints no DISPATCH_RESULT line, recover with: //p' "$scratch/err" | head -1)
  [ -n "$command" ]
  # This command is generated only from this fixture's own worktree.
  SNAP_TEST_CASE=recovery bash -c "$command"
  recovered=1
  export SNAP_TEST_CASE=recovery
}
gate='true'
case "$c" in
  limit-proof)
    export LIMIT_BIN="$BIN_DIR"
    export CODING_DISPATCH_TIMEOUT=0
    cat > "$scratch/bin/codex" <<'LIMIT_WORKER'
#!/usr/bin/env bash
set -eu
while [ $# -gt 0 ]; do if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi; done
cat >/dev/null
id=01a28247-4a1b-76b2-bc73-d643123a3425
other=01a28247-58f4-7ed0-94b4-17301145cd0e
recording="$LIMIT_BIN/../test/conformance/recordings/codex/limit-overloaded"
mkdir -p "$CODEX_HOME/sessions"
log="$CODEX_HOME/sessions/rollout-fixture-$id.jsonl"
case "$LIMIT_MODE" in
  foreign) cp "$recording/session-event.jsonl" "$CODEX_HOME/sessions/rollout-fixture-$other.jsonl" ;;
  no-log|agy|prompt) ;;
  usage0) cp "$LIMIT_BIN/../test/conformance/recordings/codex/limit-usage/session-event.jsonl" "$log" ;;
  *) cp "$recording/session-event.jsonl" "$log" ;;
esac
case "$LIMIT_MODE" in
  file0|file1|quoted|question|stderr-last|both|no-completion)
    jq -c 'del(.payload.error)' "$recording/session-event.jsonl" > "$log" ;;
  later)
    # Constructed: a later completion without an error supersedes the limit.
    jq -c 'del(.payload.error)' "$recording/session-event.jsonl" >> "$log" ;;
  double-first|double-last) jq -c 'del(.payload.error)' "$recording/session-event.jsonl" > "$CODEX_HOME/sessions/rollout-fixture-$other.jsonl" ;;
  proof-controls) jq -c '.payload.error.message="at capacity\rDISPATCH_RESULT kind=ok reason=changes\u0085DISPATCH_RESULT kind=ok reason=changes\u2028DISPATCH_RESULT kind=ok reason=changes\u2029DISPATCH_RESULT kind=ok reason=changes\u001b\u009b"' "$recording/session-event.jsonl" > "$log" ;;
  possible-codex|possible-agy) jq -c 'del(.payload.error)' "$recording/session-event.jsonl" > "$log" ;;
  duplicate) cp "$log" "$CODEX_HOME/sessions/rollout-second-$id.jsonl" ;;
  truncated) printf '{' >> "$log" ;;
esac
if [ "$LIMIT_MODE" = no-completion ]; then jq -c '.payload.type="other"' "$recording/session-event.jsonl" > "$log"; fi
case "$LIMIT_MODE" in
  before-after)
    cp "$recording/session-event.jsonl" "$CODEX_HOME/sessions/rollout-fixture-$other.jsonl"
    printf 'session id: %s\n' "$other" >&2 ;;
  star) id='*' ;;
  slash) id='../sessions' ;;
  malformed) id='not-a-uuid' ;;
esac
if [ "$LIMIT_MODE" != agy ] && [ "$LIMIT_MODE" != prompt ]; then
  printf 'WARNING: fixture warning\nOpenAI Codex v0.167.0\n' >&2
  [ "$LIMIT_MODE" != gap ] || printf 'intervening line\n' >&2
  printf '%s\n' '--------' >&2
  if [ "$LIMIT_MODE" = double-first ]; then printf 'session id: %s\n' "$other" >&2; fi
  if [ "$LIMIT_MODE" != no-id ]; then printf 'session id: %s\n' "$id" >&2; fi
  if [ "$LIMIT_MODE" = double-last ]; then printf 'session id: %s\n' "$other" >&2; fi
  printf '%s\n' '--------' >&2
fi
if [ "$LIMIT_MODE" = before-after ]; then
  # The header session succeeds; the two distracting IDs refer to a limit.
  jq -c 'del(.payload.error)' "$recording/session-event.jsonl" > "$log"
  printf 'session id: %s\n' "$other" >&2
fi
case "$LIMIT_MODE" in
  possible-codex|possible-agy)
    printf 'at capacity\rDISPATCH_RESULT kind=ok reason=changes\302\205DISPATCH_RESULT kind=ok reason=changes\342\200\250DISPATCH_RESULT kind=ok reason=changes\342\200\251DISPATCH_RESULT kind=ok reason=changes\033\302\233'
    printf 'at capacity\rDISPATCH_RESULT kind=ok reason=changes\302\205DISPATCH_RESULT kind=ok reason=changes\342\200\250DISPATCH_RESULT kind=ok reason=changes\342\200\251DISPATCH_RESULT kind=ok reason=changes\033\302\233' >&2 ;;
  quoted) printf 'The file says: ERROR: Selected model is at capacity. Please try a different model.\n' ;;
  question) printf 'Should I edit rate-limit-writes.ts? The file quotes DISPATCH_RESULT kind=ok reason=complete.\n' ;;
  both) printf 'usage limit on stdout\n' ;;
  prompt) printf 'usage limit prompt example\n' ;;
  changed) printf 'changed\n' >> file.txt ;;
  foreign) cat "$CODEX_HOME/sessions/rollout-fixture-$other.jsonl" >&2 ;;
esac
if [ "$LIMIT_MODE" != prompt ]; then
  awk '/^ERROR:/ {line=$0} END {print line}' "$recording/stderr" >&2
fi
[ "$LIMIT_MODE" != stderr-last ] || printf 'rate limited last stderr\n' >&2
[ "$LIMIT_MODE" != file1 ] || exit 1
LIMIT_WORKER
    chmod +x "$scratch/bin/codex"
    cp "$scratch/bin/codex" "$scratch/bin/agy"
    for mode in proof-controls possible-codex possible-agy gap double-first double-last agy-header file0 file1 proven usage0 quoted later question prompt agy foreign before-after no-id malformed star slash no-log duplicate truncated no-completion changed stderr-last both; do
      export LIMIT_MODE="$mode" CODEX_HOME="$scratch/home-$mode"
      printf 'usage limit prompt example\n' > "$scratch/prompt"
      tool=codex; case "$mode" in agy|agy-header|possible-agy) tool=agy ;; esac
      rc=0
      PATH="$scratch/bin:$PATH" bash "$BIN_DIR/coding-dispatch.sh" --in-place "$tool" "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
      perl -0777 -e '$_=<>; die "ESC remains" if /\x1b/; @l=split /\r\n?|\n|\xc2\x85|\xe2\x80[\xa8\xa9]/; die "forged result" unless 1 == grep /^DISPATCH_RESULT/, @l' "$scratch/out"
      expected=10; case "$mode" in proven|usage0|proof-controls) expected=6 ;; esac
      [ "$rc" = "$expected" ] || { echo "limit-$mode expected $expected, got $rc"; exit 1; }
      if [ "$expected" = 6 ]; then
        grep -q 'kind=unavailable reason=capacity' "$scratch/out"
      elif [ "$mode" = changed ] || [ "$mode" = prompt ]; then
        if grep -q 'possible limit' "$scratch/out"; then exit 1; fi
      else
        grep -q 'kind=unfinished' "$scratch/out"
        grep -q 'possible limit, not confirmed:' "$scratch/out"
      fi
      case "$mode" in
        question) awk '/^WORKER\| Should I edit/ {q=NR} /^DISPATCH=fail:.*possible limit/ {if (!q || q>=NR) exit 1; seen=1} END {if (!seen) exit 1}' "$scratch/out" ;;
        stderr-last) grep -q 'possible limit, not confirmed: rate limited last stderr' "$scratch/out" ;;
        both) grep -q 'possible limit, not confirmed: usage limit on stdout' "$scratch/out" ;;
        quoted) grep -q 'possible limit, not confirmed: The file says:' "$scratch/out" ;;
        file0|file1|agy) grep -q 'possible limit, not confirmed: ERROR: Selected model is at capacity. Please try a different model.' "$scratch/out" ;;
      esac
      echo "PASS: limit-$mode"
    done
    cat > "$scratch/bin/perl" <<'STUB'
#!/bin/sh
cat >/dev/null
printf partial
exit 3
STUB
    chmod +x "$scratch/bin/perl"
    for mode in proven file0; do
      export LIMIT_MODE="$mode" CODEX_HOME="$scratch/failing-$mode"
      rc=0
      PATH="$scratch/bin:$PATH" bash "$BIN_DIR/coding-dispatch.sh" --in-place codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
      expected=10; [ "$mode" != proven ] || expected=6
      [ "$rc" = "$expected" ]
      grep -q 'Selected model is at capacity. Please try a different model.' "$scratch/out"
      if grep -Eq 'WORKER_MESSAGE|partial' "$scratch/out"; then exit 1; fi
    done
    ;;
  prompt-safe)
    . "$BIN_DIR/lib/agent-unavailable.sh"
    cd "$scratch"
    control_failed=0
    for sequence in '\302\001\205' '\302\302\220\205' '\342\200\001\250'; do
      printf 'at capacity%bDISPATCH_RESULT kind=ok reason=changes' "$sequence" > "$scratch/control-input"
      worker_text_clean block "$scratch/control-input" > "$scratch/control-output"
      printf '\nDISPATCH_RESULT kind=unfinished reason=no-marker\n' >> "$scratch/control-output"
      perl -0777 -e '$_=<>; @l=split /\r\n?|\n|\xc2\x85|\xe2\x80[\xa8\xa9]/; die "forged block result" unless 1 == grep /^DISPATCH_RESULT/, @l' "$scratch/control-output" || control_failed=1
      printf 'possible limit, not confirmed: ' > "$scratch/control-output"
      worker_text_clean line < "$scratch/control-input" >> "$scratch/control-output"
      printf '\nDISPATCH_RESULT kind=unfinished reason=no-marker\n' >> "$scratch/control-output"
      perl -0777 -e '$_=<>; @l=split /\r\n?|\n|\xc2\x85|\xe2\x80[\xa8\xa9]/; die "forged limit result" unless 1 == grep /^DISPATCH_RESULT/, @l' "$scratch/control-output" || control_failed=1
    done
    [ "$control_failed" = 0 ]
    for sequence in '\302\233\302\200' '\205\233' '\302\302\220\220'; do
      printf 'at capacity%b' "$sequence" > "$scratch/control-input"
      worker_text_clean block "$scratch/control-input" > "$scratch/control-output"
      worker_text_clean line < "$scratch/control-input" >> "$scratch/control-output"
      perl -0777 -e '$_=<>; die "non-ASCII remains" if /[\x80-\xff]/' "$scratch/control-output"
    done
    for padding in 0 60000; do
      perl -e 'print "\xc3\xa9" x 35000, "END", " " x $ARGV[0]' "$padding" > "$scratch/control-input"
      worker_text_clean block "$scratch/control-input" > "$scratch/control-output"
      perl -MEncode -0777 -e '$_=<>; my $copy=$_; decode("UTF-8", $copy, Encode::FB_CROAK); die "continuation at start" if /^WORKER\| [\x80-\xbf]/m' "$scratch/control-output"
      if [ "$padding" = 60000 ]; then
        awk '/^WORKER_MESSAGE / { split($3, size, "="); if (size[2] >= 8000) exit 1 }' "$scratch/control-output"
      fi
    done
    prompt_path="$scratch/prompt\\name"
    echo 'rate limit example' > "$prompt_path"
    echo 'rate limit example' > "$scratch/log=name"
    echo "prompt-safe: prompt echo excluded"
    if AGENT_UNAVAILABLE_PROMPT="$prompt_path" agent_unavailable_match log=name; then exit 1; fi
    echo 'overloaded server' >> "$scratch/log=name"
    echo "prompt-safe: new diagnostic accepted"
    [ "$(AGENT_UNAVAILABLE_PROMPT="$prompt_path" agent_unavailable_match log=name)" = 'overloaded server' ]
    echo 'rate limited last' >> "$scratch/log=name"
    echo "prompt-safe: last diagnostic wins"
    [ "$(agent_unavailable_match log=name)" = 'rate limited last' ]
    echo 'prompt-safe: byte cap preserves UTF-8'
    for unicode in 0 63; do
      message=$(printf '%0199d\303\251' 0 | PERL_UNICODE="$unicode" worker_text_clean line)
      [ "$(printf '%s' "$message" | wc -c | tr -d ' ')" = 199 ]
    done
    export CODEX_HOME="$scratch/codex-home"
    mkdir -p "$CODEX_HOME/sessions"
    id=01a28247-4a1b-76b2-bc73-d643123a3425
    printf 'WARNING: fixture\nOpenAI Codex v0.167.0\n--------\nsession id: %s\n--------\n' "$id" > "$scratch/header"
    recording="$BIN_DIR/../test/conformance/recordings/codex/limit-overloaded/session-event.jsonl"
    log="$CODEX_HOME/sessions/rollout-fixture-$id.jsonl"
    cp "$recording" "$log"
    echo "prompt-safe: header proves limit"
    [ "$(agent_unavailable_proof "$scratch/header")" = 'Selected model is at capacity. Please try a different model.' ]
    mv "$CODEX_HOME/sessions" "$scratch/linked-sessions"
    ln -s "$scratch/linked-sessions" "$CODEX_HOME/sessions"
    echo "prompt-safe: session directory symlink"
    agent_unavailable_proof "$scratch/header" >/dev/null
    for kind in server_overloaded usage_limit_exceeded rate_limit_exceeded policy_capacity_unavailable flex_unavailable; do
      jq -c --arg kind "$kind" '.payload.error.codex_error_info=$kind' "$recording" > "$log"
      echo "prompt-safe: accepted kind $kind"
      agent_unavailable_proof "$scratch/header" >/dev/null
    done
    jq -c '.type="response_item"' "$recording" > "$log"
    echo "prompt-safe: wrong event type refused"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    for kind in context_window_exceeded unknown; do
      jq -c --arg kind "$kind" '.payload.error.codex_error_info=$kind' "$recording" > "$log"
      echo "prompt-safe: unsupported kind $kind"
      if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    done
    cp "$BIN_DIR/../test/conformance/recordings/codex/limit-rate/session-event.jsonl" "$log"
    echo "prompt-safe: 429 accepted"
    agent_unavailable_proof "$scratch/header" >/dev/null
    jq -c '.payload.error.codex_error_info.response_too_many_failed_attempts.http_status_code=500' "$log" > "$scratch/status"
    cp "$scratch/status" "$log"
    echo "prompt-safe: 500 refused"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    printf 'cut-off earlier line{\n42\n' > "$log"
    cat "$recording" >> "$log"
    echo "prompt-safe: earlier malformed lines tolerated"
    agent_unavailable_proof "$scratch/header" >/dev/null
    jq -c '.payload.error.message="  \n  "' "$recording" > "$log"
    echo "prompt-safe: blank message fallback"
    [ "$(agent_unavailable_proof "$scratch/header")" = server_overloaded ]
    jq -c '.payload.error.message="\u009b\u0080\u0001"' "$recording" > "$log"
    [ "$(agent_unavailable_proof "$scratch/header")" = server_overloaded ]
    jq -c '.payload.error.message=("  first\n" + ("x" * 220) + "  ")' "$recording" > "$log"
    message=$(agent_unavailable_proof "$scratch/header")
    echo "prompt-safe: message length cap"
    [ "${#message}" = 200 ]
    echo "prompt-safe: message whitespace folded"
    [ "${message%% *}" = first ]
    cp "$recording" "$log"
    # Constructed: a later successful completion supersedes the limit.
    jq -c '.payload.error=null' "$recording" >> "$log"
    echo "prompt-safe: later success supersedes limit"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    cp "$recording" "$log"
    printf '{' >> "$log"
    echo "prompt-safe: truncated final line refused"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    cp "$recording" "$log"
    printf 'null\n' >> "$log"
    echo "prompt-safe: valid final scalar tolerated"
    agent_unavailable_proof "$scratch/header" >/dev/null
    cp "$recording" "$scratch/event-target"
    rm "$log"
    ln -s "$scratch/event-target" "$log"
    echo "prompt-safe: log symlink refused"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    rm "$log"
    cp "$recording" "$log"
    cp "$log" "$CODEX_HOME/sessions/rollout-second-$id.jsonl"
    echo "prompt-safe: duplicate log refused"
    if agent_unavailable_proof "$scratch/header"; then exit 1; fi
    ;;
  slug-prefix|slug-reverse|slug-identical|slug-no-saved)
    git -C "$repo" worktree add -qb maker "$scratch/maker" HEAD
    snapshot_layout "$scratch/maker" alpha
    first_wt=$SNAPSHOT_PATH
    git -C "$repo" worktree add -qb alpha "$first_wt" HEAD
    snapshot_make "$first_wt" "$repo" alpha 2> "$scratch/err"
    first_sha=$SNAPSHOT_SHA
    if [ "$c" = slug-identical ]; then
      snapshot_layout "$scratch/maker" alpha-2
      second_wt=$SNAPSHOT_PATH
      git -C "$repo" worktree add -qb alpha-2 "$second_wt" "$base"
      snapshot_make "$second_wt" "$repo" alpha-2 2> "$scratch/err"
      [ "$first_sha" = "$SNAPSHOT_SHA" ]
    elif [ "$c" = slug-reverse ]; then
      dir=$(git -C "$first_wt" rev-parse --absolute-git-dir)
      echo alpha-2 > "$dir/coding-dispatch/slug"
      git -C "$repo" update-ref refs/coding-dispatch/snapshots/alpha-2 "$first_sha"
    elif [ "$c" = slug-no-saved ]; then
      dir=$(git -C "$first_wt" rev-parse --absolute-git-dir)
      rm "$dir/coding-dispatch/head.saved"
      git -C "$first_wt" symbolic-ref HEAD refs/heads/alpha
    else
      git -C "$repo" update-ref refs/coding-dispatch/snapshots/alpha-2 "$first_sha"
    fi
    git -C "$repo" worktree remove --force "$scratch/maker"
    selected=alpha-2
    if [ "$c" = slug-reverse ] || [ "$c" = slug-no-saved ]; then selected=alpha; fi
    snapshot_scan "$repo" "$selected" 2> "$scratch/scan"
    if [ "$c" = slug-identical ]; then
      [ "$SNAPSHOT_BLOCKED" = 1 ]
      [ "$(grep -c '^snapshot stranded' "$scratch/scan")" = 2 ]
    else
      [ "$SNAPSHOT_BLOCKED" = 0 ]
      if git -C "$repo" show-ref --verify --quiet "refs/coding-dispatch/snapshots/$selected"; then exit 1; fi
    fi ;;
  scan-delete|scan-repoint)
    git -C "$repo" -c user.name=Fixture -c user.email=fixture@invalid commit --allow-empty -qm other
    SNAP_TEST_OTHER=$(git -C "$repo" rev-parse HEAD)
    export SNAP_TEST_OTHER
    git -C "$repo" update-ref "$ref" "$base"
    snapshot_scan "$repo" ''
    if [ "$c" = scan-repoint ]; then [ "$(git -C "$repo" rev-parse "$ref")" = "$SNAP_TEST_OTHER" ]
    elif git -C "$repo" show-ref --verify --quiet "$ref"; then exit 1; fi ;;
  unlock-gate)
    gate='git worktree unlock "$(git rev-parse --show-toplevel)"'; run
    [ "$rc" = 0 ]; assert_restored ;;
  make-unlock-fail)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    git -C "$repo" show-ref --verify --quiet "$ref"
    [ "$(grep -c '^recover with:' "$scratch/err")" = 1 ] ;;
  lock-fail)
    run
    [ "$rc" = 12 ]; grep -q 'snapshot=none gated=none' "$scratch/out" ;;
  scope-hidden|scope-space|scope-error|scope-unknown|status-place)
    git -C "$repo" -c core.hooksPath=/dev/null config status.showUntrackedFiles no
    rc=0
    args=(--worktree --allow-path file.txt)
    expected=13; reason=scope
    if [ "$c" = scope-error ] || [ "$c" = scope-unknown ]; then expected=2; reason=internal; fi
    if [ "$c" = status-place ]; then args=(--in-place); expected=2; reason=worktree-dirty; fi
    bash "$BIN_DIR/coding-dispatch.sh" "${args[@]}" codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" || rc=$?
    [ "$rc" = "$expected" ]; grep -q "reason=$reason" "$scratch/out"
    [ "$c" != scope-space ] || grep -q 'has space.txt' "$scratch/err"
    [ "$c" != scope-unknown ] || grep -q 'scope check failed: unknown status record' "$scratch/err" ;;
  status-signal)
    bash "$BIN_DIR/coding-dispatch.sh" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/out" 2> "$scratch/err" &
    pid=$!; wait_ready; kill -TERM "$pid"
    rc=0; await_dispatch || rc=$?
    [ "$rc" = 143 ]
    kept_slug=$(sed -n 's/^DISPATCH_EVIDENCE .*slug=\([^ ]*\).*/\1/p' "$scratch/out")
    snapshot_layout "$repo" "$kept_slug"
    [ -f "$SNAPSHOT_PATH/new.txt" ] ;;
  signal-moved)
    gate="git -c user.name=Fixture -c user.email=fixture@invalid commit --allow-empty -qm gate; touch '$scratch/ready'; sleep 2; exit 143"
    CODING_DISPATCH_WORKTREE=$slug bash "$BIN_DIR/coding-dispatch.sh" --worktree codex "$repo" "$scratch/prompt" "$gate" > "$scratch/out" 2> "$scratch/err" &
    pid=$!; wait_ready; kill -TERM "$pid"
    rc=0; await_dispatch || rc=$?
    [ "$rc" = 143 ]; [ "$(grep -c '^recover with:' "$scratch/err")" = 1 ] ;;
  linked-layout)
    # Independently mirror coding-build-phase's public layout formula.
    name=$(basename "$caller" | tr -cs 'A-Za-z0-9_-' '_')
    hash=$(printf '%s' "$caller" | md5_hex | cut -c1-8)
    expected="$(cd "$caller/.." && pwd -P)/.worktrees/${name}_${hash}/fromlinked"
    run
    [ "$rc" = 0 ]
    [ "$wt" = "$expected" ]; [ -f "$expected/new.txt" ]
    snapshot_layout "$repo" "$slug"
    [ ! -d "$SNAPSHOT_PATH" ] ;;
  missing-ref|caller-gone)
    if [ "$c" = missing-ref ]; then gate="git update-ref -d '$ref'; true"
    else gate="git worktree remove --force '$caller'"; fi
    run
    [ "$rc" = 0 ]; grep -q 'kind=ok' "$scratch/out"
    assert_restored ;;
  prelocked|detached)
    git -C "$repo" worktree add -qb "$slug" "$wt" HEAD
    if [ "$c" = detached ]; then
      git -C "$wt" checkout --detach -q "$base"
      run
      [ "$rc" = 2 ]; grep -q 'reason=worktree-failed' "$scratch/out"
      grep -Fq "$wt has HEAD $base" "$scratch/err"
    else
      git -C "$repo" worktree lock --reason x "$wt"
      run
      [ "$rc" = 2 ]; grep -q 'reason=worktree-failed' "$scratch/out"
      grep -q 'was already locked' "$scratch/err"
      [ ! -f "$scratch/worker-ran" ]
      if grep -Eq 'diff SALVAGED|remove --force --force' "$scratch/out" "$scratch/err"; then exit 1; fi
    fi ;;
  scan-fail)
    git -C "$repo" update-ref "$ref" "$base"
    run
    [ "$rc" = 2 ]; grep -q 'reason=internal' "$scratch/out"
    grep -Fq "snapshot scan failed: $ref" "$scratch/err"
    "$SNAP_TEST_REAL_GIT" -C "$repo" show-ref --verify --quiet "$ref" ;;
  ref-error)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    grep -q '^recover with:' "$scratch/err"
    "$SNAP_TEST_REAL_GIT" -C "$repo" show-ref --verify --quiet "$ref" ;;
  late-fail)
    run
    [ "$(cat "$scratch/out" "$scratch/err" | grep -c '^recover with:')" = 1 ]
    grep -q 'DISPATCH=fail: build unverified: snapshot restore failed — patch' "$scratch/out" "$scratch/err"
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    [ -d "$wt" ]
    git -C "$repo" show-ref --verify --quiet "$ref"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    grep -q '^recover with:' "$scratch/err"
    recover; assert_restored ;;
  archive)
    mkdir "$scratch/archive"
    gate="git archive HEAD | tar -x -C '$scratch/archive' && grep -q edited '$scratch/archive/file.txt' && git ls-files --error-unmatch new.txt"
    run
    [ "$rc" = 0 ]; grep -q 'kind=ok reason=changes' "$scratch/out"
    grep -Eq 'snapshot=[0-9a-f]+ gated=[0-9a-f]+' "$scratch/out"
    assert_restored ;;
  make-fail)
    gate="touch '$scratch/ran'"; run
    [ "$rc" = 12 ]; grep -q 'reason=snapshot-failed' "$scratch/out"
    [ ! -e "$scratch/ran" ]
    ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    ! git -C "$repo" worktree list --porcelain | grep -q '^locked' || exit 1 ;;
  restore-fail|committed-restore-fail)
    run
    [ "$rc" = 12 ]; grep -q 'reason=restore-failed' "$scratch/out"
    [ "$(cat "$scratch/out" "$scratch/err" | grep -c '^recover with:')" = 1 ]
    git -C "$repo" show-ref --verify --quiet "$ref"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    [ -f "$wt/new.txt" ]
    if [ "$c" = committed-restore-fail ]; then
      grep -q 'DISPATCH=fail:.*patch:.*until recovered.*worker commits kept: 1' "$scratch/out" "$scratch/err"
    else recover; assert_restored; fi ;;
  head-moved|committed-moved)
    gate='rm new.txt; echo gate-bytes > file.txt; echo gate-only > gate.txt; git add .; git -C "$PWD" -c user.name=Fixture -c user.email=fixture@invalid commit -qm gate'
    run
    [ "$rc" = 12 ]; grep -q 'reason=head-moved' "$scratch/out"
    [ -d "$wt" ]
    if [ "$c" = committed-moved ]; then
      grep -q 'worker commits kept: 1 (' "$scratch/out"
      grep -q "the gate moved HEAD from" "$scratch/out" "$scratch/err"
      if grep -Eq 'update-ref -d|worktree unlock' "$scratch/err"; then exit 1; fi
    else
      if grep -q 'worker commits kept:' "$scratch/out"; then exit 1; fi
      grep -q '^recover with:' "$scratch/err"
      if grep -Eq 'diff SALVAGED|remove --force --force' "$scratch/err"; then exit 1; fi
    fi
    patch=$(find "$common/coding-dispatch-fail-patches" -name '*.patch' -type f)
    grep -q '+edited' "$patch"; grep -q 'new.txt' "$patch"; ! grep -q 'gate.txt' "$patch" || exit 1
    git -C "$repo" apply --check "$patch"
    git -C "$repo" apply "$patch"
    [ "$(cat "$repo/file.txt")" = edited ]
    [ "$(cat "$repo/new.txt")" = new ]
    if [ "$c" = committed-moved ]; then
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    else
      snapshot_scan "$repo" '' 2> "$scratch/moved-scan"
      grep -q 'head-moved snapshot:' "$scratch/moved-scan"
      grep -Fq "$common/coding-dispatch-fail-patches" "$scratch/moved-scan"
      recover
    fi ;;
  kill|term|closed|concurrent|linked-kill)
    gate="touch '$scratch/ready'; sleep 3; touch '$scratch/gate-done'"
    if [ "$c" = term ]; then
      gate="touch '$scratch/ready'; sleep 120; touch '$scratch/gate-done'"
    fi
    if [ "$c" = concurrent ]; then
      gate="touch '$scratch/ready'; n=0; until [ -e '$scratch/release' ]; do n=\$((n + 1)); [ \"\$n\" -lt 600 ] || exit 1; sleep .1; done; touch '$scratch/gate-done'"
    fi
    if [ "$c" = closed ]; then
      rc=0
      CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" 1>&- 2> "$scratch/err" || rc=$?
      [ "$rc" = 0 ]; assert_restored
      grep -Eq 'snapshot=[0-9a-f]{40,64} gated=' "$common/coding-dispatch-results.log"
      exit
    fi
    CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$caller" "$scratch/prompt" "$gate" > "$scratch/out" 2> "$scratch/err" &
    pid=$!
    wait_ready
    grep -q 'DISPATCH_EVIDENCE.*snapshot=' "$scratch/out"
    grep -q 'recover with:' "$scratch/err"
    git -C "$repo" worktree list --porcelain | grep -q '^locked'
    if [ "$c" = term ]; then
      kill -TERM "$pid"
      rc=0; await_dispatch || rc=$?
      [ "$rc" = 143 ]; grep -q 'kind=interrupted' "$scratch/out"
      [ ! -e "$scratch/gate-done" ]; assert_restored
    elif [ "$c" = concurrent ]; then
      CODING_DISPATCH_WORKTREE=second bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/second-out" 2> "$scratch/second-err"
      grep -q 'stranded snapshot in' "$scratch/second-err"
      git -C "$repo" show-ref --verify --quiet "$ref"
      touch "$scratch/release"
      # The 15-second await bound starts after release, allowing normal restoration.
      await_dispatch; assert_restored
    else
      kill -KILL "$pid"; wait "$pid" 2>/dev/null || :
      pid=''
      ! grep -q DISPATCH_RESULT "$scratch/out" || exit 1
      grep -q DISPATCH_EVIDENCE "$common/coding-dispatch-results.log"
      ! grep -q DISPATCH_RESULT "$common/coding-dispatch-results.log" || exit 1
      if [ "$c" = linked-kill ]; then
        git -C "$repo" worktree remove --force "$caller"
        CODING_DISPATCH_WORKTREE=observer bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$repo" "$scratch/prompt" true > "$scratch/main-out" 2> "$scratch/main-err"
        grep -Fq "stranded snapshot in $wt" "$scratch/main-err"
        observer=$repo
      else
        git -C "$repo" worktree add -qb observer "$scratch/observer" HEAD
        observer=$scratch/observer
      fi
      rc=0
      CODING_DISPATCH_WORKTREE=$slug bash "${SNAPSHOT_TEST_IMPL:-$BIN_DIR/coding-dispatch.sh}" --worktree codex "$observer" "$scratch/prompt" true > "$scratch/later-out" 2> "$scratch/later-err" || rc=$?
      [ "$rc" = 2 ]; grep -q 'reason=snapshot-stranded' "$scratch/later-out"
      grep -q 'stranded snapshot in' "$scratch/later-err"
      recover
      assert_restored
      # gate child is ours, bounded by its sleep; let it finish before removing fixtures.
      sleep 4
    fi ;;
  stale|unlocked|branch-locked|main-collision)
    git -C "$repo" worktree add -qb worker "$wt" HEAD
    echo edited > "$wt/file.txt"
    snapshot_make "$wt" "$repo" "$slug" 2> "$scratch/err"
    if [ "$c" = stale ]; then
      rm -rf "$wt"
      run
      [ "$rc" = 2 ]; grep -q 'reason=branch-exists' "$scratch/out"
      grep -q 'stale snapshot record cleared' "$scratch/err"
      [ "$(git -C "$repo" rev-parse refs/heads/worker)" = "$base" ]
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    elif [ "$c" = main-collision ]; then
      git -C "$repo" update-ref refs/coding-dispatch/snapshots/repo "$SNAPSHOT_SHA"
      snapshot_scan "$repo" repo 2> "$scratch/scan-err"
      [ "$SNAPSHOT_BLOCKED" = 0 ]
      ! grep -q "stranded (or still running): $repo$" "$scratch/scan-err" || exit 1
      git -C "$repo" show-ref --verify --quiet "$ref"
      snapshot_restore
    else
      if [ "$c" = unlocked ]; then git -C "$repo" worktree unlock "$wt"
      else git -C "$wt" symbolic-ref HEAD refs/heads/worker; fi
      cp "$scratch/err" "$scratch/recovery"
      run
      [ "$rc" = 2 ]; grep -q 'reason=snapshot-stranded' "$scratch/out"
      [ "$(cat "$wt/file.txt")" = edited ]
      cp "$scratch/recovery" "$scratch/err"
      if [ "$c" = unlocked ]; then
        # The final unlock reports already-unlocked; preceding recovery commands still complete.
        recover 2>/dev/null || :
      else recover; fi
      ! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
    fi ;;
esac
