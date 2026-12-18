package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"

	"kobodraw/internal/hub"
)

func TestFakeTabletSendsBook(t *testing.T) {
	export := t.TempDir()
	h, d := startPairedWith(t, hub.Config{ExportDir: export, Obsidian: true, Quiet: 50 * time.Millisecond},
		fakeBook("Dune", []string{"Frank Herbert"}))
	if err := d.add(d.bookRef(d.text("#1e1e1e", 10, 10, 20, "margin note"), 7)); err != nil {
		t.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		t.Fatal(err)
	}
	// The note is the book's own note: it shows in the book's one file,
	// named after it.
	path := filepath.Join(export, "Pictures.excalidraw.md")
	want := [][]byte{[]byte("\nbook: \"[[Dune]]\"\nauthor:\n  - \"[[Frank Herbert]]\"\n"), []byte("\n[[Dune]]\n"),
		[]byte(`"kobodraw_ref":{`), []byte(`"pos0":"/body/DocFragment[7]/body/p[1]/text().0"`), []byte("\nkobodraw-id: book-")}
	deadline := time.Now().Add(5 * time.Second)
	for {
		md, _ := os.ReadFile(path)
		missing := 0
		for _, w := range want {
			if !bytes.Contains(md, w) {
				missing++
			}
		}
		if missing == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("Obsidian file of the book:\n%s", md)
		}
		time.Sleep(20 * time.Millisecond)
	}
	doc := get(t, h, "/api/notes/"+d.note.ID()+".excalidraw")
	if !bytes.Contains(doc, []byte(`"book":{"title":"Dune","authors":["Frank Herbert"],"file":"/mnt/onboard/Books/Dune.epub","id":"`)) {
		t.Errorf(".excalidraw export without the book: %.400s", doc)
	}
}
