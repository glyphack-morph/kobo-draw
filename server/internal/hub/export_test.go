package hub

import (
	"os"
	"path/filepath"
	"testing"

	"kobodraw/internal/note"
)

func TestSafeName(t *testing.T) {
	cases := map[string]string{
		"Meeting notes":    "Meeting notes",
		"a/b:c*d?":         "a-b-c-d-",
		"  .hidden. ":      "hidden",
		"":                 "Untitled",
		"line\nbreak\ttab": "line break tab",
		`<x>|"y"\z`:        "-x---y--z",
		"Ünïcödé ✏️ notes": "Ünïcödé ✏️ notes",
	}
	for in, want := range cases {
		if got := SafeName(in); got != want {
			t.Errorf("SafeName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestNamerCollisions(t *testing.T) {
	nm := newNamer()
	if base, _ := nm.Assign("id1", "Notes"); base != "Notes" {
		t.Errorf("first: %q", base)
	}
	if base, _ := nm.Assign("id2", "notes"); base != "notes (id2)" {
		t.Errorf("same name other case: %q", base)
	}
	if base, prev := nm.Assign("id1", "Notes"); base != "Notes" || prev != "" {
		t.Errorf("repeat: %q %q", base, prev)
	}
	if base, prev := nm.Assign("id1", "Renamed"); base != "Renamed" || prev != "Notes" {
		t.Errorf("rename: %q %q", base, prev)
	}
	if base, _ := nm.Assign("id3", "Notes"); base != "Notes" {
		t.Errorf("freed name not reused: %q", base)
	}
	if base, prev := nm.Assign("id2", "notes"); base != "notes (id2)" || prev != "" {
		t.Errorf("suffixed name changed: %q %q", base, prev)
	}
}

func encoded(t *testing.T, n *note.Note) []byte {
	t.Helper()
	b, err := n.Encode()
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestExporterWritesAndRenames(t *testing.T) {
	dir := t.TempDir()
	ex, err := newExporter(dir, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	a := note.New("a1", "Same", 1)
	b := note.New("b2", "Same", 2)
	ex.Reserve([]*note.Note{b, a})
	pa, _ := ex.Export(a, encoded(t, a))
	pb, _ := ex.Export(b, encoded(t, b))
	if filepath.Base(pa) != "Same.excalidraw" || filepath.Base(pb) != "Same (b2).excalidraw" {
		t.Errorf("paths %s %s", pa, pb)
	}
	stored, _ := a.Encode()
	got, _ := os.ReadFile(pa)
	if string(got) != string(stored) {
		t.Error("export is not byte for byte the stored document")
	}
	a.Rename("Other")
	pa2, err := ex.Export(a, encoded(t, a))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(pa); !os.IsNotExist(err) {
		t.Error("old export file was not removed after rename")
	}
	if filepath.Base(pa2) != "Other.excalidraw" {
		t.Errorf("renamed path %s", pa2)
	}
}

func TestExporterObsidian(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	board := note.New("a1", "Board", 1)
	p, err := ex.Export(board, encoded(t, board))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	if filepath.Base(p) != "Board.excalidraw.md" || len(b) == 0 || string(b[:4]) != "---\n" {
		t.Errorf("obsidian export %s: %.40q", p, b)
	}
}
