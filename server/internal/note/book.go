package note

import (
	"encoding/json"
	"slices"
	"strings"
	"unicode/utf8"
)

// Limits of the book a note names. Longer strings are cut, more authors
// are dropped.
const (
	maxBookTitle  = 300
	maxAuthor     = 200
	maxAuthors    = 16
	maxBookFile   = 1024
	maxBookFileID = 256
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
