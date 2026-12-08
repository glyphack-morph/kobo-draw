package main

import (
	"fmt"
	"log"
	"math"
	"time"

	"kobodraw/internal/protocol"
)

// Hover simulation: positions sent 30 times per second for about 8 seconds,
// moving around a circle in scene units.
const (
	hoverRate     = 30
	hoverDuration = 8 * time.Second
	hoverRadius   = 200.0
	hoverCenterX  = 600.0
	hoverCenterY  = 400.0
	hoverTurn     = 4 * time.Second
)

// screenshotWait is how long to wait for the hub to answer a screenshot.
const screenshotWait = 15 * time.Second

// hover sends hover positions around a circle, then one off message.
func hover(d *device) error {
	id := d.note.ID()
	n := int(hoverDuration * hoverRate / time.Second)
	log.Printf("hovering over note %s: %d positions", id, n)
	tick := time.NewTicker(time.Second / hoverRate)
	defer tick.Stop()
	for i := range n {
		<-tick.C
		angle := 2 * math.Pi * float64(i) / float64(hoverTurn*hoverRate/time.Second)
		m := protocol.Hover{Note: id, X: round2(hoverCenterX + hoverRadius*math.Cos(angle)),
			Y: round2(hoverCenterY + hoverRadius*math.Sin(angle))}
		if err := d.t.Send(m); err != nil {
			return err
		}
	}
	log.Printf("hover off")
	return d.t.Send(protocol.Hover{Note: id, Off: true})
}

// screenshot asks for a background, waits for the answer and fetches the
// image when one is ready.
func screenshot(d *device) error {
	id := d.note.ID()
	log.Printf("asking for a screenshot of note %s", id)
	if err := d.t.Send(protocol.Screenshot{Note: id}); err != nil {
		return err
	}
	deadline := time.After(screenshotWait)
	for {
		select {
		case b := <-d.t.Backgrounds():
			if b.Note != id {
				continue
			}
			return showBackground(d, b)
		case <-deadline:
			return fmt.Errorf("no background within %s", screenshotWait)
		}
	}
}

// showBackground places a screen picture the hub keeps as a file in the
// note, like the tablet does, or downloads one from an older hub with
// get_background.
func showBackground(d *device, b protocol.Background) error {
	line, _ := protocol.Encode(b)
	log.Printf("background: %s", line)
	if b.Error != "" || b.Cleared {
		return nil
	}
	if b.File != "" {
		return placeScreen(d, b)
	}
	img, data, err := d.t.FetchBackground(b.Note, b.Rev)
	if err != nil {
		return err
	}
	log.Printf("get_background: %s rev %d, %dx%d, %d bytes", img.Type, img.Rev, img.W, img.H, len(data))
	return nil
}
