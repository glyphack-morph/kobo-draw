package hub

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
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
// usually ignore case. The exporter moves a note to another of its names
// (see variants) with Claim when a file that is not the note's holds one.
type namer struct {
	byID  map[string]string
	owner map[string]string
}

func newNamer() *namer {
	return &namer{byID: map[string]string{}, owner: map[string]string{}}
}

// Assign returns the file name base for the note and the base it had before,
// which is empty when the note had none or the base did not change. While
// the note's name stays the same it keeps whichever of its names it has.
func (nm *namer) Assign(id, name string) (base, previous string) {
	safe := SafeName(name)
	old, had := nm.byID[id]
	if had && slices.Contains(variants(safe, id), old) {
		return old, ""
	}
	base = safe
	if nm.takenByOther(id, safe) {
		base = withID(safe, id)
	}
	nm.Claim(id, base)
	return base, old
}

// Claim makes base the note's file name base and frees the one it had.
func (nm *namer) Claim(id, base string) {
	if old, ok := nm.byID[id]; ok && nm.owner[strings.ToLower(old)] == id {
		delete(nm.owner, strings.ToLower(old))
	}
	nm.byID[id] = base
	nm.owner[strings.ToLower(base)] = id
}

// takenByOther reports whether another note holds base.
func (nm *namer) takenByOther(id, base string) bool {
	owner, taken := nm.owner[strings.ToLower(base)]
	return taken && owner != id
}

func withID(base, id string) string {
	return fmt.Sprintf("%s (%s)", base, id)
}

// variants returns the file name bases a note may be written under, in
// order: its name, its name with its id, then that followed by 2 to 9.
func variants(safe, id string) []string {
	out := []string{safe, withID(safe, id)}
	for i := 2; i <= 9; i++ {
		out = append(out, fmt.Sprintf("%s %d", withID(safe, id), i))
	}
	return out
}

// exporter writes notes into the export folder as .excalidraw files holding
// the stored document, or as .excalidraw.md files in the Obsidian Excalidraw
// plugin format.
//
// It never writes over a file that is not the note's: a .excalidraw file
// must hold the note's kobodraw.id, a .excalidraw.md file its kobodraw-id
// property. When another file holds the name, the note goes to the next of
// its names (see variants). An Obsidian file of the note's is read first and
// only the hub's properties and the Excalidraw Data are replaced; see
// note.Obsidian.
//
// Pictures go into the .excalidraw file as data URLs. For Obsidian they are
// written as image files into the picturesDir subfolder, named by their
// file id, and linked from the Embedded Files section; Obsidian finds a
// wikilink by its unique file name wherever the folder sits in the vault.
// Picture files the hub wrote that no note shows any more are deleted.
type exporter struct {
	dir      string
	obsidian bool
	// dailyLink gives a new Obsidian file a link to its daily note.
	dailyLink bool
	files     *fileStore
	mu        sync.Mutex
	names     *namer
	// stamps holds the size and time of each .excalidraw file as the hub
	// wrote it, by path, so a file unchanged since is known to be the
	// note's without reading it.
	stamps map[string]stamp
	// shown holds the file ids of the pictures each note shows.
	shown map[string][]string
	// pictures lists the picture files the hub wrote; Obsidian only.
	pictures *pictureManifest
	// warned holds what was last logged about each file the hub passed
	// over, so it is logged once.
	warned map[string]string
	// unlinked holds the notes whose last Obsidian export left out a
	// picture the hub stores, because its image file could not be
	// written.
	unlinked map[string]bool
}

// picturesDir is the subfolder of the export folder that holds the image
// files of Obsidian exports.
const picturesDir = "kobodraw-files"

func newExporter(dir string, obsidian bool, files *fileStore) (*exporter, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("create export dir: %w", err)
	}
	e := &exporter{dir: dir, obsidian: obsidian, dailyLink: true, files: files, names: newNamer(),
		stamps: map[string]stamp{}, shown: map[string][]string{}, warned: map[string]string{}, unlinked: map[string]bool{}}
	if obsidian {
		e.pictures = loadManifest(filepath.Join(dir, picturesDir))
	}
	return e, nil
}

// Reserve assigns file names to existing notes, oldest first, so names stay
// stable across restarts. For Obsidian it also learns which pictures the
// notes show and deletes the hub's picture files none of them shows.
func (e *exporter) Reserve(notes []*note.Note) {
	oldestFirst(notes)
	e.mu.Lock()
	defer e.mu.Unlock()
	for _, n := range notes {
		e.names.Assign(n.ID(), n.Name())
		e.shown[n.ID()] = n.FileIDs()
	}
	if e.obsidian {
		e.cleanPictures()
	}
}

// oldestFirst sorts notes by creation time, then id: the order in which
// they claim their file names.
func oldestFirst(notes []*note.Note) {
	slices.SortFunc(notes, func(a, b *note.Note) int {
		if c := cmp.Compare(a.Kobodraw.Created, b.Kobodraw.Created); c != 0 {
			return c
		}
		return cmp.Compare(a.ID(), b.ID())
	})
}

// ReplacePlainFiles moves notes from .excalidraw files to the Obsidian
// format, oldest first like Reserve: every note that has a .excalidraw
// file of its own under one of its names (see variants) gets its Obsidian
// file, written by Export as for any change, and then that .excalidraw
// file is removed. The .excalidraw file stays when the Obsidian file
// cannot be written or does not link every picture the hub stores for the
// note, since the .excalidraw file holds them. Notes without such a file
// are left alone: an export the user deleted does not come back until the
// note changes. Obsidian only; call it once after Reserve.
func (e *exporter) ReplacePlainFiles(notes []*note.Note) {
	if !e.obsidian {
		return
	}
	oldestFirst(notes)
	for _, n := range notes {
		plain := e.plainFiles(n)
		if len(plain) == 0 {
			continue
		}
		// Export makes the Obsidian file from the note alone; it reads
		// the stored bytes only for .excalidraw files.
		path, err := e.Export(n, nil)
		if err != nil {
			log.Printf("export: kept the .excalidraw file of %s: %v", n.ID(), err)
			continue
		}
		if e.missingPictures(n.ID()) {
			log.Printf("export: kept %s: %s does not link all of the note's pictures", strings.Join(plain, ", "), path)
			continue
		}
		var removed []string
		for _, p := range plain {
			if err := os.Remove(p); err != nil {
				log.Printf("export: remove %s: %v", p, err)
				continue
			}
			removed = append(removed, p)
		}
		if len(removed) > 0 {
			log.Printf("export: %s replaces %s", path, strings.Join(removed, ", "))
		}
	}
}

// missingPictures reports whether the last export of the note left out a
// picture the hub stores; see embedded.
func (e *exporter) missingPictures(id string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.unlinked[id]
}

// plainFiles returns the .excalidraw files of the note under its names.
func (e *exporter) plainFiles(n *note.Note) []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	var out []string
	for _, base := range variants(SafeName(n.Name()), n.ID()) {
		path := filepath.Join(e.dir, base+".excalidraw")
		if st, _, _ := e.inspectAs(path, n.ID(), false); st == fileOurs {
			out = append(out, path)
		}
	}
	return out
}

func (e *exporter) ext() string {
	if e.obsidian {
		return ".excalidraw.md"
	}
	return ".excalidraw"
}

func (e *exporter) path(base string) string {
	return filepath.Join(e.dir, base+e.ext())
}

// render returns the content of the export file: the note's own file
// bytes, or the Obsidian file merged into prev, the note's file already
// there (nil for a new one). A note with pictures gets them as data URLs, or
// as image files next to the Obsidian file.
func (e *exporter) render(n *note.Note, encoded []byte, prev *excalidraw.ObsidianFile) ([]byte, error) {
	if e.obsidian {
		return n.Obsidian(prev, note.ObsidianOptions{Files: e.embedded(n), DailyLink: e.dailyLink})
	}
	if len(n.FileIDs()) == 0 {
		return encoded, nil
	}
	return n.EncodeWithFiles(e.files.documentFiles(n))
}

// Export writes the note file and, when the name changed, removes the file
// written under the note's previous name if it is still the note's. An
// Obsidian file moving to a new name takes its back of the note and other
// properties along. encoded holds the note as the bytes of its stored file.
// It returns the written path.
func (e *exporter) Export(n *note.Note, encoded []byte) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	id := n.ID()
	before, had := e.names.byID[id]
	want, previous := e.names.Assign(id, n.Name())
	path, err := e.write(n, encoded, want, previous)
	if path == "" && had {
		// Nothing was written: keep the name the note's file has, so the
		// next try still finds the file of its previous name.
		e.names.Claim(id, before)
	}
	return path, err
}

// write places and writes the note's file; see Export.
func (e *exporter) write(n *note.Note, encoded []byte, want, previous string) (string, error) {
	id := n.ID()
	base, prev, err := e.place(id, SafeName(n.Name()), want)
	if err != nil {
		return "", err
	}
	e.names.Claim(id, base)
	old := ""
	if previous != "" && previous != base {
		st, f, _ := e.inspect(e.path(previous), id)
		switch {
		case st != fileOurs:
		case !e.obsidian:
			old = e.path(previous)
		case prev == nil:
			prev, old = f, e.path(previous)
		default:
			log.Printf("export: kept %s: the note's file %s exists too", e.path(previous), e.path(base))
		}
	}
	data, err := e.render(n, encoded, prev)
	if err != nil {
		return "", err
	}
	path := e.path(base)
	if err := store.WriteFileAtomic(path, data); err != nil {
		return "", err
	}
	e.remember(path, id)
	if e.obsidian {
		e.shown[id] = n.FileIDs()
		e.cleanPictures()
	}
	if old == "" {
		return path, nil
	}
	delete(e.stamps, old)
	if err := os.Remove(old); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return path, fmt.Errorf("remove old export: %w", err)
	}
	return path, nil
}

// place picks the file the note is written to among its names: the first
// whose file is the note's, or else the first that is free. Names another
// note holds and files that are not the note's are passed over. It returns
// the base and, for Obsidian, the note's file there parsed, or nil when the
// file is new.
func (e *exporter) place(id, safe, want string) (string, *excalidraw.ObsidianFile, error) {
	names := []string{want}
	for _, v := range variants(safe, id) {
		if v != want {
			names = append(names, v)
		}
	}
	free := ""
	for _, base := range names {
		if e.names.takenByOther(id, base) {
			continue
		}
		path := e.path(base)
		st, f, why := e.inspect(path, id)
		switch st {
		case fileOurs:
			delete(e.warned, path)
			return base, f, nil
		case fileMissing:
			if free == "" {
				free = base
			}
		default:
			if e.warned[path] != why.Error() {
				e.warned[path] = why.Error()
				log.Printf("export: leaving %s as it is: %v", path, why)
			}
		}
	}
	if free == "" {
		return "", nil, fmt.Errorf("no free file name for %q: other files hold all of its names", safe)
	}
	return free, nil, nil
}

// fileState says whose a file in the export folder is.
type fileState int

const (
	fileMissing fileState = iota
	fileOurs
	fileOther
)

// stamp is the size and modification time of a file the hub wrote for a
// note.
type stamp struct {
	id   string
	size int64
	mod  time.Time
}

// inspect tells whether the file at path, in the exporter's format, is
// missing, the note's own or not; see inspectAs.
func (e *exporter) inspect(path, id string) (fileState, *excalidraw.ObsidianFile, error) {
	return e.inspectAs(path, id, e.obsidian)
}

// inspectAs tells whether the file at path is missing, the note's own or
// not, reading it as an Obsidian file or as a .excalidraw file. A note's
// Obsidian file comes back parsed. A file that cannot be read or parsed
// safely counts as not the note's, so it is never written over; the error
// says why.
func (e *exporter) inspectAs(path, id string, obsidian bool) (fileState, *excalidraw.ObsidianFile, error) {
	info, err := os.Lstat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return fileMissing, nil, nil
	}
	if err != nil {
		return fileOther, nil, err
	}
	if !info.Mode().IsRegular() {
		return fileOther, nil, errors.New("not a regular file")
	}
	if st, ok := e.stamps[path]; !obsidian && ok && st.id == id && st.size == info.Size() && st.mod.Equal(info.ModTime()) {
		return fileOurs, nil, nil
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return fileOther, nil, err
	}
	other := ""
	var f *excalidraw.ObsidianFile
	if obsidian {
		if f, err = excalidraw.ParseObsidian(b); errors.Is(err, excalidraw.ErrNoFrontMatter) {
			return fileOther, nil, errors.New("it is not a kobo-draw note file")
		} else if err != nil {
			return fileOther, nil, fmt.Errorf("it cannot be merged safely: %w", err)
		}
		other = f.NoteID()
	} else {
		var doc struct {
			Kobodraw struct {
				ID string `json:"id"`
			} `json:"kobodraw"`
		}
		json.Unmarshal(b, &doc)
		other = doc.Kobodraw.ID
	}
	switch other {
	case id:
		return fileOurs, f, nil
	case "":
		return fileOther, nil, errors.New("it is not a kobo-draw note file")
	}
	return fileOther, nil, fmt.Errorf("it is the file of note %s", other)
}

// remember stamps a .excalidraw file the hub just wrote. Obsidian files are
// read before every write anyway, to keep the user's parts.
func (e *exporter) remember(path, id string) {
	if e.obsidian {
		return
	}
	if info, err := os.Stat(path); err == nil {
		e.stamps[path] = stamp{id: id, size: info.Size(), mod: info.ModTime()}
	}
}

// embedded writes the image file of every stored picture the note shows
// into the pictures folder and returns the Embedded Files lines. It notes
// in unlinked whether a stored picture was left out.
func (e *exporter) embedded(n *note.Note) []excalidraw.EmbeddedFile {
	var out []excalidraw.EmbeddedFile
	delete(e.unlinked, n.ID())
	for _, id := range n.FileIDs() {
		name, err := e.writePicture(n.ID(), id)
		if err != nil {
			if !errors.Is(err, fs.ErrNotExist) {
				log.Printf("export picture %s of %s: %v", id, n.ID(), err)
			}
			if _, stored := e.files.ext(n.ID(), id); stored {
				e.unlinked[n.ID()] = true
			}
			continue
		}
		out = append(out, excalidraw.EmbeddedFile{ID: id, Link: name})
	}
	return out
}
