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

// BookCanvas lays out a book as one drawing, the book file id named name:
// its page notes in columns, one per layout (columns, the first being the
// main one), and the book's own notes (sheets) as free sheets above the
// first column. With pdf, the base name of the book's PDF, it also returns
// the Embedded Files lines that link each page's picture to its PDF page.
//
// A column (see column) lies right of the one before, PageGap from its
// rightmost element; each column after the first has a label above it
// that says it is an earlier layout. The sheets lie as sheetsAbove says.
// The page elements come first, so the ink lies over them, then the
// labels, then the sheets, then the ink of each page.
//
// Ids: an element of the k-th note of page n (oldest first, k from 0) gets
// the id n_k_<its own id>, an element of the k-th sheet s<k>_<its own id>,
// and their group and frame ids and their references to other elements
// follow. In the columns after the first c<i>_ goes in front of these
// (i from 1). Page elements are page_n, their labels label_n, so in a
// later column page_c1_n; the label of a column is layout_<i>. The
// tablet's ids are unique per note only, and these prefixes are unique and
// none is the start of another, so the ids are unique across the canvas.
func BookCanvas(id, name string, book *Book, sheets []*Note, columns []CanvasColumn, pdf string) (*Note, []excalidraw.EmbeddedFile) {
	c := New(id, name, 0)
	c.Kobodraw.Book = book.clone()
	var under, labels, ink []excalidraw.Element
	var links []excalidraw.EmbeddedFile
	top, right := 0.0, 0.0
	for i, col := range columns {
		prefix := ""
		if i > 0 {
			prefix = "c" + strconv.Itoa(i) + "_"
		}
		u, l, k, b := column(c, id, prefix, col.Pages, pdf != "")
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
	c.Elements = slices.Concat(under, labels, sheetsAbove(sheets, top), ink)
	return c, links
}

// took counts the times of n, a note the canvas shows, into the canvas's.
func (c *Note) took(n *Note) {
	c.Kobodraw.Created = minTime(c.Kobodraw.Created, n.Kobodraw.Created)
	c.Kobodraw.Updated = max(c.Kobodraw.Updated, n.Kobodraw.Updated)
}

// area is a box in canvas units.
type area struct{ x1, y1, x2, y2 float64 }

// column lays out pages in one column for the canvas c: page elements,
// their labels, the ink and the box all of it covers. Each page is a
// locked element at its page rect: with linked an image of file id
// PageFileID, which the caller links to the PDF page, else a grey
// rectangle outline. Above it is a locked label "p. N" in the look of the
// tablet's page stamps.
//
// x stays as in the page notes, so ink on, left and right of a page stays
// there. Each page's block (its rect, its label and all of its ink) starts
// PageGap below the bottom of the block before it; the first page lies at
// y 0. The ink of a page note is moved by its page's offset and otherwise
// copied as it is.
func column(c *Note, id, prefix string, pages []CanvasPage, linked bool) (under, labels, ink []excalidraw.Element, b area) {
	y := 0.0
	for i, p := range pages {
		n := prefix + strconv.Itoa(p.N)
		label := stampText("label_"+n, "p. "+strconv.Itoa(p.N), int64(p.N))
		top, bottom := -label.Height-stampGap, p.H
		var els []excalidraw.Element
		for k, pn := range p.Notes {
			moved := prefixed(pn.Elements, n+"_"+strconv.Itoa(k)+"_")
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
		ink = append(ink, els...)
		label.Y = y - label.Height - stampGap
		labels = append(labels, label)
		under = append(under, pageElement(id, n, p, y, linked))
		b.x2 = max(b.x2, p.W)
		y += bottom
	}
	return under, labels, ink, b
}

// sheetsAbove is the one place that decides where the book's own notes
// lie in its canvas: each as one block, moved and not scaled, its left
// edge at x 0, the left edge of the pages, and its bottom PageGap above
// top, the top of what lies below it: the first column, or y 0 when there
// is none. The first sheet lies right above the pages, each further one
// above the one before. An empty sheet takes no room.
func sheetsAbove(sheets []*Note, top float64) []excalidraw.Element {
	var out []excalidraw.Element
	for k, s := range sheets {
		els := prefixed(s.Elements, "s"+strconv.Itoa(k)+"_")
		if len(els) == 0 {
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
		top = b.y1 + dy
		out = append(out, els...)
	}
	return out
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
