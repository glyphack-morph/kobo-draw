package auth

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestNormalizeCode(t *testing.T) {
	good := map[string]string{
		"7KQ2 M9XD 4RTA W8PN":  "7KQ2M9XD4RTAW8PN",
		"7kq2-m9xd-4rta-w8pn":  "7KQ2M9XD4RTAW8PN",
		" 7kq2m9xd4rtaw8pn ":   "7KQ2M9XD4RTAW8PN",
		"OOOO IIII LLLL 0000":  "0000111111110000",
		"abcd efgh jkmn pqrs":  "ABCDEFGHJKMNPQRS",
		"\t7KQ2M9XD4RTAW8PN\t": "7KQ2M9XD4RTAW8PN",
	}
	for in, want := range good {
		got, err := NormalizeCode(in)
		if err != nil || got != want {
			t.Errorf("NormalizeCode(%q) = %q, %v; want %q", in, got, err, want)
		}
	}
	for _, bad := range []string{"", "7KQ2 M9XD 4RTA", "7KQ2 M9XD 4RTA W8PN X", "UUUU UUUU UUUU UUUU", "7KQ2 M9XD 4RTA W8P!"} {
		if _, err := NormalizeCode(bad); err != ErrCodeFormat {
			t.Errorf("NormalizeCode(%q) err %v, want ErrCodeFormat", bad, err)
		}
	}
	for range 20 {
		code := NewCode()
		if n, err := NormalizeCode(FormatCode(code)); err != nil || n != code {
			t.Fatalf("new code %q does not survive formatting: %q %v", code, n, err)
		}
	}
}

// The expected proofs were computed with openssl dgst -sha256 -hmac.
func TestProofVectors(t *testing.T) {
	ex := Exchange{Code: "7KQ2M9XD4RTAW8PN", Fingerprint: strings.Repeat("0", 64),
		DeviceNonce: strings.Repeat("1", 32), HubNonce: strings.Repeat("2", 32)}
	if got := ex.HubProof(); got != "70faed64236687813591e5d247c0ed84cbc6b80725195b05f0bc50360af23b1f" {
		t.Errorf("hub proof %s", got)
	}
	if got := ex.DeviceProof(); got != "ff572c4606dfdf3eacde17ae3ed59c9c0da951616e427aa76f1292bba9349d34" {
		t.Errorf("device proof %s", got)
	}
	if !ProofsEqual(ex.HubProof(), strings.ToUpper(ex.HubProof())) || ProofsEqual(ex.HubProof(), ex.DeviceProof()) {
		t.Error("ProofsEqual")
	}
}

func mode(t *testing.T, path string) os.FileMode {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return info.Mode().Perm()
}

func TestIdentityIsMadeOnceAndKept(t *testing.T) {
	dir := t.TempDir()
	first, err := LoadIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(first.Fingerprint) != 64 {
		t.Fatalf("fingerprint %q", first.Fingerprint)
	}
	again, err := LoadIdentity(dir)
	if err != nil || again.Fingerprint != first.Fingerprint {
		t.Fatalf("reloaded fingerprint %q %v", again.Fingerprint, err)
	}
	for _, f := range []string{certFile, keyFile} {
		if m := mode(t, filepath.Join(dir, f)); m != 0o600 {
			t.Errorf("%s mode %o", f, m)
		}
	}
	os.Remove(filepath.Join(dir, keyFile))
	if _, err := LoadIdentity(dir); err == nil {
		t.Error("a certificate without its key was replaced silently")
	}
}

func TestLocalTokenReload(t *testing.T) {
	dir := t.TempDir()
	tok, err := OpenLocalToken(dir)
	if err != nil {
		t.Fatal(err)
	}
	old := tok.Value()
	if len(old) != 64 || !tok.Check(old) || tok.Check("") || tok.Check(old[:63]) {
		t.Fatalf("token %q", old)
	}
	if m := mode(t, LocalTokenPath(dir)); m != 0o600 {
		t.Errorf("token mode %o", m)
	}
	if changed, _ := tok.Reload(); changed {
		t.Error("reload without a change reports a change")
	}
	time.Sleep(10 * time.Millisecond)
	fresh, err := NewLocalToken(dir)
	if err != nil {
		t.Fatal(err)
	}
	changed, err := tok.Reload()
	if err != nil || !changed || !tok.Check(fresh) || tok.Check(old) {
		t.Fatalf("after new token: changed %v err %v", changed, err)
	}
}

func TestTabletsKeepOnlyHashes(t *testing.T) {
	dir := t.TempDir()
	tabs, err := OpenTablets(dir)
	if err != nil {
		t.Fatal(err)
	}
	a, tokenA, err := tabs.Add("Kobo")
	if err != nil {
		t.Fatal(err)
	}
	b, _, _ := tabs.Add("Kobo")
	raw, _ := os.ReadFile(filepath.Join(dir, tabletsFile))
	if strings.Contains(string(raw), tokenA) || !strings.Contains(string(raw), HashToken(tokenA)) {
		t.Error("the file holds the token or lacks its hash")
	}
	if m := mode(t, filepath.Join(dir, tabletsFile)); m != 0o600 {
		t.Errorf("tablets mode %o", m)
	}
	reopened, err := OpenTablets(dir)
	if err != nil {
		t.Fatal(err)
	}
	if got, ok := reopened.Lookup(tokenA); !ok || got.ID != a.ID {
		t.Fatalf("lookup after reopen: %+v %v", got, ok)
	}
	if _, ok := reopened.Lookup("nope"); ok {
		t.Error("unknown token found")
	}
	if _, ok, err := reopened.Remove(a.ID); !ok || err != nil {
		t.Fatalf("remove: %v %v", ok, err)
	}
	if _, ok := reopened.Lookup(tokenA); ok {
		t.Error("removed tablet still found")
	}
	if list := reopened.List(); len(list) != 1 || list[0].ID != b.ID {
		t.Errorf("list after remove: %+v", list)
	}
}

func TestLimiterBlocksAfterFiveFailures(t *testing.T) {
	now := time.Unix(1000, 0)
	l := NewLimiter()
	l.Now = func() time.Time { return now }
	for i := range 4 {
		if l.Fail("10.0.0.9") {
			t.Fatalf("blocked after %d failures", i+1)
		}
	}
	if l.Blocked("10.0.0.9") {
		t.Fatal("blocked before the fifth failure")
	}
	if !l.Fail("10.0.0.9") || !l.Blocked("10.0.0.9") {
		t.Fatal("not blocked after five failures")
	}
	if l.Blocked("10.0.0.8") {
		t.Fatal("another address is blocked")
	}
	now = now.Add(61 * time.Second)
	if l.Blocked("10.0.0.9") {
		t.Fatal("still blocked after a minute")
	}
	for range 4 {
		l.Fail("10.0.0.7")
	}
	now = now.Add(61 * time.Second)
	if l.Fail("10.0.0.7") {
		t.Fatal("old failures still count")
	}
}
