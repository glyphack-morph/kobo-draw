// Package hub runs the Mac side server: a TLS listener for the tablet, an
// HTTP API and live page on this Mac only, a WebSocket feed for viewers, and
// a debounced exporter.
package hub

import (
	"cmp"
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
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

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
	// Quiet is how long a note must stay unchanged before it is saved, and
	// the time between two looks at files that changed (watcher). Zero means
	// one second.
	Quiet time.Duration
	// MaxWait is the longest a changed note waits to be saved while it keeps
	// changing. Zero means ten seconds.
	MaxWait time.Duration
	// FileQuiet and FileMaxWait are the same for the export file of notes
	// that were saved. Zero means Quiet and MaxWait when those are set, else
	// five and thirty seconds.
	FileQuiet, FileMaxWait time.Duration
	// Reader is the program that reads handwriting for the Obsidian files
	// (words.go). When it is not there none is read, and with NoHandwriting
	// neither; the words read before leave the files.
	Reader        string
	NoHandwriting bool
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
	// saver saves changed notes, by note id, and exports writes the files
	// they show in, by the id of the file (fileOf).
	saver, exports *debouncer
	// flusher saves a note changed on the Mac at once (see applyMacEdit).
	flusher *flusher
	bg      *backgrounds
	files   *fileStore

	identity   auth.Identity
	tlsConfig  *tls.Config
	localToken *auth.LocalToken
	tablets    *auth.Tablets
	limiter    *auth.Limiter
	refusals   refusals
	pairing    *pairing
	// pending holds one slot per tablet connection that has not sent its
	// first line yet.
	pending chan struct{}
	// macName is the name the hub gives itself when a tablet pairs.
	macName string

	// exportMu keeps the export of a note (export) and the reading of a
	// changed export file (readExport) apart. Without it export could
	// take the note just before readExport applied an edit from the file
	// and recorded the file as read, and then write over that edit.
	exportMu sync.Mutex

	// words are the words read in the handwriting, nil when none is read.
	// drawn holds a value when a note was saved since they were last read.
	words *words
	drawn chan struct{}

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
	cfg.FileQuiet = cmp.Or(cfg.FileQuiet, cfg.Quiet, 5*time.Second)
	cfg.FileMaxWait = cmp.Or(cfg.FileMaxWait, cfg.MaxWait, 30*time.Second)
	cfg.Quiet = cmp.Or(cfg.Quiet, time.Second)
	cfg.MaxWait = cmp.Or(cfg.MaxWait, 10*time.Second)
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
	h := &Hub{cfg: cfg, store: st, bg: bg, files: files, lock: lock, hover: true, devices: map[*deviceConn]bool{}, viewers: map[*viewer]bool{},
		drawn: make(chan struct{}, 1), limiter: auth.NewLimiter(), refusals: refusals{last: map[string]time.Time{}}, pending: make(chan struct{}, maxPending), macName: macName(), ctx: ctx, cancel: cancel}
	if err := h.openSecrets(); err != nil {
		cancel()
		return nil, err
	}
	h.clipsDir = cfg.ClipsDir
	if h.clipsDir == "" {
		h.clipsDir = DefaultClipsDir(cfg.ExportDir)
	}
	h.pairing = newPairing(h)
	h.saver = newDebouncer(cfg.Quiet, cfg.MaxWait, h.save)
	h.exports = newDebouncer(cfg.FileQuiet, cfg.FileMaxWait, h.export)
	// A save that fails here is tried again, and logged, by saver: the note
	// stays unsaved in the store.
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
	if cfg.Obsidian && !cfg.NoHandwriting {
		h.words = openWords(cfg.DataDir, cfg.Reader)
		h.exporter.words = h.words
	}
	if err := h.exporter.loadState(filepath.Join(cfg.DataDir, "exported")); err != nil {
		log.Printf("export: %v", err)
	}
	h.exporter.Reserve(h.store.Heads())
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
// when that is not available. It is asked for once: hubs in one process, as in
// the tests, would else hand their locks to each other's scutil for a moment.
var macName = sync.OnceValue(func() string {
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
})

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
		h.exporter.ReplacePlainFiles(h.withPlainFiles(), func(c fileChange, keep bool) (*note.Note, bool) {
			ok := h.takeEdits(c, keep)
			n, _ := h.store.Get(c.id)
			return n, ok
		})
		h.exportMu.Unlock()
		for _, n := range h.store.Heads() {
			if id := bookFile(n); id != "" {
				// Rebuilt at every start; written only when it changed.
				if !h.exporter.deleted(id) {
					h.exports.Touch(id)
				}
			} else if n, ok := h.store.Get(n.ID()); ok && h.exporter.fellBehind(n) {
				h.exports.Touch(n.ID())
			}
		}
	}
	h.startDiscovery()
	h.httpSrv = &http.Server{Handler: h.guard(h.routes()), ReadHeaderTimeout: 10 * time.Second}
	h.wg.Add(2 + len(h.httpLns))
	go h.acceptTablets()
	go func() {
		defer h.wg.Done()
		w := watcher{quiet: h.cfg.Quiet, folders: h.folders, ignore: h.ignored, look: h.look}
		w.run(h.ctx)
	}()
	if h.words != nil {
		h.wg.Add(1)
		go h.readHandwriting()
	}
	if h.exporter != nil {
		h.wg.Add(1)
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

// withPlainFiles returns the notes that ReplacePlainFiles has files to
// replace of, nearly always none.
func (h *Hub) withPlainFiles() []*note.Note {
	var out []*note.Note
	for _, n := range h.store.Heads() {
		if h.cfg.Obsidian && bookFile(n) == "" && len(h.exporter.plainFiles(n)) > 0 {
			if n, ok := h.store.Get(n.ID()); ok {
				out = append(out, n)
			}
		}
	}
	return out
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

// folders returns the folders of the files look looks at.
func (h *Hub) folders() []string {
	dirs := []string{h.cfg.DataDir}
	if h.exporter != nil {
		dirs = append(dirs, h.exporter.folders()...)
	}
	return dirs
}

// ignored reports whether the file at path is one of the data folder that
// look does not read, such as a log kept there.
func (h *Hub) ignored(path string) bool {
	return filepath.Dir(path) == filepath.Clean(h.cfg.DataDir) && !slices.Contains(auth.SharedFiles(h.cfg.DataDir), path)
}

// look takes what others changed in the files the hub shares with them, and
// reports whether a file needs another look (exporter.unsure).
//
// A new local token disconnects every viewer, so each one has to log in
// again with it. A tablet removed from the list, for example by kobodraw-hub
// forget while the API was not reachable, loses its connections. The export
// files the user changed are read, and the ones deleted or put back taken as
// such (deletions.go).
func (h *Hub) look() bool {
	h.reloadLocalToken()
	h.dropUnpaired()
	if h.exporter == nil {
		return false
	}
	for _, c := range h.exporter.changed(false) {
		h.readExport(c)
	}
	h.takeReturns()
	h.takeDeletions()
	return h.exporter.unsure()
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
	h.saver.Close()
	h.exports.Close()
	h.lock.Close()
	return err
}

// save writes a changed note to disk when it is not there yet, deletes old
// pictures no element shows any more, and has its export file written once
// the note rests longer (export).
func (h *Hub) save(id string) error {
	if _, err := h.store.Save(id); err != nil {
		return fmt.Errorf("save %s: %w", id, err)
	}
	h.exportMu.Lock() // an export may copy them now
	h.pruneFiles(id)
	h.exportMu.Unlock()
	if n, ok := h.store.Get(id); ok {
		h.exports.Touch(fileOf(n))
	}
	select {
	case h.drawn <- struct{}{}:
	default:
	}
	return nil
}

// export writes the export file id, a note's or a book's. A file is
// megabytes and Obsidian loads it again each time, so it follows the pen at
// a distance (Config.FileQuiet), and the pages of a book share one write. A
// file the user changed is read first (look), which then exports the note
// again when it still holds more than the file; until then the export is
// left out without an error. So is that of a file the owner took away
// (removed). The export never writes over a file changed meanwhile.
func (h *Hub) export(id string) error {
	if h.exporter == nil {
		return nil
	}
	h.exportMu.Lock()
	defer h.exportMu.Unlock()
	if h.removed(id) {
		return nil
	}
	if h.isBook(id) {
		return h.saveCanvas(id)
	}
	// The note first: the hub must not know ink from its file only.
	if _, err := h.store.Save(id); err != nil {
		return fmt.Errorf("save %s: %w", id, err)
	}
	n, ok := h.store.Get(id)
	if !ok || n.Kobodraw.Updated == 0 {
		// With 0 only strokes came so far (placeholder). The note itself,
		// which says its name and whether it belongs in a book's file,
		// follows once the pen is away, and is exported then.
		return nil
	}
	if file := fileOf(n); file != id { // it got its book just now
		h.exports.Touch(file)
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
