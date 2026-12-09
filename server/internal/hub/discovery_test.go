package hub

import (
	"fmt"
	"net"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/protocol"
)

// findClient is a UDP socket on loopback that talks to a hub's discovery
// listener the way the tablet does.
type findClient struct {
	conn *net.UDPConn
	to   *net.UDPAddr
}

func newFindClient(t *testing.T, h *Hub) *findClient {
	t.Helper()
	addr, ok := h.DiscoveryAddr().(*net.UDPAddr)
	if !ok {
		t.Fatal("discovery is not listening")
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return &findClient{conn: conn, to: &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: addr.Port}}
}

func (c *findClient) send(t *testing.T, b []byte) {
	t.Helper()
	if _, err := c.conn.WriteToUDP(b, c.to); err != nil {
		t.Fatal(err)
	}
}

// answers reads every datagram that arrives within wait.
func (c *findClient) answers(wait time.Duration) [][]byte {
	var out [][]byte
	buf := make([]byte, 4096)
	deadline := time.Now().Add(wait)
	for {
		c.conn.SetReadDeadline(deadline)
		n, _, err := c.conn.ReadFromUDP(buf)
		if err != nil {
			return out
		}
		out = append(out, append([]byte(nil), buf[:n]...))
	}
}

// ask sends a find request and returns the one answer.
func (c *findClient) ask(t *testing.T, nonce string) protocol.HubAnswer {
	t.Helper()
	c.send(t, protocol.EncodeFind(nonce))
	got := c.answers(500 * time.Millisecond)
	if len(got) != 1 {
		t.Fatalf("got %d answers, want 1", len(got))
	}
	a, ok := protocol.ParseHubAnswer(got[0], nonce)
	if !ok {
		t.Fatalf("answer does not parse: %s", got[0])
	}
	if len(got[0]) > protocol.MaxHubAnswer {
		t.Fatalf("answer of %d bytes", len(got[0]))
	}
	return a
}

func TestDiscoveryAnswersWithFingerprintNamePortAndPairing(t *testing.T) {
	h := startHub(t)
	c := newFindClient(t, h.Hub)
	a := c.ask(t, "0123456789abcdef")
	tcpPort := h.TCPAddr().(*net.TCPAddr).Port
	if a.Fingerprint != h.Fingerprint() || a.Name != protocol.HubName(h.macName) || a.Port != tcpPort || a.Pair {
		t.Fatalf("answer %+v; want fp %s, name %q, port %d, pair false", a, h.Fingerprint(), h.macName, tcpPort)
	}
	if h.DiscoveryAddr().(*net.UDPAddr).Port != tcpPort {
		t.Fatalf("discovery on %v, tablet port %d", h.DiscoveryAddr(), tcpPort)
	}
	if _, err := h.pairing.arm(); err != nil {
		t.Fatal(err)
	}
	if a := c.ask(t, "fedcba9876543210"); !a.Pair {
		t.Fatalf("pairing armed but the answer says %+v", a)
	}
	h.pairing.mu.Lock()
	h.pairing.closedUntil = time.Now().Add(time.Minute)
	h.pairing.mu.Unlock()
	if a := c.ask(t, "fedcba9876543211"); a.Pair {
		t.Fatalf("pairing closed but the answer says %+v", a)
	}
}

func TestDiscoveryIgnoresBadRequests(t *testing.T) {
	h := startHub(t)
	c := newFindClient(t, h.Hub)
	bad := [][]byte{
		[]byte("hello"),
		[]byte(`["kobodraw_find",1]`),
		[]byte(`null`),
		[]byte(`{"t":"kobodraw_hub","v":1,"n":"0123456789abcdef"}`),
		[]byte(`{"t":"kobodraw_find","v":2,"n":"0123456789abcdef"}`),
		[]byte(`{"t":"kobodraw_find","n":"0123456789abcdef"}`),
		[]byte(`{"t":"kobodraw_find","v":1,"n":"xyz"}`),
		[]byte(`{"t":"kobodraw_find","v":1,"n":"0123456"}`),
		[]byte(`{"t":"kobodraw_find","v":1}`),
		[]byte(`{"t":"kobodraw_find","v":1,"n":"0123456789abcdef","pad":"` + strings.Repeat("x", 300) + `"}`),
	}
	for _, b := range bad {
		c.send(t, b)
	}
	if got := c.answers(300 * time.Millisecond); len(got) != 0 {
		t.Fatalf("bad requests got answers: %q", got)
	}
	// The listener is still there for a good one.
	c.ask(t, "0123456789abcdef")
}

func TestDiscoveryRateLimitsAnswersToOneAddress(t *testing.T) {
	h := startHub(t)
	c := newFindClient(t, h.Hub)
	for i := 0; i < discoveryPerAddr+8; i++ {
		c.send(t, protocol.EncodeFind(fmt.Sprintf("%016x", i)))
	}
	if got := c.answers(500 * time.Millisecond); len(got) != discoveryPerAddr {
		t.Fatalf("got %d answers, want %d", len(got), discoveryPerAddr)
	}
}

func TestAnswerLimitPerAddressTotalAndWindow(t *testing.T) {
	now := time.Unix(1000, 0)
	l := &answerLimit{window: 10 * time.Second, perAddr: 2, total: 3, now: func() time.Time { return now }}
	if !l.allow("a") || !l.first("a") || !l.allow("a") || l.first("a") {
		t.Fatal("two answers to a, the first one first")
	}
	if l.allow("a") {
		t.Fatal("a third answer to a in the window")
	}
	if !l.allow("b") {
		t.Fatal("b refused before the total")
	}
	if l.allow("c") {
		t.Fatal("c answered beyond the total")
	}
	now = now.Add(10 * time.Second)
	if !l.allow("a") || !l.allow("c") {
		t.Fatal("a new window refuses")
	}
	if len(l.byAddr) != 2 {
		t.Fatalf("the window keeps %d addresses", len(l.byAddr))
	}
	if !l.sendFailed() || l.sendFailed() {
		t.Fatal("a failed answer is logged once per window")
	}
	now = now.Add(10 * time.Second)
	l.allow("a")
	if !l.sendFailed() {
		t.Fatal("a new window logs a failed answer again")
	}
}

func TestDiscoveryAnswersOnlyEphemeralIPv4Sources(t *testing.T) {
	cases := []struct {
		addr *net.UDPAddr
		want bool
	}{
		{&net.UDPAddr{IP: net.IPv4(192, 168, 1, 7), Port: 40000}, true},
		{&net.UDPAddr{IP: net.IPv4(192, 168, 1, 7), Port: 1024}, true},
		{&net.UDPAddr{IP: net.IPv4(192, 168, 1, 7), Port: 53}, false},
		{&net.UDPAddr{IP: net.IPv4(192, 168, 1, 7), Port: 0}, false},
		{&net.UDPAddr{IP: net.ParseIP("fe80::1"), Port: 40000}, false},
		{nil, false},
	}
	for _, c := range cases {
		if got := answerable(c.addr); got != c.want {
			t.Errorf("answerable(%v) = %v", c.addr, got)
		}
	}
}

func TestHubStartsWithoutDiscoveryWhenTheUDPPortIsTaken(t *testing.T) {
	// Take a UDP port, then run the hub with that number as its tablet
	// port. A TCP port of the same number may be taken by someone else;
	// try a few.
	for try := 0; try < 5; try++ {
		taken, err := net.ListenUDP("udp4", &net.UDPAddr{})
		if err != nil {
			t.Fatal(err)
		}
		port := taken.LocalAddr().(*net.UDPAddr).Port
		h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: fmt.Sprintf("127.0.0.1:%d", port), DataDir: t.TempDir()})
		if err != nil {
			taken.Close()
			t.Fatal(err)
		}
		if err := h.Start(); err != nil {
			taken.Close()
			continue
		}
		if h.DiscoveryAddr() != nil {
			t.Errorf("discovery listening on %v although the port is taken", h.DiscoveryAddr())
		}
		if err := h.Close(); err != nil {
			t.Error(err)
		}
		taken.Close()
		return
	}
	t.Skip("no free TCP port of the same number as a free UDP port")
}

func TestNoDiscoveryLeavesTheUDPPortClosed(t *testing.T) {
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir(), NoDiscovery: true})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	defer h.Close()
	if h.DiscoveryAddr() != nil {
		t.Fatalf("discovery listening on %v with NoDiscovery", h.DiscoveryAddr())
	}
	// Nothing answers on the tablet port number.
	port := h.TCPAddr().(*net.TCPAddr).Port
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	c := &findClient{conn: conn, to: &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port}}
	c.send(t, protocol.EncodeFind("0123456789abcdef"))
	if got := c.answers(300 * time.Millisecond); len(got) != 0 {
		t.Fatalf("answers with discovery off: %q", got)
	}
}

func TestDiscoveryStopsWithTheHub(t *testing.T) {
	h, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	addr := h.DiscoveryAddr().(*net.UDPAddr)
	if err := h.Close(); err != nil {
		t.Fatal(err)
	}
	// The port is free again.
	again, err := net.ListenUDP("udp4", &net.UDPAddr{Port: addr.Port})
	if err != nil {
		t.Fatalf("UDP port %d still taken after Close: %v", addr.Port, err)
	}
	again.Close()
}

func TestDiscoveryBindsToTheTabletListenersAddress(t *testing.T) {
	cases := []struct {
		tcp  *net.TCPAddr
		want net.IP
	}{
		{&net.TCPAddr{Port: 8788}, nil},
		{&net.TCPAddr{IP: net.IPv4zero, Port: 8788}, nil},
		{&net.TCPAddr{IP: net.IPv6unspecified, Port: 8788}, nil},
		{&net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 8788}, net.IPv4(127, 0, 0, 1)},
		{&net.TCPAddr{IP: net.IPv4(192, 168, 1, 20), Port: 8788}, net.IPv4(192, 168, 1, 20)},
	}
	for _, c := range cases {
		got := discoveryAddr(c.tcp)
		if got == nil || got.Port != 8788 || (c.want == nil) != (got.IP == nil) || (c.want != nil && !c.want.Equal(got.IP)) {
			t.Errorf("discoveryAddr(%v) = %v, want IP %v", c.tcp, got, c.want)
		}
	}
	if got := discoveryAddr(&net.TCPAddr{IP: net.ParseIP("::1"), Port: 8788}); got != nil {
		t.Errorf("an IPv6 tablet listener gives discovery on %v", got)
	}
}

// lanIPv4 is an IPv4 address of this machine that is not loopback, or nil.
func lanIPv4() net.IP {
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return nil
	}
	for _, a := range addrs {
		if ipn, ok := a.(*net.IPNet); ok && ipn.IP.To4() != nil && !ipn.IP.IsLoopback() {
			return ipn.IP.To4()
		}
	}
	return nil
}

func TestDiscoveryOnALoopbackTabletPortDoesNotAnswerTheNetwork(t *testing.T) {
	h := startHub(t)
	addr := h.DiscoveryAddr().(*net.UDPAddr)
	if !addr.IP.Equal(net.IPv4(127, 0, 0, 1)) {
		t.Fatalf("discovery on %v with the tablet port on 127.0.0.1", addr)
	}
	lan := lanIPv4()
	if lan == nil {
		t.Skip("no LAN address to send from")
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: lan})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	c := &findClient{conn: conn, to: &net.UDPAddr{IP: lan, Port: addr.Port}}
	c.send(t, protocol.EncodeFind("0123456789abcdef"))
	if got := c.answers(300 * time.Millisecond); len(got) != 0 {
		t.Fatalf("answered on the LAN address: %q", got)
	}
}
