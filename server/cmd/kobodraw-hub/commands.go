package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"syscall"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/hub"
	"kobodraw/internal/store"
)

// errHubDown says nothing answers on the hub's HTTP port.
var errHubDown = errors.New("the hub is not running")

// localFlags are the resolved settings needed to talk to the hub.
type localFlags struct {
	data string
	http string
}

func resolvedLocal(cfg hub.Config) localFlags {
	return localFlags{data: cfg.DataDir, http: cfg.HTTPAddr}
}

// localClient talks to the running hub's API with the local token.
type localClient struct {
	base  string
	token string
	http  *http.Client
}

func (f localFlags) client() (*localClient, error) {
	token, err := auth.ReadLocalToken(f.data)
	if err != nil {
		return nil, err
	}
	host, port, err := net.SplitHostPort(f.http)
	if err != nil {
		return nil, fmt.Errorf("http address %q: %w", f.http, err)
	}
	if host == "localhost" || host == "" {
		host = "127.0.0.1"
	}
	return &localClient{base: "http://" + net.JoinHostPort(host, port), token: token, http: &http.Client{}}, nil
}

func statusCommand(args []string) error { return statusCommandTo(args, os.Stdout) }

func statusCommandTo(args []string, out io.Writer) error {
	cfg, _, err := resolveCommand(args, "status")
	if err != nil {
		return err
	}
	c, err := resolvedLocal(cfg).client()
	if err != nil {
		return err
	}
	code, body, err := c.do(http.MethodGet, "/api/status", nil)
	if errors.Is(err, errHubDown) {
		fmt.Fprintln(out, errHubDown)
		return errHubDown
	}
	if err != nil {
		return err
	}
	if code != http.StatusOK {
		return errors.New(apiError(body))
	}
	var result struct {
		Ready string `json:"ready"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return err
	}
	fmt.Fprint(out, result.Ready)
	return nil
}

// do sends a request and returns the status and body. A hub that is not
// listening gives errHubDown.
func (c *localClient) do(method, path string, body any) (int, []byte, error) {
	var r io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return 0, nil, err
		}
		r = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, c.base+path, r)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.http.Do(req)
	if errors.Is(err, syscall.ECONNREFUSED) {
		return 0, nil, errHubDown
	}
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if resp.StatusCode == http.StatusUnauthorized {
		return 0, nil, fmt.Errorf("the hub refused the local token; is it running with another -data folder?")
	}
	return resp.StatusCode, b, err
}

// apiError returns the error text of a JSON error body.
func apiError(body []byte) string {
	var e struct {
		Error string `json:"error"`
	}
	if json.Unmarshal(body, &e) == nil && e.Error != "" {
		return e.Error
	}
	return strings.TrimSpace(string(body))
}

// pairRequest is an open pairing request as GET /api/pair returns it.
type pairRequest struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Addr    string `json:"addr"`
	Seconds int    `json:"seconds"`
}

// armPair arms pairing on the hub and returns how long it stays armed.
func (c *localClient) armPair() (time.Duration, error) {
	status, body, err := c.do(http.MethodPost, "/api/pair/arm", nil)
	if err != nil {
		return 0, err
	}
	if status != http.StatusOK {
		return 0, errors.New(apiError(body))
	}
	var out struct {
		Seconds int `json:"seconds"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return 0, err
	}
	return time.Duration(out.Seconds) * time.Second, nil
}

// waitPair asks the hub for an open pairing request once a second until
// one shows up or wait passes.
func (c *localClient) waitPair(wait time.Duration) (pairRequest, error) {
	deadline := time.Now().Add(wait)
	for {
		code, body, err := c.do(http.MethodGet, "/api/pair", nil)
		if err != nil {
			return pairRequest{}, err
		}
		if code == http.StatusOK {
			var req pairRequest
			return req, json.Unmarshal(body, &req)
		}
		if time.Now().After(deadline) {
			return pairRequest{}, fmt.Errorf("no tablet asked to pair within %s", wait)
		}
		time.Sleep(time.Second)
	}
}

func pairCommand(args []string) error {
	cfg, _, err := resolveCommand(args, "pair")
	if err != nil {
		return err
	}
	f := resolvedLocal(cfg)
	c, err := f.client()
	if err != nil {
		return err
	}
	wait, err := c.armPair()
	if err != nil {
		return err
	}
	fmt.Printf("Pairing is open for %s. Now on the Kobo: Draw > Settings > Mac > Pair with Mac.\n", wait)
	req, err := c.waitPair(wait)
	if err != nil {
		return err
	}
	fmt.Printf("%s (%s) wants to pair.\n", req.Name, req.Addr)
	in := bufio.NewReader(os.Stdin)
	for {
		fmt.Print("Type the code the tablet shows, or press Enter to decline: ")
		line, readErr := in.ReadString('\n')
		line = strings.TrimSpace(line)
		if readErr != nil && line == "" {
			return errors.New("no code was typed; the request stays open on the hub until it times out")
		}
		body := map[string]any{"code": line}
		if line == "" {
			body = map[string]any{"decline": true}
		}
		status, resp, err := c.do(http.MethodPost, "/api/pair/"+req.ID, body)
		if err != nil {
			return err
		}
		if status == http.StatusBadRequest {
			fmt.Println(apiError(resp))
			continue
		}
		if status != http.StatusOK {
			return fmt.Errorf("the request is no longer open: %s", apiError(resp))
		}
		var out struct {
			Result string `json:"result"`
		}
		if err := json.Unmarshal(resp, &out); err != nil {
			return err
		}
		text := hub.PairResultText(out.Result, req.Name)
		if out.Result != "paired" {
			return errors.New(text)
		}
		fmt.Println(text)
		return nil
	}
}

// tabletRow is one paired tablet as the hub lists it.
type tabletRow struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Added     int64  `json:"added"`
	Connected bool   `json:"connected"`
}

// tabletSource is where the subcommands read and change the paired
// tablets: the running hub, or the file when the hub is not running.
type tabletSource struct {
	// client is set when the hub answered, file when it did not.
	client *localClient
	file   *auth.Tablets
	rows   []tabletRow
}

// openTablets lists the paired tablets from the running hub, or from the
// file when the hub is not running.
func openTablets(f localFlags) (*tabletSource, error) {
	c, err := f.client()
	if err != nil {
		return nil, err
	}
	status, body, err := c.do(http.MethodGet, "/api/tablets", nil)
	if err == nil && status == http.StatusOK {
		s := &tabletSource{client: c}
		return s, json.Unmarshal(body, &s.rows)
	}
	if err != nil && !errors.Is(err, errHubDown) {
		return nil, err
	}
	file, err := auth.OpenTablets(f.data)
	if err != nil {
		return nil, err
	}
	s := &tabletSource{file: file}
	for _, t := range file.List() {
		s.rows = append(s.rows, tabletRow{ID: t.ID, Name: t.Name, Added: t.Added})
	}
	return s, nil
}

// live reports whether the list came from the running hub.
func (s *tabletSource) live() bool {
	return s.file == nil
}

// find returns the tablets whose id is key or whose name is key, ignoring
// case.
func (s *tabletSource) find(key string) []tabletRow {
	var out []tabletRow
	for _, r := range s.rows {
		if r.ID == key || strings.EqualFold(r.Name, key) {
			out = append(out, r)
		}
	}
	return out
}

// forget removes a tablet through the running hub, which also closes its
// connection, or from the file when the hub is not running.
func (s *tabletSource) forget(id string) error {
	if !s.live() {
		_, _, err := s.file.Remove(id)
		return err
	}
	status, body, err := s.client.do(http.MethodDelete, "/api/tablets/"+id, nil)
	if err != nil {
		return err
	}
	if status != http.StatusNoContent {
		return errors.New(apiError(body))
	}
	return nil
}

func tabletsCommand(args []string) error {
	cfg, _, err := resolveCommand(args, "tablets")
	if err != nil {
		return err
	}
	f := resolvedLocal(cfg)
	src, err := openTablets(f)
	if err != nil {
		return err
	}
	if len(src.rows) == 0 {
		fmt.Println("No paired tablets.")
		return nil
	}
	for _, r := range src.rows {
		state := ""
		if src.live() && r.Connected {
			state = "  connected"
		}
		fmt.Printf("%s  %s  paired %s%s\n", r.ID, r.Name, time.Unix(r.Added, 0).Format("2006-01-02 15:04"), state)
	}
	return nil
}

func forgetCommand(args []string) error {
	cfg, _, rest, err := resolveFor(args, "forget", nil)
	if err != nil {
		return err
	}
	if len(rest) != 1 {
		return errors.New("forget takes one tablet name or id; kobodraw-hub tablets lists them")
	}
	f := resolvedLocal(cfg)
	key := rest[0]
	src, err := openTablets(f)
	if err != nil {
		return err
	}
	match := src.find(key)
	if len(match) == 0 {
		return fmt.Errorf("no paired tablet is called %q; kobodraw-hub tablets lists them", key)
	}
	if len(match) > 1 {
		return fmt.Errorf("%d tablets are called %q; forget one by its id from kobodraw-hub tablets", len(match), key)
	}
	tab := match[0]
	if err := src.forget(tab.ID); err != nil {
		return err
	}
	fmt.Printf("Forgot %s (%s).\n", tab.Name, tab.ID)
	if !src.live() {
		fmt.Println("A hub running with this data folder closes its connection within 2 seconds.")
	}
	return nil
}

func cleanCommand(args []string) error { return cleanCommandTo(args, os.Stdout) }

func cleanCommandTo(args []string, out io.Writer) error {
	cfg, _, err := resolveCommand(args, "clean")
	if err != nil {
		return err
	}
	c, err := resolvedLocal(cfg).client()
	if err != nil {
		return err
	}
	code, body, err := c.do(http.MethodPost, "/api/clean", nil)
	if errors.Is(err, errHubDown) {
		return fmt.Errorf("%w; it cleans up when it starts", err)
	}
	if err != nil {
		return err
	}
	if code != http.StatusOK {
		return errors.New(apiError(body))
	}
	var result struct {
		Removed []string `json:"removed"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return err
	}
	for _, name := range result.Removed {
		fmt.Fprintln(out, name)
	}
	fmt.Fprintf(out, "Pictures deleted: %d.\n", len(result.Removed))
	return nil
}

func tokenCommand(args []string) error {
	fresh := false
	cfg, _, rest, err := resolveFor(args, "token", func(fs *flag.FlagSet) {
		fs.BoolVar(&fresh, "new", false, "make a new token; Hammerspoon and open live pages must read it again")
	})
	if err != nil {
		return err
	}
	if len(rest) != 0 {
		return fmt.Errorf("unexpected argument %q", rest[0])
	}
	data := cfg.DataDir
	if err := os.MkdirAll(data, store.PrivateDir); err != nil {
		return err
	}
	read := auth.ReadLocalToken
	if fresh {
		read = auth.NewLocalToken
	}
	token, err := read(data)
	if err != nil {
		return err
	}
	fmt.Println(token)
	if !fresh {
		return nil
	}
	fmt.Fprintln(os.Stderr, "A running hub switches to this token within 2 seconds and closes every open live page and overlay connection.")
	return nil
}
