package main

import (
	"errors"
	"fmt"
	"log"
	"os"
	"time"

	"kobodraw/internal/protocol"
)

// reportWait is how long to wait for the hub to answer a report.
const reportWait = 10 * time.Second

// sendReport sends hello, then the text of the file at path as a speed
// report, like the tablet's speed test does, and prints the hub's answer.
func sendReport(t *hubConn, path string) error {
	text, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	w, err := t.Hello(protocol.Hello{Proto: protocol.Proto, Device: deviceName, App: "kobo-draw-fake/0.2"})
	if err != nil {
		return fmt.Errorf("hello: %w", err)
	}
	if !w.Reports {
		return errors.New("the hub does not take reports (its welcome has no reports:true); update the hub")
	}
	log.Printf("sending %s as a speed report: %d bytes", path, len(text))
	if err := t.Send(protocol.Report{ReportKind: "speed", Text: string(text)}); err != nil {
		return err
	}
	select {
	case m := <-t.ReportsSaved():
		line, _ := protocol.Encode(m)
		log.Printf("report_saved: %s", line)
		if m.Error != "" {
			return fmt.Errorf("the hub did not save the report: %s", m.Error)
		}
		return nil
	case <-time.After(reportWait):
		return fmt.Errorf("no report_saved within %s", reportWait)
	}
}
