package excalidraw

import (
	"encoding/json"
	"strings"
	"testing"
)

func fieldsOf(t *testing.T, el Element) map[string]string {
	t.Helper()
	b, err := json.Marshal(el)
	if err != nil {
		t.Fatal(err)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(b, &raw); err != nil {
		t.Fatalf("%v: %s", err, b)
	}
	out := map[string]string{}
	for k, v := range raw {
		out[k] = string(v)
	}
	return out
}

func TestUnknownFieldsAndTypesAreKept(t *testing.T) {
	el := decode(t, `{"id":"p","type":"freedraw","points":[[0,0],[1,1]],"strokeOptions":{"variability":"constant","streamline":0.25},"rotation":1.50}`)
	if err := el.Validate(); err != nil {
		t.Fatal(err)
	}
	if f := fieldsOf(t, el); f["strokeOptions"] != `{"variability":"constant","streamline":0.25}` || f["rotation"] != "1.50" || f["points"] != "[[0,0],[1,1]]" {
		t.Errorf("fields %v", f)
	}
	web := decode(t, `{"id":"w","type":"embeddable","width":3,"height":4,"link":"https://example.com","validated":null,"points":"odd"}`)
	if err := web.Validate(); err != nil {
		t.Fatal(err)
	}
	if f := fieldsOf(t, web); f["type"] != `"embeddable"` || f["validated"] != "null" || f["points"] != `"odd"` || f["link"] != `"https://example.com"` {
		t.Errorf("fields %v", f)
	}
	if svg := web.svg(); svg != "" {
		t.Errorf("drawn: %s", svg)
	}
	// What the Obsidian plugin works out from the note's text is not.
	text := decode(t, `{"id":"t","type":"text","text":"a","rawText":"[[a]]","hasTextLink":true}`)
	if text.Extra != nil || strings.Contains(fieldsOf(t, text)["text"], "[[") {
		t.Errorf("extra %v", text.Extra)
	}
}

func TestExtraChanged(t *testing.T) {
	line := `{"id":"l","type":"line","points":[[0,0],[1,1]]`
	web := `{"id":"w","type":"embeddable"`
	for _, c := range []struct {
		name, a, b      string
		changed, prints bool
	}{
		{"same", line + `,"o":{"a":1,"b":2}}`, line + `,"o":{"b":2, "a":1}}`, false, true},
		{"other value", line + `,"polygon":true}`, line + `,"polygon":false}`, true, true},
		{"one lacks it", line + `,"polygon":true}`, line + `}`, false, true},
		{"unknown type, same", web + `,"o":{"a":1,"b":2}}`, web + `,"o":{"b":2, "a":1}}`, false, true},
		{"unknown type, other value", web + `,"v":1}`, web + `,"v":2}`, true, false},
		{"unknown type, one lacks it", web + `,"v":1}`, web + `}`, true, false},
	} {
		a, b := decode(t, c.a), decode(t, c.b)
		if a.ExtraChanged(b) != c.changed || b.ExtraChanged(a) != c.changed || a.SameDrawing(b) == c.changed {
			t.Errorf("%s: changed %v %v, same drawing %v", c.name, a.ExtraChanged(b), b.ExtraChanged(a), a.SameDrawing(b))
		}
		if (a.Fingerprint() == b.Fingerprint()) != c.prints {
			t.Errorf("%s: same fingerprint %v", c.name, !c.prints)
		}
	}
}

func TestAddExtra(t *testing.T) {
	a := decode(t, `{"id":"l","type":"line","points":[[0,0],[1,1]],"polygon":true}`)
	b := decode(t, `{"id":"l","type":"line","points":[[0,0],[1,1]],"polygon":false,"more":1}`)
	copied := a
	if !a.AddExtra(b) || string(a.Extra["polygon"]) != "true" || string(a.Extra["more"]) != "1" {
		t.Errorf("extra %v", a.Extra)
	}
	if len(copied.Extra) != 1 || len(b.Extra) != 2 {
		t.Errorf("changed a copy: %v %v", copied.Extra, b.Extra)
	}
	if a.AddExtra(b) {
		t.Error("added twice")
	}
	arrow := decode(t, `{"id":"l","type":"arrow","points":[[0,0],[1,1]]}`)
	if arrow.AddExtra(b) {
		t.Error("added the fields of another type")
	}
}
