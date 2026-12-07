// Package note holds the note document: an Excalidraw file with an extra
// kobodraw block naming the note, plus the rules for applying changes to it.
package note

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math"
	"math/rand/v2"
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
// it was removed.
type Meta struct {
	Format  int              `json:"format"`
	ID      string           `json:"id"`
	Created int64            `json:"created"`
	Updated int64            `json:"updated"`
	Device  string           `json:"device"`
	Deleted map[string]int64 `json:"deleted,omitempty"`
}

// UnmarshalJSON also reads whole numbers written with a zero fraction, like
// 1794390000123.0, which KOReader's JSON encoder writes for numbers above
// 2^31 on 32-bit devices. A number with a real fraction is an error.
func (m *Meta) UnmarshalJSON(b []byte) error {
	var raw struct {
		Format  json.Number            `json:"format"`
		ID      string                 `json:"id"`
		Created json.Number            `json:"created"`
		Updated json.Number            `json:"updated"`
		Device  string                 `json:"device"`
		Deleted map[string]json.Number `json:"deleted"`
	}
	if err := json.Unmarshal(b, &raw); err != nil {
		return err
	}
	out := Meta{ID: raw.ID, Device: raw.Device}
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

// Equal reports whether two kobodraw blocks hold the same values.
func (m Meta) Equal(o Meta) bool {
	return m.Format == o.Format && m.ID == o.ID && m.Created == o.Created && m.Updated == o.Updated &&
		m.Device == o.Device && maps.Equal(m.Deleted, o.Deleted)
}

// Merged says what Merge did. Diverged: the note now holds something the
// document did not, so the note has to go back to the tablet. Changed: the
// note is not what it was before, judged by its name, view and kobodraw
// block and by the id and updated time of each element in order.
type Merged struct {
	Diverged bool
	Changed  bool
}

// deletedLife is how long a deleted element's id is remembered.
const deletedLife = 30 * 24 * time.Hour

// Files is Excalidraw's binary file map. Notes never hold files, so it
// always encodes as {} and decodes from anything.
type Files struct{}

// MarshalJSON writes an empty object.
func (Files) MarshalJSON() ([]byte, error) { return []byte("{}"), nil }

// UnmarshalJSON accepts and drops any value.
func (*Files) UnmarshalJSON([]byte) error { return nil }

// Note is one drawing as a complete Excalidraw document.
type Note struct {
	Type     string               `json:"type"`
	Version  int                  `json:"version"`
	Source   string               `json:"source"`
	Elements []excalidraw.Element `json:"elements"`
	AppState AppState             `json:"appState"`
	Files    Files                `json:"files"`
	Kobodraw Meta                 `json:"kobodraw"`
}

// Summary is the short form of a note used in listings.
type Summary struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Updated int64  `json:"updated"`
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
	if err := json.Unmarshal(b, &n); err != nil {
		return nil, fmt.Errorf("decode note: %w", err)
	}
	n.fillDefaults()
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
	return json.Marshal(n)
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
	return Summary{ID: n.ID(), Name: n.Name(), Updated: n.Kobodraw.Updated}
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

// bump raises the element's version above both prev and its own, and picks
// a new random versionNonce.
func bump(el *excalidraw.Element, prev int64) {
	el.Version = max(el.Version, prev) + 1
	el.VersionNonce = rand.Int64N(1<<31-1) + 1
}

// Put validates el and stores it, replacing an element with the same id in
// place or appending it. The stored version is bumped. An id that was
// deleted before comes back to life with an updated time after the deletion.
func (n *Note) Put(el excalidraw.Element) error {
	if err := el.Validate(); err != nil {
		return err
	}
	if at, ok := n.Kobodraw.Deleted[el.ID]; ok {
		el.Updated = max(el.Updated, at+1)
		delete(n.Kobodraw.Deleted, el.ID)
	}
	if i := n.index(el.ID); i >= 0 {
		bump(&el, n.Elements[i].Version)
		n.Elements[i] = el
		return nil
	}
	bump(&el, 0)
	n.Elements = append(n.Elements, el)
	return nil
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

// End finishes a freedraw element and recomputes its size.
func (n *Note) End(id string) error {
	el, ok := n.Element(id)
	if !ok {
		return fmt.Errorf("end %q: %w", id, ErrUnknownElement)
	}
	el.Normalize()
	bump(el, 0)
	return nil
}

// Delete removes the elements with the given ids and remembers each id as
// deleted now, or right after the element's own updated time when that is
// later. Ids the note does not hold are remembered too.
func (n *Note) Delete(ids []string) {
	now := time.Now().UnixMilli()
	drop := make(map[string]bool, len(ids))
	for _, id := range ids {
		drop[id] = true
		n.markDeleted(id, now)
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
	n.forgetOldDeleted(now)
}

// markDeleted remembers id as deleted at the given time, keeping a later
// time it already holds.
func (n *Note) markDeleted(id string, at int64) {
	if n.Kobodraw.Deleted == nil {
		n.Kobodraw.Deleted = map[string]int64{}
	}
	n.Kobodraw.Deleted[id] = max(n.Kobodraw.Deleted[id], at)
}

// forgetOldDeleted drops deleted ids older than deletedLife.
func (n *Note) forgetOldDeleted(now int64) {
	limit := now - deletedLife.Milliseconds()
	for id, at := range n.Kobodraw.Deleted {
		if at < limit {
			delete(n.Kobodraw.Deleted, id)
		}
	}
	if len(n.Kobodraw.Deleted) == 0 {
		n.Kobodraw.Deleted = nil
	}
}

// Merge folds a document from the tablet into the note, element by element.
// Of two copies of an element the one with the later updated time stays. An
// element one side deleted at or after the other side's updated time stays
// deleted. Elements keep the document's order, followed by the ones only the
// note held. The name, view and kobodraw block come from the document unless
// it is older than the note.
func (n *Note) Merge(snap *Note) (Merged, error) {
	if snap.ID() != n.ID() {
		return Merged{}, fmt.Errorf("snapshot id %q does not match note %q", snap.ID(), n.ID())
	}
	if err := snap.Validate(); err != nil {
		return Merged{}, err
	}
	diverged := false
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
	}
	merged := make([]excalidraw.Element, 0, max(len(n.Elements), len(snap.Elements)))
	seen := make(map[string]bool, len(snap.Elements))
	for _, el := range snap.Elements {
		seen[el.ID] = true
		pick := el.Clone()
		if own, ok := mine[el.ID]; ok && own.Updated > el.Updated {
			pick, diverged = own, true
		}
		if gone(pick) {
			diverged = true
			continue
		}
		delete(deleted, pick.ID)
		merged = append(merged, pick)
	}
	for _, el := range n.Elements {
		if seen[el.ID] || gone(el) {
			continue
		}
		delete(deleted, el.ID)
		merged = append(merged, el)
		diverged = true
	}
	updated := max(n.Kobodraw.Updated, snap.Kobodraw.Updated)
	if snap.Kobodraw.Updated >= n.Kobodraw.Updated {
		head := snap.Clone()
		head.Elements = nil
		*n = *head
	}
	n.Elements = merged
	n.Kobodraw.Updated = updated
	n.Kobodraw.Deleted = deleted
	n.forgetOldDeleted(time.Now().UnixMilli())
	changed := !sameStamps(before, merged) || !sameAppState(beforeApp, n.AppState) || !beforeMeta.Equal(n.Kobodraw)
	return Merged{Diverged: diverged, Changed: changed}, nil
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
// the Obsidian plugin needs, and the matching text blocks.
func (n *Note) obsidianCopy() (*Note, []excalidraw.TextBlock) {
	c := n.Clone()
	var blocks []excalidraw.TextBlock
	for i := range c.Elements {
		el := &c.Elements[i]
		if el.Type != excalidraw.Text {
			continue
		}
		el.ID = excalidraw.BlockID(n.ID(), el.ID)
		blocks = append(blocks, excalidraw.TextBlock{ID: el.ID, Text: el.Text})
	}
	return c, blocks
}

// Obsidian returns the note as a .excalidraw.md file for the Obsidian
// Excalidraw plugin. Text element ids are changed to 8 characters in this
// copy only, as the plugin requires.
func (n *Note) Obsidian() ([]byte, error) {
	c, blocks := n.obsidianCopy()
	scene, err := json.MarshalIndent(c, "", "\t")
	if err != nil {
		return nil, err
	}
	return excalidraw.ObsidianMarkdown(scene, blocks), nil
}

// SVG renders the note as a simple SVG preview.
func (n *Note) SVG() []byte {
	return excalidraw.SVG(n.Elements)
}
