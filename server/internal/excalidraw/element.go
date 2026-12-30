// Package excalidraw holds the Excalidraw element model used as the note
// format, the completion of partial elements with default values, the
// Obsidian Excalidraw plugin wrapper, and a simple SVG renderer.
package excalidraw

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"reflect"
	"regexp"
	"slices"
	"strconv"
)

// Kind is an Excalidraw element type.
type Kind string

// Element types a note may hold.
const (
	Freedraw  Kind = "freedraw"
	Rectangle Kind = "rectangle"
	Ellipse   Kind = "ellipse"
	Diamond   Kind = "diamond"
	Line      Kind = "line"
	Arrow     Kind = "arrow"
	Text      Kind = "text"
	Image     Kind = "image"
	Frame     Kind = "frame"
)

// MaxFileID is the longest file id of an image element accepted.
const MaxFileID = 128

// Point is a [dx, dy] offset from the element's x, y.
type Point [2]float64

// Roundness is Excalidraw's corner style.
type Roundness struct {
	Type  int      `json:"type"`
	Value *float64 `json:"value,omitempty"`
}

// Element is one Excalidraw element. Which fields are written depends on
// Type; see MarshalJSON. Fields that may hold any JSON value in Excalidraw
// (bindings, boundElements, customData, lastCommittedPoint) are kept as raw
// JSON and default to null.
type Element struct {
	ID              string          `json:"id"`
	Type            Kind            `json:"type"`
	X               float64         `json:"x"`
	Y               float64         `json:"y"`
	Width           float64         `json:"width"`
	Height          float64         `json:"height"`
	Angle           float64         `json:"angle"`
	StrokeColor     string          `json:"strokeColor"`
	BackgroundColor string          `json:"backgroundColor"`
	FillStyle       string          `json:"fillStyle"`
	StrokeWidth     float64         `json:"strokeWidth"`
	StrokeStyle     string          `json:"strokeStyle"`
	Roughness       float64         `json:"roughness"`
	Opacity         float64         `json:"opacity"`
	GroupIDs        []string        `json:"groupIds"`
	FrameID         *string         `json:"frameId"`
	Index           *string         `json:"index"`
	Roundness       *Roundness      `json:"roundness"`
	Seed            int64           `json:"seed"`
	Version         int64           `json:"version"`
	VersionNonce    int64           `json:"versionNonce"`
	IsDeleted       bool            `json:"isDeleted"`
	BoundElements   json.RawMessage `json:"boundElements"`
	Updated         int64           `json:"updated"`
	Link            *string         `json:"link"`
	Locked          bool            `json:"locked"`
	CustomData      json.RawMessage `json:"customData"`
	Name            *string         `json:"name"`

	Points             []Point         `json:"points"`
	Pressures          []float64       `json:"pressures"`
	SimulatePressure   bool            `json:"simulatePressure"`
	LastCommittedPoint json.RawMessage `json:"lastCommittedPoint"`
	StartBinding       json.RawMessage `json:"startBinding"`
	EndBinding         json.RawMessage `json:"endBinding"`
	StartArrowhead     *string         `json:"startArrowhead"`
	EndArrowhead       *string         `json:"endArrowhead"`
	Elbowed            bool            `json:"elbowed"`

	Text          string  `json:"text"`
	OriginalText  string  `json:"originalText"`
	FontSize      float64 `json:"fontSize"`
	FontFamily    int     `json:"fontFamily"`
	TextAlign     string  `json:"textAlign"`
	VerticalAlign string  `json:"verticalAlign"`
	ContainerID   *string `json:"containerId"`
	AutoResize    bool    `json:"autoResize"`
	LineHeight    float64 `json:"lineHeight"`

	// FileID names the picture of an image element in the document's files
	// map. Status, Scale and Crop are kept as Excalidraw writes them; Crop
	// is raw JSON and defaults to null.
	FileID string          `json:"fileId"`
	Status string          `json:"status"`
	Scale  [2]float64      `json:"scale"`
	Crop   json.RawMessage `json:"crop"`

	// Extra holds what this package does not know: fields that newer
	// Excalidraws and other apps add to an element, and for a type that is
	// not Known all but the base fields. Written back as it came. Never
	// changed in place, so copies of an element may share it.
	Extra map[string]json.RawMessage `json:"-"`

	// padded says the second point of a freedraw is a copy of its only
	// point, added by Normalize. It is not part of the JSON form.
	padded bool
}

var idPattern = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

// ValidID reports whether s is a non-empty id of letters, digits, dash and underscore.
func ValidID(s string) bool {
	return idPattern.MatchString(s)
}

// Known reports whether k is one of the element types this package knows
// the fields of. Elements of other types (an embedded web page, what a newer
// Excalidraw adds) are kept as they are and drawn by nobody but Excalidraw.
func (k Kind) Known() bool {
	switch k {
	case Freedraw, Rectangle, Ellipse, Diamond, Line, Arrow, Text, Image, Frame:
		return true
	}
	return false
}

// UnmarshalJSON reads an element that may hold only the fields the device
// owns. Missing fields get the defaults for the element's type, and derived
// fields are recomputed with Normalize.
func (e *Element) UnmarshalJSON(b []byte) error {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(b, &fields); err != nil {
		return err
	}
	var kind Kind
	if raw, ok := fields["type"]; ok {
		if err := json.Unmarshal(raw, &kind); err != nil {
			return err
		}
	}
	*e = Defaults(kind)
	more := extra(kind, fields)
	if !kind.Known() && len(more) > 0 {
		// A field of another type may have the name of one here, and be
		// something else.
		for key := range more {
			delete(fields, key)
		}
		var err error
		if b, err = json.Marshal(fields); err != nil {
			return err
		}
	}
	b, err := wholeNumbers(b, fields)
	if err != nil {
		return fmt.Errorf("element: %w", err)
	}
	type plain Element
	if err := json.Unmarshal(b, (*plain)(e)); err != nil {
		return fmt.Errorf("element: %w", err)
	}
	e.Extra = more
	e.Normalize()
	return nil
}

// wholeNumberFields are the integer fields of an element. Some JSON encoders
// write large whole numbers with a fractional zero, like 1794242717442.0,
// which Go refuses to read into an integer.
var wholeNumberFields = []string{"seed", "version", "versionNonce", "updated", "fontFamily"}

// wholeNumbers rewrites integer fields written as floats into plain integers
// and returns b, whose fields are given, unchanged when nothing needed it.
func wholeNumbers(b []byte, fields map[string]json.RawMessage) ([]byte, error) {
	changed := false
	for _, key := range wholeNumberFields {
		raw, ok := fields[key]
		if !ok || !bytes.ContainsAny(raw, ".eE") {
			continue
		}
		f, err := strconv.ParseFloat(string(raw), 64)
		if err != nil {
			continue
		}
		fields[key] = json.RawMessage(strconv.FormatInt(int64(math.Round(f)), 10))
		changed = true
	}
	if !changed {
		return b, nil
	}
	return json.Marshal(fields)
}

// Clone returns a copy that shares no slices with e.
func (e Element) Clone() Element {
	e.GroupIDs = append([]string{}, e.GroupIDs...)
	e.Points = append([]Point(nil), e.Points...)
	e.Pressures = append([]float64(nil), e.Pressures...)
	if e.Name != nil {
		name := *e.Name
		e.Name = &name
	}
	return e
}

// FileIDs returns the file ids the pictures among els show, each once, in
// order.
func FileIDs(els []Element) []string {
	var out []string
	seen := map[string]bool{}
	for _, el := range els {
		if el.Type == Image && !seen[el.FileID] {
			seen[el.FileID] = true
			out = append(out, el.FileID)
		}
	}
	return out
}

// ValidFileID reports whether s can name a file: an id of letters, digits,
// dash and underscore of at most MaxFileID characters.
func ValidFileID(s string) bool {
	return len(s) <= MaxFileID && ValidID(s)
}

// Validate checks the element against the note format rules.
func (e *Element) Validate() error {
	if !ValidID(e.ID) {
		return fmt.Errorf("element id %q is not valid", e.ID)
	}
	if e.Type == "" {
		return fmt.Errorf("element %s: has no type", e.ID)
	}
	if !e.Type.Known() {
		return nil
	}
	if e.StrokeWidth <= 0 && e.Type != Text {
		return fmt.Errorf("%s %s: strokeWidth must be positive", e.Type, e.ID)
	}
	switch e.Type {
	case Freedraw:
		return e.validateFreedraw()
	case Line, Arrow:
		return e.validateSegment()
	case Rectangle, Ellipse, Diamond:
		return e.validateBox()
	case Image:
		return e.validateImage()
	case Frame:
		return nil
	}
	return e.validateText()
}

func (e *Element) validateFreedraw() error {
	if len(e.Points) == 0 {
		return fmt.Errorf("freedraw %s: needs at least one point", e.ID)
	}
	return ValidatePressures(e.Pressures)
}

func (e *Element) validateSegment() error {
	if len(e.Points) < 2 {
		return fmt.Errorf("%s %s: needs at least two points, got %d", e.Type, e.ID, len(e.Points))
	}
	return nil
}

func (e *Element) validateBox() error {
	if e.Width <= 0 || e.Height <= 0 {
		return fmt.Errorf("%s %s: width and height must be positive", e.Type, e.ID)
	}
	return nil
}

func (e *Element) validateImage() error {
	if !ValidFileID(e.FileID) {
		return fmt.Errorf("image %s: fileId %q is not valid", e.ID, e.FileID)
	}
	return e.validateBox()
}

func (e *Element) validateText() error {
	if e.FontSize <= 0 {
		return fmt.Errorf("text %s: fontSize must be positive", e.ID)
	}
	if e.Width <= 0 || e.Height <= 0 {
		return fmt.Errorf("text %s: width and height must be positive", e.ID)
	}
	return nil
}

// ValidatePressures checks that every pressure is within 0 and 1.
func ValidatePressures(ps []float64) error {
	for i, p := range ps {
		if p < 0 || p > 1 {
			return fmt.Errorf("pressure %d is %v, outside 0..1", i, p)
		}
	}
	return nil
}

// SameDrawing reports whether two elements draw the same and carry the same
// data. version, versionNonce and updated are not compared, since the hub
// bumps them on its own copy, and neither is seed, which the device does not
// send on the wire. Empty and missing lists count as equal, raw JSON values
// are compared without their whitespace, and a missing raw value equals null.
// A field in Extra counts where both have it (see ExtraChanged).
func (e Element) SameDrawing(o Element) bool {
	if e.ExtraChanged(o) || !slices.Equal(e.Points, o.Points) || !slices.Equal(e.Pressures, o.Pressures) || !slices.Equal(e.GroupIDs, o.GroupIDs) {
		return false
	}
	raws := [][2]json.RawMessage{
		{e.BoundElements, o.BoundElements}, {e.CustomData, o.CustomData}, {e.LastCommittedPoint, o.LastCommittedPoint},
		{e.StartBinding, o.StartBinding}, {e.EndBinding, o.EndBinding}, {e.Crop, o.Crop},
	}
	for _, r := range raws {
		if !sameRaw(r[0], r[1]) {
			return false
		}
	}
	e.Version, e.VersionNonce, e.Updated, e.Seed, e.padded = 0, 0, 0, 0, false
	o.Version, o.VersionNonce, o.Updated, o.Seed, o.padded = 0, 0, 0, 0, false
	e.Points, e.Pressures, e.GroupIDs, e.Extra = nil, nil, nil, nil
	o.Points, o.Pressures, o.GroupIDs, o.Extra = nil, nil, nil, nil
	e.BoundElements, e.CustomData, e.LastCommittedPoint, e.StartBinding, e.EndBinding, e.Crop = nil, nil, nil, nil, nil, nil
	o.BoundElements, o.CustomData, o.LastCommittedPoint, o.StartBinding, o.EndBinding, o.Crop = nil, nil, nil, nil, nil, nil
	return reflect.DeepEqual(e, o)
}

// sameRaw compares raw JSON values by what they hold, not by their
// whitespace or key order, with a missing value equal to null.
func sameRaw(a, b json.RawMessage) bool {
	a, b = orNull(a), orNull(b)
	if bytes.Equal(a, b) {
		return true
	}
	return bytes.Equal(canonical(a, false), canonical(b, false))
}
