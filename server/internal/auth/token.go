package auth

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"kobodraw/internal/store"
)

const (
	localTokenFile = "local-token"
	// tokenBytes is the size of every random token before hex encoding.
	tokenBytes = 32
)

// RandomHex returns n random bytes as lowercase hex.
func RandomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(fmt.Sprintf("read random bytes: %v", err))
	}
	return hex.EncodeToString(b)
}

// LocalTokenPath is where the local token of a data folder lives.
func LocalTokenPath(dir string) string {
	return filepath.Join(dir, localTokenFile)
}

// SharedFiles are the files of a data folder that kobodraw-hub commands
// change while the hub runs: the local token and the list of tablets.
func SharedFiles(dir string) []string {
	return []string{LocalTokenPath(dir), filepath.Join(dir, tabletsFile)}
}

// ReadLocalToken returns the local token of a data folder, making one when
// the file does not exist yet.
func ReadLocalToken(dir string) (string, error) {
	path := LocalTokenPath(dir)
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return NewLocalToken(dir)
	}
	if err != nil {
		return "", fmt.Errorf("read local token: %w", err)
	}
	token := strings.TrimSpace(string(b))
	if len(token) < 2*tokenBytes {
		return "", fmt.Errorf("%s holds no valid token; make a new one with: kobodraw-hub token -new", path)
	}
	return token, nil
}

// NewLocalToken writes a new random local token and returns it.
func NewLocalToken(dir string) (string, error) {
	token := RandomHex(tokenBytes)
	if err := store.WriteFileMode(LocalTokenPath(dir), []byte(token+"\n"), store.PrivateFile); err != nil {
		return "", fmt.Errorf("write local token: %w", err)
	}
	return token, nil
}

// LocalToken is the secret clients on this Mac send to port 8787. It keeps
// the value read from the file and reads the file again when Reload sees
// that it changed.
type LocalToken struct {
	dir   string
	mu    sync.Mutex
	value string
	stamp fileStamp
}

// OpenLocalToken reads the local token of a data folder, making one on
// first use.
func OpenLocalToken(dir string) (*LocalToken, error) {
	t := &LocalToken{dir: dir}
	if _, err := t.Reload(); err != nil {
		return nil, err
	}
	return t, nil
}

// Check reports whether s is the current token, in constant time.
func (t *LocalToken) Check(s string) bool {
	t.mu.Lock()
	value := t.value
	t.mu.Unlock()
	return value != "" && subtle.ConstantTimeCompare([]byte(s), []byte(value)) == 1
}

// Value returns the current token.
func (t *LocalToken) Value() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.value
}

// Reload reads the file again when its time or size changed and reports
// whether the token is now different. A missing file gets a new token.
func (t *LocalToken) Reload() (bool, error) {
	info, err := os.Stat(LocalTokenPath(t.dir))
	if err == nil && t.unchanged(info) {
		return false, nil
	}
	value, err := ReadLocalToken(t.dir)
	if err != nil {
		return false, err
	}
	info, err = os.Stat(LocalTokenPath(t.dir))
	if err != nil {
		return false, fmt.Errorf("read local token: %w", err)
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	changed := t.value != "" && t.value != value
	t.value, t.stamp = value, stampOf(info)
	return changed, nil
}

func (t *LocalToken) unchanged(info os.FileInfo) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.value != "" && t.stamp.same(info)
}
