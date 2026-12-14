package hub

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"os"
	"path"
	"path/filepath"
	"strings"

	"kobodraw/internal/excalidraw"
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

// save writes the list when it changed.
func (m *pictureManifest) save() {
	if !m.dirty {
		return
	}
	b, err := json.MarshalIndent(struct {
		Files map[string]pictureEntry `json:"files"`
	}{m.files}, "", "  ")
	if err == nil {
		err = os.MkdirAll(m.dir, 0o755)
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
	if err := os.MkdirAll(e.pictures.dir, 0o755); err != nil {
		return "", err
	}
	if err := store.WriteFileAtomic(path, data); err != nil {
		return "", err
	}
	e.pictures.add(name, data)
	return name, nil
}

// cleanPictures deletes the picture files the hub wrote that no note shows
// any more and no export file the hub knows links, when their bytes are
// still the ones the hub wrote. Files that changed are left and
// forgotten. Only files in the list, inside the pictures folder, are
// touched. While a note's file whose record does not list what it links
// is there, it may link any picture, so none is deleted.
func (e *exporter) cleanPictures() {
	shown := map[string]bool{}
	for _, ids := range e.shown {
		for _, id := range ids {
			shown[id] = true
		}
	}
	for _, w := range e.written {
		if w.Files == nil {
			if _, there := statFile(w.Path); there {
				return
			}
		}
		for _, id := range w.Files {
			shown[id] = true
		}
	}
	for name, ent := range e.pictures.files {
		id, _, _ := strings.Cut(name, ".")
		if shown[id] {
			continue
		}
		path := filepath.Join(e.pictures.dir, name)
		info, err := os.Lstat(path)
		switch {
		case errors.Is(err, fs.ErrNotExist):
		case err != nil:
			log.Printf("export: picture %s: %v", path, err)
			continue
		case !info.Mode().IsRegular() || info.Size() != ent.Size:
			log.Printf("export: leaving %s: it changed since the hub wrote it", path)
		default:
			data, err := os.ReadFile(path)
			if err != nil {
				log.Printf("export: picture %s: %v", path, err)
				continue
			}
			if sha256Hex(data) != ent.SHA256 {
				log.Printf("export: leaving %s: it changed since the hub wrote it", path)
				break
			}
			if err := os.Remove(path); err != nil {
				log.Printf("export: remove picture %s: %v", path, err)
				continue
			}
			log.Printf("export: removed %s, which no note shows any more", path)
		}
		e.pictures.drop(name)
	}
	e.pictures.save()
}
