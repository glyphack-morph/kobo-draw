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
		"\nbook: \"[[Dune Messiah]]\"\nauthor:\n  - \"[[Frank Herbert]]\"\n  - \"[[Ann Other]]\"\nlink: \"" + bookLink + "\"\ncreated: 2025-12-08T10:14\nupdated: 2025-12-08T11:02\nsource: kobo-draw\nkobodraw-id: " + noteID + "\n---\n",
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
	if !bytes.Contains(again, []byte("\nlink: \""+bookLink+"\"\n")) {
		t.Errorf("a note without a book touched link:\n%s", again)
	}
	// Changed in Obsidian, link is the hub's again at the next write; with
	// no link in the book it is the owner's.
	prev, _ = excalidraw.ParseObsidian([]byte(strings.Replace(string(md), "link: \""+bookLink+"\"", "link: mine", 1)))
	n.Kobodraw.Book = decodeBookNote(t).Kobodraw.Book
	if back, _ := n.Obsidian(prev, note.ObsidianOptions{Location: ams}); !bytes.Contains(back, []byte("\nlink: \""+bookLink+"\"\n")) ||
		bytes.Contains(back, []byte("mine")) {
		t.Errorf("link was not written again:\n%s", back)
	}
	n.Kobodraw.Book.Link = ""
	if kept, _ := n.Obsidian(prev, note.ObsidianOptions{Location: ams}); !bytes.Contains(kept, []byte("\nlink: mine\n")) {
		t.Errorf("a book without a link touched link:\n%s", kept)
	}
	if fresh, _ := n.Obsidian(nil, note.ObsidianOptions{Location: ams}); bytes.Contains(fresh, []byte("\nlink:")) {
		t.Errorf("a book without a link got the property:\n%s", fresh)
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
