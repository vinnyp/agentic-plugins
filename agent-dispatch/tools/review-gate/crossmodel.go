package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unicode"
)

// workerPath is replaceable by tests; production never searches PATH.
var workerPath = siblingWorkerPath

func siblingWorkerPath() (string, error) {
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	real, err := filepath.EvalSymlinks(exe)
	if err != nil {
		return "", err
	}
	return executableWorker(filepath.Join(filepath.Dir(real), "..", "bin", "dispatch-worker"))
}

func executableWorker(path string) (string, error) {
	info, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0111 == 0 {
		return "", fmt.Errorf("worker is not executable")
	}
	return path, nil
}

func rcMeaning(rc int) string {
	switch rc {
	case 0:
		return "review completed"
	case 1:
		return "internal worker error; inspect worker diagnostics"
	case 2:
		return "usage error or dirty-path refusal; fix invocation or checkout"
	case 3:
		return "runtime binary missing or environment/isolated clone setup failed"
	case 5:
		return "codex auth rejected; run codex login"
	case 6:
		return "codex rate/usage limit; wait before dispatching"
	case 7:
		return "agy not authenticated; sign in"
	case 8:
		return "thin review; fall back to a local reviewer"
	case 9:
		return "model not offered; fix model selection"
	case 10:
		return "source repo changed during review; inspect named changes"
	case 14:
		return "smoke probe failed or timed out; review not launched"
	case 15:
		return "the runtime itself exited non-zero"
	case 124:
		return "review hung at its bound"
	case 130, 143:
		return "interrupted by signal"
	default:
		return fmt.Sprintf("dispatch-worker rc %d", rc)
	}
}

var resultLine = regexp.MustCompile(`^DISPATCH_RESULT kind=([a-z0-9-]+) reason=([a-z0-9-]+)$`)
var commitSHA = regexp.MustCompile(`^[a-fA-F0-9]{40}$`)

func field(s string) string {
	return strings.Map(func(r rune) rune {
		if r == ',' || r == ':' || unicode.IsSpace(r) {
			return '-'
		}
		return r
	}, s)
}

func protectOutcomes(s string) string {
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		if strings.HasPrefix(strings.TrimSpace(line), "CROSS_MODEL_RESULT") {
			lines[i] = "| " + line
		}
	}
	return strings.Join(lines, "\n")
}

func trustedResult(rc int, stderr string) (kind, reason, outcome string) {
	last := ""
	for _, line := range strings.Split(stderr, "\n") {
		if strings.HasPrefix(line, "DISPATCH_RESULT") {
			last = line
		}
	}
	m := resultLine.FindStringSubmatch(last)
	kind, allowed := "error", []string{fmt.Sprintf("exit-%d", rc)}
	switch rc {
	case 0:
		kind, allowed = "ok", []string{"review"}
	case 14:
		kind, allowed = "unavailable", []string{"smoke-probe-failed", "smoke-probe-timeout"}
	case 7:
		kind, allowed = "unavailable", []string{"agy-auth"}
	case 9:
		kind, allowed = "unavailable", []string{"model-not-offered"}
	case 3:
		allowed = []string{"environment", "no-isolated-clone"}
		if len(m) == 3 && m[1] == "unavailable" && m[2] == "runtime-missing" {
			kind, allowed = "unavailable", []string{"runtime-missing"}
		}
	case 5:
		kind, allowed = "unavailable", []string{"codex-auth"}
	case 6:
		kind, allowed = "unavailable", []string{"codex-limit"}
	case 8:
		kind, allowed = "rejected", []string{"thin-review"}
	case 124:
		kind, allowed = "hung", []string{"bound"}
	case 15:
		kind, allowed = "unavailable", []string{"runtime-exit"}
	case 1:
		allowed = []string{"internal"}
	case 130, 143:
		kind, allowed = "interrupted", []string{"signal"}
	case 2:
		allowed = []string{"usage", "dirty-path"}
	case 10:
		kind, allowed = "rejected", []string{"source-drift"}
	}
	reason = "no-result"
	if len(m) == 3 && m[1] == kind && contains(allowed, m[2]) {
		reason = m[2]
	}
	// The bound is authoritative even if a hung worker forges a success line (AE9).
	if rc == 124 {
		reason = "bound"
	}
	outcome = "not-run"
	if rc == 0 && reason == "review" {
		outcome = "ran"
	}
	if rc == 2 || rc == 10 || (rc == 3 && kind == "error") {
		outcome = "error"
	}
	return
}

func briefRange(path string) string {
	data, _ := os.ReadFile(path)
	for _, line := range strings.Split(string(data), "\n") {
		if value, ok := strings.CutPrefix(line, "- range:"); ok && strings.TrimSpace(value) != "" {
			return field(strings.TrimSpace(value))
		}
	}
	return "none"
}

func declaredBriefRepoRoot(brief string) (string, bool) {
	b, err := os.ReadFile(brief)
	if err != nil {
		return "", false
	}
	for _, line := range strings.Split(string(b), "\n") {
		if root, ok := strings.CutPrefix(line, "repo root: "); ok {
			root = strings.TrimSpace(root)
			if root != "" {
				return root, true
			}
			return "", false
		}
	}
	return "", false
}

func cmdCrossModel(args []string) int {
	fs := flag.NewFlagSet("cross-model", flag.ContinueOnError)
	runtime := fs.String("runtime", "agy", "agy|codex (default agy - the capability-confirmed reviewer)")
	model := fs.String("model", "", "model override passed to dispatch-worker")
	timeout := fs.String("timeout", "15m", "per-brief external timeout")
	workdir := fs.String("workdir", "", "checkout directory dispatch-worker reviews (default: each brief's declared repo root, else current working directory)")
	prTarget := fs.String("pr-target", "", "expected GitHub owner/name (narrows visibility)")
	visibility := fs.String("visibility", "auto", "auto|private|unknown (visibility cap)")
	approved := fs.Bool("codex-approved", false, "approve codex egress for this run")
	probeCache := fs.String("probe-cache", "", "shared worker probe-cache file (default private temporary file)")
	logPath := fs.String("log", "", "append validated outcomes to an existing git work-tree log")
	var briefs repeated
	fs.Var(&briefs, "brief", "brief file (repeatable; runs serialized)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	bound, grace, err := attemptBounds(*timeout)
	if err != nil {
		fmt.Fprintln(os.Stderr, "cross-model:", err)
		return 2
	}
	var outcomeLog *os.File
	if *logPath != "" {
		outcomeLog, err = openOutcomeLog(*logPath)
		if err != nil {
			fmt.Fprintln(os.Stderr, "cross-model:", err)
			return 2
		}
		defer outcomeLog.Close()
	}
	explicitWorkdir, explicitRuntime := false, false
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "runtime" {
			explicitRuntime = true
		}
		if f.Name == "workdir" {
			explicitWorkdir = true
		}
	})
	reviewWorkdir := *workdir
	if explicitWorkdir {
		if abs, err := filepath.Abs(reviewWorkdir); err == nil {
			reviewWorkdir = abs
		}
	}
	if *runtime != "agy" && *runtime != "codex" {
		fmt.Fprintln(os.Stderr, "cross-model: --runtime must be agy|codex")
		return 1
	}
	order, orderErr := runtimeOrder(os.Getenv("REVIEW_GATE_RUNTIME_ORDER"), *runtime, explicitRuntime)
	if orderErr != nil {
		fmt.Fprintln(os.Stderr, "cross-model:", orderErr)
		return 2
	}
	if (*visibility != "auto" && *visibility != "private" && *visibility != "unknown") || (*prTarget != "" && !repoName.MatchString(*prTarget)) {
		fmt.Fprintln(os.Stderr, "cross-model: invalid visibility or pr-target")
		return 2
	}
	if len(briefs) == 0 {
		fmt.Fprintln(os.Stderr, "cross-model: at least one --brief required")
		return 1
	}
	if *probeCache == "" {
		dir, err := os.MkdirTemp("", "review-gate-probes-")
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
		defer os.RemoveAll(dir)
		f, err := os.OpenFile(filepath.Join(dir, "cache"), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
		f.Close()
		*probeCache = f.Name()
	}
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(os.Stderr, "cross-model: cannot resolve current working directory:", err)
		return 2
	}
	aggregate := "ran"
	var summary strings.Builder
	var results []string
	summary.WriteString("# cross-model run summary\n\n")
	safety := make([]briefSafety, 0, len(briefs))
	visibilityCache := map[string]string{}
	for _, b := range briefs {
		briefWorkdir := reviewWorkdir
		if !explicitWorkdir {
			briefWorkdir = cwd
			if root, ok := declaredBriefRepoRoot(b); ok {
				briefWorkdir = root
			}
		}
		safety = append(safety, inspectBrief(b, briefWorkdir, *prTarget, *visibility, visibilityCache))
	}
	for i, s := range safety {
		repo := s.repo
		if repo == "" {
			repo = "none"
		}
		fmt.Fprintf(os.Stderr, "review-gate: brief %d visibility=%s repo=%s (%s)\n", i+1, s.visibility, repo, s.why)
	}
	for i, b := range briefs {
		briefWorkdir := safety[i].root
		attempts := []string{}
		outcome, reason, kind, usedRuntime, commit := "not-run", "no-result", "", "none", "none"
		for index, r := range order {
			usedRuntime = r
			if r == "codex" {
				if withheld := codexWithheld(safety[i], *approved, len(attempts) > 0); withheld != "" {
					outcome, reason = "not-run", withheld
					if index == 0 && len(order) > 1 {
						continue
					}
					break
				}
			}
			var stdout, stderr strings.Builder
			start := time.Now()
			path, launchErr := workerPath()
			rc := -1
			deadlineHit := false
			if launchErr == nil {
				ctx, cancel := context.WithTimeout(context.Background(), attemptDeadline(bound))
				cmd := exec.CommandContext(ctx, path, "--runtime", r, "--review", "--brief", b, "--timeout", *timeout, "--workdir", briefWorkdir, "--probe-cache", *probeCache)
				if *model != "" {
					cmd.Args = append(cmd.Args, "--model", *model)
				}
				cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
				cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
				cmd.WaitDelay = grace + 10*time.Second
				cmd.Stdout, cmd.Stderr = &stdout, &stderr
				err := cmd.Run()
				deadlineHit = ctx.Err() == context.DeadlineExceeded || errors.Is(err, exec.ErrWaitDelay)
				if deadlineHit && cmd.Process != nil {
					_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
				}
				cancel()
				rc = 0
				if ee, ok := err.(*exec.ExitError); ok {
					rc = ee.ExitCode()
				} else if err != nil {
					launchErr = err
				}
			}
			elapsed := int64(time.Since(start).Seconds())
			kind, reason, outcome = trustedResult(rc, stderr.String())
			if deadlineHit {
				rc = 124
				launchErr = nil
				kind, reason, outcome = "hung", "gate-deadline", "not-run"
			}
			if launchErr != nil {
				kind, reason, outcome = "error", "worker-missing", "error"
			}
			fmt.Fprint(os.Stderr, protectOutcomes(stderr.String()))
			body := stdout.String()
			label := "review"
			if rc != 0 {
				label = "truncated review"
			}
			fmt.Fprintf(os.Stdout, "===== %s: brief %d (%s) rc=%d =====\n%s\n", label, i+1, b, rc, protectOutcomes(body))
			state := ""
			commit = "none"
			for _, line := range strings.Split(stderr.String(), "\n") {
				if value, ok := strings.CutPrefix(line, "DISPATCH_REVIEW_STATE="); ok {
					state, _, _ = strings.Cut(value, " ")
				}
				if value, ok := strings.CutPrefix(line, "DISPATCH_REVIEW_COMMIT="); ok {
					commit = "none"
					if commitSHA.MatchString(value) {
						commit = value
					}
				}
			}
			fmt.Fprintf(&summary, "- brief %d (%s): rc %d - %s (body_bytes=%d) runtime=%s", i+1, b, rc, rcMeaning(rc), len(body), field(r))
			if state != "" {
				fmt.Fprintf(&summary, " state=%s", field(state))
			}
			summary.WriteByte('\n')
			modelName := *model
			if modelName == "" {
				modelName = "default"
			}
			attempts = append(attempts, fmt.Sprintf("%s:%s:%d:%d:%s", kind, reason, elapsed, len(body), field(modelName)))
			if launchErr != nil || !handover(rc, kind) {
				break
			}
		}
		attemptList := strings.Join(attempts, ",")
		if attemptList == "" {
			attemptList = "none"
		}
		results = append(results, fmt.Sprintf("CROSS_MODEL_RESULT outcome=%s runtime=%s reason=%s commit=%s range=%s attempts=%s", outcome, usedRuntime, reason, commit, briefRange(b), attemptList))
		if outcome == "error" || (outcome == "not-run" && aggregate == "ran") {
			aggregate = outcome
		}
	}
	path, recordErr := writeOutcome(safety[0], results, aggregate)
	if recordErr != nil {
		aggregate = "error"
		fmt.Fprintf(os.Stderr, "review-gate: no-outcome: %v\n", recordErr)
	} else {
		fmt.Fprintf(os.Stderr, "review-gate: outcome file %s\n", path)
	}
	if outcomeLog != nil {
		block := "<!-- review-gate cross-model outcome -->\n```text\n" + strings.Join(results, "\n") + "\nCROSS_MODEL_RESULT aggregate=" + aggregate + "\n```\n"
		if _, err := outcomeLog.WriteString(block); err != nil {
			aggregate = "error"
			fmt.Fprintln(os.Stderr, "review-gate: log append:", err)
		}
	}
	fmt.Fprint(os.Stdout, protectOutcomes(summary.String()))
	for _, result := range results {
		fmt.Fprintln(os.Stdout, result)
	}
	fmt.Fprintf(os.Stdout, "CROSS_MODEL_RESULT aggregate=%s\n", aggregate)
	switch aggregate {
	case "error":
		return 17
	case "not-run":
		return 16
	default:
		return 0
	}
}
