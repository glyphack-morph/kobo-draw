package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"kobodraw/internal/hub"
)

func testData(t *testing.T) string {
	t.Helper()
	return t.TempDir()
}

func optionValue(o option, variant int) string {
	switch o.kind {
	case "folder":
		return filepath.Join("/tmp", "kobodraw-"+o.name+string(rune('a'+variant)))
	case "bool":
		if variant == 0 {
			return "false"
		}
		return "true"
	case "address":
		if o.name == "http" {
			return []string{"127.0.0.1:1234", "[::1]:2345"}[variant]
		}
		return []string{":1234", ":2345"}[variant]
	case "choice":
		if variant == 0 {
			return hub.BookPagesAll
		}
		return hub.BookPagesNoted
	default:
		panic("unknown option kind " + o.kind)
	}
}

func TestResolvePrecedenceForEveryOption(t *testing.T) {
	data := testData(t)
	saved := map[string]string{}
	for _, o := range options {
		saved[o.name] = optionValue(o, 0)
	}
	if err := saveConfig(data, saved); err != nil {
		t.Fatal(err)
	}
	for _, o := range options {
		t.Run(o.name, func(t *testing.T) {
			cfg, source, err := resolve([]string{"-data", data})
			if err != nil {
				t.Fatal(err)
			}
			if got := o.get(cfg); got != saved[o.name] || source[o.name] != "saved" {
				t.Fatalf("saved resolution = %q from %q", got, source[o.name])
			}
			flagValue := optionValue(o, 1)
			cfg, source, err = resolve([]string{"-data", data, "-" + o.name + "=" + flagValue})
			if err != nil {
				t.Fatal(err)
			}
			if got := o.get(cfg); got != flagValue || source[o.name] != "flag" {
				t.Fatalf("flag resolution = %q from %q, want %q from flag", got, source[o.name], flagValue)
			}
		})
	}
	if err := os.Remove(configPath(data)); err != nil {
		t.Fatal(err)
	}
	cfg, source, err := resolve([]string{"-data", data})
	if err != nil {
		t.Fatal(err)
	}
	for _, o := range options {
		want := o.def()
		if o.name == "reports" {
			want = filepath.Join(data, "reports")
		}
		if got := o.get(cfg); got != want || source[o.name] != "default" {
			t.Errorf("default %s = %q from %q, want %q from default", o.name, got, source[o.name], want)
		}
	}
}

func TestConfigSetGetUnsetUnknownAndInvalid(t *testing.T) {
	data := testData(t)
	args := []string{"-data", data}
	if err := configCommandTo(append(args, "export", "~/Kobo notes"), &strings.Builder{}); err != nil {
		t.Fatal(err)
	}
	values, err := readConfig(data)
	if err != nil {
		t.Fatal(err)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(home, "Kobo notes")
	if values["export"] != want {
		t.Fatalf("saved export = %q, want %q", values["export"], want)
	}
	var output strings.Builder
	if err := configCommandTo(append(args, "export"), &output); err != nil {
		t.Fatal(err)
	}
	if output.String() != want+"\n" {
		t.Fatalf("config get output = %q", output.String())
	}
	if err := configCommandTo(append(args, "-unset", "export"), &strings.Builder{}); err != nil {
		t.Fatal(err)
	}
	cfg, source, err := resolve(args)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.ExportDir != "" || source["export"] != "default" {
		t.Fatalf("unset export = %q from %q", cfg.ExportDir, source["export"])
	}
	if err := configCommandTo(append(args, "missing"), &strings.Builder{}); err == nil || !strings.Contains(err.Error(), strings.Join(optionNames(), ", ")) {
		t.Fatalf("unknown option error = %v", err)
	}
	if err := configCommandTo(append(args, "book-pages", "sometimes"), &strings.Builder{}); err == nil || !strings.Contains(err.Error(), "use noted or all") {
		t.Fatalf("invalid value error = %v", err)
	}
}

func TestResolveRejectsBrokenUnknownAndInvalidConfig(t *testing.T) {
	data := testData(t)
	path := configPath(data)
	for _, tc := range []struct {
		name string
		body string
		want string
	}{
		{name: "broken JSON", body: "{", want: "unexpected end"},
		{name: "unknown name", body: `{"old-option":"x"}`, want: "unknown option"},
		{name: "invalid value", body: `{"book-pages":"sometimes"}`, want: "use noted or all"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := os.WriteFile(path, []byte(tc.body), 0o600); err != nil {
				t.Fatal(err)
			}
			_, _, err := resolve([]string{"-data", data})
			if err == nil || !strings.Contains(err.Error(), path) || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("resolve error = %v, want path %s and %q", err, path, tc.want)
			}
		})
	}
}

func TestInfoJSONShape(t *testing.T) {
	data := testData(t)
	info, err := resolveInfo([]string{"-data", data, "-json", "-http", "localhost:9234", "-tcp", ":9235", "-obsidian=false"})
	if err != nil {
		t.Fatal(err)
	}
	b, err := json.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(b, &raw); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"data", "token_file", "http", "url", "ws", "tcp_port", "reports", "options"} {
		if _, ok := raw[key]; !ok {
			t.Errorf("info JSON has no %q field", key)
		}
	}
	if info.HTTP != "127.0.0.1:9234" || info.URL != "http://127.0.0.1:9234" || info.WS != "ws://127.0.0.1:9234/ws" {
		t.Fatalf("local addresses: %#v", info)
	}
	if info.TCPPort != 9235 || info.Options["obsidian"] != "false" || len(info.Options) != len(options) {
		t.Fatalf("info values: %#v", info)
	}
	var tcpPort float64
	if err := json.Unmarshal(raw["tcp_port"], &tcpPort); err != nil || tcpPort != 9235 {
		t.Fatalf("tcp_port JSON is not numeric: %s (%v)", raw["tcp_port"], err)
	}
}

func TestReportsCommandReadsConfiguredFolder(t *testing.T) {
	data, dir := testData(t), filepath.Join(t.TempDir(), "tablet reports")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	older := filepath.Join(dir, "speed-20261220-120000-Kobo.txt")
	newer := filepath.Join(dir, "log-20261221-120000-Kobo.txt")
	for path, text := range map[string]string{older: "older report", newer: "newest report\n"} {
		if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(dir, "keep-me.txt"), []byte("not a report"), 0o644); err != nil {
		t.Fatal(err)
	}
	args := []string{"-data", data, "-reports", dir}

	var listing bytes.Buffer
	if err := reportsCommandTo(args, &listing, nil); err != nil {
		t.Fatal(err)
	}
	text := listing.String()
	if strings.Index(text, newer) < 0 || strings.Index(text, older) < 0 || strings.Index(text, newer) > strings.Index(text, older) || strings.Contains(text, "keep-me.txt") {
		t.Fatalf("report listing is not newest first or contains a foreign file:\n%s", text)
	}

	var last bytes.Buffer
	if err := reportsCommandTo(append(args, "-last"), &last, nil); err != nil {
		t.Fatal(err)
	}
	if last.String() != "newest report\n" {
		t.Fatalf("-last printed %q", last.String())
	}

	opened := ""
	if err := reportsCommandTo(append(args, "-open"), &bytes.Buffer{}, func(path string) error {
		opened = path
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if opened != dir {
		t.Fatalf("opened %q, want %q", opened, dir)
	}
	newDir := filepath.Join(t.TempDir(), "not made yet")
	if err := reportsCommandTo([]string{"-data", data, "-reports", newDir, "-open"}, &bytes.Buffer{}, func(path string) error {
		opened = path
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if opened != newDir {
		t.Fatalf("opened newly prepared folder %q, want %q", opened, newDir)
	}
	if info, err := os.Stat(newDir); err != nil || !info.IsDir() || info.Mode().Perm() != 0o755 {
		t.Fatalf("reports -open prepared folder with mode %v: %v", info, err)
	}
	info, err := resolveInfo([]string{"-data", data, "-json", "-reports", dir})
	if err != nil || info.Reports != dir {
		t.Fatalf("info reports folder = %q, %v; want %q", info.Reports, err, dir)
	}
}

func TestHelpAllContainsEveryOption(t *testing.T) {
	text := allHelpText()
	for _, o := range options {
		if !strings.Contains(text, o.name) || !strings.Contains(text, o.help) || !strings.Contains(text, o.def()) {
			t.Errorf("help all does not document option %q", o.name)
		}
	}
	for _, command := range commandHelps {
		if !strings.Contains(text, formatCommandHelp(command)) {
			t.Errorf("help all does not contain help for %q", command.name)
		}
	}
}

func TestRunHelpListsEveryOption(t *testing.T) {
	text, _ := commandHelpText("run")
	if !strings.HasPrefix(text, "Usage: kobodraw-hub run") {
		t.Errorf("run help starts with %q", text)
	}
	for _, o := range options {
		if !strings.Contains(text, o.help) {
			t.Errorf("run -h does not list option %q", o.name)
		}
	}
}

func TestReadmeHubHelp(t *testing.T) {
	root := filepath.Clean(filepath.Join("..", "..", ".."))
	readme, err := os.ReadFile(filepath.Join(root, "README.md"))
	if err != nil {
		t.Fatal(err)
	}
	snippet, err := os.ReadFile(filepath.Join(root, "hammerspoon", "KoboDraw.spoon2", "snippet.js"))
	if err != nil {
		t.Fatal(err)
	}
	checks := []struct {
		begin string
		end   string
		lang  string
		body  string
	}{
		{"<!-- hub-help:begin -->", "<!-- hub-help:end -->", "text", allHelpText()},
		{"<!-- hub-snippet:begin -->", "<!-- hub-snippet:end -->", "js", string(snippet)},
	}
	for _, check := range checks {
		want := check.begin + "\n```" + check.lang + "\n" + strings.TrimRight(check.body, "\n") + "\n```\n" + check.end
		start := strings.Index(string(readme), check.begin)
		end := strings.Index(string(readme), check.end)
		if start < 0 || end < start {
			t.Fatalf("README is missing %s; run mise run docs", check.begin)
		}
		end += len(check.end)
		if got := string(readme)[start:end]; got != want {
			t.Errorf("README %s block is stale; run mise run docs", check.begin)
		}
	}
}

func TestEveryOptionHasFlagAndBoolFlagsAcceptFalse(t *testing.T) {
	data := testData(t)
	args := []string{"-data", data}
	for _, o := range options {
		args = append(args, "-"+o.name+"="+optionValue(o, 1))
	}
	cfg, source, err := resolve(args)
	if err != nil {
		t.Fatal(err)
	}
	for _, o := range options {
		if source[o.name] != "flag" {
			t.Errorf("-%s was not recognized as a flag", o.name)
		}
		if got, want := o.get(cfg), optionValue(o, 1); got != want {
			t.Errorf("-%s = %q, want %q", o.name, got, want)
		}
	}
	cfg, source, err = resolve([]string{"-data", data, "-obsidian=false"})
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Obsidian || source["obsidian"] != "flag" {
		t.Fatalf("-obsidian=false resolved as %t from %q", cfg.Obsidian, source["obsidian"])
	}
	_, _, err = resolve([]string{"-data", data, "-book-pages=invalid"})
	if err == nil || errors.Is(err, flag.ErrHelp) {
		t.Fatalf("invalid option flag error = %v", err)
	}
}

func TestRunAndBareUseResolver(t *testing.T) {
	data := testData(t)
	if err := saveConfig(data, map[string]string{"no-discovery": "true"}); err != nil {
		t.Fatal(err)
	}
	for i, args := range [][]string{{"-data", data, "-no-discovery=false"}, {"-data", data, "-no-discovery"}} {
		cfg, source, err := resolve(args)
		if err != nil {
			t.Fatal(err)
		}
		if source["no-discovery"] != "flag" {
			t.Errorf("source = %q", source["no-discovery"])
		}
		if want := i == 1; cfg.NoDiscovery != want {
			t.Errorf("no-discovery = %t, want %t", cfg.NoDiscovery, want)
		}
	}
}

func TestResolveDefaultHTTPAddressIsStillLocalhost(t *testing.T) {
	cfg, _, err := resolve(nil)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.HTTPAddr != defaultHTTPAddr {
		t.Fatalf("default http address = %q", cfg.HTTPAddr)
	}
	if defaultHTTPAddr != "localhost:8787" {
		t.Fatalf("defaultHTTPAddr constant = %q", defaultHTTPAddr)
	}
}

func TestStatusCommandWithAndWithoutHub(t *testing.T) {
	data := testData(t)
	h, err := hub.New(hub.Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: data})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		h.Close()
		t.Fatal(err)
	}
	addr := h.HTTPAddr().String()
	var output strings.Builder
	if err := statusCommandTo([]string{"-data", data, "-http", addr}, &output); err != nil {
		t.Fatal(err)
	}
	if got, want := output.String(), h.ReadyText(); got != want {
		t.Fatalf("status output does not match ready text:\ngot:\n%s\nwant:\n%s", got, want)
	}
	output.Reset()
	if err := cleanCommandTo([]string{"-data", data, "-http", addr}, &output); err != nil || output.String() != "Pictures deleted: 0.\n" {
		t.Fatalf("clean: %q %v", output.String(), err)
	}
	if err := h.Close(); err != nil {
		t.Fatal(err)
	}

	var listener net.Listener
	listener, err = net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr = listener.Addr().String()
	listener.Close()
	output.Reset()
	err = statusCommandTo([]string{"-data", data, "-http", addr}, &output)
	if !errors.Is(err, errHubDown) || output.String() != "the hub is not running\n" {
		t.Fatalf("status without hub = %q, %v", output.String(), err)
	}
}
