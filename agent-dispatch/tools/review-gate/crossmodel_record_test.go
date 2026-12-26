package main

import (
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

// All tests, including subprocess invocations, keep outcome state in their own fixture.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "review-gate-test-state-")
	if err != nil {
		panic(err)
	}
	dir, _ = filepath.EvalSymlinks(dir)
	os.Setenv("XDG_STATE_HOME", dir)
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}
func recordRepo(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	if out, err := exec.Command("git", "-C", root, "init", "-q").CombinedOutput(); err != nil {
		t.Fatalf("init: %v %s", err, out)
	}
	return root
}
func TestAttemptBoundsDefaults(t *testing.T) {
	for _, key := range []string{"DISPATCH_PROBE_TIMEOUT_SECS", "KILL_AFTER", "REVIEW_GATE_SETUP_HEADROOM_SECS"} {
		t.Setenv(key, "")
		os.Unsetenv(key)
	}
	b, g, e := attemptBounds("15m")
	if e != nil || b != 35*time.Second+15*time.Minute+30*time.Second+1000*time.Second || g != 30*time.Second {
		t.Fatalf("defaults (35s probe) %v %v %v", b, g, e)
	}
}
func TestAttemptBounds(t *testing.T) {
	t.Setenv("DISPATCH_PROBE_TIMEOUT_SECS", "2")
	t.Setenv("KILL_AFTER", ".5m")
	t.Setenv("REVIEW_GATE_SETUP_HEADROOM_SECS", "3")
	b, g, e := attemptBounds("1.d")
	if e != nil || b != 24*time.Hour+35*time.Second || g != 30*time.Second {
		t.Fatalf("formula %v %v %v", b, g, e)
	}
	for _, key := range []string{"DISPATCH_PROBE_TIMEOUT_SECS", "KILL_AFTER", "REVIEW_GATE_SETUP_HEADROOM_SECS"} {
		t.Run(key, func(t *testing.T) {
			for _, v := range []string{"bad", "-1", "0", "9999999999999999999999999999999999999"} {
				t.Setenv(key, v)
				calls := 0
				old := workerPath
				workerPath = func() (string, error) { calls++; return "", fmt.Errorf("unexpected") }
				rc, _ := runCapt(t, "cross-model", "--brief", "unused")
				workerPath = old
				if rc != 1 || calls != 0 {
					t.Fatalf("invalid %s=%s rc=%d calls=%d", key, v, rc, calls)
				}
			}
		})
	}
	if _, _, e = attemptBounds("bogus"); e == nil {
		t.Fatal("invalid review bound accepted")
	}
}
func TestGateDeadline(t *testing.T) {
	scale := 1
	if value, err := strconv.Atoi(os.Getenv("DISPATCH_CONFORMANCE_BUDGET_SCALE")); err == nil && value >= 1 && value <= 99 {
		scale = value
	}
	for _, parentExits := range []bool{false} {
		t.Run(fmt.Sprint(parentExits), func(t *testing.T) {
			t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
			root, head := outcomeFixture(t)
			pidFile := filepath.Join(root, "pgid")
			t.Cleanup(func() {
				data, err := os.ReadFile(pidFile)
				if err == nil {
					if pgid, err := strconv.Atoi(strings.TrimSpace(string(data))); err == nil {
						_ = syscall.Kill(-pgid, syscall.SIGKILL)
					}
				}
			})
			marker := filepath.Join(root, ".git", "review-pinned")
			script := "#!/bin/bash\necho $$ > '" + pidFile + "'\ntrap \"rm -f '" + marker + "'; exit\" TERM\ntouch '" + marker + "'\necho partial\n"
			// The descendant ignores TERM and holds stdout open. Its PID is recorded so
			// cleanup can reap it before asserting the entire process group has vanished.
			script += "echo DISPATCH_REVIEW_COMMIT=" + strings.Repeat("f", 40) + " >&2\n"
			script += fmt.Sprintf("(trap '' TERM; exec sleep %d) &\nchild=$!\n", 30*scale)
			if parentExits {
				script += "rm -f '" + marker + "'\nexit 0\n"
			} else {
				script += "wait $child\n"
			}
			stubDispatchWorkerScript(t, script)
			oldMargin := waitDelayMargin
			waitDelayMargin = 30 * time.Millisecond
			defer func() { waitDelayMargin = oldMargin }()
			old := attemptDeadline
			attemptDeadline = func(time.Duration) time.Duration { return time.Duration(scale) * time.Second }
			defer func() { attemptDeadline = old }()
			// TERM-resistant descendants exercise the final group SIGKILL. WaitDelay is
			// long enough for the shell TERM handler to run rm under scheduler load.
			t.Setenv("KILL_AFTER", strconv.Itoa(scale))
			start := time.Now()
			rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"), "--workdir", root, "--expect-head", head)
			if rc != 16 || !strings.Contains(out, "attempts=hung:gate-deadline:") || !strings.Contains(out, "===== review:") || !strings.HasSuffix(out, "CROSS_MODEL_RESULT aggregate=not-run\n") {
				t.Fatalf("deadline rc=%d %s", rc, out)
			}
			// Model the attempt deadline plus pipe kill grace and fixed scheduler slack.
			if time.Since(start) > 2*time.Duration(scale)*time.Second+waitDelayMargin+5*time.Second {
				t.Fatal("attempt exceeded deadline plus pipe grace")
			}
			pgid, e := strconv.Atoi(strings.TrimSpace(readFile(t, pidFile)))
			if e != nil {
				t.Fatal(e)
			}
			// Give the OS init reaper time to remove the orphan after SIGKILL.
			end := time.Now().Add(2 * time.Second)
			for syscall.Kill(-pgid, 0) != syscall.ESRCH && time.Now().Before(end) {
				time.Sleep(10 * time.Millisecond)
			}
			if err := syscall.Kill(-pgid, 0); err != syscall.ESRCH {
				t.Fatalf("process group survived: %v", err)
			}
			if _, err := os.Stat(marker); !os.IsNotExist(err) {
				t.Fatal("review-pinned remains")
			}
		})
	}
}
func TestDeadlineHandover(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy,codex")
	t.Setenv("REVIEW_GATE_CODEX_BACKUP", "enabled")
	old := attemptDeadline
	// Leave startup headroom so the shell can record its call under test load.
	attemptDeadline = func(time.Duration) time.Duration { return time.Second }
	defer func() { attemptDeadline = old }()
	log := stubDispatchWorkerScript(t, `#!/bin/bash
# Record synchronously before the sleeping agy attempt can hit its deadline.
printf '%s\n' "$*" >> 'CALLLOG'
if [ "$2" = agy ]; then exec sleep 30; fi
echo 'DISPATCH_RESULT kind=ok reason=review' >&2
`)
	rc, out := runCapt(t, "cross-model", "--codex-approved", "--workdir", recordRepo(t), "--brief", writeBrief(t, "b"))
	if rc != 0 || strings.Count(readFile(t, log), "\n") != 2 || !strings.Contains(out, "outcome=ran runtime=codex") || !strings.Contains(out, "attempts=hung:gate-deadline:") {
		t.Fatalf("handover %d %s", rc, out)
	}
}
func TestOutcomeLog(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	root := recordRepo(t)
	path := filepath.Join(root, "review.md")
	os.WriteFile(path, []byte("existing\n"), 0600)
	calls := stubResult(t, 0, "untrusted prose", "DISPATCH_RESULT kind=ok reason=review\n")
	rc, out, stderr := runCaptAll(t, "cross-model", "--brief", writeBrief(t, "b"), "--workdir", root, "--log", path)
	if !strings.Contains(stderr, "review-gate: outcome file ") {
		t.Fatal("outcome path not reported")
	}
	lines := strings.Split(strings.TrimSpace(out), "\n")
	tail := strings.Join(lines[len(lines)-2:], "\n")
	want := "existing\n<!-- review-gate cross-model outcome -->\n```text\n" + tail + "\n```\n"
	if rc != 0 || readFile(t, path) != want {
		t.Fatalf("log rc=%d %q want %q", rc, readFile(t, path), want)
	}
	symlink := filepath.Join(root, "link")
	os.Symlink(path, symlink)
	outside := filepath.Join(t.TempDir(), "log")
	os.WriteFile(outside, nil, 0600)
	for _, p := range []string{path + "missing", symlink, outside, root} {
		rc, _ = runCapt(t, "cross-model", "--brief", "unused", "--log", p)
		if rc != 2 || strings.Count(readFile(t, calls), "\n") != 1 {
			t.Fatalf("invalid log %s rc=%d", p, rc)
		}
	}
}
func TestOutcomeRecord(t *testing.T) {
	state, _ := filepath.EvalSymlinks(t.TempDir())
	t.Setenv("XDG_STATE_HOME", state)
	root := recordRepo(t)
	s := briefSafety{root: root, repo: "Owner/Repo"}
	line := "CROSS_MODEL_RESULT outcome=ran runtime=agy reason=review commit=none range=a..b attempts=ok:review:0:0:default"
	old := outcomeNow
	outcomeNow = func() time.Time { return time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC) }
	defer func() { outcomeNow = old }()
	path, e := writeOutcome(s, []string{line}, "ran")
	if e != nil {
		t.Fatal(e)
	}
	expected, _ := outcomePath(s)
	if path != expected {
		t.Fatal(path)
	}
	realRoot, branch, _ := checkoutIdentity(s)
	want := "aggregate=ran\nwritten_at=2026-01-02T03:04:05Z\nbriefs=1\ncheckout=" + realRoot + "\nbranch=" + branch + "\nhead=\n"
	for _, kv := range strings.Fields(strings.TrimPrefix(line, "CROSS_MODEL_RESULT ")) {
		want += "brief.1." + kv + "\n"
	}
	if readFile(t, path) != want {
		t.Fatalf("record %q", readFile(t, path))
	}
	info, _ := os.Stat(path)
	if info.Mode().Perm() != 0600 {
		t.Fatal(info.Mode())
	}
	for p := filepath.Dir(path); p != state; p = filepath.Dir(p) {
		info, _ := os.Stat(p)
		if info.Mode().Perm() != 0700 {
			t.Fatalf("directory %s mode %v", p, info.Mode())
		}
	}
	held, e := os.Open(path)
	if e != nil {
		t.Fatal(e)
	}
	defer held.Close()
	if _, e = writeOutcome(s, []string{line}, "error"); e != nil {
		t.Fatal(e)
	}
	replaced, _ := os.Stat(path)
	before, _ := held.Stat()
	if os.SameFile(before, replaced) || !strings.HasPrefix(readFile(t, path), "aggregate=error\n") {
		t.Fatal("outcome was not atomically replaced")
	}
	other := filepath.Join(state, "foreign")
	os.WriteFile(other, []byte("untouched"), 0600)
	os.Remove(path)
	os.Symlink(other, path)
	if _, e = writeOutcome(s, []string{line}, "ran"); e == nil || readFile(t, other) != "untouched" {
		t.Fatal("symlink accepted")
	}
	local, e := outcomePath(briefSafety{root: root})
	if e != nil {
		t.Fatal(e)
	}
	real, _ := filepath.EvalSymlinks(root)
	sum := fmt.Sprintf("%x", sha256.Sum256([]byte(real)))[:12]
	if filepath.Base(filepath.Dir(filepath.Dir(local))) != "local-"+sum {
		t.Fatal(local)
	}
	t.Setenv("XDG_STATE_HOME", "")
	t.Setenv("HOME", state)
	home, e := outcomePath(s)
	if e != nil || !strings.HasPrefix(home, filepath.Join(state, ".local", "state")) {
		t.Fatalf("home fallback %s %v", home, e)
	}
}
func TestOutcomeFailure(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	state := filepath.Join(t.TempDir(), "file")
	os.WriteFile(state, nil, 0600)
	t.Setenv("XDG_STATE_HOME", state)
	stubResult(t, 0, "", "DISPATCH_RESULT kind=ok reason=review\n")
	rc, out, stderr := runCaptAll(t, "cross-model", "--workdir", recordRepo(t), "--brief", writeBrief(t, "b"))
	if rc != 2 || !strings.Contains(stderr, "no-outcome") || strings.Contains(out, "CROSS_MODEL_RESULT") {
		t.Fatalf("write failure %d %s %s", rc, out, stderr)
	}
}
