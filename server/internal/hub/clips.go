package hub

import (
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"time"

	"kobodraw/internal/excalidraw"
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
// to them, into the clips folder as an SVG picture and a plain Excalidraw
// document, and answers with their names or with why nothing was saved.
// Ids the note does not hold are skipped. A saved clip is also told to
// every viewer. Like a report, a clip changes no note.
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
	doc, err := clip.EncodeClip(files)
	if err != nil {
		log.Printf("clip of %s: %v", m.Note, err)
		answer.Error = "could not make the Excalidraw file"
		return answer
	}
	svg := excalidraw.SVG(clip.Elements, images)
	base := SafeName(n.Name()) + " " + time.Now().Format(clipTimeLayout)
	svgPath, docPath, err := h.writeClip(base, svg, doc)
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

// writeClip writes svg and doc as <base>.svg and <base>.excalidraw into
// the clips folder, which it creates when missing. It never writes over a
// file: when either name is taken it tries "<base> 2", "<base> 3" and so
// on. It returns the paths written.
func (h *Hub) writeClip(base string, svg, doc []byte) (string, string, error) {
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
		svgPath, docPath := filepath.Join(dir, name+".svg"), filepath.Join(dir, name+".excalidraw")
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
