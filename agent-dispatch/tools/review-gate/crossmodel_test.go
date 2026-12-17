package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

func TestCrossModelBackstopDoesNotExceedDispatchWorkerDefault(t *testing.T) {
	// dispatch-worker ships in agent-dispatch@agentic-plugins, not this repo, so the
	// subject of this cross-repo invariant is the dispatch-worker that crossmodel.go
	// actually execs: the one on PATH. When it is absent the invariant is NOT checked —
	// say so loudly rather than reporting a green that evaluated nothing.
	dispatchWorker, err := exec.LookPath("dispatch-worker")
	if err != nil {
		t.Skipf("NOT EVALUATED: dispatch-worker is not on PATH (%v) — the Go backstop (%d) was "+
			"never compared against DISPATCH_MIN_REVIEW_BYTES. Install agent-dispatch@agentic-plugins.",
			err, shortReviewBodyByteThreshold)
	}
	b, err := os.ReadFile(dispatchWorker)
	if err != nil {
		t.Fatalf("read dispatch-worker at %s: %v", dispatchWorker, err)
	}
	re := regexp.MustCompile(`MIN_REVIEW_BYTES="\$\{DISPATCH_MIN_REVIEW_BYTES:-([0-9]+)\}"`)
	m := re.FindSubmatch(b)
	if m == nil {
		t.Fatalf("could not read DISPATCH_MIN_REVIEW_BYTES default from %s", dispatchWorker)
	}
	bashDefault, err := strconv.Atoi(string(m[1]))
	if err != nil {
		t.Fatal(err)
	}
	if shortReviewBodyByteThreshold > bashDefault {
		t.Fatalf("Go sanity backstop %d exceeds dispatch-worker default %d", shortReviewBodyByteThreshold, bashDefault)
	}
}

// stubDispatchWorker writes a fake dispatch-worker that echoes a review to stdout,
// the REVIEW_OUTFILE line to stderr, appends to a call-log, and exits rc.
func stubDispatchWorker(t *testing.T, reviewBody string, rc int) (callLog string) {
	t.Helper()
	dir := t.TempDir()
	callLog = filepath.Join(dir, "calls.log")
	script := "#!/usr/bin/env bash\n" +
		"echo \"$@\" >> " + callLog + "\n" +
		"echo '" + reviewBody + "'\n" +
		"echo 'REVIEW_OUTFILE=/tmp/x (rc=" + strconv.Itoa(rc) + ")' >&2\n" +
		"exit " + strconv.Itoa(rc) + "\n"
	p := filepath.Join(dir, "dispatch-worker")
	if err := os.WriteFile(p, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return callLog
}

func stubDispatchWorkerScript(t *testing.T, script string) (callLog string) {
	t.Helper()
	dir := t.TempDir()
	callLog = filepath.Join(dir, "calls.log")
	p := filepath.Join(dir, "dispatch-worker")
	if err := os.WriteFile(p, []byte(strings.ReplaceAll(script, "CALLLOG", callLog)), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return callLog
}

func writeBrief(t *testing.T, name string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(p, []byte("BRIEF BODY long enough to be a real review brief for the stub.\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func writeBriefCleanPath(t *testing.T, name string) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "reviewgate-brief-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte("BRIEF BODY long enough to be a real review brief for the stub.\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestCrossModelCapturesStdoutReview(t *testing.T) {
	stubDispatchWorker(t, "AGY REVIEW FINDINGS HERE "+strings.Repeat("details ", 300), 0)
	b := writeBrief(t, "b1.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b, "--timeout", "1m")
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	if !strings.Contains(out, "AGY REVIEW FINDINGS HERE") {
		t.Fatalf("did not capture stdout review: %q", out)
	}
}

func TestCrossModelRc8NoRetryFallback(t *testing.T) {
	callLog := stubDispatchWorker(t, "short", 8)
	b := writeBrief(t, "b1.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b, "--timeout", "1m")
	if rc == 0 {
		t.Fatalf("rc8 should surface non-zero")
	}
	if !strings.Contains(strings.ToLower(out), "fall back") && !strings.Contains(strings.ToLower(out), "local reviewer") {
		t.Fatalf("rc8 must surface the fall-back-to-local guidance: %q", out)
	}
	calls := readFile(t, callLog)
	if strings.Count(calls, "\n") != 1 {
		t.Fatalf("rc8 must NOT retry; got %d dispatch calls", strings.Count(calls, "\n"))
	}
}

func TestCrossModelRc1EmptyBodyFallbackDisposition(t *testing.T) {
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
echo 'REVIEW_OUTFILE=/tmp/x (rc=1)' >&2
exit 1
`)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 8 {
		t.Fatalf("rc=%d want 8", rc)
	}
	if !strings.Contains(out, "rc 8 - empty/short review") {
		t.Fatalf("empty rc1 body must use fallback disposition: %q", out)
	}
	if !strings.Contains(out, "body_bytes=0") {
		t.Fatalf("summary must report measured length 0: %q", out)
	}
}

func TestCrossModelRc0EmptyBodyFallbackDisposition(t *testing.T) {
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
echo 'REVIEW_OUTFILE=/tmp/x (rc=0)' >&2
exit 0
`)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 8 {
		t.Fatalf("rc=%d want 8", rc)
	}
	if !strings.Contains(out, "rc 8 - empty/short review") || !strings.Contains(out, "body_bytes=0") {
		t.Fatalf("empty rc0 body must use fallback disposition and report length: %q", out)
	}
}

func TestReviewDispositionShortBodyPreservesUnknownAndSignalRCs(t *testing.T) {
	for _, tc := range []struct {
		name string
		rc   int
		want int
	}{
		{name: "successful_rc0", rc: 0, want: 8},
		{name: "successful_rc1", rc: 1, want: 8},
		{name: "unknown_rc9", rc: 9, want: 9},
		{name: "signal_rc137", rc: 137, want: 137},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := reviewDispositionRC(tc.rc, shortReviewBodyByteThreshold-1)
			if got != tc.want {
				t.Fatalf("reviewDispositionRC(%d, short body)=%d want %d", tc.rc, got, tc.want)
			}
		})
	}
}

// rc 3 is dispatch-worker's "the review could not physically run" (runtime binary
// not on PATH, or no isolated review worktree could be allocated). It must pass
// through as 3 with its own diagnosis, NOT be remapped to disposition 8
// ("empty/short review - do NOT retry"): a missing binary is not a short review, and
// "fall back to a local reviewer" is the wrong instruction when the fix is to install
// the binary or free a worktree dir. An empty body on rc 3 is expected — a review that
// could not run produces nothing.
func TestCrossModelRc3InfraEmptyBodyPassesThrough(t *testing.T) {
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
echo 'dispatch-worker: agy not on PATH' >&2
exit 3
`)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 3 {
		t.Fatalf("rc=%d want 3 (infra, passed through)", rc)
	}
	if !strings.Contains(out, "rc 3 - runtime binary not on PATH") {
		t.Fatalf("rc3 must surface the environment diagnosis: %q", out)
	}
	if strings.Contains(out, "empty/short review") {
		t.Fatalf("rc3 must NOT be remapped to the empty/short-review fallback: %q", out)
	}
	if !strings.Contains(out, "body_bytes=0") {
		t.Fatalf("summary must report measured length 0: %q", out)
	}
}

func TestCrossModelRc7AgyAuthSurfaced(t *testing.T) {
	stubDispatchWorker(t, "x", 7)
	b := writeBrief(t, "b1.md")
	_, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if !strings.Contains(strings.ToLower(out), "authenticat") {
		t.Fatalf("rc7 must surface agy-not-authenticated: %q", out)
	}
}

func TestCrossModelRc124Blocked(t *testing.T) {
	stubDispatchWorker(t, "x", 124) // strconv-based stub handles multi-digit rc
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 124 {
		t.Fatalf("rc=%d want 124", rc)
	}
	if !strings.Contains(out, "blocked (timed out; for agy --review, after one internal retry)") {
		t.Fatalf("rc124 must explain the blocked timeout: %q", out)
	}
}

func TestCrossModelInfraCodesPreserveEmptyBodyDisposition(t *testing.T) {
	for _, tc := range []struct {
		name string
		rc   int
		want string
	}{
		{name: "model_missing", rc: 9, want: "agy model not offered: fix lib/agy-models.sh or pass a model, then re-run; NOT a build failure"},
		{name: "timeout", rc: 124, want: "blocked (timed out; for agy --review, after one internal retry)"},
		{name: "codex_auth", rc: 5, want: "codex auth rejected"},
		{name: "dispatch_worker", rc: 2, want: "dispatch-worker usage error or dirty-tree refusal"},
		{name: "runtime_missing", rc: 3, want: "runtime binary not on PATH"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
echo 'REVIEW_OUTFILE=/tmp/x' >&2
exit `+strconv.Itoa(tc.rc)+`
`)
			b := writeBriefCleanPath(t, "plain.md")
			rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
			if rc != tc.rc {
				t.Fatalf("rc=%d want %d", rc, tc.rc)
			}
			if !strings.Contains(out, "rc "+strconv.Itoa(tc.rc)+" - "+tc.want) {
				t.Fatalf("empty infra rc must preserve disposition %q: %q", tc.want, out)
			}
			if strings.Contains(out, "empty/short review") {
				t.Fatalf("empty infra rc must not be remapped to fallback: %q", out)
			}
			if !strings.Contains(out, "body_bytes=0") {
				t.Fatalf("summary must report measured length 0: %q", out)
			}
		})
	}
}

func TestCrossModelThreadsFlags(t *testing.T) {
	callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
	b := writeBrief(t, "b1.md")
	rc, _ := runCapt(t, "cross-model", "--runtime", "codex", "--timeout", "9m", "--model", "custom-id", "--brief", b)
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	calls := readFile(t, callLog)
	for _, want := range []string{"--runtime codex", "--timeout 9m", "--model custom-id", "--review", "--brief"} {
		if !strings.Contains(calls, want) {
			t.Fatalf("call log missing %q: %q", want, calls)
		}
	}
}

func TestCrossModelThreadsWorkdir(t *testing.T) {
	callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
	b := writeBrief(t, "b1.md")
	workdir := t.TempDir()
	rc, _ := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b, "--workdir", workdir)
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	calls := readFile(t, callLog)
	if !strings.Contains(calls, "--workdir "+workdir) {
		t.Fatalf("dispatch-worker invocation missing --workdir %q: %q", workdir, calls)
	}
}

func TestCrossModelDefaultsWorkdirFromBriefRepoRoot(t *testing.T) {
	callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
	dir := t.TempDir()
	b := filepath.Join(dir, "brief.md")
	const briefRoot = "/tmp/review-gate-brief-root"
	body := "repo root: " + briefRoot + "\n\nBRIEF BODY long enough to be a real review brief for the stub.\n"
	if err := os.WriteFile(b, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	rc, _ := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	calls := readFile(t, callLog)
	if !strings.Contains(calls, "--workdir "+briefRoot) {
		t.Fatalf("dispatch-worker invocation did not default --workdir from brief repo root %q: %q", briefRoot, calls)
	}
}

func TestCrossModelExplicitWorkdirOverridesBriefRepoRoot(t *testing.T) {
	callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
	dir := t.TempDir()
	b := filepath.Join(dir, "brief.md")
	const briefRoot = "/tmp/review-gate-brief-root"
	body := "repo root: " + briefRoot + "\n\nBRIEF BODY long enough to be a real review brief for the stub.\n"
	if err := os.WriteFile(b, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	workdir := filepath.Join(t.TempDir(), "override")
	rc, _ := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b, "--workdir", workdir)
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	calls := readFile(t, callLog)
	if !strings.Contains(calls, "--workdir "+workdir) {
		t.Fatalf("dispatch-worker invocation missing explicit --workdir %q: %q", workdir, calls)
	}
	if strings.Contains(calls, "--workdir "+briefRoot) {
		t.Fatalf("explicit --workdir must override brief repo root %q: %q", briefRoot, calls)
	}
}

func TestCrossModelHealthyLongBodyReportsLength(t *testing.T) {
	body := strings.Repeat("healthy review body ", 120)
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
printf %s `+strconv.Quote(body)+`
echo 'REVIEW_OUTFILE=/tmp/x (rc=0)' >&2
exit 0
`)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 0 {
		t.Fatalf("rc=%d want 0", rc)
	}
	if !strings.Contains(out, "body_bytes="+strconv.Itoa(len(body))) {
		t.Fatalf("summary must report real body length %d: %q", len(body), out)
	}
	if strings.Contains(out, "empty/short review") {
		t.Fatalf("long healthy body must not be marked short: %q", out)
	}
}

func TestCrossModelShortBodyThresholdBoundary(t *testing.T) {
	for _, tc := range []struct {
		name string
		n    int
		want int
	}{
		{name: "just_under", n: shortReviewBodyByteThreshold - 1, want: 8},
		{name: "at_threshold", n: shortReviewBodyByteThreshold, want: 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := strings.Repeat("x", tc.n)
			stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
printf %s `+strconv.Quote(body)+`
echo 'REVIEW_OUTFILE=/tmp/x (rc=0)' >&2
exit 0
`)
			b := writeBriefCleanPath(t, "plain.md")
			rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
			if rc != tc.want {
				t.Fatalf("rc=%d want %d", rc, tc.want)
			}
			if !strings.Contains(out, "body_bytes="+strconv.Itoa(tc.n)) {
				t.Fatalf("summary must report boundary body length %d: %q", tc.n, out)
			}
		})
	}
}

func TestCrossModelRc0AgySignoff392BytesFallsBack(t *testing.T) {
	body := "Review complete. I checked the diff and found no issues requiring changes. The implementation looks good and the tests pass. " +
		"This is only a sign-off, not a substantive cross-model review with findings, risks, or verification notes. " +
		"Proceeding would recreate the regression where a short agy completion was counted as a review. "
	if len(body) > 392 {
		t.Fatalf("base fixture length=%d exceeds target 392", len(body))
	}
	body += strings.Repeat("x", 392-len(body))
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
printf %s `+strconv.Quote(body)+`
echo 'REVIEW_OUTFILE=/tmp/x (rc=0)' >&2
exit 0
`)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b)
	if rc != 8 {
		t.Fatalf("rc=%d want 8", rc)
	}
	if !strings.Contains(out, "rc 8 - empty/short review") || !strings.Contains(out, "body_bytes=392") {
		t.Fatalf("392B sign-off must fail over to fallback: %q", out)
	}
}

func TestCrossModelRc5(t *testing.T) {
	stubDispatchWorker(t, "x", 5)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "codex", "--brief", b)
	if rc != 5 {
		t.Fatalf("rc=%d want 5", rc)
	}
	if !strings.Contains(out, "codex auth") {
		t.Fatalf("rc5 must surface codex auth guidance: %q", out)
	}
}

func TestCrossModelRc6(t *testing.T) {
	stubDispatchWorker(t, "x", 6)
	b := writeBriefCleanPath(t, "plain.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "codex", "--brief", b)
	if rc != 6 {
		t.Fatalf("rc=%d want 6", rc)
	}
	if !strings.Contains(out, "limit") {
		t.Fatalf("rc6 must surface limit guidance: %q", out)
	}
}

func TestCrossModelMultiBriefSerializedSummary(t *testing.T) {
	callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
	b1, b2 := writeBrief(t, "b1.md"), writeBrief(t, "b2.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b1, "--brief", b2)
	if rc != 0 {
		t.Fatalf("rc=%d", rc)
	}
	if n := strings.Count(readFile(t, callLog), "\n"); n != 2 {
		t.Fatalf("want 2 serialized dispatch calls, got %d", n)
	}
	if !strings.Contains(out, "brief 1") || !strings.Contains(out, "brief 2") {
		t.Fatalf("summary must carry a per-brief rc line for each brief: %q", out)
	}
}

func TestCrossModelPartialFailure(t *testing.T) {
	body := strings.Repeat("review details ", 200)
	callLog := stubDispatchWorkerScript(t, `#!/usr/bin/env bash
n=0
if [ -f "CALLLOG" ]; then
  n=$(wc -l < "CALLLOG")
fi
echo "$@" >> "CALLLOG"
echo "`+body+`"
if [ "$n" -ge 1 ]; then
  exit 5
fi
exit 0
`)
	b1, b2 := writeBriefCleanPath(t, "one.md"), writeBriefCleanPath(t, "two.md")
	rc, out := runCapt(t, "cross-model", "--runtime", "agy", "--brief", b1, "--brief", b2)
	if rc != 5 {
		t.Fatalf("rc=%d want 5", rc)
	}
	if n := strings.Count(readFile(t, callLog), "\n"); n != 2 {
		t.Fatalf("want both dispatches to run, got %d", n)
	}
	if !strings.Contains(out, "brief 1") || !strings.Contains(out, "brief 2") {
		t.Fatalf("summary must carry both brief lines: %q", out)
	}
}

func readFile(t *testing.T, p string) string {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestCrossModelOmitsEmptyModel(t *testing.T) {
	for _, args := range [][]string{nil, {"--model", ""}} {
		callLog := stubDispatchWorker(t, "Minor: main.go:12 details\n"+strings.Repeat("review details ", 200), 0)
		b := writeBrief(t, "default-model.md")
		rc, _ := runCapt(t, append([]string{"cross-model", "--runtime", "agy", "--brief", b}, args...)...)
		if rc != 0 {
			t.Fatalf("rc=%d", rc)
		}
		if calls := readFile(t, callLog); strings.Contains(calls, "--model") {
			t.Fatalf("empty model must inherit dispatch-worker default: %q", calls)
		}
	}
}

func TestRcMeaning10(t *testing.T) {
	const want = "source repo changed during the review window (reviewer or a concurrent session) - inspect the named changes and restore them before committing; the review stands only if every change is known concurrent work; NOT a build failure"
	if got := rcMeaning(10); got != want {
		t.Fatalf("rcMeaning(10)=%q want %q", got, want)
	}
}

func TestReviewDisposition10NotRemapped(t *testing.T) {
	if !isInfrastructureRC(10) {
		t.Fatal("rc 10 must be infrastructure")
	}
	if got := reviewDispositionRC(10, 0); got != 10 {
		t.Fatalf("reviewDispositionRC(10, 0)=%d want 10", got)
	}
}

func TestCrossModelStopsOnRc10(t *testing.T) {
	callLog := stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
if [ "$(wc -l < "CALLLOG")" -eq 1 ]; then exit 10; fi
exit 124
`)
	b1, b2, b3 := writeBrief(t, "first.md"), writeBrief(t, "second.md"), writeBrief(t, "third.md")
	rc, out := runCapt(t, "cross-model", "--brief", b1, "--brief", b2, "--brief", b3)
	if rc != 10 {
		t.Fatalf("rc=%d want 10", rc)
	}
	if calls := strings.Count(readFile(t, callLog), "\n"); calls != 1 {
		t.Fatalf("dispatch calls=%d want 1", calls)
	}
	for i, b := range []string{b2, b3} {
		want := "- brief " + strconv.Itoa(i+2) + " (" + b + "): rc - (not dispatched: stopped after rc 10)"
		if !strings.Contains(out, want) {
			t.Fatalf("missing skipped summary %q: %q", want, out)
		}
	}
}

func TestCrossModelRc10BeatsEarlier124(t *testing.T) {
	callLog := stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
if [ "$(wc -l < "CALLLOG")" -eq 1 ]; then exit 124; fi
exit 10
`)
	rc, _ := runCapt(t, "cross-model", "--brief", writeBrief(t, "first.md"), "--brief", writeBrief(t, "second.md"))
	if rc != 10 {
		t.Fatalf("rc=%d want 10", rc)
	}
	if calls := strings.Count(readFile(t, callLog), "\n"); calls != 2 {
		t.Fatalf("dispatch calls=%d want 2", calls)
	}
}

func TestCrossModelSummaryCarriesState(t *testing.T) {
	stubDispatchWorkerScript(t, `#!/usr/bin/env bash
echo "$@" >> "CALLLOG"
echo 'DISPATCH_REVIEW_STATE=clean original_rc=0' >&2
echo 'unrelated stderr' >&2
echo 'DISPATCH_REVIEW_STATE=warn(2) original_rc=0' >&2
exit 0
`)
	_, out := runCapt(t, "cross-model", "--brief", writeBrief(t, "state.md"))
	_, summary, ok := strings.Cut(out, "# cross-model run summary\n")
	if !ok || !strings.Contains(summary, " state=warn(2)\n") {
		t.Fatalf("summary missing last state token: %q", out)
	}
	if strings.Contains(summary, "state=clean") || strings.Contains(summary, "original_rc=") {
		t.Fatalf("summary must contain only the last state token: %q", summary)
	}
}

func TestCodexReviewEvidenceAndRuntime(t *testing.T) {
	for _, tc := range []struct {
		name, evidence string
		want           int
	}{
		{"prose", "", 8},
		{"finding", "Major: src/main.go:12 broken\n", 0},
		{"security", "High: investigate\n", 0},
		{"requirements", "| R1.1 | ALIGN |\n", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			stubDispatchWorker(t, tc.evidence+strings.Repeat("review prose ", 100), 0)
			rc, out := runCapt(t, "cross-model", "--runtime", "codex", "--brief", "brief.md")
			if rc != tc.want {
				t.Fatalf("rc=%d want %d: %s", rc, tc.want, out)
			}
			if !strings.Contains(out, "runtime=codex") {
				t.Fatalf("missing runtime: %s", out)
			}
		})
	}
}

func TestReviewEvidenceParity(t *testing.T) {
	t.Setenv("DISPATCH_REVIEW_REQUIRE_EVIDENCE", "1")
	data, err := os.ReadFile("../../test/review-evidence.tsv")
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		fields := strings.SplitN(line, "\t", 2)
		t.Run(fields[1], func(t *testing.T) {
			stubDispatchWorker(t, fields[1]+"\n"+strings.Repeat("review prose ", 100), 0)
			rc, out := runCapt(t, "cross-model", "--runtime", "codex", "--brief", "brief.md")
			if strconv.Itoa(rc) != fields[0] {
				t.Fatalf("rc=%d want %s: %s", rc, fields[0], out)
			}
		})
	}
}

func TestCrossModelDispositionPins(t *testing.T) {
	for _, tc := range []struct {
		name, runtime, body string
		rc, want            int
		disabled            bool
	}{
		{"path-only", "codex", "src/main.go:12\n" + strings.Repeat("details ", 100), 0, 0, false},
		{"agy-runtime", "agy", strings.Repeat("details ", 100), 0, 0, false},
		{"short-row", "codex", "| R1.1 | ALIGN |\n", 0, 0, false},
		{"rc1-prose", "codex", strings.Repeat("looks fine ", 100), 1, 8, false},
		{"disabled-evidence", "codex", strings.Repeat("looks fine ", 100), 0, 0, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if tc.disabled {
				t.Setenv("DISPATCH_REVIEW_REQUIRE_EVIDENCE", "0")
			} else {
				t.Setenv("DISPATCH_REVIEW_REQUIRE_EVIDENCE", "1")
			}
			stubDispatchWorker(t, tc.body, tc.rc)
			rc, out := runCapt(t, "cross-model", "--runtime", tc.runtime, "--brief", "brief.md")
			if rc != tc.want || !strings.Contains(out, "runtime="+tc.runtime) {
				t.Fatalf("rc=%d want %d: %s", rc, tc.want, out)
			}
		})
	}
}

func TestRowVerdictExamples(t *testing.T) {
	data, err := os.ReadFile("../../test/row-verdict-cases.tsv")
	if err != nil {
		t.Fatal(err)
	}
	count := 0
	for _, line := range strings.Split(string(data), "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		fields := strings.SplitN(line, "\t", 2)
		if len(fields) != 2 || (fields[0] != "0" && fields[0] != "1") {
			t.Fatalf("invalid example: %q", line)
		}
		count++
		t.Run(strconv.Itoa(count), func(t *testing.T) {
			body := strings.ReplaceAll(fields[1], `\n`, "\n")
			if got := reviewRowVerdict.MatchString(body); got != (fields[0] == "1") {
				t.Errorf("match=%v want %s", got, fields[0])
			}
			stubDispatchWorker(t, body, 0)
			for _, runtime := range []string{"codex", "agy"} {
				rc, out := runCapt(t, "cross-model", "--runtime", runtime, "--brief", "brief.md")
				want := 8
				if fields[0] == "1" {
					want = 0
				}
				if rc != want {
					t.Fatalf("rc=%d want %d: %s", rc, want, out)
				}
			}
		})
	}
	if count == 0 {
		t.Fatal("empty row-verdict examples")
	}
}

func TestReviewRowCarriageReturns(t *testing.T) {
	for _, tc := range []struct {
		body string
		want bool
	}{
		{"R1\rOBJECT", false},
		{"R1 text\r OBJECT", false},
		{"| R1 | OBJECT |\r\n", true},
	} {
		if got := reviewRowVerdict.MatchString(tc.body); got != tc.want {
			t.Errorf("%q: got %v want %v", tc.body, got, tc.want)
		}
	}
}
