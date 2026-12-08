package excalidraw_test

import (
	"bytes"
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"kobodraw/internal/note"
)

var update = flag.Bool("update", false, "rewrite golden files")

func loadPartial(t *testing.T) *note.Note {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "note-partial.json"))
	if err != nil {
		t.Fatal(err)
	}
	n, err := note.Decode(b)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func golden(t *testing.T, name string, got []byte) {
	t.Helper()
	path := filepath.Join("testdata", name)
	if *update {
		if err := os.WriteFile(path, got, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("%v (run go test -update to create it)", err)
	}
	if !bytes.Equal(got, want) {
		t.Errorf("%s differs from golden file; run go test ./internal/excalidraw -update and review the diff", name)
	}
}

func indent(t *testing.T, b []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	if err := json.Indent(&out, b, "", "  "); err != nil {
		t.Fatal(err)
	}
	return append(out.Bytes(), '\n')
}

func TestGoldenExcalidraw(t *testing.T) {
	b, err := loadPartial(t).Encode()
	if err != nil {
		t.Fatal(err)
	}
	golden(t, "note.excalidraw", indent(t, b))
}

func TestGoldenObsidian(t *testing.T) {
	b, err := loadPartial(t).Obsidian(nil, note.ObsidianOptions{DailyLink: true, Location: time.UTC})
	if err != nil {
		t.Fatal(err)
	}
	golden(t, "note.excalidraw.md", b)
}

func TestGoldenSVG(t *testing.T) {
	golden(t, "note.svg", loadPartial(t).SVG(nil))
}

// Field lists from research/mac-route.md: the keys Excalidraw 0.18.1 writes,
// which the current restore code also accepts.
var (
	baseKeys = []string{"angle", "backgroundColor", "boundElements", "fillStyle", "frameId", "groupIds",
		"height", "id", "index", "isDeleted", "link", "locked", "opacity", "roughness", "roundness", "seed",
		"strokeColor", "strokeStyle", "strokeWidth", "type", "updated", "version", "versionNonce", "width", "x", "y"}
	typeKeys = map[string][]string{
		"freedraw":  {"points", "pressures", "simulatePressure", "lastCommittedPoint"},
		"rectangle": {},
		"ellipse":   {},
		"line":      {"points", "lastCommittedPoint", "startBinding", "endBinding", "startArrowhead", "endArrowhead"},
		"arrow":     {"points", "lastCommittedPoint", "startBinding", "endBinding", "startArrowhead", "endArrowhead", "elbowed"},
		"text":      {"text", "originalText", "fontSize", "fontFamily", "textAlign", "verticalAlign", "containerId", "autoResize", "lineHeight"},
	}
)

func TestStoredDocumentHasExcalidrawFields(t *testing.T) {
	b, err := loadPartial(t).Encode()
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Type     string                       `json:"type"`
		Version  int                          `json:"version"`
		Files    json.RawMessage              `json:"files"`
		Elements []map[string]json.RawMessage `json:"elements"`
	}
	if err := json.Unmarshal(b, &doc); err != nil {
		t.Fatal(err)
	}
	if doc.Type != "excalidraw" || doc.Version != 2 || string(doc.Files) != "{}" {
		t.Fatalf("header: type %q version %d files %s", doc.Type, doc.Version, doc.Files)
	}
	for _, el := range doc.Elements {
		var kind string
		json.Unmarshal(el["type"], &kind)
		for _, k := range append(slices.Clone(baseKeys), typeKeys[kind]...) {
			if _, ok := el[k]; !ok {
				t.Errorf("%s element misses %q", kind, k)
			}
		}
		for _, banned := range []string{"strokeOptions"} {
			if _, ok := el[banned]; ok {
				t.Errorf("%s element has %q", kind, banned)
			}
		}
		if string(el["isDeleted"]) != "false" {
			t.Errorf("%s element isDeleted = %s", kind, el["isDeleted"])
		}
		if kind == "text" && (string(el["width"]) == "0" || string(el["height"]) == "0") {
			t.Errorf("text element has zero size")
		}
	}
}
