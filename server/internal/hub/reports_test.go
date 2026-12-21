package hub

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"

	"kobodraw/internal/protocol"
)

// sendReport sends a report on a stroke connection and returns the answer.
func (d *fakeDevice) sendReport(kind, text string) protocol.ReportSaved {
	d.t.Helper()
	line, err := protocol.Encode(protocol.Report{ReportKind: kind, Text: text})
	if err != nil {
		d.t.Fatal(err)
	}
	d.send(string(line))
	for {
		if m, ok := d.read().(protocol.ReportSaved); ok {
			return m
		}
	}
}

// reportFiles lists the names in the hub's reports folder, none when it
// does not exist.
func reportFiles(t *testing.T, h *testHub) []string {
	t.Helper()
	entries, err := os.ReadDir(filepath.Join(h.cfg.DataDir, reportsDir))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

var reportName = regexp.MustCompile(`^speed-\d{8}-\d{6}-Test-tablet(-\d+)?\.txt$`)

func TestReportIsSaved(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	if !d.welcome.Reports {
		t.Fatal("welcome lacks reports")
	}
	d.send(snapshotLine("Kept", 100))
	if _, ok := d.read().(protocol.Ack); !ok {
		t.Fatal("no ack")
	}
	before := h.status()
	text := "Speed test\nping 12 ms\n\"quoted\" <tag> café\n"
	m := d.sendReport("speed", text)
	if m.Error != "" || m.ReportKind != "speed" {
		t.Fatalf("answer %#v", m)
	}
	dir, _ := filepath.Abs(filepath.Join(h.cfg.DataDir, reportsDir))
	if m.Path != filepath.Join(dir, m.File) || !filepath.IsAbs(m.Path) {
		t.Fatalf("path %q, file %q", m.Path, m.File)
	}
	if !reportName.MatchString(m.File) {
		t.Errorf("file name %q", m.File)
	}
	if b, err := os.ReadFile(m.Path); err != nil || string(b) != text {
		t.Fatalf("content %q, %v", b, err)
	}
	if info, _ := os.Stat(m.Path); info.Mode().Perm() != 0o600 {
		t.Errorf("file mode %o", info.Mode().Perm())
	}
	if info, _ := os.Stat(dir); info.Mode().Perm() != 0o700 {
		t.Errorf("folder mode %o", info.Mode().Perm())
	}
	if after := h.status(); (after.Active == nil) != (before.Active == nil) {
		t.Errorf("a report changed the active note")
	}
	list := h.store.List()
	if len(list) != 1 || list[0].Updated != 100 {
		t.Errorf("a report changed the notes: %#v", list)
	}
	if names := reportFiles(t, h); len(names) != 1 {
		t.Errorf("reports folder holds %v", names)
	}
}

func TestReportNamesDoNotCollide(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	seen := map[string]bool{}
	for range 3 {
		m := d.sendReport("speed", "x")
		if m.Error != "" || !reportName.MatchString(m.File) || seen[m.File] {
			t.Fatalf("answer %#v", m)
		}
		seen[m.File] = true
	}
	if names := reportFiles(t, h); len(names) != 3 {
		t.Errorf("reports folder holds %v", names)
	}
}

func TestReportSizeLimit(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	// Control characters and quotes grow up to six times when escaped, so
	// the line is far longer than the text.
	unit := "\x01\"<\n"
	big := strings.Repeat(unit, protocol.MaxReportText/len(unit))
	m := d.sendReport("speed", big+"x")
	if m.Error == "" || m.Path != "" || m.ReportKind != "speed" {
		t.Fatalf("1 MiB + 1 answered %#v", m)
	}
	if names := reportFiles(t, h); len(names) != 0 {
		t.Fatalf("a refused report was written: %v", names)
	}
	m = d.sendReport("speed", big)
	if m.Error != "" {
		t.Fatalf("exactly 1 MiB answered %#v", m)
	}
	if b, err := os.ReadFile(m.Path); err != nil || len(b) != protocol.MaxReportText {
		t.Fatalf("read %d bytes, %v", len(b), err)
	}
}

func TestReportBadKind(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	for _, kind := range []string{"", "speed test", "../speed", "a/b", strings.Repeat("x", 33)} {
		if m := d.sendReport(kind, "text"); m.Error == "" || m.Path != "" {
			t.Errorf("kind %q answered %#v", kind, m)
		}
	}
	if names := reportFiles(t, h); len(names) != 0 {
		t.Fatalf("reports with bad kinds were written: %v", names)
	}
}

func TestReportsKeepsFifty(t *testing.T) {
	h := startHub(t)
	dir := filepath.Join(h.cfg.DataDir, reportsDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Hour)
	for i := range maxReports {
		path := filepath.Join(dir, "speed-20260101-000000-old"+itoa(100+i)+".txt")
		if err := os.WriteFile(path, []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
		os.Chtimes(path, old, old.Add(time.Duration(i)*time.Second))
	}
	d := dialDevice(t, h)
	m := d.sendReport("speed", "new")
	if m.Error != "" {
		t.Fatalf("answer %#v", m)
	}
	names := reportFiles(t, h)
	if len(names) != maxReports {
		t.Fatalf("%d reports kept", len(names))
	}
	if _, err := os.Stat(filepath.Join(dir, "speed-20260101-000000-old100.txt")); !os.IsNotExist(err) {
		t.Errorf("the oldest report was kept: %v", err)
	}
	for _, keep := range []string{"speed-20260101-000000-old101.txt", m.File} {
		if _, err := os.Stat(filepath.Join(dir, keep)); err != nil {
			t.Errorf("%s: %v", keep, err)
		}
	}
}

func TestReportsCustomFolderAndPruneOnlyHubFiles(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "tablet reports")
	data := t.TempDir()
	h := startHubWith(t, Config{DataDir: data, ReportsDir: dir})
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Hour)
	for i := range maxReports {
		path := filepath.Join(dir, "speed-20260101-000000-old"+itoa(100+i)+".txt")
		if err := os.WriteFile(path, []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
		os.Chtimes(path, old, old.Add(time.Duration(i)*time.Second))
	}
	foreign := filepath.Join(dir, "keep-me.txt")
	lookAlikes := []string{
		"speed-20260101-000000-my notes.txt",
		"speed-20260101-000000-draft.v2.txt",
		"speed-20260101-000000-" + strings.Repeat("a", 40) + ".txt",
		"speed-20260101-000000-Kobo (2).txt",
		"speed-20260101-000000-.txt",
	}
	for _, name := range append([]string{"keep-me.txt"}, lookAlikes...) {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("keep"), 0o600); err != nil {
			t.Fatal(err)
		}
		os.Chtimes(path, old.Add(-time.Hour), old.Add(-time.Hour))
	}

	path, err := h.writeReport("log", "Kobo", []byte("new"))
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Dir(path) != dir {
		t.Fatalf("report path %q is outside configured folder %q", path, dir)
	}
	if info, err := os.Stat(path); err != nil || info.Mode().Perm() != 0o644 {
		t.Fatalf("custom report mode = %v, %v; want 0644", info, err)
	}
	if _, err := os.Stat(foreign); err != nil {
		t.Errorf("pruning removed a file the hub did not write: %v", err)
	}
	for _, name := range lookAlikes {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Errorf("pruning removed %q, which the hub did not write: %v", name, err)
		}
	}
	for _, name := range []string{"log-20260101-000000-Kobo.txt", "log-20260101-000000-Kobo-2.txt", "log-20260101-000000-My_Kobo-3-12.txt"} {
		if _, _, _, ok := ParseReportName(name); !ok {
			t.Errorf("ParseReportName(%q) does not know a name the hub writes", name)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "speed-20260101-000000-old100.txt")); !os.IsNotExist(err) {
		t.Errorf("oldest hub report was kept: %v", err)
	}
}

func TestReportNeedsAnAuthenticatedConnection(t *testing.T) {
	h := startHub(t)
	report := `{"t":"report","kind":"speed","text":"sneaky"}`
	first := dialTLS(t, h)
	first.send(report)
	if !first.closed() {
		t.Error("a report as first line left the connection open")
	}
	bad := dialTLS(t, h)
	bad.send(`{"t":"hello","proto":3,"device":"x","app":"x","token":"0000"}`, report)
	if m, ok := bad.read().(protocol.Denied); !ok || m.Reason != "unknown_token" {
		t.Fatalf("bad token: got %#v", m)
	}
	if !bad.closed() {
		t.Error("a bad token left the connection open")
	}
	none := dialTLS(t, h)
	none.send(`{"t":"hello","proto":3,"device":"x","app":"x"}`, report)
	if !none.closed() {
		t.Error("no token left the connection open")
	}
	if names := reportFiles(t, h); len(names) != 0 {
		t.Fatalf("an unauthenticated report was written: %v", names)
	}
}

// TestReportInAFolderItCannotSearch fails at once when the hub cannot
// look in the reports folder, instead of looking for a free name forever.
func TestReportInAFolderItCannotSearch(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root looks in any folder")
	}
	h := startHub(t)
	dir := filepath.Join(h.cfg.DataDir, reportsDir)
	if err := os.Mkdir(dir, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0o700) })
	done := make(chan error, 1)
	go func() {
		_, err := h.writeReport("speed", "test", []byte("x"))
		done <- err
	}()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("a report was saved in a folder the hub cannot search")
		}
	case <-time.After(3 * time.Second):
		os.Chmod(dir, 0o700) // lets the loop end
		t.Fatal("writeReport did not return")
	}
}
