package hub

import (
	"cmp"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/store"
)

const maxNameRunes = 100

// SafeName turns a note name into a file name base that works on macOS,
// Windows and cloud drives. Empty results become "Untitled".
func SafeName(name string) string {
	var b strings.Builder
	for _, r := range name {
		switch {
		case unicode.IsSpace(r):
			b.WriteRune(' ')
		case strings.ContainsRune(`/\:*?"<>|`, r), unicode.IsControl(r):
			b.WriteRune('-')
		default:
			b.WriteRune(r)
		}
	}
	s := strings.Trim(b.String(), " .")
	if utf8.RuneCountInString(s) > maxNameRunes {
		s = strings.TrimRight(string([]rune(s)[:maxNameRunes]), " .")
	}
	if s == "" {
		return "Untitled"
	}
	return s
}

// namer gives each note a unique export file name base. The first note to
// claim a name gets it plain; later notes with the same name get their id
// appended. Names are compared without case because macOS file systems
// usually ignore case.
type namer struct {
	byID  map[string]string
	owner map[string]string
}

func newNamer() *namer {
	return &namer{byID: map[string]string{}, owner: map[string]string{}}
}

// Assign returns the file name base for the note and the base it had before,
// which is empty when the note had none or the base did not change.
func (nm *namer) Assign(id, name string) (base, previous string) {
	safe := SafeName(name)
	old, had := nm.byID[id]
	if had && (old == safe || old == withID(safe, id)) {
		return old, ""
	}
	if had {
		delete(nm.owner, strings.ToLower(old))
	}
	base = safe
	if owner, taken := nm.owner[strings.ToLower(safe)]; taken && owner != id {
		base = withID(safe, id)
	}
	nm.byID[id] = base
	nm.owner[strings.ToLower(base)] = id
	return base, old
}

func withID(base, id string) string {
	return fmt.Sprintf("%s (%s)", base, id)
}

// exporter writes notes into the export folder as .excalidraw files holding
// the stored document, or as .excalidraw.md files in the Obsidian Excalidraw
// plugin format.
//
// Pictures go into the .excalidraw file as data URLs. For Obsidian they are
// written as image files into the picturesDir subfolder, named by their
// file id, and linked from the Embedded Files section; Obsidian finds a
// wikilink by its unique file name wherever the folder sits in the vault.
type exporter struct {
	dir      string
	obsidian bool
	files    *fileStore
	mu       sync.Mutex
	names    *namer
}

// picturesDir is the subfolder of the export folder that holds the image
// files of Obsidian exports.
const picturesDir = "kobodraw-files"

func newExporter(dir string, obsidian bool, files *fileStore) (*exporter, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("create export dir: %w", err)
	}
	return &exporter{dir: dir, obsidian: obsidian, files: files, names: newNamer()}, nil
}

// Reserve assigns file names to existing notes, oldest first, so names stay
// stable across restarts.
func (e *exporter) Reserve(notes []*note.Note) {
	slices.SortFunc(notes, func(a, b *note.Note) int {
		if c := cmp.Compare(a.Kobodraw.Created, b.Kobodraw.Created); c != 0 {
			return c
		}
		return cmp.Compare(a.ID(), b.ID())
	})
	e.mu.Lock()
	defer e.mu.Unlock()
	for _, n := range notes {
		e.names.Assign(n.ID(), n.Name())
	}
}

func (e *exporter) ext() string {
	if e.obsidian {
		return ".excalidraw.md"
	}
	return ".excalidraw"
}

// render returns the content of the export file: the note's own file
// bytes, or the Obsidian wrapper around the note. A note with pictures gets
// them as data URLs, or as image files next to the Obsidian file.
func (e *exporter) render(n *note.Note, encoded []byte) ([]byte, error) {
	if e.obsidian {
		return n.Obsidian(e.embedded(n))
	}
	if len(n.FileIDs()) == 0 {
		return encoded, nil
	}
	return n.EncodeWithFiles(e.files.documentFiles(n))
}

// embedded writes the image file of every stored picture the note shows
// into the pictures folder and returns the Embedded Files lines.
func (e *exporter) embedded(n *note.Note) []excalidraw.EmbeddedFile {
	var out []excalidraw.EmbeddedFile
	for _, id := range n.FileIDs() {
		name, err := e.files.copyTo(n.ID(), id, filepath.Join(e.dir, picturesDir))
		if err != nil {
			if !errors.Is(err, fs.ErrNotExist) {
				log.Printf("export picture %s of %s: %v", id, n.ID(), err)
			}
			continue
		}
		out = append(out, excalidraw.EmbeddedFile{ID: id, Link: name})
	}
	return out
}

// Export writes the note file and removes the file written under the note's
// previous name, if the name changed. encoded holds the note as the bytes
// of its stored file. It returns the written path.
func (e *exporter) Export(n *note.Note, encoded []byte) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	base, previous := e.names.Assign(n.ID(), n.Name())
	data, err := e.render(n, encoded)
	if err != nil {
		return "", err
	}
	path := filepath.Join(e.dir, base+e.ext())
	if err := store.WriteFileAtomic(path, data); err != nil {
		return "", err
	}
	if previous == "" {
		return path, nil
	}
	err = os.Remove(filepath.Join(e.dir, previous+e.ext()))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return path, fmt.Errorf("remove old export: %w", err)
	}
	return path, nil
}
