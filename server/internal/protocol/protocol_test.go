package protocol

import (
	"strings"
	"testing"

	"kobodraw/internal/note"
)

func TestParseKinds(t *testing.T) {
	cases := map[string]string{
		"hello":   `{"t":"hello","proto":3,"device":"d","app":"a"}`,
		"note":    `{"t":"note","note":{"type":"excalidraw","kobodraw":{"format":2,"id":"n1"}}}`,
		"begin":   `{"t":"begin","note":"n1","el":{"id":"s1","type":"freedraw","points":[[0,0]],"pressures":[0.5]}}`,
		"pts":     `{"t":"pts","note":"n1","id":"s1","points":[[1,2]],"pressures":[0.6]}`,
		"end":     `{"t":"end","note":"n1","id":"s1"}`,
		"add":     `{"t":"add","note":"n1","el":{"id":"r1","type":"rectangle","width":1,"height":1}}`,
		"update":  `{"t":"update","note":"n1","el":{"id":"r1","type":"rectangle","width":1,"height":1}}`,
		"delete":  `{"t":"delete","note":"n1","ids":["s1"]}`,
		"view":    `{"t":"view","note":"n1","scrollX":1,"scrollY":2,"zoom":1.5}`,
		"rename":  `{"t":"rename","note":"n1","name":"x"}`,
		"touch":   `{"t":"touch","note":"n1","updated":1794390000.0}`,
		"active":  `{"t":"active","note":"n1"}`,
		"welcome": `{"t":"welcome","proto":3,"known":[]}`,
		"ack":     `{"t":"ack","note":"n1","updated":5}`,
		"notes":   `{"t":"notes","notes":[]}`,
		"follow":  `{"t":"follow"}`,
		"open":    `{"t":"open","note":"n1"}`,
	}
	for kind, line := range cases {
		m, err := Parse([]byte(line))
		if err != nil {
			t.Errorf("%s: %v", kind, err)
			continue
		}
		if m.Kind() != kind {
			t.Errorf("%s parsed as %s", kind, m.Kind())
		}
	}
}

func TestTabletAddFrameName(t *testing.T) {
	line := []byte(`{"t":"add","note":"n1","el":{"id":"f1","type":"frame","x":0,"y":0,"width":0,"height":0,"strokeWidth":1,"name":"Budget"}}`)
	m, err := Parse(line)
	if err != nil {
		t.Fatal(err)
	}
	add, ok := m.(Add)
	if !ok || add.El.Name == nil || *add.El.Name != "Budget" {
		t.Fatalf("parsed frame: %#v", m)
	}
	n := note.New("n1", "Note", 1)
	if err := add.ApplyTo(n); err != nil {
		t.Fatal(err)
	}
	if got, ok := n.Element("f1"); !ok || got.Name == nil || *got.Name != "Budget" {
		t.Fatalf("applied frame: %+v, held %v", got, ok)
	}
	b, err := Encode(add)
	if err != nil || !strings.Contains(string(b), `"name":"Budget"`) {
		t.Fatalf("encoded tablet line %s: %v", b, err)
	}
}

func TestParseFields(t *testing.T) {
	m, _ := Parse([]byte(`{"t":"pts","note":"n1","id":"s1","points":[[1.5,2]],"pressures":[0.6]}`))
	p, ok := m.(Pts)
	if !ok || p.Points[0][0] != 1.5 || p.Pressures[0] != 0.6 {
		t.Errorf("pts: %#v", m)
	}
	m, _ = Parse([]byte(`{"t":"view","note":"n1","scrollX":-3,"scrollY":4,"zoom":2}`))
	if v := m.(View); v.ScrollX != -3 || v.ScrollY != 4 || v.Zoom != 2 {
		t.Errorf("view: %#v", v)
	}
	m, _ = Parse([]byte(`{"t":"begin","note":"n1","el":{"id":"s1","type":"freedraw","points":[[0,0]],"pressures":[0.5]}}`))
	if b := m.(Begin); b.El.Roughness != 0 || string(b.El.LastCommittedPoint) != "null" || len(b.El.Points) != 2 {
		t.Errorf("begin element not completed: %#v", b.El)
	}
}

func TestUnknownKindsAreIgnored(t *testing.T) {
	for _, line := range []string{`{"t":"sparkles","x":1}`, `{"x":1}`, `{"t":""}`} {
		m, err := Parse([]byte(line))
		if err != nil {
			t.Errorf("%s: %v", line, err)
		}
		if _, ok := m.(Unknown); !ok {
			t.Errorf("%s: got %T", line, m)
		}
	}
}

func TestParseErrors(t *testing.T) {
	for _, line := range []string{`not json`, `{"t":"pts","points":"x"}`, `[1,2]`} {
		if _, err := Parse([]byte(line)); err == nil {
			t.Errorf("%s: no error", line)
		}
	}
}

func TestEncode(t *testing.T) {
	b, _ := Encode(Ack{Note: "n1", Updated: 5})
	if string(b) != `{"t":"ack","note":"n1","updated":5}` {
		t.Errorf("ack: %s", b)
	}
	b, _ = Encode(Follow{})
	if string(b) != `{"t":"follow"}` {
		t.Errorf("follow: %s", b)
	}
	b, _ = Encode(Active{})
	if string(b) != `{"t":"active","note":null}` {
		t.Errorf("active: %s", b)
	}
	line, _ := EncodeLine(End{Note: "n1", ID: "s1"})
	if !strings.HasSuffix(string(line), "}\n") || strings.Count(string(line), "\n") != 1 {
		t.Errorf("line: %q", line)
	}
	m, err := Parse(line)
	if err != nil || m.(End).ID != "s1" {
		t.Errorf("round trip: %v %#v", err, m)
	}
}

func TestAimingAidsRoundTrip(t *testing.T) {
	cases := []struct {
		msg  Message
		want string
	}{
		{Hover{Note: "n1", X: 120.5, Y: 340}, `{"t":"hover","note":"n1","x":120.5,"y":340}`},
		{Hover{Note: "n1", X: 0, Y: 0}, `{"t":"hover","note":"n1","x":0,"y":0}`},
		{Hover{Note: "n1", X: 5, Off: true}, `{"t":"hover","note":"n1","off":true}`},
		{HoverOn{On: true}, `{"t":"hover_on","on":true}`},
		{HoverOn{}, `{"t":"hover_on","on":false}`},
		{Screenshot{Note: "n1"}, `{"t":"screenshot","note":"n1"}`},
		{Background{Note: "n1", URL: "/api/notes/n1/background.png", W: 1264, H: 1680, Rev: 3},
			`{"t":"background","note":"n1","url":"/api/notes/n1/background.png","w":1264,"h":1680,"rev":3}`},
		{Background{Note: "n1", W: 1264, H: 1680, Rev: 3}, `{"t":"background","note":"n1","w":1264,"h":1680,"rev":3}`},
		{Background{Note: "n1", Rev: 4, Cleared: true}, `{"t":"background","note":"n1","rev":4,"cleared":true}`},
		{Background{Note: "n1", URL: "x", Rev: 2, Error: "The Mac screen picture needs the Hammerspoon overlay on the Mac."},
			`{"t":"background","note":"n1","error":"The Mac screen picture needs the Hammerspoon overlay on the Mac."}`},
		{Welcome{Proto: 3, Known: []Known{}, Hover: true}, `{"t":"welcome","proto":3,"known":[],"hover":true}`},
		{Hello{Proto: 3, Device: "d", App: "a", Token: "tok"}, `{"t":"hello","proto":3,"device":"d","app":"a","token":"tok"}`},
		{GetBackground{Note: "n1", Rev: 3, Token: "tok"}, `{"t":"get_background","note":"n1","rev":3,"token":"tok"}`},
		{Image{Note: "n1", Rev: 3, Type: "image/png", Size: 10, W: 4, H: 3}, `{"t":"image","note":"n1","rev":3,"type":"image/png","size":10,"w":4,"h":3}`},
		{Image{Note: "n1", Error: "no background"}, `{"t":"image","note":"n1","error":"no background"}`},
		{Denied{Reason: "forgotten"}, `{"t":"denied","reason":"forgotten"}`},
		{Pair{Name: "Kobo", Nonce: "ab"}, `{"t":"pair","name":"Kobo","nonce":"ab"}`},
		{PairWait{Seconds: 180}, `{"t":"pair_wait","seconds":180}`},
		{PairProof{Nonce: "cd", Proof: "ef"}, `{"t":"pair_proof","nonce":"cd","proof":"ef"}`},
		{PairProof{Proof: "ef"}, `{"t":"pair_proof","proof":"ef"}`},
		{Paired{Token: "tok", Hub: "Mac"}, `{"t":"paired","token":"tok","hub":"Mac"}`},
		{PairFailed{Reason: "wait", Seconds: 40}, `{"t":"pair_failed","reason":"wait","seconds":40}`},
		{PairRequest{ID: "r1", Name: "Kobo", Addr: "10.0.0.2", Seconds: 170}, `{"t":"pair_request","id":"r1","name":"Kobo","addr":"10.0.0.2","seconds":170,"error":""}`},
		{PairDone{ID: "r1", Name: "Kobo", Result: "paired", Text: "Paired."}, `{"t":"pair_done","id":"r1","name":"Kobo","result":"paired","text":"Paired."}`},
		{PairAnswer{ID: "r1", Code: "7KQ2"}, `{"t":"pair_answer","id":"r1","code":"7KQ2"}`},
		{PairAnswer{ID: "r1", Decline: true}, `{"t":"pair_answer","id":"r1","decline":true}`},
		{Auth{Token: "tok"}, `{"t":"auth","token":"tok"}`},
	}
	for _, c := range cases {
		b, err := Encode(c.msg)
		if err != nil {
			t.Fatalf("%s: %v", c.msg.Kind(), err)
		}
		if string(b) != c.want {
			t.Errorf("encode %s:\n got %s\nwant %s", c.msg.Kind(), b, c.want)
		}
		back, err := Parse(b)
		if err != nil {
			t.Fatalf("parse %s: %v", b, err)
		}
		again, _ := Encode(back)
		if string(again) != c.want {
			t.Errorf("round trip %s: %s", c.msg.Kind(), again)
		}
	}
}

func TestGetBackgroundRevAsWholeFloat(t *testing.T) {
	m, err := Parse([]byte(`{"t":"get_background","note":"n1","rev":1794390000123.0,"token":"tok"}`))
	if err != nil {
		t.Fatal(err)
	}
	if g := m.(GetBackground); g.Rev != 1794390000123 || g.Note != "n1" || g.Token != "tok" {
		t.Errorf("got %#v", g)
	}
	if _, err := Parse([]byte(`{"t":"get_background","note":"n1","rev":1.5}`)); err == nil {
		t.Error("a rev with a fraction was accepted")
	}
}

func TestParseHoverShapes(t *testing.T) {
	m, _ := Parse([]byte(`{"t":"hover","note":"n1","x":1.5,"y":-2}`))
	if h := m.(Hover); h.Note != "n1" || h.X != 1.5 || h.Y != -2 || h.Off {
		t.Errorf("position: %#v", h)
	}
	m, _ = Parse([]byte(`{"t":"hover","note":"n1","off":true}`))
	if h := m.(Hover); !h.Off {
		t.Errorf("off: %#v", h)
	}
	m, _ = Parse([]byte(`{"t":"welcome","proto":3,"known":[]}`))
	if w := m.(Welcome); w.Hover {
		t.Errorf("welcome without hover: %#v", w)
	}
}

func TestReportRoundTrip(t *testing.T) {
	cases := []struct {
		msg  Message
		want string
	}{
		{Report{ReportKind: "speed", Text: "line 1\nline \"2\""}, `{"t":"report","kind":"speed","text":"line 1\nline \"2\""}`},
		{ReportSaved{ReportKind: "speed", File: "speed-20261208-150405-Kobo.txt", Path: "/data/reports/speed-20261208-150405-Kobo.txt"},
			`{"t":"report_saved","kind":"speed","file":"speed-20261208-150405-Kobo.txt","path":"/data/reports/speed-20261208-150405-Kobo.txt"}`},
		{ReportSaved{ReportKind: "speed", Error: "report too large"}, `{"t":"report_saved","kind":"speed","error":"report too large"}`},
		{Welcome{Proto: 3, Known: []Known{}, Files: true, Reports: true}, `{"t":"welcome","proto":3,"known":[],"hover":false,"files":true,"reports":true}`},
	}
	for _, c := range cases {
		b, err := Encode(c.msg)
		if err != nil {
			t.Fatalf("%s: %v", c.msg.Kind(), err)
		}
		if string(b) != c.want {
			t.Errorf("encode %s:\n got %s\nwant %s", c.msg.Kind(), b, c.want)
		}
		back, err := Parse(b)
		if err != nil {
			t.Fatalf("parse %s: %v", b, err)
		}
		again, _ := Encode(back)
		if string(again) != c.want {
			t.Errorf("round trip %s: %s", c.msg.Kind(), again)
		}
	}
	m, _ := Parse([]byte(`{"t":"report","kind":"speed","text":"caf\u00e9"}`))
	if r := m.(Report); r.ReportKind != "speed" || r.Text != "café" {
		t.Errorf("report: %#v", r)
	}
	m, _ = Parse([]byte(`{"t":"welcome","proto":3,"known":[]}`))
	if w := m.(Welcome); w.Reports {
		t.Errorf("welcome without reports: %#v", w)
	}
}

func TestValidReportKind(t *testing.T) {
	for _, kind := range []string{"speed", "pictures", "a", "Speed_test-2", strings.Repeat("x", 32)} {
		if !ValidReportKind(kind) {
			t.Errorf("%q refused", kind)
		}
	}
	for _, kind := range []string{"", strings.Repeat("x", 33), "speed test", "../x", "a/b", "a.txt", "café"} {
		if ValidReportKind(kind) {
			t.Errorf("%q accepted", kind)
		}
	}
}

func TestClipRoundTrip(t *testing.T) {
	cases := []struct {
		msg  Message
		want string
	}{
		{Clip{Note: "n1", Req: 3, IDs: []string{"a", "b"}}, `{"t":"clip","note":"n1","req":3,"ids":["a","b"]}`},
		{ClipSaved{Note: "n1", Req: 3, File: "Plan 2026-12-09 14-03-22.svg", Excalidraw: "Plan 2026-12-09 14-03-22.excalidraw", Dir: "/Users/me/Downloads/Kobo clips"},
			`{"t":"clip_saved","note":"n1","req":3,"file":"Plan 2026-12-09 14-03-22.svg","excalidraw":"Plan 2026-12-09 14-03-22.excalidraw","dir":"/Users/me/Downloads/Kobo clips"}`},
		{ClipSaved{Note: "n1", Req: 4, Error: "none of the selected elements is on the Mac"},
			`{"t":"clip_saved","note":"n1","req":4,"error":"none of the selected elements is on the Mac"}`},
		{Welcome{Proto: 3, Known: []Known{}, Files: true, Reports: true, Clips: true}, `{"t":"welcome","proto":3,"known":[],"hover":false,"files":true,"reports":true,"clips":true}`},
	}
	for _, c := range cases {
		b, err := Encode(c.msg)
		if err != nil {
			t.Fatalf("%s: %v", c.msg.Kind(), err)
		}
		if string(b) != c.want {
			t.Errorf("encode %s:\n got %s\nwant %s", c.msg.Kind(), b, c.want)
		}
		back, err := Parse(b)
		if err != nil {
			t.Fatalf("parse %s: %v", b, err)
		}
		again, _ := Encode(back)
		if string(again) != c.want {
			t.Errorf("round trip %s: %s", c.msg.Kind(), again)
		}
	}
	m, _ := Parse([]byte(`{"t":"welcome","proto":3,"known":[]}`))
	if w := m.(Welcome); w.Clips {
		t.Errorf("welcome without clips: %#v", w)
	}
}
