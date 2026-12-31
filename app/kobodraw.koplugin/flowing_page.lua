--[[
A page of a flowing book (EPUB, FB2, HTML and the rest KOReader opens with
crengine) for notes beside a page: what page_backdrop.lua, page_notes.lua
and page_overlay.lua need of crengine, and nothing else of it.

The page is the view. crengine lays the book out into pages the size of
the reader's view, the whole screen as it is while the reader shows
(ReaderRolling sets it to Screen:getSize(), readerrolling.lua line 1108; a
canvas turned over the reader does not change it), so a page note of a
flowing book is that size in note units: note units are crengine's window
pixels on that page, the page at x 0..w, y 0..h, the footer and margins
included.

Drawing page n. crengine draws only the page it is on: draw() goes there
and back (on_page) and draws with drawCurrentPage into the
caller's buffer of the view's size (it lays the view out to the buffer's
size, base/cre.cpp drawCurrentPage, so a buffer of another size would
move the text). This
is what CreDocument:drawCurrentView does for the reader, without its call
cache and its shared buffer, with the same night mode, smooth scaling and
dithering. Checked against a real KOReader (tests/real/epub.lua): the
page is the reader's own page pixel for pixel, and the reader's page,
position, ReaderRolling, ReaderView and the call cache are as before.
About 3 ms in colour on this machine.

Layout. Page n is only the same page while the layout is the same: a
new font size, margins, line spacing, rotation and the like move every
word. layout() names the layout: crengine's extended rendering hash (the
one ReaderRolling compares to see whether the book must be laid out
again, readerrolling.lua line 1040; it covers the fonts, sizes, margins,
spacing, styles, hyphenation and the view's size), the page count and the
view's size, which the hash should cover but which cost nothing to add. A
note is drawn over a page only when its layout is the one shown.

The hash can change although nothing moved: in some books a font size up
and back gives the same pages under another hash, for good. So a layout
keeps the name it got when it was first seen. A record in KOReader's
settings of the book (KEY) says which name goes with which pages, told by
fingerprint(): the page count, the sizes, the margins, where pages start in
the text and where the lines of some pages lie, the same in page and
scroll mode.
It is worked out once per document and hash, by the first layout() after
the book is laid out (the reader's first paint, page_overlay.lua): 25 to
60 ms on this machine for a book of 1,800 pages. A new name is recorded
only once the hash is final (hash_final). When in doubt two layouts
differ (their notes stay, listed, and come back with their layout), never
ink over other text; without a reader, while the book is still being laid
out or when the record fails, the name is the one of the hash shown.

Anchor. What holds in every layout is the text: anchor() names where
page n starts and where the next page starts by crengine's xpointers
(getPageXPointer, a position in the book's DOM that no font size or
margin changes), and anchor_page() finds the page of the layout shown
that holds an anchor's start (getPageFromXPointer). The anchor also keeps
the page's text (getTextFromXPointers), so the note says what part of
the book it is about even where no xpointer is found any more (another
edition of the book): such a note is then listed as of another layout,
as before; a search of the whole book for the text is not done, it is
neither cheap nor free of crengine state (findText marks its hits). Both only read
crengine's page list and its DOM: they neither go to a page nor draw,
so the reader's position stays as it was. Both are in KOReader for years
(the stable 2026.07.1 the Kobo runs has them) and are called on the raw
document, without CreDocument's call cache; a crengine without them, or
an xpointer crengine does not find in the book (isXPointerInDocument),
gives nil. anchor_page() keeps what it found per document and layout, so
the reader's paint asks crengine once per anchor and layout.

Words. The ink on a page follows the word it was drawn at
(word_anchor.lua). anchor_elements() finds the word of each element while
its own layout shows, with the calls the Highlighter uses
(highlights.lua): getTextFromPositions with one point gives the word
nearest to it, also from the margins and beside the page, with its
xpointers, and getWordBoxesFromPositions the word's boxes; word_boxes()
gives those boxes in the layout shown. crengine gives a word at any
distance: for a point in the notes at the foot of the page the last word
of the text above them. So a word that is not on the ink's line counts
only when nothing is drawn on the page between the two (word_for, which
looks at the page's picture then); ink on such a note or on a picture gets
none. Both work on the page crengine is
on, so they run inside on_page(), which goes there and back. With both
draw arguments false getTextFromPositions leaves no selection to see; it
is cleared all the same.

While KOReader is still laying the book out again after a change (partial
rerendering, on by default: the hash is a temporary one and the page
numbers are not final until it reloads the book, readerrolling.lua
handleRenderingDelayed and _stepRerenderingAutomation) and with two pages
side by side, which this version does not support, unready() says why and
nothing of the page notes shows or opens.

Scroll mode. The book keeps its pages there: crengine's page list, the
layout's name and the place of every line of text are the same in both
modes. So the canvas opens, and all work on pages goes on, through
on_page(), which puts crengine in page mode for the call. Only the reader
itself shows no page then: no_page() keeps the ink off it
(page_overlay.lua) and the pen from writing on it (page_ink.lua).
]]

local ffi = require("ffi")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")

local BookPictures = require("kobodraw.book_pictures")
local Highlights = require("kobodraw.highlights")
local WordAnchor = require("kobodraw.word_anchor")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

local FlowingPage = {}

-- True for a document crengine lays out.
function FlowingPage.is(document)
    return document ~= nil and document.provider == "crengine"
end

-- The size of every page in note units: the view's, for which crengine laid
-- the book out. Not the screen's: a canvas over the reader can be turned.
function FlowingPage.size()
    local reader = require("apps/reader/readerui").instance
    local view = reader and reader.view and reader.view.dimen
    local screen = Device.screen
    return { w = view and view.w or screen:getWidth(), h = view and view.h or screen:getHeight() }
end

-- The key of the record in KOReader's settings of the book: { [fingerprint]
-- = the layout's name }.
FlowingPage.KEY = "kobodraw_layouts"
-- How many pages a fingerprint looks at, spread evenly over the book: where
-- they start, and where their lines lie.
FlowingPage.STARTS = 100
FlowingPage.LINES = 16

-- What tells the layout shown by its pages, without the hash.
local function fingerprint(document, size)
    local cre, pages = document._document, document:getPageCount()
    -- The lines below lie as far from their page's first: the margins and the
    -- status line at the top say where that is.
    local margins = document:getPageMargins()
    local parts = { margins.left, margins.top, margins.right, margins.bottom, cre:getHeaderHeight() }
    -- Calls fn for `count` of the first `last` pages, or for all of them.
    local function spread(count, last, fn)
        count = min(count, last)
        for k = 0, count - 1 do
            fn(floor(k * last / count) + 1)
        end
    end
    spread(FlowingPage.STARTS, pages, function(n)
        parts[#parts + 1] = cre:getPageXPointer(n)
    end)
    spread(FlowingPage.LINES, pages - 1, function(n)
        -- Up to the last letter of the page: in scroll mode the first word of
        -- the next page is in view too.
        local from, to = cre:getPageXPointer(n), cre:getPageXPointer(n + 1)
        to = cre:getPrevVisibleChar(to) or to
        local ok, boxes = FlowingPage.on_page(document, n, FlowingPage.word_boxes, from, to)
        if not ok then
            error(boxes, 0)
        end
        for _, b in ipairs(boxes or {}) do
            parts[#parts + 1] = string.format("%d,%d,%d,%d", b[1] - boxes[1][1], b[2] - boxes[1][2], b[3], b[4])
        end
        parts[#parts + 1] = "/"
    end)
    return string.format("%d %dx%d %d %s", pages, size.w, size.h, cre:getFullHeight(),
        BookPictures.hash(table.concat(parts, " ")))
end

-- True while KOReader is still laying the reader's book out again: its pages
-- are not the ones to come.
local function laying_out(ui)
    return (ui.rolling and ui.rolling.rendering_state ~= nil) or ui.document:isRerenderingDelayed()
end

-- KOReader turns partial rerendering on a moment after the first paint of a
-- book (readerrolling.lua, onReaderReady), which changes the hash once when
-- the book was laid out and not read from crengine's cache: the notes go by
-- the hash after it.
local function hash_final(ui)
    return not (ui.rolling and ui.rolling.partial_rerendering) or ui.document:isPartialRerenderingEnabled()
        or not ui.document:canBePartiallyRerendered()
end

-- The name the record of the reader's book has for the pages shown. When it
-- has none: `name`, which is then recorded, or nil while the hash is not
-- final. The record also keeps the name under `name` itself, today's by the
-- hash: a hash seen before needs no look at the pages, so a book opened
-- again pays for none.
local function recorded(ui, size, name)
    local ds = ui.doc_settings
    local names = ds:readSetting(FlowingPage.KEY)
    if type(names) ~= "table" then
        names = {}
    end
    if type(names[name]) == "string" then
        return names[name]
    end
    local pages = fingerprint(ui.document, size)
    if type(names[pages]) ~= "string" then
        if not hash_final(ui) then
            return nil
        end
        names[pages] = name
    end
    names[name] = names[pages]
    ds:saveSetting(FlowingPage.KEY, names)
    return names[pages]
end

-- The names found, by document (weak): { [name by the hash shown] = the
-- layout's name }.
local named = setmetatable({}, { __mode = "k" })

-- The name of the layout the book is shown with now; nil for a book with
-- fixed pages.
function FlowingPage.layout(document)
    if not FlowingPage.is(document) then
        return nil
    end
    local size = FlowingPage.size()
    local name = string.format("%s %d %dx%d", tostring(document:getDocumentRenderingHash(true)),
        document:getPageCount(), size.w, size.h)
    local names = named[document]
    if names and names[name] then
        return names[name]
    end
    local ui = require("apps/reader/readerui").instance
    if not (ui and ui.document == document) or laying_out(ui) then
        return name
    end
    local ok, known = pcall(recorded, ui, size, name)
    if not ok then
        require("logger").warn("kobodraw: the layout goes by its hash alone:", known)
        known = name
    elseif not known then
        return name
    end
    if not names then
        names = {}
        named[document] = names
    end
    names[name] = known
    return known
end

-- True while the reader shows the book as one long strip.
FlowingPage.scrolls = Highlights.scrolls

-- Why nothing can be done with the pages of this reader's flowing book now:
-- nil when it can, also in scroll mode, "mode" with two pages side by side,
-- "rendering" while KOReader is still laying the book out again.
function FlowingPage.unready(ui)
    local document = ui.document
    if document:getVisiblePageCount() ~= 1 then
        return "mode"
    end
    if laying_out(ui) then
        return "rendering"
    end
    return nil
end

-- True while the reader of a flowing book does not itself show one page, for
-- what needs that: the ink over the page and the pen writing on it.
function FlowingPage.no_page(ui)
    return FlowingPage.scrolls(ui.document) or FlowingPage.unready(ui) ~= nil
end

-- Where page n of the layout shown is in the book's text: { from = the
-- xpointer of its start, to = that of the next page's start, text = the
-- page's text from one to the other (both nil on the last page) }, the
-- anchor of a page block (Book.anchor, which cuts the text short); nil
-- when crengine cannot say. getTextFromXPointers makes the range
-- crengine's selection, so it is cleared again: the reader keeps no
-- crengine selection of its own while it only shows a page (KOReader
-- draws its highlights itself).
function FlowingPage.anchor(document, n)
    local cre = document._document
    if not (cre and cre.getPageXPointer) then
        return nil
    end
    local function at(m)
        local ok, xp = pcall(cre.getPageXPointer, cre, m)
        return ok and type(xp) == "string" and xp ~= "" and xp or nil
    end
    local from = at(n)
    if not from then
        return nil
    end
    local to = n < document:getPageCount() and at(n + 1) or nil
    local text
    if to and cre.getTextFromXPointers then
        local ok, got = pcall(cre.getTextFromXPointers, cre, from, to, false)
        text = ok and type(got) == "string" and got or nil
        if cre.clearSelection then
            pcall(cre.clearSelection, cre)
        end
    end
    return { from = from, to = to, text = text }
end

-- What anchor_page found, by document (weak): { layout, pages = {
-- [xpointer] = page or false } }.
local found = setmetatable({}, { __mode = "k" })

-- The page of the layout shown, named `layout` (FlowingPage.layout), that
-- holds the xpointer `xp`, the start of an anchor; nil when crengine does
-- not find it. Asks crengine once per xpointer and layout.
function FlowingPage.anchor_page(document, layout, xp)
    local cache = found[document]
    if not cache or cache.layout ~= layout then
        cache = { layout = layout, pages = {} }
        found[document] = cache
    end
    local page = cache.pages[xp]
    if page == nil then
        page = false
        local cre = document._document
        if cre and cre.getPageFromXPointer then
            local ok, inside = true, true
            if cre.isXPointerInDocument then
                ok, inside = pcall(cre.isXPointerInDocument, cre, xp)
            end
            if ok and inside then
                local got, n = pcall(cre.getPageFromXPointer, cre, xp)
                page = got and type(n) == "number" and n >= 1 and n or false
            end
        end
        cache.pages[xp] = page
    end
    return page or nil
end

-- Runs fn(cre, ...) with the raw document turned to page n, and turns it
-- back whatever happens. Returns pcall's results.
FlowingPage.on_page = Highlights.with_page

-- The page `down` pixels below the top of the screen in scroll mode, and
-- where its top edge lies on the screen, its lines being where the reader
-- shows them. A page whose very start is at the top of the screen lies there
-- whole, its top margin too.
function FlowingPage.place_at(document, down)
    local cre = document._document
    local n, pos = cre:getCurrentPage(), cre:getCurrentPos()
    local ok, start = FlowingPage.on_page(document, n, function()
        local start = cre:getCurrentPos()
        while down > 0 and n < document:getPageCount() do
            cre:gotoPage(n + 1)
            local below = cre:getCurrentPos()
            if below > pos + down then
                break
            end
            n, start = n + 1, below
        end
        return start
    end)
    if not ok or start == pos then
        return n, 0
    end
    return n, start - pos - document:getPageMargins().top - document:getHeaderHeight()
end

-- The boxes { x, y, w, h } on the page crengine is on of the word from the
-- xpointer `from` to `to`, one per line it is on; nil when crengine gives
-- none.
function FlowingPage.word_boxes(cre, from, to)
    local out = {}
    for _, b in ipairs(cre:getWordBoxesFromPositions(from, to, true) or {}) do
        if b.x1 > b.x0 and b.y1 > b.y0 then
            out[#out + 1] = { b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0 }
        end
    end
    return out[1] and out or nil
end

-- The word nearest the point (x, y) of the page crengine is on: { from, to
-- (its xpointers), boxes (word_boxes) }, or nil when there is none.
function FlowingPage.word_at(cre, x, y)
    local r = cre:getTextFromPositions(x, y, x, y, false, false)
    if not (type(r) == "table" and r.pos0 and r.pos1 and type(r.text) == "string" and r.text:find("%S")) then
        return nil
    end
    local boxes = FlowingPage.word_boxes(cre, r.pos0, r.pos1)
    return boxes and { from = r.pos0, to = r.pos1, boxes = boxes } or nil
end

-- The squared distance from a point to a box { x, y, w, h }.
local function distance(b, x, y)
    local dx = math.max(b[1] - x, 0, x - b[1] - b[3])
    local dy = math.max(b[2] - y, 0, y - b[2] - b[4])
    return dx * dx + dy * dy
end

-- A word farther than this many of its heights above or below the ink's
-- middle is not on its line.
local OFF_LINE = 0.5

-- What was asked of the page looked at last, by document (weak): { layout,
-- page, rows, column }, once for all the ink written on it.
local looked = setmetatable({}, { __mode = "k" })

local function look_at(document, n)
    local layout = FlowingPage.layout(document)
    local seen = looked[document]
    if not (seen and seen.layout == layout and seen.page == n) then
        seen = { layout = layout, page = n }
        looked[document] = seen
    end
    return seen
end

-- The left and right edge of the text of `page`, crengine on it: what lies
-- outside is the margin. A book's own margins and indents come on top of
-- those of KOReader, so the lines themselves say it.
local function column_of(cre, document, page)
    local seen = look_at(document, page.n)
    if not seen.column then
        local r = cre:getTextFromPositions(0, 0, page.w - 1, page.h - 1, false, false)
        local lines = type(r) == "table" and r.pos0 and r.pos1 and FlowingPage.word_boxes(cre, r.pos0, r.pos1)
            or { { 0, 0, page.w, page.h } }
        local left, right = page.w, 0
        for _, b in ipairs(lines) do
            left, right = min(left, b[1]), max(right, b[1] + b[3])
        end
        seen.column = { left, right }
    end
    return seen.column
end

-- True when nothing is drawn on page n from the row y1 to y2: every row of
-- one colour.
local function empty_rows(document, n, y1, y2)
    local seen = look_at(document, n)
    local rows = seen.rows
    if not rows then
        local bb = FlowingPage.bitmap(document, n, Blitbuffer.TYPE_BB8)
        local w = bb:getWidth()
        -- { h, [y] = true for a row (from 0) something is drawn in }
        rows = { h = bb:getHeight() }
        local data = ffi.cast("const uint8_t *", bb.data)
        for y = 0, rows.h - 1 do
            local row = data + y * tonumber(bb.stride)
            for x = 1, w - 1 do
                if row[x] ~= row[0] then
                    rows[y] = true
                    break
                end
            end
        end
        bb:free()
        seen.rows = rows
    end
    for y = max(0, floor(y1)), min(rows.h, ceil(y2)) - 1 do
        if rows[y] then
            return false
        end
    end
    return true
end

-- The word an element with the bounding box `box` goes by on `page`
-- (WordAnchor.make): nil when the page has none, false when the element
-- lies on something that is no word crengine gives.
local function word_for(cre, document, box, page)
    local x, y = WordAnchor.point(box, page)
    local word = FlowingPage.word_at(cre, x, y)
    if not word then
        return nil
    end
    local function nearest(w)
        local best
        for _, b in ipairs(w.boxes) do
            if not best or distance(b, x, y) < distance(best, x, y) then
                best = b
            end
        end
        return best
    end
    local b = nearest(word)
    -- Between two lines crengine gives the one above: the one below may be
    -- nearer.
    local under = y - b[2] - b[4]
    if under > OFF_LINE * b[4] then
        local next_word = FlowingPage.word_at(cre, x, y + under)
        local c = next_word and nearest(next_word)
        if c and c[2] >= y and c[2] - y < under then
            word, b = next_word, c
        end
    end
    local column = column_of(cre, document, page)
    local above_it
    if not WordAnchor.aside(box, b, page, column) and WordAnchor.flat(box, b) then
        local above = FlowingPage.word_at(cre, x, b[2] - b[4] / 2)
        if above and nearest(above)[2] < b[2] then
            word, b, above_it = above, nearest(above), true
        end
    end
    local top, bottom = b[2], b[2] + b[4]
    local off = max(top - y, y - bottom) / b[4]
    if off > (above_it and WordAnchor.NEAR or OFF_LINE) then
        -- Not on the word's line: in empty space after or before the text,
        -- or on something else.
        local slack = b[4] / 4
        local y1, y2 = bottom + slack, y
        if y < top then
            y1, y2 = y, top - slack
        end
        if not empty_rows(document, page.n, y1, y2) then
            return false
        end
    end
    -- Far below or above the text it keeps its place across the page too.
    local side = off > WordAnchor.NEAR and WordAnchor.half(box, page) or WordAnchor.aside(box, b, page, column)
    return { from = word.from, to = word.to, box = b, split = word.boxes[2] ~= nil, side = side }
end

local function anchors_of(cre, document, note, list)
    local out = {}
    for _, e in ipairs(list) do
        local el, prev = e.el, e.prev
        local box = note:bbox(el)
        local a = WordAnchor.make(el, word_for(cre, document, box, note.page))
        local prev_a = prev and (out[prev] or WordAnchor.of(prev))
        if prev_a and (out[prev] or not WordAnchor.stale(prev, prev_a))
                and WordAnchor.joins(el, box, a, prev, note:bbox(prev), prev_a) then
            a = WordAnchor.make(el, prev_a)
        end
        out[el] = a
    end
    return out
end

-- The anchors (word_anchor.lua) of the elements of a page note of a
-- flowing book whose layout is the one shown: of `new`, an element not in
-- the note yet, or without it of every loose element of the note.
-- { [element] = anchor }, empty when crengine cannot be asked or fails: the
-- elements stay loose then and are asked for again another time.
function FlowingPage.anchor_elements(document, note, new)
    local cre = document._document
    if not (cre and cre.getTextFromPositions and cre.getWordBoxesFromPositions) then
        return {}
    end
    -- Each with the element before it in drawing order, which it may join.
    local list = {}
    if new then
        list[1] = { el = new, prev = note.elements[#note.elements] }
    else
        for i, el in ipairs(note.elements) do
            if WordAnchor.loose(el) then
                list[#list + 1] = { el = el, prev = note.elements[i - 1] }
            end
        end
    end
    if not list[1] then
        return {}
    end
    local ok, out = FlowingPage.on_page(document, note.page.n, anchors_of, document, note, list)
    if cre.clearSelection then
        pcall(cre.clearSelection, cre)
    end
    if not ok then
        require("logger").warn("kobodraw: the words under the ink of page", note.page.n, "were not found:", out)
        return {}
    end
    return out
end

-- Draws page n into bb, a buffer of the view's size, 32 bit for colour
-- or 8 bit for grey, and puts crengine back where it was.
function FlowingPage.draw(document, n, bb)
    local ok, err = FlowingPage.on_page(document, n, document._document.drawCurrentPage, bb,
        bb:getType() == Blitbuffer.TYPE_BBRGB32, Device.screen.night_mode and document._nightmode_images,
        document._smooth_scaling, Device.screen.sw_dithering)
    if not ok then
        error(err, 0)
    end
end

-- A new buffer of the view's size with page n in it, of `kind`: the
-- buffer type of a canvas buffer, 32 bit or else 8 bit.
function FlowingPage.bitmap(document, n, kind)
    local size = FlowingPage.size()
    local bb = Blitbuffer.new(size.w, size.h,
        kind == Blitbuffer.TYPE_BBRGB32 and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BB8)
    local ok, err = pcall(FlowingPage.draw, document, n, bb)
    if not ok then
        bb:free()
        error(err, 0)
    end
    return bb
end

-- Writes the picture of page n, in grey, to `path` through a temporary
-- file. Returns true, or false and why not.
function FlowingPage.write_picture(document, n, path)
    local ok, bb = pcall(FlowingPage.bitmap, document, n, Blitbuffer.TYPE_BB8)
    if not ok then
        return false, bb
    end
    local tmp = path .. ".tmp"
    local written, err = pcall(bb.writePNG, bb, tmp)
    bb:free()
    if written and err ~= false then
        written, err = os.rename(tmp, path)
    end
    if not written then
        os.remove(tmp)
        return false, err
    end
    return true
end

return FlowingPage
