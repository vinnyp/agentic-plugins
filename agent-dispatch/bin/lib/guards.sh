#!/usr/bin/env bash
# Post-worker guards. Shared dispatch reporting state remains global.
# shellcheck disable=SC2154 # Inputs are supplied by coding-dispatch.sh.

guard_mutation_markers() {
  local _mut_re _mut_hit _mut_root _mut_exempt_globs _mut_safe_globs
  local _g _probe _mut_broad _mut_diff _tf _count _uf
# Scan one repo-wide diff so rename pairing and subdirectory workdirs stay intact.
_mut_re='(//|#)[[:space:]]*MUT([[:space:]:]|$)'
_mut_hit=""
_mut_root=$(git rev-parse --show-toplevel)
# read -a splits without pathname expansion.
read -r -a _mut_exempt_globs <<< "${CODING_DISPATCH_MUT_EXEMPT-test-mutants*}"
if [ "${CODING_DISPATCH_MUT_EXEMPT+x}" = x ]; then
  printf 'mutation-marker guard: override in effect: %s\n' "$CODING_DISPATCH_MUT_EXEMPT" >&2
fi
_mut_safe_globs=()
for _g in ${_mut_exempt_globs[@]+"${_mut_exempt_globs[@]}"}; do
  case "$_g" in */*)
    printf '%s\n' "mutation-marker guard: refusing exemption '$_g' containing '/'; globs match basenames only" >&2
    continue ;;
  esac
  _mut_broad=false
  for _probe in zz9-probe.x main.go README; do
    # shellcheck disable=SC2254 # Probe the literal pattern value.
    case "$_probe" in $_g) _mut_broad=true; break ;; esac
  done
  if [ "$_mut_broad" = true ]; then
    printf '%s\n' "mutation-marker guard: refusing broad exemption '$_g'; scanning those files" >&2
    continue
  fi
  _mut_safe_globs+=("$_g")
done
_mut_record() {
  local _g
  for _g in ${_mut_safe_globs[@]+"${_mut_safe_globs[@]}"}; do
    # shellcheck disable=SC2254 # Match the basename against the literal pattern value.
    case "${1##*/}" in $_g)
      printf 'mutation-marker guard: exempted %s (glob %s) — %s marker line(s) not scanned\n' "$1" "$_g" "$2" >&2
      return ;;
    esac
  done
  [ -n "$_mut_hit" ] || _mut_hit="$1"
}
# Keep the diff in the capture directory so the EXIT trap also cleans it on interruption.
_mut_diff=$(mktemp "$_cap_dir/mutation-diff.XXXXXX") || {
  note "mutation-marker guard: cannot create diff file; refusing dispatch"
  finish error guard-failed
}
if ! git -c diff.relative=false diff --no-color --no-ext-diff --no-textconv --find-renames --src-prefix=a/ --dst-prefix=b/ "$BASE" -- > "$_mut_diff"; then
  rm -f "$_mut_diff"
  note "mutation-marker guard: git diff failed; refusing dispatch"
  finish error guard-failed
fi
# Decode Git's C-quoted header paths, including octal UTF-8 bytes. Emit NUL records
# so tabs, newlines, and backslashes survive the handoff to Bash unchanged.
while IFS= read -r -d '' _tf && IFS= read -r -d '' _count; do
  _mut_record "$_tf" "$_count"
done < <(LC_ALL=C awk '
  function unquote(s,    out,i,c,n,j,e,codes) {
    if (substr(s,1,1) != "\"") return s
    s=substr(s,2,length(s)-2)
    out=""
    for (i=1;i<=length(s);i++) {
      c=substr(s,i,1)
      if (c == "\\") {
        c=substr(s,++i,1)
        if (c ~ /[0-7]/) {
          n=c+0
          for (j=0;j<2 && substr(s,i+1,1) ~ /[0-7]/;j++) n=n*8+substr(s,++i,1)
          c=sprintf("%c",n)
        } else {
          e=index("abtnvfr",c)
          if (e) { split("7 8 9 10 11 12 13",codes," "); c=sprintf("%c",codes[e]) }
        }
      }
      out=out c
    }
    return out
  }
  function flush() { if (count) printf "%s%c%d%c",path,0,count,0; count=0 }
  /^diff --git / { flush(); path=""; hunk=0; next }
  /^\+\+\+ / && !hunk {
    path=substr($0,5); sub(/\t$/, "", path); path=unquote(path)
    if (path == "/dev/null") path=""; else path=substr(path,3)
    next
  }
  /^@@ / { hunk=1; next }
  hunk && path != "" && /^\+/ && /(\/\/|#)[[:space:]]*MUT([[:space:]:]|$)/ { count++ }
  END { flush() }
' "$_mut_diff")
rm -f "$_mut_diff"
while IFS= read -r -d '' _uf; do
  [ -f "$_mut_root/$_uf" ] || continue
  _count=$(grep -cE "$_mut_re" "$_mut_root/$_uf" || true)
  [ "$_count" -eq 0 ] || _mut_record "$_uf" "$_count"
done < <(git -C "$_mut_root" ls-files -z --others --exclude-standard)
if [ -n "$_mut_hit" ]; then
  _compat="DISPATCH=fail: mutation marker (// MUT / # MUT) present in the dispatched change ($_mut_hit) — a mutation-test sentinel was not restored before the build/commit. Restore the tree to its pre-mutation state and re-dispatch. A leftover mutant must be removed; only a dedicated mutation-suite file named test-mutants* is exempt by default."
  _reached_pending=rejected/mutation-marker
  report_fail "${_compat#DISPATCH=fail: }"
  finish rejected mutation-marker
fi
}

guard_scope() {
  local _scope_paths _scope_committed _scope_added _scope_status
  local _f _record _field _original
if [ ${#allow_paths[@]} -gt 0 ]; then
  _scope_paths=()
  _scope_committed="$_cap_dir/scope-committed"
  _scope_added="$_cap_dir/scope-added"
  git -c diff.relative=false diff --no-renames --name-only -z "$BASE"..HEAD -- :/ > "$_scope_committed" || die internal "scope check failed: git diff failed"
  git -c diff.relative=false log --no-renames -z --diff-filter=A --format= --name-only "$BASE"..HEAD -- :/ > "$_scope_added" || die internal "scope check failed: git log failed"
  while IFS= read -r -d '' _f; do [ -z "$_f" ] || _scope_paths+=("$_f"); done < "$_scope_committed"
  while IFS= read -r -d '' _f; do [ -z "$_f" ] || _scope_paths+=("$_f"); done < "$_scope_added"
  _scope_status="$_cap_dir/scope-status"
  if ! git status --porcelain=v2 -z --untracked-files=all -- :/ > "$_scope_status"; then
    die internal "scope check failed: git status could not enumerate changed paths"
  fi
  while IFS= read -r -d '' _record <&3; do
    case "$_record" in
      '1 '*) _f=$_record; for _field in 1 2 3 4 5 6 7 8; do _f=${_f#* }; done ;;
      '2 '*) _f=$_record; for _field in 1 2 3 4 5 6 7 8 9; do _f=${_f#* }; done
        IFS= read -r -d '' _original <&3 || die internal "scope check failed: incomplete rename record"
        _scope_paths+=("$_original") ;;
      '? '*) _f=${_record#* } ;;
      'u '*) _f=$_record; for _field in 1 2 3 4 5 6 7 8 9 10; do _f=${_f#* }; done ;;
      *) die internal "scope check failed: unknown status record" ;;
    esac
    _scope_paths+=("$_f")
  done 3< "$_scope_status"
  for _f in ${_scope_paths[@]+"${_scope_paths[@]}"}; do
    [ -z "$_f" ] && continue
    if ! matches_allowlist "$_f" "${allow_paths[@]}"; then
      printf -v _compat 'DISPATCH=fail: scope gate: out-of-scope file changed: %s\n' "$_f"
      _reached_pending=rejected/scope
      report_fail "${_compat#DISPATCH=fail: }" err
      finish rejected scope
    fi
  done
fi
}
