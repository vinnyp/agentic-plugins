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
	cmd := exec.CommandContext(ctx, "gh", "repo", "view", "github.com/"+repo, "--json", "visibility", "--jq", ".visibility")
	cmd.Env = githubLookupEnv()
	// A nil Stdin is /dev/null. Bound pipe collection too, if gh leaves descendants.
	cmd.WaitDelay = time.Second
	b, err := cmd.Output()
	return strings.TrimSpace(string(b)), err
}

func githubLookupEnv() []string {
	env := []string{}
	for _, e := range os.Environ() {
		if !strings.HasPrefix(e, "GH_REPO=") && !strings.HasPrefix(e, "GH_HOST=") && !strings.HasPrefix(e, "GH_ENTERPRISE_TOKEN=") {
			env = append(env, e)
		}
	}
	return env
}

var preflightGitTimeout = 10 * time.Second

func gitBytes(root string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), preflightGitTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", append([]string{"-C", root}, args...)...)
	cmd.WaitDelay = time.Second
	return cmd.Output()
}
func gitOutput(root string, args ...string) string {
	b, err := gitBytes(root, args...)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

var repoName = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$`)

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
	checkout, branch                  string
	briefPaths                        []string
}

func inspectBrief(b, root, target, cap string, cache map[string]string, needed ...bool) briefSafety {
	s := briefSafety{root: root, head: gitOutput(root, "rev-parse", "HEAD"), repo: pushRepo(root), visibility: "unknown", why: "no-remote"}
	lookupNeeded := len(needed) == 0 || needed[0]
	if cap == "auto" && s.repo != "" && !lookupNeeded {
		s.why = "not-needed"
	}
	if cap == "auto" && s.repo != "" && lookupNeeded {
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
			if v == "unknown" {
				s.why = "lookup-failed"
			}
		}
	}
	if cap != "auto" {
		s.visibility, s.why = cap, "capped"
	}
	s.clear = briefCleared(b, root, s.head)
	return s
}

var backtickToken = regexp.MustCompile("`([^`]+)`")
var linkToken = regexp.MustCompile(`\]\(([^)]+)\)|\[\[([^]]+)\]\]`)
var lineSuffix = regexp.MustCompile(`:[0-9]+(-[0-9]+)?$`)

func inside(root, path string) bool {
	rel, err := filepath.Rel(root, path)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}
func systemPath(path string) bool {
	prefixes := []string{"/dev", "/tmp", "/private/tmp", "/proc"}
	if tmp := os.Getenv("TMPDIR"); filepath.IsAbs(tmp) && filepath.Clean(tmp) != "/" {
		prefixes = append(prefixes, filepath.Clean(tmp))
	}
	for _, p := range prefixes {
		if strings.HasPrefix(path, p+string(filepath.Separator)) {
			return true
		}
		if real, err := filepath.EvalSymlinks(p); err == nil {
			p = real
		}
		if strings.HasPrefix(path, p+string(filepath.Separator)) {
			return true
		}
	}
	return false
}

type scanToken struct {
	text  string
	plain bool
}

func scanTokens(line string) []scanToken {
	var tokens []scanToken
	tickRun := 0
	for _, field := range strings.Fields(line) {
		plain := tickRun == 0 && !strings.Contains(field, "`") && !strings.Contains(field, "](") && !strings.Contains(field, "[[")
		tokens = append(tokens, scanToken{field, plain})
		for i := 0; i < len(field); {
			if field[i] != '`' {
				i++
				continue
			}
			end := i
			for end < len(field) && field[end] == '`' {
				end++
			}
			n := end - i
			if tickRun == 0 {
				tickRun = n
			} else if tickRun == n {
				tickRun = 0
			}
			i = end
		}
	}
	for _, m := range backtickToken.FindAllStringSubmatch(line, -1) {
		tokens = append(tokens, scanToken{m[1], false})
	}
	for _, m := range linkToken.FindAllStringSubmatch(line, -1) {
		tokens = append(tokens, scanToken{m[1], false}, scanToken{m[2], false})
	}
	var result []scanToken
	for _, token := range tokens {
		if _, value, ok := strings.Cut(token.text, "="); ok {
			result = append(result, scanToken{value, token.plain})
		}
		result = append(result, token)
	}
	return result
}
func briefCleared(brief, root, head string) bool {
	return scanBrief(brief, root, head, nil)
}

// refusing receives the current token, so callers can explain a refusal.
func scanBrief(brief, root, head string, refusing *string) bool {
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
	top := gitOutput(realRoot, "rev-parse", "--show-toplevel")
	if top == "" {
		return false
	}
	top, err = filepath.EvalSymlinks(top)
	if err != nil {
		return false
	}
	spellings := []string{strings.TrimRight(root, "/"), strings.TrimRight(realRoot, "/")}
	lines := strings.Split(string(b), "\n")
	for _, line := range lines {
		if rest, ok := strings.CutPrefix(line, "repo root:"); ok {
			value := strings.Trim(strings.TrimSpace(rest), "`\"'")
			if len(strings.Fields(value)) == 1 {
				spellings = append(spellings, strings.TrimRight(value, "/"))
			}
			break
		}
	}
	closing := len(lines)
	for i, line := range lines {
		if strings.HasPrefix(line, "<!-- Review-brief closing") {
			closing = i
		}
	}
	preamble, opening, sawRoot := false, true, false
	for i, line := range lines {
		if i >= closing {
			break
		}
		if opening && strings.HasPrefix(line, "- **Never touch a file you did not create.**") {
			preamble = true
		}
		if strings.TrimSpace(line) != "" {
			opening = false
		}
		if preamble {
			if strings.TrimSpace(line) == "" {
				preamble = false
			}
			continue
		}
		if rest, ok := strings.CutPrefix(line, "repo root:"); ok && !sawRoot {
			sawRoot = true
			if len(strings.Fields(rest)) == 1 {
				continue
			}
		}
		for _, scanned := range scanTokens(line) {
			raw := scanned.text
			if refusing != nil {
				*refusing = raw
			}
			suffix := raw
			for len(suffix) > 0 && strings.ContainsRune(".,;:?!)\"'`", rune(suffix[len(suffix)-1])) {
				if strings.HasSuffix(suffix, "/.") || strings.HasSuffix(suffix, "/..") {
					break
				}
				suffix = suffix[:len(suffix)-1]
			}
			if strings.Contains(strings.ReplaceAll(raw, "://", ":"), "//") || strings.Contains(raw, "/./") || strings.Contains(raw, "/../") || strings.HasSuffix(suffix, "/.") || strings.HasSuffix(suffix, "/..") {
				return false
			}
			token := strings.Trim(scanned.text, "`\"'[]()<>")
			token = strings.TrimRight(token, "`\"'[]()<>.,;:?!")
			token = lineSuffix.ReplaceAllString(token, "")
			if strings.HasPrefix(token, "file://") {
				scanned.plain = false
				token = strings.TrimPrefix(token, "file://")
			}
			if refusing != nil {
				*refusing = token
			}
			for _, element := range strings.Split(token, "/") {
				if element == ".git" {
					return false
				}
			}
			if token == "" || (scanned.plain && strings.Trim(token, "/") == "") || strings.Contains(token, "://") {
				continue
			}
			home, err := os.UserHomeDir()
			home = strings.TrimRight(home, "/")
			tildeProse := len(token) > 1 && token[0] == '~' && token[1] >= '0' && token[1] <= '9'
			anchored := filepath.IsAbs(token) || (strings.HasPrefix(token, "~") && !tildeProse) || strings.HasPrefix(token, "$HOME") || strings.HasPrefix(token, "${HOME")
			if anchored {
				if strings.ContainsAny(token, "*?[") || (strings.HasPrefix(token, "~") && !strings.HasPrefix(token, "~/")) || (strings.HasPrefix(token, "$") && !strings.HasPrefix(token, "$HOME/") && !strings.HasPrefix(token, "${HOME}/")) {
					return false
				}
			}
			for _, prefix := range []string{"${HOME}", "$HOME", "~"} {
				if token == prefix || strings.HasPrefix(token, prefix+"/") {
					if err != nil {
						return false
					}
					token = home + strings.TrimPrefix(token, prefix)
					break
				}
			}
			path := token
			if !filepath.IsAbs(path) {
				path = filepath.Join(realRoot, path)
			}
			path = filepath.Clean(path)
			info, statErr := os.Stat(path)
			diskName := ""
			if scanned.plain && !anchored && !strings.Contains(token, "/") {
				entries, readErr := os.ReadDir(filepath.Dir(path))
				if readErr != nil {
					return false
				}
				for _, entry := range entries {
					if strings.EqualFold(entry.Name(), token) {
						diskName = entry.Name()
						path = filepath.Join(realRoot, diskName)
						info, statErr = os.Stat(path)
						break
					}
				}
			}
			if statErr == nil {
				path, err = filepath.EvalSymlinks(path)
				if err != nil {
					return false
				}
			} else if !os.IsNotExist(statErr) {
				return false
			}
			if anchored && inside(realRoot, path) {
				matched := false
				for _, spelling := range spellings {
					if token == spelling || strings.HasPrefix(token, spelling+"/") {
						matched = true
						break
					}
				}
				if !matched {
					return false
				}
			}
			if systemPath(path) && anchored && !inside(realRoot, path) {
				continue
			}
			if !inside(realRoot, path) {
				if anchored || statErr == nil {
					return false
				}
				continue
			}
			if statErr != nil {
				continue
			}
			rel, err := filepath.Rel(top, path)
			if diskName != "" {
				rel, err = filepath.Rel(top, filepath.Join(realRoot, diskName))
			}
			if err != nil || head == "" {
				return false
			}
			if rel == "." {
				rel = ""
			}
			if _, err := gitBytes(top, "cat-file", "-e", head+":"+filepath.ToSlash(rel)); err != nil {
				// Bare untracked directory names can be ordinary prose.
				if scanned.plain && !anchored && !strings.Contains(token, "/") && info.IsDir() {
					_, ignoredErr := gitBytes(top, "check-ignore", "-q", "--", filepath.ToSlash(rel))
					// Only exit 1 proves the directory is not ignored. Errors fail closed.
					if exitErr, ok := ignoredErr.(*exec.ExitError); ok && exitErr.ExitCode() == 1 {
						continue
					}
				}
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
func codexBackupEnabled() bool {
	value, set := os.LookupEnv("REVIEW_GATE_CODEX_BACKUP")
	return !set || value == "enabled"
}

func codexWithheld(s briefSafety, approved, backup bool) string {
	if backup && !codexBackupEnabled() {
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

// pushedHead is informational; lookup failures must never imply publication.
func pushedHead(root string) string {
	_, err := gitBytes(root, "merge-base", "--is-ancestor", "HEAD", "@{push}")
	if err == nil {
		return "yes"
	}
	if exitErr, ok := err.(*exec.ExitError); ok && exitErr.ExitCode() == 1 {
		return "no"
	}
	return "unknown"
}
