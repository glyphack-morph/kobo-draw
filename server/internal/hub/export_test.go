package hub

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

func TestSafeName(t *testing.T) {
	cases := map[string]string{
		"Meeting notes":    "Meeting notes",
		"a/b:c*d?":         "a-b-c-d-",
		"  .hidden. ":      "hidden",
		"":                 "Untitled",
		"line\nbreak\ttab": "line break tab",
		`<x>|"y"\z`:        "-x---y--z",
		"Ünïcödé ✏️ notes": "Ünïcödé ✏️ notes",
	}
	for in, want := range cases {
		if got := SafeName(in); got != want {
			t.Errorf("SafeName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestNamerCollisions(t *testing.T) {
	nm := newNamer()
	if base, _ := nm.Assign("id1", "Notes"); base != "Notes" {
		t.Errorf("first: %q", base)
	}
	if base, _ := nm.Assign("id2", "notes"); base != "notes (id2)" {
		t.Errorf("same name other case: %q", base)
	}
	if base, prev := nm.Assign("id1", "Notes"); base != "Notes" || prev != "" {
		t.Errorf("repeat: %q %q", base, prev)
	}
	if base, prev := nm.Assign("id1", "Renamed"); base != "Renamed" || prev != "Notes" {
		t.Errorf("rename: %q %q", base, prev)
	}
	if base, _ := nm.Assign("id3", "Notes"); base != "Notes" {
		t.Errorf("freed name not reused: %q", base)
	}
	if base, prev := nm.Assign("id2", "notes"); base != "notes (id2)" || prev != "" {
		t.Errorf("suffixed name changed: %q %q", base, prev)
	}
}

func encoded(t *testing.T, n *note.Note) []byte {
	t.Helper()
	b, err := n.Encode()
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestExporterWritesAndRenames(t *testing.T) {
	dir := t.TempDir()
	ex, err := newExporter(dir, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	a := note.New("a1", "Same", 1)
	b := note.New("b2", "Same", 2)
	ex.Reserve([]*note.Note{b, a})
	pa, _ := ex.Export(a, encoded(t, a))
	pb, _ := ex.Export(b, encoded(t, b))
	if filepath.Base(pa) != "Same.excalidraw" || filepath.Base(pb) != "Same (b2).excalidraw" {
		t.Errorf("paths %s %s", pa, pb)
	}
	stored, _ := a.Encode()
	got, _ := os.ReadFile(pa)
	if string(got) != string(stored) {
		t.Error("export is not byte for byte the stored document")
	}
	a.Rename("Other")
	pa2, err := ex.Export(a, encoded(t, a))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(pa); !os.IsNotExist(err) {
		t.Error("old export file was not removed after rename")
	}
	if filepath.Base(pa2) != "Other.excalidraw" {
		t.Errorf("renamed path %s", pa2)
	}
}

func TestExporterObsidian(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	board := note.New("a1", "Board", 1)
	p, err := ex.Export(board, encoded(t, board))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	if filepath.Base(p) != "Board.excalidraw.md" || len(b) == 0 || string(b[:4]) != "---\n" {
		t.Errorf("obsidian export %s: %.40q", p, b)
	}
}

// export writes the note and fails the test on an error.
func export(t *testing.T, ex *exporter, n *note.Note) string {
	t.Helper()
	p, err := ex.Export(n, encoded(t, n))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func readString(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func writeString(t *testing.T, path, s string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(s), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestObsidianExportKeepsTheUsersParts(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	n := note.New("a1", "Board", time.Date(2026, 12, 8, 9, 14, 0, 0, time.Local).Unix())
	p := export(t, ex, n)
	first := readString(t, p)
	day := "[[2026-12-08]]\n"
	if !strings.Contains(first, "⚠==\n\n"+day+"\n# Excalidraw Data") || !strings.Contains(first, "\nkobodraw-id: a1\n") {
		t.Fatalf("first file:\n%s", first)
	}
	// In Obsidian: a tag and a property added, the daily link replaced by
	// the user's own text.
	edited := strings.Replace(first, "  - excalidraw\n", "  - excalidraw\n  - sketch\nproject: \"[[Garden]]\"\n", 1)
	edited = strings.Replace(edited, day, "Ideas for the garden.\n", 1)
	writeString(t, p, edited)
	n.Kobodraw.Updated += 3600
	n.Rename("Board")
	export(t, ex, n)
	got := readString(t, p)
	for _, want := range []string{"  - sketch\nproject: \"[[Garden]]\"\n", "⚠==\n\nIdeas for the garden.\n\n# Excalidraw Data"} {
		if !strings.Contains(got, want) {
			t.Errorf("rewritten file misses %q:\n%s", want, got)
		}
	}
	if strings.Contains(got, day) {
		t.Error("the deleted daily link came back")
	}
	if !strings.Contains(got, "\nupdated: "+time.Unix(n.Kobodraw.Updated, 0).Format("2006-01-02T15:04")+"\n") {
		t.Errorf("updated not rewritten:\n%s", got)
	}

	// A rename on the tablet takes the user's parts to the new file.
	n.Rename("Garden board")
	p2 := export(t, ex, n)
	if filepath.Base(p2) != "Garden board.excalidraw.md" || !strings.Contains(readString(t, p2), "Ideas for the garden.") {
		t.Errorf("renamed file %s:\n%s", p2, readString(t, p2))
	}
	if _, err := os.Stat(p); !os.IsNotExist(err) {
		t.Error("the file under the old name is still there")
	}
}

func TestExportNeverWritesOverOtherFiles(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	mine := "# Board\nmy own note, not a drawing\n"
	other := "---\nkobodraw-id: z9\n---\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n%%"
	writeString(t, filepath.Join(dir, "Board.excalidraw.md"), mine)
	writeString(t, filepath.Join(dir, "Board (a1).excalidraw.md"), other)
	n := note.New("a1", "Board", 1)
	p := export(t, ex, n)
	if filepath.Base(p) != "Board (a1) 2.excalidraw.md" {
		t.Errorf("written to %s", p)
	}
	if readString(t, filepath.Join(dir, "Board.excalidraw.md")) != mine || readString(t, filepath.Join(dir, "Board (a1).excalidraw.md")) != other {
		t.Error("a file that is not the note's was changed")
	}
	writeString(t, p, strings.Replace(readString(t, p), "⚠==\n", "⚠==\nkept text\n", 1))

	// After a restart, with the plain name free again, the note stays in
	// the file that holds its text.
	os.Remove(filepath.Join(dir, "Board.excalidraw.md"))
	ex2, _ := newExporter(dir, true, nil)
	ex2.Reserve([]*note.Note{n})
	if p2 := export(t, ex2, n); p2 != p || !strings.Contains(readString(t, p2), "kept text") {
		t.Errorf("after a restart written to %s", p2)
	}

	// The note's own file that can no longer be merged is left as it is.
	broken := "---\nkobodraw-id: a1\n---\nthe drawing data was deleted\n"
	writeString(t, p, broken)
	p3 := export(t, ex2, n)
	if p3 == p || readString(t, p) != broken {
		t.Errorf("written to %s; broken file now:\n%s", p3, readString(t, p))
	}
}

func TestPlainExportNeverWritesOverOtherFiles(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, false, nil)
	foreign := `{"type":"excalidraw","elements":[]}`
	writeString(t, filepath.Join(dir, "Board.excalidraw"), foreign)
	n := note.New("a1", "Board", 1)
	p := export(t, ex, n)
	if filepath.Base(p) != "Board (a1).excalidraw" || readString(t, filepath.Join(dir, "Board.excalidraw")) != foreign {
		t.Errorf("written to %s", p)
	}
	n.Kobodraw.Updated = 5
	if p2 := export(t, ex, n); p2 != p {
		t.Errorf("second write went to %s", p2)
	}
	os.Remove(filepath.Join(dir, "Board.excalidraw"))
	ex2, _ := newExporter(dir, false, nil)
	ex2.Reserve([]*note.Note{n})
	if p2 := export(t, ex2, n); p2 != p {
		t.Errorf("after a restart written to %s, not the note's file %s", p2, p)
	}
	if _, err := os.Stat(filepath.Join(dir, "Board.excalidraw")); !os.IsNotExist(err) {
		t.Error("a second file was made for the note")
	}
}

func TestObsidianExportTakesOverItsOldFiles(t *testing.T) {
	dir := t.TempDir()
	board := note.New("a1", "Board", 1)
	legacy := "---\n\nexcalidraw-plugin: parsed\ntags: [excalidraw]\n\n---\n==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠==\n\nold notes\n\n" +
		"# Excalidraw Data\n\n## Text Elements\n%%\n## Drawing\n```json\n{\"type\":\"excalidraw\",\"kobodraw\":{\"id\":\"a1\"}}\n```\n%%"
	writeString(t, filepath.Join(dir, "Board.excalidraw.md"), legacy)
	ex, _ := newExporter(dir, true, nil)
	ex.dailyLink = false
	p := export(t, ex, board)
	got := readString(t, p)
	if filepath.Base(p) != "Board.excalidraw.md" || !strings.HasPrefix(got, "---\n\nexcalidraw-plugin: parsed\ntags: [excalidraw]\n") ||
		!strings.Contains(got, "kobodraw-id: a1\n\n---\n") || !strings.Contains(got, "\n\nold notes\n\n# Excalidraw Data") {
		t.Errorf("the hub's file from before kobodraw-id:\n%s", got)
	}
}

func TestObsidianNewFileWithoutDailyLink(t *testing.T) {
	ex, _ := newExporter(t.TempDir(), true, nil)
	ex.dailyLink = false
	if got := readString(t, export(t, ex, note.New("a1", "Board", 1))); strings.Contains(got, "[[") {
		t.Errorf("links without the daily link:\n%s", got)
	}
}

// pictureNote returns a note showing the pictures of the given file ids.
func pictureNote(id string, created int64, fileIDs ...string) *note.Note {
	n := note.New(id, "Pictures "+id, created)
	for i, f := range fileIDs {
		el := excalidraw.Defaults(excalidraw.Image)
		el.ID, el.Width, el.Height, el.FileID = fmt.Sprintf("i%d", i), 10, 10, f
		n.Elements = append(n.Elements, el)
	}
	return n
}

func TestObsidianExportRemovesPicturesNoNoteShows(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	png1, png2, png3 := testImage(t, "png", 1, 1), testImage(t, "png", 2, 1), testImage(t, "png", 3, 1)
	id1, id2, id3 := fileIDOf(png1), fileIDOf(png2), fileIDOf(png3)
	for _, f := range []struct {
		note, id string
		data     []byte
	}{{"a1", id1, png1}, {"a1", id2, png2}, {"b2", id2, png2}, {"a1", id3, png3}} {
		if _, _, err := files.put(f.note, f.id, "", f.data); err != nil {
			t.Fatal(err)
		}
	}
	pics := filepath.Join(dir, picturesDir)
	os.MkdirAll(pics, 0o755)
	writeString(t, filepath.Join(pics, "mine.png"), "the user's own picture")
	ex, _ := newExporter(dir, true, files)
	a, b := pictureNote("a1", 1, id1, id2, id3), pictureNote("b2", 2, id2)
	ex.Reserve([]*note.Note{a, b})
	export(t, ex, a)
	export(t, ex, b)
	for _, id := range []string{id1, id2, id3} {
		if _, err := os.Stat(filepath.Join(pics, id+".png")); err != nil {
			t.Fatalf("picture %s not written: %v", id, err)
		}
	}
	writeString(t, filepath.Join(pics, id3+".png"), "changed by the user")

	a.Elements = nil
	export(t, ex, a)
	if _, err := os.Stat(filepath.Join(pics, id1+".png")); !os.IsNotExist(err) {
		t.Error("a picture no note shows is still there")
	}
	if _, err := os.Stat(filepath.Join(pics, id2+".png")); err != nil {
		t.Error("a picture another note shows was removed")
	}
	if readString(t, filepath.Join(pics, id3+".png")) != "changed by the user" || readString(t, filepath.Join(pics, "mine.png")) != "the user's own picture" {
		t.Error("a file the hub did not write, or that changed, was removed")
	}

	// A new run reads the list back and still knows the hub's files.
	b.Elements = nil
	ex2, _ := newExporter(dir, true, files)
	ex2.Reserve([]*note.Note{a, b})
	if _, err := os.Stat(filepath.Join(pics, id2+".png")); !os.IsNotExist(err) {
		t.Error("after a restart a picture no note shows is still there")
	}
}

// exists reports whether path exists, not following a link.
func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

func TestObsidianStartReplacesPlainFiles(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	png := testImage(t, "png", 1, 1)
	pic := fileIDOf(png)
	if _, _, err := files.put("p4", pic, "", png); err != nil {
		t.Fatal(err)
	}
	board, kept, gone, both, pics := note.New("a1", "Board", 1), note.New("b2", "Kept", 2), note.New("c3", "Gone", 3),
		note.New("d5", "Both", 4), pictureNote("p4", 5, pic)
	notes := []*note.Note{board, kept, gone, both, pics}
	plain, _ := newExporter(dir, false, files)
	plain.Reserve(notes)
	for _, n := range notes {
		export(t, plain, n)
	}
	os.Remove(filepath.Join(dir, "Gone.excalidraw"))
	// Kept.excalidraw is another note's, and a file without an id holds
	// the second name of Board.
	foreign := `{"type":"excalidraw","kobodraw":{"id":"z9"}}`
	writeString(t, filepath.Join(dir, "Kept.excalidraw"), foreign)
	writeString(t, filepath.Join(dir, "Board (a1).excalidraw"), `{"type":"excalidraw"}`)
	// Both already has an Obsidian file with the user's text.
	ob, _ := newExporter(dir, true, files)
	ob.dailyLink = false
	mdBoth := export(t, ob, both)
	writeString(t, mdBoth, strings.Replace(readString(t, mdBoth), "⚠==\n", "⚠==\nmy text\n", 1))

	ob2, _ := newExporter(dir, true, files)
	ob2.Reserve(notes)
	ob2.ReplacePlainFiles(notes)
	for _, name := range []string{"Board.excalidraw", "Both.excalidraw", "Pictures p4.excalidraw"} {
		if exists(filepath.Join(dir, name)) {
			t.Errorf("%s was not removed", name)
		}
	}
	for _, name := range []string{"Board.excalidraw.md", "Both.excalidraw.md", "Pictures p4.excalidraw.md"} {
		if !strings.Contains(readString(t, filepath.Join(dir, name)), "kobodraw-id: ") {
			t.Errorf("%s is not a note's Obsidian file", name)
		}
	}
	if readString(t, filepath.Join(dir, "Kept.excalidraw")) != foreign || readString(t, filepath.Join(dir, "Board (a1).excalidraw")) != `{"type":"excalidraw"}` {
		t.Error("a file that is not the note's was changed")
	}
	if exists(filepath.Join(dir, "Kept.excalidraw.md")) || exists(filepath.Join(dir, "Gone.excalidraw.md")) {
		t.Error("a note without a plain file of its own was exported")
	}
	if !strings.Contains(readString(t, mdBoth), "⚠==\nmy text\n") {
		t.Error("the user's text in the Obsidian file was lost")
	}
	if b, err := os.ReadFile(filepath.Join(dir, picturesDir, pic+".png")); err != nil || string(b) != string(png) {
		t.Errorf("picture file: %v", err)
	}
	if !strings.Contains(readString(t, filepath.Join(dir, picturesDir, manifestName)), pic+".png") {
		t.Error("the picture is not in the manifest")
	}
	// The next start finds nothing to do and the picture stays shown.
	ob3, _ := newExporter(dir, true, files)
	ob3.Reserve(notes)
	ob3.ReplacePlainFiles(notes)
	if !exists(filepath.Join(dir, picturesDir, pic+".png")) {
		t.Error("the picture was removed on the next start")
	}
}

func TestObsidianStartKeepsPlainFileWhenWriteFails(t *testing.T) {
	dir := t.TempDir()
	n := note.New("a1", "Board", 1)
	plain, _ := newExporter(dir, false, nil)
	p := export(t, plain, n)
	// Every Obsidian name of the note is held by another note's file.
	for _, base := range variants("Board", "a1") {
		writeString(t, filepath.Join(dir, base+".excalidraw.md"), "---\nkobodraw-id: z9\n---\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n%%")
	}
	ob, _ := newExporter(dir, true, nil)
	ob.Reserve([]*note.Note{n})
	ob.ReplacePlainFiles([]*note.Note{n})
	if !exists(p) {
		t.Error("the plain file was removed though no Obsidian file was written")
	}
}

func TestPlainStartNeverRemovesObsidianFiles(t *testing.T) {
	dir := t.TempDir()
	n := note.New("a1", "Board", 1)
	ob, _ := newExporter(dir, true, nil)
	md := export(t, ob, n)
	before := readString(t, md)
	plain, _ := newExporter(dir, false, nil)
	plain.Reserve([]*note.Note{n})
	plain.ReplacePlainFiles([]*note.Note{n})
	export(t, plain, n)
	if readString(t, md) != before {
		t.Error("the plain mode changed or removed the Obsidian file")
	}
}
