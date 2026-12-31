--[[
Page notes in KOReader's reader (book.lua says what a page note is): the
ink of a page's note painted over the page, a small flag at the edge of the
page when the note has ink beside it, and the pages with notes in the
Notes in this book list of the Draw book menu.

attach() registers a view module with the reader's ReaderView, whose
paintTo calls it after the page, the highlights and the footer are drawn
(vendor/koreader/frontend/apps/reader/modules/readerview.lua:
registerViewModule at line 167, the loop at line 258). It only paints into
the buffer it is given and never asks for a screen update: the reader
updates the screen as it does for the page.

Where a page is on screen: a point (px, py) of the native page (in the
document's own units) shows at
    x + offset.x - visible_area.x + px * zoom,
    y + offset.y - visible_area.y + py * zoom
for a paint at (x, y), inside the screen rect (x + offset.x, y + offset.y,
visible_area.w, visible_area.h): drawSinglePage (456) and getSinglePageRect
(481) with view.state and view.visible_area. In continuous mode every
entry of view.page_states is placed the same way with its own state, each
below the ones before it (their visible_area.h plus page_gap.height), as
drawScrollPages (379) draws them. A cropped zoom mode only moves
visible_area, so it needs nothing more. KOReader no longer turns documents
(document.lua, line 493); a page whose state is turned is left alone.

A flowing book (flowing_page.lua) shows one page in page mode, drawn at
(x + offset.x, y + offset.y) the size of the view (drawPageView, 494):
its place has zoom 1 and its page is the view's size. Only the notes of
the layout shown are painted (Store:book_pages); in scroll mode, with two
pages side by side and while KOReader lays the book out again no page
shows (FlowingPage.no_page), so no ink is painted then, nor on a PDF shown
reflowed.

Notes of another layout. A note of another layout whose page block has
an anchor (where its page was in the text, book.lua) is placed on the
page of the layout shown that holds the anchor's start (moved, through
FlowingPage.anchor_page, which asks crengine once per anchor and layout,
so a paint only looks it up). That page shows a grey flag under the
right one for it: the way to the note itself, the only place its ink can
be changed. Notes in this book lists it at that page. The ink itself shows
at the words it was drawn at, on the pages that hold them now
(placed_ink.lua), under the page's own note. Ink that does not know its
word (written before Draw kept them, its layout not shown since) is not
painted: it would lie over other text. The first paint of each layout, also
in scroll mode, tells the plugin (opts.layout_shown) so the
notes of that layout get what they lack (PageNotes.wake).

A page note's page lies at x 0..page.w, y 0..page.h in note units, so the
note shows with the scale zoom * native page width / page.w, its origin on
the page's top left corner, clipped to the page's rect on screen: ink
beside the page is not painted, a flag at that edge says it is there.

Cost: a paint asks Store:page_notes once; a page without a note costs
nothing more. The note of a page shown is loaded the first time the page
is painted and kept only while that page shows; changed() drops it when
the page canvas wrote to it. Ink is painted straight into the reader's
buffer at every paint (the renderer the canvas uses, without clearing):
a note of 300 strokes takes about 0.5 ms to paint and 9 ms to load on the
simulator (tests/smoke_page_overlay.lua), so some 6 to 8 ms per paint and
110 to 150 ms once per page on the device, cheap enough not to keep a
picture of the ink.

Colour: ReaderView:paintTo sets the dialog's dithered flag (which picks
the Kaleido colour waveform) from its own highlights after the view
modules ran, so a view module cannot ask for it: coloured ink shows with
the page's own update and may look grey until an update that asks for
colour (a coloured highlight on the page, KOReader's hardware dithering,
or a full refresh).
]]

local Device = require("device")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Book = require("kobodraw.book")
local BookUI = require("kobodraw.book_ui")
local CanvasPictures = require("kobodraw.canvas_pictures")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Images = require("kobodraw.images")
local Ink = require("kobodraw.ink")
local PageBackdrop = require("kobodraw.page_backdrop")
local PagePoint = require("kobodraw.page_point")
local PlacedInk = require("kobodraw.placed_ink")
local Renderer = require("kobodraw.render")

local floor, max = math.floor, math.max

local PageOverlay = {}

PageOverlay.NAME = "kobodraw_page_notes"
-- The flag: a blue bar this many millimetres wide and high, this far
-- below the top of the page.
PageOverlay.FLAG_COLOR = Ink.PALETTE[4]
PageOverlay.FLAG_W_MM = 2
PageOverlay.FLAG_H_MM = 6
PageOverlay.FLAG_TOP_MM = 4
-- The flag of notes written in another layout whose place in the text is
-- on this page (moved): grey, this far below the right flag.
PageOverlay.MOVED_COLOR = Ink.PALETTE[2]
PageOverlay.MOVED_GAP_MM = 2

local function round(v)
    return floor(v + 0.5)
end

-- The pages the reader view shows, for a paint at (x0, y0), as a list of
-- { page, zoom, ox, oy, x, y, w, h }: (ox, oy) is the screen point of the
-- native page's top left corner and (x, y, w, h) the screen rect the page
-- is drawn into.
function PageOverlay.places(view, x0, y0)
    local out = {}
    if FlowingPage.is(view.document) then
        if not FlowingPage.no_page(view.ui) then
            local x, y = x0 + view.state.offset.x, y0 + view.state.offset.y
            local size = FlowingPage.size()
            out[1] = { page = view.state.page, zoom = 1, ox = x, oy = y, x = x, y = y, w = size.w, h = size.h }
        end
        return out
    end
    local function add(state, area, top)
        if (state.rotation or 0) ~= 0 then
            return
        end
        local x, y = x0 + state.offset.x, y0 + top + state.offset.y
        out[#out + 1] = { page = state.page, zoom = state.zoom, ox = x - area.x, oy = y - area.y,
            x = x, y = y, w = area.w, h = area.h }
    end
    if view.page_scroll then
        local top = 0
        for __, state in ipairs(view.page_states or {}) do
            add(state, state.visible_area, top)
            top = top + state.visible_area.h + view.page_gap.height
        end
    else
        add(view.state, view.visible_area, 0)
    end
    return out
end

-- The viewport that shows a page note at `place` (places), whose page is
-- native_w wide in the document and page.w in the note, and the rect of
-- the page shown on screen in whole pixels (x, y, w, h); nil when none of
-- the page shows.
function PageOverlay.layout(place, native_w, page)
    local view = PageOverlay.view(place, native_w, page)
    local s = view.scale
    local x, y, w, h = Geometry.rect_clip(place.ox, place.oy, page.w * s, page.h * s,
        place.x, place.y, place.w, place.h)
    if not x then
        return nil
    end
    local x1, y1 = round(x), round(y)
    w, h = round(x + w) - x1, round(y + h) - y1
    if w <= 0 or h <= 0 then
        return nil
    end
    return view, x1, y1, w, h
end

-- The viewport that maps a page note's units to the screen where its page
-- shows at `place` (places): PagePoint.view.
PageOverlay.view = PagePoint.view

-- Whether a note has ink beside its page: left when an element's box
-- reaches left of x 0, right when one reaches right of page.w.
function PageOverlay.sides(note, page)
    local left, right = false, false
    for __, el in ipairs(note.elements) do
        local box = note:bbox(el)
        left = left or box[1] < 0
        right = right or box[3] > page.w
    end
    return left, right
end

-- The flag of `side` ("left" or "right") on the page shown at the screen
-- rect (x, y, w, h), whose top is at screen y `top` (above y when the top
-- is scrolled away), with `mm` pixels per millimetre: x, y, w, h.
function PageOverlay.flag_rect(side, x, y, w, top, mm)
    local fw, fh = round(PageOverlay.FLAG_W_MM * mm), round(PageOverlay.FLAG_H_MM * mm)
    local fy = max(y, round(top)) + round(PageOverlay.FLAG_TOP_MM * mm)
    return side == "left" and x or x + w - fw, fy, fw, fh
end

-- The flag of notes written in another layout (moved) on the page shown
-- at the screen rect (x, y, w, h), as flag_rect: under the right flag.
function PageOverlay.moved_flag_rect(x, y, w, top, mm)
    local fx, fy, fw, fh = PageOverlay.flag_rect("right", x, y, w, top, mm)
    return fx, fy + fh + round(PageOverlay.MOVED_GAP_MM * mm), fw, fh
end

-- The notes of a flowing book written in another layout that have an
-- anchor and hold something of the owner's (not empty), by the page of
-- the layout shown that holds the anchor's start:
-- { [page] = { { id, n (its own page) }, ... } }, each list in the order
-- of the notes' own pages. An empty note costs no lookup. `layout` is the layout shown
-- (FlowingPage.layout), `notes` the book's page notes (Store:page_notes).
-- Only for a book that is laid out (not FlowingPage.unready). The one
-- place that decides where a note of another layout is now.
function PageOverlay.moved(document, layout, notes)
    local out = {}
    for other, pages in pairs(notes) do
        if other ~= layout then
            for n, p in pairs(pages) do
                local at = not p.empty and p.anchor and FlowingPage.anchor_page(document, layout, p.anchor)
                if at then
                    out[at] = out[at] or {}
                    table.insert(out[at], { id = p.id, n = n })
                end
            end
        end
    end
    for __, list in pairs(out) do
        table.sort(list, function(a, b)
            if a.n ~= b.n then
                return a.n < b.n
            end
            return a.id < b.id
        end)
    end
    return out
end

local function px_per_mm()
    local screen = Device.screen
    local dpi = screen.getDPI and screen:getDPI() or 300
    return dpi / 25.4
end

local function free(entry)
    if entry.images then
        entry.images:free()
    end
end

-- The overlay of one reader.
local Overlay = {}
Overlay.__index = Overlay

-- The overlays of the open readers, for changed(); weak, so the overlay
-- of a closed reader goes with it.
local attached = setmetatable({}, { __mode = "k" })

--[[
Shows the page notes of the book in a reader. opts:
  ui        the ReaderUI
  store     the notes store
  settings  the plugin's settings (pen and shape widths)
  book()    the book block of the open book, or nil
  layout_shown(layout)  optional: called at the first paint of each
            layout of a flowing book
Returns the overlay, or nil.
]]
function PageOverlay.attach(opts)
    local ui = opts.ui
    if not (ui and (ui.paging or ui.rolling) and ui.view and ui.view.registerViewModule) then
        return nil
    end
    local self = setmetatable({
        store = opts.store,
        settings = opts.settings,
        book = opts.book,
        layout_shown = opts.layout_shown,
        -- The last layout told to layout_shown.
        layout_told = nil,
        renderer = Renderer.new{ width_multiplier = opts.settings:get("width_multiplier") },
        -- What is held of the pages last painted, by page number:
        -- { id, note (nil when it does not load), left, right, images }.
        shown = {},
        -- The notes the pen writes into on the page (page_ink.lua), by
        -- layout and page (held_key), entries as in shown plus the page
        -- and layout they belong to: painted instead of the stored note
        -- while they hold strokes not saved yet (hold, release).
        held = {},
        -- The ink of other layouts on the page last painted (placed_ink):
        -- { page, layout, key (the notes it came from, PlacedInk.key),
        -- list (their entries), entry (nil when none lies there) }, and
        -- the notes loaded for it.
        placed = nil,
        placed_cache = {},
        failed = false,
    }, Overlay)
    ui.view:registerViewModule(PageOverlay.NAME, self)
    attached[self] = true
    return self
end

-- Drops what the open readers hold of page n of `book` (of all its pages
-- without n), so the next paint loads the note again. The page canvas
-- calls it when it closes, before the reader shows again. True when one
-- showed such a note.
function PageOverlay.changed(book, n)
    local showed = false
    for o in pairs(attached) do
        local shown = o:book_now()
        if shown and Book.match(shown, book) then
            for page, entry in pairs(o.shown) do
                if n == nil or page == n then
                    free(entry)
                    o.shown[page] = nil
                    showed = true
                end
            end
            -- A page of another layout: its ink may lie on any page.
            for __, c in ipairs(o.placed and o.placed.list or {}) do
                if n == nil or c.n == n then
                    o.placed, o.placed_cache = nil, {}
                    showed = true
                    break
                end
            end
            -- A held note is the pen's until it is saved: it is marked, and
            -- page_ink.lua takes the stored note again before it saves.
            for __, entry in pairs(o.held) do
                if n == nil or entry.n == n then
                    entry.stale = true
                end
            end
        end
    end
    return showed
end

-- Ends the hold of page n of `layout` of `book` in every open reader, once
-- its note was saved without one (PageInk.retry).
function PageOverlay.release_all(book, n, layout)
    for o in pairs(attached) do
        local shown = o:book_now()
        if shown and Book.match(shown, book) then
            o:release(n, layout)
        end
    end
end

function Overlay:book_now()
    local ok, book = pcall(self.book)
    return ok and book or nil
end

-- ReaderView calls this at the end of every paint. A failure is logged
-- once and the overlay paints nothing more in this reader, so the reader
-- itself never breaks.
function Overlay:paintTo(bb, x, y)
    if self.failed then
        return
    end
    local ok, err = pcall(self.paint, self, bb, x, y)
    if not ok then
        self.failed = true
        for __, entry in pairs(self.shown) do
            pcall(free, entry)
        end
        self.shown = {}
        logger.warn("kobodraw: page notes are not shown in this book:", err)
    end
end

-- Tells the plugin of a layout the first time it shows.
function Overlay:tell_layout()
    local document = self.ui.document
    if not self.layout_shown or not FlowingPage.is(document) or FlowingPage.unready(self.ui) then
        return
    end
    local layout = FlowingPage.layout(document)
    if layout ~= self.layout_told then
        self.layout_told = layout
        self.layout_shown(layout)
    end
end

function Overlay:paint(bb, x, y)
    local book = self.book()
    if book then
        self:tell_layout()
    end
    local places = book and not Highlights.reflowed(self.ui.document) and PageOverlay.places(self.view, x, y) or {}
    local keep = {}
    if places[1] then
        local document = self.ui.document
        local layout = FlowingPage.layout(document)
        local notes = self.store:page_notes(book)
        local pages = notes[layout or ""] or {}
        local moved = layout and PageOverlay.moved(document, layout, notes) or {}
        for __, place in ipairs(places) do
            local p = pages[place.page]
            local h = self.held[PageOverlay.held_key(layout, place.page)]
            local entry
            if h then
                -- The note the pen writes into shows instead of the stored one.
                entry = h
            elseif p and not p.empty then
                entry = self.shown[place.page]
                if not (entry and entry.id == p.id) then
                    entry = self:load(p.id)
                end
                keep[place.page] = entry
            end
            local others = moved[place.page] ~= nil
            local placed = layout and self:placed_entry(document, layout, book, notes, place.page)
            if entry or others or placed then
                self:paint_page(bb, place, entry, others, placed)
            end
        end
    end
    for n, entry in pairs(self.shown) do
        if keep[n] ~= entry then
            free(entry)
        end
    end
    self.shown = keep
end

-- The ink of other layouts that lies on `page` of the layout shown, as an
-- entry { note, left, right }, or nil. Worked out at the first paint of a
-- page and kept while that page shows and none of its notes changes. A
-- failure is logged and the page shows without it.
function Overlay:placed_entry(document, layout, book, notes, page)
    -- Ink the pen wrote in another layout whose save failed so far.
    local held = {}
    for __, h in pairs(self.held) do
        if h.layout and h.layout ~= layout and h.note then
            held[#held + 1] = { id = h.id, n = h.n, layout = h.layout, note = h.note }
        end
    end
    local list = PlacedInk.candidates(document, layout, notes, page, held)
    local key = PlacedInk.key(list)
    local p = self.placed
    if p and p.page == page and p.layout == layout and p.key == key then
        return p.entry
    end
    p = { page = page, layout = layout, key = key, list = list }
    self.placed = p
    local ok, note = pcall(PlacedInk.note, document, layout, self.store, book, page, list, self.placed_cache,
        self.settings:get("debug_log"))
    if not ok then
        logger.warn("kobodraw: the ink of other layouts on page", page, "is not shown:", note)
    elseif note then
        local renderer = self.renderer
        renderer:set_multipliers(self.settings:get("width_multiplier"), self.settings:get("pen_multiplier"))
        note.measure_text = function(el) return renderer:measure_text(el) end
        local left, right = PageOverlay.sides(note, note.page)
        p.entry = { note = note, left = left, right = right }
    end
    return p.entry
end

-- What a page shows of the note `id`. A note that does not load (or is no
-- page note) shows no ink but both flags: there is something.
function Overlay:load(id)
    -- The pen may write into this very note (page_ink.lua).
    local note = self.store:load(id, self.book())
    if not (note and note.page) then
        return { id = id, left = true, right = true }
    end
    return self:entry(id, note)
end

-- What a page shows of the page note `note`, whose id is `id`.
function Overlay:entry(id, note)
    local renderer, store = self.renderer, self.store
    renderer:set_multipliers(self.settings:get("width_multiplier"), self.settings:get("pen_multiplier"))
    note.measure_text = function(el) return renderer:measure_text(el) end
    local left, right = PageOverlay.sides(note, note.page)
    local screen = Device.screen
    -- The pictures as the canvas paints them, with its stored copies;
    -- without want_copy no copy is made here.
    -- The copy of the page's highlights is left out:
    -- KOReader paints its own highlight there (highlights.lua).
    return { id = id, note = note, left = left, right = right, hidden = Highlights.ids(note),
        images = Images.new(CanvasPictures.copy_options(store, id, screen:getWidth(), screen:getHeight())) }
end

-- Paints at `place` the ink of other layouts there (`placed`, placed_entry;
-- nil for none), over it the note `entry` (load; nil for none), the flags of
-- both, and the flag of notes written in another layout when `others`.
function Overlay:paint_page(bb, place, entry, others, placed)
    local native = PageBackdrop.size(self.ui.document, place.page)
    entry = entry or {}
    local note = entry.note
    local page = note and note.page or native
    local view, x, y, w, h = PageOverlay.layout(place, native.w, page)
    if not view then
        return
    end
    local r = self.renderer
    if placed then
        r:draw(bb, placed.note, PageOverlay.view(place, native.w, placed.note.page), x, y, w, h, Renderer.KEEP)
    end
    if note then
        r.images = entry.images
        r:hide(entry.hidden)
        r:draw(bb, note, view, x, y, w, h, Renderer.KEEP)
        r:hide(nil)
        r.images = nil
    else
        r:set_clip(x, y, w, h)
    end
    local mm = px_per_mm()
    local __, top = view:to_screen(0, 0)
    local color = r:color(PageOverlay.FLAG_COLOR)
    if entry.left or placed and placed.left then
        local fx, fy, fw, fh = PageOverlay.flag_rect("left", x, y, w, top, mm)
        r:fill(bb, fx, fy, fw, fh, color)
    end
    if entry.right or placed and placed.right then
        local fx, fy, fw, fh = PageOverlay.flag_rect("right", x, y, w, top, mm)
        r:fill(bb, fx, fy, fw, fh, color)
    end
    if others then
        local fx, fy, fw, fh = PageOverlay.moved_flag_rect(x, y, w, top, mm)
        r:fill(bb, fx, fy, fw, fh, r:color(PageOverlay.MOVED_COLOR))
    end
end

-- The overlay of a reader, or nil.
function PageOverlay.of(ui)
    local modules = ui and ui.view and ui.view.view_modules
    return modules and modules[PageOverlay.NAME] or nil
end

-- The key of the held note of page n of `layout` (nil for fixed pages):
-- notes of two layouts with the same page number never meet. The one
-- place that names a held note, for the overlay and page_ink.lua.
function PageOverlay.held_key(layout, n)
    return (layout or "") .. "#" .. n
end

-- The note of page n of `layout` as the last paint loaded it from the
-- store, or the note held for it: page_ink.lua writes into it, so the
-- stroke costs no second load. The shown notes are of the layout shown
-- only. nil otherwise.
function Overlay:shown_note(n, layout)
    local h = self.held[PageOverlay.held_key(layout, n)]
    if h then
        return h.note
    end
    local entry = self.shown[n]
    if entry and layout == FlowingPage.layout(self.ui.document) then
        return entry.note
    end
    return nil
end

-- Paints `note`, the note of page n of the layout given (nil for fixed
-- pages), instead of the stored note from now on, until release: the
-- pen writes into it and it is not saved yet. The note's pen widths and
-- text are measured as the overlay paints.
function Overlay:hold(n, note, layout)
    local key = PageOverlay.held_key(layout, n)
    local h = self.held[key]
    if h and h.note == note then
        return
    end
    if h then
        free(h)
    end
    local entry = self.shown[n]
    if entry and entry.note == note then
        self.shown[n] = nil
    else
        entry = self:entry(note.id, note)
    end
    entry.n, entry.layout = n, layout
    self.held[key] = entry
end

-- Brings what the overlay shows of a held note up to date after the pen
-- changed it: the flags of ink beside the page.
function Overlay:held_changed(n, layout)
    local h = self.held[PageOverlay.held_key(layout, n)]
    if h then
        h.left, h.right = PageOverlay.sides(h.note, h.note.page)
    end
end

-- True when the held note of page n of `layout` was changed on disk since
-- it was held (PageOverlay.changed: the hub, a picture or an anchor
-- filled in, the pages with highlights).
function Overlay:held_stale(n, layout)
    local h = self.held[PageOverlay.held_key(layout, n)]
    return h ~= nil and h.stale == true
end

-- Ends the hold of page n of `layout`: the note is saved (or the pen
-- changed nothing), and becomes what the page shows as if the overlay
-- had loaded it when it is of the layout shown and not marked stale;
-- otherwise the next paint loads what is stored.
function Overlay:release(n, layout)
    local key = PageOverlay.held_key(layout, n)
    local h = self.held[key]
    if not h then
        return
    end
    self.held[key] = nil
    if h.stale or layout ~= FlowingPage.layout(self.ui.document) then
        free(h)
        return
    end
    local old = self.shown[n]
    if old then
        free(old)
    end
    h.n, h.layout, h.stale = nil, nil, nil
    self.shown[n] = h
end

-- The pages with notes, for Notes in this book (main.lua): the pages of
-- the open book that have a page note holding something of the owner's,
-- in page order, with those of a flowing book written in another layout
-- that have an anchor at the page that holds it now (moved), marked; then
-- the other notes of another layout, marked. An empty page note
-- (Note:is_empty: a page with only highlights, which highlight_pages.lua
-- writes for the Mac, or one wiped clean) is left out. A tap goes to the
-- page, or opens a note of another layout on the picture of its page
-- (opts.open_other(id)). Nothing here deletes: the notes of a book go
-- only with the whole note of the book (NotesBrowser.delete_book). While
-- KOReader lays the book out again no note is placed. opts: ui, store,
-- book() as for attach, and open_other(id).
function PageOverlay.page_items(opts)
    local ui = opts.ui
    local book = opts.book()
    local document = ui and ui.document
    local now = document and FlowingPage.layout(document) or ""
    local notes = book and opts.store:page_notes(book) or {}
    local at = {}
    if FlowingPage.is(document) and not FlowingPage.unready(ui) then
        for page, list in pairs(PageOverlay.moved(document, now, notes)) do
            for __, m in ipairs(list) do
                at[m.id] = page
            end
        end
    end
    -- rank: 1 a note of the layout shown, 2 one of another layout placed
    -- at page `at`, 3 one of another layout that cannot be placed.
    local list = {}
    for layout, pages in pairs(notes) do
        for n, p in pairs(pages) do
            if not p.empty then
                local rank = layout == now and 1 or (at[p.id] and 2 or 3)
                list[#list + 1] = { n = n, p = p, rank = rank, shown = rank == 2 and at[p.id] or n }
            end
        end
    end
    table.sort(list, function(a, b)
        if (a.rank == 3) ~= (b.rank == 3) then
            return b.rank == 3
        end
        if a.shown ~= b.shown then
            return a.shown < b.shown
        end
        if a.rank ~= b.rank then
            return a.rank < b.rank
        end
        if a.n ~= b.n then
            return a.n < b.n
        end
        return a.p.id < b.p.id
    end)
    local items = {}
    for __, e in ipairs(list) do
        local n, p = e.n, e.p
        local text
        if e.rank == 2 then
            text = T(_("p. %1 (written in another layout)"), e.shown)
        elseif e.rank == 3 then
            text = T(_("p. %1 (other layout)"), n)
        else
            text = T(_("p. %1"), n)
        end
        items[#items + 1] = {
            text = text,
            callback = function()
                if e.rank ~= 1 then
                    opts.open_other(p.id)
                else
                    BookUI.go_to({ page = n, file = book.file, id = book.id, title = book.title }, book)
                end
            end,
        }
    end
    return items
end

return PageOverlay
