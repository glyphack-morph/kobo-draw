package hub

// Pages that show their text as lines (note.Page.Lines) in the book's file.

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

const linesLayout = "1339990873 68 1264x1680"

// linedPage is a page note of a flowing book holding ids, whose page shows
// texts as lines.
func linedPage(id string, n int, texts []string, ids ...string) *note.Note {
	p := epubPage(id, n, linesLayout, ids...)
	for i := range p.Elements {
		p.Elements[i].Updated = 1000
	}
	for i, text := range texts {
		p.Kobodraw.Page.Lines = append(p.Kobodraw.Page.Lines, note.Line{X: 60, Y: float64(80 + 48*i), W: 1100, H: 48, Text: text})
	}
	return p
}

// lineIn returns the element of els that shows text.
func lineIn(t *testing.T, els []map[string]any, text string) map[string]any {
	t.Helper()
	for _, el := range els {
		if el["text"] == text {
			return el
		}
	}
	t.Fatalf("no text %q", text)
	return nil
}

// A page whose lines come or change with nothing else reaches the book's
// file, also one with highlights only, and the hub sends the lines back to
// a tablet. The picture wins once its bytes are here.
func TestHubPageLinesReachTheFile(t *testing.T) {
	p := linedPage("n1", 68, nil, "hl")
	p.Elements[0].CustomData = json.RawMessage(`{"kobodraw":true,"kobodraw_highlight":{"text":"two words"}}`)
	h := bookHub(t, true, p)
	id := bookFile(p)
	send := func(p *note.Note) string {
		t.Helper()
		if _, err := h.applySnapshot(protocol.Snapshot{Note: p.Clone()}); err != nil {
			t.Fatal(err)
		}
		if !touched(h, "n1") {
			t.Fatal("the lines alone did not save the note")
		}
		h.save("n1")
		if !touched(h, id) {
			t.Fatal("the note did not ask for its canvas")
		}
		return readString(t, writeCanvas(t, h, id))
	}
	if text := send(linedPageLike(p, "It was the best of times,")); !strings.Contains(text, "\nIt was the best of times, ^") || !strings.Contains(text, "n1_hl") {
		t.Errorf("no line in the file:\n%s", text)
	}
	if text := send(linedPageLike(p, "it was the worst")); !strings.Contains(text, "\nit was the worst ^") {
		t.Errorf("the changed line is not in the file:\n%s", text)
	}
	want := linedPageLike(p, "it was the worst").Kobodraw.Page.Lines
	b, _ := heldNote(t, h, "n1").Encode()
	if back, err := note.Decode(b); err != nil || !reflect.DeepEqual(back.PageOf().Lines, want) {
		t.Errorf("sent back: %v %+v", err, back.PageOf())
	}

	png := testImage(t, "png", 4, 3)
	held := heldNote(t, h, "n1").Clone()
	pic := pagePicture(t, held, h.files, png)
	putNotes(h, held)
	els, _ := sceneOf(t, writeCanvas(t, h, id))
	if els["page_68"].FileID != pic {
		t.Errorf("page %+v", els["page_68"])
	}
	for _, el := range els {
		if strings.HasPrefix(el.ID, "page_68_line_") || el.Text == "it was the worst" {
			t.Errorf("a line beside the picture: %+v", el)
		}
	}
}

// linedPageLike is p with text as its one line.
func linedPageLike(p *note.Note, text string) *note.Note {
	c := p.Clone()
	c.Kobodraw.Page.Lines = linedPage("x", 1, []string{text}).Kobodraw.Page.Lines
	return c
}

// The owner moves, retypes and deletes lines, and draws beside them: only
// the ink reaches the note, no copy of the file is kept, and the next write
// puts the lines back. A copy the owner made of a line is the owner's.
func TestPageLinesEditedOnMac(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		p := linedPage("n1", 68, []string{"one", "two", "three", "four"}, "ink")
		h := bookHub(t, obsidian, p)
		id := bookFile(p)
		path := writeCanvas(t, h, id)
		before, _ := sceneOf(t, path)
		edit := func(more func(els []map[string]any) []map[string]any) {
			editCanvas(t, path, func(els []map[string]any) []map[string]any {
				one, two := lineIn(t, els, "one"), lineIn(t, els, "two")
				one["x"], two["text"], two["originalText"] = 700.0, "2", "2"
				changedOnMac(one)
				changedOnMac(two)
				return more(without(els, lineIn(t, els, "three")["id"].(string)))
			})
			readCanvas(h, id)
			if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
				t.Errorf("obsidian %v: copies kept: %v", obsidian, m)
			}
		}
		edit(func(els []map[string]any) []map[string]any { return els })
		if held := heldNote(t, h, "n1"); !held.SameDrawing(p) || !held.Kobodraw.Equal(p.Kobodraw) {
			t.Errorf("obsidian %v: the note changed: %v %+v", obsidian, elementIDs(held.Elements), held.Kobodraw)
		}
		writeCanvas(t, h, id)
		after, _ := sceneOf(t, path)
		if !reflect.DeepEqual(after, before) {
			t.Errorf("obsidian %v: not put back: %v", obsidian, after)
		}

		edit(func(els []map[string]any) []map[string]any {
			ink := elByID(t, els, "n1_ink")
			ink["x"] = 40.0
			changedOnMac(ink)
			copied := drawnOnMac(t, els, lineIn(t, els, "four")["id"].(string), "maccopy1", 200, 300)
			copied["customData"] = lineIn(t, els, "four")["customData"]
			return append(els, copied)
		})
		held := heldNote(t, h, "n1")
		if ink, _ := held.Element("ink"); ink.X != 40 || len(held.Elements) != 2 || held.Elements[1].Text != "four" ||
			!reflect.DeepEqual(held.Kobodraw.Page, p.Kobodraw.Page) {
			t.Errorf("obsidian %v: after the edit: %v", obsidian, held.Elements)
		}
	}
}

// The Obsidian plugin opens and saves the file, which measures the lines
// anew: no edit, and no write in answer.
func TestPageLinesSurvivePluginSave(t *testing.T) {
	p := linedPage("n1", 68, []string{"# Chapter 1", "It was the best of times,"}, "ink")
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	touched(h, id)
	pluginSave(t, path)
	readCanvas(h, id)
	if held := heldNote(t, h, "n1"); !held.SameDrawing(p) {
		t.Errorf("the note changed: %v", elementIDs(held.Elements))
	}
	if touched(h, id) || len(macEdits(t, filepath.Dir(path))) != 0 {
		t.Error("the save was answered")
	}
}

// An app saves a copy of the file from before a page left it: neither the
// page's lines nor its label, whose id an Obsidian file hashes from page 100
// on, nor the label of the tenth earlier layout, come into the note of the
// page above as texts of the owner.
func TestHubTextsInAnOlderSave(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		p, q := linedPage("n1", 168, []string{"one", "two"}, "ink"), linedPage("n2", 9, []string{"three"}, "ink")
		notes := []*note.Note{p, q}
		q.Kobodraw.Updated = 100
		for i := range 10 {
			old := epubPage(fmt.Sprintf("old%d", i), 9, fmt.Sprintf("layout %d", i), "ink")
			old.Kobodraw.Updated = int64(50 - i)
			notes = append(notes, old)
		}
		h := bookHub(t, obsidian, notes...)
		id := bookFile(p)
		path := writeCanvas(t, h, id)
		older := readString(t, path)
		if n := strings.Count(older, `"text":"Earlier layout`); n != 10 {
			t.Fatalf("%d labels of earlier layouts", n)
		}
		for _, n := range []*note.Note{p, notes[len(notes)-1]} {
			n.Delete([]string{"ink"}, 2000)
			putNotes(h, n)
		}
		writeCanvas(t, h, id)
		saveOnMac(t, path, older)
		readCanvas(h, id)
		for _, want := range notes {
			if held := heldNote(t, h, want.ID()); !held.SameDrawing(want) {
				t.Errorf("obsidian %v: %s holds %v", obsidian, want.ID(), held.Elements)
			}
		}
	}
}

// A copy the owner makes of a label is the owner's, and moves from page to
// page like other ink; the label it is of stays the hub's.
func TestLabelCopiedOnMac(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		p, q := linedPage("n1", 168, nil, "ink"), linedPage("n2", 190, nil, "ink")
		h := bookHub(t, obsidian, p, q)
		id := bookFile(p)
		path := writeCanvas(t, h, id)
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			label := lineIn(t, els, "p. 168")
			copied := drawnOnMac(t, els, label["id"].(string), "maccopy1", 200, 300)
			copied["customData"] = label["customData"]
			label["x"] = 500.0
			changedOnMac(label)
			return append(els, copied)
		})
		readCanvas(h, id)
		if held := heldNote(t, h, "n1"); len(held.Elements) != 2 || held.Elements[1].ID != "maccopy1" || held.Elements[1].Text != "p. 168" {
			t.Fatalf("obsidian %v: page 168 holds %v", obsidian, held.Elements)
		}
		writeCanvas(t, h, id)
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			for _, el := range els {
				if el["text"] == "p. 168" && el["x"] == 200.0 {
					el["y"] = elByID(t, els, "page_190")["y"].(float64) + 300
					changedOnMac(el)
				}
			}
			return els
		})
		readCanvas(h, id)
		if a, b := heldNote(t, h, "n1"), heldNote(t, h, "n2"); len(a.Elements) != 1 || len(b.Elements) != 2 || b.Elements[1].Text != "p. 168" {
			t.Errorf("obsidian %v: after the move: %v and %v", obsidian, elementIDs(a.Elements), elementIDs(b.Elements))
		}
	}
}

// The file an earlier hub wrote has labels that do not name themselves:
// moved, retyped or measured anew by the plugin, they stay the hub's.
func TestLabelsWithoutTheMark(t *testing.T) {
	p := linedPage("n1", 168, nil, "ink")
	h := bookHub(t, true, p)
	id := bookFile(p)
	path := writeCanvas(t, h, id)
	mark := `,"` + note.MadeKey + `":"label_168"`
	if !strings.Contains(readString(t, path), mark) {
		t.Fatal("the label does not name itself")
	}
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		label := lineIn(t, els, "p. 168")
		label["customData"], label["x"], label["text"], label["originalText"] = map[string]any{"kobodraw": true}, 90.0, "p. 1!", "p. 1!"
		changedOnMac(label)
		return els
	})
	pluginSave(t, path)
	readCanvas(h, id)
	if held := heldNote(t, h, "n1"); !held.SameDrawing(p) {
		t.Errorf("the note holds %v", held.Elements)
	}
	if text := readString(t, writeCanvas(t, h, id)); !strings.Contains(text, mark) || strings.Contains(text, "p. 1!") {
		t.Error("the label was not put back")
	}
}
