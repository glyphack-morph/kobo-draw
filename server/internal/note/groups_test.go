package note_test

import (
	"slices"
	"strings"
	"testing"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// The tablet puts strokes written into a box in the box's group: the begin
// line carries groupIds, and the box gets them in an update. Both must
// survive the wire, the stored note, its file and a merge.
func TestGroupIdsSurvive(t *testing.T) {
	lines := []string{
		`{"t":"add","note":"` + noteID + `","el":{"id":"r1","type":"rectangle","x":0,"y":0,"width":100,"height":50,"strokeWidth":2,"updated":1}}`,
		`{"t":"begin","note":"` + noteID + `","el":{"id":"s1","type":"freedraw","x":10,"y":10,"strokeWidth":0.36,"points":[[0,0]],"pressures":[0.5],"groupIds":["g1"],"updated":2}}`,
		`{"t":"pts","note":"` + noteID + `","id":"s1","points":[[5,5]],"pressures":[0.5]}`,
		`{"t":"update","note":"` + noteID + `","el":{"id":"r1","type":"rectangle","x":0,"y":0,"width":100,"height":50,"strokeWidth":2,"groupIds":["g1"],"updated":3}}`,
		`{"t":"end","note":"` + noteID + `","id":"s1"}`,
	}
	n := note.New(noteID, "test", 100)
	for _, line := range lines {
		m, err := protocol.Parse([]byte(line))
		if err != nil {
			t.Fatal(err)
		}
		apply(t, n, m.(note.Event))
	}
	for _, id := range []string{"r1", "s1"} {
		el, ok := n.Element(id)
		if !ok || !slices.Equal(el.GroupIDs, []string{"g1"}) {
			t.Fatalf("%s groupIds = %v", id, el.GroupIDs)
		}
	}
	if el, _ := n.Element("s1"); el.StrokeWidth != 0.36 {
		t.Errorf("stroke width = %v, want 0.36", el.StrokeWidth)
	}
	b, err := n.Encode()
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Count(string(b), `"groupIds":["g1"]`); got != 2 {
		t.Errorf("encoded note holds %d grouped elements, want 2", got)
	}
	back, err := note.Decode(b)
	if err != nil {
		t.Fatal(err)
	}
	other := note.New(noteID, "test", 100)
	if _, err := other.Merge(back); err != nil {
		t.Fatal(err)
	}
	if el, ok := other.Element("s1"); !ok || !slices.Equal(el.GroupIDs, []string{"g1"}) {
		t.Errorf("merged stroke groupIds = %v", el.GroupIDs)
	}
}
