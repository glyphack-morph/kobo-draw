package hub

import (
	"bytes"
	"errors"
	"image"
	_ "image/gif" // decodes GIF pictures from the Mac
	"image/jpeg"
	"image/png"
	"io"
	"math"
	"net/http"

	_ "golang.org/x/image/bmp" // decodes BMP pictures from the Mac
	xdraw "golang.org/x/image/draw"
	_ "golang.org/x/image/webp" // decodes WebP pictures from the Mac

	"kobodraw/internal/excalidraw"
)

// Limits of a picture from the Mac before it is made to fit the store.
const (
	// maxMacPicture is the largest picture file read.
	maxMacPicture = 64 << 20
	// maxMacPixels is the most pixels a picture may have to be decoded
	// and scaled down.
	maxMacPixels = 8192 * 8192
	// macJPEGQuality is the quality of a JPEG the hub encodes.
	macJPEGQuality = 90
)

var (
	errNotPicture = errors.New("not a PNG, JPEG, GIF, WebP or BMP picture")
	errMacPicture = errors.New("picture is larger than 64 MB or 8192 by 8192 pixels")
)

// macPicture makes a picture that comes from the Mac fit the picture
// store (files.go): PNG and JPEG within its limits stay as they are; GIF
// (its first frame), WebP and BMP become PNG; a picture over the pixel
// limit is scaled down to fit, a JPEG staying a JPEG. A PNG still over
// 16 MB then becomes a JPEG when it has no transparency. Anything else,
// SVG for one, is errNotPicture.
func macPicture(data []byte) ([]byte, error) {
	if len(data) > maxMacPicture {
		return nil, errMacPicture
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, errNotPicture
	}
	pixels := cfg.Width * cfg.Height
	if (format == "png" || format == "jpeg") && pixels <= maxFilePixels && len(data) <= maxFile {
		return data, nil
	}
	if pixels > maxMacPixels {
		return nil, errMacPicture
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, errNotPicture
	}
	return encodeFit(fitPixels(img), format == "jpeg")
}

// fitPixels scales img down, keeping its proportions, to at most
// maxFilePixels pixels.
func fitPixels(img image.Image) image.Image {
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	if w*h <= maxFilePixels {
		return img
	}
	scale := math.Sqrt(float64(maxFilePixels) / float64(w*h))
	nw, nh := max(1, int(float64(w)*scale)), max(1, int(float64(h)*scale))
	for nw*nh > maxFilePixels {
		if nw > nh {
			nw--
		} else {
			nh--
		}
	}
	dst := image.NewRGBA(image.Rect(0, 0, nw, nh))
	xdraw.CatmullRom.Scale(dst, dst.Bounds(), img, b, xdraw.Src, nil)
	return dst
}

// encodeFit encodes img as a JPEG when it came from one, otherwise as a
// PNG, or a JPEG when that PNG is over 16 MB and img has no transparency.
func encodeFit(img image.Image, fromJPEG bool) ([]byte, error) {
	var buf bytes.Buffer
	if !fromJPEG {
		if err := png.Encode(&buf, img); err != nil {
			return nil, err
		}
		if buf.Len() <= maxFile {
			return buf.Bytes(), nil
		}
		if o, ok := img.(interface{ Opaque() bool }); !ok || !o.Opaque() {
			return nil, errTooLarge
		}
		buf.Reset()
	}
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: macJPEGQuality}); err != nil {
		return nil, err
	}
	if buf.Len() > maxFile {
		return nil, errTooLarge
	}
	return buf.Bytes(), nil
}

// storeMacPicture keeps a picture that comes from the Mac, pasted on the
// live page or found in an export file, as the picture fileID of a note.
// Every such picture goes through macPicture. The file id stays the one
// the element uses, also when the bytes were converted.
func (h *Hub) storeMacPicture(noteID, fileID string, data []byte) error {
	data, err := macPicture(data)
	if err == nil {
		_, err = h.storeFile(noteID, fileID, "", data)
	}
	return err
}

// pictureStatus is the HTTP status for a picture the hub refused.
func pictureStatus(err error) int {
	switch {
	case errors.Is(err, errNotImage), errors.Is(err, errNotPicture):
		return http.StatusUnsupportedMediaType
	case errors.Is(err, errTooLarge), errors.Is(err, errTooMany), errors.Is(err, errPixels), errors.Is(err, errMacPicture):
		return http.StatusRequestEntityTooLarge
	case errors.Is(err, errFileID):
		return http.StatusBadRequest
	}
	return http.StatusInternalServerError
}

// putFile stores the body as a picture of a note, sent from this Mac (the
// live page uploads a pasted picture before its element). It answers 204,
// 404 when there is no such note, 415 for what is not a picture the hub
// reads and 413 for one too large. Tablets and viewers get the file line.
func (h *Hub) putFile(w http.ResponseWriter, r *http.Request) {
	id, file := r.PathValue("id"), r.PathValue("file")
	if !excalidraw.ValidID(id) || !excalidraw.ValidFileID(file) {
		writeError(w, http.StatusBadRequest, errFileID.Error())
		return
	}
	if !h.store.Has(id) {
		writeError(w, http.StatusNotFound, "note not found")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxMacPicture))
	var tooBig *http.MaxBytesError
	if errors.As(err, &tooBig) {
		err = errMacPicture
	}
	if err == nil {
		err = h.storeMacPicture(id, file, data)
	}
	if err != nil {
		writeError(w, pictureStatus(err), err.Error())
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
