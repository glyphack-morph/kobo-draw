package hub

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"

	"kobodraw/internal/auth"
	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

const testNote = "20261109-143012-k7x2"

// testHub runs a hub on random local ports with temporary folders.
type testHub struct {
	*Hub
	exportDir string
	base      string
}

func startHub(t *testing.T) *testHub {
	t.Helper()
	exportDir := t.TempDir()
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(),
		ExportDir: exportDir, Quiet: 200 * time.Millisecond})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	return &testHub{Hub: h, exportDir: exportDir, base: "http://" + h.HTTPAddr().String()}
}

// request sends an HTTP request with the local token and returns the
// status, headers and body.
func (h *testHub) request(t *testing.T, method, url, contentType string, body []byte) (int, http.Header, []byte) {
	t.Helper()
	req, _ := http.NewRequest(method, url, bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+h.LocalToken())
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, resp.Header, b
}

func (h *testHub) get(t *testing.T, url string) (int, http.Header, []byte) {
	t.Helper()
	return h.request(t, http.MethodGet, url, "", nil)
}

func (h *testHub) do(t *testing.T, method, url, contentType string, body []byte) int {
	t.Helper()
	code, _, _ := h.request(t, method, url, contentType, body)
	return code
}

// fakeDevice is a tablet speaking the device side of the protocol over TLS.
type fakeDevice struct {
	t       *testing.T
	conn    *tls.Conn
	r       *bufio.Reader
	token   string
	welcome protocol.Welcome
}

// dialTLS connects to the tablet port and checks the hub's certificate
// against its fingerprint, without sending anything.
func dialTLS(t *testing.T, h *testHub) *fakeDevice {
	t.Helper()
	cfg := &tls.Config{InsecureSkipVerify: true, VerifyConnection: func(cs tls.ConnectionState) error {
		if fp := auth.Fingerprint(cs.PeerCertificates[0].Raw); fp != h.Fingerprint() {
			return fmt.Errorf("fingerprint %s, want %s", fp, h.Fingerprint())
		}
		return nil
	}}
	conn, err := tls.Dial("tcp", h.TCPAddr().String(), cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return &fakeDevice{t: t, conn: conn, r: bufio.NewReader(conn)}
}

// pairTablet adds a tablet to the hub's list and returns its token.
func pairTablet(t *testing.T, h *testHub) string {
	t.Helper()
	_, token, err := h.tablets.Add("Test tablet")
	if err != nil {
		t.Fatal(err)
	}
	return token
}

// dialDevice pairs a new tablet, connects, sends hello with its token and
// keeps the welcome.
func dialDevice(t *testing.T, h *testHub) *fakeDevice {
	t.Helper()
	token := pairTablet(t, h)
	d := dialTLS(t, h)
	d.token = token
	d.send(`{"t":"hello","proto":3,"device":"test","app":"test","token":"` + token + `"}`)
	w, ok := d.read().(protocol.Welcome)
	if !ok {
		t.Fatal("no welcome after hello")
	}
	d.welcome = w
	return d
}

func (d *fakeDevice) send(lines ...string) {
	d.t.Helper()
	for _, l := range lines {
		if _, err := io.WriteString(d.conn, l+"\n"); err != nil {
			d.t.Fatal(err)
		}
	}
}

// sync waits until the hub has applied every line sent before: the hub
// takes lines in order and answers a later hello with welcome. Lines read
// on the way are dropped.
func (d *fakeDevice) sync() {
	d.t.Helper()
	d.send(`{"t":"hello","proto":3,"device":"test","app":"test","token":"` + d.token + `"}`)
	for {
		if _, ok := d.read().(protocol.Welcome); ok {
			return
		}
	}
}

func (d *fakeDevice) read() protocol.Message {
	d.t.Helper()
	d.conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	line, err := d.r.ReadBytes('\n')
	if err != nil {
		d.t.Fatal(err)
	}
	m, err := protocol.Parse(line)
	if err != nil {
		d.t.Fatal(err)
	}
	return m
}

// closed reports whether the hub closed the connection, reading at most
// for a second and ignoring lines that arrive before.
func (d *fakeDevice) closed() bool {
	d.conn.SetReadDeadline(time.Now().Add(time.Second))
	for {
		if _, err := d.r.ReadBytes('\n'); err != nil {
			return errors.Is(err, io.EOF) || errors.Is(err, net.ErrClosed) || strings.Contains(err.Error(), "reset")
		}
	}
}

// viewerConn is a WebSocket viewer.
type viewerConn struct {
	t    *testing.T
	conn *websocket.Conn
}

// dialWS opens a WebSocket without sending anything.
func dialWS(t *testing.T, h *testHub) *viewerConn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, "ws://"+h.HTTPAddr().String()+"/ws", nil)
	if err != nil {
		t.Fatal(err)
	}
	conn.SetReadLimit(64 << 20)
	t.Cleanup(func() { conn.CloseNow() })
	return &viewerConn{t: t, conn: conn}
}

// dialViewer opens a WebSocket and logs in with the local token.
func dialViewer(t *testing.T, h *testHub) *viewerConn {
	t.Helper()
	v := dialWS(t, h)
	v.send(`{"t":"auth","token":"` + h.LocalToken() + `"}`)
	return v
}

func (v *viewerConn) read() protocol.Message {
	v.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, b, err := v.conn.Read(ctx)
	if err != nil {
		v.t.Fatal(err)
	}
	m, err := protocol.Parse(b)
	if err != nil {
		v.t.Fatal(err)
	}
	return m
}

// expect reads until a message of the given kind arrives and returns it.
func (v *viewerConn) expect(kind string) protocol.Message {
	v.t.Helper()
	for range 50 {
		if m := v.read(); m.Kind() == kind {
			return m
		}
	}
	v.t.Fatalf("no %s message", kind)
	return nil
}

func snapshotLine(name string, updated int64) string {
	n := note.New(testNote, name, 1)
	n.Kobodraw.Updated = updated
	b, _ := protocol.Encode(protocol.Snapshot{Note: n})
	return string(b)
}

func beginLine(id string) string {
	return fmt.Sprintf(`{"t":"begin","note":"%s","el":{"id":"%s","type":"freedraw","x":10,"y":20,"width":0,"height":0,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0]],"pressures":[0.5],"simulatePressure":false,"updated":1}}`, testNote, id)
}

func waitFile(t *testing.T, path string) []byte {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if b, err := os.ReadFile(path); err == nil {
			return b
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("%s did not appear", path)
	return nil
}

func TestDeviceToViewerAndExport(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	if m := v.read(); m.Kind() != "notes" {
		t.Fatalf("first viewer message %s", m.Kind())
	}
	if m := v.read().(protocol.Active); m.Note != "" {
		t.Fatalf("active %q, want none", m.Note)
	}

	d := dialDevice(t, h)
	if w := d.welcome; w.Proto != 3 || len(w.Known) != 0 {
		t.Fatalf("welcome: %#v", w)
	}
	d.send(snapshotLine("Live test", 100))
	if a := d.read().(protocol.Ack); a.Note != testNote || a.Updated != 100 {
		t.Fatalf("ack %#v", a)
	}
	d.send(`{"t":"active","note":"`+testNote+`"}`, `{"t":"mystery","x":1}`)
	if a := v.expect("active").(protocol.Active); a.Note != testNote {
		t.Fatalf("viewer active %q", a.Note)
	}
	v.expect("note")

	d.send(beginLine("s1"),
		`{"t":"pts","note":"`+testNote+`","id":"s1","points":[[5,5],[30,-10]],"pressures":[0.6,0.7]}`,
		`{"t":"end","note":"`+testNote+`","id":"s1"}`)
	b := v.expect("begin").(protocol.Begin)
	if b.El.ID != "s1" || string(b.El.CustomData) != `{"kobodraw":true}` || b.El.Version < 2 {
		t.Errorf("begin not completed by hub: %+v", b.El)
	}
	if p := v.read().(protocol.Pts); len(p.Points) != 2 {
		t.Errorf("pts %#v", p)
	}
	if e := v.read().(protocol.End); e.ID != "s1" {
		t.Errorf("end %#v", e)
	}

	data := waitFile(t, filepath.Join(h.exportDir, "Live test.excalidraw"))
	n, err := note.Decode(data)
	if err != nil {
		t.Fatal(err)
	}
	el, ok := n.Element("s1")
	if !ok || len(el.Points) != 3 || el.Width != 30 || el.Height != 15 {
		t.Fatalf("exported stroke: %+v", el)
	}
}

func TestTabletAddStoresNamedFrame(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	if !d.welcome.Frames {
		t.Fatal("welcome lacks frames, so the tablet would not make places")
	}
	d.send(snapshotLine("Places", 100))
	d.read()
	d.send(`{"t":"add","note":"` + testNote + `","el":{"id":"f1","type":"frame","x":10,"y":20,"width":400,"height":80,"strokeColor":"#868e96","strokeWidth":1,"updated":101,"name":"Budget"}}`)
	d.sync()
	n, ok := h.store.Get(testNote)
	if !ok {
		t.Fatal("note missing after frame add")
	}
	frame, ok := n.Element("f1")
	if !ok || frame.Type != excalidraw.Frame || frame.Name == nil || *frame.Name != "Budget" {
		t.Fatalf("stored frame: %+v, found %v", frame, ok)
	}
}

func TestDeviceReconnectKeepsViewers(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	v.expect("note")
	d.conn.Close()

	d2 := dialDevice(t, h)
	w := d2.welcome
	if len(w.Known) != 1 || w.Known[0].ID != testNote || w.Known[0].Updated != 100 {
		t.Fatalf("welcome after reconnect: %#v", w)
	}
	d2.send(beginLine("s2"))
	if b := v.expect("begin").(protocol.Begin); b.El.ID != "s2" {
		t.Fatalf("viewer missed stroke after reconnect: %+v", b)
	}
	d2.send(snapshotLine("older", 50))
	back, ok := d2.read().(protocol.Snapshot)
	if !ok || back.Note.Name() == "older" || len(back.Note.Elements) != 1 {
		t.Fatalf("older snapshot was not answered with the merged note: %q with %d elements", back.Note.Name(), len(back.Note.Elements))
	}
}

func TestViewerOpenAndFollow(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	other := note.New("other-note", "Other", 1)
	ob, _ := protocol.Encode(protocol.Snapshot{Note: other})
	d.send(snapshotLine("Main", 100), string(ob), `{"t":"active","note":"`+testNote+`"}`)
	d.sync()

	v := dialViewer(t, h)
	v.expect("notes")
	v.expect("active")
	if n := v.read().(protocol.Snapshot); n.Note.ID() != testNote {
		t.Fatalf("on connect got note %s", n.Note.ID())
	}
	wctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	v.conn.Write(wctx, websocket.MessageText, []byte(`{"t":"open","note":"other-note"}`))
	if n := v.expect("note").(protocol.Snapshot); n.Note.ID() != "other-note" {
		t.Fatalf("open sent %s", n.Note.ID())
	}
	d.send(beginLine("s1"), `{"t":"add","note":"other-note","el":{"id":"r1","type":"rectangle","width":5,"height":5,"strokeWidth":2}}`)
	if a := v.expect("add").(protocol.Add); a.Note != "other-note" {
		t.Fatalf("pinned viewer got %s", a.Note)
	}
	v.conn.Write(wctx, websocket.MessageText, []byte(`{"t":"follow"}`))
	if n := v.expect("note").(protocol.Snapshot); n.Note.ID() != testNote || len(n.Note.Elements) != 1 {
		t.Fatalf("follow sent %s with %d elements", n.Note.ID(), len(n.Note.Elements))
	}
}

func TestHTTPAPI(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Via HTTP", 100), beginLine("s1"),
		`{"t":"pts","note":"`+testNote+`","id":"s1","points":[[3,4]],"pressures":[0.5]}`,
		`{"t":"active","note":"`+testNote+`"}`)
	d.read()

	var st status
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		code, _, b := h.get(t, h.base+"/api/status")
		json.Unmarshal(b, &st)
		if code == 200 && st.Active != nil {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st.Proto != 3 || st.Active == nil || *st.Active != testNote || !st.DeviceConnected {
		t.Errorf("status %+v", st)
	}
	code, _, body := h.get(t, h.base+"/api/status")
	if err := json.Unmarshal(body, &st); err != nil {
		t.Fatal(err)
	}
	if code != http.StatusOK || st.Ready != h.ReadyText() || st.Version != Version || st.Export != h.cfg.ExportDir {
		t.Errorf("status ready fields: code %d, ready match %t, version %q, export %q",
			code, st.Ready == h.ReadyText(), st.Version, st.Export)
	}
	code, hdr, b := h.get(t, h.base+"/api/notes/"+testNote+".excalidraw")
	stored, _ := note.Decode(b)
	if code != 200 || stored == nil || len(stored.Elements) != 1 || !strings.Contains(hdr.Get("Content-Disposition"), "Via HTTP.excalidraw") {
		t.Fatalf(".excalidraw: %d %s %s", code, hdr.Get("Content-Disposition"), b)
	}
	if el := stored.Elements[0]; el.Type != excalidraw.Freedraw || len(el.Points) != 2 {
		t.Errorf("stored element %+v", el)
	}
	for suffix, want := range map[string]string{".svg": "<svg", ".excalidraw.md": "excalidraw-plugin: parsed", "": `"kobodraw"`} {
		code, _, b := h.get(t, h.base+"/api/notes/"+testNote+suffix)
		if code != 200 || !strings.Contains(string(b), want) {
			t.Errorf("%s: %d %.80s", suffix, code, b)
		}
	}
	if code, _, _ := h.get(t, h.base+"/api/notes/nope"); code != 404 {
		t.Errorf("missing note: %d", code)
	}
	for _, gone := range []struct{ method, path string }{{http.MethodPut, "/api/notes/" + testNote}, {http.MethodPost, "/api/events"}} {
		if code := h.do(t, gone.method, h.base+gone.path, "application/json", []byte("{}")); code != http.StatusMethodNotAllowed && code != http.StatusNotFound {
			t.Errorf("%s %s still answers %d", gone.method, gone.path, code)
		}
	}
	resp, err := http.Get(h.base + "/")
	if err != nil {
		t.Fatal(err)
	}
	page, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(page), "@excalidraw/excalidraw@0.18.1") {
		t.Errorf("page without a token: %d", resp.StatusCode)
	}
}

func TestReadyText(t *testing.T) {
	h := startHub(t)
	ready := h.ReadyText()
	for _, want := range []string{
		"kobo-draw hub running",
		"live page: http://localhost:",
		"certificate fingerprint: " + h.Fingerprint(),
		"data: " + h.cfg.DataDir,
		"export: " + h.cfg.ExportDir + " (plain .excalidraw files, book canvases show noted pages)",
		"clips: " + h.ClipsDir() + " (SVG and .excalidraw)",
	} {
		if !strings.Contains(ready, want) {
			t.Errorf("ready text does not contain %q:\n%s", want, ready)
		}
	}
	if want := "  pair a tablet: run kobodraw-hub pair, tap Pair with Mac on it, then type its code\n"; !strings.HasSuffix(ready, want) {
		t.Errorf("ready text does not end in %q", want)
	}
}

func TestCloseFlushesPendingWork(t *testing.T) {
	dataDir, exportDir := t.TempDir(), t.TempDir()
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: dataDir,
		ExportDir: exportDir, Quiet: time.Hour, MaxWait: time.Hour})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	d := dialDevice(t, &testHub{Hub: h})
	d.send(snapshotLine("Shutdown", 100))
	d.read()
	d.send(beginLine("s1"), `{"t":"rename","note":"`+testNote+`","name":"Renamed"}`)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if n, _ := h.store.Get(testNote); n.Name() == "Renamed" {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if _, err := os.Stat(filepath.Join(exportDir, "Renamed.excalidraw")); err == nil {
		t.Fatal("exported before Close; the test needs pending work")
	}
	h.Close()
	exported, err := os.ReadFile(filepath.Join(exportDir, "Renamed.excalidraw"))
	if err != nil {
		t.Fatalf("no export after Close: %v", err)
	}
	saved, err := os.ReadFile(filepath.Join(dataDir, "notes", testNote+".excalidraw"))
	if err != nil {
		t.Fatal(err)
	}
	if string(saved) != string(exported) {
		t.Error("saved note and export differ")
	}
	n, err := note.Decode(saved)
	if err != nil || n.Name() != "Renamed" || len(n.Elements) != 1 {
		t.Fatalf("saved note after Close: %v %+v", err, n)
	}
}

func TestUnchangedSnapshotNotSentToViewers(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	d := dialDevice(t, h)
	d.send(snapshotLine("Same", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	v.expect("note")
	d.send(beginLine("s1"),
		`{"t":"pts","note":"`+testNote+`","id":"s1","points":[[5,5]],"pressures":[0.6]}`,
		`{"t":"end","note":"`+testNote+`","id":"s1"}`)
	v.expect("end")

	stored, ok := h.store.Get(testNote)
	if !ok {
		t.Fatal("note not stored")
	}
	same := stored.Clone()
	same.Kobodraw.Updated = 200
	same.Elements[0].Version, same.Elements[0].VersionNonce = 7, 7
	b, _ := protocol.Encode(protocol.Snapshot{Note: same})
	d.send(string(b))
	if a := d.read().(protocol.Ack); a.Updated != 200 {
		t.Fatalf("ack %#v", a)
	}
	if m := v.read(); m.Kind() != "notes" {
		t.Fatalf("unchanged snapshot: viewer got %s, want notes only", m.Kind())
	}

	changed := same.Clone()
	changed.Kobodraw.Updated = 300
	changed.Elements[0].Points = append(changed.Elements[0].Points, excalidraw.Point{9, 9})
	changed.Elements[0].Pressures = append(changed.Elements[0].Pressures, 0.5)
	b, _ = protocol.Encode(protocol.Snapshot{Note: changed})
	d.send(string(b))
	d.read()
	if m := v.read(); m.Kind() != "note" {
		t.Fatalf("changed snapshot: viewer got %s, want note", m.Kind())
	}
}

func (v *viewerConn) send(line string) {
	v.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := v.conn.Write(ctx, websocket.MessageText, []byte(line)); err != nil {
		v.t.Fatal(err)
	}
}

func TestViewerEditReachesTabletAndOtherViewers(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`, beginLine("s1"))
	d.read()
	// Snapshot acknowledgements do not wait for the following begin event's
	// asynchronous apply. Wait for the stored stroke before the viewers take
	// their snapshots, so CPU load cannot expose a half-applied sequence.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if n, ok := h.store.Get(testNote); ok {
			if _, ok := n.Element("s1"); ok {
				break
			}
		}
		time.Sleep(time.Millisecond)
	}
	if n, ok := h.store.Get(testNote); !ok {
		t.Fatal("snapshot was not stored")
	} else if _, ok := n.Element("s1"); !ok {
		t.Fatal("begin event was not stored")
	}
	editor, other := dialViewer(t, h), dialViewer(t, h)
	shown := editor.expect("note").(protocol.Snapshot).Note
	other.expect("note")

	rect := `{"id":"m1","type":"rectangle","x":1,"y":2,"width":30,"height":40,"strokeColor":"#e03131","strokeWidth":2,"backgroundColor":"#ffc9c9","updated":5}`
	editor.send(`{"t":"update","note":"` + testNote + `","el":` + rect + `}`)
	got := d.read().(protocol.Update)
	if got.El.ID != "m1" || got.El.BackgroundColor != "#ffc9c9" || got.El.Updated != 5 {
		t.Fatalf("tablet got %+v", got.El)
	}
	if u := other.expect("update").(protocol.Update); u.El.ID != "m1" {
		t.Fatalf("other viewer got %+v", u.El)
	}

	editor.send(`{"t":"update","note":"` + testNote + `","el":` + strings.Replace(rect, `"x":1`, `"x":9`, 1) + `}`)
	if again := d.read().(protocol.Update); again.El.X != 9 || again.El.Updated != 6 {
		t.Fatalf("second edit: x %v updated %d", again.El.X, again.El.Updated)
	}

	s1, _ := shown.Element("s1")
	editor.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["s1"],"base":{"s1":%d}}`, testNote, s1.Version))
	if del := d.read().(protocol.Delete); len(del.IDs) != 1 || del.IDs[0] != "s1" {
		t.Fatalf("tablet got %+v", del)
	}

	d.send(snapshotLine("n", 100))
	back, ok := d.read().(protocol.Snapshot)
	if !ok || len(back.Note.Elements) != 1 || back.Note.Elements[0].ID != "m1" {
		t.Fatalf("a tablet note without the Mac edit was not answered with it: %#v", back)
	}
	if back.Note.Kobodraw.Deleted["s1"] == 0 {
		t.Error("the merged note does not list the deleted stroke")
	}
	editor.send(`{"t":"update","note":"missing-note","el":` + rect + `}`)
	editor.send(`{"t":"hover_on","on":true}`)
	other.expect("hover_on")
}

func TestUnchangedSnapshotIsNotWrittenAgain(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Quiet", 100))
	d.read()
	exported := filepath.Join(h.exportDir, "Quiet.excalidraw")
	waitFile(t, exported)
	stored := filepath.Join(h.store.Dir(), testNote+".excalidraw")
	for _, path := range []string{stored, exported} {
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
	}
	d.send(snapshotLine("Quiet", 100))
	if a, ok := d.read().(protocol.Ack); !ok || a.Updated != 100 {
		t.Fatalf("unchanged snapshot: %#v", a)
	}
	time.Sleep(600 * time.Millisecond)
	for _, path := range []string{stored, exported} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Errorf("%s was written again for an unchanged note", filepath.Base(path))
		}
	}
	d.send(snapshotLine("Quiet", 101))
	d.read()
	waitFile(t, exported)
	if _, err := os.Stat(stored); err != nil {
		t.Errorf("a changed note was not stored: %v", err)
	}
}

// TestPageChangesOnlyWhatItSaw is the live page's side of the reported
// loss: a page may change or delete an element only when it held the
// hub's copy. A delete or update made to an older copy, while the tablet
// was still drawing the stroke or had changed the element since, leaves
// the tablet's copy and shows it on the page again.
func TestPageChangesOnlyWhatItSaw(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	page := dialViewer(t, h)
	page.expect("note")

	// The page gets the stroke's start, then the tablet goes on drawing
	// it; the page deletes the copy it held before the points came.
	d.send(beginLine("s1"))
	begun := page.expect("begin").(protocol.Begin).El.Version
	d.send(`{"t":"pts","note":"` + testNote + `","id":"s1","points":[[5,5]],"pressures":[0.5]}`)
	pts := page.expect("pts").(protocol.Pts)
	if pts.Version <= begun {
		t.Fatalf("points line version %d after begin %d", pts.Version, begun)
	}
	page.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["s1"],"base":{"s1":%d}}`, testNote, begun))
	if back := page.expect("update").(protocol.Update); back.El.ID != "s1" || len(back.El.Points) != 2 {
		t.Fatalf("page got %+v, want the stroke back", back.El)
	}
	// Nor may a page that never got the element, or an older page
	// without bases, delete it.
	page.send(`{"t":"delete","note":"` + testNote + `","ids":["s1"]}`)
	page.expect("update")

	// An update to an older copy does not win either.
	rect := `{"id":"m1","type":"rectangle","x":1,"y":2,"width":30,"height":40,"strokeWidth":2,"updated":5}`
	page.send(`{"t":"update","note":"` + testNote + `","el":` + rect + `}`)
	d.read()
	d.send(`{"t":"update","note":"` + testNote + `","el":` + strings.Replace(rect, `"x":1`, `"x":50`, 1) + `}`)
	theirs := page.expect("update").(protocol.Update).El.Version
	page.send(`{"t":"update","note":"` + testNote + `","el":` + strings.Replace(rect, `"y":2`, `"y":70`, 1) + `,"base":` + fmt.Sprint(theirs-1) + `}`)
	if back := page.expect("update").(protocol.Update); back.El.X != 50 || back.El.Y != 2 {
		t.Fatalf("page got %+v, want the tablet's copy", back.El)
	}
	n, _ := h.store.Get(testNote)
	if s1, ok := n.Element("s1"); !ok || len(s1.Points) != 2 {
		t.Fatal("the stroke is gone")
	}
	if m1, _ := n.Element("m1"); m1.X != 50 || m1.Y != 2 {
		t.Fatalf("m1 at %g,%g, want the tablet's 50,2", m1.X, m1.Y)
	}

	// With the copy it holds, the page deletes and changes as before,
	// and an element it changed itself it may change again.
	page.send(fmt.Sprintf(`{"t":"update","note":%q,"el":%s,"base":%d}`, testNote, strings.Replace(rect, `"y":2`, `"y":80`, 1), theirs))
	if u := d.read().(protocol.Update); u.El.Y != 80 {
		t.Fatalf("tablet got %+v", u.El)
	}
	page.send(fmt.Sprintf(`{"t":"update","note":%q,"el":%s,"base":%d}`, testNote, strings.Replace(rect, `"y":2`, `"y":90`, 1), theirs))
	if u := d.read().(protocol.Update); u.El.Y != 90 {
		t.Fatalf("tablet got %+v", u.El)
	}
	page.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["s1"],"base":{"s1":%d}}`, testNote, pts.Version))
	if del := d.read().(protocol.Delete); len(del.IDs) != 1 || del.IDs[0] != "s1" {
		t.Fatalf("tablet got %+v", del)
	}
}
