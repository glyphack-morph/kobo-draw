package hub

// Edits made on the Mac in a book's one file reach the book's notes and
// the tablets. The file is read back by the rules of a note's own file
// (readback.go), as one drawing: the canvas as the hub holds it now, each
// note where the hub's last write put it (heldCanvas). What changed is
// then split into edits of the book's notes (planBook), which go out as
// Mac edits of each note (applyMacEdit), in the note's own element ids
// and coordinates, the way edits of a note's own file do. A note made on
// the Mac goes to the tablets whole, as the tablet sends its notes
// (newnotes.go).
//
// Which note an element is of says its id in the canvas (see
// note.CanvasPrefix). An element new on the Mac goes to the note whose
// block it lies in (note.BookLayout.At), which is made when it does not
// exist yet. What the hub makes, the pictures
// and labels of the pages, the labels of the layouts and the copies of
// the book's highlights, goes nowhere: the hub's next write puts it back.
//
// The file shows the notes where some write of the hub put them, which
// need not be the last one: an app may save a copy it read before. An
// edit is placed only when the file shows the note it goes to where the
// last write put it (bookRecord), so it lands in the note where the
// owner put it. An edit that cannot be placed is not lost: the file is
// kept as a copy (keepCopy) before the hub writes the canvas again.

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"log"
	"maps"
	"slices"
	"strings"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// bookEdits is what the owner changed in a book's canvas, split into
// edits of the book's notes.
type bookEdits struct {
	// updates holds, by note id, the changed and new elements in the
	// note's ids and coordinates; deletes the ids of the deleted ones.
	updates map[string][]excalidraw.Element
	deletes map[string][]string
	// made holds the notes to make for updates, by id: room the canvas
	// had for a note that did not exist (note.BookLayout.New).
	made map[string]note.NewNote
	// unplaced are the canvas ids of edits no note could take, ignored
	// those of edits of the book's highlights.
	unplaced, ignored []string
	// els are the file's elements in the canvas's ids, as the record
	// keeps them (see asHeld), seen the newest generation the file shows
	// (see fileEdits) and left what else it holds, which the tablet does
	// not have and the next write leaves out, as a note's does.
	els  []excalidraw.Element
	seen int64
	left string
}

// bookNotes returns the notes of the book whose canvas is id.
func (h *Hub) bookNotes(id string) []*note.Note {
	var notes []*note.Note
	for _, s := range h.store.List() {
		if s.Book != "" && bookFileOf(s.Book) == id {
			if n, ok := h.store.Get(s.ID); ok {
				notes = append(notes, n)
			}
		}
	}
	return notes
}

// isBook reports whether id is the id of a book's canvas.
func (h *Hub) isBook(id string) bool {
	return strings.HasPrefix(id, canvasPrefix) && !h.store.Has(id)
}

// takeBookEdits takes what the owner changed in the file of the book
// canvas c.id into the book's notes, as Mac edits, and records the file
// as read. A file written one way is kept as a copy when it changed
// (keepMacEdits). When the file shows another drawing than the hub would
// write now, the canvas is written again. The caller holds exportMu.
func (h *Hub) takeBookEdits(c fileChange) {
	if !h.exporter.twoWay(c.id) {
		if err := h.exporter.keepMacEdits(c); err != nil {
			log.Printf("export: %v", err)
		}
		h.saver.Touch(c.id)
		return
	}
	f, err := h.exporter.readBack(c)
	switch {
	case errors.Is(err, errNotTheNotes):
		// Not the canvas's any more: the hub writes it elsewhere and
		// leaves this one as it is (see keepMacEdits).
		log.Printf("export: not reading %s: %v", c.path, err)
		h.exporter.oneWay(c.id)
		h.saver.Touch(c.id)
		return
	case err != nil:
		// Half written, say: read once it can be. Until then the canvas
		// is not written over it.
		h.exporter.warnOnce(c.path, " read", "not reading it yet: "+err.Error())
		return
	}
	h.exporter.warnOnce(c.path, " read", "")
	if f == nil {
		return // changed again
	}
	rec := h.exporter.known(c.id, c.path)
	if rec.book() == nil {
		return // written meanwhile; read again
	}
	// The pictures first, outside mu: the plan is made again under mu,
	// with the notes as they are then.
	if h.newPictures(f, c.id) {
		for id, els := range planBook(f, rec, h.bookNotes(c.id)).updates {
			h.filePictures(f, id, els, nil)
		}
	}
	h.mu.Lock()
	notes := h.bookNotes(c.id)
	p := planBook(f, rec, notes)
	for _, id := range slices.Sorted(maps.Keys(p.made)) {
		if err := h.makeNote(id, p.made[id], notes); err != nil {
			log.Printf("export: %s: %v", c.path, err)
		}
	}
	ids := slices.Sorted(maps.Keys(p.updates))
	for _, id := range slices.Sorted(maps.Keys(p.deletes)) {
		if p.updates[id] == nil {
			ids = append(ids, id)
		}
	}
	changed, deleted := 0, 0
	for _, id := range ids {
		for _, el := range p.updates[id] {
			if err := h.applyMacEdit(nil, protocol.Update{Note: id, El: el}); err != nil {
				log.Printf("export: %s: %v", c.path, err)
			}
		}
		if len(p.deletes[id]) > 0 {
			if err := h.applyMacEdit(nil, protocol.Delete{Note: id, IDs: p.deletes[id]}); err != nil {
				log.Printf("export: %s: %v", c.path, err)
			}
		}
		changed, deleted = changed+len(p.updates[id]), deleted+len(p.deletes[id])
		if _, ok := p.made[id]; ok {
			h.sendMade(id)
		}
	}
	h.mu.Unlock()
	h.exporter.warnOnce(c.path, " left", p.left)
	if len(p.ignored) > 0 {
		log.Printf("export: %s: left out edits of the book's highlights, which the tablet makes: %s", c.path, strings.Join(p.ignored, ", "))
	}
	if len(ids) > 0 {
		log.Printf("export: took %d changed and %d deleted elements from %s", changed, deleted, c.path)
		// On disk before the file counts as read: a hub that dies now
		// reads the file again at its next start.
		for _, id := range ids {
			if _, err := h.store.Save(id); err != nil {
				log.Printf("export: %s is read again: save %s: %v", c.path, id, err)
				return
			}
		}
	}
	if len(p.unplaced) > 0 {
		to, err := h.exporter.keepCopy(c.path)
		if err != nil {
			log.Printf("export: %v; it is read again", err)
			return
		}
		log.Printf("export: %s: kept a copy as %s: no note could take %s: the file shows an older layout of the book",
			c.path, to, strings.Join(p.unplaced, ", "))
	}
	known := h.exporter.asKnown(c.id, p.els)
	h.exporter.read(c.id, c.path, c.st, p.els, 0, p.seen)
	// Written again when a change of its notes waited for this read, or
	// when the file shows another drawing; not otherwise, so a save by
	// the plugin that changes nothing of it is not answered with a write,
	// which the plugin, holding the file open, would load and save again.
	if h.exporter.isBehind(c.id) || (!known && h.exporter.drawingOf(c.id, h.bookNotes(c.id)) != drawingHash(p.els)) {
		h.saver.Touch(c.id)
	}
}

// isBehind reports whether a change of the notes of the canvas id waits
// to be written.
func (e *exporter) isBehind(id string) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.behind[id]
}

// newPictures reports whether f shows a picture that no note of the book
// canvas id has the bytes of.
func (h *Hub) newPictures(f *exportFile, id string) bool {
	els, _ := f.decoded()
	notes := h.bookNotes(id)
	for _, el := range els {
		if el.Type != excalidraw.Image || el.IsDeleted || !excalidraw.ValidFileID(el.FileID) {
			continue
		}
		if !slices.ContainsFunc(notes, func(n *note.Note) bool { return h.files.has(n.ID(), el.FileID) }) {
			return true
		}
	}
	return false
}

// asKnown reports whether els, the elements of the canvas id's file, are
// the ones it held when the hub last wrote or read it: then the file
// gives no new reason to write the canvas, which is quick to tell for a
// file saved back as it is. Changes on the tablet have their own write.
func (e *exporter) asKnown(id string, els []excalidraw.Element) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[id]
	if w == nil || len(els) != len(w.Els) {
		return false
	}
	for _, el := range els {
		if fp, ok := w.Els[el.ID]; !ok || fp != el.Fingerprint() {
			return false
		}
	}
	return true
}

// drawingOf returns drawingHash of the canvas id as the hub would write it
// from notes now.
func (e *exporter) drawingOf(id string, notes []*note.Note) uint64 {
	e.mu.Lock()
	defer e.mu.Unlock()
	return drawingHash(e.renderBook(id, notes).canvas.Elements)
}

// oneWay makes the record of the canvas id one that cannot be read back
// (see twoWay), keeping what else it knows: its file is not the
// canvas's to read.
func (e *exporter) oneWay(id string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if w := e.written[id]; w != nil {
		w := *w
		w.Book = nil
		e.keep(id, &w)
	}
}

// heldCanvas returns the canvas id of the book's notes as they are now,
// each where layout puts it, without what the hub makes, with the
// deletions of its notes; marked as the hub writes it in Obsidian.
func heldCanvas(id string, notes []*note.Note, layout note.BookLayout, obsidian bool) *note.Note {
	c := note.New(id, "", 0)
	c.Kobodraw.Deleted = bookDeleted(notes)
	for _, n := range notes {
		if o, ok := layout.Notes[n.ID()]; ok {
			c.Elements = append(c.Elements, note.CanvasElements(n, o)...)
		}
	}
	if obsidian {
		excalidraw.MarkLegacyTextWrap(c.Elements)
	}
	return c
}

// generated reports whether id is the id of an element the hub makes in a
// book canvas: a page, its label, the label of a layout.
func generated(id string) bool {
	return strings.HasPrefix(id, "page_") || strings.HasPrefix(id, "label_") || strings.HasPrefix(id, "layout_")
}

// customKeys returns the keys of el's customData.
func customKeys(el excalidraw.Element) []string {
	var m map[string]json.RawMessage
	json.Unmarshal(el.CustomData, &m)
	return slices.Collect(maps.Keys(m))
}

// isHighlight reports whether el is the tablet's copy of a highlight of
// the book, which the tablet makes from the book's highlights.
func isHighlight(el excalidraw.Element) bool {
	return slices.Contains(customKeys(el), "kobodraw_highlight")
}

// plainInk reports whether el carries nothing of the tablet's own in its
// customData (a card, a stamp, a highlight), only ink.
func plainInk(el excalidraw.Element) bool {
	return !slices.ContainsFunc(customKeys(el), func(k string) bool { return strings.HasPrefix(k, "kobodraw_") })
}

// cluster is what moves as one between notes: the outermost group of an
// element, else a shape with the text in it.
func cluster(el excalidraw.Element) string {
	switch {
	case len(el.GroupIDs) > 0:
		return "group " + el.GroupIDs[len(el.GroupIDs)-1]
	case el.ContainerID != nil:
		return "element " + *el.ContainerID
	}
	return "element " + el.ID
}

// center returns the middle of the box of els, false when els is empty.
func center(els []excalidraw.Element) (x, y float64, ok bool) {
	var bx1, by1, bx2, by2 float64
	for i, el := range els {
		x1, y1, x2, y2 := el.Bounds()
		if i == 0 {
			bx1, by1, bx2, by2 = x1, y1, x2, y2
		}
		bx1, by1, bx2, by2 = min(bx1, x1), min(by1, y1), max(bx2, x2), max(by2, y2)
	}
	return (bx1 + bx2) / 2, (by1 + by2) / 2, len(els) > 0
}

// planBook works out what the owner changed in f, the file of a book's
// canvas, by the rules of a note's own file (fileEdits), against rec, the
// record of the hub's last write and read, and notes, the book's notes as
// the hub holds them now, and splits it into edits of the notes:
//
//   - An element of a note (its id in the canvas says which, or the note
//     holds it under its id: one taken from the Mac that the hub has not
//     written into the canvas since) that changed goes to its note, moved
//     back by the note's place in the canvas. Plain ink (see plainInk)
//     that the owner moved out of its note's block into another note's
//     goes to that note, as it moved: the tablet shows a note's ink only
//     where the note's page is. A deleted one is deleted in its note.
//   - A new element goes where its cluster goes: with the elements of a
//     note it is grouped with or holds a text of, else to the note whose
//     block it lies in (note.BookLayout.At, the one place that decides
//     it).
//   - What the hub makes (generated, isHighlight) goes nowhere.
//   - Where the last write had room for a note that does not exist (a
//     page without a note, the book's own note), what goes there makes
//     that note (p.made, newnotes.go).
//
// An edit is placed only when the file shows the note it goes to where
// the last write put it (bookRecord.Gens); else it is unplaced. Which
// note a new or moved element goes to follows the last write's blocks,
// which an older file may show elsewhere: it then lands in a neighbour's
// note, still where the owner put it.
func planBook(f *exportFile, rec *written, notes []*note.Note) *bookEdits {
	byID := map[string]*note.Note{}
	for _, n := range notes {
		byID[n.ID()] = n
	}
	book := rec.Book
	cur := heldCanvas(f.id, notes, book.Layout, f.md != nil)
	els, marked, left := f.elements(cur, rec.els())
	updates, deletes, seen := fileEdits(els, marked, rec, cur)
	p := &bookEdits{updates: map[string][]excalidraw.Element{}, deletes: map[string][]string{}, made: map[string]note.NewNote{},
		els: asHeld(els, cur), seen: seen, left: left}
	// takes reports whether the note id can take an element: it exists,
	// or the last write had room for it.
	takes := func(id string) bool {
		_, room := book.Layout.New[id]
		return byID[id] != nil || room
	}

	// owner returns the note and the note's own id of the element id of
	// the canvas; direct when the note holds it under that id.
	owner := func(id string) (n, own string, direct, ok bool) {
		for i := range len(id) {
			if id[i] == '_' && byID[id[:i]] != nil {
				return id[:i], id[i+1:], false, true
			}
		}
		for _, m := range notes {
			_, held := m.Element(id)
			_, deleted := m.Kobodraw.Deleted[id]
			if held || deleted {
				return m.ID(), id, true, true
			}
		}
		return "", "", false, false
	}
	shown := func(id string) bool {
		_, ok := book.Layout.Notes[id]
		return ok && book.Gens[id] <= seen
	}
	members := map[string][]excalidraw.Element{}
	for _, el := range els {
		members[cluster(el)] = append(members[cluster(el)], el)
	}
	// where says where the cluster k goes: to (for its new elements, and
	// all of it when it moved) and whether it moved; ok false when it
	// cannot be placed.
	type place struct {
		to        string
		moved, ok bool
	}
	decided := map[string]place{}
	where := func(k string) place {
		if p, ok := decided[k]; ok {
			return p
		}
		from, mixed, plain := "", false, true
		var held []excalidraw.Element
		for _, el := range members[k] {
			if n, _, _, ok := owner(el.ID); ok {
				mixed = mixed || (from != "" && from != n)
				from = cmp.Or(from, n)
			}
			if h, ok := cur.Element(el.ID); ok {
				held = append(held, *h)
			}
			plain = plain && plainInk(el)
		}
		x, y, _ := center(members[k])
		at := book.Layout.At(x, y)
		hx, hy, wasIn := center(held)
		wasIn = wasIn && book.Layout.At(hx, hy) == from
		var out place
		switch {
		case from == "":
			out = place{to: at, ok: takes(at)}
		case mixed || !plain || at == from || !wasIn || !takes(at):
			out = place{to: from, ok: true}
		default:
			out = place{to: at, moved: true, ok: true}
		}
		decided[k] = out
		return out
	}

	renames := map[string]map[string]string{}
	for _, el := range updates {
		n, own, direct, known := owner(el.ID)
		heldCopy := func() (*excalidraw.Element, bool) {
			if !known {
				return nil, false
			}
			return byID[n].Element(own)
		}
		h, isHeld := heldCopy()
		switch {
		case !known && generated(el.ID):
			continue
		case isHighlight(el), isHeld && isHighlight(*h):
			p.ignored = append(p.ignored, el.ID)
			continue
		case direct:
			// Read by fileEdits as new: the guards of a changed element.
			o := book.Layout.Notes[n]
			moved := el
			moved.X, moved.Y = el.X-o.DX, el.Y-o.DY
			at, deleted := byID[n].Kobodraw.Deleted[own]
			if (isHeld && (filePrint(*h) == filePrint(moved) || h.Updated >= el.Updated)) || (deleted && at >= el.Updated) {
				continue
			}
		}
		pl := where(cluster(el))
		to := pl.to
		if known && !pl.moved {
			to = n
		}
		if !pl.ok || !shown(to) {
			p.unplaced = append(p.unplaced, el.ID)
			continue
		}
		// A new element keeps the Mac's id. One that moved to another
		// note keeps its canvas id there, which no tablet gives: its own
		// id may be one the other note's tablet gives next.
		newID := el.ID
		if known && to == n {
			newID = own
		} else if known {
			p.deletes[n] = append(p.deletes[n], own)
		}
		if renames[to] == nil {
			renames[to] = map[string]string{}
		}
		renames[to][el.ID] = newID
		o := book.Layout.Notes[to]
		el.X, el.Y = el.X-o.DX, el.Y-o.DY
		el.Index = nil
		if isHeld && to == n {
			el.Index = h.Index
		}
		prefix := note.CanvasPrefix(to)
		groups := make([]string, len(el.GroupIDs))
		for i, g := range el.GroupIDs {
			groups[i] = strings.TrimPrefix(g, prefix)
		}
		el.GroupIDs = groups
		if el.FrameID != nil {
			frame := strings.TrimPrefix(*el.FrameID, prefix)
			el.FrameID = &frame
		}
		p.updates[to] = append(p.updates[to], el)
		if byID[to] == nil {
			p.made[to] = book.Layout.New[to]
		}
	}
	for to, m := range renames {
		var held []excalidraw.Element
		if byID[to] != nil {
			held = byID[to].Elements
		}
		for _, el := range held {
			if _, ok := m[note.CanvasPrefix(to)+el.ID]; !ok {
				m[note.CanvasPrefix(to)+el.ID] = el.ID
			}
		}
		excalidraw.RenameIDs(p.updates[to], m)
	}
	for _, id := range deletes {
		n, own, _, ok := owner(id)
		if !ok {
			continue // made by the hub, or never in a note
		}
		if h, held := byID[n].Element(own); held && isHighlight(*h) {
			p.ignored = append(p.ignored, id)
			continue
		}
		p.deletes[n] = append(p.deletes[n], own)
	}
	return p
}

// asHeld returns els with each element that n holds the same, but for
// what the Obsidian plugin works out again (filePrint), as n holds it:
// the record then counts the file as holding n's copy, so a deletion of
// it on the Mac is a deletion (see fileEdits).
func asHeld(els []excalidraw.Element, n *note.Note) []excalidraw.Element {
	held := make(map[string]int, len(n.Elements))
	for i, el := range n.Elements {
		held[el.ID] = i
	}
	out := slices.Clone(els)
	for i, el := range out {
		// Only a text or a shape with one in it can differ so; the others
		// are passed over, as working out fingerprints takes a while.
		j, ok := held[el.ID]
		if !ok || (el.Type != excalidraw.Text && !bytes.Contains(el.CustomData, []byte("legacyTextWrap"))) {
			continue
		}
		if n.Elements[j].Fingerprint() != el.Fingerprint() && filePrint(n.Elements[j]) == filePrint(el) {
			out[i] = n.Elements[j]
		}
	}
	return out
}
