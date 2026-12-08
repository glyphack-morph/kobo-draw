package main

import (
	"bytes"
	"net/http"
	"testing"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/excalidraw"
	"kobodraw/internal/hub"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// startPaired runs a hub with one paired tablet and connects the fake
// tablet to it.
func startPaired(t *testing.T) (*hub.Hub, *device) {
	t.Helper()
	return startPairedWith(t, hub.Config{}, nil)
}

// startPairedWith is startPaired with the export settings of cfg and the
// fake tablet naming book.
func startPairedWith(t *testing.T, cfg hub.Config, book *note.Book) (*hub.Hub, *device) {
	t.Helper()
	data := t.TempDir()
	tablets, err := auth.OpenTablets(data)
	if err != nil {
		t.Fatal(err)
	}
	_, token, err := tablets.Add("Fake tablet")
	if err != nil {
		t.Fatal(err)
	}
	cfg.HTTPAddr, cfg.TCPAddr, cfg.DataDir = "127.0.0.1:0", "127.0.0.1:0", data
	h, err := hub.New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { h.Close() })
	c, err := connect(pairingState{Addr: h.TCPAddr().String(), Fingerprint: h.Fingerprint(), Token: token})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	d := &device{t: c, rate: defaultRate, book: book}
	if err := d.connect(); err != nil {
		t.Fatal(err)
	}
	d.note = note.New(newNoteID(), "Pictures", time.Now().Unix())
	if err := d.open(); err != nil {
		t.Fatal(err)
	}
	return h, d
}

// get reads a hub path with the local token.
func get(t *testing.T, h *hub.Hub, path string) []byte {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, "http://"+h.HTTPAddr().String()+path, nil)
	req.Header.Set("Authorization", "Bearer "+h.LocalToken())
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var buf bytes.Buffer
	buf.ReadFrom(resp.Body)
	return buf.Bytes()
}

func TestFakeTabletPlacesPicture(t *testing.T) {
	h, d := startPaired(t)
	if err := picture(d); err != nil {
		t.Fatal(err)
	}
	id := d.note.FileIDs()[0]
	if got := get(t, h, "/api/notes/"+d.note.ID()+"/files/"+id); !bytes.Equal(got, testPicture(320, 200)) {
		t.Fatalf("hub holds %d other bytes", len(got))
	}
	doc := get(t, h, "/api/notes/"+d.note.ID()+".excalidraw")
	if !bytes.Contains(doc, []byte(`"fileId":"`+id+`"`)) || !bytes.Contains(doc, []byte(`"dataURL":"data:image/png;base64,`)) {
		t.Fatalf("export without the picture: %.300s", doc)
	}
}

func TestFakeTabletPlacesScreenPicture(t *testing.T) {
	h, d := startPaired(t)
	pic := testPicture(126, 168)
	req, _ := http.NewRequest(http.MethodPost, "http://"+h.HTTPAddr().String()+"/api/notes/"+d.note.ID()+"/background", bytes.NewReader(pic))
	req.Header.Set("Authorization", "Bearer "+h.LocalToken())
	resp, err := http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusNoContent {
		t.Fatalf("POST background: %v %v", resp, err)
	}
	resp.Body.Close()
	var b protocol.Background
	select {
	case b = <-d.t.Backgrounds():
	case <-time.After(3 * time.Second):
		t.Fatal("no background message")
	}
	if err := placeScreen(d, b); err != nil {
		t.Fatal(err)
	}
	el := d.note.Elements[0]
	if el.Type != excalidraw.Image || el.FileID != fileID(pic) || el.Width != 126 || el.Height != 168 || !el.Locked {
		t.Fatalf("screen element %+v", el)
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		status := get(t, h, "/api/notes/"+d.note.ID()+"/background.png")
		if bytes.Contains(status, []byte("no background")) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the hub kept the taken background")
		}
		time.Sleep(20 * time.Millisecond)
	}
}
