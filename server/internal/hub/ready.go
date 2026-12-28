package hub

import (
	"fmt"
	"net"
	"strings"
)

// Version is set by the release build and remains dev in local builds.
var Version = "dev"

// ReadyText says in a few lines that the hub runs, and what is needed to use
// it: the live page, the address to type into the tablet and the export
// folder. kobodraw-hub config lists the rest.
func (h *Hub) ReadyText() string {
	var b strings.Builder
	fmt.Fprintln(&b, "kobo-draw hub is running, ready for connections")
	fmt.Fprintf(&b, "  live page: http://localhost:%d/\n", listenerPort(h.HTTPAddr()))
	if addrs := lanAddresses(); len(addrs) > 0 {
		fmt.Fprintf(&b, "  address: %s (port %d)\n", strings.Join(addrs, " or "), listenerPort(h.TCPAddr()))
	} else {
		fmt.Fprintln(&b, "  address: none found; is Wi-Fi on?")
	}
	if h.cfg.ExportDir != "" {
		fmt.Fprintf(&b, "  export: %s\n", h.cfg.ExportDir)
	}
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

// lanAddresses returns the IPv4 addresses a tablet can reach: those of
// interfaces that are up, without loopback, VPNs (point to point) and the
// bridges macOS makes for virtual machines.
func lanAddresses() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 ||
			strings.HasPrefix(iface.Name, "bridge") {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipn, ok := addr.(*net.IPNet)
			if ok && ipn.IP.To4() != nil {
				out = append(out, ipn.IP.String())
			}
		}
	}
	return out
}
