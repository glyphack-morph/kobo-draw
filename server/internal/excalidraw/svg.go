package excalidraw

import (
	"fmt"
	"html"
	"math"
	"strings"
)

const (
	svgPad = 20
	// freedrawScale is how many times wider than strokeWidth Excalidraw draws
	// a freedraw stroke at pressure 0.5.
	freedrawScale = 4.25
)

// box is a bounding rectangle.
type box struct{ minX, minY, maxX, maxY float64 }

func (b *box) add(o box) {
	b.minX, b.minY = min(b.minX, o.minX), min(b.minY, o.minY)
	b.maxX, b.maxY = max(b.maxX, o.maxX), max(b.maxY, o.maxY)
}

// abs returns the element's points in scene coordinates.
func (e *Element) abs() [][2]float64 {
	out := make([][2]float64, len(e.Points))
	for i, p := range e.Points {
		out[i] = [2]float64{e.X + p[0], e.Y + p[1]}
	}
	return out
}

// linear reports whether the element is drawn through its points: a
// stroke, line or arrow.
func (e *Element) linear() bool {
	return (e.Type == Freedraw || e.Type == Line || e.Type == Arrow) && len(e.Points) > 0
}

// pivot is the point the element turns around, as Excalidraw turns it:
// the middle of its box, for a stroke, line or arrow the middle of its
// points' box.
func (e *Element) pivot() (float64, float64) {
	if !e.linear() {
		return e.X + e.Width/2, e.Y + e.Height/2
	}
	b := pointBox(e.abs())
	return (b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2
}

// pointBox is the box around points, which must not be empty.
func pointBox(pts [][2]float64) box {
	b := box{pts[0][0], pts[0][1], pts[0][0], pts[0][1]}
	for _, p := range pts[1:] {
		b.add(box{p[0], p[1], p[0], p[1]})
	}
	return b
}

// Bounds returns the box the element covers, turned with it: its least
// and greatest x and y.
func (e *Element) Bounds() (minX, minY, maxX, maxY float64) {
	b := e.bounds()
	return b.minX, b.minY, b.maxX, b.maxY
}

// bounds is the box the element covers on the page, turned with it.
func (e *Element) bounds() box {
	pad := e.drawWidth() / 2
	b := pointBox(e.turned())
	return box{b.minX - pad, b.minY - pad, b.maxX + pad, b.maxY + pad}
}

// turned returns the points of a stroke, line or arrow, else the corners
// of the element's box, turned with it.
func (e *Element) turned() [][2]float64 {
	pts := [][2]float64{{e.X, e.Y}, {e.X + e.Width, e.Y}, {e.X, e.Y + e.Height}, {e.X + e.Width, e.Y + e.Height}}
	if e.linear() {
		pts = e.abs()
	}
	if e.Angle != 0 {
		cx, cy := e.pivot()
		c, s := math.Cos(e.Angle), math.Sin(e.Angle)
		for i, p := range pts {
			dx, dy := p[0]-cx, p[1]-cy
			pts[i] = [2]float64{cx + dx*c - dy*s, cy + dx*s + dy*c}
		}
	}
	return pts
}

// Touches reports whether the element reaches into the box x1..x2, y1..y2:
// a stroke, line or arrow with a point or a part between two points, any
// other element with its own box.
func (e *Element) Touches(x1, y1, x2, y2 float64) bool {
	b := e.bounds()
	if b.maxX < x1 || b.minX > x2 || b.maxY < y1 || b.minY > y2 {
		return false
	}
	if !e.linear() {
		return true
	}
	pts := e.turned()
	for i, p := range pts {
		if q := pts[max(i-1, 0)]; crosses(q[0], q[1], p[0], p[1], x1, y1, x2, y2) {
			return true
		}
	}
	return false
}

// crosses reports whether the line from ax, ay to bx, by has a part in the
// box x1..x2, y1..y2: what is left of it between the box's sides, first
// across, then down.
func crosses(ax, ay, bx, by, x1, y1, x2, y2 float64) bool {
	from, to := 0.0, 1.0
	for _, s := range [][4]float64{{ax, bx - ax, x1, x2}, {ay, by - ay, y1, y2}} {
		at, d, low, high := s[0], s[1], s[2], s[3]
		if d == 0 {
			if at < low || at > high {
				return false
			}
			continue
		}
		t1, t2 := (low-at)/d, (high-at)/d
		from, to = max(from, min(t1, t2)), min(to, max(t1, t2))
	}
	return from <= to
}

// drawWidth is the line width the element is drawn with. Freedraw follows
// Excalidraw's pressure rule at the stroke's mean pressure.
func (e *Element) drawWidth() float64 {
	if e.Type == Text || e.Type == Image {
		return 0
	}
	if e.Type != Freedraw {
		return e.StrokeWidth
	}
	mean := DefaultPressure
	if len(e.Pressures) > 0 {
		sum := 0.0
		for _, p := range e.Pressures {
			sum += p
		}
		mean = sum / float64(len(e.Pressures))
	}
	return e.StrokeWidth * freedrawScale * (1 - 0.6*(1-2*mean))
}

// SVG renders elements as a plain SVG image on a white background, cropped
// to them with a small margin: strokes as polylines, shapes as outlines
// with their fill colour, dashed and dotted outlines, arrows with their
// arrowheads, text, and pictures, each at its opacity and turned by its
// angle. images maps the file id of each picture to the URL it is shown
// from, usually a data URL; a picture without one is drawn as a thin grey
// frame.
func SVG(elements []Element, images map[string]string) []byte {
	drawn := make([]Element, 0, len(elements))
	for _, el := range elements {
		if el.Type != Frame {
			drawn = append(drawn, el)
		}
	}
	elements = drawn
	b := box{0, 0, 100, 100}
	for i := range elements {
		if i == 0 {
			b = elements[0].bounds()
			continue
		}
		b.add(elements[i].bounds())
	}
	x, y := b.minX-svgPad, b.minY-svgPad
	w, h := b.maxX-b.minX+2*svgPad, b.maxY-b.minY+2*svgPad
	var s strings.Builder
	fmt.Fprintf(&s, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="%s %s %s %s" width="%s" height="%s">`+"\n",
		num(x), num(y), num(w), num(h), num(w), num(h))
	fmt.Fprintf(&s, `<rect x="%s" y="%s" width="%s" height="%s" fill="#ffffff"/>`+"\n", num(x), num(y), num(w), num(h))
	for i := range elements {
		e := &elements[i]
		if e.Angle != 0 {
			cx, cy := e.pivot()
			fmt.Fprintf(&s, `<g transform="rotate(%s %s %s)">`, num(e.Angle*180/math.Pi), num(cx), num(cy))
		}
		if e.Type == Image {
			s.WriteString(e.svgImage(images[e.FileID]))
		} else {
			s.WriteString(e.svg())
		}
		if e.Angle != 0 {
			s.WriteString("</g>")
		}
		s.WriteByte('\n')
	}
	s.WriteString("</svg>\n")
	return []byte(s.String())
}

func num(v float64) string {
	return fmt.Sprintf("%.2f", math.Round(v*100)/100)
}

func (e *Element) strokeAttrs() string {
	return fmt.Sprintf(`fill="none" stroke="%s" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round"%s`,
		html.EscapeString(e.StrokeColor), num(e.drawWidth()), e.opacityAttr())
}

// shapeAttrs are the attributes of a rectangle, ellipse or diamond: its
// outline, dashed or dotted when its stroke style says so, filled with its
// background colour. Every fill style is drawn as a solid fill.
func (e *Element) shapeAttrs() string {
	attrs := e.strokeAttrs() + e.dashAttr()
	if e.BackgroundColor == "" || e.BackgroundColor == "transparent" {
		return attrs
	}
	return strings.Replace(attrs, `fill="none"`, fmt.Sprintf(`fill="%s"`, html.EscapeString(e.BackgroundColor)), 1)
}

// dashAttr is the dash pattern of a dashed or dotted outline, the one
// Excalidraw uses, or nothing for a solid one.
func (e *Element) dashAttr() string {
	switch e.StrokeStyle {
	case "dashed":
		return fmt.Sprintf(` stroke-dasharray="8 %s"`, num(8+e.StrokeWidth))
	case "dotted":
		return fmt.Sprintf(` stroke-dasharray="1.5 %s"`, num(6+e.StrokeWidth))
	}
	return ""
}

// opacityAttr is the element's opacity when it is below 100 percent.
func (e *Element) opacityAttr() string {
	if e.Opacity <= 0 || e.Opacity >= 100 {
		return ""
	}
	return fmt.Sprintf(` opacity="%s"`, num(e.Opacity/100))
}

func (e *Element) svg() string {
	switch e.Type {
	case Freedraw:
		return fmt.Sprintf(`<polyline points="%s" %s/>`, pointList(e.abs()), e.strokeAttrs())
	case Line:
		return fmt.Sprintf(`<polyline points="%s" %s%s/>`, pointList(e.abs()), e.strokeAttrs(), e.dashAttr())
	case Rectangle:
		return fmt.Sprintf(`<rect x="%s" y="%s" width="%s" height="%s" %s/>`,
			num(e.X), num(e.Y), num(e.Width), num(e.Height), e.shapeAttrs())
	case Ellipse:
		return fmt.Sprintf(`<ellipse cx="%s" cy="%s" rx="%s" ry="%s" %s/>`,
			num(e.X+e.Width/2), num(e.Y+e.Height/2), num(e.Width/2), num(e.Height/2), e.shapeAttrs())
	case Diamond:
		cx, cy := e.X+e.Width/2, e.Y+e.Height/2
		corners := [][2]float64{{cx, e.Y}, {e.X + e.Width, cy}, {cx, e.Y + e.Height}, {e.X, cy}}
		return fmt.Sprintf(`<polygon points="%s" %s/>`, pointList(corners), e.shapeAttrs())
	case Arrow:
		return e.svgArrow()
	case Text:
		return e.svgText()
	case Frame:
		return ""
	}
	return ""
}

// svgImage draws a picture stretched over the element's box, or a thin grey
// frame when href is empty. Crop is not drawn.
func (e *Element) svgImage(href string) string {
	if href == "" {
		return fmt.Sprintf(`<rect x="%s" y="%s" width="%s" height="%s" fill="none" stroke="#adb5bd" stroke-width="1"/>`,
			num(e.X), num(e.Y), num(e.Width), num(e.Height))
	}
	return fmt.Sprintf(`<image x="%s" y="%s" width="%s" height="%s" preserveAspectRatio="none" href="%s"%s/>`,
		num(e.X), num(e.Y), num(e.Width), num(e.Height), html.EscapeString(href), e.opacityAttr())
}

func pointList(pts [][2]float64) string {
	parts := make([]string, len(pts))
	for i, p := range pts {
		parts[i] = num(p[0]) + "," + num(p[1])
	}
	return strings.Join(parts, " ")
}

// svgArrow draws the shaft and the arrowhead at each end that has one.
func (e *Element) svgArrow() string {
	pts := e.abs()
	if len(pts) < 2 {
		return ""
	}
	n := len(pts)
	var heads strings.Builder
	heads.WriteString(e.svgArrowhead(e.StartArrowhead, pts[1], pts[0]))
	heads.WriteString(e.svgArrowhead(e.EndArrowhead, pts[n-2], pts[n-1]))
	return fmt.Sprintf(`<g %s><polyline points="%s"%s/>%s</g>`, e.strokeAttrs(), pointList(pts), e.dashAttr(), heads.String())
}

// legacyArrowheads are old arrowhead names and the names Excalidraw reads
// them as.
var legacyArrowheads = map[string]string{
	"dot": "circle", "crowfoot_one": "cardinality_one",
	"crowfoot_many": "cardinality_many", "crowfoot_one_or_many": "cardinality_one_or_many",
}

// arrowheadSize is Excalidraw's full arrowhead size in scene units
// (getArrowheadSize in packages/element/src/bounds.ts).
func arrowheadSize(kind string) float64 {
	switch kind {
	case "arrow":
		return 25
	case "diamond", "diamond_outline":
		return 12
	case "cardinality_one", "cardinality_exactly_one", "cardinality_zero_or_one":
		return 20
	}
	return 15
}

// arrowheadAngle is the angle in degrees between the shaft and each side
// of an arrowhead drawn at a size (getArrowheadAngle).
func arrowheadAngle(kind string, size float64) float64 {
	switch kind {
	case "bar":
		return 90
	case "arrow":
		return 20 + 10*min(1, max(0, (25-size)/15))
	}
	return 25
}

// svgArrowhead draws one arrowhead at tip, pointing away from prev, sized
// like Excalidraw does for a last segment of this length: the full size,
// shrunk to half the segment (a quarter for diamonds). Excalidraw also lets
// a head grow past a short last segment of a bent arrow; the preview leaves
// that out.
func (e *Element) svgArrowhead(head *string, prev, tip [2]float64) string {
	if head == nil || *head == "" {
		return ""
	}
	kind := *head
	if v, ok := legacyArrowheads[kind]; ok {
		kind = v
	}
	length := math.Hypot(tip[0]-prev[0], tip[1]-prev[1])
	if length == 0 {
		return ""
	}
	nx, ny := (tip[0]-prev[0])/length, (tip[1]-prev[1])/length
	share := 0.5
	if kind == "diamond" || kind == "diamond_outline" {
		share = 0.25
	}
	size := min(arrowheadSize(kind), length*share)
	fill := e.StrokeColor
	if strings.HasSuffix(kind, "_outline") {
		fill = "#ffffff"
	}
	fillAttr := fmt.Sprintf(`fill="%s"`, html.EscapeString(fill))
	if kind == "circle" || kind == "circle_outline" {
		r := max(size+e.StrokeWidth-2, 1) / 2
		return fmt.Sprintf(`<circle cx="%s" cy="%s" r="%s" %s/>`, num(tip[0]), num(tip[1]), num(r), fillAttr)
	}
	a := arrowheadAngle(kind, size) * math.Pi / 180
	back := [2]float64{tip[0] - nx*size, tip[1] - ny*size}
	side := func(turn float64) [2]float64 {
		dx, dy := back[0]-tip[0], back[1]-tip[1]
		c, s := math.Cos(turn), math.Sin(turn)
		return [2]float64{tip[0] + dx*c - dy*s, tip[1] + dx*s + dy*c}
	}
	left, right := side(-a), side(a)
	switch kind {
	case "triangle", "triangle_outline":
		return fmt.Sprintf(`<polygon points="%s" %s/>`, pointList([][2]float64{tip, left, right}), fillAttr)
	case "diamond", "diamond_outline":
		far := [2]float64{tip[0] - 2*size*nx, tip[1] - 2*size*ny}
		return fmt.Sprintf(`<polygon points="%s" %s/>`, pointList([][2]float64{tip, left, far, right}), fillAttr)
	}
	return fmt.Sprintf(`<polyline points="%s"/>`, pointList([][2]float64{left, tip, right}))
}

// textAnchors maps an Excalidraw text alignment to the SVG text anchor and
// the share of the element's width where that anchor sits.
var textAnchors = map[string]struct {
	anchor string
	share  float64
}{
	"left":   {"start", 0},
	"center": {"middle", 0.5},
	"right":  {"end", 1},
}

func (e *Element) svgText() string {
	a, ok := textAnchors[e.TextAlign]
	if !ok {
		a = textAnchors["left"]
	}
	x := num(e.X + e.Width*a.share)
	var s strings.Builder
	fmt.Fprintf(&s, `<text x="%s" y="%s" font-size="%s" font-family="Excalifont, Virgil, sans-serif" fill="%s" text-anchor="%s" dominant-baseline="text-before-edge"%s>`,
		x, num(e.Y), num(e.FontSize), html.EscapeString(e.StrokeColor), a.anchor, e.opacityAttr())
	for i, line := range strings.Split(e.Text, "\n") {
		dy := "0"
		if i > 0 {
			dy = num(e.FontSize * e.LineHeight)
		}
		fmt.Fprintf(&s, `<tspan x="%s" dy="%s">%s</tspan>`, x, dy, html.EscapeString(line))
	}
	s.WriteString("</text>")
	return s.String()
}
