package auth

import (
	"os"
	"time"
)

// fileStamp is what identified a file when it was last read or written:
// the file itself, its modification time and its size.
type fileStamp struct {
	info os.FileInfo
	mod  time.Time
	size int64
}

func stampOf(info os.FileInfo) fileStamp {
	return fileStamp{info: info, mod: info.ModTime(), size: info.Size()}
}

// same reports whether info describes the file as stamped. Files here are
// replaced by renaming a new file into place, so a new file is told apart
// even when it has the size of the old one and was written within the same
// tick of the file system's clock.
func (s fileStamp) same(info os.FileInfo) bool {
	if s.info != nil && !os.SameFile(s.info, info) {
		return false
	}
	return info.ModTime().Equal(s.mod) && info.Size() == s.size
}
