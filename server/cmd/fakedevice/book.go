package main

import (
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"fmt"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// fakeBook returns the book the fake tablet names with -book: the title and
// authors given, a path on the Kobo made from the title and an id made from
// that path.
func fakeBook(title string, authors []string) *note.Book {
	file := "/mnt/onboard/Books/" + title + ".epub"
	sum := sha1.Sum([]byte(file))
	return &note.Book{Title: title, Authors: authors, File: file, ID: hex.EncodeToString(sum[:8])}
}

// bookRef gives an element a position in the book in its customData, as
// the tablet marks where in the book a note was written. Without a book the
// element is returned as it is. The live add message does not carry
// customData for shapes and text; the snapshot that follows does.
func (d *device) bookRef(el excalidraw.Element, page int) excalidraw.Element {
	if d.book == nil {
		return el
	}
	ref, _ := json.Marshal(map[string]any{"kobodraw": true, "kobodraw_ref": map[string]any{
		"page": page, "pos0": fmt.Sprintf("/body/DocFragment[%d]/body/p[1]/text().0", page)}})
	el.CustomData = ref
	return el
}
