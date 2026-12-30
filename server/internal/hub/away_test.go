package hub

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// TestMacEditsReachATabletThatWasAway edits a note on the live page and
// in its export file while the tablet is away. The tablet drops the lines
// it held back when its connection drops (sync.lua _drop), and its copy
// of the note never had the edits. Once it is back and sends the note it
// has open, as old as it is and with a stroke drawn while away, it gets
// every edit back, and the note and the file hold both sides.
func TestMacEditsReachATabletThatWasAway(t *testing.T) {
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	n.Kobodraw.Updated = 100
	putAll(t, n, rectJSON("r1", 0, 100), rectJSON("r2", 20, 100), rectJSON("r3", 40, 100))
	sendNote(t, d, n)
	d.send(`{"t":"active","note":"` + testNote + `"}`)
	d.sync()
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)
	v := dialViewer(t, h)
	shown := v.expect("note").(protocol.Snapshot).Note
	d.conn.Close()

	// On the live page: r1 moved, m1 drawn, r3 erased.
	r1, _ := shown.Element("r1")
	r3, _ := shown.Element("r3")
	v.send(fmt.Sprintf(`{"t":"update","note":%q,"el":%s,"base":%d}`, testNote, rectJSON("r1", 9, 100), r1.Version))
	v.send(fmt.Sprintf(`{"t":"update","note":%q,"el":%s}`, testNote, rectJSON("m1", 60, 100)))
	v.send(fmt.Sprintf(`{"t":"delete","note":%q,"ids":["r3"],"base":{"r3":%d}}`, testNote, r3.Version))
	waitExported(t, h, path, "m1")

	// In the file: r2 moved and u1 drawn.
	var doc map[string]any
	if err := json.Unmarshal([]byte(readString(t, path)), &doc); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UnixMilli()
	els := []any{}
	for _, e := range doc["elements"].([]any) {
		if el := e.(map[string]any); el["id"] == "r2" {
			el["x"], el["updated"] = 77, now
		}
		els = append(els, e)
	}
	var u1 any
	json.Unmarshal([]byte(rectJSON("u1", 80, now)), &u1)
	doc["elements"] = append(els, u1)
	edited, _ := json.Marshal(doc)
	writeString(t, path, string(edited))
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		got, _ := h.store.Get(testNote)
		if _, ok := got.Element("u1"); ok {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the hub did not take the file's edits")
		}
	}

	// Back: the tablet sends its open note, without any of it.
	putAll(t, n, rectJSON("t9", 3, time.Now().UnixMilli()))
	n.Kobodraw.Updated = time.Now().UnixMilli()
	back := dialTLS(t, h)
	back.token = d.token
	back.send(`{"t":"hello","proto":3,"device":"test","app":"test","token":"` + d.token + `"}`)
	back.read()
	b, _ := protocol.Encode(protocol.Snapshot{Note: n})
	back.send(string(b))
	reply, ok := back.read().(protocol.Snapshot)
	if !ok {
		t.Fatal("the old note was not answered with the merged note")
	}
	check := func(what string, got *note.Note) {
		t.Helper()
		ids := elementIDs(got.Elements)
		slices.Sort(ids)
		r1, _ := got.Element("r1")
		r2, _ := got.Element("r2")
		if !slices.Equal(ids, []string{"m1", "r1", "r2", "t9", "u1"}) || r1.X != 9 || r2.X != 77 {
			t.Fatalf("%s: %v, r1 x %g, r2 x %g", what, ids, r1.X, r2.X)
		}
	}
	check("merged note", reply.Note)
	if reply.Note.Kobodraw.Deleted["r3"] == 0 {
		t.Error("the merged note does not list the erased r3")
	}
	got, _ := h.store.Get(testNote)
	check("the hub's note", got)
	waitExported(t, h, path, "t9")
	if s := readString(t, path); strings.Contains(s, `"id":"r3"`) || !strings.Contains(s, `"id":"u1"`) {
		t.Fatalf("file:\n%s", s)
	}
}

// TestFailedExportIsTriedAgain makes the export folder unwritable, so the
// export of a tablet change fails, and edits the file meanwhile. Once the
// folder is writable again the hub writes the file by itself, with the
// tablet's change and the edit, after trying a few times, not without
// pause.
func TestFailedExportIsTriedAgain(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root writes into any folder")
	}
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)

	os.Chmod(h.exportDir, 0o555)
	t.Cleanup(func() { os.Chmod(h.exportDir, 0o755) })
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t2", 5, time.Now().UnixMilli()) + `}`)
	d.sync()
	writeString(t, path, `{"type":"excalidraw","elements":[`+rectJSON("r1", 0, 100)+`,`+rectJSON("u1", 7, time.Now().UnixMilli())+`]}`)
	time.Sleep(10 * h.cfg.Quiet)
	h.exports.mu.Lock()
	r := h.exports.retries[testNote]
	tries := 0
	if r != nil {
		tries = r.tries
	}
	h.exports.mu.Unlock()
	if tries == 0 || tries > 6 {
		t.Fatalf("%d failed exports in %v", tries, 10*h.cfg.Quiet)
	}
	if got, _ := h.store.Get(testNote); len(got.Elements) != 3 {
		t.Fatalf("note while the folder is unwritable: %v", elementIDs(got.Elements))
	}

	os.Chmod(h.exportDir, 0o755)
	for deadline := time.Now().Add(15 * time.Second); ; time.Sleep(50 * time.Millisecond) {
		if s := readString(t, path); strings.Contains(s, `"id":"t2"`) && strings.Contains(s, `"id":"u1"`) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("the failed export was not tried again:\n%s", readString(t, path))
		}
	}
	for deadline := time.Now().Add(3 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		h.exports.mu.Lock()
		left := len(h.exports.retries)
		h.exports.mu.Unlock()
		if left == 0 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the hub still tries after the export worked")
		}
	}
}

// logLines holds what the log package writes while a test runs.
type logLines struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *logLines) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

// count is how many lines hold text.
func (l *logLines) count(text string) int {
	l.mu.Lock()
	defer l.mu.Unlock()
	n := 0
	for _, line := range strings.Split(l.buf.String(), "\n") {
		if strings.Contains(line, text) {
			n++
		}
	}
	return n
}

// captureLog sends the log to the lines it returns until the test ends.
func captureLog(t *testing.T) *logLines {
	l := &logLines{}
	log.SetOutput(l)
	t.Cleanup(func() { log.SetOutput(os.Stderr) })
	return l
}

// TestLastingExportFailureIsLoggedOnce leaves the export folder
// unwritable while the hub tries the export again and again: the failure
// is logged once, not on every try, and the log says when it works again.
func TestLastingExportFailureIsLoggedOnce(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root writes into any folder")
	}
	logged := captureLog(t)
	h := startHubWith(t, Config{DataDir: t.TempDir(), ExportDir: t.TempDir()})
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	waitRecord(t, h, filepath.Join(h.exportDir, "Board.excalidraw"))

	os.Chmod(h.exportDir, 0o555)
	t.Cleanup(func() { os.Chmod(h.exportDir, 0o755) })
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t2", 5, time.Now().UnixMilli()) + `}`)
	tries := func() int {
		h.exports.mu.Lock()
		defer h.exports.mu.Unlock()
		if r := h.exports.retries[testNote]; r != nil {
			return r.tries
		}
		return 0
	}
	for deadline := time.Now().Add(20 * time.Second); tries() < 5; time.Sleep(20 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("%d tries", tries())
		}
	}
	if got := logged.count("export " + testNote + ":"); got != 1 {
		t.Fatalf("the failure was logged %d times in %d tries:\n%s", got, tries(), logged.buf.String())
	}

	os.Chmod(h.exportDir, 0o755)
	for deadline := time.Now().Add(15 * time.Second); logged.count("works again") == 0; time.Sleep(50 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the log does not say that the export works again")
		}
	}
}

// TestFailureLogSaysTheSameOnceAnHour is the rule of which failures a
// debouncer logs while it keeps trying: the first one, another cause, and the same cause again an hour after it was logged. The temporary
// file in an error differs on every try, so the cause leaves it out.
func TestFailureLogSaysTheSameOnceAnHour(t *testing.T) {
	denied := func(tmp string) error {
		return fmt.Errorf("export n1: create temp file: %w", &os.PathError{Op: "open", Path: tmp, Err: os.ErrPermission})
	}
	start := time.Now()
	r := &retry{}
	for _, c := range []struct {
		err   error
		after time.Duration
		want  bool
	}{
		{denied("/n/.a.tmp-1"), 0, true},
		{denied("/n/.a.tmp-2"), time.Minute, false},
		{denied("/n/.a.tmp-3"), 59 * time.Minute, false},
		{errors.New("export n1: disk full"), 59 * time.Minute, true},
		{denied("/n/.a.tmp-4"), 60 * time.Minute, true},
		{denied("/n/.a.tmp-5"), 61 * time.Minute, false},
		{denied("/n/.a.tmp-6"), 121 * time.Minute, true},
		{fmt.Errorf("save n1: %w", os.ErrPermission), 122 * time.Minute, true},
	} {
		if got := r.report(c.err, start.Add(c.after)); got != c.want {
			t.Errorf("%v after %v: logged %v, want %v", c.err, c.after, got, c.want)
		}
	}
}

// TestFailedExportIsWrittenAfterARestart stops the hub while the export
// of a tablet change fails: the next start writes the file.
func TestFailedExportIsWrittenAfterARestart(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root writes into any folder")
	}
	cfg := Config{DataDir: t.TempDir(), ExportDir: t.TempDir()}
	h := startHubWith(t, cfg)
	d := dialDevice(t, h)
	n := note.New(testNote, "Board", 1)
	putAll(t, n, rectJSON("r1", 0, 100))
	sendNote(t, d, n)
	path := filepath.Join(h.exportDir, "Board.excalidraw")
	waitRecord(t, h, path)

	os.Chmod(h.exportDir, 0o555)
	t.Cleanup(func() { os.Chmod(h.exportDir, 0o755) })
	d.send(`{"t":"add","note":"` + testNote + `","el":` + rectJSON("t2", 5, time.Now().UnixMilli()) + `}`)
	d.sync()
	h.Close()
	if strings.Contains(readString(t, path), `"id":"t2"`) {
		t.Fatal("the export did not fail")
	}

	os.Chmod(h.exportDir, 0o755)
	startHubWith(t, cfg)
	for deadline := time.Now().Add(5 * time.Second); !strings.Contains(readString(t, path), `"id":"t2"`); time.Sleep(50 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the start did not write the file the run before could not")
		}
	}
}
