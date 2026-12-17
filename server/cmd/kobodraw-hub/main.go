// Command kobodraw-hub runs the Mac side of kobo-draw: it receives notes from
// paired tablets, stores them, exports them for Excalidraw and serves a live
// page on this Mac. Its subcommands pair tablets, forget them and print the
// local token.
package main

import (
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
			if err := run(os.Args[2:]); err != nil {
				fmt.Fprintln(os.Stderr, "kobodraw-hub:", err)
				os.Exit(1)
			}
			return
		}
	}
	serve(os.Args[1:])
}

// commands maps each subcommand to the function that runs it.
var commands = map[string]func(args []string) error{
	"pair":    pairCommand,
	"tablets": tabletsCommand,
	"forget":  forgetCommand,
	"token":   tokenCommand,
	"help": func([]string) error {
		fmt.Print(usage)
		return nil
	},
}

func parseServeFlags(args []string) (hub.Config, bool) {
	var cfg hub.Config
	fs := flag.NewFlagSet("kobodraw-hub", flag.ExitOnError)
	fs.Usage = func() {
		fmt.Fprint(fs.Output(), usage, "\nFlags for running the hub:\n")
		fs.PrintDefaults()
	}
	fs.StringVar(&cfg.HTTPAddr, "http", defaultHTTPAddr, "address of the page, API and WebSocket; this Mac only (localhost, 127.0.0.1 or ::1)")
	fs.StringVar(&cfg.TCPAddr, "tcp", ":8788", "address tablets connect to over TLS")
	fs.StringVar(&cfg.DataDir, "data", defaultDataDir(), "folder holding the notes, the certificate, the tokens and the paired tablets")
	fs.StringVar(&cfg.ExportDir, "export", "", "folder for exported files; empty turns export off")
	fs.StringVar(&cfg.ClipsDir, "clips", "", "folder for clips sent from the tablet (an SVG and an .excalidraw.md file each, .excalidraw with -obsidian=false); default Clips in the export folder, or ~/Downloads/Kobo clips without -export")
	fs.BoolVar(&cfg.Obsidian, "obsidian", true, "write notes and clips as name.excalidraw.md for the Obsidian Excalidraw plugin (the default; at start the hub replaces its own .excalidraw exports); -obsidian=false writes plain .excalidraw files")
	fs.BoolVar(&cfg.NoDailyLink, "no-daily-link", false, "with -obsidian, do not link a new note's file to the daily note of its creation day")
	fs.StringVar(&cfg.BookPages, "book-pages", hub.BookPagesNoted, "pages a book canvas shows: noted (the pages with notes) or all (every page of the book; slow in Obsidian for a long book)")
	fs.BoolVar(&cfg.NoDiscovery, "no-discovery", false, "do not answer the tablet's search for hubs on the network (UDP on the -tcp port number); the tablet then needs the address typed")
	open := fs.Bool("open", false, "open the live page in the default browser")
	fs.Parse(args)
	return cfg, *open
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
		addrs, _ := ifc.Addrs()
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

func serve(args []string) {
	cfg, open := parseServeFlags(args)
	h, err := hub.New(cfg)
	if err != nil {
		log.Fatal(err)
	}
	if err := h.Start(); err != nil {
		log.Fatal(err)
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
}
