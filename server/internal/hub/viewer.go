package hub

import (
	"context"
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"

	"kobodraw/internal/protocol"
)

const (
	viewerQueue   = 4096
	viewerTimeout = 10 * time.Second
	// authWait is how long a new viewer has to send its auth frame.
	authWait = 5 * time.Second
	// maxAuthFrame is the longest auth frame accepted.
	maxAuthFrame = 4096
	// maxViewerFrame is the longest frame a viewer may send, enough for one
	// element with many points.
	maxViewerFrame = 16 << 20
)

// viewer is one WebSocket client. pinned is the note it opened, or empty
// when it follows the tablet. own holds, by note and element id, the
// version the viewer's own last edit of the element was stored with.
// pinned and own are guarded by Hub.mu.
type viewer struct {
	conn   *websocket.Conn
	out    chan []byte
	done   chan struct{}
	once   sync.Once
	pinned string
	own    map[string]int64
}

// send queues a frame without blocking. A viewer that falls too far behind is
// disconnected; it can reconnect and get a fresh copy.
func (v *viewer) send(frame []byte) {
	select {
	case <-v.done:
	case v.out <- frame:
	default:
		log.Printf("viewer too slow, disconnecting")
		v.close()
	}
}

func (v *viewer) close() {
	v.once.Do(func() { close(v.done) })
}

// watching returns the note this viewer shows, given the tablet's note.
func (v *viewer) watching(active string) string {
	if v.pinned != "" {
		return v.pinned
	}
	return active
}

func (v *viewer) writeLoop(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-v.done:
			return
		case frame := <-v.out:
			wctx, cancel := context.WithTimeout(ctx, viewerTimeout)
			err := v.conn.Write(wctx, websocket.MessageText, frame)
			cancel()
			if err != nil {
				v.close()
				return
			}
		}
	}
}

// serveWS accepts a viewer. Nothing is sent until its first frame carries
// the local token. Host and Origin were checked by guard before.
func (h *Hub) serveWS(w http.ResponseWriter, r *http.Request) {
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		return
	}
	if !h.authViewer(conn) {
		conn.Close(websocket.StatusPolicyViolation, "auth required")
		return
	}
	conn.SetReadLimit(maxViewerFrame)
	v := &viewer{conn: conn, out: make(chan []byte, viewerQueue), done: make(chan struct{})}
	h.addViewer(v)
	defer h.removeViewer(v)
	ctx, cancel := context.WithCancel(h.ctx)
	defer cancel()
	go func() {
		v.writeLoop(ctx)
		cancel()
	}()
	h.readViewer(ctx, v)
	conn.Close(websocket.StatusNormalClosure, "")
}

// authViewer reads the first frame and reports whether it is an auth frame
// with the local token.
func (h *Hub) authViewer(conn *websocket.Conn) bool {
	conn.SetReadLimit(maxAuthFrame)
	ctx, cancel := context.WithTimeout(h.ctx, authWait)
	defer cancel()
	_, data, err := conn.Read(ctx)
	if err != nil {
		return false
	}
	msg, err := protocol.Parse(data)
	if err != nil {
		return false
	}
	a, ok := msg.(protocol.Auth)
	return ok && h.localToken.Check(a.Token)
}

func (h *Hub) readViewer(ctx context.Context, v *viewer) {
	for {
		_, data, err := v.conn.Read(ctx)
		if err != nil {
			return
		}
		msg, err := protocol.Parse(data)
		if err != nil {
			log.Printf("viewer: %v", err)
			continue
		}
		h.handleViewer(v, msg)
	}
}

func (h *Hub) handleViewer(v *viewer, msg protocol.Message) {
	h.mu.Lock()
	defer h.mu.Unlock()
	switch m := msg.(type) {
	case protocol.Follow:
		v.pinned = ""
		h.sendCurrent(v)
	case protocol.Open:
		if !h.store.Has(m.Note) {
			return
		}
		v.pinned = m.Note
		h.sendCurrent(v)
	case protocol.HoverOn:
		h.setHoverLocked(m.On)
	case protocol.NoteEvent:
		if err := h.applyMacEdit(v, m); err != nil {
			log.Printf("viewer %s: %v", m.Kind(), err)
		}
	case protocol.PairAnswer:
		h.answerFromViewer(v, m)
	case protocol.Background:
		h.relayBackgroundError(m)
	}
}

// relayBackgroundError passes a viewer's answer that it will not or could
// not capture the screen on to every device. The caller holds mu.
func (h *Hub) relayBackgroundError(m protocol.Background) {
	if m.Error == "" {
		return
	}
	h.sendDevices(protocol.Background{Note: m.Note, Error: m.Error})
}

// addViewer registers v and sends it the note list, the active note id,
// the full note it watches and the open pairing request.
func (h *Hub) addViewer(v *viewer) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.viewers[v] = true
	v.send(mustEncode(protocol.Notes{Notes: h.store.List()}))
	h.sendCurrent(v)
	if req, ok := h.pairing.current(); ok {
		v.send(mustEncode(req))
	}
}

// sendCurrent sends active, the full watched note, the hover state and the
// tablet's screen size when one is known. The caller holds mu.
func (h *Hub) sendCurrent(v *viewer) {
	v.send(mustEncode(protocol.Active{Note: h.active}))
	if snap, ok := h.snapshot(v.watching(h.active)); ok {
		v.send(snap)
	}
	v.send(mustEncode(protocol.HoverOn{On: h.hover}))
	if h.screen.W > 0 {
		v.send(mustEncode(h.screen))
	}
}

func (h *Hub) removeViewer(v *viewer) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.viewers, v)
	v.close()
}

func (h *Hub) closeViewers() {
	h.mu.Lock()
	defer h.mu.Unlock()
	for v := range h.viewers {
		v.close()
		v.conn.CloseNow()
	}
}

// sendDevices sends m to every stroke connection. The caller holds mu.
func (h *Hub) sendDevices(m protocol.Message) {
	for d := range h.devices {
		d.send(m)
	}
}

// broadcastAll sends m to every viewer. The caller holds mu.
func (h *Hub) broadcastAll(m protocol.Message) {
	frame := mustEncode(m)
	for v := range h.viewers {
		v.send(frame)
	}
}

// broadcastNote sends m to viewers that watch note id. The caller holds mu.
func (h *Hub) broadcastNote(id string, m protocol.Message) {
	var frame []byte
	for v := range h.viewers {
		if v.watching(h.active) != id {
			continue
		}
		if frame == nil {
			frame = mustEncode(m)
		}
		v.send(frame)
	}
}

func mustEncode(m protocol.Message) []byte {
	b, err := protocol.Encode(m)
	if err != nil {
		log.Printf("encode %s: %v", m.Kind(), err)
		return []byte(`{"t":"error"}`)
	}
	return b
}
