package hub

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"kobodraw/internal/note"
)

// fakeReader stands in for the program: it reads "word of <note id>" in each
// note of the list, or stops before the note stop.
type fakeReader struct {
	mu   sync.Mutex
	stop string
	got  []string
}

func (f *fakeReader) run(_ context.Context, list string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.got = nil
	b, err := os.ReadFile(list)
	var jobs []job
	if err == nil {
		err = json.Unmarshal(b, &jobs)
	}
	for _, j := range jobs {
		id := strings.TrimSuffix(filepath.Base(j.Note), ".excalidraw")
		if _, err := os.Stat(j.Note); err != nil || id == f.stop {
			return err
		}
		f.got = append(f.got, id)
		out, _ := json.Marshal(reading{Drawing: j.Drawing, Text: "word of\n" + id})
		os.WriteFile(j.Out, out, 0o644)
	}
	return err
}

// TestHandwritingInObsidianFiles: once the pen rested the words read in each
// note are in its file, those of a book by page, and a changed note alone is
// read again. A file saved by the plugin keeps them. With the option off they
// are taken out.
func TestHandwritingInObsidianFiles(t *testing.T) {
	t.Parallel()
	cfg := Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(), ExportDir: t.TempDir(), Obsidian: true, Quiet: 10 * time.Millisecond,
		Reader: os.Args[0]}
	reader := &fakeReader{}
	start := func() *testHub {
		t.Helper()
		h, err := New(cfg)
		if err != nil {
			t.Fatal(err)
		}
		if h.words != nil {
			h.words.run, h.words.battery = reader.run, func() bool { return false }
		}
		if err := h.Start(); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { h.Close() })
		return &testHub{Hub: h, exportDir: cfg.ExportDir}
	}
	h := start()
	d := dialDevice(t, h)
	plan := note.New("a1", "Plan", 100)
	putAll(t, plan, rectJSON("r1", 0, 100))
	for _, n := range []*note.Note{plan, pageInk("n5", 5, "r1"), pageInk("n2", 2, "r1")} {
		sendNote(t, d, n)
	}
	file := func(name string) string { return filepath.Join(cfg.ExportDir, name+".excalidraw.md") }
	holds := func(name, line string) {
		t.Helper()
		waitFor(t, func() bool { b, _ := os.ReadFile(file(name)); return strings.Contains(string(b), line+"\n") })
	}
	holds("Plan", "kobodraw-words: word of a1")
	holds("Classical Mechanics", `kobodraw-words: "p. 2: word of n2 p. 5: word of n5"`)

	pluginSave(t, file("Plan"))
	putAll(t, plan, rectJSON("r2", 0, 200))
	plan.Kobodraw.Updated++
	sendNote(t, d, plan)
	waitFor(t, func() bool {
		reader.mu.Lock()
		defer reader.mu.Unlock()
		return slices.Equal(reader.got, []string{"a1"})
	})
	holds("Plan", "kobodraw-words: word of a1")

	h.Close()
	cfg.NoHandwriting = true
	h = start()
	for _, name := range []string{"Plan", "Classical Mechanics"} {
		waitFor(t, func() bool { return !strings.Contains(readString(t, file(name)), "kobodraw-words") })
	}
}

// TestHandwritingLeftForLater: on battery only a note just written is read,
// and a note the program did not come to is read the next time.
func TestHandwritingLeftForLater(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Obsidian: true, Reader: os.Args[0]})
	reader, battery := &fakeReader{stop: "a1"}, true
	h.words.run, h.words.battery = reader.run, func() bool { return battery }
	d := dialDevice(t, h)
	for id, updated := range map[string]int64{"a1": 100, "a2": 200, "a3": time.Now().Unix()} {
		n := note.New(id, id, 100)
		n.Kobodraw.Updated = updated
		putAll(t, n, rectJSON("r1", 0, 100))
		sendNote(t, d, n)
	}
	check := func(what string, read, left int, ids ...string) {
		t.Helper()
		if r, l := h.readNotes(); r != read || l != left || (read > 0 && !slices.Equal(reader.got, ids)) {
			t.Errorf("%s: read %d %v, left %d; want %v and %d", what, r, reader.got, l, ids, left)
		}
	}
	check("on battery", 1, 2, "a3")
	battery = false
	check("stopped early", 1, 1, "a2")
	reader.stop = ""
	check("the rest", 1, 0, "a1")
	check("nothing new", 0, 0)
}
