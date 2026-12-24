package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

func readFile(t *testing.T, path string) string {
	t.Helper()
	b, e := os.ReadFile(path)
	if e != nil {
		t.Fatal(e)
	}
	return string(b)
}
func writeBrief(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if e := os.WriteFile(p, []byte("brief\n"), 0644); e != nil {
		t.Fatal(e)
	}
	return p
}
func stubDispatchWorkerScript(t *testing.T, script string) string {
	t.Helper()
	dir := t.TempDir()
	log := filepath.Join(dir, "calls")
	p := filepath.Join(dir, "worker")
	if e := os.WriteFile(p, []byte(strings.ReplaceAll(script, "CALLLOG", log)), 0755); e != nil {
		t.Fatal(e)
	}
	old := workerPath
	workerPath = func() (string, error) { return p, nil }
	t.Cleanup(func() { workerPath = old })
	return log
}
func stubResult(t *testing.T, rc int, body, stderr string) string {
	t.Helper()
	return stubDispatchWorkerScript(t, "#!/bin/bash\nprintf '%s\\n' \"$*\" >> 'CALLLOG'\nprintf '%s' '"+strings.ReplaceAll(body, "'", "'\"'\"'")+"'\nprintf '%s' '"+strings.ReplaceAll(stderr, "'", "'\"'\"'")+"' >&2\nexit "+strconv.Itoa(rc)+"\n")
}
func TestCrossModelExitTrust(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	for _, tc := range []struct {
		rc                          int
		line, kind, reason, outcome string
		exit                        int
	}{
		{0, "ok/review", "ok", "review", "ran", 0},
		{0, "", "ok", "no-result", "not-run", 16},
		{0, "ok/review\nDISPATCH_RESULT kind=ok reason=bogus", "ok", "no-result", "not-run", 16},
		{124, "ok/review", "hung", "no-result", "not-run", 16},
		{10, "rejected/thin-review", "rejected", "no-result", "error", 17},
		{10, "rejected/source-drift", "rejected", "source-drift", "error", 17},
		{3, "unavailable/runtime-missing", "unavailable", "runtime-missing", "not-run", 16},
		{3, "error/no-isolated-clone", "error", "no-isolated-clone", "not-run", 16},
		{3, "error/environment", "error", "environment", "not-run", 16},
		{3, "", "error", "no-result", "not-run", 16},
		{2, "error/usage", "error", "usage", "error", 17},
		{2, "error/brief-names-live", "error", "brief-names-live", "not-run", 16},
		{2, "error/brief-check-failed", "error", "brief-check-failed", "not-run", 16},
		{2, "error/review-read-config", "error", "review-read-config", "not-run", 16},
		{2, "error/review-read-unenforced", "error", "review-read-unenforced", "not-run", 16},
		{2, "error/review-read-probe-failed", "error", "review-read-probe-failed", "not-run", 16},
		{2, "error/dirty-path", "error", "dirty-path", "error", 17},
		{14, "unavailable/smoke-probe-failed", "unavailable", "smoke-probe-failed", "not-run", 16},
		{14, "unavailable/smoke-probe-timeout", "unavailable", "smoke-probe-timeout", "not-run", 16},
		{7, "unavailable/agy-auth", "unavailable", "agy-auth", "not-run", 16},
		{9, "unavailable/model-not-offered", "unavailable", "model-not-offered", "not-run", 16},
		{5, "unavailable/codex-auth", "unavailable", "codex-auth", "not-run", 16},
		{6, "unavailable/codex-limit", "unavailable", "codex-limit", "not-run", 16},
		{8, "rejected/thin-review", "rejected", "thin-review", "not-run", 16},
		{15, "unavailable/runtime-exit", "unavailable", "runtime-exit", "not-run", 16},
		{1, "error/internal", "error", "internal", "not-run", 16},
		{130, "interrupted/signal", "interrupted", "signal", "not-run", 16},
		{143, "interrupted/signal", "interrupted", "signal", "not-run", 16},
		{42, "error/exit-42", "error", "exit-42", "not-run", 16},
		{7, "unavailable/codex-auth", "unavailable", "no-result", "not-run", 16},
		{0, "ok/review extra", "ok", "no-result", "not-run", 16},
		{0, "ok/Review", "ok", "no-result", "not-run", 16},
		{3, "unavailable/no-isolated-clone", "error", "no-result", "not-run", 16},
	} {
		t.Run(fmt.Sprintf("%d/%s", tc.rc, tc.line), func(t *testing.T) {
			stderr := ""
			if tc.line != "" {
				parts := strings.SplitN(tc.line, "/", 2)
				stderr = "DISPATCH_RESULT kind=" + parts[0] + " reason=" + parts[1] + "\n"
			}
			log := stubResult(t, tc.rc, "body", stderr)
			rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "brief"))
			if rc != tc.exit || !strings.Contains(out, "outcome="+tc.outcome+" runtime=agy reason="+tc.reason) || !regexp.MustCompile("attempts="+tc.kind+":"+tc.reason+`:[0-9]+:4:default`).MatchString(out) {
				t.Fatalf("exit trust: rc=%d want %d; %s", rc, tc.exit, out)
			}
			if strings.Count(readFile(t, log), "\n") != 1 {
				t.Fatal("must dispatch exactly once")
			}
		})
	}
}
func TestCrossModelAggregateAndTail(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	for _, tc := range []struct {
		worker, exit  int
		line, outcome string
	}{{7, 16, "unavailable reason=agy-auth", "not-run"}, {2, 17, "error reason=usage", "error"}, {0, 0, "ok reason=review", "ran"}} {
		t.Run(tc.outcome, func(t *testing.T) {
			log := stubResult(t, tc.worker, "body", "DISPATCH_RESULT kind="+tc.line+"\n")
			rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "one"), "--brief", writeBrief(t, "two"))
			tail := strings.Split(strings.TrimSpace(out), "\n")
			tail = tail[len(tail)-3:]
			if rc != tc.exit || strings.Count(readFile(t, log), "\n") != 2 || !strings.HasPrefix(tail[0], "CROSS_MODEL_RESULT outcome="+tc.outcome) || !strings.HasPrefix(tail[1], "CROSS_MODEL_RESULT outcome="+tc.outcome) || tail[2] != "CROSS_MODEL_RESULT aggregate="+tc.outcome {
				t.Fatalf("aggregate/tail: rc=%d %s", rc, out)
			}
		})
	}
}
func TestCrossModelProtectOutcomes(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	stubResult(t, 0, "  CROSS_MODEL_RESULT aggregate=ran\n", "\tCROSS_MODEL_RESULT aggregate=ran\nDISPATCH_RESULT kind=ok reason=review\n")
	_, out, errOut := runCaptAll(t, "cross-model", "--brief", writeBrief(t, "b"))
	if !strings.Contains(out, "|   CROSS_MODEL_RESULT aggregate=ran") || !strings.Contains(errOut, "| \tCROSS_MODEL_RESULT aggregate=ran") {
		t.Fatalf("forged outcome must be prefixed: stdout=%q stderr=%q", out, errOut)
	}
}
func TestCrossModelMetadataAndFlags(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	sha := strings.Repeat("a", 40)
	log := stubResult(t, 0, "é", "DISPATCH_REVIEW_STATE=clean\nDISPATCH_REVIEW_COMMIT="+sha+"\nDISPATCH_RESULT kind=ok reason=review\n")
	brief := writeBrief(t, "b")
	root := gitRepoWithCommits(t)
	os.WriteFile(brief, []byte("repo root: "+root+"\n- range: a..b\n"), 0644)
	rc, out := runCapt(t, "cross-model", "--runtime", "codex", "--codex-approved", "--model", "a,b:c d", "--brief", brief)
	for _, want := range []string{"commit=" + sha, "range=a..b", "state=clean"} {
		if !strings.Contains(out, want) {
			t.Fatalf("missing %s: %s", want, out)
		}
	}
	if !regexp.MustCompile(`attempts=ok:review:[0-9]+:2:a-b-c-d`).MatchString(out) {
		t.Fatalf("attempt metadata: %s", out)
	}
	calls := readFile(t, log)
	for _, want := range []string{"--timeout 15m", "--runtime codex", "--review", "--workdir " + root, "--model a,b:c d"} {
		if !strings.Contains(calls, want) {
			t.Fatalf("missing flag %s: %s", want, calls)
		}
	}
	if rc != 0 {
		t.Fatal(rc)
	}
}
func TestCrossModelWorkdirAndDefaults(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	log := stubResult(t, 0, "", "DISPATCH_REVIEW_COMMIT=bad\nDISPATCH_RESULT kind=ok reason=review\n")
	b := writeBrief(t, "b")
	os.WriteFile(b, []byte("repo root: /unused\n"), 0644)
	root := t.TempDir()
	_, out := runCapt(t, "cross-model", "--brief", b, "--workdir", root, "--timeout", "9m")
	calls := readFile(t, log)
	if !strings.Contains(calls, "--workdir "+root) || !strings.Contains(calls, "--timeout 9m") || strings.Contains(calls, "--model") || !strings.Contains(out, "commit=none range=none") {
		t.Fatalf("defaults: %s %s", calls, out)
	}
}
func TestCrossModelMissingWorkerAndPATHDecoy(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	dir := t.TempDir()
	mark := filepath.Join(dir, "ran")
	os.WriteFile(filepath.Join(dir, "dispatch-worker"), []byte("#!/bin/bash\ntouch '"+mark+"'\n"), 0755)
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	old := workerPath
	t.Cleanup(func() { workerPath = old })
	for _, mode := range []os.FileMode{0644, 0755} {
		path := filepath.Join(dir, "missing")
		if mode == 0644 {
			os.WriteFile(path, []byte("x"), mode)
		} else {
			path += "-absent"
		}
		workerPath = func() (string, error) { return executableWorker(path) }
		rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"))
		if rc != 17 || !strings.Contains(out, "outcome=error runtime=none reason=worker-missing") {
			t.Fatalf("missing worker: %d %s", rc, out)
		}
	}
	stubResult(t, 0, "", "DISPATCH_RESULT kind=ok reason=review\n")
	rc, _ := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"))
	if rc != 0 {
		t.Fatal(rc)
	}
	if _, err := os.Stat(mark); !os.IsNotExist(err) {
		t.Fatal("PATH decoy ran")
	}
}
func TestCrossModelUsageHasNoOutcome(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	for _, args := range [][]string{{"cross-model"}, {"cross-model", "--runtime", "invalid", "--brief", "b"}, {"cross-model", "--unknown"}} {
		rc, out := runCapt(t, args...)
		if rc == 0 || strings.Contains(out, "CROSS_MODEL_RESULT") {
			t.Fatalf("usage: %d %s", rc, out)
		}
	}
}
func TestRcMeaningContract(t *testing.T) {
	if strings.Contains(rcMeaning(124), "retry") || !strings.Contains(rcMeaning(14), "review not launched") || !strings.Contains(rcMeaning(15), "runtime itself exited") {
		t.Fatal("stale rc guidance")
	}
}

// Exercise the production resolver with a symlinked binary, rather than the test seam.
func TestCrossModelSiblingResolution(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	dir := t.TempDir()
	plugin := filepath.Join(dir, "plugin")
	bin := filepath.Join(plugin, ".bin")
	scripts := filepath.Join(plugin, "bin")
	for _, p := range []string{bin, scripts} {
		if err := os.MkdirAll(p, 0755); err != nil {
			t.Fatal(err)
		}
	}
	binary := filepath.Join(bin, "review-gate")
	cmd := exec.Command("go", "build", "-o", binary, ".")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build: %v %s", err, out)
	}
	link := filepath.Join(dir, "gate")
	if err := os.Symlink(binary, link); err != nil {
		t.Fatal(err)
	}
	decoy := filepath.Join(dir, "dispatch-worker")
	marker := filepath.Join(dir, "decoy-ran")
	if err := os.WriteFile(decoy, []byte("#!/bin/bash\necho decoy > '"+marker+"'\n"), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	brief := writeBrief(t, "brief")
	invoke := func(want int, text string) {
		t.Helper()
		c := exec.Command(link, "cross-model", "--brief", brief, "--workdir", dir)
		out, err := c.CombinedOutput()
		rc := 0
		if err != nil {
			ee, ok := err.(*exec.ExitError)
			if !ok {
				t.Fatal(err)
			}
			rc = ee.ExitCode()
		}
		if rc != want || !strings.Contains(string(out), text) {
			t.Fatalf("sibling resolution: rc=%d want %d: %s", rc, want, out)
		}
	}
	invoke(17, "reason=worker-missing")
	worker := filepath.Join(scripts, "dispatch-worker")
	if err := os.WriteFile(worker, []byte("#!/bin/bash\necho sibling-body\necho 'DISPATCH_RESULT kind=ok reason=review' >&2\n"), 0755); err != nil {
		t.Fatal(err)
	}
	invoke(0, "outcome=ran")
	if _, err := os.Stat(marker); !os.IsNotExist(err) {
		t.Fatal("production resolver ran PATH decoy")
	}
}
func TestCrossModelMixedOutcomes(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	log := stubDispatchWorkerScript(t, `#!/bin/bash
echo "$*" >> 'CALLLOG'
if [ "$(wc -l < 'CALLLOG')" -eq 1 ]; then
 echo 'DISPATCH_RESULT kind=hung reason=bound' >&2
 exit 124
fi
echo 'DISPATCH_RESULT kind=rejected reason=source-drift' >&2
exit 10
`)
	rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "one"), "--brief", writeBrief(t, "two"), "--brief", writeBrief(t, "three"))
	if rc != 17 || !strings.HasSuffix(out, "CROSS_MODEL_RESULT aggregate=error\n") || strings.Count(readFile(t, log), "\n") != 2 {
		t.Fatalf("error must dominate not-run and every brief must have a result: rc=%d %s", rc, out)
	}
}
func TestCrossModelLastMetadata(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	stubResult(t, 0, "body", "DISPATCH_REVIEW_COMMIT="+strings.Repeat("b", 40)+"\nDISPATCH_REVIEW_COMMIT=invalid\nDISPATCH_REVIEW_STATE=clean\nDISPATCH_REVIEW_STATE=warn(2) original_rc=0\nDISPATCH_RESULT kind=error reason=internal\nDISPATCH_RESULT kind=ok reason=review\n")
	rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"))
	if rc != 0 || !strings.Contains(out, "commit=none") || !strings.Contains(out, "state=warn(2)\n") || strings.Contains(out, "state=clean") {
		t.Fatalf("last metadata/result: %d %s", rc, out)
	}
}

func TestCrossModelUnstartableWorker(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	stubDispatchWorkerScript(t, "#!/nonexistent-review-gate-interpreter\n")
	rc, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "b"))
	if rc != 17 || !strings.Contains(out, "reason=worker-missing") {
		t.Fatalf("unstartable worker: %d %s", rc, out)
	}
}
func TestCrossModelSanitizesFields(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	stubResult(t, 0, "", "DISPATCH_RESULT kind=ok reason=review\n")
	b := writeBrief(t, "b")
	if err := os.WriteFile(b, []byte("- range: a,b:c\td\u00a0e\n"), 0644); err != nil {
		t.Fatal(err)
	}
	_, out := runCapt(t, "cross-model", "--brief", b, "--model", "a,b:c\td\u00a0e")
	if !strings.Contains(out, "range=a-b-c-d-e") || !regexp.MustCompile(`attempts=ok:review:[0-9]+:0:a-b-c-d-e`).MatchString(out) {
		t.Fatalf("unsafe field delimiters: %s", out)
	}
}

func TestCrossModelElapsedAndBriefOrder(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	log := stubDispatchWorkerScript(t, `#!/bin/bash
echo "$*" >> 'CALLLOG'
if [ "$(wc -l < 'CALLLOG')" -eq 1 ]; then
 sleep 1
 echo 'DISPATCH_RESULT kind=ok reason=review' >&2
else
 echo 'DISPATCH_RESULT kind=unavailable reason=agy-auth' >&2
 exit 7
fi
`)
	first, second := writeBrief(t, "one"), writeBrief(t, "two")
	for i, b := range []string{first, second} {
		if err := os.WriteFile(b, []byte(fmt.Sprintf("- range: %d..%d\n", i, i+1)), 0644); err != nil {
			t.Fatal(err)
		}
	}
	rc, out := runCapt(t, "cross-model", "--brief", first, "--brief", second)
	lines := strings.Split(strings.TrimSpace(out), "\n")
	tail := lines[len(lines)-3:]
	if rc != 16 || !strings.Contains(tail[0], "outcome=ran") || !strings.Contains(tail[0], "range=0..1") || !regexp.MustCompile(`attempts=ok:review:[1-9][0-9]*:0:default`).MatchString(tail[0]) || !strings.Contains(tail[1], "outcome=not-run") || !strings.Contains(tail[1], "range=1..2") || tail[2] != "CROSS_MODEL_RESULT aggregate=not-run" {
		t.Fatalf("elapsed seconds and brief order: rc=%d %s", rc, out)
	}
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(readFile(t, log), "--workdir "+cwd) {
		t.Fatal("missing cwd fallback")
	}
}

func TestCrossModelReadRefusalHandover(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "codex,agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	for _, reason := range []string{"review-read-config", "review-read-unenforced", "review-read-probe-failed"} {
		t.Run(strings.ReplaceAll(reason, "-", "_"), func(t *testing.T) {
			log := stubDispatchWorkerScript(t, "#!/bin/bash\nprintf '%s\\n' \"$*\" >> 'CALLLOG'\ncase \"$*\" in *'--runtime codex'*) echo 'codex withheld: the OS read restriction could not be enforced on this host ("+reason+"); text checks alone do not bound reads' >&2; echo 'DISPATCH_RESULT kind=error reason="+reason+"' >&2; exit 2 ;; esac\necho 'DISPATCH_RESULT kind=ok reason=review' >&2\n")
			rc, out := runCapt(t, "cross-model", "--codex-approved", "--runtime", "codex", "--brief", writeBrief(t, "brief"))
			if !strings.Contains(out, "codex withheld: the OS read restriction could not be enforced on this host ("+reason+"); text checks alone do not bound reads") {
				t.Fatalf("FAIL withheld explanation %s: %s", reason, out)
			}
			if rc != 0 || !strings.Contains(out, "outcome=ran runtime=agy") || strings.Count(readFile(t, log), "\n") != 2 {
				t.Fatalf("FAIL refusal handover %s: rc=%d %s calls=%s", reason, rc, out, readFile(t, log))
			}
		})
	}
}

func TestWorkerReadRefusalWording(t *testing.T) {
	worker := readFile(t, "../../bin/dispatch-worker")
	if !strings.Contains(worker, "printf '"+codexReadRefusalFormat+"\\n'") {
		t.Fatal("FAIL worker withheld format differs from relay")
	}
}

func TestCrossModelReadRefusalExactLine(t *testing.T) {
	t.Setenv("REVIEW_GATE_RUNTIME_ORDER", "codex,agy")
	oldLookup := visibilityLookup
	visibilityLookup = func(string) (string, error) { return "", fmt.Errorf("test lookup disabled") }
	t.Cleanup(func() { visibilityLookup = oldLookup })
	t.Run("exact_line", func(t *testing.T) {
		log := stubDispatchWorkerScript(t, `#!/bin/bash
printf '%s\n' "$*" >> 'CALLLOG'
case "$*" in *'--runtime codex'*)
 echo 'codex withheld: the OS read restriction could not be enforced on this host (review-read-config); text checks alone do not bound reads EXTRA' >&2
 echo 'codex withheld: the OS read restriction could not be enforced on this host (review-read-unenforced); text checks alone do not bound reads' >&2
 echo 'DISPATCH_RESULT kind=error reason=review-read-config' >&2
 exit 2 ;;
esac
echo 'DISPATCH_RESULT kind=ok reason=review' >&2
`)
		rc, out := runCapt(t, "cross-model", "--codex-approved", "--runtime", "codex", "--workdir", recordRepo(t), "--brief", writeBrief(t, "brief"))
		if rc != 0 || strings.Count(readFile(t, log), "\n") != 2 {
			t.Fatalf("FAIL exact withheld relay fixture did not dispatch both workers: rc=%d %s", rc, out)
		}
		if strings.Contains(out, "codex withheld:") {
			t.Fatal("FAIL exact withheld relay: unexpected prefixed line")
		}
	})
}
