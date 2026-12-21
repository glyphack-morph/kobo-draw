// Command kobodraw-hub runs the Mac side of kobo-draw: it receives notes from
// paired tablets, stores them, exports them for Excalidraw and serves a live
// page on this Mac. Its subcommands manage saved options, show resolved
// settings and manage paired tablets and the local token.
package main

import (
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"syscall"

	"kobodraw/internal/hub"
)

const usage = `Usage:
  kobodraw-hub [flags]                 run the hub
  kobodraw-hub run [flags]             run the hub
  kobodraw-hub config [<option> [value] | -unset <option>]
  kobodraw-hub info -json [run flags]  print resolved options as JSON
  kobodraw-hub pair [flags]            open pairing for 3 minutes, then type the code a tablet shows
  kobodraw-hub tablets [flags]         list the paired tablets
  kobodraw-hub forget [flags] <name>   forget a paired tablet, by name or id
  kobodraw-hub token [-new] [flags]    print the local token, or make a new one

Run a command with -h to see its flags.
`

// defaultHTTPAddr is where the hub serves the live page, the API and the
// WebSocket unless -http says otherwise.
const defaultHTTPAddr = "localhost:8787"

func defaultDataDir() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return "kobo-draw-data"
	}
	return filepath.Join(home, "Library", "Application Support", "kobo-draw")
}

func main() {
	log.SetFlags(log.LstdFlags)
	if len(os.Args) > 1 {
		if run, ok := commands[os.Args[1]]; ok {
			if err := run(os.Args[2:]); err != nil && !errors.Is(err, flag.ErrHelp) {
				fmt.Fprintln(os.Stderr, "kobodraw-hub:", err)
				os.Exit(1)
			}
			return
		}
	}
	if err := serve(os.Args[1:]); err != nil && !errors.Is(err, flag.ErrHelp) {
		fmt.Fprintln(os.Stderr, "kobodraw-hub:", err)
		os.Exit(1)
	}
}

// commands maps each subcommand to the function that runs it.
var commands = map[string]func(args []string) error{
	"run":     serve,
	"config":  configCommand,
	"info":    infoCommand,
	"pair":    pairCommand,
	"tablets": tabletsCommand,
	"forget":  forgetCommand,
	"token":   tokenCommand,
	"help": func([]string) error {
		fmt.Print(usage)
		return nil
	},
}

// lanAddrs returns the IPv4 addresses of network interfaces that are up and
// not loopback.
func lanAddrs() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []string
	for _, ifc := range ifaces {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := ifc.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			ipn, ok := a.(*net.IPNet)
			if ok && ipn.IP.To4() != nil {
				out = append(out, fmt.Sprintf("%s (%s)", ipn.IP, ifc.Name))
			}
		}
	}
	return out
}

func port(addr net.Addr) int {
	if t, ok := addr.(*net.TCPAddr); ok {
		return t.Port
	}
	return 0
}

func printAddresses(h *hub.Hub) {
	tcp, http := port(h.TCPAddr()), port(h.HTTPAddr())
	fmt.Printf("kobo-draw hub running\n")
	fmt.Printf("  live page: http://localhost:%d/ (kobodraw-hub token prints its key)\n", http)
	fmt.Printf("  type one of these into the tablet as the hub address, port %d:\n", tcp)
	addrs := lanAddrs()
	if len(addrs) == 0 {
		fmt.Println("    no LAN IPv4 address found; is Wi-Fi on?")
	}
	for _, a := range addrs {
		fmt.Printf("    %s\n", a)
	}
	if d, ok := h.DiscoveryAddr().(*net.UDPAddr); ok {
		fmt.Printf("  or let the tablet find this Mac by itself: it asks the network when the address stops answering,\n")
		fmt.Printf("    and Hub address > Find the Mac on this network lists the hubs it hears (UDP port %d)\n", d.Port)
	}
	fmt.Printf("  certificate fingerprint: %s\n", h.Fingerprint())
	fmt.Printf("  pair a tablet: run kobodraw-hub pair (or pick Pair a tablet in the Hammerspoon chooser), tap Pair with Mac on it, then type its code\n")
}

// openLivePage opens the live page with its key in the default browser.
func openLivePage(h *hub.Hub) {
	path, err := h.LivePageOpener()
	if err != nil {
		log.Printf("open browser: %v", err)
		return
	}
	if err := exec.Command("open", path).Start(); err != nil {
		log.Printf("open browser: %v", err)
	}
}

func serve(args []string) error {
	open := false
	cfg, _, rest, err := resolveWith(args, func(fs *flag.FlagSet) {
		fs.BoolVar(&open, "open", false, "open the live page in the default browser")
	})
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return fmt.Errorf("unexpected argument %q", rest[0])
	}
	h, err := hub.New(cfg)
	if err != nil {
		return err
	}
	if err := h.Start(); err != nil {
		return err
	}
	printAddresses(h)
	log.Printf("data: %s", cfg.DataDir)
	format, clips := "plain .excalidraw files", "SVG and .excalidraw"
	if cfg.Obsidian {
		format, clips = "Obsidian format, .excalidraw.md", "SVG and .excalidraw.md"
	}
	if cfg.ExportDir != "" {
		log.Printf("export: %s (%s, book canvases show %s pages)", cfg.ExportDir, format, cfg.BookPages)
	}
	log.Printf("clips: %s (%s)", h.ClipsDir(), clips)
	if open {
		openLivePage(h)
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM)
	<-stop
	log.Printf("shutting down")
	if err := h.Close(); err != nil {
		log.Printf("close: %v", err)
	}
	return nil
}
