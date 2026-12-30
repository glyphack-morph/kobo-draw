package hub

import (
	"encoding/json"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// What newer Excalidraws and other apps save and the hub has no fields for:
// a web page in the drawing, a line closed to a shape, a dashed pen.
const webPage = `{"id":"web1","type":"embeddable","x":5,"y":5,"width":300,"height":200,"strokeColor":"#1e1e1e","strokeWidth":2,` +
	`"link":"https://example.com/a","updated":200,"validated":true,"view":{"b":1,"a":[1,2]}}`

func closedLine(updated string, polygon string) string {
	return `{"id":"l1","type":"line","x":0,"y":0,"width":10,"height":10,"strokeColor":"#1e1e1e","strokeWidth":2,` +
		`"points":[[0,0],[10,0],[10,10],[0,0]],"updated":` + updated + polygon + `}`
}

// extraOf returns what the .excalidraw or note file b holds under field in
// the element id, "" without it.
func extraOf(t *testing.T, b, id, field string) string {
	t.Helper()
	scene, err := excalidraw.ParseScene([]byte(b))
	if err != nil {
		t.Fatal(err)
	}
	for _, raw := range scene.Elements {
		var el map[string]json.RawMessage
		if json.Unmarshal(raw, &el) == nil && string(el["id"]) == `"`+id+`"` {
			return string(el[field])
		}
	}
	return ""
}

// waitText waits until the file at path satisfies ok.
func waitText(t *testing.T, path, what string, ok func(string) bool) string {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(50 * time.Millisecond) {
		s := readString(t, path)
		if ok(s) {
			return s
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s; the file:\n%s", what, s)
		}
	}
}

// TestEditorSaveKeepsWhatTheHubDoesNotKnow: a note's file saved by an app
// with an element type and fields the hub does not know keeps both when
// the tablet changes the note after it, also with a tablet that never had
// the fields.
func TestEditorSaveKeepsWhatTheHubDoesNotKnow(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, closedLine("100", ""), rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)

	save := func(els ...string) {
		writeString(t, path, `{"type":"excalidraw","version":2,"source":"https://excalidraw.com","elements":[`+strings.Join(els, ",")+`],"appState":{},"files":{}}`)
		for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
			if _, unread := h.exporter.unreadFile(testNote); !unread {
				return
			}
			if time.Now().After(deadline) {
				t.Fatal("the hub did not read the file")
			}
		}
	}
	save(closedLine("100", `,"polygon":false`), rectJSON("r1", 0, 100), webPage)
	got, _ := h.store.Get(testNote)
	if ids := elementIDs(got.Elements); len(ids) != 3 || ids[2] != "web1" {
		t.Fatalf("elements after the save: %v", ids)
	}
	if el, _ := got.Element("l1"); el.Updated != 100 {
		t.Errorf("a field the app added on its own counts as a change: updated %d", el.Updated)
	}

	d.send(`{"t":"update","note":"` + testNote + `","el":` + closedLine("300", "") + `}`)
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t5", 5, 300) + `}`)
	s := waitText(t, path, "the tablet's change is not in the file", func(s string) bool { return strings.Contains(s, `"t5"`) })
	if extraOf(t, s, "l1", "polygon") != "false" || extraOf(t, s, "web1", "type") != `"embeddable"` ||
		extraOf(t, s, "web1", "validated") != "true" || extraOf(t, s, "web1", "link") != `"https://example.com/a"` {
		t.Fatalf("lost what the app saved:\n%s", s)
	}

	// Another value for such a field alone is a change, once.
	later := `,"polygon":true`
	at := time.Now().UnixMilli()
	stamp, _ := json.Marshal(at)
	save(closedLine(string(stamp), later), rectJSON("r1", 0, 100), rectJSON("t5", 5, 300), webPage)
	got, _ = h.store.Get(testNote)
	el, _ := got.Element("l1")
	if string(el.Extra["polygon"]) != "true" || el.Updated < at {
		t.Fatalf("the closed line was not taken: %v updated %d", el.Extra, el.Updated)
	}
	// The app gave it no other element: the page taken away is gone.
	save(closedLine(string(stamp), later), rectJSON("r1", 0, 100), rectJSON("t5", 5, 300))
	if got, _ = h.store.Get(testNote); len(got.Elements) != 3 {
		t.Fatalf("elements after the web page was deleted: %v", elementIDs(got.Elements))
	}
}

// TestTabletNoteWithAnUnknownElement: a tablet keeps the elements it cannot
// read, so its note may hold one; the hub takes the note with it.
func TestTabletNoteWithAnUnknownElement(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	d.send(`{"t":"note","note":{"type":"excalidraw","version":2,"source":"kobo-draw","elements":[` + webPage + `,` + rectJSON("r1", 0, 100) +
		`],"appState":{"name":"Board"},"files":{},"kobodraw":{"format":2,"id":"` + testNote + `","created":1,"updated":2}}}`)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)
	if s := readString(t, path); extraOf(t, s, "web1", "view") == "" || extraOf(t, s, "r1", "type") == "" {
		t.Fatalf("file:\n%s", s)
	}
}

// TestBookFileKeepsWhatTheHubDoesNotKnow is the same for a book's canvas:
// a web page drawn by a page goes to the note of that page, and a field
// the app added to an element stays with it.
func TestBookFileKeepsWhatTheHubDoesNotKnow(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		p2, p5 := pageInk("n2", 2, "r1"), pageInk("n5", 5, "r1")
		h := bookHub(t, obsidian, p2, p5)
		id := bookFile(p5)
		path := writeCanvas(t, h, id)
		got, _ := sceneOf(t, path)
		page5 := got["page_5"]
		editCanvas(t, path, func(els []map[string]any) []map[string]any {
			for _, el := range els {
				el["strokeOptions"] = map[string]any{"variability": "constant"}
			}
			web := drawnOnMac(t, els, "n5_r1", "web1", page5.X+20, page5.Y+30)
			web["type"], web["validated"], web["link"] = "embeddable", true, "https://example.com/a"
			return append(els, web)
		})
		if !readCanvas(h, id) {
			t.Fatal("the file was not read")
		}
		for _, n := range []string{"n2", "n5"} {
			el, ok := heldNote(t, h, n).Element("r1")
			if !ok || string(el.Extra["strokeOptions"]) != `{"variability":"constant"}` || el.Updated != 1000 {
				t.Errorf("obsidian %v: %s: %+v", obsidian, n, el)
			}
		}
		if el, ok := heldNote(t, h, "n5").Element("web1"); !ok || el.X != 20 || el.Y != 30 || string(el.Extra["validated"]) != "true" {
			t.Errorf("obsidian %v: the web page: %+v", obsidian, el)
		}
		if h.exporter.isBehind(id) {
			t.Errorf("obsidian %v: the file is to be written again", obsidian)
		}
		writeCanvas(t, h, id)
		after, _ := sceneOf(t, path)
		web := after["n5_web1"]
		if web.Type != "embeddable" || web.X-after["page_5"].X != 20 || string(after["n2_r1"].Extra["strokeOptions"]) == "" {
			t.Errorf("obsidian %v: written again: %+v, %v", obsidian, web, after["n2_r1"].Extra)
		}
	}
}

// TestRealEditorSaveLosesNothing gives the hub a tablet's note
// (testdata/editor-before) and then its file as excalidraw.com saved it on
// 2026-12-30 (testdata/editor-after): opened, a rectangle and a sticky
// note drawn, saved. The tablet then changes the note, and every field of
// every element the editor saved is still in the file.
func TestRealEditorSaveLosesNothing(t *testing.T) {
	fieldsByID := func(b string) map[string]map[string]any {
		var doc struct{ Elements []map[string]any }
		if err := json.Unmarshal([]byte(b), &doc); err != nil {
			t.Fatal(err)
		}
		out := map[string]map[string]any{}
		for _, el := range doc.Elements {
			out[el["id"].(string)] = el
		}
		return out
	}
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	n, err := note.Decode([]byte(readString(t, filepath.Join("testdata", "editor-before.excalidraw"))))
	if err != nil {
		t.Fatal(err)
	}
	d := dialDevice(t, h)
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, n.Name()+".excalidraw")
	waitFile(t, path)
	saved := readString(t, filepath.Join("testdata", "editor-after.excalidraw"))
	writeString(t, path, saved)
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if got, _ := h.store.Get(n.ID()); len(got.Elements) == 12 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the hub did not take what the editor drew")
		}
	}
	d.send(`{"t":"add","note":"` + n.ID() + `","el":` + rectJSON("t5", 5, time.Now().UnixMilli()) + `}`)
	after := fieldsByID(waitText(t, path, "the tablet's change is not in the file", func(s string) bool { return strings.Contains(s, `"t5"`) }))
	// Apps set these anew at every change.
	own := map[string]bool{"version": true, "versionNonce": true, "updated": true, "index": true}
	for id, el := range fieldsByID(saved) {
		for field, want := range el {
			if list, isList := want.([]any); isList && len(list) == 0 && field == "boundElements" {
				want = nil // the same to Excalidraw
			}
			got, ok := after[id][field]
			if !ok || !own[field] && !reflect.DeepEqual(got, want) {
				t.Errorf("%s %s: %s is %v, the editor saved %v", el["type"], id, field, got, want)
			}
		}
	}
}
