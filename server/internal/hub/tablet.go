package hub

import (
	"bufio"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"net"
	"sync"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
)

const (
	// firstLineWait is how long a tablet has from the TCP connect to the
	// end of its first line, TLS handshake included.
	firstLineWait = 5 * time.Second
	// maxFirstLine is the longest first line accepted.
	maxFirstLine = 64 << 10
	// replyWait is how long one reply to a tablet may take to write.
	replyWait = 10 * time.Second
	// imageWait is how long sending one background image may take.
	imageWait = 60 * time.Second
	// maxPending is how many connections may be in the TLS handshake or
	// before their first line at once. More are closed right away.
	maxPending = 32
)

// tabletConn is one TLS connection on the tablet port, with the reader that
// holds whatever arrived after the first line.
type tabletConn struct {
	conn *tls.Conn
	r    *bufio.Reader
	// ip is the remote address without its port, the key of the failure
	// limit.
	ip string
}

// writeLine writes one message and waits at most replyWait for it.
func (c *tabletConn) writeLine(m protocol.Message) error {
	line, err := protocol.EncodeLine(m)
	if err != nil {
		return err
	}
	c.conn.SetWriteDeadline(time.Now().Add(replyWait))
	_, err = c.conn.Write(line)
	return err
}

// readLine returns the next line without its newline. Lines longer than the
// reader's buffer are an error.
func (c *tabletConn) readLine() ([]byte, error) {
	line, err := c.r.ReadSlice('\n')
	if errors.Is(err, bufio.ErrBufferFull) {
		return nil, fmt.Errorf("line longer than %d bytes", maxFirstLine)
	}
	if err != nil {
		return nil, err
	}
	out := make([]byte, len(line)-1)
	copy(out, line)
	return out, nil
}

func remoteIP(conn net.Conn) string {
	if tcp, ok := conn.RemoteAddr().(*net.TCPAddr); ok {
		return tcp.IP.String()
	}
	host, _, err := net.SplitHostPort(conn.RemoteAddr().String())
	if err != nil {
		return conn.RemoteAddr().String()
	}
	return host
}

func (h *Hub) acceptTablets() {
	defer h.wg.Done()
	for {
		conn, err := h.tcpLn.Accept()
		if errors.Is(err, net.ErrClosed) {
			return
		}
		if err != nil {
			log.Printf("tablet port: accept: %v", err)
			continue
		}
		ip := remoteIP(conn)
		if h.limiter.Blocked(ip) { // failed said so when the block began
			conn.Close()
			continue
		}
		select {
		case h.pending <- struct{}{}:
		default:
			h.refusals.printf("waiting", "tablet port: refused %s, %d connections are already waiting for their first line", ip, maxPending)
			conn.Close()
			continue
		}
		h.wg.Add(1)
		go h.serveTablet(conn, ip)
	}
}

// refusals logs what any computer on the network can cause as often as it
// likes: each kind once a minute, so nobody can fill the disk with the log.
type refusals struct {
	mu   sync.Mutex
	last map[string]time.Time
}

func (r *refusals) printf(kind, format string, args ...any) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if now := time.Now(); now.Sub(r.last[kind]) >= time.Minute {
		r.last[kind] = now
		log.Printf(format, args...)
	}
}

// failed logs a failed tablet connection and counts it against its
// address.
func (h *Hub) failed(ip, format string, args ...any) {
	log.Printf("tablet port: %s: %s", ip, fmt.Sprintf(format, args...))
	if h.limiter.Fail(ip) {
		log.Printf("tablet port: blocking %s for a minute after too many failed connections", ip)
	}
}

// serveTablet runs the TLS handshake, reads the first line and hands the
// connection to the stroke stream, the background download, the picture
// transfers or pairing.
func (h *Hub) serveTablet(raw net.Conn, ip string) {
	defer h.wg.Done()
	release := sync.OnceFunc(func() { <-h.pending })
	defer release()
	if tc, ok := raw.(*net.TCPConn); ok {
		tc.SetKeepAlive(true)
		tc.SetKeepAlivePeriod(15 * time.Second)
	}
	conn := tls.Server(raw, h.tlsConfig)
	defer conn.Close()
	stop := context.AfterFunc(h.ctx, func() { conn.Close() })
	defer stop()
	conn.SetDeadline(time.Now().Add(firstLineWait))
	if err := conn.Handshake(); err != nil {
		h.failed(ip, "TLS handshake failed: %v", err)
		return
	}
	c := &tabletConn{conn: conn, r: bufio.NewReaderSize(conn, maxFirstLine), ip: ip}
	line, err := c.readLine()
	if err != nil {
		h.failed(ip, "no first line: %v", err)
		return
	}
	conn.SetDeadline(time.Time{})
	release()
	msg, err := protocol.Parse(line)
	if err != nil {
		h.failed(ip, "first line does not parse")
		return
	}
	switch m := msg.(type) {
	case protocol.Hello:
		h.serveHello(c, m)
	case protocol.GetBackground:
		h.serveBackgroundFile(c, m)
	case protocol.GetFile, protocol.PutFile:
		h.serveFiles(c, m)
	case protocol.Pair:
		h.pairing.serve(c, m)
	default:
		h.failed(ip, "first line is %q, not hello, get_background, get_file, put_file or pair", msg.Kind())
	}
}

// pairedTablet returns the tablet whose token a first line carries. An
// unknown token is denied and counts as a failed connection.
func (h *Hub) pairedTablet(c *tabletConn, kind, token string) (auth.Tablet, bool) {
	tab, ok := h.tablets.Lookup(token)
	if !ok {
		c.writeLine(protocol.Denied{Reason: "unknown_token"})
		h.failed(c.ip, "%s with a token this hub does not know", kind)
	}
	return tab, ok
}

// serveHello checks the token of a hello and runs the stroke connection.
func (h *Hub) serveHello(c *tabletConn, m protocol.Hello) {
	tab, ok := h.pairedTablet(c, m.Kind(), m.Token)
	if !ok {
		return
	}
	log.Printf("tablet %q (%s) connected from %s: %q %q proto %d", tab.Name, tab.ID, c.ip, m.Device, m.App, m.Proto)
	h.serveDevice(c, tab)
}

// serveBackgroundFile sends one background image on its own connection:
// a header line, then the raw bytes.
func (h *Hub) serveBackgroundFile(c *tabletConn, m protocol.GetBackground) {
	if _, ok := h.pairedTablet(c, m.Kind(), m.Token); !ok {
		return
	}
	data, img, rev, err := h.bg.load(m.Note)
	if err != nil {
		c.writeLine(protocol.Image{Note: m.Note, Error: "no background"})
		return
	}
	header, err := protocol.EncodeLine(protocol.Image{Note: m.Note, Rev: rev, Type: img.contentType, Size: len(data), W: img.w, H: img.h})
	if err != nil {
		return
	}
	c.conn.SetWriteDeadline(time.Now().Add(imageWait))
	if _, err := c.conn.Write(append(header, data...)); err != nil {
		log.Printf("tablet port: %s: sending background of %s: %v", c.ip, m.Note, err)
	}
}
