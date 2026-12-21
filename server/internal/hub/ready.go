package hub

import (
	"fmt"
	"net"
	"strings"
)

// Version is set by the release build and remains dev in local builds.
var Version = "dev"

// ReadyText describes the running hub and the addresses the tablet can use.
func (h *Hub) ReadyText() string {
	tcp, http := listenerPort(h.TCPAddr()), listenerPort(h.HTTPAddr())
	var b strings.Builder
	fmt.Fprintln(&b, "kobo-draw hub running")
	fmt.Fprintf(&b, "  live page: http://localhost:%d/ (kobodraw-hub token prints its key)\n", http)
	fmt.Fprintf(&b, "  type one of these into the tablet as the hub address, port %d:\n", tcp)
	addrs := lanAddresses()
	if len(addrs) == 0 {
		fmt.Fprintln(&b, "    no LAN IPv4 address found; is Wi-Fi on?")
	}
	for _, addr := range addrs {
		fmt.Fprintf(&b, "    %s\n", addr)
	}
	if d, ok := h.DiscoveryAddr().(*net.UDPAddr); ok {
		fmt.Fprintln(&b, "  or let the tablet find this Mac by itself: it asks the network when the address stops answering,")
		fmt.Fprintf(&b, "    and Hub address > Find the Mac on this network lists the hubs it hears (UDP port %d)\n", d.Port)
	}
	fmt.Fprintf(&b, "  certificate fingerprint: %s\n", h.Fingerprint())
	fmt.Fprintf(&b, "  data: %s\n", h.cfg.DataDir)
	format, clips := "plain .excalidraw files", "SVG and .excalidraw"
	if h.cfg.Obsidian {
		format, clips = "Obsidian format, .excalidraw.md", "SVG and .excalidraw.md"
	}
	if h.cfg.ExportDir != "" {
		fmt.Fprintf(&b, "  export: %s (%s, book canvases show %s pages)\n", h.cfg.ExportDir, format, h.cfg.BookPages)
	}
	fmt.Fprintf(&b, "  clips: %s (%s)\n", h.ClipsDir(), clips)
	fmt.Fprintln(&b, "  pair a tablet: run kobodraw-hub pair, tap Pair with Mac on it, then type its code")
	return b.String()
}

// listenerPort returns the TCP port of an address, or zero when it is not a
// TCP address.
func listenerPort(addr net.Addr) int {
	if tcp, ok := addr.(*net.TCPAddr); ok {
		return tcp.Port
	}
	return 0
}

// lanAddresses returns IPv4 addresses of interfaces that are up and not
// loopback.
func lanAddresses() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipn, ok := addr.(*net.IPNet)
			if ok && ipn.IP.To4() != nil {
				out = append(out, fmt.Sprintf("%s (%s)", ipn.IP, iface.Name))
			}
		}
	}
	return out
}
