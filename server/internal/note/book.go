package note

import (
	"encoding/json"
	"reflect"
	"slices"
	"strings"
	"unicode"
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
	maxBookLink   = 2048
	maxLayout     = 200
	maxReached    = 4096 // bytes, the tablet's limit too (Book.REACHED_MAX)
	// The limits of a page's anchor, the tablet's too (Book.anchor in
	// book.lua): an xpointer, the page's text and its chapter, in bytes.
	maxXPointer      = 1024
	maxAnchorText    = 4096
	maxAnchorChapter = 300
)

// Book is the book a note was written in, as the tablet names it in the
// kobodraw block: its title, its authors, the path of the book file on the
// tablet and, when the tablet has them, a stable id of that file and the
// http or https link the book names itself by. Elements may point into the
// book through their customData, which the hub keeps as it is.
type Book struct {
	Title   string   `json:"title"`
	Authors []string `json:"authors"`
	File    string   `json:"file,omitempty"`
	ID      string   `json:"id,omitempty"`
	Link    string   `json:"link,omitempty"`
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
// authors. Strings are trimmed and cut to the limits, but a link that is
// too long is left out (see webLink). A book with neither a title nor a
// file is no book.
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
	b := &Book{Title: str("title", maxBookTitle), File: str("file", maxBookFile), ID: str("id", maxBookFileID),
		Link: webLink(fields["link"])}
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

// webLink returns the trimmed http or https link in raw; "" for anything
// else, for one without a host, for one with white space or control
// characters in it and for one of more than maxBookLink bytes, since a link
// cut short leads elsewhere.
func webLink(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	s = strings.TrimSpace(s)
	_, host, _ := strings.Cut(s, "://")
	odd := func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }
	if !strings.HasPrefix(s, "http://") && !strings.HasPrefix(s, "https://") || host == "" || strings.HasPrefix(host, "/") ||
		len(s) > maxBookLink || strings.ContainsFunc(s, odd) {
		return ""
	}
	return s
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
// 0.14.0 book.11). The book canvas shows it under the ink. Lines is the
// text of a page that shows nothing but text, which has no picture. Anchor
// says where the page is in the book's text. Both in a flowing book only.
type Page struct {
	N       int     `json:"n"`
	W       float64 `json:"w"`
	H       float64 `json:"h"`
	Of      int     `json:"of,omitempty"`
	Layout  string  `json:"layout,omitempty"`
	Picture string  `json:"picture,omitempty"`
	Lines   []Line  `json:"lines,omitempty"`
	Anchor  Anchor  `json:"anchor,omitzero"`
	// Reached names the ink of the book's own notes that reached onto the
	// page on the tablet, as the book canvas names it (CanvasPrefix and
	// the element's id), with a space between two; see BookPages.
	Reached string `json:"reached,omitempty"`
}

// Anchor is where the page of a page note of a flowing book is in the
// book's text, which holds in every layout, as the tablet wrote it: From
// is the crengine xpointer of the page's start, To the one of the next
// page's start, Text the page's text between them ("" on the last page)
// and Chapter the title of its chapter. The zero Anchor is none. The hub
// keeps it and shows it in the book canvas (pageElements, column).
type Anchor struct {
	From    string `json:"from"`
	To      string `json:"to,omitempty"`
	Text    string `json:"text,omitempty"`
	Chapter string `json:"chapter,omitempty"`
}

// xpointer returns s when it is an xpointer as the tablet keeps them: a
// string from "/" of at most maxXPointer bytes; else "".
func xpointer(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil || !strings.HasPrefix(s, "/") || len(s) > maxXPointer {
		return ""
	}
	return s
}

// cutBytes returns the string in raw cut to at most limit bytes without
// splitting a character; "" for what is no string.
func cutBytes(raw json.RawMessage, limit int) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	s = strings.ToValidUTF8(s, "")
	if len(s) <= limit {
		return s
	}
	i := limit
	for i > 0 && !utf8.RuneStart(s[i]) {
		i--
	}
	return s[:i]
}

// decodeAnchor reads an anchor leniently, by the tablet's rule (Book.anchor
// in book.lua): without an xpointer from there is none; a to that is no
// xpointer is left out, the text and the chapter are cut short.
func decodeAnchor(raw json.RawMessage) Anchor {
	var f struct{ From, To, Text, Chapter json.RawMessage }
	if len(raw) == 0 || json.Unmarshal(raw, &f) != nil {
		return Anchor{}
	}
	from := xpointer(f.From)
	if from == "" {
		return Anchor{}
	}
	return Anchor{From: from, To: xpointer(f.To), Text: cutBytes(f.Text, maxAnchorText),
		Chapter: cutBytes(f.Chapter, maxAnchorChapter)}
}

// decodePage reads the page block leniently: a block without a whole page
// number from 1 or without a positive size is no page block, so the note
// is an ordinary note, by the tablet's rule (Book.page in book.lua). Whole
// numbers may come as 41.0 (see wholeNumber). A broken of is left out, as
// is a layout that is no string or longer than maxLayout bytes, a
// picture that is no valid file id, and the lines and the anchor that
// decodeLines and decodeAnchor refuse.
func decodePage(raw json.RawMessage) *Page {
	var f struct {
		N, W, H, Of             json.Number
		Layout, Picture, Anchor json.RawMessage
		Reached, Lines          json.RawMessage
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
	p.Lines = decodeLines(f.Lines)
	p.Anchor = decodeAnchor(f.Anchor)
	var reached string
	if json.Unmarshal(f.Reached, &reached) == nil && len(reached) <= maxReached {
		p.Reached = reached
	}
	return p
}

// equalBooks reports whether two books hold the same values.
func equalBooks(a, b *Book) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Title == b.Title && a.File == b.File && a.ID == b.ID && a.Link == b.Link && slices.Equal(a.Authors, b.Authors)
}

// equalPages reports whether two page blocks hold the same values.
func equalPages(a, b *Page) bool {
	if a == nil || b == nil {
		return a == b
	}
	return reflect.DeepEqual(a, b)
}

// clone returns a deep copy of the page block.
func (p *Page) clone() *Page {
	if p == nil {
		return nil
	}
	c := *p
	c.Lines = slices.Clone(p.Lines)
	return &c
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
