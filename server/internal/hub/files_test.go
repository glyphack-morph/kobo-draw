package hub

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// imageNoteLine is a snapshot of the test note holding one locked picture
// of the file id, a screen picture when screen is set.
func imageNoteLine(t *testing.T, updated int64, fileID string, screen bool) string {
	t.Helper()
	n := note.New(testNote, "Pictures", 1)
	n.Kobodraw.Updated = updated
	el := excalidraw.Defaults(excalidraw.Image)
	el.ID, el.X, el.Y, el.Width, el.Height, el.FileID, el.Locked, el.Updated = "i1", 10, 20, 400, 300, fileID, true, 5
	if screen {
		el.CustomData = json.RawMessage(`{"kobodraw":true,"kobodraw_role":"screen"}`)
	}
	n.Elements = append(n.Elements, el)
	n.Files = note.Files{fileID: {MimeType: "image/png", ID: fileID, Created: 1794390000123}}
	b, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// putFile sends one picture on a files connection and returns the answer.
func putFile(t *testing.T, c *fakeDevice, token, fileID, typ string, data []byte) protocol.FileStored {
	t.Helper()
	m := protocol.PutFile{Note: testNote, File: fileID, Type: typ, Size: len(data), Token: token}
	line, _ := protocol.EncodeLine(m)
	if _, err := c.conn.Write(append(line, data...)); err != nil {
		t.Fatal(err)
	}
	reply, ok := c.read().(protocol.FileStored)
	if !ok {
		t.Fatal("no file_stored answer")
	}
	return reply
}

// getFile asks for one picture on a files connection.
func getFile(t *testing.T, c *fakeDevice, token, fileID string) (protocol.Image, []byte) {
	t.Helper()
	line, _ := protocol.Encode(protocol.GetFile{Note: testNote, File: fileID, Token: token})
	c.send(string(line))
	img, ok := c.read().(protocol.Image)
	if !ok {
		t.Fatal("no image header")
	}
	if img.Error != "" {
		return img, nil
	}
	data := make([]byte, img.Size)
	if _, err := io.ReadFull(c.r, data); err != nil {
		t.Fatal(err)
	}
	return img, data
}

func TestFilesConnectionPutAndGet(t *testing.T) {
	h := startHub(t)
	token := pairTablet(t, h)
	body := testImage(t, "png", 6, 4)
	id := fileIDOf(body)

	c := dialTLS(t, h)
	if r := putFile(t, c, token, id, "image/png", body); r.Error != "" || r.File != id {
		t.Fatalf("put: %+v", r)
	}
	// Later requests on the same connection need no token.
	img, data := getFile(t, c, "", id)
	if img.File != id || img.Type != "image/png" || img.W != 6 || img.H != 4 || !bytes.Equal(data, body) {
		t.Fatalf("get: %+v, %d bytes", img, len(data))
	}
	if img, _ := getFile(t, c, "", "missing"); img.Error == "" {
		t.Fatalf("get of a missing file: %+v", img)
	}
	jpg := testImage(t, "jpeg", 3, 3)
	if r := putFile(t, c, "", "j1", "image/png", jpg); r.Error == "" {
		t.Fatal("a JPEG sent as PNG was stored")
	}
	if r := putFile(t, c, "", "../x", "image/png", body); r.Error == "" {
		t.Fatal("a bad file id was stored")
	}
	if code, hdr, b := h.get(t, h.base+filePath(testNote, id)); code != 200 || hdr.Get("Content-Type") != "image/png" || !bytes.Equal(b, body) {
		t.Fatalf("HTTP get: %d %s", code, hdr.Get("Content-Type"))
	}
	info, err := os.Stat(filepath.Join(h.cfg.DataDir, "files", testNote, id+".png"))
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("stored file: %v %v", info, err)
	}

	other := dialTLS(t, h)
	other.send(`{"t":"get_file","note":"` + testNote + `","file":"` + id + `","token":"wrong"}`)
	if m, ok := other.read().(protocol.Denied); !ok || m.Reason != "unknown_token" {
		t.Fatalf("wrong token: %#v", m)
	}
	big := dialTLS(t, h)
	big.send(fmt.Sprintf(`{"t":"put_file","note":"%s","file":"b1","type":"image/png","size":%d,"token":"%s"}`, testNote, maxFile+1, token))
	if r, ok := big.read().(protocol.FileStored); !ok || r.Error == "" {
		t.Fatalf("too large: %#v", r)
	}
	if !big.closed() {
		t.Error("connection stayed open after a size it cannot skip")
	}
}

func TestHubAsksForMissingPictures(t *testing.T) {
	h := startHub(t)
	body := testImage(t, "png", 8, 8)
	id := fileIDOf(body)
	d := dialDevice(t, h)
	d.send(imageNoteLine(t, 100, id, false), `{"t":"active","note":"`+testNote+`"}`)
	if _, ok := d.read().(protocol.Ack); !ok {
		t.Fatal("no ack")
	}
	if m, ok := d.read().(protocol.NeedFile); !ok || m != (protocol.NeedFile{Note: testNote, File: id}) {
		t.Fatalf("need_file: %#v", m)
	}
	d2 := dialDevice(t, h)
	if want := []protocol.FileRef{{Note: testNote, File: id}}; len(d2.welcome.Need) != 1 || d2.welcome.Need[0] != want[0] {
		t.Fatalf("welcome need %+v", d2.welcome.Need)
	}
	if !d2.welcome.Files {
		t.Fatal("welcome does not say the hub keeps pictures")
	}

	v := dialViewer(t, h)
	v.expect("note")
	c := dialTLS(t, h)
	putFile(t, c, d.token, id, "image/png", body)
	if m := v.expect("file").(protocol.FileReady); m.File != id || m.URL != filePath(testNote, id) {
		t.Fatalf("viewer file message %+v", m)
	}
	for {
		if m, ok := d.read().(protocol.FileReady); ok {
			if m.URL != "" || m.File != id {
				t.Fatalf("device file message %+v", m)
			}
			break
		}
	}
	if d3 := dialDevice(t, h); len(d3.welcome.Need) != 0 {
		t.Fatalf("welcome still needs %+v", d3.welcome.Need)
	}

	_, _, doc := h.get(t, h.base+"/api/notes/"+testNote+".excalidraw")
	var parsed struct {
		Files    map[string]note.FileData `json:"files"`
		Elements []map[string]any         `json:"elements"`
	}
	if err := json.Unmarshal(doc, &parsed); err != nil {
		t.Fatal(err)
	}
	f := parsed.Files[id]
	if f.ID != id || f.MimeType != "image/png" || !strings.HasPrefix(f.DataURL, "data:image/png;base64,") || f.Created != 1794390000123 {
		t.Fatalf("exported files %+v", parsed.Files)
	}
	el := parsed.Elements[0]
	if el["type"] != "image" || el["fileId"] != id || el["status"] != "saved" || el["locked"] != true || el["crop"] != nil {
		t.Fatalf("exported element %+v", el)
	}
	if _, _, svg := h.get(t, h.base+"/api/notes/"+testNote+".svg"); !bytes.Contains(svg, []byte(`<image `)) {
		t.Fatalf("svg has no image: %s", svg)
	}
	exported := waitFile(t, filepath.Join(h.exportDir, "Pictures.excalidraw"))
	if !bytes.Contains(exported, []byte(`"dataURL":"data:image/png;base64,`)) {
		t.Fatal("export file has no data URL")
	}
}

func TestObsidianExportWritesPictures(t *testing.T) {
	exportDir := t.TempDir()
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(),
		ExportDir: exportDir, Obsidian: true, Quiet: 100 * time.Millisecond})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	th := &testHub{Hub: h, exportDir: exportDir, base: "http://" + h.HTTPAddr().String()}
	body := testImage(t, "jpeg", 5, 5)
	id := fileIDOf(body)
	if _, err := h.storeFile(testNote, id, "image/jpeg", body); err != nil {
		t.Fatal(err)
	}
	d := dialDevice(t, th)
	d.send(imageNoteLine(t, 100, id, false))
	d.read()
	md := waitFile(t, filepath.Join(exportDir, "Pictures.excalidraw.md"))
	if !bytes.Contains(md, []byte("## Embedded Files\n"+id+": [["+id+".jpg]]\n\n%%\n## Drawing")) {
		t.Fatalf("no Embedded Files section:\n%s", md)
	}
	if b, err := os.ReadFile(filepath.Join(exportDir, picturesDir, id+".jpg")); err != nil || !bytes.Equal(b, body) {
		t.Fatalf("picture file: %v", err)
	}
	if bytes.Contains(md, []byte("dataURL")) {
		t.Fatal("the Obsidian scene holds a data URL")
	}
}

func TestTabletTakesScreenPicture(t *testing.T) {
	h := startHub(t)
	url := h.base + "/api/notes/" + testNote + "/background"
	body := testImage(t, "png", 4, 3)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	if code := h.do(t, http.MethodPost, url, "image/png", body); code != 204 {
		t.Fatalf("POST: %d", code)
	}
	var b protocol.Background
	for {
		if m, ok := d.read().(protocol.Background); ok {
			b = m
			break
		}
	}
	if b.File != fileIDOf(body) || !h.files.has(testNote, b.File) {
		t.Fatalf("background %+v, file stored %v", b, h.files.has(testNote, b.File))
	}
	// The tablet echoes the rev as a float, the way KOReader may write it.
	d.send(fmt.Sprintf(`{"t":"background","note":"%s","rev":%d.0,"taken":true}`, testNote, b.Rev),
		imageNoteLine(t, 200, b.File, true), `{"t":"active","note":"`+testNote+`"}`)
	if m := d.read(); m.Kind() != "ack" {
		t.Fatalf("got %s, want ack", m.Kind())
	}
	if _, _, ok := h.bg.get(testNote); ok {
		t.Fatal("the hub still holds the taken background")
	}
	d.send(`{"t":"screen","w":1,"h":1}`, snapshotLine("n", 50))
	if m := d.read(); m.Kind() != "note" {
		t.Fatalf("got %s after active, want only the merged note: no background again", m.Kind())
	}

	v := dialViewer(t, h)
	v.expect("note")
	if code := h.do(t, http.MethodDelete, url, "", nil); code != 204 {
		t.Fatalf("DELETE: %d", code)
	}
	if m, ok := d.read().(protocol.Delete); !ok || len(m.IDs) != 1 || m.IDs[0] != "i1" {
		t.Fatalf("device got %#v", m)
	}
	if m := v.expect("delete").(protocol.Delete); m.IDs[0] != "i1" {
		t.Fatalf("viewer got %+v", m)
	}
	if n, _ := h.store.Get(testNote); len(n.Elements) != 0 {
		t.Fatalf("screen picture still in the note: %+v", n.Elements)
	}
}

func TestPruneKeepsShownAndRecentPictures(t *testing.T) {
	dir := t.TempDir()
	f, err := openFiles(dir)
	if err != nil {
		t.Fatal(err)
	}
	a, b := testImage(t, "png", 2, 2), testImage(t, "png", 3, 3)
	for _, data := range [][]byte{a, b} {
		if _, _, err := f.put(testNote, fileIDOf(data), "", data); err != nil {
			t.Fatal(err)
		}
	}
	f.prune(testNote, map[string]bool{})
	if !f.has(testNote, fileIDOf(a)) || !f.has(testNote, fileIDOf(b)) {
		t.Fatal("recent pictures were pruned")
	}
	old := time.Now().Add(-2 * pruneAfter)
	for _, data := range [][]byte{a, b} {
		os.Chtimes(filepath.Join(dir, testNote, fileIDOf(data)+".png"), old, old)
	}
	f.prune(testNote, map[string]bool{fileIDOf(a): true})
	if !f.has(testNote, fileIDOf(a)) || f.has(testNote, fileIDOf(b)) {
		t.Fatal("prune kept the wrong pictures")
	}
}
