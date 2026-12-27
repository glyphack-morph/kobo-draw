package hub

import (
	"bytes"
	"cmp"
	"encoding/json"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// runTablet runs the tablet's own code (testdata/tablet.lua) and decodes
// each line it prints into a T.
func runTablet[T any](t *testing.T, mode string, in io.Reader) []T {
	t.Helper()
	luajit, err := exec.LookPath("luajit")
	if err != nil {
		t.Skip("luajit is not on PATH")
	}
	plugin, _ := filepath.Abs(cmp.Or(os.Getenv("KOBODRAW_PLUGIN_DIR"), "../../../app/kobodraw.koplugin"))
	cmd := exec.Command(luajit, "testdata/tablet.lua", plugin, mode)
	var stderr bytes.Buffer
	cmd.Stdin, cmd.Stderr = in, &stderr
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("tablet.lua %s: %v\n%s", mode, err, stderr.String())
	}
	var all []T
	for dec := json.NewDecoder(bytes.NewReader(out)); ; {
		var v T
		if err := dec.Decode(&v); err == io.EOF {
			return all
		} else if err != nil {
			t.Fatal(err)
		}
		all = append(all, v)
	}
}

// TestTabletLinesMakeTheSameNote feeds what the real tablet sends while it
// draws, undoes and erases to the hub: with no whole note after the first,
// the hub ends with the tablet's elements, in its order, drawn the same.
func TestTabletLinesMakeTheSameNote(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	for _, s := range runTablet[struct {
		Name, Start, What, Final, Sum string
		Lines                         []struct {
			Text string
			Mac  bool
		}
	}](t, "sessions", nil) {
		d.send(`{"t":"note","note":` + s.Start + `}`)
		var sent strings.Builder
		for _, l := range s.Lines {
			sent.WriteString(l.Text + "\n")
			if !l.Mac {
				d.send(l.Text)
				continue
			}
			d.sync()
			m, err := protocol.Parse([]byte(l.Text))
			if err != nil {
				t.Fatal(err)
			}
			ev := m.(protocol.NoteEvent)
			if err := h.store.Modify(ev.NoteID(), nil, func(n *note.Note) error { return n.Apply(ev) }); err != nil {
				t.Fatal(err)
			}
		}
		d.sync()
		want, err := note.Decode([]byte(s.Final))
		if err != nil {
			t.Fatalf("%s: %v", s.Name, err)
		}
		got, _ := h.store.Get(want.ID())
		if want.Sum() != s.Sum {
			t.Errorf("%s: the tablet's sum of its note is %s, the hub's %s", s.Name, s.Sum, want.Sum())
		}
		if got.Sum() != want.Sum() || !got.SameDrawing(want) || got.Kobodraw.Updated != want.Kobodraw.Updated {
			t.Fatalf("%s: %s\nthe tablet holds %s updated %d\nthe hub holds    %s updated %d\nsame drawing: %v\n%s", s.Name, s.What,
				stamps(want), want.Kobodraw.Updated, stamps(got), got.Kobodraw.Updated, got.SameDrawing(want), sent.String())
		}
	}
}

// TestOneExchangeAgrees sends the tablet's copy of a note to a hub that
// holds another one and folds the hub's answer in with the tablet's own code:
// both then hold the same elements in the same order, whatever either did
// before. A text in the tablet's copy is one the tablet cannot read, as it
// lacks its size, which the hub fills in.
func TestOneExchangeAgrees(t *testing.T) {
	now := time.Now().UnixMilli()
	old := now - 31*24*time.Hour.Milliseconds()
	el := func(id string, updated int64) excalidraw.Element { return elementOf(t, rectJSON(id, 0, updated)) }
	mark := func(id string, updated int64) excalidraw.Element {
		e := el(id, updated)
		e.CustomData = json.RawMessage(`{"kobodraw_highlight":{"n":1}}`)
		return e
	}
	text := func(id string, updated int64) excalidraw.Element {
		return elementOf(t, fmt.Sprintf(`{"id":%q,"type":"text","x":0,"y":0,"text":"a","updated":%d}`, id, updated))
	}
	erased := el("a", now+9)
	erased.IsDeleted = true
	type els = []excalidraw.Element
	type times = map[string]int64
	type pair struct {
		name       string
		tablet     els
		tabletGone times
		hub        els
		hubGone    times
		want       string
	}
	pairs := []pair{
		{"the same", els{el("a", now)}, nil, els{el("a", now)}, nil, "a "},
		{"changed on the Mac", els{el("a", now), el("b", now)}, nil, els{el("a", now+5), el("b", now)}, nil, "a b "},
		{"changed on the tablet", els{el("a", now+5)}, nil, els{el("a", now)}, nil, "a "},
		{"new on both", els{el("a", now), el("t", now)}, nil, els{el("m", now), el("a", now)}, nil, "a t m "},
		{"another order", els{el("b", now), el("a", now)}, nil, els{el("a", now), el("b", now)}, nil, "b a "},
		{"deleted on the Mac", els{el("a", now), el("b", now)}, nil, els{el("b", now)}, times{"a": now + 1}, "b "},
		{"deleted on the Mac a month ago", els{el("a", old-1), el("b", now)}, nil, els{el("b", now)}, times{"a": old}, "b "},
		{"deleted on the tablet", els{el("b", now)}, times{"a": now + 1}, els{el("a", now), el("b", now)}, nil, "b "},
		{"changed after its deletion", els{}, times{"a": now + 1}, els{el("a", now+5)}, nil, "a "},
		{"marked deleted on the hub", els{el("a", now), el("b", now)}, nil, els{erased, el("b", now)}, nil, "b "},
		{"highlight only on the hub", els{el("a", now)}, nil, els{mark("h", now), el("a", now)}, nil, "a "},
		{"highlight changed on the Mac", els{mark("h", now), el("a", now)}, nil, els{mark("h", now+5), el("a", now), el("m", now)}, nil, "h a m "},
		{"highlight deleted on the Mac", els{mark("h", now), el("a", now)}, nil, els{el("a", now)}, times{"h": now + 5}, "h a "},
		{"one the tablet cannot read", els{el("a", now), text("u", now), el("b", now)}, nil, els{el("a", now), text("u", now), el("b", now), el("m", now)}, nil, "a u b m "},
		{"one the tablet cannot read, deleted on the Mac", els{text("u", now), el("b", now)}, nil, els{el("b", now)}, times{"u": now + 1}, "b "},
	}
	// Any two copies: a few ids, each held or deleted at close times.
	r := rand.New(rand.NewPCG(1, 2))
	random := func(hub bool) (list els, gone times) {
		gone = times{}
		for _, i := range r.Perm(6) {
			id, at := string(rune('a'+i)), now+r.Int64N(4)
			switch r.IntN(7) {
			case 0:
			case 1:
				gone[id] = at
				if hub && r.IntN(3) == 0 {
					gone[id] = old
				}
			case 2:
				list = append(list, mark(id, at))
			case 3:
				list = append(list, el(id, old-1))
			case 4:
				list = append(list, text(id, at))
			default:
				list = append(list, el(id, at))
			}
		}
		return list, gone
	}
	for i := range 1000 {
		p := pair{name: fmt.Sprint("random ", i)}
		p.tablet, p.tabletGone = random(false)
		p.hub, p.hubGone = random(true)
		pairs = append(pairs, p)
	}

	h := startHub(t)
	var in bytes.Buffer
	ids := make([]string, len(pairs))
	before := make([]string, len(pairs))
	for i, p := range pairs {
		id := fmt.Sprint("pair-", i)
		tablet, hub := note.New(id, "n", 100), note.New(id, "n", 100+r.Int64N(3)-1)
		tablet.Elements, tablet.Kobodraw.Deleted = p.tablet, p.tabletGone
		hub.Elements, hub.Kobodraw.Deleted = p.hub, p.hubGone
		ids[i], before[i] = id, fmt.Sprintf("tablet %s%v, hub %s%v", stamps(tablet), p.tabletGone, stamps(hub), p.hubGone)
		if err := h.store.Modify(id, func() *note.Note { return hub }, func(*note.Note) error { return nil }); err != nil {
			t.Fatal(err)
		}
		doc := mustEncode(protocol.Snapshot{Note: tablet})
		doc = bytes.ReplaceAll(bytes.TrimSpace(doc), []byte(`"fontSize":20,`), nil)
		m, err := protocol.Parse(doc)
		if err != nil {
			t.Fatal(err)
		}
		reply, err := h.handleDevice(m)
		if err != nil {
			t.Fatalf("%s: %v", p.name, err)
		}
		_, merged := reply.(protocol.Snapshot)
		if held, _ := h.store.Get(id); merged != (held.Sum() != tablet.Sum()) {
			t.Errorf("%s: answered with a note: %v, from %s to %s", p.name, merged, before[i], stamps(held))
		}
		line := map[string]json.RawMessage{"tablet": noteOf(t, doc)}
		if merged {
			line["answer"] = noteOf(t, mustEncode(reply))
		}
		json.NewEncoder(&in).Encode(line)
	}
	folded := runTablet[struct{ Before, After string }](t, "fold", &in)
	if len(folded) != len(pairs) {
		t.Fatalf("the tablet took %d of %d answers", len(folded), len(pairs))
	}
	for i, sums := range folded {
		held, _ := h.store.Get(ids[i])
		if sums.After != held.Sum() {
			t.Fatalf("%s: no agreement from %s: tablet %s, hub %s %s", pairs[i].name, before[i], sums.After, held.Sum(), stamps(held))
		}
		if got := strings.Join(elementIDs(held.Elements), " ") + " "; pairs[i].want != "" && got != pairs[i].want {
			t.Errorf("%s: both hold %q, want %q", pairs[i].name, got, pairs[i].want)
		}
	}
}

// noteOf returns the document of an encoded note line.
func noteOf(t *testing.T, line []byte) json.RawMessage {
	t.Helper()
	var m struct{ Note json.RawMessage }
	if err := json.Unmarshal(line, &m); err != nil {
		t.Fatal(err)
	}
	return m.Note
}
