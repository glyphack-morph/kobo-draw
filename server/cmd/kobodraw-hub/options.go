package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"kobodraw/internal/hub"
	"kobodraw/internal/store"
)

type option struct {
	name string
	kind string
	def  func() string
	help string
	set  func(*hub.Config, string) error
	get  func(hub.Config) string
}

func boolOption(name string, def bool, help string, set func(*hub.Config, bool), get func(hub.Config) bool) option {
	return option{
		name: name, kind: "bool", def: func() string { return strconv.FormatBool(def) }, help: help,
		set: func(c *hub.Config, value string) error {
			b, err := strconv.ParseBool(value)
			if err != nil {
				return fmt.Errorf("use true or false")
			}
			set(c, b)
			return nil
		},
		get: func(c hub.Config) string { return strconv.FormatBool(get(c)) },
	}
}

var options = []option{
	{
		name: "http", kind: "address", def: func() string { return defaultHTTPAddr },
		help: "address of the page, API and WebSocket; this Mac only (localhost, 127.0.0.1 or ::1)",
		set: func(c *hub.Config, v string) error {
			if err := validateAddress(v, true); err != nil {
				return err
			}
			c.HTTPAddr = v
			return nil
		},
		get: func(c hub.Config) string { return c.HTTPAddr },
	},
	{
		name: "tcp", kind: "address", def: func() string { return ":8788" },
		help: "address tablets connect to over TLS",
		set: func(c *hub.Config, v string) error {
			if err := validateAddress(v, false); err != nil {
				return err
			}
			c.TCPAddr = v
			return nil
		},
		get: func(c hub.Config) string { return c.TCPAddr },
	},
	{
		name: "export", kind: "folder", def: func() string { return "" },
		help: "folder for exported files; empty turns export off",
		set:  func(c *hub.Config, v string) error { return setFolder(&c.ExportDir, v) },
		get:  func(c hub.Config) string { return c.ExportDir },
	},
	{
		name: "clips", kind: "folder", def: func() string { return "" },
		help: "folder for clips sent from the tablet (an SVG and an .excalidraw.md file each, .excalidraw with -obsidian=false); default Clips in the export folder, or ~/Downloads/Kobo clips without -export",
		set:  func(c *hub.Config, v string) error { return setFolder(&c.ClipsDir, v) },
		get:  func(c hub.Config) string { return c.ClipsDir },
	},
	{
		name: "reports", kind: "folder", def: func() string { return "<data>/reports" },
		help: "folder for reports received from the tablet; default <data>/reports",
		set: func(c *hub.Config, v string) error {
			if v == "" || v == "<data>/reports" {
				c.ReportsDir = filepath.Join(c.DataDir, "reports")
				return nil
			}
			folder, err := expandFolder(v)
			if err != nil {
				return err
			}
			return setFolder(&c.ReportsDir, folder)
		},
		get: func(c hub.Config) string { return c.ReportsDir },
	},
	boolOption("obsidian", true,
		"write notes and clips as name.excalidraw.md for the Obsidian Excalidraw plugin (the default; at start the hub replaces its own .excalidraw exports); -obsidian=false writes plain .excalidraw files",
		func(c *hub.Config, v bool) { c.Obsidian = v }, func(c hub.Config) bool { return c.Obsidian }),
	boolOption("no-daily-link", false,
		"with -obsidian, do not link a new note's file to the daily note of its creation day",
		func(c *hub.Config, v bool) { c.NoDailyLink = v }, func(c hub.Config) bool { return c.NoDailyLink }),
	{
		name: "book-pages", kind: "choice", def: func() string { return hub.BookPagesNoted },
		help: "pages a book canvas shows: noted (the pages with ink on them or highlights) or all (every page of the book; slow in Obsidian for a long book)",
		set: func(c *hub.Config, v string) error {
			if v != hub.BookPagesNoted && v != hub.BookPagesAll {
				return fmt.Errorf("use %s or %s", hub.BookPagesNoted, hub.BookPagesAll)
			}
			c.BookPages = v
			return nil
		},
		get: func(c hub.Config) string { return c.BookPages },
	},
	boolOption("no-handwriting", false,
		"with -obsidian, do not read handwriting, which makes it searchable in Obsidian (property kobodraw-words), and take the words out of the files again",
		func(c *hub.Config, v bool) { c.NoHandwriting = v }, func(c hub.Config) bool { return c.NoHandwriting }),
	boolOption("no-discovery", false,
		"do not answer the tablet's search for hubs on the network (UDP on the -tcp port number); the tablet then needs the address typed",
		func(c *hub.Config, v bool) { c.NoDiscovery = v }, func(c hub.Config) bool { return c.NoDiscovery }),
}

type optionFlag struct {
	value string
	bool  bool
}

func (v *optionFlag) String() string { return v.value }
func (v *optionFlag) Set(s string) error {
	v.value = s
	return nil
}
func (v *optionFlag) IsBoolFlag() bool { return v.bool }

func findOption(name string) (option, bool) {
	for _, o := range options {
		if o.name == name {
			return o, true
		}
	}
	return option{}, false
}

func optionNames() []string {
	names := make([]string, len(options))
	for i, o := range options {
		names[i] = o.name
	}
	return names
}

func configPath(data string) string { return filepath.Join(data, "config.json") }

func readConfig(data string) (map[string]string, error) {
	path := configPath(data)
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]string{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("config file %s: %w", path, err)
	}
	values := map[string]string{}
	if err := json.Unmarshal(b, &values); err != nil {
		return nil, fmt.Errorf("config file %s: %w", path, err)
	}
	if values == nil {
		return nil, fmt.Errorf("config file %s: expected an object of option names and string values", path)
	}
	for name := range values {
		if _, ok := findOption(name); !ok {
			return nil, fmt.Errorf("config file %s: unknown option %q (options: %s)", path, name, strings.Join(optionNames(), ", "))
		}
	}
	return values, nil
}

func saveConfig(data string, values map[string]string) error {
	path := configPath(data)
	if err := os.MkdirAll(data, store.PrivateDir); err != nil {
		return fmt.Errorf("config file %s: create data folder: %w", path, err)
	}
	b, err := json.MarshalIndent(values, "", "  ")
	if err != nil {
		return fmt.Errorf("config file %s: %w", path, err)
	}
	b = append(b, '\n')
	if err := store.WriteFileMode(path, b, store.PrivateFile); err != nil {
		return fmt.Errorf("config file %s: %w", path, err)
	}
	return nil
}

func validateAddress(value string, localOnly bool) error {
	host, portText, err := net.SplitHostPort(value)
	if err != nil {
		return fmt.Errorf("invalid address %q: %w", value, err)
	}
	port, err := strconv.Atoi(portText)
	if err != nil || port < 0 || port > 65535 {
		return fmt.Errorf("invalid port in address %q", value)
	}
	if localOnly && host != "localhost" && host != "127.0.0.1" && host != "::1" {
		return fmt.Errorf("HTTP address must be localhost, 127.0.0.1 or ::1")
	}
	return nil
}

func expandFolder(value string) (string, error) {
	if value == "" {
		return "", nil
	}
	if value == "~" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		value = home
	} else if strings.HasPrefix(value, "~/") {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		value = filepath.Join(home, value[2:])
	}
	return filepath.Abs(value)
}

func setFolder(dest *string, value string) error {
	if strings.IndexByte(value, 0) >= 0 {
		return fmt.Errorf("folder path contains a null byte")
	}
	*dest = value
	return nil
}

// resolveWith registers the shared option flags, applies defaults, saved
// values, then explicit flags, in that order. Additional command flags may be
// registered by add. Positional arguments are returned for commands such as
// forget.
func resolveWith(args []string, add func(*flag.FlagSet)) (hub.Config, map[string]string, []string, error) {
	return resolveFor(args, "run", add)
}

func resolveFor(args []string, command string, add func(*flag.FlagSet)) (hub.Config, map[string]string, []string, error) {
	fs := flag.NewFlagSet("kobodraw-hub", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	fs.Usage = func() {
		if help, ok := commandHelpText(command); ok {
			fmt.Fprint(os.Stderr, help)
		}
	}
	data := defaultDataDir()
	fs.StringVar(&data, "data", data, "folder holding the notes, the certificate, the tokens and the paired tablets")
	values := make(map[string]*optionFlag, len(options))
	for _, o := range options {
		v := &optionFlag{value: o.def(), bool: o.kind == "bool"}
		values[o.name] = v
		fs.Var(v, o.name, o.help)
	}
	if add != nil {
		add(fs)
	}
	if err := fs.Parse(args); err != nil {
		return hub.Config{}, nil, nil, err
	}

	cfg := hub.Config{DataDir: data}
	source := make(map[string]string, len(options))
	for _, o := range options {
		if err := o.set(&cfg, o.def()); err != nil {
			return hub.Config{}, nil, nil, fmt.Errorf("default -%s: %w", o.name, err)
		}
		source[o.name] = "default"
	}
	saved, err := readConfig(data)
	if err != nil {
		return hub.Config{}, nil, nil, err
	}
	for _, o := range options {
		if value, ok := saved[o.name]; ok {
			if err := o.set(&cfg, value); err != nil {
				return hub.Config{}, nil, nil, fmt.Errorf("config file %s: option %q: %w", configPath(data), o.name, err)
			}
			source[o.name] = "saved"
		}
	}
	var flagErr error
	fs.Visit(func(f *flag.Flag) {
		if o, ok := findOption(f.Name); ok {
			if err := o.set(&cfg, values[o.name].value); err != nil {
				flagErr = fmt.Errorf("-%s: %w", o.name, err)
			} else {
				source[o.name] = "flag"
			}
		}
	})
	if flagErr != nil {
		return hub.Config{}, nil, nil, flagErr
	}
	return cfg, source, fs.Args(), nil
}

// resolve uses the shared option table and rejects unexpected positional args.
func resolve(args []string) (hub.Config, map[string]string, error) {
	return resolveCommand(args, "run")
}

func resolveCommand(args []string, command string) (hub.Config, map[string]string, error) {
	cfg, source, rest, err := resolveFor(args, command, nil)
	if err != nil {
		return hub.Config{}, nil, err
	}
	if len(rest) != 0 {
		return hub.Config{}, nil, fmt.Errorf("unexpected argument %q", rest[0])
	}
	return cfg, source, nil
}
