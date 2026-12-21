package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"text/tabwriter"
	"time"

	"kobodraw/internal/hub"
)

type reportFile struct {
	kind   string
	time   time.Time
	tablet string
	path   string
	size   int64
}

func reportsCommand(args []string) error {
	return reportsCommandTo(args, os.Stdout, func(path string) error {
		return exec.Command("open", path).Start()
	})
}

func reportsCommandTo(args []string, out io.Writer, openFolder func(string) error) error {
	last, open := false, false
	cfg, _, rest, err := resolveFor(args, "reports", func(fs *flag.FlagSet) {
		fs.BoolVar(&last, "last", false, "print the newest report text")
		fs.BoolVar(&open, "open", false, "open the reports folder in Finder")
	})
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return fmt.Errorf("unexpected argument %q", rest[0])
	}
	if last && open {
		return errors.New("reports -last and -open cannot be used together")
	}
	if open {
		dir, _, err := hub.PrepareReportsDir(cfg.DataDir, cfg.ReportsDir)
		if err != nil {
			return err
		}
		return openFolder(dir)
	}
	dir, err := filepath.Abs(cfg.ReportsDir)
	if err != nil {
		return err
	}
	files, err := readReportFiles(dir)
	if err != nil {
		return err
	}
	if len(files) == 0 {
		if last {
			return errors.New("no reports found")
		}
		_, err := fmt.Fprintln(out, "No reports found.")
		return err
	}
	if last {
		f, err := os.Open(files[0].path)
		if err != nil {
			return err
		}
		defer f.Close()
		_, err = io.Copy(out, f)
		return err
	}

	w := tabwriter.NewWriter(out, 0, 4, 2, ' ', 0)
	if _, err := fmt.Fprintln(w, "TIME\tKIND\tTABLET\tSIZE\tPATH"); err != nil {
		return err
	}
	limit := min(len(files), 20)
	for _, file := range files[:limit] {
		if _, err := fmt.Fprintf(w, "%s\t%s\t%s\t%d bytes\t%s\n", file.time.Format("2006-01-02 15:04:05 UTC"), file.kind, file.tablet, file.size, file.path); err != nil {
			return err
		}
	}
	return w.Flush()
}

func readReportFiles(dir string) ([]reportFile, error) {
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	files := make([]reportFile, 0, len(entries))
	for _, entry := range entries {
		if !entry.Type().IsRegular() {
			continue
		}
		kind, at, tablet, ok := hub.ParseReportName(entry.Name())
		if !ok {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		files = append(files, reportFile{
			kind: kind, time: at, tablet: tablet,
			path: filepath.Join(dir, entry.Name()), size: info.Size(),
		})
	}
	slices.SortFunc(files, func(a, b reportFile) int {
		if cmp := b.time.Compare(a.time); cmp != 0 {
			return cmp
		}
		return -strings.Compare(a.path, b.path)
	})
	return files, nil
}
