package note

import (
	"cmp"
	"crypto/sha1"
	"encoding/hex"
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
// canvas and the top of the next.
const PageGap = 200

// Key returns what groups the page notes of one book into one canvas: the
// book's id when it has one, as the tablet matches books first, else its
// file, else its title.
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

// PageFileID is the file id of the picture of page n in the book canvas
// id: 40 hex digits, the form the Obsidian Excalidraw plugin gives file
// ids.
func PageFileID(id string, n int) string {
	sum := sha1.Sum([]byte(id + "\x00" + strconv.Itoa(n)))
	return hex.EncodeToString(sum[:])
}

// BookCanvas lays out the pages of a book in one column as one drawing,
// the book canvas id named name, made from book's page notes (see
// BookPages). Each page is a locked element at its page rect: with linked
// an image of file id PageFileID(id, N), which the caller links to the PDF
// page, else a grey rectangle outline. Above it is a locked label "p. N"
// in the look of the tablet's page stamps. The page elements come first,
// so the ink lies over them, then the labels, then the ink of each page.
//
// Layout: x stays as in the page notes, so ink on, left and right of a
// page stays there. Each page's block (its rect, its label and all of its
// ink) starts PageGap below the bottom of the block before it; the first
// page lies at y 0. The ink of a page note is moved by its page's offset
// and otherwise copied as it is.
//
// Ids: an element of the k-th note of page n (oldest first, k from 0) gets
// the id n_k_<its own id>, and its group and frame ids and its references
// to other elements follow. The tablet's ids are unique per note only, and
// these prefixes are unique and none is the start of another, so the ids
// are unique across the canvas. Page elements are page_n, labels
// label_n.
func BookCanvas(id, name string, book *Book, pages []CanvasPage, linked bool) *Note {
	c := New(id, name, 0)
	c.Kobodraw.Book = book.clone()
	var under, labels, ink []excalidraw.Element
	y := 0.0
	for i, p := range pages {
		label := excalidraw.Defaults(excalidraw.Text)
		label.ID, label.Text, label.FontSize, label.StrokeColor = "label_"+strconv.Itoa(p.N), "p. "+strconv.Itoa(p.N), stampSize, stampColor
		label.Locked, label.Seed = true, int64(p.N)
		label.Normalize()
		top, bottom := -label.Height-stampGap, p.H
		var els []excalidraw.Element
		for k, n := range p.Notes {
			moved := prefixed(n.Elements, strconv.Itoa(p.N)+"_"+strconv.Itoa(k)+"_")
			for j := range moved {
				_, y1, _, y2 := moved[j].Bounds()
				top, bottom = min(top, y1), max(bottom, y2)
			}
			els = append(els, moved...)
			c.Kobodraw.Created = minTime(c.Kobodraw.Created, n.Kobodraw.Created)
			c.Kobodraw.Updated = max(c.Kobodraw.Updated, n.Kobodraw.Updated)
		}
		if i > 0 {
			y += PageGap - top
		}
		for j := range els {
			els[j].Y += y
		}
		ink = append(ink, els...)
		label.Y = y - label.Height - stampGap
		labels = append(labels, label)
		under = append(under, pageElement(id, p, y, linked))
		y += bottom
	}
	c.Elements = slices.Concat(under, labels, ink)
	return c
}

// minTime is the earlier of two times, a zero one not counting.
func minTime(a, b int64) int64 {
	if a == 0 || (b != 0 && b < a) {
		return b
	}
	return a
}

// pageElement is the locked element at the rect of page p, whose top is
// at y: an image of the page, or a rectangle outline.
func pageElement(id string, p CanvasPage, y float64, linked bool) excalidraw.Element {
	kind := excalidraw.Rectangle
	if linked {
		kind = excalidraw.Image
	}
	el := excalidraw.Defaults(kind)
	el.ID, el.Y, el.Width, el.Height, el.Locked, el.Seed = "page_"+strconv.Itoa(p.N), y, p.W, p.H, true, int64(p.N)
	if linked {
		el.FileID = PageFileID(id, p.N)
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
