package excalidraw

import (
	"encoding/json"
	"maps"
)

// written holds the fields MarshalJSON writes for each known type, and
// under "" the base fields, which it writes for every other type.
var written = func() map[Kind]map[string]json.RawMessage {
	out := map[Kind]map[string]json.RawMessage{}
	for _, k := range []Kind{"", Freedraw, Rectangle, Ellipse, Diamond, Line, Arrow, Text, Image, Frame} {
		b, _ := json.Marshal(Defaults(k))
		var fields map[string]json.RawMessage
		json.Unmarshal(b, &fields)
		out[k] = fields
	}
	return out
}()

// madeByPlugin are the fields the Obsidian plugin adds to a text for itself
// and works out from its Text Elements section each time it opens a file.
// Kept, they would tell it an old text after a change on the tablet.
var madeByPlugin = map[string]bool{"rawText": true, "hasTextLink": true}

// extra returns the fields of an element of type k that MarshalJSON would
// not write, nil when there are none.
func extra(k Kind, fields map[string]json.RawMessage) map[string]json.RawMessage {
	known, ok := written[k]
	if !ok {
		known = written[""]
	}
	var out map[string]json.RawMessage
	for key, raw := range fields {
		if _, ok := known[key]; ok || madeByPlugin[key] {
			continue
		}
		if out == nil {
			out = map[string]json.RawMessage{}
		}
		out[key] = raw
	}
	return out
}

// ExtraChanged reports whether e and o hold another value for a field in
// Extra. For a known type a field that only one of them has does not count
// (see AddExtra): apps add fields with their usual value to every element
// they open, and a copy from before that lacks them.
func (e Element) ExtraChanged(o Element) bool {
	if !e.Type.Known() && len(e.Extra) != len(o.Extra) {
		return true
	}
	for key, raw := range e.Extra {
		other, ok := o.Extra[key]
		if ok && !sameRaw(raw, other) || !ok && !e.Type.Known() {
			return true
		}
	}
	return false
}

// AddExtra gives e the fields of o's Extra it lacks, when both are of the
// same known type, and reports whether there were any. So a copy from an app
// or a tablet that does not have them takes nothing away.
func (e *Element) AddExtra(o Element) bool {
	if e.Type != o.Type || !e.Type.Known() {
		return false
	}
	var out map[string]json.RawMessage
	for key, raw := range o.Extra {
		if _, ok := e.Extra[key]; ok {
			continue
		}
		if out == nil {
			if out = maps.Clone(e.Extra); out == nil {
				out = map[string]json.RawMessage{}
			}
		}
		out[key] = raw
	}
	if out == nil {
		return false
	}
	e.Extra = out
	return true
}
