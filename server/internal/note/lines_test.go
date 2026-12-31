package note_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"reflect"
	"strings"
	"testing"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// linesPage is the page block of page 68 with extra after its layout.
func linesPage(extra string) string {
	return `{"n":68,"w":1264,"h":1680,"layout":"77 120 1264x1680"` + extra + `}`
}

func decodePageDoc(t *testing.T, page string, updated int64) *note.Note {
	t.Helper()
	n, err := note.Decode([]byte(pageDoc(page)))
	if err != nil {
		t.Fatal(err)
	}
	n.Kobodraw.Updated = updated
	return n
}

// The lines of a page keep through a round trip, a clone and Equal.
func TestPageLinesRoundTrip(t *testing.T) {
	const lines = `[{"x":60,"y":80.5,"w":1100,"h":48,"text":"It was the best of \u003ctimes\u003e,"},{"x":60,"y":128,"w":300,"h":48,"text":"it was “the worst”"}]`
	n := decodePageDoc(t, linesPage(`,"lines":`+lines), 100)
	want := []note.Line{{X: 60, Y: 80.5, W: 1100, H: 48, Text: "It was the best of <times>,"}, {X: 60, Y: 128, W: 300, H: 48, Text: "it was “the worst”"}}
	if got := n.PageOf().Lines; !reflect.DeepEqual(got, want) {
		t.Fatalf("lines %+v", got)
	}
	b, _ := n.Encode()
	back, err := note.Decode(b)
	if err != nil || !bytes.Contains(b, []byte(`"lines":`+lines)) || !back.Kobodraw.Equal(n.Kobodraw) {
		t.Fatalf("read back: %v %s", err, b)
	}
	c := n.Clone()
	c.Kobodraw.Page.Lines[1].Text = "other"
	if c.Kobodraw.Equal(n.Kobodraw) || n.PageOf().Lines[1].Text != want[1].Text {
		t.Error("Equal ignores the lines, or the clone shares them")
	}
}

// A line that breaks a rule is left out, and so are lines after the
// 200th; a list without a good line is none.
func TestPageLinesAreReadLeniently(t *testing.T) {
	line := func(x, y, w, h, text string) string {
		return fmt.Sprintf(`{"x":%s,"y":%s,"w":%s,"h":%s,"text":%s}`, x, y, w, h, text)
	}
	good := line("-5", "0", "10.0", "2", `"good"`)
	for _, bad := range []string{`3`, `null`, `"text"`, `[]`, `{}`, `{"x":1,"y":1,"w":1,"text":"no h"}`,
		line(`"1"`, "1", "1", "1", `"a"`), line("null", "1", "1", "1", `"a"`), line("1", "1", "0", "1", `"a"`), line("1", "1", "1", "-1", `"a"`),
		line("100001", "1", "1", "1", `"a"`), line("1", "-100001", "1", "1", `"a"`), line("1", "1", "1", "1e999", `"a"`),
		line("1", "1", "1", "1", `""`), line("1", "1", "1", "1", `7`), line("1", "1", "1", "1", `"`+strings.Repeat("é", 500)+`x"`)} {
		n := decodePageDoc(t, linesPage(`,"lines":[`+bad+`,`+good+`]`), 1)
		if p := n.PageOf(); p == nil || !reflect.DeepEqual(p.Lines, []note.Line{{X: -5, W: 10, H: 2, Text: "good"}}) {
			t.Errorf("with %.80s: %+v", bad, p)
		}
		if n = decodePageDoc(t, linesPage(`,"lines":[`+bad+`]`), 1); n.PageOf() == nil || n.PageOf().Lines != nil {
			t.Errorf("only %.80s: %+v", bad, n.PageOf())
		}
	}
	for _, none := range []string{`{}`, `[]`, `null`, `"x"`, `7`} {
		n := decodePageDoc(t, linesPage(`,"lines":`+none), 1)
		if b, _ := n.Encode(); n.PageOf() == nil || n.PageOf().Lines != nil || bytes.Contains(b, []byte(`"lines"`)) {
			t.Errorf("lines %s: %+v", none, n.PageOf())
		}
	}
	longest := line("100000", "1", "1", "1", `"`+strings.Repeat("é", 500)+`"`)
	n := decodePageDoc(t, linesPage(`,"lines":[`+strings.Repeat(longest+",", 249)+longest+`]`), 1)
	if l := n.PageOf().Lines; len(l) != 200 || len(l[0].Text) != 1000 {
		t.Errorf("%d lines", len(l))
	}
}

// The lines the hub holds stay when a document comes without them, an
// older or a newer one (of a tablet that does not know them), but not when
// it brings the page's picture or shows another page; new lines replace
// them.
func TestMergeKeepsPageLines(t *testing.T) {
	lines := func(text string) string {
		return `,"lines":[{"x":1,"y":2,"w":3,"h":4,"text":"` + text + `"}]`
	}
	const picture = `,"picture":"0f3a9c1e5b7d2468ace013579bdf2468ace01357"`
	for _, c := range []struct {
		name, held, sent string
		at               int64
		want             string
	}{
		{"an older one without", linesPage(lines("held")), linesPage(""), 100, "held"},
		{"an older one with others", linesPage(lines("held")), linesPage(lines("sent")), 100, "held"},
		{"an older one that brings them", linesPage(""), linesPage(lines("sent")), 100, "sent"},
		{"an older one for a page with a picture", linesPage(picture), linesPage(lines("sent")), 100, ""},
		{"a newer one without", linesPage(lines("held")), linesPage(""), 300, "held"},
		{"a newer one with others", linesPage(lines("held")), linesPage(lines("sent")), 300, "sent"},
		{"one as new with others", linesPage(lines("held")), linesPage(lines("sent")), 200, "sent"},
		{"a newer one with a picture", linesPage(lines("held")), linesPage(picture), 300, ""},
		{"a newer one of another layout", linesPage(lines("held")), `{"n":68,"w":1264,"h":1680,"layout":"other"}`, 300, ""},
	} {
		hub := decodePageDoc(t, c.held, 200)
		before := hub.Clone()
		m, err := hub.Merge(decodePageDoc(t, c.sent, c.at))
		if err != nil {
			t.Fatal(err)
		}
		got := ""
		if l := hub.PageOf().Lines; len(l) > 0 {
			got = l[0].Text
		}
		if got != c.want || m.Changed == hub.Kobodraw.Equal(before.Kobodraw) {
			t.Errorf("%s: lines %q, changed %v", c.name, got, m.Changed)
		}
	}
}

// linesCanvas is the canvas of page 7, 1000 by 1500 at y 0, and page 8
// below it, page 7 with the lines given.
func linesCanvas(t *testing.T, change func(p *note.CanvasPage), pdf string) *note.Note {
	t.Helper()
	a, b := pageNote("a", 7, 1000, 1500, 1, rect("r", 0, 0)), pageNote("b", 8, 1000, 1500, 2, rect("r", 0, 0))
	a.Kobodraw.Page.Anchor = note.Anchor{From: "/a", Text: "words"}
	// Widths at a font size of 1000: "Hill" 722+222+222+222 = 1388, "to be"
	// 278+556+278+556+556 = 2224, "–ж" 556+556 (not in the table) = 1112,
	// "⅓中" 1000+1000 = 2000.
	a.Kobodraw.Page.Lines = []note.Line{
		{X: 100, Y: 50, W: 62.46, H: 60, Text: "Hill"},  // a heading, fits at 45
		{X: 20, Y: 110, W: 66.72, H: 40, Text: "to be"}, // fits at 30
		{X: 20, Y: 150, W: 77.84, H: 40, Text: "to be"}, // stretched, at 35
		{X: 20, Y: 190, W: 31.136, H: 40, Text: "–ж"},   // narrow letters, at 28
		{X: 20, Y: 230, W: 111.2, H: 40, Text: "to be"}, // at 50, higher than the line
		{X: 20, Y: 270, W: 62, H: 40, Text: "⅓中"},       // at 31
	}
	pages := note.BookPages([]*note.Note{a, b}, false)
	pages[0].Lines, pages[0].Anchor = note.PageLines(pages[0].Notes), note.PageAnchor(pages[0].Notes)
	if change != nil {
		change(&pages[0])
	}
	c, _, _ := note.BookCanvas("book-1", "Mechanics", a.Kobodraw.Book, nil, []note.CanvasColumn{{Pages: pages}}, pdf)
	return c
}

// A page with lines shows the outline with one locked text per line over
// it, under the labels and the ink. The lines 40 high fit at 30, 35, 28, 40
// and 31: a quarter of them at 30, so that is their size, and the one that
// fits at less keeps its own. None is wider than its box.
func TestBookCanvasPageLines(t *testing.T) {
	c := linesCanvas(t, nil, "")
	var ids []string
	for _, el := range c.Elements {
		ids = append(ids, el.ID)
	}
	if got := strings.Join(ids, " "); got != "page_7 page_7_line_0 page_7_line_1 page_7_line_2 page_7_line_3 page_7_line_4 page_7_line_5 page_8 label_7 label_8 a_r b_r" {
		t.Fatalf("order %s", got)
	}
	els := byID(c.Elements)
	if p := els["page_7"]; p.Type != excalidraw.Rectangle || p.Width != 1000 || p.Height != 1500 || !p.Locked || !bytes.Contains(p.CustomData, []byte(`"kobodraw_page":{"from":"/a","text":"words"}`)) {
		t.Errorf("page 7: %+v", p)
	}
	for id, want := range map[string]struct {
		text                 string
		x, y, w, h, font, lh float64
	}{
		"page_7_line_0": {"Hill", 100, 50, 62.46, 60, 45, 60.0 / 45},
		"page_7_line_1": {"to be", 20, 110, 66.72, 40, 30, 40.0 / 30},
		"page_7_line_2": {"to be", 20, 150, 66.72, 40, 30, 40.0 / 30},
		"page_7_line_3": {"–ж", 20, 190, 31.136, 40, 28, 40.0 / 28},
		"page_7_line_4": {"to be", 20, 230, 66.72, 40, 30, 40.0 / 30},
		"page_7_line_5": {"⅓中", 20, 270, 60, 40, 30, 40.0 / 30},
	} {
		el := els[id]
		if el.Text != want.text || el.OriginalText != want.text || el.X != want.x || el.Y != want.y || math.Abs(el.Width-want.w) > 1e-9 ||
			el.Height != want.h || el.FontSize != want.font || el.LineHeight != want.lh {
			t.Errorf("%s: %+v", id, el)
		}
		if el.Type != excalidraw.Text || !el.Locked || el.FontFamily != 2 || el.TextAlign != "left" || el.VerticalAlign != "top" ||
			!el.AutoResize || el.ContainerID != nil || !note.IsMade("book-1", el) {
			t.Errorf("%s: %+v", id, el)
		}
	}
	if err := c.Validate(); err != nil {
		t.Error(err)
	}

	// A line by itself in its height is never set higher than the line.
	c = linesCanvas(t, func(p *note.CanvasPage) { p.Lines = []note.Line{{W: 900, H: 40, Text: "to be"}} }, "")
	if el := byID(c.Elements)["page_7_line_0"]; el.FontSize != 40 || el.LineHeight != 1 {
		t.Errorf("a wide line: %+v", el)
	}
}

// The page's picture and a linked PDF page win over its lines.
func TestBookCanvasPictureWinsOverLines(t *testing.T) {
	picture := linesCanvas(t, func(p *note.CanvasPage) { p.Picture = "pic1" }, "")
	pdf := linesCanvas(t, nil, "Mechanics.pdf")
	for _, c := range []*note.Note{picture, pdf} {
		if c.Elements[0].Type != excalidraw.Image || c.Elements[1].ID != "page_8" {
			t.Errorf("%+v", c.Elements[:2])
		}
	}
	if picture.Elements[0].FileID != "pic1" {
		t.Errorf("%+v", picture.Elements[0])
	}
}

// Lines within the limits that make no sense still make a file an app can
// open: one that would have no size is left out, and control characters,
// which would break the Text Elements section, become spaces.
func TestBookCanvasOddLines(t *testing.T) {
	c := linesCanvas(t, func(p *note.CanvasPage) {
		p.Lines = []note.Line{{W: 5, H: 1, Text: "\u00ad"}, {W: 27.76, H: 1, Text: "Hi\r\n\nll"}, {W: 1e-9, H: 1e-9, Text: "x"}, {W: 1, H: 1e5, Text: "x"}}
	}, "")
	if err := c.Validate(); err != nil {
		t.Error(err)
	}
	b, err := c.Obsidian(nil, note.ObsidianOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := excalidraw.ParseObsidian(b); err != nil {
		t.Error(err)
	}
	els := byID(c.Elements)
	if els["page_7_line_0"].ID != "" || els["page_7_line_2"].ID != "" || els["page_7_line_1"].Text != "Hi   ll" {
		t.Errorf("%+v", els)
	}
	c = linesCanvas(t, func(p *note.CanvasPage) {
		p.Lines = []note.Line{{W: 5, H: 1, Text: "\u00ad"}, {W: 1e-300, H: 1e-300, Text: "x"}}
	}, "")
	if _, err := json.Marshal(c); err != nil || c.Elements[1].ID != "page_8" {
		t.Errorf("%v %+v", err, c.Elements[1])
	}
}

// In an Obsidian file each line is a text element with an id of 8
// characters and its own block in the Text Elements section.
func TestPageLinesInObsidian(t *testing.T) {
	c := linesCanvas(t, nil, "")
	b, err := c.Obsidian(nil, note.ObsidianOptions{Compact: true})
	if err != nil {
		t.Fatal(err)
	}
	f, err := excalidraw.ParseObsidian(b)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := f.Scene()
	scene, err := excalidraw.ParseScene(raw)
	if err != nil {
		t.Fatal(err)
	}
	els, _ := scene.DecodeElements()
	texts := 0
	for _, el := range els {
		if el.Type != excalidraw.Text {
			continue
		}
		texts++
		if !note.IsMade("book-1", el) {
			t.Errorf("not told as the hub's: %+v", el)
		}
		if len(el.ID) != 8 || !strings.Contains(string(b), "\n"+el.Text+" ^"+el.ID+"\n\n") {
			t.Errorf("no block for %+v", el)
		}
		// A copy of it is the owner's.
		el.ID = "abcd1234"
		if note.IsMade("book-1", el) {
			t.Error("a copy counts as the hub's")
		}
	}
	if texts != 8 { // six lines, two labels
		t.Errorf("%d texts", texts)
	}
}
