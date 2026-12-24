package hub

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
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
	p, err := ex.ExportBook(bookFile(notes[0]), notes)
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
	if filepath.Base(path) != "Classical Mechanics.excalidraw.md" {
		t.Fatalf("path %s", path)
	}
	md := readString(t, path)
	id := bookFile(p3)
	lines := map[string]string{}
	for _, m := range embeddedVaultFile.FindAllStringSubmatch(md[strings.Index(md, "## Embedded Files\n"):], -1) {
		lines[m[1]] = m[2]
	}
	if lines[note.PageFileID(id, "3")] != "Classical Mechanics.pdf#page=3" || lines[note.PageFileID(id, "41")] != "Classical Mechanics.pdf#page=41" ||
		lines[picID] != picID+".png" || len(lines) != 3 {
		t.Fatalf("embedded files %v in\n%s", lines, md)
	}
	if !strings.Contains(md, note.PageFileID(id, "3")+": [[Classical Mechanics.pdf#page=3]]\n\n") || !strings.Contains(md, "kobodraw-id: "+id+"\n") ||
		!strings.Contains(md, "book: \"[[Classical Mechanics]]\"") {
		t.Errorf("file:\n%s", md)
	}
	if _, err := os.Stat(filepath.Join(dir, picturesDir, picID+".png")); err != nil {
		t.Errorf("picture not written: %v", err)
	}
	got, order := sceneOf(t, path)
	for i, n := range []int{3, 41} {
		el := order[i]
		if el.ID != fmt.Sprint("page_", n) || el.Type != excalidraw.Image || !el.Locked || el.FileID != note.PageFileID(id, fmt.Sprint(n)) ||
			el.Status != "saved" || el.Scale != [2]float64{1, 1} || string(el.Crop) != "null" || el.Width != 100 || el.Height != 200 {
			t.Errorf("page element %d: %+v", i, el)
		}
	}
	if got["n3_i1"].FileID != picID || got["n41_r2"].ID == "" {
		t.Errorf("ink %v", got)
	}

	// A book that is no PDF has outlines and no links.
	dj := pageNoteOf("d1", 1, "r1")
	dj.Kobodraw.Book = &note.Book{Title: "Scans", File: "/mnt/onboard/Scans.djvu", ID: "b-7"}
	md = readString(t, exportBook(t, ex, dj))
	if el, _ := sceneOf(t, filepath.Join(dir, "Scans.excalidraw.md")); el["page_1"].Type != excalidraw.Rectangle || strings.Contains(md, "#page=") {
		t.Errorf("djvu canvas:\n%s", md)
	}
}

func TestBookCanvasPlain(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, false, nil)
	p := pageNoteOf("n1", 1, "r1")
	path := exportBook(t, ex, p)
	if filepath.Base(path) != "Classical Mechanics.excalidraw" {
		t.Fatalf("path %s", path)
	}
	got, _ := sceneOf(t, path)
	if el := got["page_1"]; el.Type != excalidraw.Rectangle || !el.Locked || got["label_1"].Text != "p. 1" || got["n1_r1"].ID == "" {
		t.Errorf("plain canvas %v", got)
	}
	if !strings.Contains(readString(t, path), `"id":"`+bookFile(p)+`"`) {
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
	other := filepath.Join(dir, "Classical Mechanics.excalidraw.md")
	writeString(t, other, "the user's file")
	ex.Reserve([]*note.Note{p})
	path := exportBook(t, ex, p)
	if want := "Classical Mechanics (" + bookFile(p) + ").excalidraw.md"; filepath.Base(path) != want || readString(t, other) != "the user's file" {
		t.Fatalf("canvas at %s", path)
	}
	n := note.New("20261217-100000-abcd", "Classical Mechanics", 5)
	if np := export(t, ex, n); np == path || np == other {
		t.Fatalf("the note was written to %s", np)
	}
	// The canvas leaves a note's file alone too.
	os.Remove(path)
	os.Remove(other)
	ex2, _ := newExporter(dir, true, nil)
	q := note.New("20261217-100000-efgh", "Classical Mechanics", 1)
	ex2.Reserve([]*note.Note{q, p})
	qp := export(t, ex2, q)
	if cp := exportBook(t, ex2, p); cp == qp || !strings.Contains(readString(t, qp), "kobodraw-id: "+q.ID()) {
		t.Fatalf("canvas %s, note %s", cp, qp)
	}
}

// TestBookCanvasWhenTheLastNoteEmpties: a book that never had ink gets
// no file; a canvas the hub wrote stays and is written again empty.
func TestBookCanvasWhenTheLastNoteEmpties(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	p := pageNoteOf("n1", 1)
	if _, err := ex.ExportBook(bookFile(p), []*note.Note{p}); !errors.Is(err, errUpToDate) {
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
// in the canvas reaches the note and the tablet.
func TestHubBuildsTheBookCanvas(t *testing.T) {
	exportDir := t.TempDir()
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: exportDir, Obsidian: true})
	d := dialDevice(t, h)
	p := pageNoteOf("20261217-100000-p041", 41, "f1")
	sendNote(t, d, p)
	path := filepath.Join(exportDir, "Classical Mechanics.excalidraw.md")
	canvasID := func(el string) string { return `"` + p.ID() + "_" + el + `"` }
	waitFor(t, func() bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), canvasID("f1")) })

	d.send(`{"t":"add","note":"` + p.ID() + `","el":` + rectJSON("f2", 5, time.Now().UnixMilli()) + `}`)
	waitFor(t, func() bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), canvasID("f2")) })
	if m, _ := filepath.Glob(filepath.Join(exportDir, "*p. 41*")); len(m) != 0 {
		t.Errorf("a page note has its own file: %v", m)
	}

	// An edit in the canvas reaches the note and the tablet: f2 restyled.
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		r := elByID(t, els, p.ID()+"_f2")
		r["strokeColor"] = "#e03131"
		changedOnMac(r)
		return els
	})
	for {
		if m, ok := d.read().(protocol.Update); ok && m.Note == p.ID() {
			if m.El.ID != "f2" || m.El.StrokeColor != "#e03131" || m.El.X != 5 {
				t.Fatalf("the tablet got %+v", m.El)
			}
			break
		}
	}
	if n, _ := h.store.Get(p.ID()); len(n.Elements) != 2 {
		t.Fatalf("note %v", elementIDs(n.Elements))
	}
	if w := h.exporter.known(p.ID(), path); w != nil {
		t.Error("a note has a record of the canvas")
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
		if _, err := ex.ExportBook(bookFile(notes[0]), notes); err != nil {
			b.Fatal(err)
		}
	}
	info, _ := os.Stat(filepath.Join(dir, "Classical Mechanics"+ex.ext()))
	b.ReportMetric(float64(info.Size())/1e6, "MB")
}

// The ids canvases had before one canvas per book stay as they were, so
// their files are found (retireOld).
func TestOldCanvasIDUnchanged(t *testing.T) {
	p := pageNoteOf("n3", 3, "r1")
	if id := oldCanvasID(p); id != "book-e0c528cdf035f4ef" {
		t.Errorf("old canvas id %s", id)
	}
}

// Page notes of one page number in two layouts of a flowing book go to
// one file: the layout written in last is the main column, the other one
// lies to its right under a label, each holding its own note's ink.
func TestBookCanvasLayouts(t *testing.T) {
	epub := func(id, layout, ink string, updated int64) *note.Note {
		pn := pageNoteOf(id, 68, ink)
		pn.Kobodraw.Book.File = "/mnt/onboard/Books/Classical Mechanics.epub"
		pn.Kobodraw.Page.W, pn.Kobodraw.Page.H, pn.Kobodraw.Page.Layout = 1264, 1680, layout
		pn.Kobodraw.Updated = updated
		return pn
	}
	small, large := epub("s", "1339990873 68 1264x1680", "small", 10), epub("l", "77 120 1264x1680", "large", 20)
	if bookFile(small) != bookFile(large) {
		t.Fatal("two files for one book")
	}
	for _, obsidian := range []bool{false, true} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		path := exportBook(t, ex, small, large)
		els, _ := sceneOf(t, path)
		if els["l_large"].ID == "" || els["s_small"].ID == "" || els["page_68"].X != 0 || els["page_c1_68"].X <= 1264 ||
			els["layout_1"].Text != "Earlier layout "+note.LayoutTag(small.PageOf().Layout) {
			t.Errorf("obsidian %v: %v", obsidian, els)
		}
		if files, _ := filepath.Glob(filepath.Join(dir, "*")); len(files) != 1 || filepath.Base(path) != "Classical Mechanics"+ex.ext() {
			t.Errorf("obsidian %v: files %v", obsidian, files)
		}
		// Writing in the small layout again makes it the main column.
		small.Kobodraw.Updated = 30
		if els, _ := sceneOf(t, exportBook(t, ex, small, large)); els["s_small"].ID == "" || els["l_large"].ID == "" {
			t.Errorf("obsidian %v: after writing in the small layout: %v", obsidian, els)
		}
		small.Kobodraw.Updated = 10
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
		for _, id := range []string{"n1_r1", "n1_r2"} {
			el := got[id]
			var custom map[string]any
			if err := json.Unmarshal(el.CustomData, &custom); err != nil {
				t.Fatalf("obsidian %v: %s customData %s: %v", obsidian, id, el.CustomData, err)
			}
			hl, _ := custom["kobodraw_highlight"].(map[string]any)
			pos0, _ := hl["pos0"].(map[string]any)
			if el.BackgroundColor != "#FFFF33" || el.FillStyle != "solid" || el.Opacity != 40 || el.StrokeColor != "transparent" ||
				!el.Locked || len(el.GroupIDs) != 1 || el.GroupIDs[0] != "n1_hl1" || hl["text"] != "two words" ||
				pos0["page"] != float64(1) || hl["pboxes"] == nil {
				t.Errorf("obsidian %v: %s: %+v customData %s", obsidian, id, el, el.CustomData)
			}
		}
		at := map[string]int{}
		for i, el := range order {
			at[el.ID] = i
		}
		if !(at["n1_r1"] < at["n1_s1"] && at["n1_r2"] < at["n1_s1"]) {
			t.Errorf("obsidian %v: the highlight is not under the ink: %v", obsidian, at)
		}
	}
}

// epubPage is a page note of mechanics read as an EPUB, page n of layout,
// 1264 by 1680, holding rectangles with the given ids.
func epubPage(id string, n int, layout string, ids ...string) *note.Note {
	pn := pageNoteOf(id, n, ids...)
	pn.Kobodraw.Book.File = "/mnt/onboard/Books/Classical Mechanics.epub"
	pn.Kobodraw.Page.W, pn.Kobodraw.Page.H, pn.Kobodraw.Page.Layout = 1264, 1680, layout
	return pn
}

// pagePicture names the picture pic as the picture of n's page, and stores
// its bytes in files unless files is nil (not sent yet). It returns the
// picture's file id.
func pagePicture(t *testing.T, n *note.Note, files *fileStore, pic []byte) string {
	t.Helper()
	id := fileIDOf(pic)
	n.Kobodraw.Page.Picture = id
	if files != nil {
		if _, _, err := files.put(n.ID(), id, "", pic); err != nil {
			t.Fatal(err)
		}
	}
	return id
}

// TestBookCanvasPagePictures: a page of a flowing book whose note names
// the picture of its page shows that picture under the copies of the
// highlights and the ink, once the hub has its bytes, and the outline
// before, as for a note of an older tablet (no picture named). The
// picture is in the files map (plain) or in the pictures folder with an
// Embedded Files line (Obsidian). An earlier layout's column shows its
// own notes on their own pictures.
func TestBookCanvasPagePictures(t *testing.T) {
	const layout, earlier = "1339990873 68 1264x1680", "77 120 1264x1680"
	for _, obsidian := range []bool{false, true} {
		dir := t.TempDir()
		files, _ := openFiles(t.TempDir())
		ex, _ := newExporter(dir, obsidian, files)
		p := epubPage("n1", 68, layout, "hl", "ink")
		p.Elements[0].BackgroundColor, p.Elements[0].Opacity, p.Elements[0].Locked = "#FFFF33", 40, true
		p.Elements[0].CustomData = json.RawMessage(`{"kobodraw":true,"kobodraw_highlight":{"text":"two words"}}`)
		p.Kobodraw.Updated = 20
		png := testImage(t, "png", 4, 3)
		pic := pagePicture(t, p, nil, png)
		old := epubPage("o1", 68, earlier, "oldink")
		old.Kobodraw.Updated = 10
		oldPNG := testImage(t, "png", 3, 4)
		oldPic := pagePicture(t, old, files, oldPNG)

		// The bytes of the page's picture have not come yet.
		got, _ := sceneOf(t, exportBook(t, ex, p, old))
		if got["page_68"].Type != excalidraw.Rectangle || got["page_c1_68"].FileID != oldPic {
			t.Fatalf("obsidian %v: without the bytes: %+v %+v", obsidian, got["page_68"], got["page_c1_68"])
		}

		if _, _, err := files.put("n1", pic, "", png); err != nil {
			t.Fatal(err)
		}
		path := exportBook(t, ex, p, old)
		got, order := sceneOf(t, path)
		page := got["page_68"]
		if page.Type != excalidraw.Image || page.FileID != pic || !page.Locked || page.X != 0 || page.Width != 1264 || page.Height != 1680 ||
			page.Y != got["n1_hl"].Y-10 {
			t.Errorf("obsidian %v: page %+v", obsidian, page)
		}
		at := map[string]int{}
		for i, el := range order {
			at[el.ID] = i
		}
		if !(at["page_68"] < at["n1_hl"] && at["n1_hl"] < at["n1_ink"] && at["page_c1_68"] < at["o1_oldink"]) {
			t.Errorf("obsidian %v: order %v", obsidian, at)
		}
		if page := got["page_c1_68"]; page.FileID != oldPic || page.X != got["o1_oldink"].X || page.Type != excalidraw.Image {
			t.Errorf("obsidian %v: earlier layout %+v", obsidian, page)
		}
		text := readString(t, path)
		for _, id := range []string{pic, oldPic} {
			if obsidian {
				if !strings.Contains(text, id+": [["+id+".png]]") {
					t.Errorf("no Embedded Files line for %s:\n%s", id, text)
				}
				if _, err := os.Stat(filepath.Join(dir, picturesDir, id+".png")); err != nil {
					t.Errorf("picture %s not in the vault: %v", id, err)
				}
			} else if !strings.Contains(text, `"`+id+`":{"mimeType":"image/png","id":"`+id+`","dataURL":"data:image/png;base64,`) {
				t.Errorf("plain: no data URL for %s", id)
			}
		}
		if strings.Contains(text, "#page=") {
			t.Errorf("obsidian %v: an EPUB page links a PDF page", obsidian)
		}
		// The record lists the pictures, so the vault's copies are kept.
		ex.mu.Lock()
		w := ex.written[bookFile(p)]
		ex.mu.Unlock()
		if !slices.Contains(w.Files, pic) || !slices.Contains(w.Files, oldPic) {
			t.Errorf("obsidian %v: record lists %v", obsidian, w.Files)
		}
	}
}

// TestHubPagePictureArrivesLater: the hub asks for the picture of a page
// with the note, keeps its bytes while the note names it, and the bytes
// that come after the canvas was written make the canvas show it; the
// owner's edit in the file reaches the ink and never the picture.
func TestHubPagePictureArrivesLater(t *testing.T) {
	for _, obsidian := range []bool{false, true} {
		p := epubPage("n1", 68, "1339990873 68 1264x1680", "ink")
		png := testImage(t, "png", 4, 3)
		pic := pagePicture(t, p, nil, png)
		h := bookHub(t, obsidian, p)
		id := bookFile(p)
		if need := h.needFiles(protocol.Snapshot{Note: p}); len(need) != 1 || need[0].(protocol.NeedFile).File != pic {
			t.Fatalf("obsidian %v: need %v", obsidian, need)
		}
		path := writeCanvas(t, h, id)
		if got, _ := sceneOf(t, path); got["page_68"].Type != excalidraw.Rectangle {
			t.Fatalf("obsidian %v: before the bytes: %+v", obsidian, got["page_68"])
		}
		if _, err := h.storeFile("n1", pic, "image/png", png); err != nil {
			t.Fatal(err)
		}
		if !touched(h, "n1") {
			t.Fatalf("obsidian %v: the bytes did not save the note again", obsidian)
		}
		h.persist("n1")
		if !touched(h, id) {
			t.Fatalf("obsidian %v: the note did not ask for its canvas", obsidian)
		}
		got, _ := sceneOf(t, writeCanvas(t, h, id))
		if got["page_68"].FileID != pic {
			t.Fatalf("obsidian %v: after the bytes: %+v", obsidian, got["page_68"])
		}
		if len(h.missingFiles(p)) != 0 {
			t.Errorf("obsidian %v: still missing", obsidian)
		}
		// An edit of the ink on the Mac, and one of the page itself.
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			elByID(t, els, "n1_ink")["x"] = 40.0
			changedOnMac(elByID(t, els, "n1_ink"))
			elByID(t, els, "page_68")["x"] = 300.0
			changedOnMac(elByID(t, els, "page_68"))
			return els
		})
		readCanvas(h, id)
		held := heldNote(t, h, "n1")
		if el, _ := held.Element("ink"); el.X != 40 || held.Kobodraw.Page.Picture != pic || len(held.Elements) != 1 {
			t.Errorf("obsidian %v: after the Mac edit: %+v %+v", obsidian, held.Elements, held.Kobodraw.Page)
		}
		// Kept while the note names it, also when it is old.
		old := time.Now().Add(-time.Hour)
		os.Chtimes(filepath.Join(h.files.noteDir("n1"), pic+".png"), old, old)
		h.pruneFiles("n1")
		if !h.files.has("n1", pic) {
			t.Errorf("obsidian %v: the picture of the page was pruned", obsidian)
		}
	}
}

// TestBookCanvasNoEmptyPages: a page of a flowing book with highlights
// only, or one only a sheet's arrow reaches, is not in the file until the
// hub holds its picture, and then it comes with it; ink shows at once, on
// the outline of its page. A PDF page never waits.
func TestBookCanvasNoEmptyPages(t *testing.T) {
	const layout = "1339990873 68 1264x1680"
	files, _ := openFiles(t.TempDir())
	ex, _ := newExporter(t.TempDir(), true, files)
	highlight := func(n *note.Note) *note.Note {
		n.Elements[0].CustomData = json.RawMessage(`{"kobodraw":true,"kobodraw_highlight":{"text":"two words"}}`)
		return n
	}
	own := note.New("own", "Classical Mechanics", 1)
	own.Kobodraw.Book = epubPage("x", 1, layout).Kobodraw.Book
	own.Elements = pageNoteOf("x", 1, "arrow").Elements
	first, marked, inked := epubPage("n1", 1, layout), highlight(epubPage("n2", 4, layout, "hl")), epubPage("n3", 9, layout, "ink")
	first.Kobodraw.Page.Reached = "own_arrow"
	pics := map[*note.Note]string{}
	for i, n := range []*note.Note{first, marked, inked} {
		pics[n] = pagePicture(t, n, nil, testImage(t, "png", 4+i, 3))
	}
	got, _ := sceneOf(t, exportBook(t, ex, own, first, marked, inked))
	if got["page_1"].ID != "" || got["page_4"].ID != "" || got["label_4"].ID != "" || got["n2_hl"].ID != "" ||
		got["page_9"].Type != excalidraw.Rectangle || got["n3_ink"].ID == "" || got["own_arrow"].ID == "" {
		t.Fatalf("without the pictures: %v", got)
	}
	for i, n := range []*note.Note{first, marked, inked} {
		if _, _, err := files.put(n.ID(), pics[n], "", testImage(t, "png", 4+i, 3)); err != nil {
			t.Fatal(err)
		}
	}
	got, _ = sceneOf(t, exportBook(t, ex, own, first, marked, inked))
	if got["page_1"].FileID != pics[first] || got["page_4"].FileID != pics[marked] || got["page_9"].FileID != pics[inked] || got["n2_hl"].ID == "" {
		t.Errorf("with the pictures: %v", got)
	}
	pdf := highlight(pageNoteOf("p1", 2, "hl"))
	if got, _ := sceneOf(t, exportBook(t, ex, pdf)); got["page_2"].Type != excalidraw.Image || got["p1_hl"].ID == "" {
		t.Errorf("a PDF page: %v", got)
	}
}

// TestHubPageAnchorKept: the anchor of a page (where it is in the book's
// text) reaches the book file, in both kinds of export: the label names
// the chapter and the page element keeps the text; an edit of the ink in
// the file and the plugin's way of writing it leave the note's anchor as
// it was.
func TestHubPageAnchorKept(t *testing.T) {
	anchor := note.Anchor{From: "/body/DocFragment[3]/body/p[12]/text().57", To: "/body/DocFragment[3]/body/p[15]/text().8",
		Text: "It was the best of times,\nit was the worst of times", Chapter: "Book the First"}
	for _, obsidian := range []bool{false, true} {
		p := epubPage("n1", 68, "1339990873 68 1264x1680", "ink")
		p.Kobodraw.Page.Anchor = anchor
		h := bookHub(t, obsidian, p)
		id := bookFile(p)
		path := writeCanvas(t, h, id)
		got, _ := sceneOf(t, path)
		if got["label_68"].Text != "p. 68, Book the First" {
			t.Errorf("obsidian %v: label %q", obsidian, got["label_68"].Text)
		}
		if !strings.Contains(string(got["page_68"].CustomData), `"text":"It was the best of times,\nit was the worst of times"`) {
			t.Errorf("obsidian %v: page customData %s", obsidian, got["page_68"].CustomData)
		}
		if obsidian && !strings.Contains(readString(t, path), "p. 68, Book the First") {
			t.Errorf("the chapter is not among the file's searchable texts")
		}
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			elByID(t, els, "n1_ink")["x"] = 40.0
			changedOnMac(elByID(t, els, "n1_ink"))
			return els
		})
		readCanvas(h, id)
		held := heldNote(t, h, "n1")
		if el, _ := held.Element("ink"); el.X != 40 || held.Kobodraw.Page.Anchor != anchor {
			t.Errorf("obsidian %v: after the Mac edit: %+v %+v", obsidian, held.Elements, held.Kobodraw.Page)
		}
	}
}
