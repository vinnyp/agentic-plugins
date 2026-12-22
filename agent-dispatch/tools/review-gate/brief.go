package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type repeated []string

const requirementsModeAddendum = "\n**Requirements-mode addendum:** the per-row disposition table required above is part of the return format — append it after your persona's structure. The closing's \"and nothing else\" does not waive it.\n"

func (r *repeated) String() string     { return strings.Join(*r, ",") }
func (r *repeated) Set(v string) error { *r = append(*r, v); return nil }

// resolveClosingTemplate returns the path to templates/review-brief-closing.md when
// --closing-template is omitted: next to the binary (<plugin>/.bin/review-gate ->
// <plugin>/templates/...), else $CLAUDE_PLUGIN_ROOT/templates/. A robust default means
// the brief never crashes on an empty flag regardless of how the skill invokes it.
func resolveClosingTemplate(flagVal string) string {
	if flagVal != "" {
		return flagVal
	}
	if exe, err := os.Executable(); err == nil {
		if real, e := filepath.EvalSymlinks(exe); e == nil {
			exe = real
		}
		cand := filepath.Join(filepath.Dir(exe), "..", "templates", "review-brief-closing.md")
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	if root := os.Getenv("CLAUDE_PLUGIN_ROOT"); root != "" {
		return filepath.Join(root, "templates", "review-brief-closing.md")
	}
	return ""
}

// resolveRepoRoot returns the absolute directory the brief's target paths are relative
// to. A brief that names paths but no root is only resolvable by luck: the reviewer
// runtime's cwd may be the shared checkout rather than the worktree under review (and
// agy does not load worktrees at all), so a reviewer handed a bare relative path can
// silently read the WRONG file — or nothing — and review the brief's own prose instead
// of the code. Emitting the root is what makes "paths, never excerpts" actionable.
//
// Order: explicit --repo-root, else the git toplevel of cwd, else cwd. It never fails
// the brief: a root is always better than none, and an unresolvable one is not worth
// blocking a review over.
func resolveRepoRoot(flagVal string) string {
	if flagVal != "" {
		if abs, err := filepath.Abs(flagVal); err == nil {
			return abs
		}
		return flagVal
	}
	if out, err := gitBytes(".", "rev-parse", "--show-toplevel"); err == nil {
		if root := strings.TrimSpace(string(out)); root != "" {
			return root
		}
	}
	if cwd, err := os.Getwd(); err == nil {
		return cwd
	}
	return ""
}

// targetExists reports whether a brief target path resolves to something the
// reviewer could actually open. A relative path is resolved against the repo
// root the brief prints ONLY, matching the root the reviewer is told to use.
// That makes a target that exists only in the caller's cwd fail closed instead
// of passing validation for a file absent from the declared checkout.
func targetExists(root, p string) bool {
	if p == "" {
		return false
	}
	cands := []string{p}
	if !filepath.IsAbs(p) && root != "" {
		cands = []string{filepath.Join(root, p)}
	}
	for _, c := range cands {
		if _, err := os.Stat(c); err == nil {
			return true
		}
	}
	return false
}

func isGitRepo(dir string) bool {
	if dir == "" {
		return false
	}
	_, err := gitBytes(dir, "rev-parse", "--git-dir")
	return err == nil
}

// validateTargets fails a brief that names something the reviewer cannot open.
//
// A brief is a promise that its targets are real. Emitting a typo'd --source, a
// --spec that was moved, or a --range that no longer resolves produces a brief
// byte-indistinguishable from a correct one, and the only thing left to notice
// is the reviewer's own self-report — the same "the check never evaluated its
// subject" shape the review gate exists to catch. Fail closed here instead.
//
// The --range probe is skipped when the root is not a git repo, so a brief
// authored against a non-repo directory is not failed for a check that cannot run.
func validateTargets(root string, specs, sources []string, rng string) error {
	for _, group := range [][]string{specs, sources} {
		for _, p := range group {
			if !targetExists(root, p) {
				return fmt.Errorf("target path not found: %s (resolved against repo root %s)", p, root)
			}
		}
	}
	if rng != "" && isGitRepo(root) {
		if _, err := gitBytes(root, "rev-list", "-1", rng, "--"); err != nil {
			return fmt.Errorf("--range %q does not resolve in %s", rng, root)
		}
	}
	return nil
}

// resolveRange pins both endpoints before the brief leaves the live repository.
func resolveRange(root, value string) (string, error) {
	if value == "" {
		return value, nil
	}
	sep := ".."
	if strings.Contains(value, "...") {
		sep = "..."
	}
	ends := strings.Split(value, sep)
	if len(ends) != 2 {
		return "", fmt.Errorf("--range: range must be A..B or A...B")
	}
	if !isGitRepo(root) {
		return value, nil
	}
	for i, end := range ends {
		if end == "" {
			end = "HEAD"
		}
		out, err := gitBytes(root, "rev-parse", "--verify", "--end-of-options", end+"^{commit}")
		if err != nil {
			return "", fmt.Errorf("--range %q does not resolve in %s", value, root)
		}
		ends[i] = strings.TrimSpace(string(out))
	}
	return strings.Join(ends, sep), nil
}

func cmdBrief(args []string) int {
	fs := flag.NewFlagSet("brief", flag.ContinueOnError)
	persona := fs.String("persona", "", "peer-X-reviewer slug")
	mode := fs.String("mode", "", "design|build|requirements")
	forRoute := fs.String("for", "", "claude|cross-model")
	rng := fs.String("range", "", "SHA..range (build mode)")
	what := fs.String("what", "", "what the change should do")
	tmpl := fs.String("closing-template", "", "path to review-brief-closing.md")
	repoRoot := fs.String("repo-root", "", "absolute dir the target paths resolve against (default: git toplevel of cwd)")
	var specs, sources repeated
	fs.Var(&specs, "spec", "spec path (design mode; repeatable)")
	fs.Var(&sources, "source", "contract source to read (repeatable)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if *mode != "design" && *mode != "build" && *mode != "requirements" {
		fmt.Fprintln(os.Stderr, "brief: --mode must be design|build|requirements")
		return 1
	}
	if *forRoute != "claude" && *forRoute != "cross-model" {
		fmt.Fprintln(os.Stderr, "brief: --for must be claude|cross-model")
		return 1
	}
	// mode gates --spec vs --range
	if *mode == "design" || *mode == "requirements" {
		if len(specs) == 0 || *rng != "" {
			fmt.Fprintf(os.Stderr, "brief: %s mode requires --spec and forbids --range\n", *mode)
			return 1
		}
	} else {
		if *rng == "" || len(specs) > 0 {
			fmt.Fprintln(os.Stderr, "brief: build mode requires --range and forbids --spec")
			return 1
		}
	}
	dir, version, err := resolvePersonaDir()
	if err != nil {
		fmt.Fprintln(os.Stderr, "brief: cannot resolve persona dir:", err)
		return 2
	}
	valid, err := validPersonas(dir)
	if err != nil {
		return 2
	}
	if !contains(valid, *persona) {
		fmt.Fprintf(os.Stderr, "brief: unknown persona %q; valid: %s\n", *persona, strings.Join(valid, ", "))
		return 1
	}
	closing, err := os.ReadFile(resolveClosingTemplate(*tmpl))
	if err != nil {
		fmt.Fprintln(os.Stderr, "brief: cannot read closing template:", err)
		return 2
	}
	root := resolveRepoRoot(*repoRoot)
	if err := validateTargets(root, specs, sources, *rng); err != nil {
		fmt.Fprintln(os.Stderr, "brief:", err)
		return 1
	}

	resolvedRange, err := resolveRange(root, *rng)
	if err != nil {
		fmt.Fprintln(os.Stderr, "brief:", err)
		return 1
	}

	var b strings.Builder
	if *forRoute == "cross-model" {
		body, err := readPersonaBody(dir, *persona)
		if err != nil {
			return 2
		}
		b.WriteString(body)
		b.WriteString("\n\n---\n\n")
	}
	fmt.Fprintf(&b, "# Review brief - %s (%s mode)\n", *persona, *mode)
	fmt.Fprintf(&b, "persona-version: %s\n\n", version)
	if root != "" {
		fmt.Fprintf(&b, "repo root: %s\n", root)
		b.WriteString("Every path below is relative to that root. READ them — the brief does not\n" +
			"quote the code, and an excerpt is not the subject under review.\n\n")
	}
	switch *mode {
	case "design":
		b.WriteString("Review the following DESIGN SPEC for soundness (consultant mode):\n")
		for _, s := range specs {
			fmt.Fprintf(&b, "- %s\n", s)
		}
	case "requirements":
		b.WriteString("Review the following REQUIREMENTS DOCUMENT (WHAT-level rows; judge behavior and verifiability, not missing mechanisms):\n")
		for _, s := range specs {
			fmt.Fprintf(&b, "- %s\n", s)
		}
		b.WriteString("\nYour review MUST end with a per-row disposition table over the document's row IDs (Req-IDs, and any E-/M-family rows §2 defines):\n" +
			"| Row ID | disposition |\n" +
			"with exactly three values: ALIGN, OBJECT (finding-id), ABSTAIN (out of lens).\n" +
			"A review with no findings and no disposition table has not run.\n")
	default:
		fmt.Fprintf(&b, "Verify the following DIFF against the real contracts:\n- range: %s\n", resolvedRange)
		b.WriteString(mutationCheckRule)
	}
	if len(sources) > 0 {
		b.WriteString("\nContract sources to READ:\n")
		for _, s := range sources {
			fmt.Fprintf(&b, "- %s\n", s)
		}
	}
	if *what != "" {
		fmt.Fprintf(&b, "\nWhat it should do: %s\n", *what)
	}
	b.WriteString("\n")
	b.Write(closing)
	if *mode == "requirements" {
		b.WriteString(requirementsModeAddendum)
	}
	fmt.Fprint(os.Stdout, b.String())
	return 0
}

func contains(xs []string, x string) bool {
	for _, v := range xs {
		if v == x {
			return true
		}
	}
	return false
}

// mutationCheckRule is appended to every build-mode brief (both routes), so
// every reviewer the gate dispatches gets the same mutation-check contract
// (foundry#259): a mutant counts as CAUGHT only when the hazard's own failure
// text appears AND it disappears when only the hazard test is deselected (the
// knock-out). A control mutant is recommended: it shows only that one other
// failure does not print the text.
const mutationCheckRule = "\nMutation checks (required for any mutant you report): run each one through " +
	"`mutation-verify.sh`, in an isolated copy or worktree (never a checkout another reviewer is using), with BOTH " +
	"`--expect-fail-output '<the line only the hazard test prints when it fails>'` AND " +
	"`--knockout-cmd '<the same test command with only the hazard test deselected>'` plus its required scope proof. " +
	"The knock-out is supported only for cargo, go and pytest, in these exact forms: cargo test -q (no positional " +
	"filter, no -- section) + -- --exact --skip <path::name> with --knockout-expect-output '1 filtered out'; go test -v -count=1 " +
	"<one package> + -skip '^TestName$' (or '^TestName$/^row$' for one table row) with --knockout-delta-line " +
	"'=== RUN '; pytest -q <path> + --deselect <full node id> with --knockout-expect-output '1 deselected'. The tool " +
	"sums every count line and counts the RUN lines itself. For any other runner (node included), record the mutant " +
	"as UNPROVEN until a verified exact form exists. A control mutant (`--control-sed` or `--control-cmd` with " +
	"`--control-expect-fail-output`) is recommended, not required; a control refusal stands; record every control " +
	"you tried, including refused ones. Copy mode (--copy-root) requires a control, which runs first as a canary; a copy-mode or parallel exit 1 or 3 is INCONCLUSIVE until a serial in-place run confirms it. Every CAUGHT you report quotes the verdict's matched: text and its knock-out " +
	"and control clauses; a CAUGHT whose knock-out clause says it did not run, or whose deselect is not one of these " +
	"exact forms, is UNPROVEN. If mutation-verify.sh is unavailable, the runner cannot deselect the single hazard " +
	"test, or no hazard-specific text exists, record that mutant as UNPROVEN, never CAUGHT.\n"
