package hub

import (
	"errors"
	"fmt"
	"log"
	"sync"
	"time"

	"kobodraw/internal/auth"
	"kobodraw/internal/protocol"
)

// How a pairing request ended, as sent in pair_done and pair_failed.
const (
	resultPaired    = "paired"
	resultWrongCode = "wrong_code"
	resultDeclined  = "declined"
	resultTimeout   = "timeout"
	resultGone      = "gone"
)

var pairFailures = map[string]string{
	resultWrongCode: "the code did not match. Start again on the tablet.",
	resultDeclined:  "declined.",
	resultTimeout:   "the request timed out. Start again on the tablet.",
	resultGone:      "the tablet went away.",
}

// PairResultText returns the user-facing text for how pairing with the
// tablet called name ended.
func PairResultText(result, name string) string {
	if result == resultPaired {
		return "Paired with " + name + "."
	}
	if text, ok := pairFailures[result]; ok {
		return "Not paired with " + name + ": " + text
	}
	return "Pairing with " + name + " ended."
}

// reasonNotArmed refuses a pair request that arrives while pairing is not
// armed on the Mac.
const reasonNotArmed = "not_armed"

// armFor is how long pairing stays armed after the Mac user asked for it.
const armFor = 3 * time.Minute

const (
	maxTabletName = 64
	// hubNonceBytes is the size of the hub's pairing nonce.
	hubNonceBytes = 16
)

var (
	errNoRequest = errors.New("no pairing request with that id is open")
	errAnswered  = errors.New("this pairing request was already answered")
)

// pairLimits are the timings and counts that keep pairing from flooding the
// Mac with prompts.
type pairLimits struct {
	// open is how long a request waits for the Mac user.
	open time.Duration
	// proofWait is how long the hub waits for the tablet's proof.
	proofWait time.Duration
	// promptGap is the least time between two prompts.
	promptGap time.Duration
	// tries failed requests in a row close pairing for closed.
	tries  int
	closed time.Duration
	// arm is how long pairing accepts requests after the Mac armed it.
	arm time.Duration
}

func defaultPairLimits() pairLimits {
	return pairLimits{open: 180 * time.Second, proofWait: 30 * time.Second, promptGap: time.Minute,
		tries: 3, closed: 10 * time.Minute, arm: armFor}
}

// pairRequest is one open pairing request from a tablet.
type pairRequest struct {
	id          string
	name        string
	addr        string
	deviceNonce string
	expires     time.Time
	// limits are the pairing limits when the request opened.
	limits pairLimits
	// answered is set by the first answer; guarded by pairing.mu.
	answered bool
	// prompted is set once the Mac was asked for the code. Only the
	// connection's own goroutine uses it.
	prompted bool
	answers  chan pairAnswer
	// done is closed when the request ended; result is set before.
	done   chan struct{}
	result string
}

// pairAnswer is what the Mac user typed: a normalized code, or a decline.
type pairAnswer struct {
	code    string
	decline bool
}

// pairing runs at most one pairing request at a time and keeps the limits
// on prompts and tries. A request is only admitted while pairing is armed:
// the Mac user asked for it within the last arm duration.
type pairing struct {
	h      *Hub
	limits pairLimits
	now    func() time.Time

	mu          sync.Mutex
	open        *pairRequest
	lastPrompt  time.Time
	failures    int
	closedUntil time.Time
	armedUntil  time.Time
}

// errPairingClosed says pairing cannot be armed because too many requests
// in a row failed.
type errPairingClosed struct {
	seconds int
}

func (e errPairingClosed) Error() string {
	return fmt.Sprintf("pairing is closed for %d more seconds after requests in a row that did not end in paired; restarting the hub opens it again",
		e.seconds)
}

// arm lets tablets ask to pair for the arm duration and returns how many
// seconds it stays armed. While pairing is closed it arms nothing and
// returns errPairingClosed.
func (p *pairing) arm() (int, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	now := p.now()
	if now.Before(p.closedUntil) {
		return 0, errPairingClosed{seconds: secondsUntil(p.closedUntil, now)}
	}
	p.armedUntil = now.Add(p.limits.arm)
	log.Printf("pairing: armed for %s", p.limits.arm)
	return secondsUntil(p.armedUntil, now), nil
}

// armed reports whether a request may open now. The caller holds mu.
func (p *pairing) armed(now time.Time) bool {
	return now.Before(p.armedUntil)
}

func newPairing(h *Hub) *pairing {
	return &pairing{h: h, limits: defaultPairLimits(), now: time.Now}
}

// tabletName cleans the name a tablet sends: printable characters only, at
// most maxTabletName of them, "Tablet" when nothing is left.
func tabletName(s string) string {
	if name := protocol.CleanName(s, maxTabletName); name != "" {
		return name
	}
	return "Tablet"
}

// validNonce accepts 32 to 128 hex characters.
func validNonce(s string) bool {
	return protocol.IsHex(s, 32, 128)
}

func secondsUntil(t, now time.Time) int {
	d := t.Sub(now)
	if d <= 0 {
		return 0
	}
	return int((d + time.Second - 1) / time.Second)
}

// serve runs one pairing connection from its pair line to the end. A
// request refused before it opens (pairing not open, closed, busy or
// asked too recently) is logged but is no failed connection: it learns
// nothing and asks the Mac user nothing, and a person tapping Pair again
// on the tablet must not get its address refused, its stroke connection
// included. A request that opened and did not pair counts.
func (p *pairing) serve(c *tabletConn, m protocol.Pair) {
	if !validNonce(m.Nonce) {
		p.h.failed(c.ip, "pair with a nonce that is not 32 to 128 hex characters")
		return
	}
	req, refusal := p.admit(tabletName(m.Name), c.ip, m.Nonce)
	if req == nil {
		c.writeLine(refusal)
		p.h.refusals.printf(refusal.Reason, "tablet port: %s: pairing refused: %s", c.ip, refusal.Reason)
		return
	}
	log.Printf("pairing: %q at %s asks to pair", req.name, c.ip)
	result := p.run(c, req)
	p.finish(req, result)
	if result == resultPaired {
		return
	}
	if result != resultGone {
		c.writeLine(protocol.PairFailed{Reason: result})
	}
	p.h.failed(c.ip, "pairing of %q ended: %s", req.name, result)
}

// admit opens a request unless pairing is not armed, closed, busy, or
// prompted too recently. On a refusal it returns nil and the pair_failed to
// send. A request while pairing is not armed learns nothing else, opens no
// prompt and counts no failed try.
func (p *pairing) admit(name, addr, nonce string) (*pairRequest, protocol.PairFailed) {
	p.mu.Lock()
	defer p.mu.Unlock()
	now := p.now()
	if !p.armed(now) {
		return nil, protocol.PairFailed{Reason: reasonNotArmed}
	}
	if now.Before(p.closedUntil) {
		return nil, protocol.PairFailed{Reason: "closed", Seconds: secondsUntil(p.closedUntil, now)}
	}
	if p.open != nil {
		return nil, protocol.PairFailed{Reason: "busy"}
	}
	if next := p.lastPrompt.Add(p.limits.promptGap); !p.lastPrompt.IsZero() && now.Before(next) {
		return nil, protocol.PairFailed{Reason: "wait", Seconds: secondsUntil(next, now)}
	}
	req := &pairRequest{id: auth.RandomHex(8), name: name, addr: addr, deviceNonce: nonce, limits: p.limits,
		expires: now.Add(p.limits.open), answers: make(chan pairAnswer, 1), done: make(chan struct{})}
	p.open = req
	p.lastPrompt = now
	return req, protocol.PairFailed{}
}

// run waits for the Mac user, exchanges proofs and hands out the token. It
// returns how the request ended.
func (p *pairing) run(c *tabletConn, req *pairRequest) string {
	if err := c.writeLine(protocol.PairWait{Seconds: secondsUntil(req.expires, p.now())}); err != nil {
		return resultGone
	}
	req.prompted = true
	p.h.announcePairRequest()
	stop := make(chan struct{})
	defer close(stop)
	lines := readLines(c, stop)
	expired := time.NewTimer(req.expires.Sub(p.now()))
	defer expired.Stop()
	var ans pairAnswer
	select {
	case ans = <-req.answers:
	case <-expired.C:
		return resultTimeout
	case <-lines:
		return resultGone
	case <-p.h.ctx.Done():
		return resultGone
	}
	if ans.decline {
		return resultDeclined
	}
	ex := auth.Exchange{Code: ans.code, Fingerprint: p.h.identity.Fingerprint, DeviceNonce: req.deviceNonce,
		HubNonce: auth.RandomHex(hubNonceBytes)}
	if err := c.writeLine(protocol.PairProof{Nonce: ex.HubNonce, Proof: ex.HubProof()}); err != nil {
		return resultGone
	}
	if result := p.checkDeviceProof(lines, ex, req.limits.proofWait); result != "" {
		return result
	}
	return p.issueToken(c, req)
}

// checkDeviceProof waits for the tablet's proof. It returns an empty string
// when the proof matches and the result to end with otherwise.
func (p *pairing) checkDeviceProof(lines <-chan []byte, ex auth.Exchange, proofWait time.Duration) string {
	wait := time.NewTimer(proofWait)
	defer wait.Stop()
	select {
	case line, ok := <-lines:
		if !ok {
			return resultWrongCode
		}
		msg, err := protocol.Parse(line)
		proof, isProof := msg.(protocol.PairProof)
		if err != nil || !isProof || !auth.ProofsEqual(proof.Proof, ex.DeviceProof()) {
			return resultWrongCode
		}
		return ""
	case <-wait.C:
		return resultTimeout
	case <-p.h.ctx.Done():
		return resultGone
	}
}

// issueToken stores the new tablet and sends it its token. When the token
// cannot be sent the tablet is removed again.
func (p *pairing) issueToken(c *tabletConn, req *pairRequest) string {
	tab, token, err := p.h.tablets.Add(req.name)
	if err != nil {
		log.Printf("pairing: %v", err)
		return resultGone
	}
	if err := c.writeLine(protocol.Paired{Token: token, Hub: p.h.macName}); err != nil {
		p.h.tablets.Remove(tab.ID)
		return resultGone
	}
	log.Printf("pairing: paired %q (%s) at %s", tab.Name, tab.ID, req.addr)
	return resultPaired
}

// readLines sends each line the tablet writes on the returned channel and
// closes it when the connection ends or stop is closed.
func readLines(c *tabletConn, stop <-chan struct{}) <-chan []byte {
	lines := make(chan []byte)
	go func() {
		defer close(lines)
		for {
			line, err := c.readLine()
			if err != nil {
				return
			}
			select {
			case lines <- line:
			case <-stop:
				return
			}
		}
	}()
	return lines
}

// countsAsFailure reports whether a request that ended with result counts
// as a failed try. A tablet that went away after the Mac was asked counts
// too, so holding requests open and dropping them cannot keep pairing busy
// without closing it. Only a hub that shuts down does not count.
func (p *pairing) countsAsFailure(req *pairRequest, result string) bool {
	switch result {
	case resultDeclined, resultWrongCode, resultTimeout:
		return true
	case resultGone:
		return req.prompted && p.h.ctx.Err() == nil
	}
	return false
}

// finish closes the request, counts a failed try and tells the viewers. A
// pairing, a decline or a timeout also disarms pairing.
func (p *pairing) finish(req *pairRequest, result string) {
	p.mu.Lock()
	if p.open == req {
		p.open = nil
	}
	switch result {
	case resultPaired, resultDeclined, resultTimeout:
		p.armedUntil = time.Time{}
	}
	if result == resultPaired {
		p.failures = 0
		p.lastPrompt = time.Time{}
	}
	if p.countsAsFailure(req, result) {
		p.failures++
		if p.failures >= req.limits.tries {
			p.failures = 0
			p.closedUntil = p.now().Add(req.limits.closed)
			log.Printf("pairing: closed for %s after %d failed requests in a row", req.limits.closed, req.limits.tries)
		}
	}
	req.result = result
	close(req.done)
	p.mu.Unlock()
	p.h.broadcast(protocol.PairDone{ID: req.id, Name: req.name, Result: result, Text: PairResultText(result, req.name)})
}

// answer passes the Mac user's answer to the open request with this id. A
// code in the wrong format returns auth.ErrCodeFormat and leaves the
// request open.
func (p *pairing) answer(id string, a pairAnswer) (*pairRequest, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	req := p.open
	if req == nil || req.id != id {
		return nil, errNoRequest
	}
	if req.answered {
		return req, errAnswered
	}
	if !a.decline {
		code, err := auth.NormalizeCode(a.code)
		if err != nil {
			return req, err
		}
		a.code = code
	}
	req.answered = true
	req.answers <- a
	return req, nil
}

// current returns the open request that still waits for an answer.
func (p *pairing) current() (protocol.PairRequest, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	req := p.open
	if req == nil || req.answered {
		return protocol.PairRequest{}, false
	}
	return protocol.PairRequest{ID: req.id, Name: req.name, Addr: req.addr,
		Seconds: secondsUntil(req.expires, p.now())}, true
}

// announcePairRequest sends the open request to every viewer.
func (h *Hub) announcePairRequest() {
	m, ok := h.pairing.current()
	if !ok {
		return
	}
	h.broadcast(m)
}

// broadcast sends m to every viewer, taking mu.
func (h *Hub) broadcast(m protocol.Message) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.broadcastAll(m)
}

// answerFromViewer handles a pair_answer frame. A code in the wrong format
// sends the request back to that viewer with the error. The caller holds
// mu.
func (h *Hub) answerFromViewer(v *viewer, m protocol.PairAnswer) {
	_, err := h.pairing.answer(m.ID, pairAnswer{code: m.Code, decline: m.Decline})
	if !errors.Is(err, auth.ErrCodeFormat) {
		return
	}
	req, ok := h.pairing.current()
	if !ok {
		return
	}
	req.Error = err.Error()
	v.send(mustEncode(req))
}
