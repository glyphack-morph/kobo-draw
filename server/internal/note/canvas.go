package note

import (
	"cmp"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"slices"
	"strconv"
	"strings"

	"kobodraw/internal/excalidraw"
)

// Look of a page label in a book canvas: the look of the tablet's page
// stamps (Book.STAMP_SIZE, STAMP_COLOR and STAMP_GAP in book.lua), a small
// grey text just above the page.
const (
	stampSize  = 16
	stampColor = "#868e96"
	stampGap   = 6
)

// maxAllPages bounds the pages a canvas with every page shows, so a
// broken page count cannot make it endless.
const maxAllPages = 100000

// PageGap is the room between the bottom of one page's block in a book
// canvas and the top of the next, between two columns and above the pages
// and each sheet (see sheetsAbove).
const PageGap = 200

// Key returns what groups the notes of one book (its own notes and its
// page notes) into one canvas: the book's id when it has one, as the
// tablet matches books first, else its file, else its title.
func (b *Book) Key() string {
	switch {
	case b.ID != "":
		return "id:" + b.ID
	case b.File != "":
		return "file:" + b.File
	}
	return "title:" + b.Title
}

// CanvasPage is one page a book canvas shows: page N at the size W by H,
// with the notes written on it (none for a page without notes). Picture is
// the file id of a picture of the page to show under them, "" for none
// (see pageElements). Lines is the page's text, for a page without a
// picture, nil for none (see PageLines). Anchor is where the page is in the
// book's text, the zero Anchor for none (see PageAnchor). Bare is a page
// that only has ink beside it: its ink shows, the page does not. Joined is
// a page that lies under the one before it, when that one shows, as on the
// tablet, since ink reaches from one to the other (see BookPages).
type CanvasPage struct {
	N       int
	W, H    float64
	Notes   []*Note
	Picture string
	Lines   []Line
	Anchor  Anchor
	Bare    bool
	Joined  bool
}

// PageAnchor returns the anchor of a page that its notes give, the first
// one's that has one; the zero Anchor for none.
func PageAnchor(notes []*Note) Anchor {
	for _, n := range notes {
		if a := n.PageOf().Anchor; a != (Anchor{}) {
			return a
		}
	}
	return Anchor{}
}

// PageName is what page n of a book is called: "p. 5".
func PageName(n int) string { return "p. " + strconv.Itoa(n) }

// pageLabel is the text of the label above page p: "p. N", and its
// chapter after a comma when its anchor names one, so the Mac shows and
// finds the chapter of a page.
func pageLabel(p CanvasPage) string {
	label := PageName(p.N)
	if ch := strings.Join(strings.Fields(p.Anchor.Chapter), " "); ch != "" {
		label += ", " + ch
	}
	return label
}

// noted reports whether the note holds an element that is not deleted.
func noted(n *Note) bool {
	return slices.ContainsFunc(n.Elements, func(el excalidraw.Element) bool { return !el.IsDeleted })
}

// IsHighlight reports whether el is the tablet's copy of a highlight of
// the book.
func IsHighlight(el excalidraw.Element) bool {
	var custom struct {
		Highlight json.RawMessage `json:"kobodraw_highlight"`
	}
	json.Unmarshal(el.CustomData, &custom)
	return custom.Highlight != nil
}

// HasInk reports whether the notes hold more than copies of highlights.
func HasInk(notes []*Note) bool {
	return slices.ContainsFunc(notes, func(n *Note) bool {
		return slices.ContainsFunc(n.Elements, func(el excalidraw.Element) bool { return !el.IsDeleted && !IsHighlight(el) })
	})
}

// tabletGap is the gap between two pages on the tablet's canvas, as a
// share of the page's width (Column.GAP_SHARE in page_column.lua).
const tabletGap = 1.0 / 32

// inkOnPages says, from the page notes of one layout by page, which pages
// have ink on them or a highlight (on), ink that starts at another page
// included, with the pages placed as on the tablet's canvas; and which
// pages such ink joins to the one before (joined). Ink of the sheets
// counts where the tablet found it on a page (Page.Reached).
func inkOnPages(byPage map[int][]*Note, sheets []*Note) (on, joined map[int]bool) {
	on, joined = map[int]bool{}, map[int]bool{}
	drawn := map[string]bool{}
	for _, s := range sheets {
		for _, el := range s.Elements {
			if !el.IsDeleted {
				drawn[CanvasPrefix(s.ID())+el.ID] = true
			}
		}
	}
	for n, notes := range byPage {
		for _, s := range notes {
			on[n] = on[n] || slices.ContainsFunc(strings.Fields(s.PageOf().Reached), func(id string) bool { return drawn[id] })
			own := s.PageOf()
			height := func(m int) float64 {
				if other := byPage[m]; len(other) > 0 {
					return other[0].PageOf().H * own.W / other[0].PageOf().W
				}
				return own.H
			}
			for _, el := range s.Elements {
				if el.IsDeleted {
					continue
				}
				_, y1, _, y2 := el.Bounds()
				on[n] = on[n] || IsHighlight(el) || el.Touches(0, 0, own.W, own.H)
				top := own.H + own.W*tabletGap
				for m := n + 1; top <= y2 && m-n < maxReach; m++ {
					if el.Touches(0, top, own.W, top+height(m)) {
						on[m] = true
						for j := n + 1; j <= m; j++ {
							joined[j] = true
						}
					}
					top += height(m) + own.W*tabletGap
				}
				bottom := -own.W * tabletGap
				for m := n - 1; m >= 1 && bottom >= y1 && n-m < maxReach; m-- {
					if el.Touches(0, bottom-height(m), own.W, bottom) {
						on[m] = true
						for j := m + 1; j <= n; j++ {
							joined[j] = true
						}
					}
					bottom -= height(m) + own.W*tabletGap
				}
			}
		}
	}
	return on, joined
}

// maxReach bounds how many pages on ink is looked for.
const maxReach = 1000

// BookPages returns the pages a book canvas shows, in page order, from the
// page notes of one book, sheets being the book's own notes. By default
// the pages with ink on them, also ink that only reaches onto the page
// from another page or a sheet, and the pages with highlights; a page
// whose note has ink only beside the page comes Bare, so no ink is lost.
// With all every page from 1 to the greatest page count or page number
// the notes give. A page takes the size its first page note (oldest
// first) gives; a page without one that of the nearest page that has one,
// the lower one on a tie. Only page notes with elements are listed with
// their page, but for a page only ink from elsewhere reaches.
func BookPages(notes []*Note, all bool, sheets ...*Note) []CanvasPage {
	byPage := map[int][]*Note{}
	last := 0
	for _, n := range notes {
		if p := n.PageOf(); p != nil {
			byPage[p.N] = append(byPage[p.N], n)
			last = max(last, min(max(p.N, p.Of), maxAllPages))
		}
	}
	known := slices.Sorted(func(yield func(int) bool) {
		for n := range byPage {
			if !yield(n) {
				return
			}
		}
	})
	on, joined := inkOnPages(byPage, sheets)
	var out []CanvasPage
	add := func(n int) {
		size := byPage[nearest(known, n)]
		oldestFirst(size)
		p := size[0].PageOf()
		page := CanvasPage{N: n, W: p.W, H: p.H}
		for _, m := range byPage[n] {
			if noted(m) {
				page.Notes = append(page.Notes, m)
			}
		}
		if on[n] && len(page.Notes) == 0 {
			page.Notes = byPage[n]
		}
		page.Bare = !all && !on[n]
		page.Joined = joined[n]
		if all || len(page.Notes) > 0 {
			out = append(out, page)
		}
	}
	if !all {
		for _, n := range known {
			add(n)
		}
		return out
	}
	for n := 1; n <= last && len(known) > 0; n++ {
		add(n)
	}
	return out
}

// nearest returns the number in sorted, which must not be empty, nearest
// to n, the lower one on a tie.
func nearest(sorted []int, n int) int {
	i, _ := slices.BinarySearch(sorted, n)
	switch {
	case i == len(sorted):
		return sorted[i-1]
	case i == 0 || sorted[i] == n:
		return sorted[i]
	case n-sorted[i-1] <= sorted[i]-n:
		return sorted[i-1]
	}
	return sorted[i]
}

// oldestFirst sorts notes by creation time, then id.
func oldestFirst(notes []*Note) {
	slices.SortFunc(notes, func(a, b *Note) int {
		return cmp.Or(cmp.Compare(a.Kobodraw.Created, b.Kobodraw.Created), cmp.Compare(a.ID(), b.ID()))
	})
}

// PageFileID is the file id of the picture of a page in the book canvas
// id, page being the page number with the column's prefix in front ("41"
// in the first column): 40 hex digits, the form the Obsidian Excalidraw
// plugin gives file ids.
func PageFileID(id, page string) string {
	sum := sha1.Sum([]byte(id + "\x00" + page))
	return hex.EncodeToString(sum[:])
}

// CanvasColumn is one column of a book canvas: the pages of one layout of
// the book (see BookPages).
type CanvasColumn struct {
	Layout string
	Pages  []CanvasPage
}

// LayoutTag tells layouts apart in a few characters: 6 hex digits of a
// hash of the layout.
func LayoutTag(layout string) string {
	sum := sha256.Sum256([]byte(layout))
	return hex.EncodeToString(sum[:3])
}

// Offset is where a note lies in a book canvas: its element at x, y lies
// at x+DX, y+DY.
type Offset struct {
	DX float64 `json:"dx"`
	DY float64 `json:"dy"`
}

// Unbounded stands for no limit in a Block.
const Unbounded = math.MaxFloat64

// Block is a part of a book canvas that belongs to the note Note: the
// places X1 <= x < X2, Y1 <= y < Y2 (Unbounded for no limit).
type Block struct {
	Note string  `json:"note"`
	X1   float64 `json:"x1"`
	Y1   float64 `json:"y1"`
	X2   float64 `json:"x2"`
	Y2   float64 `json:"y2"`
}

// BookLayout says where each note of a book canvas lies (Notes, by note
// id) and which note each place of the canvas belongs to (Blocks).
type BookLayout struct {
	Notes  map[string]Offset `json:"notes"`
	Blocks []Block           `json:"blocks"`
}

// At is the one place that decides which note a place of a book canvas
// belongs to: the note of the block that holds x, y, else of the nearest
// block (a page shown without a note, or a column without one, lies
// between blocks that have one), the first of them on a tie. Nearest is
// by the distance across plus the distance down to the block's edge. ""
// when there is no block at all. Only notes that exist have blocks: the
// Mac never makes a note.
func (l *BookLayout) At(x, y float64) string {
	best, far := "", Unbounded
	for _, b := range l.Blocks {
		d := max(b.X1-x, 0, x-b.X2) + max(b.Y1-y, 0, y-b.Y2)
		if x >= b.X1 && x < b.X2 && y >= b.Y1 && y < b.Y2 {
			return b.Note
		}
		if d < far {
			best, far = b.Note, d
		}
	}
	return best
}

// CanvasPrefix is what the ids of a note's elements get in front in a
// book canvas: the note's id and an underscore. It tells which note and
// which element a canvas element is, whatever the layout.
func CanvasPrefix(noteID string) string {
	return noteID + "_"
}

// BookCanvas lays out a book as one drawing, the book file id named name:
// its page notes in columns, one per layout (columns, the first being the
// main one), and the book's own notes (sheets) as free sheets above the
// first column. It returns the drawing, its layout and, with pdf, the base
// name of the book's PDF, the Embedded Files lines that link each page's
// picture to its PDF page.
//
// A column (see column) lies right of the one before, PageGap from its
// rightmost element; each column after the first has a label above it
// that says it is an earlier layout. The sheets lie as sheetsAbove says.
// The page elements come first, so the ink lies over them, then the
// labels, then the sheets, then the ink of each page.
//
// The blocks: each column reaches to half the gap to the next one, the
// first without limit to the left and the last to the right. In a column
// each page with a note has a band from half the gap above its block
// (label and ink) to half the gap below it, the first page's without
// limit upwards (but in the first column only to half the gap below the
// sheets when there are any) and the last page's without limit
// downwards; it belongs to the page's first note. A page shown without a
// note (-book-pages=all) has no block: what lies there belongs to the
// nearest page with a note (see At). The sheets share the first column's width, each from
// half the gap above it to half the gap below, the top one without limit;
// when no sheet holds anything, the first sheet gets all of the room
// above the pages and lies with its y 0 PageGap above them.
//
// Ids: an element of a note gets CanvasPrefix of its note in front of its
// id, and its group and frame ids and its references to other elements
// follow. The tablet's ids are unique per note only, so the ids are unique
// across the canvas. Page elements are page_n, the lines of a page's text
// page_n_line_i (i from 0), the labels label_n, in the columns after the
// first with c<i>_ in front of n (i from 1, page_c1_n); the label of a
// column is layout_<i>.
func BookCanvas(id, name string, book *Book, sheets []*Note, columns []CanvasColumn, pdf string) (*Note, *BookLayout, []excalidraw.EmbeddedFile) {
	c := New(id, name, 0)
	c.Kobodraw.Book = book.clone()
	layout := &BookLayout{Notes: map[string]Offset{}}
	var under, labels, ink []excalidraw.Element
	var links []excalidraw.EmbeddedFile
	var blocks []Block
	top, right, edge, firstX2, firstBands := 0.0, 0.0, -Unbounded, Unbounded, 0
	for i, col := range columns {
		prefix := ""
		if i > 0 {
			prefix = "c" + strconv.Itoa(i) + "_"
		}
		u, l, k, b, bands := column(c, id, prefix, col.Pages, pdf != "", layout)
		dx := 0.0
		if i == 0 {
			top = b.y1
		} else {
			dx = right + PageGap - b.x1
			label := stampText("layout_"+strconv.Itoa(i), "Earlier layout "+LayoutTag(col.Layout), int64(i))
			label.X, label.Y = b.x1, b.y1-label.Height-stampGap
			l = append(l, label)
		}
		for _, els := range [][]excalidraw.Element{u, l, k} {
			for j := range els {
				els[j].X += dx
			}
		}
		for _, pn := range col.Pages {
			for _, n := range pn.Notes {
				o := layout.Notes[n.ID()]
				o.DX += dx
				layout.Notes[n.ID()] = o
			}
		}
		if i > 0 {
			// The column before reaches to half the gap.
			for j := range blocks {
				if blocks[j].X2 == Unbounded {
					blocks[j].X2 = right + PageGap/2
				}
			}
			edge = right + PageGap/2
			if i == 1 {
				firstX2 = edge
			}
		}
		for _, band := range bands {
			band.X1, band.X2 = edge, Unbounded
			blocks = append(blocks, band)
		}
		if i == 0 {
			firstBands = len(bands)
		}
		right = b.x2 + dx
		under, labels, ink = append(under, u...), append(labels, l...), append(ink, k...)
		if pdf != "" {
			for _, p := range col.Pages {
				if p.Bare {
					continue
				}
				links = append(links, excalidraw.EmbeddedFile{ID: PageFileID(id, prefix+strconv.Itoa(p.N)), Raw: fmt.Sprintf("[[%s#page=%d]]", pdf, p.N)})
			}
		}
	}
	for _, s := range sheets {
		c.took(s)
	}
	sheetEls, sheetBands := sheetsAbove(sheets, top, layout)
	if len(sheetBands) > 0 && firstBands > 0 {
		blocks[0].Y1 = top - PageGap/2
	}
	for _, band := range sheetBands {
		band.X1, band.X2 = -Unbounded, firstX2
		blocks = append(blocks, band)
	}
	layout.Blocks = blocks
	c.Elements = slices.Concat(under, labels, sheetEls, ink)
	return c, layout, links
}

// took counts the times of n, a note the canvas shows, into the canvas's.
func (c *Note) took(n *Note) {
	c.Kobodraw.Created = minTime(c.Kobodraw.Created, n.Kobodraw.Created)
	c.Kobodraw.Updated = max(c.Kobodraw.Updated, n.Kobodraw.Updated)
}

// area is a box in canvas units.
type area struct{ x1, y1, x2, y2 float64 }

// column lays out pages in one column for the canvas c: page elements,
// their labels, the ink, the box all of it covers and the bands of the
// pages with notes (their x left to the caller), and puts the offset of
// each page note into layout. Each page is a locked element at its page
// rect, with its text over it when it comes as lines (pageElements). Above it
// is a locked label (pageLabel) in the look of the tablet's page stamps.
//
// x stays as in the page notes, so ink on, left and right of a page stays
// there. Each page's block (its rect, its label and all of its ink) starts
// PageGap below the bottom of the blocks before it; the first page lies at
// y 0. A joined page (CanvasPage.Joined) lies under the page before it as
// on the tablet, so the ink between the two is where it was drawn. A bare
// page has its room and its label, and no page element. The ink of a page note is moved by its page's offset and otherwise
// copied as it is.
func column(c *Note, id, prefix string, pages []CanvasPage, linked bool, layout *BookLayout) (under, labels, ink []excalidraw.Element, b area, bands []Block) {
	y, end := 0.0, 0.0
	for i, p := range pages {
		n := prefix + strconv.Itoa(p.N)
		label := stampText("label_"+n, pageLabel(p), int64(p.N))
		top, bottom := -label.Height-stampGap, p.H
		var els []excalidraw.Element
		for _, pn := range p.Notes {
			moved := prefixed(pn.Elements, CanvasPrefix(pn.ID()))
			for j := range moved {
				x1, y1, x2, y2 := moved[j].Bounds()
				top, bottom = min(top, y1), max(bottom, y2)
				b.x1, b.x2 = min(b.x1, x1), max(b.x2, x2)
			}
			els = append(els, moved...)
			c.took(pn)
		}
		before := end + PageGap/2 // the middle between this block and the one before
		joined := p.Joined && i > 0 && pages[i-1].N == p.N-1
		switch {
		case i == 0:
			b.y1 = top
		case joined:
			y += pages[i-1].H + p.W*tabletGap
			before = y - p.W*tabletGap/2
			b.y1 = min(b.y1, y+top)
		default:
			y = end + PageGap - top
		}
		for j := range els {
			els[j].Y += y
		}
		for _, pn := range p.Notes {
			layout.Notes[pn.ID()] = Offset{DY: y}
		}
		if len(p.Notes) > 0 {
			if joined && len(bands) > 0 {
				bands[len(bands)-1].Y2 = before
			}
			bands = append(bands, Block{Note: p.Notes[0].ID(), Y1: before, Y2: max(end, y+bottom) + PageGap/2})
		}
		ink = append(ink, els...)
		label.Y = y - label.Height - stampGap
		labels = append(labels, label)
		if !p.Bare {
			under = append(under, pageElements(id, n, p, y, linked)...)
		}
		b.x2 = max(b.x2, p.W)
		end = max(end, y+bottom)
	}
	if len(bands) > 0 {
		bands[0].Y1, bands[len(bands)-1].Y2 = -Unbounded, Unbounded
	}
	return under, labels, ink, b, bands
}

// sheetsAbove is the one place that decides where the book's own notes
// lie in its canvas: each as one block, moved and not scaled, its left
// edge at x 0, the left edge of the pages, and its bottom PageGap above
// top, the top of what lies below it: the first column, or y 0 when there
// is none. The first sheet lies right above the pages, each further one
// above the one before. An empty sheet takes no room. It returns their
// elements and their bands (see BookCanvas) and puts their offsets into
// layout.
func sheetsAbove(sheets []*Note, top float64, layout *BookLayout) ([]excalidraw.Element, []Block) {
	var out []excalidraw.Element
	var bands []Block
	below := top
	for _, s := range sheets {
		els := prefixed(s.Elements, CanvasPrefix(s.ID()))
		if len(els) == 0 {
			layout.Notes[s.ID()] = Offset{DY: below - PageGap}
			continue
		}
		b := area{math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)}
		for i := range els {
			x1, y1, x2, y2 := els[i].Bounds()
			b = area{min(b.x1, x1), min(b.y1, y1), max(b.x2, x2), max(b.y2, y2)}
		}
		dx, dy := -b.x1, top-PageGap-b.y2
		for i := range els {
			els[i].X += dx
			els[i].Y += dy
		}
		layout.Notes[s.ID()] = Offset{DX: dx, DY: dy}
		bands = append(bands, Block{Note: s.ID(), Y1: -Unbounded, Y2: top - PageGap/2})
		if len(bands) > 1 {
			bands[len(bands)-2].Y1 = top - PageGap/2
		}
		top = b.y1 + dy
		out = append(out, els...)
	}
	if len(bands) == 0 && len(sheets) > 0 {
		bands = append(bands, Block{Note: sheets[0].ID(), Y1: -Unbounded, Y2: below - PageGap/2})
	}
	return out, bands
}

// MadeKey is the customData key by which a text the hub makes in a book
// canvas, a label or a line of a page, names itself: it holds the id the
// hub gave the text.
const MadeKey = "kobodraw_made"

// markMade makes the text el name itself as the hub's (MadeKey).
func markMade(el *excalidraw.Element) {
	el.CustomData, _ = json.Marshal(map[string]any{"kobodraw": true, MadeKey: el.ID})
}

// IsMade reports whether el, an element of the file of the book canvas id,
// is a text the hub made there: it names itself so and still has that id, or
// the block id an Obsidian file has for it. So it is known in a file older
// than the canvas too, and a copy the owner made of one is the owner's.
func IsMade(id string, el excalidraw.Element) bool {
	var custom map[string]json.RawMessage
	var made string
	if el.Type != excalidraw.Text || json.Unmarshal(el.CustomData, &custom) != nil || json.Unmarshal(custom[MadeKey], &made) != nil || made == "" {
		return false
	}
	return el.ID == made || el.ID == excalidraw.BlockID(id, made)
}

// stampText is a locked label in the look of the tablet's page stamps.
func stampText(id, text string, seed int64) excalidraw.Element {
	label := excalidraw.Defaults(excalidraw.Text)
	label.ID, label.Text, label.FontSize, label.StrokeColor = id, text, stampSize, stampColor
	label.Locked, label.Seed = true, seed
	markMade(&label)
	label.Normalize()
	return label
}

// minTime is the earlier of two times, a zero one not counting.
func minTime(a, b int64) int64 {
	if a == 0 || (b != 0 && b < a) {
		return b
	}
	return a
}

// pageElements are the locked elements of page p, whose top is at y, n
// being its number with the column's prefix, the one place that decides
// what shows under a page's ink. The first lies at the page's rect: with
// linked an image of file id PageFileID, which the caller links to the PDF
// page; else the picture of the page (p.Picture) when it has one; else a
// grey rectangle outline, with the page's text over it (lineElements) when
// it has that. A page with an anchor keeps it in the first one's customData
// as kobodraw_page (from, to, text, chapter): where the page is in the book
// and its text, for whoever reads the file. Excalidraw and the Obsidian plugin keep customData as it is.
func pageElements(id, n string, p CanvasPage, y float64, linked bool) []excalidraw.Element {
	file := p.Picture
	if linked {
		file = PageFileID(id, n)
	}
	kind := excalidraw.Rectangle
	if file != "" {
		kind = excalidraw.Image
	}
	el := excalidraw.Defaults(kind)
	el.ID, el.Y, el.Width, el.Height, el.Locked, el.Seed = "page_"+n, y, p.W, p.H, true, int64(p.N)
	if file != "" {
		el.FileID = file
	} else {
		el.StrokeColor, el.StrokeWidth, el.Roughness, el.Roundness = stampColor, 1, 0, nil
	}
	if p.Anchor != (Anchor{}) {
		if b, err := json.Marshal(map[string]any{"kobodraw": true, "kobodraw_page": p.Anchor}); err == nil {
			el.CustomData = b
		}
	}
	if file != "" {
		return []excalidraw.Element{el}
	}
	return append([]excalidraw.Element{el}, lineElements(el, p.Lines)...)
}

// CanvasElements returns the elements of n, not deleted ones, as a book
// canvas shows them with n at o: with CanvasPrefix of n before their ids
// (see BookCanvas) and moved by o.
func CanvasElements(n *Note, o Offset) []excalidraw.Element {
	els := prefixed(n.Elements, CanvasPrefix(n.ID()))
	for i := range els {
		els[i].X += o.DX
		els[i].Y += o.DY
	}
	return els
}

// prefixed returns copies of els, not deleted ones, with prefix before
// their ids, group ids, frame ids and references to each other.
func prefixed(els []excalidraw.Element, prefix string) []excalidraw.Element {
	out := make([]excalidraw.Element, 0, len(els))
	ids := make(map[string]string, len(els))
	for _, el := range els {
		if el.IsDeleted {
			continue
		}
		ids[el.ID] = prefix + el.ID
		groups := make([]string, len(el.GroupIDs))
		for i, g := range el.GroupIDs {
			groups[i] = prefix + g
		}
		el.GroupIDs = groups
		// The order of the canvas decides; the notes' indexes would clash.
		el.Index = nil
		if el.FrameID != nil {
			frame := prefix + *el.FrameID
			el.FrameID = &frame
		}
		out = append(out, el)
	}
	excalidraw.RenameIDs(out, ids)
	return out
}
