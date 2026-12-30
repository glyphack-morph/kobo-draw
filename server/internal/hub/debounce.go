package hub

import (
	"errors"
	"log"
	"strings"
	"sync"
	"time"
)

// debouncer runs fn for a key once the key has been quiet for quiet, or once
// maxWait has passed since the first Touch after the key last ran, whichever
// comes first. The second rule keeps a key that changes without pause from
// waiting forever.
//
// When fn fails it is tried again after quiet, and twice as long after each
// failure that follows, up to a minute, until it works or the debouncer is
// closed. A failure is logged when its cause changes, once an hour while it
// stays, and at the last try; the log says when it works again.
type debouncer struct {
	quiet   time.Duration
	maxWait time.Duration
	fn      func(key string) error
	mu      sync.Mutex
	pending map[string]*pendingKey
	// retries holds the keys whose fn failed last.
	retries map[string]*retry
	closed  bool
	// running counts the keys whose fn runs now. done is signalled when
	// one ends.
	running int
	done    *sync.Cond
}

// pendingKey is a key waiting to run: its timer and when it was first touched.
type pendingKey struct {
	timer *time.Timer
	first time.Time
}

func newDebouncer(quiet, maxWait time.Duration, fn func(key string) error) *debouncer {
	d := &debouncer{quiet: quiet, maxWait: maxWait, fn: fn, pending: map[string]*pendingKey{}, retries: map[string]*retry{}}
	d.done = sync.NewCond(&d.mu)
	return d
}

// Touch restarts the quiet period for key, never past its maximum wait.
func (d *debouncer) Touch(key string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.touch(key)
}

// touch is Touch for a caller that holds mu.
func (d *debouncer) touch(key string) {
	p, ok := d.pending[key]
	if !ok {
		d.pending[key] = &pendingKey{
			timer: time.AfterFunc(min(d.quiet, d.maxWait), func() { d.fire(key) }),
			first: time.Now(),
		}
		return
	}
	p.timer.Reset(max(min(d.quiet, time.Until(p.first.Add(d.maxWait))), 0))
}

func (d *debouncer) fire(key string) {
	d.mu.Lock()
	delete(d.pending, key)
	d.running++
	d.mu.Unlock()
	d.run(key)
	d.mu.Lock()
	d.running--
	d.done.Broadcast()
	d.mu.Unlock()
}

// run runs fn for key now, and sees to the next try when it fails.
func (d *debouncer) run(key string) {
	err := d.fn(key)
	d.mu.Lock()
	defer d.mu.Unlock()
	r := d.retries[key]
	if r != nil {
		r.timer.Stop()
	}
	if err == nil {
		if r != nil {
			log.Printf("%s: works again after %d failed tries", key, r.tries)
		}
		delete(d.retries, key)
		return
	}
	if r == nil {
		r = &retry{}
		d.retries[key] = r
	}
	r.tries++
	if r.report(err, time.Now()) || d.closed {
		log.Printf("%v (try %d)", err, r.tries)
	}
	if d.closed {
		delete(d.retries, key)
		return
	}
	r.timer = time.AfterFunc(min(d.quiet<<min(r.tries-1, 16), time.Minute), func() {
		d.mu.Lock()
		defer d.mu.Unlock()
		if !d.closed {
			d.touch(key)
		}
	})
}

// Close is Flush for the last time: a key that failed before is tried once
// more.
func (d *debouncer) Close() {
	d.mu.Lock()
	d.closed = true
	for key, r := range d.retries {
		r.timer.Stop()
		d.touch(key)
	}
	d.mu.Unlock()
	d.Flush()
}

// Flush runs fn now for every key that is waiting, and returns once the
// keys whose quiet period already ended have run too.
func (d *debouncer) Flush() {
	d.mu.Lock()
	var keys []string
	for key, p := range d.pending {
		// A timer that already fired leaves its key to fire, which
		// takes it out of pending.
		if p.timer.Stop() {
			keys = append(keys, key)
			delete(d.pending, key)
		}
	}
	d.mu.Unlock()
	for _, key := range keys {
		d.run(key)
	}
	d.mu.Lock()
	for d.running > 0 || len(d.pending) > 0 {
		d.done.Wait()
	}
	d.mu.Unlock()
}

// retry is a key whose fn failed: how often in a row, the timer of the next
// try, and the cause of the failure last logged and when.
type retry struct {
	tries  int
	timer  *time.Timer
	logged string
	at     time.Time
}

// relogAfter is how long a failure that keeps its cause waits before it
// is logged again.
const relogAfter = time.Hour

// report says whether the failure err at now goes to the log: the first,
// one with another cause than the one last logged, and the same cause
// again relogAfter after it was logged. The cause is how the error begins
// (export and the note, say) and the error at the bottom of its chain, like permission denied, without the temporary file in between,
// which differs on every try.
func (r *retry) report(err error, now time.Time) bool {
	root := err
	for u := errors.Unwrap(root); u != nil; u = errors.Unwrap(root) {
		root = u
	}
	op, _, _ := strings.Cut(err.Error(), ":")
	cause := op + ": " + root.Error()
	if cause == r.logged && now.Sub(r.at) < relogAfter {
		return false
	}
	r.logged, r.at = cause, now
	return true
}

// flusher runs fn for a key at once, in a goroutine of its own. A key
// touched again while its fn runs runs once more right after, so a burst
// of touches costs two runs, not one each, and the last run starts after
// the last touch.
type flusher struct {
	fn func(key string)
	mu sync.Mutex
	// again holds the keys whose fn runs now, true when touched since it
	// started.
	again map[string]bool
	wg    sync.WaitGroup
}

func newFlusher(fn func(key string)) *flusher {
	return &flusher{fn: fn, again: map[string]bool{}}
}

// Touch runs fn for key now, or right after the run going on.
func (f *flusher) Touch(key string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if _, running := f.again[key]; running {
		f.again[key] = true
		return
	}
	f.again[key] = false
	f.wg.Add(1)
	go func() {
		defer f.wg.Done()
		for {
			f.fn(key)
			f.mu.Lock()
			more := f.again[key]
			if more {
				f.again[key] = false
			} else {
				delete(f.again, key)
			}
			f.mu.Unlock()
			if !more {
				return
			}
		}
	}()
}

// Wait returns once every run has ended.
func (f *flusher) Wait() { f.wg.Wait() }
