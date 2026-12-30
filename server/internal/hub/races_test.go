package hub

// Tests for steps that read, check and write across locks or against
// other programs: each opens the window between two steps and puts the
// other side's change in it.

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// pipePicture makes the stored bytes of a picture of the note a named
// pipe, so a reader of them waits until they are fed: a way to hold the
// exporter in the middle of a write. It returns the picture's file id and
// wait, which returns once a reader is waiting, with the function that
// feeds it the bytes. wait fails the test when gone closes first.
func pipePicture(t *testing.T, files *fileStore, noteID string) (string, func(gone <-chan error) func()) {
	t.Helper()
	pic := testImage(t, "png", 2, 2)
	id := fileIDOf(pic)
	if err := os.MkdirAll(files.noteDir(noteID), 0o700); err != nil {
		t.Fatal(err)
	}
	pipe := filepath.Join(files.noteDir(noteID), id+".png")
	if err := syscall.Mkfifo(pipe, 0o600); err != nil {
		t.Skipf("no named pipes here: %v", err)
	}
	wait := func(gone <-chan error) func() {
		// Opening without blocking fails until a reader has the pipe open.
		var w *os.File
		for deadline := time.Now().Add(5 * time.Second); w == nil; time.Sleep(time.Millisecond) {
			select {
			case err := <-gone:
				t.Fatalf("finished before it read the picture: %v", err)
			default:
			}
			if time.Now().After(deadline) {
				t.Fatal("nothing read the picture")
			}
			w, _ = os.OpenFile(pipe, os.O_WRONLY|syscall.O_NONBLOCK, 0)
		}
		return func() {
			w.Write(pic)
			w.Close()
		}
	}
	return id, wait
}

// imageOf returns an image element showing the picture id.
func imageOf(elID, fileID string) excalidraw.Element {
	el := excalidraw.Defaults(excalidraw.Image)
	el.ID, el.FileID, el.Width, el.Height, el.Updated = elID, fileID, 10, 10, 300
	return el
}

// TestExportLeavesAFileChangedWhileItWrites edits the note's Obsidian file
// while the hub writes it (here while it copies a picture into
// kobodraw-files): the hub must not write over the edit, which it has not
// read.
func TestExportLeavesAFileChangedWhileItWrites(t *testing.T) {
	files, _ := openFiles(t.TempDir())
	ex, _ := newExporter(t.TempDir(), true, files)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	path := export(t, ex, n)

	id, wait := pipePicture(t, files, testNote)
	n.Elements = append(n.Elements, imageOf("i1", id))
	done := make(chan error, 1)
	go func() {
		_, err := ex.Export(n)
		done <- err
	}()
	// The exporter has read the file and holds in the middle of its write
	// until the pipe is fed; the edit lands in that window.
	feed := wait(done)
	edited := strings.Replace(readString(t, path), "⚠==\n", "⚠==\nwritten in Obsidian\n", 1)
	writeString(t, path, edited)
	feed()
	err := <-done
	if got := readString(t, path); got != edited {
		t.Fatalf("the hub wrote over an edit made while it wrote the file:\n%s", got)
	}
	if !errors.Is(err, errUnread) {
		t.Fatalf("Export returned %v, want errUnread", err)
	}
}

// TestExportLeavesAnUnreadFile changes the note's file and then exports a
// tablet change before the hub read the file: Export itself, not only its
// callers, must leave the file to be read first.
func TestExportLeavesAnUnreadFile(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		ex, _ := newExporter(t.TempDir(), obsidian, nil)
		n := note.New(testNote, "Board", 1)
		putAll(t, n, rectJSON("r1", 0, 100))
		path := export(t, ex, n)
		edited := readString(t, path) + "\n"
		writeString(t, path, edited)
		putAll(t, n, rectJSON("t2", 5, 200))
		if _, err := ex.Export(n); !errors.Is(err, errUnread) {
			t.Errorf("obsidian=%v: Export returned %v, want errUnread", obsidian, err)
		}
		if readString(t, path) != edited {
			t.Errorf("obsidian=%v: the hub wrote over a change it had not read", obsidian)
		}
	}
}

// TestPictureSentAgainIsNotPruned is the live page pasting a picture the
// hub stored long ago and that no element shows any more: the page sends
// the bytes, the hub has them already, and the note is saved before the
// element arrives. The picture must still be there for the element.
func TestPictureSentAgainIsNotPruned(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("n", 100))
	d.read()
	pic := testImage(t, "png", 3, 2)
	id := fileIDOf(pic)
	url := h.base + "/api/notes/" + testNote + "/files/" + id
	if code := h.do(t, http.MethodPut, url, "image/png", pic); code != http.StatusNoContent {
		t.Fatalf("PUT: %d", code)
	}
	old := time.Now().Add(-2 * pruneAfter)
	os.Chtimes(filepath.Join(h.files.noteDir(testNote), id+".png"), old, old)

	if code := h.do(t, http.MethodPut, url, "image/png", pic); code != http.StatusNoContent {
		t.Fatalf("PUT again: %d", code)
	}
	h.export(testNote)
	if !h.files.has(testNote, id) {
		t.Fatal("the picture was deleted between its bytes and its element")
	}
}

// TestPictureAnExportLinksIsKept copies a picture of one note into
// another note's file in Obsidian, then the first note drops it: the
// picture file in kobodraw-files must stay while the second note's file
// links it.
func TestPictureAnExportLinksIsKept(t *testing.T) {
	files, _ := openFiles(t.TempDir())
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, files)
	png := testImage(t, "png", 2, 1)
	pic := fileIDOf(png)
	for _, id := range []string{"a1", "b2"} {
		if _, _, err := files.put(id, pic, "", png); err != nil {
			t.Fatal(err)
		}
	}
	a, b := pictureNote("a1", 1, pic), note.New("b2", "Other", 2)
	ex.Reserve([]*note.Note{a, b})
	export(t, ex, a)
	pb := export(t, ex, b)
	picPath := filepath.Join(dir, picturesDir, pic+".png")

	// In Obsidian the picture is pasted into b's drawing, linking the
	// same file; the hub reads b's file.
	shown := b.Clone()
	shown.Elements = append(shown.Elements, imageOf("i9", pic))
	md, err := shown.Obsidian(nil, note.ObsidianOptions{Files: []excalidraw.EmbeddedFile{{ID: pic, Link: pic + ".png"}}})
	if err != nil {
		t.Fatal(err)
	}
	writeString(t, pb, string(md))
	readFile(t, ex, b, pb)

	a.Elements = nil
	export(t, ex, a)
	clean(t, ex)
	if !exists(picPath) {
		t.Fatal("a picture another note's file links was deleted")
	}
}

// TestPictureABehindExportLinksIsKept: a note's file still links a
// picture the note no longer shows, since its last export failed. The
// next start must not delete the picture file under it.
func TestPictureABehindExportLinksIsKept(t *testing.T) {
	files, _ := openFiles(t.TempDir())
	dir, state := t.TempDir(), t.TempDir()
	png := testImage(t, "png", 2, 1)
	pic := fileIDOf(png)
	if _, _, err := files.put("a1", pic, "", png); err != nil {
		t.Fatal(err)
	}
	a := pictureNote("a1", 1, pic)
	ex, _ := newExporter(dir, true, files)
	ex.loadState(state)
	ex.Reserve([]*note.Note{a})
	export(t, ex, a)

	a.Elements = nil
	ex2, _ := newExporter(dir, true, files)
	ex2.loadState(state)
	ex2.Reserve([]*note.Note{a})
	clean(t, ex2)
	if !exists(filepath.Join(dir, picturesDir, pic+".png")) {
		t.Fatal("the start deleted a picture the note's file still links")
	}
}

// TestEditReadFromAFileOutlivesACrash reads an edit from a note's file
// and has the hub die before its debounced save. The record says the
// file was read, so the next start does not read it again: the note must
// be on disk with the edit already, or the next write of the file drops
// the edit there too.
func TestEditReadFromAFileOutlivesACrash(t *testing.T) {
	cfg := Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Quiet: time.Hour, MaxWait: time.Hour}
	h, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	if _, err := h.applySnapshot(protocol.Snapshot{Note: n}); err != nil {
		t.Fatal(err)
	}
	h.export(testNote)
	path := filepath.Join(cfg.ExportDir, "Board.excalidraw")
	writeString(t, path, `{"type":"excalidraw","elements":[`+rectJSON("r1", 0, 100)+`,`+rectJSON("u1", 7, time.Now().UnixMilli())+`]}`)
	st, _ := statFile(path)
	h.readExport(fileChange{id: testNote, path: path, st: st})
	if got, _ := h.store.Get(testNote); len(got.Elements) != 2 {
		t.Fatalf("the edit was not taken: %v", elementIDs(got.Elements))
	}

	// The hub dies here, without Close; the system lets go of its lock
	// on the data folder. The next one starts.
	h.lock.Close()
	again := startHubWith(t, Config{DataDir: cfg.DataDir, ExportDir: cfg.ExportDir})
	if got, _ := again.store.Get(testNote); len(got.Elements) != 2 {
		t.Fatalf("the edit read before the crash is gone: %v", elementIDs(got.Elements))
	}
}

// TestReplacingAPlainFileKeepsItWhenItChanges edits a note's plain
// .excalidraw file while the hub, starting with -obsidian, writes the
// note's .excalidraw.md file to replace it (here while it copies a
// picture into kobodraw-files): the plain file, with the edit the hub
// has not read, must stay.
func TestReplacingAPlainFileKeepsItWhenItChanges(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	n := note.New("a1", "Board", 1)
	plain, _ := newExporter(dir, false, files)
	plain.Reserve([]*note.Note{n})
	path := export(t, plain, n)
	pic, wait := pipePicture(t, files, "a1")
	if err := n.Put(imageOf("i1", pic)); err != nil {
		t.Fatal(err)
	}
	ob, _ := newExporter(dir, true, files)
	ob.Reserve([]*note.Note{n})
	gone := make(chan error, 1)
	go func() {
		ob.ReplacePlainFiles([]*note.Note{n}, take(t, ob, n))
		gone <- errors.New("ReplacePlainFiles returned")
	}()
	feed := wait(gone)
	edited := strings.Replace(readString(t, path), `"elements":[]`, `"elements":[`+rectJSON("u1", 7, 500)+`]`, 1)
	if edited == readString(t, path) {
		t.Fatal("the edit changed nothing")
	}
	writeString(t, path, edited)
	feed()
	select {
	case <-gone:
	case <-time.After(5 * time.Second):
		t.Fatal("ReplacePlainFiles did not return")
	}
	if !exists(path) || readString(t, path) != edited {
		t.Fatal("the plain file was removed with an edit the hub had not read")
	}
}

// TestLivePageEditOutlivesACrash makes an edit on the live page while no
// tablet is connected, with a quiet time far longer than the test: the
// edit is only on the Mac, so it must be on disk at once, or a hub killed
// now loses it.
func TestLivePageEditOutlivesACrash(t *testing.T) {
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(), Quiet: time.Hour, MaxWait: time.Hour})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	if _, err := h.applySnapshot(protocol.Snapshot{Note: note.New(testNote, "Board", 1)}); err != nil {
		t.Fatal(err)
	}
	v := dialViewer(t, &testHub{Hub: h})
	v.expect("notes")
	v.send(`{"t":"update","note":"` + testNote + `","el":` + rectJSON("m1", 3, 0) + `}`)

	stored := filepath.Join(h.store.Dir(), testNote+".excalidraw")
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		b, err := os.ReadFile(stored)
		if err != nil {
			t.Fatal(err)
		}
		if n, err := note.Decode(b); err == nil {
			if _, ok := n.Element("m1"); ok {
				return
			}
		}
		if time.Now().After(deadline) {
			t.Fatal("the live page's edit is still only in memory")
		}
	}
}

// TestFileEditsAreSavedOnce: edits read from an export file, a note's or a
// book's, are on disk when the file counts as read, by one save after the
// last of them and none before. What the hub takes out of a note on its own
// is saved at once.
func TestFileEditsAreSavedOnce(t *testing.T) {
	own, page := note.New("own1", "Board", 1), pageInk("n3", 3, "r1", "r2")
	putAll(t, own, rectJSON("r1", 10, 5), rectJSON("r2", 20, 5),
		`{"id":"i1","type":"image","width":4,"height":4,"fileId":"f1","customData":{"kobodraw_role":"screen"},"updated":5}`)
	h := bookHub(t, true, own, page)
	var early atomic.Int64
	h.flusher = newFlusher(func(string) { early.Add(1) })
	for _, c := range []struct {
		file string
		n    *note.Note
	}{{"own1", own}, {bookFile(page), page}} {
		if err := h.export(c.file); err != nil {
			t.Fatal(err)
		}
		editCanvas(t, h.exporter.written[c.file].Path, func(els []map[string]any) []map[string]any {
			for _, el := range els {
				if id := el["id"].(string); strings.HasSuffix(id, "r1") || strings.HasSuffix(id, "r2") {
					el["x"] = el["x"].(float64) + 1
					changedOnMac(el)
				}
			}
			return els
		})
		if !readCanvas(h, c.file) {
			t.Fatalf("%s was not read", c.file)
		}
		h.flusher.Wait()
		if early.Load() != 0 {
			t.Errorf("%s: %d saves while the edits came in", c.file, early.Load())
		}
		saved, err := note.Decode([]byte(readString(t, h.store.Path(c.n.ID()))))
		if err != nil {
			t.Fatal(err)
		}
		for i := range 2 {
			if got, want := saved.Elements[i].X, c.n.Elements[i].X+1; got != want {
				t.Errorf("%s: %s on disk at %v, want %v", c.file, saved.Elements[i].ID, got, want)
			}
		}
	}
	if err := h.removeScreenPictures("own1"); err != nil {
		t.Fatal(err)
	}
	h.flusher.Wait()
	if early.Load() != 1 {
		t.Errorf("a screen picture taken out: %d saves, want 1", early.Load())
	}
}

// TestPictureLinkedFromAnOldRecordIsKept: a record kept by 0.12.4 does
// not list the pictures its file links. The first start after the update
// must not delete a picture only that file links (the note dropped it,
// and the file is behind). Once the file is written again its record
// lists what it links, and the picture goes, also across a restart.
func TestPictureLinkedFromAnOldRecordIsKept(t *testing.T) {
	files, _ := openFiles(t.TempDir())
	dir, state := t.TempDir(), t.TempDir()
	png := testImage(t, "png", 2, 1)
	pic := fileIDOf(png)
	if _, _, err := files.put("a1", pic, "", png); err != nil {
		t.Fatal(err)
	}
	a := pictureNote("a1", 1, pic)
	start := func() *exporter {
		ex, _ := newExporter(dir, true, files)
		ex.loadState(state)
		ex.Reserve([]*note.Note{a})
		clean(t, ex)
		return ex
	}
	export(t, start(), a)
	record := filepath.Join(state, "a1.json")
	var old map[string]any
	dec := json.NewDecoder(strings.NewReader(readString(t, record)))
	dec.UseNumber()
	if err := dec.Decode(&old); err != nil {
		t.Fatal(err)
	}
	delete(old, "files")
	b, _ := json.Marshal(old)
	writeString(t, record, string(b))

	a.Elements = nil
	picPath := filepath.Join(dir, picturesDir, pic+".png")
	ex := start()
	if !exists(picPath) {
		t.Fatal("the start deleted a picture a file whose record lists no pictures may link")
	}
	export(t, ex, a)
	clean(t, ex)
	if exists(picPath) {
		t.Fatal("the picture stayed after the file that linked it was written without it")
	}

	// A record that lists no pictures is no record without the list.
	writeString(t, picPath, string(png))
	m := loadManifest(filepath.Dir(picPath))
	m.add(pic+".png", png)
	m.save()
	start()
	if exists(picPath) {
		t.Error("a picture no note and no file shows was kept after a restart")
	}
}
