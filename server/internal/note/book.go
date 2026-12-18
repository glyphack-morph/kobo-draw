package note

import (
	"encoding/json"
	"slices"
	"strings"
	"unicode/utf8"

	"kobodraw/internal/excalidraw"
)

// Limits of the book a note names. Longer strings are cut, more authors
// are dropped.
const (
	maxBookTitle  = 300
	maxAuthor     = 200
	maxAuthors    = 16
	maxBookFile   = 1024
	maxBookFileID = 256
	maxLayout     = 200
)

// Book is the book a note was written in, as the tablet names it in the
// kobodraw block: its title, its authors, the path of the book file on the
// tablet and, when the tablet has one, a stable id of that file. Elements
// may point into the book through their customData, which the hub keeps as
// it is.
type Book struct {
	Title   string   `json:"title"`
	Authors []string `json:"authors"`
	File    string   `json:"file,omitempty"`
	ID      string   `json:"id,omitempty"`
}

// MarshalJSON writes authors as a list, [] when there are none.
func (b Book) MarshalJSON() ([]byte, error) {
	type plain Book
	if b.Authors == nil {
		b.Authors = []string{}
	}
	return json.Marshal(plain(b))
}

// decodeBook reads the book object leniently, so a note is never refused
// for its book: a value that is not an object is no book, fields of the
// wrong type are left out, a single author string is a list of one, and an
// empty object for authors (how an empty Lua table may encode) is no
// authors. Strings are trimmed and cut to the limits. A book with neither a
// title nor a file is no book.
func decodeBook(raw json.RawMessage) *Book {
	var fields map[string]json.RawMessage
	if len(raw) == 0 || json.Unmarshal(raw, &fields) != nil || fields == nil {
		return nil
	}
	str := func(key string, limit int) string {
		var s string
		if json.Unmarshal(fields[key], &s) != nil {
			return ""
		}
		return cut(strings.TrimSpace(s), limit)
	}
	b := &Book{Title: str("title", maxBookTitle), File: str("file", maxBookFile), ID: str("id", maxBookFileID)}
	var one string
	var many []json.RawMessage
	switch {
	case json.Unmarshal(fields["authors"], &one) == nil:
		many = []json.RawMessage{fields["authors"]}
	case json.Unmarshal(fields["authors"], &many) != nil:
		many = nil
	}
	for _, a := range many {
		var s string
		if json.Unmarshal(a, &s) != nil {
			continue
		}
		if s = cut(strings.TrimSpace(s), maxAuthor); s != "" && len(b.Authors) < maxAuthors {
			b.Authors = append(b.Authors, s)
		}
	}
	if b.Title == "" && b.File == "" {
		return nil
	}
	return b
}

// cut shortens s to at most limit runes.
func cut(s string, limit int) string {
	if utf8.RuneCountInString(s) <= limit {
		return s
	}
	return string([]rune(s)[:limit])
}

// Page is the page block of a page note: the note holds the notes of page
// N of its book (1-based, as KOReader counts), and the page lies at the
// note rect x 0..W, y 0..H in note units. Of is the number of pages of the
// book when the note was made, 0 when not known. Layout names the text
// layout the page is of in a flowing book (EPUB and the like), where page
// N of one font size is not page N of another; "" in a PDF. The hub keeps
// it as the tablet wrote it. Picture is the file id of the tablet's picture
// of the page, which the note's pictures hold the bytes of without an
// element showing it; "" when there is none (a PDF page, a tablet before
// 0.14.0 book.11). The book canvas shows it under the ink.
type Page struct {
	N       int     `json:"n"`
	W       float64 `json:"w"`
	H       float64 `json:"h"`
	Of      int     `json:"of,omitempty"`
	Layout  string  `json:"layout,omitempty"`
	Picture string  `json:"picture,omitempty"`
}

// decodePage reads the page block leniently: a block without a whole page
// number from 1 or without a positive size is no page block, so the note
// is an ordinary note, by the tablet's rule (Book.page in book.lua). Whole
// numbers may come as 41.0 (see wholeNumber). A broken of is left out, as
// is a layout that is no string or longer than maxLayout bytes and a
// picture that is no valid file id.
func decodePage(raw json.RawMessage) *Page {
	var f struct {
		N, W, H, Of     json.Number
		Layout, Picture json.RawMessage
	}
	if len(raw) == 0 || json.Unmarshal(raw, &f) != nil {
		return nil
	}
	n, err := wholeNumber("page", f.N)
	w, errW := f.W.Float64()
	h, errH := f.H.Float64()
	if err != nil || errW != nil || errH != nil || n < 1 || !(w > 0) || !(h > 0) {
		return nil
	}
	p := &Page{N: int(n), W: w, H: h}
	if of, err := wholeNumber("of", f.Of); err == nil && of > 0 {
		p.Of = int(of)
	}
	var layout string
	if json.Unmarshal(f.Layout, &layout) == nil && len(strings.TrimSpace(layout)) <= maxLayout {
		p.Layout = strings.TrimSpace(layout)
	}
	var picture string
	if json.Unmarshal(f.Picture, &picture) == nil && excalidraw.ValidFileID(picture) {
		p.Picture = picture
	}
	return p
}

// equalBooks reports whether two books hold the same values.
func equalBooks(a, b *Book) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Title == b.Title && a.File == b.File && a.ID == b.ID && slices.Equal(a.Authors, b.Authors)
}

// clone returns a deep copy of the book.
func (b *Book) clone() *Book {
	if b == nil {
		return nil
	}
	c := *b
	c.Authors = slices.Clone(b.Authors)
	return &c
}
