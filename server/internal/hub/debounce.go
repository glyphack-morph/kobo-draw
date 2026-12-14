package hub

import (
	"sync"
	"time"
)

// debouncer runs fn for a key once the key has been quiet for quiet, or once
// maxWait has passed since the first Touch after the key last ran, whichever
// comes first. The second rule keeps a key that changes without pause from
// waiting forever.
type debouncer struct {
	quiet   time.Duration
	maxWait time.Duration
	fn      func(key string)
	mu      sync.Mutex
	pending map[string]*pendingKey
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

func newDebouncer(quiet, maxWait time.Duration, fn func(key string)) *debouncer {
	d := &debouncer{quiet: quiet, maxWait: maxWait, fn: fn, pending: map[string]*pendingKey{}}
	d.done = sync.NewCond(&d.mu)
	return d
}

// Touch restarts the quiet period for key, never past its maximum wait.
func (d *debouncer) Touch(key string) {
	d.mu.Lock()
	defer d.mu.Unlock()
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
	d.fn(key)
	d.mu.Lock()
	d.running--
	d.done.Broadcast()
	d.mu.Unlock()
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
		d.fn(key)
	}
	d.mu.Lock()
	for d.running > 0 || len(d.pending) > 0 {
		d.done.Wait()
	}
	d.mu.Unlock()
}
