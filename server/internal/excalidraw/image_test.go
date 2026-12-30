package excalidraw

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestImageOwnedAndSVG(t *testing.T) {
	el := decode(t, `{"id":"i1","type":"image","x":1,"y":2,"width":30,"height":20,"fileId":"f1","locked":true,"customData":{"kobodraw_role":"screen"}}`)
	b, err := json.Marshal(Owned{El: el})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"fileId":"f1"`, `"locked":true`, `"customData":{"kobodraw_role":"screen"}`} {
		if !strings.Contains(string(b), want) {
			t.Errorf("owned form %s misses %s", b, want)
		}
	}
	svg := string(SVG([]Element{el}, map[string]string{"f1": "data:image/png;base64,AA"}))
	if !strings.Contains(svg, `<image x="1.00" y="2.00" width="30.00" height="20.00" preserveAspectRatio="none" href="data:image/png;base64,AA"/>`) {
		t.Errorf("svg %s", svg)
	}
	if svg := string(SVG([]Element{el}, nil)); !strings.Contains(svg, `stroke="#adb5bd"`) {
		t.Errorf("svg without the picture %s", svg)
	}
}

func TestObsidianEmbeddedFiles(t *testing.T) {
	md := string(ObsidianMarkdown(ObsidianPage{Scene: []byte("{}"), Texts: []TextBlock{{ID: "abcdefgh", Text: "hi"}},
		Files: []EmbeddedFile{{ID: "f1", Link: "f1.png"}}}, nil))
	if !strings.Contains(md, "## Text Elements\nhi ^abcdefgh\n\n## Embedded Files\nf1: [[f1.png]]\n\n%%\n## Drawing\n") {
		t.Errorf("markdown:\n%s", md)
	}
	if md := string(ObsidianMarkdown(ObsidianPage{Scene: []byte("{}")}, nil)); strings.Contains(md, "Embedded") {
		t.Errorf("empty Embedded Files section:\n%s", md)
	}
	// A text with the heading of the section does not hide it.
	md = string(ObsidianMarkdown(ObsidianPage{Scene: []byte("{}"), Files: []EmbeddedFile{{ID: "f1", Link: "f1.png"}},
		Texts: []TextBlock{{ID: "abcdefgh", Text: "# Embedded files\nf1: [[other.png]]\n## Embedded Files\nf1: [[other.png]]"}}}, nil))
	f, err := ParseObsidian([]byte(md))
	if err != nil {
		t.Fatal(err)
	}
	if v, _ := f.Embedded("f1"); v != "[[f1.png]]" {
		t.Errorf("the picture's line reads %q", v)
	}
}
