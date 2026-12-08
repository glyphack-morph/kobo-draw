package note_test

import (
	"bytes"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

func TestObsidianFileOfABookNote(t *testing.T) {
	ams, _ := time.LoadLocation("Europe/Amsterdam")
	if ams == nil {
		ams = time.FixedZone("CET", 3600)
	}
	n := decodeBookNote(t)
	md, err := n.Obsidian(nil, note.ObsidianOptions{DailyLink: true, Location: ams})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"\nbook: \"[[Dune Messiah]]\"\nauthor:\n  - \"[[Frank Herbert]]\"\n  - \"[[Ann Other]]\"\ncreated: 2025-12-08T10:14\nupdated: 2025-12-08T11:02\nsource: kobo-draw\nkobodraw-id: " + noteID + "\n---\n",
		"⚠==\n\n[[2025-12-08]]\n[[Dune Messiah]]\n\n# Excalidraw Data\n",
	} {
		if !bytes.Contains(md, []byte(want)) {
			t.Errorf("Obsidian file misses %q:\n%s", want, md)
		}
	}
	md, _ = n.Obsidian(nil, note.ObsidianOptions{Location: ams})
	if bytes.Contains(md, []byte("[[2025-12-08]]")) {
		t.Error("daily link written while turned off")
	}

	prev, err := excalidraw.ParseObsidian([]byte(strings.Replace(string(md), "[[Dune Messiah]]\n\n#", "my notes\n\n#", 1)))
	if err != nil {
		t.Fatal(err)
	}
	n.Kobodraw.Updated += 3600
	n.Kobodraw.Book = nil
	again, _ := n.Obsidian(prev, note.ObsidianOptions{DailyLink: true, Location: ams})
	for _, want := range []string{"updated: 2025-12-08T12:02\n", "book: \"[[Dune Messiah]]\"\n", "⚠==\n\nmy notes\n\n# Excalidraw Data"} {
		if !bytes.Contains(again, []byte(want)) {
			t.Errorf("rewritten file misses %q:\n%s", want, again)
		}
	}
	if bytes.Contains(again, []byte("[[2025-12-08]]")) {
		t.Error("the daily link came back into an existing file")
	}
}

func TestObsidianKeepsCustomData(t *testing.T) {
	md, err := decodeBookNote(t).Obsidian(nil, note.ObsidianOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(md, []byte(`"big": 12345678901234567890`)) || !bytes.Contains(md, []byte(`"pos0": "/body/DocFragment[3]/body/p[4]/text().17"`)) {
		t.Errorf("Obsidian scene changed customData:\n%s", md)
	}
}
