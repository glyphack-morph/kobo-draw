package note

import (
	"encoding/json"
	"slices"

	"kobodraw/internal/excalidraw"
)

// Clip returns a copy of the note that holds only the elements with the
// given ids, in drawing order, and the texts bound to them. Ids the note
// does not hold are skipped. References to elements left out (bound
// elements, arrow bindings, a text's container) are dropped, so the copy is
// a complete drawing of its own. The name, files map and kobodraw block are
// kept; EncodeClip leaves the kobodraw block out.
func (n *Note) Clip(ids []string) *Note {
	want := make(map[string]bool, len(ids))
	for _, id := range ids {
		want[id] = true
	}
	keep := map[string]bool{}
	for _, el := range n.Elements {
		if el.IsDeleted {
			continue
		}
		if want[el.ID] || (el.ContainerID != nil && want[*el.ContainerID]) {
			keep[el.ID] = true
		}
	}
	c := *n
	c.Elements = []excalidraw.Element{}
	for _, el := range n.Elements {
		if keep[el.ID] && !el.IsDeleted {
			c.Elements = append(c.Elements, withoutOutsideRefs(el.Clone(), keep))
		}
	}
	c.Files = Files{}
	for _, id := range c.FileIDs() {
		if meta, ok := n.Files[id]; ok {
			c.Files[id] = meta
		}
	}
	c.Kobodraw.Deleted = nil
	c.Kobodraw.Book = nil
	return &c
}

// withoutOutsideRefs drops the references of el to elements that are not
// in keep: entries of boundElements, arrow bindings and a text's
// container.
func withoutOutsideRefs(el excalidraw.Element, keep map[string]bool) excalidraw.Element {
	if len(el.BoundElements) > 0 {
		var bound []json.RawMessage
		if json.Unmarshal(el.BoundElements, &bound) == nil {
			kept := slices.DeleteFunc(bound, func(raw json.RawMessage) bool {
				return !keep[refID(raw, "id")]
			})
			if len(kept) == 0 {
				el.BoundElements = nil
			} else if b, err := json.Marshal(kept); err == nil {
				el.BoundElements = b
			}
		}
	}
	if len(el.StartBinding) > 0 && !keep[refID(el.StartBinding, "elementId")] {
		el.StartBinding = nil
	}
	if len(el.EndBinding) > 0 && !keep[refID(el.EndBinding, "elementId")] {
		el.EndBinding = nil
	}
	if el.ContainerID != nil && !keep[*el.ContainerID] {
		el.ContainerID = nil
	}
	return el
}

// refID reads the string field key of a JSON object, or "" when raw is
// not such an object.
func refID(raw json.RawMessage, key string) string {
	var obj map[string]json.RawMessage
	if json.Unmarshal(raw, &obj) != nil {
		return ""
	}
	var id string
	if json.Unmarshal(obj[key], &id) != nil {
		return ""
	}
	return id
}

// EncodeClip returns the note as a plain Excalidraw document for sharing:
// its elements, a white background and files, the pictures with their
// bytes. It has no kobodraw block, so nothing takes it for a note of the
// hub, and no view, so Excalidraw shows the drawing where it lies.
func (n *Note) EncodeClip(files map[string]FileData) ([]byte, error) {
	if files == nil {
		files = map[string]FileData{}
	}
	type appState struct {
		ViewBackgroundColor string   `json:"viewBackgroundColor"`
		GridSize            *float64 `json:"gridSize"`
	}
	return json.MarshalIndent(struct {
		Type     string               `json:"type"`
		Version  int                  `json:"version"`
		Source   string               `json:"source"`
		Elements []excalidraw.Element `json:"elements"`
		AppState appState             `json:"appState"`
		Files    map[string]FileData  `json:"files"`
	}{"excalidraw", 2, DefaultSource, n.Elements, appState{ViewBackgroundColor: "#ffffff"}, files}, "", "  ")
}
