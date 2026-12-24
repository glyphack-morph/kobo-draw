package hub

// The book's one file read back: edits made on the Mac reach the book's
// notes, each in its own ids and coordinates, and nothing the tablet
// drew is lost.

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"kobodraw/internal/note"
)

// bookHub is a hub that is not started, holding notes, whose quiet time
// is an hour: a test writes its book canvases (writeCanvas) and reads
// them back (readCanvas) by hand.
func bookHub(t *testing.T, obsidian bool, notes ...*note.Note) *Hub {
	t.Helper()
	h, err := New(Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Obsidian: obsidian, Quiet: time.Hour, MaxWait: time.Hour})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		h.cancel()
		h.flusher.Wait()
		h.lock.Close()
	})
	putNotes(h, notes...)
	return h
}

// putNotes stores the notes as they are, as a tablet's snapshot would.
func putNotes(h *Hub, notes ...*note.Note) {
	for _, n := range notes {
		h.store.Modify(n.ID(), func() *note.Note { return n.Clone() }, func(m *note.Note) error {
			*m = *n.Clone()
			return nil
		})
	}
}

// writeCanvas writes the canvas id as the hub does after a change, and
// returns its path.
func writeCanvas(t *testing.T, h *Hub, id string) string {
	t.Helper()
	h.exportMu.Lock()
	err := h.saveCanvas(id)
	h.exportMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	h.exporter.mu.Lock()
	defer h.exporter.mu.Unlock()
	return h.exporter.written[id].Path
}

// readCanvas reads the canvas id's file as the hub does once it changed,
// and reports whether it had changed.
func readCanvas(h *Hub, id string) bool {
	c, ok := h.exporter.unreadFile(id)
	if ok {
		h.readExport(c)
	}
	return ok
}

// heldNote returns the note as the hub holds it.
func heldNote(t *testing.T, h *Hub, id string) *note.Note {
	t.Helper()
	n, ok := h.store.Get(id)
	if !ok {
		t.Fatalf("no note %s", id)
	}
	return n
}

// macClock moves the time of each file a test saves on, so the hub sees
// every save.
var macClock atomic.Int64

// editCanvas changes the drawing of the canvas file at path as an app on
// the Mac would and saves it.
func editCanvas(t *testing.T, path string, edit func(els []map[string]any) []map[string]any) {
	t.Helper()
	saved := readString(t, path)
	start, end := 0, len(saved)
	if strings.HasSuffix(path, ".md") {
		start = strings.Index(saved, "```json\n") + len("```json\n")
		end = strings.LastIndex(saved, "\n```")
	}
	var scene map[string]any
	if err := json.Unmarshal([]byte(saved[start:end]), &scene); err != nil {
		t.Fatal(err)
	}
	var els []map[string]any
	b, _ := json.Marshal(scene["elements"])
	json.Unmarshal(b, &els)
	scene["elements"] = edit(els)
	b, _ = json.Marshal(scene)
	saveOnMac(t, path, saved[:start]+string(b)+saved[end:])
}

// saveOnMac writes s to path with a later time than any before.
func saveOnMac(t *testing.T, path, s string) {
	t.Helper()
	writeString(t, path, s)
	at := time.Now().Add(time.Duration(macClock.Add(1)) * time.Minute)
	os.Chtimes(path, at, at)
}

// elByID returns the element of els with the id, failing the test when
// there is none.
func elByID(t *testing.T, els []map[string]any, id string) map[string]any {
	t.Helper()
	for _, el := range els {
		if el["id"] == id {
			return el
		}
	}
	t.Fatalf("no element %s", id)
	return nil
}

// drawnOnMac returns a copy of the element of els with the id as a new
// element id at x, y, made on the Mac now.
func drawnOnMac(t *testing.T, els []map[string]any, like, id string, x, y float64) map[string]any {
	t.Helper()
	el := map[string]any{}
	for k, v := range elByID(t, els, like) {
		el[k] = v
	}
	el["id"], el["x"], el["y"], el["groupIds"], el["customData"] = id, x, y, []any{}, nil
	el["updated"], el["version"] = float64(time.Now().UnixMilli()+1000), float64(1)
	return el
}

// without returns els without the element id.
func without(els []map[string]any, id string) []map[string]any {
	return slices.DeleteFunc(els, func(el map[string]any) bool { return el["id"] == id })
}

// changedOnMac marks el changed on the Mac now.
func changedOnMac(el map[string]any) {
	el["updated"], el["version"] = float64(time.Now().UnixMilli()+1000), el["version"].(float64)+1
}

func namedFrameOnMac(id, name string, x, y, w, h float64) map[string]any {
	return map[string]any{"id": id, "type": "frame", "x": x, "y": y, "width": w, "height": h,
		"strokeWidth": float64(1), "name": name, "updated": float64(time.Now().UnixMilli() + 1000), "version": float64(1)}
}

// pageInk is a page note of mechanics for page n, 100 by 200, holding a
// stroke-like rectangle for each id at x 10, y 10 and on.
func pageInk(id string, n int, ids ...string) *note.Note {
	p := pageNoteOf(id, n, ids...)
	for i := range p.Elements {
		p.Elements[i].Updated = 1000
	}
	return p
}

// TestBookEditsReachTheirNotes edits the book's file on the Mac: each edit
// reaches the note it belongs to, in the note's ids and coordinates, and
// the file written again shows it where the owner put it.
func TestBookEditsReachTheirNotes(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		own := ownNoteOf("own1", "Mechanics notes", "r1")
		p2, p5 := pageInk("n2", 2, "r1", "r2"), pageInk("n5", 5, "r1")
		h := bookHub(t, obsidian, own, p2, p5)
		id := bookFile(p5)
		path := writeCanvas(t, h, id)
		got, _ := sceneOf(t, path)
		page2, page5, sheet := got["page_2"], got["page_5"], got["own1_r1"]
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			// Beside page 5, in the gap above it and on the sheet.
			els = append(els, drawnOnMac(t, els, "n5_r1", "macpage5", page5.X+page5.Width+40, page5.Y+30),
				drawnOnMac(t, els, "n5_r1", "macgap", 20, page2.Y+page2.Height+30),
				drawnOnMac(t, els, "n5_r1", "macsheet", sheet.X+40, sheet.Y),
				namedFrameOnMac("macplace", "Budget", page2.X+10, page2.Y+20, 40, 30),
				namedFrameOnMac("macsheetplace", "Notes", sheet.X+10, sheet.Y+10, 40, 30))
			// One of page 2's deleted, one restyled, one moved to page 5.
			els = without(els, "n2_r1")
			r := elByID(t, els, "n5_r1")
			r["strokeColor"] = "#e03131"
			changedOnMac(r)
			moved := elByID(t, els, "n2_r2")
			moved["y"] = page5.Y + 100
			changedOnMac(moved)
			return els
		})
		if !readCanvas(h, id) {
			t.Fatal("the file was not read")
		}
		n2, n5, o := heldNote(t, h, "n2"), heldNote(t, h, "n5"), heldNote(t, h, "own1")
		if _, ok := n2.Element("r1"); ok {
			t.Errorf("obsidian %v: the deletion did not reach page 2: %v", obsidian, elementIDs(n2.Elements))
		}
		if el, ok := n2.Element("macgap"); !ok || el.X != 20 || el.Y != 230 {
			t.Errorf("obsidian %v: the stroke below page 2: %+v", obsidian, el)
		}
		if el, ok := n5.Element("macpage5"); !ok || el.X != 140 || el.Y != 30 {
			t.Errorf("obsidian %v: the stroke beside page 5: %+v", obsidian, el)
		}
		if el, ok := n5.Element("r1"); !ok || el.StrokeColor != "#e03131" {
			t.Errorf("obsidian %v: the restyled stroke: %+v", obsidian, el)
		}
		if _, ok := n2.Element("r2"); ok {
			t.Errorf("obsidian %v: the moved stroke stayed in page 2", obsidian)
		}
		if el, ok := n5.Element("n2_r2"); !ok || el.X != 10 || el.Y != 100 {
			t.Errorf("obsidian %v: the stroke moved to page 5: %+v %v", obsidian, el, elementIDs(n5.Elements))
		}
		if el, ok := o.Element("macsheet"); !ok || el.Y != own.Elements[1].Y || el.X != own.Elements[1].X+40 {
			t.Errorf("obsidian %v: the stroke on the sheet: %+v", obsidian, el)
		}
		if el, ok := n2.Element("macplace"); !ok || el.Name == nil || *el.Name != "Budget" || el.X != 10 || el.Y != 20 {
			t.Errorf("obsidian %v: frame on page 2: %+v", obsidian, el)
		}
		if el, ok := o.Element("macsheetplace"); !ok || el.Name == nil || *el.Name != "Notes" {
			t.Errorf("obsidian %v: frame on the book sheet: %+v", obsidian, el)
		}
		if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
			t.Errorf("obsidian %v: copies kept: %v", obsidian, m)
		}
		// Written again, the file shows each where the owner put it, in
		// its note's ids, by its page: the ink below page 2 moved page 5
		// down.
		writeCanvas(t, h, id)
		after, _ := sceneOf(t, path)
		at := func(canvasID, page string) [2]float64 {
			return [2]float64{after[canvasID].X - after[page].X, after[canvasID].Y - after[page].Y}
		}
		for canvasID, want := range map[[2]string][2]float64{
			{"n5_macpage5", "page_5"}: {page5.Width + 40, 30}, {"n2_macgap", "page_2"}: {20, page2.Height + 30},
			{"n5_n2_r2", "page_5"}: {10, 100}, {"own1_macsheet", "own1_r1"}: {40, 0},
			{"n2_macplace", "page_2"}: {10, 20},
		} {
			if got := at(canvasID[0], canvasID[1]); got != want {
				t.Errorf("obsidian %v: %s at %v from %s, want %v", obsidian, canvasID[0], got, canvasID[1], want)
			}
		}
		if el := after["n2_macplace"]; el.Name == nil || *el.Name != "Budget" {
			t.Errorf("obsidian %v: named frame missing from book file: %+v", obsidian, el)
		}
		if _, ok := after["macpage5"]; ok {
			t.Errorf("obsidian %v: the Mac's id is still in the file", obsidian)
		}
		// Read again, the file it wrote brings nothing new.
		before := heldNote(t, h, "n5")
		if readCanvas(h, id) {
			t.Errorf("obsidian %v: the hub's own write was read", obsidian)
		}
		if !heldNote(t, h, "n5").SameDrawing(before) {
			t.Errorf("obsidian %v: page 5 changed", obsidian)
		}
	}
}

// TestBookLinkEditedOnMac: the canvas has the link of the newest note that
// has one, a link changed in Obsidian is written again, and ink drawn in
// the same save reaches its note.
func TestBookLinkEditedOnMac(t *testing.T) {
	const link = "https://example.org/an-article"
	p2, p5 := pageInk("n2", 2, "r1"), pageInk("n5", 5, "r1")
	p2.Kobodraw.Book.Link = link // n5, the newest, is from before links
	h := bookHub(t, true, p2, p5)
	id := bookFile(p5)
	path := writeCanvas(t, h, id)
	if md := readString(t, path); !strings.Contains(md, "\nlink: "+link+"\n") {
		t.Fatalf("no link in\n%s", md)
	}
	writeString(t, path, strings.Replace(readString(t, path), "link: "+link, "link: other\nmine: kept", 1))
	page5, _ := sceneOf(t, path)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		return append(els, drawnOnMac(t, els, "n5_r1", "macpage5", page5["page_5"].X+30, page5["page_5"].Y+30))
	})
	if !readCanvas(h, id) {
		t.Fatal("the file was not read")
	}
	if n2, n5 := heldNote(t, h, "n2"), heldNote(t, h, "n5"); len(n5.Elements) != 2 || len(n2.Elements) != 1 || n2.Kobodraw.Book.Link != link {
		t.Errorf("n2 %+v, n5 %+v", n2, n5)
	}
	md := readString(t, writeCanvas(t, h, id))
	if !strings.Contains(md, "\nlink: "+link+"\nmine: kept\n") || !strings.Contains(md, "n5_") || strings.Contains(md, "link: other") {
		t.Errorf("written again as\n%s", md)
	}
}

// TestBookOlderSaveKeepsTabletInk saves a copy of the file an app read
// before the hub's last writes, with edits: what the tablet drew or
// changed since stays, an edit of a note the file still shows where it
// is comes in, and edits made on an older layout are kept as a copy.
func TestBookOlderSaveKeepsTabletInk(t *testing.T) {
	p2, p5 := pageInk("n2", 2, "r1"), pageInk("n5", 5, "r1", "r2")
	h := bookHub(t, true, p2, p5)
	id := bookFile(p5)
	path := writeCanvas(t, h, id)
	open := readString(t, path) // what the plugin holds open

	// On the tablet: a new stroke on page 5, and r2 changed.
	f9 := pageInk("x", 5, "f9").Elements[0]
	f9.X, f9.Y, f9.Updated = 50, 50, 2000
	p5.Elements = append(p5.Elements, f9)
	p5.Elements[1].X, p5.Elements[1].Updated = 60, 2000
	putNotes(h, p5)
	writeCanvas(t, h, id)

	// The plugin saves its older copy: r1 restyled, r2 deleted.
	saveOnMac(t, path, open)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		r := elByID(t, els, "n5_r1")
		r["strokeColor"] = "#e03131"
		changedOnMac(r)
		return without(els, "n5_r2")
	})
	readCanvas(h, id)
	n5 := heldNote(t, h, "n5")
	if _, ok := n5.Element("f9"); !ok {
		t.Fatalf("the tablet's new stroke is gone: %v", elementIDs(n5.Elements))
	}
	if r2, ok := n5.Element("r2"); !ok || r2.X != 60 {
		t.Fatalf("the stroke the tablet changed since is gone or changed back: %+v", r2)
	}
	if r1, _ := n5.Element("r1"); r1.StrokeColor != "#e03131" {
		t.Errorf("the edit of a stroke the file shows as it is did not come in: %+v", r1)
	}
	if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
		t.Errorf("copies kept: %v", m)
	}
	writeCanvas(t, h, id)
	if got, _ := sceneOf(t, path); got["n5_f9"].ID == "" || got["n5_r2"].X != 60 {
		t.Errorf("the file lacks the tablet's ink: %v", got)
	}

	// On the tablet: ink just below page 2, which moves page 5 down a
	// little, so the file's older place of page 5's ink still lies in its
	// block.
	open = readString(t, path)
	p2 = heldNote(t, h, "n2")
	far := pageInk("x", 2, "r3").Elements[0]
	far.Y, far.Updated = 215, 3000
	p2.Elements = append(p2.Elements, far)
	putNotes(h, p2)
	writeCanvas(t, h, id)
	saveOnMac(t, path, open)
	var edited string
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		r := elByID(t, els, "n5_r1")
		r["strokeColor"] = "#1971c2"
		changedOnMac(r)
		return append(els, drawnOnMac(t, els, "n5_r1", "macnew", 30, r["y"].(float64)+40))
	})
	edited = readString(t, path)
	readCanvas(h, id)
	n5 = heldNote(t, h, "n5")
	if r1, _ := n5.Element("r1"); r1.StrokeColor != "#e03131" || len(n5.Elements) != 3 {
		t.Errorf("an edit made on the older layout came in: %+v %v", r1, elementIDs(n5.Elements))
	}
	m := macEdits(t, filepath.Dir(path))
	if len(m) != 1 || readString(t, m[0]) != edited {
		t.Fatalf("the edits were not kept as a copy: %v", m)
	}
	writeCanvas(t, h, id)
	if got, _ := sceneOf(t, path); got["n2_r3"].ID == "" || got["n5_r1"].StrokeColor != "#e03131" || got["macnew"].ID != "" {
		t.Errorf("file %v", got)
	}
	if readString(t, m[0]) != edited {
		t.Error("the copy changed with the file")
	}
}

// TestBookOlderSaveWithoutHardLinks: on a file system without hard links
// (a network share, some synced folders) the copy is a copy of the bytes,
// and all else works the same.
func TestBookOlderSaveWithoutHardLinks(t *testing.T) {
	defer func(link func(string, string) error) { linkFile = link }(linkFile)
	linkFile = func(from, to string) error {
		return &os.LinkError{Op: "link", Old: from, New: to, Err: errors.ErrUnsupported}
	}
	TestBookOlderSaveKeepsTabletInk(t)
}

// TestBookEditsOfWhatTheHubMakes moves a page's picture, retypes a page's
// label and edits and deletes the copies of a highlight, and draws a new
// one: none of it reaches a note, and the next write puts it all back.
func TestBookEditsOfWhatTheHubMakes(t *testing.T) {
	const data = `{"kobodraw":true,"kobodraw_highlight":{"text":"two words","page":1,"datetime":"2026-12-18 10:00:00","color":"yellow"}}`
	p := pageInk("n1", 1, "hl1", "hl2", "s1")
	for i := range p.Elements[:2] {
		p.Elements[i].CustomData, p.Elements[i].Locked = json.RawMessage(data), true
	}
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	before, _ := sceneOf(t, path)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		page := elByID(t, els, "page_1")
		page["x"] = 300.0
		changedOnMac(page)
		for _, el := range els {
			if el["text"] == "p. 1" {
				el["text"], el["originalText"] = "p. 1!", "p. 1!"
				changedOnMac(el)
			}
		}
		hl := elByID(t, els, "n1_hl1")
		hl["backgroundColor"] = "#e03131"
		changedOnMac(hl)
		fake := drawnOnMac(t, els, "n1_hl1", "machl", 40, 40)
		fake["customData"] = map[string]any{"kobodraw_highlight": map[string]any{"text": "made on the Mac"}}
		return append(without(els, "n1_hl2"), fake)
	})
	readCanvas(h, id)
	if n := heldNote(t, h, "n1"); !n.SameDrawing(p) {
		t.Errorf("a note changed: %v", elementIDs(n.Elements))
	}
	if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
		t.Errorf("copies kept: %v", m)
	}
	writeCanvas(t, h, id)
	after, _ := sceneOf(t, path)
	for canvasID, el := range before {
		if a := after[canvasID]; filePrint(a) != filePrint(el) {
			t.Errorf("%s not put back: %+v", canvasID, a)
		}
	}
	if len(after) != len(before) {
		t.Errorf("elements %v", after)
	}
}

// TestBookEarlierLayout edits a page note of an earlier layout of a
// flowing book, in its column right of the main one: the edits reach that
// layout's note, in its coordinates.
func TestBookEarlierLayout(t *testing.T) {
	epub := func(id, layout string, updated int64) *note.Note {
		pn := pageInk(id, 68, "r1")
		pn.Kobodraw.Book.File = "/mnt/onboard/Books/Classical Mechanics.epub"
		pn.Kobodraw.Page.W, pn.Kobodraw.Page.H, pn.Kobodraw.Page.Layout = 1264, 1680, layout
		pn.Kobodraw.Updated = updated
		return pn
	}
	small, large := epub("s", "1339990873 68 1264x1680", 10), epub("l", "77 120 1264x1680", 20)
	// The own note's sheet reaches over the earlier layout's column.
	own := ownNoteOf("own1", "Mechanics notes", "wide")
	own.Elements[1].X = 1500
	h := bookHub(t, true, small, large, own)
	id := bookFile(small)
	path := writeCanvas(t, h, id)
	got, _ := sceneOf(t, path)
	col := got["page_c1_68"]
	if got["own1_wide"].X < col.X {
		t.Fatalf("the sheet does not reach over the column: %+v", got["own1_wide"])
	}
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		r := elByID(t, els, "s_r1")
		r["x"] = r["x"].(float64) + 5
		changedOnMac(r)
		wide := elByID(t, els, "own1_wide")
		wide["strokeColor"] = "#e03131"
		changedOnMac(wide)
		return append(els, drawnOnMac(t, els, "s_r1", "macsmall", col.X+100, col.Y+100))
	})
	readCanvas(h, id)
	if w, ok := heldNote(t, h, "own1").Element("wide"); !ok || w.StrokeColor != "#e03131" {
		t.Errorf("the edit of the sheet's ink over the column left the sheet: %+v", w)
	}
	s, l := heldNote(t, h, "s"), heldNote(t, h, "l")
	if r, _ := s.Element("r1"); r.X != 5 {
		t.Errorf("the moved stroke: %+v", r)
	}
	if el, ok := s.Element("macsmall"); !ok || el.X != 100 || el.Y != 100 {
		t.Errorf("the new stroke: %+v %v", el, elementIDs(s.Elements))
	}
	if !l.SameDrawing(large) {
		t.Errorf("the main layout's note changed: %v", elementIDs(l.Elements))
	}
}

// TestBookTwoTabletsOnOnePage: two notes of one page, from two tablets.
// A new stroke on the page goes to the first of them; an edit of the
// second's stroke goes to the second.
func TestBookTwoTabletsOnOnePage(t *testing.T) {
	a, b := pageInk("a5", 5, "f1"), pageInk("b5", 5, "f1")
	a.Kobodraw.Created, b.Kobodraw.Created = 1, 2
	b.Elements[0].X = 50
	h := bookHub(t, true, a, b)
	id := bookFile(a)
	path := writeCanvas(t, h, id)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		r := elByID(t, els, "b5_f1")
		r["strokeColor"] = "#e03131"
		changedOnMac(r)
		return append(els, drawnOnMac(t, els, "a5_f1", "macnew", 30, 30))
	})
	readCanvas(h, id)
	if el, ok := heldNote(t, h, "a5").Element("macnew"); !ok || el.X != 30 {
		t.Errorf("the new stroke: %+v", el)
	}
	if el, _ := heldNote(t, h, "b5").Element("f1"); el.StrokeColor != "#e03131" {
		t.Errorf("the second tablet's stroke: %+v", el)
	}
	if f, _ := heldNote(t, h, "a5").Element("f1"); f.StrokeColor == "#e03131" {
		t.Error("the edit went to the first tablet's f1")
	}
}

// asBook8 makes the record of the canvas id what 0.14.0 book.8 kept of
// the file it wrote one way: its stamp, its pictures and the hash of its
// drawing, nothing to read it back by.
func asBook8(t *testing.T, h *Hub, id string) {
	t.Helper()
	h.exporter.mu.Lock()
	defer h.exporter.mu.Unlock()
	w := h.exporter.written[id]
	_, els := sceneOf(t, w.Path)
	h.exporter.keep(id, &written{Path: w.Path, Size: w.Size, Mod: w.Mod, Meta: drawingHash(els), Files: w.Files})
}

// TestBookFileFromBook8: the first run after 0.14.0 book.8 finds the file
// it wrote one way. Saved by the plugin without an edit, it is written
// over; edited by the owner, it is kept as a copy first, and the owner's
// text stays in the file. Either way the file is read back from then on.
func TestBookFileFromBook8(t *testing.T) {
	for _, edit := range []string{"none", "plugin", "owner"} {
		own, p3 := ownNoteOf("own1", "Mechanics notes", "r1"), pageInk("n3", 3, "r1")
		h := bookHub(t, true, own, p3)
		id := bookFile(p3)
		path := writeCanvas(t, h, id)
		asBook8(t, h, id)
		var edited string
		switch edit {
		case "plugin":
			pluginSave(t, path)
		case "owner":
			editCanvas(t, path, func(els []map[string]any) []map[string]any {
				return append(els, drawnOnMac(t, els, "n3_r1", "macnew", 40, 40))
			})
			saveOnMac(t, path, strings.Replace(readString(t, path), "# Excalidraw Data", "My thoughts.\n\n# Excalidraw Data", 1))
			edited = readString(t, path)
		}
		if read := readCanvas(h, id); read != (edit != "none") {
			t.Fatalf("%s: read %v", edit, read)
		}
		p3.Kobodraw.Updated++ // a change on the tablet
		p3.Elements[0].X++
		putNotes(h, p3)
		writeCanvas(t, h, id)
		m := macEdits(t, filepath.Dir(path))
		if (edit == "owner") != (len(m) == 1) || (len(m) == 1 && readString(t, m[0]) != edited) {
			t.Fatalf("%s: copies %v", edit, m)
		}
		got, _ := sceneOf(t, path)
		if got["n3_r1"].X != p3.Elements[0].X || got["macnew"].ID != "" || !h.exporter.twoWay(id) {
			t.Errorf("%s: file %v", edit, got)
		}
		if edit == "owner" && !strings.Contains(readString(t, path), "My thoughts.\n") {
			t.Errorf("the owner's text is gone")
		}
		if n := heldNote(t, h, "n3"); len(n.Elements) != 1 {
			t.Errorf("%s: an edit of the one way file reached the note: %v", edit, elementIDs(n.Elements))
		}
	}
}

// TestBookHalfWrittenFile: a file that cannot be read yet, as one a sync
// app is still writing, is not read and not written over; once whole, it
// is read.
func TestBookHalfWrittenFile(t *testing.T) {
	p := pageInk("n1", 1, "r1")
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	whole := readString(t, path)
	saveOnMac(t, path, whole[:len(whole)/2])
	readCanvas(h, id)
	p.Elements[0].X, p.Kobodraw.Updated = 7, 5
	putNotes(h, p)
	writeCanvas(t, h, id)
	if readString(t, path) != whole[:len(whole)/2] || len(listDir(t, filepath.Dir(path))) != 1 {
		t.Fatalf("the half written file was written over or the canvas went elsewhere: %v", listDir(t, filepath.Dir(path)))
	}
	saveOnMac(t, path, whole)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		return append(els, drawnOnMac(t, els, "n1_r1", "macnew", 40, 40))
	})
	readCanvas(h, id)
	n := heldNote(t, h, "n1")
	if r, _ := n.Element("r1"); r.X != 7 {
		t.Errorf("the tablet's change was undone: %+v", r)
	}
	if _, ok := n.Element("macnew"); !ok {
		t.Errorf("the whole file's edit did not come in: %v", elementIDs(n.Elements))
	}
	writeCanvas(t, h, id)
	if got, _ := sceneOf(t, path); got["n1_r1"].X != 7 || got["n1_macnew"].ID == "" {
		t.Errorf("file %v", got)
	}
}

// TestBookChangeWaitsForTheRead: a tablet change made while the file
// could not be read is written once the file is read, even when the file,
// back whole, shows just what the hub wrote last.
func TestBookChangeWaitsForTheRead(t *testing.T) {
	p := pageInk("n1", 1, "r1")
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	whole := readString(t, path)
	saveOnMac(t, path, whole[:len(whole)/2])
	readCanvas(h, id)
	p.Elements[0].X, p.Kobodraw.Updated = 7, 5
	putNotes(h, p)
	writeCanvas(t, h, id)
	touched(h, id)
	saveOnMac(t, path, whole)
	readCanvas(h, id)
	if !touched(h, id) {
		t.Fatal("the waiting change is not written")
	}
	writeCanvas(t, h, id)
	if got, _ := sceneOf(t, path); got["n1_r1"].X != 7 {
		t.Errorf("file %v", got)
	}
}

// TestBookMacElementInAnOlderSave: an element drawn on the Mac keeps its
// id in its note, and the canvas shows it under its note's prefix once
// written again. An app that saves the copy it held before that write
// shows it under its first id: it is still the note's element, and what
// the tablet changed of it since stays.
func TestBookMacElementInAnOlderSave(t *testing.T) {
	p := pageInk("n1", 1, "r1")
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		return append(els, drawnOnMac(t, els, "n1_r1", "macnew", 40, 40))
	})
	readCanvas(h, id)
	open := readString(t, path)
	n := heldNote(t, h, "n1")
	mac, _ := n.Element("macnew")
	mac.X, mac.Updated = 70, mac.Updated+5000 // changed on the tablet
	putNotes(h, n)
	writeCanvas(t, h, id)
	saveOnMac(t, path, open)
	readCanvas(h, id)
	n = heldNote(t, h, "n1")
	if el, _ := n.Element("macnew"); el.X != 70 || len(n.Elements) != 2 {
		t.Errorf("the older save undid the tablet's change or doubled the element: %+v %v", el, elementIDs(n.Elements))
	}
}
