package excalidraw

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

// sameRead reads b with the reader and with the one it replaced and says
// how they differ, "" when they do not.
func sameRead(b []byte) string {
	if !json.Valid(b) {
		return ""
	}
	want, wantErr := oldRead(b)
	var got Element
	in := bytes.Clone(b)
	err := json.Unmarshal(in, &got)
	clear(in) // what was read must not point into it
	if (err == nil) != (wantErr == nil) {
		return fmt.Sprintf("error %v, was %v", err, wantErr)
	}
	if err != nil {
		return ""
	}
	// The old one took the spaces out of these when it had to mend a whole
	// number or to take fields of another type out. The writer does that.
	for _, e := range []*Element{&want, &got} {
		for _, raw := range []*json.RawMessage{&e.BoundElements, &e.CustomData, &e.LastCommittedPoint, &e.StartBinding, &e.EndBinding, &e.Crop} {
			*raw, _ = json.Marshal(*raw)
		}
	}
	if !reflect.DeepEqual(want, got) {
		return fmt.Sprintf("got  %+v\nwas  %+v", got, want)
	}
	return ""
}

func pick(r *rand.Rand, from ...string) string { return from[r.IntN(len(from))] }

// randomNumber makes numbers the way programs write them, tiny and huge ones
// too.
func randomNumber(r *rand.Rand) string {
	switch r.IntN(10) {
	case 0:
		return pick(r, "0", "-0", "0.0", "1", "-1", "1E+2", "1e-7", "12.50", "1e21", "5e-324", "1.7976931348623157e308", "0.1000000000000000055511151231257827")
	case 1:
		return strconv.Itoa(r.IntN(2000) - 1000)
	case 2:
		return strconv.FormatFloat(math.Float64frombits(r.Uint64()&^(1<<62)), 'g', -1, 64)
	case 3:
		return strconv.FormatFloat(r.NormFloat64()*1000, 'f', -1, 64)
	}
	return strconv.FormatFloat(r.NormFloat64()*1000, 'f', r.IntN(4), 64)
}

// randomString makes JSON strings, with escapes and with bytes that are no
// UTF-8.
func randomString(r *rand.Rand) string {
	out := `"`
	for range r.IntN(5) {
		out += pick(r, "a", "solid", "#1e1e1e", " ", "é", "سلام", "漢", "<", ">", "&", "\u2028", "\x7f", "\xff", "\xed\xa0\x80",
			`\n`, `\"`, `\\`, `\/`, `\u0041`, `\ud83d\ude00`, `\ud800`, `\u2029`, `\u0000`, "]", "}", ",")
	}
	return out + `"`
}

// randomElement makes the JSON of an element of any type: with fields left
// out, in any order, unknown, twice, in the wrong case and of the wrong type.
func randomElement(r *rand.Rand) []byte {
	space := func() string {
		if r.IntN(10) == 0 {
			return pick(r, " ", "\n\t", "\r\n  ")
		}
		return ""
	}
	list := func(item func() string) string {
		var items []string
		for range r.IntN(5) {
			items = append(items, space()+item()+space())
		}
		return "[" + space() + strings.Join(items, ",") + "]"
	}
	number := func() string { return randomNumber(r) }
	odd := func() string {
		return pick(r, "null", "null", "null", "true", "false", "0", "12.0", "1.5", "1e2", "-0", `"x"`, `"1.5"`, "[]", "{}", "[ ]", `[{"a":[1,"]}"]}]`,
			`{ "b" : "<&>\u2028" , "a":null}`, "123456789012345678901234567890", "1e400", "1e30", "[null,[1,2],null]", "[[1,2,3],[4]]")
	}
	wild := []int{0, 100, 10}[r.IntN(3)] // one odd value in so many, 0 for none
	value := func(of any) string {
		if wild > 0 && r.IntN(wild) == 0 {
			return odd()
		}
		switch of.(type) {
		case Kind:
			if k := allKinds[r.IntN(len(allKinds))]; k != "" {
				return `"` + string(k) + `"`
			}
			return pick(r, `""`, `"embeddable"`, `"Line"`, `"\u006cine"`)
		case string:
			return randomString(r)
		case *string:
			return pick(r, "null", randomString(r))
		case int, int64:
			return strconv.Itoa(r.IntN(1<<40)) + pick(r, "", "", "", ".0", ".5", "e0")
		case float64:
			return number()
		case bool:
			return pick(r, "true", "false")
		case []string:
			return list(func() string { return randomString(r) })
		case []Point:
			return list(func() string { return "[" + space() + number() + space() + "," + space() + number() + "]" })
		case []float64:
			return list(number)
		case [2]float64:
			return pick(r, "[1,1]", "[-1, 1]", "[2]", "[]", "[1,2,3]")
		case *Roundness:
			return pick(r, "null", `{"type":3}`, `{"value":8.5}`, `{"type":2,"value":1}`)
		}
		return pick(r, "null", "[]", `{"kobodraw":true}`, `[{"id":"t","type":"text"}]`, `{ "elementId": "a<b", "gap" :1.50 }`)
	}
	var fields []string
	add := func(key, value string) {
		fields = append(fields, space()+key+space()+":"+space()+value+space())
	}
	t := reflect.ValueOf(Element{})
	for name, at := range fieldAt {
		if r.IntN(4) == 0 {
			continue
		}
		key := name
		if wild > 0 && r.IntN(wild*3) == 0 {
			key = pick(r, strings.ToUpper(name), strings.ToUpper(name[:1])+name[1:], strings.Replace(name, "s", "ſ", 1), strings.Replace(name, "k", "\u212a", 1), `\u0069`+name[1:])
		}
		add(`"`+key+`"`, value(t.Field(at).Interface()))
		if wild > 0 && r.IntN(wild*3) == 0 {
			add(`"`+name+`"`, value(t.Field(at).Interface()))
		}
	}
	for range r.IntN(4) {
		add(pick(r, `"polygon"`, `"rawText"`, `"hasTextLink"`, `"strokeOptions"`, `"a\tb"`, `"é"`, `"<"`, `""`, randomString(r)), odd())
	}
	r.Shuffle(len(fields), func(i, j int) { fields[i], fields[j] = fields[j], fields[i] })
	return []byte("{" + space() + strings.Join(fields, ",") + "}")
}

// strangeElement reads a random element and puts things in it that no JSON
// gives: numbers that are none, missing lists, raw JSON that is broken or
// not compact.
func strangeElement(r *rand.Rand) Element {
	var el Element
	for json.Unmarshal(randomElement(r), &el) != nil {
	}
	raw := func() json.RawMessage {
		return json.RawMessage(pick(r, "", " ", "null", " null", "{", "[1 , 2]", `{"b":1, "a":"<\u003c>"}`, "[]", " [ ] ", customDataMark, "1.50", `"\u2028 "`))
	}
	for range r.IntN(3) {
		switch r.IntN(10) {
		case 0:
			el.X = []float64{math.NaN(), math.Inf(1), math.Inf(-1), 1e21, 999999999999999999999, 1e-6, 9.99e-7, math.Copysign(0, -1)}[r.IntN(8)]
		case 1:
			el.Points = append(el.Points, Point{math.Inf(1), 0})
		case 2:
			el.Points, el.Pressures, el.GroupIDs = nil, nil, nil
		case 3:
			el.Text, el.StrokeColor, el.Link = "\x00\xff\u2029\\<&>\"\t", "\x7fé", ptr("\xe2\x80")
		case 4:
			el.Extra = map[string]json.RawMessage{"z": raw(), "a<": nil}
		case 5:
			el.BoundElements = raw()
		case 6:
			el.CustomData = raw()
		case 7:
			el.StartBinding, el.EndBinding = raw(), raw()
		case 8:
			el.LastCommittedPoint, el.Crop = raw(), raw()
		case 9:
			el.Roundness = &Roundness{Type: 2, Value: ptr(math.NaN())}
		}
	}
	return el
}

// sameWritten writes el with the writer and with the one it replaced and
// says how they differ, "" when they do not.
func sameWritten(el Element) string {
	want, wantErr := oldWrite(el)
	got, err := AppendElements([]byte("before"), []Element{el, el})
	if (err == nil) != (wantErr == nil) {
		return fmt.Sprintf("error %v, was %v", err, wantErr)
	}
	if err == nil && string(got) != "before["+string(want)+","+string(want)+"]" {
		return fmt.Sprintf("got  %s\nwas  %s", got, want)
	}
	if got, err := json.Marshal(el); (err == nil) != (wantErr == nil) || !bytes.Equal(got, want) {
		return fmt.Sprintf("json.Marshal %s, was %s", got, want)
	}
	if got, want := el.Fingerprint(), oldPrint(el); got != want {
		return fmt.Sprintf("fingerprint %x, was %x", got, want)
	}
	return ""
}

func TestWritesAsBefore(t *testing.T) {
	r := rand.New(rand.NewPCG(5, 6))
	els := make([]Element, 0, 10000)
	for _, raw := range realElements(t) {
		els = append(els, decode(t, string(raw)))
	}
	for len(els) < cap(els) {
		els = append(els, strangeElement(r))
	}
	failed := 0
	for _, el := range els {
		if diff := sameWritten(el); diff != "" {
			t.Fatalf("%+v\n%s", el, diff)
		}
		if _, err := oldWrite(el); err != nil {
			failed++
		}
	}
	if failed < 500 || failed > 5000 {
		t.Errorf("%d of %d elements could not be written, want some", failed, len(els))
	}
}

func TestNumbersAsBefore(t *testing.T) {
	r := rand.New(rand.NewPCG(7, 8))
	check := func(f float64) {
		want, wantErr := json.Marshal(f)
		got, err := appendNumber(nil, f)
		if !bytes.Equal(got, want) || (err == nil) != (wantErr == nil) {
			t.Fatalf("%b: got %s %v, want %s %v", f, got, err, want, wantErr)
		}
	}
	for range 200000 {
		f := math.Float64frombits(r.Uint64())
		check(f)
		cents := float64(r.Int64N(1<<r.IntN(62)+1)) / []float64{1, 10, 100, 1000, 10000}[r.IntN(5)]
		for _, f := range []float64{cents, -cents, math.Nextafter(cents, 0), math.Nextafter(cents, math.Inf(1)), math.Abs(f)} {
			check(f)
		}
	}
}

// realElements returns every element of the files in testdata, here and of
// the hub: the tablet's, Excalidraw's own and the Obsidian plugin's.
func realElements(t testing.TB) []json.RawMessage {
	var out []json.RawMessage
	for _, name := range []string{"testdata/note-partial.json", "testdata/note.excalidraw", "../hub/testdata/editor-before.excalidraw", "../hub/testdata/editor-after.excalidraw"} {
		b, err := os.ReadFile(filepath.FromSlash(name))
		if err != nil {
			t.Fatal(err)
		}
		var doc struct{ Elements []json.RawMessage }
		if err := json.Unmarshal(b, &doc); err != nil || len(doc.Elements) == 0 {
			t.Fatalf("%s: %d elements, %v", name, len(doc.Elements), err)
		}
		out = append(out, doc.Elements...)
	}
	return out
}

func TestReadsAsBefore(t *testing.T) {
	for _, raw := range realElements(t) {
		if diff := sameRead(raw); diff != "" {
			t.Fatalf("%s\n%s", raw, diff)
		}
	}
	r := rand.New(rand.NewPCG(1, 2))
	read := 0
	for range 10000 {
		b := randomElement(r)
		if diff := sameRead(b); diff != "" {
			t.Fatalf("%s\n%s", b, diff)
		}
		if _, err := oldRead(b); err == nil {
			read++
		}
	}
	if read < 2000 || read > 9000 {
		t.Errorf("%d of 10000 elements could be read, want many of both", read)
	}
}

// FuzzRead looks for JSON the two readers take differently, and for bytes,
// JSON or not, on which the new one does not stop.
func FuzzRead(f *testing.F) {
	for _, raw := range realElements(f) {
		f.Add([]byte(raw))
	}
	r := rand.New(rand.NewPCG(3, 4))
	for range 200 {
		f.Add(randomElement(r))
	}
	for _, s := range []string{"null", "5", "[]", `{`, `{"a`, `{"a\`, `{"a":`, `{"a":[`, `{"a":"\`, `{"points":[[1,2],`, `{"type":"line","points":[[1,2],[3,4]],"points":[[5,6]],"points":[[7,8],null]}`} {
		f.Add([]byte(s))
	}
	f.Fuzz(func(t *testing.T, b []byte) {
		if diff := sameRead(b); diff != "" {
			t.Fatal(diff)
		}
		var el Element
		el.UnmarshalJSON(b)
	})
}
