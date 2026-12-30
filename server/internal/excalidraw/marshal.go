package excalidraw

import "encoding/json"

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

func orNull(raw json.RawMessage) json.RawMessage {
	if len(raw) == 0 {
		return jsonNull()
	}
	return raw
}

func (e *Element) base() baseJSON {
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

func (e *Element) line() lineJSON {
	return lineJSON{
		baseJSON: e.base(), Points: nonNilPoints(e.Points), LastCommittedPoint: orNull(e.LastCommittedPoint),
		StartBinding: orNull(e.StartBinding), EndBinding: orNull(e.EndBinding),
		StartArrowhead: e.StartArrowhead, EndArrowhead: e.EndArrowhead,
	}
}

func nonNilPoints(p []Point) []Point {
	if p == nil {
		return []Point{}
	}
	return p
}

// MarshalJSON writes the base fields plus only the fields of the element's
// type, then what Extra holds.
func (e Element) MarshalJSON() ([]byte, error) {
	b, err := e.marshalKnown()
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

func (e Element) marshalKnown() ([]byte, error) {
	switch e.Type {
	case Freedraw:
		ps := e.Pressures
		if ps == nil {
			ps = []float64{}
		}
		return json.Marshal(freedrawJSON{e.base(), nonNilPoints(e.Points), ps, e.SimulatePressure, orNull(e.LastCommittedPoint)})
	case Line:
		return json.Marshal(e.line())
	case Arrow:
		return json.Marshal(arrowJSON{e.line(), e.Elbowed})
	case Text:
		return json.Marshal(textJSON{e.base(), e.Text, e.OriginalText, e.FontSize, e.FontFamily,
			e.TextAlign, e.VerticalAlign, e.ContainerID, e.AutoResize, e.LineHeight})
	case Image:
		return json.Marshal(imageJSON{e.base(), e.Status, e.FileID, e.Scale, orNull(e.Crop)})
	case Frame:
		return json.Marshal(frameJSON{e.base(), e.Name})
	}
	return json.Marshal(e.base())
}
