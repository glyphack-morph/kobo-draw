package note

import (
	"encoding/json"
	"math"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"kobodraw/internal/excalidraw"
)

// Limits of a page's lines, the tablet's too: how many, how many bytes of
// text each, and how large a number.
const (
	maxLines    = 200
	maxLineText = 1000
	maxLineSize = 100000
)

// fontHelvetica is Excalidraw's fontFamily for Helvetica, whose widths are
// those of helvetica.
const fontHelvetica = 2

// Line is one line of a page's text (Page.Lines) as the tablet wrote it,
// in the units of the page: X, Y is the top left of its box, W reaches from
// the left of its first word to the right of its last, H is the box's
// height with the line spacing.
type Line struct {
	X    float64 `json:"x"`
	Y    float64 `json:"y"`
	W    float64 `json:"w"`
	H    float64 `json:"h"`
	Text string  `json:"text"`
}

// decodeLines reads the lines of a page leniently: a line that lacks a
// field, has one of the wrong type or breaks a limit is left out, and so
// are the lines after the first maxLines good ones. nil when none is left.
func decodeLines(raw json.RawMessage) []Line {
	var list []json.RawMessage
	if json.Unmarshal(raw, &list) != nil {
		return nil
	}
	var lines []Line
	for _, b := range list {
		var f struct {
			X, Y, W, H *float64
			Text       string
		}
		if len(lines) == maxLines {
			break
		}
		if !utf8.Valid(b) || json.Unmarshal(b, &f) != nil || f.Text == "" || len(f.Text) > maxLineText {
			continue
		}
		if slices.ContainsFunc([]*float64{f.X, f.Y, f.W, f.H}, func(v *float64) bool { return v == nil || math.Abs(*v) > maxLineSize }) ||
			*f.W <= 0 || *f.H <= 0 {
			continue
		}
		lines = append(lines, Line{X: *f.X, Y: *f.Y, W: *f.W, H: *f.H, Text: f.Text})
	}
	return lines
}

// keepLines gives the page the lines of o, another copy of the same page
// note, when it shows neither lines nor a picture and o is of the same page
// as it was laid out.
func (p *Page) keepLines(o *Page) {
	if p == nil || o == nil || p.Picture != "" || p.Lines != nil || p.N != o.N || p.W != o.W || p.H != o.H || p.Layout != o.Layout {
		return
	}
	p.Lines = slices.Clone(o.Lines)
}

// PageLines returns the lines of a page that its notes give, the first
// one's that has them; nil for none.
func PageLines(notes []*Note) []Line {
	for _, n := range notes {
		if l := n.PageOf().Lines; len(l) > 0 {
			return l
		}
	}
	return nil
}

// lineElements returns the locked texts that show the lines of a page over
// its page element page, one per line. All of the page is set in one size,
// that of its body text (bodySize), and a line higher or lower than the body
// lines (a heading) in a size larger or smaller by as much. A line no app
// could show (without any width) is left out.
func lineElements(page excalidraw.Element, lines []Line) []excalidraw.Element {
	size, body := bodySize(lines)
	var out []excalidraw.Element
	for i, l := range lines {
		font := math.Round(size*l.H/body*100) / 100
		width := advances(l.Text) * font / 1000
		if !(font > 0 && width > 0) || math.IsInf(width, 0) {
			continue
		}
		el := excalidraw.Defaults(excalidraw.Text)
		el.ID = page.ID + "_line_" + strconv.Itoa(i)
		el.X, el.Y, el.Width, el.Height = page.X+l.X, page.Y+l.Y, width, l.H
		el.FontFamily, el.FontSize, el.LineHeight = fontHelvetica, font, l.H/font
		// A line end or the like inside the text would break the Text
		// Elements section of an Obsidian file.
		el.Text = strings.Map(func(r rune) rune {
			if unicode.IsControl(r) {
				return ' '
			}
			return r
		}, l.Text)
		el.OriginalText = el.Text
		el.Locked, el.Seed = true, page.Seed
		el.CustomData, _ = json.Marshal(lineMark{Kobodraw: true, Line: el.ID})
		out = append(out, el)
	}
	return out
}

// lineMark is the customData of a line's text in a book canvas: the id the
// hub gave it.
type lineMark struct {
	Kobodraw bool   `json:"kobodraw"`
	Line     string `json:"kobodraw_line"`
}

// IsPageLine reports whether el, an element of the file of the book canvas
// id, is the hub's own text of a line of a page: it names itself so and
// still has that id, or the block id an Obsidian file has for it. So a line
// is known in a file older than the canvas too, and a copy the owner made
// of one is the owner's.
func IsPageLine(id string, el excalidraw.Element) bool {
	var mark lineMark
	if el.Type != excalidraw.Text || json.Unmarshal(el.CustomData, &mark) != nil || mark.Line == "" {
		return false
	}
	return el.ID == mark.Line || el.ID == excalidraw.BlockID(id, mark.Line)
}

// bodySize returns the font size at which the body lines of a page are as
// wide as on the tablet, the median of what each of them asks for, and the
// height of a body line: the height most lines have, the smaller one on a
// tie. Lines without any width do not count.
func bodySize(lines []Line) (size, body float64) {
	count := map[float64]int{}
	for _, l := range lines {
		if advances(l.Text) == 0 {
			continue
		}
		count[l.H]++
		if c, most := count[l.H], count[body]; c > most || (c == most && l.H < body) {
			body = l.H
		}
	}
	var sizes []float64
	for _, l := range lines {
		if a := advances(l.Text); a > 0 && l.H == body {
			sizes = append(sizes, l.W*1000/a)
		}
	}
	if len(sizes) == 0 {
		return 0, 1
	}
	slices.Sort(sizes)
	mid := len(sizes) / 2
	if len(sizes)%2 == 0 {
		return (sizes[mid-1] + sizes[mid]) / 2, body
	}
	return sizes[mid], body
}

// advances returns the width of s in Helvetica, in thousandths of the font
// size.
func advances(s string) float64 {
	sum := 0
	for _, r := range s {
		sum += advance(r)
	}
	return float64(sum)
}

// advance returns the width of one character; one the table lacks counts
// as wide as a digit.
func advance(r rune) int {
	for _, run := range helvetica {
		if i := int(r - run.first); i >= 0 && i < len(run.widths) {
			return run.widths[i]
		}
	}
	return 556
}

// helvetica holds the advances of Liberation Sans Regular, which has the
// widths of Helvetica and Arial, in thousandths of the font size: runs of
// characters that follow each other in Unicode, from first on. Read once
// from web/excalidraw/fonts/Liberation/LiberationSans-Regular.woff2; it is
// the Latin letters and signs books use.
var helvetica = []struct {
	first  rune
	widths []int
}{
	{' ', []int{
		278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
		556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
		1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
		667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
		333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
		556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
	}},
	{'¡', []int{
		333, 556, 556, 556, 556, 260, 556, 333, 737, 370, 556, 584, 0, 737, 552, 400,
		549, 333, 333, 333, 576, 537, 278, 333, 333, 365, 556, 834, 834, 834, 611, 667,
		667, 667, 667, 667, 667, 1000, 722, 667, 667, 667, 667, 278, 278, 278, 278, 722,
		722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611, 556,
		556, 556, 556, 556, 556, 889, 500, 556, 556, 556, 556, 278, 278, 278, 278, 556,
		556, 556, 556, 556, 556, 556, 549, 611, 556, 556, 556, 556, 500, 556, 500,
	}},
	{'Œ', []int{1000, 944}},
	{'–', []int{556, 1000}},
	{'‘', []int{222, 222}},
	{'“', []int{333, 333}},
	{'…', []int{1000}},
}
