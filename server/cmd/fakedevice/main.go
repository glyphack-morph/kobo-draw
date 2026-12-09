// Command fakedevice pretends to be the tablet. It pairs with the hub like
// the tablet does, then connects over TLS, sends hello and a note document,
// and draws synthetic handwriting in real time: strokes at 100 samples per
// second sent every 50 ms, shapes, text and view changes. It can also replay
// a note file and try the aiming aids: hover positions and a screenshot
// request, and place pictures, or send a text file as a speed report.
package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"time"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

type options struct {
	addr       string
	statePath  string
	pair       bool
	name       string
	notePath   string
	loop       bool
	hover      bool
	screenshot bool
	picture    bool
	rate       int
	load       time.Duration
	book       string
	authors    []string
	report     string
	find       string
}

func parseFlags() options {
	var o options
	flag.StringVar(&o.addr, "addr", "127.0.0.1:8788", "hub address for -pair")
	flag.StringVar(&o.statePath, "state", defaultStatePath(), "file keeping the pairing: hub address, pinned certificate and token")
	flag.BoolVar(&o.pair, "pair", false, "pair with the hub at -addr, save the pairing in -state and exit")
	flag.StringVar(&o.name, "name", "Fake tablet", "name shown on the Mac when pairing")
	flag.StringVar(&o.notePath, "note", "", "replay this note file (.excalidraw with a kobodraw block) instead of synthetic strokes")
	flag.BoolVar(&o.loop, "loop", false, "keep drawing new strokes until stopped")
	flag.BoolVar(&o.hover, "hover", false, "after drawing, send hover positions around a circle for about 8 seconds")
	flag.BoolVar(&o.screenshot, "screenshot", false, "after drawing, ask for a screenshot and place the picture the hub sends back")
	flag.BoolVar(&o.picture, "picture", false, "after drawing, place a generated picture and send its bytes on a files connection")
	flag.IntVar(&o.rate, "rate", defaultRate, "pen samples per second while a stroke is drawn")
	flag.DurationVar(&o.load, "load", 0, "write without pauses for this long, with hover positions at 30 per second between strokes")
	flag.StringVar(&o.book, "book", "", "send the note as written in the book of this title: a book in its kobodraw block and a book position in the customData of its text")
	flag.Func("author", "an author of the -book; repeat for more", func(s string) error {
		o.authors = append(o.authors, s)
		return nil
	})
	flag.StringVar(&o.report, "report", "", "send the text of this file as a speed report, print the hub's answer and exit without drawing")
	flag.StringVar(&o.find, "find", "", "search for hubs like the tablet's Find the Mac on this network: send the find request to this address (for example 255.255.255.255:8788), print the hubs that answer and exit")
	flag.Parse()
	if o.find != "" && (o.pair || o.report != "" || o.loop || o.hover || o.screenshot || o.picture || o.load > 0 || o.notePath != "" || o.book != "") {
		log.Fatal("-find prints the hubs that answer and exits, so it cannot be combined with other options")
	}
	if o.report != "" && (o.pair || o.loop || o.hover || o.screenshot || o.picture || o.load > 0 || o.notePath != "" || o.book != "") {
		log.Fatal("-report sends a report and exits without drawing, so it cannot be combined with -pair or the drawing options")
	}
	if o.loop && (o.hover || o.screenshot || o.picture) {
		log.Fatal("-hover, -screenshot and -picture run after drawing, so they cannot be combined with -loop")
	}
	if o.rate < 1 {
		log.Fatal("-rate must be at least 1")
	}
	if o.load > 0 && (o.loop || o.notePath != "") {
		log.Fatal("-load cannot be combined with -loop or -note")
	}
	if len(o.authors) > 0 && o.book == "" {
		log.Fatal("-author needs -book")
	}
	return o
}

// pairNow pairs with the hub and saves the pairing.
func pairNow(o options) {
	p, err := pairWithHub(o.addr, o.name)
	if err != nil {
		log.Fatal(err)
	}
	if err := p.save(o.statePath); err != nil {
		log.Fatal(err)
	}
	log.Printf("paired with %s at %s; saved in %s", p.Hub, p.Addr, o.statePath)
}

func main() {
	o := parseFlags()
	if o.find != "" {
		printHubs(o.find, o.statePath)
		return
	}
	if o.pair {
		pairNow(o)
		return
	}
	p, err := loadPairing(o.statePath)
	if err != nil {
		log.Fatal(err)
	}
	t, err := connect(p)
	if err != nil {
		log.Fatal(err)
	}
	defer t.Close()
	if o.report != "" {
		if err := sendReport(t, o.report); err != nil {
			log.Fatal(err)
		}
		return
	}
	d := &device{t: t, rate: o.rate}
	if o.book != "" {
		d.book = fakeBook(o.book, o.authors)
	}
	if err := d.connect(); err != nil {
		log.Fatal(err)
	}
	switch {
	case o.load > 0:
		err = load(d, o.load)
	case o.notePath != "":
		err = replay(d, o.notePath)
	default:
		err = draw(d, o.loop)
	}
	if err != nil {
		log.Fatal(err)
	}
	if err := d.snapshot(); err != nil {
		log.Fatal(err)
	}
	if err := aids(d, o); err != nil {
		log.Fatal(err)
	}
	time.Sleep(200 * time.Millisecond)
	log.Printf("done: note %s, %d strokes, %d elements", d.note.ID(), d.strokes, len(d.note.Elements))
}

// aids runs the picture, hover and screenshot tests the options ask for.
func aids(d *device, o options) error {
	if o.picture {
		if err := picture(d); err != nil {
			return err
		}
	}
	if o.hover {
		if err := hover(d); err != nil {
			return err
		}
	}
	if o.screenshot {
		return screenshot(d)
	}
	return nil
}

// draw writes the synthetic page, plus shapes, text and view changes. With
// loop it keeps writing new pages below the last one.
func draw(d *device, loop bool) error {
	d.note = note.New(newNoteID(), "Fake device "+time.Now().Format("15:04:05"), time.Now().Unix())
	d.note.Kobodraw.Device = deviceName
	if err := d.open(); err != nil {
		return err
	}
	log.Printf("drawing into note %s", d.note.ID())
	for round := 0; ; round++ {
		if err := drawPage(d, round); err != nil {
			return err
		}
		if !loop {
			return nil
		}
	}
}

func drawPage(d *device, round int) error {
	top := 60 + float64(round)*420
	for _, s := range page(top) {
		if err := d.stroke("", s.color, s.width, s.samples); err != nil {
			return err
		}
		time.Sleep(150 * time.Millisecond)
	}
	shapes := []excalidraw.Element{
		d.box(excalidraw.Rectangle, "#1e1e1e", 720, top, 220, 130),
		d.box(excalidraw.Ellipse, "#1971c2", 980, top, 180, 130),
		d.segment(excalidraw.Arrow, "#e03131", 940, top+220, 760, top+150),
		d.segment(excalidraw.Line, "#868e96", 60, top+300, 1160, top+300),
		d.bookRef(d.text("#1e1e1e", 735, top+45, 28, fmt.Sprintf("page %d", round+1)), round+1),
		d.text("#2f9e44", 980, top+200, 20, "two lines\nof text"),
	}
	for _, el := range shapes {
		if err := d.add(el); err != nil {
			return err
		}
	}
	if err := d.view(0, -(top - 40), 1); err != nil {
		return err
	}
	time.Sleep(300 * time.Millisecond)
	return d.view(20, -(top - 60), 0.8)
}

// replay sends an empty copy of the note from the file, then streams its
// freedraw elements as live pen input and its other elements as add messages.
func replay(d *device, path string) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	src, err := note.Decode(b)
	if err != nil {
		return err
	}
	d.note = note.New(src.ID(), src.Name(), src.Kobodraw.Created)
	d.note.AppState = src.AppState
	d.note.Kobodraw.Device = deviceName
	if err := d.open(); err != nil {
		return err
	}
	log.Printf("replaying %d elements into note %s", len(src.Elements), src.ID())
	for _, el := range src.Elements {
		if err := replayElement(d, el); err != nil {
			return err
		}
	}
	return nil
}

func replayElement(d *device, el excalidraw.Element) error {
	if el.Type != excalidraw.Freedraw {
		return d.add(el)
	}
	samples := make([]sample, len(el.Points))
	for i, p := range el.Points {
		samples[i] = sample{el.X + p[0], el.Y + p[1], excalidraw.DefaultPressure}
		if i < len(el.Pressures) {
			samples[i].P = el.Pressures[i]
		}
	}
	return d.stroke(el.ID, el.StrokeColor, el.StrokeWidth, samples)
}
