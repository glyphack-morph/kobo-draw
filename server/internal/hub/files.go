package hub

import (
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// Limits of the picture store.
const (
	// maxFile is the largest picture accepted, the same as a background.
	maxFile = maxBackground
	// maxFilePixels is the most pixels a picture may have. The tablet
	// decodes every picture it shows, so this also bounds its memory.
	maxFilePixels = 4096 * 4096
	// maxNoteFiles is how many pictures one note may hold.
	maxNoteFiles = 256
	// maxNoteFileBytes is how many bytes of pictures one note may hold.
	maxNoteFileBytes = 256 << 20
	// filesIdle is how long a files connection may wait for its next
	// request.
	filesIdle = 10 * time.Second
	// pruneAfter is how old a picture no element shows must be before it
	// is deleted, so an undo on the tablet or a picture sent before its
	// element finds it still there.
	pruneAfter = 10 * time.Minute
)

// Errors of the picture store.
var (
	errFileID    = errors.New("file id is not valid")
	errTooLarge  = errors.New("picture is larger than 16 MB")
	errTooMany   = errors.New("the note holds too many pictures")
	errPixels    = errors.New("picture has more than 4096 by 4096 pixels")
	errTypeDiffs = errors.New("picture is not of the type it was sent as")
)

// fileStore keeps the bytes of every note's pictures as
// <dir>/<note id>/<file id>.png or .jpg, readable only by the user. A
// picture's bytes never change once stored.
type fileStore struct {
	dir string
	mu  sync.Mutex
}

func openFiles(dir string) (*fileStore, error) {
	if err := os.MkdirAll(dir, store.PrivateDir); err != nil {
		return nil, fmt.Errorf("create files dir: %w", err)
	}
	return &fileStore{dir: dir}, nil
}

// fileIDOf returns the id Excalidraw gives a picture: the SHA-1 of its
// bytes in hex.
func fileIDOf(data []byte) string {
	sum := sha1.Sum(data)
	return hex.EncodeToString(sum[:])
}

func (f *fileStore) noteDir(noteID string) string {
	return filepath.Join(f.dir, noteID)
}

// find returns the extension of a stored picture. The caller holds mu.
func (f *fileStore) find(noteID, id string) (string, bool) {
	if !excalidraw.ValidID(noteID) || !excalidraw.ValidFileID(id) {
		return "", false
	}
	for _, ext := range []string{"png", "jpg"} {
		if _, err := os.Stat(filepath.Join(f.noteDir(noteID), id+"."+ext)); err == nil {
			return ext, true
		}
	}
	return "", false
}

// has reports whether the picture's bytes are stored.
func (f *fileStore) has(noteID, id string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	_, ok := f.find(noteID, id)
	return ok
}

// load returns a picture's bytes and what they are.
func (f *fileStore) load(noteID, id string) ([]byte, bgImage, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	ext, ok := f.find(noteID, id)
	if !ok {
		return nil, bgImage{}, os.ErrNotExist
	}
	data, err := os.ReadFile(filepath.Join(f.noteDir(noteID), id+"."+ext))
	if err != nil {
		return nil, bgImage{}, err
	}
	img, err := decodeImage(data)
	return data, img, err
}

// put stores data as the picture id of a note. The type is read from the
// bytes; when want is not empty it must match. A picture that is already
// stored is kept as it is, and counts as new to prune from now. It returns
// what the picture is and whether it was new.
func (f *fileStore) put(noteID, id, want string, data []byte) (bgImage, bool, error) {
	if !excalidraw.ValidID(noteID) || !excalidraw.ValidFileID(id) {
		return bgImage{}, false, errFileID
	}
	if len(data) > maxFile {
		return bgImage{}, false, errTooLarge
	}
	img, err := decodeImage(data)
	if err != nil {
		return bgImage{}, false, err
	}
	if want != "" && want != img.contentType {
		return bgImage{}, false, errTypeDiffs
	}
	if img.w*img.h > maxFilePixels {
		return bgImage{}, false, errPixels
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if ext, ok := f.find(noteID, id); ok {
		// Sent again, maybe just before an element that shows it once
		// more: it counts as new to prune.
		now := time.Now()
		os.Chtimes(filepath.Join(f.noteDir(noteID), id+"."+ext), now, now)
		return img, false, nil
	}
	count, size := f.usage(noteID)
	if count+1 > maxNoteFiles || size+int64(len(data)) > maxNoteFileBytes {
		return bgImage{}, false, errTooMany
	}
	if err := os.MkdirAll(f.noteDir(noteID), store.PrivateDir); err != nil {
		return bgImage{}, false, err
	}
	path := filepath.Join(f.noteDir(noteID), id+"."+img.ext)
	if err := store.WriteFileMode(path, data, store.PrivateFile); err != nil {
		return bgImage{}, false, err
	}
	return img, true, nil
}

// usage counts the pictures of a note and their bytes. The caller holds mu.
func (f *fileStore) usage(noteID string) (int, int64) {
	entries, _ := os.ReadDir(f.noteDir(noteID))
	count, size := 0, int64(0)
	for _, e := range entries {
		if info, err := e.Info(); err == nil && !e.IsDir() && !strings.HasPrefix(e.Name(), ".") {
			count++
			size += info.Size()
		}
	}
	return count, size
}

// prune deletes the pictures of a note that keep does not list and that
// are older than pruneAfter.
func (f *fileStore) prune(noteID string, keep map[string]bool) {
	if !excalidraw.ValidID(noteID) {
		return
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	entries, _ := os.ReadDir(f.noteDir(noteID))
	for _, e := range entries {
		id, _, ok := strings.Cut(e.Name(), ".")
		if !ok || e.IsDir() || keep[id] || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		info, err := e.Info()
		if err != nil || time.Since(info.ModTime()) < pruneAfter {
			continue
		}
		if err := os.Remove(filepath.Join(f.noteDir(noteID), e.Name())); err != nil {
			log.Printf("files: prune %s/%s: %v", noteID, e.Name(), err)
		}
	}
}

// ext returns the extension of a stored picture.
func (f *fileStore) ext(noteID, id string) (string, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.find(noteID, id)
}

// dataURL returns a stored picture as a data URL with its metadata.
func (f *fileStore) dataURL(noteID, id string) (note.FileData, bool) {
	data, img, err := f.load(noteID, id)
	if err != nil {
		return note.FileData{}, false
	}
	return note.FileData{MimeType: img.contentType, ID: id,
		DataURL: "data:" + img.contentType + ";base64," + base64.StdEncoding.EncodeToString(data)}, true
}

// documentFiles returns the stored pictures a note shows, as files map
// entries with data URLs. Times come from the note's own files map.
func (f *fileStore) documentFiles(n *note.Note) map[string]note.FileData {
	out := map[string]note.FileData{}
	for _, id := range n.FileIDs() {
		fd, ok := f.dataURL(n.ID(), id)
		if !ok {
			continue
		}
		if meta, ok := n.Files[id]; ok {
			fd.Created, fd.LastRetrieved = meta.Created, meta.LastRetrieved
		}
		out[id] = fd
	}
	return out
}

// exportDocument returns the note as a complete .excalidraw document whose
// files map holds every picture it shows as a data URL.
func (h *Hub) exportDocument(n *note.Note) ([]byte, error) {
	return n.EncodeWithFiles(h.files.documentFiles(n))
}

// imageURLs returns the data URL of every stored picture a note shows, by
// file id, for the SVG preview.
func (h *Hub) imageURLs(n *note.Note) map[string]string {
	out := map[string]string{}
	for id, fd := range h.files.documentFiles(n) {
		out[id] = fd.DataURL
	}
	return out
}

// missingFiles returns the pictures the note shows whose bytes the hub
// lacks.
func (h *Hub) missingFiles(n *note.Note) []protocol.FileRef {
	return h.missingOf(n.ID(), n.FileIDs())
}

func (h *Hub) missingOf(noteID string, ids []string) []protocol.FileRef {
	var out []protocol.FileRef
	for _, id := range ids {
		if !h.files.has(noteID, id) {
			out = append(out, protocol.FileRef{Note: noteID, File: id})
		}
	}
	return out
}

// allMissingFiles returns the pictures of every note whose bytes the hub
// lacks, for the welcome.
func (h *Hub) allMissingFiles() []protocol.FileRef {
	var out []protocol.FileRef
	ids := h.store.FileIDs()
	for _, id := range slices.Sorted(maps.Keys(ids)) {
		out = append(out, h.missingOf(id, ids[id])...)
	}
	return out
}

// needFiles returns a need_file line for every picture a device line shows
// whose bytes the hub lacks: the pictures of a snapshot, or of an added or
// updated image element.
func (h *Hub) needFiles(m protocol.Message) []protocol.Message {
	var refs []protocol.FileRef
	switch m := m.(type) {
	case protocol.Snapshot:
		if m.Note != nil {
			refs = h.missingFiles(m.Note)
		}
	case protocol.Add:
		refs = h.missingElementFile(m.Note, m.El)
	case protocol.Update:
		refs = h.missingElementFile(m.Note, m.El)
	}
	out := make([]protocol.Message, len(refs))
	for i, r := range refs {
		out[i] = protocol.NeedFile{Note: r.Note, File: r.File}
	}
	return out
}

func (h *Hub) missingElementFile(noteID string, el excalidraw.Element) []protocol.FileRef {
	if el.Type != excalidraw.Image || !excalidraw.ValidFileID(el.FileID) || h.files.has(noteID, el.FileID) {
		return nil
	}
	return []protocol.FileRef{{Note: noteID, File: el.FileID}}
}

// filePath is the URL path of a picture on this hub.
func filePath(noteID, id string) string {
	return "/api/notes/" + noteID + "/files/" + id
}

// announceFile tells the viewers of the note and every device that the hub
// now holds a picture.
func (h *Hub) announceFile(noteID, id string, img bgImage) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sendDevices(protocol.FileReady{Note: noteID, File: id, Type: img.contentType})
	h.broadcastNote(noteID, protocol.FileReady{Note: noteID, File: id, Type: img.contentType, URL: filePath(noteID, id)})
}

// storeFile keeps a picture and announces it when it is new. A new
// picture of a note the hub holds also saves the note again, so its
// export file shows the picture also when the bytes came after the note
// was exported (the picture of a page, say, sent once the tablet wrote
// it).
func (h *Hub) storeFile(noteID, id, want string, data []byte) (bgImage, error) {
	img, created, err := h.files.put(noteID, id, want, data)
	if err != nil {
		return img, err
	}
	if created {
		h.announceFile(noteID, id, img)
		if h.store.Has(noteID) {
			h.saver.Touch(noteID)
		}
	}
	return img, nil
}

// serveFiles runs a files connection: get_file and put_file requests, one
// after the other, the first of which carried a known token. The
// connection ends when the tablet closes it, stays idle for filesIdle, or
// sends anything else.
func (h *Hub) serveFiles(c *tabletConn, first protocol.Message) {
	token := ""
	switch m := first.(type) {
	case protocol.GetFile:
		token = m.Token
	case protocol.PutFile:
		token = m.Token
	}
	if _, ok := h.pairedTablet(c, first.Kind(), token); !ok {
		return
	}
	msg := first
	for {
		var ok bool
		switch m := msg.(type) {
		case protocol.GetFile:
			ok = h.serveGetFile(c, m)
		case protocol.PutFile:
			ok = h.servePutFile(c, m)
		default:
			log.Printf("tablet port: %s: files connection sent %q", c.ip, msg.Kind())
			return
		}
		if !ok {
			return
		}
		c.conn.SetReadDeadline(time.Now().Add(filesIdle))
		line, err := c.readLine()
		if err != nil {
			return
		}
		if msg, err = protocol.Parse(line); err != nil {
			return
		}
	}
}

// serveGetFile sends one picture: an image header, then the raw bytes.
// It reports whether the connection can go on.
func (h *Hub) serveGetFile(c *tabletConn, m protocol.GetFile) bool {
	data, img, err := h.files.load(m.Note, m.File)
	if err != nil {
		return c.writeLine(protocol.Image{Note: m.Note, File: m.File, Error: "no such file"}) == nil
	}
	header, err := protocol.EncodeLine(protocol.Image{Note: m.Note, File: m.File, Type: img.contentType,
		Size: len(data), W: img.w, H: img.h})
	if err != nil {
		return false
	}
	c.conn.SetWriteDeadline(time.Now().Add(imageWait))
	if _, err := c.conn.Write(append(header, data...)); err != nil {
		log.Printf("tablet port: %s: sending file %s of %s: %v", c.ip, m.File, m.Note, err)
		return false
	}
	return true
}

// servePutFile reads the bytes of one picture and stores them. A size out
// of bounds ends the connection, since the bytes cannot be skipped safely.
func (h *Hub) servePutFile(c *tabletConn, m protocol.PutFile) bool {
	if m.Size <= 0 || m.Size > maxFile {
		c.writeLine(protocol.FileStored{Note: m.Note, File: m.File, Error: errTooLarge.Error()})
		return false
	}
	data := make([]byte, m.Size)
	c.conn.SetReadDeadline(time.Now().Add(imageWait))
	if _, err := io.ReadFull(c.r, data); err != nil {
		log.Printf("tablet port: %s: reading file %s of %s: %v", c.ip, m.File, m.Note, err)
		return false
	}
	reply := protocol.FileStored{Note: m.Note, File: m.File}
	if _, err := h.storeFile(m.Note, m.File, m.Type, data); err != nil {
		log.Printf("tablet port: %s: file %s of %s refused: %v", c.ip, m.File, m.Note, err)
		reply.Error = err.Error()
	}
	return c.writeLine(reply) == nil
}

// pruneFiles deletes the old pictures of a note that no element shows and
// that are not its waiting screen picture. It looks at the note and
// deletes under mu, so an element that shows a picture again cannot come
// in between. The background is looked up first: its store calls back
// into mu under its own lock.
func (h *Hub) pruneFiles(id string) {
	keep := map[string]bool{}
	if img, _, ok := h.bg.get(id); ok {
		keep[img.file] = true
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	n, ok := h.store.Get(id)
	if !ok {
		return
	}
	for _, f := range n.FileIDs() {
		keep[f] = true
	}
	h.files.prune(id, keep)
}

// isScreenPicture reports whether an element is a Mac screen picture the
// tablet placed: an image whose customData has kobodraw_role "screen".
func isScreenPicture(el excalidraw.Element) bool {
	if el.Type != excalidraw.Image {
		return false
	}
	var custom struct {
		Role string `json:"kobodraw_role"`
	}
	return json.Unmarshal(el.CustomData, &custom) == nil && custom.Role == "screen"
}

// removeScreenPictures deletes the note's screen pictures and tells the
// viewers of the note and every device, as if a viewer had deleted them.
func (h *Hub) removeScreenPictures(id string) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	n, ok := h.store.Get(id)
	if !ok {
		return nil
	}
	var ids []string
	for _, el := range n.Elements {
		if isScreenPicture(el) {
			ids = append(ids, el.ID)
		}
	}
	if len(ids) == 0 {
		return nil
	}
	if err := h.applyMacEdit(nil, protocol.Delete{Note: id, IDs: ids}); err != nil {
		return err
	}
	h.flusher.Touch(id)
	return nil
}
