package hub

// Edits made on the Mac in a note's own export file, in Obsidian or in any
// Excalidraw that opens the file, reach the note and the tablets.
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
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// maxExportFile is the largest export file the hub reads back.
const maxExportFile = 64 << 20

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
}

func (w *written) stamp() stamp { return stamp{size: w.Size, mod: w.Mod} }

// behind reports whether the note's export file, as far as the hub knows
// it, differs from the note: in the name, view or kobodraw block, or in
// an element either holds and the other lacks or holds otherwise. Element
// order does not count.
func (w *written) behind(n *note.Note) bool {
	if w.Els == nil || w.Meta != metaHash(n) || len(w.Els) != len(n.Elements) {
		return true
	}
	for _, el := range n.Elements {
		if fp, ok := w.Els[el.ID]; !ok || fp != el.Fingerprint() {
			return true
		}
	}
	return false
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

// fingerprints returns the fingerprint of each element of a type a note
// can hold, by id.
func fingerprints(els []excalidraw.Element) map[string]uint64 {
	out := make(map[string]uint64, len(els))
	for _, el := range els {
		if el.Type.Known() {
			out[el.ID] = el.Fingerprint()
		}
	}
	return out
}

// loadState reads the records earlier runs kept in dir and keeps them
// there from now on. Records of files outside the export folder, from a
// run with another -export, are left out.
func (e *exporter) loadState(dir string) error {
	if err := os.MkdirAll(dir, store.PrivateDir); err != nil {
		return err
	}
	e.stateDir = dir
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, ent := range entries {
		id, ok := strings.CutSuffix(ent.Name(), ".json")
		if !ok || !excalidraw.ValidID(id) {
			continue
		}
		b, err := os.ReadFile(filepath.Join(dir, ent.Name()))
		var w written
		if err != nil || json.Unmarshal(b, &w) != nil || filepath.Dir(w.Path) != filepath.Clean(e.dir) {
			continue
		}
		e.written[id] = &w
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

// wrote records the file the hub just wrote for the note. The caller
// holds mu.
func (e *exporter) wrote(n *note.Note, path string) {
	st, _ := statFile(path)
	e.keep(n.ID(), &written{Path: path, Size: st.size, Mod: st.mod, Meta: metaHash(n), Els: fingerprints(n.Elements)})
}

// read records a file the hub read for the note: its stamp and, when it
// held the note's drawing, the fingerprints of its elements (els nil
// otherwise). A file the hub did not write takes meta.
func (e *exporter) read(id, path string, st stamp, els map[string]uint64, meta uint64) {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := written{Path: path, Meta: meta}
	if old := e.written[id]; old != nil && old.Path == path && old.Meta != 0 {
		w.Meta = old.Meta
	}
	w.Size, w.Mod, w.Els = st.size, st.mod, els
	e.keep(id, &w)
}

// known returns the fingerprints of the elements the note's file at path
// held when the hub last wrote or read it, nil when it does not know.
func (e *exporter) known(id, path string) map[string]uint64 {
	e.mu.Lock()
	defer e.mu.Unlock()
	if w := e.written[id]; w != nil && w.Path == path {
		return maps.Clone(w.Els)
	}
	return nil
}

// ours reports whether path is the file the hub wrote or read as the
// note's drawing. The caller holds mu.
func (e *exporter) ours(id, path string) bool {
	w := e.written[id]
	return w != nil && w.Path == path && w.Els != nil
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

// knows reports whether st is the stamp the hub knows the file by. The
// caller holds mu.
func (e *exporter) knows(id, path string, st stamp) bool {
	w := e.written[id]
	return w != nil && w.Path == path && w.stamp() == st
}

// unread reports whether the note's export file changed since the hub
// last wrote or read it. The hub reads it before it writes the note there.
func (e *exporter) unread(id string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	path, ok := e.watched(id)
	if !ok {
		return false
	}
	st, ok := statFile(path)
	return ok && !e.knows(id, path, st)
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
	return ok && st == w.stamp() && !w.behind(n)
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
		path, _ := e.watched(id)
		st, ok := statFile(path)
		if !ok || e.knows(id, path, st) {
			delete(e.seen, id)
			continue
		}
		if last, ok := e.seen[id]; all || (ok && last == st) {
			delete(e.seen, id)
			out = append(out, fileChange{id: id, path: path, st: st})
			continue
		}
		e.seen[id] = st
	}
	return out
}

// exportFile is a note's export file read back.
type exportFile struct {
	fileChange
	scene *excalidraw.Scene
	// md is the parsed .excalidraw.md file, nil for a .excalidraw file.
	md *excalidraw.ObsidianFile
	// vault finds the files its pictures link; made when first needed.
	vault *vault
}

// readBack reads a changed export file of a note. It returns nil and no
// error when the file changed again while it was read. It fails when the
// file is not the note's own any more or holds no drawing it can read. A
// .excalidraw file whose kobodraw block an app dropped is the note's when
// the hub wrote it there.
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
	if f.md == nil {
		e.mu.Lock()
		owner = f.scene.NoteID()
		if owner == "" && e.ours(c.id, c.path) {
			owner = c.id
		}
		e.mu.Unlock()
	}
	if owner != c.id {
		return nil, errors.New("it is not the note's file")
	}
	return f, nil
}

// elements returns the file's elements in the note's ids, of the types a
// note can hold, without the ones the file marks deleted. In a
// .excalidraw.md file texts have their block ids, which are mapped back
// (see noteIDs). left says what else the file holds, "" when nothing.
func (f *exportFile) elements(n *note.Note, base map[string]uint64) (els []excalidraw.Element, left string) {
	all, failed := f.scene.DecodeElements()
	if f.md != nil {
		excalidraw.RenameIDs(all, noteIDs(n, base))
	}
	var other []string
	for _, el := range all {
		switch {
		case el.IsDeleted:
		case !el.Type.Known():
			other = append(other, string(el.Type))
		default:
			els = append(els, el)
		}
	}
	if failed > 0 {
		other = append(other, fmt.Sprintf("%d that cannot be read", failed))
	}
	if len(other) > 0 {
		slices.Sort(other)
		left = "left out elements the tablet does not have: " + strings.Join(slices.Compact(other), ", ")
	}
	return els, left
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
// back to the element's own id, for the texts of the note and the elements
// of base (texts the tablet deleted since).
func noteIDs(n *note.Note, base map[string]uint64) map[string]string {
	m := map[string]string{}
	for id := range base {
		if len(id) != 8 {
			m[excalidraw.BlockID(n.ID(), id)] = id
		}
	}
	for id, block := range n.BlockIDs() {
		m[block] = id
	}
	return m
}

// fileEdits works out what the user changed in a note's export file.
// file holds the file's elements in the note's ids, without deleted ones.
// base holds the fingerprints of the elements the file held when the hub
// last wrote or read it, nil when the hub does not know. n is the note as
// the hub holds it now.
//
// An element of the file that is new or differs from base is a change,
// unless the note holds it the same already, or the note's copy changed
// since base too (with no base: differs) and is not older, or the note
// deleted it at or after the element's updated time. An element of base
// the file lacks is a deletion, unless the note's copy changed since base.
// Without a base nothing is deleted. Elements the note gained since base
// are left alone.
func fileEdits(file []excalidraw.Element, base map[string]uint64, n *note.Note) (updates []excalidraw.Element, deletes []string) {
	live := make(map[string]bool, len(file))
	for _, el := range file {
		live[el.ID] = true
		fp := el.Fingerprint()
		was, inBase := base[el.ID]
		if inBase && was == fp {
			continue
		}
		if cur, ok := n.Element(el.ID); ok {
			now := cur.Fingerprint()
			if now == fp || (!(inBase && was == now) && cur.Updated >= el.Updated) {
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
		if cur, ok := n.Element(id); ok && cur.Fingerprint() == base[id] {
			deletes = append(deletes, id)
		}
	}
	return updates, deletes
}

// watchExports reads the export files the user changed, once per quiet
// time.
func (h *Hub) watchExports() {
	defer h.wg.Done()
	tick := time.NewTicker(h.cfg.Quiet)
	defer tick.Stop()
	for {
		select {
		case <-h.ctx.Done():
			return
		case <-tick.C:
		}
		for _, c := range h.exporter.changed(false) {
			h.readExport(c)
		}
	}
}

// readExport takes what the user changed in a note's export file into the
// note as Mac edits, after storing the pictures of new or changed image
// elements. When the note still holds something the file does not (a
// change on the tablet in the meantime), the note is exported again.
func (h *Hub) readExport(c fileChange) {
	n, ok := h.store.Get(c.id)
	if !ok {
		return
	}
	f, err := h.exporter.readBack(c)
	if err != nil {
		log.Printf("export: not reading %s: %v", c.path, err)
		h.exporter.read(c.id, c.path, c.st, nil, 0)
		return
	}
	if f == nil {
		return
	}
	base := h.exporter.known(c.id, c.path)
	els, left := f.elements(n, base)
	h.exporter.warnOnce(c.path, " left", left)
	h.filePictures(f, els, base)
	h.mu.Lock()
	n, _ = h.store.Get(c.id)
	updates, deletes := fileEdits(els, base, n)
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
	h.exporter.read(c.id, c.path, c.st, fingerprints(els), metaHash(n))
	n, _ = h.store.Get(c.id)
	h.mu.Unlock()
	if len(updates)+len(deletes) > 0 {
		log.Printf("export: took %d changed and %d deleted elements from %s", len(updates), len(deletes), c.path)
	}
	if h.exporter.stale(n) {
		h.saver.Touch(c.id)
	}
}

// filePictures stores the pictures of the file's new or changed image
// elements whose bytes the hub lacks, through storeMacPicture. A picture
// it cannot get is logged; its element still comes, as a picture whose
// bytes are missing.
func (h *Hub) filePictures(f *exportFile, els []excalidraw.Element, base map[string]uint64) {
	done := map[string]bool{}
	for _, el := range els {
		id := el.FileID
		if el.Type != excalidraw.Image || done[id] || !excalidraw.ValidFileID(id) || h.files.has(f.id, id) {
			continue
		}
		if fp, ok := base[el.ID]; ok && fp == el.Fingerprint() {
			continue
		}
		done[id] = true
		data, err := f.picture(id)
		if err == nil {
			err = h.storeMacPicture(f.id, id, data)
		}
		if err != nil {
			log.Printf("export: %s: picture %s left out: %v", f.path, id, err)
		}
	}
}
