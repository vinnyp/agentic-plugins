package main

import (
	"crypto/sha256"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var attemptDeadline = func(d time.Duration) time.Duration { return d }
var outcomeNow = time.Now
var workerDuration = regexp.MustCompile(`^([0-9]+(?:\.[0-9]*)?|\.[0-9]+)([smhd]?)$`)

func parseWorkerDuration(value string) (time.Duration, error) {
	m := workerDuration.FindStringSubmatch(value)
	if m == nil {
		return 0, fmt.Errorf("invalid duration %q", value)
	}
	n, err := strconv.ParseFloat(m[1], 64)
	scale := map[string]time.Duration{"": time.Second, "s": time.Second, "m": time.Minute, "h": time.Hour, "d": 24 * time.Hour}[m[2]]
	ns := n * float64(scale)
	if err != nil || math.IsInf(ns, 0) || ns >= float64(math.MaxInt64) || ns < 1 {
		return 0, fmt.Errorf("invalid duration %q", value)
	}
	return time.Duration(ns), nil
}
func attemptBounds(review string) (bound, grace time.Duration, err error) {
	values := []string{os.Getenv("DISPATCH_PROBE_TIMEOUT_SECS"), review, os.Getenv("KILL_AFTER"), os.Getenv("REVIEW_GATE_SETUP_HEADROOM_SECS")}
	defaults := []string{"90", "15m", "30s", "1000"}
	var durations [4]time.Duration
	for i, v := range values {
		names := []string{"DISPATCH_PROBE_TIMEOUT_SECS", "--timeout", "KILL_AFTER", "REVIEW_GATE_SETUP_HEADROOM_SECS"}
		_, present := os.LookupEnv(names[i])
		if v == "" && i != 1 && !present {
			v = defaults[i]
		}
		if (i == 0 || i == 3) && !regexp.MustCompile(`^[0-9]+$`).MatchString(v) {
			return 0, 0, fmt.Errorf("%s: invalid seconds %q", names[i], v)
		}
		durations[i], err = parseWorkerDuration(v)
		if err != nil {
			return 0, 0, fmt.Errorf("%s: %w", names[i], err)
		}
		if bound > time.Duration(math.MaxInt64)-durations[i] {
			return 0, 0, fmt.Errorf("%s: deadline overflow", names[i])
		}
		bound += durations[i]
	}
	return bound, durations[2], nil
}

func openOutcomeLog(path string) (*os.File, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("log must be a regular non-symlink file")
	}
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return nil, err
	}
	if gitOutput(filepath.Dir(real), "rev-parse", "--is-inside-work-tree") != "true" {
		return nil, fmt.Errorf("log must be inside a git work tree")
	}
	f, err := os.OpenFile(path, os.O_RDWR|os.O_APPEND|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return nil, err
	}
	opened, err := f.Stat()
	if err != nil || !os.SameFile(info, opened) {
		f.Close()
		return nil, fmt.Errorf("log changed during open")
	}
	return f, nil
}

var slugUnsafe = regexp.MustCompile(`[^a-z0-9._-]`)

func checkoutIdentity(s briefSafety) (root, branch string, err error) {
	if s.checkout != "" {
		return s.checkout, s.branch, nil
	}
	root = gitOutput(s.root, "rev-parse", "--show-toplevel")
	if root == "" {
		root = s.root
	}
	root, err = filepath.EvalSymlinks(root)
	if err != nil {
		return
	}
	root, err = filepath.Abs(root)
	branch = gitOutput(root, "symbolic-ref", "--quiet", "--short", "HEAD")
	if branch == "" {
		branch = "detached"
	}
	return
}
func outcomePath(s briefSafety) (string, error) {
	root, branch, err := checkoutIdentity(s)
	if err != nil {
		return "", err
	}
	sum := fmt.Sprintf("%x", sha256.Sum256([]byte(root)))[:12]
	slug := "local-" + sum
	if s.repo != "" {
		slug = slugUnsafe.ReplaceAllString(strings.ReplaceAll(strings.ToLower(s.repo), "/", "__"), "-")
	}
	base := os.Getenv("XDG_STATE_HOME")
	if !filepath.IsAbs(base) {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		base = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(base, "agent-dispatch", "review-gate", slug, sum+"-"+slugUnsafe.ReplaceAllString(branch, "-"), "outcome"), nil
}

// Walk every component before creating or removing a target; never re-mode shared directories.
func safeStateDir(dir string, create bool) error {
	parent := filepath.Dir(dir)
	if parent != dir {
		if err := safeStateDir(parent, create); err != nil {
			return err
		}
	}
	info, err := os.Lstat(dir)
	if os.IsNotExist(err) {
		if !create {
			return nil
		}
		return os.Mkdir(dir, 0700)
	}
	if err != nil {
		return err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("unsafe state directory")
	}
	return nil
}
func invalidateOutcome(s briefSafety) error {
	path, err := outcomePath(s)
	if err != nil {
		return err
	}
	if err = safeStateDir(filepath.Dir(path), false); err != nil {
		return err
	}
	info, err := os.Lstat(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("unsafe outcome target")
	}
	return os.Remove(path)
}

var appendOutcomeLog = func(f *os.File, block string) error {
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if info.Size() > 0 {
		var last [1]byte
		if _, err = f.ReadAt(last[:], info.Size()-1); err != nil && err != io.EOF {
			return err
		}
		if last[0] != '\n' {
			block = "\n" + block
		}
	}
	if _, err = f.WriteString(block); err != nil {
		return err
	}
	return nil
}

func writeOutcome(s briefSafety, results []string, aggregate string, reasons ...string) (string, error) {
	path, err := outcomePath(s)
	if err != nil {
		return path, err
	}
	dir := filepath.Dir(path)
	if err = safeStateDir(dir, true); err != nil {
		return path, err
	}
	if info, e := os.Lstat(path); e == nil {
		if !info.Mode().IsRegular() {
			return path, fmt.Errorf("outcome must be a regular non-symlink file")
		}
	} else if !os.IsNotExist(e) {
		return path, e
	}
	var b strings.Builder
	fmt.Fprintf(&b, "aggregate=%s\nwritten_at=%s\nbriefs=%d\n", aggregate, outcomeNow().UTC().Format(time.RFC3339), len(results))
	if len(reasons) > 0 && reasons[0] != "" {
		fmt.Fprintf(&b, "aggregate_reason=%s\n", reasons[0])
	}
	root, branch, err := checkoutIdentity(s)
	if err != nil {
		return path, err
	}
	fmt.Fprintf(&b, "checkout=%s\nbranch=%s\nhead=%s\n", root, branch, s.head)
	for i, line := range results {
		if i < len(s.briefPaths) {
			fmt.Fprintf(&b, "brief.%d.path=%s\n", i+1, s.briefPaths[i])
		}
		for _, kv := range strings.Fields(strings.TrimPrefix(line, "CROSS_MODEL_RESULT ")) {
			fmt.Fprintf(&b, "brief.%d.%s\n", i+1, kv)
		}
	}
	f, err := os.CreateTemp(dir, ".outcome-")
	if err != nil {
		return path, err
	}
	defer os.Remove(f.Name())
	if err = f.Chmod(0600); err != nil {
		f.Close()
		return path, err
	}
	if _, err = f.WriteString(b.String()); err != nil {
		f.Close()
		return path, err
	}
	if err = f.Close(); err != nil {
		return path, err
	}
	if info, e := os.Lstat(path); e == nil && !info.Mode().IsRegular() {
		return path, fmt.Errorf("unsafe outcome target")
	}
	return path, os.Rename(f.Name(), path)
}
