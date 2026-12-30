package hub

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// deletions is a hub that exports into the folder Kobo of an Obsidian
// vault, with a tablet connected.
type deletions struct {
	*testHub
	t     *testing.T
	cfg   Config
	vault string
	d     *fakeDevice
}

func startDeletions(t *testing.T) *deletions {
	t.Helper()
	t.Parallel() // these tests mostly wait
	vault := t.TempDir()
	for _, dir := range []string{".obsidian", "Kobo", "Topics"} {
		if err := os.Mkdir(filepath.Join(vault, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	s := &deletions{t: t, vault: vault, cfg: Config{DataDir: t.TempDir(), ExportDir: filepath.Join(vault, "Kobo"), Obsidian: true}}
	s.restart()
	return s
}

// restart stops the hub, runs what the owner does meanwhile and starts it
// again, with the tablet connected.
func (s *deletions) restart(meanwhile ...func()) {
	s.t.Helper()
	if s.testHub != nil {
		s.Close()
	}
	for _, f := range meanwhile {
		f()
	}
	s.testHub = startHubWith(s.t, s.cfg)
	s.d = dialDevice(s.t, s.testHub)
}

func (s *deletions) file(name string) string {
	if !s.cfg.Obsidian {
		return filepath.Join(s.cfg.ExportDir, name+".excalidraw")
	}
	return filepath.Join(s.cfg.ExportDir, name+".excalidraw.md")
}

// draw sends a note called name with the rectangles ids from the tablet and
// waits for its file.
func (s *deletions) draw(id, name string, ids ...string) *note.Note {
	s.t.Helper()
	n := note.New(id, name, 100)
	for _, el := range ids {
		putAll(s.t, n, rectJSON(el, 0, 100))
	}
	s.send(n)
	s.written(name, ids...)
	return n
}

// send sends the note as the tablet's changed copy and returns the answer.
func (s *deletions) send(n *note.Note) protocol.Message {
	s.t.Helper()
	n.Kobodraw.Updated++
	b, err := protocol.Encode(protocol.Snapshot{Note: n})
	if err != nil {
		s.t.Fatal(err)
	}
	s.d.send(string(b))
	for {
		switch m := s.d.read().(type) {
		case protocol.Ack, protocol.Snapshot:
			return m
		}
	}
}

// written waits until the file of the note called name holds the elements
// and the hub has it on record.
func (s *deletions) written(name string, ids ...string) {
	s.t.Helper()
	path := s.file(name)
	waitFor(s.t, func() bool {
		b, _ := os.ReadFile(path)
		for _, id := range ids {
			if !strings.Contains(string(b), `"`+id+`"`) {
				return false
			}
		}
		s.exporter.mu.Lock()
		defer s.exporter.mu.Unlock()
		for _, w := range s.exporter.written {
			if w.Path == path && w.Gone == 0 {
				return true
			}
		}
		return false
	})
}

func (s *deletions) move(from, to string) {
	s.t.Helper()
	os.MkdirAll(filepath.Dir(to), 0o755)
	if err := os.Rename(from, to); err != nil {
		s.t.Fatal(err)
	}
}

// told waits for the line that tells the tablet the notes ids were deleted.
func (s *deletions) told(ids ...string) []protocol.DeletedNote {
	s.t.Helper()
	msgs := s.d.readUntil("deleted")
	m := msgs[len(msgs)-1].(protocol.Deleted)
	var got []string
	for _, n := range m.Notes {
		got = append(got, n.ID)
	}
	if slices.Sort(got); !slices.Equal(got, ids) {
		s.t.Fatalf("the tablet was told %v were deleted, want %v", got, ids)
	}
	return m.Notes
}

// stays waits longer than the hub takes for a missing file to count as
// deleted, and fails when the note was deleted since the tablet last read,
// even when it came back.
func (s *deletions) stays(id string) {
	s.t.Helper()
	time.Sleep((2*goneLooks + 2) * s.Hub.cfg.Quiet)
	s.d.send(`{"t":"hello","proto":3,"device":"test","app":"test","token":"` + s.d.token + `"}`)
	for {
		switch m := s.d.read().(type) {
		case protocol.Deleted:
			s.t.Fatalf("deleted %+v", m.Notes)
		case protocol.Welcome:
			if !s.store.Has(id) {
				s.t.Fatalf("the note %s is not there", id)
			}
			return
		}
	}
}

// TestDeletingTheFileDeletesTheNote: a file deleted, or moved out of the
// export folder, takes its note off the tablet, once, also when the hub was
// off, and only that note.
func TestDeletingTheFileDeletesTheNote(t *testing.T) {
	s := startDeletions(t)
	s.draw("a1", "Removed", "r1")
	s.draw("a2", "Moved", "r1")
	s.draw("a3", "Later", "r1")
	s.draw("a4", "Kept", "r1")

	os.Remove(s.file("Removed"))
	got := s.told("a1")
	if got[0].Updated != 101 || time.Since(time.UnixMilli(got[0].At)).Abs() > time.Minute {
		t.Errorf("told %+v", got[0])
	}
	s.move(s.file("Moved"), filepath.Join(s.vault, "Topics", "Moved.excalidraw.md"))
	s.told("a2")
	if l := s.store.List(); len(l) != 2 {
		t.Errorf("the hub lists %v", l)
	}

	s.restart(func() { os.Remove(s.file("Later")) })
	s.told("a3")
	s.restart()
	var known, deleted []string
	for _, k := range s.d.welcome.Known {
		known = append(known, k.ID)
	}
	for _, k := range s.d.welcome.Deleted {
		deleted = append(deleted, k.ID)
	}
	slices.Sort(known)
	if !slices.Equal(known, []string{"a1", "a2", "a3", "a4"}) || !slices.Equal(deleted, []string{"a1", "a2", "a3"}) {
		t.Errorf("welcome knows %v and lists %v as deleted", known, deleted)
	}
	s.stays("a4")
	if files, _ := filepath.Glob(s.file("*")); !slices.Equal(files, []string{s.file("Kept")}) {
		t.Errorf("the export folder holds %v", files)
	}
}

// TestDeletingABookFileDeletesItsNotes: the one file of a book stands for
// every note of the book.
func TestDeletingABookFileDeletesItsNotes(t *testing.T) {
	s := startDeletions(t)
	p2, p5 := pageInk("n2", 2, "r1"), pageInk("n5", 5, "r1")
	s.send(p2)
	s.send(p5)
	s.draw("a1", "Other", "r1")
	s.written("Classical Mechanics", "n2_r1", "n5_r1")
	bin := filepath.Join(s.vault, "bin.md")
	s.move(s.file("Classical Mechanics"), bin)
	s.told("n2", "n5")
	s.stays("a1")

	// New ink on one page brings that page back, not the other.
	putAll(t, p5, rectJSON("r2", 0, 100))
	s.send(p5)
	s.written("Classical Mechanics", "n5_r1", "n5_r2")
	if s.store.Has("n2") || strings.Contains(readString(t, s.file("Classical Mechanics")), "n2_r1") {
		t.Error("ink on page 5 brought page 2 back")
	}

	// The whole file put back brings the whole book back.
	os.Remove(s.file("Classical Mechanics"))
	s.told("n5")
	s.move(bin, s.file("Classical Mechanics"))
	waitFor(t, func() bool { return s.store.Has("n5") })
}

// TestHighlightKeepsABookDeleted: once the owner deleted a book's file,
// highlighting in the book brings neither the file nor a note back, whether
// the tablet sends the highlight before the file counts as deleted, on a page
// that had ink or on a new page, as a note or as a line. The same when the
// Obsidian plugin had the file open and saved its own pictures into it.
func TestHighlightKeepsABookDeleted(t *testing.T) {
	for _, opened := range []bool{false, true} {
		t.Run(fmt.Sprintf("opened in Obsidian %v", opened), func(t *testing.T) {
			s := startDeletions(t)
			p2, p5 := pageInk("n2", 2, "r1"), pageInk("n5", 5, "r1")
			s.send(p2)
			s.send(p5)
			s.written("Classical Mechanics", "n2_r1", "n5_r1")
			if opened {
				pluginSave(t, s.file("Classical Mechanics"))
				time.Sleep(4 * s.Hub.cfg.Quiet)
			}
			mark := func(id string) string {
				return strings.Replace(rectJSON(id, 30, 1000), `{`, `{"customData":{"kobodraw_highlight":{"id":"h","text":"a line"}},`, 1)
			}
			away := func(when string) {
				t.Helper()
				time.Sleep(4 * s.Hub.cfg.Quiet)
				if exists(s.file("Classical Mechanics")) {
					t.Fatalf("a highlight %s wrote the file again", when)
				}
			}
			os.Remove(s.file("Classical Mechanics"))
			putAll(t, p2, mark("h1"))
			s.send(p2)
			s.told("n2", "n5")
			away("made at once")

			putAll(t, p5, mark("h2"))
			if a, ok := s.send(p5).(protocol.Ack); !ok || a.Deleted == 0 {
				t.Fatalf("a highlight on a deleted page was answered with %+v", a)
			}
			s.d.send(`{"t":"add","note":"n2","el":`+mark("h3")+`}`, `{"t":"update","note":"n2","el":`+mark("h1")+`}`,
				`{"t":"delete","note":"n2","ids":["h1"]}`)
			p8 := pageNoteOf("n8", 8)
			putAll(t, p8, mark("h4"))
			s.send(p8)
			away("on another page")
			if s.store.Has("n2") || s.store.Has("n5") {
				t.Error("a highlight brought a deleted page back")
			}

			putAll(t, p8, rectJSON("r1", 0, 1000))
			s.send(p8)
			s.written("Classical Mechanics", "n8_r1")
			if strings.Contains(readString(t, s.file("Classical Mechanics")), "n2_r1") {
				t.Error("ink on a new page brought the others back")
			}
		})
	}
}

// TestDeletingEveryFile: select all and delete takes every note off the
// tablet, in a vault, through a link into one and in a folder of no vault.
func TestDeletingEveryFile(t *testing.T) {
	for _, where := range []string{"vault", "link", "no vault"} {
		t.Run(where, func(t *testing.T) {
			s := startDeletions(t)
			switch dir := filepath.Join(t.TempDir(), "drawings"); where {
			case "link":
				if err := os.Symlink(s.cfg.ExportDir, dir); err != nil {
					t.Fatal(err)
				}
				s.cfg.ExportDir = dir
			case "no vault":
				s.cfg.ExportDir = dir
			}
			s.restart()
			s.draw("a1", "Plan", "r1")
			s.draw("a2", "Other", "r1")
			s.send(pageInk("n5", 5, "r1"))
			s.written("Classical Mechanics", "n5_r1")
			for _, name := range []string{"Plan", "Other", "Classical Mechanics"} {
				os.Remove(s.file(name))
			}
			waitFor(t, func() bool { return len(s.store.List()) == 0 })
		})
	}
}

// TestDeletedNoteComesBack: a deleted note is there again when its file is
// put back, when it is restored on the tablet and when the tablet has ink
// the deleted copy lacked, with everything it held. Anything else the
// tablet sends leaves it deleted, and the tablet is told so.
func TestDeletedNoteComesBack(t *testing.T) {
	s := startDeletions(t)
	n := s.draw("a1", "Plan", "r1", "r2")
	bin := filepath.Join(s.vault, "bin.md")
	remove := func() protocol.DeletedNote {
		t.Helper()
		s.move(s.file("Plan"), bin)
		return s.told("a1")[0]
	}
	back := func(ids ...string) {
		t.Helper()
		waitFor(t, func() bool { return s.store.Has("a1") })
		s.written("Plan", ids...)
		if got, _ := s.store.Get("a1"); !slices.Equal(elementIDs(got.Elements), ids) {
			t.Fatalf("came back with %v, want %v", elementIDs(got.Elements), ids)
		}
	}

	gone := remove()
	s.d.send(`{"t":"view","note":"a1","scrollX":1,"scrollY":2,"zoom":1}`, `{"t":"rename","note":"a1","name":"Other"}`)
	if a, ok := s.send(n).(protocol.Ack); !ok || a.Deleted != gone.At || s.store.Has("a1") {
		t.Fatalf("a copy without new ink was answered with %+v", a)
	}
	less := n.Clone()
	less.Elements = less.Elements[:1]
	if a, ok := s.send(less).(protocol.Ack); !ok || a.Deleted != gone.At {
		t.Fatalf("a copy with less ink was answered with %+v", a)
	}

	s.move(bin, s.file("Plan"))
	back("r1", "r2")

	gone = remove()
	n.Kobodraw.Restored = gone.At + time.Hour.Milliseconds() // a tablet whose clock is ahead
	if a, ok := s.send(n).(protocol.Ack); !ok || a.Deleted != 0 {
		t.Fatalf("the restored note was answered with %+v", a)
	}
	back("r1", "r2")
	// Deleted once more, the same restore does not count again.
	if gone = remove(); gone.At <= n.Kobodraw.Restored {
		t.Fatalf("deleted at %d, before it was restored at %d", gone.At, n.Kobodraw.Restored)
	}
	if a, ok := s.send(n).(protocol.Ack); !ok || a.Deleted != gone.At {
		t.Fatalf("a copy restored before was answered with %+v", a)
	}

	putAll(t, n, rectJSON("r3", 0, 100))
	if a, ok := s.send(n).(protocol.Ack); !ok || a.Deleted != 0 {
		t.Fatalf("new ink was answered with %+v", a)
	}
	back("r1", "r2", "r3")

	// Drawing on it live does too.
	remove()
	s.d.send(`{"t":"add","note":"a1","el":` + rectJSON("r4", 5, time.Now().UnixMilli()) + `}`)
	back("r1", "r2", "r3", "r4")
}

// TestLivePageLosesAndGetsADeletedNote: the list without the note comes
// first, then the whole note when it is back.
func TestLivePageLosesAndGetsADeletedNote(t *testing.T) {
	s := startDeletions(t)
	n := s.draw("a1", "Plan", "r1")
	v := dialViewer(t, s.testHub)
	v.send(`{"t":"open","note":"a1"}`)
	v.expect("note")
	os.Remove(s.file("Plan"))
	if l := v.expect("notes").(protocol.Notes); len(l.Notes) != 0 {
		t.Fatalf("the page lists %v", l.Notes)
	}
	v.send(`{"t":"add","note":"a1","el":` + rectJSON("r2", 5, 100) + `}`)
	n.Kobodraw.Restored = time.Now().Add(time.Hour).UnixMilli()
	s.told("a1")
	s.send(n)
	if got := v.expect("note").(protocol.Snapshot).Note; !slices.Equal(elementIDs(got.Elements), []string{"r1"}) {
		t.Fatalf("the page got %v", elementIDs(got.Elements))
	}
}

// TestRenamedFileStaysTheNotes: a file renamed or moved inside the export
// folder is still the note's: the hub writes and reads it there, under the
// owner's name, until the note itself gets another name.
func TestRenamedFileStaysTheNotes(t *testing.T) {
	s := startDeletions(t)
	n := s.draw("a1", "Plan", "r1")
	page := pageInk("n5", 5, "r1")
	s.send(page)
	s.written("Classical Mechanics", "n5_r1")
	s.move(s.file("Plan"), s.file("Work/My plan"))
	s.move(s.file("Classical Mechanics"), s.file("Physics"))
	s.stays("a1")
	s.stays("n5")

	for i, id := range []string{"r2", "r3"} {
		putAll(t, n, rectJSON(id, 0, 100))
		s.send(n)
		s.written("Work/My plan", id)
		putAll(t, page, rectJSON(id, 0, 100))
		s.send(page)
		s.written("Physics", "n5_"+id)
		if exists(s.file("Plan")) || exists(s.file("Classical Mechanics")) {
			t.Fatal("the file was written under the note's name too")
		}
		if i == 0 {
			s.restart()
		}
	}

	// Its own name again after a rename on the tablet, and a deletion of
	// the renamed file is one.
	n.AppState.Name = "Trip"
	s.send(n)
	s.written("Trip", "r1", "r2", "r3")
	if exists(s.file("Work/My plan")) {
		t.Error("the file under the old name is still there")
	}
	os.Remove(s.file("Physics"))
	s.told("n5")
}

// TestMissingFileIsNotADeletion: cases in which the hub keeps the note.
func TestMissingFileIsNotADeletion(t *testing.T) {
	t.Run("replaced by an app", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		s.move(s.file("Plan"), filepath.Join(s.vault, "tmp"))
		time.Sleep((goneLooks - 2) * s.Hub.cfg.Quiet)
		if !s.store.Has("a1") {
			t.Fatal("the note was deleted at once")
		}
		s.move(filepath.Join(s.vault, "tmp"), s.file("Plan"))
		s.stays("a1")
	})
	t.Run("folder not mounted", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		s.draw("a2", "Other", "r1")
		away := filepath.Join(t.TempDir(), "vault")
		s.move(s.vault, away)
		s.stays("a1")
		os.MkdirAll(s.cfg.ExportDir, 0o755) // an empty stand-in
		s.stays("a2")
		os.RemoveAll(s.vault)
		s.move(away, s.vault)
		s.stays("a1")
	})
	t.Run("a file it cannot read as one", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		s.move(s.file("Plan"), s.file("Mine"))
		writeString(t, s.file("Mine"), strings.Replace(readString(t, s.file("Mine")), "```json", "```jso", 1))
		s.stays("a1")
	})
	t.Run("kept in iCloud only", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		s.move(s.file("Plan"), filepath.Join(s.cfg.ExportDir, ".Plan.excalidraw.md.icloud"))
		s.stays("a1")
	})
	t.Run("drawn on meanwhile", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		os.Remove(s.file("Plan"))
		// The hub writes the file only once the pen rests.
		for i := range 2 * (goneLooks + 2) {
			s.d.send(`{"t":"add","note":"a1","el":` + rectJSON(fmt.Sprintf("n%d", i), 5, time.Now().UnixMilli()) + `}`)
			time.Sleep(s.Hub.cfg.Quiet / 2)
		}
		s.stays("a1")
		s.written("Plan", "r1", "n0")
	})
	t.Run("changed while off", func(t *testing.T) {
		s := startDeletions(t)
		n := s.draw("a1", "Plan", "r1")
		// The hub is off when the owner deletes the file, and its last
		// change never got there.
		s.restart(func() {
			os.Remove(s.file("Plan"))
			path := filepath.Join(s.cfg.DataDir, "notes", "a1.excalidraw")
			putAll(t, n, rectJSON("r2", 0, 100))
			b, err := n.Encode()
			if err != nil {
				t.Fatal(err)
			}
			writeString(t, path, string(b))
		})
		s.written("Plan", "r1", "r2")
		s.stays("a1")
	})
}

// TestNameOfADeletedNoteIsFree: another note may take it, and the file of
// the deleted note put back beside it changes neither.
func TestNameOfADeletedNoteIsFree(t *testing.T) {
	s := startDeletions(t)
	s.draw("a1", "Plan", "r1")
	bin := filepath.Join(s.vault, "bin.md")
	s.move(s.file("Plan"), bin)
	s.told("a1")
	s.draw("a2", "Plan", "x1")
	os.Remove(s.file("Plan"))
	s.told("a2")
	s.move(bin, s.file("Plan"))
	waitFor(t, func() bool { return s.store.Has("a1") })
	s.stays("a1")
	if s.store.Has("a2") {
		t.Error("the file of one note brought the other back")
	}
}

// TestDeletingPlainFiles: the same in a folder of .excalidraw files that is
// in no vault.
func TestDeletingPlainFiles(t *testing.T) {
	s := startDeletions(t)
	s.cfg.Obsidian, s.cfg.ExportDir = false, t.TempDir()
	s.restart()
	s.draw("a1", "Plan", "r1")
	s.draw("a2", "Other", "r1")
	os.Remove(s.file("Plan"))
	s.told("a1")

	// Its name goes to another note, whose file an app then saves without
	// the note's id.
	s.draw("a3", "Plan", "x1")
	file := readString(t, s.file("Plan"))
	saveOnMac(t, s.file("Plan"), strings.Replace(file, `"kobodraw":{`, `"other":{`, 1))
	s.stays("a3")
	if s.store.Has("a1") {
		t.Error("another note's file brought the deleted one back")
	}

	os.Remove(s.file("Plan"))
	s.told("a3")
	os.Remove(s.file("Other"))
	s.told("a2")
}

// TestRenamedFileDrawnOnAtOnce: the owner renames a drawing's file in
// Obsidian while they still write on the tablet. The next stroke must go
// into the renamed file, as it does when the pen rested for a few seconds
// first (TestRenamedFileStaysTheNotes), not into a second file under the
// old name that leaves the renamed one a dead copy.
func TestRenamedFileDrawnOnAtOnce(t *testing.T) {
	s := startDeletions(t)
	n := s.draw("a1", "Plan", "r1")
	s.move(s.file("Plan"), s.file("My plan"))
	// The tablet's next change comes before the hub followed the rename.
	putAll(t, n, rectJSON("r2", 0, 100))
	s.send(n)
	time.Sleep((goneLooks + 4) * s.Hub.cfg.Quiet)
	if exists(s.file("Plan")) {
		t.Error("a second file was written under the note's old name")
	}
	if b, _ := os.ReadFile(s.file("My plan")); !strings.Contains(string(b), `"r2"`) {
		t.Error("the renamed file did not get the new ink")
	}
	// What the owner then changes in the renamed file must reach the note.
	edited := strings.Replace(readString(t, s.file("My plan")), `"x": 0`, `"x": 77`, 1)
	if edited == readString(t, s.file("My plan")) {
		t.Fatal("test: nothing replaced")
	}
	writeString(t, s.file("My plan"), edited)
	time.Sleep(6 * s.Hub.cfg.Quiet)
	got, _ := s.store.Get("a1")
	moved := false
	for _, el := range got.Elements {
		moved = moved || el.X == 77
	}
	if !moved {
		t.Error("an edit the owner made in the renamed file never reached the note")
	}
}

// TestRenamedBookFileDrawnOnAtOnce is the same for a book's one file.
func TestRenamedBookFileDrawnOnAtOnce(t *testing.T) {
	s := startDeletions(t)
	page := pageInk("n5", 5, "r1")
	s.send(page)
	s.written("Classical Mechanics", "n5_r1")
	s.move(s.file("Classical Mechanics"), s.file("Physics"))
	putAll(t, page, rectJSON("r2", 0, 100))
	s.send(page)
	time.Sleep((goneLooks + 6) * s.Hub.cfg.Quiet)
	if exists(s.file("Classical Mechanics")) {
		t.Error("a second file was written under the book's name")
	}
	if b, _ := os.ReadFile(s.file("Physics")); !strings.Contains(string(b), `"n5_r2"`) {
		t.Error("the renamed file did not get the new ink")
	}
}

// TestRenamedExportFolderIsNotADeletion: the owner renames the export
// folder inside the vault (Kobo to Kobo notes, in Obsidian's file list).
// Every export file is then missing at once while the vault is there. That
// is not the owner deleting every drawing: no note may go to the tablet's
// Recently deleted, also once the hub, which makes its export folder when
// it is not there, has made an empty one again.
func TestRenamedExportFolderIsNotADeletion(t *testing.T) {
	t.Run("hub restarted", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		s.draw("a2", "Other", "r1")
		s.restart(func() { s.move(s.cfg.ExportDir, filepath.Join(s.vault, "Kobo notes")) })
		s.stays("a1")
		s.stays("a2")
	})
	t.Run("hub running, a picture exported", func(t *testing.T) {
		s := startDeletions(t)
		s.draw("a1", "Plan", "r1")
		n := s.draw("a2", "Other", "r1")
		s.move(s.cfg.ExportDir, filepath.Join(s.vault, "Kobo notes"))
		// The tablet adds a picture to one note: the hub writes its image
		// file, and makes the folder for it.
		pic := testImage(t, "png", 4, 4)
		id := fileIDOf(pic)
		if _, _, err := s.files.put("a2", id, "", pic); err != nil {
			t.Fatal(err)
		}
		putAll(t, n, `{"id":"i1","type":"image","x":0,"y":0,"width":4,"height":4,"fileId":"`+id+`","updated":100}`)
		s.send(n)
		s.stays("a1")
		if _, err := os.Stat(filepath.Join(s.vault, "Kobo notes", "Plan.excalidraw.md")); err != nil {
			t.Fatal(err)
		}
	})
}
