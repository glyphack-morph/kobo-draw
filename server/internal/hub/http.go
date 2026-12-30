package hub

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"

	"kobodraw/internal/auth"
	"kobodraw/internal/note"
	"kobodraw/web"
)

const maxBody = 64 << 20

func (h *Hub) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/status", h.getStatus)
	mux.HandleFunc("GET /api/notes", h.getNotes)
	mux.HandleFunc("GET /api/notes/{file}", h.getNote)
	mux.HandleFunc("POST /api/notes/{id}/background", h.postBackground)
	mux.HandleFunc("GET /api/notes/{id}/background.png", h.getBackground)
	mux.HandleFunc("DELETE /api/notes/{id}/background", h.deleteBackground)
	mux.HandleFunc("GET /api/notes/{id}/files/{file}", h.getFile)
	mux.HandleFunc("PUT /api/notes/{id}/files/{file}", h.putFile)
	mux.HandleFunc("POST /api/clean", h.postClean)
	mux.HandleFunc("GET /api/tablets", h.getTablets)
	mux.HandleFunc("DELETE /api/tablets/{id}", h.deleteTablet)
	mux.HandleFunc("GET /api/pair", h.getPair)
	mux.HandleFunc("POST /api/pair/arm", h.armPair)
	mux.HandleFunc("POST /api/pair/{id}", h.postPair)
	mux.HandleFunc("GET /ws", h.serveWS)
	static, _ := fs.Sub(web.FS, ".")
	mux.Handle("GET /", http.FileServerFS(static))
	return mux
}

// localHosts are the host names a request to this Mac may carry.
var localHosts = map[string]bool{"localhost": true, "127.0.0.1": true, "::1": true}

// localPort is the port the request arrived on.
func localPort(r *http.Request) string {
	addr, _ := r.Context().Value(http.LocalAddrContextKey).(net.Addr)
	if tcp, ok := addr.(*net.TCPAddr); ok {
		return strconv.Itoa(tcp.Port)
	}
	return ""
}

// isLocalHost reports whether hostport names this Mac on the given port.
func isLocalHost(hostport, port string) bool {
	host, p, err := net.SplitHostPort(hostport)
	return err == nil && p == port && localHosts[strings.ToLower(host)]
}

// isLocalOrigin reports whether origin is a page served by this hub.
func isLocalOrigin(origin, port string) bool {
	u, err := url.Parse(origin)
	return err == nil && u.Scheme == "http" && u.Path == "" && isLocalHost(u.Host, port)
}

// bearer returns the token of an Authorization: Bearer header.
func bearer(r *http.Request) string {
	scheme, token, ok := strings.Cut(r.Header.Get("Authorization"), " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") {
		return ""
	}
	return strings.TrimSpace(token)
}

// contentPolicy is what the live page may use, which holds the local token:
// scripts, fonts and connections of the hub only. Excalidraw needs the
// rest: styles it makes, pictures as data, fonts cut down in a worker, and
// frames for the web pages in a drawing, which cannot see the page. The
// host of the WebSocket is added at the end: not every browser takes 'self'
// for ws:.
const contentPolicy = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; " +
	"img-src 'self' data: blob:; font-src 'self' data:; worker-src 'self' blob:; frame-src https:; " +
	"frame-ancestors 'none'; base-uri 'none'; object-src 'none'; connect-src 'self' data: blob: ws://"

// guard checks every request before it reaches next: the Host must name
// this Mac on the hub's port, an Origin must be a page of this hub, and
// /api routes need the local token. Go's cross-origin protection also
// rejects unsafe requests from other sites. The browser is told to run and
// load nothing but the hub's own files (contentPolicy).
func (h *Hub) guard(next http.Handler) http.Handler {
	inner := http.NewCrossOriginProtection().Handler(next)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		port := localPort(r)
		if !isLocalHost(r.Host, port) {
			writeError(w, http.StatusForbidden, "host not allowed")
			return
		}
		w.Header().Set("Content-Security-Policy", contentPolicy+r.Host)
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if origin := r.Header.Get("Origin"); origin != "" && !isLocalOrigin(origin, port) {
			writeError(w, http.StatusForbidden, "origin not allowed")
			return
		}
		if strings.HasPrefix(r.URL.Path, "/api/") && !h.localToken.Check(bearer(r)) {
			writeError(w, http.StatusUnauthorized, "local token missing or wrong; kobodraw-hub token prints it")
			return
		}
		inner.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		log.Printf("write response: %v", err)
	}
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func (h *Hub) getStatus(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, h.status())
}

func (h *Hub) getNotes(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, h.store.List())
}

// getNote serves <id> (the document with its pictures as data URLs),
// <id>.excalidraw (the same as a download), <id>.excalidraw.md (the
// Obsidian file as a new file would be written, whose pictures are only in
// the export folder) and <id>.svg.
func (h *Hub) getNote(w http.ResponseWriter, r *http.Request) {
	id, ext, _ := strings.Cut(r.PathValue("file"), ".")
	n, ok := h.store.Get(id)
	if !ok {
		writeError(w, http.StatusNotFound, "note not found")
		return
	}
	var body []byte
	var err error
	contentType, download := "application/json", false
	switch ext {
	case "", "json":
		body, err = h.exportDocument(n)
	case "excalidraw":
		body, err = h.exportDocument(n)
		download = true
	case "excalidraw.md":
		body, err = n.Obsidian(nil, note.ObsidianOptions{DailyLink: !h.cfg.NoDailyLink})
		contentType, download = "text/markdown; charset=utf-8", true
	case "svg":
		body, contentType = n.SVG(h.imageURLs(n)), "image/svg+xml"
		download = r.URL.Query().Has("download")
	case "canvas":
		writeError(w, http.StatusNotImplemented, "JSON Canvas export is not available yet")
		return
	default:
		writeError(w, http.StatusNotFound, "unknown format")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if download {
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=%q", SafeName(n.Name())+"."+ext))
	}
	w.Header().Set("Content-Type", contentType)
	w.Write(body)
}

// getFile serves one stored picture of a note with its real content type.
func (h *Hub) getFile(w http.ResponseWriter, r *http.Request) {
	data, img, err := h.files.load(r.PathValue("id"), r.PathValue("file"))
	if errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusNotFound, "no such picture")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", img.contentType)
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Write(data)
}

// postClean deletes the pictures in the export folder nothing links any
// more and answers with their file names (see CleanPictures).
func (h *Hub) postClean(w http.ResponseWriter, r *http.Request) {
	removed := []string{}
	if h.exporter != nil {
		names, err := h.exporter.CleanPictures(r.Context())
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		removed = append(removed, names...)
	}
	writeJSON(w, http.StatusOK, map[string][]string{"removed": removed})
}

func (h *Hub) getTablets(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, h.tabletList())
}

func (h *Hub) deleteTablet(w http.ResponseWriter, r *http.Request) {
	_, ok, err := h.forgetTablet(r.PathValue("id"))
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if !ok {
		writeError(w, http.StatusNotFound, "no paired tablet with that id")
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// pairInfo is the body of GET /api/pair.
type pairInfo struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Addr    string `json:"addr"`
	Seconds int    `json:"seconds"`
}

func (h *Hub) getPair(w http.ResponseWriter, r *http.Request) {
	req, ok := h.pairing.current()
	if !ok {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	writeJSON(w, http.StatusOK, pairInfo{ID: req.ID, Name: req.Name, Addr: req.Addr, Seconds: req.Seconds})
}

// armPair arms pairing: for the next few minutes a tablet may ask to pair.
// While pairing is closed after failed tries it answers 409.
func (h *Hub) armPair(w http.ResponseWriter, r *http.Request) {
	seconds, err := h.pairing.arm()
	var closed errPairingClosed
	if errors.As(err, &closed) {
		writeJSON(w, http.StatusConflict, map[string]any{"error": err.Error(), "seconds": closed.seconds})
		return
	}
	writeJSON(w, http.StatusOK, map[string]int{"seconds": seconds})
}

// pairBody is the body of POST /api/pair/<id>.
type pairBody struct {
	Code    string `json:"code"`
	Decline bool   `json:"decline"`
}

// postPair answers a pairing request and waits until the request ends.
func (h *Hub) postPair(w http.ResponseWriter, r *http.Request) {
	var body pairBody
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body); err != nil {
		writeError(w, http.StatusBadRequest, "body must be {\"code\": \"...\"} or {\"decline\": true}")
		return
	}
	req, err := h.pairing.answer(r.PathValue("id"), pairAnswer{code: body.Code, decline: body.Decline})
	switch {
	case errors.Is(err, errNoRequest):
		writeError(w, http.StatusNotFound, err.Error())
		return
	case errors.Is(err, auth.ErrCodeFormat):
		writeError(w, http.StatusBadRequest, err.Error())
		return
	case err != nil:
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	select {
	case <-req.done:
		writeJSON(w, http.StatusOK, map[string]string{"result": req.result})
	case <-r.Context().Done():
	}
}
