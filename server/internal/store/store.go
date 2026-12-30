// Package store keeps notes in memory and on disk as <dir>/notes/<id>.excalidraw.
// Files are written atomically: a temporary file in the same folder is
// written, synced and then renamed over the old file.
package store

import (
	"cmp"
	"fmt"
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"unicode/utf8"

	"kobodraw/internal/note"
)

// Store holds every note. It is safe for concurrent use.
type Store struct {
	dir string
	mu  sync.Mutex
	// saveMu makes saves one at a time, so a save that took an older copy
	// of a note never writes it over the copy a later save took.
	saveMu sync.Mutex
	notes  map[string]*note.Note
	// unsaved holds the ids of notes modified since they were last written.
	unsaved map[string]bool
}

// Open creates <dataDir>/notes if needed and loads every note file in it.
// Files that fail to parse are logged and skipped.
func Open(dataDir string) (*Store, error) {
	dir := filepath.Join(dataDir, "notes")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("create notes dir: %w", err)
	}
	s := &Store{dir: dir, notes: map[string]*note.Note{}, unsaved: map[string]bool{}}
	return s, s.load()
}

func (s *Store) load() error {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return fmt.Errorf("read notes dir: %w", err)
	}
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".excalidraw") {
			continue
		}
		n, err := s.readFile(filepath.Join(s.dir, e.Name()))
		if err != nil {
			log.Printf("store: skipping %s: %v", e.Name(), err)
			continue
		}
		s.notes[n.ID()] = n
	}
	return nil
}

func (s *Store) readFile(path string) (*note.Note, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return note.Decode(b)
}

// Dir returns the folder holding the note files.
func (s *Store) Dir() string {
	return s.dir
}

// Path returns the file of the note id.
func (s *Store) Path(id string) string { return filepath.Join(s.dir, id+".excalidraw") }

// Get returns a deep copy of the note with the given id. A deleted note is
// not there, as for Has and List.
func (s *Store) Get(id string) (*note.Note, bool) { return s.get(id, false) }

// Deleted is Get for a note that is deleted.
func (s *Store) Deleted(id string) (*note.Note, bool) { return s.get(id, true) }

func (s *Store) get(id string, deleted bool) (*note.Note, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	n, ok := s.notes[id]
	if !ok || isDeleted(n) != deleted {
		return nil, false
	}
	return n.Clone(), true
}

func isDeleted(n *note.Note) bool { return n.Kobodraw.DeletedAt != 0 }

// Has reports whether the store holds the note.
func (s *Store) Has(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	n, ok := s.notes[id]
	return ok && !isDeleted(n)
}

// AllDeleted returns copies of the deleted notes, by id.
func (s *Store) AllDeleted() []*note.Note {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []*note.Note
	for _, id := range slices.Sorted(maps.Keys(s.notes)) {
		if n := s.notes[id]; isDeleted(n) {
			out = append(out, n.Clone())
		}
	}
	return out
}

// SetDeleted deletes the note at the time at, or brings it back with 0, and
// saves it. A deleted note keeps its file and its content. It does nothing
// and returns false when the note does not hold the elements of as any
// more.
func (s *Store) SetDeleted(as *note.Note, at int64) (bool, error) {
	s.mu.Lock()
	n, ok := s.notes[as.ID()]
	if !ok || !n.SameElements(as) {
		s.mu.Unlock()
		return false, nil
	}
	n.Kobodraw.DeletedAt = at
	s.unsaved[as.ID()] = true
	s.mu.Unlock()
	_, err := s.Save(as.ID())
	return true, err
}

// Modify runs fn on the stored note under the store lock. When the note does not
// exist and create is not nil, create makes it first, and a deleted note
// comes back. Changes stay in memory until Save is called.
func (s *Store) Modify(id string, create func() *note.Note, fn func(n *note.Note) error) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	n, ok := s.notes[id]
	if create == nil && (!ok || isDeleted(n)) {
		return fmt.Errorf("note %q not found", id)
	}
	if !ok {
		n = create()
		s.notes[id] = n
	}
	deleted := n.Kobodraw.DeletedAt
	n.Kobodraw.DeletedAt = 0
	s.unsaved[id] = true
	err := fn(n)
	if err != nil {
		n.Kobodraw.DeletedAt = deleted
	}
	return err
}

// List returns summaries of all notes, newest updated first, then by id.
func (s *Store) List() []note.Summary {
	s.mu.Lock()
	out := make([]note.Summary, 0, len(s.notes))
	for _, n := range s.notes {
		if !isDeleted(n) {
			out = append(out, n.Summary())
		}
	}
	s.mu.Unlock()
	slices.SortFunc(out, func(a, b note.Summary) int {
		if c := cmp.Compare(b.Updated, a.Updated); c != 0 {
			return c
		}
		return cmp.Compare(a.ID, b.ID)
	})
	return out
}

// Heads returns copies of all notes without their elements, which are nearly
// all of a note's size.
func (s *Store) Heads() []*note.Note {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []*note.Note
	for _, n := range s.notes {
		if !isDeleted(n) {
			head := *n
			head.Elements = nil
			out = append(out, head.Clone())
		}
	}
	return out
}

// FileIDs returns the ids of the pictures each note shows, by note id.
func (s *Store) FileIDs() map[string][]string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := map[string][]string{}
	for id, n := range s.notes {
		if ids := n.FileIDs(); len(ids) > 0 && !isDeleted(n) {
			out[id] = ids
		}
	}
	return out
}

// Sums returns the fingerprint (note.Sum) of every note by id, the deleted
// ones included.
func (s *Store) Sums() map[string]string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make(map[string]string, len(s.notes))
	for id, n := range s.notes {
		out[id] = n.Sum()
	}
	return out
}

// Save returns the note's current state as the bytes of its file. It writes
// them to disk atomically when the note was modified since the last write.
// Saves run one at a time, so the file ends up with the newest copy.
func (s *Store) Save(id string) ([]byte, error) {
	s.saveMu.Lock()
	defer s.saveMu.Unlock()
	s.mu.Lock()
	n, ok := s.notes[id]
	if !ok {
		s.mu.Unlock()
		return nil, fmt.Errorf("note %q not found", id)
	}
	b, err := n.Encode()
	unsaved := s.unsaved[id]
	delete(s.unsaved, id)
	s.mu.Unlock()
	if err != nil {
		return nil, err
	}
	if !unsaved {
		return b, nil
	}
	if err := WriteFileAtomic(s.Path(id), b); err != nil {
		s.mu.Lock()
		s.unsaved[id] = true
		s.mu.Unlock()
		return nil, err
	}
	return b, nil
}

// PrivateFile and PrivateDir are the permissions of files and folders that
// only the user may read: secrets, tokens and screen pictures.
const (
	PrivateFile os.FileMode = 0o600
	PrivateDir  os.FileMode = 0o700
)

// WriteFileAtomic writes data to path so readers see either the old or the new
// content, never a partial file. The file is readable by everyone.
func WriteFileAtomic(path string, data []byte) error {
	return WriteFileMode(path, data, 0o644)
}

// WriteFileMode is WriteFileAtomic with the given permission bits. The file
// never exists under its final name with other bits.
func WriteFileMode(path string, data []byte, mode os.FileMode) error {
	return writeFile(path, data, mode, nil)
}

// WriteFileIf is WriteFileAtomic, except that check runs once the new bytes
// are on disk, right before they replace the file at path. When check
// fails the file stays as it is and its error is returned.
func WriteFileIf(path string, data []byte, check func() error) error {
	return writeFile(path, data, 0o644, check)
}

// MaxName is the longest file name, in bytes, that the file systems the
// hub writes to take: APFS, ext4 and the cloud drives' folders.
const MaxName = 255

// CutBytes returns the longest start of s of at most n bytes that does not
// cut a character in two.
func CutBytes(s string, n int) string {
	if n <= 0 {
		return ""
	}
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

func writeFile(path string, data []byte, mode os.FileMode, check func() error) error {
	// A dot, the name cut so that the whole fits, ".tmp-" and up to 10
	// random digits.
	tmp, err := os.CreateTemp(filepath.Dir(path), "."+CutBytes(filepath.Base(path), MaxName-16)+".tmp-*")
	if err != nil {
		return fmt.Errorf("create temp file: %w", err)
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return fmt.Errorf("write temp file: %w", err)
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return fmt.Errorf("sync temp file: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("close temp file: %w", err)
	}
	if err := os.Chmod(tmp.Name(), mode); err != nil {
		return fmt.Errorf("chmod temp file: %w", err)
	}
	if check != nil {
		if err := check(); err != nil {
			return err
		}
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		return fmt.Errorf("rename temp file: %w", err)
	}
	return nil
}
