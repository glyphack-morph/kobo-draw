package hub

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// mechanics is the book of the page notes in these tests.
func mechanics() *note.Book {
	return &note.Book{Title: "Classical Mechanics", File: "/mnt/onboard/Books/Classical Mechanics.pdf", ID: "b-42"}
}

// pageNoteOf is a page note of mechanics for page n, 100 by 200, holding
// rectangles with the given ids.
func pageNoteOf(id string, n int, ids ...string) *note.Note {
	pn := note.New(id, fmt.Sprintf("Classical Mechanics p. %d", n), int64(n))
	pn.Kobodraw.Book, pn.Kobodraw.Page = mechanics(), &note.Page{N: n, W: 100, H: 200, Of: 300}
	for i, el := range ids {
		r := excalidraw.Defaults(excalidraw.Rectangle)
		r.ID, r.X, r.Y, r.Width, r.Height = el, float64(10*i), 10, 10, 10
		pn.Elements = append(pn.Elements, r)
	}
	return pn
}

// exportBook writes the canvas of notes and fails the test on an error.
func exportBook(t *testing.T, ex *exporter, notes ...*note.Note) string {
	t.Helper()
	p, err := ex.ExportBook(canvasID(notes[0]), notes)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// sceneOf returns the elements of an export file, by id, and in order.
func sceneOf(t *testing.T, path string) (map[string]excalidraw.Element, []excalidraw.Element) {
	t.Helper()
	b := []byte(readString(t, path))
	if strings.HasSuffix(path, ".md") {
		f, err := excalidraw.ParseObsidian(b)
		if err != nil {
			t.Fatal(err)
		}
		if b, err = f.Scene(); err != nil {
			t.Fatal(err)
		}
	}
	scene, err := excalidraw.ParseScene(b)
	if err != nil {
		t.Fatal(err)
	}
	els, _ := scene.DecodeElements()
	m := map[string]excalidraw.Element{}
	for _, el := range els {
		if !el.IsDeleted {
			m[el.ID] = el
		}
	}
	return m, els
}

// embeddedVaultFile is the plugin's EMBEDDED_VAULT_FILE_REG
// (src/shared/excalidrawMarkdownParsing.ts:29), which reads the Embedded
// Files lines.
var embeddedVaultFile = regexp.MustCompile(`(?m)([\w\d]*):\s*!?\[\[([^\]]*)]]\s*(\{[^}]*})?\n`)

func TestBookCanvasObsidian(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	png := testImage(t, "png", 2, 1)
	picID := fileIDOf(png)
	p41, p3 := pageNoteOf("n41", 41, "r1", "r2"), pageNoteOf("n3", 3, "r1")
	pic := excalidraw.Defaults(excalidraw.Image)
	pic.ID, pic.Width, pic.Height, pic.FileID = "i1", 10, 10, picID
	p3.Elements = append(p3.Elements, pic)
	if _, _, err := files.put("n3", picID, "", png); err != nil {
		t.Fatal(err)
	}
	ex, _ := newExporter(dir, true, files)
	path := exportBook(t, ex, p41, p3)
	if filepath.Base(path) != "Classical Mechanics pages.excalidraw.md" {
		t.Fatalf("path %s", path)
	}
	md := readString(t, path)
	id := canvasID(p3)
	lines := map[string]string{}
	for _, m := range embeddedVaultFile.FindAllStringSubmatch(md[strings.Index(md, "## Embedded Files\n"):], -1) {
		lines[m[1]] = m[2]
	}
	if lines[note.PageFileID(id, 3)] != "Classical Mechanics.pdf#page=3" || lines[note.PageFileID(id, 41)] != "Classical Mechanics.pdf#page=41" ||
		lines[picID] != picID+".png" || len(lines) != 3 {
		t.Fatalf("embedded files %v in\n%s", lines, md)
	}
	if !strings.Contains(md, note.PageFileID(id, 3)+": [[Classical Mechanics.pdf#page=3]]\n\n") || !strings.Contains(md, "kobodraw-id: "+id+"\n") ||
		!strings.Contains(md, "book: \"[[Classical Mechanics]]\"") {
		t.Errorf("file:\n%s", md)
	}
	if _, err := os.Stat(filepath.Join(dir, picturesDir, picID+".png")); err != nil {
		t.Errorf("picture not written: %v", err)
	}
	got, order := sceneOf(t, path)
	for i, n := range []int{3, 41} {
		el := order[i]
		if el.ID != fmt.Sprint("page_", n) || el.Type != excalidraw.Image || !el.Locked || el.FileID != note.PageFileID(id, n) ||
			el.Status != "saved" || el.Scale != [2]float64{1, 1} || string(el.Crop) != "null" || el.Width != 100 || el.Height != 200 {
			t.Errorf("page element %d: %+v", i, el)
		}
	}
	if got["3_0_i1"].FileID != picID || got["41_0_r2"].ID == "" {
		t.Errorf("ink %v", got)
	}

	// A book that is no PDF has outlines and no links.
	dj := pageNoteOf("d1", 1, "r1")
	dj.Kobodraw.Book = &note.Book{Title: "Scans", File: "/mnt/onboard/Scans.djvu", ID: "b-7"}
	md = readString(t, exportBook(t, ex, dj))
	if el, _ := sceneOf(t, filepath.Join(dir, "Scans pages.excalidraw.md")); el["page_1"].Type != excalidraw.Rectangle || strings.Contains(md, "#page=") {
		t.Errorf("djvu canvas:\n%s", md)
	}
}

func TestBookCanvasPlain(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, false, nil)
	p := pageNoteOf("n1", 1, "r1")
	path := exportBook(t, ex, p)
	if filepath.Base(path) != "Classical Mechanics pages.excalidraw" {
		t.Fatalf("path %s", path)
	}
	got, _ := sceneOf(t, path)
	if el := got["page_1"]; el.Type != excalidraw.Rectangle || !el.Locked || got["label_1"].Text != "p. 1" || got["1_0_r1"].ID == "" {
		t.Errorf("plain canvas %v", got)
	}
	if !strings.Contains(readString(t, path), `"id":"`+canvasID(p)+`"`) {
		t.Error("the file does not name the canvas")
	}
}

func TestBookCanvasAllPages(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	ex.allPages = true
	p := pageNoteOf("n1", 2, "r1")
	p.Kobodraw.Page.Of = 4
	got, _ := sceneOf(t, exportBook(t, ex, p))
	for n := 1; n <= 4; n++ {
		if got[fmt.Sprint("page_", n)].Height != 200 {
			t.Errorf("page %d missing: %v", n, got)
		}
	}
}

// TestBookCanvasNeverOverwrites gives the canvas's name to a file of the
// user's and to a note: neither is written over, and the note's own
// export goes elsewhere.
func TestBookCanvasNeverOverwrites(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	p := pageNoteOf("n1", 1, "r1")
	other := filepath.Join(dir, "Classical Mechanics pages.excalidraw.md")
	writeString(t, other, "the user's file")
	ex.Reserve([]*note.Note{p})
	path := exportBook(t, ex, p)
	if want := "Classical Mechanics pages (" + canvasID(p) + ").excalidraw.md"; filepath.Base(path) != want || readString(t, other) != "the user's file" {
		t.Fatalf("canvas at %s", path)
	}
	n := note.New("20261217-100000-abcd", "Classical Mechanics pages", 5)
	if np := export(t, ex, n); np == path || np == other {
		t.Fatalf("the note was written to %s", np)
	}
	// The canvas leaves a note's file alone too.
	os.Remove(path)
	os.Remove(other)
	ex2, _ := newExporter(dir, true, nil)
	q := note.New("20261217-100000-efgh", "Classical Mechanics pages", 1)
	ex2.Reserve([]*note.Note{q, p})
	qp := export(t, ex2, q)
	if cp := exportBook(t, ex2, p); cp == qp || !strings.Contains(readString(t, qp), "kobodraw-id: "+q.ID()) {
		t.Fatalf("canvas %s, note %s", cp, qp)
	}
}

// TestBookCanvasKeepsMacEdits saves the canvas unchanged, as the plugin
// does, and then with an edit: the first is written over, the second is
// kept under a new name.
func TestBookCanvasKeepsMacEdits(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		p := pageNoteOf("n1", 1, "r1")
		path := exportBook(t, ex, p)
		// The plugin adds the PDF's view to a page it loads.
		viewed := strings.Replace(readString(t, path), `"customData":{"kobodraw":true}`,
			`"customData":{"kobodraw":true,"pdfPageViewProps":{"left":0,"bottom":0,"right":612,"top":792,"rotate":0}}`, 1)
		if obsidian && !strings.Contains(viewed, "pdfPageViewProps") {
			t.Fatal("no page element to view")
		}
		writeString(t, path, viewed)
		later := time.Now().Add(time.Minute)
		os.Chtimes(path, later, later)
		p.Elements = append(p.Elements, pageNoteOf("x", 1, "r2").Elements...)
		exportBook(t, ex, p)
		if m, _ := filepath.Glob(filepath.Join(dir, "*Mac edits*")); len(m) != 0 {
			t.Fatalf("obsidian %v: an unchanged save was kept: %v", obsidian, m)
		}
		edited := strings.Replace(readString(t, path), `"1_0_r2"`, `"mac1"`, 1)
		writeString(t, path, edited)
		p.Elements = p.Elements[:1]
		exportBook(t, ex, p)
		m, _ := filepath.Glob(filepath.Join(dir, "*Mac edits*"))
		if len(m) != 1 || readString(t, m[0]) != edited {
			t.Fatalf("obsidian %v: the edited file was not kept: %v", obsidian, m)
		}
		if got, _ := sceneOf(t, path); got["mac1"].ID != "" || got["1_0_r2"].ID != "" || got["1_0_r1"].ID == "" {
			t.Errorf("obsidian %v: canvas %v", obsidian, got)
		}
	}
}

// TestBookCanvasWhenTheLastNoteEmpties: a book that never had ink gets
// no file; a canvas the hub wrote stays and is written again empty.
func TestBookCanvasWhenTheLastNoteEmpties(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	p := pageNoteOf("n1", 1)
	if _, err := ex.ExportBook(canvasID(p), []*note.Note{p}); !errors.Is(err, errUpToDate) {
		t.Fatalf("an empty book: %v", err)
	}
	if m, _ := filepath.Glob(filepath.Join(dir, "*")); len(m) != 0 {
		t.Fatalf("files %v", m)
	}
	p = pageNoteOf("n1", 1, "r1")
	path := exportBook(t, ex, p)
	p.Elements = nil
	exportBook(t, ex, p)
	if got, _ := sceneOf(t, path); len(got) != 0 {
		t.Errorf("canvas still shows %v", got)
	}
}

// TestHubBuildsTheBookCanvas sends page notes from a tablet: the canvas
// follows each change, page notes get no file of their own, and an edit
// in the canvas does not reach the notes.
func TestHubBuildsTheBookCanvas(t *testing.T) {
	exportDir := t.TempDir()
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: exportDir, Obsidian: true})
	d := dialDevice(t, h)
	p := pageNoteOf("20261217-100000-p041", 41, "f1")
	sendNote(t, d, p)
	path := filepath.Join(exportDir, "Classical Mechanics pages.excalidraw.md")
	waitFor(t, func() bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), `"41_0_f1"`) })

	d.send(`{"t":"add","note":"` + p.ID() + `","el":` + rectJSON("f2", 5, time.Now().UnixMilli()) + `}`)
	waitFor(t, func() bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), `"41_0_f2"`) })
	if m, _ := filepath.Glob(filepath.Join(exportDir, "*p. 41*")); len(m) != 0 {
		t.Errorf("a page note has its own file: %v", m)
	}

	// An edit in the canvas is never read back.
	writeString(t, path, strings.Replace(readString(t, path), `"41_0_f2"`, `"41_0_f9"`, 1))
	time.Sleep(5 * h.cfg.Quiet)
	n, _ := h.store.Get(p.ID())
	if _, ok := n.Element("f2"); !ok || len(n.Elements) != 2 {
		t.Fatalf("the canvas edit reached the note: %v", elementIDs(n.Elements))
	}
	if w := h.exporter.known(p.ID(), path); w != nil {
		t.Error("a note has a record of the canvas")
	}
	// The next change keeps the edited canvas under a new name.
	d.send(`{"t":"add","note":"` + p.ID() + `","el":` + rectJSON("f3", 5, time.Now().UnixMilli()) + `}`)
	waitFor(t, func() bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), `"41_0_f3"`) })
	if m, _ := filepath.Glob(filepath.Join(exportDir, "*Mac edits*")); len(m) != 1 || !strings.Contains(readString(t, m[0]), `"41_0_f9"`) {
		t.Errorf("edited canvas %v", m)
	}
}

func waitFor(t *testing.T, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); !ok(); time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("timed out")
		}
	}
}

// BenchmarkBookCanvas rebuilds the canvas of a book, as the hub does after
// a change: 200 page notes of 300 strokes of 40 points each, and 30 of 50.
func BenchmarkBookCanvas(b *testing.B) {
	for _, size := range [][2]int{{200, 300}, {30, 50}} {
		for _, obsidian := range []bool{true, false} {
			b.Run(fmt.Sprintf("pages=%d,strokes=%d,obsidian=%v", size[0], size[1], obsidian), func(b *testing.B) {
				benchmarkBookCanvas(b, size[0], size[1], obsidian)
			})
		}
	}
}

func benchmarkBookCanvas(b *testing.B, pages, strokes int, obsidian bool) {
	dir := b.TempDir()
	ex, _ := newExporter(dir, obsidian, nil)
	var notes []*note.Note
	for n := 1; n <= pages; n++ {
		pn := pageNoteOf(fmt.Sprintf("n%d", n), n)
		for s := range strokes {
			el := excalidraw.Defaults(excalidraw.Freedraw)
			el.ID, el.X, el.Y = fmt.Sprintf("f%d", s), float64(s), float64(s)
			for i := range 40 {
				el.Points = append(el.Points, excalidraw.Point{float64(i), float64(i % 7)})
			}
			el.Normalize()
			pn.Elements = append(pn.Elements, el)
		}
		notes = append(notes, pn)
	}
	for i := 0; b.Loop(); i++ {
		notes[0].Elements[0].X = float64(i) // a change, so it is written
		if _, err := ex.ExportBook(canvasID(notes[0]), notes); err != nil {
			b.Fatal(err)
		}
	}
	info, _ := os.Stat(filepath.Join(dir, "Classical Mechanics pages"+ex.ext()))
	b.ReportMetric(float64(info.Size())/1e6, "MB")
}

// A PDF page note, which has no layout, keeps the canvas id and name it
// always had, so existing canvases are neither renamed nor written anew.
func TestBookCanvasPDFUnchanged(t *testing.T) {
	p := pageNoteOf("n3", 3, "r1")
	if id, name := canvasID(p), canvasName(p); id != "book-e0c528cdf035f4ef" || name != "Classical Mechanics pages" {
		t.Errorf("canvas %s %q", id, name)
	}
}

// Page notes of one page number in two layouts of a flowing book go to
// two canvases, each holding only its own note's ink.
func TestBookCanvasPerLayout(t *testing.T) {
	epub := func(id, layout, ink string) *note.Note {
		pn := pageNoteOf(id, 68, ink)
		pn.Kobodraw.Book.File = "/mnt/onboard/Books/Classical Mechanics.epub"
		pn.Kobodraw.Page.W, pn.Kobodraw.Page.H, pn.Kobodraw.Page.Layout = 1264, 1680, layout
		return pn
	}
	small, large := epub("s", "1339990873 68 1264x1680", "small"), epub("l", "77 120 1264x1680", "large")
	if canvasID(small) == canvasID(large) || canvasName(small) == canvasName(large) {
		t.Fatalf("one canvas for two layouts: %s %q", canvasID(small), canvasName(small))
	}
	if !strings.HasPrefix(canvasName(small), "Classical Mechanics pages (layout ") {
		t.Errorf("name %q", canvasName(small))
	}
	dir := t.TempDir()
	ex, _ := newExporter(dir, false, nil)
	for _, c := range []struct {
		n          *note.Note
		own, other string
	}{{small, "small", "large"}, {large, "large", "small"}} {
		// As saveCanvas does: the canvas gets the notes of its id.
		var notes []*note.Note
		for _, n := range []*note.Note{small, large} {
			if canvasID(n) == canvasID(c.n) {
				notes = append(notes, n)
			}
		}
		els, _ := sceneOf(t, exportBook(t, ex, notes...))
		if _, ok := els["68_0_"+c.own]; !ok || len(els) != 3 {
			t.Errorf("canvas of %s: %v", c.own, els)
		}
		for id := range els {
			if strings.HasSuffix(id, c.other) {
				t.Errorf("canvas of %s holds %s", c.own, id)
			}
		}
	}
	if files, _ := filepath.Glob(filepath.Join(dir, "*")); len(files) != 2 {
		t.Errorf("files %v", files)
	}
}

// TestBookCanvasKeepsHighlights: the rectangles of a highlight made with
// the Highlighter on the tablet (app/kobodraw.koplugin/highlights.lua)
// keep their fill, opacity, missing outline, lock, group, place under the
// ink and customData on the book canvas.
func TestBookCanvasKeepsHighlights(t *testing.T) {
	const data = `{"kobodraw":true,"kobodraw_highlight":{"text":"two words","pos0":{"x":30,"y":95,"page":1},` +
		`"pos1":{"x":100,"y":95,"page":1},"chapter":"One","page":1,"datetime":"2026-12-18 10:00:00","color":"yellow",` +
		`"pboxes":[{"x":20,"y":90,"w":120,"h":10}]}}`
	for _, obsidian := range []bool{true, false} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		p := pageNoteOf("n1", 1, "r1", "r2", "s1")
		for i := range p.Elements[:2] {
			el := &p.Elements[i]
			el.BackgroundColor, el.FillStyle, el.Opacity, el.StrokeColor = "#FFFF33", "solid", 40, "transparent"
			el.Locked, el.GroupIDs, el.Roundness, el.CustomData = true, []string{"hl1"}, nil, json.RawMessage(data)
		}
		got, order := sceneOf(t, exportBook(t, ex, p))
		for _, id := range []string{"1_0_r1", "1_0_r2"} {
			el := got[id]
			var custom map[string]any
			if err := json.Unmarshal(el.CustomData, &custom); err != nil {
				t.Fatalf("obsidian %v: %s customData %s: %v", obsidian, id, el.CustomData, err)
			}
			hl, _ := custom["kobodraw_highlight"].(map[string]any)
			pos0, _ := hl["pos0"].(map[string]any)
			if el.BackgroundColor != "#FFFF33" || el.FillStyle != "solid" || el.Opacity != 40 || el.StrokeColor != "transparent" ||
				!el.Locked || len(el.GroupIDs) != 1 || el.GroupIDs[0] != "1_0_hl1" || hl["text"] != "two words" ||
				pos0["page"] != float64(1) || hl["pboxes"] == nil {
				t.Errorf("obsidian %v: %s: %+v customData %s", obsidian, id, el, el.CustomData)
			}
		}
		at := map[string]int{}
		for i, el := range order {
			at[el.ID] = i
		}
		if !(at["1_0_r1"] < at["1_0_s1"] && at["1_0_r2"] < at["1_0_s1"]) {
			t.Errorf("obsidian %v: the highlight is not under the ink: %v", obsidian, at)
		}
	}
}
