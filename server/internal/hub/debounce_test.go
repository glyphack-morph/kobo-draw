package hub

import (
	"sync"
	"testing"
	"time"
)

// recorder counts how often each key ran.
type recorder struct {
	mu   sync.Mutex
	runs map[string]int
}

func (r *recorder) run(key string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.runs[key]++
	return nil
}

func (r *recorder) count(key string) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.runs[key]
}

func TestDebouncerQuiet(t *testing.T) {
	r := &recorder{runs: map[string]int{}}
	d := newDebouncer(50*time.Millisecond, time.Second, r.run)
	d.Touch("a")
	time.Sleep(20 * time.Millisecond)
	d.Touch("a")
	if r.count("a") != 0 {
		t.Fatal("ran before the quiet period")
	}
	time.Sleep(120 * time.Millisecond)
	if r.count("a") != 1 {
		t.Fatalf("ran %d times after quiet, want 1", r.count("a"))
	}
}

func TestDebouncerMaxWait(t *testing.T) {
	r := &recorder{runs: map[string]int{}}
	d := newDebouncer(50*time.Millisecond, 200*time.Millisecond, r.run)
	start := time.Now()
	for time.Since(start) < 450*time.Millisecond {
		d.Touch("a")
		time.Sleep(10 * time.Millisecond)
	}
	if n := r.count("a"); n < 2 || n > 3 {
		t.Fatalf("ran %d times in 450 ms of constant changes with a 200 ms max wait, want 2", n)
	}
	time.Sleep(100 * time.Millisecond)
	if n := r.count("a"); n < 3 {
		t.Fatalf("did not run after the changes stopped: %d", n)
	}
}

func TestDebouncerFlush(t *testing.T) {
	r := &recorder{runs: map[string]int{}}
	d := newDebouncer(time.Hour, time.Hour, r.run)
	d.Touch("a")
	d.Touch("b")
	d.Flush()
	if r.count("a") != 1 || r.count("b") != 1 {
		t.Fatalf("flush ran a %d, b %d", r.count("a"), r.count("b"))
	}
	d.Flush()
	if r.count("a") != 1 {
		t.Fatal("second flush ran again")
	}
}

// TestDebouncerFlushWaitsForARun: a key whose quiet period ended just
// before Flush is still running; Flush returns only once it is done, so a
// hub that shuts down never exits in the middle of saving a note.
func TestDebouncerFlushWaitsForARun(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	d := newDebouncer(time.Millisecond, time.Second, func(string) error {
		close(started)
		<-release
		return nil
	})
	d.Touch("a")
	<-started
	flushed := make(chan struct{})
	go func() {
		d.Flush()
		close(flushed)
	}()
	select {
	case <-flushed:
		t.Fatal("Flush returned while a key was still running")
	case <-time.After(50 * time.Millisecond):
	}
	close(release)
	select {
	case <-flushed:
	case <-time.After(time.Second):
		t.Fatal("Flush did not return after the run ended")
	}
}

func TestFlusherRunsAtOnceAndFoldsABurst(t *testing.T) {
	r := &recorder{runs: map[string]int{}}
	release := make(chan struct{})
	f := newFlusher(func(key string) {
		r.run(key)
		if r.count(key) == 1 {
			<-release
		}
	})
	f.Touch("a")
	for deadline := time.Now().Add(5 * time.Second); r.count("a") == 0; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the first touch did not run")
		}
	}
	// Touches while a run goes on make one run after it.
	for range 100 {
		f.Touch("a")
	}
	close(release)
	f.Wait()
	if n := r.count("a"); n != 2 {
		t.Fatalf("a burst of touches ran %d times, want 2", n)
	}
}
