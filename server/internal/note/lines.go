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
// its page element page, one per line, in the sizes of lineSizes. A line no
// app could show (without any width) is left out.
func lineElements(page excalidraw.Element, lines []Line) []excalidraw.Element {
	sizes := lineSizes(lines)
	var out []excalidraw.Element
	for i, l := range lines {
		font := sizes[i]
		if font == 0 {
			continue
		}
		el := excalidraw.Defaults(excalidraw.Text)
		el.ID = page.ID + "_line_" + strconv.Itoa(i)
		el.X, el.Y, el.Width, el.Height = page.X+l.X, page.Y+l.Y, advances(l.Text)*font/1000, l.H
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
		markMade(&el)
		out = append(out, el)
	}
	return out
}

// lineSizes returns the font size of each line, by the rule the tablet draws
// a page's lines by (PageLines.bitmap in page_lines.lua). A line fits at the
// size its text is as wide as its box, at most the height of the line, or
// the letters would reach into the next. Justified lines are stretched, so
// what they fit at is more than the size they are set in: all lines of one
// height take the size a quarter of them fit at, and a line that fits only
// at a smaller one (in slanted letters, say) takes that. So no line ends
// right of its box, over what is written in the margin.
func lineSizes(lines []Line) []float64 {
	sizes, byHeight := make([]float64, len(lines)), map[float64][]float64{}
	for i, l := range lines {
		if a := advances(l.Text); a > 0 {
			sizes[i] = math.Floor(min(l.H, l.W*1000/a)*100) / 100
			byHeight[l.H] = append(byHeight[l.H], sizes[i])
		}
	}
	for _, fits := range byHeight {
		slices.Sort(fits)
	}
	for i, l := range lines {
		if fits := byHeight[l.H]; len(fits) > 0 {
			sizes[i] = min(sizes[i], fits[(len(fits)-1)/4])
		}
	}
	return sizes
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

// advance returns the width of one character. One the table lacks counts as
// wide as a digit, and from U+2100 on, where the signs, the fractions and the
// scripts of East Asia are, as wide as the font is high.
func advance(r rune) int {
	for _, run := range helvetica {
		if i := int(r - run.first); i >= 0 && i < len(run.widths) {
			return run.widths[i]
		}
	}
	if r >= 0x2100 {
		return 1000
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
