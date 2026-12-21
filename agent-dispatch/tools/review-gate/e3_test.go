package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestE3OutcomeAgreement(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	for _, tc := range []struct {
		rc              int
		line, aggregate string
		exit            int
	}{
		{0, "ok reason=review", "ran", 0}, {3, "error reason=environment", "not-run", 16}, {2, "error reason=usage", "error", 17},
	} {
		t.Run(tc.aggregate, func(t *testing.T) {
			root := recordRepo(t)
			stubResult(t, tc.rc, "", "DISPATCH_RESULT kind="+tc.line+"\n")
			rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", root, "--brief", writeBrief(t, "a"), "--brief", writeBrief(t, "b"))
			if rc != tc.exit {
				t.Fatalf("exit %d: %s %s", rc, out, stderr)
			}
			assertOutcomeAgreement(t, out, stderr, tc.aggregate)
		})
	}
	t.Run("append-failure", func(t *testing.T) {
		root := recordRepo(t)
		log := filepath.Join(root, "log")
		os.WriteFile(log, []byte("before"), 0600)
		old := appendOutcomeLog
		appendOutcomeLog = func(*os.File, string) error { return fmt.Errorf("injected append failure") }
		defer func() { appendOutcomeLog = old }()
		stubResult(t, 0, "", "DISPATCH_RESULT kind=ok reason=review\n")
		rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", root, "--brief", writeBrief(t, "b"), "--log", log)
		if rc != 17 || !strings.Contains(stderr, "injected append failure") {
			t.Fatalf("log failure %d %s %s", rc, out, stderr)
		}
		assertOutcomeAgreement(t, out, stderr, "error")
	})
}
func assertOutcomeAgreement(t *testing.T, out, stderr, aggregate string) {
	t.Helper()
	_, tail, ok := strings.Cut(stderr, "review-gate: outcome file ")
	if !ok {
		t.Fatal("missing outcome address:", stderr)
	}
	path := strings.SplitN(tail, "\n", 2)[0]
	record := map[string]string{}
	for _, line := range strings.Split(readFile(t, path), "\n") {
		k, v, ok := strings.Cut(line, "=")
		if ok {
			record[k] = v
		}
	}
	if record["aggregate"] != aggregate || !strings.HasSuffix(out, "CROSS_MODEL_RESULT aggregate="+aggregate+"\n") {
		t.Fatalf("aggregate mismatch: file=%v stdout=%s", record, out)
	}
	n := 0
	for _, line := range strings.Split(out, "\n") {
		if !strings.HasPrefix(line, "CROSS_MODEL_RESULT outcome=") {
			continue
		}
		n++
		for _, kv := range strings.Fields(strings.TrimPrefix(line, "CROSS_MODEL_RESULT ")) {
			k, v, _ := strings.Cut(kv, "=")
			if record[fmt.Sprintf("brief.%d.%s", n, k)] != v {
				t.Fatalf("brief %d %s differs: %v stdout=%s", n, k, record, line)
			}
		}
		if record[fmt.Sprintf("brief.%d.path", n)] == "" {
			t.Fatal("missing brief path")
		}
	}
	if record["briefs"] != strconv.Itoa(n) || record["checkout"] == "" || record["branch"] == "" {
		t.Fatal("missing metadata", record)
	}
}

func TestE3SnapshotAndInvalidation(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	root := recordRepo(t)
	b := writeBrief(t, "original")
	os.WriteFile(b, []byte("snapshot bytes\n"), 0600)
	path, _ := outcomePath(briefSafety{root: root})
	if err := safeStateDir(filepath.Dir(path), true); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(path, []byte("aggregate=ran\n"), 0600)
	log := stubDispatchWorkerScript(t, `#!/bin/bash
while [ "$#" -gt 0 ]; do
 if [ "$1" = --brief ]; then brief=$2; fi
 shift
done
cat "$brief" > 'CALLLOG'
printf '%s\n' "$brief" > 'CALLLOG.path'
echo 'DISPATCH_RESULT kind=ok reason=review' >&2
`)
	old := workerPath
	workerPath = func() (string, error) {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatal("stale outcome still present")
		}
		os.WriteFile(b, []byte("changed after preflight\n"), 0600)
		return old()
	}
	rc, _, _ := runCaptAll(t, "cross-model", "--workdir", root, "--brief", b)
	workerPath = old
	if rc != 0 || readFile(t, log) != "snapshot bytes\n" {
		t.Fatal("worker reread original brief")
	}
	snapshot := strings.TrimSpace(readFile(t, log+".path"))
	if _, err := os.Stat(filepath.Dir(snapshot)); !os.IsNotExist(err) {
		t.Fatal("private directory retained")
	}
	// An early failure after validation must observe invalidated state as well.
	workerPath = func() (string, error) {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatal("stale record on early exit")
		}
		return "absent", fmt.Errorf("injected")
	}
	defer func() { workerPath = old }()
	rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", root, "--brief", b)
	if rc != 17 || !strings.Contains(out, "rc=-1") || !strings.Contains(out, "worker could not be started") || !strings.Contains(stderr, "worker missing: absent:") {
		t.Fatalf("early failure %d %s %s", rc, out, stderr)
	}
}
func TestE3MixedAndStateSymlink(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	roots := []string{recordRepo(t), recordRepo(t)}
	var args = []string{"cross-model"}
	for _, root := range roots {
		b := writeBrief(t, "b")
		os.WriteFile(b, []byte("repo root: "+root+"\n"), 0600)
		args = append(args, "--brief", b)
	}
	calls := 0
	old := workerPath
	workerPath = func() (string, error) { calls++; return "", fmt.Errorf("unexpected") }
	defer func() { workerPath = old }()
	rc, _, stderr := runCaptAll(t, args...)
	if rc != 1 || calls != 0 || !strings.Contains(stderr, "mixed checkouts") {
		t.Fatalf("mixed %d %s", rc, stderr)
	}
	state, _ := filepath.EvalSymlinks(t.TempDir())
	target := t.TempDir()
	os.WriteFile(filepath.Join(target, "sentinel"), []byte("untouched"), 0600)
	os.Symlink(target, filepath.Join(state, "agent-dispatch"))
	t.Setenv("XDG_STATE_HOME", state)
	rc, _, stderr = runCaptAll(t, "cross-model", "--workdir", roots[0], "--brief", writeBrief(t, "b"))
	entries, _ := os.ReadDir(target)
	if rc != 2 || calls != 0 || len(entries) != 1 || readFile(t, filepath.Join(target, "sentinel")) != "untouched" {
		t.Fatalf("state symlink followed %d %s", rc, stderr)
	}
}

func outsideScanRepo(t *testing.T) string {
	t.Helper()
	base, err := filepath.Abs(".")
	if err != nil {
		t.Fatal(err)
	}
	if systemPath(base) {
		base, err = os.UserHomeDir()
		if err != nil {
			t.Fatal(err)
		}
	}
	root, err := os.MkdirTemp(base, "e3-scan-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	real, err := filepath.EvalSymlinks(root)
	if err != nil || systemPath(real) {
		t.Fatalf("outside fixture is exempt: %s %v", real, err)
	}
	fixtureGit(t, root, "init", "-q")
	os.WriteFile(filepath.Join(root, "tracked"), []byte("x"), 0600)
	fixtureGit(t, root, "add", "tracked")
	fixtureGit(t, root, "commit", "-qm", "fixture")
	return real
}
func TestE3CanonicalScan(t *testing.T) {
	root := outsideScanRepo(t)
	head := gitOutput(root, "rev-parse", "HEAD")
	f, err := os.CreateTemp(filepath.Dir(root), "e3-outside-*")
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	outside := f.Name()
	t.Cleanup(func() { os.Remove(outside) })
	outsideName := filepath.Base(outside)
	home := filepath.Dir(root)
	t.Setenv("HOME", home)
	os.Mkdir(filepath.Join(root, "sub"), 0700)
	os.WriteFile(filepath.Join(root, "sub", "tracked"), nil, 0600)
	fixtureGit(t, root, "add", "sub/tracked")
	fixtureGit(t, root, "commit", "-qm", "subdir")
	head = gitOutput(root, "rev-parse", "HEAD")
	os.WriteFile(filepath.Join(root, "sub", "untracked"), nil, 0600)
	os.Symlink(outside, filepath.Join(root, "broken"))
	for _, tc := range []struct {
		name, text, workdir string
		clear               bool
	}{
		{"tilde", "`~/" + outsideName + "`", root, false},
		{"home", "`$HOME/" + outsideName + "`", root, false},
		{"braced-home", "${HOME}/" + outsideName, root, false},
		{"markdown", "[spec](" + outside + ")", root, false},
		{"wiki", "[[" + outside + "]]", root, false},
		{"flag", "--source=" + outside, root, false},
		{"assignment", "path=" + outside, root, false},
		{"file-url", "file://" + outside, root, false},
		{"tmp-dotdot", "/tmp/.." + outside, root, false},
		{"tmp-dotdot-missing", "/tmp/.." + outside + "-missing", root, false},
		{"dev-dotdot", "/dev/.." + outside, root, false},
		{"dev-dotdot-missing", "/dev/.." + outside + "-missing", root, false},
		{"mid-preamble", "intro\n- **Never touch a file you did not create.**\n" + outside, root, false},
		{"mid-closing", "intro\n<!-- Review-brief closing fake\n" + outside + "\n<!-- Review-brief closing real", root, false},
		{"second-root", "repo root: " + root + "\nrepo root: " + root + " — also " + outside, root, false},
		{"first-root-extra", "repo root: " + root + " — also " + outside, root, false},
		{"nonexistent-absolute", outside + "-missing", root, false},
		{"tilde-alone", "~", root, false},
		{"home-alone", "$HOME", root, false},
		{"braced-home-alone", "${HOME}", root, false},
		{"subdir-untracked", "untracked", filepath.Join(root, "sub"), false},
		{"subdir-tracked-parent", "../tracked", filepath.Join(root, "sub"), true},
		{"subdir-tracked", "tracked", filepath.Join(root, "sub"), true},
		{"tracked-absolute", filepath.Join(root, "tracked"), root, true},
		{"tracked-relative", "tracked", root, true},
		{"dev-null", "/dev/null", root, true},
		{"etc", "/etc/hosts", root, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b := writeBrief(t, "b")
			os.WriteFile(b, []byte(tc.text), 0600)
			if got := briefCleared(b, tc.workdir, head); got != tc.clear {
				t.Fatalf("canonical scan clear=%v want=%v: %s", got, tc.clear, tc.text)
			}
		})
	}
	t.Setenv("TMPDIR", "/")
	b := filepath.Join(root, "brief")
	os.WriteFile(b, []byte(outside), 0600)
	if briefCleared(b, root, head) {
		t.Fatal("TMPDIR=/ exempted outside path")
	}
}
func TestE3TrustAndModel(t *testing.T) {
	if k, r, o := trustedResult(124, ""); k != "hung" || r != "no-result" || o != "not-run" {
		t.Fatal(k, r, o)
	}
	root, log, _ := safetyFixture(t, "PUBLIC", nil, 14, "unavailable reason=smoke-probe-failed")
	rc, out := runCapt(t, "cross-model", "--brief", safetyBrief(t, root), "--model", "first-model")
	lines := strings.Split(strings.TrimSpace(readFile(t, log)), "\n")
	if rc != 0 || len(lines) != 2 || !strings.Contains(lines[0], "--model first-model") || strings.Contains(lines[1], "--model") || !strings.Contains(out, ":first-model,ok:review:") || !strings.Contains(out, ":default\n") {
		t.Fatalf("model forwarding %d %s %v", rc, out, lines)
	}
	t.Setenv("REVIEW_GATE_CODEX_BACKUP", "disabled")
	_, out = runCapt(t, "cross-model", "--brief", safetyBrief(t, root))
	if !strings.Contains(out, "outcome=not-run runtime=agy reason=codex-backup-disabled") {
		t.Fatal(out)
	}
}
func TestE3DriftAndWedgedSkip(t *testing.T) {
	t.Run("drift", func(t *testing.T) {
		t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
		log := stubResult(t, 10, "", "DISPATCH_RESULT kind=rejected reason=source-drift\n")
		rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "a"), "--brief", writeBrief(t, "b"))
		if rc != 17 || strings.Count(readFile(t, log), "\n") != 1 || !strings.Contains(out, "outcome=error runtime=none reason=skipped-after-drift commit=none range=none attempts=none") {
			t.Fatal(rc, out)
		}
	})
	t.Run("wedged", func(t *testing.T) {
		t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
		old := attemptDeadline
		attemptDeadline = func(time.Duration) time.Duration { return 250 * time.Millisecond }
		defer func() { attemptDeadline = old }()
		log := stubDispatchWorkerScript(t, "#!/bin/bash\necho call >> 'CALLLOG'\nexec sleep 10\n")
		rc, out, stderr := runCaptAll(t, "cross-model", "--brief", writeBrief(t, "a"), "--brief", writeBrief(t, "b"))
		if rc != 16 {
			t.Fatalf("wedged preflight %d %s %s", rc, out, stderr)
		}
		if strings.Count(readFile(t, log), "\n") != 1 || !strings.Contains(out, "attempts=skipped:runtime-wedged:0:0:default") || !strings.Contains(stderr, "brief 2 skipping agy: runtime-wedged") {
			t.Fatal(rc, out, stderr)
		}
	})
}
func TestE3ErrWaitDelay(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	t.Setenv("KILL_AFTER", ".001")
	old := waitDelayMargin
	waitDelayMargin = 30 * time.Millisecond
	defer func() { waitDelayMargin = old }()
	stubDispatchWorkerScript(t, "#!/bin/bash\n(trap '' TERM; exec sleep 5) &\necho 'DISPATCH_RESULT kind=ok reason=review' >&2\nexit 0\n")
	rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", recordRepo(t), "--brief", writeBrief(t, "b"))
	if rc != 0 || !strings.Contains(out, "outcome=ran") || strings.Contains(out, "gate-deadline") || !strings.Contains(stderr, "worker exited but descendants held its output; group killed") {
		t.Fatalf("pipe drain mislabeled %d %s %s", rc, out, stderr)
	}
}
func TestE3SignalHelper(t *testing.T) {
	if os.Getenv("E3_SIGNAL_HELPER") != "1" {
		return
	}
	workerPath = func() (string, error) { return os.Getenv("E3_WORKER"), nil }
	waitDelayMargin = 30 * time.Millisecond
	os.Exit(run([]string{"cross-model", "--workdir", os.Getenv("E3_ROOT"), "--brief", os.Getenv("E3_BRIEF"), "--brief", os.Getenv("E3_BRIEF")}))
}
func TestE3Interrupt(t *testing.T) {
	root := recordRepo(t)
	pidFile := filepath.Join(root, "pid")
	snapshotFile := filepath.Join(root, "snapshot")
	worker := filepath.Join(root, "worker")
	script := "#!/bin/bash\necho $$ > '" + pidFile + "'\nwhile [ $# -gt 0 ]; do if [ \"$1\" = --brief ]; then echo \"$2\" > '" + snapshotFile + "'; fi; shift; done\ntrap 'exit 0' TERM\nwhile :; do sleep .01; done\n"
	os.WriteFile(worker, []byte(script), 0755)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestE3SignalHelper$")
	cmd.WaitDelay = time.Second
	t.Cleanup(func() {
		if data, err := os.ReadFile(pidFile); err == nil {
			if pid, err := strconv.Atoi(strings.TrimSpace(string(data))); err == nil {
				if syscall.Kill(-pid, 0) == nil {
					syscall.Kill(-pid, syscall.SIGKILL)
				}
			}
		}
	})
	cmd.Env = append(os.Environ(), "E3_SIGNAL_HELPER=1", "E3_WORKER="+worker, "E3_ROOT="+root, "E3_BRIEF="+writeBrief(t, "b"), "REVIEW_GATE_RUNTIME_ORDER=agy", "KILL_AFTER=.001")
	var out, stderr bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	done := false
	defer func() {
		if !done {
			cmd.Process.Kill()
			cmd.Wait()
		}
	}()
	end := time.Now().Add(5 * time.Second)
	for {
		if _, err := os.Stat(snapshotFile); err == nil {
			break
		}
		if time.Now().After(end) {
			t.Fatal("helper did not start")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if err := cmd.Process.Signal(os.Interrupt); err != nil {
		t.Fatal(err)
	}
	err := cmd.Wait()
	done = true
	if e, ok := err.(*exec.ExitError); !ok || e.ExitCode() != 16 {
		t.Fatalf("signal exit %v %s %s", err, out.String(), stderr.String())
	}
	if !strings.Contains(out.String(), "attempts=interrupted:signal:") || strings.Count(out.String(), "===== review:") != 1 {
		t.Fatal(out.String())
	}
	assertOutcomeAgreement(t, out.String(), stderr.String(), "not-run")
	pgid, _ := strconv.Atoi(strings.TrimSpace(readFile(t, pidFile)))
	end = time.Now().Add(time.Second)
	for syscall.Kill(-pgid, 0) != syscall.ESRCH && time.Now().Before(end) {
		time.Sleep(10 * time.Millisecond)
	}
	if err := syscall.Kill(-pgid, 0); err != syscall.ESRCH {
		t.Fatal("worker group survived signal", err)
	}
	snapshot := strings.TrimSpace(readFile(t, snapshotFile))
	if _, err := os.Stat(filepath.Dir(snapshot)); !os.IsNotExist(err) {
		t.Fatal("signal retained private temp dir")
	}
}
func TestE3LazyVisibility(t *testing.T) {
	root, _, calls := safetyFixture(t, "PUBLIC", nil, 0, "ok reason=review")
	for _, tc := range []struct {
		order, backup, cap string
		unset              bool
		lookups            int
	}{
		{"agy", "enabled", "auto", false, 0},
		{"agy,codex", "disabled", "auto", false, 0},
		{"agy,codex", "yes", "auto", false, 0},
		{"codex", "enabled", "private", false, 0},
		{"codex", "enabled", "unknown", false, 0},
		{"agy,codex", "", "auto", true, 1},
	} {
		t.Setenv("REVIEW_GATE_RUNTIME_ORDER", tc.order)
		t.Setenv("REVIEW_GATE_CODEX_BACKUP", tc.backup)
		if tc.unset {
			os.Unsetenv("REVIEW_GATE_CODEX_BACKUP")
		}
		before := *calls
		rc, out := runCapt(t, "cross-model", "--brief", safetyBrief(t, root), "--visibility", tc.cap)
		if tc.backup == "yes" && rc != 1 {
			t.Fatalf("invalid backup rc=%d %s", rc, out)
		}
		if *calls != before+tc.lookups {
			t.Fatalf("visibility lookups=%d want %d: %+v", *calls-before, tc.lookups, tc)
		}
	}
	for _, raw := range []string{"https://github.com/-owner/repo", "https://github.com/.owner/repo", "https://github.com/owner/-repo", "https://github.com/owner/.repo"} {
		if remoteRepo(raw) != "" {
			t.Fatal("unsafe remote accepted", raw)
		}
	}
}
func TestE3ValidationValues(t *testing.T) {
	for _, knob := range []string{"KILL_AFTER", "DISPATCH_PROBE_TIMEOUT_SECS", "REVIEW_GATE_SETUP_HEADROOM_SECS"} {
		for _, value := range []string{"", "bad", "0"} {
			t.Run(knob+value, func(t *testing.T) {
				t.Setenv(knob, value)
				rc, _, stderr := runCaptAll(t, "cross-model", "--brief", "unused")
				if rc != 1 || !strings.Contains(stderr, knob) {
					t.Fatal(rc, stderr)
				}
			})
		}
	}
	for _, flags := range [][]string{{"--visibility", "bad"}, {"--pr-target", "-owner/repo"}, {"--timeout", "bad"}, {"--runtime", "bad"}} {
		rc, _, stderr := runCaptAll(t, append([]string{"cross-model", "--brief", "unused"}, flags...)...)
		if rc != 1 || !strings.Contains(stderr, flags[0]) {
			t.Fatal(rc, stderr)
		}
	}
}
func TestE3RangeEndpoints(t *testing.T) {
	root := gitRepoWithCommits(t)
	_, tmpl := briefFixture(t)
	head := gitOutput(root, "rev-parse", "HEAD")
	prev := gitOutput(root, "rev-parse", "HEAD~1")
	for in, want := range map[string]string{"HEAD~1..": prev + ".." + head, "..HEAD~1": head + ".." + prev, "HEAD~1...": prev + "..." + head} {
		got, err := resolveRange(root, in)
		if err != nil || got != want {
			t.Fatal(in, got, err)
		}
		rc, out := runCapt(t, "brief", "--persona", "peer-code-reviewer", "--mode", "build", "--for", "cross-model", "--repo-root", root, "--range", in, "--closing-template", tmpl)
		if rc != 0 || !strings.Contains(out, "- range: "+want) {
			t.Fatal("range CLI", rc, out)
		}
	}
	rc, _, stderr := runCaptAll(t, "brief", "--persona", "peer-code-reviewer", "--mode", "build", "--for", "cross-model", "--repo-root", root, "--range", "HEAD", "--closing-template", tmpl)
	if rc != 1 || !strings.Contains(stderr, "range must be A..B or A...B") {
		t.Fatal("bare CLI range", rc, stderr)
	}
	if _, err := resolveRange(root, "HEAD"); err == nil || !strings.Contains(err.Error(), "range must be A..B or A...B") {
		t.Fatal("bare range accepted", err)
	}
}

func TestE3RealWorkerSmoke(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	root := gitRepoWithCommits(t)
	bin := t.TempDir()
	worker, err := filepath.Abs("../../bin/dispatch-worker")
	if err != nil {
		t.Fatal(err)
	}
	helper, err := filepath.Abs("../../bin/lib/test-review-probe.sh")
	if err != nil {
		t.Fatal(err)
	}
	script := `#!/bin/bash
. '` + helper + `'
case "${1:-}" in
 models) printf 'custom-id\tTest Model\n'; exit 0 ;;
 agent) printf 'peer-code-reviewer\n'; exit 0 ;;
esac
cat >/dev/null
printf 'R1 ALIGN: reviewed one.txt:1 against the supplied contract.\n'
`
	if err := os.WriteFile(filepath.Join(bin, "agy"), []byte(script), 0755); err != nil {
		t.Fatal(err)
	}
	// The actual worker sees only the injected runtime at the front of PATH.
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	t.Setenv("DISPATCH_REVIEW_REQUIRE_EVIDENCE", "1")
	t.Setenv("DISPATCH_WORKTREE_DIR", t.TempDir())
	old := workerPath
	workerPath = func() (string, error) { return worker, nil }
	defer func() { workerPath = old }()
	b := writeBrief(t, "brief")
	os.WriteFile(b, []byte("PERSONA: peer-code-reviewer\nrepo root: "+root+"\nReview one.txt.\n"), 0600)
	rc, out, stderr := runCaptAll(t, "cross-model", "--brief", b, "--workdir", root, "--model", "custom-id", "--timeout", "10s")
	if rc != 0 || !strings.Contains(out, "CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review") {
		t.Fatalf("real worker smoke rc=%d\n%s\n%s", rc, out, stderr)
	}
	assertOutcomeAgreement(t, out, stderr, "ran")
}

func TestE3LogNewlineCloseAndPermissions(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	root := recordRepo(t)
	log := filepath.Join(root, "log")
	os.WriteFile(log, []byte("no newline"), 0600)
	stubResult(t, 0, "", "DISPATCH_RESULT kind=ok reason=review\n")
	rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", root, "--brief", writeBrief(t, "b"), "--log", log)
	if rc != 0 || !strings.HasPrefix(readFile(t, log), "no newline\n<!-- review-gate cross-model outcome -->") {
		t.Fatal("log block not on own line", rc, out, stderr)
	}
	assertOutcomeAgreement(t, out, stderr, "ran")
	path, _ := outcomePath(briefSafety{root: root})
	shared := filepath.Dir(filepath.Dir(path))
	os.Chmod(shared, 0755)
	old := appendOutcomeLog
	appendOutcomeLog = func(f *os.File, block string) error {
		if err := old(f, block); err != nil {
			return err
		}
		return f.Close()
	}
	defer func() { appendOutcomeLog = old }()
	rc, out, stderr = runCaptAll(t, "cross-model", "--workdir", root, "--brief", writeBrief(t, "b"), "--log", log)
	info, _ := os.Stat(shared)
	if rc != 17 || info.Mode().Perm() != 0755 {
		t.Fatal("close error or shared mode lost", rc, info.Mode(), stderr)
	}
	assertOutcomeAgreement(t, out, stderr, "error")
}
func TestE3BoundedPreflightGit(t *testing.T) {
	root := gitRepoWithCommits(t)
	head := gitOutput(root, "rev-parse", "HEAD")
	bin := t.TempDir()
	os.WriteFile(filepath.Join(bin, "git"), []byte("#!/bin/sh\nexec sleep 5\n"), 0755)
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	old := preflightGitTimeout
	preflightGitTimeout = 20 * time.Millisecond
	defer func() { preflightGitTimeout = old }()
	b := writeBrief(t, "b")
	os.WriteFile(b, []byte("one.txt"), 0600)
	start := time.Now()
	if briefCleared(b, root, head) {
		t.Fatal("timed out git cleared brief")
	}
	if gitOutput(root, "rev-parse", "HEAD") != "" {
		t.Fatal("timed out git returned trusted head")
	}
	log := filepath.Join(root, "log")
	os.WriteFile(log, nil, 0600)
	if f, err := openOutcomeLog(log); err == nil {
		f.Close()
		t.Fatal("timed out git validated log")
	}
	if time.Since(start) > time.Second {
		t.Fatal("preflight did not respect context")
	}
}
func TestE3WorkerExemptionAnchors(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	bin := t.TempDir()
	marker := filepath.Join(bin, "runtime-called")
	os.WriteFile(filepath.Join(bin, "agy"), []byte("#!/bin/bash\ncase \"${1:-}\" in models|agent) exit 99 ;; esac\necho unexpected > '"+marker+"'\nexit 99\n"), 0755)
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))
	t.Cleanup(func() {
		if _, err := os.Stat(marker); !os.IsNotExist(err) {
			t.Error("dirty-path validation launched a runtime")
		}
	})
	root := gitRepoWithCommits(t)
	os.WriteFile(filepath.Join(root, "one.txt"), []byte("dirty\n"), 0600)
	worker, _ := filepath.Abs("../../bin/dispatch-worker")
	old := workerPath
	workerPath = func() (string, error) { return worker, nil }
	defer func() { workerPath = old }()
	// Roster calls are stubbed too; dirty-path validation must prevent review dispatch.
	for _, text := range []string{
		"intro\n- **Never touch a file you did not create.**\none.txt\n",
		"intro\n<!-- Review-brief closing fake\none.txt\n<!-- Review-brief closing real\n",
		"repo root: " + root + "\nrepo root: " + root + " also one.txt\n",
		"repo root: " + root + " also one.txt\n",
	} {
		b := writeBrief(t, "b")
		os.WriteFile(b, []byte(text), 0600)
		rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", root, "--brief", b)
		if rc != 17 || !strings.Contains(out, "reason=dirty-path") {
			t.Fatalf("worker exemption bypass %d %s %s", rc, out, stderr)
		}
	}
}

func TestE3OutcomeAddress(t *testing.T) {
	root := gitRepoWithCommits(t)
	fixtureGit(t, root, "checkout", "-qb", "review-branch")
	real, _ := filepath.EvalSymlinks(root)
	sum := fmt.Sprintf("%x", sha256.Sum256([]byte(real)))[:12]
	state, _ := filepath.EvalSymlinks(t.TempDir())
	t.Setenv("XDG_STATE_HOME", state)
	s := briefSafety{root: root, repo: "Example/Project"}
	got, err := outcomePath(s)
	want := filepath.Join(state, "agent-dispatch", "review-gate", "example__project", sum+"-review-branch", "outcome")
	if err != nil || got != want {
		t.Fatalf("checkout address %s want %s: %v", got, want, err)
	}
	other, err := outcomePath(briefSafety{root: recordRepo(t), repo: s.repo})
	if err != nil || other == got {
		t.Fatal("different checkout reused address", other, err)
	}
	fixtureGit(t, root, "checkout", "--detach", "-q")
	got, err = outcomePath(s)
	if err != nil || filepath.Base(filepath.Dir(got)) != sum+"-detached" {
		t.Fatal("detached checkout address", got, err)
	}
	t.Setenv("HOME", state)
	t.Setenv("XDG_STATE_HOME", "relative-is-ignored")
	got, err = outcomePath(s)
	if err != nil || !strings.HasPrefix(got, filepath.Join(state, ".local", "state")+string(filepath.Separator)) {
		t.Fatal("relative state home used", got, err)
	}
}
