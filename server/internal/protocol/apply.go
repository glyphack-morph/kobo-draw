package protocol

import (
	"fmt"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

func (m Begin) NoteID() string  { return m.Note }
func (m Pts) NoteID() string    { return m.Note }
func (m End) NoteID() string    { return m.Note }
func (m Add) NoteID() string    { return m.Note }
func (m Update) NoteID() string { return m.Note }
func (m Delete) NoteID() string { return m.Note }
func (m View) NoteID() string   { return m.Note }
func (m Rename) NoteID() string { return m.Note }
func (m Touch) NoteID() string  { return m.Note }
func (m Snapshot) NoteID() string {
	if m.Note == nil {
		return ""
	}
	return m.Note.ID()
}

// ApplyTo starts the freedraw element, replacing any element with the same id.
func (m Begin) ApplyTo(n *note.Note) error {
	if m.El.Type != excalidraw.Freedraw {
		return fmt.Errorf("begin %s: element is a %s, not freedraw", m.El.ID, m.El.Type)
	}
	return n.Put(m.El.Clone())
}

// ApplyTo appends the points to the stroke.
func (m Pts) ApplyTo(n *note.Note) error {
	return n.AppendPoints(m.ID, m.Points, m.Pressures)
}

// ApplyTo finishes the element and recomputes its size.
func (m End) ApplyTo(n *note.Note) error {
	return n.End(m.ID, int64(m.Updated))
}

// ApplyTo stores the element at its place, or in the place of one with the
// same id.
func (m Add) ApplyTo(n *note.Note) error {
	return n.PutAbove(m.El.Clone(), m.After)
}

// ApplyTo stores the element, adding it when it does not exist yet.
func (m Update) ApplyTo(n *note.Note) error {
	return n.Put(m.El.Clone())
}

// ApplyTo removes the listed elements.
func (m Delete) ApplyTo(n *note.Note) error {
	n.Delete(m.IDs, int64(m.At))
	return nil
}

// ApplyTo sets the note view.
func (m View) ApplyTo(n *note.Note) error {
	return n.SetView(m.ScrollX, m.ScrollY, m.Zoom)
}

// ApplyTo renames the note.
func (m Rename) ApplyTo(n *note.Note) error {
	n.Rename(m.Name)
	return nil
}

// ApplyTo raises the note's updated time.
func (m Touch) ApplyTo(n *note.Note) error {
	n.Touch(int64(m.Updated))
	return nil
}

// ApplyTo merges the snapshot into the note.
func (m Snapshot) ApplyTo(n *note.Note) error {
	if m.Note == nil {
		return fmt.Errorf("note message without a note")
	}
	_, err := n.Merge(m.Note)
	return err
}
