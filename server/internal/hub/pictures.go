package hub

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"maps"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/store"
)

// manifestName is the file in the pictures folder that lists the picture
// files the hub wrote there, with the size and SHA-256 of each. The hub
// only deletes a picture file it lists whose bytes are still the ones it
// wrote. Obsidian does not show files whose name starts with a dot.
const manifestName = ".kobodraw-files.json"

type pictureEntry struct {
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
}

// pictureManifest is the list of picture files the hub wrote into the
// pictures folder, by file name.
type pictureManifest struct {
	dir   string
	files map[string]pictureEntry
	dirty bool
}

// loadManifest reads the list in dir. A missing or broken list starts
// empty, so files written before it existed are never deleted unless the
// hub writes or finds them again with the bytes it holds.
func loadManifest(dir string) *pictureManifest {
	m := &pictureManifest{dir: dir, files: map[string]pictureEntry{}}
	b, err := os.ReadFile(filepath.Join(dir, manifestName))
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			log.Printf("export: read %s: %v", manifestName, err)
		}
		return m
	}
	var disk struct {
		Files map[string]pictureEntry `json:"files"`
	}
	if err := json.Unmarshal(b, &disk); err != nil {
		log.Printf("export: %s is broken, starting a new list: %v", manifestName, err)
		return m
	}
	for name, ent := range disk.Files {
		if pictureName(name) {
			m.files[name] = ent
		}
	}
	return m
}

// pictureName reports whether name is how the hub names a picture file: a
// file id followed by .png or .jpg.
func pictureName(name string) bool {
	id, ext, ok := strings.Cut(name, ".")
	return ok && excalidraw.ValidFileID(id) && (ext == "png" || ext == "jpg")
}

// hubLink reports whether an Embedded Files value links the hub's own
// copy of the picture id in the pictures folder.
func hubLink(value, id string) bool {
	p, ok := excalidraw.EmbeddedPath(value)
	name := path.Base(p)
	return ok && pictureName(name) && strings.HasPrefix(name, id+".")
}

func (m *pictureManifest) add(name string, data []byte) {
	m.files[name] = pictureEntry{Size: int64(len(data)), SHA256: sha256Hex(data)}
	m.dirty = true
}

func (m *pictureManifest) drop(name string) {
	if _, ok := m.files[name]; ok {
		delete(m.files, name)
		m.dirty = true
	}
}

// makePicturesDir makes the pictures folder, but not the export folder it is
// in: when that is gone the owner may have renamed it, and an empty one in
// its place would look like all drawings deleted (see folderThere).
func makePicturesDir(dir string) error {
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
		return err
	}
	return nil
}

// save writes the list when it changed.
func (m *pictureManifest) save() {
	if !m.dirty {
		return
	}
	b, err := json.MarshalIndent(struct {
		Files map[string]pictureEntry `json:"files"`
	}{m.files}, "", "  ")
	if err == nil {
		err = makePicturesDir(m.dir)
	}
	if err == nil {
		err = store.WriteFileAtomic(filepath.Join(m.dir, manifestName), b)
	}
	if err != nil {
		log.Printf("export: write %s: %v", manifestName, err)
		return
	}
	m.dirty = false
}

func sha256Hex(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

// writePicture puts a stored picture into the pictures folder as
// <file id>.<ext> and returns that name. A file the hub wrote there is left
// as it is, and written again when it is gone. A file of that name the hub
// did not write is never replaced: when it holds the picture's bytes it is
// listed as the hub's, otherwise it is linked as it is.
func (e *exporter) writePicture(noteID, id string) (string, error) {
	ext, ok := e.files.ext(noteID, id)
	if !ok {
		return "", fs.ErrNotExist
	}
	name := id + "." + ext
	path := filepath.Join(e.pictures.dir, name)
	ent, listed := e.pictures.files[name]
	info, statErr := os.Lstat(path)
	if listed && statErr == nil && info.Mode().IsRegular() && info.Size() == ent.Size {
		return name, nil
	}
	data, _, err := e.files.load(noteID, id)
	if err != nil {
		return "", err
	}
	defer e.pictures.save()
	if statErr == nil {
		if have, err := os.ReadFile(path); err == nil && info.Mode().IsRegular() && bytes.Equal(have, data) {
			e.pictures.add(name, data)
			return name, nil
		}
		e.pictures.drop(name)
		if e.warned[path] != "other picture" {
			e.warned[path] = "other picture"
			log.Printf("export: leaving %s as it is: it is not the hub's copy of the picture", path)
		}
		return name, nil
	}
	if err := makePicturesDir(e.pictures.dir); err != nil {
		return "", err
	}
	if err := store.WriteFileAtomic(path, data); err != nil {
		return "", err
	}
	e.pictures.add(name, data)
	return name, nil
}

// CleanPictures deletes the picture files the hub wrote that nothing in
// the vault links any more, and returns their names. That a note still
// shows a picture does not keep its file: the owner may have deleted the
// note's drawing. The hub has the bytes and writes the file again with the
// drawing (writePicture), also when the drawing comes back from the trash
// (see awaitReturn). Files whose bytes are not the ones the hub wrote are
// left and forgotten. The hub calls it at start, once the files changed
// while it was off were read, and for kobodraw-hub clean.
func (e *exporter) CleanPictures(ctx context.Context) ([]string, error) {
	if !e.obsidian {
		return nil, nil
	}
	e.mu.Lock()
	loose, known := e.unlinked()
	e.mu.Unlock()
	if len(loose) == 0 {
		return nil, nil
	}
	// Not under mu: a big vault takes a while to read.
	if err := openVault(e.dir).dropLinked(ctx, loose, known); err != nil {
		return nil, fmt.Errorf("kept every picture, since the vault cannot be read in full: %w", err)
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	still, _ := e.unlinked()
	var removed []string
	for _, name := range slices.Sorted(maps.Keys(loose)) {
		if still[name] && e.removePicture(name) {
			removed = append(removed, name)
		}
	}
	e.pictures.save()
	if len(removed) > 0 {
		e.awaitReturn()
		log.Printf("export: removed %d pictures nothing in the vault links any more: %s", len(removed), strings.Join(removed, ", "))
	}
	return removed, nil
}

// unlinked returns the picture files the hub wrote that no export file
// links, as far as the hub knows without reading: known are the files that
// are as it last wrote or read them and whose pictures it knows. The caller
// holds mu.
func (e *exporter) unlinked() (loose, known map[string]bool) {
	linked := map[string]bool{}
	known = map[string]bool{}
	for _, w := range e.written {
		if st, there := statFile(w.Path); !there || st != w.stamp() || w.Files == nil {
			continue
		}
		if rel, in := e.within(w.Path); in {
			known[rel] = true
		}
		for _, id := range w.Files {
			linked[id] = true
		}
	}
	loose = map[string]bool{}
	for name := range e.pictures.files {
		if id, _, _ := strings.Cut(name, "."); !linked[id] {
			loose[name] = true
		}
	}
	return loose, known
}

// removePicture deletes a picture file of the list and reports whether it
// did. One that is gone or changed only leaves the list. The caller holds
// mu.
func (e *exporter) removePicture(name string) bool {
	path := filepath.Join(e.pictures.dir, name)
	data, err := readRegular(path, maxExportFile)
	removed := false
	switch {
	case errors.Is(err, fs.ErrNotExist):
	case err != nil:
		log.Printf("export: picture %s: %v", path, err)
		return false
	case sha256Hex(data) != e.pictures.files[name].SHA256:
		log.Printf("export: leaving %s: it changed since the hub wrote it", path)
	default:
		if err := os.Remove(path); err != nil {
			log.Printf("export: remove picture %s: %v", path, err)
			return false
		}
		removed = true
	}
	e.pictures.drop(name)
	return removed
}

// awaitReturn makes the hub read an export file that is not there now when
// it comes back, also unchanged, as from the trash: reading it writes the
// pictures it links again. The caller holds mu.
func (e *exporter) awaitReturn() {
	for id, w := range e.written {
		if _, there := statFile(w.Path); !there && w.stamp() != (stamp{}) {
			gone := *w
			gone.Size, gone.Mod = 0, 0
			e.keep(id, &gone)
		}
	}
}

// writePictures writes the picture files that f, the note's file as read,
// links in the pictures folder and that are not there.
func (e *exporter) writePictures(n *note.Note, f *excalidraw.ObsidianFile) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.embedded(n, f)
}

// deleted reports whether the export file the hub knows for id is not
// there: the owner deleted or moved it. It is written again when the note
// or the book gets new ink (removed), not before.
func (e *exporter) deleted(id string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[id]
	return w != nil && w.Gone == 0 && isMissing(w.Path)
}
