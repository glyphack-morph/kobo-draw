package note_test

import (
	"strings"
	"testing"

	"kobodraw/internal/note"
)

const imageDoc = `{"type":"excalidraw","elements":[` +
	`{"id":"i1","type":"image","x":1,"y":2,"width":30,"height":20,"fileId":"f1","locked":true,"updated":5}],` +
	`"files":{"f1":{"mimeType":"image/png","id":"f1","dataURL":"data:image/png;base64,AAAA","created":1794390000123.0},` +
	`"../bad":{"mimeType":"image/png"},"f2":"not an object"},` +
	`"kobodraw":{"format":2,"id":"` + noteID + `","updated":10}}`

func TestImageElementAndFilesDecode(t *testing.T) {
	n, err := note.Decode([]byte(imageDoc))
	if err != nil {
		t.Fatal(err)
	}
	el := n.Elements[0]
	if el.FileID != "f1" || el.Status != "saved" || el.Scale != [2]float64{1, 1} || !el.Locked || el.StrokeColor != "transparent" {
		t.Errorf("image element %+v", el)
	}
	if len(n.Files) != 1 || n.Files["f1"].Created != 1794390000123 || n.Files["f1"].MimeType != "image/png" {
		t.Errorf("files %+v", n.Files)
	}
	b, _ := n.Encode()
	if strings.Contains(string(b), "dataURL") || !strings.Contains(string(b), `"files":{"f1":{"mimeType":"image/png","id":"f1","created":1794390000123}}`) {
		t.Errorf("stored document %s", b)
	}
	if !strings.Contains(string(b), `"status":"saved","fileId":"f1","scale":[1,1],"crop":null`) {
		t.Errorf("image fields %s", b)
	}
	if ids := n.FileIDs(); len(ids) != 1 || ids[0] != "f1" {
		t.Errorf("file ids %v", ids)
	}
	for _, bad := range []string{
		`{"type":"excalidraw","elements":[{"id":"i1","type":"image","width":3,"height":2}],"kobodraw":{"format":2,"id":"a"}}`,
		`{"type":"excalidraw","elements":[{"id":"i1","type":"image","fileId":"a/b","width":3,"height":2}],"kobodraw":{"format":2,"id":"a"}}`,
		`{"type":"excalidraw","elements":[{"id":"i1","type":"image","fileId":"f","width":0,"height":2}],"kobodraw":{"format":2,"id":"a"}}`,
	} {
		if _, err := note.Decode([]byte(bad)); err == nil {
			t.Errorf("accepted %s", bad)
		}
	}
	if _, err := note.Decode([]byte(`{"type":"excalidraw","files":null,"kobodraw":{"format":2,"id":"a"}}`)); err != nil {
		t.Errorf("files null: %v", err)
	}
}

func TestMergeKeepsFilesOfBothSides(t *testing.T) {
	n, err := note.Decode([]byte(imageDoc))
	if err != nil {
		t.Fatal(err)
	}
	// A tablet without picture support sends the element back with an
	// empty files map.
	old := n.Clone()
	old.Files = nil
	old.Kobodraw.Updated = 20
	res, err := n.Merge(old)
	if err != nil {
		t.Fatal(err)
	}
	if len(n.Files) != 1 || res.Diverged {
		t.Errorf("files after merge %+v, %+v", n.Files, res)
	}
	more := n.Clone()
	more.Files["f9"] = note.FileMeta{MimeType: "image/jpeg", ID: "f9"}
	if res, _ := n.Merge(more); !res.Changed || len(n.Files) != 2 {
		t.Errorf("new file not merged: %+v %+v", res, n.Files)
	}
}

func TestSameDrawingSeesImageChanges(t *testing.T) {
	n, _ := note.Decode([]byte(imageDoc))
	o := n.Clone()
	if !n.SameDrawing(o) {
		t.Fatal("copy differs")
	}
	o.Elements[0].FileID = "f2"
	if n.SameDrawing(o) {
		t.Fatal("another file id draws the same")
	}
}
