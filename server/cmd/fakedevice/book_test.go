package main

import (
	"bytes"
	"encoding/json"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/hub"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

func TestFakeTabletSendsBook(t *testing.T) {
	export := t.TempDir()
	h, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond},
		fakeBook("Dune", []string{"Frank Herbert"}))
	if err := d.add(d.bookRef(d.text("#1e1e1e", 10, 10, 20, "margin note"), 7)); err != nil {
		t.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		t.Fatal(err)
	}
	// The note is the book's own note: it shows in the book's one file,
	// named after it.
	path := filepath.Join(export, "Pictures.excalidraw.md")
	want := [][]byte{[]byte("\nbook: \"[[Dune]]\"\nauthor:\n  - \"[[Frank Herbert]]\"\n"), []byte("\n[[Dune]]\n"),
		[]byte(`"kobodraw_ref":{`), []byte(`"pos0":"/body/DocFragment[7]/body/p[1]/text().0"`), []byte("\nkobodraw-id: book-")}
	deadline := time.Now().Add(5 * time.Second)
	for {
		md, _ := os.ReadFile(path)
		missing := 0
		for _, w := range want {
			if !bytes.Contains(md, w) {
				missing++
			}
		}
		if missing == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("Obsidian file of the book:\n%s", md)
		}
		time.Sleep(20 * time.Millisecond)
	}
	doc := get(t, h, "/api/notes/"+d.note.ID()+".excalidraw")
	if !bytes.Contains(doc, []byte(`"book":{"title":"Dune","authors":["Frank Herbert"],"file":"/mnt/onboard/Books/Dune.epub","id":"`)) {
		t.Errorf(".excalidraw export without the book: %.400s", doc)
	}
}

// TestFakeTabletGetsBookEdits draws in the book's one file on the Mac: a
// stroke beside page 5, a stroke on the sheet of the book's own note and
// a stroke of page 5 deleted. The tablet gets each as an edit of the note
// it belongs to, in the note's own ids and coordinates.
func TestFakeTabletGetsBookEdits(t *testing.T) {
	export := t.TempDir()
	_, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond},
		fakeBook("Dune", []string{"Frank Herbert"}))
	if err := d.add(d.box(excalidraw.Rectangle, "#1e1e1e", 10, 10, 40, 20)); err != nil {
		t.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		t.Fatal(err)
	}
	pages := map[int]*note.Note{}
	for _, n := range []int{2, 5} {
		p := note.New(newNoteID()+"p"+string(rune('0'+n)), "Dune", time.Now().Unix())
		p.Kobodraw.Book, p.Kobodraw.Page = d.book, &note.Page{N: n, W: 600, H: 800, Of: 10}
		for _, id := range []string{"r1", "r2"} {
			el := d.newElement(excalidraw.Rectangle, id)
			el.X, el.Y, el.Width, el.Height = 20, 20, 30, 30
			p.Elements = append(p.Elements, el)
		}
		if err := d.t.PutNote(p); err != nil {
			t.Fatal(err)
		}
		pages[n] = p
	}
	p5 := pages[5]
	path := filepath.Join(export, "Pictures.excalidraw.md")
	var els map[string]excalidraw.Element
	deadline := time.Now().Add(5 * time.Second)
	for els = sceneElements(t, path); els[p5.ID()+"_r2"].ID == "" || els[d.note.ID()+"_r1"].ID == ""; els = sceneElements(t, path) {
		if time.Now().After(deadline) {
			t.Fatalf("the book's file lacks the notes: %v", els)
		}
		time.Sleep(20 * time.Millisecond)
	}
	page5, sheet := els["page_5"], els[d.note.ID()+"_r1"]
	editScene(t, path, func(scene []map[string]any) []map[string]any {
		var out []map[string]any
		for _, el := range scene {
			if el["id"] != p5.ID()+"_r1" {
				out = append(out, el)
			}
		}
		stroke := func(id string, x, y float64) map[string]any {
			return map[string]any{"id": id, "type": "freedraw", "x": x, "y": y, "width": 30, "height": 5, "strokeColor": "#e03131",
				"points": [][2]float64{{0, 0}, {30, 5}}, "pressures": []float64{}, "simulatePressure": true,
				"updated": time.Now().UnixMilli() + 1000, "version": 1, "groupIds": []string{}}
		}
		return append(out, stroke("macbeside", page5.X+page5.Width+40, page5.Y+30), stroke("macsheet", sheet.X+40, sheet.Y))
	})

	want := map[string]bool{"beside page 5": false, "on the sheet": false, "deleted on page 5": false}
	timeout := time.After(5 * time.Second)
	for !want["beside page 5"] || !want["on the sheet"] || !want["deleted on page 5"] {
		select {
		case ev := <-d.t.Edits():
			switch m := ev.Msg.(type) {
			case protocol.Update:
				switch {
				case m.Note == p5.ID() && m.El.ID == "macbeside" && m.El.X == 640 && m.El.Y == 30:
					want["beside page 5"] = true
				case m.Note == d.note.ID() && m.El.ID == "macsheet" && m.El.X == 50 && m.El.Y == 10:
					want["on the sheet"] = true
				default:
					t.Errorf("unexpected update of %s: %+v", m.Note, m.El)
				}
			case protocol.Delete:
				if m.Note != p5.ID() || len(m.IDs) != 1 || m.IDs[0] != "r1" {
					t.Errorf("unexpected delete %+v", m)
				}
				want["deleted on page 5"] = true
			}
		case <-timeout:
			t.Fatalf("the tablet got only %v", want)
		}
	}
}

// sceneElements returns the elements of the Obsidian file at path by id,
// none when it cannot be read yet.
func sceneElements(t *testing.T, path string) map[string]excalidraw.Element {
	t.Helper()
	out := map[string]excalidraw.Element{}
	b, err := os.ReadFile(path)
	if err != nil {
		return out
	}
	f, err := excalidraw.ParseObsidian(b)
	if err != nil {
		return out
	}
	raw, err := f.Scene()
	if err != nil {
		return out
	}
	scene, err := excalidraw.ParseScene(raw)
	if err != nil {
		return out
	}
	els, _ := scene.DecodeElements()
	for _, el := range els {
		if !el.IsDeleted {
			out[el.ID] = el
		}
	}
	return out
}

// editScene changes the drawing of the Obsidian file at path as an app on
// the Mac would, and saves it later than any save before.
func editScene(t *testing.T, path string, edit func([]map[string]any) []map[string]any) {
	t.Helper()
	md, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	s := string(md)
	start := strings.Index(s, "```json\n") + len("```json\n")
	end := strings.LastIndex(s, "\n```")
	var scene map[string]any
	if err := json.Unmarshal([]byte(s[start:end]), &scene); err != nil {
		t.Fatal(err)
	}
	var els []map[string]any
	b, _ := json.Marshal(scene["elements"])
	json.Unmarshal(b, &els)
	scene["elements"] = edit(els)
	b, _ = json.Marshal(scene)
	if err := os.WriteFile(path, []byte(s[:start]+string(b)+s[end:]), 0o644); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Duration(sceneClock.Add(1)) * time.Minute)
	os.Chtimes(path, later, later)
}

// sceneClock moves the time of each save of editScene, so the hub sees
// every one.
var sceneClock atomic.Int64

// TestFakeTabletBookRoundTrip edits the book's file on the Mac, with
// every page shown, and checks the lines the tablet gets: an edit of a
// page note, a stroke on the book's own note, a deletion, a stroke moved
// from page 2 to page 5 (a delete in page 2's note, an update in page
// 5's under its canvas id), and a stroke on page 3, which has no note,
// which makes that note as one whole note line. A page note the tablet
// sends as it held it before is answered with the Mac's edits. A note
// made while no tablet is connected reaches the next tablet that
// connects, whole, once.
//
// With KOBODRAW_ROUNDTRIP_DIR set it writes there the tablet's notes as
// they were before the edit (notes/<id>.json) and the lines the hub sent
// (lines.ndjson), for the tablet's own sync client to apply.
func TestFakeTabletBookRoundTrip(t *testing.T) {
	export := t.TempDir()
	_, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond, BookPages: hub.BookPagesAll},
		fakeBook("Dune", []string{"Frank Herbert"}))
	if err := d.add(d.box(excalidraw.Rectangle, "#1e1e1e", 10, 10, 40, 20)); err != nil {
		t.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		t.Fatal(err)
	}
	tablet := []*note.Note{d.note.Clone()}
	pages := map[int]*note.Note{}
	for _, n := range []int{2, 5} {
		p := note.New(newNoteID()+"p"+string(rune('0'+n)), "Dune p. "+string(rune('0'+n)), time.Now().Unix())
		p.Kobodraw.Book, p.Kobodraw.Page = d.book, &note.Page{N: n, W: 600, H: 800, Of: 10, Layout: "L1"}
		for _, id := range []string{"r1", "r2"} {
			el := d.newElement(excalidraw.Rectangle, id)
			el.X, el.Y, el.Width, el.Height = 20, 20, 30, 30
			p.Elements = append(p.Elements, el)
		}
		if err := d.t.PutNote(p); err != nil {
			t.Fatal(err)
		}
		pages[n] = p
		tablet = append(tablet, p.Clone())
	}
	p2, p5 := pages[2], pages[5]
	path := filepath.Join(export, "Pictures.excalidraw.md")
	els := waitScene(t, path, func(els map[string]excalidraw.Element) bool {
		return els[p5.ID()+"_r2"].ID != "" && els[d.note.ID()+"_r1"].ID != "" && els["page_4"].ID != ""
	})
	page3, page5, sheet := els["page_3"], els["page_5"], els[d.note.ID()+"_r1"]
	stroke := func(id string, x, y float64) map[string]any {
		return map[string]any{"id": id, "type": "freedraw", "x": x, "y": y, "width": 30, "height": 5, "strokeColor": "#e03131",
			"points": [][2]float64{{0, 0}, {30, 5}}, "pressures": []float64{}, "simulatePressure": true,
			"updated": time.Now().UnixMilli() + 1000, "version": 1, "groupIds": []string{}}
	}
	editScene(t, path, func(scene []map[string]any) []map[string]any {
		var out []map[string]any
		for _, el := range scene {
			switch el["id"] {
			case p5.ID() + "_r1":
				continue
			case p2.ID() + "_r2":
				el["y"] = page5.Y + 100
				el["updated"], el["version"] = float64(time.Now().UnixMilli()+1000), el["version"].(float64)+1
			}
			out = append(out, el)
		}
		return append(out, stroke("macbeside", page5.X+page5.Width+40, page5.Y+30), stroke("macsheet", sheet.X+40, sheet.Y),
			stroke("macp3", page3.X+50, page3.Y+60))
	})

	made3 := note.NewNoteID(bookID(path), &note.Page{N: 3, Layout: "L1"})
	want := map[string]func(m protocol.Message) bool{
		"stroke beside page 5": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == p5.ID() && u.El.ID == "macbeside" && u.El.X == 640 && u.El.Y == 30
		},
		"stroke on the own note": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == d.note.ID() && u.El.ID == "macsheet" && u.El.X == 50 && u.El.Y == 10
		},
		"r1 deleted on page 5": func(m protocol.Message) bool {
			x, ok := m.(protocol.Delete)
			return ok && x.Note == p5.ID() && slices.Equal(x.IDs, []string{"r1"})
		},
		"r2 gone from page 2": func(m protocol.Message) bool {
			x, ok := m.(protocol.Delete)
			return ok && x.Note == p2.ID() && slices.Equal(x.IDs, []string{"r2"})
		},
		"r2 on page 5": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == p5.ID() && u.El.ID == p2.ID()+"_r2" && u.El.X == 20 && u.El.Y == 100
		},
		"page 3's note, whole": func(m protocol.Message) bool {
			s, ok := m.(protocol.Snapshot)
			if !ok || s.Note.ID() != made3 {
				return false
			}
			el, has := s.Note.Element("macp3")
			pg := s.Note.PageOf()
			return has && el.X == 50 && el.Y == 60 && pg != nil && pg.N == 3 && pg.W == 600 && pg.H == 800 && pg.Layout == "L1" &&
				s.Note.Kobodraw.Book.ID == d.book.ID
		},
	}
	lines := collect(t, d.t, want)
	if dir := os.Getenv("KOBODRAW_ROUNDTRIP_DIR"); dir != "" {
		os.MkdirAll(filepath.Join(dir, "notes"), 0o755)
		for _, n := range tablet {
			b, _ := json.Marshal(n)
			os.WriteFile(filepath.Join(dir, "notes", n.ID()+".json"), b, 0o644)
		}
		os.WriteFile(filepath.Join(dir, "lines.ndjson"), bytes.Join(lines, nil), 0o644)
	}

	// Catching up: page 5 sent as the tablet held it before (not the
	// note it shows) is answered with what it lacks.
	if err := d.t.PutNote(tablet[2]); err != nil {
		t.Fatal(err)
	}
	collect(t, d.t, map[string]func(m protocol.Message) bool{
		"page 5 whole, with the Mac's edits": func(m protocol.Message) bool {
			s, ok := m.(protocol.Snapshot)
			if !ok || s.Note.ID() != p5.ID() {
				return false
			}
			_, beside := s.Note.Element("macbeside")
			_, moved := s.Note.Element(p2.ID() + "_r2")
			_, r1 := s.Note.Element("r1")
			return beside && moved && !r1
		},
	})

	// Away: a stroke on page 4 makes its note, which waits for the tablet.
	d.t.Close()
	time.Sleep(200 * time.Millisecond) // the hub sees the tablet go
	els = waitScene(t, path, func(els map[string]excalidraw.Element) bool { return els[made3+"_macp3"].ID != "" })
	page4 := els["page_4"]
	editScene(t, path, func(scene []map[string]any) []map[string]any {
		return append(scene, stroke("macp4", page4.X+10, page4.Y+10))
	})
	made4 := note.NewNoteID(bookID(path), &note.Page{N: 4, Layout: "L1"})
	waitScene(t, path, func(els map[string]excalidraw.Element) bool { return els[made4+"_macp4"].ID != "" })
	again := reconnect(t, d.t)
	collect(t, again, map[string]func(m protocol.Message) bool{
		"page 4's note, whole": func(m protocol.Message) bool {
			s, ok := m.(protocol.Snapshot)
			return ok && s.Note.ID() == made4 && s.Note.PageOf().N == 4
		},
	})
	again.Close()
	// Once is all: the next connection gets no note whole.
	third := reconnect(t, again)
	select {
	case ev := <-third.Edits():
		t.Errorf("sent on its own: %s", ev.Line)
	case <-time.After(300 * time.Millisecond):
	}
}

// collect reads the lines c gets until each of want matched one, and
// returns them all.
func collect(t *testing.T, c *hubConn, want map[string]func(protocol.Message) bool) [][]byte {
	t.Helper()
	var lines [][]byte
	timeout := time.After(5 * time.Second)
	for len(want) > 0 {
		select {
		case ev := <-c.Edits():
			lines = append(lines, ev.Line)
			for name, ok := range want {
				if ok(ev.Msg) {
					delete(want, name)
				}
			}
		case <-timeout:
			t.Fatalf("the tablet got no %v; it got:\n%s", slices.Collect(maps.Keys(want)), bytes.Join(lines, nil))
		}
	}
	return lines
}

// reconnect connects to the hub again as the tablet of c and says hello.
func reconnect(t *testing.T, c *hubConn) *hubConn {
	t.Helper()
	again, err := connect(c.pairing)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { again.Close() })
	if _, err := again.Hello(protocol.Hello{Proto: protocol.Proto, Device: deviceName, App: "kobo-draw-fake/0.2"}); err != nil {
		t.Fatal(err)
	}
	return again
}

// waitScene waits until the Obsidian file at path shows what ok wants,
// and returns its elements by id.
func waitScene(t *testing.T, path string, ok func(map[string]excalidraw.Element) bool) map[string]excalidraw.Element {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		els := sceneElements(t, path)
		if ok(els) {
			return els
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s never showed it: %v", path, slices.Collect(maps.Keys(els)))
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// bookID returns the kobodraw id of the book canvas at path.
func bookID(path string) string {
	b, _ := os.ReadFile(path)
	f, err := excalidraw.ParseObsidian(b)
	if err != nil {
		return ""
	}
	raw, _ := f.Scene()
	var scene struct {
		Kobodraw struct {
			ID string `json:"id"`
		} `json:"kobodraw"`
	}
	json.Unmarshal(raw, &scene)
	return scene.Kobodraw.ID
}
