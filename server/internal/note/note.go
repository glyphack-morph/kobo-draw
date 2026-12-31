// Package note holds the note document: an Excalidraw file with an extra
// kobodraw block naming the note, plus the rules for applying changes to it.
package note

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"maps"
	"math"
	"math/rand/v2"
	"slices"
	"strconv"
	"time"

	"kobodraw/internal/excalidraw"
)

// Format is the note format version written in the kobodraw block.
const Format = 2

// DefaultSource is written into the source field of new notes.
const DefaultSource = "kobo-draw"

// Zoom is Excalidraw's zoom value.
type Zoom struct {
	Value float64 `json:"value"`
}

// AppState is the part of Excalidraw's app state a note stores: the name,
// the background, and the tablet's view (scene point p shows at (p+scroll)*zoom).
type AppState struct {
	Name                string   `json:"name"`
	ViewBackgroundColor string   `json:"viewBackgroundColor"`
	GridSize            *float64 `json:"gridSize"`
	ScrollX             float64  `json:"scrollX"`
	ScrollY             float64  `json:"scrollY"`
	Zoom                Zoom     `json:"zoom"`
}

// Meta is the kobodraw block. Created and Updated are unix seconds. Deleted
// maps the id of each deleted element to the time it was deleted, in unix
// milliseconds, so a copy of the note that still holds the element can tell
// it was removed. Book is the book the note was written in, if any. Page
// makes the note a page note: the notes of one page of Book.
type Meta struct {
	Format  int              `json:"format"`
	ID      string           `json:"id"`
	Created int64            `json:"created"`
	Updated int64            `json:"updated"`
	Device  string           `json:"device"`
	Deleted map[string]int64 `json:"deleted,omitempty"`
	Book    *Book            `json:"book,omitempty"`
	Page    *Page            `json:"page,omitempty"`
	// DeletedAt says when the owner deleted the note's drawing on the Mac,
	// in Unix milliseconds, 0 for a note that is there. Only the hub's
	// store writes it. Restored says when the owner took the note back out
	// of Recently deleted on the tablet: a time after DeletedAt brings it
	// back to the Mac too.
	DeletedAt int64 `json:"deletedAt,omitempty"`
	Restored  int64 `json:"restored,omitempty"`
}

// UnmarshalJSON also reads whole numbers written with a zero fraction, like
// 1794390000123.0, which KOReader's JSON encoder writes for numbers above
// 2^31 on 32-bit devices. A number with a real fraction is an error. The
// book and the page are read leniently; see decodeBook and decodePage.
func (m *Meta) UnmarshalJSON(b []byte) error {
	var raw struct {
		Format    json.Number            `json:"format"`
		ID        string                 `json:"id"`
		Created   json.Number            `json:"created"`
		Updated   json.Number            `json:"updated"`
		Device    string                 `json:"device"`
		Deleted   map[string]json.Number `json:"deleted"`
		Book      json.RawMessage        `json:"book"`
		Page      json.RawMessage        `json:"page"`
		DeletedAt json.Number            `json:"deletedAt"`
		Restored  json.Number            `json:"restored"`
	}
	if err := json.Unmarshal(b, &raw); err != nil {
		return err
	}
	out := Meta{ID: raw.ID, Device: raw.Device, Book: decodeBook(raw.Book), Page: decodePage(raw.Page)}
	format, err := wholeNumber("format", raw.Format)
	if err != nil {
		return err
	}
	out.Format = int(format)
	if out.Created, err = wholeNumber("created", raw.Created); err != nil {
		return err
	}
	if out.Updated, err = wholeNumber("updated", raw.Updated); err != nil {
		return err
	}
	if out.DeletedAt, err = wholeNumber("deletedAt", raw.DeletedAt); err != nil {
		return err
	}
	if out.Restored, err = wholeNumber("restored", raw.Restored); err != nil {
		return err
	}
	if raw.Deleted != nil {
		out.Deleted = make(map[string]int64, len(raw.Deleted))
	}
	for id, at := range raw.Deleted {
		if out.Deleted[id], err = wholeNumber("deleted time of "+id, at); err != nil {
			return err
		}
	}
	*m = out
	return nil
}

// wholeNumber reads a JSON number that must be whole. A missing number is 0.
func wholeNumber(field string, n json.Number) (int64, error) {
	if n == "" {
		return 0, nil
	}
	if v, err := n.Int64(); err == nil {
		return v, nil
	}
	f, err := n.Float64()
	if err != nil || f != math.Trunc(f) || math.Abs(f) > 1<<53 {
		return 0, fmt.Errorf("kobodraw %s %q is not a whole number", field, n)
	}
	return int64(f), nil
}

// Time is a time in a line from the tablet, a whole number that may come
// with a zero fraction like the times of Meta.
type Time int64

// UnmarshalJSON reads the time; null leaves it 0.
func (t *Time) UnmarshalJSON(b []byte) error {
	if string(b) == "null" {
		return nil
	}
	v, err := wholeNumber("time", json.Number(b))
	*t = Time(v)
	return err
}

// Equal reports whether two kobodraw blocks hold the same values.
func (m Meta) Equal(o Meta) bool {
	return m.Format == o.Format && m.ID == o.ID && m.Created == o.Created && m.Updated == o.Updated &&
		m.Device == o.Device && m.Restored == o.Restored && maps.Equal(m.Deleted, o.Deleted) && equalBooks(m.Book, o.Book) &&
		equalPages(m.Page, o.Page)
}

// PageOf returns the note's page block when it is a page note: one with a
// book and a page. Otherwise nil.
func (n *Note) PageOf() *Page {
	if n.Kobodraw.Book == nil {
		return nil
	}
	return n.Kobodraw.Page
}

// Merged says what Merge did. Diverged: the elements are not the ones of the
// document, by id, updated time and order (what Sum is made from), so the
// note has to go back to the tablet. Changed: the note is not what it was
// before, judged by its name, view and kobodraw block and by the id and
// updated time of each element in order.
type Merged struct {
	Diverged bool
	Changed  bool
}

// deletedLife is how long a deleted element's id is remembered.
const deletedLife = 30 * 24 * time.Hour

// FileMeta is one entry of Excalidraw's files map without its bytes. The
// hub keeps the bytes of each picture in a file of its own and adds them as
// a data URL only to exported documents.
type FileMeta struct {
	MimeType      string `json:"mimeType"`
	ID            string `json:"id"`
	Created       int64  `json:"created"`
	LastRetrieved int64  `json:"lastRetrieved,omitempty"`
}

// FileData is one entry of an exported files map: the metadata with the
// picture's bytes as a data URL, the way Excalidraw writes it.
type FileData struct {
	MimeType      string `json:"mimeType"`
	ID            string `json:"id"`
	DataURL       string `json:"dataURL"`
	Created       int64  `json:"created"`
	LastRetrieved int64  `json:"lastRetrieved,omitempty"`
}

// Files is Excalidraw's files map: file id to the picture's metadata. It
// encodes as {} when empty. Decoding drops data URLs and any entry that is
// not an object with a valid file id, so a document from anywhere loads.
type Files map[string]FileMeta

// MarshalJSON writes an object, {} when there are no files.
func (f Files) MarshalJSON() ([]byte, error) {
	if len(f) == 0 {
		return []byte("{}"), nil
	}
	return json.Marshal(map[string]FileMeta(f))
}

// UnmarshalJSON keeps the metadata of every well formed entry and drops the
// rest, also when the value is not an object at all. Times written as
// whole numbers with a zero fraction are read too.
func (f *Files) UnmarshalJSON(b []byte) error {
	*f = nil
	var raw map[string]json.RawMessage
	if json.Unmarshal(b, &raw) != nil {
		return nil
	}
	for id, entry := range raw {
		var m struct {
			MimeType      string      `json:"mimeType"`
			Created       json.Number `json:"created"`
			LastRetrieved json.Number `json:"lastRetrieved"`
		}
		if !excalidraw.ValidFileID(id) || json.Unmarshal(entry, &m) != nil {
			continue
		}
		created, err1 := wholeNumber("created", m.Created)
		retrieved, err2 := wholeNumber("lastRetrieved", m.LastRetrieved)
		if err1 != nil || err2 != nil {
			continue
		}
		if *f == nil {
			*f = Files{}
		}
		(*f)[id] = FileMeta{MimeType: m.MimeType, ID: id, Created: created, LastRetrieved: retrieved}
	}
	return nil
}

// Note is one drawing as a complete Excalidraw document.
type Note struct {
	Type     string               `json:"type"`
	Version  int                  `json:"version"`
	Source   string               `json:"source"`
	Elements []excalidraw.Element `json:"elements"`
	AppState AppState             `json:"appState"`
	Files    Files                `json:"files"`
	Kobodraw Meta                 `json:"kobodraw"`
	// Words is what the hub read in the handwriting. It goes into the
	// Obsidian file only (obsidianProps).
	Words string `json:"-"`
}

// Summary is the short form of a note used in listings. Page is the page
// number of a page note, 0 for other notes.
type Summary struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Updated int64  `json:"updated"`
	Page    int    `json:"page,omitempty"`
	// Book is the key of the note's book (Book.Key), "" for a note of no
	// book. It is not sent.
	Book string `json:"-"`
}

// ErrUnknownElement is returned when an event names an element the note does not have.
var ErrUnknownElement = errors.New("unknown element")

// New returns an empty note.
func New(id, name string, created int64) *Note {
	n := &Note{Kobodraw: Meta{Format: Format, ID: id, Created: created, Updated: created}}
	n.AppState.Name = name
	n.fillDefaults()
	return n
}

// fillDefaults sets document fields that a sender may leave out.
func (n *Note) fillDefaults() {
	if n.Type == "" {
		n.Type = "excalidraw"
	}
	if n.Version == 0 {
		n.Version = 2
	}
	if n.Source == "" {
		n.Source = DefaultSource
	}
	if n.Elements == nil {
		n.Elements = []excalidraw.Element{}
	}
	if n.AppState.ViewBackgroundColor == "" {
		n.AppState.ViewBackgroundColor = "#ffffff"
	}
	if n.AppState.Zoom.Value == 0 {
		n.AppState.Zoom.Value = 1
	}
}

// ID returns the note id from the kobodraw block.
func (n *Note) ID() string { return n.Kobodraw.ID }

// Name returns the note name from appState.
func (n *Note) Name() string { return n.AppState.Name }

// Decode parses, completes and validates a note document.
func Decode(b []byte) (*Note, error) {
	var n Note
	if err := n.UnmarshalJSON(b); err != nil {
		return nil, fmt.Errorf("decode note: %w", err)
	}
	if err := n.Validate(); err != nil {
		return nil, err
	}
	return &n, nil
}

// UnmarshalJSON reads a note and fills document defaults.
func (n *Note) UnmarshalJSON(b []byte) error {
	type plain Note
	if err := json.Unmarshal(b, (*plain)(n)); err != nil {
		return err
	}
	n.fillDefaults()
	return nil
}

// Encode returns the note as the bytes stored on disk and exported.
func (n *Note) Encode() ([]byte, error) {
	return n.encode(n.Files)
}

// EncodeWithFiles returns the note as a complete Excalidraw document whose
// files map is files, the pictures with their bytes, instead of the stored
// metadata.
func (n *Note) EncodeWithFiles(files map[string]FileData) ([]byte, error) {
	if files == nil {
		files = map[string]FileData{}
	}
	return n.encode(files)
}

// encode writes the document with the files map files, as json.Marshal
// writes a Note. The elements, nearly all of it, go straight into the
// result.
func (n *Note) encode(files any) ([]byte, error) {
	b, err := json.Marshal(struct {
		Type    string `json:"type"`
		Version int    `json:"version"`
		Source  string `json:"source"`
	}{n.Type, n.Version, n.Source})
	if err != nil {
		return nil, err
	}
	rest, err := json.Marshal(struct {
		AppState AppState `json:"appState"`
		Files    any      `json:"files"`
		Kobodraw Meta     `json:"kobodraw"`
	}{n.AppState, files, n.Kobodraw})
	if err != nil {
		return nil, err
	}
	b = append(b[:len(b)-1], `,"elements":`...)
	if b, err = excalidraw.AppendElements(b, n.Elements); err != nil {
		return nil, err
	}
	return append(append(b, ','), rest[1:]...), nil
}

// Validate checks the document header and every element, including id uniqueness.
func (n *Note) Validate() error {
	if n.Type != "excalidraw" {
		return fmt.Errorf("note type %q, want excalidraw", n.Type)
	}
	if n.Kobodraw.Format != Format {
		return fmt.Errorf("note format %d, want %d", n.Kobodraw.Format, Format)
	}
	if !excalidraw.ValidID(n.ID()) {
		return fmt.Errorf("note id %q is not valid", n.ID())
	}
	if n.AppState.Zoom.Value <= 0 {
		return fmt.Errorf("note %s: zoom must be positive", n.ID())
	}
	seen := make(map[string]bool, len(n.Elements))
	for i := range n.Elements {
		el := &n.Elements[i]
		if err := el.Validate(); err != nil {
			return fmt.Errorf("note %s: %w", n.ID(), err)
		}
		if seen[el.ID] {
			return fmt.Errorf("note %s: duplicate element id %q", n.ID(), el.ID)
		}
		seen[el.ID] = true
	}
	return nil
}

// Summary returns the listing form of the note.
func (n *Note) Summary() Summary {
	s := Summary{ID: n.ID(), Name: n.Name(), Updated: n.Kobodraw.Updated}
	if p := n.PageOf(); p != nil {
		s.Page = p.N
	}
	if b := n.Kobodraw.Book; b != nil {
		s.Book = b.Key()
	}
	return s
}

// Clone returns a deep copy of the note.
func (n *Note) Clone() *Note {
	c := *n
	c.Elements = make([]excalidraw.Element, len(n.Elements))
	for i, el := range n.Elements {
		c.Elements[i] = el.Clone()
	}
	if n.AppState.GridSize != nil {
		g := *n.AppState.GridSize
		c.AppState.GridSize = &g
	}
	c.Kobodraw.Deleted = maps.Clone(n.Kobodraw.Deleted)
	c.Kobodraw.Book = n.Kobodraw.Book.clone()
	c.Kobodraw.Page = n.Kobodraw.Page.clone()
	c.Files = maps.Clone(n.Files)
	return &c
}

// index returns the position of the element with the given id, or -1.
// It searches from the end because recent elements change most often.
func (n *Note) index(id string) int {
	for i := len(n.Elements) - 1; i >= 0; i-- {
		if n.Elements[i].ID == id {
			return i
		}
	}
	return -1
}

// Element returns the element with the given id.
func (n *Note) Element(id string) (*excalidraw.Element, bool) {
	i := n.index(id)
	if i < 0 {
		return nil, false
	}
	return &n.Elements[i], true
}

// Sum is the note's fingerprint: how many elements it has, and the FNV-1a
// hash of their ids and updated times in drawing order. The tablet computes
// the same one (tests/sum_vectors.json), so two copies of a note with equal
// sums need no exchange.
func (n *Note) Sum() string {
	h := fnv.New32a()
	var line []byte
	for i := range n.Elements {
		line = append(append(line[:0], n.Elements[i].ID...), '\t')
		line = append(strconv.AppendInt(line, n.Elements[i].Updated, 10), '\n')
		h.Write(line)
	}
	return fmt.Sprintf("%d:%08x", len(n.Elements), h.Sum32())
}

// bump raises the element's version above both prev and its own, and picks
// a new random versionNonce.
func bump(el *excalidraw.Element, prev int64) {
	el.Version = max(el.Version, prev) + 1
	el.VersionNonce = rand.Int64N(1<<31-1) + 1
}

// Put validates el and stores it, replacing an element with the same id in
// place or putting it on top. The stored version is bumped. An id that was
// deleted before comes back to life with an updated time after the deletion.
func (n *Note) Put(el excalidraw.Element) error { return n.PutAbove(el, nil) }

// PutAbove is Put with the place of a new element: directly above the
// element with the id after, or at the bottom when that is "". With nil, or
// an id the note does not hold, it goes on top.
func (n *Note) PutAbove(el excalidraw.Element, after *string) error {
	if err := el.Validate(); err != nil {
		return err
	}
	if at, ok := n.Kobodraw.Deleted[el.ID]; ok {
		el.Updated = max(el.Updated, at+1)
		delete(n.Kobodraw.Deleted, el.ID)
	}
	if i := n.index(el.ID); i >= 0 {
		bump(&el, n.Elements[i].Version)
		el.AddExtra(n.Elements[i])
		n.Elements[i] = el
		return nil
	}
	bump(&el, 0)
	pos := len(n.Elements)
	if after != nil && *after == "" {
		pos = 0
	} else if after != nil {
		if i := n.index(*after); i >= 0 {
			pos = i + 1
		}
	}
	n.Elements = slices.Insert(n.Elements, pos, el)
	return nil
}

// AddExtra gives the note's elements the fields that els, copies of them
// from a file an app saved, have and they lack (excalidraw.Element.AddExtra),
// and reports whether there were any. That changes nothing of the drawing,
// so no version or time.
func (n *Note) AddExtra(els []excalidraw.Element) bool {
	from := map[string]excalidraw.Element{}
	for _, el := range els {
		if len(el.Extra) > 0 {
			from[el.ID] = el
		}
	}
	added := false
	for i := range n.Elements {
		if el, ok := from[n.Elements[i].ID]; ok && n.Elements[i].AddExtra(el) {
			added = true
		}
	}
	return added
}

// AppendPoints adds points and pressures to the end of a freedraw element and
// recomputes its size. Missing pressures become the last known pressure. The
// copy that padded a one point stroke is dropped before points are added.
func (n *Note) AppendPoints(id string, points []excalidraw.Point, pressures []float64) error {
	el, ok := n.Element(id)
	if !ok {
		return fmt.Errorf("pts for %q: %w", id, ErrUnknownElement)
	}
	if el.Type != excalidraw.Freedraw {
		return fmt.Errorf("pts for %q: element is a %s, not freedraw", id, el.Type)
	}
	if err := excalidraw.ValidatePressures(pressures); err != nil {
		return fmt.Errorf("pts for %q: %w", id, err)
	}
	if len(points) > 0 {
		el.DropPadding()
	}
	el.Points = append(el.Points, points...)
	el.Pressures = append(el.Pressures, pressures...)
	el.Normalize()
	bump(el, 0)
	return nil
}

// End finishes a freedraw element and recomputes its size. updated is when
// it was finished, 0 when the tablet did not say.
func (n *Note) End(id string, updated int64) error {
	el, ok := n.Element(id)
	if !ok {
		return fmt.Errorf("end %q: %w", id, ErrUnknownElement)
	}
	el.Normalize()
	el.Updated = max(el.Updated, updated)
	bump(el, 0)
	return nil
}

// Touch says the note was changed at updated, in unix seconds. The time
// never goes back. A note with updated 0 keeps it: the hub made it for
// lines that came before the note itself, which the tablet still has to
// send whole.
func (n *Note) Touch(updated int64) {
	if n.Kobodraw.Updated != 0 {
		n.Kobodraw.Updated = max(n.Kobodraw.Updated, updated)
	}
}

// Delete removes the elements with the given ids and remembers each id as
// deleted at the time at (now when it is 0), or right after the element's
// own updated time when that is later. Ids the note does not hold are
// remembered too.
func (n *Note) Delete(ids []string, at int64) {
	now := time.Now().UnixMilli()
	at = cmp.Or(at, now)
	drop := make(map[string]bool, len(ids))
	for _, id := range ids {
		drop[id] = true
		n.markDeleted(id, at)
	}
	kept := n.Elements[:0]
	for _, el := range n.Elements {
		if !drop[el.ID] {
			kept = append(kept, el)
			continue
		}
		n.markDeleted(el.ID, el.Updated+1)
	}
	clear(n.Elements[len(kept):])
	n.Elements = kept
	n.forgetOldDeleted(now, nil)
}

// markDeleted remembers id as deleted at the given time, keeping a later
// time it already holds.
func (n *Note) markDeleted(id string, at int64) {
	if n.Kobodraw.Deleted == nil {
		n.Kobodraw.Deleted = map[string]int64{}
	}
	n.Kobodraw.Deleted[id] = max(n.Kobodraw.Deleted[id], at)
}

// forgetOldDeleted drops deleted ids older than deletedLife, except those in
// keep.
func (n *Note) forgetOldDeleted(now int64, keep map[string]bool) {
	limit := now - deletedLife.Milliseconds()
	for id, at := range n.Kobodraw.Deleted {
		if at < limit && !keep[id] {
			delete(n.Kobodraw.Deleted, id)
		}
	}
	if len(n.Kobodraw.Deleted) == 0 {
		n.Kobodraw.Deleted = nil
	}
}

// Merge folds a document from the tablet into the note, element by element.
// The files map becomes the union of both: a picture's bytes never change,
// and a tablet that does not know pictures sends an empty map. Of two copies
// of an element the one with the later updated time stays, with a version
// that never goes back (see keptVersion). An element one side deleted at or
// after the other side's updated time stays deleted. Elements keep the
// document's order, followed by the ones only the note held. The copies of
// the book's highlights (IsHighlight) are the tablet's alone, which ignores
// the hub's: the note ends with exactly the document's, whatever their
// times. The name, view and kobodraw block come from the document unless it
// is older than the note, but for the lines of a page, which a document of a
// tablet that does not know them leaves out (Page.keepLines); an older
// document still gives a page note without a picture of its page the one it
// names, and a note whose book has no link
// the book's link.
func (n *Note) Merge(snap *Note) (Merged, error) {
	if snap.ID() != n.ID() {
		return Merged{}, fmt.Errorf("snapshot id %q does not match note %q", snap.ID(), n.ID())
	}
	if err := snap.Validate(); err != nil {
		return Merged{}, err
	}
	before, beforeApp, beforeMeta := n.Elements, n.AppState, n.Kobodraw
	deleted := maps.Clone(snap.Kobodraw.Deleted)
	if deleted == nil {
		deleted = map[string]int64{}
	}
	for id, at := range n.Kobodraw.Deleted {
		deleted[id] = max(deleted[id], at)
	}
	gone := func(el excalidraw.Element) bool {
		at, ok := deleted[el.ID]
		return ok && at >= el.Updated
	}
	mine := make(map[string]excalidraw.Element, len(n.Elements))
	for _, el := range n.Elements {
		mine[el.ID] = el
		if el.IsDeleted {
			// The tablet never keeps an element marked deleted.
			deleted[el.ID] = max(deleted[el.ID], el.Updated)
		}
	}
	merged := make([]excalidraw.Element, 0, max(len(n.Elements), len(snap.Elements)))
	seen := make(map[string]bool, len(snap.Elements))
	for _, el := range snap.Elements {
		seen[el.ID] = true
		pick := el.Clone()
		if own, ok := mine[el.ID]; ok && own.Updated > el.Updated && !IsHighlight(el) && !IsHighlight(own) {
			pick = own
		} else if ok {
			pick.Version = keptVersion(own, pick)
			pick.AddExtra(own)
		}
		if gone(pick) && !IsHighlight(pick) {
			continue
		}
		delete(deleted, pick.ID)
		merged = append(merged, pick)
	}
	for _, el := range n.Elements {
		if seen[el.ID] || gone(el) || IsHighlight(el) {
			continue
		}
		delete(deleted, el.ID)
		merged = append(merged, el)
	}
	files := maps.Clone(n.Files)
	for id, f := range snap.Files {
		if _, ok := files[id]; !ok {
			if files == nil {
				files = Files{}
			}
			files[id] = f
		}
	}
	filesChanged := len(files) != len(n.Files)
	updated := max(n.Kobodraw.Updated, snap.Kobodraw.Updated)
	restored := max(n.Kobodraw.Restored, snap.Kobodraw.Restored)
	if snap.Kobodraw.Updated >= n.Kobodraw.Updated {
		head := snap.Clone()
		head.Elements = nil
		head.Kobodraw.Page.keepLines(n.Kobodraw.Page)
		*n = *head
	} else {
		// The picture of the page, its anchor and the book's link are the
		// tablet's alone, so an older document still brings them: a change
		// made on the Mac while the tablet was away must not leave the
		// note without.
		if p, sp := n.Kobodraw.Page, snap.Kobodraw.Page; p != nil && sp != nil {
			page := *p
			if page.Picture == "" {
				page.Picture = sp.Picture
			}
			page.keepLines(sp)
			if page.Reached == "" {
				page.Reached = sp.Reached
			}
			if page.Anchor == (Anchor{}) {
				page.Anchor = sp.Anchor
			}
			n.Kobodraw.Page = &page
		}
		if b, sb := n.Kobodraw.Book, snap.Kobodraw.Book; b != nil && sb != nil && b.Link == "" && b.Key() == sb.Key() {
			n.Kobodraw.Book = b.clone()
			n.Kobodraw.Book.Link = sb.Link
		}
	}
	n.Elements = merged
	n.Files = files
	n.Kobodraw.Updated = updated
	n.Kobodraw.Restored = restored
	n.Kobodraw.Deleted = deleted
	// A deletion the document did not know goes back to the tablet however
	// old it is, or the tablet would keep the element.
	n.forgetOldDeleted(time.Now().UnixMilli(), seen)
	changed := filesChanged || !sameStamps(before, merged) || !sameAppState(beforeApp, n.AppState) || !beforeMeta.Equal(n.Kobodraw)
	return Merged{Diverged: !sameStamps(snap.Elements, merged), Changed: changed}, nil
}

// keptVersion is the version the document's copy of an element takes over
// the note's own: the note's when both draw the same, else one above both.
// So a version never goes back, and a copy that draws otherwise has a new
// one, which Excalidraw apps and the live page go by.
func keptVersion(own, doc excalidraw.Element) int64 {
	if own.SameDrawing(doc) {
		return own.Version
	}
	return max(doc.Version, own.Version+1)
}

// sameStamps reports whether two element lists hold the same ids with the
// same updated times in the same order.
func sameStamps(a, b []excalidraw.Element) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i].ID != b[i].ID || a[i].Updated != b[i].Updated {
			return false
		}
	}
	return true
}

// SetView stores the tablet view in appState.
func (n *Note) SetView(scrollX, scrollY, zoom float64) error {
	if zoom <= 0 {
		return fmt.Errorf("view zoom must be positive")
	}
	n.AppState.ScrollX, n.AppState.ScrollY, n.AppState.Zoom.Value = scrollX, scrollY, zoom
	return nil
}

// Rename sets the note name.
func (n *Note) Rename(name string) {
	n.AppState.Name = name
}

// SameDrawing reports whether snap holds the same name, view and elements,
// in the same order, as n. Element versions and update times and the
// kobodraw block are not compared.
func (n *Note) SameDrawing(snap *Note) bool {
	if n.AppState != snap.AppState && !sameAppState(n.AppState, snap.AppState) {
		return false
	}
	if len(n.Elements) != len(snap.Elements) {
		return false
	}
	for i := range n.Elements {
		if !n.Elements[i].SameDrawing(snap.Elements[i]) {
			return false
		}
	}
	return true
}

// SameElements reports whether snap holds the elements of n, each drawn
// the same, in any order.
func (n *Note) SameElements(snap *Note) bool {
	if len(n.Elements) != len(snap.Elements) {
		return false
	}
	for _, el := range n.Elements {
		if o, ok := snap.Element(el.ID); !ok || !el.SameDrawing(*o) {
			return false
		}
	}
	return true
}

func sameAppState(a, b AppState) bool {
	ga, gb := a.GridSize, b.GridSize
	a.GridSize, b.GridSize = nil, nil
	if a != b {
		return false
	}
	if ga == nil || gb == nil {
		return ga == gb
	}
	return *ga == *gb
}

// Event is a change that can be applied to a note.
type Event interface {
	ApplyTo(n *Note) error
}

// Apply applies one event to the note.
func (n *Note) Apply(e Event) error {
	return e.ApplyTo(n)
}

// obsidianCopy returns a copy whose text element ids have the 8 characters
// the Obsidian plugin needs, also where other elements refer to them, and
// the matching text blocks. A block holds the text as typed, not as
// wrapped in its shape: the plugin writes it so and makes it the text's
// originalText when it loads the file (src/shared/ExcalidrawData.ts,
// updateSceneTextElements).
func (n *Note) obsidianCopy() (*Note, []excalidraw.TextBlock) {
	c := n.Clone()
	c.Files = nil
	excalidraw.RenameIDs(c.Elements, n.BlockIDs())
	var blocks []excalidraw.TextBlock
	for _, el := range c.Elements {
		if el.Type == excalidraw.Text {
			blocks = append(blocks, excalidraw.TextBlock{ID: el.ID, Text: cmp.Or(el.OriginalText, el.Text)})
		}
	}
	return c, blocks
}

// BlockIDs maps the id of each text element that is not 8 characters long
// to the block id its Obsidian copy has (see excalidraw.BlockID), and so
// the id of each element with a link that is longer: the plugin gives
// such an element a new id whenever it loads the file
// (src/shared/ExcalidrawData.ts:1337), which an id that stays the same
// from write to write (a book canvas's) would get each time.
func (n *Note) BlockIDs() map[string]string {
	m := map[string]string{}
	for _, el := range n.Elements {
		linked := el.Link != nil && *el.Link != "" && len(el.ID) > 8
		if (el.Type == excalidraw.Text && len(el.ID) != 8) || linked {
			m[el.ID] = excalidraw.BlockID(n.ID(), el.ID)
		}
	}
	return m
}

// ObsidianOptions says how a note's .excalidraw.md file is written.
type ObsidianOptions struct {
	// Files lists the pictures with the vault links of their image files.
	Files []excalidraw.EmbeddedFile
	// DailyLink makes the first line of the back of the note of a new file
	// a link to the daily note of the day the note was created.
	DailyLink bool
	// Location is the time zone of the created and updated properties and
	// the daily note. Nil means local time.
	Location *time.Location
	// Erased are elements to write marked deleted after the note's, in
	// the file's ids.
	Erased []excalidraw.Element
	// Compact writes the scene JSON without indentation, which a big
	// drawing (a book canvas) needs to stay quick to write and read.
	Compact bool
}

// obsidianTime is the format of the created and updated properties, which
// Obsidian reads as a date and time.
const obsidianTime = "2006-01-02T15:04"

// Obsidian returns the note as a .excalidraw.md file for the Obsidian
// Excalidraw plugin. With prev nil the file is new; otherwise prev's own
// parts are kept and only the hub's properties and the Excalidraw Data are
// replaced (see excalidraw.ObsidianMarkdown). Text element ids are changed
// to 8 characters in this copy only, as the plugin requires. The scene's
// files map is left empty, as the plugin keeps it.
func (n *Note) Obsidian(prev *excalidraw.ObsidianFile, o ObsidianOptions) ([]byte, error) {
	c, blocks := n.obsidianCopy()
	c.Elements = append(c.Elements, o.Erased...)
	scene, err := c.Encode()
	if err != nil {
		return nil, err
	}
	if !o.Compact {
		var b bytes.Buffer
		if err := json.Indent(&b, scene, "", "\t"); err != nil {
			return nil, err
		}
		scene = b.Bytes()
	}
	loc := o.Location
	if loc == nil {
		loc = time.Local
	}
	page := excalidraw.ObsidianPage{Props: n.obsidianProps(loc), Links: n.obsidianLinks(loc, o.DailyLink), Scene: scene, Texts: blocks, Files: o.Files}
	return excalidraw.ObsidianMarkdown(page, prev), nil
}

// obsidianLinks returns the links a new file of the note starts its back
// of the note with: with daily the daily note of the day it was created,
// then its book.
func (n *Note) obsidianLinks(loc *time.Location, daily bool) []string {
	var links []string
	if daily && n.Kobodraw.Created > 0 {
		links = append(links, "[["+time.Unix(n.Kobodraw.Created, 0).In(loc).Format(time.DateOnly)+"]]")
	}
	if book := n.Kobodraw.Book; book != nil {
		if link := excalidraw.WikiLink(book.Title); link != "" {
			links = append(links, link)
		}
	}
	return links
}

// hubKeys are the properties obsidianProps can write.
var hubKeys = []string{"book", "author", "link", "created", "updated", "source", excalidraw.IDKey, wordsKey}

const wordsKey = "kobodraw-words"

// HubText reports whether f, a file the hub wrote for the note, with a link
// to the daily note or without (daily), holds no text of the owner's beside
// its drawing; see excalidraw.ObsidianFile.HubText.
func (n *Note) HubText(f *excalidraw.ObsidianFile, daily bool) bool {
	return f.HubText(hubKeys, n.obsidianLinks(time.Local, daily))
}

// obsidianProps returns the properties the hub owns, in the order a new
// file lists them: book, author and link for a note written in a book,
// then created, updated, source and kobodraw-id. book and author are
// links, the way Obsidian links notes from properties; link is the book's
// web link as it is. A note without a book leaves the three alone, and one
// whose book has no link leaves link alone, so the user may set them. The
// words of the handwriting come last; without any their property goes.
func (n *Note) obsidianProps(loc *time.Location) []excalidraw.Property {
	var props []excalidraw.Property
	if book := n.Kobodraw.Book; book != nil {
		if link := excalidraw.WikiLink(book.Title); link != "" {
			props = append(props, excalidraw.Property{Key: "book", Values: []string{link}})
		}
		var authors []string
		for _, a := range book.Authors {
			if link := excalidraw.WikiLink(a); link != "" {
				authors = append(authors, link)
			}
		}
		if len(authors) > 0 {
			props = append(props, excalidraw.Property{Key: "author", Values: authors, List: true})
		}
		if book.Link != "" {
			props = append(props, excalidraw.Property{Key: "link", Values: []string{book.Link}})
		}
	}
	created, updated := n.Kobodraw.Created, n.Kobodraw.Updated
	if updated <= 0 {
		updated = created
	}
	if created > 0 {
		props = append(props, excalidraw.Property{Key: "created", Values: []string{time.Unix(created, 0).In(loc).Format(obsidianTime)}})
	}
	if updated > 0 {
		props = append(props, excalidraw.Property{Key: "updated", Values: []string{time.Unix(updated, 0).In(loc).Format(obsidianTime)}})
	}
	words := excalidraw.Property{Key: wordsKey}
	if n.Words != "" {
		words.Values = []string{n.Words}
	}
	return append(props,
		excalidraw.Property{Key: "source", Values: []string{DefaultSource}},
		excalidraw.Property{Key: excalidraw.IDKey, Values: []string{n.ID()}}, words)
}

// SVG renders the note as a simple SVG preview. images maps file ids to
// the URLs pictures are shown from; see excalidraw.SVG.
func (n *Note) SVG(images map[string]string) []byte {
	return excalidraw.SVG(n.Elements, images)
}

// FileIDs returns the file ids of the pictures whose bytes go with the
// note, each once: the ones its pictures show, in drawing order, then the
// picture of its page (Page.Picture), which no element shows.
func (n *Note) FileIDs() []string {
	ids := excalidraw.FileIDs(n.Elements)
	if p := n.PageOf(); p != nil && p.Picture != "" && !slices.Contains(ids, p.Picture) {
		ids = append(ids, p.Picture)
	}
	return ids
}
