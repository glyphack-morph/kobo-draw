package excalidraw

import (
	"bytes"
	"encoding/json"
	"fmt"
	"hash/fnv"
	"math"
	"strconv"
)

// The reader and the writer of an element as they were before unmarshal.go
// and marshal.go: Go's own JSON package does all the work. The tests compare
// old and new on the same input.

var oldWritten = func() map[Kind]map[string]json.RawMessage {
	out := map[Kind]map[string]json.RawMessage{}
	for _, k := range allKinds {
		b, _ := oldWrite(Defaults(k))
		var fields map[string]json.RawMessage
		json.Unmarshal(b, &fields)
		out[k] = fields
	}
	return out
}()

// allKinds are the known types, and "" for all others.
var allKinds = []Kind{"", Freedraw, Rectangle, Ellipse, Diamond, Line, Arrow, Text, Image, Frame}

func oldExtra(k Kind, fields map[string]json.RawMessage) map[string]json.RawMessage {
	known, ok := oldWritten[k]
	if !ok {
		known = oldWritten[""]
	}
	var out map[string]json.RawMessage
	for key, raw := range fields {
		if _, ok := known[key]; ok || madeByPlugin[key] {
			continue
		}
		if out == nil {
			out = map[string]json.RawMessage{}
		}
		out[key] = raw
	}
	return out
}

func oldRead(b []byte) (Element, error) {
	var e Element
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(b, &fields); err != nil {
		return e, err
	}
	var kind Kind
	if raw, ok := fields["type"]; ok {
		if err := json.Unmarshal(raw, &kind); err != nil {
			return e, err
		}
	}
	e = Defaults(kind)
	more := oldExtra(kind, fields)
	if !kind.Known() && len(more) > 0 {
		for key := range more {
			delete(fields, key)
		}
		var err error
		if b, err = json.Marshal(fields); err != nil {
			return e, err
		}
	}
	b, err := oldWholeNumbers(b, fields)
	if err != nil {
		return e, fmt.Errorf("element: %w", err)
	}
	type plain Element
	if err := json.Unmarshal(b, (*plain)(&e)); err != nil {
		return e, fmt.Errorf("element: %w", err)
	}
	e.Extra = more
	e.Normalize()
	return e, nil
}

func oldWholeNumbers(b []byte, fields map[string]json.RawMessage) ([]byte, error) {
	changed := false
	for _, key := range []string{"seed", "version", "versionNonce", "updated", "fontFamily"} {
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

// baseJSON holds the fields every element has, in Excalidraw's order.
type baseJSON struct {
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
}

type freedrawJSON struct {
	baseJSON
	Points             []Point         `json:"points"`
	Pressures          []float64       `json:"pressures"`
	SimulatePressure   bool            `json:"simulatePressure"`
	LastCommittedPoint json.RawMessage `json:"lastCommittedPoint"`
}

type lineJSON struct {
	baseJSON
	Points             []Point         `json:"points"`
	LastCommittedPoint json.RawMessage `json:"lastCommittedPoint"`
	StartBinding       json.RawMessage `json:"startBinding"`
	EndBinding         json.RawMessage `json:"endBinding"`
	StartArrowhead     *string         `json:"startArrowhead"`
	EndArrowhead       *string         `json:"endArrowhead"`
}

type arrowJSON struct {
	lineJSON
	Elbowed bool `json:"elbowed"`
}

type textJSON struct {
	baseJSON
	Text          string  `json:"text"`
	OriginalText  string  `json:"originalText"`
	FontSize      float64 `json:"fontSize"`
	FontFamily    int     `json:"fontFamily"`
	TextAlign     string  `json:"textAlign"`
	VerticalAlign string  `json:"verticalAlign"`
	ContainerID   *string `json:"containerId"`
	AutoResize    bool    `json:"autoResize"`
	LineHeight    float64 `json:"lineHeight"`
}

// imageJSON adds the fields of an image element, as Excalidraw writes them.
type imageJSON struct {
	baseJSON
	Status string          `json:"status"`
	FileID string          `json:"fileId"`
	Scale  [2]float64      `json:"scale"`
	Crop   json.RawMessage `json:"crop"`
}

type frameJSON struct {
	baseJSON
	Name *string `json:"name"`
}

func oldBase(e *Element) baseJSON {
	groups := e.GroupIDs
	if groups == nil {
		groups = []string{}
	}
	return baseJSON{
		ID: e.ID, Type: e.Type, X: e.X, Y: e.Y, Width: e.Width, Height: e.Height, Angle: e.Angle,
		StrokeColor: e.StrokeColor, BackgroundColor: e.BackgroundColor, FillStyle: e.FillStyle,
		StrokeWidth: e.StrokeWidth, StrokeStyle: e.StrokeStyle, Roughness: e.Roughness, Opacity: e.Opacity,
		GroupIDs: groups, FrameID: e.FrameID, Index: e.Index, Roundness: e.Roundness,
		Seed: e.Seed, Version: e.Version, VersionNonce: e.VersionNonce, IsDeleted: e.IsDeleted,
		BoundElements: orNull(e.BoundElements), Updated: e.Updated, Link: e.Link, Locked: e.Locked,
		CustomData: orNull(e.CustomData),
	}
}

func oldLine(e *Element) lineJSON {
	return lineJSON{
		baseJSON: oldBase(e), Points: nonNilPoints(e.Points), LastCommittedPoint: orNull(e.LastCommittedPoint),
		StartBinding: orNull(e.StartBinding), EndBinding: orNull(e.EndBinding),
		StartArrowhead: e.StartArrowhead, EndArrowhead: e.EndArrowhead,
	}
}

// oldWrite is MarshalJSON as it was: a struct for each type, written by Go's
// own package.
func oldWrite(e Element) ([]byte, error) {
	b, err := oldWriteKnown(e)
	if err != nil || len(e.Extra) == 0 {
		return b, err
	}
	more, err := json.Marshal(e.Extra)
	if err != nil {
		return nil, err
	}
	b[len(b)-1] = ','
	return append(b, more[1:]...), nil
}

func oldWriteKnown(e Element) ([]byte, error) {
	switch e.Type {
	case Freedraw:
		ps := e.Pressures
		if ps == nil {
			ps = []float64{}
		}
		return json.Marshal(freedrawJSON{oldBase(&e), nonNilPoints(e.Points), ps, e.SimulatePressure, orNull(e.LastCommittedPoint)})
	case Line:
		return json.Marshal(oldLine(&e))
	case Arrow:
		return json.Marshal(arrowJSON{oldLine(&e), e.Elbowed})
	case Text:
		return json.Marshal(textJSON{oldBase(&e), e.Text, e.OriginalText, e.FontSize, e.FontFamily,
			e.TextAlign, e.VerticalAlign, e.ContainerID, e.AutoResize, e.LineHeight})
	case Image:
		return json.Marshal(imageJSON{oldBase(&e), e.Status, e.FileID, e.Scale, orNull(e.Crop)})
	case Frame:
		return json.Marshal(frameJSON{oldBase(&e), e.Name})
	}
	return json.Marshal(oldBase(&e))
}

// oldPrint is Fingerprint as it was, on the bytes of oldWrite.
func oldPrint(e Element) uint64 {
	e.Version, e.VersionNonce, e.Updated, e.Seed, e.Index, e.Status, e.IsDeleted = 0, 0, 0, 0, nil, "", false
	e.BoundElements = oldCanonical(e.BoundElements, true)
	e.CustomData = oldCanonical(e.CustomData, false)
	e.LastCommittedPoint = oldCanonical(e.LastCommittedPoint, false)
	e.StartBinding = oldCanonical(e.StartBinding, false)
	e.EndBinding = oldCanonical(e.EndBinding, false)
	e.Crop = oldCanonical(e.Crop, false)
	more := e.Extra
	e.Extra = nil
	if !e.Type.Known() && len(more) > 0 {
		e.Extra = make(map[string]json.RawMessage, len(more))
		for key, raw := range more {
			e.Extra[key] = oldCanonical(raw, false)
		}
	}
	b, _ := oldWrite(e)
	h := fnv.New64a()
	h.Write(b)
	return h.Sum64()
}

func oldCanonical(raw json.RawMessage, emptyIsNull bool) json.RawMessage {
	v, ok := decodeRaw(raw)
	if !ok {
		return raw
	}
	if list, isList := v.([]any); v == nil || (emptyIsNull && isList && len(list) == 0) {
		return jsonNull()
	}
	b, err := json.Marshal(v)
	if err != nil {
		return raw
	}
	return b
}
