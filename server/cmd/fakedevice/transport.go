package main

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/note"
	"kobodraw/internal/protocol"
)

// dialWait is how long connecting and the TLS handshake may take.
const dialWait = 5 * time.Second

// backgroundQueue is how many background messages wait for a reader,
// editQueue how many edits from the Mac.
const (
	backgroundQueue = 8
	editQueue       = 64
)

// errPinMismatch says the hub's certificate is not the one pinned at
// pairing.
var errPinMismatch = errors.New("the hub's certificate changed since pairing; pair again with -pair")

// dialHub opens a TLS connection to the hub. With a pin the certificate
// must have that fingerprint; the fingerprint seen is returned either way.
func dialHub(addr, pin string) (*tls.Conn, string, error) {
	var seen string
	cfg := &tls.Config{
		InsecureSkipVerify: true,
		MinVersion:         tls.VersionTLS12,
		VerifyConnection: func(cs tls.ConnectionState) error {
			if len(cs.PeerCertificates) == 0 {
				return errors.New("the hub sent no certificate")
			}
			seen = auth.Fingerprint(cs.PeerCertificates[0].Raw)
			if pin != "" && seen != pin {
				return errPinMismatch
			}
			return nil
		},
	}
	conn, err := tls.DialWithDialer(&net.Dialer{Timeout: dialWait}, "tcp", addr, cfg)
	if err != nil {
		return nil, "", err
	}
	return conn, seen, nil
}

// hubConn is the stroke connection to the hub, like the tablet's.
type hubConn struct {
	pairing  pairingState
	conn     *tls.Conn
	reader   *bufio.Reader
	mu       sync.Mutex
	welcomed chan protocol.Welcome
	denied   chan protocol.Denied
	bgs      chan protocol.Background
	reports  chan protocol.ReportSaved
	// edits are the lines the hub sends that change notes: edits made
	// on the Mac, which a tablet applies to its notes.
	edits chan Edit
}

// Edit is a line from the hub that changes a note: an update, a delete
// or a whole note, as sent and as read.
type Edit struct {
	Msg  protocol.Message
	Line []byte
}

func connect(p pairingState) (*hubConn, error) {
	conn, err := p.dial()
	if err != nil {
		return nil, err
	}
	c := &hubConn{pairing: p, conn: conn, reader: bufio.NewReaderSize(conn, 1<<20),
		welcomed: make(chan protocol.Welcome, 1), denied: make(chan protocol.Denied, 1),
		bgs: make(chan protocol.Background, backgroundQueue), reports: make(chan protocol.ReportSaved, 1),
		edits: make(chan Edit, editQueue)}
	go c.readLoop()
	return c, nil
}

// offer queues m on ch, dropping it when nobody is reading.
func offer(ch chan protocol.Background, m protocol.Background) {
	select {
	case ch <- m:
	default:
		log.Printf("background dropped: %+v", m)
	}
}

// readLoop logs acks and hover_on, hands welcome and denied to Hello and
// queues background and report_saved messages and the Mac's edits.
func (c *hubConn) readLoop() {
	for {
		line, err := c.reader.ReadBytes('\n')
		if err != nil {
			if err != io.EOF && !errors.Is(err, net.ErrClosed) {
				log.Printf("hub connection: %v", err)
			}
			return
		}
		msg, err := protocol.Parse(line)
		if err != nil {
			log.Printf("hub sent bad line: %v", err)
			continue
		}
		switch m := msg.(type) {
		case protocol.Welcome:
			c.welcomed <- m
		case protocol.Denied:
			log.Printf("hub denied this tablet: %s", m.Reason)
			c.denied <- m
		case protocol.Ack:
			log.Printf("ack %s updated %d", m.Note, m.Updated)
		case protocol.HoverOn:
			log.Printf("hub says hover_on: %s", bytes.TrimSpace(line))
		case protocol.Background:
			offer(c.bgs, m)
		case protocol.ReportSaved:
			select {
			case c.reports <- m:
			default:
				log.Printf("report_saved dropped: %+v", m)
			}
		case protocol.NeedFile, protocol.FileReady:
			log.Printf("hub says %s", bytes.TrimSpace(line))
		case protocol.Update, protocol.Delete, protocol.Snapshot:
			select {
			case c.edits <- Edit{Msg: m, Line: line}:
			default:
				log.Printf("edit dropped: %s", bytes.TrimSpace(line))
			}
		}
	}
}

// Hello sends hello with the device token and returns the hub's welcome.
func (c *hubConn) Hello(h protocol.Hello) (protocol.Welcome, error) {
	h.Token = c.pairing.Token
	if err := c.Send(h); err != nil {
		return protocol.Welcome{}, err
	}
	select {
	case w := <-c.welcomed:
		return w, nil
	case d := <-c.denied:
		return protocol.Welcome{}, fmt.Errorf("the hub forgot this tablet (%s); pair again with -pair", d.Reason)
	case <-time.After(5 * time.Second):
		return protocol.Welcome{}, fmt.Errorf("no welcome within 5 seconds")
	}
}

func (c *hubConn) Send(msgs ...protocol.Message) error {
	var buf bytes.Buffer
	for _, m := range msgs {
		line, err := protocol.EncodeLine(m)
		if err != nil {
			return err
		}
		buf.Write(line)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	_, err := c.conn.Write(buf.Bytes())
	return err
}

func (c *hubConn) PutNote(n *note.Note) error {
	return c.Send(protocol.Snapshot{Note: n})
}

// Backgrounds delivers background messages from the hub.
func (c *hubConn) Backgrounds() <-chan protocol.Background { return c.bgs }

// ReportsSaved delivers the hub's answers to reports.
func (c *hubConn) ReportsSaved() <-chan protocol.ReportSaved { return c.reports }

// Edits returns the update, delete and note lines the hub sent.
func (c *hubConn) Edits() <-chan Edit { return c.edits }

func (c *hubConn) Close() error {
	return c.conn.Close()
}

// FetchBackground downloads a background image on its own connection and
// returns its header and bytes.
func (c *hubConn) FetchBackground(id string, rev int) (protocol.Image, []byte, error) {
	conn, err := c.pairing.dial()
	if err != nil {
		return protocol.Image{}, nil, err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(30 * time.Second))
	if err := writeLine(conn, protocol.GetBackground{Note: id, Rev: rev, Token: c.pairing.Token}); err != nil {
		return protocol.Image{}, nil, err
	}
	r := bufio.NewReader(conn)
	header, err := r.ReadBytes('\n')
	if err != nil {
		return protocol.Image{}, nil, fmt.Errorf("read image header: %w", err)
	}
	msg, err := protocol.Parse(header)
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
	if _, err := io.ReadFull(r, data); err != nil {
		return img, nil, fmt.Errorf("read image bytes: %w", err)
	}
	return img, data, nil
}
