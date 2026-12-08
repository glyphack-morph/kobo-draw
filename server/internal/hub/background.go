package hub

import (
	"bytes"
	"errors"
	"fmt"
	"image/jpeg"
	"image/png"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// maxBackground is the largest background image accepted. A background
// is a Mac screen picture: the hub keeps it here for tablets that show it
// behind the ink, and in the note's picture store for tablets that place it
// in the note as an image element.
const maxBackground = 16 << 20

// errNotImage is returned for content that is neither PNG nor JPEG.
var errNotImage = errors.New("background must be a PNG or JPEG image")

// bgImage describes one stored background or picture file. file is the id
// a background has in the note's picture store, the SHA-1 of its bytes.
type bgImage struct {
	ext         string
	contentType string
	w, h        int
	file        string
}

// backgrounds keeps one image per note as <dir>/<id>.png or <dir>/<id>.jpg.
// revs holds the rev of each note's last change. A new rev is at least the
// current time in milliseconds, so revs keep growing across deletes and hub
// restarts and a tablet never mistakes a new image for one it showed before.
type backgrounds struct {
	dir    string
	mu     sync.Mutex
	images map[string]bgImage
	revs   map[string]int
}

// openBackgrounds creates dir if needed and indexes the images in it. Files
// that are not readable PNG or JPEG images are logged and skipped.
func openBackgrounds(dir string) (*backgrounds, error) {
	if err := os.MkdirAll(dir, store.PrivateDir); err != nil {
		return nil, fmt.Errorf("create backgrounds dir: %w", err)
	}
	b := &backgrounds{dir: dir, images: map[string]bgImage{}, revs: map[string]int{}}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("read backgrounds dir: %w", err)
	}
	for _, e := range entries {
		id, ext, ok := strings.Cut(e.Name(), ".")
		if e.IsDir() || !ok || (ext != "png" && ext != "jpg") || !excalidraw.ValidID(id) {
			continue
		}
		data, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			log.Printf("backgrounds: skipping %s: %v", e.Name(), err)
			continue
		}
		img, err := decodeImage(data)
		if err != nil || img.ext != ext {
			log.Printf("backgrounds: skipping %s: not a matching image", e.Name())
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		img.file = fileIDOf(data)
		b.images[id] = img
		b.revs[id] = int(info.ModTime().UnixMilli())
	}
	return b, nil
}

// bump gives the note a new rev, later than its last one and at least the
// current time in milliseconds. The caller holds mu.
func (b *backgrounds) bump(id string) int {
	b.revs[id] = max(b.revs[id]+1, int(time.Now().UnixMilli()))
	return b.revs[id]
}

// decodeImage reads the type and size of a PNG or JPEG image.
func decodeImage(data []byte) (bgImage, error) {
	if c, err := png.DecodeConfig(bytes.NewReader(data)); err == nil {
		return bgImage{ext: "png", contentType: "image/png", w: c.Width, h: c.Height}, nil
	}
	if c, err := jpeg.DecodeConfig(bytes.NewReader(data)); err == nil {
		return bgImage{ext: "jpg", contentType: "image/jpeg", w: c.Width, h: c.Height}, nil
	}
	return bgImage{}, errNotImage
}

func (b *backgrounds) path(id, ext string) string {
	return filepath.Join(b.dir, id+"."+ext)
}

// get returns the stored image of a note and its rev.
func (b *backgrounds) get(id string) (bgImage, int, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	img, ok := b.images[id]
	return img, b.revs[id], ok
}

// load returns the stored bytes of a note's image with its description and
// rev, all from the same moment.
func (b *backgrounds) load(id string) ([]byte, bgImage, int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	img, ok := b.images[id]
	if !ok {
		return nil, bgImage{}, 0, os.ErrNotExist
	}
	data, err := os.ReadFile(b.path(id, img.ext))
	return data, img, b.revs[id], err
}

// put stores data as the note's image, removes a file of the other type and
// bumps rev. announce runs before the lock is released, so announcements go
// out in the same order as the changes.
func (b *backgrounds) put(id string, data []byte, announce func(img bgImage, rev int)) error {
	img, err := decodeImage(data)
	if err != nil {
		return err
	}
	img.file = fileIDOf(data)
	b.mu.Lock()
	defer b.mu.Unlock()
	if err := store.WriteFileMode(b.path(id, img.ext), data, store.PrivateFile); err != nil {
		return err
	}
	if old, ok := b.images[id]; ok && old.ext != img.ext {
		if err := os.Remove(b.path(id, old.ext)); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Printf("backgrounds: remove old %s: %v", id, err)
		}
	}
	b.images[id] = img
	announce(img, b.bump(id))
	return nil
}

// remove deletes the note's image and bumps rev. When there is no image it
// does nothing. announce runs before the lock is released.
func (b *backgrounds) remove(id string, announce func(rev int)) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	img, ok := b.images[id]
	if !ok {
		return nil
	}
	if err := os.Remove(b.path(id, img.ext)); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	delete(b.images, id)
	announce(b.bump(id))
	return nil
}

// take forgets the note's image without telling anyone when its rev is
// rev: a tablet placed that picture in the note, where it now lives. A
// newer image stays.
func (b *backgrounds) take(id string, rev int) {
	b.mu.Lock()
	defer b.mu.Unlock()
	img, ok := b.images[id]
	if !ok || b.revs[id] != rev {
		return
	}
	if err := os.Remove(b.path(id, img.ext)); err != nil && !errors.Is(err, os.ErrNotExist) {
		log.Printf("backgrounds: remove taken %s: %v", id, err)
	}
	delete(b.images, id)
}

// backgroundPath is the URL path of a note's background on this hub.
func backgroundPath(id string) string {
	return "/api/notes/" + id + "/background.png"
}

// backgroundFor returns the background message for a tablet, or nil when
// the note has no background.
func (h *Hub) backgroundFor(id string) protocol.Message {
	img, rev, ok := h.bg.get(id)
	if !ok {
		return nil
	}
	return protocol.Background{Note: id, W: img.w, H: img.h, Rev: rev, File: img.file}
}

// announceBackground sends m to every device and to every viewer, viewers
// with the path of the image added when it is ready.
func (h *Hub) announceBackground(m protocol.Background) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sendDevices(m)
	if !m.Cleared {
		m.URL = backgroundPath(m.Note)
	}
	h.broadcastAll(m)
}

func (h *Hub) postBackground(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !excalidraw.ValidID(id) {
		writeError(w, http.StatusBadRequest, "note id is not valid")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBackground))
	var tooBig *http.MaxBytesError
	if errors.As(err, &tooBig) {
		writeError(w, http.StatusRequestEntityTooLarge, "background is larger than 16 MB")
		return
	}
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	// The picture also goes into the note's picture store, where a tablet
	// fetches it to place it in the note as an image element.
	if _, err := h.storeFile(id, fileIDOf(data), "", data); err != nil {
		switch {
		case errors.Is(err, errNotImage):
			writeError(w, http.StatusUnsupportedMediaType, err.Error())
		case errors.Is(err, errTooMany), errors.Is(err, errPixels):
			writeError(w, http.StatusRequestEntityTooLarge, err.Error())
		default:
			writeError(w, http.StatusInternalServerError, err.Error())
		}
		return
	}
	err = h.bg.put(id, data, func(img bgImage, rev int) {
		h.announceBackground(protocol.Background{Note: id, W: img.w, H: img.h, Rev: rev, File: img.file})
	})
	if errors.Is(err, errNotImage) {
		writeError(w, http.StatusUnsupportedMediaType, err.Error())
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// getBackground serves the stored image with its real content type, also
// when it is a JPEG.
func (h *Hub) getBackground(w http.ResponseWriter, r *http.Request) {
	data, img, _, err := h.bg.load(r.PathValue("id"))
	if errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusNotFound, "no background")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", img.contentType)
	w.Header().Set("Cache-Control", "no-store")
	w.Write(data)
}

// clearBackground removes a note's background and tells every viewer and
// device with a cleared background message.
func (h *Hub) clearBackground(id string) error {
	return h.bg.remove(id, func(rev int) {
		h.announceBackground(protocol.Background{Note: id, Rev: rev, Cleared: true})
	})
}

// deleteBackground removes the note's background and the screen pictures a
// tablet placed in the note. Deleting a background that does not exist also
// answers 204 and announces nothing.
func (h *Hub) deleteBackground(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if err := h.clearBackground(id); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if err := h.removeScreenPictures(id); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
