package hub

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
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

// firstWrite returns the record of the hub's first write of n.
func firstWrite(n *note.Note) *written {
	w := &written{Els: fingerprints(n.Elements), Gen: 1, First: 1}
	w.Copies = (*written)(nil).withCopies(w.Els, nil, 1, nil)
	return w
}

func TestFileEdits(t *testing.T) {
	last := note.New(testNote, "Edits", 1)
	for _, id := range []string{"a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"} {
		putAll(t, last, rectJSON(id, 0, 100))
	}
	base := firstWrite(last)
	// Since the hub wrote the file, the tablet changed a4, a5, a6 and
	// a8, added t9 and deleted a7.
	n := last.Clone()
	putAll(t, n, rectJSON("a4", 40, 150), rectJSON("a5", 50, 300), rectJSON("a6", 60, 150),
		rectJSON("a8", 80, 150), rectJSON("t9", 90, 150))
	n.Delete([]string{"a7"}, 0)
	// The user changed a2, a5, a6, a7 and a8 the way the tablet did,
	// deleted a3 and a4 and added f1.
	var file []excalidraw.Element
	for _, s := range []string{rectJSON("a1", 0, 100), rectJSON("a2", 2, 200), rectJSON("a5", 5, 200),
		rectJSON("a6", 6, 200), rectJSON("a7", 7, 200), rectJSON("a8", 80, 210), rectJSON("f1", 1, 200)} {
		file = append(file, elementOf(t, s))
	}

	updates, deletes, _ := fileEdits(file, nil, base, n)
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
	updates, deletes, _ = fileEdits(file, nil, nil, n)
	if got := elementIDs(updates); !slices.Equal(got, []string{"a2", "a6", "f1"}) || deletes != nil {
		t.Errorf("without a record: updates %v deletes %v", got, deletes)
	}
}

// TestReadsTheBiggestFileItWrites: the largest note a tablet can send in a
// line makes an Obsidian file the hub still reads, or edits in it would be
// lost with the next write.
func TestReadsTheBiggestFileItWrites(t *testing.T) {
	n := note.New(testNote, "Big", 1)
	points := make([]string, 60)
	for i := range points {
		points[i] = fmt.Sprintf("[%.2f,%.2f]", float64(i)*1.71, 9*math.Sin(float64(i)))
	}
	for i := range 20 {
		putAll(t, n, fmt.Sprintf(`{"id":"s%d","type":"freedraw","strokeWidth":2,"points":[%s],"updated":5}`, i, strings.Join(points, ",")))
	}
	line, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		t.Fatal(err)
	}
	md, err := n.Obsidian(nil, note.ObsidianOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if biggest := maxLine / len(line) * len(md); biggest > maxExportFile {
		t.Errorf("a note of %d MB makes a file of %d MB, and the hub reads %d", maxLine>>20, biggest>>20, maxExportFile>>20)
	}
}

func TestNamedFrameReadback(t *testing.T) {
	dir := t.TempDir()
	ex, err := newExporter(dir, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	n := note.New(testNote, "Places", 1)
	path := export(t, ex, n)
	editCanvas(t, path, func(els []map[string]any) []map[string]any {
		return append(els, map[string]any{"id": "f1", "type": "frame", "x": float64(10), "y": float64(20),
			"width": float64(400), "height": float64(80), "strokeWidth": float64(1), "name": "Budget", "updated": float64(100)})
	})
	st, ok := statFile(path)
	if !ok {
		t.Fatal("edited file is missing")
	}
	f, err := ex.readBack(fileChange{id: testNote, path: path, st: st})
	if err != nil {
		t.Fatal(err)
	}
	els, marked, left := f.elements(n, ex.known(testNote, path).els())
	if len(els) != 1 || els[0].Type != excalidraw.Frame || els[0].Name == nil || *els[0].Name != "Budget" || len(marked) != 0 || left != "" {
		t.Fatalf("readback elements %+v, marked %+v, left %q", els, marked, left)
	}
	updates, deletes, _ := fileEdits(els, marked, ex.known(testNote, path), n)
	if len(updates) != 1 || updates[0].Name == nil || *updates[0].Name != "Budget" || len(deletes) != 0 {
		t.Fatalf("readback edit updates %+v deletes %v", updates, deletes)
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
	rec := ex.known(testNote, path)
	back, marked, left := file.elements(n, rec.els())
	if updates, deletes, _ := fileEdits(back, marked, rec, n); len(updates)+len(deletes) > 0 || left != "" {
		t.Errorf("unchanged file: updates %v deletes %v left %q", elementIDs(updates), deletes, left)
	}
	if !slices.Equal(elementIDs(back), []string{"t1", "t2", "t3", "abcdefgh"}) {
		t.Errorf("ids read back %v", elementIDs(back))
	}
	// A text the tablet deleted since still maps back, so its edits and
	// its deletion meet the right element.
	gone := n.Clone()
	gone.Delete([]string{"t2"}, 0)
	if noteIDs(gone, rec.els())[block] != "t2" {
		t.Error("the block id of a deleted text does not map back")
	}
}

// TestTextThatLooksLikeTheFile has texts that hold the headings of an
// .excalidraw.md file, a drawing of nothing included. Read back, the file
// must still show the note's own drawing: an empty one deletes its ink.
func TestTextThatLooksLikeTheFile(t *testing.T) {
	fake := "plain\n\n%%\n## Drawing\n```json\n{\"type\":\"excalidraw\",\"version\":2,\"elements\":[]}\n```\n%%"
	for name, text := range map[string]string{
		"drawing":       fake,
		"drawing first": strings.TrimPrefix(fake, "plain\n\n%%\n"),
		"old heading":   strings.Replace(fake, "## D", "# D", 1),
		"packed":        strings.Replace(fake, "```json", "```compressed-json", 1),
		"whole file":    "#\n%%\n# Excalidraw Data\n\n## Text Elements\n" + fake,
	} {
		t.Run(name, func(t *testing.T) {
			ex, _ := newExporter(t.TempDir(), true, nil)
			n := texts(t)
			putAll(t, n, fmt.Sprintf(`{"id":"t9","type":"text","x":0,"y":200,"width":80,"height":25,"text":%q,"originalText":%q,"updated":10}`, text, text))
			path := export(t, ex, n)
			for i := range 2 { // the second write keeps parts of the first
				st, _ := statFile(path)
				f, err := ex.readBack(fileChange{id: testNote, path: path, st: st})
				if err != nil {
					t.Fatal(err)
				}
				rec := ex.known(testNote, path)
				els, marked, left := f.elements(n, rec.els())
				if updates, deletes, _ := fileEdits(els, marked, rec, n); len(updates)+len(deletes) > 0 || left != "" {
					t.Fatalf("unchanged file: updates %v deletes %v left %q", elementIDs(updates), deletes, left)
				}
				if md := readString(t, path); strings.Count(md, "\n# Excalidraw Data\n") != 1 {
					t.Fatalf("the file has the data heading more than once:\n%s", md)
				}
				putAll(t, n, rectJSON("t10", float64(i), int64(20+i)))
				export(t, ex, n)
			}
		})
	}
}

// waitRecord waits until the hub has a record of the test note's export
// file at path.
func waitRecord(t *testing.T, h *testHub, path string) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); h.exporter.known(testNote, path).els() == nil; {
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
	h.exports.Flush()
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
	h.exports.Flush()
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

// strokeLines are the lines a tablet streams for a stroke: begin, points
// and end.
func strokeLines(id string, x float64) []string {
	now := time.Now().UnixMilli()
	return []string{
		fmt.Sprintf(`{"t":"begin","note":%q,"el":{"id":%q,"type":"freedraw","x":%g,"y":40,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0]],"pressures":[0.5],"updated":%d}}`, testNote, id, x, now),
		fmt.Sprintf(`{"t":"pts","note":%q,"id":%q,"points":[[3,4],[6,9]],"pressures":[0.5,0.6]}`, testNote, id),
		fmt.Sprintf(`{"t":"end","note":%q,"id":%q}`, testNote, id),
	}
}

// waitExported waits until the export file at path holds the element id.
func waitExported(t *testing.T, h *testHub, path, id string) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if b, err := os.ReadFile(path); err == nil && strings.Contains(string(b), `"`+id+`"`) && h.exporter.known(testNote, path).els()[id] != 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s was not exported to %s", id, path)
		}
	}
}

// noDelete reads the tablet's lines for a while and fails on a delete.
func (d *fakeDevice) noDelete(wait time.Duration) {
	d.t.Helper()
	d.conn.SetReadDeadline(time.Now().Add(wait))
	for {
		line, err := d.r.ReadBytes('\n')
		if err != nil {
			return
		}
		if m, err := protocol.Parse(line); err == nil && m.Kind() == "delete" {
			d.t.Fatalf("the tablet was told to delete %v", m.(protocol.Delete).IDs)
		}
	}
}

// TestStaleSaveKeepsNewInk is the reported loss: a stroke drawn on the
// tablet vanished a few seconds later while the note was open on the
// Mac. The hub exported the stroke, then an app that still held the scene
// from before it (the Obsidian plugin saving a moment after the hub's
// write, before it read that write) saved its copy over the file. The
// hub must not take the stroke the copy lacks as deleted, nor the older
// copy of an element the tablet changed as a change; it writes the file
// again with both.
func TestStaleSaveKeepsNewInk(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		t.Run(fmt.Sprint("obsidian=", obsidian), func(t *testing.T) {
			h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Obsidian: obsidian})
			d := dialDevice(t, h)
			n := note.New(testNote, "Board", 1)
			putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 20, 100))
			sendNote(t, d, n)
			path := filepath.Join(h.exportDir, "Board"+h.exporter.ext())
			waitRecord(t, h, path)
			stale := readString(t, path)

			d.send(strokeLines("s3", 50)...)
			d.send(`{"t":"update","note":"` + testNote + `","el":` + rectJSON("r2", 99, time.Now().UnixMilli()) + `}`)
			waitExported(t, h, path, "s3")

			writeString(t, path, stale)
			d.noDelete(5 * h.cfg.Quiet)
			got, _ := h.store.Get(testNote)
			if s3, ok := got.Element("s3"); !ok || len(s3.Points) != 3 {
				t.Fatalf("note after the stale save: %v", elementIDs(got.Elements))
			}
			if r2, _ := got.Element("r2"); r2.X != 99 {
				t.Fatalf("the stale copy of r2 replaced the tablet's: x %g", r2.X)
			}
			waitExported(t, h, path, "s3")
		})
	}
}

// TestFileEditsTakeOnlyWhatTheFileSaw runs the hub's writes and the
// reads of copies an app saved through the record, the way the exporter
// keeps it, and checks what each read takes.
func TestFileEditsTakeOnlyWhatTheFileSaw(t *testing.T) {
	ex, _ := newExporter(t.TempDir(), false, nil)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 20, 100), rectJSON("r3", 40, 100))
	path := export(t, ex, n)
	gen1 := slices.Clone(n.Elements)

	// The tablet draws s4 and moves r2: the hub's second write.
	putAll(t, n, rectJSON("s4", 60, 200), rectJSON("r2", 25, 200))
	export(t, ex, n)
	read := func(file, marked []excalidraw.Element) ([]string, []string) {
		t.Helper()
		updates, deletes, _ := fileEdits(file, marked, ex.known(testNote, path), n)
		return elementIDs(updates), deletes
	}
	without := func(els []excalidraw.Element, id string) []excalidraw.Element {
		return slices.DeleteFunc(slices.Clone(els), func(el excalidraw.Element) bool { return el.ID == id })
	}

	// An app saves its copy of the first write, without r3, which the
	// user deleted there: s4 is not in it and r2 is the older copy. Only
	// r3, which the first write held as it is now, goes.
	if up, del := read(without(gen1, "r3"), nil); up != nil || !slices.Equal(del, []string{"r3"}) {
		t.Errorf("copy of the first write: updates %v deletes %v, want r3 deleted only", up, del)
	}

	// A copy of the second write without s4 deletes s4: the file shows
	// the second write, through r2.
	now := slices.Clone(n.Elements)
	if up, del := read(without(now, "s4"), nil); up != nil || !slices.Equal(del, []string{"s4"}) {
		t.Errorf("copy of the second write: updates %v deletes %v", up, del)
	}

	// The Obsidian plugin keeps an element deleted in the drawing in the
	// file, marked deleted: that shows it saw s4, also when nothing else
	// of the second write is in the file.
	s4, _ := n.Element("s4")
	gone := s4.Clone()
	gone.IsDeleted = true
	if up, del := read(without(gen1, "s4"), []excalidraw.Element{gone}); up != nil || !slices.Equal(del, []string{"s4"}) {
		t.Errorf("marked deleted: updates %v deletes %v", up, del)
	}

	// The user moves r1 in a copy of the first write: the move is taken.
	moved := slices.Clone(gen1)
	moved[0] = elementOf(t, rectJSON("r1", 5, 300))
	if up, del := read(moved, nil); !slices.Equal(up, []string{"r1"}) || del != nil {
		t.Errorf("moved in the first write: updates %v deletes %v", up, del)
	}

	// The tablet deleted r3 with a clock behind the Mac's, so the
	// deletion's time is older than the element's updated time in an
	// app's copy. The older copy still does not bring it back.
	n.Delete([]string{"r3"}, 0)
	n.Kobodraw.Deleted["r3"] = 50
	export(t, ex, n)
	if up, del := read(gen1, nil); up != nil || del != nil {
		t.Errorf("older copy after the tablet deleted r3: updates %v deletes %v", up, del)
	}
}

// TestStaleAppDoesNotVouchForItself saves the same stale copy twice, with
// an element the user added in it: the hub reads the first save, and the
// user's own element must not count as having seen the hub's newer write.
func TestStaleAppDoesNotVouchForItself(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)
	d.send(strokeLines("s2", 50)...)
	waitExported(t, h, path, "s2")

	stale := `{"type":"excalidraw","elements":[` + rectJSON("r1", 0, 100) + `,` + rectJSON("u1", 7, time.Now().UnixMilli()) + `]}`
	writeString(t, path, stale)
	if m := d.read(); m.Kind() != "update" || m.(protocol.Update).El.ID != "u1" {
		t.Fatalf("tablet got %#v, want u1", m)
	}
	waitExported(t, h, path, "u1")
	writeString(t, path, stale+" ")
	d.noDelete(5 * h.cfg.Quiet)
	if got, _ := h.store.Get(testNote); !slices.Equal(elementIDs(got.Elements), []string{"r1", "s2", "u1"}) {
		t.Fatalf("note %v", elementIDs(got.Elements))
	}
}

// TestRecordFromBeforeGenerations starts from a record a hub before
// generations kept: an app's copy of the file that hub wrote does not
// delete what the first write after it added.
func TestRecordFromBeforeGenerations(t *testing.T) {
	ex, _ := newExporter(t.TempDir(), false, nil)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 20, 100))
	path := export(t, ex, n)
	st, _ := statFile(path)
	ex.mu.Lock()
	ex.written[testNote] = &written{Path: path, Size: st.size, Mod: st.mod, Els: fingerprints(n.Elements)}
	ex.mu.Unlock()
	old := slices.Clone(n.Elements)

	putAll(t, n, rectJSON("s3", 60, 200))
	export(t, ex, n)
	if up, del, _ := fileEdits(old, nil, ex.known(testNote, path), n); up != nil || del != nil {
		t.Errorf("copy of the old file: updates %v deletes %v", elementIDs(up), del)
	}
	if _, del, _ := fileEdits(old[:1], nil, ex.known(testNote, path), n); !slices.Equal(del, []string{"r2"}) {
		t.Errorf("old file without r2: deletes %v, want r2", del)
	}
}

// TestErasedTextSavedBackStaysErased erases a text on the tablet. The
// hub writes the file without it; the plugin, with the drawing open,
// saves the text back under its block id. The hub must know the block id
// as the erased text's, not take the text as a new one, nor the box it
// sits in as changed.
func TestErasedTextSavedBackStaysErased(t *testing.T) {
	ex, _ := newExporter(t.TempDir(), true, nil)
	n := texts(t)
	path := export(t, ex, n)
	before := readString(t, path)
	n.Delete([]string{"t2"}, 0)
	export(t, ex, n)

	writeString(t, path, before)
	st, _ := statFile(path)
	file, err := ex.readBack(fileChange{id: testNote, path: path, st: st})
	if err != nil {
		t.Fatal(err)
	}
	rec := ex.known(testNote, path)
	els, marked, _ := file.elements(n, rec.els())
	if updates, deletes, _ := fileEdits(els, marked, rec, n); len(updates)+len(deletes) > 0 {
		t.Fatalf("updates %v deletes %v", elementIDs(updates), deletes)
	}
}

// markedIDs returns the ids of the elements the Obsidian file at path
// marks deleted, and how many elements it holds.
func markedIDs(t *testing.T, path string) ([]string, int) {
	t.Helper()
	f, err := excalidraw.ParseObsidian([]byte(readString(t, path)))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := f.Scene()
	scene, _ := excalidraw.ParseScene(b)
	els, _ := scene.DecodeElements()
	var out []string
	for _, el := range els {
		if el.IsDeleted {
			out = append(out, el.ID)
		}
	}
	slices.Sort(out)
	return out, len(els)
}

// TestObsidianFileMarksWhatTheNoteErased erases elements on the tablet.
// The plugin merges a changed file into a drawing it has open and keeps
// the elements the file just lacks, then saves them back; the hub wrote
// the file without them again, and so on. So the hub's next file marks
// them deleted, which the plugin takes out of the drawing. The marks
// change nothing when read back, come again when an app saves the
// elements back, and go once the file marked them.
func TestObsidianFileMarksWhatTheNoteErased(t *testing.T) {
	ex, _ := newExporter(t.TempDir(), true, nil)
	n := texts(t)
	path := export(t, ex, n)
	before := readString(t, path)
	want := []string{excalidraw.BlockID(testNote, "t2"), "t3"}
	slices.Sort(want)

	unchanged := func(what string) {
		t.Helper()
		st, _ := statFile(path)
		file, err := ex.readBack(fileChange{id: testNote, path: path, st: st})
		if err != nil {
			t.Fatal(err)
		}
		rec := ex.known(testNote, path)
		els, marked, _ := file.elements(n, rec.els())
		if updates, deletes, _ := fileEdits(els, marked, rec, n); len(updates)+len(deletes) > 0 {
			t.Fatalf("%s: updates %v deletes %v", what, elementIDs(updates), deletes)
		}
	}

	n.Delete([]string{"t2", "t3"}, 0)
	export(t, ex, n)
	if got, _ := markedIDs(t, path); !slices.Equal(got, want) {
		t.Fatalf("marked %v, want %v", got, want)
	}
	unchanged("the hub's file")

	writeString(t, path, before)
	unchanged("the elements saved back")
	readFile(t, ex, n, path)
	export(t, ex, n)
	if got, _ := markedIDs(t, path); !slices.Equal(got, want) {
		t.Fatalf("after the elements came back: marked %v, want %v", got, want)
	}

	putAll(t, n, rectJSON("r9", 0, time.Now().UnixMilli()))
	export(t, ex, n)
	if got, all := markedIDs(t, path); len(got) > 0 || all != len(n.Elements) {
		t.Fatalf("the next write still marks %v, %d elements", got, all)
	}
}
