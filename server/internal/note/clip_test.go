package note

import (
	"encoding/json"
	"strings"
	"testing"

	"kobodraw/internal/excalidraw"
)

func TestClipKeepsSelectionTextsAndInsideRefs(t *testing.T) {
	n := New("n1", "Plan", 1)
	add := func(kind excalidraw.Kind, id string, change func(*excalidraw.Element)) {
		el := excalidraw.Defaults(kind)
		el.ID, el.Width, el.Height = id, 10, 10
		if kind == excalidraw.Arrow || kind == excalidraw.Freedraw {
			el.Points = []excalidraw.Point{{0, 0}, {10, 0}}
			el.Pressures = []float64{0.5, 0.5}
		}
		if kind == excalidraw.Text {
			el.Text = "hi"
		}
		if kind == excalidraw.Image {
			el.FileID = "f1"
		}
		if change != nil {
			change(&el)
		}
		el.Normalize()
		if err := n.Put(el); err != nil {
			t.Fatal(err)
		}
	}
	add(excalidraw.Rectangle, "r1", func(e *excalidraw.Element) {
		e.BoundElements = json.RawMessage(`[{"id":"t1","type":"text"},{"id":"a1","type":"arrow"},{"id":"a2","type":"arrow"}]`)
	})
	add(excalidraw.Text, "t1", func(e *excalidraw.Element) { c := "r1"; e.ContainerID = &c })
	add(excalidraw.Arrow, "a1", func(e *excalidraw.Element) {
		e.StartBinding = json.RawMessage(`{"elementId":"r1","focus":0,"gap":1}`)
		e.EndBinding = json.RawMessage(`{"elementId":"x9","focus":0,"gap":1}`)
	})
	add(excalidraw.Arrow, "a2", nil)
	add(excalidraw.Image, "i1", nil)
	add(excalidraw.Image, "i2", func(e *excalidraw.Element) { e.FileID = "f2" })
	n.Files = Files{"f1": {MimeType: "image/png", ID: "f1"}, "f2": {MimeType: "image/png", ID: "f2"}}

	c := n.Clip([]string{"a1", "r1", "i1", "unknown"})
	var ids []string
	for _, el := range c.Elements {
		ids = append(ids, el.ID)
	}
	if strings.Join(ids, ",") != "r1,t1,a1,i1" {
		t.Fatalf("elements %v", ids)
	}
	if got := string(c.Elements[0].BoundElements); got != `[{"id":"t1","type":"text"},{"id":"a1","type":"arrow"}]` {
		t.Errorf("bound elements %s", got)
	}
	if c.Elements[2].EndBinding != nil || len(c.Elements[2].StartBinding) == 0 {
		t.Errorf("bindings %s %s", c.Elements[2].StartBinding, c.Elements[2].EndBinding)
	}
	if len(c.Files) != 1 || c.Files["f1"].ID != "f1" {
		t.Errorf("files %v", c.Files)
	}
	if len(n.Elements) != 6 || string(n.Elements[0].BoundElements) == string(c.Elements[0].BoundElements) {
		t.Error("the clip changed the note")
	}
	b, err := c.EncodeClip(map[string]FileData{"f1": {MimeType: "image/png", ID: "f1", DataURL: "data:image/png;base64,AA"}})
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]json.RawMessage
	if err := json.Unmarshal(b, &doc); err != nil {
		t.Fatal(err)
	}
	if _, ok := doc["kobodraw"]; ok {
		t.Error("kobodraw block in a clip")
	}
	if !strings.Contains(string(doc["files"]), "data:image/png;base64,AA") || !strings.Contains(string(doc["appState"]), `"#ffffff"`) {
		t.Errorf("document %s", b)
	}
	if len(n.Clip([]string{"nope"}).Elements) != 0 {
		t.Error("unknown ids gave elements")
	}
}
