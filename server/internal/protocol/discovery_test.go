package protocol

import (
	"strings"
	"testing"
)

func TestFindRoundTripAndRefusals(t *testing.T) {
	req := EncodeFind("0123456789abcdef")
	if string(req) != `{"t":"kobodraw_find","v":1,"n":"0123456789abcdef"}` {
		t.Fatalf("request %s", req)
	}
	if f, ok := ParseFind(req); !ok || f.Nonce != "0123456789abcdef" {
		t.Fatalf("parse %+v %v", f, ok)
	}
	for _, bad := range []string{"", "x", `{"t":"kobodraw_find","v":1,"n":"ABCDEFG"}`,
		`{"t":"kobodraw_find","v":1,"n":"` + strings.Repeat("a", 65) + `"}`,
		`{"t":"kobodraw_find","v":1,"n":"0123456789abcdef","x":"` + strings.Repeat("y", MaxFind) + `"}`} {
		if _, ok := ParseFind([]byte(bad)); ok {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestHubAnswerIsSmallAndChecksItsFields(t *testing.T) {
	fp := strings.Repeat("ab", 32)
	b := EncodeHubAnswer(HubAnswer{Nonce: "0123456789abcdef", Fingerprint: fp, Name: "  Desk Mac\x07 ", Port: 8788, Pair: true})
	want := `{"t":"kobodraw_hub","v":1,"n":"0123456789abcdef","fp":"` + fp + `","name":"Desk Mac","port":8788,"pair":true}`
	if string(b) != want {
		t.Fatalf("answer %s", b)
	}
	if a, ok := ParseHubAnswer(b, "0123456789abcdef"); !ok || a.Name != "Desk Mac" || !a.Pair {
		t.Fatalf("parse %+v %v", a, ok)
	}
	if _, ok := ParseHubAnswer(b, "0123456789abcdee"); ok {
		t.Fatal("an answer to another request was accepted")
	}
	long := EncodeHubAnswer(HubAnswer{Nonce: strings.Repeat("a", 64), Fingerprint: fp, Name: strings.Repeat("\"", 500), Port: 8788})
	if len(long) > MaxHubAnswer {
		t.Fatalf("answer of %d bytes", len(long))
	}
	for _, bad := range []string{
		strings.Replace(want, `"port":8788`, `"port":0`, 1),
		strings.Replace(want, fp, "abc", 1),
		strings.Replace(want, `"v":1`, `"v":2`, 1),
		strings.Replace(want, "kobodraw_hub", "kobodraw_find", 1),
	} {
		if _, ok := ParseHubAnswer([]byte(bad), "0123456789abcdef"); ok {
			t.Errorf("accepted %s", bad)
		}
	}
}
