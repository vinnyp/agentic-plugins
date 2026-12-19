package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const outcomeMarker = "<!-- cross-model-outcome -->"

var outcomeToken = regexp.MustCompile(`^[a-z0-9-]+$`)
var positiveNumber = regexp.MustCompile(`^[1-9][0-9]*$`)

type prOutcome struct {
	aggregate       string
	aggregateReason string
	briefs          []map[string]string
}

func parseOutcome(data string, checkout, branch string) (prOutcome, error) {
	result := prOutcome{}
	values := map[string]string{}
	lines := strings.Split(strings.TrimSuffix(data, "\n"), "\n")
	for _, line := range lines {
		key, value, ok := strings.Cut(line, "=")
		if !ok || value == "" || values[key] != "" || strings.ContainsAny(value, "\r\x00") {
			return result, fmt.Errorf("malformed outcome line")
		}
		values[key] = value
	}
	if values["checkout"] != checkout || values["branch"] != branch {
		return result, fmt.Errorf("outcome is for %s@%s", values["checkout"], values["branch"])
	}
	if !positiveNumber.MatchString(values["briefs"]) {
		return result, fmt.Errorf("invalid brief count")
	}
	count, err := strconv.Atoi(values["briefs"])
	if err != nil || count > len(lines) {
		return result, fmt.Errorf("invalid brief count")
	}
	if _, err := time.Parse(time.RFC3339, values["written_at"]); err != nil {
		return result, fmt.Errorf("invalid written_at")
	}
	if !commitSHA.MatchString(values["head"]) {
		return result, fmt.Errorf("invalid head")
	}
	result.aggregate = values["aggregate"]
	if !contains([]string{"ran", "not-run", "error"}, result.aggregate) {
		return result, fmt.Errorf("invalid aggregate")
	}
	known := map[string]bool{"aggregate_reason": true, "aggregate": true, "written_at": true, "briefs": true, "checkout": true, "branch": true, "head": true}
	aggregate := "ran"
	for i := 1; i <= count; i++ {
		fields := map[string]string{}
		for _, name := range []string{"path", "outcome", "runtime", "reason", "commit", "range", "attempts"} {
			key := fmt.Sprintf("brief.%d.%s", i, name)
			known[key] = true
			fields[name] = values[key]
			if fields[name] == "" {
				return result, fmt.Errorf("missing %s", key)
			}
		}
		if !contains([]string{"ran", "not-run", "error"}, fields["outcome"]) || !contains([]string{"agy", "codex", "none"}, fields["runtime"]) || !outcomeToken.MatchString(fields["reason"]) || (fields["commit"] != "none" && !commitSHA.MatchString(fields["commit"])) {
			return result, fmt.Errorf("invalid brief %d", i)
		}
		if fields["outcome"] == "ran" && fields["runtime"] == "none" {
			return result, fmt.Errorf("ran without runtime")
		}
		// The writer's field() removes separators/whitespace, but otherwise retains model and range tokens.
		if strings.IndexFunc(fields["range"], unicode.IsSpace) >= 0 || strings.ContainsAny(fields["range"], ",:") {
			return result, fmt.Errorf("invalid range")
		}
		if fields["attempts"] != "none" {
			for _, attempt := range strings.Split(fields["attempts"], ",") {
				parts := strings.Split(attempt, ":")
				if len(parts) != 5 || !outcomeToken.MatchString(parts[0]) || !outcomeToken.MatchString(parts[1]) {
					return result, fmt.Errorf("invalid attempt")
				}
				for _, n := range parts[2:4] {
					if !regexp.MustCompile(`^[0-9]+$`).MatchString(n) {
						return result, fmt.Errorf("invalid attempt count")
					}
				}
				if parts[4] == "" || strings.IndexFunc(parts[4], unicode.IsSpace) >= 0 {
					return result, fmt.Errorf("invalid attempt model")
				}
			}
		}
		if fields["outcome"] == "error" || (fields["outcome"] == "not-run" && aggregate == "ran") {
			aggregate = fields["outcome"]
		}
		result.briefs = append(result.briefs, fields)
	}
	for key := range values {
		if !known[key] {
			return result, fmt.Errorf("unknown outcome key %q", key)
		}
	}
	result.aggregateReason = values["aggregate_reason"]
	if result.aggregateReason != "" && (!outcomeToken.MatchString(result.aggregateReason) || result.aggregate != "error") {
		return result, fmt.Errorf("invalid aggregate reason")
	}
	if aggregate != result.aggregate && !(result.aggregate == "error" && result.aggregateReason != "") {
		return result, fmt.Errorf("inconsistent aggregate")
	}
	return result, nil
}

func outcomeVerdict(outcome, runtime, reason string) string {
	switch outcome {
	case "ran":
		return "RAN (different model, " + runtime + ")"
	case "error":
		return "ERROR — " + reason + " (holds the PR)"
	default:
		return "NOT RUN — " + reason
	}
}
func cmdPRBody(args []string) int {
	fs := flag.NewFlagSet("pr-body", flag.ContinueOnError)
	file := fs.String("outcome", "", "validated cross-model outcome file (default current checkout and branch)")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 1
	}
	if fs.NArg() != 0 {
		fs.Usage()
		return 1
	}
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	s := briefSafety{root: cwd, repo: pushRepo(cwd)}
	root, branch, err := checkoutIdentity(s)
	if err != nil || gitOutput(root, "rev-parse", "--is-inside-work-tree") != "true" {
		fmt.Fprintln(os.Stderr, "pr-body: not a git checkout")
		return 1
	}
	isDefault := *file == ""
	if isDefault {
		*file, err = outcomePath(s)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
	}
	data, err := os.ReadFile(*file)
	if err != nil {
		if isDefault && os.IsNotExist(err) {
			fmt.Printf("%s\n**Different-model review:** NOT RUN — no-outcome\n", outcomeMarker)
			return 16
		}
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	result, err := parseOutcome(string(data), root, branch)
	if err != nil {
		fmt.Fprintln(os.Stderr, "pr-body:", err)
		return 1
	}
	representative := result.briefs[0]
	for _, brief := range result.briefs {
		if brief["outcome"] == result.aggregate {
			representative = brief
			break
		}
	}
	runtimes := []string{}
	stale := false
	for _, brief := range result.briefs {
		if brief["outcome"] == "ran" && !contains(runtimes, brief["runtime"]) {
			runtimes = append(runtimes, brief["runtime"])
		}
		if brief["commit"] != "none" {
			if _, err := gitBytes(root, "merge-base", "--is-ancestor", brief["commit"], "HEAD"); err != nil {
				stale = true
			}
		}
	}
	headline := outcomeVerdict(result.aggregate, representative["runtime"], representative["reason"])
	if result.aggregate == "ran" {
		headline = outcomeVerdict("ran", strings.Join(runtimes, ", "), "")
	}
	if stale {
		headline = "STALE — reviewed commit is not an ancestor of HEAD"
	}
	if result.aggregateReason != "" {
		headline = outcomeVerdict("error", "none", result.aggregateReason)
	}
	var block strings.Builder
	fmt.Fprintf(&block, "%s\n**Different-model review:** %s\n", outcomeMarker, headline)
	for i, brief := range result.briefs {
		reviewed := "no reviewed commit"
		commit := brief["commit"]
		if commit != "none" {
			if _, err := gitBytes(root, "merge-base", "--is-ancestor", commit, "HEAD"); err != nil {
				reviewed = fmt.Sprintf("`%s` — reviewed commit is not an ancestor of HEAD", strings.ToLower(commit[:12]))
			} else {
				n := gitOutput(root, "rev-list", "--count", commit+"..HEAD")
				if n == "" {
					fmt.Fprintln(os.Stderr, "pr-body: cannot count commits")
					return 2
				}
				noun := "commits"
				if n == "1" {
					noun = "commit"
				}
				reviewed = fmt.Sprintf("`%s` — %s %s beyond it", strings.ToLower(commit[:12]), n, noun)
			}
		}
		fmt.Fprintf(&block, "- brief %d: %s on %s\n", i+1, outcomeVerdict(brief["outcome"], brief["runtime"], brief["reason"]), reviewed)
	}
	fmt.Print(block.String())
	return 0
}

var prLookupTimeout = 30 * time.Second
var prBodyLookup = lookupPRBody

func lookupPRBody(repo, pr string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), prLookupTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "gh", "pr", "view", pr, "--repo", "github.com/"+repo, "--json", "body", "-q", ".body")
	cmd.Env = githubLookupEnv()
	cmd.WaitDelay = time.Second
	data, err := cmd.Output()
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	return string(data), err
}

var ranVerdict = regexp.MustCompile(`^RAN \(different model, (agy|codex|agy, codex|codex, agy)\)$`)
var notRunVerdict = regexp.MustCompile(`^NOT RUN — ([a-z0-9-]+)$`)
var errorVerdict = regexp.MustCompile(`^ERROR — ([a-z0-9-]+) \(holds the PR\)$`)

func cmdPRCheck(args []string) int {
	fs := flag.NewFlagSet("pr-check", flag.ContinueOnError)
	repo := fs.String("repo", "", "GitHub owner/name")
	pr := fs.String("pr", "", "positive PR number")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 1
	}
	if fs.NArg() != 0 || !repoName.MatchString(*repo) || !positiveNumber.MatchString(*pr) {
		fs.Usage()
		fmt.Fprintln(os.Stderr, "pr-check: requires --repo owner/name --pr <positive integer>")
		return 1
	}
	body, err := prBodyLookup(*repo, *pr)
	if err != nil {
		reason := "gh-failed"
		if errors.Is(err, context.DeadlineExceeded) {
			reason = "gh-timeout"
		}
		fmt.Printf("PR_OUTCOME_CHECK result=error reason=%s\n", reason)
		return 17
	}
	body = strings.ReplaceAll(strings.ReplaceAll(body, "\r\n", "\n"), "\r", "\n")
	lines := strings.Split(body, "\n")
	for i, line := range lines {
		if line != outcomeMarker || i+1 >= len(lines) {
			continue
		}
		verdict, ok := strings.CutPrefix(lines[i+1], "**Different-model review:** ")
		if !ok {
			continue
		}
		outcome, runtime, reason := "", "none", "none"
		if m := ranVerdict.FindStringSubmatch(verdict); m != nil {
			outcome, runtime = "ran", m[1]
		}
		if m := notRunVerdict.FindStringSubmatch(verdict); m != nil {
			outcome, reason = "not-run", m[1]
		}
		if m := errorVerdict.FindStringSubmatch(verdict); m != nil {
			outcome, reason = "error", m[1]
		}
		stale := "no"
		if verdict == "STALE — reviewed commit is not an ancestor of HEAD" {
			outcome, reason, stale = "stale", "not-ancestor", "yes"
		}
		if outcome != "" {
			fmt.Printf("PR_OUTCOME_CHECK result=present verdict=%s runtime=%s reason=%s stale=%s\n", outcome, strings.ReplaceAll(runtime, ", ", ","), reason, stale)
			return 0
		}
	}
	fmt.Println("PR_OUTCOME_CHECK result=no-outcome")
	return 16
}
