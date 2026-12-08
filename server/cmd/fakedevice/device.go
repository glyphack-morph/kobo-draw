package main

import (
	"fmt"
	"log"
	"math/rand/v2"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// Timing of the simulated pen, as the protocol describes for the tablet.
const (
	defaultRate   = 100
	batchInterval = 50 * time.Millisecond
	batchMax      = 16
	snapshotEvery = 10 * time.Second
	deviceName    = "fakedevice"
)

// device is a simulated tablet. It keeps its own copy of the note, applies
// every event it sends to that copy, and sends a full snapshot at most every
// ten seconds while the note keeps changing.
type device struct {
	t        *hubConn
	note     *note.Note
	nextID   int
	seed     int64
	lastSnap time.Time
	strokes  int
	// rate is how many pen samples per second a stroke streams.
	rate int
	// book, when set, is sent in the kobodraw block of every snapshot.
	book *note.Book
}

func newNoteID() string {
	const chars = "abcdefghijklmnopqrstuvwxyz0123456789"
	suffix := make([]byte, 4)
	for i := range suffix {
		suffix[i] = chars[rand.IntN(len(chars))]
	}
	return time.Now().Format("20060102-150405") + "-" + string(suffix)
}

// newElement returns an element with the defaults filled, a new id when id is
// empty, a counter seed and the current time.
func (d *device) newElement(kind excalidraw.Kind, id string) excalidraw.Element {
	el := excalidraw.Defaults(kind)
	if id == "" {
		d.nextID++
		id = fmt.Sprintf("%c%d", kind[0], d.nextID)
	}
	d.seed++
	el.ID, el.Seed, el.Updated = id, d.seed, time.Now().UnixMilli()
	return el
}

// connect sends hello and logs which notes the hub already knows.
func (d *device) connect() error {
	w, err := d.t.Hello(protocol.Hello{Proto: protocol.Proto, Device: deviceName, App: "kobo-draw-fake/0.2"})
	if err != nil {
		return fmt.Errorf("hello: %w", err)
	}
	log.Printf("welcome: hub knows %d notes, hover %v", len(w.Known), w.Hover)
	return nil
}

// open sends the note snapshot and marks it active.
func (d *device) open() error {
	if err := d.snapshot(); err != nil {
		return err
	}
	return d.send(protocol.Active{Note: d.note.ID()})
}

func (d *device) snapshot() error {
	if d.book != nil {
		d.note.Kobodraw.Book = d.book
	}
	d.note.Kobodraw.Updated = time.Now().Unix()
	d.lastSnap = time.Now()
	return d.t.PutNote(d.note.Clone())
}

// send applies note events to the local copy and sends them, with element
// messages trimmed to the fields the device owns.
func (d *device) send(msgs ...protocol.Message) error {
	out := make([]protocol.Message, len(msgs))
	for i, m := range msgs {
		out[i] = wire(m)
		ev, ok := m.(protocol.NoteEvent)
		if !ok {
			continue
		}
		if err := d.note.Apply(ev); err != nil {
			return fmt.Errorf("local apply %s: %w", m.Kind(), err)
		}
		d.note.Kobodraw.Updated = time.Now().Unix()
	}
	return d.t.Send(out...)
}

// maybeSnapshot sends the safety net snapshot when ten seconds have passed.
func (d *device) maybeSnapshot() error {
	if time.Since(d.lastSnap) < snapshotEvery {
		return nil
	}
	log.Printf("safety snapshot: %d elements", len(d.note.Elements))
	return d.snapshot()
}

// stroke streams samples in real time at d.rate samples per second, sent in
// batches every 50 ms or 16 points, whichever comes first. An empty id gets a
// new one.
func (d *device) stroke(id, color string, width float64, samples []sample) error {
	if len(samples) == 0 {
		return nil
	}
	el := d.newElement(excalidraw.Freedraw, id)
	first := samples[0]
	el.X, el.Y, el.StrokeColor, el.StrokeWidth = first.X, first.Y, color, width
	el.Points, el.Pressures = []excalidraw.Point{{0, 0}}, []float64{first.P}
	if err := d.send(protocol.Begin{Note: d.note.ID(), El: el}); err != nil {
		return err
	}
	perBatch := max(1, min(batchMax, int(batchInterval*time.Duration(d.rate)/time.Second)))
	for rest := samples[1:]; len(rest) > 0; {
		n := min(perBatch, len(rest))
		time.Sleep(time.Duration(n) * time.Second / time.Duration(d.rate))
		if err := d.send(d.ptsMessage(el, rest[:n])); err != nil {
			return err
		}
		rest = rest[n:]
	}
	d.strokes++
	if err := d.send(protocol.End{Note: d.note.ID(), ID: el.ID}); err != nil {
		return err
	}
	return d.maybeSnapshot()
}

// ptsMessage makes a pts message with samples relative to the element's x, y.
func (d *device) ptsMessage(el excalidraw.Element, batch []sample) protocol.Pts {
	m := protocol.Pts{Note: d.note.ID(), ID: el.ID}
	for _, s := range batch {
		m.Points = append(m.Points, excalidraw.Point{round2(s.X - el.X), round2(s.Y - el.Y)})
		m.Pressures = append(m.Pressures, s.P)
	}
	return m
}

// add sends a complete element and waits a moment, like a person would.
func (d *device) add(el excalidraw.Element) error {
	if err := d.send(protocol.Add{Note: d.note.ID(), El: el}); err != nil {
		return err
	}
	time.Sleep(300 * time.Millisecond)
	return nil
}

func (d *device) view(scrollX, scrollY, zoom float64) error {
	return d.send(protocol.View{Note: d.note.ID(), ScrollX: scrollX, ScrollY: scrollY, Zoom: zoom})
}

func (d *device) box(kind excalidraw.Kind, color string, x, y, w, h float64) excalidraw.Element {
	el := d.newElement(kind, "")
	el.X, el.Y, el.Width, el.Height, el.StrokeColor = x, y, w, h, color
	return el
}

func (d *device) segment(kind excalidraw.Kind, color string, x1, y1, x2, y2 float64) excalidraw.Element {
	el := d.newElement(kind, "")
	el.X, el.Y, el.StrokeColor = x1, y1, color
	el.Points = []excalidraw.Point{{0, 0}, {x2 - x1, y2 - y1}}
	el.FitPoints()
	return el
}

// text makes a text element sized with the device rule: 0.6 times fontSize
// per character of the longest line, lineHeight times fontSize per line.
func (d *device) text(color string, x, y, size float64, text string) excalidraw.Element {
	el := d.newElement(excalidraw.Text, "")
	el.X, el.Y, el.StrokeColor, el.FontSize = x, y, color, size
	el.Text, el.OriginalText = text, text
	el.Width, el.Height = excalidraw.TextSize(text, size, el.LineHeight)
	return el
}
