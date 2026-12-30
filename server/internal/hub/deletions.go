package hub

// The owner deletes a drawing on the Mac by deleting its file, or by moving
// it out of the export folder. The hub then deletes the note, or for a
// book's file every note of the book, and tells the tablets, which move
// their copies to Recently deleted (protocol.Deleted). A deleted note stays
// in the store with its content (note.Meta.DeletedAt), so nothing is lost,
// and comes back when its file does, when the tablet sends ink the deleted
// copy did not hold, or when the owner restores it on the tablet
// (staysDeleted). A copy of a highlight of the book is no ink: highlighting
// in a book whose drawing is deleted brings nothing back.
//
// A file that is not there says little by itself, so before a note goes:
//   - the file was missing for goneLooks looks in a row, since an app or a
//     sync tool may replace a file by deleting it first;
//   - the export folder is really there (folderThere), not an empty stand-in
//     for a disk that is not mounted;
//   - no other file in the export folder is the note's: one renamed or moved
//     within the folder is followed, and keeps the owner's name (follow);
//   - the file showed all ink the note holds (showed). A note that got more
//     since is written again instead.

import (
	"bytes"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// goneLooks is how many looks in a row, one per quiet time, an export file
// must be missing before it counts as deleted.
const goneLooks = 5

// staysDeleted reports whether the deleted note gone stays deleted now that
// a tablet sent snap: it was not restored there since, and snap brings no ink
// the deleted copy lacks or drew otherwise. What the tablet keeps beside an
// element (customData), such as the word it belongs to, is not drawn.
func staysDeleted(gone, snap *note.Note) bool {
	if snap.Kobodraw.Restored > gone.Kobodraw.DeletedAt {
		return false
	}
	merged := gone.Clone()
	if _, err := merged.Merge(snap); err != nil {
		return false
	}
	return !slices.ContainsFunc(merged.Elements, func(el excalidraw.Element) bool {
		old, ok := gone.Element(el.ID)
		if ok {
			el.CustomData = old.CustomData
		}
		return !isHighlight(el) && (!ok || !el.SameDrawing(*old))
	})
}

// inkless reports whether a line from the tablet changes no ink of the
// deleted note gone, which then stays deleted.
func inkless(ev protocol.NoteEvent, gone *note.Note) bool {
	switch m := ev.(type) {
	case protocol.View, protocol.Rename:
		return true
	case protocol.Add:
		return isHighlight(m.El)
	case protocol.Update:
		return isHighlight(m.El)
	case protocol.Delete:
		return !slices.ContainsFunc(gone.Elements, func(el excalidraw.Element) bool {
			return !isHighlight(el) && slices.Contains(m.IDs, el.ID)
		})
	}
	return false
}

// deletedNotes lists deleted notes the way tablets get them.
func deletedNotes(notes []*note.Note) []protocol.DeletedNote {
	var out []protocol.DeletedNote
	for _, n := range notes {
		out = append(out, protocol.DeletedNote{ID: n.ID(), Updated: n.Kobodraw.Updated, At: n.Kobodraw.DeletedAt})
	}
	return out
}

// takeDeletions deletes the notes whose export file the owner took out of
// the export folder.
func (h *Hub) takeDeletions() {
	ids := h.exporter.gone()
	if len(ids) == 0 {
		return
	}
	// No export meanwhile: it could write the file again under us.
	h.exportMu.Lock()
	defer h.exportMu.Unlock()
	left, err := h.follow(ids...)
	if err != nil {
		log.Printf("export: not taking missing files as deleted: %v", err)
		return
	}
	for _, id := range left {
		h.deleteNotesOf(id)
	}
}

// follow has the exporter look for the missing files ids of notes and books
// (exporter.follow). The caller holds exportMu.
func (h *Hub) follow(ids ...string) ([]string, error) {
	names := map[string]string{}
	for _, id := range ids {
		switch notes := h.notesOf(id); {
		case len(notes) == 0:
		case h.isBook(id):
			names[id] = bookName(notes)
		default:
			names[id] = notes[0].Name()
		}
	}
	return h.exporter.follow(names)
}

// removed reports whether the owner took the export file id away and it had
// shown all ink of its notes. It is not written then: takeDeletions deletes
// the notes once the file was gone long enough. The caller holds exportMu.
func (h *Hub) removed(id string) bool {
	if h.exporter == nil || !h.exporter.deleted(id) {
		return false
	}
	// Renamed just now, before takeDeletions looked for it: without this a
	// second file would appear under the old name.
	if _, err := h.follow(id); err != nil {
		log.Printf("export: not looking for the renamed file of %s: %v", id, err)
	}
	_, shown := h.exporter.showed(id, h.notesOf(id))
	return shown && h.exporter.deleted(id) && h.exporter.hasFolder()
}

// deleteNotesOf deletes the notes of the export file id, which is gone, or
// has the file written again when it did not show all their ink. The caller
// holds exportMu.
func (h *Hub) deleteNotesOf(id string) {
	notes := h.notesOf(id)
	path, shown := h.exporter.showed(id, notes)
	if !shown {
		h.exports.Touch(id)
		return
	}
	at := time.Now().UnixMilli()
	for _, n := range notes {
		at = max(at, n.Kobodraw.Restored+1)
	}
	// The record first: a hub that dies in between writes the file again
	// at its next start (fellBehind), for the owner to delete once more.
	h.exporter.markGone(id, at)
	h.mu.Lock()
	defer h.mu.Unlock()
	var gone []*note.Note
	for _, n := range notes {
		ok, err := h.store.SetDeleted(n, at)
		if err != nil {
			log.Printf("delete %s: %v", n.ID(), err)
		}
		if !ok {
			h.saver.Touch(n.ID()) // drawn on just now
			continue
		}
		n.Kobodraw.DeletedAt = at
		gone = append(gone, n)
	}
	if len(gone) == 0 {
		return
	}
	log.Printf("export: %s is gone from the export folder; deleted its notes (%d)", path, len(gone))
	h.sendDevices(protocol.Deleted{Notes: deletedNotes(gone)})
	h.broadcastAll(protocol.Notes{Notes: h.store.List()})
}

// takeReturns brings back the notes whose deleted export file is in the
// export folder again. The hub then reads the file like any changed one.
func (h *Hub) takeReturns() {
	for id, at := range h.exporter.returned() {
		h.exportMu.Lock()
		h.mu.Lock()
		for _, n := range h.store.AllDeleted() {
			if n.Kobodraw.DeletedAt != at || (n.ID() != id && bookFile(n) != id) {
				continue
			}
			if _, err := h.store.SetDeleted(n, 0); err != nil {
				log.Printf("bring back %s: %v", n.ID(), err)
			}
			h.showAgain(n.ID())
		}
		h.exporter.unmarkGone(id)
		log.Printf("export: the deleted file of %s is back, and so are its notes", id)
		h.broadcastAll(protocol.Notes{Notes: h.store.List()})
		h.mu.Unlock()
		h.exportMu.Unlock()
	}
}

// notesOf returns the notes the export file id shows: the note, or those of
// the book.
func (h *Hub) notesOf(id string) []*note.Note {
	if n, ok := h.store.Get(id); ok {
		return []*note.Note{n}
	}
	return h.bookNotes(id)
}

// gone returns the ids of the export files that were missing for goneLooks
// looks. It starts counting anew for them, so one that is not taken is
// looked at again later.
func (e *exporter) gone() []string {
	e.mu.Lock()
	defer e.mu.Unlock()
	there := e.folderThere()
	var out []string
	for id := range e.names.byID {
		w := e.written[id]
		if w == nil || w.Gone != 0 || w.Els == nil || (e.isCanvas(id) && w.Book == nil) || !isMissing(w.Path) {
			delete(e.missing, id)
			continue
		}
		if e.missing[id]++; e.missing[id] >= goneLooks {
			delete(e.missing, id)
			out = append(out, id)
		}
	}
	if !there {
		if len(e.missing) > 0 && e.warned[e.dir] != "empty" {
			e.warned[e.dir] = "empty"
			log.Printf("export: every file is gone from %s, and so is the folder, or another one is in its place; not taking that as deleting the notes", e.dir)
		}
		clear(e.missing)
		return nil
	}
	return out
}

// isMissing reports whether there is certainly nothing at path, nor the
// placeholder iCloud Drive leaves there on older Macs for a file it keeps
// only in the cloud.
func isMissing(path string) bool {
	dir, name := filepath.Split(path)
	for _, p := range []string{path, dir + "." + name + ".icloud"} {
		if _, err := os.Lstat(p); !os.IsNotExist(err) {
			return false
		}
	}
	return true
}

// hasFolder is folderThere for a caller that does not hold mu.
func (e *exporter) hasFolder() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.folderThere()
}

// folderThere reports whether the export folder is the one the hub wrote
// to: it holds a file the hub knows, held one at an earlier look, or is
// there in an Obsidian vault. The caller holds mu.
func (e *exporter) folderThere() bool {
	info, err := os.Stat(e.dir)
	if err != nil {
		return false
	}
	for _, w := range e.written {
		if _, ok := statFile(w.Path); ok {
			e.folder = info
			return true
		}
	}
	return os.SameFile(info, e.folder) || inVault(e.dir)
}

// inVault reports whether dir is in an Obsidian vault that is there.
func inVault(dir string) bool {
	info, err := os.Stat(filepath.Join(openVault(dir).root, ".obsidian"))
	return err == nil && info.IsDir()
}

// follow looks for missing export files elsewhere in the export folder;
// names holds, by id, the names of the notes and books they are of. One the
// owner renamed or moved there is the note's file from now on, under the
// owner's name. It returns the ids without any file, and leaves out one that
// a file it cannot read may be of.
func (e *exporter) follow(names map[string]string) ([]string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	known := map[string]bool{}
	for _, w := range e.written {
		known[w.Path] = true
	}
	found := map[string]string{}
	err := filepath.WalkDir(e.dir, func(p string, d fs.DirEntry, err error) error {
		switch {
		case err != nil:
			return err
		case d.IsDir() && p != e.dir && strings.HasPrefix(d.Name(), "."):
			return filepath.SkipDir
		case !d.Type().IsRegular() || !strings.HasSuffix(p, e.ext()) || known[p]:
			return nil
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		for id := range names {
			if found[id] != "" || !bytes.Contains(b, []byte(id)) {
				continue
			}
			if l := e.inspect(p, id); l.state == fileOurs {
				found[id] = p
			} else if l.unsure {
				found[id] = "?"
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	var left []string
	for id, name := range names {
		switch p := found[id]; p {
		case "":
			left = append(left, id)
		case "?":
		default:
			w := *e.written[id]
			log.Printf("export: %s is now %s", w.Path, p)
			w.Path, w.Named = p, SafeName(name)
			e.names.Give(id, w.Named, e.base(p))
			e.keep(id, &w)
		}
	}
	return left, nil
}

// giveNames gives the files the owner renamed their names back at start. The
// caller holds mu.
func (e *exporter) giveNames() {
	for id, w := range e.written {
		if w.Named != "" && w.Gone == 0 && strings.HasSuffix(w.Path, e.ext()) && !isMissing(w.Path) {
			e.names.Give(id, w.Named, e.base(w.Path))
		}
	}
}

// keepGiven takes the name the owner gave a file away when that file is
// gone, so the next one is written under the note's own name. The caller
// holds mu.
func (e *exporter) keepGiven(id string) {
	if _, given := e.names.given[id]; given && isMissing(e.path(e.names.byID[id])) {
		e.names.Drop(id)
	}
}

// showed returns the path of the export file id, and whether the file, as
// the hub knows it, held every element of its notes but copies of
// highlights. An element that changed since counts as shown, and so does
// what the hub or the Obsidian plugin makes of the notes in a book's file
// (places, page pictures, labels): only new ink keeps a note.
func (e *exporter) showed(id string, notes []*note.Note) (string, bool) {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := e.written[id]
	if w == nil {
		return "", false
	}
	for _, n := range notes {
		prefix := ""
		if e.isCanvas(id) {
			prefix = note.CanvasPrefix(n.ID())
		}
		for _, el := range n.Elements {
			if _, ok := w.Els[prefix+el.ID]; !ok && !el.IsDeleted && !isHighlight(el) {
				return w.Path, false
			}
		}
	}
	return w.Path, true
}

// markGone records that the notes of the export file id are deleted at the
// time at, and frees its name. Its record stays, to know the file when it
// comes back.
func (e *exporter) markGone(id string, at int64) {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := *e.written[id]
	w.Size, w.Mod, w.Gone = 0, 0, at
	e.names.Drop(id)
	e.keep(id, &w)
}

// returned returns the export files that are there again after their notes
// were deleted, unchanged since the last look, with the time of the
// deletion.
func (e *exporter) returned() map[string]int64 {
	e.mu.Lock()
	defer e.mu.Unlock()
	taken := map[string]bool{}
	for _, w := range e.written {
		if w.Gone == 0 {
			taken[w.Path] = true
		}
	}
	out := map[string]int64{}
	for id, w := range e.written {
		if w.Gone == 0 {
			continue
		}
		st, there := statFile(w.Path)
		switch {
		case !there || taken[w.Path]:
			delete(e.seen, id)
		case e.seen[id] != st:
			e.seen[id] = st
		case e.inspect(w.Path, id).state == fileOurs:
			delete(e.seen, id)
			out[id] = w.Gone
		}
	}
	return out
}

// unmarkGone makes the export file id, which is back, the file of its
// notes again.
func (e *exporter) unmarkGone(id string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	w := *e.written[id]
	w.Gone = 0
	if base := e.base(w.Path); w.Named != "" {
		e.names.Give(id, w.Named, base)
	} else {
		e.names.Claim(id, base)
	}
	e.keep(id, &w)
}
