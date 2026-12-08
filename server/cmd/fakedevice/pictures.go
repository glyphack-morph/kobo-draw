package main

import (
	"bufio"
	"bytes"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"log"
	"net"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// Pictures: the fake tablet places pictures like the real one. A picture
// is an image element plus its bytes, which go to the hub on a files
// connection of their own (put_file); a Mac screen picture is fetched the
// same way (get_file) and placed below everything.

// fileID is the id Excalidraw gives a picture: the SHA-1 of its bytes.
func fileID(data []byte) string {
	sum := sha1.Sum(data)
	return hex.EncodeToString(sum[:])
}

// testPicture is a w by h PNG with a colour gradient and a dark frame.
func testPicture(w, h int) []byte {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := color.RGBA{uint8(255 * x / w), uint8(255 * y / h), 160, 255}
			if x < 4 || y < 4 || x >= w-4 || y >= h-4 {
				c = color.RGBA{30, 30, 30, 255}
			}
			img.Set(x, y, c)
		}
	}
	var buf bytes.Buffer
	png.Encode(&buf, img)
	return buf.Bytes()
}

// filesConn is one files connection to the hub. The first request carries
// the token.
type filesConn struct {
	c     *hubConn
	conn  net.Conn
	r     *bufio.Reader
	first bool
}

func (c *hubConn) openFiles() (*filesConn, error) {
	conn, err := c.pairing.dial()
	if err != nil {
		return nil, err
	}
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	return &filesConn{c: c, conn: conn, r: bufio.NewReader(conn), first: true}, nil
}

func (f *filesConn) token() string {
	if !f.first {
		return ""
	}
	f.first = false
	return f.c.pairing.Token
}

func (f *filesConn) Close() error { return f.conn.Close() }

// put sends one picture and waits for the hub to confirm it.
func (f *filesConn) put(noteID, id, typ string, data []byte) error {
	line, err := protocol.EncodeLine(protocol.PutFile{Note: noteID, File: id, Type: typ, Size: len(data), Token: f.token()})
	if err != nil {
		return err
	}
	if _, err := f.conn.Write(append(line, data...)); err != nil {
		return err
	}
	msg, err := f.readMessage()
	if err != nil {
		return err
	}
	r, ok := msg.(protocol.FileStored)
	if !ok {
		return fmt.Errorf("hub answered %s instead of file_stored", msg.Kind())
	}
	if r.Error != "" {
		return errors.New(r.Error)
	}
	return nil
}

// get downloads one picture.
func (f *filesConn) get(noteID, id string) (protocol.Image, []byte, error) {
	if err := writeLine(f.conn, protocol.GetFile{Note: noteID, File: id, Token: f.token()}); err != nil {
		return protocol.Image{}, nil, err
	}
	msg, err := f.readMessage()
	if err != nil {
		return protocol.Image{}, nil, err
	}
	img, ok := msg.(protocol.Image)
	if !ok {
		return protocol.Image{}, nil, fmt.Errorf("hub answered %s instead of image", msg.Kind())
	}
	if img.Error != "" {
		return img, nil, errors.New(img.Error)
	}
	data := make([]byte, img.Size)
	if _, err := io.ReadFull(f.r, data); err != nil {
		return img, nil, fmt.Errorf("read picture bytes: %w", err)
	}
	return img, data, nil
}

func (f *filesConn) readMessage() (protocol.Message, error) {
	line, err := f.r.ReadBytes('\n')
	if err != nil {
		return nil, err
	}
	msg, err := protocol.Parse(line)
	if err != nil {
		return nil, err
	}
	if denied, ok := msg.(protocol.Denied); ok {
		return nil, fmt.Errorf("the hub denied the token: %s", denied.Reason)
	}
	return msg, nil
}

// imageElement is a locked picture of the file id covering the box.
func (d *device) imageElement(id string, x, y, w, h float64, role string) excalidraw.Element {
	el := d.newElement(excalidraw.Image, "")
	el.ID = fmt.Sprintf("i%d", d.nextID)
	el.X, el.Y, el.Width, el.Height, el.FileID, el.Locked = x, y, w, h, id, true
	custom := map[string]any{"kobodraw": true}
	if role != "" {
		custom["kobodraw_role"] = role
	}
	el.CustomData, _ = json.Marshal(custom)
	return el
}

// remember adds a picture to the note's files map.
func (d *device) remember(id, typ string) {
	if d.note.Files == nil {
		d.note.Files = note.Files{}
	}
	now := time.Now().UnixMilli()
	d.note.Files[id] = note.FileMeta{MimeType: typ, ID: id, Created: now, LastRetrieved: now}
}

// picture places a generated picture on the page: the element goes over
// the stroke connection, the bytes over a files connection.
func picture(d *device) error {
	data := testPicture(320, 200)
	id := fileID(data)
	el := d.imageElement(id, 720, 420, 320, 200, "")
	d.remember(id, "image/png")
	if err := d.add(el); err != nil {
		return err
	}
	f, err := d.t.openFiles()
	if err != nil {
		return err
	}
	defer f.Close()
	if err := f.put(d.note.ID(), id, "image/png", data); err != nil {
		return fmt.Errorf("put_file: %w", err)
	}
	log.Printf("placed picture %s (%d bytes) as %s", id, len(data), el.ID)
	return d.snapshot()
}

// placeScreen fetches the screen picture a background message names and
// places it below everything, over the area the view shows, then tells the
// hub it was taken.
func placeScreen(d *device, b protocol.Background) error {
	f, err := d.t.openFiles()
	if err != nil {
		return err
	}
	defer f.Close()
	img, data, err := f.get(b.Note, b.File)
	if err != nil {
		return fmt.Errorf("get_file: %w", err)
	}
	log.Printf("get_file: %s %dx%d, %d bytes", img.Type, img.W, img.H, len(data))
	zoom := d.note.AppState.Zoom.Value
	el := d.imageElement(b.File, -d.note.AppState.ScrollX, -d.note.AppState.ScrollY,
		float64(img.W)/zoom, float64(img.H)/zoom, "screen")
	d.remember(b.File, img.Type)
	d.note.Elements = append([]excalidraw.Element{el}, d.note.Elements...)
	if err := d.snapshot(); err != nil {
		return err
	}
	log.Printf("placed the screen picture as %s", el.ID)
	return d.t.Send(protocol.Background{Note: b.Note, Rev: b.Rev, Taken: true})
}
