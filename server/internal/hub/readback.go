package hub

// Edits made on the Mac in a note's own export file, in Obsidian or in any
// Excalidraw that opens the file, reach the note and the tablets. Only
// notes of no book have such a file (bookFile); the canvas of a book is
// read back by the same rules and split into its notes (bookread.go).
//
// The exporter keeps, per note, what it knows of the note's own export
// file (written): its path, its size and time when the hub last wrote or
// read it, and the fingerprint of each element it held then. Once per
// quiet time (a second) the hub looks at each note's file with stat. A file
// whose stamp is not the known one and that stays the same for one more
// look is read. What the user changed against the known copy is applied
// as Mac edits (applyMacEdit), the way edits on the live page are, so
// tablets and viewers get the usual update and delete lines. The file is
// not written back for changes that came from it: only when the note
// holds something the file does not (see written.behind).
//
// An app may save a copy of the file it read before the hub's last write:
// the Obsidian plugin saving at the moment the hub writes, or excalidraw.com,
// which never reads the file again. So the Mac only changes what it saw.
// The record keeps every copy of each element the file held (its
// fingerprint) with the generation, the number of the hub's write, it came
// into the file in. A copy the file held before is not a change. An element
// the file lacks is deleted only when the file shows the copy of it that
// the note holds: some element of the file is a copy that came in at that
// copy's generation or later. A deletion missed is safe, ink lost is not.
//
// The records live in <data-dir>/exported, so edits made while the hub
// was off are read at the next start, deletions included, before the hub
// writes any export file. A note without
// a record (a file from an older hub) takes the file's new and changed
// elements, the later updated time winning, and no deletions.

import (
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"io/fs"
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// errNotTheNotes says an export file names another note than its own.
var errNotTheNotes = errors.New("it is not the note's file")

// maxExportFile is the largest export file the hub reads back. An Obsidian
// file is a bit more than twice as big as the note, as each number of a point
// has a line of its own, and a book's canvas holds many notes.
const maxExportFile = 4 * maxLine

// written is what the hub knows of a note's own export file.
type written struct {
	Path string `json:"path"`
	Size int64  `json:"size"`
	Mod  int64  `json:"mod"`
	// Meta is metaHash of the note as the file shows it.
	Meta uint64 `json:"meta"`
	// Els holds the fingerprint of each element the file held, by id,
	// when the hub last wrote or read it, of the types a note can hold.
	// Nil when the file is not known to hold the note's drawing.
	Els map[string]uint64 `json:"els"`
	// Gen counts the hub's writes of the file. First is the generation
	// of its first write the record knows, 0 when the file was written
	// before (by a hub without generations): every app's copy comes from
	// that write or a later one.
	Gen   int64 `json:"gen"`
	First int64 `json:"first"`
	// Copies holds, by element id, the copies of the element the file
	// held (fingerprints) with the generation each came into the file
	// in: the hub's write, or for a copy made on the Mac, the newest
	// write the file showed when the hub read it (see fileEdits). The
	// newest maxCopies of each element are kept, of the elements of the
	// note and the ones it deleted.
	Copies map[string]map[uint64]int64 `json:"copies"`
	// Files holds the file ids of the pictures the file shows, so the
	// picture files it links are kept (see CleanPictures), also while the
	// file is behind the note. Nil when the hub does not know what the
	// file links: a record kept by 0.12.4, which had no list, or one of a
	// file the hub could not read or has not read yet. Such a file may
	// link any picture.
	Files []string `json:"files"`
	// Book is the layout of a book's canvas as the hub last wrote it,
	// nil for a note's file and for a canvas written one way (by 0.14.0
	// book.8 and before), whose drawing the hub never read back.
	Book *bookRecord `json:"book,omitempty"`
	// Named is the safe name of the note when the owner gave the file
	// another name (see namer.given), "" otherwise.
	Named string `json:"named,omitempty"`
	// Gone is when the hub deleted the notes of the file, since the owner
	// took it out of the export folder, 0 otherwise; see deletions.go.
	Gone int64 `json:"gone,omitempty"`
	// Words are the words of the handwriting the hub wrote into the file
	// (words.go).
	Words string `json:"words,omitempty"`
}

// bookRecord is what the record of a book's canvas knows of its layout:
// the layout of the hub's last write, and the generation of the write
// that last moved each note (Gens, by note id). A file that shows an
// older generation shows that note where it lay before.
type bookRecord struct {
	Layout note.BookLayout  `json:"layout"`
	Gens   map[string]int64 `json:"gens"`
}

// next returns the record of layout written as generation gen after b.
func (b *bookRecord) next(layout *note.BookLayout, gen int64) *bookRecord {
	out := &bookRecord{Layout: *layout, Gens: map[string]int64{}}
	for id, o := range layout.Notes {
		out.Gens[id] = gen
		if old, ok := b.layout().Notes[id]; ok && old == o {
			out.Gens[id] = b.Gens[id]
		}
	}
	return out
}

// layout returns the record's layout, an empty one without a record.
func (b *bookRecord) layout() note.BookLayout {
	if b == nil {
		return note.BookLayout{}
	}
	return b.Layout
}

// fileList is ids as a record lists them: never nil, since nil says the
// record does not know.
func fileList(ids []string) []string {
	if ids == nil {
		return []string{}
	}
	return ids
}

// maxCopies is how many copies of an element a record keeps.
const maxCopies = 4

// gen returns the generation the copy fp of element id came into the file
// in; false when the file never held it as far as the hub knows.
func (w *written) gen(id string, fp uint64) (int64, bool) {
	if w == nil {
		return 0, false
	}
	g, ok := w.Copies[id][fp]
	return g, ok
}

// els returns the fingerprints of the elements the file held, nil without
// a record.
func (w *written) els() map[string]uint64 {
	if w == nil {
		return nil
	}
	return w.Els
}

// withCopies returns the record's copies with those of els added at gen,
// leaving the record as it is. A copy comes in when the file did not hold
// it just before (before) or the record does not know it; a copy known
// keeps its generation otherwise. keep, when set, says which elements'
// copies to keep at all.
func (w *written) withCopies(els, before map[string]uint64, gen int64, keep func(id string) bool) map[string]map[uint64]int64 {
	out := map[string]map[uint64]int64{}
	if w != nil {
		for id, copies := range w.Copies {
			if keep == nil || keep(id) {
				out[id] = copies
			}
		}
	}
	for id, fp := range els {
		if _, known := out[id][fp]; known && before[id] == fp {
			continue
		}
		copies := maps.Clone(out[id])
		if copies == nil {
			copies = map[uint64]int64{}
		}
		copies[fp] = gen
		for len(copies) > maxCopies {
			oldest := fp
			for c, g := range copies {
				if g < copies[oldest] {
					oldest = c
				}
			}
			delete(copies, oldest)
		}
		out[id] = copies
	}
	return out
}

func (w *written) stamp() stamp { return stamp{size: w.Size, mod: w.Mod} }

// book returns the record's book layout, nil without a record.
func (w *written) book() *bookRecord {
	if w == nil {
		return nil
	}
	return w.Book
}

// behind reports whether the note's export file, as far as the hub knows
// it, differs from the note: in the name, view or kobodraw block, or in
// an element either holds and the other lacks or holds otherwise. Element
// order does not count.
func (w *written) behind(n *note.Note) bool {
	return w.Meta != metaHash(n) || !w.shows(n)
}

// shows reports whether the file, as far as the hub knows it, holds the
// elements of the note and no others.
func (w *written) shows(n *note.Note) bool {
	if w.Els == nil || len(w.Els) != len(n.Elements) {
		return false
	}
	for _, el := range n.Elements {
		if fp, ok := w.Els[el.ID]; !ok || fp != el.Fingerprint() {
			return false
		}
	}
	return true
}

// metaHash is a hash of what a note's export file shows besides its
// elements: the name, the view and the kobodraw block without its list of
// deleted ids.
func metaHash(n *note.Note) uint64 {
	k := n.Kobodraw
	k.Deleted = nil
	b, _ := json.Marshal(struct {
		A note.AppState
		K note.Meta
	}{n.AppState, k})
	h := fnv.New64a()
	h.Write(b)
	return h.Sum64()
}

// fingerprints returns the fingerprint of each element, by id.
func fingerprints(els []excalidraw.Element) map[string]uint64 {
	out := make(map[string]uint64, len(els))
	for _, el := range els {
		out[el.ID] = el.Fingerprint()
	}
	return out
}

// loadState reads the records earlier runs kept in dir and keeps them
// there from now on. Records of files outside the export folder, from a
// run with another -export, are left out. So are those of files that went
// with the whole folder, which the owner renamed or deleted: that deletes no
// note, and all are written again.
func (e *exporter) loadState(dir string) error {
	if err := os.MkdirAll(dir, store.PrivateDir); err != nil {
		return err
	}
	e.stateDir = dir
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	lost := 0
	for _, ent := range entries {
		id, ok := strings.CutSuffix(ent.Name(), ".json")
		if !ok || !excalidraw.ValidID(id) {
			continue
		}
		b, err := os.ReadFile(filepath.Join(dir, ent.Name()))
		var w written
		if err != nil || json.Unmarshal(b, &w) != nil {
			continue
		}
		if _, in := e.within(w.Path); !in {
			continue
		}
		if e.remade && w.Gone == 0 {
			lost++
			e.forget(id)
			continue
		}
		e.written[id] = &w
	}
	if lost > 0 {
		log.Printf("export: %s was gone with the files of %d notes and books; writing them again. If you renamed the folder, start the hub with -export and its new name", e.dir, lost)
	}
	return nil
}

// keep sets the record of a note and saves it. The caller holds mu.
func (e *exporter) keep(id string, w *written) {
	e.written[id] = w
	if e.stateDir == "" {
		return
	}
	b, err := json.Marshal(w)
	if err == nil {
		err = store.WriteFileMode(filepath.Join(e.stateDir, id+".json"), b, store.PrivateFile)
	}
	if err != nil {
		log.Printf("export: keep the record of %s: %v", w.Path, err)
	}
}

// forget drops the record of a file the hub no longer looks after. The
// caller holds mu.
func (e *exporter) forget(id string) {
	delete(e.written, id)
	delete(e.seen, id)
	if e.stateDir == "" {
		return
	}
	if err := os.Remove(filepath.Join(e.stateDir, id+".json")); err != nil && !errors.Is(err, fs.ErrNotExist) {
		log.Printf("export: forget the record of %s: %v", id, err)
	}
}

// wrote records the file the hub just wrote for the note, as the next
// generation, linking the pictures files. For a book's canvas n is the
// canvas as written and layout its layout. The caller holds mu.
func (e *exporter) wrote(n *note.Note, path string, files []string, layout *note.BookLayout) {
	st, _ := statFile(path)
	prev := e.written[n.ID()]
	if prev != nil && prev.Path != path {
		prev = nil
	}
	if prev != nil && prev.Copies == nil {
		// A record from a hub before generations: the file held its
		// elements before the first one.
		old := *prev
		old.Copies = prev.withCopies(prev.Els, nil, prev.Gen, nil)
		prev = &old
	}
	w := &written{Path: path, Size: st.size, Mod: st.mod, Meta: metaHash(n), Els: fingerprints(n.Elements), Gen: 1, First: 1,
		Files: fileList(files), Words: n.Words}
	if prev != nil {
		w.Gen, w.First, w.Named = prev.Gen+1, prev.First, prev.Named
	}
	if layout != nil {
		w.Book = prev.book().next(layout, w.Gen)
	}
	w.Copies = prev.withCopies(w.Els, prev.els(), w.Gen, func(id string) bool {
		_, held := w.Els[id]
		_, deleted := n.Kobodraw.Deleted[id]
		return held || deleted
	})
	e.keep(n.ID(), w)
}

// read records a file the hub read for the note: its stamp and, when it
// held the note's drawing, its elements and pictures (nil otherwise: what
// it links is not known). Copies the record does not know came in at
// seen, the newest generation the file showed (see fileEdits). A file the
// hub did not write takes meta.
func (e *exporter) read(id, path string, st stamp, els []excalidraw.Element, meta uint64, seen int64) {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := written{Path: path, Meta: meta}
	old := e.written[id]
	if old != nil && old.Path == path {
		if old.Meta != 0 {
			w.Meta = old.Meta
		}
		w.Gen, w.First, w.Book, w.Named, w.Words = old.Gen, old.First, old.Book, old.Named, old.Words
	} else {
		old = nil
	}
	w.Size, w.Mod = st.size, st.mod
	if els != nil {
		w.Els, w.Files = fingerprints(els), fileList(excalidraw.FileIDs(els))
	}
	w.Copies = old.withCopies(w.Els, w.Els, seen, nil)
	e.keep(id, &w)
}

// known returns the record of the note's file at path, nil when the hub
// has none. A record is never changed once kept, so it may be read
// without mu.
func (e *exporter) known(id, path string) *written {
	e.mu.Lock()
	defer e.mu.Unlock()
	if w := e.written[id]; w != nil && w.Path == path {
		return w
	}
	return nil
}

// ours reports whether path is the file the hub wrote or read as the
// note's drawing, or wrote as the book canvas id. The caller holds mu.
func (e *exporter) ours(id, path string) bool {
	w := e.written[id]
	return w != nil && w.Path == path && (w.Els != nil || e.isCanvas(id))
}

// watched returns the note's own export file: the one it has a record of,
// else the one its name gives. The caller holds mu.
func (e *exporter) watched(id string) (string, bool) {
	if w := e.written[id]; w != nil {
		return w.Path, true
	}
	base, ok := e.names.byID[id]
	return e.path(base), ok
}

// knows reports whether the file at path, with the stamp st, is the
// note's file as the hub last wrote or read it: the same path, or another
// name of the same file, as two names that differ only in case are on
// macOS. The caller holds mu.
func (e *exporter) knows(id, path string, st stamp) bool {
	w := e.written[id]
	return w != nil && w.stamp() == st && (w.Path == path || sameFile(w.Path, path))
}

// unread returns the note's export file when it is not as the hub last
// wrote or read it. The hub reads it before it writes the note there.
// The caller holds mu.
func (e *exporter) unread(id string) (fileChange, bool) {
	path, ok := e.watched(id)
	if !ok {
		return fileChange{}, false
	}
	st, ok := statFile(path)
	if !ok || e.knows(id, path, st) {
		return fileChange{}, false
	}
	return fileChange{id: id, path: path, st: st}, true
}

// unreadFile is unread for a caller that does not hold mu.
func (e *exporter) unreadFile(id string) (fileChange, bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.unread(id)
}

// upToDate reports whether the file at path holds everything the note
// holds, unchanged since the hub last wrote or read it. The caller holds
// mu.
func (e *exporter) upToDate(n *note.Note, path string) bool {
	w := e.written[n.ID()]
	if w == nil || w.Path != path {
		return false
	}
	st, ok := statFile(path)
	return ok && st == w.stamp() && !w.behind(n) && w.Words == n.Words
}

// fellBehind reports whether the note's export file, which held the
// note's drawing when the hub last wrote or read it, lacks something the
// note holds now, or is gone while the note is not: its export failed or
// was cut short, or its handwriting was read, or is not to be read any more.
func (e *exporter) fellBehind(n *note.Note) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[n.ID()]
	return w != nil && w.Els != nil && (w.Gone != 0 || w.behind(n) || w.Words != e.words.in(n))
}

// stale reports whether the note holds something its export file does not.
func (e *exporter) stale(n *note.Note) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[n.ID()]
	return w == nil || w.behind(n)
}

// fileChange is a note's export file that changed since the hub last
// wrote or read it.
type fileChange struct {
	id, path string
	st       stamp
}

// changed looks at the export file of every note and returns the ones
// whose stamp is not the known one. Unless all is set, only the ones whose
// stamp stayed the same since the last look, so a file that is still
// being saved is not read yet.
func (e *exporter) changed(all bool) []fileChange {
	e.mu.Lock()
	defer e.mu.Unlock()
	var out []fileChange
	for id := range e.names.byID {
		c, ok := e.unread(id)
		if !ok {
			delete(e.seen, id)
			continue
		}
		if last, ok := e.seen[id]; all || (ok && last == c.st) {
			delete(e.seen, id)
			out = append(out, c)
			continue
		}
		e.seen[id] = c.st
	}
	return out
}

// folders returns the export folder and the folders in it that hold export
// files.
func (e *exporter) folders() []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	dirs := map[string]bool{e.dir: true}
	for _, w := range e.written {
		dirs[filepath.Dir(w.Path)] = true
	}
	return slices.Collect(maps.Keys(dirs))
}

// unsure reports whether a file changed or is missing and was not looked at
// often enough yet to take that as final (changed, gone, returned).
func (e *exporter) unsure() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return len(e.seen) > 0 || len(e.missing) > 0
}

// exportFile is a note's export file read back.
type exportFile struct {
	fileChange
	scene *excalidraw.Scene
	// md is the parsed .excalidraw.md file, nil for a .excalidraw file.
	md *excalidraw.ObsidianFile
	// vault finds the files its pictures link; made when first needed.
	vault *vault
	// all holds the scene's elements once decoded (see decoded), failed
	// how many could not be.
	all    []excalidraw.Element
	failed int
	done   bool
}

// decoded returns a copy of the scene's elements and how many could not
// be decoded, decoding them once: a book's canvas is big.
func (f *exportFile) decoded() ([]excalidraw.Element, int) {
	if !f.done {
		f.all, f.failed = f.scene.DecodeElements()
		f.done = true
	}
	return slices.Clone(f.all), f.failed
}

// readBack reads a changed export file of a note. It returns nil and no
// error when the file changed again while it was read. It fails when the
// file is not the note's own any more or holds no drawing it can read. A
// .excalidraw file whose kobodraw block an app dropped is the note's when
// the hub wrote it there; a book's canvas takes the file handed over to it
// (adopts).
func (e *exporter) readBack(c fileChange) (*exportFile, error) {
	b, err := readRegular(c.path, maxExportFile)
	if err != nil {
		return nil, err
	}
	if st, ok := statFile(c.path); !ok || st != c.st {
		return nil, nil
	}
	f := &exportFile{fileChange: c}
	scene, owner := b, ""
	if strings.HasSuffix(c.path, ".excalidraw.md") {
		if f.md, err = excalidraw.ParseObsidian(b); err != nil {
			return nil, err
		}
		owner = f.md.NoteID()
		if scene, err = f.md.Scene(); err != nil {
			return nil, err
		}
	}
	if f.scene, err = excalidraw.ParseScene(scene); err != nil {
		return nil, err
	}
	e.mu.Lock()
	if f.md == nil {
		owner = f.scene.NoteID()
		if owner == "" && e.ours(c.id, c.path) {
			owner = c.id
		}
	}
	adopted := owner != "" && e.adopts(c.id, owner, c.path)
	e.mu.Unlock()
	if owner != c.id && !adopted {
		return nil, errNotTheNotes
	}
	return f, nil
}

// elements returns the file's elements in the note's ids: els without the
// ones the file marks deleted, which come in marked (the Obsidian plugin keeps an element deleted in the drawing
// in the file until the drawing is opened again). In a .excalidraw.md
// file texts have their block ids, which are mapped back (see noteIDs).
// left says what of the file cannot be read, "" when nothing.
func (f *exportFile) elements(n *note.Note, base map[string]uint64) (els, marked []excalidraw.Element, left string) {
	all, failed := f.decoded()
	if f.md != nil {
		excalidraw.RenameIDs(all, noteIDs(n, base))
	}
	for _, el := range all {
		if el.IsDeleted {
			marked = append(marked, el)
		} else {
			els = append(els, el)
		}
	}
	if failed > 0 {
		left = fmt.Sprintf("left out %d elements that cannot be read", failed)
	}
	return els, marked, left
}

// warnOnce logs msg about the file at path unless it is what was last
// logged about it under key; an empty msg only forgets.
func (e *exporter) warnOnce(path, key, msg string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.warned[path+key] == msg {
		return
	}
	e.warned[path+key] = msg
	if msg != "" {
		log.Printf("export: %s: %s", path, msg)
	}
}

// noteIDs maps the block id a .excalidraw.md file gives a text element
// back to the element's own id, for the texts of the note, the elements
// of base and the ones the note lists as deleted (texts the tablet
// deleted since, which an app may save back).
func noteIDs(n *note.Note, base map[string]uint64) map[string]string {
	m := map[string]string{}
	add := func(id string) {
		if len(id) != 8 {
			m[excalidraw.BlockID(n.ID(), id)] = id
		}
	}
	for id := range base {
		add(id)
	}
	for id := range n.Kobodraw.Deleted {
		add(id)
	}
	for id, block := range n.BlockIDs() {
		m[block] = id
	}
	return m
}

// fileEdits works out what the user changed in a note's export file.
// file holds the file's elements in the note's ids, without deleted ones,
// and marked the ones it marks deleted. rec is what the hub knows of the
// file, nil when nothing. n is the note as the hub holds it now. seen is
// the newest generation the file shows: the newest of the copies of the
// file, marked ones included, that the file held before (see written),
// and at least the record's first.
//
// An element of the file that is new or differs from the copy the file
// held last is a change, unless the file held that copy before (an app
// saved an older copy), the note holds it the same already (also when
// they differ only in what the Obsidian plugin works out again on its
// own, see filePrint), or the note's copy changed since too (with no
// record: differs) and is not older, or the note deleted it at or after
// the element's updated time. Newer than the note's copy with another
// value for a field the hub does not know (excalidraw.Element.ExtraChanged)
// is a change too.
// An element the file held last and lacks now is a deletion when the
// note's copy is still that one and came into the file at seen or
// before. Without a record nothing is deleted. Elements the note gained
// since are left alone.
func fileEdits(file, marked []excalidraw.Element, rec *written, n *note.Note) (updates []excalidraw.Element, deletes []string, seen int64) {
	if rec != nil {
		seen = rec.First
	}
	// Each fingerprint once: a book's canvas has many elements.
	fps := make([]uint64, len(file))
	for i, el := range slices.Concat(file, marked) {
		fp := el.Fingerprint()
		if i < len(file) {
			fps[i] = fp
		}
		if g, ok := rec.gen(el.ID, fp); ok && g > seen {
			seen = g
		}
	}
	base := rec.els()
	held := make(map[string]excalidraw.Element, len(n.Elements))
	for _, el := range n.Elements {
		held[el.ID] = el
	}
	live := make(map[string]bool, len(file))
	for i, el := range file {
		live[el.ID] = true
		if len(el.Extra) > 0 {
			if cur, ok := held[el.ID]; ok && el.Updated > cur.Updated && el.ExtraChanged(cur) {
				updates = append(updates, el)
				continue
			}
		}
		fp := fps[i]
		was, inBase := base[el.ID]
		if _, before := rec.gen(el.ID, fp); before || (inBase && was == fp) {
			continue
		}
		if cur, ok := held[el.ID]; ok {
			now := cur.Fingerprint()
			if now == fp || filePrint(cur) == filePrint(el) || (!(inBase && was == now) && cur.Updated >= el.Updated) {
				continue
			}
		} else if at, ok := n.Kobodraw.Deleted[el.ID]; ok && at >= el.Updated {
			continue
		}
		updates = append(updates, el)
	}
	for _, id := range slices.Sorted(maps.Keys(base)) {
		if live[id] {
			continue
		}
		cur, ok := held[id]
		if !ok || cur.Fingerprint() != base[id] {
			continue
		}
		if g, ok := rec.gen(id, base[id]); ok && g <= seen {
			deletes = append(deletes, id)
		}
	}
	return updates, deletes, seen
}

// readExport takes what the user changed in a note's export file into the
// note and records the file as read (see takeEdits).
func (h *Hub) readExport(c fileChange) {
	h.exportMu.Lock()
	defer h.exportMu.Unlock()
	if h.isBook(c.id) {
		h.takeBookEdits(c)
		return
	}
	h.takeEdits(c, true)
}

// takeEdits takes what the user changed in a note's export file into the
// note as Mac edits, after storing the pictures of new or changed image
// elements, and saves the note. With keep the file is then recorded as
// read, as the note's own file, and when the note still holds something
// the file does not (a change on the tablet in the meantime), the note is
// exported again. It reports whether it took the file as it is: false
// when the file cannot be read, changed while it was read, or the note
// could not be saved. The caller holds exportMu.
func (h *Hub) takeEdits(c fileChange, keep bool) bool {
	n, ok := h.store.Get(c.id)
	if !ok {
		return false
	}
	f, err := h.exporter.readBack(c)
	if err != nil {
		log.Printf("export: not reading %s: %v", c.path, err)
		if keep {
			h.exporter.read(c.id, c.path, c.st, nil, 0, 0)
		}
		return false
	}
	if f == nil {
		return false
	}
	rec := h.exporter.known(c.id, c.path)
	els, marked, left := f.elements(n, rec.els())
	h.exporter.warnOnce(c.path, " left", left)
	h.filePictures(f, c.id, els, rec.els())
	h.mu.Lock()
	n, _ = h.store.Get(c.id)
	updates, deletes, seen := fileEdits(els, marked, rec, n)
	for _, el := range updates {
		if err := h.applyMacEdit(nil, protocol.Update{Note: c.id, El: el}); err != nil {
			log.Printf("export: %s: %v", c.path, err)
		}
	}
	if len(deletes) > 0 {
		if err := h.applyMacEdit(nil, protocol.Delete{Note: c.id, IDs: deletes}); err != nil {
			log.Printf("export: %s: %v", c.path, err)
		}
	}
	added := h.addExtra(c.id, els)
	meta := metaHash(n)
	h.mu.Unlock()
	if len(updates)+len(deletes) > 0 {
		log.Printf("export: took %d changed and %d deleted elements from %s", len(updates), len(deletes), c.path)
	}
	if len(updates)+len(deletes) > 0 || added {
		// On disk before the file counts as read: a hub that dies now
		// reads the file again at its next start.
		if _, err := h.store.Save(c.id); err != nil {
			log.Printf("export: %s is read again: save %s: %v", c.path, c.id, err)
			return false
		}
	}
	if !keep {
		return true
	}
	if els == nil {
		els = []excalidraw.Element{} // a drawing of nothing
	}
	h.exporter.read(c.id, c.path, c.st, asHeld(els, n), meta, seen)
	n, _ = h.store.Get(c.id)
	if f.md != nil {
		h.exporter.writePictures(n, f.md)
	}
	if h.exporter.stale(n) {
		h.saver.Touch(c.id)
	}
	return true
}

// addExtra is note.AddExtra for the stored note id, with els from its
// export file. Neither the tablets nor the live page are told, which draw
// the same with and without.
func (h *Hub) addExtra(id string, els []excalidraw.Element) bool {
	// On a copy first: a note Modify ran on counts as changed.
	if n, ok := h.store.Get(id); !ok || !n.AddExtra(els) {
		return false
	}
	h.store.Modify(id, nil, func(n *note.Note) error {
		n.AddExtra(els)
		return nil
	})
	return true
}

// filePictures stores the pictures of the file's new or changed image
// elements, going to the note noteID, whose bytes the hub lacks, through
// storeMacPicture. A picture
// it cannot get is logged; its element still comes, as a picture whose
// bytes are missing.
func (h *Hub) filePictures(f *exportFile, noteID string, els []excalidraw.Element, base map[string]uint64) {
	done := map[string]bool{}
	for _, el := range els {
		id := el.FileID
		if el.Type != excalidraw.Image || done[id] || !excalidraw.ValidFileID(id) || h.files.has(noteID, id) {
			continue
		}
		if fp, ok := base[el.ID]; ok && fp == el.Fingerprint() {
			continue
		}
		done[id] = true
		data, err := f.picture(id)
		if err == nil {
			err = h.storeMacPicture(noteID, id, data)
		}
		if err != nil {
			log.Printf("export: %s: picture %s left out: %v", f.path, id, err)
		}
	}
}
