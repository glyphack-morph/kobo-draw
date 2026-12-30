package hub

import (
	"fmt"
	"log"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// handleDevice applies one message from a tablet's stroke connection and
// returns the reply to send back, if any.
func (h *Hub) handleDevice(m protocol.Message) (protocol.Message, error) {
	switch m := m.(type) {
	case protocol.Hello:
		need := h.allMissingFiles()
		h.mu.Lock()
		defer h.mu.Unlock()
		return h.welcome(need), nil
	case protocol.Snapshot:
		return h.applySnapshot(m)
	case protocol.Active:
		if err := h.setActive(m.Note); err != nil {
			return nil, err
		}
		return h.backgroundFor(m.Note), nil
	case protocol.Hover:
		h.relay(m.Note, m)
		return nil, nil
	case protocol.Mouse:
		h.relay(m.Note, m)
		return nil, nil
	case protocol.Screen:
		h.setScreen(m)
		return nil, nil
	case protocol.Screenshot:
		return h.requestScreenshot(m), nil
	case protocol.Background:
		if m.Taken {
			h.bg.take(m.Note, m.Rev)
			return nil, nil
		}
		if !m.Cleared {
			return nil, nil
		}
		return nil, h.clearBackground(m.Note)
	case protocol.NoteEvent:
		return nil, h.applyEvent(m)
	}
	return nil, nil
}

// welcome lists every note the hub holds, with need, the pictures it lacks
// (allMissingFiles). The caller holds mu, so no change made on the Mac falls
// between the list and the lines that follow it.
func (h *Hub) welcome(need []protocol.FileRef) protocol.Welcome {
	w := protocol.Welcome{Proto: protocol.Proto, Known: []protocol.Known{}, Hover: h.hover, Need: need, Files: true, Reports: true, Clips: true, Frames: true, Sums: true}
	sums := h.store.Sums()
	for _, s := range h.store.List() {
		w.Known = append(w.Known, protocol.Known{ID: s.ID, Updated: s.Updated, Sum: sums[s.ID]})
	}
	w.Deleted = deletedNotes(h.store.AllDeleted())
	for _, d := range w.Deleted {
		w.Known = append(w.Known, protocol.Known{ID: d.ID, Updated: d.Updated, Sum: sums[d.ID]})
	}
	return w
}

// relay sends a pen position, click or scroll to the viewers watching its
// note. It is never stored.
func (h *Hub) relay(id string, m protocol.Message) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.broadcastNote(id, m)
}

// setScreen stores the tablet's screen size and tells every viewer. A size
// that is not positive is ignored.
func (h *Hub) setScreen(m protocol.Screen) {
	if m.W <= 0 || m.H <= 0 {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	h.screen = m
	h.broadcastAll(m)
}

// requestScreenshot forwards a screenshot request to every viewer. With no
// viewer connected it returns the background error to send to the device.
func (h *Hub) requestScreenshot(m protocol.Screenshot) protocol.Message {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.viewers) == 0 {
		return protocol.Background{Note: m.Note, Error: "The Mac screen picture needs the Hammerspoon overlay on the Mac."}
	}
	h.broadcastAll(m)
	return nil
}

// setHoverLocked stores whether the device should stream hover positions and tells
// every device and every viewer. The caller holds mu.
func (h *Hub) setHoverLocked(on bool) {
	h.hover = on
	m := protocol.HoverOn{On: on}
	h.sendDevices(m)
	h.broadcastAll(m)
}

// applySnapshot merges a full note from the tablet into the stored one. A
// note the merge changed is written to disk at once; one it left as it was
// is not written at all. It returns the merged note when its elements are
// not those of the tablet's copy, and an ack otherwise. Viewers get the
// merged note unless the tablet's copy draws the same as the one the hub
// held, since they already saw every live event that built that copy. A note
// deleted on the Mac comes back when the snapshot brings ink the deleted
// copy did not hold or the owner restored it on the tablet, and stays
// deleted otherwise (see staysDeleted).
func (h *Hub) applySnapshot(m protocol.Snapshot) (protocol.Message, error) {
	if m.Note == nil {
		return nil, fmt.Errorf("note message without a note")
	}
	if err := m.Note.Validate(); err != nil {
		return nil, err
	}
	snap := m.Note
	id := snap.ID()
	snap.Kobodraw.DeletedAt = 0
	h.mu.Lock()
	gone, deleted := h.store.Deleted(id)
	if deleted && staysDeleted(gone, snap) {
		h.mu.Unlock()
		return protocol.Ack{Note: id, Updated: snap.Kobodraw.Updated, Deleted: gone.Kobodraw.DeletedAt}, nil
	}
	same, created := false, false
	var res note.Merged
	var merged *note.Note
	create := func() *note.Note {
		created = true
		return placeholder(id, snap.Name(), snap.Kobodraw.Created)
	}
	err := h.store.Modify(id, create, func(n *note.Note) error {
		same = !created && !deleted && n.SameDrawing(snap)
		var err error
		if res, err = n.Merge(snap); err != nil {
			return err
		}
		if res.Diverged || !same {
			merged = n.Clone()
		}
		return nil
	})
	if err != nil {
		h.mu.Unlock()
		return nil, err
	}
	changed := created || !same || res.Changed
	if merged != nil && !same {
		h.broadcastNote(id, protocol.Snapshot{Note: merged})
	}
	if changed {
		h.broadcastAll(protocol.Notes{Notes: h.store.List()})
	}
	h.mu.Unlock()
	if changed {
		if _, err := h.store.Save(id); err != nil {
			return nil, err
		}
		h.saver.Touch(id)
	}
	if res.Diverged {
		return protocol.Snapshot{Note: merged}, nil
	}
	return protocol.Ack{Note: id, Updated: snap.Kobodraw.Updated}, nil
}

// applyMacEdit applies an element change made on the Mac, on the live page
// or in an export file (readback.go), to a note the hub holds, then sends
// the stored result to the viewers of that note other than from and to
// every tablet. A changed element gets an updated time later than the
// stored copy's, so it wins over that copy wherever the two meet. From a
// live page only what the page saw is applied (see pageSaw). An edit from
// a live page is saved at once, since no tablet may hold it yet. Edits out
// of an export file stand in that file, so their caller saves the note once,
// after the last of them. The export waits for the quiet time like any
// change. The caller holds mu.
func (h *Hub) applyMacEdit(from *viewer, ev protocol.NoteEvent) error {
	id := ev.NoteID()
	if ev = stamped(ev); ev == nil {
		return nil
	}
	out := ev
	var back []protocol.Message
	err := h.store.Modify(id, nil, func(n *note.Note) error {
		if from != nil {
			if ev, back = from.saw(n, ev); ev == nil {
				return nil
			}
		}
		ev = after(ev, n)
		if err := n.Apply(ev); err != nil {
			return err
		}
		out = withStored(ev, n)
		from.stored(n, out)
		return nil
	})
	for _, m := range back {
		from.send(mustEncode(m))
	}
	if err != nil || ev == nil {
		return err
	}
	frame := mustEncode(out)
	for v := range h.viewers {
		if v != from && v.watching(h.active) == id {
			v.send(frame)
		}
	}
	h.sendDevices(out)
	if from != nil {
		h.flusher.Touch(id)
	}
	h.saver.Touch(id)
	return nil
}

// saw returns the part of an edit from a live page that changes only
// copies the page held: an element may be changed or deleted when the
// page's base is the version the hub holds, or the version the page's own
// last edit was stored with. An element the hub deleted since the page
// held it stays deleted. It also returns the lines that show the page the
// hub's copy of what it may not change. nil leaves nothing to apply.
func (v *viewer) saw(n *note.Note, ev protocol.NoteEvent) (protocol.NoteEvent, []protocol.Message) {
	held := func(id string, base int64, sent bool) bool {
		cur, ok := n.Element(id)
		own, mine := v.own[n.ID()+"/"+id]
		if !ok {
			return !sent && !mine
		}
		return (sent && cur.Version == base) || (mine && cur.Version == own)
	}
	var back []protocol.Message
	switch m := ev.(type) {
	case protocol.Update:
		base, sent := int64(0), m.Base != nil
		if sent {
			base = *m.Base
		}
		if held(m.El.ID, base, sent) {
			return m, nil
		}
		if cur, ok := n.Element(m.El.ID); ok {
			return nil, []protocol.Message{protocol.Update{Note: m.Note, El: cur.Clone()}}
		}
		return nil, []protocol.Message{protocol.Delete{Note: m.Note, IDs: []string{m.El.ID}}}
	case protocol.Delete:
		var ids []string
		for _, id := range m.IDs {
			base, sent := m.Base[id]
			if cur, ok := n.Element(id); ok && !held(id, base, sent) {
				back = append(back, protocol.Update{Note: m.Note, El: cur.Clone()})
				continue
			}
			ids = append(ids, id)
		}
		if len(ids) == 0 {
			return nil, back
		}
		return protocol.Delete{Note: m.Note, IDs: ids, At: m.At}, back
	}
	return ev, nil
}

// stored notes the versions the viewer's own edit was stored with. A nil
// viewer is the export file.
func (v *viewer) stored(n *note.Note, ev protocol.NoteEvent) {
	if v == nil {
		return
	}
	if v.own == nil {
		v.own = map[string]int64{}
	}
	switch m := ev.(type) {
	case protocol.Update:
		v.own[n.ID()+"/"+m.El.ID] = m.El.Version
	case protocol.Delete:
		for _, id := range m.IDs {
			delete(v.own, n.ID()+"/"+id)
		}
	}
}

// stamped returns the events the Mac may send: add and update, turned into
// an update whose element has an updated time, and delete with its time, so
// the tablet remembers the deletion as the hub does. Others give nil. A
// picture's bytes are stored before its element comes, so an image is saved.
func stamped(ev protocol.NoteEvent) protocol.NoteEvent {
	switch m := ev.(type) {
	case protocol.Add:
		return stamped(protocol.Update{Note: m.Note, El: m.El})
	case protocol.Update:
		if m.El.Updated == 0 {
			m.El.Updated = time.Now().UnixMilli()
		}
		if m.El.Type == excalidraw.Image {
			m.El.Status = "saved"
		}
		return m
	case protocol.Delete:
		m.At = note.Time(time.Now().UnixMilli())
		return m
	}
	return nil
}

// after returns an update whose element is newer than the copy n holds.
// Other events come back unchanged.
func after(ev protocol.NoteEvent, n *note.Note) protocol.NoteEvent {
	m, ok := ev.(protocol.Update)
	if !ok {
		return ev
	}
	if cur, ok := n.Element(m.El.ID); ok {
		m.El.Updated = max(m.El.Updated, cur.Updated+1)
	}
	return m
}

// applyEvent applies an incremental change. An event for a note the hub does
// not hold creates an empty note named after its id with updated 0, so any
// later snapshot from the tablet replaces it. A note deleted on the Mac
// comes back when its ink changes, not when it is only looked at or the book
// is highlighted (inkless). A touch changes only a note the hub holds.
func (h *Hub) applyEvent(ev protocol.NoteEvent) error {
	id := ev.NoteID()
	if !excalidraw.ValidID(id) {
		return fmt.Errorf("%s: note id %q is not valid", ev.Kind(), id)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	gone, deleted := h.store.Deleted(id)
	if deleted && inkless(ev, gone) {
		return nil
	}
	if _, touch := ev.(protocol.Touch); touch && !h.store.Has(id) {
		return nil
	}
	created := false
	stub := func() *note.Note {
		created = true
		return placeholder(id, id, time.Now().Unix())
	}
	out, file := ev, ""
	err := h.store.Modify(id, stub, func(n *note.Note) error {
		if err := n.Apply(ev); err != nil {
			return err
		}
		out, file = withStored(ev, n), fileOf(n)
		return nil
	})
	if err != nil {
		return err
	}
	if deleted {
		h.showAgain(id)
	} else {
		h.broadcastNote(id, out)
	}
	if _, view := ev.(protocol.View); !view || created {
		// Where the owner looks is written with the next change: a note and
		// its export file are megabytes, and every pan sends a view.
		h.saver.Touch(id)
		h.exports.Touch(file) // save does so too, but the pen may write past a save
	}
	if _, renamed := ev.(protocol.Rename); created || deleted || renamed {
		h.broadcastAll(protocol.Notes{Notes: h.store.List()})
	}
	if h.active == "" && startsDrawing(ev) {
		h.setActiveLocked(id)
	}
	return nil
}

// showAgain sends a deleted note that came back to its viewers, which let
// go of it when it left the list of notes. The caller holds mu.
func (h *Hub) showAgain(id string) {
	if n, ok := h.store.Get(id); ok {
		h.broadcastNote(id, protocol.Snapshot{Note: n})
	}
}

// placeholder returns a new empty note whose updated time is 0.
func placeholder(id, name string, created int64) *note.Note {
	n := note.New(id, name, created)
	n.Kobodraw.Updated = 0
	return n
}

// withStored returns the event to send on: element events carry the
// element as stored, completed and with its bumped version, and points
// the stroke's version, so a live page knows which copy it holds. A live
// page's bases are left out.
func withStored(ev protocol.NoteEvent, n *note.Note) protocol.NoteEvent {
	switch m := ev.(type) {
	case protocol.Begin:
		m.El = stored(n, m.El)
		return m
	case protocol.Add:
		m.El = stored(n, m.El)
		return m
	case protocol.Update:
		m.El, m.Base = stored(n, m.El), nil
		return m
	case protocol.Delete:
		m.Base = nil
		return m
	case protocol.Pts:
		m.Version = stored(n, excalidraw.Element{ID: m.ID}).Version
		return m
	case protocol.End:
		m.Version = stored(n, excalidraw.Element{ID: m.ID}).Version
		return m
	}
	return ev
}

func stored(n *note.Note, el excalidraw.Element) excalidraw.Element {
	if s, ok := n.Element(el.ID); ok {
		return s.Clone()
	}
	return el
}

func startsDrawing(ev protocol.NoteEvent) bool {
	switch ev.(type) {
	case protocol.Begin, protocol.Add:
		return true
	}
	return false
}

func (h *Hub) setActive(id string) error {
	if id != "" && !excalidraw.ValidID(id) {
		return fmt.Errorf("active: note id %q is not valid", id)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	h.setActiveLocked(id)
	return nil
}

// setActiveLocked records the tablet's note, tells every viewer, and sends the
// full note to viewers that follow the tablet. The caller holds mu.
func (h *Hub) setActiveLocked(id string) {
	changed := h.active != id
	h.active = id
	h.broadcastAll(protocol.Active{Note: id})
	if !changed {
		return
	}
	snap, ok := h.snapshot(id)
	if !ok {
		return
	}
	for v := range h.viewers {
		if v.pinned == "" {
			v.send(snap)
		}
	}
}

// snapshot returns the encoded full note message for id.
func (h *Hub) snapshot(id string) ([]byte, bool) {
	n, ok := h.store.Get(id)
	if !ok {
		return nil, false
	}
	b, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		log.Printf("encode note %s: %v", id, err)
		return nil, false
	}
	return b, true
}
