package excalidraw

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"strconv"
)

// The reader of an element as it was before unmarshal.go: Go's own JSON
// package, first into a map and then into the struct. The tests compare the
// two on the same input.

var oldWritten = func() map[Kind]map[string]json.RawMessage {
	out := map[Kind]map[string]json.RawMessage{}
	for _, k := range allKinds {
		b, _ := json.Marshal(Defaults(k))
		var fields map[string]json.RawMessage
		json.Unmarshal(b, &fields)
		out[k] = fields
	}
	return out
}()

// allKinds are the known types, and "" for all others.
var allKinds = []Kind{"", Freedraw, Rectangle, Ellipse, Diamond, Line, Arrow, Text, Image, Frame}

func oldExtra(k Kind, fields map[string]json.RawMessage) map[string]json.RawMessage {
	known, ok := oldWritten[k]
	if !ok {
		known = oldWritten[""]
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

func oldRead(b []byte) (Element, error) {
	var e Element
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(b, &fields); err != nil {
		return e, err
	}
	var kind Kind
	if raw, ok := fields["type"]; ok {
		if err := json.Unmarshal(raw, &kind); err != nil {
			return e, err
		}
	}
	e = Defaults(kind)
	more := oldExtra(kind, fields)
	if !kind.Known() && len(more) > 0 {
		for key := range more {
			delete(fields, key)
		}
		var err error
		if b, err = json.Marshal(fields); err != nil {
			return e, err
		}
	}
	b, err := oldWholeNumbers(b, fields)
	if err != nil {
		return e, fmt.Errorf("element: %w", err)
	}
	type plain Element
	if err := json.Unmarshal(b, (*plain)(&e)); err != nil {
		return e, fmt.Errorf("element: %w", err)
	}
	e.Extra = more
	e.Normalize()
	return e, nil
}

func oldWholeNumbers(b []byte, fields map[string]json.RawMessage) ([]byte, error) {
	changed := false
	for _, key := range []string{"seed", "version", "versionNonce", "updated", "fontFamily"} {
		raw, ok := fields[key]
		if !ok || !bytes.ContainsAny(raw, ".eE") {
			continue
		}
		f, err := strconv.ParseFloat(string(raw), 64)
		if err != nil {
			continue
		}
		fields[key] = json.RawMessage(strconv.FormatInt(int64(math.Round(f)), 10))
		changed = true
	}
	if !changed {
		return b, nil
	}
	return json.Marshal(fields)
}
