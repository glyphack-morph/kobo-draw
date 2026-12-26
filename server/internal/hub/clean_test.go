package hub

import (
	"bytes"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"kobodraw/internal/note"
)

// TestDeletedDrawingLeavesNoPictures deletes, moves and restores drawings
// with pictures on the Mac, the way Obsidian does, around hub starts and
// kobodraw-hub clean.
func TestDeletedDrawingLeavesNoPictures(t *testing.T) {
	vault, outside := t.TempDir(), t.TempDir()
	exportDir := filepath.Join(vault, "Kobo")
	for _, dir := range []string{".obsidian", ".trash", "Kobo", "Topics"} {
		os.Mkdir(filepath.Join(vault, dir), 0o755)
	}
	// A folder kept elsewhere and linked into the vault, with a way back.
	os.Symlink(outside, filepath.Join(vault, "Linked"))
	os.Symlink(vault, filepath.Join(outside, "back"))
	cfg := Config{DataDir: t.TempDir(), ExportDir: exportDir, Obsidian: true}
	h := startHubWith(t, cfg)
	d := dialDevice(t, h)

	pic := func(i int) string { return fileIDOf(testImage(t, "png", i, 1)) + ".png" }
	at := func(i int) string { return filepath.Join(exportDir, picturesDir, pic(i)) }
	file := func(name string) string { return filepath.Join(exportDir, name+".excalidraw.md") }
	names := []string{"Kept", "Deleted", "Moved", "Embedded", "Linked", "Restored"}
	for i, name := range names {
		n := pictureNote("20261226-10000"+string(rune('0'+i))+"-aaaa", int64(i+1), fileIDOf(testImage(t, "png", i+1, 1)))
		n.AppState.Name = name
		if _, err := h.storeFile(n.ID(), n.FileIDs()[0], "image/png", testImage(t, "png", i+1, 1)); err != nil {
			t.Fatal(err)
		}
		sendNote(t, d, n)
		waitFor(t, func() bool { return exists(file(name)) })
	}
	page := pageInk("20261226-100009-book", 3, "s1")
	sendNote(t, d, page)
	waitFor(t, func() bool { return exists(file("Classical Mechanics")) })

	move := func(from, to string) {
		t.Helper()
		if err := os.Rename(from, to); err != nil {
			t.Fatal(err)
		}
	}
	trash := filepath.Join(vault, ".trash", "Restored.excalidraw.md")
	os.Remove(file("Deleted"))
	os.Remove(file("Classical Mechanics"))
	move(file("Moved"), filepath.Join(vault, "Topics", "My drawing.excalidraw.md"))
	os.Remove(file("Embedded"))
	writeString(t, filepath.Join(vault, "Topics", "Note.md"), "See ![["+pic(4)+"]]")
	move(file("Linked"), filepath.Join(outside, "Linked.excalidraw.md"))
	move(file("Restored"), trash)

	code, _, body := h.request(t, http.MethodPost, h.base+"/api/clean", "", nil)
	var got struct{ Removed []string }
	if err := json.Unmarshal(body, &got); err != nil || code != http.StatusOK {
		t.Fatalf("clean: %d %s", code, body)
	}
	want := []string{pic(2), pic(6)}
	slices.Sort(want)
	if !slices.Equal(got.Removed, want) {
		t.Fatalf("removed %v, want the pictures of the deleted drawings %v", got.Removed, want)
	}
	for _, i := range []int{1, 3, 4, 5} {
		if !exists(at(i)) {
			t.Errorf("the picture of %s, which the vault links, was deleted", names[i-1])
		}
	}

	// What was deleted stays deleted over a restart, the book's file too,
	// and the start cleans up by itself.
	os.Remove(filepath.Join(vault, "Topics", "Note.md"))
	h.Close()
	h = startHubWith(t, cfg)
	waitFor(t, func() bool { return !exists(at(4)) })
	time.Sleep(5 * h.cfg.Quiet)
	if exists(file("Deleted")) || exists(file("Classical Mechanics")) {
		t.Error("the start wrote a file again that was deleted on the Mac")
	}

	// A drawing back from the trash gets its picture back.
	move(trash, file("Restored"))
	waitFor(t, func() bool { return exists(at(6)) })
	if b, _ := os.ReadFile(at(6)); !bytes.Equal(b, testImage(t, "png", 6, 1)) {
		t.Error("the picture that came back has other bytes")
	}

	// Ink on the tablet writes a deleted drawing again, with its picture.
	n, ok := h.store.Deleted("20261226-100001-aaaa")
	if !ok {
		t.Fatal("the note of the deleted drawing is not deleted")
	}
	putAll(t, n, rectJSON("r1", 0, 100))
	n.Kobodraw.Updated++
	d = dialDevice(t, h)
	sendNote(t, d, n)
	waitFor(t, func() bool { return exists(file("Deleted")) && exists(at(2)) })
	sendNote(t, d, func() *note.Note {
		p := pageInk("20261226-100009-book", 3, "s1", "s2")
		p.Kobodraw.Updated = page.Kobodraw.Updated + 1
		return p
	}())
	waitFor(t, func() bool { return exists(file("Classical Mechanics")) })
}

// TestCleanKeepsPicturesOfAVaultItCannotRead: a folder of the vault the
// hub may not read may hold a drawing that links them.
func TestCleanKeepsPicturesOfAVaultItCannotRead(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("root reads every folder")
	}
	files, _ := openFiles(t.TempDir())
	dir := t.TempDir()
	png := testImage(t, "png", 2, 1)
	id := fileIDOf(png)
	files.put("a1", id, "", png)
	ex, _ := newExporter(dir, true, files)
	n := pictureNote("a1", 1, id)
	ex.Reserve([]*note.Note{n})
	os.Remove(export(t, ex, n))
	locked := filepath.Join(dir, "locked")
	os.Mkdir(locked, 0)
	defer os.Chmod(locked, 0o755)
	if _, err := ex.CleanPictures(t.Context()); err == nil || !exists(filepath.Join(dir, picturesDir, id+".png")) {
		t.Fatalf("a picture was deleted without reading all of the vault (error %v)", err)
	}
	os.Chmod(locked, 0o755)
	if got := clean(t, ex); len(got) != 1 {
		t.Fatalf("removed %v", got)
	}
}
