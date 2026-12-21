package store

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

func put(t *testing.T, s *Store, id string, updated int64) {
	t.Helper()
	n := note.New(id, "note "+id, 1)
	n.Kobodraw.Updated = updated
	if err := s.Modify(id, func() *note.Note { return n }, func(*note.Note) error { return nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Save(id); err != nil {
		t.Fatal(err)
	}
}

func TestSaveLoadAndList(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	put(t, s, "a", 10)
	put(t, s, "b", 30)
	put(t, s, "c", 20)
	os.WriteFile(filepath.Join(dir, "notes", "broken.excalidraw"), []byte("{"), 0o644)

	again, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, sum := range again.List() {
		ids = append(ids, sum.ID)
	}
	if strings.Join(ids, ",") != "b,c,a" {
		t.Errorf("list order %v, want b,c,a", ids)
	}
	n, ok := again.Get("b")
	if !ok || n.Name() != "note b" {
		t.Errorf("get b: %v %+v", ok, n)
	}
}

func TestNamedFrameSurvivesStorage(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	name := "Budget"
	n := note.New("n1", "Places", 1)
	frame := excalidraw.Defaults(excalidraw.Frame)
	frame.ID, frame.Width, frame.Height, frame.Name = "f1", 0, 0, &name
	n.Elements = append(n.Elements, frame)
	if err := s.Modify(n.ID(), func() *note.Note { return n }, func(*note.Note) error { return nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Save(n.ID()); err != nil {
		t.Fatal(err)
	}
	again, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	got, ok := again.Get(n.ID())
	if !ok || len(got.Elements) != 1 || got.Elements[0].Name == nil || *got.Elements[0].Name != name {
		t.Fatalf("stored frame: %+v, found %v", got, ok)
	}
}

func TestGetReturnsCopy(t *testing.T) {
	s, _ := Open(t.TempDir())
	put(t, s, "a", 1)
	n, _ := s.Get("a")
	n.Rename("changed")
	m, _ := s.Get("a")
	if m.Name() != "note a" {
		t.Error("Get returned the stored note, not a copy")
	}
}

func TestWriteFileAtomic(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "f.excalidraw")
	if err := WriteFileAtomic(path, []byte("one")); err != nil {
		t.Fatal(err)
	}
	if err := WriteFileAtomic(path, []byte("two")); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(path)
	if string(b) != "two" {
		t.Errorf("content %q", b)
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 1 {
		t.Errorf("temp files left behind: %v", entries)
	}
	info, _ := os.Stat(path)
	if info.Mode().Perm() != 0o644 {
		t.Errorf("mode %v", info.Mode())
	}
}

// TestWriteFileAtomicLongName writes a file whose name is as long as file
// systems allow, in characters of 3 bytes: the temporary name next to it
// must fit too.
func TestWriteFileAtomicLongName(t *testing.T) {
	path := filepath.Join(t.TempDir(), strings.Repeat("字", 80)+".excalidraw.md")
	if err := WriteFileAtomic(path, []byte("x")); err != nil {
		t.Fatal(err)
	}
}

func TestCutBytes(t *testing.T) {
	for _, c := range []struct {
		s    string
		n    int
		want string
	}{{"abc", 5, "abc"}, {"abc", 2, "ab"}, {"aé", 2, "a"}, {"aé", 3, "aé"}, {"字字", 5, "字"}, {"✏️", 3, "✏"}, {"abc", 0, ""}, {"abc", -1, ""}} {
		if got := CutBytes(c.s, c.n); got != c.want {
			t.Errorf("CutBytes(%q, %d) = %q, want %q", c.s, c.n, got, c.want)
		}
	}
}

func TestWriteFileAtomicKeepsOldFileOnFailure(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "f.excalidraw")
	WriteFileAtomic(path, []byte("old"))
	if err := WriteFileAtomic(filepath.Join(dir, "missing", "f"), []byte("x")); err == nil {
		t.Error("write into a missing folder succeeded")
	}
	b, _ := os.ReadFile(path)
	if string(b) != "old" {
		t.Errorf("old file changed: %q", b)
	}
}

func TestSaveWritesOnlyAfterAModify(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(dir)
	if err != nil {
		t.Fatal(err)
	}
	put(t, s, "a", 10)
	path := filepath.Join(dir, "notes", "a.excalidraw")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	data, err := s.Save("a")
	if err != nil || len(data) == 0 {
		t.Fatalf("save of an unmodified note: %d bytes, %v", len(data), err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Error("an unmodified note was written again")
	}
	if err := s.Modify("a", nil, func(n *note.Note) error { n.Rename("b"); return nil }); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Save("a"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); err != nil {
		t.Errorf("a modified note was not written: %v", err)
	}
}

// TestConcurrentSavesLeaveTheNewestOnDisk saves a note from several
// goroutines while it changes, as the hub's tablet, live page and timers
// do: once they are done the file must hold the note as it is, never a
// copy that a save started earlier wrote last.
func TestConcurrentSavesLeaveTheNewestOnDisk(t *testing.T) {
	s, _ := Open(t.TempDir())
	put(t, s, "a", 1)
	for round := range 40 {
		var wg sync.WaitGroup
		for g := range 4 {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for i := range 20 {
					s.Modify("a", nil, func(n *note.Note) error { n.Rename(fmt.Sprint(round, "-", g, "-", i)); return nil })
					s.Save("a")
				}
			}()
		}
		wg.Wait()
		b, _ := os.ReadFile(filepath.Join(s.Dir(), "a.excalidraw"))
		disk, err := note.Decode(b)
		if err != nil {
			t.Fatal(err)
		}
		if mem, _ := s.Get("a"); disk.Name() != mem.Name() {
			t.Fatalf("round %d: the file holds %q, the note is %q", round, disk.Name(), mem.Name())
		}
	}
}
