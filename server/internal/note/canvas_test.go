package note_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// pageDoc is a page note as the tablet sends it, with the page block
// given as page (raw JSON, "" for none).
func pageDoc(page string) string {
	block := ""
	if page != "" {
		block = `,"page":` + page
	}
	return `{"type":"excalidraw","version":2,"source":"kobo-draw","elements":[],
"appState":{"name":"Mechanics p. 41","viewBackgroundColor":"#ffffff","gridSize":null,"scrollX":0,"scrollY":0,"zoom":{"value":1}},"files":{},
"kobodraw":{"format":2,"id":"` + noteID + `","created":1765185240,"updated":1765188120,"device":"kobo",
 "book":{"title":"Mechanics","authors":[],"file":"/mnt/onboard/Books/Mechanics.pdf","id":"b-42"}` + block + `}}`
}

func TestPageBlockRoundTrip(t *testing.T) {
	// KOReader on the 32-bit tablet may write whole numbers as 41.0.
	n, err := note.Decode([]byte(pageDoc(`{"n":41.0,"w":1264,"h":1788.5,"of":312.0}`)))
	if err != nil {
		t.Fatal(err)
	}
	want := note.Page{N: 41, W: 1264, H: 1788.5, Of: 312}
	if p := n.PageOf(); p == nil || !reflect.DeepEqual(*p, want) {
		t.Fatalf("page %+v", n.PageOf())
	}
	b, _ := n.Encode()
	if !bytes.Contains(b, []byte(`"page":{"n":41,"w":1264,"h":1788.5,"of":312}`)) {
		t.Errorf("encoded without the page: %s", b)
	}
	back, err := note.Decode(b)
	if err != nil || !back.Kobodraw.Equal(n.Kobodraw) || back.Summary().Page != 41 {
		t.Fatalf("read back: %v %+v", err, back.Kobodraw.Page)
	}
	c := n.Clone()
	c.Kobodraw.Page.N = 42
	if n.Kobodraw.Page.N != 41 || c.Kobodraw.Equal(n.Kobodraw) {
		t.Error("the clone shares the page, or Equal ignores it")
	}

	// A note without a page block encodes as before.
	plain, err := note.Decode([]byte(pageDoc("")))
	if err != nil {
		t.Fatal(err)
	}
	if b, _ := plain.Encode(); bytes.Contains(b, []byte(`"page"`)) || plain.PageOf() != nil || plain.Summary().Page != 0 {
		t.Errorf("a note without a page: %s", b)
	}

	// A broken block makes an ordinary note, never an error.
	for _, broken := range []string{`{"w":1264,"h":1788}`, `{"n":0,"w":1264,"h":1788}`, `{"n":1.5,"w":1264,"h":1788}`,
		`{"n":3,"w":0,"h":1788}`, `{"n":3,"w":1264,"h":-1}`, `{"n":3,"w":"wide","h":1788}`, `"p. 3"`, `[]`, `null`} {
		n, err := note.Decode([]byte(pageDoc(broken)))
		if err != nil || n.PageOf() != nil {
			t.Errorf("page %s: %v %+v", broken, err, n.Kobodraw.Page)
		}
	}
	if n, _ := note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"of":-4}`))); n.PageOf() == nil || n.PageOf().Of != 0 {
		t.Errorf("a broken of: %+v", n.Kobodraw.Page)
	}
}

// A flowing book's page block keeps its layout through a round trip; a
// layout that is no string or too long is left out.
func TestPageLayoutRoundTrip(t *testing.T) {
	n, err := note.Decode([]byte(pageDoc(`{"n":68,"w":1264,"h":1680,"of":300,"layout":" 1339990873 68 1264x1680 "}`)))
	if err != nil {
		t.Fatal(err)
	}
	if p := n.PageOf(); p == nil || p.Layout != "1339990873 68 1264x1680" {
		t.Fatalf("page %+v", n.PageOf())
	}
	b, _ := n.Encode()
	back, err := note.Decode(b)
	if err != nil || !bytes.Contains(b, []byte(`"layout":"1339990873 68 1264x1680"`)) || !back.Kobodraw.Equal(n.Kobodraw) {
		t.Fatalf("read back: %v %s", err, b)
	}
	c := n.Clone()
	c.Kobodraw.Page.Layout = "other"
	if c.Kobodraw.Equal(n.Kobodraw) {
		t.Error("Equal ignores the layout")
	}
	for _, bad := range []string{`3`, `["a"]`, `"` + strings.Repeat("x", 201) + `"`} {
		n, err := note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"layout":` + bad + `}`)))
		if err != nil || n.PageOf() == nil || n.PageOf().Layout != "" {
			t.Errorf("layout %s: %v %+v", bad, err, n.Kobodraw.Page)
		}
	}
}

// pageNote is a page note of the book "Mechanics" for page n of size w by
// h, holding els.
func pageNote(id string, n int, w, h float64, created int64, els ...excalidraw.Element) *note.Note {
	pn := note.New(id, fmt.Sprintf("Mechanics p. %d", n), created)
	pn.Kobodraw.Book = &note.Book{Title: "Mechanics", File: "/mnt/onboard/Books/Mechanics.pdf", ID: "b-42"}
	pn.Kobodraw.Page = &note.Page{N: n, W: w, H: h, Of: 9}
	pn.Elements = els
	return pn
}

func rect(id string, x, y float64) excalidraw.Element {
	el := excalidraw.Defaults(excalidraw.Rectangle)
	el.ID, el.X, el.Y, el.Width, el.Height = id, x, y, 10, 10
	return el
}

func byID(els []excalidraw.Element) map[string]excalidraw.Element {
	m := map[string]excalidraw.Element{}
	for _, el := range els {
		m[el.ID] = el
	}
	return m
}

func TestBookCanvasLayout(t *testing.T) {
	const w, h = 100.0, 200.0
	// Page 1: ink on, left of, right of and far below the page.
	p1 := pageNote("n1", 1, w, h, 1, rect("on", 40, 40), rect("a", -300, 10), rect("b", w+50, 20), rect("c", 10, h+500))
	empty := pageNote("n2", 2, w, h, 2)
	p3 := pageNote("n3", 3, w, h, 3, rect("a", 5, 5))
	pages := note.BookPages([]*note.Note{p3, empty, p1}, false)
	if len(pages) != 2 || pages[0].N != 1 || pages[1].N != 3 {
		t.Fatalf("pages %+v", pages)
	}
	c, _, links := note.BookCanvas("book-1", "Mechanics", p1.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, "Mechanics.pdf")
	got := byID(c.Elements)
	if c.Elements[0].ID != "page_1" || c.Elements[1].ID != "page_3" || c.Elements[2].ID != "label_1" || c.Elements[3].ID != "label_3" {
		t.Fatalf("order %v", c.Elements[:4])
	}
	page1, page3, label3 := got["page_1"], got["page_3"], got["label_3"]
	if page1.Y != 0 || page1.X != 0 || page1.Width != w || page1.Height != h || !page1.Locked || page1.Type != excalidraw.Image {
		t.Errorf("page 1 %+v", page1)
	}
	if got["n1_a"].X != -300 || got["n1_b"].X != w+50 || got["n1_a"].Y != 10 || got["n1_c"].Y != h+500 {
		t.Errorf("page 1 ink moved: %+v", got)
	}
	// Page 3's block starts PageGap below the stroke far below page 1.
	far := got["n1_c"]
	_, _, _, inkBottom := far.Bounds()
	if top := label3.Y; top != inkBottom+note.PageGap {
		t.Errorf("page 3 block starts at %g, want %g", top, inkBottom+note.PageGap)
	}
	if got["n3_a"].X != 5 || got["n3_a"].Y != page3.Y+5 {
		t.Errorf("page 3 ink %+v, page at %g", got["n3_a"], page3.Y)
	}
	if label3.Text != "p. 3" || label3.StrokeColor != "#868e96" || label3.FontSize != 16 || label3.Y+label3.Height+6 != page3.Y {
		t.Errorf("label %+v", label3)
	}
	if len(links) != 2 || links[1].ID != note.PageFileID("book-1", "3") || page3.FileID != links[1].ID || links[1].Raw != "[[Mechanics.pdf#page=3]]" {
		t.Errorf("links %+v", links)
	}
	if c.Kobodraw.Created != 1 || c.Kobodraw.Page != nil || c.ID() != "book-1" || c.Name() != "Mechanics" {
		t.Errorf("canvas meta %+v", c.Kobodraw)
	}

	// Without a link, pages are grey outlines.
	plain, _, links := note.BookCanvas("book-1", "Mechanics", p1.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, "")
	if el := plain.Elements[0]; el.Type != excalidraw.Rectangle || !el.Locked || el.Width != w || links != nil {
		t.Errorf("outline %+v", el)
	}
	if err := plain.Validate(); err != nil {
		t.Error(err)
	}
}

// penLine is a line through pts, in the note's units.
func penLine(id string, pts ...[2]float64) excalidraw.Element {
	el := excalidraw.Defaults(excalidraw.Freedraw)
	el.ID, el.X, el.Y = id, pts[0][0], pts[0][1]
	for _, p := range pts {
		el.Points = append(el.Points, [2]float64{p[0] - el.X, p[1] - el.Y})
	}
	return el
}

// TestBookPagesRule: the pages of a book canvas are those with ink on
// them, also ink that starts beside the page or at another page or sheet,
// and those with highlights. Ink that touches no page keeps its place
// without the page.
func TestBookPagesRule(t *testing.T) {
	const w, h, gap = 320.0, 400.0, 10.0
	mark := rect("hl", 5, 5)
	mark.CustomData = []byte(`{"kobodraw_highlight":{"text":"two words"}}`)
	gone := rect("gone", 5, 5)
	gone.IsDeleted = true
	sheet := note.New("own", "Mechanics", 1)
	sheet.Elements = []excalidraw.Element{penLine("arrow", [2]float64{0, 0}, [2]float64{0, 50}), gone}
	for _, tc := range []struct {
		name  string
		notes []*note.Note
		want  string
	}{
		{"ink on the page", []*note.Note{pageNote("n", 3, w, h, 1, rect("a", 5, 5))}, "3"},
		{"a highlight only", []*note.Note{pageNote("n", 3, w, h, 1, mark)}, "3"},
		{"ink in the margin only", []*note.Note{pageNote("n", 3, w, h, 1, rect("a", w+20, 5))}, "3 bare"},
		{"an arrow from the margin onto the page",
			[]*note.Note{pageNote("n", 3, w, h, 1, rect("a", w+90, 5), penLine("s", [2]float64{w + 80, 5}, [2]float64{w - 5, 40}))}, "3"},
		{"a stroke whose box meets the page and whose line does not",
			[]*note.Note{pageNote("n", 3, w, h, 1, penLine("s", [2]float64{w - 3, -8}, [2]float64{w + 30, 60}))}, "3 bare"},
		{"an arrow from the margin of a page to the next", []*note.Note{
			pageNote("n", 3, w, h, 1, penLine("s", [2]float64{w + 50, 100}, [2]float64{w + 50, h + gap + 50}, [2]float64{w - 50, h + gap + 100})),
			pageNote("m", 4, w, h, 2)}, "3 bare, 4 joined"},
		{"a stroke up to the page before", []*note.Note{
			pageNote("n", 4, w, h, 1, penLine("s", [2]float64{50, 50}, [2]float64{50, -gap - 50})),
			pageNote("m", 3, w, h, 2)}, "3, 4 joined"},
		{"ink in the gap reaches no other page", []*note.Note{
			pageNote("n", 3, w, h, 1, penLine("s", [2]float64{50, 50}, [2]float64{50, h + 5})),
			pageNote("m", 4, w, h, 2)}, "3"},
		{"a page looked at or wiped", []*note.Note{pageNote("n", 3, w, h, 1, gone)}, ""},
		{"a page the sheet's arrow reaches", []*note.Note{reached(pageNote("n", 1, w, h, 1), "own_other own_arrow")}, "1"},
		{"a page of a sheet's arrow erased since", []*note.Note{reached(pageNote("n", 1, w, h, 1), "own_gone")}, ""},
	} {
		var got []string
		for _, p := range note.BookPages(tc.notes, false, sheet) {
			s := fmt.Sprint(p.N)
			if p.Bare {
				s += " bare"
			}
			if p.Joined {
				s += " joined"
			}
			got = append(got, s)
		}
		if s := strings.Join(got, ", "); s != tc.want {
			t.Errorf("%s: pages %q, want %q", tc.name, s, tc.want)
		}
	}

	// A page that ink joins to the one before lies under it as on the
	// tablet, so the arrow ends where it was drawn; the place between
	// belongs to the nearer page. The next page has the usual gap.
	n, m := pageNote("n", 3, w, h, 1, penLine("s", [2]float64{w + 50, 100}, [2]float64{w + 50, h + gap + 50}, [2]float64{w - 50, h + gap + 100})), pageNote("m", 4, w, h, 2)
	c, layout, _ := note.BookCanvas("book-1", "Mechanics", n.Kobodraw.Book, nil,
		[]note.CanvasColumn{{Pages: note.BookPages([]*note.Note{n, m, pageNote("k", 5, w, h, 3, mark)}, false)}}, "")
	got := byID(c.Elements)
	if got["page_3"].ID != "" || got["label_3"].ID == "" || got["n_s"].Y != 100 || got["page_4"].Y != h+gap || got["page_5"].Y < 2*h+gap+note.PageGap {
		t.Errorf("joined pages: %+v", got)
	}
	if layout.At(5, h) != "n" || layout.At(5, h+gap) != "m" || layout.At(5, 3*h) != "k" {
		t.Errorf("blocks %+v", layout.Blocks)
	}
}

// reached marks n as a page ink of a sheet reached (Page.Reached).
func reached(n *note.Note, ids string) *note.Note {
	n.Kobodraw.Page.Reached = ids
	return n
}

func TestBookCanvasIDsAreUnique(t *testing.T) {
	text := excalidraw.Defaults(excalidraw.Text)
	text.ID, text.Text, text.ContainerID = "t1", "hi", new("r1")
	text.Normalize()
	box := rect("r1", 0, 0)
	box.GroupIDs = []string{"g1"}
	box.BoundElements = []byte(`[{"id":"t1","type":"text"}]`)
	a := pageNote("n1", 4, 100, 100, 1, box, text)
	b := pageNote("n2", 4, 100, 100, 2, rect("r1", 0, 0))
	c := pageNote("n3", 5, 100, 100, 3, rect("r1", 0, 0))
	d := pageNote("n4", 4, 100, 100, 4, rect("r1", 0, 0))
	d.Kobodraw.Page.Layout = "old"
	sheet := note.New("own", "x", 0)
	sheet.Elements = []excalidraw.Element{rect("r1", 0, 0)}
	sheet2 := note.New("own2", "x", 0)
	sheet2.Elements = []excalidraw.Element{rect("r1", 0, 0)}
	canvas, _, _ := note.BookCanvas("book-1", "x", a.Kobodraw.Book, []*note.Note{sheet, sheet2},
		[]note.CanvasColumn{{Pages: note.BookPages([]*note.Note{a, b, c}, false)}, {Pages: note.BookPages([]*note.Note{d}, false)}}, "x.pdf")
	if err := canvas.Validate(); err != nil {
		t.Fatal(err)
	}
	got := byID(canvas.Elements)
	if len(got) != len(canvas.Elements) || got["n2_r1"].ID == "" || got["n3_r1"].ID == "" || got["n4_r1"].ID == "" ||
		got["own_r1"].ID == "" || got["own2_r1"].ID == "" || got["page_c1_4"].FileID == got["page_4"].FileID {
		t.Fatalf("ids %v", got)
	}
	if r := got["n1_r1"]; r.GroupIDs[0] != "n1_g1" || !strings.Contains(string(r.BoundElements), `"n1_t1"`) {
		t.Errorf("references %+v %s", r.GroupIDs, r.BoundElements)
	}
	if *got["n1_t1"].ContainerID != "n1_r1" || a.Elements[0].GroupIDs[0] != "g1" {
		t.Error("the container did not follow, or the page note changed")
	}
}

// TestBookCanvasSheetsAndColumns: the book's own notes lie above the
// first page, as they are, and earlier layouts lie to the right.
func bounds(el excalidraw.Element) (x1, y1, x2, y2 float64) { return el.Bounds() }

func TestBookCanvasSheetsAndColumns(t *testing.T) {
	text := excalidraw.Defaults(excalidraw.Text)
	text.ID, text.X, text.Y, text.Text, text.Locked = "t1", 500, -800, "a card", true
	text.CustomData = []byte(`{"kobodraw_card":{"id":"c1","part":"quote"}}`)
	text.Normalize()
	pic := excalidraw.Defaults(excalidraw.Image)
	pic.ID, pic.X, pic.Y, pic.Width, pic.Height, pic.FileID, pic.GroupIDs = "i1", 500, -700, 300, 120, "f1", []string{"g1"}
	stroke := rect("s1", 520, -560)
	stroke.GroupIDs = []string{"g1"}
	own := note.New("own", "My book", 1)
	own.Elements = []excalidraw.Element{text, pic, stroke}
	second := note.New("own2", "Second", 2)
	second.Elements = []excalidraw.Element{rect("x", 0, 0)}
	empty := note.New("own3", "Empty", 3)
	p1 := pageNote("n1", 1, 100, 200, 5, rect("a", -20, -50), rect("on", 5, 5))
	q1 := pageNote("q1", 1, 300, 400, 4, rect("a", 0, 0))
	c, _, _ := note.BookCanvas("book-1", "My book", own.Kobodraw.Book, []*note.Note{own, empty, second},
		[]note.CanvasColumn{{Layout: "new", Pages: note.BookPages([]*note.Note{p1}, false)}, {Layout: "old", Pages: note.BookPages([]*note.Note{q1}, false)}}, "")
	if err := c.Validate(); err != nil {
		t.Fatal(err)
	}
	got := byID(c.Elements)
	// The first column's top: the ink above page 1.
	_, top, _, _ := bounds(got["n1_a"])
	minX, minY, maxY := 1e9, 1e9, -1e9
	for _, id := range []string{"own_t1", "own_i1", "own_s1"} {
		x1, y1, _, y2 := bounds(got[id])
		minX, minY, maxY = min(minX, x1), min(minY, y1), max(maxY, y2)
	}
	if minX != 0 || maxY != top-note.PageGap {
		t.Errorf("sheet box x %g bottom %g, want 0 and %g", minX, maxY, top-note.PageGap)
	}
	// Moved as one block, not scaled, everything else as it was.
	ti, pi := got["own_t1"], got["own_i1"]
	if pi.X-ti.X != 0 || pi.Y-ti.Y != 100 || pi.Width != 300 || pi.Height != 120 || pi.FileID != "f1" || pi.GroupIDs[0] != "own_g1" ||
		!ti.Locked || string(ti.CustomData) != string(text.CustomData) || ti.Text != "a card" {
		t.Errorf("sheet %+v %+v", ti, pi)
	}
	// The second sheet lies above the first; the empty one takes no room.
	if x1, _, _, y2 := bounds(got["own2_x"]); y2 != minY-note.PageGap || x1 != 0 {
		t.Errorf("second sheet %+v, first top %g", got["own2_x"], minY)
	}
	// The earlier layout lies right of the first column, under its label.
	if left, _, _, _ := bounds(got["q1_a"]); left != got["page_1"].Width+note.PageGap || got["q1_a"].X != got["page_c1_1"].X {
		t.Errorf("second column at %g, first ends at %g", left, got["page_1"].Width)
	}
	if l := got["layout_1"]; l.Text != "Earlier layout "+note.LayoutTag("old") || l.X != got["page_c1_1"].X-1 || l.Y+l.Height > got["label_c1_1"].Y || !l.Locked {
		t.Errorf("layout label %+v", l)
	}
	if c.Kobodraw.Created != 1 || c.Kobodraw.Updated != 5 {
		t.Errorf("times %+v", c.Kobodraw)
	}
	// Without pages the sheet ends PageGap above y 0.
	alone, _, _ := note.BookCanvas("book-1", "My book", own.Kobodraw.Book, []*note.Note{own}, nil, "")
	if _, _, _, y2 := bounds(byID(alone.Elements)["own_s1"]); y2 != -note.PageGap {
		t.Errorf("alone: bottom %g", y2)
	}
}

func TestBookPagesNotedAndAll(t *testing.T) {
	p2 := pageNote("n2", 2, 100, 200, 1, rect("a", 0, 0))
	p5 := pageNote("n5", 5, 100, 300, 2, rect("a", 0, 0))
	p7 := pageNote("n7", 7, 100, 700, 3) // no ink
	notes := []*note.Note{p7, p5, p2}
	noted := note.BookPages(notes, false)
	if len(noted) != 2 || noted[0].N != 2 || noted[1].N != 5 {
		t.Fatalf("noted %+v", noted)
	}
	all := note.BookPages(notes, true)
	var got []string
	for _, p := range all {
		got = append(got, fmt.Sprintf("%d:%g:%d", p.N, p.H, len(p.Notes)))
	}
	// Of is 9; pages without a note take the nearest page's size, the
	// lower one on a tie.
	want := "1:200:0 2:200:1 3:200:0 4:300:0 5:300:1 6:300:0 7:700:0 8:700:0 9:700:0"
	if strings.Join(got, " ") != want {
		t.Errorf("all:\n got %s\nwant %s", strings.Join(got, " "), want)
	}
	if note.BookPages([]*note.Note{p7}, false) != nil {
		t.Error("a book without ink shows pages")
	}
}

// TestBookCanvasBlocks: each note's offset takes its elements back to the
// note, and each place of the canvas belongs to the note of the block it
// lies in, or the nearest one.
func TestBookCanvasBlocks(t *testing.T) {
	p1 := pageNote("n1", 1, 100, 200, 1, rect("a", 0, 0), rect("far", 10, 600))
	p3 := pageNote("n3", 3, 100, 200, 2, rect("a", 0, 0))
	q1 := pageNote("q1", 1, 300, 400, 3, rect("a", 0, 0))
	own := note.New("own", "My book", 0)
	own.Elements = []excalidraw.Element{rect("a", 40, -900)}
	notes := []*note.Note{p1, p3, q1, own}
	c, layout, _ := note.BookCanvas("book-1", "x", p1.Kobodraw.Book, []*note.Note{own},
		[]note.CanvasColumn{{Layout: "new", Pages: note.BookPages([]*note.Note{p1, p3}, false)}, {Layout: "old", Pages: note.BookPages([]*note.Note{q1}, false)}}, "")
	got := byID(c.Elements)
	for _, n := range notes {
		o, ok := layout.Notes[n.ID()]
		for _, el := range n.Elements {
			at := got[note.CanvasPrefix(n.ID())+el.ID]
			if !ok || at.X-o.DX != el.X || at.Y-o.DY != el.Y {
				t.Errorf("%s/%s at %g,%g, offset %+v, in the note %g,%g", n.ID(), el.ID, at.X, at.Y, o, el.X, el.Y)
			}
		}
		if els := note.CanvasElements(n, o); len(els) != len(n.Elements) || els[0].X != got[els[0].ID].X || els[0].Y != got[els[0].ID].Y {
			t.Errorf("CanvasElements of %s: %+v", n.ID(), els)
		}
	}
	page3, q, sheet, far := got["page_3"], got["page_c1_1"], got["own_a"], got["n1_far"]
	mid := (far.Y + far.Height + got["label_3"].Y) / 2 // the middle of the gap above page 3
	for _, c := range []struct {
		x, y float64
		want string
	}{
		{50, 100, "n1"},                   // on page 1
		{-5000, 100, "n1"},                // far left of it
		{50, far.Y + 5, "n1"},             // its ink far below the page
		{50, mid - 1, "n1"},               // the upper half of the gap
		{50, mid + 1, "n3"},               // the lower half
		{50, page3.Y + 10, "n3"},          // on page 3
		{50, 1e9, "n3"},                   // far below the last page
		{sheet.X + 5, sheet.Y + 5, "own"}, // on the sheet
		{50, -1e9, "own"},                 // far above it
		{q.X + 10, q.Y + 10, "q1"},        // on the earlier layout's page
		{q.X + 10, -1e9, "q1"},            // far above it
		{1e9, 100, "q1"},                  // far right
	} {
		if at := layout.At(c.x, c.y); at != c.want {
			t.Errorf("At(%g, %g) = %q, want %q", c.x, c.y, at, c.want)
		}
	}

	// Without own notes the first page reaches up without limit; with an
	// empty one, that one takes all of the room above the pages.
	_, alone, _ := note.BookCanvas("book-1", "x", p1.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: note.BookPages([]*note.Note{p1}, false)}}, "")
	if at := alone.At(50, -1e9); at != "n1" {
		t.Errorf("no sheets: %q", at)
	}
	empty := note.New("own", "My book", 0)
	_, withEmpty, _ := note.BookCanvas("book-1", "x", p1.Kobodraw.Book, []*note.Note{empty}, []note.CanvasColumn{{Pages: note.BookPages([]*note.Note{p1}, false)}}, "")
	if a, b := withEmpty.At(50, -1e9), withEmpty.At(50, 100); a != "own" || b != "n1" {
		t.Errorf("empty sheet: %q above, %q on the page", a, b)
	}
	// No block at all: nowhere.
	if at := (&note.BookLayout{}).At(0, 0); at != "" {
		t.Errorf("no blocks: %q", at)
	}
}

// TestBookCanvasBlocksAllPages: with every page shown, a page without a
// note belongs to the nearest page with one.
func TestBookCanvasBlocksAllPages(t *testing.T) {
	p2, p5 := pageNote("n2", 2, 100, 200, 1, rect("a", 0, 0)), pageNote("n5", 5, 100, 200, 2, rect("a", 0, 0))
	c, layout, _ := note.BookCanvas("book-1", "x", p2.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: note.BookPages([]*note.Note{p2, p5}, true)}}, "")
	got := byID(c.Elements)
	for page, want := range map[string]string{"page_1": "n2", "page_2": "n2", "page_3": "n2", "page_4": "n5", "page_5": "n5"} {
		el := got[page]
		if at := layout.At(el.X+50, el.Y+100); at != want {
			t.Errorf("%s: %q, want %q", page, at, want)
		}
	}
}

// The picture of a flowing book's page keeps through a round trip and
// counts among the note's pictures without an element showing it; one
// that is no file id, or of a note that is no page note, does not.
func TestPagePicture(t *testing.T) {
	const pic = "0f3a9c1e5b7d2468ace013579bdf2468ace01357"
	n, err := note.Decode([]byte(pageDoc(`{"n":68,"w":1264,"h":1680,"layout":"77 120 1264x1680","picture":"` + pic + `","reached":"own_a own_b"}`)))
	if err != nil {
		t.Fatal(err)
	}
	if p := n.PageOf(); p == nil || p.Picture != pic {
		t.Fatalf("page %+v", n.PageOf())
	}
	if ids := n.FileIDs(); len(ids) != 1 || ids[0] != pic {
		t.Errorf("file ids %v", ids)
	}
	b, _ := n.Encode()
	back, err := note.Decode(b)
	if err != nil || !bytes.Contains(b, []byte(`"picture":"`+pic+`","reached":"own_a own_b"`)) || !back.Kobodraw.Equal(n.Kobodraw) {
		t.Fatalf("read back: %v %s", err, b)
	}
	c := n.Clone()
	c.Kobodraw.Page.Picture = ""
	if c.Kobodraw.Equal(n.Kobodraw) || len(c.FileIDs()) != 0 {
		t.Error("Equal or FileIDs ignore the picture")
	}
	for _, bad := range []string{`3`, `""`, `"a/b"`, `"` + strings.Repeat("a", 200) + `"`} {
		n, err := note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"picture":` + bad + `}`)))
		if err != nil || n.PageOf() == nil || n.PageOf().Picture != "" {
			t.Errorf("picture %s: %v %+v", bad, err, n.Kobodraw.Page)
		}
	}
	// Shown once, the first note's that has one.
	img := excalidraw.Defaults(excalidraw.Image)
	img.ID, img.FileID = "i1", pic
	n.Elements = append(n.Elements, img)
	if ids := n.FileIDs(); len(ids) != 1 {
		t.Errorf("twice: %v", ids)
	}
}

// A page with a picture shows it as a locked image at the page's rect, a
// page without one the outline; a linked PDF page its PDF page.
func TestBookCanvasPageElements(t *testing.T) {
	a, b := pageNote("a", 1, 100, 200, 1, rect("r", 0, 0)), pageNote("b", 2, 100, 200, 2, rect("r", 0, 0))
	pages := note.BookPages([]*note.Note{a, b}, false)
	pages[0].Picture = "pic1"
	c, _, links := note.BookCanvas("book-1", "Mechanics", a.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, "")
	els := byID(c.Elements)
	if p := els["page_1"]; p.Type != excalidraw.Image || p.FileID != "pic1" || !p.Locked || p.Width != 100 || p.Height != 200 || p.Y != 0 {
		t.Errorf("page 1: %+v", p)
	}
	if p := els["page_2"]; p.Type != excalidraw.Rectangle || p.FileID != "" {
		t.Errorf("page 2: %+v", p)
	}
	if c.Elements[0].ID != "page_1" || len(links) != 0 {
		t.Errorf("order %v links %v", c.Elements[0].ID, links)
	}
	c, _, _ = note.BookCanvas("book-1", "Mechanics", a.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, "Mechanics.pdf")
	if p := byID(c.Elements)["page_1"]; p.FileID != note.PageFileID("book-1", "1") {
		t.Errorf("a PDF page: %+v", p)
	}
}

// A change made on the Mac while the tablet was away makes the hub's copy
// the newer one. The tablet's older document still brings the picture of
// the page, and never takes one away.
func TestMergeKeepsPagePictureOfOlderDocument(t *testing.T) {
	const pic = "0f3a9c1e5b7d2468ace013579bdf2468ace01357"
	const other = "1f3a9c1e5b7d2468ace013579bdf2468ace01357"
	page := func(picture string) string {
		if picture != "" {
			picture = `,"picture":"` + picture + `"`
		}
		return `{"n":68,"w":1264,"h":1680,"layout":"77 120 1264x1680"` + picture + `}`
	}
	decode := func(doc string, updated int64) *note.Note {
		n, err := note.Decode([]byte(pageDoc(doc)))
		if err != nil {
			t.Fatal(err)
		}
		n.Kobodraw.Updated = updated
		return n
	}
	hub := decode(page(""), 200)
	m, err := hub.Merge(decode(page(pic), 100))
	if err != nil || !m.Changed {
		t.Fatalf("merge: %v changed %v", err, m.Changed)
	}
	if p := hub.PageOf(); p == nil || p.Picture != pic || hub.Kobodraw.Updated != 200 {
		t.Fatalf("page %+v updated %d", hub.PageOf(), hub.Kobodraw.Updated)
	}
	// The hub's own, newer picture stays, and an older document without
	// one takes nothing away.
	hub = decode(page(other), 200)
	for _, older := range []string{page(pic), page("")} {
		if _, err := hub.Merge(decode(older, 100)); err != nil || hub.PageOf().Picture != other {
			t.Fatalf("older %s: %v page %+v", older, err, hub.PageOf())
		}
	}
}

// A flowing book's page block keeps its anchor through a round trip, a
// clone and Equal; a broken one is left out or cut short as the tablet
// does (Book.anchor in book.lua).
func TestPageAnchorRoundTrip(t *testing.T) {
	const a = `{"from":"/body/DocFragment[3]/body/p[12]/text().57","to":"/body/DocFragment[3]/body/p[15]/text().8","text":"It was the best of times","chapter":"Book the First"}`
	n, err := note.Decode([]byte(pageDoc(`{"n":68,"w":1264,"h":1680,"layout":"77 120 1264x1680","anchor":` + a + `}`)))
	if err != nil {
		t.Fatal(err)
	}
	want := note.Anchor{From: "/body/DocFragment[3]/body/p[12]/text().57", To: "/body/DocFragment[3]/body/p[15]/text().8",
		Text: "It was the best of times", Chapter: "Book the First"}
	if p := n.PageOf(); p == nil || p.Anchor != want {
		t.Fatalf("page %+v", n.PageOf())
	}
	b, _ := n.Encode()
	back, err := note.Decode(b)
	if err != nil || !bytes.Contains(b, []byte(`"anchor":`+a)) || !back.Kobodraw.Equal(n.Kobodraw) {
		t.Fatalf("read back: %v %s", err, b)
	}
	c := n.Clone()
	c.Kobodraw.Page.Anchor.Text = "other"
	if c.Kobodraw.Equal(n.Kobodraw) || n.PageOf().Anchor.Text != want.Text {
		t.Error("Equal ignores the anchor, or the clone shares it")
	}
	// None: nothing is written.
	plain, _ := note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"layout":"L"}`)))
	if b, _ := plain.Encode(); bytes.Contains(b, []byte(`"anchor"`)) {
		t.Errorf("an empty anchor is written: %s", b)
	}
	for _, bad := range []string{`3`, `{}`, `{"from":"p[3]"}`, `{"from":5}`, `{"from":"/` + strings.Repeat("x", 1024) + `"}`} {
		n, err := note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"anchor":` + bad + `}`)))
		if err != nil || n.PageOf() == nil || n.PageOf().Anchor != (note.Anchor{}) {
			t.Errorf("anchor %s: %v %+v", bad, err, n.Kobodraw.Page)
		}
	}
	long := strings.Repeat("é", 4096)
	n, _ = note.Decode([]byte(pageDoc(`{"n":3,"w":10,"h":20,"anchor":{"from":"/a","to":7,"text":"x` + long + `"}}`)))
	if got := n.PageOf().Anchor; got.To != "" || len(got.Text) != 4095 || !strings.HasSuffix(got.Text, "é") {
		t.Errorf("cut: to %q, %d bytes", got.To, len(got.Text))
	}
}

// An older document from the tablet still brings the anchor of the page,
// as the picture, and never takes one away.
func TestMergeKeepsPageAnchorOfOlderDocument(t *testing.T) {
	page := func(from string) string {
		anchor := ""
		if from != "" {
			anchor = `,"anchor":{"from":"` + from + `","text":"words"}`
		}
		return `{"n":68,"w":1264,"h":1680,"layout":"77 120 1264x1680"` + anchor + `}`
	}
	decode := func(doc string, updated int64) *note.Note {
		n, err := note.Decode([]byte(pageDoc(doc)))
		if err != nil {
			t.Fatal(err)
		}
		n.Kobodraw.Updated = updated
		return n
	}
	hub := decode(page(""), 200)
	if m, err := hub.Merge(decode(page("/a"), 100)); err != nil || !m.Changed || hub.PageOf().Anchor.From != "/a" {
		t.Fatalf("merge: %v %+v", err, hub.PageOf())
	}
	hub = decode(page("/b"), 200)
	for _, older := range []string{page("/a"), page("")} {
		if _, err := hub.Merge(decode(older, 100)); err != nil || hub.PageOf().Anchor.From != "/b" {
			t.Fatalf("older %s: %v %+v", older, err, hub.PageOf())
		}
	}
}

// A page with an anchor names its chapter in its label and keeps the
// anchor in its page element's customData; a page without one is as
// before.
func TestBookCanvasPageAnchor(t *testing.T) {
	a, b := pageNote("a", 1, 100, 200, 1, rect("r", 0, 0)), pageNote("b", 2, 100, 200, 2, rect("r", 0, 0))
	a.Kobodraw.Page.Anchor = note.Anchor{From: "/body/p[1]", To: "/body/p[9]", Text: "Call me Ishmael.", Chapter: " Loomings\n"}
	pages := note.BookPages([]*note.Note{a, b}, false)
	for i := range pages {
		pages[i].Anchor = note.PageAnchor(pages[i].Notes)
	}
	c, _, _ := note.BookCanvas("book-1", "Mechanics", a.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, "")
	els := byID(c.Elements)
	if l := els["label_1"]; l.Text != "p. 1, Loomings" {
		t.Errorf("label 1: %q", l.Text)
	}
	if l := els["label_2"]; l.Text != "p. 2" {
		t.Errorf("label 2: %q", l.Text)
	}
	var custom struct {
		Kobodraw bool        `json:"kobodraw"`
		Page     note.Anchor `json:"kobodraw_page"`
	}
	if err := json.Unmarshal(els["page_1"].CustomData, &custom); err != nil || !custom.Kobodraw || custom.Page != a.Kobodraw.Page.Anchor {
		t.Errorf("page 1 customData %s: %v", els["page_1"].CustomData, err)
	}
	if bytes.Contains(els["page_2"].CustomData, []byte("kobodraw_page")) {
		t.Errorf("page 2 customData %s", els["page_2"].CustomData)
	}
}
