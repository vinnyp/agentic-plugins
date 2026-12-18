#!/usr/bin/env bash
# The dispatch preamble must reach a GENERATED brief, not merely be cited by one.
#
# Two correct rules were unreachable because every mechanism naming them was a
# citation, and the next path that assembled a brief did not join the citation
# register. So this suite pins the clauses as literals and asserts they appear in
# what coding-dispatch.sh and the review skill actually hand the agent — which
# means changing a clause in docs/dispatch-preamble.md turns this red at once.
# Literal shell text and Markdown backticks below are test expectations, not expansions.
# shellcheck disable=SC2016,SC2030,SC2031
set -uo pipefail
# A suite launched from a git hook inherits these and would write to the caller's repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/test-env-reset.sh"
reset_dispatch_env  # neutralize any operator-exported dispatch vars before the suite runs

# Explicit fixture controls for scrubbed dispatch children.
export CODING_DISPATCH_PASS_ENV="BLOCK BRIEF_DIR CURRENT FIRST GIT_AUTHOR_EMAIL GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_NAME GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM PRE RENDERED STUB_DIR TOK"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CD="$SCRIPT_DIR/coding-dispatch.sh"
BLOCK="$PLUGIN_ROOT/docs/dispatch-preamble.md"
SKILL="$PLUGIN_ROOT/skills/running-the-peer-review-gate/SKILL.md"

pass=0; fail=0
ok()  { echo "ok:   $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- The shipped block ------------------------------------------------------
if [ ! -f "$BLOCK" ]; then
  echo "FAIL: the vendored preamble is missing at $BLOCK"
  echo "pass=$pass fail=$((fail + 1))"
  exit 1
fi
CLAUSES="$(sed -n '/<!-- PREAMBLE:START -->/,/<!-- PREAMBLE:END -->/p' "$BLOCK" | sed '1d;$d')"
if [ -n "$CLAUSES" ]; then ok "the preamble block is delimited and non-empty"
else bad "the preamble block is empty or its markers moved"; fi

# Literals, independent of the block, so a clause changed there cannot rewrite its own
# expectation. A changed clause stops the suite here, naming it, before any brief runs.
# foundry#262: every clause is a whole line, because each carries a rule a fragment would not
# hold. Bindery's snapshot reads the vault copy, not this file, so nothing else guards them here.
# read, not $(cat <<...): bash 3.2 cannot parse a heredoc inside a command substitution.
IFS= read -r C_CLAUSE1 <<'CLAUSE'
- **Never touch a file you did not create.** `rm`, `git checkout`, `git restore`, `git reset`, `git clean` and `git stash` are forbidden against any path outside your task's declared files. Treat unknown files as foreign and leave them. This binds every dispatched agent — a coding worker, a reviewer, a research or archival subagent, any runtime — not only a `coding-dispatch.sh` run. If your task is to change files, the files it declares are yours to edit, even if they already exist, unless the next clause lists them.
CLAUSE
IFS= read -r C_CLAUSE2 <<'CLAUSE'
- **These paths are already dirty and are not yours:** {{DIRTY_PATHS}}. Reverting or deleting one of them is the failure this rule exists to prevent.
CLAUSE
IFS= read -r C_CLAUSE3 <<'CLAUSE'
- **You do not run the long gate.** Run every command in the foreground and let it finish. A subagent cannot receive a completion notification, so a backgrounded command hangs forever with nothing to wake it; if you catch yourself writing "I'll wait for the notification", that IS the violation. Never kill or signal a process you did not start. Bound any load generator you start (`yes`, `node -e 'for(;;);'`, a spin loop) with `timeout -k`, and make sure it is gone before you return: a burner left behind holds a shared machine's cores for hours.
CLAUSE
IFS= read -r C_CLAUSE4 <<'CLAUSE'
- **Scratch repos fail closed.** Create a throwaway repo only under an absolute `mktemp -d "${TMPDIR:-/tmp}/<name>.XXXXXX"`, in a script running `set -eu`, and abort if the path is empty. Every `git config`, `checkout`, `branch`, `merge`, `commit` or `push` in it carries `-C <that path>`. Pass an identity per command (`-c user.name=… -c user.email=…`, or `GIT_AUTHOR_*`/`GIT_COMMITTER_*` env), never with `git config`, and never `--global`. `git -C ""` silently runs in the current directory, and in a linked worktree `git config` rewrites the shared repository's config. One exception: a new case in an existing test suite may follow that suite's fixture idiom, inside that suite's own temporary directory. Everything else stays under this clause, whether typed or scripted.
CLAUSE
IFS= read -r C_CLAUSE5 <<'CLAUSE'
- **Keep credentials out of your output.** Never print, echo, log, commit or send the values of environment variables, credentials, tokens or the contents of credential files, and never read another process's environment (`ps e`, `ps -E`, `/proc/*/environ`). If a task needs a credential, report its name and stop.
CLAUSE
C_NONE="${C_CLAUSE2%%'{{DIRTY_PATHS}}'*}none${C_CLAUSE2#*'{{DIRTY_PATHS}}'}"
require_clause() { # <label> <whole line>
  printf '%s\n' "$CLAUSES" | grep -qxF -- "$2" && return 0
  bad "the shipped block has changed the $1 clause"; echo "pass=$pass fail=$fail"; exit 1
}
require_clause cleanup "$C_CLAUSE1"
require_clause dirty-paths "$C_CLAUSE2"
require_clause long-gate "$C_CLAUSE3"
require_clause scratch "$C_CLAUSE4"
require_clause credentials "$C_CLAUSE5"
if [ "$(printf '%s\n' "$CLAUSES" | grep -c .)" -eq 5 ] && [ "$(printf '%s\n' "$CLAUSES" | grep -c '^- \*\*')" -eq 5 ]; then
  ok "the shipped block is exactly five clauses, each pinned as a whole line"
else
  bad "the shipped block is not exactly five clause lines"
fi

# Position is independent of both published copies.
position=1
for expected in "$C_CLAUSE1" "$C_CLAUSE2" "$C_CLAUSE3" "$C_CLAUSE4" "$C_CLAUSE5"; do
  if [ "$(printf '%s\n' "$CLAUSES" | sed -n "${position}p")" = "$expected" ]; then
    ok "clause $position has its absolute position"
  else bad "clause $position has changed position"; fi
  position=$((position + 1))
done

# Nothing private may ship in a public repository. The vendored block came from
# a private source, so this asserts the copy carries none of that source's
# shape. NOTE for anyone running a private-leakage scan over a diff: the pattern
# on the next line is the detector, not a finding — it is the one line in this
# change that such a scan is expected to flag.
if grep -nE '(/Users/|\$HOME|FOUNDRY_HOME|BINDERY_ROOT|Documents/Obsidian)' "$BLOCK" >/dev/null; then
  bad "the vendored preamble references a private path or root"
else
  ok "the vendored preamble references no private path or root"
fi

clauses_above_body() { # <brief> <body text>
  local top bottom
  top=$(grep -nxF -- "$C_CLAUSE5" "$1" | head -1 | cut -d: -f1)
  bottom=$(grep -nF -- "$2" "$1" | head -1 | cut -d: -f1)
  [ -n "$top" ] && [ -n "$bottom" ] && [ "$top" -lt "$bottom" ]
}

# --- The generated brief ----------------------------------------------------
# A codex stub that captures the brief on stdin, which is exactly how
# coding-dispatch.sh delivers it.
STUB_DIR="$TMP/bin"; mkdir -p "$STUB_DIR"
CAPTURE="$TMP/brief.txt"
cat > "$STUB_DIR/codex" <<STUB
#!/usr/bin/env bash
wd=""; while [ \$# -gt 0 ]; do [ "\$1" = "-C" ] && { wd="\$2"; shift 2; continue; }; shift; done
: "\${wd:=\$PWD}"
cat > "$CAPTURE"
printf '{"status":"complete","files_written":[],"timestamp":"1970-01-01T00:00:00Z"}\n' > "\$wd/_coding-result.json"
printf 'touched\n' >> "\$wd/stub_change.txt"
git -C "\$wd" add stub_change.txt
git -C "\$wd" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm worker
STUB
chmod +x "$STUB_DIR/codex"

REPO="$TMP/repo"; mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.invalid
git -C "$REPO" config user.name "Preamble Test"
printf 'seed\n' > "$REPO/seed.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "seed"
printf 'do the thing\n' > "$TMP/prompt.md"

PATH="$STUB_DIR:$PATH" bash "$CD" --in-place codex "$REPO" "$TMP/prompt.md" "true" > "$TMP/dispatch.out" 2>&1
dispatch_rc=$?
if [ "$dispatch_rc" -eq 0 ] && [ -s "$CAPTURE" ]; then
  ok "the dispatch reached the agent and the brief was captured"
  miss=""
  grep -qxF -- "$C_CLAUSE1" "$CAPTURE" || miss="$miss cleanup"
  grep -qxF -- "$C_NONE"    "$CAPTURE" || miss="$miss dirty-paths"
  grep -qxF -- "$C_CLAUSE3" "$CAPTURE" || miss="$miss long-gate"
  grep -qxF -- "$C_CLAUSE4" "$CAPTURE" || miss="$miss scratch"
  grep -qxF -- "$C_CLAUSE5" "$CAPTURE" || miss="$miss credentials"
  if [ -z "$miss" ]; then ok "the generated brief carries every clause"
  else bad "the generated brief is missing:$miss"; fi
  if grep -qF '{{DIRTY_PATHS}}' "$CAPTURE"; then
    bad "the generated brief still carries an unsubstituted {{DIRTY_PATHS}} token"
  else
    ok "{{DIRTY_PATHS}} was substituted in the generated brief"
  fi
  # The caller's own prompt must survive alongside the preamble, below it.
  if grep -qF 'do the thing' "$CAPTURE"; then ok "the caller's prompt is still in the brief"
  else bad "the caller's prompt was lost"; fi
  if clauses_above_body "$CAPTURE" 'do the thing'; then ok "the preamble sits above the caller's prompt"
  else bad "the preamble is not above the caller's prompt"; fi
else
  bad "the dispatch exited $dispatch_rc without a captured brief (output: $(tail -3 "$TMP/dispatch.out"))"
fi

# --- A missing block is a refusal, never a shorter brief --------------------
# On a CLEAN tree, so the rc 2 under test is the preamble's own. In-place mode
# also exits 2 for an unclean tree, and when two defects produce the same rc,
# rc is not evidence — hence the message assertion beside it.
: > "$CAPTURE"
CODING_DISPATCH_PREAMBLE="$TMP/no-such-preamble.md" PATH="$STUB_DIR:$PATH" \
  bash "$CD" --in-place codex "$REPO" "$TMP/prompt.md" "true" > "$TMP/dispatch3.out" 2>&1
miss_rc=$?
if [ "$miss_rc" -eq 2 ]; then ok "a missing preamble file exits 2"
else bad "a missing preamble file exited $miss_rc, expected 2"; fi
if grep -q 'dispatch preamble not found' "$TMP/dispatch3.out"; then
  ok "the refusal names the missing preamble"
else
  bad "the refusal message is missing (output: $(tail -3 "$TMP/dispatch3.out"))"
fi
if [ -s "$CAPTURE" ]; then
  bad "the agent was dispatched anyway, with a brief that carried no ground rules"
else
  ok "no brief reached the agent when the preamble was missing"
fi

# The refusal must land before any side effect: a broken install that first
# creates a worktree and a branch leaves them behind for someone else to find.
: > "$CAPTURE"
CODING_DISPATCH_PREAMBLE="$TMP/no-such-preamble.md" CODING_DISPATCH_WORKTREE="preamble-refusal" \
  PATH="$STUB_DIR:$PATH" bash "$CD" --worktree codex "$REPO" "$TMP/prompt.md" "true" \
  > "$TMP/dispatch4.out" 2>&1
if [ -e "$TMP/.worktrees/preamble-refusal" ]; then
  bad "the refusal created a worktree before checking the preamble"
else
  ok "a missing preamble refuses before creating a worktree"
fi

# --- What `{{DIRTY_PATHS}}` resolves to here, stated rather than assumed ----
# coding-dispatch.sh refuses to dispatch into a dirty tree in BOTH modes:
# in-place requires a clean tree (the revert net hard-resets to HEAD), and a
# REUSED worktree must be clean too ("reused worktree ... is dirty (salvaged
# failure?)"). So `none` is not a fallback at this site — it is the only
# truthful value this tool can produce, and the clause tells the agent that
# anything it finds in the tree is something it created. The substitution is
# still what runs: the token assertion above is what fails if it does not.
: > "$CAPTURE"
CODING_DISPATCH_WORKTREE="preamble-clean" PATH="$STUB_DIR:$PATH" \
  bash "$CD" --worktree codex "$REPO" "$TMP/prompt.md" "true" > "$TMP/dispatch5.out" 2>&1
if [ ! -s "$CAPTURE" ]; then
  bad "the worktree dispatch produced no brief (output: $(tail -3 "$TMP/dispatch5.out"))"
elif grep -qxF -- "$C_NONE" "$CAPTURE"; then
  ok "the dirty-paths clause resolves to none in a tree this tool guarantees is clean"
else
  bad "the dirty-paths clause did not resolve to a value: $(grep -o 'are not yours:.\{0,40\}' "$CAPTURE" | head -1)"
fi

# --- The peer-review gate skill carries the clauses -------------------------
# The list is compared exactly, so a stale extra line or a reordered clause fails too.
awk '/The five clauses are:/ {on=1; next} on && /^$/ {next} on && /^- / {print; next} on {exit}' "$SKILL" > "$TMP/skill-clauses"
printf '%s\n' "$CLAUSES" > "$TMP/block-clauses"
if cmp -s "$TMP/skill-clauses" "$TMP/block-clauses"; then ok "the skill's clause list matches the shipped block exactly"
else bad "the skill's clause list differs from the shipped block"; fi
if grep -qF 'docs/dispatch-preamble.md' "$SKILL"; then
  ok "the skill points at the shipped block as the source to concatenate"
else
  bad "the skill does not name the shipped block"
fi

# --- The reviewer route: run the skill's own snippet ------------------------
# Run the shipped snippet unchanged in a private per-run directory.
# The tree is dirty on purpose so clause 2 carries a real value.
RB="$TMP/reviewer-briefs/review-briefs.one"; mkdir -p "$RB"
printf 'REVIEWER-BRIEF-BODY\n' > "$RB/brief-one.md"
SNIP_REPO="$TMP/snippet-repo"; mkdir -p "$SNIP_REPO"
git -C "$SNIP_REPO" init -q
printf 'seed\n' > "$SNIP_REPO/seed.txt"
git -C "$SNIP_REPO" add -A
git -C "$SNIP_REPO" -c user.name=t -c user.email=t@example.invalid commit -qm seed
printf 'mine\n' > "$SNIP_REPO/dirty-on-purpose.txt"
RENDERED_DIRTY="$(printf '%s\n' "$C_CLAUSE2" | sed 's/{{DIRTY_PATHS}}/`dirty-on-purpose.txt`/')"
awk '
  /^```bash$/ {buf=""; inside=1; next}
  /^```$/ {if (inside && buf ~ /PREAMBLE:START/) {printf "%s", buf; exit} inside=0; next}
  inside {buf=buf $0 "\n"}
' "$SKILL" > "$TMP/reviewer-snippet.sh"
if ! grep -qF 'PREAMBLE:START' "$TMP/reviewer-snippet.sh"; then
  bad "the skill's preamble snippet could not be extracted"
elif ! grep -qF 'for b in "$BRIEF_DIR"/brief-' "$TMP/reviewer-snippet.sh" ||
     ! grep -qF 'rm -f -- "$BRIEF_DIR"/brief-' "$TMP/reviewer-snippet.sh" ||
     grep -qF '/tmp/' "$TMP/reviewer-snippet.sh"; then
  bad "the skill's snippet must use BRIEF_DIR globs and contain no /tmp/ literal"
elif (cd "$SNIP_REPO" && BRIEF_DIR="$RB" CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" bash -eu "$TMP/reviewer-snippet.sh") > "$TMP/snippet.out" 2>&1; then
  rendered=0
  for line in "$C_CLAUSE1" "$RENDERED_DIRTY" "$C_CLAUSE3" "$C_CLAUSE4" "$C_CLAUSE5"; do
    grep -qxF -- "$line" "$RB/brief-one.md" || rendered=$((rendered + 1))
  done
  if [ "$rendered" -eq 0 ]; then ok "the skill's snippet renders every clause into a reviewer brief, naming the dirty path"
  else bad "the skill's snippet dropped or changed $rendered clause(s) in a reviewer brief"; fi
  if grep -qF 'REVIEWER-BRIEF-BODY' "$RB/brief-one.md"; then ok "the reviewer brief keeps its own body"
  else bad "the skill's snippet lost the reviewer brief's body"; fi
  if clauses_above_body "$RB/brief-one.md" 'REVIEWER-BRIEF-BODY'; then ok "the preamble sits above the reviewer brief"
  else bad "the preamble is not above the reviewer brief"; fi
  if grep -qF '{{DIRTY_PATHS}}' "$RB/brief-one.md"; then bad "the reviewer brief still carries {{DIRTY_PATHS}}"
  else ok "the skill's snippet leaves no {{DIRTY_PATHS}} token"; fi
else
  bad "the skill's snippet failed: $(tail -2 "$TMP/snippet.out")"
fi

# Run the actual extracted snippet without errexit: its explicit refusals are the contract.
# Every case has fresh briefs and a fresh repository under the suite's private TMP.
REAL_CAT="$(command -v cat)"
REAL_MV="$(command -v mv)"
[ -n "$REAL_CAT" ] && [ -n "$REAL_MV" ] || { bad "cat or mv unavailable"; exit 1; }
case_number=0
check_temps() {
  local f
  [ "$(cat "$1/brief-one.md.tmp.other")" = 'FOREIGN TEMP' ] || return 1
  for f in "$1"/*.tmp*; do
    [ "$f" = "$1/brief-one.md.tmp.other" ] || return 1
  done
}
run_reviewer_case() { # <shell> <case> <extracted snippet>
  local shell="$1" scenario="$2" source="$3" work repo briefs root rc expected line run_path brief_dir refusal
  case_number=$((case_number + 1))
  work="$TMP/case-$case_number"; repo="$work/repo"; briefs="$work/review-briefs.case"
  mkdir -p "$repo" "$briefs" || return 1
  git -C "$repo" init -q || return 1
  root="$PLUGIN_ROOT"; run_path="$PATH"; expected=''; brief_dir="$briefs"; refusal=0
  printf 'FIRST BODY\n' > "$briefs/brief-one.md"
  printf 'SECOND BODY\n' > "$briefs/brief-two.md"
  printf 'FOREIGN TEMP\n' > "$briefs/brief-one.md.tmp.other"
  cp "$briefs/brief-one.md" "$work/one.before"
  cp "$briefs/brief-two.md" "$work/two.before"
  printf 'PARENT CANARY\n' > "$work/brief-canary.md"
  printf 'ROOT CANARY\n' > "$work/brief-root.md"
  printf 'OTHER CONTENT\n' > "$work/other.txt"
  cp "$work/brief-canary.md" "$work/canary.before"
  cp "$work/brief-root.md" "$work/root.before"
  cp "$work/other.txt" "$work/other.before"
  case "$scenario" in
    unset|empty|nondir|symlink|shared-root|relative|trailing-slash|symlink-trailing-slash|dotdot|bare-prefix|glob-name)
      refusal=1; expected='BRIEF_DIR must be'
      case "$scenario" in
        unset|empty) brief_dir='' ;;
        nondir) brief_dir="$work/review-briefs.x"; printf 'REGULAR FILE\n' > "$brief_dir"; cp "$brief_dir" "$work/nondir.before" ;;
        symlink) brief_dir="$work/review-briefs.link"; ln -s "$briefs" "$brief_dir" ;;
        trailing-slash) brief_dir="$briefs/" ;;
        symlink-trailing-slash) ln -s "$briefs" "$work/review-briefs.link"; brief_dir="$work/review-briefs.link/" ;;
        dotdot) mkdir "$work/review-briefs.a"; brief_dir="$work/review-briefs.a/../review-briefs.case" ;;
        bare-prefix|glob-name)
          if [ "$scenario" = bare-prefix ]; then brief_dir="$work/review-briefs."
          else brief_dir="$work/review-briefs.*"; fi
          mkdir "$brief_dir" || return 1
          cp "$briefs/brief-one.md" "$briefs/brief-two.md" "$brief_dir/" ;;
        shared-root) brief_dir="$work" ;;
        relative)
          brief_dir=review-briefs.rel; mkdir "$repo/$brief_dir"
          cp "$briefs/brief-one.md" "$briefs/brief-two.md" "$repo/$brief_dir/" ;;
      esac ;;
    foreign-brief)
      printf 'FOREIGN BRIEF\n' > "$work/brief-other.md"
      cp "$work/brief-other.md" "$work/foreign.before" ;;
    missing) root=/nonexistent; expected='no preamble block' ;;
    markers|token|two-tokens)
      root="$work/root"; mkdir -p "$root/docs"
      case "$scenario" in
        markers) printf 'no markers\n'; expected='no preamble block' ;;
        token) printf '<!-- PREAMBLE:START -->\nno token\n<!-- PREAMBLE:END -->\n'; expected='no dirty-paths token' ;;
        two-tokens) printf '<!-- PREAMBLE:START -->\n{{DIRTY_PATHS}}\n{{DIRTY_PATHS}}\n<!-- PREAMBLE:END -->\n'; expected='still carries' ;;
      esac > "$root/docs/dispatch-preamble.md" ;;
    outside) repo="$work/outside"; mkdir -p "$repo"; expected='git status failed' ;;
    no-brief) rm "$briefs/brief-one.md" "$briefs/brief-two.md"; expected='no brief matched' ;;
    line-one-only|stale-block|raw-token)
      case "$scenario" in
        line-one-only) printf '%s\n' "$C_CLAUSE1" ;;
        stale-block) printf '%s\n' "${CLAUSES/\{\{DIRTY_PATHS\}\}/\`not-dirty.md\`}" ;;
        raw-token) printf '%s\n' "$CLAUSES" ;;
      esac > "$briefs/brief-one.md"
      printf 'FIRST BODY\n' >> "$briefs/brief-one.md"
      cp "$briefs/brief-one.md" "$work/one.before"
      expected='re-create it' ;;
    cat-fails|read-fails|tmp-vanishes|late-brief|mv-fails)
      mkdir "$work/bin"; run_path="$work/bin:$PATH"
      if [ "$scenario" = mv-fails ]; then
        cat > "$work/bin/mv" <<STUB
#!/usr/bin/env bash
count=0
[ ! -f "$work/count" ] || read -r count < "$work/count"
count=\$((count + 1))
printf '%s\n' "\$count" > "$work/count"
[ "\$count" -ne 2 ] || exit 1
exec "$REAL_MV" "\$@"
STUB
        chmod +x "$work/bin/mv"; expected='could not replace'
      elif [ "$scenario" = tmp-vanishes ]; then
        cat > "$work/bin/mv" <<'STUB'
#!/usr/bin/env bash
rm -f "$1"
STUB
        chmod +x "$work/bin/mv"; expected='does not carry the block'
      elif [ "$scenario" = late-brief ]; then
        cat > "$work/bin/cat" <<STUB
#!/usr/bin/env bash
[ -e "$work/late-created" ] || {
  printf 'LATE BODY\n' > "$briefs/brief-three.md"
  : > "$work/late-created"
}
exec "$REAL_CAT" "\$@"
STUB
        chmod +x "$work/bin/cat"; expected='does not carry the block'
      else
        cat > "$work/bin/cat" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "$briefs/brief-two.md" ]; then
  count=0
  [ ! -f "$work/count" ] || read -r count < "$work/count"
  count=\$((count + 1))
  printf '%s\n' "\$count" > "$work/count"
  if [ "$scenario" = read-fails ] || [ "\$count" -eq 2 ]; then exit 1; fi
fi
exec "$REAL_CAT" "\$@"
STUB
        chmod +x "$work/bin/cat"
        expected='could not write'
        [ "$scenario" != read-fails ] || expected='could not read'
      fi ;;
    pipe) printf 'dirty\n' > "$repo/a|b.md" ;;
    amp) printf 'dirty\n' > "$repo/a&b.md" ;;
    one) printf 'dirty\n' > "$repo/one.md" ;;
    two) printf 'dirty\n' > "$repo/one.md"; printf 'dirty\n' > "$repo/two.md" ;;
    glob-chars) printf 'dirty\n' > "$repo/a*b.md" ;;
    zero|second-run|dirty-changed) ;;
    *) return 1 ;;
  esac
  cp "$source" "$work/snippet.sh"
  (cd "$repo" &&
    # Each invocation deliberately gets its own environment.
    if [ "$scenario" = unset ]; then unset BRIEF_DIR
    else BRIEF_DIR="$brief_dir"; export BRIEF_DIR; fi
    PATH="$run_path" GIT_CEILING_DIRECTORIES="$work" CLAUDE_PLUGIN_ROOT="$root" \
      "$shell" "$work/snippet.sh") > "$work/output" 2>&1
  rc=$?
  check_temps "$briefs" || return 1
  # These shared-parent files must survive both success and every refusal.
  cmp -s "$work/canary.before" "$work/brief-canary.md" || return 1
  cmp -s "$work/root.before" "$work/brief-root.md" || return 1
  cmp -s "$work/other.before" "$work/other.txt" || return 1
  if [ "$scenario" = foreign-brief ]; then
    cmp -s "$work/foreign.before" "$work/brief-other.md" || return 1
  fi
  if [ "$refusal" -eq 1 ]; then
    cmp -s "$work/one.before" "$briefs/brief-one.md" || return 1
    cmp -s "$work/two.before" "$briefs/brief-two.md" || return 1
    case "$scenario" in
      nondir) cmp -s "$work/nondir.before" "$brief_dir" || return 1 ;;
      symlink) [ -L "$brief_dir" ] && [ "$(readlink "$brief_dir")" = "$briefs" ] || return 1 ;;
      bare-prefix|glob-name)
        cmp -s "$work/one.before" "$brief_dir/brief-one.md" || return 1
        cmp -s "$work/two.before" "$brief_dir/brief-two.md" || return 1 ;;
      symlink-trailing-slash) [ -L "${brief_dir%/}" ] && [ "$(readlink "${brief_dir%/}")" = "$briefs" ] || return 1 ;;
      relative)
        cmp -s "$work/one.before" "$repo/$brief_dir/brief-one.md" || return 1
        cmp -s "$work/two.before" "$repo/$brief_dir/brief-two.md" || return 1 ;;
    esac
  fi
  if [ -n "$expected" ]; then
    [ "$rc" -ne 0 ] || return 1
    grep -qF "$expected" "$work/output" || return 1
    if [ "$scenario" = mv-fails ]; then
      ! grep -qF 'no brief was changed' "$work/output" || return 1
      grep -qxF -- "$C_CLAUSE1" "$briefs/brief-one.md" || return 1
      cmp -s "$work/two.before" "$briefs/brief-two.md" || return 1
    elif [ "$scenario" = tmp-vanishes ] || [ "$scenario" = late-brief ]; then
      ! grep -qF 'no brief was changed' "$work/output" || return 1
      return 0
    elif [ "$scenario" = no-brief ]; then
      [ ! -e "$briefs/brief-*.md" ] || return 1
    else
      cmp -s "$work/one.before" "$briefs/brief-one.md" || return 1
      cmp -s "$work/two.before" "$briefs/brief-two.md" || return 1
      grep -qF 'no brief was changed' "$work/output" || return 1
    fi
    [ "$scenario" = mv-fails ] || return 0
  else
    [ "$rc" -eq 0 ] || return 1
  fi
  if [ "$scenario" = glob-chars ]; then
    line="${C_CLAUSE2%%'{{DIRTY_PATHS}}'*}\`a*b.md\`${C_CLAUSE2#*'{{DIRTY_PATHS}}'}"
    grep -qxF -- "$line" "$briefs/brief-one.md" || return 1
    grep -qxF -- "$line" "$briefs/brief-two.md" || return 1
  fi
  if [ "$scenario" = second-run ] || [ "$scenario" = mv-fails ] || [ "$scenario" = glob-chars ] || [ "$scenario" = dirty-changed ]; then
    cp "$briefs/brief-one.md" "$work/one.after"
    cp "$briefs/brief-two.md" "$work/two.after"
    [ "$scenario" != dirty-changed ] || printf 'dirty\n' > "$repo/new.md"
    (cd "$repo" && BRIEF_DIR="$briefs" GIT_CEILING_DIRECTORIES="$work" CLAUDE_PLUGIN_ROOT="$root" \
      "$shell" "$work/snippet.sh") > "$work/output2" 2>&1
    rc=$?
    check_temps "$briefs" || return 1
    if [ "$scenario" = dirty-changed ]; then
      [ "$rc" -ne 0 ] || return 1
      grep -qF 're-create it' "$work/output2" || return 1
      cmp -s "$work/one.after" "$briefs/brief-one.md" || return 1
      cmp -s "$work/two.after" "$briefs/brief-two.md" || return 1
      return 0
    fi
    [ "$rc" -eq 0 ] || return 1
    if [ "$scenario" = second-run ] || [ "$scenario" = glob-chars ]; then
      cmp -s "$work/one.after" "$briefs/brief-one.md" || return 1
      cmp -s "$work/two.after" "$briefs/brief-two.md" || return 1
    fi
  fi
  if [ "$scenario" = glob-chars ]; then
    # A wildcard-equivalent stale path must not pass the literal skip check.
    sed 's/a\*b.md/axb.md/g' "$briefs/brief-one.md" > "$work/stale"
    cp "$work/stale" "$briefs/brief-one.md"
    cp "$briefs/brief-two.md" "$work/two.after"
    (cd "$repo" && BRIEF_DIR="$briefs" GIT_CEILING_DIRECTORIES="$work" CLAUDE_PLUGIN_ROOT="$root" \
      "$shell" "$work/snippet.sh") > "$work/output3" 2>&1
    rc=$?
    [ "$rc" -ne 0 ] || return 1
    grep -qF 're-create it' "$work/output3" || return 1
    cmp -s "$work/stale" "$briefs/brief-one.md" || return 1
    cmp -s "$work/two.after" "$briefs/brief-two.md" || return 1
    check_temps "$briefs" || return 1
    return 0
  fi
  case "$scenario" in
    one) expected='`one.md`' ;; two) expected='`one.md` `two.md`' ;;
    glob-chars) expected='`a*b.md`' ;;
    pipe) expected='`a|b.md`' ;; amp) expected='`a&b.md`' ;; *) expected=none ;;
  esac
  line="${C_CLAUSE2%%'{{DIRTY_PATHS}}'*}$expected${C_CLAUSE2#*'{{DIRTY_PATHS}}'}"
  for expected in "$briefs/brief-one.md" "$briefs/brief-two.md"; do
    [ "$(grep -cxF -- "$C_CLAUSE1" "$expected")" -eq 1 ] || return 1
    grep -qxF -- "$line" "$expected" || return 1
    grep -qF '{{DIRTY_PATHS}}' "$expected" && return 1
  done
  grep -qxF 'FIRST BODY' "$briefs/brief-one.md" || return 1
  grep -qxF 'SECOND BODY' "$briefs/brief-two.md" || return 1
  return 0
}

# Extract exactly one complete cleanup block, without rewriting its contents.
if ! python3 - "$SKILL" "$TMP" <<'PYCLEAN'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text()
blocks = [b for b in re.findall(r'^```bash\n(.*?)^```$', text, re.M | re.S)
          if '# BRIEF_DIR cleanup:start' in b]
if len(blocks) != 1:
    raise SystemExit('expected exactly one cleanup bash block')
b = blocks[0]
root = pathlib.Path(sys.argv[2])
root.joinpath('cleanup.sh').write_text(b)
a = b.index('# BRIEF_DIR guard:start\n')
z = b.index('# BRIEF_DIR guard:end\n') + len('# BRIEF_DIR guard:end\n')
root.joinpath('cleanup-no-guard.sh').write_text(b[:a] + 'GUARD_OK=1\n' + b[z:])
PYCLEAN
then
  bad "could not extract cleanup block"; exit 1
fi
run_cleanup_case() { # <shell> <mode> <scenario> <script>
  local shell="$1" mode="$2" scenario="$3" source="$4" work target rc
  case_number=$((case_number + 1))
  work="$TMP/cleanup-$case_number"
  mkdir -p "$work/parent/review-briefs.valid" "$work/parent/review-briefs.sibling" "$work/cwd"
  printf 'CANARY\n' > "$work/parent/brief-canary.md"
  printf 'SIBLING\n' > "$work/parent/review-briefs.sibling/brief-one.md"
  printf 'BRIEF\n' > "$work/parent/review-briefs.valid/brief-one.md"
  target="$work/parent/review-briefs.valid"
  case "$scenario" in
    valid) ;;
    shared-root) target="$work/parent" ;;
    symlink) ln -s "$target" "$work/parent/review-briefs.link"; target="$work/parent/review-briefs.link" ;;
    relative) target=review-briefs.relative; mkdir "$work/cwd/$target"; printf 'RELATIVE\n' > "$work/cwd/$target/brief-one.md" ;;
    unset|empty) target='' ;;
    trailing-slash) target="$target/" ;;
    dotdot) mkdir "$work/parent/review-briefs.a"; target="$work/parent/review-briefs.a/../review-briefs.valid" ;;
    nondir) target="$work/parent/review-briefs.file"; printf 'FILE\n' > "$target" ;;
    *) return 1 ;;
  esac
  cp -RP "$work/parent" "$work/before"
  cp -R "$work/cwd" "$work/cwd-before"
  (
    cd "$work/cwd" || exit 1
    if [ "$scenario" = unset ]; then unset BRIEF_DIR
    else export BRIEF_DIR="$target"; fi
    if [ "$mode" = eu ]; then "$shell" -eu "$source"
    else "$shell" "$source"; fi
  ) > "$work/output" 2>&1
  rc=$?
  if [ "$scenario" = valid ]; then
    [ "$rc" -eq 0 ] && [ ! -e "$target" ] || return 1
    rm -rf -- "$work/before/review-briefs.valid"
  else
    [ "$rc" -ne 0 ] || return 1
    grep -qF 'BRIEF_DIR must be' "$work/output" || return 1
    grep -qF 'nothing was removed' "$work/output" || return 1
  fi
  python3 - "$work/before" "$work/parent" <<'PYTREE' || return 1
import os, pathlib, sys
def tree(root):
    result = {}
    for base, dirs, files in os.walk(root):
        for name in dirs + files:
            p = pathlib.Path(base, name)
            key = str(p.relative_to(root))
            result[key] = ('link', os.readlink(p)) if p.is_symlink() else ('dir',) if p.is_dir() else ('file', p.read_bytes())
    return result
if tree(sys.argv[1]) != tree(sys.argv[2]):
    raise SystemExit('cleanup changed preserved tree')
PYTREE
  diff -r "$work/cwd-before" "$work/cwd" >> "$work/diff" || return 1
}

# Fail if either interpreter cannot run. Compare versions, not symlink paths.
shells=("$(command -v bash)")
if [ -x /opt/homebrew/bin/bash ] && [ "$(/opt/homebrew/bin/bash -c 'printf "%s" "$BASH_VERSION"')" != "$(bash -c 'printf "%s" "$BASH_VERSION"')" ]; then
  shells+=(/opt/homebrew/bin/bash)
fi
if [ -e /bin/bash ]; then
  path_version="$(bash -c 'printf "%s" "$BASH_VERSION"')"
  system_version="$(/bin/bash -c 'printf "%s" "$BASH_VERSION"')"
  if [ "$path_version" != "$system_version" ]; then shells+=(/bin/bash); fi
fi
# Mutation checks alter only the extracted copy. Each refusal assertion must reject
# an exit-zero die; the ampersand assertion must reject naive replacement on bash 5.2+.
sed -e 's/exit 1; }/exit 0; }/' -e 's/^  exit 1$/  exit 0/' "$TMP/reviewer-snippet.sh" > "$TMP/false-success.sh"
sed 's/^RENDERED=.*/RENDERED=${BLOCK\/\/$TOK\/$DIRTY}/' "$TMP/reviewer-snippet.sh" > "$TMP/naive-replacement.sh"
# Each mutant changes only a private extracted copy.
if ! python3 - "$TMP/reviewer-snippet.sh" "$TMP" <<'PYMUT'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
guard_start = s.index('# BRIEF_DIR guard:start\n')
guard_end = s.index('# BRIEF_DIR guard:end\n') + len('# BRIEF_DIR guard:end\n')
mutations = {
    'no-symlink': ('[ ! -L "$BRIEF_DIR" ]', ':'),
    'no-absolute': ('case "$BRIEF_DIR" in /*) ;; *) refuse_brief_dir ;; esac', ':'),
    'no-basename': ('case "${BRIEF_DIR##*/}" in review-briefs.?*) ;; *) refuse_brief_dir ;; esac', ':'),
    'no-dotdot': ('case "$BRIEF_DIR" in */../*|*/..|*/./*|*/.) refuse_brief_dir ;; esac', ':'),
    'no-glob': (r'case "$BRIEF_DIR" in *[\*\?\[]*) refuse_brief_dir ;; esac', ':'),
    'no-guard': (s[guard_start:guard_end], 'GUARD_OK=1\n'),
    'no-mv-die': (' || die "could not replace $b"', ''),
    'no-skip': ('  case "$CURRENT" in "$RENDERED"*) continue ;; esac\n', ''),
    'no-stale-guard': ('  [ "$(sed -n 1p "$b")" != "$FIRST" ] || die "$b has a partial or stale preamble; re-create it"\n', ''),
    'no-final-check': ('  case "$(cat "$b")" in "$RENDERED"*) ;; *) die "$b does not carry the block" ;; esac\n', ''),
    'glob-skip': ('case "$CURRENT" in "$RENDERED"*)', 'case "$CURRENT" in $RENDERED*)'),
    'no-note': ("NOTE='some briefs may already carry it; fix this and re-run, which skips those'", ''),
    'no-file-guard': ('  [ -f "$b" ] || die "no brief matched"\n', ''),
    'no-block-guard': ('[ -n "$BLOCK" ] || die "no preamble block in $PRE"\n', ''),
    'no-token-recheck': ('case "$RENDERED" in *"$TOK"*) die "the preamble still carries the dirty-paths token" ;; esac\n', ''),
    'partial-write': ("printf '%s\\n\\n' \"$RENDERED\"", "printf '%s\\n\\n' \"$FIRST\""),
}
for name, (old, new) in mutations.items():
    if s.count(old) != 1:
        raise SystemExit('mutation target missing: ' + name)
    pathlib.Path(sys.argv[2], name + '.sh').write_text(s.replace(old, new))
PYMUT
then
  bad "could not create mutations"; exit 1
fi
for shell in "${shells[@]}"; do
  if ! "$shell" -c 'exit 0'; then bad "interpreter cannot run: $shell"; continue; fi
  for mode in plain eu; do
    for scenario in valid shared-root symlink relative unset empty trailing-slash dotdot nondir; do
      if run_cleanup_case "$shell" "$mode" "$scenario" "$TMP/cleanup.sh"; then
        ok "$shell cleanup $mode: $scenario"
      else bad "$shell cleanup $mode: $scenario"; fi
    done
    if run_cleanup_case "$shell" "$mode" shared-root "$TMP/cleanup-no-guard.sh"; then
      bad "$shell cleanup guard mutation survived ($mode)"
    elif [ ! -e "$TMP/cleanup-$case_number/parent/brief-canary.md" ]; then
      ok "$shell cleanup guard mutation removed private canary ($mode)"
    else bad "$shell cleanup mutation failed without removing private canary ($mode)"; fi
  done
  for scenario in trailing-slash symlink-trailing-slash dotdot bare-prefix glob-name foreign-brief unset empty nondir symlink shared-root relative missing markers token outside no-brief two-tokens cat-fails read-fails mv-fails line-one-only stale-block raw-token dirty-changed glob-chars tmp-vanishes late-brief second-run pipe amp zero one two; do
    if run_reviewer_case "$shell" "$scenario" "$TMP/reviewer-snippet.sh"; then
      ok "$shell reviewer snippet: $scenario"
    else bad "$shell reviewer snippet: $scenario"; fi
  done
  for scenario in unset empty nondir symlink shared-root relative trailing-slash symlink-trailing-slash dotdot bare-prefix glob-name missing markers token outside no-brief two-tokens cat-fails read-fails mv-fails line-one-only stale-block raw-token tmp-vanishes late-brief; do
    if run_reviewer_case "$shell" "$scenario" "$TMP/false-success.sh"; then
      bad "$shell refusal mutation survived: $scenario"
    else ok "$shell refusal mutation rejected: $scenario"; fi
  done
  for pair in no-symlink:symlink no-absolute:relative no-basename:shared-root no-dotdot:dotdot no-glob:glob-name no-guard:shared-root no-stale-guard:line-one-only no-final-check:tmp-vanishes glob-skip:glob-chars no-mv-die:mv-fails no-skip:second-run no-note:mv-fails no-file-guard:no-brief no-block-guard:markers no-token-recheck:two-tokens; do
    mutant="${pair%%:*}"; scenario="${pair#*:}"
    if run_reviewer_case "$shell" "$scenario" "$TMP/$mutant.sh"; then
      bad "$shell mutation survived: $mutant"
    elif [ "$mutant" = no-guard ]; then
      if ! cmp -s "$TMP/case-$case_number/canary.before" "$TMP/case-$case_number/brief-canary.md" &&
         grep -qxF -- "$C_CLAUSE1" "$TMP/case-$case_number/brief-canary.md"; then
        ok "$shell mutation rejected: $mutant modified the shared-root canary"
      else bad "$shell no-guard mutation failed without modifying the canary"; fi
    else ok "$shell mutation rejected: $mutant"; fi
  done
  if run_reviewer_case "$shell" zero "$TMP/partial-write.sh"; then
    bad "$shell partial-write mutation survived"
  elif grep -qF 'does not carry the block' "$TMP/case-$case_number/output"; then
    ok "$shell partial-write mutation rejected with block refusal"
  else bad "$shell partial-write mutation failed without block refusal"; fi
  if "$shell" -c '(( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 2) ))'; then
    if run_reviewer_case "$shell" amp "$TMP/naive-replacement.sh"; then
      bad "$shell ampersand mutation survived"
    else ok "$shell ampersand mutation rejected"; fi
  fi
done

echo "pass=$pass fail=$fail"; [ "$fail" -eq 0 ]
