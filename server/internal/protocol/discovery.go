package protocol

import (
	"encoding/json"
	"strings"
	"unicode"
)

// Discovery lets the tablet find hubs on its network without knowing their
// address. The tablet broadcasts one small UDP datagram, a Find, to the
// tablet port; every hub that hears it answers the sender with a HubAnswer.
// The tablet recognises its Mac by the certificate fingerprint and takes
// the hub's address from the answer's source address, never from the
// payload. Answers are not authenticated: they only suggest an address,
// and the pinned certificate decides on the TLS connection that follows.
const (
	// DiscoveryVersion is the version of the find request and its answer.
	DiscoveryVersion = 1
	// FindKind and HubKind are the t values of the request and the answer.
	FindKind = "kobodraw_find"
	HubKind  = "kobodraw_hub"
	// MaxFind is the largest find request a hub reads; larger datagrams
	// are ignored.
	MaxFind = 256
	// MaxHubAnswer is the largest answer a hub sends and a tablet accepts.
	MaxHubAnswer = 512
	// MaxHubName is the most characters of the Mac's name an answer holds.
	MaxHubName = 64
)

// Find is the request the tablet broadcasts: {"t":"kobodraw_find","v":1,
// "n":"<nonce>"}. The nonce is 8 to 64 hex characters and comes back in
// every answer, so the tablet can drop answers to other requests.
type Find struct {
	T     string `json:"t"`
	V     int    `json:"v"`
	Nonce string `json:"n"`
}

// HubAnswer is a hub's answer to a Find: {"t":"kobodraw_hub","v":1,
// "n":"<nonce>","fp":"<certificate fingerprint>","name":"<Mac name>",
// "port":8788,"pair":false}. fp is the SHA-256 of the hub's certificate as
// 64 lowercase hex characters, the form the tablet pins. name is the name
// the hub gives itself when a tablet pairs. port is the TCP port tablets
// connect to. pair says whether pairing is open on the Mac right now.
type HubAnswer struct {
	T           string `json:"t"`
	V           int    `json:"v"`
	Nonce       string `json:"n"`
	Fingerprint string `json:"fp"`
	Name        string `json:"name"`
	Port        int    `json:"port"`
	Pair        bool   `json:"pair"`
}

// IsHex reports whether s is min to max hex characters, either case.
func IsHex(s string, min, max int) bool {
	if len(s) < min || len(s) > max {
		return false
	}
	return strings.Trim(strings.ToLower(s), "0123456789abcdef") == ""
}

// CleanName keeps the printable characters of a name, at most max of
// them, with spaces trimmed at both ends.
func CleanName(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range strings.TrimSpace(s) {
		if !unicode.IsPrint(r) {
			continue
		}
		if n == max {
			break
		}
		b.WriteRune(r)
		n++
	}
	return strings.TrimSpace(b.String())
}

// ParseFind reads a find request. It refuses anything else: a datagram
// larger than MaxFind, one that is not a JSON object, another kind, another
// version or a nonce that is not 8 to 64 hex characters.
func ParseFind(b []byte) (Find, bool) {
	if len(b) == 0 || len(b) > MaxFind {
		return Find{}, false
	}
	var f Find
	if err := json.Unmarshal(b, &f); err != nil {
		return Find{}, false
	}
	if f.T != FindKind || f.V != DiscoveryVersion || !IsHex(f.Nonce, 8, 64) {
		return Find{}, false
	}
	return f, true
}

// EncodeFind is the request for nonce, as the tablet sends it.
func EncodeFind(nonce string) []byte {
	b, _ := json.Marshal(Find{T: FindKind, V: DiscoveryVersion, Nonce: nonce})
	return b
}

// HubName cleans the Mac's name for an answer: printable characters only,
// at most MaxHubName of them.
func HubName(s string) string {
	return CleanName(s, MaxHubName)
}

// EncodeHubAnswer builds the answer datagram, with its kind and version
// filled in and the name cleaned. A name that would make the answer larger
// than MaxHubAnswer is left out.
func EncodeHubAnswer(a HubAnswer) []byte {
	a.T, a.V = HubKind, DiscoveryVersion
	a.Name = HubName(a.Name)
	b, _ := json.Marshal(a)
	if len(b) > MaxHubAnswer {
		a.Name = ""
		b, _ = json.Marshal(a)
	}
	return b
}

// ParseHubAnswer reads an answer to the request with this nonce. It
// refuses a datagram larger than MaxHubAnswer, one that is not a JSON
// object, another kind, version or nonce, a fingerprint that is not 64 hex
// characters and a port outside 1 to 65535.
func ParseHubAnswer(b []byte, nonce string) (HubAnswer, bool) {
	if len(b) == 0 || len(b) > MaxHubAnswer {
		return HubAnswer{}, false
	}
	var a HubAnswer
	if err := json.Unmarshal(b, &a); err != nil {
		return HubAnswer{}, false
	}
	a.Fingerprint = strings.ToLower(a.Fingerprint)
	if a.T != HubKind || a.V != DiscoveryVersion || a.Nonce != nonce || a.Port < 1 || a.Port > 65535 ||
		!IsHex(a.Fingerprint, 64, 64) {
		return HubAnswer{}, false
	}
	a.Name = HubName(a.Name)
	return a, true
}
