package hub

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// elementOf decodes an element the way the hub reads one, completed with
// the defaults of its type.
func elementOf(t *testing.T, js string) excalidraw.Element {
	t.Helper()
	var el excalidraw.Element
	if err := json.Unmarshal([]byte(js), &el); err != nil {
		t.Fatal(err)
	}
	return el
}

func rectJSON(id string, x float64, updated int64) string {
	return fmt.Sprintf(`{"id":%q,"type":"rectangle","x":%g,"y":0,"width":10,"height":10,"strokeWidth":2,"updated":%d}`, id, x, updated)
}

func putAll(t *testing.T, n *note.Note, js ...string) {
	t.Helper()
	for _, s := range js {
		if err := n.Put(elementOf(t, s)); err != nil {
			t.Fatal(err)
		}
	}
}

func elementIDs(els []excalidraw.Element) []string {
	var out []string
	for _, el := range els {
		out = append(out, el.ID)
	}
	return out
}

func TestFileEdits(t *testing.T) {
	last := note.New(testNote, "Edits", 1)
	for _, id := range []string{"a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"} {
		putAll(t, last, rectJSON(id, 0, 100))
	}
	base := fingerprints(last.Elements)
	// Since the hub wrote the file, the tablet changed a4, a5, a6 and
	// a8, added t9 and deleted a7.
	n := last.Clone()
	putAll(t, n, rectJSON("a4", 40, 150), rectJSON("a5", 50, 300), rectJSON("a6", 60, 150),
		rectJSON("a8", 80, 150), rectJSON("t9", 90, 150))
	n.Delete([]string{"a7"})
	// The user changed a2, a5, a6, a7 and a8 the way the tablet did,
	// deleted a3 and a4 and added f1.
	var file []excalidraw.Element
	for _, s := range []string{rectJSON("a1", 0, 100), rectJSON("a2", 2, 200), rectJSON("a5", 5, 200),
		rectJSON("a6", 6, 200), rectJSON("a7", 7, 200), rectJSON("a8", 80, 210), rectJSON("f1", 1, 200)} {
		file = append(file, elementOf(t, s))
	}

	updates, deletes := fileEdits(file, base, n)
	// a5 changed on both sides and the tablet's is newer; a7 was deleted
	// after the user changed it; t9 is not in the file but the tablet
	// added it after the write; a4 changed on the tablet after the write.
	if got := elementIDs(updates); !slices.Equal(got, []string{"a2", "a6", "f1"}) {
		t.Errorf("updates %v, want a2 a6 f1", got)
	}
	if !slices.Equal(deletes, []string{"a3"}) {
		t.Errorf("deletes %v, want a3", deletes)
	}

	// A file the hub has no record of gives its newer elements and no
	// deletions.
	updates, deletes = fileEdits(file, nil, n)
	if got := elementIDs(updates); !slices.Equal(got, []string{"a2", "a6", "f1"}) || deletes != nil {
		t.Errorf("without a record: updates %v deletes %v", got, deletes)
	}
}

// texts is a note as a tablet makes it, with short ids: a rectangle with
// a text inside, an arrow bound to the text and a text whose id already
// has 8 characters.
func texts(t *testing.T) *note.Note {
	n := note.New(testNote, "Texts", 1)
	putAll(t, n,
		`{"id":"t1","type":"rectangle","x":0,"y":0,"width":100,"height":50,"strokeWidth":2,"boundElements":[{"type":"text","id":"t2"},{"type":"arrow","id":"t3"}],"updated":10}`,
		`{"id":"t2","type":"text","x":10,"y":10,"width":80,"height":25,"text":"hello","originalText":"hello","containerId":"t1","updated":10}`,
		`{"id":"t3","type":"arrow","x":200,"y":0,"width":50,"height":0,"strokeWidth":2,"points":[[0,0],[-50,0]],"endBinding":{"elementId":"t2","focus":0,"gap":1},"updated":10}`,
		`{"id":"abcdefgh","type":"text","x":0,"y":100,"width":80,"height":25,"text":"eight","originalText":"eight","updated":10}`)
	return n
}

func TestObsidianExportMapsTextIDsBack(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	n := texts(t)
	path := export(t, ex, n)

	// The file names the text t2 by its block id, also where the
	// rectangle and the arrow refer to it.
	block := excalidraw.BlockID(testNote, "t2")
	f, err := excalidraw.ParseObsidian([]byte(readString(t, path)))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := f.Scene()
	scene, _ := excalidraw.ParseScene(b)
	els, _ := scene.DecodeElements()
	if got := elementIDs(els); !slices.Equal(got, []string{"t1", block, "t3", "abcdefgh"}) {
		t.Fatalf("ids in the file %v", got)
	}
	if *els[1].ContainerID != "t1" || !strings.Contains(string(els[0].BoundElements), `"`+block+`"`) ||
		!strings.Contains(string(els[2].EndBinding), `"`+block+`"`) {
		t.Errorf("references to the text: %s %s", els[0].BoundElements, els[2].EndBinding)
	}

	// Read back, the file holds the note as it is: no edits.
	st, _ := statFile(path)
	file, err := ex.readBack(fileChange{id: testNote, path: path, st: st})
	if err != nil {
		t.Fatal(err)
	}
	base := ex.known(testNote, path)
	back, left := file.elements(n, base)
	if updates, deletes := fileEdits(back, base, n); len(updates)+len(deletes) > 0 || left != "" {
		t.Errorf("unchanged file: updates %v deletes %v left %q", elementIDs(updates), deletes, left)
	}
	if !slices.Equal(elementIDs(back), []string{"t1", "t2", "t3", "abcdefgh"}) {
		t.Errorf("ids read back %v", elementIDs(back))
	}
	// A text the tablet deleted since still maps back, so its edits and
	// its deletion meet the right element.
	gone := n.Clone()
	gone.Delete([]string{"t2"})
	if noteIDs(gone, base)[block] != "t2" {
		t.Error("the block id of a deleted text does not map back")
	}
}

// waitRecord waits until the hub has a record of the test note's export
// file at path.
func waitRecord(t *testing.T, h *testHub, path string) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); h.exporter.known(testNote, path) == nil; {
		if time.Now().After(deadline) {
			t.Fatalf("no record of %s", path)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// readUntil reads lines until one of the kind arrives and returns them
// all.
func (d *fakeDevice) readUntil(kind string) []protocol.Message {
	d.t.Helper()
	var out []protocol.Message
	for range 20 {
		m := d.read()
		out = append(out, m)
		if m.Kind() == kind {
			return out
		}
	}
	d.t.Fatalf("no %s line", kind)
	return nil
}

func sendNote(t *testing.T, d *fakeDevice, n *note.Note) {
	t.Helper()
	b, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		t.Fatal(err)
	}
	d.send(string(b))
	d.read()
}

// TestHubTakesObsidianEdits edits a note's file the way Obsidian does: a
// stroke moved, a text deleted and a picture pasted into the vault's
// attachments folder. The tablet gets the picture and the edits, and the
// file is not written again until the tablet changes something.
func TestHubTakesObsidianEdits(t *testing.T) {
	vaultDir := t.TempDir()
	exportDir := filepath.Join(vaultDir, "Drawings")
	pic := testImage(t, "png", 8, 6)
	picID := fileIDOf(pic)
	pasted := "Pasted Image 20261214101500_123.png"
	for _, d := range []string{".obsidian", "attachments"} {
		os.MkdirAll(filepath.Join(vaultDir, d), 0o755)
	}
	os.WriteFile(filepath.Join(vaultDir, "attachments", pasted), pic, 0o644)
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: exportDir, Obsidian: true})
	d := dialDevice(t, h)
	sendNote(t, d, texts(t))
	path := filepath.Join(exportDir, "Texts.excalidraw.md")
	waitRecord(t, h, path)

	md := readString(t, path)
	start := strings.Index(md, "```json\n") + len("```json\n")
	end := start + strings.Index(md[start:], "\n```")
	var doc map[string]any
	if err := json.Unmarshal([]byte(md[start:end]), &doc); err != nil {
		t.Fatal(err)
	}
	var els []any
	for _, e := range doc["elements"].([]any) {
		el := e.(map[string]any)
		switch el["id"] {
		case excalidraw.BlockID(testNote, "t2"):
			continue
		case "t3":
			el["x"], el["updated"] = 300, time.Now().UnixMilli()
		}
		els = append(els, el)
	}
	els = append(els, map[string]any{"id": "pT9x2Kq7LmN4vB8wZ1cD3", "type": "image", "x": 0, "y": 200, "width": 80,
		"height": 60, "fileId": picID, "status": "pending", "scale": []int{1, 1}, "updated": time.Now().UnixMilli()})
	doc["elements"] = els
	scene, _ := json.Marshal(doc)
	edited := md[:start] + string(scene) + md[end:]
	edited = strings.Replace(edited, "## Drawing\n", "## Embedded Files\n"+picID+": [["+pasted+"]]\n\n## Drawing\n", 1)
	writeString(t, path, edited)

	lines := d.readUntil("delete")
	if f, ok := lines[0].(protocol.FileReady); !ok || f.File != picID || f.Type != "image/png" {
		t.Fatalf("first line %#v, want the picture", lines[0])
	}
	var got []string
	for _, m := range lines[1:] {
		switch m := m.(type) {
		case protocol.Update:
			got = append(got, fmt.Sprintf("%s %s %g", m.El.ID, m.El.Status, m.El.X))
		case protocol.Delete:
			got = append(got, "delete "+strings.Join(m.IDs, " "))
		}
	}
	want := []string{"t3  300", "pT9x2Kq7LmN4vB8wZ1cD3 saved 0", "delete t2"}
	if !slices.Equal(got, want) {
		t.Fatalf("tablet got %q, want %q", got, want)
	}
	if !h.files.has(testNote, picID) {
		t.Error("the hub does not hold the picture")
	}

	// No echo: the file holds what the note holds.
	time.Sleep(5 * h.cfg.Quiet)
	h.saver.Flush()
	if readString(t, path) != edited {
		t.Fatal("the hub wrote the file it took the edits from")
	}

	// A change on the tablet writes the file, keeping the user's link to
	// the pasted picture rather than copying it.
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t5", 5, time.Now().UnixMilli()) + `}`)
	for deadline := time.Now().Add(3 * time.Second); !strings.Contains(readString(t, path), `"t5"`); {
		if time.Now().After(deadline) {
			t.Fatal("the tablet's change was not exported")
		}
		time.Sleep(50 * time.Millisecond)
	}
	out := readString(t, path)
	if !strings.Contains(out, picID+": [["+pasted+"]]\n") || !strings.Contains(out, `"pT9x2Kq7LmN4vB8wZ1cD3"`) ||
		strings.Contains(out, excalidraw.BlockID(testNote, "t2")) {
		t.Errorf("rewritten file:\n%s", out)
	}
	if exists(filepath.Join(exportDir, picturesDir, picID+".png")) {
		t.Error("the hub copied a picture the vault already holds")
	}
}

// TestHubTakesEditsMadeWhileOff edits a .excalidraw file while the hub is
// off, the way excalidraw.com saves it: without the kobodraw block, with
// a GIF picture in the files map and an element deleted.
func TestHubTakesEditsMadeWhileOff(t *testing.T) {
	dataDir, exportDir := t.TempDir(), t.TempDir()
	cfg := Config{DataDir: dataDir, ExportDir: exportDir}
	h := startHubWith(t, cfg)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 0, 100))
	sendNote(t, dialDevice(t, h), n)
	path := filepath.Join(exportDir, "Board.excalidraw")
	waitRecord(t, h, path)
	h.Close()

	gif := testGIF(t, 6, 4)
	gifID := fileIDOf(gif)
	scene := `{"type":"excalidraw","version":2,"source":"https://excalidraw.com","elements":[` + rectJSON("r1", 9, 200) +
		`,{"id":"pT9x2Kq7LmN4vB8wZ1cD3","type":"image","x":0,"y":20,"width":60,"height":40,"fileId":"` + gifID +
		`","status":"saved","updated":200}],"appState":{"viewBackgroundColor":"#ffffff"},"files":{"` + gifID +
		`":{"mimeType":"image/gif","id":"` + gifID + `","dataURL":"data:image/gif;base64,` + base64.StdEncoding.EncodeToString(gif) + `","created":1}}}`
	writeString(t, path, scene)

	h = startHubWith(t, cfg)
	got, _ := h.store.Get(testNote)
	if ids := elementIDs(got.Elements); !slices.Equal(ids, []string{"r1", "pT9x2Kq7LmN4vB8wZ1cD3"}) || got.Elements[0].X != 9 {
		t.Fatalf("note after the start: %v", ids)
	}
	data, img, err := h.files.load(testNote, gifID)
	if err != nil || img.contentType != "image/png" || img.w != 6 || img.h != 4 || len(data) == 0 {
		t.Fatalf("picture %v %+v", err, img)
	}
	time.Sleep(5 * h.cfg.Quiet)
	h.saver.Flush()
	if readString(t, path) != scene {
		t.Fatal("the hub wrote the file it took the edits from")
	}

	// The file is still the note's, so a change on the tablet goes there.
	d := dialDevice(t, h)
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t5", 5, time.Now().UnixMilli()) + `}`)
	for deadline := time.Now().Add(3 * time.Second); !strings.Contains(readString(t, path), `"t5"`); {
		if time.Now().After(deadline) {
			t.Fatal("the tablet's change was not exported to the file")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// TestTabletChangeWaitsForAnUnreadEdit changes the file and then, before
// the hub read it, the note on the tablet: the file is not written over,
// and ends up with both changes.
func TestTabletChangeWaitsForAnUnreadEdit(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)

	writeString(t, path, `{"type":"excalidraw","elements":[`+rectJSON("r1", 0, 100)+`,`+rectJSON("u1", 7, 200)+`]}`)
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t2", 5, time.Now().UnixMilli()) + `}`)
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(50 * time.Millisecond) {
		s := readString(t, path)
		if strings.Contains(s, `"u1"`) && strings.Contains(s, `"t2"`) {
			break
		}
		if !strings.Contains(s, `"u1"`) || time.Now().After(deadline) {
			t.Fatalf("file:\n%s", s)
		}
	}
}
