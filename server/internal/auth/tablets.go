package auth

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"kobodraw/internal/store"
)

const tabletsFile = "tablets.json"

// Tablet is one paired tablet. Hash is the SHA-256 of its token; the token
// itself is never stored on the Mac.
type Tablet struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Hash  string `json:"hash"`
	Added int64  `json:"added"`
}

// HashToken returns the SHA-256 of a token as lowercase hex.
func HashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// Tablets is the list of paired tablets, kept in a file readable only by
// the user. Every method reads the file again when it changed on disk, so
// an edit made while the hub runs, for example by kobodraw-hub forget, takes
// effect and is never written over.
type Tablets struct {
	path  string
	mu    sync.Mutex
	list  []Tablet
	stamp fileStamp
}

type tabletsDoc struct {
	Tablets []Tablet `json:"tablets"`
}

// OpenTablets reads the paired tablets list of a data folder. A missing
// file is an empty list.
func OpenTablets(dir string) (*Tablets, error) {
	t := &Tablets{path: filepath.Join(dir, tabletsFile)}
	t.mu.Lock()
	defer t.mu.Unlock()
	if err := t.refresh(); err != nil {
		return nil, err
	}
	return t, nil
}

// refresh reads the file again when its time or size changed. A missing
// file is an empty list. The caller holds mu.
func (t *Tablets) refresh() error {
	info, err := os.Stat(t.path)
	if errors.Is(err, os.ErrNotExist) {
		t.list, t.stamp = nil, fileStamp{}
		return nil
	}
	if err != nil {
		return fmt.Errorf("read paired tablets: %w", err)
	}
	if t.stamp.same(info) {
		return nil
	}
	b, err := os.ReadFile(t.path)
	if err != nil {
		return fmt.Errorf("read paired tablets: %w", err)
	}
	var doc tabletsDoc
	if err := json.Unmarshal(b, &doc); err != nil {
		return fmt.Errorf("read paired tablets %s: %w", t.path, err)
	}
	t.list, t.stamp = doc.Tablets, stampOf(info)
	return nil
}

// Refresh reads the file again when it changed on disk.
func (t *Tablets) Refresh() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.refresh()
}

// List returns a copy of the paired tablets in the order they were added.
// When the file cannot be read the list last read is used.
func (t *Tablets) List() []Tablet {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.refresh()
	return append([]Tablet(nil), t.list...)
}

// Has reports whether a tablet with this id is paired.
func (t *Tablets) Has(id string) bool {
	for _, tab := range t.List() {
		if tab.ID == id {
			return true
		}
	}
	return false
}

// Add pairs a new tablet and returns it with its token. Only the hash of
// the token is written to disk.
func (t *Tablets) Add(name string) (Tablet, string, error) {
	token := RandomHex(tokenBytes)
	tab := Tablet{ID: RandomHex(4), Name: name, Hash: HashToken(token), Added: time.Now().Unix()}
	t.mu.Lock()
	defer t.mu.Unlock()
	if err := t.refresh(); err != nil {
		return Tablet{}, "", err
	}
	list := append(append([]Tablet(nil), t.list...), tab)
	if err := t.save(list); err != nil {
		return Tablet{}, "", err
	}
	t.list = list
	return tab, token, nil
}

// Lookup returns the tablet whose token this is.
func (t *Tablets) Lookup(token string) (Tablet, bool) {
	if token == "" {
		return Tablet{}, false
	}
	hash := []byte(HashToken(token))
	t.mu.Lock()
	defer t.mu.Unlock()
	t.refresh()
	for _, tab := range t.list {
		if subtle.ConstantTimeCompare(hash, []byte(tab.Hash)) == 1 {
			return tab, true
		}
	}
	return Tablet{}, false
}

// Remove forgets the tablet with this id and returns it.
func (t *Tablets) Remove(id string) (Tablet, bool, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if err := t.refresh(); err != nil {
		return Tablet{}, false, err
	}
	for i, tab := range t.list {
		if tab.ID != id {
			continue
		}
		list := append(append([]Tablet(nil), t.list[:i]...), t.list[i+1:]...)
		if err := t.save(list); err != nil {
			return Tablet{}, false, err
		}
		t.list = list
		return tab, true, nil
	}
	return Tablet{}, false, nil
}

func (t *Tablets) save(list []Tablet) error {
	if list == nil {
		list = []Tablet{}
	}
	b, err := json.MarshalIndent(tabletsDoc{Tablets: list}, "", "  ")
	if err != nil {
		return err
	}
	if err := store.WriteFileMode(t.path, append(b, '\n'), store.PrivateFile); err != nil {
		return fmt.Errorf("write paired tablets: %w", err)
	}
	info, err := os.Stat(t.path)
	if err != nil {
		return fmt.Errorf("write paired tablets: %w", err)
	}
	t.stamp = stampOf(info)
	return nil
}
