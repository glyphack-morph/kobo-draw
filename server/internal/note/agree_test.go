package note_test

import (
	"encoding/json"
	"os"
	"testing"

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
