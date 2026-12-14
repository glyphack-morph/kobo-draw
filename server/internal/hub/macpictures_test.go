package hub

import (
	"bytes"
	"encoding/base64"
	"errors"
	"image"
	"image/color"
	"image/gif"
	"net/http"
	"strings"
	"testing"

	"golang.org/x/image/bmp"

	"kobodraw/internal/protocol"
)

func testGIF(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewPaletted(image.Rect(0, 0, w, h), color.Palette{color.White, color.Black})
	var buf bytes.Buffer
	if err := gif.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// webp1x1 is a lossless WebP picture of one pixel.
const webp1x1 = "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA=="

func TestMacPicture(t *testing.T) {
	for _, format := range []string{"png", "jpeg"} {
		in := testImage(t, format, 8, 6)
		if out, err := macPicture(in); err != nil || !bytes.Equal(out, in) {
			t.Errorf("%s within the limits was changed: %v", format, err)
		}
	}
	var bmpData bytes.Buffer
	bmp.Encode(&bmpData, image.NewRGBA(image.Rect(0, 0, 5, 3)))
	webp, _ := base64.StdEncoding.DecodeString(webp1x1)
	for name, c := range map[string]struct {
		data []byte
		w, h int
	}{"gif": {testGIF(t, 6, 4), 6, 4}, "bmp": {bmpData.Bytes(), 5, 3}, "webp": {webp, 1, 1}} {
		out, err := macPicture(c.data)
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		cfg, format, err := image.DecodeConfig(bytes.NewReader(out))
		if err != nil || format != "png" || cfg.Width != c.w || cfg.Height != c.h {
			t.Errorf("%s became %s %dx%d %v", name, format, cfg.Width, cfg.Height, err)
		}
	}

	// Over the pixel limit, a picture is scaled down to fit, a JPEG
	// staying a JPEG.
	big := testImage(t, "jpeg", 6000, 3000)
	out, err := macPicture(big)
	cfg, format, _ := image.DecodeConfig(bytes.NewReader(out))
	if err != nil || format != "jpeg" || cfg.Width*cfg.Height > maxFilePixels || cfg.Width < 5700 || cfg.Width/cfg.Height != 2 {
		t.Errorf("large JPEG became %s %dx%d %v", format, cfg.Width, cfg.Height, err)
	}

	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>`)
	for _, bad := range [][]byte{svg, []byte("hello"), nil} {
		if _, err := macPicture(bad); !errors.Is(err, errNotPicture) {
			t.Errorf("%q: %v", bad, err)
		}
	}
	// A GIF that says it is 9000 by 9000 pixels is refused before it
	// is decoded.
	huge := []byte("GIF89a\x28\x23\x28\x23\x00\x00\x00;")
	if _, err := macPicture(huge); !errors.Is(err, errMacPicture) {
		t.Errorf("huge GIF: %v", err)
	}
}

func TestPutFileFromTheMac(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Pics", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()
	v := dialViewer(t, h)
	v.expect("note")
	url := h.base + "/api/notes/" + testNote + "/files/"
	gifData := testGIF(t, 6, 4)
	id := fileIDOf(gifData)

	port := strings.Split(h.HTTPAddr().String(), ":")[1]
	for name, change := range map[string]func(*http.Request){
		"no token":       func(r *http.Request) { r.Header.Del("Authorization") },
		"foreign origin": func(r *http.Request) { r.Header.Set("Origin", "http://evil.example") },
		"foreign host":   func(r *http.Request) { r.Host = "evil.example:" + port },
	} {
		req, _ := http.NewRequest(http.MethodPut, url+id, bytes.NewReader(gifData))
		req.Header.Set("Authorization", "Bearer "+h.LocalToken())
		change(req)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if want := map[bool]int{true: 401, false: 403}[name == "no token"]; resp.StatusCode != want {
			t.Errorf("%s: %d, want %d", name, resp.StatusCode, want)
		}
	}
	if h.files.has(testNote, id) {
		t.Fatal("a refused request stored the picture")
	}

	if code := h.do(t, http.MethodPut, url+id, "image/gif", gifData); code != 204 {
		t.Fatalf("PUT: %d", code)
	}
	if f, ok := d.read().(protocol.FileReady); !ok || f.File != id || f.Type != "image/png" {
		t.Fatalf("tablet got %#v", f)
	}
	if f := v.expect("file").(protocol.FileReady); f.File != id || f.URL != filePath(testNote, id) {
		t.Fatalf("viewer got %+v", f)
	}
	if _, img, err := h.files.load(testNote, id); err != nil || img.contentType != "image/png" {
		t.Fatalf("stored %+v %v", img, err)
	}

	svg := []byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`)
	for name, c := range map[string]struct {
		url  string
		body []byte
		want int
	}{
		"no such note": {h.base + "/api/notes/20261109-143012-zzzz/files/" + id, gifData, 404},
		"bad file id":  {url + strings.Repeat("a", 200), gifData, 400},
		"svg":          {url + "svg1", svg, 415},
		"text":         {url + "text1", []byte("hello"), 415},
		"too large":    {url + "big1", make([]byte, maxMacPicture+1), 413},
	} {
		if code := h.do(t, http.MethodPut, c.url, "", c.body); code != c.want {
			t.Errorf("%s: %d, want %d", name, code, c.want)
		}
	}
}
