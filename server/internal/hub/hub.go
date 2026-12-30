// Package hub runs the Mac side server: a TLS listener for the tablet, an
// HTTP API and live page on this Mac only, a WebSocket feed for viewers, and
// a debounced exporter.
package hub

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// tokenCheckEvery is how often the hub looks for a new local token file.
const tokenCheckEvery = 2 * time.Second

// Config holds the hub settings.
type Config struct {
	// HTTPAddr is the address of the page, API and WebSocket. Its host
	// must be localhost, 127.0.0.1 or ::1; localhost listens on both
	// 127.0.0.1 and ::1.
	HTTPAddr string
	// TCPAddr is the address tablets connect to over TLS.
	TCPAddr   string
	DataDir   string
	ExportDir string
	// ReportsDir is where reports received from tablets are saved. Empty
	// means <DataDir>/reports.
	ReportsDir string
	// ClipsDir is the folder clips sent from the tablet are saved in.
	// Empty means DefaultClipsDir(ExportDir).
	ClipsDir string
	// Obsidian writes notes and clips as .excalidraw.md files for the
	// Obsidian Excalidraw plugin.
	Obsidian bool
	// NoDailyLink leaves out the link to the daily note that a new
	// Obsidian file gets as the first line of its back of the note.
	NoDailyLink bool
	// BookPages says which pages a book canvas shows: BookPagesNoted (the
	// default when empty), the pages with notes, or BookPagesAll.
	BookPages string
	// Quiet is how long a note must stay unchanged before it is saved and
	// exported. Zero means one second.
	Quiet time.Duration
	// MaxWait is the longest a changed note waits to be saved and exported
	// while it keeps changing. Zero means ten seconds.
	MaxWait time.Duration
	// NoDiscovery turns off the UDP listener that answers the tablet's
	// search for hubs on its network (discovery.go).
	NoDiscovery bool
}

// Hub is the running server. All note changes and viewer broadcasts happen
// under mu so viewers see events in the order they were applied.
type Hub struct {
	cfg      Config
	store    *store.Store
	exporter *exporter
	saver    *debouncer
	// flusher saves a note changed on the Mac at once (see applyMacEdit).
	flusher *flusher
	bg      *backgrounds
	files   *fileStore

	identity   auth.Identity
	tlsConfig  *tls.Config
	localToken *auth.LocalToken
	tablets    *auth.Tablets
	limiter    *auth.Limiter
	pairing    *pairing
	// pending holds one slot per tablet connection that has not sent its
	// first line yet.
	pending chan struct{}
	// macName is the name the hub gives itself when a tablet pairs.
	macName string

	// exportMu keeps the export of a note (persist) and the reading of a
	// changed export file (readExport) apart. Without it persist could
	// take the note just before readExport applied an edit from the file
	// and recorded the file as read, and then write over that edit.
	exportMu sync.Mutex
	// retries holds the notes whose save or export failed, until it
	// works (see persist).
	retryMu sync.Mutex
	retries map[string]*retry

	mu     sync.Mutex
	active string
	// hover says whether the device should stream hover positions. It
	// starts on.
	hover bool
	// screen is the last screen size a device reported; zero until then.
	screen  protocol.Screen
	devices map[*deviceConn]bool
	viewers map[*viewer]bool

	// reportsMu makes picking a free report file name and writing it one
	// step.
	reportsMu sync.Mutex
	// clipsDir is the folder clips are saved in; clipsMu makes picking
	// free clip file names and writing them one step.
	clipsDir string
	clipsMu  sync.Mutex

	// lock is the lock on the data folder (lock.go), held from New to
	// Close.
	lock *os.File

	tcpLn net.Listener
	// udp is the discovery listener, nil when discovery is off.
	udp     *net.UDPConn
	httpLns []net.Listener
	httpSrv *http.Server
	wg      sync.WaitGroup
	ctx     context.Context
	cancel  context.CancelFunc
}

// New locks the data folder, opens the store and prepares the hub. Call
// Start to listen. It fails while another hub holds the data folder.
func New(cfg Config) (*Hub, error) {
	if cfg.ReportsDir == "" {
		cfg.ReportsDir = filepath.Join(cfg.DataDir, reportsDir)
	}
	if cfg.Quiet == 0 {
		cfg.Quiet = time.Second
	}
	if cfg.MaxWait == 0 {
		cfg.MaxWait = 10 * time.Second
	}
	switch cfg.BookPages {
	case "":
		cfg.BookPages = BookPagesNoted
	case BookPagesNoted, BookPagesAll:
	default:
		return nil, fmt.Errorf("-book-pages %q: use %s or %s", cfg.BookPages, BookPagesNoted, BookPagesAll)
	}
	if err := privateDir(cfg.DataDir); err != nil {
		return nil, err
	}
	lock, err := lockData(cfg.DataDir)
	if err != nil {
		return nil, err
	}
	h, err := open(cfg, lock)
	if err != nil {
		lock.Close()
	}
	return h, err
}

// open is New once the data folder is locked.
func open(cfg Config, lock *os.File) (*Hub, error) {
	st, err := store.Open(cfg.DataDir)
	if err != nil {
		return nil, err
	}
	bg, err := openBackgrounds(filepath.Join(cfg.DataDir, "backgrounds"))
	if err != nil {
		return nil, err
	}
	files, err := openFiles(filepath.Join(cfg.DataDir, "files"))
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	h := &Hub{cfg: cfg, store: st, bg: bg, files: files, lock: lock, hover: true, devices: map[*deviceConn]bool{}, viewers: map[*viewer]bool{}, retries: map[string]*retry{},
		limiter: auth.NewLimiter(), pending: make(chan struct{}, maxPending), macName: macName(), ctx: ctx, cancel: cancel}
	if err := h.openSecrets(); err != nil {
		cancel()
		return nil, err
	}
	h.clipsDir = cfg.ClipsDir
	if h.clipsDir == "" {
		h.clipsDir = DefaultClipsDir(cfg.ExportDir)
	}
	h.pairing = newPairing(h)
	h.saver = newDebouncer(cfg.Quiet, cfg.MaxWait, h.persist)
	// A save that fails here is tried again, and logged, by persist: the
	// note stays unsaved in the store.
	h.flusher = newFlusher(func(id string) { h.store.Save(id) })
	if cfg.ExportDir == "" {
		return h, nil
	}
	if h.exporter, err = newExporter(cfg.ExportDir, cfg.Obsidian, files); err != nil {
		cancel()
		return nil, err
	}
	h.exporter.dailyLink = !cfg.NoDailyLink
	h.exporter.allPages = cfg.BookPages == BookPagesAll
	if err := h.exporter.loadState(filepath.Join(cfg.DataDir, "exported")); err != nil {
		log.Printf("export: %v", err)
	}
	h.exporter.Reserve(h.allNotes())
	return h, nil
}

// privateDir creates the data folder and makes it readable only by the
// user, also when it already existed with wider permissions. It holds the
// certificate key, the tokens, the notes and the screen pictures.
func privateDir(dir string) error {
	if err := os.MkdirAll(dir, store.PrivateDir); err != nil {
		return fmt.Errorf("create data dir: %w", err)
	}
	info, err := os.Stat(dir)
	if err != nil {
		return fmt.Errorf("data dir: %w", err)
	}
	if info.Mode().Perm() == store.PrivateDir {
		return nil
	}
	log.Printf("data dir %s was mode %o, making it readable by you only", dir, info.Mode().Perm())
	if err := os.Chmod(dir, store.PrivateDir); err != nil {
		return fmt.Errorf("data dir: %w", err)
	}
	return nil
}

// openSecrets loads the certificate, the local token and the paired
// tablets list from the data folder, making the first two on first use.
func (h *Hub) openSecrets() error {
	var err error
	if h.identity, err = auth.LoadIdentity(h.cfg.DataDir); err != nil {
		return err
	}
	h.tlsConfig = &tls.Config{Certificates: []tls.Certificate{h.identity.Cert}, MinVersion: tls.VersionTLS12}
	if h.localToken, err = auth.OpenLocalToken(h.cfg.DataDir); err != nil {
		return err
	}
	h.tablets, err = auth.OpenTablets(h.cfg.DataDir)
	return err
}

// macName is the computer name shown in System Settings, or the host name
// when that is not available.
func macName() string {
	if out, err := exec.Command("scutil", "--get", "ComputerName").Output(); err == nil {
		if name := strings.TrimSpace(string(out)); name != "" {
			return name
		}
	}
	host, err := os.Hostname()
	if err != nil {
		return "Mac"
	}
	return strings.TrimSuffix(host, ".local")
}

// Fingerprint is the SHA-256 of the hub's certificate that tablets pin.
func (h *Hub) Fingerprint() string { return h.identity.Fingerprint }

// ClipsDir returns the folder clips are saved in.
func (h *Hub) ClipsDir() string { return h.clipsDir }

// LocalToken is the token local clients send to the HTTP port.
func (h *Hub) LocalToken() string { return h.localToken.Value() }

// LivePageOpener writes a small page into the data folder, readable only by
// the user, that sends the browser on to the live page with the local token.
// Opening that file keeps the token out of process arguments, which other
// accounts can see.
func (h *Hub) LivePageOpener() (string, error) {
	port := h.HTTPAddr().(*net.TCPAddr).Port
	url := fmt.Sprintf("http://localhost:%d/#t=%s", port, h.LocalToken())
	page := fmt.Sprintf("<!doctype html><meta charset=\"utf-8\"><title>kobo-draw</title><script>location.replace(%q)</script>\n", url)
	path := filepath.Join(h.cfg.DataDir, "open-live-page.html")
	if err := store.WriteFileMode(path, []byte(page), store.PrivateFile); err != nil {
		return "", err
	}
	return path, nil
}

func (h *Hub) allNotes() []*note.Note {
	var out []*note.Note
	for _, s := range h.store.List() {
		if n, ok := h.store.Get(s.ID); ok {
			out = append(out, n)
		}
	}
	return out
}

// Start opens the tablet and HTTP listeners and serves in the background.
// A hub that cannot start lets go of the data folder; do not use it
// further.
func (h *Hub) Start() error {
	var err error
	if h.httpLns, err = listenLocal(h.cfg.HTTPAddr); err != nil {
		h.lock.Close()
		return err
	}
	if h.tcpLn, err = net.Listen("tcp", h.cfg.TCPAddr); err != nil {
		closeAll(h.httpLns)
		h.lock.Close()
		return fmt.Errorf("listen tcp: %w", err)
	}
	// Only a hub that could start takes over the export folder. Edits
	// made in export files while the hub was off come in before it
	// writes any. Files a run before could not write are written soon
	// after.
	if h.exporter != nil {
		for _, c := range h.exporter.changed(true) {
			h.readExport(c)
		}
		h.exportMu.Lock()
		h.exporter.ReplacePlainFiles(h.allNotes(), func(c fileChange, keep bool) (*note.Note, bool) {
			ok := h.takeEdits(c, keep)
			n, _ := h.store.Get(c.id)
			return n, ok
		})
		h.exportMu.Unlock()
		for _, n := range h.allNotes() {
			switch id := bookFile(n); {
			case id != "":
				// Rebuilt at every start; written only when it changed.
				if !h.exporter.deleted(id) {
					h.saver.Touch(id)
				}
			case h.exporter.fellBehind(n):
				h.saver.Touch(n.ID())
			}
		}
	}
	h.startDiscovery()
	h.httpSrv = &http.Server{Handler: h.guard(h.routes()), ReadHeaderTimeout: 10 * time.Second}
	h.wg.Add(2 + len(h.httpLns))
	go h.acceptTablets()
	go h.watchFiles()
	if h.exporter != nil {
		h.wg.Add(2)
		go h.watchExports()
		go func() {
			defer h.wg.Done()
			if _, err := h.exporter.CleanPictures(h.ctx); err != nil {
				log.Printf("export: %v", err)
			}
		}()
	}
	for _, ln := range h.httpLns {
		go func() {
			defer h.wg.Done()
			if err := h.httpSrv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Printf("http: %v", err)
			}
		}()
	}
	return nil
}

// listenLocal listens on a loopback address. localhost listens on
// 127.0.0.1 and, when the Mac has IPv6, on ::1 with the same port. Any
// other host is refused, so the port is never reachable from the network.
func listenLocal(addr string) ([]net.Listener, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, fmt.Errorf("http address %q: %w", addr, err)
	}
	if host != "localhost" {
		ip := net.ParseIP(host)
		if ip == nil || !ip.IsLoopback() {
			return nil, fmt.Errorf("http address %q: the page and API listen on this Mac only; use localhost:%s", addr, port)
		}
		ln, err := net.Listen("tcp", addr)
		if err != nil {
			return nil, fmt.Errorf("listen http: %w", err)
		}
		return []net.Listener{ln}, nil
	}
	v4, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", port))
	if err != nil {
		return nil, fmt.Errorf("listen http: %w", err)
	}
	actual := fmt.Sprint(v4.Addr().(*net.TCPAddr).Port)
	v6, err := net.Listen("tcp", net.JoinHostPort("::1", actual))
	if errors.Is(err, syscall.EADDRINUSE) {
		v4.Close()
		return nil, fmt.Errorf("listen http: [::1]:%s is taken by another program, which would get the live page and its key; stop it or use -http 127.0.0.1:%s", actual, actual)
	}
	if err != nil {
		log.Printf("http: not listening on [::1]:%s, this Mac has no IPv6 loopback: %v", actual, err)
		return []net.Listener{v4}, nil
	}
	return []net.Listener{v4, v6}, nil
}

func closeAll(lns []net.Listener) {
	for _, ln := range lns {
		ln.Close()
	}
}

// watchFiles reads the local token and the paired tablets list again every
// few seconds. A new token disconnects every viewer, so each one has to log
// in again with it. A tablet removed from the list, for example by
// kobodraw-hub forget while the API was not reachable, loses its
// connections.
func (h *Hub) watchFiles() {
	defer h.wg.Done()
	tick := time.NewTicker(tokenCheckEvery)
	defer tick.Stop()
	for {
		select {
		case <-h.ctx.Done():
			return
		case <-tick.C:
		}
		h.reloadLocalToken()
		h.dropUnpaired()
	}
}

func (h *Hub) reloadLocalToken() {
	changed, err := h.localToken.Reload()
	if err != nil {
		log.Printf("local token: %v", err)
		return
	}
	if changed {
		log.Printf("local token changed, closing every viewer")
		h.closeViewers()
	}
}

// TCPAddr returns the address the tablet listener is bound to.
func (h *Hub) TCPAddr() net.Addr { return h.tcpLn.Addr() }

// HTTPAddr returns the address the HTTP server is bound to, 127.0.0.1 when
// it listens on more than one.
func (h *Hub) HTTPAddr() net.Addr { return h.httpLns[0].Addr() }

// Close stops the listeners, disconnects everyone, writes pending changes
// and lets go of the data folder.
func (h *Hub) Close() error {
	h.cancel()
	h.tcpLn.Close()
	if h.udp != nil {
		h.udp.Close()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	err := h.httpSrv.Shutdown(ctx)
	h.closeViewers()
	h.wg.Wait()
	h.flusher.Wait()
	h.retryMu.Lock()
	for id, r := range h.retries {
		r.timer.Stop()
		h.saver.Touch(id)
	}
	h.retryMu.Unlock()
	h.saver.Flush()
	h.lock.Close()
	return err
}

// retry is a note whose save or export failed: how often in a row, the
// timer of the next try, and the cause of the failure last logged and
// when.
type retry struct {
	tries  int
	timer  *time.Timer
	logged string
	at     time.Time
}

// relogAfter is how long a failure that keeps its cause waits before it
// is logged again.
const relogAfter = time.Hour

// report says whether the failure err at now goes to the log: the first,
// one with another cause than the one last logged, and the same cause
// again relogAfter after it was logged. The cause is how the error begins
// (save or export, and the note) and the error at the bottom of its
// chain, like permission denied, without the temporary file in between,
// which differs on every try.
func (r *retry) report(err error, now time.Time) bool {
	root := err
	for u := errors.Unwrap(root); u != nil; u = errors.Unwrap(root) {
		root = u
	}
	op, _, _ := strings.Cut(err.Error(), ":")
	cause := op + ": " + root.Error()
	if cause == r.logged && now.Sub(r.at) < relogAfter {
		return false
	}
	r.logged, r.at = cause, now
	return true
}

// persist saves and exports a note (see save). When that fails it is
// tried again after Quiet, and twice as long after each failure that
// follows, up to a minute, until it works or the hub stops. Close tries
// once more. A failure is logged when its cause changes, once an hour
// while it stays, and at the last try when the hub stops; the log says
// when it works again. The export never writes over a file changed
// meanwhile: the hub reads that first.
func (h *Hub) persist(id string) {
	err := h.save(id)
	h.retryMu.Lock()
	defer h.retryMu.Unlock()
	r := h.retries[id]
	if r != nil {
		r.timer.Stop()
	}
	if err == nil {
		if r != nil {
			log.Printf("saving and exporting %s works again after %d failed tries", id, r.tries)
		}
		delete(h.retries, id)
		return
	}
	if r == nil {
		r = &retry{}
		h.retries[id] = r
	}
	r.tries++
	if r.report(err, time.Now()) || h.ctx.Err() != nil {
		log.Printf("%v (try %d)", err, r.tries)
	}
	if h.ctx.Err() != nil {
		delete(h.retries, id)
		return
	}
	r.timer = time.AfterFunc(min(h.cfg.Quiet<<min(r.tries-1, 16), time.Minute), func() {
		h.retryMu.Lock()
		defer h.retryMu.Unlock()
		if h.ctx.Err() == nil {
			h.saver.Touch(id)
		}
	})
}

// save saves a note to disk when it is not there yet, deletes old
// pictures no element shows any more and writes its export file. An
// export file the user changed is read first (watchExports), which then
// exports the note again when it still holds more than the file; until
// then the export is left out without an error.
func (h *Hub) save(id string) error {
	h.exportMu.Lock()
	defer h.exportMu.Unlock()
	if h.exporter != nil && h.exporter.deleted(id) {
		// Renamed just now, before takeDeletions looked for it: without
		// this a second file would appear under the old name.
		if _, err := h.follow(id); err != nil {
			log.Printf("export: not looking for the renamed file of %s: %v", id, err)
		}
	}
	if !h.store.Has(id) && strings.HasPrefix(id, canvasPrefix) && h.exporter != nil {
		return h.saveCanvas(id)
	}
	if _, err := h.store.Save(id); err != nil {
		return fmt.Errorf("save %s: %w", id, err)
	}
	// After the export, which copies the pictures of the note as it
	// takes it.
	defer h.pruneFiles(id)
	n, ok := h.store.Get(id)
	if !ok || h.exporter == nil {
		return nil
	}
	if n.Kobodraw.Updated == 0 {
		// Only strokes came so far (placeholder). The note itself, which
		// says its name and whether it belongs in a book's file, follows
		// once the pen is away, and is exported then.
		return nil
	}
	if id := bookFile(n); id != "" {
		// A book's note shows in its book's canvas only, after the quiet
		// time, so a burst of changes on many pages costs one write.
		h.saver.Touch(id)
		return nil
	}
	path, err := h.exporter.Export(n)
	if errors.Is(err, errUpToDate) || errors.Is(err, errUnread) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("export %s: %w", id, err)
	}
	log.Printf("exported %s", path)
	return nil
}

// status is the body of GET /api/status.
type status struct {
	Proto           int     `json:"proto"`
	Active          *string `json:"active"`
	DeviceConnected bool    `json:"device_connected"`
	Viewers         int     `json:"viewers"`
	Hover           bool    `json:"hover"`
	Ready           string  `json:"ready"`
	Version         string  `json:"version"`
	Export          string  `json:"export"`
}

func (h *Hub) status() status {
	// The ready text looks up the network addresses: before the lock, so
	// it never holds up the tablets.
	ready := h.ReadyText()
	h.mu.Lock()
	defer h.mu.Unlock()
	s := status{Proto: protocol.Proto, DeviceConnected: len(h.devices) > 0,
		Viewers: len(h.viewers), Hover: h.hover, Ready: ready,
		Version: Version, Export: h.cfg.ExportDir}
	if h.active != "" {
		a := h.active
		s.Active = &a
	}
	return s
}
