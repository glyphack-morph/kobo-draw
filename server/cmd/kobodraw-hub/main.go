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
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"syscall"

	"kobodraw/internal/hub"
)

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
				if os.Args[1] == "status" && errors.Is(err, errHubDown) {
					os.Exit(1)
				}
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
	"clean":   cleanCommand,
	"token":   tokenCommand,
	"status":  statusCommand,
	"reports": reportsCommand,
	"help":    helpCommand,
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
	cfg, _, rest, err := resolveFor(args, "run", func(fs *flag.FlagSet) {
		fs.BoolVar(&open, "open", false, "open the live page in the default browser")
	})
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return fmt.Errorf("unexpected argument %q", rest[0])
	}
	if self, err := os.Executable(); err == nil {
		cfg.Reader = filepath.Join(filepath.Dir(self), "kobodraw-reader") // installed beside the hub, or not
	}
	h, err := hub.New(cfg)
	if err != nil {
		return err
	}
	if err := h.Start(); err != nil {
		return err
	}
	fmt.Print(h.ReadyText())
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
