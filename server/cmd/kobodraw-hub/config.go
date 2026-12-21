package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"kobodraw/internal/auth"
)

func configCommand(args []string) error { return configCommandTo(args, os.Stdout) }

func configCommandTo(args []string, out io.Writer) error {
	unset := ""
	cfg, source, rest, err := resolveFor(args, "config", func(fs *flag.FlagSet) {
		fs.StringVar(&unset, "unset", "", "remove a saved option and use its default")
	})
	if err != nil {
		return err
	}
	if unset != "" {
		if len(rest) != 0 {
			return fmt.Errorf("config -unset takes one option")
		}
		if _, ok := findOption(unset); !ok {
			return unknownOption(unset)
		}
		values, err := readConfig(cfg.DataDir)
		if err != nil {
			return err
		}
		delete(values, unset)
		if err := saveConfig(cfg.DataDir, values); err != nil {
			return err
		}
		_, err = fmt.Fprintf(out, "Unset %s. Restart the hub to use the default.\n", unset)
		return err
	}
	switch len(rest) {
	case 0:
		for _, o := range options {
			if _, err := fmt.Fprintf(out, "%-16s %-24s (%s) %s\n", o.name, o.get(cfg), source[o.name], o.help); err != nil {
				return err
			}
		}
		return nil
	case 1:
		o, ok := findOption(rest[0])
		if !ok {
			return unknownOption(rest[0])
		}
		_, err := fmt.Fprintln(out, o.get(cfg))
		return err
	case 2:
		o, ok := findOption(rest[0])
		if !ok {
			return unknownOption(rest[0])
		}
		value := rest[1]
		if o.kind == "folder" {
			value, err = expandFolder(value)
			if err != nil {
				return fmt.Errorf("%s: %w", o.name, err)
			}
		}
		if err := o.set(&cfg, value); err != nil {
			return fmt.Errorf("%s: %w", o.name, err)
		}
		values, err := readConfig(cfg.DataDir)
		if err != nil {
			return err
		}
		values[o.name] = o.get(cfg)
		if err := saveConfig(cfg.DataDir, values); err != nil {
			return err
		}
		_, err = fmt.Fprintf(out, "Saved %s. Restart the hub to use the new value.\n", o.name)
		return err
	default:
		return fmt.Errorf("config takes an option and at most one value")
	}
}

func unknownOption(name string) error {
	return fmt.Errorf("unknown option %q; options: %s", name, strings.Join(optionNames(), ", "))
}

type hubInfo struct {
	Data      string            `json:"data"`
	TokenFile string            `json:"token_file"`
	HTTP      string            `json:"http"`
	URL       string            `json:"url"`
	WS        string            `json:"ws"`
	TCPPort   int               `json:"tcp_port"`
	Reports   string            `json:"reports"`
	Options   map[string]string `json:"options"`
}

func infoCommand(args []string) error {
	info, err := resolveInfo(args)
	if err != nil {
		return err
	}
	b, err := json.Marshal(info)
	if err != nil {
		return err
	}
	_, err = fmt.Println(string(b))
	return err
}

func resolveInfo(args []string) (hubInfo, error) {
	jsonOutput := false
	cfg, _, rest, err := resolveFor(args, "info", func(fs *flag.FlagSet) {
		fs.BoolVar(&jsonOutput, "json", false, "print resolved options as JSON")
	})
	if err != nil {
		return hubInfo{}, err
	}
	if len(rest) != 0 {
		return hubInfo{}, fmt.Errorf("unexpected argument %q", rest[0])
	}
	if !jsonOutput {
		return hubInfo{}, fmt.Errorf("info requires -json")
	}
	host, port, err := net.SplitHostPort(cfg.HTTPAddr)
	if err != nil {
		return hubInfo{}, err
	}
	if host == "localhost" || host == "" {
		host = "127.0.0.1"
	}
	address := net.JoinHostPort(host, port)
	_, tcpPortText, err := net.SplitHostPort(cfg.TCPAddr)
	if err != nil {
		return hubInfo{}, err
	}
	tcpPort, err := strconv.Atoi(tcpPortText)
	if err != nil {
		return hubInfo{}, err
	}
	reports, err := filepath.Abs(cfg.ReportsDir)
	if err != nil {
		return hubInfo{}, err
	}
	resolvedOptions := make(map[string]string, len(options))
	for _, o := range options {
		resolvedOptions[o.name] = o.get(cfg)
	}
	return hubInfo{
		Data:      cfg.DataDir,
		TokenFile: auth.LocalTokenPath(cfg.DataDir),
		HTTP:      address,
		URL:       "http://" + address,
		WS:        "ws://" + address + "/ws",
		TCPPort:   tcpPort,
		Reports:   reports,
		Options:   resolvedOptions,
	}, nil
}
