package excalidraw

import (
	"encoding/json"
	"strings"
	"testing"
)

func decode(t *testing.T, s string) Element {
	t.Helper()
	var el Element
	if err := json.Unmarshal([]byte(s), &el); err != nil {
		t.Fatal(err)
	}
	return el
}

func TestDecodeFillsTypeDefaults(t *testing.T) {
	rect := decode(t, `{"id":"r1","type":"rectangle","x":1,"y":2,"width":3,"height":4,"strokeColor":"#1e1e1e","strokeWidth":2,"updated":5}`)
	if rect.Roughness != 1 || rect.Roundness == nil || rect.Roundness.Type != 3 {
		t.Errorf("rectangle roughness %v roundness %+v", rect.Roughness, rect.Roundness)
	}
	ell := decode(t, `{"id":"e1","type":"ellipse","width":3,"height":4,"strokeWidth":2}`)
	if ell.Roughness != 1 || ell.Roundness != nil {
		t.Errorf("ellipse roughness %v roundness %+v", ell.Roughness, ell.Roundness)
	}
	dia := decode(t, `{"id":"d1","type":"diamond","width":3,"height":4,"strokeWidth":2}`)
	if dia.Roughness != 1 || dia.Roundness == nil || dia.Roundness.Type != 2 {
		t.Errorf("diamond roughness %v roundness %+v", dia.Roughness, dia.Roundness)
	}
	arrow := decode(t, `{"id":"a1","type":"arrow","points":[[0,0],[-30,40]],"strokeWidth":2}`)
	if arrow.EndArrowhead == nil || *arrow.EndArrowhead != "arrow" || arrow.StartArrowhead != nil {
		t.Errorf("arrow heads %v %v", arrow.StartArrowhead, arrow.EndArrowhead)
	}
	if arrow.Width != 30 || arrow.Height != 40 || arrow.Roundness.Type != 2 {
		t.Errorf("arrow size %vx%v roundness %+v", arrow.Width, arrow.Height, arrow.Roundness)
	}
	line := decode(t, `{"id":"l1","type":"line","points":[[0,0],[10,0]],"strokeWidth":1}`)
	if line.EndArrowhead != nil {
		t.Errorf("line endArrowhead %v", *line.EndArrowhead)
	}
	if string(rect.CustomData) != `{"kobodraw":true}` || string(rect.BoundElements) != "null" {
		t.Errorf("customData %s boundElements %s", rect.CustomData, rect.BoundElements)
	}
}

func TestDecodeKeepsSentFields(t *testing.T) {
	el := decode(t, `{"id":"r1","type":"rectangle","width":3,"height":4,"strokeWidth":2,"roughness":0,"roundness":null,"seed":42,"customData":{"x":1}}`)
	if el.Roughness != 0 || el.Roundness != nil || el.Seed != 42 || string(el.CustomData) != `{"x":1}` {
		t.Errorf("sent fields not kept: %+v", el)
	}
}

func TestFreedrawNormalize(t *testing.T) {
	el := decode(t, `{"id":"s1","type":"freedraw","x":5,"y":5,"strokeWidth":2,"points":[[0,0],[10,-4],[3,8]],"pressures":[0.2]}`)
	if el.Width != 10 || el.Height != 12 {
		t.Errorf("size %vx%v, want 10x12", el.Width, el.Height)
	}
	if len(el.Pressures) != 3 || el.Pressures[2] != 0.2 {
		t.Errorf("pressures %v", el.Pressures)
	}
	dot := decode(t, `{"id":"s2","type":"freedraw","strokeWidth":2,"points":[[0,0]],"pressures":[0.7]}`)
	if len(dot.Points) != 2 || len(dot.Pressures) != 2 {
		t.Errorf("one point stroke not doubled: %v %v", dot.Points, dot.Pressures)
	}
}

func TestTextNormalize(t *testing.T) {
	el := decode(t, `{"id":"t1","type":"text","text":"ab\nabcd","fontSize":10}`)
	if el.OriginalText != "ab\nabcd" || el.FontFamily != 5 || el.LineHeight != 1.25 {
		t.Errorf("text defaults: %+v", el)
	}
	if el.Width != 24 || el.Height != 25 {
		t.Errorf("text size %vx%v, want 24x25", el.Width, el.Height)
	}
}

func TestValidate(t *testing.T) {
	cases := map[string]string{
		"bad id":        `{"id":"a b","type":"rectangle","width":1,"height":1}`,
		"unknown type":  `{"id":"x","type":"magicframe","width":1,"height":1}`,
		"zero rect":     `{"id":"x","type":"rectangle","width":0,"height":1}`,
		"one point":     `{"id":"x","type":"line","points":[[0,0]]}`,
		"bad pressure":  `{"id":"x","type":"freedraw","points":[[0,0]],"pressures":[1.5]}`,
		"no points":     `{"id":"x","type":"freedraw","points":[]}`,
		"no text size":  `{"id":"x","type":"text","text":"a","fontSize":0}`,
		"no stroke wid": `{"id":"x","type":"rectangle","width":1,"height":1,"strokeWidth":0}`,
	}
	for name, s := range cases {
		el := decode(t, s)
		if err := el.Validate(); err == nil {
			t.Errorf("%s: no error", name)
		}
	}
}

func TestFrameNameSurvivesElementAndOwnedJSON(t *testing.T) {
	name := "Budget"
	el := Defaults(Frame)
	el.ID, el.X, el.Y, el.Width, el.Height, el.Name = "f1", 10, 20, 0, 0, &name
	if err := el.Validate(); err != nil {
		t.Fatalf("empty frame rejected: %v", err)
	}
	full, err := json.Marshal(el)
	if err != nil {
		t.Fatal(err)
	}
	back := decode(t, string(full))
	if back.Type != Frame || back.Name == nil || *back.Name != name {
		t.Fatalf("element round trip lost frame name: %s", full)
	}
	var fullFields map[string]any
	json.Unmarshal(full, &fullFields)
	if fullFields["name"] != name {
		t.Errorf("frame JSON name %v: %s", fullFields["name"], full)
	}

	owned, err := json.Marshal(Owned{El: el})
	if err != nil {
		t.Fatal(err)
	}
	ownedBack := decode(t, string(owned))
	if ownedBack.Name == nil || *ownedBack.Name != name {
		t.Errorf("owned frame round trip lost name: %s", owned)
	}
	var ownedFields map[string]any
	json.Unmarshal(owned, &ownedFields)
	if len(ownedFields) != 10 || ownedFields["name"] != name {
		t.Errorf("owned frame fields %v: %s", ownedFields, owned)
	}
}

func TestMarshalOmitsOtherTypeFields(t *testing.T) {
	b, _ := json.Marshal(Defaults(Rectangle))
	var m map[string]any
	json.Unmarshal(b, &m)
	for _, k := range []string{"points", "text", "lastCommittedPoint", "elbowed"} {
		if _, ok := m[k]; ok {
			t.Errorf("rectangle has %q", k)
		}
	}
}

func TestBlockID(t *testing.T) {
	if got := BlockID("n", "abcdefgh"); got != "abcdefgh" {
		t.Errorf("8 char id changed to %q", got)
	}
	a, b := BlockID("n", "t1"), BlockID("n", "t2")
	if len(a) != 8 || a == b || a != BlockID("n", "t1") {
		t.Errorf("block ids %q %q", a, b)
	}
}

func TestOwnedHasOnlyDeviceFields(t *testing.T) {
	el := Defaults(Freedraw)
	el.ID, el.Points, el.Pressures = "s1", []Point{{0, 0}, {1, 1}}, []float64{0.5, 0.5}
	el.Normalize()
	b, _ := json.Marshal(Owned{El: el})
	var m map[string]any
	json.Unmarshal(b, &m)
	if _, ok := m["roughness"]; ok {
		t.Errorf("owned freedraw has roughness: %s", b)
	}
	back := decode(t, string(b))
	full, _ := json.Marshal(back)
	want, _ := json.Marshal(el)
	if string(full) != string(want) {
		t.Errorf("owned round trip differs:\n%s\n%s", full, want)
	}
}

func TestUnmarshalAcceptsWholeNumbersWrittenAsFloats(t *testing.T) {
	raw := []byte(`{"id":"s1","type":"freedraw","x":1,"y":2,"width":0,"height":0,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0],[3,4]],"pressures":[0.5,0.5],"simulatePressure":false,"updated":1794242717442.0,"seed":12.0,"version":3.0}`)
	var el Element
	if err := json.Unmarshal(raw, &el); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if el.Updated != 1794242717442 || el.Seed != 12 || el.Version != 3 {
		t.Fatalf("got updated %d seed %d version %d", el.Updated, el.Seed, el.Version)
	}
}

func TestArrowheadsSurviveDecodeAndOwned(t *testing.T) {
	el := decode(t, `{"id":"a1","type":"arrow","x":0,"y":0,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0],[100,0]],"startArrowhead":"triangle","endArrowhead":null}`)
	if el.StartArrowhead == nil || *el.StartArrowhead != "triangle" || el.EndArrowhead != nil {
		t.Fatalf("decoded heads %v %v", el.StartArrowhead, el.EndArrowhead)
	}
	full, _ := json.Marshal(el)
	var m map[string]any
	json.Unmarshal(full, &m)
	if m["startArrowhead"] != "triangle" || m["endArrowhead"] != nil {
		t.Errorf("stored heads %v %v", m["startArrowhead"], m["endArrowhead"])
	}
	if _, ok := m["endArrowhead"]; !ok {
		t.Errorf("stored arrow lost endArrowhead: %s", full)
	}
	owned, _ := json.Marshal(Owned{El: el})
	back := decode(t, string(owned))
	if back.StartArrowhead == nil || *back.StartArrowhead != "triangle" || back.EndArrowhead != nil {
		t.Errorf("owned round trip heads %v %v: %s", back.StartArrowhead, back.EndArrowhead, owned)
	}
	line := decode(t, `{"id":"l1","type":"line","x":0,"y":0,"strokeWidth":2,"points":[[0,0],[1,1]],"endArrowhead":"bar"}`)
	owned, _ = json.Marshal(Owned{El: line})
	if back := decode(t, string(owned)); back.EndArrowhead == nil || *back.EndArrowhead != "bar" {
		t.Errorf("owned line lost its endArrowhead: %s", owned)
	}
}

func TestSVGDrawsEachArrowhead(t *testing.T) {
	el := decode(t, `{"id":"a1","type":"arrow","x":0,"y":0,"strokeColor":"#1e1e1e","strokeWidth":2,"points":[[0,0],[100,0]],"startArrowhead":"dot","endArrowhead":"triangle_outline"}`)
	s := el.svg()
	if !strings.Contains(s, `<circle cx="0.00" cy="0.00" r="7.50" fill="#1e1e1e"/>`) {
		t.Errorf("start dot not drawn as a 15 wide circle: %s", s)
	}
	if !strings.Contains(s, `<polygon points="100.00,0.00 86.41,6.34 86.41,-6.34" fill="#ffffff"/>`) {
		t.Errorf("end triangle_outline not drawn: %s", s)
	}
	none := decode(t, `{"id":"a2","type":"arrow","x":0,"y":0,"strokeWidth":2,"points":[[0,0],[100,0]],"endArrowhead":null}`)
	if s := none.svg(); strings.Count(s, "<poly") != 1 {
		t.Errorf("arrow without heads draws more than its shaft: %s", s)
	}
}
