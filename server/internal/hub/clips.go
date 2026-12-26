package hub

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

const (
	// clipsSubdir is the folder in the export folder that holds clips
	// when the hub exports.
	clipsSubdir = "Clips"
	// clipTimeLayout is the time in a clip's file name: local time, with
	// dashes since a colon is not allowed in file names everywhere.
	clipTimeLayout = "2006-01-02 15-04-05"
	// maxClipCopies is how many numbered names a clip tries before it
	// gives up.
	maxClipCopies = 1000
	// clipPicturesDir is the folder in the clips folder that holds the
	// image files of Obsidian clips. It is not the exporter's picturesDir,
	// so the exporter never lists or deletes them, also when clips go into
	// the export folder itself.
	clipPicturesDir = "clip-files"
	// clipPicture starts the name of each of these image files.
	clipPicture = "clip-"
)

// DefaultClipsDir is the folder clips go to when -clips is not given:
// Clips in the export folder when the hub exports, otherwise Kobo clips in
// the Downloads folder.
func DefaultClipsDir(exportDir string) string {
	if exportDir != "" {
		return filepath.Join(exportDir, clipsSubdir)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "Kobo clips"
	}
	return filepath.Join(home, "Downloads", "Kobo clips")
}

// saveClip writes the elements a clip request names, with the texts bound
// to them, into the clips folder as an SVG picture and an Excalidraw
// document: a plain .excalidraw file, or with the Obsidian format a
// .excalidraw.md file whose pictures are image files (see clipPictures).
// It answers with their names or with why nothing was saved. Ids the note
// does not hold are skipped. A saved clip is also told to every viewer.
// Like a report, a clip changes no note.
func (h *Hub) saveClip(m protocol.Clip) protocol.ClipSaved {
	answer := protocol.ClipSaved{Req: m.Req}
	if !excalidraw.ValidID(m.Note) {
		answer.Error = "the note id is not valid"
		return answer
	}
	answer.Note = m.Note
	if len(m.IDs) > protocol.MaxClipIDs {
		answer.Error = fmt.Sprintf("too many elements: %d, at most %d", len(m.IDs), protocol.MaxClipIDs)
		return answer
	}
	n, ok := h.store.Get(m.Note)
	if !ok {
		answer.Error = "the Mac does not have this note"
		return answer
	}
	clip := n.Clip(m.IDs)
	if len(clip.Elements) == 0 {
		answer.Error = "none of the selected elements is on the Mac"
		return answer
	}
	files := h.files.documentFiles(clip)
	images := map[string]string{}
	for id, fd := range files {
		images[id] = fd.DataURL
	}
	var doc []byte
	var err error
	ext := ".excalidraw"
	if h.cfg.Obsidian {
		ext += ".md"
		doc, err = clip.ObsidianClip(h.clipPictures(clip))
	} else {
		doc, err = clip.EncodeClip(files)
	}
	if err != nil {
		log.Printf("clip of %s: %v", m.Note, err)
		answer.Error = "could not make the Excalidraw file"
		return answer
	}
	svg := excalidraw.SVG(clip.Elements, images)
	base := clipBase(n.Name(), time.Now())
	svgPath, docPath, err := h.writeClip(base, ext, svg, doc)
	if err != nil {
		log.Printf("clip of %s: %v", m.Note, err)
		answer.Error = "could not save the files on the Mac"
		return answer
	}
	log.Printf("clip of %d elements of %s saved to %s and %s", len(clip.Elements), m.Note, svgPath, docPath)
	answer.File, answer.Excalidraw, answer.Dir = filepath.Base(svgPath), filepath.Base(docPath), filepath.Dir(svgPath)
	h.mu.Lock()
	h.broadcastAll(answer)
	h.mu.Unlock()
	return answer
}

// clipPictures writes the image file of every stored picture the clip
// shows into the clipPicturesDir subfolder of the clips folder, named
// clip-<file id>.<ext>, and returns the Embedded Files lines. The name is
// not the one the exporter gives its copy, so a link to it in the vault
// finds this file only. The hub never deletes these files, and the
// exporter does not list them, so they stay with the clips that link them.
// A file of that name is never written over: when it holds the picture's
// bytes it is linked, otherwise the picture is left out of the clip.
func (h *Hub) clipPictures(clip *note.Note) []excalidraw.EmbeddedFile {
	ids := clip.FileIDs()
	if len(ids) == 0 {
		return nil
	}
	h.clipsMu.Lock()
	defer h.clipsMu.Unlock()
	dir, err := filepath.Abs(filepath.Join(h.clipsDir, clipPicturesDir))
	if err == nil {
		err = os.MkdirAll(dir, 0o755)
	}
	if err != nil {
		log.Printf("clip of %s: pictures: %v", clip.ID(), err)
		return nil
	}
	var out []excalidraw.EmbeddedFile
	for _, id := range ids {
		ext, ok := h.files.ext(clip.ID(), id)
		if !ok {
			continue
		}
		name := clipPicture + id + "." + ext
		data, _, err := h.files.load(clip.ID(), id)
		if err == nil {
			err = writeClipPicture(filepath.Join(dir, name), data)
		}
		if err != nil {
			log.Printf("clip of %s: picture %s: %v", clip.ID(), id, err)
			continue
		}
		out = append(out, excalidraw.EmbeddedFile{ID: id, Link: name})
	}
	return out
}

// writeClipPicture writes data as the new file path, unless a regular file
// there already holds exactly these bytes.
func writeClipPicture(path string, data []byte) error {
	err := writeNewFile(path, data)
	if !errors.Is(err, fs.ErrExist) {
		return err
	}
	if info, err := os.Lstat(path); err != nil || !info.Mode().IsRegular() {
		return fmt.Errorf("%s exists and is not a regular file", path)
	}
	if have, err := os.ReadFile(path); err != nil || !bytes.Equal(have, data) {
		return fmt.Errorf("%s exists with other content; left as it is", path)
	}
	return nil
}

// writeClip writes svg and doc as <base>.svg and <base><ext> into the
// clips folder, which it creates when missing. It never writes over a
// file: when either name is taken it tries "<base> 2", "<base> 3" and so
// on. It returns the paths written.
func (h *Hub) writeClip(base, ext string, svg, doc []byte) (string, string, error) {
	h.clipsMu.Lock()
	defer h.clipsMu.Unlock()
	dir, err := filepath.Abs(h.clipsDir)
	if err != nil {
		return "", "", err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", "", fmt.Errorf("create clips dir: %w", err)
	}
	for i := 1; i <= maxClipCopies; i++ {
		name := base
		if i > 1 {
			name = fmt.Sprintf("%s %d", base, i)
		}
		svgPath, docPath := filepath.Join(dir, name+".svg"), filepath.Join(dir, name+ext)
		// The name comes from a note name; SafeName leaves no separator
		// in it, and this makes sure nothing lands outside the folder.
		if filepath.Dir(svgPath) != dir || filepath.Dir(docPath) != dir {
			return "", "", fmt.Errorf("clip name %q leaves the clips folder", name)
		}
		if _, err := os.Lstat(docPath); !errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err := writeNewFile(svgPath, svg); errors.Is(err, fs.ErrExist) {
			continue
		} else if err != nil {
			return "", "", err
		}
		if err := writeNewFile(docPath, doc); err != nil {
			os.Remove(svgPath)
			if errors.Is(err, fs.ErrExist) {
				continue
			}
			return "", "", err
		}
		return svgPath, docPath, nil
	}
	return "", "", fmt.Errorf("no free name for %q in %s", base, dir)
}

// writeNewFile creates path, which must not exist yet, not even as a
// link, and writes data into it. A file left half written is removed.
func writeNewFile(path string, data []byte) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(path)
	}
	return err
}

// clipBase is the file name base of a clip of the note named name taken
// at t, with room for the number writeClip may add.
func clipBase(name string, t time.Time) string {
	stamp := " " + t.Format(clipTimeLayout)
	return fitBase(SafeName(name), len(stamp)+len(fmt.Sprint(" ", maxClipCopies))) + stamp
}
