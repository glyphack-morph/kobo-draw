// Package protocol defines the messages exchanged between the tablet, the hub
// and viewers, and converts them to and from single JSON lines.
package protocol

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
)

// Proto is the protocol version spoken by this package.
const Proto = 3

// Message is any protocol message. Kind returns the value of its t field.
type Message interface {
	Kind() string
}

// NoteEvent is a message that changes one note.
type NoteEvent interface {
	Message
	note.Event
	NoteID() string
}

// Hello is the first line of a tablet's stroke connection. Token is the
// device token the tablet got at pairing.
type Hello struct {
	Proto  int    `json:"proto"`
	Device string `json:"device"`
	App    string `json:"app"`
	Token  string `json:"token,omitempty"`
}

// Known is a note id with its updated time, as listed in Welcome.
type Known struct {
	ID      string `json:"id"`
	Updated int64  `json:"updated"`
}

// Welcome answers Hello with every note the hub holds.
// Hover tells the device whether to stream hover positions.
type Welcome struct {
	Proto int     `json:"proto"`
	Known []Known `json:"known"`
	Hover bool    `json:"hover"`
}

// Ack confirms that a note snapshot was stored.
type Ack struct {
	Note    string `json:"note"`
	Updated int64  `json:"updated"`
}

// Snapshot carries a full note. Its kind is "note".
type Snapshot struct {
	Note *note.Note `json:"note"`
}

// Begin starts a stroke with its first points.
type Begin struct {
	Note string             `json:"note"`
	El   excalidraw.Element `json:"el"`
}

// Pts appends points, relative to the element's x and y, and their pressures
// to a freedraw element.
type Pts struct {
	Note      string             `json:"note"`
	ID        string             `json:"id"`
	Points    []excalidraw.Point `json:"points"`
	Pressures []float64          `json:"pressures"`
}

// End closes a stroke.
type End struct {
	Note string `json:"note"`
	ID   string `json:"id"`
}

// Add adds a complete element.
type Add struct {
	Note string             `json:"note"`
	El   excalidraw.Element `json:"el"`
}

// Update replaces a complete element.
type Update struct {
	Note string             `json:"note"`
	El   excalidraw.Element `json:"el"`
}

// Delete removes elements.
type Delete struct {
	Note string   `json:"note"`
	IDs  []string `json:"ids"`
}

// View sets the tablet view of a note in Excalidraw's terms.
type View struct {
	Note    string  `json:"note"`
	ScrollX float64 `json:"scrollX"`
	ScrollY float64 `json:"scrollY"`
	Zoom    float64 `json:"zoom"`
}

// Rename sets a note's name.
type Rename struct {
	Note string `json:"note"`
	Name string `json:"name"`
}

// Active says which note the tablet shows. An empty Note encodes as null.
type Active struct {
	Note string `json:"note"`
}

// Notes lists notes for viewers.
type Notes struct {
	Notes []note.Summary `json:"notes"`
}

// Follow asks the hub to send the viewer whatever note the tablet shows.
type Follow struct{}

// Open asks the hub to send the viewer one note regardless of the tablet.
type Open struct {
	Note string `json:"note"`
}

// Hover is the pen position in scene units while it floats above the screen.
// Off says the pen left hover range or touched down; it then carries no
// position. Both shapes decode into this struct.
type Hover struct {
	Note string  `json:"note"`
	X    float64 `json:"x"`
	Y    float64 `json:"y"`
	Off  bool    `json:"off"`
}

// HoverOn says whether the device should stream hover positions.
type HoverOn struct {
	On bool `json:"on"`
}

// Screen is the size of the tablet's screen in pixels, the way it is turned
// now.
type Screen struct {
	W int `json:"w"`
	H int `json:"h"`
}

// Mouse asks the computer to act as if its mouse was used at a scene point
// of the note. Action is "click" or "scroll". DX and DY are the distance
// the pen moved during a scroll, in tablet screen pixels.
type Mouse struct {
	Note   string  `json:"note"`
	Action string  `json:"kind"`
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	DX     float64 `json:"dx"`
	DY     float64 `json:"dy"`
}

// Screenshot asks a viewer to capture the screen area of its overlay frame
// and post it as the background of the note.
type Screenshot struct {
	Note string `json:"note"`
}

// Background says a background image for a note is ready, was cleared, or
// could not be made. It encodes in one of three shapes:
//
//	{"t":"background","note":"<id>","url":"<path>","w":1264,"h":1680,"rev":3}
//	{"t":"background","note":"<id>","rev":4,"cleared":true}
//	{"t":"background","note":"<id>","error":"<text>"}
//
// Tablets get the first shape without url; viewers get it with the path of
// the image on port 8787. Fields that are zero are left out.
type Background struct {
	Note    string `json:"note"`
	URL     string `json:"url"`
	W       int    `json:"w"`
	H       int    `json:"h"`
	Rev     int    `json:"rev"`
	Cleared bool   `json:"cleared"`
	Error   string `json:"error"`
}

// GetBackground is the first line of a connection that downloads one
// background image.
type GetBackground struct {
	Note  string `json:"note"`
	Rev   int    `json:"rev"`
	Token string `json:"token"`
}

// Image is the header line before the raw bytes of a background image. With
// Error set no bytes follow.
type Image struct {
	Note  string `json:"note"`
	Rev   int    `json:"rev,omitempty"`
	Type  string `json:"type,omitempty"`
	Size  int    `json:"size,omitempty"`
	W     int    `json:"w,omitempty"`
	H     int    `json:"h,omitempty"`
	Error string `json:"error,omitempty"`
}

// Denied tells a tablet the hub does not accept its token. The hub closes
// the connection after it.
type Denied struct {
	Reason string `json:"reason"`
}

// Pair is the first line of a pairing connection.
type Pair struct {
	Name  string `json:"name"`
	Nonce string `json:"nonce"`
}

// PairWait says the Mac was asked for the code and how many seconds the
// request stays open.
type PairWait struct {
	Seconds int `json:"seconds"`
}

// PairProof carries a pairing proof. The hub's proof comes with its nonce.
type PairProof struct {
	Nonce string `json:"nonce,omitempty"`
	Proof string `json:"proof"`
}

// Paired ends a pairing: Token is the tablet's new device token and Hub
// the name of the Mac.
type Paired struct {
	Token string `json:"token"`
	Hub   string `json:"hub"`
}

// PairFailed ends a pairing that did not succeed. Seconds says when to try
// again, for the wait and closed reasons.
type PairFailed struct {
	Reason  string `json:"reason"`
	Seconds int    `json:"seconds,omitempty"`
}

// PairRequest asks the viewers on the Mac for the code a tablet shows.
type PairRequest struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Addr    string `json:"addr"`
	Seconds int    `json:"seconds"`
	Error   string `json:"error"`
}

// PairDone tells viewers how a pairing request ended.
type PairDone struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Result string `json:"result"`
}

// PairAnswer is a viewer's answer to a pairing request: the typed code, or
// a decline.
type PairAnswer struct {
	ID      string `json:"id"`
	Code    string `json:"code,omitempty"`
	Decline bool   `json:"decline,omitempty"`
}

// Auth is the first frame a viewer sends, with the local token.
type Auth struct {
	Token string `json:"token"`
}

// Unknown is a message whose kind this package does not know. It is ignored.
type Unknown struct {
	T string `json:"-"`
}

func (Hello) Kind() string         { return "hello" }
func (Welcome) Kind() string       { return "welcome" }
func (Ack) Kind() string           { return "ack" }
func (Snapshot) Kind() string      { return "note" }
func (Begin) Kind() string         { return "begin" }
func (Pts) Kind() string           { return "pts" }
func (End) Kind() string           { return "end" }
func (Add) Kind() string           { return "add" }
func (Update) Kind() string        { return "update" }
func (Delete) Kind() string        { return "delete" }
func (View) Kind() string          { return "view" }
func (Rename) Kind() string        { return "rename" }
func (Active) Kind() string        { return "active" }
func (Notes) Kind() string         { return "notes" }
func (Follow) Kind() string        { return "follow" }
func (Open) Kind() string          { return "open" }
func (Hover) Kind() string         { return "hover" }
func (HoverOn) Kind() string       { return "hover_on" }
func (Screen) Kind() string        { return "screen" }
func (Screenshot) Kind() string    { return "screenshot" }
func (Mouse) Kind() string         { return "mouse" }
func (Background) Kind() string    { return "background" }
func (GetBackground) Kind() string { return "get_background" }
func (Image) Kind() string         { return "image" }
func (Denied) Kind() string        { return "denied" }
func (Pair) Kind() string          { return "pair" }
func (PairWait) Kind() string      { return "pair_wait" }
func (PairProof) Kind() string     { return "pair_proof" }
func (Paired) Kind() string        { return "paired" }
func (PairFailed) Kind() string    { return "pair_failed" }
func (PairRequest) Kind() string   { return "pair_request" }
func (PairDone) Kind() string      { return "pair_done" }
func (PairAnswer) Kind() string    { return "pair_answer" }
func (Auth) Kind() string          { return "auth" }
func (u Unknown) Kind() string     { return u.T }

// UnmarshalJSON also reads a rev written as a float with a zero fraction,
// like 1794390000123.0, which KOReader's JSON encoder writes for large whole
// numbers on 32-bit devices.
func (m *GetBackground) UnmarshalJSON(b []byte) error {
	var raw struct {
		Note  string      `json:"note"`
		Rev   json.Number `json:"rev"`
		Token string      `json:"token"`
	}
	if err := json.Unmarshal(b, &raw); err != nil {
		return err
	}
	*m = GetBackground{Note: raw.Note, Token: raw.Token}
	if raw.Rev == "" {
		return nil
	}
	f, err := raw.Rev.Float64()
	if err != nil || f != math.Trunc(f) {
		return fmt.Errorf("rev %q is not a whole number", raw.Rev)
	}
	m.Rev = int(f)
	return nil
}

// MarshalJSON writes null for an empty note id.
func (a Active) MarshalJSON() ([]byte, error) {
	if a.Note == "" {
		return []byte(`{"note":null}`), nil
	}
	return json.Marshal(struct {
		Note string `json:"note"`
	}{a.Note})
}

// MarshalJSON writes off without x and y when the pen left, and x and y
// without off otherwise.
func (m Hover) MarshalJSON() ([]byte, error) {
	if m.Off {
		return json.Marshal(struct {
			Note string `json:"note"`
			Off  bool   `json:"off"`
		}{m.Note, true})
	}
	return json.Marshal(struct {
		Note string  `json:"note"`
		X    float64 `json:"x"`
		Y    float64 `json:"y"`
	}{m.Note, m.X, m.Y})
}

// MarshalJSON writes the error shape when Error is set, the cleared shape
// when Cleared is set and the ready shape otherwise, as described on
// Background.
func (m Background) MarshalJSON() ([]byte, error) {
	if m.Error != "" {
		return json.Marshal(struct {
			Note  string `json:"note"`
			Error string `json:"error"`
		}{m.Note, m.Error})
	}
	if m.Cleared {
		return json.Marshal(struct {
			Note    string `json:"note"`
			Rev     int    `json:"rev,omitempty"`
			Cleared bool   `json:"cleared"`
		}{m.Note, m.Rev, true})
	}
	return json.Marshal(struct {
		Note string `json:"note"`
		URL  string `json:"url,omitempty"`
		W    int    `json:"w,omitempty"`
		H    int    `json:"h,omitempty"`
		Rev  int    `json:"rev,omitempty"`
	}{m.Note, m.URL, m.W, m.H, m.Rev})
}

// decodeAs reads line into a message of type T and returns it as a value.
func decodeAs[T Message](line []byte) (Message, error) {
	var m T
	err := json.Unmarshal(line, &m)
	return m, err
}

// decoder reads one kind of message.
type decoder struct {
	kind   string
	decode func(line []byte) (Message, error)
}

// decoderOf returns the decoder of messages of type T.
func decoderOf[T Message]() decoder {
	var m T
	return decoder{kind: m.Kind(), decode: decodeAs[T]}
}

// decoders maps each known kind to the function that reads its message.
var decoders = byKind(
	decoderOf[Hello](),
	decoderOf[Welcome](),
	decoderOf[Ack](),
	decoderOf[Snapshot](),
	decoderOf[Begin](),
	decoderOf[Pts](),
	decoderOf[End](),
	decoderOf[Add](),
	decoderOf[Update](),
	decoderOf[Delete](),
	decoderOf[View](),
	decoderOf[Rename](),
	decoderOf[Active](),
	decoderOf[Notes](),
	decoderOf[Follow](),
	decoderOf[Open](),
	decoderOf[Hover](),
	decoderOf[HoverOn](),
	decoderOf[Screen](),
	decoderOf[Screenshot](),
	decoderOf[Mouse](),
	decoderOf[Background](),
	decoderOf[GetBackground](),
	decoderOf[Image](),
	decoderOf[Denied](),
	decoderOf[Pair](),
	decoderOf[PairWait](),
	decoderOf[PairProof](),
	decoderOf[Paired](),
	decoderOf[PairFailed](),
	decoderOf[PairRequest](),
	decoderOf[PairDone](),
	decoderOf[PairAnswer](),
	decoderOf[Auth](),
)

func byKind(list ...decoder) map[string]func(line []byte) (Message, error) {
	out := make(map[string]func(line []byte) (Message, error), len(list))
	for _, d := range list {
		out[d.kind] = d.decode
	}
	return out
}

// Parse decodes one JSON object into a typed message. The result is a value,
// not a pointer, for example Begin. An unknown or missing t gives Unknown and no error.
func Parse(line []byte) (Message, error) {
	var head struct {
		T string `json:"t"`
	}
	if err := json.Unmarshal(line, &head); err != nil {
		return nil, fmt.Errorf("parse message: %w", err)
	}
	decode, known := decoders[head.T]
	if !known {
		return Unknown{T: head.T}, nil
	}
	msg, err := decode(line)
	if err != nil {
		return nil, fmt.Errorf("parse %s: %w", head.T, err)
	}
	return msg, nil
}

// Encode returns the message as one compact JSON object with t as its first field.
// It does not append a newline.
func Encode(m Message) ([]byte, error) {
	body, err := json.Marshal(m)
	if err != nil {
		return nil, fmt.Errorf("encode %s: %w", m.Kind(), err)
	}
	kind, _ := json.Marshal(m.Kind())
	var b bytes.Buffer
	b.Grow(len(body) + len(kind) + 8)
	b.WriteString(`{"t":`)
	b.Write(kind)
	if len(body) > 2 {
		b.WriteByte(',')
		b.Write(body[1:])
		return b.Bytes(), nil
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

// EncodeLine is Encode followed by a newline, for NDJSON streams.
func EncodeLine(m Message) ([]byte, error) {
	b, err := Encode(m)
	if err != nil {
		return nil, err
	}
	return append(b, '\n'), nil
}
