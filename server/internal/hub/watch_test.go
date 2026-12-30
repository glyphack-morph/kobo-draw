package hub

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"kobodraw/internal/note"
)

// TestWatcherRestsUntilAFileChanges: the looks stop when nothing changes,
// and a file made, written in place or replaced brings a burst of them, also
// in a folder that was not there at first. One a look in between is not sure
// of brings one too.
func TestWatcherRestsUntilAFileChanges(t *testing.T) {
	t.Parallel()
	dir, later := t.TempDir(), filepath.Join(t.TempDir(), "later")
	var looks atomic.Int32
	var unsure atomic.Bool
	w := &watcher{quiet: 20 * time.Millisecond, folders: func() []string { return []string{dir, later} },
		ignore: func(path string) bool { return filepath.Base(path) == "log" },
		look:   func() bool { looks.Add(1); return unsure.Swap(false) }}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { w.run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done })
	expect := func(what string, from, to int32) {
		t.Helper()
		time.Sleep(4 * burst * w.quiet)
		if n := looks.Swap(0); n < from || n > to {
			t.Errorf("%s: %d looks, want %d to %d", what, n, from, to)
		}
	}
	expect("at the start", goneLooks, burst)
	expect("nothing changed", 0, 1)
	file := filepath.Join(dir, "a.md")
	writeString(t, filepath.Join(dir, "log"), "x")
	expect("a file it does not read", 0, 1)
	writeString(t, file, "one")
	expect("a new file", goneLooks, burst+2)
	f, _ := os.OpenFile(file, os.O_WRONLY|os.O_APPEND, 0)
	f.WriteString("two")
	f.Close()
	expect("written in place", goneLooks, burst+2)
	writeString(t, file+".tmp", "three")
	os.Rename(file+".tmp", file)
	expect("replaced", goneLooks, burst+2)
	os.Remove(file)
	expect("deleted", goneLooks, burst+2)
	os.Mkdir(later, 0o755)
	unsure.Store(true)
	time.Sleep(restLooks * w.quiet)
	expect("a look not sure", goneLooks, burst+3)
	writeString(t, filepath.Join(later, "b.md"), "one")
	expect("in the later folder", goneLooks, burst+2)
}

// TestFileFollowsThePenAtADistance: while the pen writes the note is saved
// at every pause, and its export file only once the pen rests longer.
func TestFileFollowsThePenAtADistance(t *testing.T) {
	t.Parallel()
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Quiet: 500 * time.Millisecond, MaxWait: 1500 * time.Millisecond,
		FileQuiet: time.Second, FileMaxWait: time.Minute})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	stored, file := filepath.Join(h.store.Dir(), testNote+".excalidraw"), filepath.Join(h.exportDir, "Board.excalidraw")
	holds := func(path, id string) bool { b, _ := os.ReadFile(path); return strings.Contains(string(b), `"`+id+`"`) }
	for i := range 32 { // past two saves
		d.send(fmt.Sprintf(`{"t":"add","note":"%s","el":%s}`, testNote, rectJSON(fmt.Sprintf("p%d", i), 5, time.Now().UnixMilli())))
		time.Sleep(100 * time.Millisecond)
		if exists(file) {
			t.Fatalf("the file was written at stroke %d, with the pen still busy", i)
		}
	}
	if !holds(stored, "p9") {
		t.Fatal("the ink was not saved while the pen was busy")
	}
	waitFor(t, func() bool { return holds(file, "p31") })
}
