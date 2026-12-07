package main

import (
	"bufio"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

// pairingState is what the fake tablet keeps after pairing, like the real
// one: the hub address, the pinned fingerprint, the device token and the
// Mac's name.
type pairingState struct {
	Addr        string `json:"addr"`
	Fingerprint string `json:"fingerprint"`
	Token       string `json:"token"`
	Hub         string `json:"hub"`
}

func defaultStatePath() string {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "fakedevice-pairing.json"
	}
	return filepath.Join(dir, "kobo-draw-fake", "pairing.json")
}

func loadPairing(path string) (pairingState, error) {
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return pairingState{}, fmt.Errorf("not paired yet; run fakedevice -pair first (state file %s)", path)
	}
	if err != nil {
		return pairingState{}, err
	}
	var p pairingState
	if err := json.Unmarshal(b, &p); err != nil {
		return pairingState{}, fmt.Errorf("read %s: %w", path, err)
	}
	if len(p.Fingerprint) != 64 || p.Token == "" || p.Addr == "" {
		return pairingState{}, fmt.Errorf("%s is incomplete; pair again with -pair", path)
	}
	return p, nil
}

// dial opens a TLS connection to the paired hub, pinned to its certificate.
func (p pairingState) dial() (*tls.Conn, error) {
	conn, _, err := dialHub(p.Addr, p.Fingerprint)
	return conn, err
}

func (p pairingState) save(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), store.PrivateDir); err != nil {
		return err
	}
	b, err := json.MarshalIndent(p, "", "  ")
	if err != nil {
		return err
	}
	return store.WriteFileMode(path, append(b, '\n'), store.PrivateFile)
}

// pairWithHub runs the pairing exchange: it shows a code, waits for the Mac
// user to type it, checks the hub's proof against the certificate it sees
// and returns the new pairing state.
func pairWithHub(addr, name string) (pairingState, error) {
	conn, fp, err := dialHub(addr, "")
	if err != nil {
		return pairingState{}, err
	}
	defer conn.Close()
	code, nonce := auth.NewCode(), auth.RandomHex(16)
	if err := writeLine(conn, protocol.Pair{Name: name, Nonce: nonce}); err != nil {
		return pairingState{}, err
	}
	r := bufio.NewReader(conn)
	proved := false
	for {
		line, err := r.ReadBytes('\n')
		if err != nil {
			return pairingState{}, fmt.Errorf("the hub closed the pairing connection: %w", err)
		}
		msg, err := protocol.Parse(line)
		if err != nil {
			return pairingState{}, err
		}
		switch m := msg.(type) {
		case protocol.PairWait:
			fmt.Printf("\nPairing code: %s\nType it on the Mac, in the Hammerspoon prompt or at kobodraw-hub pair. Open for %s.\n\n",
				auth.FormatCode(code), time.Duration(m.Seconds)*time.Second)
		case protocol.PairProof:
			ex := auth.Exchange{Code: code, Fingerprint: fp, DeviceNonce: nonce, HubNonce: m.Nonce}
			if !auth.ProofsEqual(m.Proof, ex.HubProof()) {
				writeLine(conn, protocol.PairFailed{Reason: "wrong_code"})
				return pairingState{}, errors.New("the code typed on the Mac did not match")
			}
			if err := writeLine(conn, protocol.PairProof{Proof: ex.DeviceProof()}); err != nil {
				return pairingState{}, err
			}
			proved = true
		case protocol.Paired:
			if !proved {
				return pairingState{}, errors.New("the hub sent a token before proving it knows the code")
			}
			return pairingState{Addr: addr, Fingerprint: fp, Token: m.Token, Hub: m.Hub}, nil
		case protocol.PairFailed:
			return pairingState{}, pairFailure(m)
		default:
			log.Printf("pairing: ignoring %s", msg.Kind())
		}
	}
}

func pairFailure(m protocol.PairFailed) error {
	switch m.Reason {
	case "not_armed":
		return errors.New("pairing failed: pairing is not open on the Mac; run kobodraw-hub pair or pick Pair a tablet in the Hammerspoon chooser first, then try again")
	case "wait", "closed":
		return fmt.Errorf("pairing failed: %s, try again in %d seconds", m.Reason, m.Seconds)
	}
	return fmt.Errorf("pairing failed: %s", m.Reason)
}

func writeLine(w io.Writer, m protocol.Message) error {
	line, err := protocol.EncodeLine(m)
	if err != nil {
		return err
	}
	_, err = w.Write(line)
	return err
}
