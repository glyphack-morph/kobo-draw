package note_test

import (
	"bytes"
	"encoding/json"
	"reflect"
	"strings"
	"testing"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// bookNote is a note document as the tablet sends it for a note written in
// a book, with a stroke that points into the book through customData.
const bookNote = `{"type":"excalidraw","version":2,"source":"kobo-draw","elements":[
{"id":"s1","type":"freedraw","x":1,"y":2,"strokeColor":"#1e1e1e","strokeWidth":2,"updated":1000,"points":[[0,0],[3,4]],"pressures":[0.5,0.5],
 "customData":{"kobodraw":true,"kobodraw_ref":{"page":12,"pos0":"/body/DocFragment[3]/body/p[4]/text().17","big":12345678901234567890}}}],
"appState":{"name":"Margins","viewBackgroundColor":"#ffffff","gridSize":null,"scrollX":0,"scrollY":0,"zoom":{"value":1}},"files":{},
"kobodraw":{"format":2,"id":"` + noteID + `","created":1765185240,"updated":1765188120,"device":"kobo",
 "book":{"title":"Dune: Messiah","authors":["Frank Herbert","Ann Other"],"file":"/mnt/onboard/Books/Dune Messiah.epub","id":"b-42","link":"` + bookLink + `"}}}`

const bookLink = "https://example.org/dune/a?x=1&y=2,3#part"

func decodeBookNote(t *testing.T) *note.Note {
	t.Helper()
	n, err := note.Decode([]byte(bookNote))
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func TestBookSurvivesStorageAndSnapshots(t *testing.T) {
	n := decodeBookNote(t)
	want := note.Book{Title: "Dune: Messiah", Authors: []string{"Frank Herbert", "Ann Other"},
		File: "/mnt/onboard/Books/Dune Messiah.epub", ID: "b-42", Link: bookLink}
	if n.Kobodraw.Book == nil || !reflect.DeepEqual(*n.Kobodraw.Book, want) {
		t.Fatalf("book %+v", n.Kobodraw.Book)
	}
	stored, err := n.Encode()
	if err != nil {
		t.Fatal(err)
	}
	back, err := note.Decode(stored)
	if err != nil || !back.Kobodraw.Equal(n.Kobodraw) {
		t.Fatalf("stored and read back: %v %+v", err, back.Kobodraw.Book)
	}
	withFiles, _ := n.EncodeWithFiles(nil)
	if !bytes.Contains(withFiles, []byte(`"book":{"title":"Dune: Messiah","authors":["Frank Herbert","Ann Other"],"file":"/mnt/onboard/Books/Dune Messiah.epub","id":"b-42","link":"`+strings.ReplaceAll(bookLink, "&", `\u0026`)+`"}`)) {
		t.Errorf(".excalidraw export misses the book: %s", withFiles)
	}
	c := n.Clone()
	c.Kobodraw.Book.Authors[0] = "changed"
	if n.Kobodraw.Book.Authors[0] != "Frank Herbert" {
		t.Error("clone shares the authors")
	}
	if c.Kobodraw.Equal(n.Kobodraw) {
		t.Error("Equal ignores the book")
	}

	msg, err := protocol.Parse([]byte(`{"t":"note","note":` + bookNote + `}`))
	if err != nil {
		t.Fatal(err)
	}
	if snap, ok := msg.(protocol.Snapshot); !ok || snap.Note.Kobodraw.Book == nil || snap.Note.Kobodraw.Book.Title != "Dune: Messiah" {
		t.Errorf("snapshot message lost the book: %#v", msg)
	}

	old := note.New(noteID, "Margins", 1765185240)
	if _, err := old.Merge(n); err != nil {
		t.Fatal(err)
	}
	if old.Kobodraw.Book == nil || old.Kobodraw.Book.Title != "Dune: Messiah" {
		t.Errorf("merge of a newer snapshot lost the book: %+v", old.Kobodraw.Book)
	}
	older := decodeBookNote(t)
	older.Kobodraw.Updated, older.Kobodraw.Book = 1, nil
	if _, err := n.Merge(older); err != nil {
		t.Fatal(err)
	}
	if n.Kobodraw.Book == nil {
		t.Error("merge of an older snapshot without a book dropped the note's book")
	}
	// The link is the tablet's alone: an older copy still brings it, and
	// one without it (an older tablet's) takes none away.
	older = decodeBookNote(t)
	older.Kobodraw.Updated, n.Kobodraw.Book.Link = 1, ""
	if m, err := n.Merge(older); err != nil || !m.Changed || n.Kobodraw.Book.Link != bookLink {
		t.Errorf("an older snapshot with the link: %v %+v %+v", err, m, n.Kobodraw.Book)
	}
	older.Kobodraw.Book.Link = ""
	if m, err := n.Merge(older); err != nil || m.Changed || n.Kobodraw.Book.Link != bookLink {
		t.Errorf("an older snapshot without the link: %v %+v %+v", err, m, n.Kobodraw.Book)
	}
}

func TestBookIsReadLeniently(t *testing.T) {
	cases := map[string]*note.Book{
		`null`:                           nil,
		`"x"`:                            nil,
		`[]`:                             nil,
		`{}`:                             nil,
		`{"title":"  T  ","authors":{}}`: {Title: "T"},
		`{"title":"T","authors":"Solo"}`: {Title: "T", Authors: []string{"Solo"}},
		`{"title":"T","authors":["A",3,null,"  ","B"],"id":7}`:                 {Title: "T", Authors: []string{"A", "B"}},
		`{"title":"T","link":"  http://a.b/c "}`:                               {Title: "T", Link: "http://a.b/c"},
		`{"title":"T","link":"someapp:https://a.b"}`:                           {Title: "T"},
		`{"title":"T","link":"https://a.b/c d"}`:                               {Title: "T"},
		`{"title":"T","link":null}`:                                            {Title: "T"},
		`{"title":"T","link":""}`:                                              {Title: "T"},
		`{"title":"T","link":"https://"}`:                                      {Title: "T"},
		`{"title":"T","link":"https:///a"}`:                                    {Title: "T"},
		`{"title":"T","link":"9780441172696"}`:                                 {Title: "T"},
		`{"title":"T","link":"https://a.b/\u0001"}`:                            {Title: "T"},
		`{"title":"T","link":["https://a.b"]}`:                                 {Title: "T"},
		`{"title":"T","link":"https://a.b/` + strings.Repeat("x", 2048) + `"}`: {Title: "T"},
		`{"title":5,"file":"/mnt/onboard/x.pdf"}`:                              {File: "/mnt/onboard/x.pdf"},
		`{"title":"` + strings.Repeat("é", 400) + `","authors":null}`:          {Title: strings.Repeat("é", 300)},
	}
	for raw, want := range cases {
		doc := strings.Replace(bookNote, bookNote[strings.Index(bookNote, `"book":`):strings.LastIndex(bookNote, "}}")], `"book":`+raw, 1)
		n, err := note.Decode([]byte(doc))
		if err != nil {
			t.Errorf("%s: note refused: %v", raw, err)
			continue
		}
		if !reflect.DeepEqual(n.Kobodraw.Book, want) {
			t.Errorf("%s: book %+v, want %+v", raw, n.Kobodraw.Book, want)
		}
	}
	n := note.New(noteID, "x", 1)
	n.Kobodraw.Book = &note.Book{Title: "T"}
	b, _ := n.Encode()
	if !bytes.Contains(b, []byte(`"book":{"title":"T","authors":[]}`)) {
		t.Errorf("a book without authors encodes as %s", b)
	}
}

// sameJSON reports whether two JSON texts hold the same values, numbers
// compared by their digits.
func sameJSON(t *testing.T, a, b []byte) bool {
	t.Helper()
	var va, vb any
	da, db := json.NewDecoder(bytes.NewReader(a)), json.NewDecoder(bytes.NewReader(b))
	da.UseNumber()
	db.UseNumber()
	if da.Decode(&va) != nil || db.Decode(&vb) != nil {
		t.Fatalf("not JSON: %s / %s", a, b)
	}
	return reflect.DeepEqual(va, vb)
}

func TestCustomDataIsKeptAsSent(t *testing.T) {
	sent := []byte(`{"kobodraw":true,"kobodraw_ref":{"page":12,"pos0":"/body/DocFragment[3]/body/p[4]/text().17","big":12345678901234567890}}`)
	n := decodeBookNote(t)
	check := func(where string, got json.RawMessage) {
		t.Helper()
		if !sameJSON(t, got, sent) {
			t.Errorf("%s: customData %s", where, got)
		}
	}
	check("decoded", n.Elements[0].CustomData)
	stored, _ := n.Encode()
	back, _ := note.Decode(stored)
	check("stored", back.Elements[0].CustomData)
	m := note.New(noteID, "Margins", 1)
	m.Merge(n)
	check("merged", m.Elements[0].CustomData)
	el := n.Elements[0].Clone()
	el.Updated = 2000
	apply(t, m, protocol.Update{Note: noteID, El: el})
	check("updated", m.Elements[0].CustomData)
}
