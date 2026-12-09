package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log"
	"net"
	"time"

	"kobodraw/internal/protocol"
)

// findWait is how long the search listens for answers; the request goes
// out three times within it, as on the tablet, since UDP loses datagrams.
const findWait = 2 * time.Second

// foundHub is one hub that answered, at the source address of its answer.
type foundHub struct {
	Addr string
	protocol.HubAnswer
}

// findHubs sends the tablet's find request to `to` (a broadcast or a
// hub's own address, with the port) and collects the answers, one per
// address and certificate.
func findHubs(to string) ([]foundHub, error) {
	dst, err := net.ResolveUDPAddr("udp4", to)
	if err != nil {
		return nil, err
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{})
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	nonce := make([]byte, 8)
	rand.Read(nonce)
	n := hex.EncodeToString(nonce)
	req := protocol.EncodeFind(n)
	if err := setBroadcast(conn); err != nil {
		log.Printf("find: cannot allow broadcasts: %v", err)
	}
	start := time.Now()
	seen := map[string]bool{}
	var out []foundHub
	buf := make([]byte, protocol.MaxHubAnswer+1)
	for i := 0; i < 3; i++ {
		if _, err := conn.WriteToUDP(req, dst); err != nil {
			return nil, err
		}
		conn.SetReadDeadline(start.Add(findWait * time.Duration(i+1) / 3))
		for {
			size, from, err := conn.ReadFromUDP(buf)
			if err != nil {
				break
			}
			a, ok := protocol.ParseHubAnswer(buf[:size], n)
			key := from.IP.String() + " " + a.Fingerprint
			if !ok || seen[key] {
				continue
			}
			seen[key] = true
			out = append(out, foundHub{Addr: net.JoinHostPort(from.IP.String(), fmt.Sprint(a.Port)), HubAnswer: a})
		}
	}
	return out, nil
}

// setBroadcast lets the socket send to a broadcast address.
func setBroadcast(conn *net.UDPConn) error {
	raw, err := conn.SyscallConn()
	if err != nil {
		return err
	}
	var serr error
	err = raw.Control(func(fd uintptr) { serr = broadcastOption(fd) })
	if err != nil {
		return err
	}
	return serr
}

// printHubs runs a search and prints what answered, marking the hub this
// fake tablet is paired with when statePath holds a pairing.
func printHubs(to, statePath string) {
	hubs, err := findHubs(to)
	if err != nil {
		log.Fatal(err)
	}
	p, _ := loadPairing(statePath)
	if len(hubs) == 0 {
		fmt.Printf("no hub answered at %s\n", to)
		return
	}
	for _, h := range hubs {
		paired := "not paired"
		if h.Fingerprint == p.Fingerprint {
			paired = "paired"
		}
		fmt.Printf("%s at %s, %s, pairing open %v, certificate %s\n", h.Name, h.Addr, paired, h.Pair, h.Fingerprint)
	}
}
