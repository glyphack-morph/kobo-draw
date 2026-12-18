package hub

// The book canvas: one export file per book that the hub builds from the
// book's page notes (note.BookCanvas), the pages in one column with the
// notes written on and beside them. Page notes get no export file of
// their own.
//
// The book canvas is written one way. It is never read back: the hub
// does not watch it (changed passes it over), and no note's record names
// it. Its record in <data-dir>/exported holds its path, its size and time
// when the hub wrote it, the pictures it links, and in Meta a hash of its
// drawing (drawingHash). When the file changed since that write and its
// drawing is no longer the one the hub wrote, it holds edits made on the
// Mac: the hub moves it to "<name> (Mac edits <time>)" before it writes
// the canvas again, so nothing is lost. A file saved back unchanged by an
// app is written over: the Obsidian plugin does that whenever it opens the
// file, and what it changes then either is written its way already or is
// no part of drawingHash (see TestBookCanvasSurvivesPluginSave).

import (
	"bytes"
	"cmp"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"io/fs"
	"log"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/store"
)

// Values of -book-pages: which pages a book canvas shows.
const (
	BookPagesNoted = "noted"
	BookPagesAll   = "all"
)

// canvasPrefix starts the id of every book canvas.
const canvasPrefix = "book-"

// canvasID returns the id of the canvas of the book a page note is
// written in: canvasPrefix and a hash of the book's key. Each layout of a
// flowing book gets a canvas of its own, as its page numbers are not those
// of another layout; its layout joins the hash. A note without a layout
// (a PDF's) keeps the id it always had.
func canvasID(n *note.Note) string {
	key := n.Kobodraw.Book.Key()
	if l := n.PageOf().Layout; l != "" {
		key += "\x00" + l
	}
	sum := sha256.Sum256([]byte(key))
	return canvasPrefix + hex.EncodeToString(sum[:8])
}

// canvasName returns the name of the canvas of the book a page note is
// written in: the book's title, or its file name without the extension,
// followed by " pages", so it never is the name of the book note. A note
// with a layout adds " (layout <6 hex digits of a hash of it>)", so the
// canvases of a book's layouts tell apart and the name stays short.
func canvasName(n *note.Note) string {
	b := n.Kobodraw.Book
	title := b.Title
	if title == "" {
		base := path.Base(b.File)
		title = strings.TrimSuffix(base, path.Ext(base))
	}
	if l := n.PageOf().Layout; l != "" {
		sum := sha256.Sum256([]byte(l))
		return title + " pages (layout " + hex.EncodeToString(sum[:3]) + ")"
	}
	return title + " pages"
}

// pdfLink returns the wikilink target of a book's PDF, the base name of
// its file on the tablet, which Obsidian finds anywhere in the vault. ""
// when the book is no PDF or its name cannot be linked.
func pdfLink(b *note.Book) string {
	base := path.Base(b.File)
	if b.File == "" || !strings.EqualFold(path.Ext(base), ".pdf") || strings.ContainsAny(base, "[]|#^") {
		return ""
	}
	return base
}

// isCanvas reports whether id is the id of a book canvas. The caller holds
// mu.
func (e *exporter) isCanvas(id string) bool {
	return e.books[id]
}

// drawingHash is a hash of the drawing els shows, by the fingerprint of
// each element that is not deleted, in id order, without what the
// Obsidian plugin measures (unmeasured). The pages are left out: the
// plugin adds customData.pdfPageViewProps to a PDF page when it loads it
// (src/view/ExcalidrawView.ts, around line 393), which is no edit.
func drawingHash(els []excalidraw.Element) uint64 {
	fps := make([]string, 0, len(els))
	for _, el := range els {
		if el.Type.Known() && !el.IsDeleted && !strings.HasPrefix(el.ID, "page_") {
			fps = append(fps, fmt.Sprintf("%s %x", el.ID, unmeasured(el).Fingerprint()))
		}
	}
	slices.Sort(fps)
	h := fnv.New64a()
	for _, fp := range fps {
		h.Write([]byte(fp + "\n"))
	}
	return h.Sum64()
}

// unmeasured returns el without what the plugin works out again, with the
// Mac's fonts, for a text it loads (refreshTextDimensions, called from
// updateSceneTextElements in src/shared/ExcalidrawData.ts:1222-1251 and
// from restoreElements in src/view/ExcalidrawView.ts:8405-8408): its
// height; its width, unless it keeps a set width (autoResize off); the
// wrapped text, when it is wrapped (in a shape or at a set width); and in
// a shape its x and y. Each of these follows from what still counts:
// the text as typed (originalText), its font, size and alignment, its set
// width, and the shape it sits in, whose own box counts. So typing,
// restyling, moving a free text or a shape, or setting a width still
// changes the hash. Other elements come back as they are.
func unmeasured(el excalidraw.Element) excalidraw.Element {
	if el.Type != excalidraw.Text {
		return el
	}
	el.Height = 0
	if el.AutoResize || el.ContainerID != nil {
		el.Width = 0
	}
	if !el.AutoResize || el.ContainerID != nil {
		el.Text = ""
	}
	if el.ContainerID != nil {
		el.X, el.Y = 0, 0
	}
	return el
}

// ExportBook writes the canvas id of the book whose page notes are notes.
// A book without a noted page gets no file, unless the hub wrote one
// before: that one is written again, showing what is left. A changed file
// is first kept under another name or found unchanged (keepMacEdits).
func (e *exporter) ExportBook(id string, notes []*note.Note) (string, error) {
	for try := 0; ; try++ {
		if c, ok := e.unreadFile(id); ok {
			if err := e.keepMacEdits(c); err != nil {
				return "", err
			}
		}
		path, err := e.writeBook(id, notes)
		if !errors.Is(err, errUnread) || try == 2 {
			return path, err
		}
	}
}

// keepMacEdits takes care of a canvas file that changed since the hub
// wrote it. When it shows the drawing the hub wrote, it counts as the
// hub's again. When it shows another, it moves to a new name, which no
// note and no canvas holds. A file that is not the canvas's (it cannot be
// read, or names another note) is left where it is; the canvas then goes
// to the next of its names.
func (e *exporter) keepMacEdits(c fileChange) error {
	f, err := e.readBack(c)
	if f == nil || err != nil {
		return nil
	}
	els, _ := f.scene.DecodeElements()
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[c.id]
	if w != nil && w.Path == c.path && w.Meta == drawingHash(els) {
		same := *w
		same.Size, same.Mod = c.st.size, c.st.mod
		e.keep(c.id, &same)
		return nil
	}
	if err := (look{path: c.path, state: fileOurs, stamp: c.st}).unchanged(); err != nil {
		return nil // changed again: the next try looks again
	}
	base := strings.TrimSuffix(filepath.Base(c.path), e.ext())
	to := e.path(withSuffix(base, " (Mac edits "+time.Now().Format("2006-01-02 15.04.05")+")"))
	if err := os.Link(c.path, to); err != nil {
		return fmt.Errorf("keep the Mac edits of %s: %w", c.path, err)
	}
	if err := os.Remove(c.path); err != nil {
		return fmt.Errorf("keep the Mac edits of %s: %w", c.path, err)
	}
	log.Printf("export: %s changed on the Mac; kept it as %s and writing the book canvas again", c.path, to)
	return nil
}

// writeBook places, renders and writes the canvas; see ExportBook.
func (e *exporter) writeBook(id string, notes []*note.Note) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.books[id] = true
	if len(notes) == 0 {
		return "", errUpToDate
	}
	pages := note.BookPages(notes, e.allPages)
	if !slices.ContainsFunc(pages, func(p note.CanvasPage) bool { return len(p.Notes) > 0 }) && e.written[id] == nil {
		return "", errUpToDate
	}
	newest := slices.MaxFunc(notes, func(a, b *note.Note) int { return cmp.Compare(a.Kobodraw.Updated, b.Kobodraw.Updated) })
	book := newest.Kobodraw.Book
	name := canvasName(newest)
	want, previous := e.names.Assign(id, name)
	base, target, err := e.place(id, SafeName(name), want)
	if err != nil {
		return "", err
	}
	e.names.Claim(id, base)
	path := e.path(base)
	link := ""
	if e.obsidian {
		link = pdfLink(book)
	}
	c := note.BookCanvas(id, name, book, pages, link != "")
	drawn := c.Elements
	var data []byte
	var pictures []string
	if e.obsidian {
		files := e.canvasPictures(pages)
		for _, f := range files {
			pictures = append(pictures, f.ID)
		}
		if link != "" {
			for _, p := range pages {
				files = append(files, excalidraw.EmbeddedFile{ID: note.PageFileID(id, p.N), Raw: fmt.Sprintf("[[%s#page=%d]]", link, p.N)})
			}
		}
		// Written the plugin's way where it can be, so a save by the
		// plugin changes nothing drawingHash sees.
		excalidraw.MarkLegacyTextWrap(c.Elements)
		drawn = slices.Clone(c.Elements)
		excalidraw.RenameIDs(drawn, c.BlockIDs())
		data, err = c.Obsidian(target.parsed, note.ObsidianOptions{Files: files, Erased: erasedFrom(target.parsed, drawn), Compact: true})
	} else {
		docFiles := map[string]note.FileData{}
		for _, p := range pages {
			for _, n := range p.Notes {
				for fid, fd := range e.files.documentFiles(n) {
					docFiles[fid] = fd
				}
			}
		}
		pictures = slices.Sorted(func(yield func(string) bool) {
			for fid := range docFiles {
				if !yield(fid) {
					return
				}
			}
		})
		data, err = c.EncodeWithFiles(docFiles)
	}
	if err != nil {
		return "", err
	}
	if previous == "" && e.knows(id, path, target.stamp) {
		if have, err := os.ReadFile(path); err == nil && bytes.Equal(have, data) {
			return path, errUpToDate
		}
	}
	old := e.written[id]
	if err := store.WriteFileIf(path, data, target.unchanged); err != nil {
		return "", err
	}
	st, _ := statFile(path)
	e.keep(id, &written{Path: path, Size: st.size, Mod: st.mod, Meta: drawingHash(drawn), Files: fileList(pictures)})
	e.shown[id] = pictures
	if e.obsidian {
		e.cleanPictures()
	}
	// The file of the canvas's previous name goes when the hub wrote it
	// and it did not change since.
	if old != nil && old.Path != path && !sameFile(old.Path, path) {
		if now, ok := statFile(old.Path); ok && now == old.stamp() {
			if err := os.Remove(old.Path); err != nil && !errors.Is(err, fs.ErrNotExist) {
				log.Printf("export: remove old book canvas %s: %v", old.Path, err)
			}
		}
	}
	return path, nil
}

// canvasPictures writes the image files of the pictures of the pages'
// notes and returns their Embedded Files lines, each picture once. A
// picture whose image file cannot be written is left out.
func (e *exporter) canvasPictures(pages []note.CanvasPage) []excalidraw.EmbeddedFile {
	var out []excalidraw.EmbeddedFile
	done := map[string]bool{}
	for _, p := range pages {
		for _, n := range p.Notes {
			for _, fid := range n.FileIDs() {
				if done[fid] {
					continue
				}
				name, err := e.writePicture(n.ID(), fid)
				if err != nil {
					if !errors.Is(err, fs.ErrNotExist) {
						log.Printf("export picture %s of %s: %v", fid, n.ID(), err)
					}
					continue
				}
				done[fid] = true
				out = append(out, excalidraw.EmbeddedFile{ID: fid, Link: name})
			}
		}
	}
	return out
}

// erasedFrom returns the elements prev, the canvas file already there,
// shows that drawn, the new drawing, lacks, marked deleted, so the
// Obsidian plugin takes them out of a drawing it has open (see erased).
func erasedFrom(prev *excalidraw.ObsidianFile, drawn []excalidraw.Element) []excalidraw.Element {
	if prev == nil {
		return nil
	}
	b, err := prev.Scene()
	if err != nil {
		return nil
	}
	scene, err := excalidraw.ParseScene(b)
	if err != nil {
		return nil
	}
	keep := make(map[string]bool, len(drawn))
	for _, el := range drawn {
		keep[el.ID] = true
	}
	var out []excalidraw.Element
	for _, raw := range scene.Elements {
		// Only the few elements that go are read in full.
		var head struct {
			ID        string          `json:"id"`
			Type      excalidraw.Kind `json:"type"`
			IsDeleted bool            `json:"isDeleted"`
		}
		var el excalidraw.Element
		if json.Unmarshal(raw, &head) != nil || keep[head.ID] || head.IsDeleted || !head.Type.Known() || json.Unmarshal(raw, &el) != nil {
			continue
		}
		el.IsDeleted, el.Version, el.Updated = true, el.Version+1, el.Updated+1
		out = append(out, el)
	}
	return out
}

// saveCanvas writes the book canvas id from the page notes the hub holds,
// so it is always complete. The caller holds exportMu.
func (h *Hub) saveCanvas(id string) error {
	var notes []*note.Note
	for _, s := range h.store.List() {
		if s.Page == 0 {
			continue
		}
		if n, ok := h.store.Get(s.ID); ok && n.PageOf() != nil && canvasID(n) == id {
			notes = append(notes, n)
		}
	}
	path, err := h.exporter.ExportBook(id, notes)
	if errors.Is(err, errUpToDate) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("export book canvas %s: %w", id, err)
	}
	log.Printf("exported %s", path)
	return nil
}
