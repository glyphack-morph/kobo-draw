package excalidraw

import (
	"bytes"
	"encoding/json"
	"errors"
	"hash/fnv"
	"regexp"
	"slices"
	"strings"
	"unicode"
)

// obsidianWarning is the notice the Obsidian Excalidraw plugin writes under
// the front matter of every .excalidraw.md file.
const obsidianWarning = "==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠=="

// pluginKey is the property that makes Obsidian open the file in the
// Excalidraw plugin. Its value is parsed or raw.
const pluginKey = "excalidraw-plugin"

// IDKey is the property holding the id of the note a file was written for.
const IDKey = "kobodraw-id"

const blockIDChars = "abcdefghijklmnopqrstuvwxyz0123456789"

// BlockID returns an id of exactly 8 characters, which the plugin needs to
// link a text element to its line in the Text Elements section. Ids that
// already have 8 characters are kept; others are hashed with the note id.
func BlockID(noteID, elID string) string {
	if len(elID) == 8 {
		return elID
	}
	h := fnv.New64a()
	h.Write([]byte(noteID + "\x00" + elID))
	v := h.Sum64()
	b := make([]byte, 8)
	for i := range b {
		b[i] = blockIDChars[v%uint64(len(blockIDChars))]
		v /= uint64(len(blockIDChars))
	}
	return string(b)
}

// MarkLegacyTextWrap gives each element with a non-empty boundElements
// list customData.legacyTextWrap, as the plugin does when it loads a
// drawing whose source names no plugin version, such as kobo-draw
// (src/shared/ExcalidrawData.ts:540-543 and 702-718). A file written with
// it leaves the plugin nothing to add there. An element whose customData
// is no object is left as it is.
func MarkLegacyTextWrap(els []Element) {
	for i := range els {
		bound, ok := decodeRaw(els[i].BoundElements)
		if list, isList := bound.([]any); !ok || !isList || len(list) == 0 {
			continue
		}
		v, ok := decodeRaw(els[i].CustomData)
		custom, isObj := v.(map[string]any)
		if v == nil {
			custom, isObj = map[string]any{}, true
		}
		if !ok || !isObj || custom["legacyTextWrap"] == true {
			continue
		}
		custom["legacyTextWrap"] = true
		if b, err := json.Marshal(custom); err == nil {
			els[i].CustomData = b
		}
	}
}

// TextBlock is one line of the Text Elements section.
type TextBlock struct {
	ID   string
	Text string
}

// EmbeddedFile is one line of the Embedded Files section: the file id of a
// picture and the vault link of its image file, or Raw, the line's value
// as it stood in the file the hub read, which is written back as it is.
type EmbeddedFile struct {
	ID   string
	Link string
	Raw  string
}

// value is what the line holds after the file id.
func (f EmbeddedFile) value() string {
	if f.Raw != "" {
		return f.Raw
	}
	return "[[" + f.Link + "]]"
}

// Property is a front matter property the hub owns. A list is written as a
// block list, the way Obsidian writes lists. One without values is taken out
// of a file that has it.
type Property struct {
	Key    string
	Values []string
	List   bool
}

// lines returns the property as front matter lines.
func (p Property) lines() []string {
	if len(p.Values) == 0 {
		return nil
	}
	if !p.List {
		return []string{p.Key + ": " + yamlScalar(p.Values[0])}
	}
	out := []string{p.Key + ":"}
	for _, v := range p.Values {
		out = append(out, "  - "+yamlScalar(v))
	}
	return out
}

var (
	plainScalar = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_ .:/+-]*$`)
	numberLike  = regexp.MustCompile(`^([-+]?[0-9][0-9_]*(\.[0-9_]*)?([eE][-+]?[0-9]+)?|0[xXoObB][0-9a-fA-F_]+)$`)
)

// yamlScalar writes v plain when YAML reads that back as the same string,
// and as a double quoted string otherwise. A JSON string is a valid YAML
// double quoted string.
func yamlScalar(v string) string {
	switch strings.ToLower(v) {
	case "true", "false", "yes", "no", "on", "off", "y", "n", "null", "~":
		return quoted(v)
	}
	if plainScalar.MatchString(v) && !numberLike.MatchString(v) && strings.IndexFunc(v, unicode.IsLetter) >= 0 &&
		!strings.Contains(v, ": ") && !strings.HasSuffix(v, " ") && !strings.HasSuffix(v, ":") {
		return v
	}
	return quoted(v)
}

func quoted(v string) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	enc.Encode(v)
	return strings.TrimSuffix(b.String(), "\n")
}

// WikiLink returns [[target]] for a note title, without the characters
// Obsidian does not allow in note names or that end a link, and with runs
// of spaces made one. It returns "" when nothing is left.
func WikiLink(title string) string {
	var b strings.Builder
	for _, r := range title {
		switch {
		case strings.ContainsRune(`*"\/<>:|?#^[]`, r):
			b.WriteRune(' ')
		case unicode.IsSpace(r), unicode.IsControl(r):
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
	}
	target := strings.Join(strings.Fields(b.String()), " ")
	if target == "" {
		return ""
	}
	return "[[" + target + "]]"
}

// ObsidianPage is what the hub writes into a .excalidraw.md file.
type ObsidianPage struct {
	// Props are the properties the hub owns, in the order a new file lists
	// them.
	Props []Property
	// Links are the first lines of the back of the note of a new file,
	// like [[2026-12-08]]. A file that exists keeps its own back of the
	// note.
	Links []string
	// Scene is the drawing JSON, indented with tabs as the plugin writes
	// it. Every TextBlock id must be 8 characters and match its text
	// element's id in the scene. The plugin reads pictures from the
	// Embedded Files section, so the scene's files map stays empty.
	Scene []byte
	Texts []TextBlock
	Files []EmbeddedFile
}

// ObsidianMarkdown returns the page in the plugin's .excalidraw.md layout:
// front matter, the plugin's notice and the back of the note, then the
// Excalidraw Data: a Text Elements section with one block per text element,
// an Embedded Files section with one wikilink per picture when there are
// any, and the scene JSON inside a hidden Drawing section.
//
// With prev nil it writes a new file. Otherwise it keeps everything of prev
// the hub does not own: properties other than the page's, the notice, the
// back of the note, whether the Excalidraw Data is hidden in a comment and
// anything after the Drawing section. Only the page's properties and the
// Excalidraw Data are replaced.
func ObsidianMarkdown(p ObsidianPage, prev *ObsidianFile) []byte {
	var front []string
	var body, tail string
	commented := false
	if prev == nil {
		front = []string{pluginKey + ": parsed", "tags:", "  - excalidraw"}
		for _, prop := range p.Props {
			front = append(front, prop.lines()...)
		}
		body = newBody(p.Links)
	} else {
		front = mergeFront(prev.front, p.Props)
		body, commented, tail = prev.body, prev.commented, prev.tail
	}
	var b strings.Builder
	b.WriteString("---\n")
	for _, l := range front {
		b.WriteString(l + "\n")
	}
	b.WriteString("---\n")
	b.WriteString(body)
	if commented {
		b.WriteString("%%\n")
	}
	b.WriteString("# Excalidraw Data\n\n## Text Elements\n")
	for _, t := range p.Texts {
		b.WriteString(reHeadings.ReplaceAllString(t.Text, "$0 ") + " ^" + t.ID + "\n\n")
	}
	if len(p.Files) > 0 {
		b.WriteString("## Embedded Files\n")
		for _, f := range p.Files {
			b.WriteString(f.ID + ": " + f.value() + "\n\n")
		}
	}
	if !commented {
		b.WriteString("%%\n")
	}
	b.WriteString("## Drawing\n```json\n")
	b.Write(p.Scene)
	b.WriteString("\n```\n%%")
	if tail != "" {
		if !strings.HasPrefix(tail, "\n") {
			b.WriteString("\n")
		}
		b.WriteString(tail)
	}
	return []byte(b.String())
}

// newBody is the back of the note of a new file: the plugin's notice,
// then the links, one per line.
func newBody(links []string) string {
	body := obsidianWarning + "\n\n"
	if len(links) > 0 {
		body += strings.Join(links, "\n") + "\n"
	}
	return body + "\n"
}

// HubText reports whether the file holds no text but what the hub and the
// plugin write: in the front matter only the properties owned, the
// plugin's own (excalidraw-plugin and any other starting with excalidraw-)
// and tags holding excalidraw alone; as the back of the note what a new
// file gets with links; nothing after the Drawing section. A file with
// anything else holds text of the owner's.
func (f *ObsidianFile) HubText(owned, links []string) bool {
	if f.body != newBody(links) || f.tail != "" {
		return false
	}
	for i := 0; i < len(f.front); {
		j := i + 1
		key, value, isKey := topKey(f.front[i])
		if !isKey {
			if strings.TrimSpace(f.front[i]) != "" {
				return false
			}
			i = j
			continue
		}
		for j < len(f.front) && continuation(f.front[j]) {
			j++
		}
		switch {
		case key == "tags":
			if value != "" || j != i+2 || strings.TrimSpace(f.front[i+1]) != "- excalidraw" {
				return false
			}
		case !strings.HasPrefix(key, "excalidraw-") && !slices.Contains(owned, key):
			return false
		}
		i = j
	}
	return true
}

// mergeFront replaces the owned properties in the front matter lines old,
// each where it first stood, and keeps every other line as it is. Owned
// properties old lacks are added after its last line that is not blank, and
// excalidraw-plugin: parsed at the top when it is missing.
func mergeFront(old []string, owned []Property) []string {
	byKey := make(map[string]Property, len(owned))
	for _, p := range owned {
		byKey[p.Key] = p
	}
	written := map[string]bool{}
	hasPlugin := false
	var out []string
	for i := 0; i < len(old); {
		j := i + 1
		key, _, isKey := topKey(old[i])
		if isKey {
			for j < len(old) && continuation(old[j]) {
				j++
			}
		}
		hasPlugin = hasPlugin || (isKey && key == pluginKey)
		p, own := byKey[key]
		switch {
		case !isKey || !own:
			out = append(out, old[i:j]...)
		case !written[key]:
			out = append(out, p.lines()...)
			written[key] = true
		}
		i = j
	}
	var add []string
	for _, p := range owned {
		if !written[p.Key] {
			add = append(add, p.lines()...)
		}
	}
	end := len(out)
	for end > 0 && strings.TrimSpace(out[end-1]) == "" {
		end--
	}
	merged := make([]string, 0, len(out)+len(add)+1)
	if !hasPlugin {
		merged = append(merged, pluginKey+": parsed")
	}
	merged = append(merged, out[:end]...)
	merged = append(merged, add...)
	return append(merged, out[end:]...)
}

// topKey reads a front matter line that starts a top level property: not
// indented, not a comment or list item, with a colon followed by a space or
// the end of the line. It returns the key, unquoted, and the raw value.
func topKey(line string) (key, value string, ok bool) {
	if line == "" || strings.ContainsRune(" \t#-", rune(line[0])) {
		return "", "", false
	}
	for i := 0; i < len(line); i++ {
		if line[i] == ':' && (i+1 == len(line) || line[i+1] == ' ' || line[i+1] == '\t') {
			return unquote(strings.TrimSpace(line[:i])), strings.TrimSpace(line[i+1:]), true
		}
	}
	return "", "", false
}

// continuation reports whether a front matter line belongs to the property
// above it: indented, or a list item, which YAML allows without indent.
func continuation(line string) bool {
	return strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t") || line == "-" || strings.HasPrefix(line, "- ")
}

// unquote reads a YAML scalar written on one line: double quoted, single
// quoted, or plain with an optional comment after " #".
func unquote(v string) string {
	switch {
	case len(v) >= 2 && v[0] == '"':
		var s string
		if end := strings.LastIndexByte(v, '"'); end > 0 && json.Unmarshal([]byte(v[:end+1]), &s) == nil {
			return s
		}
		return strings.Trim(v, `"`)
	case len(v) >= 2 && v[0] == '\'':
		if end := strings.LastIndexByte(v, '\''); end > 0 {
			return strings.ReplaceAll(v[1:end], "''", "'")
		}
		return v
	}
	if i := strings.Index(v, " #"); i >= 0 {
		v = v[:i]
	}
	return strings.TrimSpace(v)
}

// ObsidianFile is an existing .excalidraw.md file split into the parts the
// hub keeps and the parts it replaces.
type ObsidianFile struct {
	// front holds the front matter lines between the two --- lines.
	front []string
	// body is everything between the front matter and the Excalidraw
	// Data: the plugin's notice and the back of the note. It ends with a
	// newline.
	body string
	// commented says the Excalidraw Data starts with %%, which hides all
	// of it in Obsidian's reading view.
	commented bool
	// tail is what follows the Drawing section.
	tail string
	// scene is the JSON of an uncompressed Drawing section, packed the
	// LZ-String data of a compressed-json one.
	scene, packed string
	// embedded holds the value of each line of the Embedded Files
	// section by file id.
	embedded map[string]string
}

// Errors of ParseObsidian.
var (
	ErrNoFrontMatter = errors.New("no front matter")
	ErrNoData        = errors.New("no # Excalidraw Data heading")
	ErrNoDrawing     = errors.New("no Drawing section after # Excalidraw Data")
	ErrLineEnds      = errors.New("the file has carriage returns (Windows line ends)")
)

// The patterns the plugin uses to find where the back of the note ends
// (getExcalidrawMarkdownHeader in excalidrawMarkdownParsing.ts), in the
// order it tries them, and where the Drawing section is (DRAWING_REG and
// DRAWING_COMPRESSED_REG). The plugin's "text%%" fallback is left out: a
// heading after %% and a line end always starts a line, so reData finds it
// first. So are its fallbacks for files without # Excalidraw Data, which
// the hub never wrote.
var (
	reDataCard       = regexp.MustCompile(`(?m)^(#\n+)%%\n+# Excalidraw Data(?:\n|$)`)
	reDataCardInline = regexp.MustCompile(`#\n+%%\n+# Excalidraw Data(?:\n|$)`)
	reData           = regexp.MustCompile(`(?m)^(%%\n+)?# Excalidraw Data(?:\n|$)`)
	reDataInline     = regexp.MustCompile(`(?m)(.*)# Excalidraw Data(?:\n|$)`)
	// Where a drawing starts; cutDrawing finds where it ends.
	reDrawing       = regexp.MustCompile("\n##? Drawing\n[^`]*```json\n")
	reDrawingPacked = regexp.MustCompile("\n##? Drawing\n[^`]*```compressed-json\n")
	// reEmbedded is a line of the Embedded Files section; the plugin
	// reads the section up to the Drawing (EMBEDDED_VAULT_FILE_REG).
	reEmbeddedHead = regexp.MustCompile(`(?m)^(?:## Embedded Files|# Embedded files)\n`)
	reEmbedded     = regexp.MustCompile(`(?m)^([A-Za-z0-9_-]+):[ \t]*(\S.*)$`)
	reWikiLink     = regexp.MustCompile(`^!?\[\[([^\]]*)\]\]`)
	// reHeadings is a line of a text that reads as one of the headings
	// above. The hub writes it with a space after it, which no pattern
	// takes for the heading: a drawing of nothing in a text would else be
	// read as the file's, and the note's ink deleted.
	reHeadings = regexp.MustCompile(`(?m)^(?:.*# Excalidraw Data|##? Drawing|## Embedded Files|# Embedded files)$`)
)

// ParseObsidian splits a .excalidraw.md file. It finds the end of the back
// of the note the way the plugin does, so a file the plugin wrote, with a
// json or compressed-json Drawing, parses the same. It fails when there is
// no front matter, no # Excalidraw Data heading or no Drawing section after
// it, and when lines end in carriage returns, since the plugin would not
// read such a file the same way.
func ParseObsidian(b []byte) (*ObsidianFile, error) {
	s := string(b)
	if strings.Contains(s, "\r") {
		return nil, ErrLineEnds
	}
	front, rest, ok := splitFront(s)
	if !ok {
		return nil, ErrNoFrontMatter
	}
	f := &ObsidianFile{front: front}
	start := -1
	head := headings(rest)
	if m := reDataCard.FindStringSubmatchIndex(head); m != nil {
		start = m[3]
		f.body = rest[:start]
	} else if m := reDataCardInline.FindStringIndex(head); m != nil {
		start = m[0] + strings.Index(rest[m[0]:], "%%")
		f.body = rest[:m[0]] + "\n#\n"
	} else if m := reData.FindStringIndex(head); m != nil {
		start = m[0]
		f.body = rest[:start]
	} else if m := reDataInline.FindStringSubmatchIndex(head); m != nil && m[3] > m[2] {
		start = m[3]
		f.body = rest[:start]
	}
	if start < 0 {
		return nil, ErrNoData
	}
	if f.body != "" && !strings.HasSuffix(f.body, "\n") {
		f.body += "\n"
	}
	data := rest[start:]
	f.commented = strings.HasPrefix(data, "%%")
	begin, scene, tail, ok := cutDrawing(data, reDrawing)
	f.scene = scene
	if b, packed, t, is := cutDrawing(data, reDrawingPacked); is && (!ok || len(t) > len(tail)) {
		begin, f.scene, f.packed, tail, ok = b, "", packed, t, true
	}
	if !ok {
		return nil, ErrNoDrawing
	}
	f.embedded = embeddedLines(data[:begin])
	if t := strings.TrimPrefix(tail, "\n"); strings.HasPrefix(t, "%%") && (len(t) == 2 || t[2] == '\n') {
		tail = t[2:]
	}
	f.tail = tail
	return f, nil
}

// headings returns the start of s that holds every "# Excalidraw Data" in it
// and what follows the last one on its line. The patterns that look for the
// heading would else go through the whole drawing, megabytes, at every read.
func headings(s string) string {
	const heading = "# Excalidraw Data"
	end := 0
	for {
		i := strings.Index(s[end:], heading)
		if i < 0 {
			return s[:min(len(s), end+1)]
		}
		end += i + len(heading)
	}
}

// cutDrawing finds the drawing that starts as the pattern open says and ends
// at the first ``` that ends its line: where it begins, the text in the fence
// and what follows that line.
func cutDrawing(s string, open *regexp.Regexp) (begin int, in, after string, ok bool) {
	m := open.FindStringIndex(s)
	if m == nil {
		return 0, "", "", false
	}
	for from := m[1]; ; {
		i := strings.Index(s[from:], "```")
		if i < 0 {
			return 0, "", "", false
		}
		end := from + i + 3
		if end == len(s) || s[end] == '\n' {
			return m[0], s[m[1] : end-3], s[min(len(s), end+1):], true
		}
		from += i + 1
	}
}

// embeddedLines reads the Embedded Files section in the Excalidraw Data
// before the Drawing section: one value per file id.
func embeddedLines(data string) map[string]string {
	head := reEmbeddedHead.FindStringIndex(data)
	if head == nil {
		return nil
	}
	section := data[head[1]:]
	if next := strings.Index(section, "\n#"); next >= 0 {
		section = section[:next]
	}
	out := map[string]string{}
	for _, m := range reEmbedded.FindAllStringSubmatch(section, -1) {
		out[m[1]] = strings.TrimSpace(m[2])
	}
	return out
}

// Scene returns the JSON of the Drawing section, decompressed when the
// plugin wrote it as compressed-json.
func (f *ObsidianFile) Scene() ([]byte, error) {
	if f.packed == "" {
		return []byte(f.scene), nil
	}
	s, err := DecompressFromBase64(f.packed)
	return []byte(s), err
}

// Embedded returns the value of the Embedded Files line of a picture. A
// nil file has none.
func (f *ObsidianFile) Embedded(fileID string) (string, bool) {
	if f == nil {
		return "", false
	}
	v, ok := f.embedded[fileID]
	return v, ok
}

// EmbeddedPath returns the path of the vault file an Embedded Files value
// links, [[path]] or [[path|alias]], without a #heading or ^block part,
// the way the plugin reads it (getLinkParts). Other values, such as a URL
// or a $$LaTeX$$ formula, give false.
func EmbeddedPath(value string) (string, bool) {
	m := reWikiLink.FindStringSubmatch(value)
	if m == nil {
		return "", false
	}
	path, _, _ := strings.Cut(m[1], "|")
	path, _, _ = strings.Cut(path, "#")
	path = strings.TrimSpace(path)
	return path, path != ""
}

// splitFront returns the lines between a leading --- line and the next ---
// line, and the text after that line.
func splitFront(s string) ([]string, string, bool) {
	if !strings.HasPrefix(s, "---\n") {
		return nil, "", false
	}
	for off := 4; off <= len(s); {
		nl := strings.IndexByte(s[off:], '\n')
		line, next := s[off:], len(s)
		if nl >= 0 {
			line, next = s[off:off+nl], off+nl+1
		}
		if line == "---" {
			var front []string
			if off > 4 {
				front = strings.Split(s[4:off-1], "\n")
			}
			return front, s[next:], true
		}
		if nl < 0 {
			break
		}
		off = next
	}
	return nil, "", false
}

// Property returns the value of a top level property written on one line.
func (f *ObsidianFile) Property(key string) (string, bool) {
	for _, l := range f.front {
		if k, v, ok := topKey(l); ok && k == key {
			return unquote(v), true
		}
	}
	return "", false
}

// NoteID returns the id of the note the file was written for: its
// kobodraw-id property, or for a file the hub wrote before it had that
// property, the kobodraw.id of its uncompressed Drawing scene.
func (f *ObsidianFile) NoteID() string {
	if id, ok := f.Property(IDKey); ok {
		return id
	}
	var scene struct {
		Kobodraw struct {
			ID string `json:"id"`
		} `json:"kobodraw"`
	}
	if f.scene == "" || json.Unmarshal([]byte(f.scene), &scene) != nil {
		return ""
	}
	return scene.Kobodraw.ID
}
