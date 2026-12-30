package hub

// What the Obsidian Excalidraw plugin (2.30.1, with @zsviczian/excalidraw
// 0.18.154) does to an .excalidraw.md file when it merely opens it and
// autosaves it, and that the hub takes none of it for an edit of the
// owner's. Plugin paths are relative to the plugin's repository, package
// paths to the package's.

import (
	"encoding/json"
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

// pluginSource is the source the plugin writes into a drawing.
const pluginSource = "https://github.com/zsviczian/obsidian-excalidraw-plugin/releases/tag/2.30.1"

// textBlock is one block of the Text Elements section: its text, then
// " ^" and the element's id, then a blank line (written by the plugin in
// src/shared/ExcalidrawData.ts:1683).
var textBlock = regexp.MustCompile(`(?s)(.*?) \^([A-Za-z0-9_-]+)\n\n`)

// pluginSave rewrites the .excalidraw.md file at path the way the plugin
// does when it opens and autosaves it without an edit, then moves its time
// on, as a save does. Text is measured with the browser's fonts, which the
// hub cannot do; any other size shows the same.
func pluginSave(t *testing.T, path string) {
	t.Helper()
	md := readString(t, path)
	f, err := excalidraw.ParseObsidian([]byte(md))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := f.Scene()
	var scene struct {
		Type     string           `json:"type"`
		Version  int              `json:"version"`
		Source   string           `json:"source"`
		Elements []map[string]any `json:"elements"`
		AppState map[string]any   `json:"appState"`
		Files    map[string]any   `json:"files"`
	}
	if err := json.Unmarshal(b, &scene); err != nil {
		t.Fatal(err)
	}
	data := md[strings.Index(md, "# Excalidraw Data\n"):]
	texts := map[string]string{}
	section := data[strings.Index(data, "## Text Elements\n")+len("## Text Elements\n"):]
	section = section[:strings.Index(section, "\n%%\n")+1]
	if i := strings.Index(section, "## Embedded Files\n"); i >= 0 {
		section = section[:i]
	}
	for _, m := range textBlock.FindAllStringSubmatch(section, -1) {
		texts[m[2]] = m[1]
	}

	// Deleted elements are set aside on load and not written again
	// (src/shared/ExcalidrawData.ts:844-851).
	var els []map[string]any
	for _, el := range scene.Elements {
		if el["isDeleted"] != true {
			els = append(els, el)
		}
	}
	byID := map[string]map[string]any{}
	for _, el := range els {
		byID[el["id"].(string)] = el
	}

	// A drawing whose source names no plugin version counts as one of
	// 1.8.16 (src/shared/ExcalidrawData.ts:540-543): every element with a
	// non-empty boundElements gets customData.legacyTextWrap (lines
	// 702-718, through addAppendUpdateCustomData in
	// src/utils/elementCustomDataUtils.ts:69).
	if !strings.HasPrefix(scene.Source, "https://github.com/zsviczian/obsidian-excalidraw-plugin/releases/tag/") {
		for _, el := range els {
			if list, _ := el["boundElements"].([]any); len(list) > 0 {
				cd, _ := el["customData"].(map[string]any)
				if cd == nil {
					cd = map[string]any{}
				}
				if cd["legacyTextWrap"] != true {
					cd["legacyTextWrap"] = true
					el["customData"] = cd
				}
			}
		}
	}

	// A text element whose id is longer than 8 characters, and any other
	// element with a link whose id is, gets a new 8 character id
	// (src/shared/ExcalidrawData.ts:1306 and 1337), which its container's
	// boundElements follow (src/utils/excalidrawSceneUtils.ts:8-43).
	n := 0
	for _, el := range els {
		id := el["id"].(string)
		link, _ := el["link"].(string)
		if len(id) <= 8 || (el["type"] != "text" && link == "") {
			continue
		}
		n++
		to := fmt.Sprintf("plg%05d", n)
		el["id"] = to
		for _, other := range els {
			if list, _ := other["boundElements"].([]any); len(list) > 0 {
				for _, ref := range list {
					if r, _ := ref.(map[string]any); r["id"] == id {
						r["id"] = to
					}
				}
			}
			if other["containerId"] == id {
				other["containerId"] = to
			}
		}
		if text, ok := texts[id]; ok {
			delete(texts, id)
			texts[to] = text
		}
	}

	// Each text's originalText becomes its block's text, and the text is
	// measured again: wrapped anew in its container (or at its width when
	// it does not grow with its content), with a new width and height and,
	// in a container or when not anchored at its top left, a new x and y
	// (updateSceneTextElements, src/shared/ExcalidrawData.ts:1222-1251,
	// refreshTextDimensions in package element/src/newElement.ts:583-642,
	// again through restoreElements with refreshDimensions in
	// src/view/ExcalidrawView.ts:8405-8408). None of it bumps the version.
	for _, el := range els {
		if el["type"] != "text" {
			continue
		}
		if text, ok := texts[el["id"].(string)]; ok {
			el["originalText"] = text
		}
		el["width"] = el["width"].(float64)*1.13 + 0.37
		el["height"] = el["height"].(float64) * 1.02
		if c, ok := byID[fmt.Sprint(el["containerId"])]; ok {
			el["text"] = strings.ReplaceAll(el["originalText"].(string), " ", "\n")
			el["x"] = c["x"].(float64) + (c["width"].(float64)-el["width"].(float64))/2
			el["y"] = c["y"].(float64) + (c["height"].(float64)-el["height"].(float64))/2
		} else if el["autoResize"] == false {
			el["text"] = strings.ReplaceAll(el["originalText"].(string), " ", "\n")
		}
	}

	// An element without a fractional index gets one, through
	// mutateElement, which bumps its version and update time (package
	// element/src/fractionalIndex.ts:223-234, called from
	// src/view/ExcalidrawView.ts:8414).
	for i, el := range els {
		if el["index"] == nil {
			el["index"] = fmt.Sprintf("a%04d", i)
			el["version"] = el["version"].(float64) + 1
			el["versionNonce"] = float64(7919 * (i + 1))
			el["updated"] = float64(time.Now().UnixMilli())
		}
	}

	// A PDF page gets the view of the page once it is loaded
	// (src/view/ExcalidrawView.ts, around line 393).
	for _, el := range els {
		if el["type"] == "image" && strings.HasPrefix(el["id"].(string), "page_") {
			cd, _ := el["customData"].(map[string]any)
			if cd == nil {
				cd = map[string]any{}
			}
			cd["pdfPageViewProps"] = map[string]any{"left": 0, "bottom": 0, "right": 612, "top": 792, "rotate": 0}
			el["customData"] = cd
		}
	}

	// The save writes only these top level keys, so the kobodraw block
	// goes (src/shared/ExcalidrawData.ts:1737-1748), the Text Elements
	// section from its map, in the scene's order (lines 1660-1683), and
	// nothing after the Drawing section (src/view/ExcalidrawView.ts:
	// 1458-1478). It compresses the scene by default; the hub reads both.
	out, err := json.MarshalIndent(map[string]any{
		"type": scene.Type, "version": scene.Version, "source": pluginSource,
		"elements": els, "appState": scene.AppState, "files": scene.Files,
	}, "", "\t")
	if err != nil {
		t.Fatal(err)
	}
	var w strings.Builder
	w.WriteString(md[:strings.Index(md, "# Excalidraw Data\n")])
	w.WriteString("# Excalidraw Data\n\n## Text Elements\n")
	for _, el := range els {
		if text, ok := texts[el["id"].(string)]; ok && el["type"] == "text" {
			w.WriteString(text + " ^" + el["id"].(string) + "\n\n")
		}
	}
	if i := strings.Index(data, "## Embedded Files\n"); i >= 0 {
		w.WriteString(data[i : i+strings.Index(data[i:], "%%\n")])
	}
	w.WriteString("%%\n## Drawing\n```json\n" + string(out) + "\n```\n%%")
	writeString(t, path, w.String())
	later := time.Now().Add(time.Minute)
	os.Chtimes(path, later, later)
}

// pluginPages is a book of two page notes holding what the tablet makes:
// a stroke, a free text, and a text in a rectangle, on page 1 and page
// 100 (whose label id has 9 characters).
func pluginPages() []*note.Note {
	var notes []*note.Note
	for _, n := range []int{1, 100} {
		pn := pageNoteOf(fmt.Sprint("n", n), n)
		f := excalidraw.Defaults(excalidraw.Freedraw)
		f.ID, f.X, f.Y, f.Points, f.Index = "f1", 5, 5, []excalidraw.Point{{0, 0}, {10, 4}, {20, 9}}, ptrTo("a0")
		f.Normalize()
		tx := excalidraw.Defaults(excalidraw.Text)
		tx.ID, tx.X, tx.Y, tx.Text, tx.Index = "t1", 10, 40, "a free text", ptrTo("a1")
		tx.Normalize()
		r := excalidraw.Defaults(excalidraw.Rectangle)
		r.ID, r.X, r.Y, r.Width, r.Height, r.Index = "r1", 10, 80, 60, 50, ptrTo("a2")
		r.BoundElements = json.RawMessage(`[{"type":"text","id":"bt1"}]`)
		bt := excalidraw.Defaults(excalidraw.Text)
		bt.ID, bt.X, bt.Y, bt.Width, bt.Height, bt.Index = "bt1", 20, 90, 40, 50, ptrTo("a3")
		bt.Text, bt.OriginalText, bt.ContainerID, bt.TextAlign, bt.VerticalAlign = "in a\nbox", "in a box", ptrTo("r1"), "center", "middle"
		pn.Elements = append(pn.Elements, f, tx, r, bt)
		notes = append(notes, pn)
	}
	return notes
}

func macEdits(t *testing.T, dir string) []string {
	t.Helper()
	m, err := filepath.Glob(filepath.Join(dir, "*Mac edits*"))
	if err != nil {
		t.Fatal(err)
	}
	return m
}

// touched reports whether the hub is to save the note key or write the file
// key after its quiet time, and forgets it.
func touched(h *Hub, key string) bool {
	any := false
	for _, d := range []*debouncer{h.saver, h.exports} {
		d.mu.Lock()
		if p, ok := d.pending[key]; ok {
			p.timer.Stop()
			delete(d.pending, key)
			any = true
		}
		d.mu.Unlock()
	}
	return any
}

// TestBookCanvasSurvivesPluginSave opens and saves the canvas the way the
// plugin does, twice, with a change on the tablet after each: the hub
// takes no edit from it, does not answer it with a write, and writes over
// it at the next change without keeping a copy. The same for an EPUB
// whose pages show their pictures.
func TestBookCanvasSurvivesPluginSave(t *testing.T) {
	t.Run("pdf", func(t *testing.T) { survivesPluginSave(t, false) })
	t.Run("epub", func(t *testing.T) { survivesPluginSave(t, true) })
}

func survivesPluginSave(t *testing.T, epub bool) {
	notes := pluginPages()
	h := bookHub(t, true)
	pics := map[string]string{}
	if epub {
		for i, n := range notes {
			n.Kobodraw.Book.File = "/mnt/onboard/Books/Classical Mechanics.epub"
			n.Kobodraw.Page.Layout = "1339990873 68 1264x1680"
			pics[n.ID()] = pagePicture(t, n, h.files, testImage(t, "png", 3+i, 2))
		}
	}
	putNotes(h, notes...)
	id := bookFile(notes[0])
	path := writeCanvas(t, h, id)
	dir := filepath.Dir(path)
	if epub {
		got, _ := sceneOf(t, path)
		if got["page_1"].FileID != pics["n1"] || got["page_100"].FileID != pics["n100"] {
			t.Fatalf("pages %+v %+v", got["page_1"], got["page_100"])
		}
	}
	for i := range 2 {
		pluginSave(t, path)
		touched(h, id)
		if !readCanvas(h, id) {
			t.Fatalf("save %d: not read", i+1)
		}
		for _, n := range notes {
			if got := heldNote(t, h, n.ID()); !got.SameDrawing(n) || !got.Kobodraw.Equal(n.Kobodraw) {
				t.Fatalf("save %d: a plugin save changed %s: %v %+v", i+1, n.ID(), elementIDs(got.Elements), got.Kobodraw.Page)
			}
		}
		if touched(h, id) {
			t.Errorf("save %d: a plugin save is answered with a write", i+1)
		}
		notes[0].Elements[0].X += 3 // a change on the tablet, so the canvas is written
		putNotes(h, notes[0])
		writeCanvas(t, h, id)
		if m := macEdits(t, dir); len(m) != 0 {
			t.Fatalf("save %d: a plugin save was kept as Mac edits: %v", i+1, m)
		}
		if strings.Contains(readString(t, path), pluginSource) {
			t.Fatalf("save %d: the plugin's file was not written over", i+1)
		}
	}
	// The hub finds the file as the canvas's after the plugin dropped the
	// kobodraw block: it writes the same file, under the same name.
	if m, _ := filepath.Glob(filepath.Join(dir, "*.md")); len(m) != 1 || m[0] != path {
		t.Errorf("files %v", m)
	}
	// A text the plugin measured anew and the owner then deleted is
	// deleted: the hub counts the file as holding the note's copy.
	pluginSave(t, path)
	readCanvas(h, id)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		for _, el := range els {
			if el["text"] == "a free text" {
				return without(els, el["id"].(string))
			}
		}
		t.Fatal("no text")
		return nil
	})
	readCanvas(h, id)
	if _, ok := heldNote(t, h, "n1").Element("t1"); ok {
		t.Error("the deletion of a measured text did not come in")
	}
}

// TestBookCanvasEditsAfterPluginSave makes a real edit in a canvas the
// plugin saved: each reaches the note it belongs to, or, made in what the
// hub makes, goes nowhere and is put back.
func TestBookCanvasEditsAfterPluginSave(t *testing.T) {
	// sceneEdit changes the Drawing section of the file the plugin wrote.
	type sceneEdit func(els []map[string]any) []map[string]any
	find := func(els []map[string]any, pred func(map[string]any) bool) map[string]any {
		for _, el := range els {
			if pred(el) {
				return el
			}
		}
		t.Fatal("no such element")
		return nil
	}
	stroke := func(el map[string]any) bool { return el["type"] == "freedraw" }
	label := func(el map[string]any) bool { return el["type"] == "text" && el["text"] == "p. 100" }
	free := func(el map[string]any) bool { return el["type"] == "text" && el["text"] == "a free text" }
	boxed := func(el map[string]any) bool { return el["type"] == "text" && el["containerId"] != nil }
	box := func(el map[string]any) bool { return el["type"] == "rectangle" && el["locked"] != true }
	// Each edit, and what page 1's note holds then (nil: as it was).
	type want func(n *note.Note) bool
	el := func(n *note.Note, id string) excalidraw.Element {
		e, _ := n.Element(id)
		if e == nil {
			return excalidraw.Element{}
		}
		return *e
	}
	edits := map[string]struct {
		edit sceneEdit
		want want
	}{
		"moved stroke": {func(els []map[string]any) []map[string]any {
			find(els, stroke)["x"] = find(els, stroke)["x"].(float64) + 12
			return els
		}, func(n *note.Note) bool { return el(n, "f1").X == 17 }},
		"new stroke": {func(els []map[string]any) []map[string]any {
			el := map[string]any{}
			for k, v := range find(els, stroke) {
				el[k] = v
			}
			el["id"], el["y"] = "macnew01", el["y"].(float64)+30
			return append(els, el)
		}, func(n *note.Note) bool { return el(n, "macnew01").Y == 35 }},
		"deleted stroke": {func(els []map[string]any) []map[string]any {
			s := find(els, stroke)
			for i, el := range els {
				if el["id"] == s["id"] {
					return append(els[:i], els[i+1:]...)
				}
			}
			return els
		}, func(n *note.Note) bool { return el(n, "f1").ID == "" }},
		"restyled stroke": {func(els []map[string]any) []map[string]any {
			find(els, stroke)["strokeColor"] = "#e03131"
			return els
		}, func(n *note.Note) bool { return el(n, "f1").StrokeColor == "#e03131" }},
		"changed label": {func(els []map[string]any) []map[string]any {
			l := find(els, label)
			l["text"], l["originalText"] = "p. 100!", "p. 100!"
			return els
		}, nil},
		"moved label": {func(els []map[string]any) []map[string]any {
			find(els, label)["y"] = find(els, label)["y"].(float64) - 40
			return els
		}, nil},
		"typed text": {func(els []map[string]any) []map[string]any {
			tx := find(els, free)
			tx["text"], tx["originalText"] = "a free text, longer", "a free text, longer"
			return els
		}, func(n *note.Note) bool { return el(n, "t1").OriginalText == "a free text, longer" }},
		"typed text in a box": {func(els []map[string]any) []map[string]any {
			find(els, boxed)["originalText"] = "in a bigger box"
			return els
		}, func(n *note.Note) bool { return el(n, "bt1").OriginalText == "in a bigger box" }},
		"moved box": {func(els []map[string]any) []map[string]any {
			find(els, box)["x"] = find(els, box)["x"].(float64) + 50
			find(els, boxed)["x"] = find(els, boxed)["x"].(float64) + 50
			return els
		}, func(n *note.Note) bool { return el(n, "r1").X == 60 && *el(n, "bt1").ContainerID == "r1" }},
		"narrowed text": {func(els []map[string]any) []map[string]any {
			tx := find(els, free)
			tx["autoResize"], tx["width"] = false, 30.0
			return els
		}, func(n *note.Note) bool { return el(n, "t1").Width == 30 && !el(n, "t1").AutoResize }},
	}
	for name, c := range edits {
		t.Run(name, func(t *testing.T) {
			notes := pluginPages()
			h := bookHub(t, true, notes...)
			id := bookFile(notes[0])
			path := writeCanvas(t, h, id)
			pluginSave(t, path)
			editCanvas(t, path, func(els []map[string]any) []map[string]any {
				els = c.edit(els)
				for _, el := range els {
					el["updated"] = float64(time.Now().UnixMilli() + 1000) // the plugin's save time
				}
				return els
			})
			readCanvas(h, id)
			n := heldNote(t, h, notes[0].ID())
			if c.want == nil && !n.SameDrawing(notes[0]) || c.want != nil && !c.want(n) {
				t.Errorf("page 1's note %+v", n.Elements)
			}
			if other := heldNote(t, h, notes[1].ID()); !other.SameDrawing(notes[1]) {
				t.Errorf("page 100's note changed: %+v", other.Elements)
			}
			if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
				t.Errorf("copies kept: %v", m)
			}
			writeCanvas(t, h, id)
			if got, _ := sceneOf(t, path); c.want == nil && got[findLabel(got, "p. 100")].Y != got["page_100"].Y-26 {
				t.Errorf("the label was not put back: %+v", got)
			}
		})
	}
}

// findLabel returns the id of the text els shows text in.
func findLabel(els map[string]excalidraw.Element, text string) string {
	for id, el := range els {
		if el.Text == text {
			return id
		}
	}
	return ""
}

// TestNoteFileAfterPluginSave opens and saves a note's own export file
// the way the plugin does: the hub finds no edit in it, though the plugin
// measured each text anew and gave a shape holding a text legacyTextWrap
// (see filePrint).
func TestNoteFileAfterPluginSave(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	n := note.New(testNote, "Texts", 1)
	n.Elements = pluginPages()[0].Elements
	path := export(t, ex, n)
	pluginSave(t, path)
	st, _ := statFile(path)
	f, err := ex.readBack(fileChange{id: n.ID(), path: path, st: st})
	if err != nil || f == nil {
		t.Fatalf("read back: %v", err)
	}
	rec := ex.known(n.ID(), path)
	els, marked, _ := f.elements(n, rec.els())
	updates, deletes, _ := fileEdits(els, marked, rec, n)
	if len(updates)+len(deletes) != 0 {
		t.Errorf("taken as Mac edits: %v, deleted %v", elementIDs(updates), deletes)
	}
}

// TestPlainBookCanvasWithoutItsBlock saves a .excalidraw canvas without
// the kobodraw block, as excalidraw.com and the plugin (which opens such a
// file too) do: the hub still finds it as the canvas, reads it, and
// writes it again under its name.
func TestPlainBookCanvasWithoutItsBlock(t *testing.T) {
	for _, edit := range []bool{false, true} {
		notes := pluginPages()
		h := bookHub(t, false, notes...)
		id := bookFile(notes[0])
		path := writeCanvas(t, h, id)
		saved := regexp.MustCompile(`,"kobodraw":\{.*\}\}$`).ReplaceAllString(readString(t, path), "}")
		if edit {
			saved = strings.Replace(saved, `"n1_f1"`, `"mac1"`, 1)
		}
		if strings.Contains(saved, `"kobodraw":{`) {
			t.Fatal("the block is still there")
		}
		saveOnMac(t, path, saved)
		readCanvas(h, id)
		n := heldNote(t, h, "n1")
		if _, ok := n.Element("mac1"); ok != edit {
			t.Errorf("edit %v: %v", edit, elementIDs(n.Elements))
		}
		n.Elements[0].X += 3
		putNotes(h, n)
		if p := writeCanvas(t, h, id); p != path {
			t.Fatalf("edit %v: the canvas went to %s", edit, p)
		}
		if m := macEdits(t, filepath.Dir(path)); len(m) != 0 {
			t.Errorf("edit %v: kept %v", edit, m)
		}
	}
}
