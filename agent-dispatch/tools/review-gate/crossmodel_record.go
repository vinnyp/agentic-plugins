package main

import (
	"crypto/sha256"
	"fmt"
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
		if v == "" && i != 1 {
			v = defaults[i]
		}
		if (i == 0 || i == 3) && !regexp.MustCompile(`^[0-9]+$`).MatchString(v) {
			return 0, 0, fmt.Errorf("invalid seconds %q", v)
		}
		durations[i], err = parseWorkerDuration(v)
		if err != nil {
			return 0, 0, err
		}
		if bound > time.Duration(math.MaxInt64)-durations[i] {
			return 0, 0, fmt.Errorf("deadline overflow")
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
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|syscall.O_NOFOLLOW, 0)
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

func outcomePath(s briefSafety) (string, error) {
	slug := ""
	if s.repo != "" {
		slug = slugUnsafe.ReplaceAllString(strings.ReplaceAll(strings.ToLower(s.repo), "/", "__"), "-")
	} else {
		root := gitOutput(s.root, "rev-parse", "--show-toplevel")
		if root == "" {
			root = s.root
		}
		root, err := filepath.EvalSymlinks(root)
		if err != nil {
			return "", err
		}
		root, err = filepath.Abs(root)
		if err != nil {
			return "", err
		}
		slug = fmt.Sprintf("local-%x", sha256.Sum256([]byte(root)))[:18]
	}
	base := os.Getenv("XDG_STATE_HOME")
	if base == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		base = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(base, "agent-dispatch", "review-gate", slug, "outcome"), nil
}
func writeOutcome(s briefSafety, results []string, aggregate string) (string, error) {
	path, err := outcomePath(s)
	if err != nil {
		return path, err
	}
	dir := filepath.Dir(path)
	// Create private application directories; never follow a symlink at these components.
	base := filepath.Dir(filepath.Dir(dir))
	for _, p := range []string{base, filepath.Dir(dir), dir} {
		if err = os.MkdirAll(p, 0700); err != nil {
			return path, err
		}
		info, e := os.Lstat(p)
		if e != nil {
			return path, e
		}
		if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return path, fmt.Errorf("unsafe state directory")
		}
		if err = os.Chmod(p, 0700); err != nil {
			return path, err
		}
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
	for i, line := range results {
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
