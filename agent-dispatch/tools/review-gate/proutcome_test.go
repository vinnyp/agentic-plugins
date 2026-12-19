package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func outcomeFixture(t *testing.T) (string, string) {
	t.Helper()
	root := recordRepo(t)
	root, _ = filepath.EvalSymlinks(root)
	fixtureGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "initial")
	t.Chdir(root)
	return root, gitOutput(root, "rev-parse", "HEAD")
}
func TestPRBodyAfterReviewAndFix(t *testing.T) {
	root, head := outcomeFixture(t)
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	stubResult(t, 0, "untrusted review prose", "DISPATCH_REVIEW_COMMIT="+head+"\nDISPATCH_RESULT kind=ok reason=review\n")
	rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"), "--workdir", root, "--expect-head", head[:12])
	if rc != 0 {
		t.Fatalf("gate %d %s", rc, out)
	}
	fixtureGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "fix")
	rc, out = runCapt(t, "pr-body")
	if rc != 0 || !strings.Contains(out, "RAN (different model, agy)") || !strings.Contains(out, "`"+head[:12]+"` — 1 commit beyond it") || strings.Contains(out, "untrusted") {
		t.Fatalf("review count rc=%d %s", rc, out)
	}
}
func TestPRBodyMissingAndValidation(t *testing.T) {
	root, head := outcomeFixture(t)
	rc, out := runCapt(t, "pr-body")
	if rc != 16 || out != outcomeMarker+"\n**Different-model review:** NOT RUN — no-outcome\n" {
		t.Fatalf("missing %d %s", rc, out)
	}
	branch := gitOutput(root, "symbolic-ref", "--short", "HEAD")
	s := briefSafety{root: root, head: head}
	for _, verdict := range []string{"error", "not-run"} {
		line := fmt.Sprintf("CROSS_MODEL_RESULT outcome=%s runtime=none reason=test-reason commit=none range=none attempts=none", verdict)
		path, err := writeOutcome(s, []string{line}, verdict)
		if err != nil {
			t.Fatal(err)
		}
		// writeOutcome normally receives the original brief paths from cross-model.
		data := readFile(t, path) + "brief.1.path=brief.md\n"
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		rc, out = runCapt(t, "pr-body", "--outcome", path)
		if rc != 0 || !strings.Contains(out, outcomeVerdict(verdict, "none", "test-reason")) || !strings.Contains(out, "no reviewed commit") {
			t.Fatalf("render %d %s", rc, out)
		}
		for _, bad := range []string{
			strings.Replace(data, "checkout="+root, "checkout=/other", 1),
			strings.Replace(data, "branch="+branch, "branch=other", 1),
			data + "malformed\n", data + "unknown=hello\n", strings.Replace(data, "aggregate="+verdict, "aggregate=ran", 1),
			strings.Replace(data, "runtime=none", "runtime=evil", 1),
			strings.Replace(data, "reason=test-reason", "reason=prose here", 1),
			strings.Replace(data, "commit=none", "commit=xyz", 1),
			strings.Replace(data, "attempts=none", "attempts=evil", 1),
		} {
			os.WriteFile(path, []byte(bad), 0600)
			rc, _, stderr := runCaptAll(t, "pr-body", "--outcome", path)
			if rc != 1 {
				t.Fatalf("malformed accepted: %d %s", rc, bad)
			}
			if strings.HasPrefix(bad, "aggregate=ran\n") && !strings.Contains(stderr, "inconsistent aggregate") {
				t.Fatalf("aggregate consistency diagnostic: %s", stderr)
			}
			if strings.Contains(bad, "checkout=/other") && !strings.Contains(stderr, "outcome is for /other@") {
				t.Fatal(stderr)
			}
		}
	}
}
func TestPRBodyNonAncestor(t *testing.T) {
	root, head := outcomeFixture(t)
	fixtureGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "later")
	other := gitOutput(root, "rev-parse", "HEAD")
	fixtureGit(t, root, "checkout", "--detach", head)
	s := briefSafety{root: root, head: head, briefPaths: []string{"brief"}}
	path, err := writeOutcome(s, []string{"CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=" + other + " range=none attempts=ok:review:0:5:default"}, "ran")
	if err != nil {
		t.Fatal(err)
	}
	rc, out := runCapt(t, "pr-body", "--outcome", path)
	if rc != 0 || !strings.Contains(out, "**Different-model review:** STALE — reviewed commit is not an ancestor of HEAD") {
		t.Fatalf("%d %s", rc, out)
	}
}
func TestPRCheckGH(t *testing.T) {
	dir := t.TempDir()
	gh := filepath.Join(dir, "gh")
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	t.Setenv("GH_REPO", "wrong/repo")
	t.Setenv("GH_HOST", "example.invalid")
	t.Setenv("GH_ENTERPRISE_TOKEN", "test-only")
	for _, tc := range []struct {
		body, expected string
		code           int
	}{
		{outcomeMarker + "\n**Different-model review:** RAN (different model, codex)", "result=present verdict=ran runtime=codex reason=none", 0},
		{outcomeMarker + "\n**Different-model review:** NOT RUN — no-outcome", "result=present verdict=not-run runtime=none reason=no-outcome", 0},
		{outcomeMarker + "\n**Different-model review:** ERROR — head-moved (holds the PR)", "result=present verdict=error runtime=none reason=head-moved", 0},
		{outcomeMarker + "\r\n**Different-model review:** RAN (different model, agy)\r\n", "result=present verdict=ran runtime=agy reason=none", 0},
		{outcomeMarker + "\r**Different-model review:** RAN (different model, agy)\r", "result=present verdict=ran runtime=agy reason=none", 0},
		{"plain PR", "result=no-outcome", 16},
		{outcomeMarker + "\n**Different-model review:** RAN", "result=no-outcome", 16},
		{"**Different-model review:** RAN (different model, agy)", "result=no-outcome", 16},
	} {
		script := `#!/bin/bash
[ "$*" = 'pr view 42 --repo github.com/example/project --json body -q .body' ] || exit 91
[ "${GH_REPO+present}${GH_HOST+present}${GH_ENTERPRISE_TOKEN+present}" = '' ] || exit 92
if read -r line; then exit 93; fi
printf '%s\n' "$TEST_PR_BODY"
`
		os.WriteFile(gh, []byte(script), 0755)
		t.Setenv("TEST_PR_BODY", tc.body)
		rc, out := runCapt(t, "pr-check", "--repo", "example/project", "--pr", "42")
		want := "PR_OUTCOME_CHECK " + tc.expected
		if tc.code == 0 {
			want += " stale=no"
		}
		if rc != tc.code || strings.TrimSpace(out) != want {
			t.Fatalf("gh %d %s", rc, out)
		}
	}
	for _, tc := range []struct{ script, reason string }{
		{"#!/bin/bash\nexit 1\n", "gh-failed"},
		{"#!/bin/bash\nexec sleep 20\n", "gh-timeout"},
	} {
		os.WriteFile(gh, []byte(tc.script), 0755)
		old := prLookupTimeout
		prLookupTimeout = 30 * time.Millisecond
		rc, out := runCapt(t, "pr-check", "--repo", "example/project", "--pr", "42")
		prLookupTimeout = old
		if rc != 17 || !strings.Contains(out, "reason="+tc.reason) {
			t.Fatalf("failure %d %s", rc, out)
		}
	}
	for _, args := range [][]string{
		{"--repo", "-bad/repo", "--pr", "1"}, {"--repo", ".bad/repo", "--pr", "1"}, {"--repo", "owner/.bad", "--pr", "1"},
		{"--repo", "owner/repo", "--pr", "0"}, {"--repo", "owner/repo", "--pr", "-1"}, {"--repo", "owner/repo", "--pr", "1x"},
	} {
		rc, _ := runCapt(t, append([]string{"pr-check"}, args...)...)
		if rc != 1 {
			t.Fatalf("bad args accepted %v", args)
		}
	}
}
func TestExpectHeadPreflightAndMovement(t *testing.T) {
	root, head := outcomeFixture(t)
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy,codex")
	t.Setenv("REVIEW_GATE_CODEX_BACKUP", "enabled")
	b := writeBrief(t, "b")
	calls := stubResult(t, 14, "review", "DISPATCH_REVIEW_COMMIT="+head+"\nDISPATCH_RESULT kind=unavailable reason=smoke-probe-failed\n")
	s := briefSafety{root: root, head: head, briefPaths: []string{b}}
	path, err := writeOutcome(s, []string{"CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=" + head + " range=none attempts=none"}, "ran")
	if err != nil {
		t.Fatal(err)
	}
	fixtureGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "later")
	rc, _, stderr := runCaptAll(t, "cross-model", "--brief", b, "--workdir", root, "--expect-head", head)
	if rc != 1 || !strings.Contains(stderr, "review-gate: --expect-head: "+root+" is at ") {
		t.Fatalf("mismatch %d %s", rc, stderr)
	}
	if _, err := os.Stat(calls); !os.IsNotExist(err) {
		t.Fatal("worker ran")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("stale outcome survived")
	}
	for _, bad := range []string{"", "HEAD", "xyz", "deadbeef", strings.Repeat("0", 40)} {
		rc, _ = runCapt(t, "cross-model", "--brief", b, "--workdir", root, "--expect-head", bad)
		if rc != 1 {
			t.Fatalf("invalid head accepted %q", bad)
		}
	}
	current := gitOutput(root, "rev-parse", "HEAD")
	rc, out := runCapt(t, "cross-model", "--brief", b, "--brief", b, "--workdir", root, "--expect-head", current)
	if rc != 17 || !strings.Contains(out, "reason=head-moved") || !strings.Contains(out, "attempts=error:head-moved:") || !strings.Contains(out, "reason=skipped-after-head-moved") || strings.Count(readFile(t, calls), "\n") != 1 {
		t.Fatalf("moved %d %s", rc, out)
	}
}

func TestBuildCommitLaunchesReview(t *testing.T) {
	helper, err := filepath.Abs("../../bin/review-build-commit.sh")
	if err != nil {
		t.Fatal(err)
	}
	personas, _ := briefFixture(t)
	closing, err := filepath.Abs("../../templates/review-brief-closing.md")
	if err != nil {
		t.Fatal(err)
	}
	root, head := outcomeFixture(t)
	fixtureGit(t, root, "checkout", "-qb", "build-task")
	os.WriteFile(filepath.Join(root, "task.txt"), []byte("change\n"), 0600)
	paths := filepath.Join(t.TempDir(), "paths")
	os.WriteFile(paths, []byte("task.txt\n"), 0600)
	cmd := exec.Command(helper, "--paths-file", paths, "--message", "feat: task", "--base", head)
	cmd.Dir = root
	cmd.Env = append(os.Environ(), "GIT_AUTHOR_NAME=Test", "GIT_AUTHOR_EMAIL=test@example.invalid", "GIT_COMMITTER_NAME=Test", "GIT_COMMITTER_EMAIL=test@example.invalid")
	data, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("helper %v %s", err, data)
	}
	fields := map[string]string{}
	for _, line := range strings.Split(string(data), "\n") {
		key, value, _ := strings.Cut(line, "=")
		fields[key] = value
	}
	t.Setenv("REVIEW_GATE_PERSONA_DIR", personas)
	rc, out := runCapt(t, "brief", "--persona", "peer-code-reviewer", "--mode", "build", "--for", "cross-model", "--range", fields["REVIEW_RANGE"], "--repo-root", root, "--closing-template", closing)
	if rc != 0 {
		t.Fatalf("brief %d %s", rc, out)
	}
	brief := filepath.Join(t.TempDir(), "brief")
	os.WriteFile(brief, []byte(out), 0600)
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	calls := stubResult(t, 0, "review", "DISPATCH_REVIEW_COMMIT="+fields["REVIEW_HEAD"]+"\nDISPATCH_RESULT kind=ok reason=review\n")
	rc, out = runCapt(t, "cross-model", "--brief", brief, "--workdir", root, "--expect-head", fields["REVIEW_HEAD"])
	if rc != 0 || !strings.Contains(out, "outcome=ran runtime=agy") || strings.Count(readFile(t, calls), "\n") != 1 {
		t.Fatalf("launch %d %s", rc, out)
	}
}

func TestExpectHeadLastCommit(t *testing.T) {
	for _, tc := range []struct {
		name, report, result, want string
		rc, code                   int
	}{
		{"empty-environment", "DISPATCH_REVIEW_COMMIT=\n", "error reason=environment", "outcome=not-run runtime=agy reason=environment", 3, 16},
		{"invalid-environment", "DISPATCH_REVIEW_COMMIT=invalid\n", "error reason=environment", "outcome=not-run runtime=agy reason=environment", 3, 16},
		{"forged-earlier", "DISPATCH_REVIEW_COMMIT=" + strings.Repeat("f", 40) + "\nDISPATCH_REVIEW_COMMIT=MATCH\n", "ok reason=review", "outcome=ran runtime=agy reason=review", 0, 0},
		{"mismatching-last", "DISPATCH_REVIEW_COMMIT=MATCH\nDISPATCH_REVIEW_COMMIT=" + strings.Repeat("f", 40) + "\n", "ok reason=review", "reason=head-moved", 0, 17},
		{"missing-success", "", "ok reason=review", "reason=no-reviewed-commit", 0, 17},
		{"empty-success", "DISPATCH_REVIEW_COMMIT=\n", "ok reason=review", "reason=no-reviewed-commit", 0, 17},
		{"interrupted", "DISPATCH_REVIEW_COMMIT=" + strings.Repeat("f", 40) + "\n", "interrupted reason=signal", "attempts=interrupted:signal:", 130, 16},
	} {
		t.Run(tc.name, func(t *testing.T) {
			root, head := outcomeFixture(t)
			t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy,codex")
			if tc.rc == 3 {
				t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
			}
			t.Setenv("REVIEW_GATE_CODEX_BACKUP", "enabled")
			calls := stubResult(t, tc.rc, "review", strings.ReplaceAll(tc.report, "MATCH", head)+"DISPATCH_RESULT kind="+tc.result+"\n")
			rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"), "--workdir", root, "--expect-head", head)
			if rc != tc.code || !strings.Contains(out, tc.want) || strings.Count(readFile(t, calls), "\n") != 1 {
				t.Fatalf("last commit contract: rc=%d %s", rc, out)
			}
		})
	}
}

func TestPRBodyCommitCounts(t *testing.T) {
	root, head := outcomeFixture(t)
	s := briefSafety{root: root, head: head, briefPaths: []string{"brief"}}
	path, err := writeOutcome(s, []string{"CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=" + head + " range=none attempts=none"}, "ran")
	if err != nil {
		t.Fatal(err)
	}
	for n := 0; n <= 2; n++ {
		if n > 0 {
			fixtureGit(t, root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "fix")
		}
		rc, out := runCapt(t, "pr-body", "--outcome", path)
		noun := "commits"
		if n == 1 {
			noun = "commit"
		}
		want := fmt.Sprintf("%d %s beyond it", n, noun)
		if rc != 0 || !strings.Contains(out, want) {
			t.Fatalf("commit count %d: rc=%d %s", n, rc, out)
		}
	}
}

func TestPRBodyMultipleBriefs(t *testing.T) {
	root, head := outcomeFixture(t)
	s := briefSafety{root: root, head: head, briefPaths: []string{"one", "two"}}
	first := "CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=" + head + " range=none attempts=none"
	for _, tc := range []struct{ second, aggregate, headline string }{
		{"CROSS_MODEL_RESULT outcome=error runtime=codex reason=head-moved commit=none range=none attempts=none", "error", "ERROR — head-moved (holds the PR)"},
		{"CROSS_MODEL_RESULT outcome=ran runtime=codex reason=review commit=" + head + " range=none attempts=none", "ran", "RAN (different model, agy, codex)"},
	} {
		path, err := writeOutcome(s, []string{first, tc.second}, tc.aggregate)
		if err != nil {
			t.Fatal(err)
		}
		rc, out := runCapt(t, "pr-body", "--outcome", path)
		if rc != 0 || !strings.Contains(out, "**Different-model review:** "+tc.headline) || strings.Index(out, "- brief 1: RAN") < 0 || strings.Index(out, "- brief 2:") < strings.Index(out, "- brief 1:") {
			t.Fatalf("multi-brief headline/order: %d %s", rc, out)
		}
	}
	path, _ := writeOutcome(s, []string{strings.Replace(first, "runtime=agy", "runtime=none", 1)}, "ran")
	rc, _, stderr := runCaptAll(t, "pr-body", "--outcome", path)
	if rc != 1 || !strings.Contains(stderr, "ran without runtime") {
		t.Fatalf("ran without runtime accepted: %d %s", rc, stderr)
	}
}

func TestPRBodyLogFailures(t *testing.T) {
	for _, reason := range []string{"log-append-failed", "log-close-failed"} {
		t.Run(reason, func(t *testing.T) {
			root, head := outcomeFixture(t)
			t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
			stubResult(t, 0, "review", "DISPATCH_REVIEW_COMMIT="+head+"\nDISPATCH_RESULT kind=ok reason=review\n")
			log := filepath.Join(root, "review.md")
			if err := os.WriteFile(log, []byte("log\n"), 0600); err != nil {
				t.Fatal(err)
			}
			old := appendOutcomeLog
			appendOutcomeLog = func(f *os.File, _ string) error {
				if reason == "log-close-failed" {
					return f.Close()
				}
				return fmt.Errorf("append failed")
			}
			t.Cleanup(func() { appendOutcomeLog = old })
			rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"), "--workdir", root, "--log", log)
			if rc != 17 || !strings.Contains(out, "outcome=ran") {
				t.Fatalf("log failure gate: %d %s", rc, out)
			}
			path, err := outcomePath(briefSafety{root: root})
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(readFile(t, path), "aggregate_reason="+reason+"\n") {
				t.Fatal("missing aggregate reason")
			}
			rc, out = runCapt(t, "pr-body")
			if rc != 0 || !strings.Contains(out, "**Different-model review:** ERROR — "+reason+" (holds the PR)") {
				t.Fatalf("log failure headline: %d %s", rc, out)
			}
		})
	}
}

func TestPROutcomeVerbHelp(t *testing.T) {
	for _, verb := range []string{"pr-body", "pr-check"} {
		rc, _, stderr := runCaptAll(t, verb, "--help")
		want := readFile(t, filepath.Join("../../test/conformance/contract/help", verb+".txt"))
		if rc != 0 || stderr != want {
			t.Fatalf("%s help snapshot: rc=%d %s", verb, rc, stderr)
		}
		rc, _, stderr = runCaptAll(t, verb, "stray")
		if rc != 1 || !strings.Contains(stderr, "Usage of "+verb+":") {
			t.Fatalf("%s stray usage: rc=%d %s", verb, rc, stderr)
		}
	}
}

func TestPRCheckStaleAndMixedRuntimes(t *testing.T) {
	old := prBodyLookup
	t.Cleanup(func() { prBodyLookup = old })
	for _, tc := range []struct{ headline, want string }{
		{"STALE — reviewed commit is not an ancestor of HEAD", "verdict=stale runtime=none reason=not-ancestor stale=yes"},
		{"RAN (different model, agy, codex)", "verdict=ran runtime=agy,codex reason=none stale=no"},
	} {
		prBodyLookup = func(string, string) (string, error) {
			return outcomeMarker + "\n**Different-model review:** " + tc.headline, nil
		}
		rc, out := runCapt(t, "pr-check", "--repo", "example/project", "--pr", "42")
		if rc != 0 || !strings.Contains(out, tc.want) {
			t.Fatalf("headline check: %d %s", rc, out)
		}
	}
}
