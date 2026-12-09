package excalidraw

import (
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
