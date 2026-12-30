package excalidraw

import (
	"bytes"
	"encoding/json"
	"errors"
	"hash/fnv"
	"strings"
)

// Scene is a drawing an Excalidraw app saved: a .excalidraw document, or
// the Drawing section of a .excalidraw.md file. Elements stay raw so one
// bad element does not spoil the rest.
type Scene struct {
	Type     string                     `json:"type"`
	Elements []json.RawMessage          `json:"elements"`
	Files    map[string]json.RawMessage `json:"files"`
	Kobodraw *struct {
		ID string `json:"id"`
	} `json:"kobodraw"`
}

// ParseScene reads a scene. Apps other than the hub drop the kobodraw
// block when they save, so NoteID may be empty.
func ParseScene(b []byte) (*Scene, error) {
	var s Scene
	if err := json.Unmarshal(b, &s); err != nil {
		return nil, err
	}
	if s.Type != "excalidraw" {
		return nil, errors.New("not an Excalidraw drawing")
	}
	return &s, nil
}

// NoteID returns the id in the scene's kobodraw block, or "".
func (s *Scene) NoteID() string {
	if s.Kobodraw == nil {
		return ""
	}
	return s.Kobodraw.ID
}

// DataURL returns the data URL the files map holds for a picture.
func (s *Scene) DataURL(fileID string) (string, bool) {
	var f struct {
		DataURL string `json:"dataURL"`
	}
	if json.Unmarshal(s.Files[fileID], &f) != nil || !strings.HasPrefix(f.DataURL, "data:") {
		return "", false
	}
	return f.DataURL, true
}

// DecodeElements decodes the scene's elements, completed like the
// device's (see Element.UnmarshalJSON). It returns how many could not be
// decoded at all.
func (s *Scene) DecodeElements() ([]Element, int) {
	out := make([]Element, 0, len(s.Elements))
	failed := 0
	for _, raw := range s.Elements {
		var el Element
		if el.UnmarshalJSON(raw) != nil {
			failed++
			continue
		}
		out = append(out, el)
	}
	return out, failed
}

// Fingerprint is a hash of what an element draws and holds, as far as a
// trip through an Excalidraw app keeps it. Left out: version,
// versionNonce, updated and seed, which apps set on their own, the
// fractional index Excalidraw gives elements that have none, an image's
// status and isDeleted. An empty boundElements list counts as none, and
// raw JSON fields count by their values, not by how they are written. Extra
// counts only for a type that is not Known: apps add fields to the others
// when they open them (see ExtraChanged).
func (e Element) Fingerprint() uint64 {
	e.Version, e.VersionNonce, e.Updated, e.Seed, e.Index, e.Status, e.IsDeleted = 0, 0, 0, 0, nil, "", false
	e.BoundElements = canonical(e.BoundElements, true)
	e.CustomData = canonical(e.CustomData, false)
	e.LastCommittedPoint = canonical(e.LastCommittedPoint, false)
	e.StartBinding = canonical(e.StartBinding, false)
	e.EndBinding = canonical(e.EndBinding, false)
	e.Crop = canonical(e.Crop, false)
	more := e.Extra
	e.Extra = nil
	if !e.Type.Known() && len(more) > 0 {
		e.Extra = make(map[string]json.RawMessage, len(more))
		for key, raw := range more {
			e.Extra[key] = canonical(raw, false)
		}
	}
	b, _ := e.appendJSON(nil)
	h := fnv.New64a()
	h.Write(b)
	return h.Sum64()
}

// canonical writes a raw JSON value with sorted keys and no spaces, null
// when it is missing, and null for an empty list when emptyIsNull is set.
func canonical(raw json.RawMessage, emptyIsNull bool) json.RawMessage {
	if raw = orNull(raw); usualRaw(raw) {
		return raw
	}
	v, ok := decodeRaw(raw)
	if !ok {
		return raw
	}
	if list, isList := v.([]any); v == nil || (emptyIsNull && isList && len(list) == 0) {
		return jsonNull()
	}
	b, err := json.Marshal(v)
	if err != nil {
		return raw
	}
	return b
}

// decodeRaw decodes a raw JSON value keeping numbers as they are written.
// A missing value is null.
func decodeRaw(raw json.RawMessage) (any, bool) {
	if len(bytes.TrimSpace(raw)) == 0 {
		return nil, true
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	var v any
	if d.Decode(&v) != nil {
		return nil, false
	}
	return v, true
}

// RenameIDs gives each element whose id is a key of m the id m maps it
// to, and makes every reference to such an id follow: a text's
// containerId, the ids listed in boundElements and the elementId of an
// arrow's bindings.
func RenameIDs(els []Element, m map[string]string) {
	if len(m) == 0 {
		return
	}
	for i := range els {
		el := &els[i]
		if to, ok := m[el.ID]; ok {
			el.ID = to
		}
		if el.ContainerID != nil {
			if to, ok := m[*el.ContainerID]; ok {
				el.ContainerID = &to
			}
		}
		el.BoundElements = renameRefs(el.BoundElements, "id", m)
		el.StartBinding = renameRefs(el.StartBinding, "elementId", m)
		el.EndBinding = renameRefs(el.EndBinding, "elementId", m)
	}
}

// renameRefs renames the ids under key in a raw object or list of
// objects. The value comes back as it was when nothing is renamed.
func renameRefs(raw json.RawMessage, key string, m map[string]string) json.RawMessage {
	v, ok := decodeRaw(raw)
	if !ok || v == nil {
		return raw
	}
	objs, isList := v.([]any)
	if !isList {
		objs = []any{v}
	}
	changed := false
	for _, o := range objs {
		obj, isObj := o.(map[string]any)
		if !isObj {
			continue
		}
		if id, isStr := obj[key].(string); isStr {
			if to, found := m[id]; found {
				obj[key], changed = to, true
			}
		}
	}
	if !changed {
		return raw
	}
	b, err := json.Marshal(v)
	if err != nil {
		return raw
	}
	return b
}
