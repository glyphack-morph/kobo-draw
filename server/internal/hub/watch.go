package hub

import (
	"context"
	"errors"
	"io/fs"
	"log"
	"slices"
	"time"

	"github.com/fsnotify/fsnotify"
)

// burst is how many looks, one per quiet time, follow a change in a watched
// folder: enough for a file to be missing for goneLooks looks, or to stay as
// it is for two.
const burst = goneLooks + 1

// restLooks is how many quiet times pass between two looks while nothing
// changes. They are for what sends no events: a network disk, or a folder
// that was away and is back.
const restLooks = 60

// watcher runs look when files changed in the folders it watches. An event
// says nothing of what changed: look finds that out, as it would by the
// clock, so an event missed or too many only costs time. While nothing
// changes the hub rests, and lets the Mac rest.
type watcher struct {
	quiet time.Duration
	// folders returns the folders to watch now, not what is inside theirs.
	folders func() []string
	// ignore reports whether a change of the file at path needs no look.
	ignore func(path string) bool
	// look looks at the files, and reports whether one of them needs more
	// looks to be sure of.
	look   func() (unsure bool)
	warned bool
}

// run watches until ctx ends. When events cannot be had it looks once per
// quiet time.
func (w *watcher) run(ctx context.Context) {
	events, err := fsnotify.NewWatcher()
	if err != nil {
		w.warn(err)
		events = &fsnotify.Watcher{}
	} else {
		defer events.Close()
	}
	watching := err == nil && w.follow(events)
	timer := time.NewTimer(w.quiet)
	defer timer.Stop()
	left := burst
	for {
		select {
		case <-ctx.Done():
			return
		case ev := <-events.Events:
			if ev.Op == fsnotify.Chmod || w.ignore(ev.Name) {
				continue
			}
			if left == 0 {
				timer.Reset(w.quiet)
			}
			left = burst
			continue
		case err := <-events.Errors: // too many events at once, say
			w.warn(err)
			timer.Reset(w.quiet)
			left = burst
			continue
		case <-timer.C:
		}
		unsure := w.look()
		if err == nil {
			watching = w.follow(events)
		}
		if left > 0 {
			left--
		} else if unsure {
			left = burst
		}
		if left == 0 && watching {
			timer.Reset(restLooks * w.quiet)
		} else {
			timer.Reset(w.quiet)
		}
	}
}

// follow watches the folders not watched yet, and reports whether it could.
// One that is not there does not count.
func (w *watcher) follow(events *fsnotify.Watcher) bool {
	ok, watched := true, events.WatchList()
	for _, dir := range w.folders() {
		if slices.Contains(watched, dir) {
			continue
		}
		if err := events.Add(dir); err != nil && !errors.Is(err, fs.ErrNotExist) {
			w.warn(err)
			ok = false
		}
	}
	return ok
}

func (w *watcher) warn(err error) {
	if !w.warned {
		w.warned = true
		log.Printf("file events: %v", err)
	}
}
