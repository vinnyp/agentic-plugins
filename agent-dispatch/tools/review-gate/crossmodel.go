package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
	"unicode"
)

const codexReadRefusalFormat = "codex withheld: the OS read restriction could not be enforced on this host (%s); text checks alone do not bound reads"

// workerPath is replaceable by tests; production never searches PATH.
var workerPath = siblingWorkerPath
var waitDelayMargin = 10 * time.Second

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
		return path, err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0111 == 0 {
		return path, fmt.Errorf("worker is not executable")
	}
	return path, nil
}

func rcMeaning(rc int) string {
	switch rc {
	case -1:
		return "worker could not be started"
	case 0:
		return "review completed"
	case 1:
		return "internal worker error; inspect worker diagnostics"
	case 2:
		return "usage/dirty-path error, or brief-names-live/brief-check-failed/review-read-config/review-read-unenforced/review-read-probe-failed refusal before launch"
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
		allowed = []string{"usage", "dirty-path", "brief-names-live", "brief-check-failed", "review-read-config", "review-read-unenforced", "review-read-probe-failed"}
	case 10:
		kind, allowed = "rejected", []string{"source-drift"}
	}
	reason = "no-result"
	if len(m) == 3 && m[1] == kind && contains(allowed, m[2]) {
		reason = m[2]
	}
	outcome = "not-run"
	if rc == 0 && reason == "review" {
		outcome = "ran"
	}
	if (rc == 2 && reason != "brief-names-live" && reason != "brief-check-failed" && reason != "review-read-config" && reason != "review-read-unenforced" && reason != "review-read-probe-failed") || rc == 10 {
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
	expectHead := fs.String("expect-head", "", "pin preflight HEAD and require the last worker commit on successful reviews")
	runtime := fs.String("runtime", "agy", "move this runtime to the front of REVIEW_GATE_RUNTIME_ORDER")
	model := fs.String("model", "", "model override for the first runtime only")
	timeout := fs.String("timeout", "15m", "per-brief external timeout")
	workdir := fs.String("workdir", "", "checkout directory dispatch-worker reviews (default: each brief's declared repo root, else current working directory)")
	prTarget := fs.String("pr-target", "", "expected GitHub owner/name (narrows visibility)")
	visibility := fs.String("visibility", "auto", "auto|private|unknown (visibility cap)")
	approved := fs.Bool("codex-approved", false, "approve codex egress for this run (backup controlled by REVIEW_GATE_CODEX_BACKUP)")
	probeCache := fs.String("probe-cache", "", "shared worker probe-cache file (default private temporary file)")
	logPath := fs.String("log", "", "append validated outcomes to an existing git work-tree log")
	var briefs repeated
	fs.Var(&briefs, "brief", "brief file (repeatable; runs serialized)")
	if err := fs.Parse(args); err != nil {
		return 1
	}
	bound, grace, err := attemptBounds(*timeout)
	if err != nil {
		fmt.Fprintln(os.Stderr, "cross-model:", err)
		return 1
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
	explicitWorkdir, explicitRuntime, explicitExpectHead := false, false, false
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "expect-head" {
			explicitExpectHead = true
		}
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
		return 1
	}
	if value, set := os.LookupEnv("REVIEW_GATE_CODEX_BACKUP"); set && value != "enabled" && value != "disabled" {
		fmt.Fprintln(os.Stderr, "cross-model: REVIEW_GATE_CODEX_BACKUP must be enabled or disabled")
		return 1
	}
	if *visibility != "auto" && *visibility != "private" && *visibility != "unknown" {
		fmt.Fprintln(os.Stderr, "cross-model: --visibility must be auto|private|unknown")
		return 1
	}
	if *prTarget != "" && !repoName.MatchString(*prTarget) {
		fmt.Fprintln(os.Stderr, "cross-model: --pr-target must be a GitHub owner/name")
		return 1
	}
	if len(briefs) == 0 {
		fmt.Fprintln(os.Stderr, "cross-model: at least one --brief required")
		return 1
	}
	privateDir, err := os.MkdirTemp("", "review-gate-probes-")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	defer os.RemoveAll(privateDir)
	if *probeCache == "" {
		*probeCache = filepath.Join(privateDir, "cache")
		if err := os.WriteFile(*probeCache, nil, 0600); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
	}
	snapshots := make([]string, len(briefs))
	for i, b := range briefs {
		data, err := os.ReadFile(b)
		if err != nil {
			fmt.Fprintln(os.Stderr, "cross-model: --brief:", err)
			return 2
		}
		snapshots[i] = filepath.Join(privateDir, fmt.Sprintf("brief-%d", i+1))
		if err := os.WriteFile(snapshots[i], data, 0600); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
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
	canCodex := contains(order, "codex") && (order[0] == "codex" || codexBackupEnabled())
	for _, b := range snapshots {
		briefWorkdir := reviewWorkdir
		if !explicitWorkdir {
			briefWorkdir = cwd
			if root, ok := declaredBriefRepoRoot(b); ok {
				briefWorkdir = root
			}
		}
		safety = append(safety, inspectBrief(b, briefWorkdir, *prTarget, *visibility, visibilityCache, canCodex))
	}
	checkout, _, err := checkoutIdentity(safety[0])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	for _, s := range safety[1:] {
		other, _, err := checkoutIdentity(s)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 2
		}
		if other != checkout {
			fmt.Fprintln(os.Stderr, "cross-model: --brief/--workdir: mixed checkouts")
			return 1
		}
	}
	safety[0].checkout = checkout
	_, safety[0].branch, _ = checkoutIdentity(briefSafety{root: checkout})
	safety[0].briefPaths = append([]string(nil), briefs...)
	if err := invalidateOutcome(safety[0]); err != nil {
		fmt.Fprintln(os.Stderr, "review-gate: no-outcome:", err)
		return 2
	}
	if explicitExpectHead {
		if !regexp.MustCompile(`^[a-fA-F0-9]{4,40}$`).MatchString(*expectHead) {
			fmt.Fprintln(os.Stderr, "review-gate: --expect-head: invalid commit")
			return 1
		}
		expected := gitOutput(checkout, "rev-parse", "--verify", *expectHead+"^{commit}")
		if expected == "" {
			fmt.Fprintln(os.Stderr, "review-gate: --expect-head: invalid commit")
			return 1
		}
		*expectHead = expected
		for _, s := range safety {
			if s.head != expected {
				fmt.Fprintf(os.Stderr, "review-gate: --expect-head: %s is at %s, expected %s\n", s.root, s.head, expected)
				return 1
			}
		}
	}
	signalCtx, stopSignals := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stopSignals()
	drift := false
	headMoved := false
	wedged := map[string]bool{}
	for i, s := range safety {
		repo := s.repo
		if repo == "" {
			repo = "none"
		}
		fmt.Fprintf(os.Stderr, "review-gate: brief %d visibility=%s repo=%s why=%s\n", i+1, s.visibility, repo, s.why)
	}
	for i, b := range briefs {
		briefWorkdir := safety[i].root
		attempts := []string{}
		outcome, reason, kind, usedRuntime, commit := "not-run", "no-result", "", "none", "none"
		if drift {
			outcome, reason = "error", "skipped-after-drift"
			if headMoved {
				reason = "skipped-after-head-moved"
			}
		}
		if signalCtx.Err() != nil {
			outcome, reason = "not-run", "signal"
		}
		for index, r := range order {
			if drift || signalCtx.Err() != nil {
				break
			}
			modelName := "default"
			if index == 0 && *model != "" {
				modelName = *model
			}
			if wedged[r] {
				fmt.Fprintf(os.Stderr, "review-gate: brief %d skipping %s: runtime-wedged\n", i+1, r)
				attempts = append(attempts, "skipped:runtime-wedged:0:0:"+field(modelName))
				outcome, reason = "not-run", "runtime-wedged"
				continue
			}
			if r == "codex" {
				if withheld := codexWithheld(safety[i], *approved, index > 0); withheld != "" {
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
			deadlineHit, interrupted := false, false
			if launchErr == nil {
				if r == "codex" {
					head := gitOutput(briefWorkdir, "rev-parse", "--short", "HEAD")
					if head == "" {
						head = "unknown"
					}
					fmt.Fprintf(os.Stderr, "review-gate: brief %d codex egress head=%s pushed=%s\n", i+1, head, pushedHead(briefWorkdir))
				}
				ctx, cancel := context.WithTimeout(signalCtx, attemptDeadline(bound))
				cmd := exec.CommandContext(ctx, path, "--runtime", r, "--review", "--brief", snapshots[i], "--timeout", *timeout, "--workdir", briefWorkdir, "--probe-cache", *probeCache)
				if index == 0 && *model != "" {
					cmd.Args = append(cmd.Args, "--model", *model)
				}
				cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
				var canceled atomic.Bool
				cmd.Cancel = func() error { canceled.Store(true); return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
				cmd.WaitDelay = grace + waitDelayMargin
				cmd.Stdout, cmd.Stderr = &stdout, &stderr
				err := cmd.Run()
				if cmd.Process != nil {
					usedRuntime = r
				}
				deadlineHit = canceled.Load() && ctx.Err() == context.DeadlineExceeded
				interrupted = signalCtx.Err() != nil
				if (deadlineHit || interrupted || errors.Is(err, exec.ErrWaitDelay)) && cmd.Process != nil {
					if syscall.Kill(-cmd.Process.Pid, 0) == nil {
						_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
					}
				}
				if errors.Is(err, exec.ErrWaitDelay) && !deadlineHit && !interrupted {
					fmt.Fprintln(os.Stderr, "review-gate: worker exited but descendants held its output; group killed")
					err = nil
				}
				cancel()
				rc = 0
				if ee, ok := err.(*exec.ExitError); ok {
					rc = ee.ExitCode()
				} else if err != nil {
					launchErr = err
					rc = -1
				}
			}
			elapsed := int64(time.Since(start).Seconds())
			kind, reason, outcome = trustedResult(rc, stderr.String())
			if deadlineHit {
				rc = 124
				launchErr = nil
				kind, reason, outcome = "hung", "gate-deadline", "not-run"
				wedged[r] = true
				fmt.Fprintf(os.Stderr, "review-gate: gate deadline %gs reached for brief %d on %s; sent TERM then KILL to the worker group\n", attemptDeadline(bound).Seconds(), i+1, r)
			}
			if interrupted {
				rc = 130
				launchErr = nil
				kind, reason, outcome = "interrupted", "signal", "not-run"
			}
			if launchErr != nil {
				fmt.Fprintf(os.Stderr, "review-gate: worker missing: %s: %v\n", path, launchErr)
				kind, reason, outcome = "error", "worker-missing", "error"
			}
			fmt.Fprint(os.Stderr, protectOutcomes(stderr.String()))
			body := stdout.String()
			fmt.Fprintf(os.Stdout, "===== review: brief %d (%s) rc=%d =====\n%s\n", i+1, b, rc, protectOutcomes(body))
			state := ""
			lastCommit := ""
			commit = "none"
			for _, line := range strings.Split(stderr.String(), "\n") {
				if deadlineHit {
					break
				}
				if value, ok := strings.CutPrefix(line, "DISPATCH_REVIEW_STATE="); ok {
					state, _, _ = strings.Cut(value, " ")
				}
				if value, ok := strings.CutPrefix(line, "DISPATCH_REVIEW_COMMIT="); ok {
					lastCommit = value
				}
			}
			if commitSHA.MatchString(lastCommit) {
				commit = lastCommit
			}
			if *expectHead != "" && !deadlineHit && kind != "interrupted" {
				if commit != "none" && !strings.EqualFold(commit, *expectHead) {
					kind, reason, outcome = "error", "head-moved", "error"
					drift, headMoved = true, true
				} else if commit == "none" && kind == "ok" && reason == "review" {
					kind, reason, outcome = "error", "no-reviewed-commit", "error"
				}
			}
			meaning := rcMeaning(rc)
			if deadlineHit {
				meaning = "gate attempt deadline; worker group terminated"
			}
			fmt.Fprintf(&summary, "- brief %d (%s): rc %d - %s (body_bytes=%d) runtime=%s", i+1, b, rc, meaning, len(body), field(r))
			if state != "" {
				fmt.Fprintf(&summary, " state=%s", field(state))
			}
			summary.WriteByte('\n')
			attempts = append(attempts, fmt.Sprintf("%s:%s:%d:%d:%s", kind, reason, elapsed, len(body), field(modelName)))
			if rc == 10 {
				drift = true
			}
			readRefusal := rc == 2 && contains([]string{"review-read-config", "review-read-unenforced", "review-read-probe-failed"}, reason)
			if readRefusal {
				for _, line := range strings.Split(stderr.String(), "\n") {
					if line == fmt.Sprintf(codexReadRefusalFormat, reason) {
						fmt.Fprintln(&summary, line)
					}
				}
			}
			if headMoved || launchErr != nil || interrupted || (!handover(rc, kind) && !readRefusal) {
				break
			}
		}
		attemptList := strings.Join(attempts, ",")
		if attemptList == "" {
			attemptList = "none"
		}
		results = append(results, fmt.Sprintf("CROSS_MODEL_RESULT outcome=%s runtime=%s reason=%s commit=%s range=%s attempts=%s", outcome, usedRuntime, reason, commit, briefRange(snapshots[i]), attemptList))
		if outcome == "error" || (outcome == "not-run" && aggregate == "ran") {
			aggregate = outcome
		}
	}
	aggregateReason := ""
	if outcomeLog != nil {
		block := "<!-- review-gate cross-model outcome -->\n```text\n" + strings.Join(results, "\n") + "\nCROSS_MODEL_RESULT aggregate=" + aggregate + "\n```\n"
		appendErr := appendOutcomeLog(outcomeLog, block)
		closeErr := outcomeLog.Close()
		if appendErr != nil || closeErr != nil {
			aggregate = "error"
			aggregateReason = "log-close-failed"
			if appendErr != nil {
				aggregateReason = "log-append-failed"
			}
			fmt.Fprintf(os.Stderr, "review-gate: log append: %v; close: %v\n", appendErr, closeErr)
		}
	}
	path, recordErr := writeOutcome(safety[0], results, aggregate, aggregateReason)
	if recordErr != nil {
		aggregate = "error"
		fmt.Fprintf(os.Stderr, "review-gate: no-outcome: %v\n", recordErr)
	} else {
		fmt.Fprintf(os.Stderr, "review-gate: outcome file %s\n", path)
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
