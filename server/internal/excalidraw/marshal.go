package excalidraw

import (
	"encoding/json"
	"math"
	"reflect"
	"slices"
	"strconv"
	"unicode/utf8"
)

// typeFields holds the known types, and for each the fields it has beside
// the base fields, in the order Excalidraw writes them. The base fields,
// which every element has, are the ones of Element down to customData.
var typeFields = map[Kind][]string{
	Freedraw:  {"points", "pressures", "simulatePressure", "lastCommittedPoint"},
	Rectangle: nil,
	Ellipse:   nil,
	Diamond:   nil,
	Line:      {"points", "lastCommittedPoint", "startBinding", "endBinding", "startArrowhead", "endArrowhead"},
	Arrow:     {"points", "lastCommittedPoint", "startBinding", "endBinding", "startArrowhead", "endArrowhead", "elbowed"},
	Text:      {"text", "originalText", "fontSize", "fontFamily", "textAlign", "verticalAlign", "containerId", "autoResize", "lineHeight"},
	Image:     {"status", "fileId", "scale", "crop"},
	Frame:     {"name"},
}

// fieldAt gives the place of a field in Element by its name in JSON.
var fieldAt = func() map[string]int {
	out := map[string]int{}
	t := reflect.TypeFor[Element]()
	for i := range t.NumField() {
		if name := t.Field(i).Tag.Get("json"); name != "" && name != "-" {
			out[name] = i
		}
	}
	return out
}()

// lastBase is the place of the last base field.
var lastBase = fieldAt["customData"]

// writtenField is a field of Element and its key as it stands in the JSON.
type writtenField struct {
	at  int
	key string
}

// written lists what MarshalJSON writes for each known type, in order, and
// under "" the base fields, all it writes for another type beside Extra.
var written = func() map[Kind][]writtenField {
	base := make([]writtenField, lastBase+1)
	for name, at := range fieldAt {
		if at <= lastBase {
			base[at] = writtenField{at, `"` + name + `":`}
		}
	}
	out := map[Kind][]writtenField{"": base}
	for kind, names := range typeFields {
		out[kind] = slices.Clone(base)
		for _, name := range names {
			out[kind] = append(out[kind], writtenField{fieldAt[name], `"` + name + `":`})
		}
	}
	return out
}()

// MarshalJSON writes the base fields plus only the fields of the element's
// type, then what Extra holds.
func (e Element) MarshalJSON() ([]byte, error) {
	return e.appendJSON(nil)
}

// AppendElements appends the elements to b as a JSON list, [] when there
// are none.
func AppendElements(b []byte, els []Element) ([]byte, error) {
	b = append(b, '[')
	for i := range els {
		if i > 0 {
			b = append(b, ',')
		}
		var err error
		if b, err = els[i].appendJSON(b); err != nil {
			return nil, err
		}
	}
	return append(b, ']'), nil
}

func (e *Element) appendJSON(b []byte) ([]byte, error) {
	kind := e.Type
	if !kind.Known() {
		kind = ""
	}
	v := reflect.ValueOf(e).Elem()
	sep := byte('{')
	var err error
	for _, f := range written[kind] {
		b = append(append(b, sep), f.key...)
		if b, err = appendField(b, v.Field(f.at).Addr().Interface()); err != nil {
			return nil, err
		}
		sep = ','
	}
	if len(e.Extra) == 0 {
		return append(b, '}'), nil
	}
	more, err := json.Marshal(e.Extra)
	if err != nil {
		return nil, err
	}
	return append(append(b, ','), more[1:]...), nil
}

// appendField appends the JSON of the field p points to, the same bytes
// json.Marshal gives, but [] for a missing list and null for missing raw
// JSON. What nearly all fields hold is written here, the rest by it.
func appendField(b []byte, p any) ([]byte, error) {
	switch p := p.(type) {
	case *string:
		return appendString(b, *p), nil
	case *Kind:
		return appendString(b, string(*p)), nil
	case **string:
		if *p != nil {
			return appendString(b, **p), nil
		}
		return append(b, "null"...), nil
	case *float64:
		return appendNumber(b, *p)
	case *int64:
		return strconv.AppendInt(b, *p, 10), nil
	case *bool:
		return strconv.AppendBool(b, *p), nil
	case *json.RawMessage:
		if raw := orNull(*p); usualRaw(raw) {
			return append(b, raw...), nil
		}
	case *[]string:
		if len(*p) == 0 {
			return append(b, "[]"...), nil
		}
	case *[]float64:
		return appendNumbers(b, *p)
	case *[]Point:
		b = append(b, '[')
		for i := range *p {
			if i > 0 {
				b = append(b, ',')
			}
			var err error
			if b, err = appendNumbers(b, (*p)[i][:]); err != nil {
				return nil, err
			}
		}
		return append(b, ']'), nil
	}
	more, err := json.Marshal(p)
	return append(b, more...), err
}

func appendNumbers(b []byte, list []float64) ([]byte, error) {
	b = append(b, '[')
	for i, f := range list {
		if i > 0 {
			b = append(b, ',')
		}
		var err error
		if b, err = appendNumber(b, f); err != nil {
			return nil, err
		}
	}
	return append(b, ']'), nil
}

func appendNumber(b []byte, f float64) ([]byte, error) {
	size := math.Abs(f)
	// Nearly all numbers of a drawing have at most three decimals. Such a
	// one has the digits of a whole number, and there are no other digits as
	// short: any two numbers of up to 15 digits differ as a float64.
	if n := math.Round(size * 1000); n < 1e15 && n/1000 == size {
		if math.Signbit(f) {
			b = append(b, '-')
		}
		b = strconv.AppendUint(b, uint64(n)/1000, 10)
		if part := uint64(n) % 1000; part > 0 {
			b = append(b, '.', byte('0'+part/100), byte('0'+part/10%10), byte('0'+part%10))
			for b[len(b)-1] == '0' {
				b = b[:len(b)-1]
			}
		}
		return b, nil
	}
	if size >= 1e-6 && size < 1e21 {
		return strconv.AppendFloat(b, f, 'f', -1, 64), nil
	}
	// Written with an exponent, or no number at all.
	more, err := json.Marshal(f)
	return append(b, more...), err
}

func appendString(b []byte, s string) []byte {
	for i := range len(s) {
		if c := s[i]; c < ' ' || c >= utf8.RuneSelf || c == '"' || c == '\\' || c == '<' || c == '>' || c == '&' {
			more, _ := json.Marshal(s)
			return append(b, more...)
		}
	}
	return append(append(append(b, '"'), s...), '"')
}

func orNull(raw json.RawMessage) json.RawMessage {
	if len(raw) == 0 {
		return jsonNull()
	}
	return raw
}

// usualRaw reports whether raw JSON is one of the two values nearly all
// elements have, which stand just as canonical and json.Marshal write them.
func usualRaw(raw json.RawMessage) bool {
	return string(raw) == "null" || string(raw) == customDataMark
}
