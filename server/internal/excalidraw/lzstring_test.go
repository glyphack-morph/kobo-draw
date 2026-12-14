package excalidraw

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// testdata/lzstring.json holds strings compressed by the real lz-string
// 1.5.0 library with compressToBase64; the last one is a scene split into
// lines the way the Obsidian Excalidraw plugin writes it.
func TestDecompressFromBase64(t *testing.T) {
	b, err := os.ReadFile("testdata/lzstring.json")
	if err != nil {
		t.Fatal(err)
	}
	var vectors []struct {
		Plain      string `json:"plain"`
		Compressed string `json:"compressed"`
		Plugin     bool   `json:"plugin"`
	}
	if err := json.Unmarshal(b, &vectors); err != nil {
		t.Fatal(err)
	}
	split := false
	for i, v := range vectors {
		got, err := DecompressFromBase64(v.Compressed)
		if err != nil || got != v.Plain {
			t.Errorf("vector %d: %v, got %d bytes, want %d", i, err, len(got), len(v.Plain))
		}
		split = split || (v.Plugin && strings.Contains(v.Compressed, "\n\n"))
	}
	if !split {
		t.Error("no vector is split into lines like the plugin's")
	}
	for _, bad := range []string{"", "a*b", "AAAA", "////"} {
		if _, err := DecompressFromBase64(bad); err == nil {
			t.Errorf("%q decoded without an error", bad)
		}
	}
	if _, err := DecompressFromBase64(vectors[4].Compressed[:len(vectors[4].Compressed)/2]); err == nil {
		t.Error("a cut string decoded without an error")
	}
}
