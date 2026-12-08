package excalidraw

import (
	"hash/fnv"
	"strings"
)

// obsidianHeader is the front matter and notice the Obsidian Excalidraw
// plugin writes at the top of every .excalidraw.md file.
const obsidianHeader = "---\n\nexcalidraw-plugin: parsed\ntags: [excalidraw]\n\n---\n" +
	"==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠==\n\n\n"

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

// TextBlock is one line of the Text Elements section.
type TextBlock struct {
	ID   string
	Text string
}

// EmbeddedFile is one line of the Embedded Files section: the file id of a
// picture and the vault link of its image file.
type EmbeddedFile struct {
	ID   string
	Link string
}

// ObsidianMarkdown wraps a scene in the plugin's .excalidraw.md layout:
// front matter, a Text Elements section with one block per text element,
// an Embedded Files section with one wikilink per picture when there are
// any, and the scene JSON inside a hidden Drawing section. scene should be
// indented with tabs as the plugin writes it, and every TextBlock id must be
// 8 characters and match its text element's id in the scene. The plugin
// reads pictures from the Embedded Files section, so the scene's files map
// stays empty.
func ObsidianMarkdown(scene []byte, texts []TextBlock, files []EmbeddedFile) []byte {
	var b strings.Builder
	b.WriteString(obsidianHeader)
	b.WriteString("# Excalidraw Data\n\n## Text Elements\n")
	for _, t := range texts {
		b.WriteString(t.Text + " ^" + t.ID + "\n\n")
	}
	if len(files) > 0 {
		b.WriteString("## Embedded Files\n")
		for _, f := range files {
			b.WriteString(f.ID + ": [[" + f.Link + "]]\n\n")
		}
	}
	b.WriteString("%%\n## Drawing\n```json\n")
	b.Write(scene)
	b.WriteString("\n```\n%%")
	return []byte(b.String())
}
