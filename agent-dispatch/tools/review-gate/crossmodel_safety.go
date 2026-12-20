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
	"unicode"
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
	text     string
	plain    bool
	embedded bool
}

func scanTokens(line string) []scanToken {
	var tokens []scanToken
	tickRun := 0
	for _, field := range strings.Fields(line) {
		plain := tickRun == 0 && !strings.Contains(field, "`") && !strings.Contains(field, "](") && !strings.Contains(field, "[[")
		tokens = append(tokens, scanToken{field, plain, false})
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
		tokens = append(tokens, scanToken{m[1], false, false})
	}
	for _, m := range linkToken.FindAllStringSubmatch(line, -1) {
		tokens = append(tokens, scanToken{m[1], false, false}, scanToken{m[2], false, false})
	}
	var result []scanToken
	for _, token := range tokens {
		if _, value, ok := strings.Cut(token.text, "="); ok {
			result = append(result, scanToken{value, token.plain, false})
		}
		result = append(result, token)
	}
	return result
}
func briefCleared(brief, root, head string) bool {
	return scanBrief(brief, root, head, nil)
}

// pathCandidates extracts anchored paths without treating remote URL paths as local.
var candidateURL = regexp.MustCompile(`(?i)[a-z][a-z0-9+.-]*:(//[^/]*|/)[^\s]*`)

func pathCandidates(field string) []string {
	var result []string
	masked := []byte(field)
	for _, loc := range candidateURL.FindAllStringIndex(field, -1) {
		raw := field[loc[0]:loc[1]]
		colon := strings.IndexByte(raw, ':')
		rest := raw[colon+1:]
		local := strings.EqualFold(raw[:colon], "file")
		if strings.HasPrefix(rest, "//") {
			authority := rest[2:]
			rest = ""
			if slash := strings.IndexByte(authority, '/'); slash >= 0 {
				rest, authority = authority[slash:], authority[:slash]
			}
			local = local || authority == "" || strings.EqualFold(authority, "localhost") || strings.EqualFold(authority, "file")
		} else {
			local = true // A single slash has an empty authority.
		}
		end := loc[1]
		if local && rest != "" {
			result = append(result, rest)
			// Keep the local path visible to find any further embedded candidates.
			end -= len(rest)
		}
		for i := loc[0]; i < end; i++ {
			masked[i] = 'a'
		}
	}
	for i := 0; i < len(masked); i++ {
		if i > 0 {
			c := masked[i-1]
			if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("._~$-/", rune(c)) {
				continue
			}
		}
		rest := string(masked[i:])
		if strings.HasPrefix(rest, "/") || strings.HasPrefix(rest, "~") || strings.HasPrefix(rest, "$HOME") || strings.HasPrefix(rest, "${HOME") {
			candidate := field[i:]
			if strings.HasPrefix(field, "**") && strings.HasSuffix(candidate, "**") {
				candidate = strings.TrimSuffix(candidate, "**")
			}
			result = append(result, candidate)
			for _, prefix := range []string{"~/", "$HOME/", "${HOME}/"} {
				if strings.HasPrefix(rest, prefix) {
					i += len(prefix) - 1
					break
				}
			}
		}
	}
	return result
}

func closingPunctuation(r rune) bool {
	return strings.ContainsRune(".,;:?!)]}>\"'`”,’»", r) || unicode.Is(unicode.Pe, r) || unicode.Is(unicode.Pf, r)
}

// terminalPath preserves a final dot element and ellipses, while allowing
// sentence periods after a closing delimiter, such as /..). or /..”.
func terminalPath(token string) string {
	for {
		terminal := strings.TrimRightFunc(token, func(r rune) bool { return r != '.' && closingPunctuation(r) })
		sentence := strings.TrimRight(terminal, ".")
		runes := []rune(sentence)
		if sentence != terminal && len(runes) > 0 && closingPunctuation(runes[len(runes)-1]) {
			token = sentence
			continue
		}
		return terminal
	}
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
			if len(strings.Fields(value)) == 1 && filepath.IsAbs(value) && strings.TrimRight(value, "/") != "" {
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
		tokens := scanTokens(line)
		for _, scanned := range tokens {
			for _, candidate := range pathCandidates(scanned.text) {
				if candidate != strings.Trim(scanned.text, "`\"'[]()<>") {
					tokens = append(tokens, scanToken{candidate, scanned.plain && !candidateURL.MatchString(scanned.text), true})
				}
			}
		}
		for _, scanned := range tokens {
			raw := scanned.text
			if refusing != nil {
				*refusing = raw
			}
			token := strings.Trim(scanned.text, "`\"'[]()<>")
			terminal := terminalPath(token)
			candidate := filepath.IsAbs(token) || strings.HasPrefix(token, "~/") || strings.HasPrefix(token, "$HOME/") || strings.HasPrefix(token, "${HOME}/")
			if candidate && (strings.Contains(terminal, "/./") || strings.Contains(terminal, "/../") || strings.HasSuffix(terminal, "/.") || strings.HasSuffix(terminal, "/..")) {
				return false
			}
			token = strings.TrimRightFunc(token, closingPunctuation)
			token = lineSuffix.ReplaceAllString(token, "")
			if refusing != nil {
				*refusing = token
			}
			for _, element := range strings.Split(token, "/") {
				if strings.EqualFold(element, ".git") {
					return false
				}
			}
			if strings.EqualFold(token, "file:///") {
				return false
			}
			if token == "" || (scanned.plain && strings.Trim(token, "/") == "") || strings.Contains(token, "://") {
				continue
			}
			home, err := os.UserHomeDir()
			home = strings.TrimRight(home, "/")
			physicalHome, _ := filepath.EvalSymlinks(home)
			originalToken := token
			tildeProse := len(token) > 1 && token[0] == '~' && token[1] >= '0' && token[1] <= '9'
			anchored := filepath.IsAbs(token) || (strings.HasPrefix(token, "~") && !tildeProse) || strings.HasPrefix(token, "$HOME") || strings.HasPrefix(token, "${HOME")
			if anchored {
				if strings.Contains(token, "//") && !(scanned.plain && strings.Trim(token, "/") == "") {
					return false
				}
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
			if scanned.embedded {
				ancestor := path
				for {
					_, ancestorErr := os.Lstat(ancestor)
					if ancestorErr == nil {
						break
					}
					if !os.IsNotExist(ancestorErr) || filepath.Dir(ancestor) == ancestor {
						return false
					}
					ancestor = filepath.Dir(ancestor)
				}
				resolved, resolveErr := filepath.EvalSymlinks(ancestor)
				if resolveErr != nil {
					return false
				}
				if !inside(realRoot, resolved) {
					if resolved == string(filepath.Separator) || systemPath(resolved) {
						continue
					}
					return false
				}
				// Preserve the missing suffix while checking the ancestor's identity.
				suffix, relErr := filepath.Rel(ancestor, path)
				if relErr != nil {
					return false
				}
				path = filepath.Join(resolved, suffix)
			}
			info, statErr := os.Stat(path)
			diskName := ""
			if scanned.plain && !anchored && !strings.Contains(token, "/") {
				entries, readErr := os.ReadDir(filepath.Dir(path))
				if readErr != nil {
					return false
				}
				for _, entry := range entries {
					if entry.Name() == token || (diskName == "" && strings.EqualFold(entry.Name(), token)) {
						diskName = entry.Name()
						path = filepath.Join(realRoot, diskName)
						info, statErr = os.Stat(path)
						if entry.Name() == token {
							break
						}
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
				expandedPhysical := token
				for _, prefix := range []string{"~/", "$HOME/", "${HOME}/"} {
					if strings.HasPrefix(originalToken, prefix) && physicalHome != "" {
						expandedPhysical = physicalHome + "/" + strings.TrimPrefix(originalToken, prefix)
					}
				}
				for _, spelling := range spellings {
					if spelling != "" && (token == spelling || strings.HasPrefix(token, spelling+"/") || expandedPhysical == spelling || strings.HasPrefix(expandedPhysical, spelling+"/")) {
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
