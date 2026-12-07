package auth

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

// crockford is Crockford's base32 alphabet: digits and capitals without I,
// L, O and U.
const crockford = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// CodeLen is the number of characters in a pairing code, 80 bits.
const CodeLen = 16

// ErrCodeFormat says a typed code is not 16 characters of the alphabet.
var ErrCodeFormat = errors.New("the code has 16 letters and digits, like 7KQ2 M9XD 4RTA W8PN")

// NormalizeCode drops spaces and dashes, makes letters upper case, reads I
// and L as 1 and O as 0, and checks that 16 characters of the alphabet are
// left.
func NormalizeCode(s string) (string, error) {
	var b strings.Builder
	for _, r := range strings.ToUpper(s) {
		switch r {
		case ' ', '-', '\t':
			continue
		case 'I', 'L':
			r = '1'
		case 'O':
			r = '0'
		}
		if !strings.ContainsRune(crockford, r) {
			return "", ErrCodeFormat
		}
		b.WriteRune(r)
	}
	if b.Len() != CodeLen {
		return "", ErrCodeFormat
	}
	return b.String(), nil
}

// NewCode returns a random pairing code.
func NewCode() string {
	buf := make([]byte, CodeLen)
	if _, err := rand.Read(buf); err != nil {
		panic(err)
	}
	for i, v := range buf {
		buf[i] = crockford[v&31]
	}
	return string(buf)
}

// FormatCode writes a code in four groups of four.
func FormatCode(code string) string {
	var parts []string
	for len(code) > 4 {
		parts = append(parts, code[:4])
		code = code[4:]
	}
	return strings.Join(append(parts, code), " ")
}

// Exchange holds what both sides of a pairing feed into their proofs: the
// normalized code, the fingerprint of the certificate the tablet sees, and
// both nonces.
type Exchange struct {
	Code        string
	Fingerprint string
	DeviceNonce string
	HubNonce    string
}

// HubProof is the proof the hub sends, as lowercase hex.
func (e Exchange) HubProof() string { return e.proof("hub") }

// DeviceProof is the proof the tablet sends, as lowercase hex.
func (e Exchange) DeviceProof() string { return e.proof("device") }

func (e Exchange) proof(side string) string {
	mac := hmac.New(sha256.New, []byte(e.Code))
	mac.Write([]byte("kobo-draw pair " + side + "\n" + e.Fingerprint + "\n" + e.DeviceNonce + "\n" + e.HubNonce))
	return hex.EncodeToString(mac.Sum(nil))
}

// ProofsEqual compares two hex proofs in constant time.
func ProofsEqual(a, b string) bool {
	return hmac.Equal([]byte(strings.ToLower(a)), []byte(strings.ToLower(b)))
}
