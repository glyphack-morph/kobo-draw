package note_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"slices"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

const noteID = "20261109-143012-k7x2"

func element(t *testing.T, s string) excalidraw.Element {
	t.Helper()
	var el excalidraw.Element
	if err := json.Unmarshal([]byte(s), &el); err != nil {
		t.Fatal(err)
	}
	return el
}

func stroke(t *testing.T) excalidraw.Element {
	return element(t, `{"id":"s1","type":"freedraw","x":100,"y":200,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0]],"pressures":[0.5]}`)
}

func apply(t *testing.T, n *note.Note, events ...note.Event) {
	t.Helper()
	for _, ev := range events {
		if err := n.Apply(ev); err != nil {
			t.Fatalf("apply %T: %v", ev, err)
		}
	}
}

func TestStrokeLifecycle(t *testing.T) {
	n := note.New(noteID, "test", 100)
	apply(t, n,
		protocol.Begin{Note: noteID, El: stroke(t)},
		protocol.Pts{Note: noteID, ID: "s1", Points: []excalidraw.Point{{10, -5}, {20, 15}}, Pressures: []float64{0.6, 0.7}},
		protocol.End{Note: noteID, ID: "s1"},
	)
	el, ok := n.Element("s1")
	if !ok {
		t.Fatal("stroke missing")
	}
	if len(el.Points) != 3 || len(el.Pressures) != 3 {
		t.Fatalf("points %v pressures %v", el.Points, el.Pressures)
	}
	if el.Width != 20 || el.Height != 20 {
		t.Errorf("size %vx%v, want 20x20", el.Width, el.Height)
	}
	if el.Version < 4 {
		t.Errorf("version %d not bumped per update", el.Version)
	}
	if n.Kobodraw.Updated != 100 {
		t.Errorf("incremental events changed updated to %d", n.Kobodraw.Updated)
	}
}

func TestPtsErrors(t *testing.T) {
	n := note.New(noteID, "test", 100)
	err := n.Apply(protocol.Pts{Note: noteID, ID: "nope", Points: []excalidraw.Point{{1, 1}}})
	if !errors.Is(err, note.ErrUnknownElement) {
		t.Errorf("pts on missing stroke: %v", err)
	}
	apply(t, n, protocol.Add{Note: noteID, El: element(t, `{"id":"r1","type":"rectangle","width":5,"height":5,"strokeWidth":2}`)})
	if err := n.Apply(protocol.Pts{Note: noteID, ID: "r1", Points: []excalidraw.Point{{1, 1}}}); err == nil {
		t.Error("pts on rectangle accepted")
	}
	if err := n.Apply(protocol.Begin{Note: noteID, El: element(t, `{"id":"r2","type":"rectangle","width":5,"height":5,"strokeWidth":2}`)}); err == nil {
		t.Error("begin with rectangle accepted")
	}
}

func TestAddUpdateDelete(t *testing.T) {
	n := note.New(noteID, "test", 100)
	r := element(t, `{"id":"r1","type":"rectangle","width":5,"height":5,"strokeWidth":2}`)
	apply(t, n, protocol.Add{Note: noteID, El: r}, protocol.Add{Note: noteID, El: stroke(t)})
	r.X = 50
	apply(t, n, protocol.Update{Note: noteID, El: r})
	got, _ := n.Element("r1")
	if got.X != 50 || got.Version != 3 {
		t.Errorf("update: x %v version %d", got.X, got.Version)
	}
	if n.Elements[0].ID != "r1" {
		t.Error("update moved the element")
	}
	apply(t, n, protocol.Update{Note: noteID, El: element(t, `{"id":"e1","type":"ellipse","width":5,"height":5,"strokeWidth":2}`)})
	apply(t, n, protocol.Delete{Note: noteID, IDs: []string{"r1", "missing"}})
	if len(n.Elements) != 2 || n.Elements[0].ID != "s1" || n.Elements[1].ID != "e1" {
		t.Errorf("after delete: %+v", n.Elements)
	}
	if err := n.Apply(protocol.Add{Note: noteID, El: element(t, `{"id":"x","type":"rectangle","width":0,"height":5,"strokeWidth":2}`)}); err == nil {
		t.Error("invalid element accepted")
	}
}

func TestViewAndRename(t *testing.T) {
	n := note.New(noteID, "old", 100)
	apply(t, n, protocol.View{Note: noteID, ScrollX: -10, ScrollY: 20, Zoom: 1.5}, protocol.Rename{Note: noteID, Name: "new"})
	if n.AppState.ScrollX != -10 || n.AppState.ScrollY != 20 || n.AppState.Zoom.Value != 1.5 {
		t.Errorf("view %+v", n.AppState)
	}
	if n.Name() != "new" {
		t.Errorf("name %q", n.Name())
	}
	if err := n.Apply(protocol.View{Note: noteID, Zoom: 0}); err == nil {
		t.Error("zero zoom accepted")
	}
}

func TestSnapshotRule(t *testing.T) {
	n := note.New(noteID, "current", 100)
	n.Kobodraw.Updated = 500
	snap := func(updated int64, name string) protocol.Snapshot {
		s := note.New(noteID, name, 100)
		s.Kobodraw.Updated = updated
		return protocol.Snapshot{Note: s}
	}
	apply(t, n, snap(400, "older"))
	if n.Name() != "current" || n.Kobodraw.Updated != 500 {
		t.Error("older snapshot replaced the name or the time")
	}
	apply(t, n, snap(500, "equal"))
	if n.Name() != "equal" {
		t.Error("equal snapshot did not replace the name")
	}
}

func box(t *testing.T, id string, updated int64) excalidraw.Element {
	t.Helper()
	return element(t, fmt.Sprintf(`{"id":"%s","type":"rectangle","width":5,"height":5,"strokeWidth":2,"updated":%d}`, id, updated))
}

func ids(n *note.Note) string {
	out := ""
	for _, el := range n.Elements {
		out += el.ID + " "
	}
	return out
}

func TestMergeKeepsTheNewerCopyOfEachElement(t *testing.T) {
	hub := note.New(noteID, "n", 100)
	hub.Elements = []excalidraw.Element{box(t, "a", 10), box(t, "b", 30), box(t, "mac", 5)}
	tablet := note.New(noteID, "n", 100)
	tablet.Elements = []excalidraw.Element{box(t, "new", 7), box(t, "b", 20), box(t, "a", 40)}
	tablet.Elements[2].X = 9
	res, err := hub.Merge(tablet)
	if err != nil || !res.Diverged || !res.Changed {
		t.Fatalf("merge: %+v err %v", res, err)
	}
	if got := ids(hub); got != "new b a mac " {
		t.Errorf("order %q", got)
	}
	a, _ := hub.Element("a")
	b, _ := hub.Element("b")
	if a.X != 9 || a.Updated != 40 || b.Updated != 30 {
		t.Errorf("a %+v b %+v", a.Updated, b.Updated)
	}
	same := hub.Clone()
	if res, _ := hub.Merge(same); res.Diverged || res.Changed {
		t.Errorf("merging the result again: %+v", res)
	}
	stale := note.New(noteID, "n", 100)
	if res, _ := hub.Merge(stale); !res.Diverged || res.Changed {
		t.Errorf("merging an empty copy: %+v", res)
	}
}

// The tablet finds the word old ink lies at and writes it into customData
// without a new updated time (word_anchor.lua): the hub takes it on a tie,
// and an edit or a deletion made on the Mac meanwhile stays.
func TestMergeFoundWordNeverBeatsAnEdit(t *testing.T) {
	word := json.RawMessage(`{"kobodraw_at":{"from":"/a.1","to":"/a.2"}}`)
	hub := note.New(noteID, "n", 100)
	hub.Elements = []excalidraw.Element{box(t, "a", 40), box(t, "b", 20), box(t, "c", 20)}
	hub.Elements[0].X = 9
	hub.Delete([]string{"b"}, 0)
	tablet := note.New(noteID, "n", 100)
	tablet.Elements = []excalidraw.Element{box(t, "a", 20), box(t, "b", 20), box(t, "c", 20)}
	for i := range tablet.Elements {
		tablet.Elements[i].CustomData = word
	}
	if _, err := hub.Merge(tablet); err != nil {
		t.Fatal(err)
	}
	if got := ids(hub); got != "a c " {
		t.Fatalf("elements %q", got)
	}
	a, _ := hub.Element("a")
	c, _ := hub.Element("c")
	if a.X != 9 || a.Updated != 40 {
		t.Errorf("the edit was undone: x %v updated %d", a.X, a.Updated)
	}
	if string(c.CustomData) != string(word) || c.Updated != 20 {
		t.Errorf("customData %s updated %d", c.CustomData, c.Updated)
	}
}

func TestMergeKeepsNamedFrame(t *testing.T) {
	hub := note.New(noteID, "Places", 100)
	name := "Budget"
	frame := excalidraw.Defaults(excalidraw.Frame)
	frame.ID, frame.Name, frame.Updated = "f1", &name, 100
	hub.Elements = append(hub.Elements, frame)

	older := hub.Clone()
	staleName := "Old title"
	older.Elements[0].Name = &staleName
	older.Elements[0].Updated = 50
	if _, err := hub.Merge(older); err != nil {
		t.Fatal(err)
	}
	if got := hub.Elements[0].Name; got == nil || *got != "Budget" {
		t.Fatalf("older frame replaced the name: %v", got)
	}

	newer := hub.Clone()
	newName := "Next budget"
	newer.Elements[0].Name = &newName
	newer.Elements[0].Updated = 200
	if _, err := hub.Merge(newer); err != nil {
		t.Fatal(err)
	}
	if got := hub.Elements[0].Name; got == nil || *got != newName {
		t.Fatalf("newer frame name was lost: %v", got)
	}
}

func TestMergeKeepsDeletedElementsDeleted(t *testing.T) {
	now := time.Now().UnixMilli()
	hub := note.New(noteID, "n", 100)
	hub.Elements = []excalidraw.Element{box(t, "a", now+10), box(t, "b", now+10), box(t, "c", now+10)}
	hub.Delete([]string{"c"}, 0)
	tablet := note.New(noteID, "n", 100)
	tablet.Elements = []excalidraw.Element{box(t, "b", now+10), box(t, "c", now+10)}
	tablet.Kobodraw.Deleted = map[string]int64{"a": now + 50, "b": now + 5}
	res, err := hub.Merge(tablet)
	if err != nil || !res.Diverged || !res.Changed {
		t.Fatalf("merge: %+v err %v", res, err)
	}
	if got := ids(hub); got != "b " {
		t.Errorf("elements %q", got)
	}
	if _, ok := hub.Kobodraw.Deleted["b"]; ok {
		t.Error("a living element is still listed as deleted")
	}
	if hub.Kobodraw.Deleted["a"] != now+50 || hub.Kobodraw.Deleted["c"] == 0 {
		t.Errorf("deleted %v", hub.Kobodraw.Deleted)
	}
	back := box(t, "a", 1)
	if err := hub.Put(back); err != nil {
		t.Fatal(err)
	}
	if a, _ := hub.Element("a"); a.Updated != now+51 || hub.Kobodraw.Deleted["a"] != 0 {
		t.Errorf("element put after its deletion: updated %d deleted %v", a.Updated, hub.Kobodraw.Deleted)
	}
}

func TestDecodeDocument(t *testing.T) {
	doc := `{"type":"excalidraw","elements":[{"id":"r1","type":"rectangle","width":5,"height":5,"strokeWidth":2}],
		"appState":{"name":"n"},"files":[],"kobodraw":{"format":2,"id":"` + noteID + `","created":1,"updated":2}}`
	n, err := note.Decode([]byte(doc))
	if err != nil {
		t.Fatal(err)
	}
	if n.Version != 2 || n.Source != "kobo-draw" || n.AppState.Zoom.Value != 1 || n.AppState.ViewBackgroundColor != "#ffffff" {
		t.Errorf("defaults not filled: %+v", n)
	}
	b, _ := n.Encode()
	var back struct {
		Files json.RawMessage `json:"files"`
	}
	json.Unmarshal(b, &back)
	if string(back.Files) != "{}" {
		t.Errorf("files encoded as %s", back.Files)
	}
	for name, bad := range map[string]string{
		"format": `{"type":"excalidraw","kobodraw":{"format":1,"id":"a"}}`,
		"id":     `{"type":"excalidraw","kobodraw":{"format":2,"id":"a/b"}}`,
		"dup":    `{"type":"excalidraw","elements":[{"id":"x","type":"ellipse","width":1,"height":1},{"id":"x","type":"ellipse","width":1,"height":1}],"kobodraw":{"format":2,"id":"a"}}`,
	} {
		if _, err := note.Decode([]byte(bad)); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
}

func TestCloneIsDeep(t *testing.T) {
	n := note.New(noteID, "n", 1)
	apply(t, n, protocol.Begin{Note: noteID, El: stroke(t)})
	c := n.Clone()
	apply(t, n, protocol.Pts{Note: noteID, ID: "s1", Points: []excalidraw.Point{{1, 1}}, Pressures: []float64{0.5}})
	if len(c.Elements[0].Points) != 2 {
		t.Errorf("clone shares points: %v", c.Elements[0].Points)
	}
}

func TestSameDrawingIgnoresVersions(t *testing.T) {
	n := note.New("20261109-143012-k7x2", "A", 1)
	el := excalidraw.Defaults(excalidraw.Freedraw)
	el.ID, el.Points, el.Pressures = "s1", []excalidraw.Point{{0, 0}, {1, 1}}, []float64{0.5, 0.5}
	if err := n.Put(el); err != nil {
		t.Fatal(err)
	}
	c := n.Clone()
	c.Elements[0].Version, c.Elements[0].VersionNonce, c.Elements[0].Updated = 99, 99, 99
	c.Kobodraw.Updated = 50
	if !n.SameDrawing(c) {
		t.Fatal("copy with other versions should draw the same")
	}
	c.Elements[0].Points[1] = excalidraw.Point{2, 2}
	if n.SameDrawing(c) {
		t.Fatal("moved point should differ")
	}
	c = n.Clone()
	c.AppState.ScrollX = 10
	if n.SameDrawing(c) {
		t.Fatal("other view should differ")
	}
}

func TestRepeatedPointsAreKept(t *testing.T) {
	pts := func(points ...excalidraw.Point) protocol.Pts {
		return protocol.Pts{Note: noteID, ID: "s1", Points: points, Pressures: make([]float64, len(points))}
	}
	still := element(t, `{"id":"s1","type":"freedraw","strokeWidth":2,"points":[[0,0],[0,0]],"pressures":[0.5,0.6]}`)
	cases := map[string]struct {
		begin  excalidraw.Element
		events []note.Event
		want   []excalidraw.Point
	}{
		"one point stroke stays doubled":      {stroke(t), nil, []excalidraw.Point{{0, 0}, {0, 0}}},
		"padding dropped when points arrive":  {stroke(t), []note.Event{pts(excalidraw.Point{3, 4})}, []excalidraw.Point{{0, 0}, {3, 4}}},
		"second sample equal to the first":    {stroke(t), []note.Event{pts(excalidraw.Point{0, 0}), pts(excalidraw.Point{3, 4})}, []excalidraw.Point{{0, 0}, {0, 0}, {3, 4}}},
		"begin with two equal samples":        {still, []note.Event{pts(excalidraw.Point{3, 4})}, []excalidraw.Point{{0, 0}, {0, 0}, {3, 4}}},
		"end keeps a one point stroke padded": {stroke(t), []note.Event{protocol.End{Note: noteID, ID: "s1"}}, []excalidraw.Point{{0, 0}, {0, 0}}},
	}
	for name, c := range cases {
		n := note.New(noteID, "n", 1)
		apply(t, n, protocol.Begin{Note: noteID, El: c.begin})
		apply(t, n, c.events...)
		el, _ := n.Element("s1")
		if !slices.Equal(el.Points, c.want) || len(el.Pressures) != len(c.want) {
			t.Errorf("%s: points %v pressures %v, want points %v", name, el.Points, el.Pressures, c.want)
		}
	}
}

func TestSameDrawingIgnoresPaddingAndRawSpacing(t *testing.T) {
	a := note.New(noteID, "A", 1)
	b := note.New(noteID, "A", 1)
	apply(t, a, protocol.Begin{Note: noteID, El: stroke(t)})
	apply(t, b, protocol.Begin{Note: noteID, El: element(t,
		`{"id":"s1","type":"freedraw","x":100,"y":200,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0],[0,0]],"pressures":[0.5,0.5],"customData":{ "kobodraw": true }}`)})
	if !a.SameDrawing(b) {
		t.Fatal("a padded one point stroke and the same stroke sent with two points should draw the same")
	}
}

// KOReader's JSON encoder on the 32-bit Kobo writes whole numbers above
// 2^31 with a zero fraction. A note document written that way must read the
// same as one with plain digits.
func TestDecodeKoboWholeFloats(t *testing.T) {
	doc := `{"type":"excalidraw","version":2,"source":"kobo-draw","elements":[` +
		`{"id":"s1","type":"rectangle","x":0,"y":0,"width":5,"height":5,"strokeColor":"#1e1e1e","strokeWidth":2,"updated":1794390000100.0}],` +
		`"appState":{"name":"Kobo"},"files":{},` +
		`"kobodraw":{"format":2.0,"id":"20261111-120000-ab12","created":1794390000.0,"updated":1794390001.0,"device":"kobo",` +
		`"restored":1794390000300.0,"deletedAt":1794390000400,"deleted":{"s4":1794390000123.0,"s5":1794390000200}}}`
	n, err := note.Decode([]byte(doc))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	m := n.Kobodraw
	if m.Format != 2 || m.Created != 1794390000 || m.Updated != 1794390001 ||
		m.Restored != 1794390000300 || m.DeletedAt != 1794390000400 {
		t.Errorf("kobodraw block %+v", m)
	}
	if m.Deleted["s4"] != 1794390000123 || m.Deleted["s5"] != 1794390000200 || len(m.Deleted) != 2 {
		t.Errorf("deleted %v", m.Deleted)
	}
	if _, err := note.Decode([]byte(`{"type":"excalidraw","elements":[],"kobodraw":{"format":2,"id":"x-1","deleted":{"s4":1.5}}}`)); err == nil {
		t.Error("a deletion time with a fraction was accepted")
	}
	line := `{"t":"note","note":` + doc + `}`
	msg, err := protocol.Parse([]byte(line))
	if err != nil {
		t.Fatalf("note line from the Kobo: %v", err)
	}
	if got := msg.(protocol.Snapshot).Note.Kobodraw.Deleted["s4"]; got != 1794390000123 {
		t.Errorf("note line deleted s4 = %d", got)
	}
}

// TestMergeKeepsVersions checks that a merge never takes an element's
// version back: the tablet's copy carries its own low version, while the
// hub raised its copy's with every line of the stroke.
func TestMergeKeepsVersions(t *testing.T) {
	n := note.New("20261109-143012-k7x2", "v", 1)
	el := excalidraw.Defaults(excalidraw.Rectangle)
	el.ID, el.Width, el.Height, el.Updated, el.Version = "r1", 10, 10, 100, 40
	n.Elements = []excalidraw.Element{el.Clone()}
	snap := n.Clone()
	snap.Elements[0].Version = 2
	if _, err := n.Merge(snap); err != nil {
		t.Fatal(err)
	}
	if v := n.Elements[0].Version; v != 40 {
		t.Errorf("same copy: version %d, want 40", v)
	}
	snap.Elements[0].X, snap.Elements[0].Updated = 5, 200
	if _, err := n.Merge(snap); err != nil {
		t.Fatal(err)
	}
	if v := n.Elements[0].Version; v != 41 || n.Elements[0].X != 5 {
		t.Errorf("changed copy: version %d x %g, want 41 and 5", v, n.Elements[0].X)
	}
}

// TestEncodeIsWhatJSONWrites: the document written with its elements put
// straight into it is the one Go's JSON package writes of the struct, plain
// and indented.
func TestEncodeIsWhatJSONWrites(t *testing.T) {
	n := note.New("n1", "a <b>", 100)
	grid := 20.0
	n.AppState.GridSize = &grid
	check := func(name string) {
		t.Helper()
		type plain note.Note
		want, _ := json.Marshal((*plain)(n))
		if got, err := n.Encode(); err != nil || !bytes.Equal(got, want) {
			t.Errorf("%s: %v\ngot  %s\nwant %s", name, err, got, want)
		}
		files := map[string]note.FileData{"f1": {MimeType: "image/png", ID: "f1", DataURL: "data:image/png;base64,AA=="}}
		want = bytes.Replace(want, []byte(`"files":{}`), []byte(`"files":{"f1":{"mimeType":"image/png","id":"f1","dataURL":"data:image/png;base64,AA==","created":0}}`), 1)
		if got, err := n.EncodeWithFiles(files); err != nil || !bytes.Equal(got, want) {
			t.Errorf("%s with files: %v\ngot  %s\nwant %s", name, err, got, want)
		}
		indented, _ := json.MarshalIndent((*plain)(n), "", "\t")
		if md, err := n.Obsidian(nil, note.ObsidianOptions{}); err != nil || !bytes.Contains(md, append([]byte("```json\n"), indented...)) {
			t.Errorf("%s: %v\nfile %s\nwant in it %s", name, err, md, indented)
		}
	}
	check("empty")
	n.Elements = append(n.Elements, stroke(t), box(t, "b1", 6))
	n.Kobodraw.Deleted = map[string]int64{"s0": 7}
	check("two elements")
	n.Elements[0].X = math.Inf(1)
	if b, err := n.Encode(); err == nil {
		t.Errorf("a number that is none was written: %s", b)
	}
}
