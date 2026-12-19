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
		t.Fatalf("AE15 rc=%d %s", rc, out)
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
			data + "malformed\n", data + "unknown=hello\n", data + "aggregate=ran\n",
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
	if rc != 0 || !strings.Contains(out, "reviewed commit is not an ancestor of HEAD") {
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
		if rc != tc.code || strings.TrimSpace(out) != "PR_OUTCOME_CHECK "+tc.expected {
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
	personas, err := filepath.Abs("../../../peer-reviewer-agents/agents")
	if err != nil {
		t.Fatal(err)
	}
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
