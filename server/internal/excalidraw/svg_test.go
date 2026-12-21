package excalidraw

import (
	"fmt"
	"math"
	"strings"
	"testing"
)

func TestSVGDrawsFillDashesAndOpacity(t *testing.T) {
	r := Defaults(Rectangle)
	r.ID, r.Width, r.Height = "r", 50, 40
	r.BackgroundColor, r.StrokeStyle, r.Opacity = "#a5d8ff", "dashed", 50
	e := Defaults(Ellipse)
	e.ID, e.Width, e.Height, e.StrokeStyle = "e", 30, 30, "dotted"
	a := Defaults(Arrow)
	a.ID, a.Points, a.StrokeStyle = "a", []Point{{0, 0}, {100, 0}}, "dashed"
	svg := string(SVG([]Element{r, e, a}, nil))
	for _, want := range []string{
		`fill="#a5d8ff"`, `stroke-dasharray="8 10.00"`, `opacity="0.50"`,
		`<ellipse cx="15.00" cy="15.00" rx="15.00" ry="15.00" fill="none"`, `stroke-dasharray="1.5 8.00"`,
		`<polyline points="0.00,0.00 100.00,0.00" stroke-dasharray="8 10.00"/>`,
	} {
		if !strings.Contains(svg, want) {
			t.Errorf("no %s in\n%s", want, svg)
		}
	}
	// The arrowhead stays solid.
	if strings.Count(svg, "stroke-dasharray") != 3 {
		t.Errorf("dashes:\n%s", svg)
	}
	// Plain elements get none of it.
	plain := string(SVG([]Element{Defaults(Rectangle)}, nil))
	if strings.Contains(plain, "dasharray") || strings.Contains(plain, "opacity") || strings.Count(plain, `fill="none"`) != 1 {
		t.Errorf("plain rectangle:\n%s", plain)
	}
}

func TestSVGSkipsFrames(t *testing.T) {
	name := "Budget"
	frame := Defaults(Frame)
	frame.ID, frame.X, frame.Y, frame.Width, frame.Height, frame.Name = "f1", 10000, 20000, 500, 300, &name
	plain := string(SVG(nil, nil))
	withFrame := string(SVG([]Element{frame}, nil))
	if withFrame != plain || strings.Contains(withFrame, name) {
		t.Errorf("frame affected SVG output:\n%s", withFrame)
	}
}

// TestSVGDrawsTurnedElementsTurned: Excalidraw's angle is in radians,
// clockwise around the middle of the element's box, for strokes, lines
// and arrows the middle of their points' box. The picture is cropped to
// the turned elements.
func TestSVGDrawsTurnedElementsTurned(t *testing.T) {
	r := Defaults(Rectangle)
	r.ID, r.Width, r.Height, r.Angle = "r", 100, 20, math.Pi/2
	s := Defaults(Freedraw)
	s.ID, s.X, s.Y, s.Points, s.Angle = "s", 10, 300, []Point{{0, 0}, {100, 40}}, math.Pi
	tx := Defaults(Text)
	tx.ID, tx.X, tx.Y, tx.Width, tx.Height, tx.Text, tx.Angle = "t", 0, 500, 60, 20, "hi", -math.Pi/4
	img := Defaults(Image)
	img.ID, img.X, img.Y, img.Width, img.Height, img.Angle = "i", 0, 700, 40, 30, math.Pi/6
	a := Defaults(Arrow)
	a.ID, a.X, a.Y, a.Points, a.Angle = "a", 0, 900, []Point{{0, 0}, {80, 0}}, math.Pi/2
	svg := string(SVG([]Element{r, s, tx, img, a}, map[string]string{}))
	for _, want := range []string{
		`<g transform="rotate(90.00 50.00 10.00)"><rect `,
		`<g transform="rotate(180.00 60.00 320.00)"><polyline `,
		`<g transform="rotate(-45.00 30.00 510.00)"><text `,
		`<g transform="rotate(30.00 20.00 715.00)"><rect `,
		`<g transform="rotate(90.00 40.00 900.00)"><g `,
	} {
		if !strings.Contains(svg, want) {
			t.Errorf("no %s in\n%s", want, svg)
		}
	}
	// The rectangle turned upright reaches 40 above and below its middle.
	var x, y, w, h float64
	if _, err := fmt.Sscanf(svg[strings.Index(svg, `viewBox="`)+9:], "%f %f %f %f", &x, &y, &w, &h); err != nil {
		t.Fatal(err)
	}
	if y > 10-50-1-svgPad+0.01 {
		t.Errorf("the crop starts at y %v, above which the turned rectangle reaches", y)
	}
	if plain := string(SVG([]Element{Defaults(Rectangle)}, nil)); strings.Contains(plain, "rotate") {
		t.Errorf("an element that is not turned got a turn:\n%s", plain)
	}
}
