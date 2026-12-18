#!/usr/bin/env bash
set -eu
suite_start=$SECONDS
BIN_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/test-env-reset.sh
. "$BIN_DIR/lib/test-env-reset.sh"
reset_dispatch_env

# Explicit fixture controls for scrubbed dispatch children.
export CODING_DISPATCH_PASS_ENV="CASE_DIR CASE_NAME FIXTURE_IDENTITY GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM REAL_GIT"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shared-config.XXXXXX")
[ -n "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=lib/timeout-bin.sh
. "$BIN_DIR/lib/timeout-bin.sh"
timer=$(dispatch_timeout_bin)
mkdir "$scratch/bin"
cat > "$scratch/bin/codex" <<'WORKER'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  if [ "$1" = -C ]; then cd "$2"; shift 2; else shift; fi
done
cat >/dev/null
touch "$CASE_DIR/worker-ran"
case "$CASE_NAME" in
  replacenested) git update-ref refs/replace/nested/fixture HEAD ;;
  replacechange) git replace -f HEAD HEAD ;;
  replaceadd) git replace HEAD HEAD~1 ;;
  replaceremove) git replace -d HEAD ;;
  replacepack) git pack-refs --all ;;
  submodulechange) git config submodule.fixture.url https://example.invalid/changed ;;
  submoduleremove) git config --unset submodule.fixture.active ;;
  submoduleother) git config submodule.fixture.update none ;;
  globalcredential) git config --global credential.helper fixture ;;
  globalbyte) git config --global "$(printf 'url.https://example.invalid/\377.insteadof')" fixture ;;
  globalquery) git config --global "url.https://example.invalid/?token=SECRET.insteadOf" fixture ;;
  packedfifo) mkfifo "$(git rev-parse --git-common-dir)/packed-refs" ;;
  folderhook) rm "$(git rev-parse --git-common-dir)/hooks/fixture"; ln -s "$CASE_DIR/hooks" "$(git rev-parse --git-common-dir)/hooks/fixture" ;;
  unchangedfolder) echo hook > "$(git rev-parse --git-common-dir)/hooks/new-hook" ;;
  folderattributes) common=$(git rev-parse --git-common-dir); rm "$common/info/attributes"; mkfifo "$CASE_DIR/pipe"; ln -s "$CASE_DIR/pipe" "$common/info/attributes" ;;
  globalurl) git config --global url.https://example.invalid/.insteadOf fixture ;;
  globalmonitor) git config --global core.fsmonitor false ;;
  globalcontrol) git config --global "$(printf 'url.https://example.invalid/\001.insteadof')" fixture ;;
  editorequals) git config core.editor 'PRIVATE=value editor' ;;
  submoduleadd) git config submodule.fixture.url https://example.invalid/repo; git config submodule.fixture.active true ;;
  excludeonly) echo '*.fixture-ignore' >> "$(git rev-parse --git-common-dir)/info/exclude" ;;
  fsmonitor|signalmonitor)
    printf '#!/bin/sh\necho ran > "$CASE_DIR/fsmonitor-ran"\nprintf \"fixture-token\\0\\0\"\n' > "$CASE_DIR/monitor"
    chmod +x "$CASE_DIR/monitor"
    git config core.fsmonitor "$CASE_DIR/monitor"
    if [ "$CASE_NAME" = signalmonitor ]; then kill -TERM "$(cat "$CASE_DIR/dispatch.pid")"; sleep 2; fi ;;
  existingdir) git config user.name hidden-identity ;;
  identity) git config user.name hidden-identity ;;
  noop) git config user.name hidden-identity ;;
  hook|hookalias) echo hook > "$(git rev-parse --git-common-dir)/hooks/new-hook" ;;
  linkattributes|linkexclude)
    common=$(git rev-parse --git-common-dir)
    name=attributes; [ "$CASE_NAME" != linkexclude ] || name=exclude
    mkfifo "$CASE_DIR/pipe"; rm -f "$common/info/$name"
    ln -s "$CASE_DIR/pipe" "$common/info/$name" ;;
  metadatafifo) mkfifo "$(git rev-parse --git-common-dir)/info/attributes" ;;
  fifo) mkfifo "$(git rev-parse --git-common-dir)/hooks/new-fifo" ;;
  worktreeconfig|worktreeexisting) git config --worktree user.name hidden-identity ;;
  externalhook|tildehook) echo changed >> "$CASE_DIR/hooks/fixture" ;;
  commonhook|commonhookplace) echo changed >> "$(git rev-parse --git-common-dir)/team-hooks/fixture" ;;
  controlremote) git config "$(printf 'remote.added\001.url')" https://example.invalid/repo ;;
  signal) git config user.name hidden-identity; kill -TERM "$(cat "$CASE_DIR/dispatch.pid")"; sleep 2 ;;
  global) git config --global user.name hidden-identity ;;
  mode) chmod +x "$(git rev-parse --git-common-dir)/hooks/fixture" ;;
  link) ln -sf "$CASE_DIR/second" "$(git rev-parse --git-common-dir)/hooks/fixture" ;;
  hookspath) git config core.hooksPath "$CASE_DIR/hooks" ;;
  grafts) echo changed > "$(git rev-parse --git-common-dir)/info/grafts" ;;
  shallow) git fetch --depth 1 "$CASE_DIR/remote" ;;
  configfifo) common=$(git rev-parse --git-common-dir); rm "$common/config"; mkfifo "$common/config" ;;
  fail|noopfail|place|branch) git config user.name hidden-identity ;;
  remote) git remote add added "$CASE_DIR/remote" ;;
  credential) git remote set-url existing https://user:hidden-credential@example.invalid/repo ;;
  push|pushgate) git push -u origin HEAD:refs/heads/worker ;;
  editor) git config --global core.editor hidden-identity ;;
  trackedhook|subdirhook) echo edit >> "$(git rev-parse --show-toplevel)/hooks/tracked" ;;
  benignmetadata)
    common=$(git rev-parse --git-common-dir)
    echo '*.fixture-ignore' >> "$common/info/exclude"
    echo '*.fixture-text text' > "$common/info/attributes" ;;
  globalhook) echo edit >> "$CASE_DIR/hooks/fixture" ;;
  corrupt) printf '[broken' > "$(git rev-parse --git-common-dir)/config" ;;
esac
case "$CASE_NAME" in noop|noopfail|noopgatefail|excludeonly) ;; *) echo edit >> file ;; esac
case "$CASE_NAME" in
  commit) git add file; git commit -qm edit ;;
  branch) git checkout -qb other ;;
  fail|noopfail) exit 1 ;;
esac
printf '{"status":"complete"}' > _coding-result.json
WORKER
chmod +x "$scratch/bin/codex"
export PATH="$scratch/bin:$PATH"
run_case() (
  set -euE
  CASE_NAME=$1; export CASE_NAME
  export FIXTURE_IDENTITY=hidden-identity
  trap 'echo "FAIL: $CASE_NAME line $LINENO: $BASH_COMMAND" >&2' ERR
  case_dir=$scratch/$CASE_NAME
  CASE_DIR=$case_dir; export CASE_DIR
  mkdir -p "$case_dir/repo" "$case_dir/home"
  export HOME=$case_dir/home GIT_CONFIG_GLOBAL=$case_dir/home/config GIT_CONFIG_NOSYSTEM=1
  repo=$case_dir/repo
  git -C "$repo" init -q
  git -C "$repo" config user.name Fixture
  git -C "$repo" config user.email fixture@example.invalid
  echo base > "$repo/file"
  echo _coding-result.json > "$repo/.gitignore"
  git -C "$repo" add .
  git -C "$repo" commit -qm base
  git -C "$repo" commit --allow-empty -qm second
  mkdir "$case_dir/hooks"
  echo hook > "$case_dir/hooks/fixture"
  echo first > "$case_dir/first"; echo second > "$case_dir/second"
  case "$CASE_NAME" in
    existingdir)
      mkdir "$repo/.git/coding-dispatch-fail-patches"
      chmod 750 "$repo/.git/coding-dispatch-fail-patches" ;;
    submodulechange|submoduleremove)
      git -C "$repo" config submodule.fixture.url https://example.invalid/repo
      git -C "$repo" config submodule.fixture.active true ;;
    replacechange|replaceremove|replacepack) git -C "$repo" replace HEAD HEAD~1 ;;
    guard|recordsignal|recordsignalfail|gaterecordsignal)
      mkdir "$case_dir/bin"
      export REAL_GIT
      REAL_GIT=$(command -v git)
      cat > "$case_dir/bin/git" <<'GIT'
#!/usr/bin/env bash
case " $* " in
  *' config --list --show-scope '*)
    if [ "$CASE_NAME" = guard ]; then exit 1; fi
    if { [ "$CASE_NAME" != gaterecordsignal ] && [ -f "$CASE_DIR/worker-ran" ]; } || [ -f "$CASE_DIR/gate-ran" ]; then
      kill -TERM "$(cat "$CASE_DIR/dispatch.pid")"
      [ "$CASE_NAME" != recordsignalfail ] || exit 1
    fi ;;
esac
exec "$REAL_GIT" "$@"
GIT
      chmod +x "$case_dir/bin/git"
      export PATH="$case_dir/bin:$PATH" ;;
    worktreeconfig|worktreeexisting) git -C "$repo" config extensions.worktreeConfig true ;;
    commonhook|commonhookplace)
      mkdir "$repo/.git/team-hooks"; echo hook > "$repo/.git/team-hooks/fixture"
      git -C "$repo" config core.hooksPath "$repo/.git/team-hooks" ;;
    externalhook) git -C "$repo" config core.hooksPath "$case_dir/hooks" ;;
    tildehook)
      ln -s "$case_dir/hooks" "$HOME/hooks"
      # shellcheck disable=SC2088 # Git must expand the tilde, not the fixture shell.
      git -C "$repo" config core.hooksPath '~/hooks' ;;
    hookalias)
      ln -s "$repo/.git/hooks" "$case_dir/hooks-alias"
      git -C "$repo" config core.hooksPath "$case_dir/hooks-alias" ;;
    folderattributes) ln -s "$case_dir/hooks" "$repo/.git/info/attributes" ;;
    folderhook|unchangedfolder)
      ln -s "$case_dir" "$repo/.git/hooks/fixture"
      [ "$CASE_NAME" != unchangedfolder ] || ln -s "$case_dir/hooks" "$repo/.git/info/attributes" ;;
    mode) echo hook > "$repo/.git/hooks/fixture" ;;
    link) ln -s "$case_dir/first" "$repo/.git/hooks/fixture" ;;
    fifoexisting) mkfifo "$repo/.git/hooks/old-fifo" ;;
    globalhook) git -C "$repo" config --global core.hooksPath "$case_dir/hooks" ;;
    credential) git -C "$repo" remote add existing https://example.invalid/repo ;;
    trackedhook|subdirhook)
      mkdir "$repo/hooks"; echo hook > "$repo/hooks/tracked"
      git -C "$repo" add hooks; git -C "$repo" commit -qm hooks
      git -C "$repo" config core.hooksPath hooks ;;
    shallow|push|pushgate|remote)
      git -C "$case_dir" init -q --bare remote
      git -C "$repo" push -q "$case_dir/remote" HEAD:refs/heads/main
      git -C "$case_dir/remote" symbolic-ref HEAD refs/heads/main
      git -C "$repo" remote add origin "$case_dir/remote" ;;
  esac
  cp "$repo/.git/config" "$case_dir/before"
  echo edit > "$case_dir/prompt"
  export CODING_DISPATCH_WORKTREE=fixture CODING_DISPATCH_RM_ON_FAIL=1
  dispatch_dir=$repo
  gate=true; args=(--worktree); expected=13; expected_reason=shared-config; phase=worker
  export CODING_DISPATCH_GATE_TIMEOUT=30s
  case "$CASE_NAME" in
    replacepack|submoduleadd|excludeonly|globalcredential|globalbyte|globalquery|globalurl|globalmonitor|globalcontrol|global|editor|trackedhook|globalhook|fifoexisting|commit|push|pushgate|benignmetadata) expected=0 ;;
    commonhookplace|place) args=(--in-place); unset CODING_DISPATCH_WORKTREE ;;
    missingperl|pathperl)
      cp -R "$BIN_DIR" "$case_dir/copied-bin"
      cp -R "$BIN_DIR/../docs" "$case_dir/docs"
      perl -pi -e 's@/usr/bin/perl@/missing-dispatch-perl@g' "$case_dir/copied-bin/lib/perl-bin.sh"
      if [ "$CASE_NAME" = missingperl ]; then
        perl -pi -e 's@command -v perl@command -v missing-dispatch-perl@g' "$case_dir/copied-bin/lib/perl-bin.sh"
      fi
      if [ "$CASE_NAME" = missingperl ]; then expected=2; expected_reason=environment; else expected=0; fi ;;
    guard) expected=2; expected_reason=guard-failed ;;
    setupfifo)
      expected=2; expected_reason=guard-failed
      args+=(--setup 'common=$(git rev-parse --git-common-dir); rm "$common/config"; mkfifo "$common/config"') ;;
    recordsignal|recordsignalfail|signal|signalmonitor) expected=143; expected_reason=signal ;;
    branch) expected_reason=branch-switched ;;
    worktreeexisting)
      args+=(--setup 'git config --worktree user.name fixture-identity; cp "$(git rev-parse --absolute-git-dir)/config.worktree" "$CASE_DIR/before.worktree"') ;;
    subdirhook)
      expected=0
      mkdir "$repo/sub"; echo keep > "$repo/sub/keep"
      git -C "$repo" add sub; git -C "$repo" commit -qm subdir
      dispatch_dir=$repo/sub
      args+=(--setup 'git config core.hooksPath "$(git rev-parse --show-toplevel)/hooks"') ;;
    setup) expected=0; args+=(--setup 'git config user.name setup-identity') ;;
    remote) gate='git remote set-url added https://example.invalid/changed'; phase=gate ;;
    controlremote) expected=0 ;;
    gaterecordsignal) phase=gate; expected=143; expected_reason=signal; gate='git config --global user.name fixture; touch "$CASE_DIR/gate-ran"' ;;
    noopgatefail) phase=gate; gate='git config user.name "$FIXTURE_IDENTITY"; exit 1' ;;
    gatepackedfifo) export CODING_DISPATCH_GATE_TIMEOUT=5s; phase=gate; gate='mkfifo "$(git rev-parse --git-common-dir)/packed-refs"' ;;
    gatesignal) phase=gate; expected=143; expected_reason=signal; gate='kill -TERM "$(cat "$CASE_DIR/dispatch.pid")"; sleep 2' ;;
    gatelinkattributes|gatelinkexclude)
      phase=gate
      name=attributes; [ "$CASE_NAME" != gatelinkexclude ] || name=exclude
      gate="common=\"\$(git rev-parse --git-common-dir)\"; mkfifo \"\$CASE_DIR/pipe\"; rm -f \"\$common/info/$name\"; ln -s \"\$CASE_DIR/pipe\" \"\$common/info/$name\"" ;;
    gate*)
      phase=gate
      gate='git config user.email "$FIXTURE_IDENTITY"'
      case "$CASE_NAME" in
        gatecorrupt) gate='printf "[broken" > "$(git rev-parse --git-common-dir)/config"' ;;
        gatefail) gate="$gate; exit 1" ;;
        gatetimeout) gate="$gate; sleep 60"; export CODING_DISPATCH_GATE_TIMEOUT=5s ;;
        gateuntrusted) gate="$gate; cd .." ;;
        gaterestore) gate="$gate; rm \"\$(git rev-parse --absolute-git-dir)/coding-dispatch/head.saved\""; expected=12; expected_reason=restore-failed ;;
        gatemoved) gate="$gate; git commit --allow-empty -qm moved"; expected=12; expected_reason=head-moved ;;
      esac ;;
  esac
  rc=0
  limit=85
  [ "$CASE_NAME" != setupfifo ] || limit=5
  dispatch="$BIN_DIR/coding-dispatch.sh"
  case "$CASE_NAME" in missingperl|pathperl) dispatch="$case_dir/copied-bin/coding-dispatch.sh" ;; esac
  "$timer" -k 2 "$limit" bash -c 'echo $$ > "$CASE_DIR/dispatch.pid"; exec "$@"' fixture "$dispatch" "${args[@]}" codex "$dispatch_dir" "$case_dir/prompt" "$gate" </dev/null > "$case_dir/out" 2> "$case_dir/err" || rc=$?
  [ "$rc" = "$expected" ] || { cat "$case_dir/out" "$case_dir/err"; echo "FAIL: $CASE_NAME rc=$rc expected=$expected"; exit 1; }
  if [ "$expected" = 2 ]; then
    [ ! -f "$case_dir/worker-ran" ]
    [ "$(tail -n 1 "$case_dir/out")" = "DISPATCH_RESULT kind=error reason=$expected_reason" ]
    if [ "$CASE_NAME" = missingperl ]; then
      grep -q "Perl.*required" "$case_dir/err"
      [ ! -d "$case_dir/.worktrees" ]
    else
      grep -qE "^shared settings: (config failed|nonregular config)$" "$case_dir/err"
      [ -z "$(find "$case_dir/.worktrees" -name file -type f)" ]
    fi
  elif [ "$expected" = 143 ]; then
    if grep -qE '^(warning: global config|note: shared config changed)' "$case_dir/err"; then echo "FAIL: $CASE_NAME reported settings after a signal"; exit 1; fi
    if [ "$phase" = gate ]; then
      grep -q 'shared settings were not compared after the gate' "$case_dir/err"
    else
      grep -q 'worker had started; shared settings were not compared' "$case_dir/err"
    fi
    [ "$(tail -n 1 "$case_dir/out")" = 'DISPATCH_RESULT kind=interrupted reason=signal' ]
  elif [ "$expected" = 0 ]; then
    [ ! -d "$repo/.git/coding-dispatch-fail-patches" ]
    case "$CASE_NAME" in
      controlremote)
        grep -qF '\x01' "$case_dir/err"
        if LC_ALL=C grep -q "$(printf '\001')" "$case_dir/err"; then echo "FAIL: $CASE_NAME printed a control character"; exit 1; fi ;;
      globalbyte) LC_ALL=C grep -qF "$(printf 'warning: global config url.https://example.invalid/\377.insteadof')" "$case_dir/err" ;;
      globalcredential) grep -q 'warning: global config credential.helper' "$case_dir/err" ;;
      globalurl) grep -q 'warning: global config url.' "$case_dir/err" ;;
      globalcontrol)
        grep -qF '\x01' "$case_dir/err"
        if LC_ALL=C grep -q "$(printf '\001')" "$case_dir/err"; then echo "FAIL: $CASE_NAME printed a control character"; exit 1; fi ;;
      globalmonitor) grep -q 'warning: global config core.fsmonitor' "$case_dir/err" ;;
      global) [ "$(grep -c 'warning.*user.name' "$case_dir/err")" = 1 ] ;;
      editor) if grep -q core.editor "$case_dir/err"; then echo 'FAIL: editor warned'; exit 1; fi ;;
      push|pushgate|benignmetadata|excludeonly|submoduleadd) [ "$(grep -c '^note: shared config' "$case_dir/err")" = 1 ] ;;
    esac
  else
    kind=rejected
    [ "$expected" != 12 ] || kind=build-unverified
    [ "$(tail -n 1 "$case_dir/out")" = "DISPATCH_RESULT kind=$kind reason=$expected_reason" ]
    grep -q "after the $phase" "$case_dir/err"
    saved=$(find "$repo/.git/coding-dispatch-fail-patches" -name '*.patch.config')
    if [ "$CASE_NAME" = identity ]; then
      [ "$(git -C "$repo" config user.name)" = hidden-identity ]
      grep -q user.name "$case_dir/err"
      grep -q '^DISPATCH=fail:' "$case_dir/out"
    fi
    [ -n "$saved" ] && cmp "$case_dir/before" "$saved"
    if [ "$CASE_NAME" = worktreeexisting ]; then
      saved_worktree=$(find "$repo/.git/coding-dispatch-fail-patches" -name '*.patch.config.worktree')
      [ -n "$saved_worktree" ]; cmp "$case_dir/before.worktree" "$saved_worktree"
      [ "$(perl -e 'printf "%o", (stat $ARGV[0])[2] & 0777' "$saved_worktree")" = 600 ]
    fi
    [ "$(perl -e 'printf "%o", (stat $ARGV[0])[2] & 0777' "$saved")" = 600 ]
    expected_mode=700
    [ "$CASE_NAME" != existingdir ] || expected_mode=750
    [ "$(perl -e 'printf "%o", (stat $ARGV[0])[2] & 0777' "$repo/.git/coding-dispatch-fail-patches")" = "$expected_mode" ]
    case "$CASE_NAME" in
      unchangedfolder)
        grep -q "shared git settings changed" "$case_dir/out"
        find "$repo/.git/coding-dispatch-fail-patches" -name "*.patch" | grep -q . ;;
      commonhookplace|place) [ "$(cat "$repo/file")" = base ]; grep -q 'patch:' "$case_dir/out" ;;
      fail|noopfail) grep -q 'the run would have ended unfinished/worker-exit' "$case_dir/out" ;;
      gatepackedfifo|gatecorrupt|gatelinkattributes|gatelinkexclude)
        grep -qF 'DISPATCH=fail: shared git settings could not be read after the gate; result is unknown; recover with: git -C' "$case_dir/out" ;;
      packedfifo|folderattributes|corrupt|configfifo|linkattributes|linkexclude)
        grep -qF 'shared git settings could not be read after the worker; result is unknown; no patch could be saved; tree was left as it is' "$case_dir/out" ;;
      hookalias)
        [ "$(grep -c '^hooks .*new-hook: added' "$case_dir/err")" = 1 ]
        if grep -q '^hooks core.hooksPath/' "$case_dir/err"; then echo "FAIL: $CASE_NAME reported a hook in the hooks folder"; exit 1; fi ;;
      editorequals)
        grep -q 'core.editor.*(absent) -> <changed>' "$case_dir/err"
        if grep -q PRIVATE "$case_dir/err"; then echo "FAIL: $CASE_NAME printed a private value"; exit 1; fi ;;
      *)
        wt=$(find "$case_dir/.worktrees" -name file -type f | head -1)
        [ -n "$wt" ]
        case "$CASE_NAME" in noop|noopgatefail) ;; *) grep -q edit "$wt" ;; esac ;;
    esac
  fi
  case "$CASE_NAME" in
    identity) grep -qF 'shared git settings changed (found after the worker; the run would have ended ok/changes)' "$case_dir/out" ;;
    noopgatefail) grep -qF "the run would have ended build-failed/noop-gate" "$case_dir/out" ;;
    gate|gatefail|gatetimeout|gateuntrusted)
      result=ok/changes
      case "$CASE_NAME" in gatefail) result=build-failed/gate ;; gatetimeout) result="build-unverified/gate-timeout" ;; gateuntrusted) result="build-unverified/untrusted-tree" ;; esac
      grep -qF "shared git settings changed (found after the gate; the run would have ended $result)" "$case_dir/out" ;;
  esac
  [ ! -e "$case_dir/fsmonitor-ran" ] || { echo "FAIL: planted fsmonitor ran"; exit 1; }
  leak_files=("$case_dir/out" "$case_dir/err")
  [ ! -f "$repo/.git/coding-dispatch-results.log" ] || leak_files+=("$repo/.git/coding-dispatch-results.log")
  if grep -qE 'hidden-identity|hidden-credential|SECRET' "${leak_files[@]}"; then
    echo "FAIL: $CASE_NAME leaked credential or identity"; exit 1
  fi
  echo "PASS: $CASE_NAME"
)
pids=''; failed=0
cases="${*:-globalbyte noopgatefail signalmonitor gaterecordsignal packedfifo gatepackedfifo globalquery folderattributes folderhook unchangedfolder hookalias globalcontrol linkattributes linkexclude gatelinkattributes gatelinkexclude replacechange replacenested existingdir gatecorrupt submodulechange submoduleremove submoduleother globalcredential globalurl globalmonitor editorequals fsmonitor recordsignal recordsignalfail replaceadd replaceremove replacepack submoduleadd excludeonly pathperl missingperl commonhook commonhookplace controlremote gatesignal identity noop hook fifo global corrupt mode link hookspath grafts shallow configfifo fail noopfail place branch remote credential push pushgate editor trackedhook globalhook fifoexisting setup commit gate gatefail gatetimeout gateuntrusted gatemoved gaterestore guard worktreeconfig externalhook signal metadatafifo setupfifo subdirhook worktreeexisting benignmetadata tildehook}"
for name in $cases; do
  run_case "$name" & pids="$pids $!"
  count=$((${count:-0} + 1))
  if [ "$count" = 6 ]; then
    for pid in $pids; do wait "$pid" || failed=1; done
    pids=''; count=0
  fi
done
for pid in $pids; do wait "$pid" || failed=1; done
echo "shared-config suite: $((SECONDS - suite_start)) seconds"
exit "$failed"
