package main

import (
	"bytes"
	"cmp"
	"encoding/json"
	"maps"
	"os"
	"os/exec"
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
// from page 2 to page 5 (an update in page 5's note under its canvas id,
// then a delete in page 2's), and a stroke on page 3, which has no note:
// it goes to the nearest page with one, page 2, where it lies in the
// file. Page 5 sent as the tablet held it before is answered with the
// Mac's edits.
func TestFakeTabletBookRoundTrip(t *testing.T) {
	bookRoundTrip(t)
}

// bookRoundTrip runs TestFakeTabletBookRoundTrip and returns a folder
// holding the tablet's notes as they were before the edit
// (notes/<id>.json) and the lines the hub sent (lines.ndjson), for the
// tablet's own sync client to apply (TestTabletAppliesBookLines).
func bookRoundTrip(t *testing.T) string {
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
		return els[p5.ID()+"_r2"].ID != "" && els[d.note.ID()+"_r1"].ID != "" && els["page_3"].ID != ""
	})
	page2, page3, page5, sheet := els["page_2"], els["page_3"], els["page_5"], els[d.note.ID()+"_r1"]
	stroke := func(id string, x, y float64) map[string]any {
		return map[string]any{"id": id, "type": "freedraw", "x": x, "y": y, "width": 30, "height": 5, "strokeColor": "#e03131",
			"points": [][2]float64{{0, 0}, {30, 5}}, "pressures": []float64{}, "simulatePressure": true,
			"updated": time.Now().UnixMilli() + 1000, "version": 1, "groupIds": []string{}}
	}
	frame := map[string]any{"id": "macplace", "type": "frame", "x": page2.X + 10, "y": page2.Y + 20, "width": float64(40), "height": float64(30),
		"strokeWidth": float64(1), "name": "Budget", "updated": time.Now().UnixMilli() + 1000, "version": 1}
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
			stroke("macp3", page3.X+50, page3.Y+60), frame)
	})

	want := map[string]func(m protocol.Message) bool{
		"stroke beside page 5": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == p5.ID() && u.El.ID == "macbeside" && u.El.X == 640 && u.El.Y == 30
		},
		"stroke on the own note": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == d.note.ID() && u.El.ID == "macsheet" && u.El.X == 50 && u.El.Y == 10
		},
		"named frame on page 2": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == p2.ID() && u.El.ID == "macplace" && u.El.Name != nil && *u.El.Name == "Budget" && u.El.X == 10 && u.El.Y == 20
		},
		"stroke on page 3 in page 2's note": func(m protocol.Message) bool {
			u, ok := m.(protocol.Update)
			return ok && u.Note == p2.ID() && u.El.ID == "macp3" && u.El.X == 50 && u.El.Y == page3.Y+60-page2.Y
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
	}
	lines := collect(t, d.t, want)
	if m, _ := protocol.Parse(lines[len(lines)-1]); m == nil || m.Kind() != "delete" || !bytes.Contains(lines[len(lines)-2], []byte(`"t":"delete"`)) {
		t.Errorf("an update came after a delete:\n%s", bytes.Join(lines, nil))
	}
	for _, l := range lines {
		if m, _ := protocol.Parse(l); m != nil && m.Kind() == "note" {
			t.Errorf("a whole note went out: %s", l)
		}
	}
	// The file written again shows the stroke where the owner put it.
	waitScene(t, path, func(els map[string]excalidraw.Element) bool {
		el := els[p2.ID()+"_macp3"]
		return el.X == page3.X+50 && el.Y == page3.Y+60
	})
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "notes"), 0o755)
	for _, n := range tablet {
		b, _ := json.Marshal(n)
		os.WriteFile(filepath.Join(dir, "notes", n.ID()+".json"), b, 0o644)
	}
	os.WriteFile(filepath.Join(dir, "lines.ndjson"), bytes.Join(lines, nil), 0o644)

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
	return dir
}

// TestTabletAppliesBookLines feeds the lines of bookRoundTrip to the
// tablet's own sync client and store (testdata/roundtrip.lua) with
// luajit: the two halves agree. The plugin is ../../../app/
// kobodraw.koplugin, or KOBODRAW_PLUGIN_DIR.
func TestTabletAppliesBookLines(t *testing.T) {
	luajit, err := exec.LookPath("luajit")
	if err != nil {
		t.Skip("luajit is not on PATH")
	}
	plugin, _ := filepath.Abs(cmp.Or(os.Getenv("KOBODRAW_PLUGIN_DIR"), "../../../app/kobodraw.koplugin"))
	store, err := os.ReadFile(filepath.Join(plugin, "store.lua"))
	if err != nil || !bytes.Contains(store, []byte("function Store:apply_remote")) {
		t.Skipf("the plugin at %s cannot take changes from the Mac yet (no Store:apply_remote); set KOBODRAW_PLUGIN_DIR to one that can", plugin)
	}
	dir := bookRoundTrip(t)
	out, err := exec.Command(luajit, "testdata/roundtrip.lua", plugin, dir).CombinedOutput()
	if err != nil {
		t.Fatalf("%v\n%s", err, out)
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

// TestFakeTabletPagePicture: a page note of an EPUB that names the
// picture of its page shows the outline in the book's file until the
// tablet sends the picture's bytes over the files connection, then the
// picture under the ink, linked from the vault's pictures folder.
func TestFakeTabletPagePicture(t *testing.T) {
	export := t.TempDir()
	_, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond},
		fakeBook("Dune", []string{"Frank Herbert"}))
	data := testPicture(126, 168)
	pic := fileID(data)
	p := note.New(newNoteID()+"p7", "Dune p. 7", time.Now().Unix())
	p.Kobodraw.Book, p.Kobodraw.Page = d.book, &note.Page{N: 7, W: 1264, H: 1680, Of: 10, Layout: "L1", Picture: pic}
	ink := d.newElement(excalidraw.Rectangle, "r1")
	ink.X, ink.Y, ink.Width, ink.Height = 20, 20, 30, 30
	p.Elements = append(p.Elements, ink)
	if err := d.t.PutNote(p); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(export, "Pictures.excalidraw.md")
	waitScene(t, path, func(els map[string]excalidraw.Element) bool {
		return els[p.ID()+"_r1"].ID != "" && els["page_7"].Type == excalidraw.Rectangle
	})
	f, err := d.t.openFiles()
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := f.put(p.ID(), pic, "image/png", data); err != nil {
		t.Fatal(err)
	}
	els := waitScene(t, path, func(els map[string]excalidraw.Element) bool { return els["page_7"].FileID == pic })
	if page := els["page_7"]; page.Type != excalidraw.Image || !page.Locked || page.Width != 1264 || els[p.ID()+"_r1"].Y != page.Y+20 {
		t.Errorf("page %+v", page)
	}
	md, _ := os.ReadFile(path)
	vault, err := os.ReadFile(filepath.Join(export, "kobodraw-files", pic+".png"))
	if !bytes.Contains(md, []byte(pic+": [["+pic+".png]]")) || err != nil || !bytes.Equal(vault, data) {
		t.Errorf("not linked from the vault (%v):\n%s", err, md)
	}
}

// TestFakeTabletHighlightOnlyPage: a page note holding only the copy of a
// KOReader highlight (app/kobodraw.koplugin/highlight_pages.lua) shows
// its page in the book's file in page order with the pages written on,
// with nothing new in the hub. When the tablet takes the copy out (the
// last highlight of the page went), the page leaves the file and nothing
// else of it changes.
func TestFakeTabletHighlightOnlyPage(t *testing.T) {
	export := t.TempDir()
	_, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond},
		fakeBook("Dune", []string{"Frank Herbert"}))
	if err := d.add(d.box(excalidraw.Rectangle, "#1e1e1e", 10, 10, 40, 20)); err != nil {
		t.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		t.Fatal(err)
	}
	page := func(n int, suffix string) *note.Note {
		p := note.New(newNoteID()+suffix, "Dune p. "+string(rune('0'+n)), time.Now().Unix())
		p.Kobodraw.Book, p.Kobodraw.Page = d.book, &note.Page{N: n, W: 600, H: 800, Of: 10}
		return p
	}
	inked := page(7, "p7")
	ink := d.newElement(excalidraw.Rectangle, "r1")
	ink.X, ink.Y, ink.Width, ink.Height = 20, 20, 30, 30
	inked.Elements = append(inked.Elements, ink)
	only := page(3, "p3")
	hl := d.newElement(excalidraw.Rectangle, "r1")
	hl.X, hl.Y, hl.Width, hl.Height, hl.Locked = 20, 90, 240, 20, true
	hl.BackgroundColor, hl.FillStyle, hl.Opacity, hl.StrokeColor = "#FFFF33", "solid", 40, "transparent"
	hl.GroupIDs = []string{"g1"}
	hl.CustomData = json.RawMessage(`{"kobodraw":true,"kobodraw_highlight":{"text":"two words","page":3,` +
		`"pos0":{"x":30,"y":95,"page":3},"pos1":{"x":100,"y":95,"page":3},"datetime":"2026-12-20 10:00:00","color":"yellow","drawer":"lighten"}}`)
	only.Elements = append(only.Elements, hl)
	for _, p := range []*note.Note{inked, only} {
		if err := d.t.PutNote(p); err != nil {
			t.Fatal(err)
		}
	}
	path := filepath.Join(export, "Pictures.excalidraw.md")
	els := waitScene(t, path, func(els map[string]excalidraw.Element) bool {
		return els[only.ID()+"_r1"].ID != "" && els[inked.ID()+"_r1"].ID != ""
	})
	p3, p7 := els["page_3"], els["page_7"]
	if p3.ID == "" || p7.ID == "" || !(p3.Y < p7.Y) || els[only.ID()+"_r1"].Y != p3.Y+90 {
		t.Fatalf("pages 3 and 7 not in page order with the copy on page 3: %+v %+v", p3, p7)
	}
	before := els[inked.ID()+"_r1"]

	// The last highlight of page 3 went: the tablet sends the note without
	// the copy, its deletion recorded.
	only.Elements = nil
	only.Kobodraw.Deleted = map[string]int64{"r1": time.Now().UnixMilli() + 1000}
	only.Kobodraw.Updated = time.Now().Unix() + 1
	if err := d.t.PutNote(only); err != nil {
		t.Fatal(err)
	}
	els = waitScene(t, path, func(els map[string]excalidraw.Element) bool { return els["page_3"].ID == "" })
	if els[only.ID()+"_r1"].ID != "" || els["page_7"].ID == "" {
		t.Errorf("after the copy went: %v", slices.Collect(maps.Keys(els)))
	}
	if after := els[inked.ID()+"_r1"]; after.X != before.X || after.Width != before.Width {
		t.Errorf("the page written on changed: %+v, was %+v", after, before)
	}
}
