package hub

import (
	"cmp"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
	"kobodraw/internal/store"
)

const (
	// reportsDir is the folder in the data folder that holds reports.
	reportsDir = "reports"
	// maxReports is how many report files the hub keeps; older ones are
	// deleted when a new one is saved.
	maxReports = 50
	// maxReportSource is the longest tablet part of a report file name.
	maxReportSource = 32
)

// reportFileName matches exactly the names writeReport makes: kind, UTC
// time, the tablet part (reportSource) and the -N it adds when a name is
// taken, so other files in a folder the user chose are never pruned.
var reportFileName = regexp.MustCompile(`^([A-Za-z0-9_-]{1,32})-(\d{8}-\d{6})-([A-Za-z0-9_-]{1,32}(?:-\d+)?)\.txt$`)

// ParseReportName recognizes only names the hub writes and returns their
// kind, UTC time and tablet name.
func ParseReportName(name string) (string, time.Time, string, bool) {
	parts := reportFileName.FindStringSubmatch(name)
	if parts == nil {
		return "", time.Time{}, "", false
	}
	at, err := time.Parse("20060102-150405", parts[2])
	if err != nil {
		return "", time.Time{}, "", false
	}
	return parts[1], at.UTC(), parts[3], true
}

// PrepareReportsDir creates the configured reports folder with the same
// permissions used when the hub writes a report and returns its absolute path.
func PrepareReportsDir(dataDir, reportsPath string) (string, os.FileMode, error) {
	if reportsPath == "" {
		reportsPath = filepath.Join(dataDir, reportsDir)
	}
	dir, err := filepath.Abs(reportsPath)
	if err != nil {
		return "", 0, err
	}
	defaultDir, err := filepath.Abs(filepath.Join(dataDir, reportsDir))
	if err != nil {
		return "", 0, err
	}
	dirMode, fileMode := os.FileMode(0o755), os.FileMode(0o644)
	private := filepath.Clean(dir) == filepath.Clean(defaultDir)
	if private {
		dirMode, fileMode = store.PrivateDir, store.PrivateFile
	}
	_, statErr := os.Lstat(dir)
	created := errors.Is(statErr, os.ErrNotExist)
	if statErr != nil && !created {
		return "", 0, statErr
	}
	if err := os.MkdirAll(dir, dirMode); err != nil {
		return "", 0, fmt.Errorf("create reports dir: %w", err)
	}
	if created {
		if err := os.Chmod(dir, dirMode); err != nil {
			return "", 0, fmt.Errorf("set reports dir mode: %w", err)
		}
	}
	return dir, fileMode, nil
}

// saveReport writes the text of a report from tab to
// <data-dir>/reports/<kind>-<UTC time>-<tablet>.txt and answers with the
// file's name and path, or with an error when it was not saved. A report
// is not a note change: it is never broadcast and touches no note.
func (h *Hub) saveReport(tab auth.Tablet, m protocol.Report) protocol.ReportSaved {
	answer := protocol.ReportSaved{ReportKind: m.ReportKind}
	if !protocol.ValidReportKind(m.ReportKind) {
		log.Printf("report from tablet %s refused: bad kind %q", tab.Name, m.ReportKind)
		if len(m.ReportKind) > 64 {
			answer.ReportKind = ""
		}
		answer.Error = "bad kind: use 1 to 32 letters, digits, dashes and underscores"
		return answer
	}
	if len(m.Text) > protocol.MaxReportText {
		log.Printf("%s report from tablet %s refused: %d bytes, more than %d", m.ReportKind, tab.Name, len(m.Text), protocol.MaxReportText)
		answer.Error = fmt.Sprintf("report too large: %d bytes, at most %d", len(m.Text), protocol.MaxReportText)
		return answer
	}
	path, err := h.writeReport(m.ReportKind, reportSource(tab), []byte(m.Text))
	if err != nil {
		log.Printf("%s report from tablet %s: %v", m.ReportKind, tab.Name, err)
		answer.Error = "could not save the report on the Mac"
		return answer
	}
	log.Printf("%s report from tablet %s saved to %s (%d bytes)", m.ReportKind, tab.Name, path, len(m.Text))
	answer.File, answer.Path = filepath.Base(path), path
	return answer
}

// writeReport saves data under a free name in the reports folder and
// deletes the oldest reports beyond maxReports. It returns the absolute
// path of the new file.
func (h *Hub) writeReport(kind, source string, data []byte) (string, error) {
	h.reportsMu.Lock()
	defer h.reportsMu.Unlock()
	dir, fileMode, err := PrepareReportsDir(h.cfg.DataDir, h.cfg.ReportsDir)
	if err != nil {
		return "", err
	}
	base := kind + "-" + time.Now().UTC().Format("20060102-150405") + "-" + source
	path := filepath.Join(dir, base+".txt")
	for n := 2; ; n++ {
		_, err := os.Lstat(path)
		if errors.Is(err, fs.ErrNotExist) {
			break
		}
		if err != nil {
			return "", err
		}
		path = filepath.Join(dir, fmt.Sprintf("%s-%d.txt", base, n))
	}
	if err := store.WriteFileMode(path, data, fileMode); err != nil {
		return "", err
	}
	pruneReports(dir, path)
	return path, nil
}

// pruneReports deletes the oldest report files beyond maxReports, never
// the one just written.
func pruneReports(dir, keep string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		log.Printf("reports: %v", err)
		return
	}
	type report struct {
		path string
		mod  time.Time
	}
	var list []report
	for _, e := range entries {
		name := e.Name()
		if !e.Type().IsRegular() {
			continue
		}
		if _, _, _, ok := ParseReportName(name); !ok {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		list = append(list, report{filepath.Join(dir, name), info.ModTime()})
	}
	if len(list) <= maxReports {
		return
	}
	slices.SortFunc(list, func(a, b report) int {
		return cmp.Or(a.mod.Compare(b.mod), cmp.Compare(a.path, b.path))
	})
	for _, r := range list[:len(list)-maxReports] {
		if r.path == keep {
			continue
		}
		if err := os.Remove(r.path); err != nil {
			log.Printf("reports: %v", err)
		}
	}
}

// reportSource is the tablet part of a report file name: its name with
// every character other than letters, digits, dash and underscore made a
// dash, at most maxReportSource long, or its id when nothing is left.
func reportSource(tab auth.Tablet) string {
	clean := func(s string) string {
		var b strings.Builder
		for _, c := range s {
			if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' {
				b.WriteRune(c)
			} else {
				b.WriteByte('-')
			}
		}
		out := strings.Trim(b.String(), "-")
		if len(out) > maxReportSource {
			out = strings.TrimRight(out[:maxReportSource], "-")
		}
		return out
	}
	if s := clean(tab.Name); s != "" {
		return s
	}
	if s := clean(tab.ID); s != "" {
		return s
	}
	return "tablet"
}
