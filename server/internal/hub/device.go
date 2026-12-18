package hub

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
)

// maxLine is the longest NDJSON line accepted, enough for large note snapshots.
const maxLine = 64 << 20

// deviceQueue is how many outgoing lines may wait for one device.
const deviceQueue = 256

// deviceConn is one stroke connection from a paired tablet. Lines to the
// device go through out and are written by writeLoop in the order they were
// queued. A nil line closes the connection once the lines before it are
// written.
type deviceConn struct {
	conn net.Conn
	// tablet is the id of the paired tablet this connection belongs to.
	tablet string
	out    chan []byte
	done   chan struct{}
	// written is closed when writeLoop ends.
	written chan struct{}
	once    sync.Once
	// revoked is set when the tablet is forgotten; lines read after that
	// are not applied.
	revoked atomic.Bool
}

func newDeviceConn(conn net.Conn, tablet string) *deviceConn {
	return &deviceConn{conn: conn, tablet: tablet, out: make(chan []byte, deviceQueue),
		done: make(chan struct{}), written: make(chan struct{})}
}

// send queues m without blocking. A device that falls too far behind is
// disconnected; it reconnects and gets a fresh welcome.
func (d *deviceConn) send(m protocol.Message) {
	line, err := protocol.EncodeLine(m)
	if err != nil {
		log.Printf("encode %s: %v", m.Kind(), err)
		return
	}
	d.queue(line)
}

func (d *deviceConn) queue(line []byte) {
	select {
	case <-d.done:
	case d.out <- line:
	default:
		log.Printf("device too slow, disconnecting")
		d.close()
	}
}

// revoke stops applying the device's lines, tells the tablet it was
// forgotten and closes the connection after that line.
func (d *deviceConn) revoke() {
	d.revoked.Store(true)
	d.send(protocol.Denied{Reason: "forgotten"})
	d.queue(nil)
}

func (d *deviceConn) close() {
	d.once.Do(func() {
		close(d.done)
		d.conn.Close()
	})
}

func (d *deviceConn) writeLoop() {
	defer close(d.written)
	for {
		select {
		case <-d.done:
			return
		case line := <-d.out:
			if line == nil {
				d.close()
				return
			}
			d.conn.SetWriteDeadline(time.Now().Add(replyWait))
			if _, err := d.conn.Write(line); err != nil {
				d.close()
				return
			}
		}
	}
}

// addDevice queues welcome as d's first line and registers d, unless its
// tablet was forgotten since its token was checked. Checking under mu means
// a forget either sees d or d sees the forget, and no broadcast can reach d
// before its welcome.
func (h *Hub) addDevice(d *deviceConn, welcome protocol.Welcome) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.tablets.Has(d.tablet) {
		return false
	}
	d.send(welcome)
	h.sendKeptMade(d)
	h.devices[d] = true
	return true
}

func (h *Hub) removeDevice(d *deviceConn) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.devices, d)
}

// serveDevice answers the hello with welcome and then reads NDJSON messages
// from the tablet until it disconnects. Several connections may be open at
// once, for example while a dropped connection times out after the tablet
// reconnected.
func (h *Hub) serveDevice(c *tabletConn, tab auth.Tablet) {
	d := newDeviceConn(c.conn, tab.ID)
	go d.writeLoop()
	defer func() { <-d.written }()
	defer d.close()
	if !h.addDevice(d, h.welcome()) {
		d.revoke()
		d.waitWritten()
		return
	}
	defer h.removeDevice(d)
	err := scanLines(c.r, func(line []byte) error {
		if d.revoked.Load() {
			return errRevoked
		}
		replies, err := h.handleLine(line, tab)
		if err != nil {
			log.Printf("device: %v", err)
		}
		for _, reply := range replies {
			d.send(reply)
		}
		return nil
	})
	if d.revoked.Load() {
		d.waitWritten()
	}
	log.Printf("tablet %q (%s) at %s disconnected: %v", tab.Name, tab.ID, c.ip, err)
}

// waitWritten waits until the write loop has ended, so a last line queued
// by revoke reaches the tablet before the connection is closed.
func (d *deviceConn) waitWritten() {
	select {
	case <-d.written:
	case <-time.After(replyWait):
	}
}

// errRevoked ends the stroke connection of a forgotten tablet.
var errRevoked = errors.New("tablet was forgotten")

// scanLines passes each non-empty NDJSON line from r to fn. It stops at EOF,
// where it returns io.EOF, or when fn fails.
func scanLines(r io.Reader, fn func(line []byte) error) error {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64<<10), maxLine)
	for sc.Scan() {
		if len(sc.Bytes()) == 0 {
			continue
		}
		if err := fn(sc.Bytes()); err != nil {
			return err
		}
	}
	if err := sc.Err(); err != nil {
		return err
	}
	return io.EOF
}

// handleLine parses and applies one line from tab and returns the replies:
// the answer to the line, then a need_file for every picture it shows
// whose bytes the hub lacks. A report or a clip is saved and answered and
// changes nothing else.
func (h *Hub) handleLine(line []byte, tab auth.Tablet) ([]protocol.Message, error) {
	msg, err := protocol.Parse(line)
	if err != nil {
		return nil, err
	}
	if m, ok := msg.(protocol.Report); ok {
		return []protocol.Message{h.saveReport(tab, m)}, nil
	}
	if m, ok := msg.(protocol.Clip); ok {
		return []protocol.Message{h.saveClip(m)}, nil
	}
	reply, err := h.handleDevice(msg)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", msg.Kind(), err)
	}
	var out []protocol.Message
	if reply != nil {
		out = append(out, reply)
	}
	return append(out, h.needFiles(msg)...), nil
}

// forgetTablet removes a paired tablet and closes its connections after
// telling them why.
func (h *Hub) forgetTablet(id string) (auth.Tablet, bool, error) {
	tab, ok, err := h.tablets.Remove(id)
	if err != nil || !ok {
		return tab, ok, err
	}
	log.Printf("forgot tablet %q (%s)", tab.Name, tab.ID)
	h.mu.Lock()
	defer h.mu.Unlock()
	for d := range h.devices {
		if d.tablet == id {
			d.revoke()
		}
	}
	return tab, true, nil
}

// dropUnpaired closes the connections of tablets that are no longer in the
// paired tablets list.
func (h *Hub) dropUnpaired() {
	if err := h.tablets.Refresh(); err != nil {
		log.Printf("paired tablets: %v", err)
		return
	}
	paired := map[string]bool{}
	for _, t := range h.tablets.List() {
		paired[t.ID] = true
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for d := range h.devices {
		if !paired[d.tablet] && !d.revoked.Load() {
			log.Printf("tablet %s is no longer paired, closing its connection", d.tablet)
			d.revoke()
		}
	}
}

// tabletInfo is one entry of GET /api/tablets.
type tabletInfo struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Added     int64  `json:"added"`
	Connected bool   `json:"connected"`
}

// tabletList returns the paired tablets with whether each one is connected.
func (h *Hub) tabletList() []tabletInfo {
	h.mu.Lock()
	connected := map[string]bool{}
	for d := range h.devices {
		connected[d.tablet] = true
	}
	h.mu.Unlock()
	out := []tabletInfo{}
	for _, t := range h.tablets.List() {
		out = append(out, tabletInfo{ID: t.ID, Name: t.Name, Added: t.Added, Connected: connected[t.ID]})
	}
	return out
}
