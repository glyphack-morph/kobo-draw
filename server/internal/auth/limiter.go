package auth

import (
	"sync"
	"time"
)

// Limiter refuses an address for a while after too many failed connections
// from it in a short time.
type Limiter struct {
	// Max failures within Window block the address for Block.
	Max    int
	Window time.Duration
	Block  time.Duration
	Now    func() time.Time

	mu      sync.Mutex
	fails   map[string][]time.Time
	blocked map[string]time.Time
}

// NewLimiter blocks an address for a minute after 5 failures in a minute.
func NewLimiter() *Limiter {
	return &Limiter{Max: 5, Window: time.Minute, Block: time.Minute, Now: time.Now,
		fails: map[string][]time.Time{}, blocked: map[string]time.Time{}}
}

// Blocked reports whether connections from addr are refused right now.
func (l *Limiter) Blocked(addr string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	until, ok := l.blocked[addr]
	if !ok {
		return false
	}
	if l.Now().Before(until) {
		return true
	}
	delete(l.blocked, addr)
	return false
}

// Fail records a failed connection from addr and reports whether addr is
// blocked from now on.
func (l *Limiter) Fail(addr string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.Now()
	l.prune(now)
	recent := append(l.fails[addr], now)
	if len(recent) < l.Max {
		l.fails[addr] = recent
		return false
	}
	delete(l.fails, addr)
	l.blocked[addr] = now.Add(l.Block)
	return true
}

// prune drops failures older than the window and blocks that ended.
func (l *Limiter) prune(now time.Time) {
	for addr, times := range l.fails {
		kept := times[:0]
		for _, t := range times {
			if now.Sub(t) < l.Window {
				kept = append(kept, t)
			}
		}
		if len(kept) == 0 {
			delete(l.fails, addr)
			continue
		}
		l.fails[addr] = kept
	}
	for addr, until := range l.blocked {
		if !now.Before(until) {
			delete(l.blocked, addr)
		}
	}
}
