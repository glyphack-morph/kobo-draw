package hub

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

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

// TestLongNamesFit gives notes names whose files would be longer than
// the 255 bytes file systems allow. Every name a note may be written
// under fits with the longest extension, cut between characters; names
// that fit already stay as they are.
func TestLongNamesFit(t *testing.T) {
	const id = "20261109-143012-k7x2"
	for _, name := range []string{strings.Repeat("字", 100), strings.Repeat("😀", 100), strings.Repeat("a", 99) + "字",
		strings.Repeat("é", 100), "Meeting notes", strings.Repeat("x", 150)} {
		safe := SafeName(name)
		if !strings.HasPrefix(name, safe) || !utf8.ValidString(safe) {
			t.Errorf("SafeName(%q) = %q", name, safe)
		}
		if len(name) <= 200 && utf8.RuneCountInString(name) <= 100 && safe != name {
			t.Errorf("SafeName(%q) = %q, a name that fits changed", name, safe)
		}
		for _, v := range variants(safe, id) {
			if len(v+".excalidraw.md") > 255 || !utf8.ValidString(v) {
				t.Errorf("variant %q of %q (%d bytes)", v, name, len(v))
			}
		}
		if base := clipBase(name, time.Date(2026, 12, 14, 9, 5, 0, 0, time.Local)); len(base+fmt.Sprint(" ", maxClipCopies)+".excalidraw.md") > 255 {
			t.Errorf("clip name %q (%d bytes)", base, len(base))
		}
	}
	if got := withID("Notes", id); got != "Notes ("+id+")" {
		t.Errorf("withID = %q", got)
	}
	if got := variants("Notes", id)[2]; got != "Notes ("+id+") 2" {
		t.Errorf("numbered variant = %q", got)
	}

	// Written for real, plain and for Obsidian, also under the note's
	// name with its id when another file holds the name.
	for _, obsidian := range []bool{false, true} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		name := strings.Repeat("字", 100)
		os.WriteFile(filepath.Join(dir, SafeName(name)+ex.ext()), []byte("someone else's"), 0o644)
		n := note.New(id, name, 1)
		if p, err := ex.Export(n); err != nil || !strings.Contains(p, id) {
			t.Fatalf("obsidian %v: %q %v", obsidian, p, err)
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

func TestExporterWritesAndRenames(t *testing.T) {
	dir := t.TempDir()
	ex, err := newExporter(dir, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	a := note.New("a1", "Same", 1)
	b := note.New("b2", "Same", 2)
	ex.Reserve([]*note.Note{b, a})
	pa, _ := ex.Export(a)
	pb, _ := ex.Export(b)
	if filepath.Base(pa) != "Same.excalidraw" || filepath.Base(pb) != "Same (b2).excalidraw" {
		t.Errorf("paths %s %s", pa, pb)
	}
	stored, _ := a.Encode()
	got, _ := os.ReadFile(pa)
	if string(got) != string(stored) {
		t.Error("export is not byte for byte the stored document")
	}
	a.Rename("Other")
	pa2, err := ex.Export(a)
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

// TestRenameOnlyInCase: on macOS, which ignores case in file names, the
// file of the old name is the note's file under the new name. A hard link
// stands in for that here. The hub must not remove it after writing.
func TestRenameOnlyInCase(t *testing.T) {
	for _, obsidian := range []bool{false, true} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		n := note.New("a1", "meeting", 1)
		old := export(t, ex, n)
		renamed := filepath.Join(dir, "Meeting"+ex.ext())
		if err := os.Link(old, renamed); err != nil {
			t.Skip("no hard links here")
		}
		n.Rename("Meeting")
		if p := export(t, ex, n); p != renamed {
			t.Fatalf("written to %s", p)
		}
		if !exists(old) {
			t.Errorf("obsidian %v: the file of the old name, the same file as the new one, was removed", obsidian)
		}
	}
}

func TestExporterObsidian(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	board := note.New("a1", "Board", 1)
	p, err := ex.Export(board)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(p)
	if filepath.Base(p) != "Board.excalidraw.md" || len(b) == 0 || string(b[:4]) != "---\n" {
		t.Errorf("obsidian export %s: %.40q", p, b)
	}
}

// readFile records the note's file at path as read, the way the hub does
// once it took the edits in it (readExport): with its drawing when it is
// the note's file, without when it cannot be read as one.
func readFile(t *testing.T, ex *exporter, n *note.Note, path string) {
	t.Helper()
	st, _ := statFile(path)
	c := fileChange{id: n.ID(), path: path, st: st}
	f, err := ex.readBack(c)
	if err != nil {
		ex.read(c.id, path, st, nil, 0, 0)
		return
	}
	els, _, _ := f.elements(n, ex.known(c.id, path).els())
	if els == nil {
		els = []excalidraw.Element{}
	}
	ex.read(c.id, path, st, els, metaHash(n), 0)
}

// take stands in for the hub when an exporter replaces the plain files of
// notes held in memory: it takes no edits, and records the file as read,
// as the hub does, when keep is set.
func take(t *testing.T, ex *exporter, notes ...*note.Note) func(fileChange, bool) (*note.Note, bool) {
	return func(c fileChange, keep bool) (*note.Note, bool) {
		for _, n := range notes {
			if n.ID() == c.id {
				if keep {
					readFile(t, ex, n, c.path)
				}
				return n, true
			}
		}
		return nil, false
	}
}

// exportAfterRead writes the note the way the hub does after a start:
// when Export finds a file of the note that this exporter never wrote or
// read, the file is read first.
func exportAfterRead(t *testing.T, ex *exporter, n *note.Note) string {
	t.Helper()
	if _, err := ex.Export(n); errors.Is(err, errUnread) {
		c, _ := ex.unreadFile(n.ID())
		readFile(t, ex, n, c.path)
	}
	p, err := ex.Export(n)
	if err != nil && !errors.Is(err, errUpToDate) {
		t.Fatal(err)
	}
	return p
}

// export writes the note and fails the test on an error.
func export(t *testing.T, ex *exporter, n *note.Note) string {
	t.Helper()
	p, err := ex.Export(n)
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
	readFile(t, ex, n, p)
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

func TestNamedFrameExportsInBothFormats(t *testing.T) {
	for _, obsidian := range []bool{false, true} {
		dir := t.TempDir()
		ex, err := newExporter(dir, obsidian, nil)
		if err != nil {
			t.Fatal(err)
		}
		name := "Budget"
		frame := excalidraw.Defaults(excalidraw.Frame)
		frame.ID, frame.X, frame.Y, frame.Width, frame.Height, frame.Name = "f1", 20, 30, 400, 80, &name
		n := note.New("n1", "Places", 1)
		n.Elements = append(n.Elements, frame)
		path := export(t, ex, n)

		data := []byte(readString(t, path))
		if obsidian {
			f, err := excalidraw.ParseObsidian(data)
			if err != nil {
				t.Fatal(err)
			}
			data, err = f.Scene()
			if err != nil {
				t.Fatal(err)
			}
		}
		scene, err := excalidraw.ParseScene(data)
		if err != nil {
			t.Fatal(err)
		}
		els, failed := scene.DecodeElements()
		if failed != 0 || len(els) != 1 || els[0].Type != excalidraw.Frame || els[0].Name == nil || *els[0].Name != name {
			t.Errorf("obsidian %v frame export: %+v, failed %d", obsidian, els, failed)
		}
	}
}

func TestObsidianRewriteKeepsExcalidrawAnchors(t *testing.T) {
	dir := t.TempDir()
	ex, _ := newExporter(dir, true, nil)
	n := note.New("n1", "Places", 1)
	path := export(t, ex, n)
	first := readString(t, path)
	withAnchors := strings.Replace(first, "excalidraw-plugin: parsed\n", "excalidraw-plugin: parsed\nexcalidraw-anchors: Budget\n", 1)
	writeString(t, path, withAnchors)
	readFile(t, ex, n, path)
	n.Kobodraw.Updated++
	export(t, ex, n)
	if got := readString(t, path); !strings.Contains(got, "excalidraw-anchors: Budget\n") {
		t.Fatalf("hub rewrite lost excalidraw-anchors:\n%s", got)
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
	if p2 := exportAfterRead(t, ex2, n); p2 != p || !strings.Contains(readString(t, p2), "kept text") {
		t.Errorf("after a restart written to %s", p2)
	}

	// The note's own file that can no longer be merged is left as it is.
	broken := "---\nkobodraw-id: a1\n---\nthe drawing data was deleted\n"
	writeString(t, p, broken)
	readFile(t, ex2, n, p)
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
	if p2 := exportAfterRead(t, ex2, n); p2 != p {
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
	// The hub reads the file at start and writes it at the note's next
	// change.
	exportAfterRead(t, ex, board)
	board.Kobodraw.Updated = 5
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

// clean deletes the pictures nothing links any more, as at start.
func clean(t *testing.T, ex *exporter) []string {
	t.Helper()
	removed, err := ex.CleanPictures(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	return removed
}

func TestCleanRemovesPicturesNothingLinks(t *testing.T) {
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
	if got := clean(t, ex); !slices.Equal(got, []string{id1 + ".png"}) || exists(filepath.Join(pics, id1+".png")) {
		t.Errorf("removed %v, want only the picture no note shows", got)
	}
	if _, err := os.Stat(filepath.Join(pics, id2+".png")); err != nil {
		t.Error("a picture another note shows was removed")
	}
	if readString(t, filepath.Join(pics, id3+".png")) != "changed by the user" || readString(t, filepath.Join(pics, "mine.png")) != "the user's own picture" {
		t.Error("a file the hub did not write, or that changed, was removed")
	}

	// A new run reads the list back and still knows the hub's files.
	b.Elements = nil
	export(t, ex, b)
	ex2, _ := newExporter(dir, true, files)
	ex2.Reserve([]*note.Note{a, b})
	clean(t, ex2)
	if _, err := os.Stat(filepath.Join(pics, id2+".png")); !os.IsNotExist(err) {
		t.Error("after a restart a picture no note shows is still there")
	}
}

// exists reports whether path exists, not following a link.
func exists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

// snapshot returns every file under dir with its bytes and time.
func snapshot(t *testing.T, dir string) string {
	t.Helper()
	var out []string
	filepath.WalkDir(dir, func(p string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		info, _ := d.Info()
		b, _ := os.ReadFile(p)
		out = append(out, fmt.Sprintf("%s %d %q", p, info.ModTime().UnixNano(), b))
		return nil
	})
	return strings.Join(out, "\n")
}

// startObsidian runs what an Obsidian hub runs at start on dir: the
// note's files that changed are read, then the plain files replaced.
func startObsidian(t *testing.T, dir string, files *fileStore, notes []*note.Note) *exporter {
	t.Helper()
	ex, _ := newExporter(dir, true, files)
	ex.dailyLink = false
	ex.Reserve(notes)
	for _, c := range ex.changed(true) {
		for _, n := range notes {
			if n.ID() == c.id {
				readFile(t, ex, n, c.path)
			}
		}
	}
	ex.ReplacePlainFiles(notes, take(t, ex, notes...))
	clean(t, ex)
	return ex
}

func TestObsidianStartReplacesPlainFiles(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	png := testImage(t, "png", 1, 1)
	pic := fileIDOf(png)
	if _, _, err := files.put("p4", pic, "", png); err != nil {
		t.Fatal(err)
	}
	// twin has the name of board, so its file is "Board (e6).excalidraw".
	board, kept, gone, both, pics, twin := note.New("a1", "Board", 1), note.New("b2", "Kept", 2), note.New("c3", "Gone", 3),
		note.New("d5", "Both", 4), pictureNote("p4", 5, pic), note.New("e6", "Board", 6)
	notes := []*note.Note{board, kept, gone, both, pics, twin}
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

	startObsidian(t, dir, files, notes)
	for _, name := range []string{"Board.excalidraw", "Both.excalidraw", "Pictures p4.excalidraw", "Board (e6).excalidraw"} {
		if exists(filepath.Join(dir, name)) {
			t.Errorf("%s was not removed", name)
		}
	}
	for name, id := range map[string]string{"Board.excalidraw.md": "a1", "Both.excalidraw.md": "d5", "Pictures p4.excalidraw.md": "p4", "Board (e6).excalidraw.md": "e6"} {
		if !strings.Contains(readString(t, filepath.Join(dir, name)), "kobodraw-id: "+id+"\n") {
			t.Errorf("%s is not the Obsidian file of %s", name, id)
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

	// The file written at start is what a normal export writes.
	ref, _ := newExporter(t.TempDir(), true, files)
	ref.dailyLink = false
	if readString(t, export(t, ref, pics)) != readString(t, filepath.Join(dir, "Pictures p4.excalidraw.md")) {
		t.Error("the file written at start differs from a normal export")
	}

	// The next start writes and removes nothing.
	before := snapshot(t, dir)
	time.Sleep(20 * time.Millisecond)
	startObsidian(t, dir, files, notes)
	if after := snapshot(t, dir); after != before {
		t.Errorf("the second start changed the folder:\n%s\n%s", before, after)
	}
}

func TestObsidianStartLeavesOddPlainFiles(t *testing.T) {
	dir := t.TempDir()
	linked, locked := note.New("a1", "Linked", 1), note.New("b2", "Locked", 2)
	notes := []*note.Note{linked, locked}
	plain, _ := newExporter(dir, false, nil)
	for _, n := range notes {
		export(t, plain, n)
	}
	// Linked.excalidraw is a link to a file of the note elsewhere, and
	// Locked.excalidraw cannot be read.
	elsewhere := filepath.Join(t.TempDir(), "Linked.excalidraw")
	os.Rename(filepath.Join(dir, "Linked.excalidraw"), elsewhere)
	os.Symlink(elsewhere, filepath.Join(dir, "Linked.excalidraw"))
	lockedPath := filepath.Join(dir, "Locked.excalidraw")
	os.Chmod(lockedPath, 0)
	t.Cleanup(func() { os.Chmod(lockedPath, 0o644) })
	if _, err := os.ReadFile(lockedPath); err == nil {
		t.Skip("running with rights that read any file")
	}
	startObsidian(t, dir, nil, notes)
	if !exists(filepath.Join(dir, "Linked.excalidraw")) || !exists(elsewhere) || !exists(lockedPath) {
		t.Error("a link or an unreadable file was removed")
	}
	if exists(filepath.Join(dir, "Linked.excalidraw.md")) || exists(filepath.Join(dir, "Locked.excalidraw.md")) {
		t.Error("a note was exported though its plain file is not known to be its own")
	}
}

func TestObsidianStartKeepsPlainFileWithoutPictures(t *testing.T) {
	dir := t.TempDir()
	files, _ := openFiles(t.TempDir())
	png := testImage(t, "png", 1, 1)
	pic := fileIDOf(png)
	if _, _, err := files.put("p4", pic, "", png); err != nil {
		t.Fatal(err)
	}
	n := pictureNote("p4", 5, pic)
	state := t.TempDir()
	plain, _ := newExporter(dir, false, files)
	plain.loadState(state)
	p := export(t, plain, n)
	// A file holds the name of the pictures folder.
	writeString(t, filepath.Join(dir, picturesDir), "not a folder")
	// The second start finds the Obsidian file of the first up to date,
	// and it still lacks the picture.
	for start := 1; start <= 2; start++ {
		ex, _ := newExporter(dir, true, files)
		ex.loadState(state)
		ex.Reserve([]*note.Note{n})
		ex.ReplacePlainFiles([]*note.Note{n}, take(t, ex, n))
		if !exists(p) || !strings.Contains(readString(t, p), "data:image/png;base64,") {
			t.Fatalf("start %d removed the plain file holding the picture, though the picture file was not written", start)
		}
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
	ob.ReplacePlainFiles([]*note.Note{n}, take(t, ob, n))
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
	plain.ReplacePlainFiles([]*note.Note{n}, take(t, plain, n))
	export(t, plain, n)
	if readString(t, md) != before {
		t.Error("the plain mode changed or removed the Obsidian file")
	}
}

// TestObsidianHubReplacesPlainFilesWhenItStarts goes through the hub: New
// leaves the folder alone, Start replaces the note's plain file.
func TestObsidianHubReplacesPlainFilesWhenItStarts(t *testing.T) {
	data, exportDir := t.TempDir(), t.TempDir()
	h := startHubWith(t, Config{DataDir: data, ExportDir: exportDir})
	d := dialDevice(t, h)
	d.sendNote(clipNote(t, "Plan"))
	plainPath := filepath.Join(exportDir, "Plan.excalidraw")
	waitFile(t, plainPath)
	h.Close()

	cfg := Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: data, ExportDir: exportDir, Obsidian: true}
	h2, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if !exists(plainPath) || exists(filepath.Join(exportDir, "Plan.excalidraw.md")) {
		t.Fatal("New changed the export folder before the hub started")
	}
	if err := h2.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h2.Close() })
	if exists(plainPath) || !strings.Contains(readString(t, filepath.Join(exportDir, "Plan.excalidraw.md")), "kobodraw-id: "+testNote+"\n") {
		t.Errorf("after Start: %v", listDir(t, exportDir))
	}
}

// TestObsidianHubThatCannotStartLeavesTheFolder starts a second hub on
// the data folder and a port of a running one: it must not replace the
// running hub's files.
func TestObsidianHubThatCannotStartLeavesTheFolder(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.sendNote(clipNote(t, "Plan"))
	plainPath := filepath.Join(h.exportDir, "Plan.excalidraw")
	waitFile(t, plainPath)
	if h2, err := New(Config{HTTPAddr: h.HTTPAddr().String(), TCPAddr: "127.0.0.1:0", DataDir: h.cfg.DataDir, ExportDir: h.exportDir, Obsidian: true}); err == nil {
		if err := h2.Start(); err == nil {
			h2.Close()
		}
		t.Fatal("a second hub opened the data folder of a running one")
	}
	if !exists(plainPath) || exists(filepath.Join(h.exportDir, "Plan.excalidraw.md")) {
		t.Error("a hub that could not start replaced the plain file")
	}
}

// TestObsidianHubThatCannotStartKeepsPictures: a hub that cannot start
// deletes none of the hub's picture files, also one that no note of its
// own data folder shows. A hub that starts deletes it.
func TestObsidianHubThatCannotStartKeepsPictures(t *testing.T) {
	h := startHub(t)
	exportDir, data := t.TempDir(), t.TempDir()
	pics := filepath.Join(exportDir, picturesDir)
	os.MkdirAll(pics, 0o755)
	png := testImage(t, "png", 1, 1)
	pic := filepath.Join(pics, fileIDOf(png)+".png")
	if err := os.WriteFile(pic, png, 0o644); err != nil {
		t.Fatal(err)
	}
	m := loadManifest(pics)
	m.add(filepath.Base(pic), png)
	m.save()

	h2, err := New(Config{HTTPAddr: h.HTTPAddr().String(), TCPAddr: "127.0.0.1:0", DataDir: data, ExportDir: exportDir, Obsidian: true})
	if err != nil {
		t.Fatal(err)
	}
	if err := h2.Start(); err == nil {
		h2.Close()
		t.Fatal("a second hub started on a taken port")
	}
	if !exists(pic) {
		t.Fatal("a hub that could not start deleted a picture file")
	}

	h3, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: data, ExportDir: exportDir, Obsidian: true})
	if err != nil {
		t.Fatal(err)
	}
	if err := h3.Start(); err != nil {
		t.Fatal(err)
	}
	defer h3.Close()
	waitFor(t, func() bool { return !exists(pic) })
}

// hasElement reports whether the hub's copy of the test note holds the
// element id.
func hasElement(h *testHub, id string) bool {
	n, ok := h.store.Get(testNote)
	if !ok {
		return false
	}
	_, ok = n.Element(id)
	return ok
}

// TestObsidianStartReadsPlainFilesUnderOtherNames: a plain file of the
// note under another of its names, which the hub never wrote or read,
// holds an edit. The start with -obsidian replaces the plain files: it
// must take the edit before it removes that file.
func TestObsidianStartReadsPlainFilesUnderOtherNames(t *testing.T) {
	data, exportDir := t.TempDir(), t.TempDir()
	h := startHubWith(t, Config{DataDir: data, ExportDir: exportDir})
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, dialDevice(t, h), n)
	waitRecord(t, h, filepath.Join(exportDir, "Board.excalidraw"))
	h.Close()

	edited := n.Clone()
	putAll(t, edited, rectJSON("u1", 7, time.Now().UnixMilli()))
	b, err := edited.Encode()
	if err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(exportDir, "Board ("+testNote+").excalidraw")
	writeString(t, other, string(b))

	h = startHubWith(t, Config{DataDir: data, ExportDir: exportDir, Obsidian: true})
	if !hasElement(h, "u1") {
		t.Fatal("the edit in the plain file under the note's other name was lost")
	}
	if !strings.Contains(readString(t, filepath.Join(exportDir, "Board.excalidraw.md")), `"u1"`) {
		t.Error("the Obsidian file lacks the edit")
	}
	if exists(other) || exists(filepath.Join(exportDir, "Board.excalidraw")) {
		t.Errorf("plain files were kept: %v", listDir(t, exportDir))
	}
}

// TestObsidianStartReadsAnObsidianFileItNeverRead: the folder was on
// -obsidian, then plain for a while, so the hub wrote and watched the
// note's .excalidraw file, and meanwhile the .excalidraw.md file was
// edited in Obsidian. Back on -obsidian the hub must take that edit
// instead of writing the note over the drawing.
func TestObsidianStartReadsAnObsidianFileItNeverRead(t *testing.T) {
	data, exportDir := t.TempDir(), t.TempDir()
	h := startHubWith(t, Config{DataDir: data, ExportDir: exportDir, Obsidian: true})
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, dialDevice(t, h), n)
	mdPath := filepath.Join(exportDir, "Board.excalidraw.md")
	waitRecord(t, h, mdPath)
	h.Close()

	h = startHubWith(t, Config{DataDir: data, ExportDir: exportDir})
	d := dialDevice(t, h)
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t5", 5, time.Now().UnixMilli()) + `}`)
	plainPath := filepath.Join(exportDir, "Board.excalidraw")
	waitRecord(t, h, plainPath)
	h.Close()

	prev, err := excalidraw.ParseObsidian([]byte(readString(t, mdPath)))
	if err != nil {
		t.Fatal(err)
	}
	inObsidian := n.Clone()
	putAll(t, inObsidian, rectJSON("u1", 7, time.Now().UnixMilli()))
	b, err := inObsidian.Obsidian(prev, note.ObsidianOptions{})
	if err != nil {
		t.Fatal(err)
	}
	writeString(t, mdPath, strings.Replace(string(b), "⚠==\n", "⚠==\nmy text\n", 1))

	h = startHubWith(t, Config{DataDir: data, ExportDir: exportDir, Obsidian: true})
	if !hasElement(h, "u1") || !hasElement(h, "t5") {
		got, _ := h.store.Get(testNote)
		t.Fatalf("note after the start: %v", elementIDs(got.Elements))
	}
	md := readString(t, mdPath)
	for _, want := range []string{`"u1"`, `"t5"`, "⚠==\nmy text\n"} {
		if !strings.Contains(md, want) {
			t.Errorf("the Obsidian file lacks %s:\n%s", want, md)
		}
	}
	if exists(plainPath) {
		t.Error("the plain file was kept")
	}
}

// TestExportReadsAnOwnFileItNeverRead: the note's file under its first
// name holds the note's id but is not what the hub wrote or read there
// (here a copy put back from a backup, while the hub wrote the note under
// its second name). Export must leave the file to be read, and the hub
// must then watch it.
func TestExportReadsAnOwnFileItNeverRead(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		dir, state := t.TempDir(), t.TempDir()
		n := note.New(testNote, "Board", 1)
		putAll(t, n, rectJSON("r1", 0, 100))
		first, _ := newExporter(dir, obsidian, nil)
		first.loadState(state)
		first.Reserve([]*note.Note{n})
		mine := export(t, first, n)
		backup := readString(t, mine)
		ext := filepath.Base(mine)[len("Board"):]
		second := filepath.Join(dir, "Board ("+testNote+")"+ext)
		os.Rename(mine, second)
		readFile(t, first, n, second)
		writeString(t, mine, backup+"\n")

		ex, _ := newExporter(dir, obsidian, nil)
		ex.loadState(state)
		ex.Reserve([]*note.Note{n})
		putAll(t, n, rectJSON("t2", 5, 200))
		if _, err := ex.Export(n); !errors.Is(err, errUnread) {
			t.Errorf("obsidian=%v: Export returned %v, want errUnread", obsidian, err)
		}
		if readString(t, mine) != backup+"\n" {
			t.Errorf("obsidian=%v: the hub wrote over a file of the note it never read", obsidian)
		}
		if c := ex.changed(true); len(c) != 1 || c[0].path != mine {
			t.Errorf("obsidian=%v: the hub looks at %v, want %s", obsidian, c, mine)
		}
	}
}

// TestRenameKeepsAnOldFileItNeverRead: the note's file under its old name
// is not what the hub wrote or read there. A rename on the tablet must
// neither take it over nor remove it.
func TestRenameKeepsAnOldFileItNeverRead(t *testing.T) {
	for _, obsidian := range []bool{true, false} {
		dir := t.TempDir()
		ex, _ := newExporter(dir, obsidian, nil)
		n := note.New(testNote, "Board", 1)
		old := export(t, ex, n)
		edited := readString(t, old) + "\n"
		writeString(t, old, edited)
		// The hub's record moves elsewhere, as when the note's file
		// was another for a while.
		ex.keep(testNote, &written{Path: filepath.Join(dir, "elsewhere")})
		n.Rename("Plan")
		export(t, ex, n)
		if !exists(old) || readString(t, old) != edited {
			t.Errorf("obsidian=%v: the file of the old name was removed or changed", obsidian)
		}
	}
}

// TestPanWritesNoFile: moving the view on the tablet (one view line at the
// end of each pan or zoom) draws nothing, so it should not make the hub
// write the note's whole file in the data folder and its whole export file
// again, some megabytes each.
func TestPanWritesNoFile(t *testing.T) {
	s := startDeletions(t)
	s.draw("a1", "Plan", "r1")
	time.Sleep(3 * s.Hub.cfg.Quiet)
	stored := s.cfg.DataDir + "/notes/a1.excalidraw"
	exportBefore, _ := os.Stat(s.file("Plan"))
	storeBefore, _ := os.Stat(stored)
	gen := s.exporter.known("a1", s.file("Plan")).Gen
	s.d.send(`{"t":"view","note":"a1","scrollX":120,"scrollY":-340,"zoom":1.5}`)
	time.Sleep(5 * s.Hub.cfg.Quiet)
	exportAfter, _ := os.Stat(s.file("Plan"))
	storeAfter, _ := os.Stat(stored)
	if now := s.exporter.known("a1", s.file("Plan")).Gen; now != gen || !exportAfter.ModTime().Equal(exportBefore.ModTime()) {
		t.Errorf("one pan made the hub write the whole export file again (write %d, was %d)", now, gen)
	}
	if !storeAfter.ModTime().Equal(storeBefore.ModTime()) {
		t.Errorf("one pan made the hub write the whole note in the data folder again")
	}
}
