package hub

import (
	"errors"
	"log"
	"net"
	"time"

	"kobodraw/internal/protocol"
)

// Discovery: a UDP listener on the tablet port number and IPv4 address
// (every interface when the tablet listener has none), that answers the
// tablet's broadcast find request with the hub's certificate fingerprint,
// the Mac's name, the TCP port and whether pairing is open. The tablet takes the hub's address from the source of
// the answer. See protocol/discovery.go for the datagrams.

// Limits on answers, so the listener cannot be used to flood anyone with
// datagrams sent in their name. A tablet's search sends 3 requests, and
// its own retries may search several times within a window (after 0, 3
// and 8 seconds, plus a search from the menu), so one address gets a
// dozen searches' worth.
const (
	discoveryWindow  = 10 * time.Second
	discoveryPerAddr = 36
	discoveryTotal   = 200
	// discoveryReadBuf is larger than any request accepted, so an oversized
	// one is seen as oversized instead of cut to a valid looking size.
	discoveryReadBuf = 2048
	// discoveryMinPort is the lowest source port answered. Real tablets
	// send from an ephemeral port; well known ports below it are where
	// reflected floods aim (DNS, NTP and the like).
	discoveryMinPort = 1024
)

// answerLimit counts answers in fixed windows: at most perAddr to one
// address and total to all of them in each window. It is used by the one
// goroutine that serves discovery only.
type answerLimit struct {
	window  time.Duration
	perAddr int
	total   int
	now     func() time.Time

	start  time.Time
	count  int
	failed int
	byAddr map[string]int
}

func newAnswerLimit() *answerLimit {
	return &answerLimit{window: discoveryWindow, perAddr: discoveryPerAddr, total: discoveryTotal, now: time.Now}
}

// allow reports whether one more answer to addr may go now, and counts it.
// The map only holds addresses answered in the current window, so it stays
// at most total entries large.
func (l *answerLimit) allow(addr string) bool {
	now := l.now()
	if l.byAddr == nil || now.Sub(l.start) >= l.window || now.Before(l.start) {
		l.start, l.count, l.failed, l.byAddr = now, 0, 0, map[string]int{}
	}
	if l.count >= l.total || l.byAddr[addr] >= l.perAddr {
		return false
	}
	l.count++
	l.byAddr[addr]++
	return true
}

// first reports whether addr got exactly one answer in this window so far,
// so the log names each tablet once per window instead of once a request.
func (l *answerLimit) first(addr string) bool {
	return l.byAddr[addr] == 1
}

// sendFailed reports whether a failed answer should be logged: the first
// failure in each window, so a firewall that drops every answer is seen
// without filling the log.
func (l *answerLimit) sendFailed() bool {
	l.failed++
	return l.failed == 1
}

// answerable reports whether a request from this source gets an answer at
// all: IPv4 from a port at or above discoveryMinPort.
func answerable(from *net.UDPAddr) bool {
	return from != nil && from.IP.To4() != nil && from.Port >= discoveryMinPort
}

// discoveryAddr is where the discovery listener binds: the tablet
// listener's port, and its IPv4 address unless that is unspecified (every
// interface). nil when the tablet listener has an IPv6 address, which an
// IPv4 broadcast never reaches.
func discoveryAddr(tcp *net.TCPAddr) *net.UDPAddr {
	if tcp.IP == nil || tcp.IP.IsUnspecified() {
		return &net.UDPAddr{Port: tcp.Port}
	}
	ip := tcp.IP.To4()
	if ip == nil {
		return nil
	}
	return &net.UDPAddr{IP: ip, Port: tcp.Port}
}

// startDiscovery opens the discovery listener on the address of the tablet
// listener. When it cannot be bound the hub runs on without discovery and
// says so; tablets then need the address typed.
func (h *Hub) startDiscovery() {
	if h.cfg.NoDiscovery {
		log.Printf("discovery: off (-no-discovery); type the hub address on the tablet")
		return
	}
	addr := discoveryAddr(h.tcpLn.Addr().(*net.TCPAddr))
	if addr == nil {
		log.Printf("discovery: off, the tablet port listens on IPv6 only; type the hub address on the tablet")
		return
	}
	conn, err := net.ListenUDP("udp4", addr)
	if err != nil {
		log.Printf("discovery: cannot listen on UDP %s, so the tablet cannot find this hub by itself; type its address on the tablet: %v", addr, err)
		return
	}
	h.udp = conn
	h.wg.Add(1)
	go h.serveDiscovery(conn, newAnswerLimit())
}

// DiscoveryAddr returns the address the discovery listener is bound to, or
// nil when discovery is off or its port could not be bound.
func (h *Hub) DiscoveryAddr() net.Addr {
	if h.udp == nil {
		return nil
	}
	return h.udp.LocalAddr()
}

// serveDiscovery answers find requests until the listener closes. Anything
// that is not a well formed request of this version gets no answer, and
// nothing is logged for it, so a flood of junk does not fill the log.
func (h *Hub) serveDiscovery(conn *net.UDPConn, limit *answerLimit) {
	defer h.wg.Done()
	buf := make([]byte, discoveryReadBuf)
	for {
		n, from, err := conn.ReadFromUDP(buf)
		if errors.Is(err, net.ErrClosed) || h.ctx.Err() != nil {
			return
		}
		if err != nil {
			// A read error on UDP is about one datagram (for example an
			// ICMP error for an earlier answer); a short pause keeps a
			// persistent one from spinning.
			time.Sleep(10 * time.Millisecond)
			continue
		}
		if !answerable(from) {
			continue
		}
		req, ok := protocol.ParseFind(buf[:n])
		if !ok {
			continue
		}
		ip := from.IP.String()
		if !limit.allow(ip) {
			continue
		}
		if _, err := conn.WriteToUDP(h.discoveryAnswer(req.Nonce), from); err != nil {
			if limit.sendFailed() {
				log.Printf("discovery: answer to %s not sent (macOS may block it, see Local Network in System Settings): %v", ip, err)
			}
			continue
		}
		if limit.first(ip) {
			log.Printf("discovery: answered %s", ip)
		}
	}
}

// discoveryAnswer is the answer to a find request with this nonce.
func (h *Hub) discoveryAnswer(nonce string) []byte {
	return protocol.EncodeHubAnswer(protocol.HubAnswer{
		Nonce:       nonce,
		Fingerprint: h.identity.Fingerprint,
		Name:        h.macName,
		Port:        h.tcpLn.Addr().(*net.TCPAddr).Port,
		Pair:        h.pairing.isOpen(),
	})
}

// isOpen reports whether a pair request would be admitted now as far as
// arming goes: pairing is armed and not closed after failed tries.
func (p *pairing) isOpen() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	now := p.now()
	return p.armed(now) && !now.Before(p.closedUntil)
}
