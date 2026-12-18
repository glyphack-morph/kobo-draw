package note

import (
	"cmp"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"math"
	"slices"
	"strconv"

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
// with the notes written on it (none for a page without notes).
type CanvasPage struct {
	N     int
	W, H  float64
	Notes []*Note
}

// noted reports whether the note holds an element that is not deleted.
func noted(n *Note) bool {
	return slices.ContainsFunc(n.Elements, func(el excalidraw.Element) bool { return !el.IsDeleted })
}

// BookPages returns the pages a book canvas shows, in page order, from the
// page notes of one book. By default only the pages with a noted page
// note; with all every page from 1 to the greatest page count or page
// number the notes give. A page takes the size its first page note (oldest
// first) gives; a page without one that of the nearest page that has one,
// the lower one on a tie. Only page notes with elements are listed with
// their page.
func BookPages(notes []*Note, all bool) []CanvasPage {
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
// id) and which note each place of the canvas belongs to (Blocks). New
// holds the notes the canvas has room for that do not exist yet, by the
// id a note made there gets (NewNoteID): a page shown without a note
// (-book-pages=all) and, for a book without one, the book's own note
// above the pages. Notes holds where they lie too.
type BookLayout struct {
	Notes  map[string]Offset  `json:"notes"`
	Blocks []Block            `json:"blocks"`
	New    map[string]NewNote `json:"new,omitempty"`
}

// NewNote is a note a book canvas has room for: a page note of Page, or
// the book's own note when Page is nil.
type NewNote struct {
	Page *Page `json:"page,omitempty"`
}

// NewNoteID is the id of the note made on the Mac in the book canvas id
// for page (nil for the book's own note): the same every time, so a note
// is made once however often the canvas is read. Hex and a dash only, as
// the tablet takes them and note.CanvasPrefix tells them apart.
func NewNoteID(id string, page *Page) string {
	key := id + "\x00own"
	if page != nil {
		key = id + "\x00" + page.Layout + "\x00" + strconv.Itoa(page.N)
	}
	sum := sha256.Sum256([]byte(key))
	return "mac-" + hex.EncodeToString(sum[:8])
}

// room records in l the note new, with the id NewNoteID gives it, at o.
func (l *BookLayout) room(id string, page *Page, o Offset) string {
	nid := NewNoteID(id, page)
	l.Notes[nid] = o
	l.New[nid] = NewNote{Page: page}
	return nid
}

// At is the one place that decides which note a place of a book canvas
// belongs to: the note of the block that holds x, y, else of the nearest
// block (a page shown without a note, or a column without one, lies
// between blocks that have one), the first of them on a tie. "" when
// there is no block at all.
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
// note (-book-pages=all) has a band the same way, for the note made there
// (BookLayout.New). The sheets share the first column's width, each from
// half the gap above it to half the gap below, the top one without limit;
// when no sheet holds anything, the first sheet gets all of the room
// above the pages and lies with its y 0 PageGap above them, and so does
// the own note made there when the book has none.
//
// Ids: an element of a note gets CanvasPrefix of its note in front of its
// id, and its group and frame ids and its references to other elements
// follow. The tablet's ids are unique per note only, so the ids are unique
// across the canvas. Page elements are page_n, their labels label_n, in
// the columns after the first with c<i>_ in front of n (i from 1, page_c1_n);
// the label of a column is layout_<i>.
func BookCanvas(id, name string, book *Book, sheets []*Note, columns []CanvasColumn, pdf string) (*Note, *BookLayout, []excalidraw.EmbeddedFile) {
	c := New(id, name, 0)
	c.Kobodraw.Book = book.clone()
	layout := &BookLayout{Notes: map[string]Offset{}, New: map[string]NewNote{}}
	var under, labels, ink []excalidraw.Element
	var links []excalidraw.EmbeddedFile
	var blocks []Block
	top, right, edge, firstX2, firstBands := 0.0, 0.0, -Unbounded, Unbounded, 0
	for i, col := range columns {
		prefix := ""
		if i > 0 {
			prefix = "c" + strconv.Itoa(i) + "_"
		}
		u, l, k, b, bands := column(c, id, prefix, col, pdf != "", layout)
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
		for _, band := range bands {
			if _, ok := layout.New[band.Note]; ok {
				o := layout.Notes[band.Note]
				o.DX += dx
				layout.Notes[band.Note] = o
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
				links = append(links, excalidraw.EmbeddedFile{ID: PageFileID(id, prefix+strconv.Itoa(p.N)), Raw: fmt.Sprintf("[[%s#page=%d]]", pdf, p.N)})
			}
		}
	}
	for _, s := range sheets {
		c.took(s)
	}
	sheetEls, sheetBands := sheetsAbove(id, sheets, top, layout)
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
// rect: with linked an image of file id PageFileID, which the caller
// links to the PDF page, else a grey rectangle outline. Above it is a
// locked label "p. N" in the look of the tablet's page stamps.
//
// x stays as in the page notes, so ink on, left and right of a page stays
// there. Each page's block (its rect, its label and all of its ink) starts
// PageGap below the bottom of the block before it; the first page lies at
// y 0. The ink of a page note is moved by its page's offset and otherwise
// copied as it is.
func column(c *Note, id, prefix string, col CanvasColumn, linked bool, layout *BookLayout) (under, labels, ink []excalidraw.Element, b area, bands []Block) {
	y := 0.0
	for i, p := range col.Pages {
		n := prefix + strconv.Itoa(p.N)
		label := stampText("label_"+n, "p. "+strconv.Itoa(p.N), int64(p.N))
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
		if i > 0 {
			y += PageGap - top
		} else {
			b.y1 = top
		}
		for j := range els {
			els[j].Y += y
		}
		for _, pn := range p.Notes {
			layout.Notes[pn.ID()] = Offset{DY: y}
		}
		owner := ""
		if len(p.Notes) > 0 {
			owner = p.Notes[0].ID()
		} else {
			owner = layout.room(id, &Page{N: p.N, W: p.W, H: p.H, Layout: col.Layout}, Offset{DY: y})
		}
		bands = append(bands, Block{Note: owner, Y1: y + top - PageGap/2, Y2: y + bottom + PageGap/2})
		ink = append(ink, els...)
		label.Y = y - label.Height - stampGap
		labels = append(labels, label)
		under = append(under, pageElement(id, n, p, y, linked))
		b.x2 = max(b.x2, p.W)
		y += bottom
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
// layout, with the room for an own note of the book canvas id when there
// is no sheet.
func sheetsAbove(id string, sheets []*Note, top float64, layout *BookLayout) ([]excalidraw.Element, []Block) {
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
	if len(bands) == 0 {
		// All the room above the pages, for the first sheet or, with none,
		// for the book's own note made there.
		owner := ""
		if len(sheets) > 0 {
			owner = sheets[0].ID()
		} else {
			owner = layout.room(id, nil, Offset{DY: below - PageGap})
		}
		bands = append(bands, Block{Note: owner, Y1: -Unbounded, Y2: below - PageGap/2})
	}
	return out, bands
}

// stampText is a locked label in the look of the tablet's page stamps.
func stampText(id, text string, seed int64) excalidraw.Element {
	label := excalidraw.Defaults(excalidraw.Text)
	label.ID, label.Text, label.FontSize, label.StrokeColor = id, text, stampSize, stampColor
	label.Locked, label.Seed = true, seed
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

// pageElement is the locked element at the rect of page p, whose top is
// at y, n being its number with the column's prefix: an image of the page,
// or a rectangle outline.
func pageElement(id, n string, p CanvasPage, y float64, linked bool) excalidraw.Element {
	kind := excalidraw.Rectangle
	if linked {
		kind = excalidraw.Image
	}
	el := excalidraw.Defaults(kind)
	el.ID, el.Y, el.Width, el.Height, el.Locked, el.Seed = "page_"+n, y, p.W, p.H, true, int64(p.N)
	if linked {
		el.FileID = PageFileID(id, n)
	} else {
		el.StrokeColor, el.StrokeWidth, el.Roughness, el.Roundness = stampColor, 1, 0, nil
	}
	return el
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
