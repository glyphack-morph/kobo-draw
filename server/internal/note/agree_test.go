package note_test

import (
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"os"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// TestSumVectors checks the fingerprint against the cases the tablet's
// tests check too.
func TestSumVectors(t *testing.T) {
	b, err := os.ReadFile("../../../tests/sum_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Name     string
		Elements []struct {
			ID      string
			Updated int64
		}
		Sum string
	}
	if err := json.Unmarshal(b, &cases); err != nil || len(cases) == 0 {
		t.Fatalf("%d cases, %v", len(cases), err)
	}
	for _, c := range cases {
		n := note.New(noteID, "n", 1)
		for _, el := range c.Elements {
			n.Elements = append(n.Elements, excalidraw.Element{ID: el.ID, Updated: el.Updated})
		}
		if got := n.Sum(); got != c.Sum {
			t.Errorf("%s: sum %s, want %s", c.Name, got, c.Sum)
		}
	}
}

// foldIn merges the hub's answer into the tablet's copy by the rules of
// Note:merge_document in ink.lua, with the highlight copies in their places.
func foldIn(tablet, answer *note.Note) {
	own := map[string]excalidraw.Element{}
	for _, el := range tablet.Elements {
		own[el.ID] = el
	}
	deleted := map[string]int64{}
	for _, times := range []map[string]int64{tablet.Kobodraw.Deleted, answer.Kobodraw.Deleted} {
		for id, at := range times {
			if !note.IsHighlight(own[id]) {
				deleted[id] = max(deleted[id], at)
			}
		}
	}
	var merged []excalidraw.Element
	seen := map[string]bool{}
	keep := func(el excalidraw.Element) {
		if at, ok := deleted[el.ID]; !ok || at < el.Updated {
			merged = append(merged, el)
		}
	}
	for _, el := range answer.Elements {
		mine, held := own[el.ID]
		switch {
		case el.IsDeleted, note.IsHighlight(el) && !held:
			continue
		case held && (note.IsHighlight(el) || note.IsHighlight(mine) || mine.Updated >= el.Updated):
			el = mine
		}
		seen[el.ID] = true
		keep(el)
	}
	for _, el := range tablet.Elements {
		if !seen[el.ID] {
			keep(el)
		}
	}
	tablet.Elements = merged
}

// agree exchanges the tablet's copy once and checks that both sides then
// hold the same elements in the same order.
func agree(t *testing.T, name string, tablet, hub *note.Note) {
	t.Helper()
	before := fmt.Sprintf("tablet %s%v, hub %s%v", stamps(tablet), tablet.Kobodraw.Deleted, stamps(hub), hub.Kobodraw.Deleted)
	sent := tablet.Sum()
	res, err := hub.Merge(tablet.Clone())
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	if res.Diverged != (hub.Sum() != sent) {
		t.Errorf("%s: diverged %v, hub %s, sent %s", name, res.Diverged, hub.Sum(), sent)
	}
	if res.Diverged {
		foldIn(tablet, hub)
	}
	if tablet.Sum() != hub.Sum() {
		t.Errorf("%s: no agreement from %s: tablet %s, hub %s", name, before, stamps(tablet), stamps(hub))
	}
}

func stamps(n *note.Note) string {
	out := ""
	for _, el := range n.Elements {
		mark := ""
		if note.IsHighlight(el) {
			mark = "h"
		}
		out += fmt.Sprintf("%s%s@%d ", el.ID, mark, el.Updated)
	}
	return out
}

func TestMergeReachesAgreement(t *testing.T) {
	now := time.Now().UnixMilli()
	old := now - 31*24*time.Hour.Milliseconds()
	el := func(id string, updated int64) excalidraw.Element { return box(t, id, updated) }
	mark := func(id string, updated int64) excalidraw.Element {
		e := box(t, id, updated)
		e.CustomData = json.RawMessage(`{"kobodraw_highlight":{"n":1}}`)
		return e
	}
	erased := el("a", now+9)
	erased.IsDeleted = true
	type els = []excalidraw.Element
	type times = map[string]int64
	for name, c := range map[string]struct {
		tablet     els
		tabletGone times
		hub        els
		hubGone    times
		want       string
	}{
		"the same":                       {els{el("a", now)}, nil, els{el("a", now)}, nil, "a "},
		"changed on the Mac":             {els{el("a", now), el("b", now)}, nil, els{el("a", now+5), el("b", now)}, nil, "a b "},
		"changed on the tablet":          {els{el("a", now+5)}, nil, els{el("a", now)}, nil, "a "},
		"new on both":                    {els{el("a", now), el("t", now)}, nil, els{el("m", now), el("a", now)}, nil, "a t m "},
		"another order":                  {els{el("b", now), el("a", now)}, nil, els{el("a", now), el("b", now)}, nil, "b a "},
		"deleted on the Mac":             {els{el("a", now), el("b", now)}, nil, els{el("b", now)}, times{"a": now + 1}, "b "},
		"deleted on the Mac a month ago": {els{el("a", old-1), el("b", now)}, nil, els{el("b", now)}, times{"a": old}, "b "},
		"deleted on the tablet":          {els{el("b", now)}, times{"a": now + 1}, els{el("a", now), el("b", now)}, nil, "b "},
		"changed after its deletion":     {els{}, times{"a": now + 1}, els{el("a", now+5)}, nil, "a "},
		"marked deleted on the hub":      {els{el("a", now), el("b", now)}, nil, els{erased, el("b", now)}, nil, "b "},
		"highlight only on the hub":      {els{el("a", now)}, nil, els{mark("h", now), el("a", now)}, nil, "a "},
		"highlight changed on the Mac":   {els{mark("h", now), el("a", now)}, nil, els{mark("h", now+5), el("a", now), el("m", now)}, nil, "h a m "},
		"highlight deleted on the Mac":   {els{mark("h", now), el("a", now)}, nil, els{el("a", now)}, times{"h": now + 5}, "h a "},
	} {
		tablet, hub := note.New(noteID, "n", 100), note.New(noteID, "n", 100)
		tablet.Elements, tablet.Kobodraw.Deleted = c.tablet, c.tabletGone
		hub.Elements, hub.Kobodraw.Deleted = c.hub, c.hubGone
		agree(t, name, tablet, hub)
		if got := ids(hub); got != c.want {
			t.Errorf("%s: hub holds %q, want %q", name, got, c.want)
		}
	}

	// Any two copies: a few ids, each held or deleted at close times.
	r := rand.New(rand.NewPCG(1, 2))
	random := func(hub bool) *note.Note {
		n := note.New(noteID, "n", 100+r.Int64N(3))
		n.Kobodraw.Deleted = times{}
		for _, i := range r.Perm(6) {
			id, at := string(rune('a'+i)), now+r.Int64N(4)
			switch r.IntN(6) {
			case 0:
			case 1:
				n.Kobodraw.Deleted[id] = at
				if hub && r.IntN(3) == 0 {
					n.Kobodraw.Deleted[id] = old
				}
			case 2:
				n.Elements = append(n.Elements, mark(id, at))
			case 3:
				n.Elements = append(n.Elements, el(id, old-1))
			default:
				n.Elements = append(n.Elements, el(id, at))
			}
		}
		return n
	}
	for i := range 3000 {
		agree(t, fmt.Sprint("random ", i), random(false), random(true))
		if t.Failed() {
			return
		}
	}
}

func TestAddGoesToItsPlace(t *testing.T) {
	bottom, a, gone := "", "a", "gone"
	for name, c := range map[string]struct {
		id    string
		after *string
		want  string
	}{
		"on top":              {"n", nil, "a b n "},
		"at the bottom":       {"n", &bottom, "n a b "},
		"above an element":    {"n", &a, "a n b "},
		"above an unknown id": {"n", &gone, "a b n "},
		"held already":        {"b", &bottom, "a b "},
	} {
		n := note.New(noteID, "n", 1)
		n.Elements = []excalidraw.Element{box(t, "a", 1), box(t, "b", 1)}
		apply(t, n, protocol.Add{Note: noteID, El: box(t, c.id, 2), After: c.after})
		if got := ids(n); got != c.want {
			t.Errorf("%s: order %q, want %q", name, got, c.want)
		}
	}
}
