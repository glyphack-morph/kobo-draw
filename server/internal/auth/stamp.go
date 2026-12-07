package auth

import (
	"os"
	"time"
)

// fileStamp is a file's modification time and size when it was last read
// or written.
type fileStamp struct {
	mod  time.Time
	size int64
}

func stampOf(info os.FileInfo) fileStamp {
	return fileStamp{mod: info.ModTime(), size: info.Size()}
}

// same reports whether info describes the file as stamped.
func (s fileStamp) same(info os.FileInfo) bool {
	return info.ModTime().Equal(s.mod) && info.Size() == s.size
}
