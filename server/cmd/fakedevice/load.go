package main

import (
	"fmt"
	"log"
	"time"

	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// hoverGap is how long the pen floats between two strokes in load mode.
const hoverGap = 300 * time.Millisecond

// load writes pages without pauses until the duration has passed. Between
// two strokes the pen hovers from the end of one stroke to the start of the
// next and sends its position at the hover rate, like a real pen.
func load(d *device, duration time.Duration) error {
	d.note = note.New(newNoteID(), "Load test "+time.Now().Format("15:04:05"), time.Now().Unix())
	d.note.Kobodraw.Device = deviceName
	if err := d.open(); err != nil {
		return err
	}
	log.Printf("load: writing into note %s for %s at %d samples per second", d.note.ID(), duration, d.rate)
	deadline := time.Now().Add(duration)
	var last *sample
	for round := 0; time.Now().Before(deadline); round++ {
		top := 60 + float64(round%4)*420
		for _, s := range page(top) {
			if time.Now().After(deadline) {
				break
			}
			if err := d.hoverBetween(last, s.samples[0]); err != nil {
				return err
			}
			if err := d.stroke("", s.color, s.width, s.samples); err != nil {
				return err
			}
			last = &s.samples[len(s.samples)-1]
		}
	}
	return nil
}

// hoverBetween sends hover positions along the straight line from one
// sample to another, then hover off as the pen touches down. With no start
// sample it only waits.
func (d *device) hoverBetween(from *sample, to sample) error {
	if from == nil {
		time.Sleep(hoverGap)
		return nil
	}
	n := int(hoverGap * hoverRate / time.Second)
	tick := time.NewTicker(time.Second / hoverRate)
	defer tick.Stop()
	for i := 1; i <= n; i++ {
		<-tick.C
		t := float64(i) / float64(n)
		x, y := from.X+(to.X-from.X)*t, from.Y+(to.Y-from.Y)*t
		if err := d.t.Send(protocol.Hover{Note: d.note.ID(), X: round2(x), Y: round2(y)}); err != nil {
			return fmt.Errorf("hover: %w", err)
		}
	}
	return d.t.Send(protocol.Hover{Note: d.note.ID(), Off: true})
}
