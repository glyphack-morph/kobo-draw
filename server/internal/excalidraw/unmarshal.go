package excalidraw

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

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

// member is one field of an element's JSON.
type member struct {
	key, raw []byte
	// at is the place in Element of the field key names, -1 for none.
	at int
	// folded says key is the field's name but for upper and lower case.
	folded bool
}

// UnmarshalJSON reads an element that may hold only the fields the device
// owns. Missing fields get the defaults for the element's type, and derived
// fields are recomputed with Normalize. As for any UnmarshalJSON, b must be
// valid JSON.
func (e *Element) UnmarshalJSON(b []byte) error {
	var room [48]member
	fields, twice, err := members(b, room[:0])
	if err != nil {
		return err
	}
	var kind Kind
	for _, m := range slices.Backward(fields) {
		if string(m.key) == "type" {
			if err := setField(&kind, m.raw); err != nil {
				return fmt.Errorf("element: type: %w", err)
			}
			break
		}
	}
	*e = Defaults(kind)
	known := kind.Known()
	base := written[""]
	if known {
		base = written[kind]
	}
	for _, m := range fields {
		if m.at >= 0 && !m.folded && base[m.at] || madeByPlugin[string(m.key)] {
			continue
		}
		if e.Extra == nil {
			e.Extra = map[string]json.RawMessage{}
		}
		e.Extra[string(m.key)] = bytes.Clone(m.raw)
	}
	mend := true
	if twice {
		fields, mend = settle(fields, !known && e.Extra != nil)
	}
	v := reflect.ValueOf(e).Elem()
	for _, m := range fields {
		// A field of another type may have the name of one here, and be
		// something else.
		if m.at < 0 || !known && (m.folded || !base[m.at]) {
			continue
		}
		if whole, ok := wholeNumber(m); ok && mend {
			m.raw = whole
		}
		if err := setField(v.Field(m.at).Addr().Interface(), m.raw); err != nil {
			return fmt.Errorf("element: %s: %w", m.key, err)
		}
	}
	e.Normalize()
	return nil
}

// members appends the fields of the JSON object b to out. twice reports
// whether two of them name the same field of Element.
func members(b []byte, out []member) (_ []member, twice bool, err error) {
	if string(b) == "null" {
		return nil, false, nil
	}
	var seen [64]bool // by place in Element, which has fewer fields
	r := reader{b: b}
	ok := r.take('{')
	for ok && r.peek() == '"' {
		name := r.value()
		if ok = r.take(':'); !ok {
			break
		}
		m := member{raw: r.value()}
		if m.key, ok = plainString(name); !ok {
			var key string
			ok = json.Unmarshal(name, &key) == nil
			m.key = []byte(key)
		}
		var exact bool
		if m.at, exact = fieldAt[string(m.key)]; !exact {
			m.at, m.folded = foldedAt(string(m.key))
		}
		if m.at >= 0 {
			twice = twice || seen[m.at]
			seen[m.at] = true
		}
		out = append(out, m)
		if !r.take(',') {
			break
		}
	}
	if !ok || !r.take('}') {
		return nil, false, errors.New("element: not a JSON object")
	}
	return out, twice, nil
}

// foldedAt finds the field whose name is key but for upper and lower case,
// which JSON in Go takes as that field too.
func foldedAt(key string) (int, bool) {
	for name, at := range fieldAt {
		if strings.EqualFold(name, key) {
			return at, true
		}
	}
	return -1, false
}

// settle says what counts of fields that name a field of Element twice,
// which no program writes: all of them in turn, or, with redo or when a
// whole number needs mending, the last of each key, by key. mend says that
// whole numbers may be mended.
func settle(fields []member, redo bool) (_ []member, mend bool) {
	last := slices.Clone(fields)
	slices.SortStableFunc(last, func(a, b member) int { return bytes.Compare(a.key, b.key) })
	n := 0
	for i, m := range last {
		if i+1 < len(last) && bytes.Equal(m.key, last[i+1].key) {
			continue
		}
		if _, ok := wholeNumber(m); ok {
			redo = true
		}
		last[n] = m
		n++
	}
	if redo {
		return last[:n], true
	}
	return fields, false
}

// wholeNumber returns the value of an integer field written as a float as a
// plain integer. Some JSON encoders write large whole numbers with a
// fractional zero, like 1794242717442.0, which Go refuses to read into one.
func wholeNumber(m member) ([]byte, bool) {
	switch string(m.key) {
	case "seed", "version", "versionNonce", "updated", "fontFamily":
		if !bytes.ContainsAny(m.raw, ".eE") {
			return nil, false
		}
		f, err := strconv.ParseFloat(string(m.raw), 64)
		return strconv.AppendInt(nil, int64(math.Round(f)), 10), err == nil
	}
	return nil, false
}

// setField reads the JSON value raw into the field p points to, as
// json.Unmarshal does. The values nearly all fields hold are read here,
// without its set up and its passes; whatever is not one of them goes to it.
func setField(p any, raw []byte) error {
	null := string(raw) == "null"
	switch p := p.(type) {
	case *string:
		if s, ok := plainString(raw); ok {
			if string(s) != *p { // often the default already
				*p = string(s)
			}
			return nil
		}
	case *Kind:
		return setField((*string)(p), raw)
	case **string:
		if s, ok := plainString(raw); ok || null {
			*p = nil
			if ok {
				*p = ptr(string(s))
			}
			return nil
		}
	case *float64:
		if f, err := strconv.ParseFloat(string(raw), 64); err == nil {
			*p = f
			return nil
		}
	case *int64:
		if n, err := strconv.ParseInt(string(raw), 10, 64); err == nil {
			*p = n
			return nil
		}
	case *bool:
		if string(raw) == "true" || string(raw) == "false" {
			*p = raw[0] == 't'
			return nil
		}
	case *json.RawMessage:
		*p = append((*p)[:0], raw...)
		return nil
	case **Roundness:
		if null {
			*p = nil
			return nil
		}
	case *[]string:
		if string(raw) == "[]" {
			*p = []string{}
			return nil
		}
	case *[]Point:
		if out, ok := plainPoints(raw, (*p)[:0]); ok {
			*p = out
			return nil
		}
	case *[]float64:
		if out, ok := plainNumbers(raw, (*p)[:0]); ok {
			*p = out
			return nil
		}
	}
	return json.Unmarshal(raw, p)
}

// plainString returns what a JSON string without escapes holds.
func plainString(raw []byte) ([]byte, bool) {
	if len(raw) < 2 || raw[0] != '"' || bytes.IndexByte(raw, '\\') >= 0 || !utf8.Valid(raw) {
		return nil, false
	}
	return raw[1 : len(raw)-1], true
}

// plainPoints appends to out the points of a list of one or more pairs of
// numbers.
func plainPoints(raw []byte, out []Point) ([]Point, bool) {
	out = slices.Grow(out, bytes.Count(raw, []byte("[")))
	r := reader{b: raw}
	for ok := r.take('['); ok; ok = r.take(',') {
		var p Point
		if !r.take('[') || !r.number(&p[0]) || !r.take(',') || !r.number(&p[1]) || !r.take(']') {
			return nil, false
		}
		out = append(out, p)
	}
	return out, r.take(']')
}

// plainNumbers is plainPoints for a list of numbers.
func plainNumbers(raw []byte, out []float64) ([]float64, bool) {
	out = slices.Grow(out, bytes.Count(raw, []byte(","))+1)
	r := reader{b: raw}
	for ok := r.take('['); ok; ok = r.take(',') {
		var f float64
		if !r.number(&f) {
			return nil, false
		}
		out = append(out, f)
	}
	return out, r.take(']')
}

// reader steps through valid JSON. At the end of b it finds only 0 bytes,
// so in broken JSON it goes wrong but never past the end.
type reader struct {
	b []byte
	i int
}

// peek returns the next byte that is not space.
func (r *reader) peek() byte {
	for ; r.i < len(r.b); r.i++ {
		if c := r.b[r.i]; c > ' ' {
			return c
		}
	}
	return 0
}

// take steps over c when it is the next byte.
func (r *reader) take(c byte) bool {
	if r.peek() != c {
		return false
	}
	r.i++
	return true
}

// number steps over the next value when it is a number and sets f to it.
func (r *reader) number(f *float64) bool {
	var err error
	*f, err = strconv.ParseFloat(string(r.value()), 64)
	return err == nil
}

// value steps over the next value and returns its bytes.
func (r *reader) value() []byte {
	c, start := r.peek(), r.i
	switch c {
	case '"':
		r.skipString()
	case '[', '{':
		for depth := 0; r.i < len(r.b); {
			switch r.b[r.i] {
			case '"':
				r.skipString()
				continue
			case '[', '{':
				depth++
			case ']', '}':
				depth--
			}
			r.i++
			if depth == 0 {
				break
			}
		}
	default:
		for r.i < len(r.b) && r.b[r.i] > ' ' && r.b[r.i] != ',' && r.b[r.i] != ']' && r.b[r.i] != '}' {
			r.i++
		}
	}
	return r.b[start:r.i]
}

// skipString steps over the string that begins here.
func (r *reader) skipString() {
	for r.i++; r.i < len(r.b); r.i++ {
		switch r.b[r.i] {
		case '\\':
			r.i++
		case '"':
			r.i++
			return
		}
	}
	r.i = len(r.b)
}
