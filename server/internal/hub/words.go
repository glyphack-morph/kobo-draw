package hub

// Search in handwriting. The hub has a small program (mac/reader.swift) read
// the pen strokes of notes with the text reader of macOS, and writes the words
// into each Obsidian file as the property kobodraw-words, where Obsidian's
// search finds them. The drawing stays as it is.
//
// The hub says what is read and when: once the pen rested for wordsQuiet,
// the notes whose drawing changed since they were read, the newest first. On
// battery those are only the ones just written. The program sees whether the
// Mac has room for it (power saving, heat); what it leaves is tried again
// later.
//
// Everything of it is here, in the folder <data>/words with one file per
// note, and in Note.Words. The folder may be deleted: it is read again.

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/store"
)

const (
	// wordsQuiet is how long no note may change before notes are read, in
	// quiet times (Config.Quiet), wordsRetry how long what is left waits, and
	// twice as long each time nothing at all was read, up to wordsRetryMax.
	wordsQuiet    = 2 * 60
	wordsRetry    = 30 * 60
	wordsRetryMax = 24 * 60 * 60
	// justWritten is how old a note's last change may be to be read on
	// battery.
	justWritten = time.Hour
)

// reading is what the program read in a note: the text, and the drawing it
// read (note.Sum). It is also the program's file.
type reading struct {
	Drawing string `json:"drawing"`
	Text    string `json:"text"`
}

// job is one line of the list the program gets: the note's file, its drawing
// and where the reading goes.
type job struct {
	Note    string `json:"note"`
	Drawing string `json:"drawing"`
	Out     string `json:"out"`
}

type words struct {
	dir string
	// run has the program read the jobs in the file list, and returns when it
	// quits. battery says whether the Mac runs on its battery.
	run     func(ctx context.Context, list string) error
	battery func() bool
	mu      sync.Mutex
	read    map[string]reading
}

// openWords returns the words read so far, for the program reader to add to;
// nil when it is not there.
func openWords(data, reader string) *words {
	if _, err := os.Stat(reader); err != nil {
		return nil
	}
	w := &words{dir: filepath.Join(data, "words"), read: map[string]reading{}, battery: onBattery,
		run: func(ctx context.Context, list string) error {
			// It prints what it could not read. macOS itself writes to stderr.
			out, err := exec.CommandContext(ctx, reader, list).Output()
			if msg := strings.TrimSpace(string(out)); msg != "" {
				log.Printf("handwriting: %.500s", msg)
			}
			return err
		}}
	files, _ := filepath.Glob(filepath.Join(w.dir, "*.json"))
	for _, f := range files {
		w.load(strings.TrimSuffix(filepath.Base(f), ".json"))
	}
	return w
}

func onBattery() bool {
	out, _ := exec.Command("pmset", "-g", "batt").Output()
	return strings.Contains(string(out), "'Battery Power'")
}

func (w *words) path(id string) string { return filepath.Join(w.dir, id+".json") }

// load takes in the program's file of a note.
func (w *words) load(id string) reading {
	var r reading
	b, err := os.ReadFile(w.path(id))
	if err == nil {
		err = json.Unmarshal(b, &r)
	}
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		log.Printf("handwriting: %v", err)
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	w.read[id] = r
	return r
}

func (w *words) of(id string) reading {
	if w == nil {
		return reading{}
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.read[id]
}

// in returns the words of the notes one export file shows, on one line, with
// the page before those of a page note.
func (w *words) in(notes ...*note.Note) string {
	var all []string
	for _, n := range notes {
		text := strings.Fields(w.of(n.ID()).Text)
		if len(text) == 0 {
			continue
		}
		if p := n.PageOf(); p != nil {
			all = append(all, note.PageName(p.N)+":")
		}
		all = append(all, text...)
	}
	return strings.Join(all, " ")
}

// readHandwriting has notes read each time the pen rested, until the hub
// stops.
func (h *Hub) readHandwriting() {
	defer h.wg.Done()
	timer := time.NewTimer(wordsQuiet * h.cfg.Quiet)
	defer timer.Stop()
	retry := time.Duration(wordsRetry)
	for {
		select {
		case <-h.ctx.Done():
			return
		case <-h.drawn:
			timer.Reset(wordsQuiet * h.cfg.Quiet)
			continue
		case <-timer.C:
		}
		read, left := h.readNotes()
		if read > 0 {
			retry = wordsRetry
		}
		if left > 0 {
			timer.Reset(retry * h.cfg.Quiet)
			retry = min(2*retry, wordsRetryMax)
		}
	}
}

// readNotes has the notes read that changed since they were read last. It
// returns how many it read, and how many are left for later.
func (h *Hub) readNotes() (read, left int) {
	battery, sums := h.words.battery(), h.store.Sums()
	var jobs []job
	var ids []string
	for _, s := range h.store.List() {
		switch {
		case h.words.of(s.ID).Drawing == sums[s.ID]:
		case battery && time.Since(time.Unix(s.Updated, 0)) > justWritten:
			left++
		default:
			ids = append(ids, s.ID)
			jobs = append(jobs, job{Note: h.store.Path(s.ID), Drawing: sums[s.ID], Out: h.words.path(s.ID)})
		}
	}
	if len(jobs) == 0 {
		return 0, left
	}
	list := filepath.Join(h.words.dir, "list")
	b, err := json.Marshal(jobs)
	if err == nil {
		err = os.MkdirAll(h.words.dir, store.PrivateDir)
	}
	if err == nil {
		err = store.WriteFileMode(list, b, store.PrivateFile)
	}
	if err == nil {
		err = h.words.run(h.ctx, list)
	}
	if err != nil && h.ctx.Err() == nil {
		log.Printf("handwriting: %v", err)
	}
	for i, id := range ids {
		if h.words.load(id).Drawing != jobs[i].Drawing {
			left++
			continue
		}
		read++
		if n, ok := h.store.Get(id); ok {
			h.exports.Touch(fileOf(n))
		}
	}
	log.Printf("handwriting: read %d notes, %d left for later", read, left)
	return read, left
}
