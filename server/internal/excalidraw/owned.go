package excalidraw

import "encoding/json"

// Owned wraps an element so it encodes with only the fields the device owns.
// The hub fills in the rest with Defaults when it decodes the element.
type Owned struct {
	El Element
}

type ownedBase struct {
	ID          string  `json:"id"`
	Type        Kind    `json:"type"`
	X           float64 `json:"x"`
	Y           float64 `json:"y"`
	Width       float64 `json:"width"`
	Height      float64 `json:"height"`
	StrokeColor string  `json:"strokeColor"`
	StrokeWidth float64 `json:"strokeWidth"`
	Updated     int64   `json:"updated"`
}

type ownedFreedraw struct {
	ownedBase
	Points           []Point   `json:"points"`
	Pressures        []float64 `json:"pressures"`
	SimulatePressure bool      `json:"simulatePressure"`
}

// ownedLinear writes both arrowheads, null included: a missing
// endArrowhead would decode as the arrow default "arrow".
type ownedLinear struct {
	ownedBase
	Points         []Point `json:"points"`
	StartArrowhead *string `json:"startArrowhead"`
	EndArrowhead   *string `json:"endArrowhead"`
}

type ownedText struct {
	ownedBase
	Text          string  `json:"text"`
	OriginalText  string  `json:"originalText"`
	FontSize      float64 `json:"fontSize"`
	FontFamily    int     `json:"fontFamily"`
	TextAlign     string  `json:"textAlign"`
	VerticalAlign string  `json:"verticalAlign"`
	LineHeight    float64 `json:"lineHeight"`
	AutoResize    bool    `json:"autoResize"`
	ContainerID   *string `json:"containerId"`
}

// ownedImage writes what the device sets on a picture it places: its file,
// that it is locked and what it is for.
type ownedImage struct {
	ownedBase
	FileID     string          `json:"fileId"`
	Locked     bool            `json:"locked"`
	CustomData json.RawMessage `json:"customData"`
}

type ownedFrame struct {
	ID          string  `json:"id"`
	Type        Kind    `json:"type"`
	X           float64 `json:"x"`
	Y           float64 `json:"y"`
	Width       float64 `json:"width"`
	Height      float64 `json:"height"`
	StrokeColor string  `json:"strokeColor"`
	StrokeWidth float64 `json:"strokeWidth"`
	Updated     int64   `json:"updated"`
	Name        *string `json:"name"`
}

// MarshalJSON writes the device owned fields of the element's type.
func (o Owned) MarshalJSON() ([]byte, error) {
	e := o.El
	b := ownedBase{e.ID, e.Type, e.X, e.Y, e.Width, e.Height, e.StrokeColor, e.StrokeWidth, e.Updated}
	switch e.Type {
	case Freedraw:
		return json.Marshal(ownedFreedraw{b, nonNilPoints(e.Points), e.Pressures, false})
	case Line, Arrow:
		return json.Marshal(ownedLinear{b, nonNilPoints(e.Points), e.StartArrowhead, e.EndArrowhead})
	case Text:
		return json.Marshal(ownedText{b, e.Text, e.OriginalText, e.FontSize, e.FontFamily,
			e.TextAlign, e.VerticalAlign, e.LineHeight, e.AutoResize, nil})
	case Image:
		return json.Marshal(ownedImage{b, e.FileID, e.Locked, orNull(e.CustomData)})
	case Frame:
		return json.Marshal(ownedFrame{e.ID, e.Type, e.X, e.Y, e.Width, e.Height, e.StrokeColor, e.StrokeWidth, e.Updated, e.Name})
	}
	return json.Marshal(b)
}

func nonNilPoints(p []Point) []Point {
	if p == nil {
		return []Point{}
	}
	return p
}
