package hub

// The book canvas: one export file per book that the hub builds from the
// book's notes (note.BookCanvas): its own notes as free sheets on top, and
// below them its pages in one column with the notes written on and beside
// them, a flowing book's earlier layouts in further columns. The notes of
// a book get no export file of their own (bookFile).
//
// The canvas is read back, as a note's own file is: what the owner
// changes in it reaches the book's notes (bookread.go). Its record in
// <data-dir>/exported holds, besides what a note's record holds, the
// layout of the hub's last write (bookRecord): where each note lies and
// which part of the canvas belongs to which note. The ids of the canvas
// say which note each element is of (note.CanvasPrefix).
//
// A canvas written one way, by 0.14.0 book.8 and before, has a record
// with the hash of its drawing (drawingHash) instead. When its file
// changed and shows another drawing, a copy is kept as "<name> (Mac
// edits <time>)" before the hub writes the canvas over it; from then on
// it is read back. A save by the Obsidian plugin that changes nothing of
// the drawing is no edit (see TestBookCanvasSurvivesPluginSave).
//
// Hubs before one file per book wrote a book's own note as an ordinary,
// two way file, and its page notes into one canvas per layout. The first
// write of the book's canvas takes care of those files: see saveCanvas,
// handOver and retireOld.

import (
	"bytes"
	"cmp"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"io"
	"io/fs"
	"log"
	"maps"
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

// bookFile returns the id of the book canvas a note shows in, "" for a
// note of no book. This is the one place that decides which file a note
// is read back from: a note of no book has an export file of its own
// (readback.go); the notes of a book, its own notes and its page notes,
// show in the book's one canvas only, which is read back as a whole and
// split into edits of each note (bookread.go).
func bookFile(n *note.Note) string {
	if n.Kobodraw.Book == nil {
		return ""
	}
	return bookFileOf(n.Kobodraw.Book.Key())
}

// bookFileOf returns the id of the canvas of the book of key (Book.Key):
// canvasPrefix and a hash of the key.
func bookFileOf(key string) string {
	sum := sha256.Sum256([]byte("book file\x00" + key))
	return canvasPrefix + hex.EncodeToString(sum[:8])
}

// oldCanvasID returns the id hubs before one canvas per book (0.14.0 test
// lines) gave the canvas of a page note's book and layout, "<title>
// pages" or "<title> pages (layout 1a2b3c)"; see retireOld.
func oldCanvasID(n *note.Note) string {
	key := n.Kobodraw.Book.Key()
	if l := n.PageOf().Layout; l != "" {
		key += "\x00" + l
	}
	sum := sha256.Sum256([]byte(key))
	return canvasPrefix + hex.EncodeToString(sum[:8])
}

// bookName is the one place that decides the name of a book's canvas,
// from the notes of the book: the name of its own note (the oldest, when
// it has several), else the book's title, else its file name without the
// extension.
func bookName(notes []*note.Note) string {
	own, _ := splitBook(notes)
	if len(own) > 0 && strings.TrimSpace(own[0].Name()) != "" {
		return own[0].Name()
	}
	b := newestNote(notes).Kobodraw.Book
	if b.Title != "" {
		return b.Title
	}
	base := path.Base(b.File)
	return strings.TrimSuffix(base, path.Ext(base))
}

// newestNote returns the note last changed.
func newestNote(notes []*note.Note) *note.Note {
	return slices.MaxFunc(notes, func(a, b *note.Note) int { return cmp.Compare(a.Kobodraw.Updated, b.Kobodraw.Updated) })
}

// bookOf returns the book of its notes as the note last changed names it,
// with the link of the newest note that has one: a note from before the
// tablet kept links has none until the tablet saves it again.
func bookOf(notes []*note.Note) *note.Book {
	book := *newestNote(notes).Kobodraw.Book
	linked := slices.DeleteFunc(slices.Clone(notes), func(n *note.Note) bool { return n.Kobodraw.Book.Link == "" })
	if len(linked) > 0 {
		book.Link = newestNote(linked).Kobodraw.Book.Link
	}
	return &book
}

// splitBook splits the notes of one book into its own notes, oldest
// first, and its page notes by layout, the layout written in most
// recently first.
func splitBook(notes []*note.Note) (own []*note.Note, layouts [][]*note.Note) {
	byLayout := map[string][]*note.Note{}
	for _, n := range notes {
		if p := n.PageOf(); p != nil {
			byLayout[p.Layout] = append(byLayout[p.Layout], n)
		} else {
			own = append(own, n)
		}
	}
	oldestFirst(own)
	for _, ns := range byLayout {
		layouts = append(layouts, ns)
	}
	slices.SortFunc(layouts, func(a, b []*note.Note) int {
		return cmp.Or(cmp.Compare(newestNote(b).Kobodraw.Updated, newestNote(a).Kobodraw.Updated),
			cmp.Compare(a[0].PageOf().Layout, b[0].PageOf().Layout))
	})
	return own, layouts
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

// filePrint is the fingerprint of el without what the Obsidian plugin
// works out again on its own when it loads a drawing: what unmeasured
// leaves out, and the customData.legacyTextWrap it gives a shape that
// holds a text (see excalidraw.MarkLegacyTextWrap). Two copies with the
// same filePrint differ in nothing the owner changed.
func filePrint(el excalidraw.Element) uint64 {
	el = unmeasured(el)
	var custom map[string]any
	if json.Unmarshal(el.CustomData, &custom) == nil && custom["legacyTextWrap"] == true {
		delete(custom, "legacyTextWrap")
		el.CustomData = nil
		if len(custom) > 0 {
			el.CustomData, _ = json.Marshal(custom)
		}
	}
	return el.Fingerprint()
}

// ExportBook writes the canvas id of the book whose notes are notes: its
// own notes and its page notes. A book with neither an own note nor a
// noted page gets no file, unless the hub wrote one before: that one is
// written again, showing what is left. The files of the book's canvases
// from before one canvas per book go first (retireOld). A file changed
// since the hub wrote or read it is read first (takeBookEdits) and
// ExportBook returns errUnread; one written one way, which cannot be read
// back, is kept as a copy first when its drawing changed (keepMacEdits).
func (e *exporter) ExportBook(id string, notes []*note.Note) (string, error) {
	e.retireOld(notes)
	if c, ok := e.unreadFile(id); ok {
		if e.twoWay(id) {
			e.mu.Lock()
			e.behind[id] = true
			e.mu.Unlock()
			return "", errUnread
		}
		if err := e.keepMacEdits(c); err != nil {
			return "", err
		}
	}
	return e.writeBook(id, notes)
}

// twoWay reports whether the hub can read back the canvas id's file: it
// wrote it with the canvas's layout and knows its elements (see
// takeBookEdits). A canvas written one way, by 0.14.0 book.8 and before,
// or a file handed over to it (handOver) is not, until the hub writes it.
func (e *exporter) twoWay(id string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[id]
	return w != nil && w.Els != nil && w.Book != nil
}

// keepMacEdits takes care of a canvas file written one way that changed
// since the hub wrote it. When it shows another drawing than the one the
// hub wrote, a copy of it is kept under a new name, which no note and no
// canvas holds; either way it counts as the hub's again, so the hub
// writes the canvas over it, keeping its properties and the owner's text
// in it. A file that is not the canvas's (it cannot be read, or names
// another note) is left where it is; the canvas then goes to the next of
// its names.
func (e *exporter) keepMacEdits(c fileChange) error {
	f, err := e.readBack(c)
	if f == nil || err != nil {
		return nil
	}
	els, _ := f.scene.DecodeElements()
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[c.id]
	if w == nil || w.Path != c.path {
		return nil
	}
	if err := (look{path: c.path, state: fileOurs, stamp: c.st}).unchanged(); err != nil {
		return nil // changed again: the next try looks again
	}
	if w.Meta != drawingHash(els) {
		to, err := e.keepCopy(c.path)
		if err != nil {
			return err
		}
		log.Printf("export: %s changed on the Mac; kept a copy as %s", c.path, to)
	}
	same := *w
	same.Size, same.Mod = c.st.size, c.st.mod
	e.keep(c.id, &same)
	return nil
}

// keepCopy keeps the file at path as it is under "<its name> (Mac edits
// <time>)", which no note and no canvas holds, and returns the new path.
// It is a second name of the same file (the hub writes a file anew,
// store.WriteFileIf, never into it, so the copy stays as it is), or a
// copy of its bytes where the file system has no hard links (a network
// share, some synced folders).
func (e *exporter) keepCopy(path string) (string, error) {
	to := e.macEditsPath(path)
	if err := linkFile(path, to); err != nil {
		if err := copyNew(path, to); err != nil {
			return "", fmt.Errorf("keep the Mac edits of %s: %w", path, err)
		}
	}
	return to, nil
}

// linkFile gives a file a second name; tests make it fail.
var linkFile = os.Link

// copyNew copies the file at from to to, which must not exist yet.
func copyNew(from, to string) error {
	src, err := os.Open(from)
	if err != nil {
		return err
	}
	defer src.Close()
	dst, err := os.OpenFile(to, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(dst, src); err != nil {
		dst.Close()
		os.Remove(to)
		return err
	}
	if err := dst.Close(); err != nil {
		os.Remove(to)
		return err
	}
	return nil
}

// moveAside moves the file at path to "<its name> (Mac edits <time>)",
// which no note and no canvas holds, and returns the new path.
func (e *exporter) moveAside(path string) (string, error) {
	to := e.macEditsPath(path)
	if _, err := os.Lstat(to); err == nil {
		return "", fmt.Errorf("keep the Mac edits of %s: %s is there already", path, to)
	}
	if err := os.Rename(path, to); err != nil {
		return "", fmt.Errorf("keep the Mac edits of %s: %w", path, err)
	}
	return to, nil
}

// macEditsPath is where keepCopy and moveAside keep the file at path.
func (e *exporter) macEditsPath(path string) string {
	base := strings.TrimSuffix(filepath.Base(path), e.ext())
	return e.path(withSuffix(base, " (Mac edits "+time.Now().Format("2006-01-02 15.04.05")+")"))
}

// retireOld takes care of the files hubs before one canvas per book wrote
// for the book's page notes, one per layout, each with a record under its
// own id (oldCanvasID). A file that is provably the hub's own output, its
// drawing as the hub wrote it (its stamp or drawingHash is the record's)
// and no text of the owner's beside it (note.HubText), is removed. Any
// other is kept as "<name> (Mac edits <time>)", which the hub never
// touches again. A file that is not that canvas's or cannot be read stays
// where it is. The record goes, so this happens once. A file the hub has
// no record of is not known to be the hub's and is left alone.
func (e *exporter) retireOld(notes []*note.Note) {
	old := map[string]*written{}
	e.mu.Lock()
	for _, n := range notes {
		if n.PageOf() != nil {
			if id := oldCanvasID(n); e.written[id] != nil {
				old[id], e.books[id] = e.written[id], true
			}
		}
	}
	e.mu.Unlock()
	if len(old) == 0 {
		return
	}
	shape := note.New("", "", 0)
	shape.Kobodraw.Book = newestNote(notes).Kobodraw.Book
	for id, w := range old {
		e.retire(id, w, shape, false)
		e.mu.Lock()
		e.forget(id)
		e.mu.Unlock()
	}
}

// retirePage takes care of the export file the page note n has of its own.
// Hubs before 0.23.1 wrote one when strokes on a new page came before the
// page's note (see save). It goes as the files in retireOld do; the book's
// file shows all of the note.
func (e *exporter) retirePage(n *note.Note) {
	id := n.ID()
	e.mu.Lock()
	w := e.written[id]
	e.mu.Unlock()
	if w == nil {
		return
	}
	e.retire(id, w, note.New("", "", n.Kobodraw.Created), e.dailyLink)
	e.mu.Lock()
	defer e.mu.Unlock()
	e.names.Drop(id)
	e.forget(id)
}

// retire removes or keeps the old file of record w; see retireOld. shape is
// a note with the links a new file of that kind starts with, daily whether
// the link to the daily note is one of them.
func (e *exporter) retire(id string, w *written, shape *note.Note, daily bool) {
	st, ok := statFile(w.Path)
	if !ok {
		return
	}
	f, err := e.readBack(fileChange{id: id, path: w.Path, st: st})
	if f == nil || err != nil {
		log.Printf("export: kept %s, an old file of a book, as it is: %v", w.Path, cmp.Or(err, errUnread))
		return
	}
	els, _ := f.scene.DecodeElements()
	if (st == w.stamp() || drawingHash(els) == w.Meta) && (f.md == nil || shape.HubText(f.md, daily)) {
		if err := os.Remove(w.Path); err != nil {
			log.Printf("export: remove %s: %v", w.Path, err)
			return
		}
		log.Printf("export: removed %s: the book's one file holds all of it now", w.Path)
		return
	}
	to, err := e.moveAside(w.Path)
	if err != nil {
		log.Printf("export: %v", err)
		return
	}
	log.Printf("export: %s, an old file of a book, holds edits made on the Mac; kept it as %s", w.Path, to)
}

// handOver gives the canvas id the export file one of its book's own
// notes, noteID, had as an ordinary note (from hubs before one file per
// book, or before the note got its book), once its Mac edits are read
// (saveCanvas). When the book has no file yet and the note's file is as
// the hub last wrote or read it, holding the note's drawing, the canvas
// is written into it, keeping its name, its properties and the owner's
// text in it (see adopts). Otherwise the file stays as it is, for the
// owner to keep or delete: it is the note's as it was and is never read
// again. The note's record and name go either way.
func (e *exporter) handOver(id, noteID string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.names.Drop(noteID)
	w := e.written[noteID]
	if w == nil {
		return
	}
	if st, ok := statFile(w.Path); ok {
		if e.written[id] == nil && w.Els != nil && st == w.stamp() {
			e.keep(id, &written{Path: w.Path, Size: w.Size, Mod: w.Mod, Files: w.Files})
			log.Printf("export: %s becomes the book's one file", w.Path)
		} else {
			log.Printf("export: kept %s as it is: the book's notes are in the book's one file now", w.Path)
		}
	}
	e.forget(noteID)
}

// adopts reports whether the canvas id takes the file at path, which names
// the note other, as its own: the file of one of its book's own notes,
// handed over (handOver). The caller holds mu.
func (e *exporter) adopts(id, other, path string) bool {
	w := e.written[id]
	return e.ownNotes[other] == id && w != nil && w.Path == path
}

// bookRender is a book's canvas as the hub would write it now.
type bookRender struct {
	// canvas is the drawing, in its own ids (before the block ids of an
	// Obsidian file) and in Obsidian marked as the plugin would mark it.
	canvas *note.Note
	layout *note.BookLayout
	// links link the pictures of the pages to the book's PDF.
	links []excalidraw.EmbeddedFile
	// shown are the notes the canvas shows ink of.
	shown []*note.Note
	name  string
}

// renderBook lays out the canvas id from the notes of its book (see
// note.BookCanvas). The caller holds mu.
func (e *exporter) renderBook(id string, notes []*note.Note) bookRender {
	own, layouts := splitBook(notes)
	r := bookRender{shown: slices.Clone(own), name: bookName(notes)}
	var columns []note.CanvasColumn
	for _, ns := range layouts {
		var pages []note.CanvasPage
		for _, p := range note.BookPages(ns, e.allPages, own...) {
			p.Picture = e.pagePicture(p.Notes)
			p.Anchor = note.PageAnchor(p.Notes)
			// A page of a flowing book comes with its picture: until that
			// is here only ink shows without it, never an empty page.
			if ns[0].PageOf().Layout != "" && p.Picture == "" && !e.allPages && !p.Noted() {
				continue
			}
			r.shown = append(r.shown, p.Notes...)
			pages = append(pages, p)
		}
		if len(pages) > 0 {
			columns = append(columns, note.CanvasColumn{Layout: ns[0].PageOf().Layout, Pages: pages})
		}
	}
	book := bookOf(notes)
	link := ""
	if e.obsidian {
		link = pdfLink(book)
	}
	r.canvas, r.layout, r.links = note.BookCanvas(id, r.name, book, own, columns, link)
	if e.obsidian {
		// Written the plugin's way where it can be, so a save by the
		// plugin changes nothing drawingHash sees.
		excalidraw.MarkLegacyTextWrap(r.canvas.Elements)
	}
	return r
}

// pagePicture returns the picture of a page that its notes name
// (Page.Picture) and the hub holds the bytes of, the first such; "" for
// none, and a page with ink shows as an outline until its bytes arrive (see
// storeFile).
func (e *exporter) pagePicture(notes []*note.Note) string {
	for _, n := range notes {
		if pic := n.PageOf().Picture; pic != "" && e.files != nil && e.files.has(n.ID(), pic) {
			return pic
		}
	}
	return ""
}

// bookDeleted returns the ids the notes list as deleted, as their book's
// canvas names them (note.CanvasPrefix), with the time of each deletion.
func bookDeleted(notes []*note.Note) map[string]int64 {
	out := map[string]int64{}
	for _, n := range notes {
		for id, at := range n.Kobodraw.Deleted {
			out[note.CanvasPrefix(n.ID())+id] = at
		}
	}
	return out
}

// writeBook places, renders and writes the canvas; see ExportBook. A
// canvas whose name changed takes the properties and the owner's text of
// its file under the old name along, as a note's file does. The record
// keeps what the file holds and the canvas's layout, so the file can be
// read back (takeBookEdits).
func (e *exporter) writeBook(id string, notes []*note.Note) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.books[id] = true
	delete(e.behind, id) // written now, found up to date, or failed (tried again)
	if len(notes) == 0 {
		return "", errUpToDate
	}
	r := e.renderBook(id, notes)
	if len(r.shown) == 0 && e.written[id] == nil {
		return "", errUpToDate
	}
	own, _ := splitBook(notes)
	for _, n := range own {
		e.ownNotes[n.ID()] = id
	}
	c := r.canvas
	e.keepGiven(id)
	want, previous := e.names.Assign(id, r.name)
	base, target, err := e.place(id, SafeName(r.name), want)
	if err != nil {
		return "", err
	}
	e.names.Claim(id, base)
	path := e.path(base)
	old := e.written[id]
	moved := old != nil && old.Path != path && !sameFile(old.Path, path)
	prev := target.parsed
	if moved && prev == nil && e.obsidian {
		if l := e.inspect(old.Path, id); l.state == fileOurs && e.knows(id, l.path, l.stamp) {
			prev = l.parsed
		}
	}
	var data []byte
	var pictures []string
	if e.obsidian {
		pics := e.canvasPictures(r.shown)
		for _, f := range pics {
			pictures = append(pictures, f.ID)
		}
		drawn := slices.Clone(c.Elements)
		excalidraw.RenameIDs(drawn, c.BlockIDs())
		data, err = c.Obsidian(prev, note.ObsidianOptions{Files: slices.Concat(pics, r.links), Erased: erasedFrom(prev, drawn), Compact: true})
	} else {
		docFiles := map[string]note.FileData{}
		for _, n := range r.shown {
			for fid, fd := range e.files.documentFiles(n) {
				docFiles[fid] = fd
			}
		}
		pictures = slices.Sorted(maps.Keys(docFiles))
		data, err = c.EncodeWithFiles(docFiles)
	}
	if err != nil {
		return "", err
	}
	if previous == "" && e.knows(id, path, target.stamp) && e.written[id].Book != nil {
		if have, err := os.ReadFile(path); err == nil && bytes.Equal(have, data) {
			return path, errUpToDate
		}
	}
	if err := store.WriteFileIf(path, data, target.unchanged); err != nil {
		return "", err
	}
	// Recorded with the deletions of its notes, so the record keeps the
	// copies of what they deleted, as a note's does (see fileEdits).
	c.Kobodraw.Deleted = bookDeleted(notes)
	e.wrote(c, path, pictures, r.layout)
	// The file of the canvas's previous name goes when the hub wrote it
	// and it did not change since.
	if moved {
		if now, ok := statFile(old.Path); ok && now == old.stamp() {
			if err := os.Remove(old.Path); err != nil && !errors.Is(err, fs.ErrNotExist) {
				log.Printf("export: remove old book canvas %s: %v", old.Path, err)
			}
		}
	}
	return path, nil
}

// canvasPictures writes the image files of the pictures of the notes a
// canvas shows and returns their Embedded Files lines, each picture once.
// A picture whose image file cannot be written is left out.
func (e *exporter) canvasPictures(notes []*note.Note) []excalidraw.EmbeddedFile {
	var out []excalidraw.EmbeddedFile
	done := map[string]bool{}
	for _, n := range notes {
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

// saveCanvas writes the book canvas id from the notes of the book the hub
// holds, so it is always complete. A note of the book that had an export
// file of its own, read back (from older hubs), has what the Mac changed
// there and the hub has not read yet taken in first, by the rules of that
// file. Then the file of an own note goes to the canvas (handOver) and that
// of a page note goes (retirePage). So no edit made there is lost. The
// caller holds exportMu.
func (h *Hub) saveCanvas(id string) error {
	var notes []*note.Note
	for _, s := range h.store.List() {
		if s.Book == "" || bookFileOf(s.Book) != id {
			continue
		}
		n, ok := h.store.Get(s.ID)
		if !ok {
			continue
		}
		if c, unread := h.exporter.unreadFile(n.ID()); unread {
			h.takeEdits(c, true)
			if _, unread := h.exporter.unreadFile(n.ID()); unread {
				return fmt.Errorf("export book canvas %s: %s is read first", id, c.path)
			}
			n, _ = h.store.Get(s.ID)
		}
		if n.PageOf() == nil {
			h.exporter.handOver(id, n.ID())
		} else {
			h.exporter.retirePage(n)
		}
		notes = append(notes, n)
	}
	path, err := h.exporter.ExportBook(id, notes)
	if errors.Is(err, errUpToDate) || errors.Is(err, errUnread) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("export book canvas %s: %w", id, err)
	}
	log.Printf("exported %s", path)
	return nil
}
