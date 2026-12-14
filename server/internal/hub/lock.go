package hub

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"kobodraw/internal/store"
)

// lockName is the file in the data folder that a running hub holds a lock
// on, so that a second hub on the same folder refuses to start instead of
// writing the notes and the export files beside the first. The lock is
// the system's (flock): it goes with the process, also when the hub dies.
// The file holds the process id of the hub that took it last.
const lockName = "hub.lock"

// lockData takes the lock on the data folder dir. When another hub holds
// it the error names that hub's process.
func lockData(dir string) (*os.File, error) {
	f, err := os.OpenFile(filepath.Join(dir, lockName), os.O_RDWR|os.O_CREATE, store.PrivateFile)
	if err != nil {
		return nil, fmt.Errorf("lock the data folder: %w", err)
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		holder, _ := io.ReadAll(io.LimitReader(f, 32))
		f.Close()
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return nil, fmt.Errorf("lock the data folder: %w", err)
		}
		who := "another kobodraw-hub"
		if pid, err := strconv.Atoi(strings.TrimSpace(string(holder))); err == nil {
			who += fmt.Sprintf(" (process %d)", pid)
		}
		return nil, fmt.Errorf("%s is running with the data folder %s; two hubs would both write the notes and the export files. Stop it first, or give this hub another -data", who, dir)
	}
	if err := f.Truncate(0); err == nil {
		f.WriteAt([]byte(strconv.Itoa(os.Getpid())+"\n"), 0)
	}
	return f, nil
}
