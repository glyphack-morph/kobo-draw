package hub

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
	"kobodraw/internal/protocol"
)

// clipNote returns a note named name holding a stroke s1, a rectangle r1
// with the text t1 inside, an arrow a1 from r1 to the ellipse e1, and e1
// far to the right.
func clipNote(t *testing.T, name string) *note.Note {
	t.Helper()
	n := note.New(testNote, name, 1)
	n.Kobodraw.Updated = 100
	put := func(el excalidraw.Element) {
		el.Normalize()
		if err := n.Put(el); err != nil {
			t.Fatal(err)
		}
	}
	s := excalidraw.Defaults(excalidraw.Freedraw)
	s.ID, s.X, s.Y = "s1", 10, 20
	s.Points = []excalidraw.Point{{0, 0}, {20, 10}, {40, 0}}
	s.Pressures = []float64{0.5, 0.5, 0.5}
	put(s)
	r := excalidraw.Defaults(excalidraw.Rectangle)
	r.ID, r.X, r.Y, r.Width, r.Height = "r1", 100, 100, 120, 60
	r.BoundElements = json.RawMessage(`[{"id":"t1","type":"text"},{"id":"a1","type":"arrow"}]`)
	put(r)
	tx := excalidraw.Defaults(excalidraw.Text)
	tx.ID, tx.X, tx.Y, tx.Text, tx.TextAlign = "t1", 120, 115, "Hello <clip>", "center"
	tx.ContainerID = ptrTo("r1")
	put(tx)
	a := excalidraw.Defaults(excalidraw.Arrow)
	a.ID, a.X, a.Y = "a1", 220, 130
	a.Points = []excalidraw.Point{{0, 0}, {1700, 0}}
	a.StartBinding = json.RawMessage(`{"elementId":"r1","focus":0,"gap":4}`)
	a.EndBinding = json.RawMessage(`{"elementId":"e1","focus":0,"gap":4}`)
	put(a)
	e := excalidraw.Defaults(excalidraw.Ellipse)
	e.ID, e.X, e.Y, e.Width, e.Height = "e1", 2000, 100, 80, 80
	e.BoundElements = json.RawMessage(`[{"id":"a1","type":"arrow"}]`)
	put(e)
	return n
}

func ptrTo[T any](v T) *T { return &v }

// sendNote sends n as a snapshot and waits for the hub's answer.
func (d *fakeDevice) sendNote(n *note.Note) {
	d.t.Helper()
	line, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		d.t.Fatal(err)
	}
	d.send(string(line))
	for {
		switch d.read().(type) {
		case protocol.Ack, protocol.Snapshot:
			return
		}
	}
}

// sendClip sends a clip request and returns the answer.
func (d *fakeDevice) sendClip(noteID string, req int, ids ...string) protocol.ClipSaved {
	d.t.Helper()
	line, err := protocol.Encode(protocol.Clip{Note: noteID, Req: req, IDs: ids})
	if err != nil {
		d.t.Fatal(err)
	}
	d.send(string(line))
	for {
		if m, ok := d.read().(protocol.ClipSaved); ok {
			return m
		}
	}
}

// listDir returns the names in dir, none when it does not exist.
func listDir(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

var clipName = regexp.MustCompile(`^Plan- 1 \d{4}-\d\d-\d\d \d\d-\d\d-\d\d\.svg$`)

func TestClipIsSaved(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	d := dialDevice(t, h)
	if !d.welcome.Clips {
		t.Fatal("welcome lacks clips")
	}
	d.sendNote(clipNote(t, "Plan: 1"))
	// A stroke added just before the request is in the clip: lines are
	// applied in the order they come.
	d.send(beginLine("s2"), `{"t":"end","note":"`+testNote+`","id":"s2"}`)
	m := d.sendClip(testNote, 7, "r1", "a1", "s2", "nope")
	if m.Error != "" || m.Req != 7 || m.Note != testNote {
		t.Fatalf("answer %#v", m)
	}
	dir := filepath.Join(h.exportDir, "Clips")
	if m.Dir != dir || !clipName.MatchString(m.File) || m.Excalidraw != strings.TrimSuffix(m.File, ".svg")+".excalidraw" {
		t.Fatalf("answer %#v", m)
	}
	if names := listDir(t, dir); len(names) != 2 {
		t.Fatalf("clips folder holds %v", names)
	}
	var doc map[string]json.RawMessage
	if err := json.Unmarshal(waitFile(t, filepath.Join(dir, m.Excalidraw)), &doc); err != nil {
		t.Fatal(err)
	}
	if _, ok := doc["kobodraw"]; ok {
		t.Error("the clip document has a kobodraw block")
	}
	if string(doc["type"]) != `"excalidraw"` {
		t.Errorf("type %s", doc["type"])
	}
	var els []excalidraw.Element
	if err := json.Unmarshal(doc["elements"], &els); err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, el := range els {
		ids = append(ids, el.ID)
	}
	if strings.Join(ids, ",") != "r1,t1,a1,s2" {
		t.Fatalf("elements %v", ids)
	}
	if string(els[2].EndBinding) != "null" || string(els[2].StartBinding) == "null" {
		t.Errorf("arrow bindings %s %s", els[2].StartBinding, els[2].EndBinding)
	}
	svg := string(waitFile(t, filepath.Join(dir, m.File)))
	if !strings.Contains(svg, `fill="#ffffff"`) || !strings.Contains(svg, "Hello &lt;clip&gt;") {
		t.Errorf("svg %s", svg)
	}
	if strings.Contains(svg, "<ellipse") {
		t.Error("the svg shows an element that was not selected")
	}
	if seen := v.expect("clip_saved").(protocol.ClipSaved); seen.File != m.File || seen.Dir != dir {
		t.Errorf("viewer got %#v", seen)
	}
	if list := h.store.List(); len(list) != 1 {
		t.Errorf("a clip changed the notes: %#v", list)
	}
}

func TestClipFailures(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.sendNote(clipNote(t, "Plan"))
	dir := filepath.Join(h.exportDir, "Clips")
	for _, c := range []struct {
		note string
		ids  []string
	}{
		{testNote, []string{"nope", "gone"}},
		{testNote, nil},
		{"20990101-000000-none", []string{"r1"}},
		{"../x", []string{"r1"}},
	} {
		m := d.sendClip(c.note, 3, c.ids...)
		if m.Error == "" || m.File != "" || m.Req != 3 {
			t.Errorf("%s %v answered %#v", c.note, c.ids, m)
		}
	}
	if names := listDir(t, dir); len(names) != 0 {
		t.Errorf("a failed clip wrote %v", names)
	}
	// The connection is still open.
	if m := d.sendClip(testNote, 4, "s1"); m.Error != "" {
		t.Errorf("answer %#v", m)
	}
}

func TestClipNamesNeverOverwrite(t *testing.T) {
	h := startHub(t)
	dir := filepath.Join(h.exportDir, "Clips")
	os.MkdirAll(dir, 0o755)
	base := "Plan 2026-12-09 14-03-22"
	// Another file holds the Excalidraw name of the first clip, and a link
	// the SVG name of the third.
	other := filepath.Join(dir, base+".excalidraw")
	os.WriteFile(other, []byte("mine"), 0o644)
	target := filepath.Join(t.TempDir(), "target")
	os.Symlink(target, filepath.Join(dir, base+" 3.svg"))
	var got []string
	for i := range 3 {
		svgPath, docPath, err := h.writeClip(base, []byte("svg"), []byte{byte('0' + i)})
		if err != nil {
			t.Fatal(err)
		}
		if filepath.Dir(svgPath) != dir || strings.TrimSuffix(svgPath, ".svg") != strings.TrimSuffix(docPath, ".excalidraw") {
			t.Fatalf("paths %s %s", svgPath, docPath)
		}
		got = append(got, filepath.Base(docPath))
	}
	want := []string{base + " 2.excalidraw", base + " 4.excalidraw", base + " 5.excalidraw"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Errorf("names %v, want %v", got, want)
	}
	if b, _ := os.ReadFile(other); string(b) != "mine" {
		t.Errorf("the other file now holds %q", b)
	}
	if _, err := os.Lstat(target); !os.IsNotExist(err) {
		t.Error("a clip was written through a link")
	}
	if _, err := os.Stat(filepath.Join(dir, base+".svg")); !os.IsNotExist(err) {
		t.Error("the SVG of a name whose Excalidraw file is taken was written")
	}
}

func TestClipsFolder(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	if got := DefaultClipsDir(""); got != filepath.Join(home, "Downloads", "Kobo clips") {
		t.Errorf("without export: %s", got)
	}
	if got := DefaultClipsDir("/x/Notes"); got != filepath.Join("/x/Notes", "Clips") {
		t.Errorf("with export: %s", got)
	}
	own := filepath.Join(t.TempDir(), "my", "clips")
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(), ClipsDir: own,
		Quiet: 200 * time.Millisecond})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	th := &testHub{Hub: h, base: "http://" + h.HTTPAddr().String()}
	if h.ClipsDir() != own {
		t.Fatalf("clips dir %s", h.ClipsDir())
	}
	d := dialDevice(t, th)
	d.sendNote(clipNote(t, "Plan"))
	m := d.sendClip(testNote, 1, "s1")
	if m.Error != "" || m.Dir != own {
		t.Fatalf("answer %#v", m)
	}
	if names := listDir(t, own); len(names) != 2 {
		t.Errorf("the new folder holds %v", names)
	}
	if b, err := os.ReadFile(filepath.Join(own, m.File)); err != nil || !strings.Contains(string(b), "<polyline") {
		t.Errorf("svg %q, %v", b, err)
	}
}

func TestClipSVGShowsOnlyTheSelection(t *testing.T) {
	n := clipNote(t, "Plan")
	clip := n.Clip([]string{"s1"})
	svg := string(excalidraw.SVG(clip.Elements, nil))
	var x, y, w, h float64
	if _, err := fmtSscanViewBox(svg, &x, &y, &w, &h); err != nil {
		t.Fatal(err)
	}
	// The stroke runs from 10,20 to 50,30; the picture is that with the
	// stroke's width and a margin, not the whole note.
	if x < -20 || y < -10 || w > 120 || h > 100 {
		t.Errorf("viewBox %v %v %v %v", x, y, w, h)
	}
}

var viewBox = regexp.MustCompile(`viewBox="([-0-9.]+) ([-0-9.]+) ([-0-9.]+) ([-0-9.]+)"`)

// fmtSscanViewBox reads the four numbers of an SVG's viewBox.
func fmtSscanViewBox(svg string, x, y, w, h *float64) (int, error) {
	m := viewBox.FindStringSubmatch(svg)
	if m == nil {
		return 0, os.ErrNotExist
	}
	return fmt.Sscan(strings.Join(m[1:], " "), x, y, w, h)
}
