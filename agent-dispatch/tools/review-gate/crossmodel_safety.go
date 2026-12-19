package main

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// visibilityLookup is a test seam; gh is independent of the sibling worker.
var visibilityLookup = lookupVisibility

func lookupVisibility(repo string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	return lookupVisibilityContext(ctx, repo)
}

func lookupVisibilityContext(ctx context.Context, repo string) (string, error) {
	cmd := exec.CommandContext(ctx, "gh", "repo", "view", repo, "--json", "visibility", "--jq", ".visibility")
	cmd.Env = []string{}
	for _, e := range os.Environ() {
		if !strings.HasPrefix(e, "GH_REPO=") {
			cmd.Env = append(cmd.Env, e)
		}
	}
	// A nil Stdin is /dev/null. Bound pipe collection too, if gh leaves descendants.
	cmd.WaitDelay = time.Second
	b, err := cmd.Output()
	return strings.TrimSpace(string(b)), err
}

func gitOutput(root string, args ...string) string {
	b, err := exec.Command("git", append([]string{"-C", root}, args...)...).Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

var repoName = regexp.MustCompile(`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`)

func remoteRepo(raw string) string {
	var path string
	if strings.HasPrefix(raw, "https://") || strings.HasPrefix(raw, "ssh://") {
		u, err := url.Parse(raw)
		if err != nil || !strings.EqualFold(u.Hostname(), "github.com") || u.RawQuery != "" || u.Fragment != "" {
			return ""
		}
		path = strings.TrimPrefix(u.Path, "/")
	} else if strings.HasPrefix(raw, "git@github.com:") {
		path = strings.TrimPrefix(raw, "git@github.com:")
	} else {
		return ""
	}
	path = strings.TrimSuffix(path, ".git")
	if !repoName.MatchString(path) {
		return ""
	}
	return path
}

func pushRepo(root string) string {
	branch := gitOutput(root, "symbolic-ref", "--quiet", "--short", "HEAD")
	remote := ""
	if branch != "" {
		remote = gitOutput(root, "config", "--get", "branch."+branch+".pushRemote")
	}
	if remote == "" {
		remote = gitOutput(root, "config", "--get", "remote.pushDefault")
	}
	if remote == "" && branch != "" {
		remote = gitOutput(root, "config", "--get", "branch."+branch+".remote")
	}
	if remote == "" {
		remote = "origin"
	}
	return remoteRepo(gitOutput(root, "remote", "get-url", "--push", remote))
}

type briefSafety struct {
	root, head, visibility, repo, why string
	clear                             bool
}

func inspectBrief(b, root, target, cap string, cache map[string]string) briefSafety {
	s := briefSafety{root: root, head: gitOutput(root, "rev-parse", "HEAD"), repo: pushRepo(root), visibility: "unknown", why: "remote-unresolved"}
	if s.repo != "" {
		s.why = "lookup"
		if target != "" && !strings.EqualFold(s.repo, target) {
			s.why = "pr-target-mismatch"
		} else {
			key := strings.ToLower(s.repo)
			v, ok := cache[key]
			if !ok {
				result, err := visibilityLookup(s.repo)
				v = "unknown"
				if err == nil {
					switch strings.TrimSpace(result) {
					case "PUBLIC":
						v = "public"
					case "PRIVATE":
						v = "private"
					}
				}
				cache[key] = v
			}
			s.visibility = v
		}
	}
	if cap != "auto" {
		s.visibility, s.why = cap, "visibility-cap"
	}
	s.clear = briefCleared(b, root, s.head)
	return s
}

var backtickToken = regexp.MustCompile("`([^`]+)`")
var lineSuffix = regexp.MustCompile(`:[0-9]+(-[0-9]+)?$`)

func briefCleared(brief, root, head string) bool {
	b, err := os.ReadFile(brief)
	if err != nil {
		return false
	}
	realRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return false
	}
	realRoot, err = filepath.Abs(realRoot)
	if err != nil {
		return false
	}
	preamble := false
	for _, line := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(line, "<!-- Review-brief closing") {
			break
		}
		if strings.HasPrefix(line, "- **Never touch a file you did not create.**") {
			preamble = true
		}
		if preamble {
			if strings.TrimSpace(line) == "" {
				preamble = false
			}
			continue
		}
		if strings.HasPrefix(line, "repo root:") {
			continue
		}
		var tokens []string
		for _, m := range backtickToken.FindAllStringSubmatch(line, -1) {
			tokens = append(tokens, m[1])
		}
		for _, token := range strings.Fields(line) {
			if strings.Contains(token, "/") {
				tokens = append(tokens, token)
			}
		}
		for _, token := range tokens {
			token = strings.Trim(token, "`\"'[]{}()<>")
			token = strings.TrimRight(token, "`\"'[]{}()<>.,;:")
			token = lineSuffix.ReplaceAllString(token, "")
			if token == "" || strings.Contains(token, "://") {
				continue
			}
			system := false
			for _, prefix := range []string{"/dev/", "/tmp/", "/private/tmp/", "/var/folders/", "/proc/", "/etc/", os.Getenv("TMPDIR")} {
				if prefix != "" && strings.HasPrefix(token, strings.TrimRight(prefix, "/")+"/") {
					system = true
					break
				}
			}
			if system {
				continue
			}
			path := token
			if !filepath.IsAbs(path) {
				path = filepath.Join(realRoot, path)
			}
			if _, err := os.Stat(path); err != nil {
				continue
			}
			real, err := filepath.EvalSymlinks(path)
			if err != nil {
				return false
			}
			rel, err := filepath.Rel(realRoot, real)
			if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
				return false
			}
			if head == "" {
				return false
			}
			if rel == "." {
				rel = ""
			}
			if err := exec.Command("git", "-C", realRoot, "cat-file", "-e", head+":"+filepath.ToSlash(rel)).Run(); err != nil {
				return false
			}
		}
	}
	return true
}

func runtimeOrder(value, selected string, explicit bool) ([]string, error) {
	if value == "" {
		value = "agy,codex"
	}
	order := strings.Split(value, ",")
	seen := map[string]bool{}
	for _, r := range order {
		if (r != "agy" && r != "codex") || seen[r] {
			return nil, fmt.Errorf("REVIEW_GATE_RUNTIME_ORDER must contain distinct agy,codex runtimes")
		}
		seen[r] = true
	}
	if explicit {
		next := []string{selected}
		for _, r := range order {
			if r != selected {
				next = append(next, r)
			}
		}
		order = next
	}
	return order, nil
}
func codexWithheld(s briefSafety, approved, backup bool) string {
	if backup && os.Getenv("REVIEW_GATE_CODEX_BACKUP") != "enabled" {
		return "codex-backup-disabled"
	}
	if s.visibility != "public" && !approved {
		if s.visibility == "private" {
			return "codex-not-approved"
		}
		return "visibility-unknown"
	}
	if !s.clear {
		return "brief-cites-outside"
	}
	return ""
}
func handover(rc int, kind string) bool {
	switch rc {
	case 0, 2, 10, 130, 143:
		return false
	case 3:
		return kind == "unavailable"
	default:
		return true
	}
}
