package hub

// Notes made on the Mac. Ink the owner puts in a book's canvas where no
// note is yet, on a page shown without a note (-book-pages=all) or above
// the pages of a book without an own note, makes that note (planBook,
// note.BookLayout.New). A tablet makes a note only from one whole note
// line, so the hub sends the new note that way, once its elements are in
// it; the edits that follow go as update and delete lines, as for any
// note. A tablet that already has a note for that page, or an own note of
// that book, does not take it: the ink stays in the hub's note and the
// canvas.
//
// A note no tablet got yet is sent whole to the next tablet that
// connects. The hub keeps the ids of those notes in <data-dir>/mac-notes,
// so a restart does not lose them. Once one tablet got a note the hub
// never sends it whole on its own again: a tablet that deleted the book
// since does not get the note back, and a second tablet that was away
// does not get it at all (it gets the later edits of it, which make
// nothing there).

import (
	"cmp"
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"maps"
	"os"
	"slices"
	"strconv"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// madeNotes holds the ids of the notes made on the Mac that no tablet got
// yet. The hub's mu guards it.
type madeNotes struct {
	path string
	ids  map[string]bool
}

// openMadeNotes reads the ids kept at path. A file that cannot be read is
// logged and taken as empty: what it held then reaches no tablet whole.
func openMadeNotes(path string) *madeNotes {
	m := &madeNotes{path: path, ids: map[string]bool{}}
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return m
	}
	var ids []string
	if err == nil {
		err = json.Unmarshal(b, &ids)
	}
	if err != nil {
		log.Printf("notes made on the Mac: %v", err)
	}
	for _, id := range ids {
		m.ids[id] = true
	}
	return m
}

// save writes the ids to the file, or removes it when there are none.
func (m *madeNotes) save() {
	var err error
	if len(m.ids) == 0 {
		if err = os.Remove(m.path); errors.Is(err, fs.ErrNotExist) {
			err = nil
		}
	} else {
		b, _ := json.Marshal(slices.Sorted(maps.Keys(m.ids)))
		err = store.WriteFileMode(m.path, b, store.PrivateFile)
	}
	if err != nil {
		log.Printf("notes made on the Mac: %v", err)
	}
}

// makeNote puts the note id of a book's canvas into the store, empty, as
// nn says: a page note or the book's own note of the book the notes are
// of, named as the tablet names them (the title, and " p. " and the page
// number for a page note). The caller holds mu.
func (h *Hub) makeNote(id string, nn note.NewNote, notes []*note.Note) error {
	book := *newestNote(notes).Kobodraw.Book
	book.Authors = slices.Clone(book.Authors)
	name := cmp.Or(book.Title, bookName(notes))
	var page *note.Page
	if nn.Page != nil {
		p := *nn.Page
		page = &p
		name += " p. " + strconv.Itoa(p.N)
	}
	return h.store.Modify(id, func() *note.Note {
		n := note.New(id, name, time.Now().UnixMilli())
		n.Kobodraw.Book, n.Kobodraw.Page, n.Kobodraw.Device = &book, page, macDevice
		return n
	}, func(*note.Note) error { return nil })
}

// macDevice is the device a note made on the Mac names.
const macDevice = "mac"

// sendMade sends the note id, made on the Mac, whole to every tablet, or
// keeps it for the next tablet that connects when none is. The caller
// holds mu.
func (h *Hub) sendMade(id string) {
	n, ok := h.store.Get(id)
	if !ok {
		return
	}
	h.broadcastAll(protocol.Notes{Notes: h.store.List()})
	if len(h.devices) == 0 {
		h.made.ids[id] = true
		h.made.save()
		return
	}
	h.sendDevices(protocol.Snapshot{Note: n})
}

// sendKeptMade sends d the notes made on the Mac that no tablet got yet,
// whole, and forgets them. The caller holds mu.
func (h *Hub) sendKeptMade(d *deviceConn) {
	if len(h.made.ids) == 0 {
		return
	}
	for _, id := range slices.Sorted(maps.Keys(h.made.ids)) {
		if n, ok := h.store.Get(id); ok {
			d.send(protocol.Snapshot{Note: n})
		}
	}
	clear(h.made.ids)
	h.made.save()
}
