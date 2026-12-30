package hub

import (
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// startAgreed starts a hub that holds a note with r1 and r2, and returns
// the tablet's copy, its connection and a live page that shows the note.
func startAgreed(t *testing.T) (*testHub, *note.Note, *fakeDevice, *viewerConn) {
	t.Helper()
	h := startHub(t)
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	n.Kobodraw.Updated = 100
	putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 20, 100))
	sendNote(t, d, n)
	d.send(`{"t":"active","note":"` + testNote + `"}`)
	d.sync()
	return h, n, d, dialViewer(t, h)
}

func (h *testHub) stored(t *testing.T) *note.Note {
	t.Helper()
	n, ok := h.store.Get(testNote)
	if !ok {
		t.Fatal("the hub does not hold the note")
	}
	return n
}

// TestWelcomeTellsOfMacEdits is the reported loss: a note changed on the
// Mac while no tablet was connected keeps its updated time, so only the sum
// tells the tablet to exchange it.
func TestWelcomeTellsOfMacEdits(t *testing.T) {
	h, n, d, v := startAgreed(t)
	known := func() protocol.Known {
		t.Helper()
		d = dialDevice(t, h)
		if !d.welcome.Sums || len(d.welcome.Known) != 1 {
			t.Fatalf("welcome %+v", d.welcome)
		}
		return d.welcome.Known[0]
	}
	d.conn.Close()
	if k := known(); k.Sum != n.Sum() || k.Updated != 100 {
		t.Fatalf("welcome lists %+v, the tablet holds %s", k, n.Sum())
	}
	d.conn.Close()

	r1, _ := v.expect("note").(protocol.Snapshot).Note.Element("r1")
	v.send(fmt.Sprintf(`{"t":"update","note":%q,"el":%s,"base":%d}`, testNote, rectJSON("r1", 9, 100), r1.Version))
	v.send(`{"t":"hover_on","on":true}`)
	v.expect("hover_on") // the one of the connection
	v.expect("hover_on")

	if k := known(); k.Sum == n.Sum() || k.Updated != 100 {
		t.Fatalf("after the edit the welcome lists %+v, the tablet holds %s", k, n.Sum())
	}
	d.send(string(mustEncode(protocol.Snapshot{Note: n})))
	back, ok := d.read().(protocol.Snapshot)
	if !ok {
		t.Fatal("the tablet's copy was not answered with the merged note")
	}
	if el, _ := back.Note.Element("r1"); el.X != 9 || back.Note.Sum() != h.stored(t).Sum() {
		t.Fatalf("answered with r1 %+v", el)
	}
	d.send(string(mustEncode(back)))
	if a, ok := d.read().(protocol.Ack); !ok {
		t.Fatalf("the agreed copy was answered with %#v", a)
	}
}

// TestUndoneDeletionKeepsItsPlace deletes a box under a stroke and puts it
// back: on the hub and on the live page it is under the stroke again, with
// the updated time the tablet gave it.
func TestUndoneDeletionKeepsItsPlace(t *testing.T) {
	h, _, d, v := startAgreed(t)
	v.expect("note")
	at := time.Now().UnixMilli()
	late := at + 5000 // r2 has a time after its deletion
	d.send(`{"t":"update","note":"`+testNote+`","el":`+rectJSON("r2", 20, late)+`}`,
		beginLine("s1"), fmt.Sprintf(`{"t":"end","note":%q,"id":"s1","updated":%d.0}`, testNote, at))
	if e := v.expect("end").(protocol.End); int64(e.Updated) != at {
		t.Errorf("viewer got %+v", e)
	}
	d.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["r1","r2"],"at":%d.0}`, testNote, at),
		fmt.Sprintf(`{"t":"add","note":%q,"after":"","el":%s}`, testNote, rectJSON("r1", 0, 100)),
		fmt.Sprintf(`{"t":"add","note":%q,"after":"r1","el":%s}`, testNote, rectJSON("r2", 20, late)))
	if del := v.expect("delete").(protocol.Delete); int64(del.At) != at {
		t.Errorf("viewer got %+v", del)
	}
	for _, want := range []string{"", "r1"} {
		if a := v.expect("add").(protocol.Add); a.After == nil || *a.After != want {
			t.Errorf("viewer got an add without its place %q: %+v", want, a)
		}
	}
	// Deleted at max(at, updated + 1), and back one millisecond later, as
	// the tablet counts it.
	want := fmt.Sprintf("r1@%d r2@%d s1@%d ", at+1, late+2, at)
	got := ""
	for _, el := range h.stored(t).Elements {
		got += fmt.Sprintf("%s@%d ", el.ID, el.Updated)
	}
	if got != want {
		t.Errorf("the hub holds %s, want %s", got, want)
	}
}

// TestMacDeletionCarriesItsTime checks that tablets and live pages get the
// time the hub remembers a deletion made on the Mac by.
func TestMacDeletionCarriesItsTime(t *testing.T) {
	h, _, d, v := startAgreed(t)
	other := dialViewer(t, h)
	other.expect("note")
	r1, _ := v.expect("note").(protocol.Snapshot).Note.Element("r1")
	v.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["r1"],"base":{"r1":%d}}`, testNote, r1.Version))
	at := d.read().(protocol.Delete).At
	if seen := other.expect("delete").(protocol.Delete).At; at == 0 || seen != at || h.stored(t).Kobodraw.Deleted["r1"] != int64(at) {
		t.Errorf("tablet got %d, page %d, the hub holds %v", at, seen, h.stored(t).Kobodraw.Deleted)
	}
}

func TestTouch(t *testing.T) {
	h, _, d, v := startAgreed(t)
	v.expect("note")
	touch := func(id string, updated int) {
		d.send(fmt.Sprintf(`{"t":"touch","note":%q,"updated":%d}`, id, updated))
		d.sync()
	}
	touch(testNote, 200)
	if m := v.expect("touch").(protocol.Touch); m.Updated != 200 {
		t.Errorf("viewer got %+v", m)
	}
	touch(testNote, 150)
	if got := h.stored(t).Kobodraw.Updated; got != 200 {
		t.Errorf("updated %d, want 200", got)
	}
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	h.saver.Flush()
	h.exports.Flush()
	if !strings.Contains(readString(t, path), `"updated":200,"device"`) {
		t.Error("the export file does not have the new time")
	}

	touch("other-note", 200)
	if h.store.Has("other-note") {
		t.Error("a touch made a note")
	}
	// Strokes that came before their note: the note still has to come whole,
	// so the hub must not look as new as the tablet.
	d.send(strings.Replace(beginLine("s1"), testNote, "other-note", 1))
	touch("other-note", 200)
	if n, _ := h.store.Get("other-note"); n == nil || n.Kobodraw.Updated != 0 {
		t.Errorf("touched placeholder: %+v", n)
	}

	if _, err := h.store.SetDeleted(h.stored(t), 5000); err != nil {
		t.Fatal(err)
	}
	touch(testNote, 300)
	gone, ok := h.store.Deleted(testNote)
	if !ok || gone.Kobodraw.Updated != 200 {
		t.Errorf("a touch changed or brought back a deleted note: %v", ok)
	}
	for _, k := range dialDevice(t, h).welcome.Known {
		if k.ID == testNote && k.Sum != gone.Sum() {
			t.Errorf("welcome lists the deleted note as %+v, want sum %s", k, gone.Sum())
		}
	}
}

// stamps lists the elements as the sum counts them, highlight copies with
// an h.
func stamps(n *note.Note) string {
	out := ""
	for _, el := range n.Elements {
		mark := ""
		if note.IsHighlight(el) {
			mark = "h"
		}
		out += fmt.Sprintf("%s%s@%d ", el.ID, mark, el.Updated)
	}
	return out
}
