package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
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
			switch m := ev.(type) {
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
// the Mac would, and saves it a minute later than now.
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
	later := time.Now().Add(time.Minute)
	os.Chtimes(path, later, later)
}
