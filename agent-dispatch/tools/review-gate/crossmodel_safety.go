package main

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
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

// existingAncestor resolves the longest prefix that exists, including symlink aliases.
func existingAncestor(path string) (string, error) {
	for {
		if _, err := os.Lstat(path); err == nil {
			return filepath.EvalSymlinks(path)
		} else if !os.IsNotExist(err) || filepath.Dir(path) == path {
			return "", err
		}
		path = filepath.Dir(path)
	}
}

func insideIdentity(root os.FileInfo, path string) bool {
	for {
		info, err := os.Stat(path)
		if err != nil {
			return false
		}
		if os.SameFile(root, info) {
			return true
		}
		parent := filepath.Dir(path)
		if parent == path {
			return false
		}
		path = parent
	}
}

func trimBriefDelimiters(token string) string {
	token = strings.Trim(token, "`\"'[]()<>")
	// Sentence punctuation may follow emphasis; remove it before the marker.
	token = strings.TrimRightFunc(token, closingPunctuation)
	for _, marker := range []string{"**", "__"} {
		if strings.HasSuffix(token, marker) {
			token = strings.TrimSuffix(token, marker)
		}
		if strings.HasPrefix(token, marker) {
			token = strings.TrimPrefix(token, marker)
		}
	}
	return strings.TrimRightFunc(token, closingPunctuation)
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
var candidateURL = regexp.MustCompile("(?i)[a-z][a-z0-9+.-]*:(//[^/\\s,;()\\[\\]<>\"'`]*|/)[^\\s,;()\\[\\]<>\"'`]*")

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
	// A sentence period can follow a line number or an emphasis marker.
	sentence := strings.TrimRightFunc(token, closingPunctuation)
	if lineSuffix.MatchString(sentence) || strings.HasSuffix(sentence, "**") || strings.HasSuffix(sentence, "__") {
		token = sentence
	}
	for _, marker := range []string{"**", "__"} {
		token = strings.TrimPrefix(strings.TrimSuffix(token, marker), marker)
	}
	for {
		terminal := strings.TrimRightFunc(token, func(r rune) bool { return r != '.' && closingPunctuation(r) })
		sentence := strings.TrimRight(terminal, ".")
		runes := []rune(sentence)
		if sentence != terminal && len(runes) > 0 && closingPunctuation(runes[len(runes)-1]) {
			token = sentence
			continue
		}
		return lineSuffix.ReplaceAllString(terminal, "")
	}
}

// pickDiskName prefers an exact spelling over any case-folded match.
func pickDiskName(names []string, token string) string {
	match := ""
	for _, name := range names {
		if name == token {
			return name
		}
		if match == "" && strings.EqualFold(name, token) {
			match = name
		}
	}
	return match
}

// Decode the porcelain spelling, preserving rename pairs as a single entry.
func decodedDirtyEntry(value string) ([]string, bool) {
	parts := []string{}
	for len(value) > 0 {
		part := value
		rest := ""
		if value[0] == '"' {
			end := 1
			for end < len(value) {
				if value[end] == '\\' {
					end += 2
					continue
				}
				if value[end] == '"' {
					break
				}
				end++
			}
			if end >= len(value) {
				return nil, false
			}
			part, rest = value[:end+1], value[end+1:]
			// Git C quoting accepts octal bytes and these single-letter escapes only.
			for i := 1; i < len(part)-1; i++ {
				if part[i] != '\\' {
					continue
				}
				i++
				if i >= len(part)-1 {
					return nil, false
				}
				if strings.ContainsRune("abtnvfr\"\\", rune(part[i])) {
					continue
				}
				if i+2 >= len(part)-1 {
					return nil, false
				}
				for j := 0; j < 3; j++ {
					if part[i+j] < '0' || part[i+j] > '7' {
						return nil, false
					}
				}
				i += 2
			}
			decoded, err := strconv.Unquote(part)
			if err != nil {
				return nil, false
			}
			part = decoded
			if rest != "" {
				if !strings.HasPrefix(rest, " -> ") {
					return nil, false
				}
				rest = rest[4:]
				if rest == "" {
					return nil, false
				}
			}
		} else if i := strings.Index(value, " -> "); i >= 0 {
			part, rest = value[:i], value[i+4:]
			if rest == "" {
				return nil, false
			}
		}
		if part == "" {
			return nil, false
		}
		parts = append(parts, part)
		value = rest
	}
	return parts, len(parts) > 0 && len(parts) <= 2
}

// Both assemblers use porcelain v1; one expands untracked directories.
func treeDirtyEntries(root string) (map[string]bool, bool) {
	paths := map[string]bool{}
	for _, args := range [][]string{{"status", "--porcelain"}, {"status", "--porcelain", "--untracked-files=all", "--", ":/"}} {
		ctx, cancel := context.WithTimeout(context.Background(), preflightGitTimeout)
		cmd := exec.CommandContext(ctx, "git", append([]string{"-C", root, "-c", "core.fsmonitor=false"}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_OPTIONAL_LOCKS=0")
		cmd.WaitDelay = time.Second
		output, err := cmd.Output()
		cancel()
		if err != nil {
			return nil, false
		}
		for _, line := range strings.Split(strings.TrimSuffix(string(output), "\n"), "\n") {
			if line == "" {
				continue
			}
			if len(line) < 4 {
				return nil, false
			}
			path, ok := decodedDirtyEntry(line[3:])
			if !ok {
				return nil, false
			}
			paths[strings.Join(path, "\x00")] = true
		}
	}
	return paths, true
}

func dirtySlotValid(value string, dirty map[string]bool, checkPath func(string) bool, badPlain *bool) bool {
	if value == "none" {
		return true
	}
	entries := backtickToken.FindAllStringSubmatchIndex(value, -1)
	end := 0
	if len(entries) == 0 {
		return false
	}
	for _, entry := range entries {
		if strings.TrimSpace(value[end:entry[0]]) != "" {
			return false
		}
		path, ok := decodedDirtyEntry(value[entry[2]:entry[3]])
		if !ok {
			return false
		}
		for _, part := range path {
			if !plainDirtyPath(part) {
				*badPlain = true
				return false
			}
			if !checkPath(part) {
				return false
			}
		}
		if !dirty[strings.Join(path, "\x00")] {
			return false
		}
		end = entry[1]
	}
	return strings.TrimSpace(value[end:]) == ""
}

// Plain porcelain parts are literal ASCII paths, never shell or prose tokens.
var plainDirtyComponent = regexp.MustCompile(`^[A-Za-z0-9._][A-Za-z0-9._-]*$`)

func plainDirtyPath(part string) bool {
	for _, component := range strings.Split(part, "/") {
		if !plainDirtyComponent.MatchString(component) || component == "." || component == ".." || strings.EqualFold(component, ".git") {
			return false
		}
	}
	return true
}

func literalDirtyPathSafe(top, part string, rootInfo os.FileInfo) bool {
	path := top
	for _, component := range strings.Split(part, "/") {
		path = filepath.Join(path, component)
		info, err := os.Lstat(path)
		if os.IsNotExist(err) {
			return true
		}
		if err != nil {
			return false
		}
		if info.Mode()&os.ModeSymlink != 0 {
			resolved, err := filepath.EvalSymlinks(path)
			if err != nil || !insideIdentity(rootInfo, resolved) {
				return false
			}
		}
	}
	return true
}

// Match individual installed lines so older, shorter clause blocks remain valid.
func installedPreambleLine(line string, installed []string, validateSlot func(string) bool) (bool, bool) {
	for _, template := range installed {
		before, after, slot := strings.Cut(template, "{{DIRTY_PATHS}}")
		if !slot {
			if line == template {
				return true, true
			}
			continue
		}
		if strings.HasPrefix(line, before) && strings.HasSuffix(line, after) && len(line) >= len(before)+len(after) {
			return true, validateSlot(line[len(before) : len(line)-len(after)])
		}
		if strings.HasPrefix(line, before) {
			return false, false
		}
	}
	return false, true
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
	// Both identity and rewrite spellings describe the whole checkout.
	logicalTop := strings.TrimRight(root, "/")
	if rel, e := filepath.Rel(top, realRoot); e == nil && rel != "." {
		logicalTop = strings.TrimSuffix(logicalTop, "/"+filepath.ToSlash(rel))
	}
	rootInfo, err := os.Stat(top)
	if err != nil {
		return false
	}
	home, homeErr := os.UserHomeDir()
	home = strings.TrimRight(home, "/")
	physicalHome, _ := filepath.EvalSymlinks(home)
	entries, readErr := os.ReadDir(realRoot)
	if readErr != nil {
		return false
	}
	names := make([]string, len(entries))
	for i, entry := range entries {
		names[i] = entry.Name()
	}
	spellings := []string{logicalTop, strings.TrimRight(top, "/")}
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
	templatePath := resolveClosingTemplate("")
	closingError := ""
	if template, err := os.ReadFile(templatePath); err == nil {
		addendum, addendumErr := os.ReadFile(filepath.Join(filepath.Dir(templatePath), "review-brief-requirements-addendum.md"))
		if addendumErr != nil {
			closingError = "; cannot read requirements addendum: " + addendumErr.Error()
		}
		trimmed := strings.TrimSuffix(string(b), "\n")
		for _, tail := range []string{string(template), string(template) + string(addendum)} {
			tail = strings.TrimSuffix(tail, "\n")
			if strings.HasSuffix(trimmed, tail) {
				start := len(trimmed) - len(tail)
				if (start == 0 || trimmed[start-1] == '\n') && strings.HasPrefix(tail, "<!-- Review-brief closing") {
					closing = strings.Count(trimmed[:start], "\n")
					break
				}
			}
		}
	}
	if closingError != "" && closing != len(lines) {
		fmt.Fprintln(os.Stderr, "brief scan: closing template"+closingError)
	}
	if closing == len(lines) && strings.Contains(string(b), "<!-- Review-brief closing") {
		fmt.Fprintln(os.Stderr, "brief scan: closing region did not match the installed template; scanned in full"+closingError)
	}
	// Body tokens permit prose punctuation; dirty-slot parts are checked literally.
	checkCandidate := func(scanned scanToken, skipHEAD bool) bool {
		raw := scanned.text
		if refusing != nil {
			*refusing = raw
		}
		token := strings.Trim(scanned.text, "`\"'[]()<>")
		fileToken := trimBriefDelimiters(token)
		if strings.HasPrefix(strings.ToLower(fileToken), "file:/") {
			u, e := url.Parse(fileToken)
			if e != nil || u.Host == "" || strings.EqualFold(u.Host, "localhost") {
				return false
			}
		}
		if scanned.embedded {
			probe := trimBriefDelimiters(token)
			for _, prefix := range []string{"~/", "$HOME/", "${HOME}/"} {
				if strings.HasPrefix(probe, prefix) {
					if home == "" {
						return false
					}
					probe = home + "/" + strings.TrimPrefix(probe, prefix)
					break
				}
			}
			if filepath.IsAbs(probe) {
				ancestor, err := existingAncestor(probe)
				if err != nil {
					return false
				}
				if !insideIdentity(rootInfo, ancestor) {
					strictHomeAncestor := func(h string) bool { return h != "" && ancestor != h && inside(ancestor, h) }
					if ancestor == string(filepath.Separator) || systemPath(filepath.Join(ancestor, "probe")) || strictHomeAncestor(home) || strictHomeAncestor(physicalHome) {
						return true
					}
					return false
				}
			}
		}
		terminal := terminalPath(token)
		candidate := filepath.IsAbs(token) || strings.HasPrefix(token, "~/") || strings.HasPrefix(token, "$HOME/") || strings.HasPrefix(token, "${HOME}/")
		if candidate && (strings.Contains(terminal, "/./") || strings.Contains(terminal, "/../") || strings.HasSuffix(terminal, "/.") || strings.HasSuffix(terminal, "/..")) {
			return false
		}
		token = trimBriefDelimiters(token)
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
			return true
		}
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
				if homeErr != nil {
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
		ancestor, ancestorErr := existingAncestor(path)
		if ancestorErr != nil {
			return false
		}
		pathInside := insideIdentity(rootInfo, ancestor)
		info, statErr := os.Stat(path)
		diskName := ""
		if scanned.plain && !anchored && !strings.Contains(token, "/") {
			diskName = pickDiskName(names, token)
			if diskName != "" {
				path = filepath.Join(realRoot, diskName)
				info, statErr = os.Stat(path)
			}
		}
		if diskName != "" {
			ancestor, ancestorErr = existingAncestor(path)
			if ancestorErr != nil {
				return false
			}
			pathInside = insideIdentity(rootInfo, ancestor)
		}
		if statErr == nil {
			path, err = filepath.EvalSymlinks(path)
			if err != nil {
				return false
			}
		} else if !os.IsNotExist(statErr) {
			return false
		}
		if anchored && pathInside {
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
		if systemPath(path) && anchored && !pathInside {
			return true
		}
		if !pathInside {
			if skipHEAD || anchored || statErr == nil {
				return false
			}
			return true
		}
		if statErr != nil {
			return true
		}
		if skipHEAD {
			return true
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
					return true
				}
			}
			return false
		}
		return true
	}
	preambleStart, preambleEnd := -1, -1
	var dirty map[string]bool
	statusOK, statusRead := false, false
	badPlain := false
	validateSlot := func(value string) bool {
		if value == "none" {
			return true
		}
		if !statusRead {
			dirty, statusOK = treeDirtyEntries(top)
			statusRead = true
			if !statusOK {
				fmt.Fprintln(os.Stderr, "brief scan: git status failed; dirty slot not checked; refused")
			}
		}
		return statusOK && dirtySlotValid(value, dirty, func(part string) bool { return literalDirtyPathSafe(top, part, rootInfo) }, &badPlain)
	}
	dirtyMismatch := false
	var installed []byte
	if templatePath != "" {
		var readErr error
		installed, readErr = os.ReadFile(filepath.Join(filepath.Dir(templatePath), "..", "docs", "dispatch-preamble.md"))
		if readErr != nil {
			installed = nil
		}
	}
	_, block, hasStart := strings.Cut(string(installed), "<!-- PREAMBLE:START -->\n")
	block, _, hasEnd := strings.Cut(block, "<!-- PREAMBLE:END -->")
	installedOK := hasStart && hasEnd

	for i, line := range lines {
		if strings.TrimSpace(line) == "" {
			continue
		}
		if strings.HasPrefix(line, "- **Never touch a file you did not create.**") {
			preambleStart, preambleEnd = i, i
			matched := installedOK
			for preambleEnd < len(lines) && strings.TrimSpace(lines[preambleEnd]) != "" {
				ok, syntax := installedPreambleLine(lines[preambleEnd], strings.Split(strings.TrimSuffix(block, "\n"), "\n"), validateSlot)
				if !syntax {
					dirtyMismatch = true
				}
				matched = matched && ok && syntax
				preambleEnd++
			}
			if !matched {
				if dirtyMismatch && (!statusRead || statusOK) {
					if badPlain {
						fmt.Fprintln(os.Stderr, "brief scan: dirty slot names a path outside the plain-path allowlist; refused")
					} else {
						fmt.Fprintln(os.Stderr, "brief scan: dirty slot did not match the tree's dirty paths; refused")
					}
				} else if !dirtyMismatch {
					fmt.Fprintln(os.Stderr, "brief scan: preamble did not match the installed block; refused")
				}
				preambleStart, preambleEnd = -1, -1
				dirtyMismatch = true
			}
		}
		break
	}

	// Trust only the exact installed body immediately before the first brief header.
	personaStart, personaEnd := -1, -1
	start, inPreamble, sawPreamble := 0, false, false
	for i, line := range lines {
		if strings.HasPrefix(line, "# Review brief - ") {
			name, _, ok := strings.Cut(strings.TrimPrefix(line, "# Review brief - "), " (")
			if ok {
				if dir, _, err := resolvePersonaDir(); err == nil {
					if names, err := validPersonas(dir); err == nil {
						for _, valid := range names {
							if name == valid {
								if body, err := readPersonaBody(dir, name); err == nil {
									prefix := strings.Join(lines[start:i], "\n") + "\n"
									if strings.TrimLeft(prefix, "\n") == body+"\n\n---\n\n" {
										personaStart, personaEnd = start, i
									}
								}
							}
						}
					}
				}
			}
			break
		}
		if !sawPreamble && i == start && strings.HasPrefix(line, "- **Never touch a file you did not create.**") {
			inPreamble, sawPreamble = true, true
		}
		if inPreamble || (i == start && strings.TrimSpace(line) == "") {
			start = i + 1
			if strings.TrimSpace(line) == "" {
				inPreamble = false
			}
		}
	}
	sawRoot := false
	for i, line := range lines {
		if i >= personaStart && i < personaEnd {
			continue
		}
		if i >= closing {
			break
		}
		if i >= preambleStart && i < preambleEnd {
			continue
		}

		if rest, ok := strings.CutPrefix(line, "repo root:"); ok && !sawRoot {
			sawRoot = true
			value := strings.Trim(strings.TrimSpace(rest), "`\"'")
			resolved, resolveErr := filepath.EvalSymlinks(value)
			if len(strings.Fields(value)) == 1 && resolveErr == nil && resolved == top {
				continue
			}
		}
		tokens := scanTokens(line)
		for _, scanned := range tokens {
			for _, candidate := range pathCandidates(scanned.text) {
				// Exempt only a direct interpreter name, with no traversal components.
				interpreterDir, interpreterName := filepath.Split(candidate)
				if strings.HasPrefix(scanned.text, "#!") && candidate == scanned.text[2:] && (interpreterDir == "/usr/bin/" || interpreterDir == "/bin/") && interpreterName != "" && interpreterName != "." && interpreterName != ".." {
					continue
				}
				if candidate != strings.Trim(scanned.text, "`\"'[]()<>") {
					// A file:// citation at field start is an explicit path, not prose.
					embedded := !strings.HasPrefix(strings.ToLower(strings.TrimLeft(scanned.text, "`\"'")), "file:")
					tokens = append(tokens, scanToken{candidate, scanned.plain && !candidateURL.MatchString(scanned.text), embedded})
				}
			}
		}
		for _, scanned := range tokens {
			if !checkCandidate(scanned, false) {
				return false
			}
		}
	}
	return !dirtyMismatch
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
