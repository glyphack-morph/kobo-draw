package excalidraw

import (
	"encoding/json"
	"strings"
	"unicode/utf8"
)

// Text layout constants of the note format.
const (
	DefaultPressure = 0.5
	FontExcalifont  = 5
	TextLineHeight  = 1.25
	textCharWidth   = 0.6
)

// Raw JSON defaults are made fresh on every call because decoding into a
// json.RawMessage reuses its backing array.
func jsonNull() json.RawMessage { return json.RawMessage("null") }

// customDataMark is the customData of what is drawn on the tablet.
const customDataMark = `{"kobodraw":true}`

func ptr[T any](v T) *T { return &v }

// Defaults returns an element of the given type with every field the device
// does not own set to the note format's default.
func Defaults(k Kind) Element {
	e := Element{
		Type: k, BackgroundColor: "transparent", FillStyle: "solid",
		StrokeColor: "#1e1e1e", StrokeWidth: 2, StrokeStyle: "solid",
		Opacity: 100, GroupIDs: []string{},
		Seed: 1, Version: 1, VersionNonce: 1,
		BoundElements: jsonNull(), CustomData: json.RawMessage(customDataMark),
		LastCommittedPoint: jsonNull(), StartBinding: jsonNull(), EndBinding: jsonNull(),
		Crop: jsonNull(),
	}
	switch k {
	case Rectangle:
		e.Roughness, e.Roundness = 1, &Roundness{Type: 3}
	case Ellipse:
		e.Roughness = 1
	case Diamond:
		e.Roughness, e.Roundness = 1, &Roundness{Type: 2}
	case Line:
		e.Roundness = &Roundness{Type: 2}
	case Arrow:
		e.Roundness, e.EndArrowhead = &Roundness{Type: 2}, ptr("arrow")
	case Image:
		e.StrokeColor, e.Status, e.Scale = "transparent", "saved", [2]float64{1, 1}
	case Text:
		e.FontSize, e.FontFamily = 20, FontExcalifont
		e.TextAlign, e.VerticalAlign = "left", "top"
		e.LineHeight, e.AutoResize = TextLineHeight, true
	}
	return e
}

// Normalize recomputes the fields that follow from others: freedraw and
// linear sizes from their points, pressures to one per point, a second point
// for one point strokes (Excalidraw drops freedraw with fewer than two),
// originalText, and an estimated text size when none was given.
func (e *Element) Normalize() {
	switch e.Type {
	case Freedraw:
		e.normalizeFreedraw()
	case Line, Arrow:
		e.FitPoints()
	case Text:
		e.normalizeText()
	}
}

func (e *Element) normalizeFreedraw() {
	if len(e.Points) == 1 {
		e.Points = append(e.Points, e.Points[0])
		e.padded = true
	}
	for len(e.Pressures) < len(e.Points) {
		e.Pressures = append(e.Pressures, lastOr(e.Pressures, DefaultPressure))
	}
	e.Pressures = e.Pressures[:len(e.Points)]
	e.FitPoints()
}

// DropPadding removes the second point of a freedraw when Normalize added it
// as a copy of the only point, so the stroke holds that point once again.
func (e *Element) DropPadding() {
	if !e.padded {
		return
	}
	e.padded = false
	e.Points = e.Points[:1]
	e.Pressures = e.Pressures[:min(1, len(e.Pressures))]
}

func lastOr(ps []float64, fallback float64) float64 {
	if len(ps) == 0 {
		return fallback
	}
	return ps[len(ps)-1]
}

// FitPoints sets width and height to the bounding box of the points.
func (e *Element) FitPoints() {
	if len(e.Points) == 0 {
		return
	}
	minX, minY, maxX, maxY := e.Points[0][0], e.Points[0][1], e.Points[0][0], e.Points[0][1]
	for _, p := range e.Points[1:] {
		minX, maxX = min(minX, p[0]), max(maxX, p[0])
		minY, maxY = min(minY, p[1]), max(maxY, p[1])
	}
	e.Width, e.Height = maxX-minX, maxY-minY
}

func (e *Element) normalizeText() {
	if e.OriginalText == "" {
		e.OriginalText = e.Text
	}
	if e.Width > 0 && e.Height > 0 {
		return
	}
	e.Width, e.Height = TextSize(e.Text, e.FontSize, e.LineHeight)
}

// TextSize estimates a text box: 0.6 times the font size per character of
// the longest line, and lineHeight times the font size per line.
func TextSize(text string, fontSize, lineHeight float64) (w, h float64) {
	lines := strings.Split(text, "\n")
	longest := 1
	for _, l := range lines {
		longest = max(longest, utf8.RuneCountInString(l))
	}
	return textCharWidth * fontSize * float64(longest), lineHeight * fontSize * float64(len(lines))
}
