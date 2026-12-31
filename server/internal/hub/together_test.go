package hub

import (
	"bufio"
	"bytes"
	"cmp"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"math/rand/v2"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// together is one tablet (the real plugin, testdata/together.lua) and one hub
// with a network between them that can go away at any byte. The tablet's time
// runs 25 times as fast, and so do the hub's quiet times.
type together struct {
	t     *testing.T
	r     *rand.Rand
	cfg   Config
	h     *testHub
	in    io.Writer
	out   *bufio.Reader
	err   *bytes.Buffer
	trace []string

	// ln is where the tablet finds the hub; mu guards what follows it.
	ln    net.Listener
	mu    sync.Mutex
	off   bool
	conns map[net.Conn]bool

	// made holds every element anyone drew, as "note/id" ("/id" for one drawn
	// in a file); gone the ones someone then took away; moved the ones changed
	// after they were made, which may come back when they were taken away
	// elsewhere.
	made, gone, moved map[string]bool
}

// done is what the tablet says after a command.
type done struct {
	Made, Gone, Moved []string
	Told              json.RawMessage
	Status, Open      string
	Errors            string
}

// tabletNote is a note as the tablet holds it, its elements as "id:updated".
type tabletNote struct {
	ID, Sum, Name string
	Updated       int64
	Els           []string
}

func newTogether(t *testing.T, seed uint64) *together {
	t.Helper()
	plugin, _ := filepath.Abs(cmp.Or(os.Getenv("KOBODRAW_PLUGIN_DIR"), "../../../app/kobodraw.koplugin"))
	_, missing := os.Stat(filepath.Join(plugin, "../../vendor/koreader/base/ffi/blitbuffer.lua"))
	luajit, err := exec.LookPath("luajit")
	if err != nil || missing != nil || runtime.GOOS != "linux" {
		t.Skip("this test needs luajit, KOReader in vendor/ and Linux's socket calls")
	}
	s := &together{t: t, r: rand.New(rand.NewPCG(seed, 1)), err: &bytes.Buffer{}, conns: map[net.Conn]bool{},
		made: map[string]bool{}, gone: map[string]bool{}, moved: map[string]bool{}}
	s.cfg = Config{DataDir: t.TempDir(), ExportDir: t.TempDir(), Quiet: 40 * time.Millisecond, MaxWait: 400 * time.Millisecond,
		FileQuiet: 200 * time.Millisecond, FileMaxWait: 1200 * time.Millisecond, NoDiscovery: true, NoHandwriting: true}
	s.h = startHubWith(t, s.cfg)
	token := pairTablet(t, s.h)

	if s.ln, err = net.Listen("tcp", "127.0.0.1:0"); err != nil {
		t.Fatal(err)
	}
	go s.listen()
	// The two clocks never agree quite, and once in a while not at all.
	skew := time.Duration(s.r.IntN(60)-30) * time.Second
	if s.r.IntN(4) == 0 {
		skew += time.Duration(s.r.IntN(3)-1) * time.Hour
	}
	cmd := exec.Command(luajit, "testdata/together.lua", plugin, strconv.Itoa(s.ln.Addr().(*net.TCPAddr).Port), token,
		s.h.Fingerprint(), strconv.FormatInt(time.Now().Add(skew).Unix(), 10), strconv.FormatUint(seed, 10))
	cmd.Stderr = s.err
	s.in, _ = cmd.StdinPipe()
	out, _ := cmd.StdoutPipe()
	s.out = bufio.NewReader(out)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		s.ln.Close()
		s.in.(io.Closer).Close()
		cmd.Wait()
	})
	return s
}

// listen passes the tablet's bytes to the hub and back.
func (s *together) listen() {
	for {
		c, err := s.ln.Accept()
		if err != nil {
			return
		}
		s.mu.Lock()
		var up net.Conn
		if !s.off {
			up, err = tls.Dial("tcp", s.h.TCPAddr().String(), &tls.Config{InsecureSkipVerify: true})
		}
		if up == nil || err != nil {
			c.Close()
			s.mu.Unlock()
			continue
		}
		s.conns[c], s.conns[up] = true, true
		s.mu.Unlock()
		pass := func(to, from net.Conn) {
			io.Copy(to, from)
			to.Close()
			from.Close()
		}
		go pass(up, c)
		go pass(c, up)
	}
}

// network brings the hub in reach or cuts every connection to it.
func (s *together) network(on bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.off = !on
	if !on {
		for c := range s.conns {
			c.Close()
		}
		clear(s.conns)
	}
}

// tell has the tablet do one thing and keeps what it made and took away.
func (s *together) tell(do string, args ...any) done {
	s.t.Helper()
	m := map[string]any{"do": do}
	for i := 0; i < len(args); i += 2 {
		m[args[i].(string)] = args[i+1]
	}
	line, _ := json.Marshal(m)
	s.trace = append(s.trace, "tablet "+string(line))
	if _, err := s.in.Write(append(line, '\n')); err != nil {
		s.fail("the tablet is gone: %v\n%s", err, s.err)
	}
	var d done
	reply, err := s.out.ReadBytes('\n')
	if err == nil {
		err = json.Unmarshal(reply, &d)
	}
	if err != nil {
		s.fail("%s: %v %s\n%s", do, err, reply, s.err)
	}
	if d.Errors != "" {
		s.fail("%s: %s", do, d.Errors)
	}
	s.trace[len(s.trace)-1] += fmt.Sprintf(" -> made %v gone %v moved %v, open %q, %s", d.Made, d.Gone, d.Moved, d.Open, d.Status)
	for _, el := range d.Made {
		s.made[elementKey(el)] = true
		// Not when it only came from the hub just now.
		if do == "undo" || do == "redo" {
			delete(s.gone, elementKey(el))
		}
	}
	for _, el := range d.Gone {
		s.gone[elementKey(el)] = true
	}
	for _, el := range d.Moved {
		s.moved[elementKey(el)] = true
	}
	return d
}

func (s *together) fail(format string, args ...any) {
	s.t.Helper()
	s.t.Fatalf("%s\nwhat was done:\n%s", fmt.Sprintf(format, args...), strings.Join(s.trace, "\n"))
}

// mac changes a note of the hub's as the live page does (applyMacEdit), or an
// element of an export file as an app on the Mac does.
func (s *together) mac(what string) {
	s.t.Helper()
	// Nobody changes a stroke that is still on its way.
	s.tell("wait", "sec", 2)
	now := time.Now().UnixMilli()
	switch what {
	case "add", "move", "delete":
		notes := s.h.store.Heads()
		if len(notes) == 0 {
			return
		}
		slices.SortFunc(notes, func(a, b *note.Note) int { return cmp.Compare(a.ID(), b.ID()) })
		n, _ := s.h.store.Get(notes[s.r.IntN(len(notes))].ID())
		var ev protocol.NoteEvent
		switch {
		case what == "add":
			id := fmt.Sprintf("mac%d", len(s.made))
			ev = protocol.Update{Note: n.ID(), El: elementOf(s.t, rectJSON(id, float64(s.r.IntN(300)), now))}
			s.made[n.ID()+"/"+id] = true
		case len(n.Elements) == 0:
			return
		case what == "move":
			el := n.Elements[s.r.IntN(len(n.Elements))].Clone()
			el.X += 5
			el.Updated = now
			s.moved[elementKey(n.ID()+"/"+el.ID)] = true
			ev = protocol.Update{Note: n.ID(), El: el}
		default:
			el := n.Elements[s.r.IntN(len(n.Elements))]
			id := el.ID
			s.gone[elementKey(n.ID()+"/"+id)] = true
			// The Mac holds half of a stroke the network was cut in: the whole
			// one comes back, since nobody saw it there.
			held := s.tablet()[n.ID()].Els
			if i := slices.IndexFunc(held, func(e string) bool { return strings.HasPrefix(e, id+":") }); i >= 0 &&
				held[i] != fmt.Sprintf("%s:%d", id, el.Updated) {
				s.moved[elementKey(n.ID()+"/"+id)] = true
			}
			ev = protocol.Delete{Note: n.ID(), IDs: []string{id}, At: note.Time(now)}
		}
		s.trace = append(s.trace, fmt.Sprintf("mac %s %s", what, mustEncode(ev)))
		s.h.mu.Lock()
		err := s.h.applyMacEdit(nil, ev)
		s.h.mu.Unlock()
		if err != nil {
			s.fail("mac %s: %v", what, err)
		}
	case "file":
		s.editFile(now)
	case "restart":
		s.trace = append(s.trace, "the hub restarts")
		s.network(false)
		s.h.Close()
		s.mu.Lock()
		s.h = startHubWith(s.t, s.cfg)
		s.mu.Unlock()
		s.network(true)
	}
}

// editFile adds, moves or deletes an element in an export file.
func (s *together) editFile(now int64) {
	files, _ := filepath.Glob(filepath.Join(s.h.exportDir, "*.excalidraw"))
	if len(files) == 0 {
		return
	}
	path := files[s.r.IntN(len(files))]
	b, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var doc map[string]json.RawMessage
	var els []map[string]any
	if json.Unmarshal(b, &doc) != nil || json.Unmarshal(doc["elements"], &els) != nil {
		s.fail("cannot read %s", path)
	}
	var strokes []int
	for i, el := range els {
		if el["type"] == "freedraw" || el["type"] == "rectangle" {
			strokes = append(strokes, i)
		}
	}
	what, id := s.r.IntN(3), ""
	if len(strokes) == 0 {
		what = 0
	}
	switch what {
	case 0:
		var el map[string]any
		id = fmt.Sprintf("file%d", len(s.made))
		json.Unmarshal([]byte(rectJSON(id, float64(s.r.IntN(300)), now)), &el)
		els = append(els, el)
		s.made["/"+id] = true
	case 1:
		el := els[strokes[s.r.IntN(len(strokes))]]
		el["x"], el["updated"] = el["x"].(float64)+5, now
		if v, ok := el["version"].(float64); ok {
			el["version"] = v + 1
		}
		id = s.inFile(el["id"].(string), path)
		s.moved[id] = true
	case 2:
		i := strokes[s.r.IntN(len(strokes))]
		// The Obsidian plugin keeps an element deleted in the drawing in the
		// file, marked deleted.
		id = s.inFile(els[i]["id"].(string), path)
		s.gone[id] = true
		els[i]["isDeleted"], els[i]["updated"] = true, now
	}
	s.trace = append(s.trace, fmt.Sprintf("mac file %s %s in %s", []string{"add", "move", "delete"}[what], id, filepath.Base(path)))
	doc["elements"], _ = json.Marshal(els)
	b, _ = json.Marshal(doc)
	if err := os.WriteFile(path, b, 0o644); err != nil {
		s.fail("%v", err)
	}
}

// inFile returns "note/id" of the element that has the given id in the file
// at path, the canvas of a book or the file of one note.
func (s *together) inFile(id, path string) string {
	for _, n := range s.h.store.Heads() {
		if own, ok := strings.CutPrefix(id, note.CanvasPrefix(n.ID())); ok {
			return elementKey(n.ID() + "/" + own)
		}
		if s.h.exporter.known(n.ID(), path) != nil {
			return elementKey(n.ID() + "/" + id)
		}
	}
	return "/" + id
}

// elementKey returns what an element "note/id" is known by here: one drawn in
// a file has only its id, since nobody knows its note before the hub read it.
func elementKey(el string) string {
	if i := strings.Index(el, "/file"); i >= 0 {
		return el[i:]
	}
	return el
}

// line is a pen stroke of a few points across the screen.
func (s *together) line() []int {
	x, y := 100+s.r.IntN(350), 150+s.r.IntN(500)
	points := []int{x, y}
	for range 2 + s.r.IntN(12) {
		x, y = x+s.r.IntN(30)-10, y+s.r.IntN(30)-10
		points = append(points, x, y)
	}
	return points
}

// step does one random thing on one of the two sides.
func (s *together) step() {
	switch k := s.r.IntN(1000); s.r.IntN(27) {
	case 0, 1, 2, 3, 4, 5:
		s.tell("stroke", "points", s.line())
	case 6:
		s.tell("erase", "points", s.line())
	case 7:
		s.tell("undo")
	case 8:
		s.tell("redo")
	case 9:
		s.tell("delete", "k", k, "n", 1+s.r.IntN(2))
	case 10:
		s.tell("move", "k", k, "n", 1+s.r.IntN(2), "dx", 3+s.r.IntN(9), "dy", 4)
	case 11, 12:
		s.tell("page", "n", 1+s.r.IntN(4))
		s.tell("open_page")
	case 13:
		s.tell("new_note")
	case 14:
		s.tell("open_note", "k", k)
	case 15, 16:
		s.tell("close")
	case 17:
		s.tell("page", "n", 1+s.r.IntN(4))
	case 18:
		on := s.r.IntN(2) == 0
		s.network(on)
		s.tell("wifi", "on", on)
	case 19:
		s.trace = append(s.trace, "the connection breaks")
		s.network(false)
		s.network(true)
	case 20, 21:
		s.mac("add")
	case 22:
		s.mac("move")
	case 23:
		s.mac("delete")
	case 24:
		s.mac("file")
	case 25:
		if s.r.IntN(3) == 0 {
			s.mac("restart")
		} else {
			s.tell("sleep")
		}
	case 26:
		s.tell("sync")
	}
	if s.r.IntN(3) == 0 {
		s.tell("wait", "sec", []float64{0.1, 1, 4, 12}[s.r.IntN(4)])
	}
}

// tablet returns the notes on the tablet, by id.
func (s *together) tablet() map[string]tabletNote {
	var list []tabletNote
	if err := json.Unmarshal(s.tell("state").Told, &list); err != nil {
		s.fail("%v", err)
	}
	notes := map[string]tabletNote{}
	for _, n := range list {
		notes[n.ID] = n
	}
	return notes
}

// notes returns the notes of both sides, by id.
func (s *together) notes() (tablet map[string]tabletNote, hub map[string]*note.Note) {
	tablet, hub = s.tablet(), map[string]*note.Note{}
	for _, n := range s.h.store.Heads() {
		hub[n.ID()], _ = s.h.store.Get(n.ID())
	}
	return tablet, hub
}

// different says how the two sides differ, "" when they hold the same.
func (s *together) different() string {
	tablet, hub := s.notes()
	var out []string
	for _, id := range slices.Sorted(maps.Keys(tablet)) {
		a := tablet[id]
		if b := hub[id]; b == nil {
			out = append(out, fmt.Sprintf("%s only on the tablet: %v", id, a.Els))
		} else if a.Sum != b.Sum() || a.Name != b.Name() {
			out = append(out, fmt.Sprintf("%s\n  tablet %q %v\n  hub    %q %s deleted %v", id, a.Name, a.Els, b.Name(), stamps(b),
				b.Kobodraw.Deleted))
		}
	}
	for _, id := range slices.Sorted(maps.Keys(hub)) {
		if _, ok := tablet[id]; !ok {
			out = append(out, fmt.Sprintf("%s only on the hub: %s", id, stamps(hub[id])))
		}
	}
	return strings.Join(out, "\n")
}

// TestTabletAndHubEndTheSame lets the owner do random things on the tablet and
// on the Mac, with a network that comes and goes. Whatever happened, a minute
// after the last of it both sides hold the same notes with nobody asking for a
// sync, no ink is gone that nobody took away, and none is back that was.
// TOGETHER=100,50 runs 50 others from the 100th.
func TestTabletAndHubEndTheSame(t *testing.T) {
	first, count := uint64(1), 6
	if v := os.Getenv("TOGETHER"); v != "" {
		fmt.Sscanf(v, "%d,%d", &first, &count)
	}
	for i := range uint64(count) {
		t.Run(fmt.Sprint(first+i), func(t *testing.T) {
			t.Parallel()
			s := newTogether(t, first+i)
			for range 60 {
				s.step()
			}
			s.tell("close")
			s.network(true)
			s.tell("wifi", "on", true)
			s.tell("wait", "sec", 60)
			s.check()
		})
	}
}

// check fails when the two sides differ or ink is lost or back.
func (s *together) check() {
	s.t.Helper()
	if diff := s.different(); diff != "" {
		s.fail("not the same:\n%s", diff)
	}
	_, hub := s.notes()
	held := map[string]bool{}
	for _, n := range hub {
		for _, id := range elementIDs(n.Elements) {
			held[n.ID()+"/"+id], held["/"+id] = true, true
		}
	}
	// A save of an older layout of a book: the hub keeps the file as a copy.
	copies := ""
	files, _ := filepath.Glob(filepath.Join(s.h.exportDir, "*(Mac edits *"))
	for _, path := range files {
		copies += readString(s.t, path)
	}
	for _, el := range slices.Sorted(maps.Keys(s.made)) {
		if !s.gone[el] && !held[el] && !strings.Contains(copies, `"`+strings.TrimPrefix(el, "/")+`"`) {
			s.fail("%s is lost", el)
		}
		if s.gone[el] && held[el] && !s.moved[el] {
			s.fail("%s was deleted and is back", el)
		}
	}
	s.t.Logf("%d notes, %d elements made, %d taken away, %d moved", len(hub), len(s.made), len(s.gone), len(s.moved))
}
