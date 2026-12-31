package hub

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
	"kobodraw/web"
)

// A web page can send a no-cors POST to the tablet port whose body holds
// protocol lines. Plain bytes must never reach the protocol.
func TestTabletPortRefusesHTTPBytes(t *testing.T) {
	h := startHub(t)
	conn, err := net.Dial("tcp", h.TCPAddr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	body := `{"t":"hello","proto":3}` + "\n" + `{"t":"active","note":"` + testNote + `"}` + "\n"
	req := "POST / HTTP/1.1\r\nHost: 127.0.0.1:8788\r\nContent-Type: text/plain\r\nContent-Length: " +
		itoa(len(body)) + "\r\n\r\n" + body
	io.WriteString(conn, req)
	conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	got, _ := io.ReadAll(conn)
	if strings.Contains(string(got), "welcome") {
		t.Fatalf("plain bytes got a welcome: %q", got)
	}
	if st := h.status(); st.Active != nil {
		t.Fatalf("plain bytes set the active note to %s", *st.Active)
	}
}

func itoa(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}

func TestFirstLineMustBeHelloWithAKnownToken(t *testing.T) {
	h := startHub(t)
	for name, line := range map[string]string{
		"wrong token": `{"t":"hello","proto":3,"token":"0000"}`,
		"no token":    `{"t":"hello","proto":3}`,
	} {
		d := dialTLS(t, h)
		d.send(line)
		if m, ok := d.read().(protocol.Denied); !ok || m.Reason != "unknown_token" {
			t.Fatalf("%s: got %#v", name, m)
		}
		if !d.closed() {
			t.Errorf("%s: connection left open", name)
		}
	}
	for name, line := range map[string]string{
		"active first": `{"t":"active","note":"` + testNote + `"}`,
		"not json":     `GET / HTTP/1.1`,
		"unknown kind": `{"t":"mystery"}`,
	} {
		d := dialTLS(t, h)
		d.send(line, `{"t":"active","note":"`+testNote+`"}`)
		if !d.closed() {
			t.Errorf("%s: connection left open", name)
		}
	}
	if st := h.status(); st.Active != nil {
		t.Fatalf("an unauthenticated line set the active note to %s", *st.Active)
	}
}

func TestFailureLimitBlocksAddress(t *testing.T) {
	logged := captureLog(t)
	h := startHub(t)
	var now atomic.Int64
	now.Store(time.Now().UnixNano())
	h.limiter.Now = func() time.Time { return time.Unix(0, now.Load()) }
	for range 5 {
		d := dialTLS(t, h)
		d.send(`{"t":"hello","proto":3,"token":"bad"}`)
		d.read()
		d.closed()
	}
	token := pairTablet(t, h)
	for range 3 {
		if err := handshake(h); err == nil || isTimeout(err) {
			t.Fatalf("a blocked address was not closed at once: %v", err)
		}
	}
	// One line says the address is blocked, none for each try after it.
	if lines := logged.count("too many failed"); lines != 1 {
		t.Errorf("%d log lines about the block", lines)
	}
	now.Add(int64(61 * time.Second))
	if err := handshake(h); err != nil {
		t.Fatalf("handshake after the block ended: %v", err)
	}
	d := dialTLS(t, h)
	d.send(`{"t":"hello","proto":3,"token":"` + token + `"}`)
	if _, ok := d.read().(protocol.Welcome); !ok {
		t.Fatal("no welcome after the block ended")
	}
}

func TestHTTPChecksHostOriginAndToken(t *testing.T) {
	h := startHub(t)
	port := strings.Split(h.HTTPAddr().String(), ":")[1]
	send := func(path, host, origin, token string) int {
		req, _ := http.NewRequest(http.MethodGet, h.base+path, nil)
		if host != "" {
			req.Host = host
		}
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	tok := h.LocalToken()
	cases := []struct {
		name, path, host, origin, token string
		want                            int
	}{
		{"token", "/api/status", "", "", tok, 200},
		{"localhost host", "/api/status", "localhost:" + port, "", tok, 200},
		{"ipv6 host", "/api/status", "[::1]:" + port, "", tok, 200},
		{"same origin", "/api/status", "localhost:" + port, "http://localhost:" + port, tok, 200},
		{"no token", "/api/status", "", "", "", 401},
		{"wrong token", "/api/notes", "", "", "nope", 401},
		{"rebinding host", "/api/status", "evil.example:" + port, "", tok, 403},
		{"other port", "/api/status", "localhost:1", "", tok, 403},
		{"no port", "/api/status", "localhost", "", tok, 403},
		{"foreign origin", "/api/status", "", "http://evil.example", tok, 403},
		{"https origin", "/api/status", "", "https://localhost:" + port, tok, 403},
		{"page without token", "/", "", "", "", 200},
		{"page with foreign host", "/", "evil.example:" + port, "", "", 403},
	}
	for _, c := range cases {
		if got := send(c.path, c.host, c.origin, c.token); got != c.want {
			t.Errorf("%s: %d, want %d", c.name, got, c.want)
		}
	}
	resp, err := http.Get(h.base + "/api/notes")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.Header.Get("Access-Control-Allow-Origin") != "" {
		t.Error("CORS header sent")
	}
}

// TestPageTakesNothingFromTheInternet reads the two pages, which hold the
// local token: they name no other site, and the browser is told to allow
// none, nor a script written into the page.
func TestPageTakesNothingFromTheInternet(t *testing.T) {
	h := startHub(t)
	for path, holds := range map[string]string{
		"/":                          `<script type="module" src="app.js"></script>`,
		"/edit.html":                 `<script type="module" src="edit.js"></script>`,
		"/app.js":                    `"./excalidraw/excalidraw.js"`,
		"/edit.js":                   `"./excalidraw/excalidraw.js"`,
		"/excalidraw/excalidraw.js":  "",
		"/excalidraw/mermaid.js":     "",
		"/excalidraw/excalidraw.css": "fonts/Assistant/Assistant-Regular.woff2",
		"/excalidraw/fonts/Assistant/Assistant-Regular.woff2": "",
	} {
		code, header, body := h.get(t, h.base+path)
		if code != http.StatusOK || !strings.Contains(string(body), holds) {
			t.Errorf("%s: %d, does not hold %q", path, code, holds)
		}
		policy := header.Get("Content-Security-Policy")
		if !strings.Contains(policy, "default-src 'self'; script-src 'self' 'wasm-unsafe-eval';") || header.Get("X-Content-Type-Options") != "nosniff" {
			t.Errorf("%s: headers %v", path, header)
		}
		if !strings.HasPrefix(path, "/excalidraw/") && strings.Contains(string(body), "https://") {
			t.Errorf("%s names another site", path)
		}
	}
	// Each file the scripts load is there, but for the other languages.
	imports := regexp.MustCompile(`(?:from|import)\s?\(?"(\.\.?/[^"]+)"`)
	scripts, _ := fs.Glob(web.FS, "excalidraw/*.js")
	for _, script := range scripts {
		b, _ := fs.ReadFile(web.FS, script)
		if strings.Contains(string(b), `"apiKey":`) {
			t.Errorf("%s holds a key of excalidraw.com (excalidraw/build.sh takes it out)", script)
		}
		for _, m := range imports.FindAllStringSubmatch(string(b), -1) {
			file := path.Join("excalidraw", m[1])
			if strings.HasPrefix(file, "excalidraw/locales/") && !strings.HasPrefix(file, "excalidraw/locales/en-") {
				continue
			}
			if _, err := fs.Stat(web.FS, file); err != nil {
				t.Errorf("%s loads %s, which is not there", script, file)
			}
		}
	}
}

func TestWebSocketSendsNothingBeforeAuth(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	d.send(snapshotLine("Secret", 100), `{"t":"active","note":"`+testNote+`"}`)
	d.read()

	v := dialWS(t, h)
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	_, b, err := v.conn.Read(ctx)
	cancel()
	if err == nil {
		t.Fatalf("got a frame before auth: %.80s", b)
	}

	bad := dialWS(t, h)
	bad.send(`{"t":"auth","token":"wrong"}`)
	ctx, cancel = context.WithTimeout(context.Background(), 3*time.Second)
	_, _, err = bad.conn.Read(ctx)
	cancel()
	if websocket.CloseStatus(err) != websocket.StatusPolicyViolation {
		t.Fatalf("wrong token: %v", err)
	}

	ctx, cancel = context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	hdr := http.Header{"Origin": {"http://evil.example"}}
	if _, resp, err := websocket.Dial(ctx, "ws://"+h.HTTPAddr().String()+"/ws", &websocket.DialOptions{HTTPHeader: hdr}); err == nil || resp == nil || resp.StatusCode != 403 {
		t.Fatalf("foreign origin: %v", err)
	}

	good := dialViewer(t, h)
	if n := good.expect("note").(protocol.Snapshot); n.Note.Name() != "Secret" {
		t.Fatalf("after auth got %q", n.Note.Name())
	}
}

func TestNewLocalTokenClosesViewers(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	v.expect("hover_on")
	old := h.LocalToken()
	fresh, err := auth.NewLocalToken(h.cfg.DataDir)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	for {
		if _, _, err := v.conn.Read(ctx); err != nil {
			break
		}
	}
	if ctx.Err() != nil {
		t.Fatal("viewer not closed after the token changed")
	}
	if h.LocalToken() != fresh {
		t.Fatal("hub kept the old token")
	}
	req, _ := http.NewRequest(http.MethodGet, h.base+"/api/status", nil)
	req.Header.Set("Authorization", "Bearer "+old)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 401 {
		t.Errorf("old token: %d", resp.StatusCode)
	}
}

func TestForgottenTabletIsCutOff(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	code, _, body := h.get(t, h.base+"/api/tablets")
	var list []tabletInfo
	json.Unmarshal(body, &list)
	if code != 200 || len(list) != 1 || !list[0].Connected || list[0].Name != "Test tablet" {
		t.Fatalf("tablets: %d %s", code, body)
	}
	if code := h.do(t, http.MethodDelete, h.base+"/api/tablets/"+list[0].ID, "", nil); code != 204 {
		t.Fatalf("DELETE: %d", code)
	}
	if m, ok := d.read().(protocol.Denied); !ok || m.Reason != "forgotten" {
		t.Fatalf("got %#v", m)
	}
	if !d.closed() {
		t.Fatal("connection left open after forget")
	}
	again := dialTLS(t, h)
	again.send(`{"t":"hello","proto":3,"token":"` + d.token + `"}`)
	if m, ok := again.read().(protocol.Denied); !ok || m.Reason != "unknown_token" {
		t.Fatalf("reconnect after forget: %#v", m)
	}
	if code := h.do(t, http.MethodDelete, h.base+"/api/tablets/"+list[0].ID, "", nil); code != 404 {
		t.Errorf("second DELETE: %d", code)
	}
}

// pairingTablet is the tablet side of one pairing exchange.
type pairingTablet struct {
	*fakeDevice
	code  string
	nonce string
}

// armPairing arms pairing the way the Mac does and returns the status and
// body of the answer.
func armPairing(t *testing.T, h *testHub) (int, []byte) {
	t.Helper()
	code, _, body := h.request(t, http.MethodPost, h.base+"/api/pair/arm", "", nil)
	return code, body
}

// startPairing arms pairing on the Mac, then sends a pair request.
func startPairing(t *testing.T, h *testHub) *pairingTablet {
	t.Helper()
	if code, body := armPairing(t, h); code != 200 {
		t.Fatalf("arm: %d %s", code, body)
	}
	return sendPair(t, h)
}

// sendPair sends a pair request without arming pairing first.
func sendPair(t *testing.T, h *testHub) *pairingTablet {
	t.Helper()
	p := &pairingTablet{fakeDevice: dialTLS(t, h), code: auth.NewCode(), nonce: auth.RandomHex(16)}
	p.send(`{"t":"pair","name":"Kobo ‮Libra","nonce":"` + p.nonce + `"}`)
	return p
}

// answerProof checks the hub's proof and sends the tablet's.
func (p *pairingTablet) answerProof(h *testHub) bool {
	p.t.Helper()
	m, ok := p.read().(protocol.PairProof)
	if !ok {
		p.t.Fatalf("no pair_proof")
	}
	ex := auth.Exchange{Code: p.code, Fingerprint: h.Fingerprint(), DeviceNonce: p.nonce, HubNonce: m.Nonce}
	if !auth.ProofsEqual(m.Proof, ex.HubProof()) {
		p.send(`{"t":"pair_failed","reason":"wrong_code"}`)
		return false
	}
	p.send(`{"t":"pair_proof","proof":"` + ex.DeviceProof() + `"}`)
	return true
}

func TestPairingThroughViewer(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	v.expect("hover_on")
	p := startPairing(t, h)
	if w, ok := p.read().(protocol.PairWait); !ok || w.Seconds != 180 {
		t.Fatalf("pair_wait %#v", w)
	}
	req := v.expect("pair_request").(protocol.PairRequest)
	if req.Name != "Kobo Libra" || req.Addr != "127.0.0.1" || req.Seconds < 170 {
		t.Fatalf("pair_request %+v", req)
	}
	late := dialViewer(t, h)
	if r := late.expect("pair_request").(protocol.PairRequest); r.ID != req.ID {
		t.Fatalf("a viewer connecting later got %+v", r)
	}

	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"too short"}`)
	if r := v.expect("pair_request").(protocol.PairRequest); r.Error == "" {
		t.Fatal("a code in the wrong format was not sent back with an error")
	}
	typed := strings.ToLower(auth.FormatCode(p.code))
	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"` + typed + `"}`)
	if !p.answerProof(h) {
		t.Fatal("hub proof did not match the code")
	}
	paired, ok := p.read().(protocol.Paired)
	if !ok || len(paired.Token) != 64 || paired.Hub == "" {
		t.Fatalf("paired %#v", paired)
	}
	if done := v.expect("pair_done").(protocol.PairDone); done.Result != "paired" || done.ID != req.ID {
		t.Fatalf("pair_done %+v", done)
	}
	if !p.closed() {
		t.Error("pairing connection left open")
	}
	d := dialTLS(t, h)
	d.send(`{"t":"hello","proto":3,"token":"` + paired.Token + `"}`)
	if _, ok := d.read().(protocol.Welcome); !ok {
		t.Fatal("new token not accepted")
	}
	if tabs := h.tablets.List(); len(tabs) != 1 || tabs[0].Name != "Kobo Libra" {
		t.Fatalf("tablets %+v", tabs)
	}
}

// postPair answers a pairing request over HTTP in the background and
// returns a channel with the result.
func postPair(t *testing.T, h *testHub, id, body string) <-chan string {
	out := make(chan string, 1)
	go func() {
		code, _, b := h.request(t, http.MethodPost, h.base+"/api/pair/"+id, "application/json", []byte(body))
		var r struct {
			Result string `json:"result"`
		}
		json.Unmarshal(b, &r)
		out <- itoa(code) + " " + r.Result
	}()
	return out
}

func waitPairRequest(t *testing.T, h *testHub) pairInfo {
	t.Helper()
	for range 100 {
		code, _, b := h.get(t, h.base+"/api/pair")
		if code == 200 {
			var req pairInfo
			json.Unmarshal(b, &req)
			return req
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("no pairing request")
	return pairInfo{}
}

func TestPairingWrongCodeAndLimits(t *testing.T) {
	h := startHub(t)
	if code, _, _ := h.get(t, h.base+"/api/pair"); code != 204 {
		t.Fatalf("GET /api/pair with nothing open: %d", code)
	}
	p := startPairing(t, h)
	p.read()
	req := waitPairRequest(t, h)
	if code, _, _ := h.request(t, http.MethodPost, h.base+"/api/pair/"+req.ID, "application/json", []byte(`{"code":"12"}`)); code != 400 {
		t.Fatalf("short code: %d", code)
	}
	result := postPair(t, h, req.ID, `{"code":"`+auth.NewCode()+`"}`)
	if p.answerProof(h) {
		t.Fatal("hub proof matched a different code")
	}
	if got := <-result; got != "200 wrong_code" {
		t.Fatalf("POST result %q", got)
	}

	busy := startPairing(t, h)
	if m, ok := busy.read().(protocol.PairFailed); !ok || m.Reason != "wait" || m.Seconds < 50 {
		t.Fatalf("second request within a minute: %#v", m)
	}

	h.pairing.mu.Lock()
	h.pairing.limits.promptGap = 0
	h.pairing.mu.Unlock()
	for i := range 2 {
		p := startPairing(t, h)
		p.read()
		req := waitPairRequest(t, h)
		if got := <-postPair(t, h, req.ID, `{"decline":true}`); got != "200 declined" {
			t.Fatalf("decline %d: %q", i, got)
		}
		if m, ok := p.read().(protocol.PairFailed); !ok || m.Reason != "declined" {
			t.Fatalf("tablet after decline: %#v", m)
		}
	}
	code, body := armPairing(t, h)
	var closedArm struct {
		Error   string `json:"error"`
		Seconds int    `json:"seconds"`
	}
	json.Unmarshal(body, &closedArm)
	if code != 409 || closedArm.Seconds < 590 || closedArm.Error == "" {
		t.Fatalf("arming after three failed requests: %d %s", code, body)
	}
	closed := sendPair(t, h)
	if m, ok := closed.read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("after three failed requests: %#v", m)
	}
	if code, _, _ := h.request(t, http.MethodPost, h.base+"/api/pair/"+req.ID, "application/json", []byte(`{"decline":true}`)); code != 404 {
		t.Errorf("answer to a closed request: %d", code)
	}
}

func TestPairDoneTextForEveryResult(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	v.expect("hover_on")
	want := map[string]string{
		resultPaired:    "Paired with Kobo.",
		resultWrongCode: "Not paired with Kobo: the code did not match. Start again on the tablet.",
		resultDeclined:  "Not paired with Kobo: declined.",
		resultTimeout:   "Not paired with Kobo: the request timed out. Start again on the tablet.",
		resultGone:      "Not paired with Kobo: the tablet went away.",
	}
	for result, text := range want {
		req := &pairRequest{id: result, name: "Kobo", done: make(chan struct{}), limits: defaultPairLimits()}
		h.pairing.mu.Lock()
		h.pairing.open = req
		h.pairing.mu.Unlock()
		h.pairing.finish(req, result)
		done := v.expect("pair_done").(protocol.PairDone)
		if done.Result != result || done.Text != text {
			t.Errorf("pair_done for %s = %+v, want text %q", result, done, text)
		}
	}
}

func TestPairingTabletGoesAway(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	p := startPairing(t, h)
	p.read()
	req := v.expect("pair_request").(protocol.PairRequest)
	p.conn.Close()
	if done := v.expect("pair_done").(protocol.PairDone); done.Result != "gone" || done.ID != req.ID {
		t.Fatalf("pair_done %+v", done)
	}
	if _, ok := h.pairing.current(); ok {
		t.Error("request still open")
	}
	h.pairing.mu.Lock()
	failures := h.pairing.failures
	h.pairing.mu.Unlock()
	if failures != 1 {
		t.Errorf("a tablet that went away after the prompt counted %d failed tries, want 1", failures)
	}
}

// A pair request is refused at once while pairing is not armed on the Mac:
// no prompt, no failed try, nothing else about the hub's state.
func TestPairingNeedsArmingOnTheMac(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	v.expect("hover_on")
	for range 3 {
		p := sendPair(t, h)
		if m, ok := p.read().(protocol.PairFailed); !ok || m.Reason != "not_armed" || m.Seconds != 0 {
			t.Fatalf("pair without arming: %#v", m)
		}
		if !p.closed() {
			t.Fatal("connection left open after not_armed")
		}
	}
	h.pairing.mu.Lock()
	failures, lastPrompt := h.pairing.failures, h.pairing.lastPrompt
	h.pairing.mu.Unlock()
	if failures != 0 || !lastPrompt.IsZero() {
		t.Fatalf("refused requests counted: failures %d, last prompt %v", failures, lastPrompt)
	}
	if _, ok := h.pairing.current(); ok {
		t.Fatal("a refused request opened")
	}

	code, body := armPairing(t, h)
	var armed struct {
		Seconds int `json:"seconds"`
	}
	json.Unmarshal(body, &armed)
	if code != 200 || armed.Seconds != 180 {
		t.Fatalf("arm: %d %s", code, body)
	}
	p := sendPair(t, h)
	if _, ok := p.read().(protocol.PairWait); !ok {
		t.Fatal("no pair_wait once armed")
	}
	req := v.expect("pair_request").(protocol.PairRequest)
	if cur, _ := h.pairing.current(); req.ID != cur.ID {
		t.Fatalf("the viewer was asked about %s before the armed request %s", req.ID, cur.ID)
	}
	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"` + p.code + `"}`)
	p.answerProof(h)
	if _, ok := p.read().(protocol.Paired); !ok {
		t.Fatal("not paired")
	}
	// The tablet hears paired just before the hub ends the request.
	v.expect("pair_done")
	again := sendPair(t, h)
	if m, ok := again.read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("pair after a pairing without arming again: %#v", m)
	}
}

// TestTapsBeforeArmingDoNotLockTheTabletOut taps Pair on the tablet more
// often than the failed connection limit allows, first before pairing is
// opened on the Mac and then while the Mac waits for the minute between
// prompts. None of it counts: pairing still works from that address, and
// so do the tablet's other connections.
func TestTapsBeforeArmingDoNotLockTheTabletOut(t *testing.T) {
	logged := captureLog(t)
	h := startHub(t)
	for i := range h.limiter.Max + 1 {
		if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
			t.Fatalf("tap %d before arming: %#v", i, m)
		}
	}
	if lines := logged.count("pairing refused"); lines != 1 {
		t.Errorf("%d log lines for the same refusal", lines)
	}
	p := startPairing(t, h)
	if _, ok := p.read().(protocol.PairWait); !ok {
		t.Fatal("no pair_wait once armed")
	}
	for i := range h.limiter.Max + 1 {
		if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "busy" {
			t.Fatalf("tap %d while a request is open: %#v", i, m)
		}
	}
	req := waitPairRequest(t, h)
	result := postPair(t, h, req.ID, `{"code":"`+p.code+`"}`)
	p.answerProof(h)
	if _, ok := p.read().(protocol.Paired); !ok {
		t.Fatal("not paired")
	}
	if got := <-result; got != "200 paired" {
		t.Fatalf("POST result %q", got)
	}
	dialDevice(t, h)
}

// TestHelloWritesOneLogLine says hello with line ends in the names a tablet
// gives itself, which must not make lines of their own in the log.
func TestHelloWritesOneLogLine(t *testing.T) {
	logged := captureLog(t)
	h := startHub(t)
	d := dialTLS(t, h)
	d.send(`{"t":"hello","proto":3,"device":"a\nforged","app":"b\nforged","token":"` + pairTablet(t, h) + `"}`)
	if _, ok := d.read().(protocol.Welcome); !ok {
		t.Fatal("no welcome")
	}
	if lines := logged.count("forged"); lines != 1 {
		t.Errorf("%d log lines hold the names of one hello", lines)
	}
}

func TestPairingArmingExpires(t *testing.T) {
	h := startHub(t)
	now := time.Now()
	h.pairing.mu.Lock()
	h.pairing.now = func() time.Time { return now }
	h.pairing.mu.Unlock()
	armPairing(t, h)
	now = now.Add(armFor + time.Second)
	p := sendPair(t, h)
	if m, ok := p.read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("pair after arming expired: %#v", m)
	}
}

func TestDeclineAndTimeoutDisarm(t *testing.T) {
	h := startHub(t)
	setLimits(h, func(l *pairLimits) { l.promptGap, l.open, l.tries = 0, 300*time.Millisecond, 100 })
	v := dialViewer(t, h)
	p := startPairing(t, h)
	p.read()
	req := v.expect("pair_request").(protocol.PairRequest)
	if got := <-postPair(t, h, req.ID, `{"decline":true}`); got != "200 declined" {
		t.Fatalf("decline: %q", got)
	}
	if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("pair after a decline: %#v", m)
	}
	p = startPairing(t, h)
	p.read()
	if m, ok := p.read().(protocol.PairFailed); !ok || m.Reason != "timeout" {
		t.Fatalf("unanswered request: %#v", m)
	}
	if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("pair after a timeout: %#v", m)
	}
}

// Holding a request open until the prompt shows and then dropping it counts
// as a failed try, so it cannot keep the real tablet from pairing forever.
func TestTabletsThatGoAwayClosePairing(t *testing.T) {
	h := startHub(t)
	setLimits(h, func(l *pairLimits) { l.promptGap = 0 })
	v := dialViewer(t, h)
	for i := range 3 {
		p := startPairing(t, h)
		p.read()
		v.expect("pair_request")
		p.conn.Close()
		if done := v.expect("pair_done").(protocol.PairDone); done.Result != "gone" {
			t.Fatalf("request %d: %+v", i, done)
		}
	}
	if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "closed" || m.Seconds < 590 {
		t.Fatalf("after three requests that went away: %#v", m)
	}
	if code, body := armPairing(t, h); code != 409 {
		t.Fatalf("arming while closed: %d %s", code, body)
	}
}

func TestArmingNeedsTheLocalTokenAndHost(t *testing.T) {
	h := startHub(t)
	port := strings.Split(h.HTTPAddr().String(), ":")[1]
	send := func(host, origin, token string) int {
		req, _ := http.NewRequest(http.MethodPost, h.base+"/api/pair/arm", nil)
		if host != "" {
			req.Host = host
		}
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	tok := h.LocalToken()
	if code := send("", "", ""); code != 401 {
		t.Errorf("no token: %d", code)
	}
	if code := send("evil.example:"+port, "", tok); code != 403 {
		t.Errorf("foreign host: %d", code)
	}
	if code := send("", "http://evil.example", tok); code != 403 {
		t.Errorf("foreign origin: %d", code)
	}
	if m, ok := sendPair(t, h).read().(protocol.PairFailed); !ok || m.Reason != "not_armed" {
		t.Fatalf("a refused arm request armed pairing: %#v", m)
	}
}

func TestPairingRejectsBadNonce(t *testing.T) {
	h := startHub(t)
	d := dialTLS(t, h)
	d.send(`{"t":"pair","name":"x","nonce":"short"}`)
	if !d.closed() {
		t.Fatal("bad nonce left the connection open")
	}
	if _, ok := h.pairing.current(); ok {
		t.Fatal("bad nonce opened a request")
	}
}

func TestHTTPListensOnThisMacOnly(t *testing.T) {
	for _, addr := range []string{":0", "0.0.0.0:0", "192.168.1.2:0", "example.com:0"} {
		h, err := New(Config{HTTPAddr: addr, TCPAddr: "127.0.0.1:0", DataDir: t.TempDir()})
		if err != nil {
			t.Fatal(err)
		}
		err = h.Start()
		if err == nil {
			h.Close()
			t.Errorf("%s: started", addr)
		}
	}
	h, err := New(Config{HTTPAddr: "localhost:0", TCPAddr: "127.0.0.1:0", DataDir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err != nil {
		t.Fatal(err)
	}
	defer h.Close()
	for _, ln := range h.httpLns {
		if ip := ln.Addr().(*net.TCPAddr).IP; !ip.IsLoopback() {
			t.Errorf("listening on %s", ip)
		}
	}
}

// handshake runs a TLS handshake with the tablet port and returns its
// error, waiting at most two seconds.
func handshake(h *testHub) error {
	conn, err := net.Dial("tcp", h.TCPAddr().String())
	if err != nil {
		return err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	return tls.Client(conn, &tls.Config{InsecureSkipVerify: true}).Handshake()
}

func isTimeout(err error) bool {
	var ne net.Error
	return errors.As(err, &ne) && ne.Timeout()
}

// setLimits changes the pairing limits for requests opened from now on.
func setLimits(h *testHub, change func(*pairLimits)) {
	h.pairing.mu.Lock()
	defer h.pairing.mu.Unlock()
	change(&h.pairing.limits)
}

func TestWrongDeviceProofGetsNoToken(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	p := startPairing(t, h)
	p.read()
	req := v.expect("pair_request").(protocol.PairRequest)
	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"` + p.code + `"}`)
	m, ok := p.read().(protocol.PairProof)
	ex := auth.Exchange{Code: p.code, Fingerprint: h.Fingerprint(), DeviceNonce: p.nonce, HubNonce: m.Nonce}
	if !ok || !auth.ProofsEqual(m.Proof, ex.HubProof()) {
		t.Fatal("no valid hub proof")
	}
	wrong := auth.Exchange{Code: auth.NewCode(), Fingerprint: ex.Fingerprint, DeviceNonce: ex.DeviceNonce, HubNonce: ex.HubNonce}
	p.send(`{"t":"pair_proof","proof":"` + wrong.DeviceProof() + `"}`)
	if f, ok := p.read().(protocol.PairFailed); !ok || f.Reason != "wrong_code" {
		t.Fatalf("wrong device proof: got %#v", f)
	}
	if !p.closed() {
		t.Error("connection left open")
	}
	if done := v.expect("pair_done").(protocol.PairDone); done.Result != "wrong_code" {
		t.Fatalf("pair_done %+v", done)
	}
	if tabs := h.tablets.List(); len(tabs) != 0 {
		t.Fatalf("a tablet with a wrong proof was paired: %+v", tabs)
	}
}

func TestPairingBusyAndTimeouts(t *testing.T) {
	h := startHub(t)
	setLimits(h, func(l *pairLimits) { l.promptGap, l.open, l.tries = 0, 300*time.Millisecond, 100 })
	v := dialViewer(t, h)
	first := startPairing(t, h)
	first.read()
	v.expect("pair_request")
	second := startPairing(t, h)
	if f, ok := second.read().(protocol.PairFailed); !ok || f.Reason != "busy" {
		t.Fatalf("second request while one is open: %#v", f)
	}
	if f, ok := first.read().(protocol.PairFailed); !ok || f.Reason != "timeout" {
		t.Fatalf("unanswered request: %#v", f)
	}
	if done := v.expect("pair_done").(protocol.PairDone); done.Result != "timeout" {
		t.Fatalf("pair_done %+v", done)
	}

	setLimits(h, func(l *pairLimits) { l.open, l.proofWait = time.Minute, 300*time.Millisecond })
	silent := startPairing(t, h)
	silent.read()
	req := v.expect("pair_request").(protocol.PairRequest)
	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"` + silent.code + `"}`)
	if _, ok := silent.read().(protocol.PairProof); !ok {
		t.Fatal("no hub proof")
	}
	if f, ok := silent.read().(protocol.PairFailed); !ok || f.Reason != "timeout" {
		t.Fatalf("tablet that never sends its proof: %#v", f)
	}
	if tabs := h.tablets.List(); len(tabs) != 0 {
		t.Fatalf("paired without a device proof: %+v", tabs)
	}
}

func TestPromptGapEndsAfterAPairing(t *testing.T) {
	h := startHub(t)
	v := dialViewer(t, h)
	p := startPairing(t, h)
	p.read()
	req := v.expect("pair_request").(protocol.PairRequest)
	v.send(`{"t":"pair_answer","id":"` + req.ID + `","code":"` + p.code + `"}`)
	p.answerProof(h)
	if _, ok := p.read().(protocol.Paired); !ok {
		t.Fatal("not paired")
	}
	// The tablet hears paired just before the hub ends the request.
	v.expect("pair_done")
	next := startPairing(t, h)
	if w, ok := next.read().(protocol.PairWait); !ok {
		t.Fatalf("a second tablet right after a pairing got %#v", w)
	}
}

func TestEditedTabletsFileCutsTabletOff(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	outside, err := auth.OpenTablets(h.cfg.DataDir)
	if err != nil {
		t.Fatal(err)
	}
	tabs := outside.List()
	if len(tabs) != 1 {
		t.Fatalf("tablets file holds %+v", tabs)
	}
	if _, ok, err := outside.Remove(tabs[0].ID); !ok || err != nil {
		t.Fatalf("remove: %v %v", ok, err)
	}
	d.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	line, err := d.r.ReadBytes('\n')
	if err != nil {
		t.Fatalf("no denied after the file changed: %v", err)
	}
	if m, _ := protocol.Parse(line); m.Kind() != "denied" {
		t.Fatalf("got %s", line)
	}
	if again := pairTablet(t, h); len(h.tablets.List()) != 1 || again == "" {
		t.Fatal("the hub's own save lost track of the file")
	}
	if raw, _ := os.ReadFile(filepath.Join(h.cfg.DataDir, "tablets.json")); strings.Contains(string(raw), tabs[0].ID) {
		t.Fatal("the hub wrote the forgotten tablet back")
	}
}

func TestHTTPRefusesWhenIPv6LoopbackIsTaken(t *testing.T) {
	squat, err := net.Listen("tcp", "[::1]:0")
	if err != nil {
		t.Skip("no IPv6 loopback")
	}
	defer squat.Close()
	port := squat.Addr().(*net.TCPAddr).Port
	h, err := New(Config{HTTPAddr: "localhost:" + itoa(port), TCPAddr: "127.0.0.1:0", DataDir: t.TempDir()})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.Start(); err == nil {
		h.Close()
		t.Fatal("started while another program held [::1] on the same port")
	}
}

func TestDataDirBecomesPrivate(t *testing.T) {
	dir := t.TempDir()
	os.Chmod(dir, 0o755)
	if _, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: dir}); err != nil {
		t.Fatal(err)
	}
	if info, _ := os.Stat(dir); info.Mode().Perm() != 0o700 {
		t.Fatalf("data dir mode %o", info.Mode().Perm())
	}
}

// A forget that lands after a tablet's token was checked but before its
// connection is registered must still cut it off.
func TestForgetBetweenTokenCheckAndRegister(t *testing.T) {
	h := startHub(t)
	token := pairTablet(t, h)
	tab, ok := h.tablets.Lookup(token)
	if !ok {
		t.Fatal("token not found")
	}
	if _, _, err := h.tablets.Remove(tab.ID); err != nil {
		t.Fatal(err)
	}
	serverSide, clientSide := net.Pipe()
	defer clientSide.Close()
	srv := tls.Server(serverSide, h.tlsConfig)
	cli := tls.Client(clientSide, &tls.Config{InsecureSkipVerify: true})
	go cli.Handshake()
	if err := srv.Handshake(); err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	go func() {
		h.serveDevice(&tabletConn{conn: srv, r: bufio.NewReader(srv), ip: "test"}, tab)
		close(done)
	}()
	cli.SetReadDeadline(time.Now().Add(3 * time.Second))
	line, err := bufio.NewReader(cli).ReadBytes('\n')
	if err != nil {
		t.Fatalf("no line: %v", err)
	}
	if m, _ := protocol.Parse(line); m.Kind() != "denied" {
		t.Fatalf("a forgotten tablet got %s", line)
	}
	<-done
	if st := h.status(); st.DeviceConnected {
		t.Fatal("the forgotten tablet was registered")
	}
}

// A clip's file names come from the note's name. Whatever the name holds,
// both files land directly in the clips folder, and nothing is written
// anywhere else.
func TestClipNamesStayInTheClipsFolder(t *testing.T) {
	h := startHub(t)
	d := dialDevice(t, h)
	dir := filepath.Join(h.exportDir, "Clips")
	names := []string{"../../evil", "..", ".", "/etc/passwd", `..\..\evil`, "a/../../b", ".hidden",
		"con:nul", "x\x00y", "line\nbreak", strings.Repeat("../", 200), " ", "~/x"}
	for i, name := range names {
		d.sendNote(clipNote(t, name))
		m := d.sendClip(testNote, i, "s1")
		if m.Error != "" {
			t.Fatalf("name %q: %#v", name, m)
		}
		for _, file := range []string{m.File, m.Excalidraw} {
			if filepath.Base(file) != file || strings.HasPrefix(file, ".") || strings.ContainsAny(file, "/\\\x00\n") {
				t.Errorf("name %q gave the file name %q", name, file)
			}
			if _, err := os.Stat(filepath.Join(dir, file)); err != nil {
				t.Errorf("name %q: %v", name, err)
			}
		}
	}
	// Only the clips folder and the export of the note are in the export
	// folder, and the clips folder holds only the clips.
	for _, e := range listDir(t, h.exportDir) {
		if e != "Clips" && !strings.HasSuffix(e, ".excalidraw") {
			t.Errorf("export folder holds %q", e)
		}
	}
	if got := len(listDir(t, dir)); got != 2*len(names) {
		t.Errorf("clips folder holds %d files, want %d", got, 2*len(names))
	}
	parent := filepath.Dir(h.exportDir)
	for _, e := range listDir(t, parent) {
		if strings.Contains(e, "evil") || e == "b.svg" {
			t.Errorf("%s was written next to the export folder", e)
		}
	}
}

// TestSecondHubOnTheSameDataRefuses runs a second hub with other ports on
// the data folder of a running one: both would write the notes and the
// export files. The second must refuse, name the first, and touch
// nothing; once the first has stopped, a hub starts there again.
func TestSecondHubOnTheSameDataRefuses(t *testing.T) {
	h := startHub(t)
	exportDir := t.TempDir()
	_, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: h.cfg.DataDir, ExportDir: exportDir})
	if err == nil {
		t.Fatal("a second hub opened the data folder of a running one")
	}
	if msg := err.Error(); !strings.Contains(msg, h.cfg.DataDir) || !strings.Contains(msg, "process "+itoa(os.Getpid())) {
		t.Errorf("the refusal does not say which folder and which hub: %s", msg)
	}
	if names := listDir(t, exportDir); len(names) != 0 {
		t.Errorf("the second hub wrote into its export folder: %v", names)
	}

	h.Close()
	again, err := New(Config{HTTPAddr: "127.0.0.1:0", TCPAddr: "127.0.0.1:0", DataDir: h.cfg.DataDir})
	if err != nil {
		t.Fatalf("no hub could open the data folder after the first stopped: %v", err)
	}
	if err := again.Start(); err != nil {
		t.Fatal(err)
	}
	again.Close()
}
