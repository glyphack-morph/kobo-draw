package hub

import (
	"bytes"
	"context"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"

	"kobodraw/internal/protocol"
)

func testImage(t *testing.T, format string, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	var buf bytes.Buffer
	var err error
	if format == "png" {
		err = png.Encode(&buf, img)
	} else {
		err = jpeg.Encode(&buf, img, nil)
	}
	if err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func (v *viewerConn) write(s string) {
	v.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if err := v.conn.Write(ctx, websocket.MessageText, []byte(s)); err != nil {
		v.t.Fatal(err)
	}
}

func TestBackgroundHTTP(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Pic note", 100))
	d.read()
	url := h.base + "/api/notes/" + testNote + "/background"
	dir := filepath.Join(h.cfg.DataDir, "backgrounds")

	if code, _, _ := h.get(t, url+".png"); code != 404 {
		t.Fatalf("GET before POST: %d", code)
	}
	pngBody := testImage(t, "png", 8, 6)
	if code := h.do(t, http.MethodPost, url, "image/png", pngBody); code != 204 {
		t.Fatalf("POST png: %d", code)
	}
	code, hdr, b := h.get(t, url+".png")
	if code != 200 || hdr.Get("Content-Type") != "image/png" || !bytes.Equal(b, pngBody) {
		t.Fatalf("GET png: %d %s %d bytes", code, hdr.Get("Content-Type"), len(b))
	}
	if code, _, b := h.get(t, h.base+"/api/notes/"+testNote); code != 200 || !strings.Contains(string(b), `"kobodraw"`) {
		t.Fatalf("note route next to background route: %d %.80s", code, b)
	}

	jpgBody := testImage(t, "jpeg", 5, 7)
	if code := h.do(t, http.MethodPost, url, "image/jpeg", jpgBody); code != 204 {
		t.Fatalf("POST jpeg: %d", code)
	}
	code, hdr, b = h.get(t, url+".png")
	if code != 200 || hdr.Get("Content-Type") != "image/jpeg" || !bytes.Equal(b, jpgBody) {
		t.Fatalf("GET jpeg: %d %s %d bytes", code, hdr.Get("Content-Type"), len(b))
	}
	if _, err := os.Stat(filepath.Join(dir, testNote+".png")); !os.IsNotExist(err) {
		t.Errorf("old png still on disk: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, testNote+".jpg")); err != nil {
		t.Errorf("jpg not on disk: %v", err)
	}

	if code := h.do(t, http.MethodPost, url, "image/png", []byte("not an image")); code != http.StatusUnsupportedMediaType {
		t.Errorf("POST text: %d", code)
	}
	if code, _, b := h.get(t, url+".png"); code != 200 || !bytes.Equal(b, jpgBody) {
		t.Errorf("rejected POST changed the image: %d", code)
	}

	_, lastRev, _ := h.bg.get(testNote)
	bg, err := openBackgrounds(dir)
	if err != nil {
		t.Fatal(err)
	}
	if img, rev, ok := bg.get(testNote); !ok || img.ext != "jpg" || img.w != 5 || img.h != 7 || rev <= 0 {
		t.Errorf("index after reopen: %+v rev %d ok %v", img, rev, ok)
	}
	time.Sleep(2 * time.Millisecond)
	if err := bg.put(testNote, jpgBody, func(bgImage, int) {}); err != nil {
		t.Fatal(err)
	}
	if _, rev, _ := bg.get(testNote); rev <= lastRev {
		t.Errorf("a new image after a restart got rev %d, not above the rev %d before it", rev, lastRev)
	}

	if code := h.do(t, http.MethodDelete, url, "", nil); code != 204 {
		t.Fatalf("DELETE: %d", code)
	}
	if code, _, _ := h.get(t, url+".png"); code != 404 {
		t.Errorf("GET after DELETE: %d", code)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Errorf("files left after DELETE: %v", entries)
	}
	if names := waitExport(t, h); len(names) != 1 || names[0] != "Pic note.excalidraw" {
		t.Errorf("export folder holds %v", names)
	}
}

// waitExport returns the export folder's file names once the note is exported.
func waitExport(t *testing.T, h *testHub) []string {
	t.Helper()
	waitFile(t, filepath.Join(h.exportDir, "Pic note.excalidraw"))
	entries, _ := os.ReadDir(h.exportDir)
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

func TestBackgroundBroadcastToViewer(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	v.expect("hover_on")
	url := h.base + "/api/notes/" + testNote + "/background"
	body := testImage(t, "png", 12, 9)
	if code := h.do(t, http.MethodPost, url, "image/png", body); code != 204 {
		t.Fatalf("POST: %d", code)
	}
	b := v.expect("background").(protocol.Background)
	want := protocol.Background{Note: testNote, URL: "/api/notes/" + testNote + "/background.png", W: 12, H: 9, Rev: b.Rev, File: fileIDOf(body)}
	if b != want || b.Rev < int(time.Now().Add(-time.Minute).UnixMilli()) {
		t.Fatalf("background %+v, want %+v with a rev from the clock", b, want)
	}
	if code := h.do(t, http.MethodDelete, url, "", nil); code != 204 {
		t.Fatalf("DELETE: %d", code)
	}
	cleared := v.expect("background").(protocol.Background)
	if want := (protocol.Background{Note: testNote, Rev: cleared.Rev, Cleared: true}); cleared != want || cleared.Rev <= b.Rev {
		t.Fatalf("clear %+v, want %+v with a rev above %d", cleared, want, b.Rev)
	}
}

func TestHoverOnReachesDevices(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	if w := d.welcome; !w.Hover {
		t.Fatal("hover off by default")
	}
	v := dialViewer(t, h)
	if m := v.expect("hover_on").(protocol.HoverOn); !m.On {
		t.Fatal("viewer got hover off at connect")
	}
	v.write(`{"t":"hover_on","on":false}`)
	if m, ok := d.read().(protocol.HoverOn); !ok || m.On {
		t.Fatalf("device got %#v", m)
	}
	if m := v.expect("hover_on").(protocol.HoverOn); m.On {
		t.Fatal("viewer did not see hover off")
	}
	d2 := dialDevice(t, h)
	if w := d2.welcome; w.Hover {
		t.Fatal("welcome after hover_on false says on")
	}
	if st := h.status(); st.Hover {
		t.Fatal("status says hover on")
	}
	v2 := dialViewer(t, h)
	if m := v2.expect("hover_on").(protocol.HoverOn); m.On {
		t.Fatal("new viewer got hover on")
	}
}

func TestScreenSizeReachesViewers(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	v := dialViewer(t, h)
	v.expect("hover_on")
	d.send(`{"t":"screen","w":1680,"h":1264}`)
	if m := v.expect("screen").(protocol.Screen); m != (protocol.Screen{W: 1680, H: 1264}) {
		t.Fatalf("viewer got %+v", m)
	}
	d.send(`{"t":"screen","w":0,"h":1264}`)
	v2 := dialViewer(t, h)
	if m := v2.expect("screen").(protocol.Screen); m != (protocol.Screen{W: 1680, H: 1264}) {
		t.Fatalf("new viewer got %+v", m)
	}
}

func TestMouseReachesViewersOfItsNote(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	v := dialViewer(t, h)
	v.expect("note")
	d.send(`{"t":"mouse","note":"` + testNote + `","kind":"scroll","x":10.5,"y":20,"dx":-3,"dy":40}`)
	want := protocol.Mouse{Note: testNote, Action: "scroll", X: 10.5, Y: 20, DX: -3, DY: 40}
	if m := v.expect("mouse").(protocol.Mouse); m != want {
		t.Fatalf("viewer got %+v", m)
	}
}

func TestScreenshot(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(`{"t":"screenshot","note":"` + testNote + `"}`)
	b, ok := d.read().(protocol.Background)
	if want := (protocol.Background{Note: testNote, Error: "The Mac screen picture needs the Hammerspoon overlay on the Mac."}); !ok || b != want {
		t.Fatalf("no viewer: got %#v", b)
	}
	v := dialViewer(t, h)
	v.expect("hover_on")
	d.send(`{"t":"screenshot","note":"` + testNote + `"}`)
	if s := v.expect("screenshot").(protocol.Screenshot); s.Note != testNote {
		t.Fatalf("screenshot for %q", s.Note)
	}
}

func TestDeviceClearsBackground(t *testing.T) {
	h := startHub(t)
	url := h.base + "/api/notes/" + testNote + "/background"
	if code := h.do(t, http.MethodPost, url, "image/png", testImage(t, "png", 4, 3)); code != 204 {
		t.Fatalf("POST: %d", code)
	}
	d := dialDevice(t, h)
	v := dialViewer(t, h)
	v.expect("hover_on")
	d.send(`{"t":"background","note":"` + testNote + `","cleared":true}`)
	if m := v.expect("background").(protocol.Background); m.Note != testNote || !m.Cleared {
		t.Fatalf("clear broadcast %+v", m)
	}
	if code := h.do(t, http.MethodGet, url+".png", "", nil); code != 404 {
		t.Fatalf("GET after clear: %d", code)
	}
}

func TestHoverRelayedToWatchingViewer(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Hover", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	v := dialViewer(t, h)
	v.expect("hover_on")
	d.send(`{"t":"hover","note":"`+testNote+`","x":120.5,"y":340}`, `{"t":"hover","note":"`+testNote+`","off":true}`)
	if m := v.expect("hover").(protocol.Hover); m != (protocol.Hover{Note: testNote, X: 120.5, Y: 340}) {
		t.Fatalf("hover %+v", m)
	}
	if m := v.expect("hover").(protocol.Hover); !m.Off {
		t.Fatalf("hover off %+v", m)
	}
	if n, _ := h.store.Get(testNote); n.Kobodraw.Updated != 100 {
		t.Errorf("hover changed updated to %d", n.Kobodraw.Updated)
	}
}

func TestBackgroundOnItsOwnConnection(t *testing.T) {
	h := startHub(t)
	url := h.base + "/api/notes/" + testNote + "/background"
	body := testImage(t, "png", 4, 3)
	if code := h.do(t, http.MethodPost, url, "image/png", body); code != 204 {
		t.Fatalf("POST: %d", code)
	}
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	b, ok := d.read().(protocol.Background)
	if want := (protocol.Background{Note: testNote, W: 4, H: 3, Rev: b.Rev, File: fileIDOf(body)}); !ok || b != want || b.Rev <= 0 {
		t.Fatalf("background %+v, want %+v", b, want)
	}
	line, _ := protocol.Encode(b)
	if strings.Contains(string(line), "url") {
		t.Errorf("tablet background carries a url: %s", line)
	}

	img, data := fetchBackground(t, h, d.token, testNote)
	if img.Rev != b.Rev || img.Type != "image/png" || img.Size != len(body) || img.W != 4 || img.H != 3 || !bytes.Equal(data, body) {
		t.Fatalf("image %+v, %d bytes", img, len(data))
	}

	if code := h.do(t, http.MethodPost, url, "image/png", body); code != 204 {
		t.Fatalf("second POST: %d", code)
	}
	second := d.read().(protocol.Background)
	if second.Rev <= b.Rev || second.URL != "" {
		t.Fatalf("pushed background %+v after rev %d", second, b.Rev)
	}
	if code := h.do(t, http.MethodDelete, url, "", nil); code != 204 {
		t.Fatalf("DELETE: %d", code)
	}
	if b := d.read().(protocol.Background); !b.Cleared || b.Rev <= second.Rev {
		t.Fatalf("pushed clear %+v after rev %d", b, second.Rev)
	}
	if img, _ := fetchBackground(t, h, d.token, testNote); img.Error != "no background" {
		t.Fatalf("after clear: %+v", img)
	}

	other := dialTLS(t, h)
	other.send(`{"t":"get_background","note":"` + testNote + `","rev":1,"token":"wrong"}`)
	if m, ok := other.read().(protocol.Denied); !ok || m.Reason != "unknown_token" {
		t.Fatalf("wrong token: %#v", m)
	}
}

// fetchBackground downloads a background on its own connection and returns
// the header and the bytes.
func fetchBackground(t *testing.T, h *testHub, token, id string) (protocol.Image, []byte) {
	t.Helper()
	c := dialTLS(t, h)
	c.send(`{"t":"get_background","note":"` + id + `","rev":1,"token":"` + token + `"}`)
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
	if !c.closed() {
		t.Error("connection stayed open after the image")
	}
	return img, data
}
