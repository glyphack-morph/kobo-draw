--[[
Canvas methods for a page canvas that shows all pages of the book in one
column (the "All pages on one canvas" setting; canvas_pages.lua has the
"One page at a time" turns and what both share).

The column (page_column.lua) starts at the page the canvas opened on and
grows up and down as pages come into view. Fingers pan and pinch across
it as in any note; the page buttons move the view by one page.

One active page. The canvas works on one note at a time (self.note, its
view self.view, self.images, self.autosaver, the renderer's paper), so
the pen, the eraser, selection, shapes, writing in a box, pictures and
undo work as in any note. The other pages on screen are painted as
passive layers. When the pen goes down on another page's band, that page
becomes the active one first (column_pen_mode): its note is in memory
already (held below), or it gets its new, empty note from Store:new_page
then. The switch writes no file, renders nothing and reads no folder: the
note left keeps its own autosaver, which saves it on its timer, when its
page leaves the screen or when the canvas closes. So undo, selection and
erasing act on the page they start on.

What is held. A page whose band meets the screen is held: its note (when
it has one), its document page (PageBackdrop), its pictures and its page
pattern. When a pan, pinch or page button ends (column_moved), pages that
came into view are loaded and pages that left are saved, if they changed,
and let go of. The active page stays held, but its document page is
freed while off screen. There is no margin of pages around the screen:
one page held at fit width is 9 MB on the Libra Colour (18 MB once a
rough frame needed its black and white copy); zoomed out to MIN_ZOOM a
page is a sixteenth of that, and at most about five pages meet the
screen.

Painting a rect (render_column): white, each page's pattern in its band,
each page's document page (or a thin outline where nothing is held yet),
then the ink of other layouts of a flowing book at its words
(placed_ink.lua, a picture only: the pen, the eraser and selection do not
see it), then the ink of every held note over all of it, each with its own
view, since ink beside or below a page may reach into a neighbour's band. The
document pages never render while painting (PageBackdrop's `later`): a
clean draw paints what is held, stretched when of another zoom, and marks
the page due. After a pan or pinch the due pages render one at a time,
the one nearest the middle of the screen first, each shown with its own
refresh as soon as it is done (render_next_page); a new gesture drops the
ones still waiting, and none starts while the pen touches, so the pen
waits for one render at most. Rough frames show the black and white
copies and outlines.

The free sheet. Above page 1 lies the book's own note (page_notes.lua,
Pages:sheet) as entry 0 of the column (page_column.lua): held, made
active by the pen, saved and let go of like a page, with no document
page under it and no highlights. It is k = 1 / opened_scale column units
per note unit, so at the zoom the canvas opened with it shows at the
size it has as an ordinary note, and it shows the part of the note
Column.sheet_span gives, its top edge `oy` in note units. That is worked
out once, the first time the column needs the sheet's place (the note is
read then), and holds for the session, so the sheet never moves while it
grows; ink that grows past its bottom shows over the gap or page 1 until
the next opening. A canvas far from page 1 never reads the sheet.
The Sheet button (toggle_sheet) jumps between the sheet and the page it
was pressed on without scrolling past the pages in between: the column
is anchored anew on the page jumped to (Column:anchor), so none between
is measured.
]]

local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local Column = require("kobodraw.page_column")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local Paper = require("kobodraw.paper")
local Renderer = require("kobodraw.render")

local Screen = Device.screen
local abs, ceil, floor, max, min = math.abs, math.ceil, math.floor, math.max, math.min

local CanvasColumn = {}

-- The smallest zoom of the column: a page a quarter of its fit width
-- size, so at most about five pages meet the screen and wait for a
-- render after a pan.
CanvasColumn.MIN_ZOOM = 0.25
-- How long a page render waits, in seconds, while the pen touches.
CanvasColumn.RENDER_WAIT = 0.3

local function tell(text)
    UIManager:show(InfoMessage:new{ text = text })
end

function CanvasColumn.install(Canvas)
    -- Sets up the column for the page note the canvas opened with, and
    -- jumps to the free sheet when the canvas was opened for it.
    function Canvas:setup_column()
        local pages, note = self.pages, self.note
        local doc = pages.ui.document
        local w = note.page.w
        local n = note.page.n
        self.column = {
            layout = Column.new{ first = n, of = pages.of, w = w, sheet = true,
                height = function(m)
                    if m == 0 then
                        return self:sheet_place().h
                    end
                    return PageBackdrop.height(doc, m, w)
                end },
            held = {},
            active = n,
            render_fn = function() self:render_next_page() end,
            -- The sheet's place (sheet_place) once worked out; the page
            -- the Sheet button left ({ n, x, dy, scale }: the column view
            -- with its y from that page's top).
            sheet = nil,
            back = nil,
            -- The column's x at the left of the screen as the canvas
            -- opened: the pages slid aside (PageNotes.view_for).
            opened_x = nil,
        }
        -- The column paints every page itself.
        if self.backdrop then
            self.backdrop:free()
        end
        self.backdrop, self.renderer.backdrop = nil, nil
        local first = self:page_entry(n, false)
        first.note, first.k = note, w / note.page.w
        first.placed = self:placed_note(n)
        self.column.held[n] = first
        self.column.opened_x = self:column_view().x
        if pages.at_sheet then
            self:jump_to(0, nil, true)
        end
        self:column_moved()
    end

    -- Where the free sheet lies, worked out the first time it is needed and
    -- kept for the session: { k (column units per note unit), oy (the
    -- note's y at the sheet's top edge), h (its height in column units) }.
    -- The note is read here and kept for the entry made next
    -- (sheet_entry), so it is read once.
    function Canvas:sheet_place()
        local col = self.column
        local place = col.sheet
        if place then
            return place
        end
        local note, unreadable = self.pages:sheet()
        local k = 1 / (self.opened_scale or 1)
        local top, bottom = Column.sheet_span(note and note:content_box(), Screen:getHeight(),
            col.layout.gap / k)
        place = { k = k, oy = top, h = (bottom - top) * k, note = note, unreadable = unreadable }
        col.sheet = place
        return place
    end

    -- The entry of the free sheet: as a page's, without a document page.
    function Canvas:sheet_entry()
        local place = self:sheet_place()
        local e = { n = 0, k = place.k, oy = place.oy }
        local note, unreadable = place.note, place.unreadable
        place.note, place.unreadable = nil, nil
        if not (note or unreadable) then
            note, unreadable = self.pages:sheet()
        end
        if note then
            self:page_note_in(e, note)
        elseif unreadable then
            e.unreadable = unreadable
        end
        return e
    end

    -- The column y of note y 0 of a held entry: the top of its page, or for
    -- the sheet the top of the sheet less the part above note y 0.
    function Canvas:entry_origin(e)
        return self.column.layout:top(e.n) - e.k * (e.oy or 0)
    end

    -- A held page: { n, backdrop, note, k (column units per note unit),
    -- images, paper, autosaver (once it was active), unreadable, placed (the
    -- ink of other layouts on it, placed_note) }. The note is read from disk
    -- when `load` is set and the page has one.
    function Canvas:page_entry(n, load)
        if n == 0 then
            return self:sheet_entry()
        end
        local col = self.column
        local L = col.layout
        local e = { n = n, k = 1, backdrop = PageBackdrop.new{ document = self.pages.ui.document, page = n,
            w = L.w, h = L:height(n), later = true, settings = self.settings } }
        if load then
            e.placed = self:placed_note(n)
        end
        local p = load and self.pages:listed(n)
        if p then
            local note, err, kind = self.store:load(p.id, self.pages.book)
            if note and note.page then
                self:page_note_in(e, note)
            else
                logger.warn("kobodraw: cannot read the note of page", n, p.id, err)
                e.unreadable = { kind = kind or "invalid", err = err, path = self.store:path(p.id) }
            end
        end
        -- KOReader's highlights of the page show on it too; a page with
        -- highlights and no note gets a new one, which is not on disk
        -- until it gets ink.
        if e.note then
            self:show_highlights(e.note)
        elseif load and not e.unreadable and self:book_live() then
            local wanted = Highlights.on_page(self.pages.ui, { n = n, w = L.w, h = L:height(n) })
            local note = wanted and wanted[1] and self.pages:note(n, true)
            if note then
                self:page_note_in(e, note)
                self:show_highlights(note, note.page.w == L.w and wanted or nil)
            end
        end
        return e
    end

    -- The ink of other layouts that lies on page n (Pages:placed), or nil.
    function Canvas:placed_note(n)
        local note = self.pages:placed(n)
        if note then
            note.measure_text = function(el) return self.renderer:measure_text(el) end
        end
        return note
    end

    function Canvas:page_note_in(e, note)
        note.measure_text = function(el) return self.renderer:measure_text(el) end
        e.note = note
        if note.page then
            e.k = self.column.layout.w / note.page.w
        end
        e.images = self:new_images(note)
        e.paper = Paper.new(self.renderer, Paper.of(note))
    end

    -- The column viewport of the active note's viewport v (self.view by
    -- default).
    function Canvas:column_view(v)
        local col = self.column
        local e = col.held[col.active]
        return Column.column_view(v or self.view, self:entry_origin(e), e.k)
    end

    -- True while the column shows: not on the card screen of a drawing in
    -- the sheet, which has a view of its own (canvas_book.lua).
    function Canvas:in_column()
        return self.column ~= nil and not self.card
    end

    -- The page in the middle of the screen, 0 for the free sheet.
    function Canvas:middle_page()
        local col = self.column
        local cv = self:column_view()
        return col.layout:page_at(cv.y + Screen:getHeight() / 2 / cv.scale, col.active)
    end

    -- Keeps the zoom at MIN_ZOOM or above, the screen point (sx, sy) in
    -- place: a pinch keeps it while the fingers move (Canvas:zoom_to), so
    -- one at the limit leaves the column where it is.
    function Canvas:column_min_zoom(sx, sy)
        local cv = self:column_view()
        if cv.scale < CanvasColumn.MIN_ZOOM then
            self.view:zoom_at(sx, sy, CanvasColumn.MIN_ZOOM / cv.scale)
        end
    end

    -- After the view moved (a pan, pinch or page button ended): keeps the
    -- zoom above MIN_ZOOM, holds the pages now on screen, lets go of the
    -- others and starts the renders they wait for.
    function Canvas:column_moved()
        local col = self.column
        self:column_min_zoom(Screen:getWidth() / 2, Screen:getHeight() / 2)
        local cv = self:column_view()
        local want = {}
        for __, n in ipairs(col.layout:pages_in(cv.y, cv.y + Screen:getHeight() / cv.scale, col.active)) do
            want[n] = true
        end
        for n, e in pairs(col.held) do
            if want[n] then
                want[n] = nil
            elseif n == col.active then
                if e.backdrop then
                    e.backdrop:free()
                end
            else
                self:release_page(e)
            end
        end
        for n in pairs(want) do
            col.held[n] = self:page_entry(n, true)
        end
        UIManager:unschedule(col.render_fn)
        UIManager:scheduleIn(0, col.render_fn)
    end

    -- Lets go of a page that left the screen, once its note is saved; one
    -- that fails to save stays held, and the owner is told.
    function Canvas:release_page(e)
        if e.autosaver and not e.autosaver:flush() then
            logger.warn("kobodraw: saving the note of page", e.n, "failed")
            tell(_("Saving the note failed."))
            return
        end
        if e.backdrop then
            e.backdrop:free()
        end
        if e.images then
            e.images:free()
        end
        if e.autosaver then
            self:note_reach(e)
        end
        self.column.held[e.n] = nil
        if e.autosaver then
            self.pages:left(e.n)
        end
    end

    -- Tells the pages (Pages:note_reached) which other pages the ink of a
    -- held page or of the free sheet reaches onto, such as an arrow drawn
    -- from a remark to a page. On the sheet only what starts on it counts:
    -- the drawings of highlights grow down past its bottom.
    function Canvas:note_reach(e)
        local L, note = self.column.layout, e.note
        local origin, k = self:entry_origin(e), e.k
        local b1, b2 = L:band(e.n)
        for __, el in ipairs(note and note.elements or {}) do
            local box = note:bbox(el)
            local y1, y2 = origin + box[2] * k, origin + box[4] * k
            if (y1 < b1 or y2 >= b2) and not Highlights.is(el) and (e.n > 0 or origin + el.y * k < b2) then
                for __, n in ipairs(L:pages_in(y1, y2, e.n)) do
                    local top = (L:top(n) - origin) / k
                    if n > 0 and n ~= e.n and Column.touches(el, box, 0, top, L.w / k, top + L:height(n) / k) then
                        self.pages:note_reached(n, e.n == 0 and note.id .. "_" .. el.id or nil)
                    end
                end
            end
        end
    end

    -- note_reach of every held page the pen was on.
    function Canvas:note_reaches()
        for n, e in pairs(self.column.held) do
            if e.autosaver or n == self.column.active then
                self:note_reach(e)
            end
        end
    end

    -- Saves every note but the active one that has unsaved changes.
    -- Returns false when one failed.
    function Canvas:flush_pages()
        local col = self.column
        local ok = true
        for n, e in pairs(col.held) do
            if n ~= col.active and e.autosaver and not e.autosaver:flush() then
                logger.warn("kobodraw: saving the note of page", n, "failed")
                ok = false
            end
        end
        return ok
    end

    -- The note of a held page with this id, or nil.
    function Canvas:page_note(id)
        for __, e in pairs(self.column.held) do
            if e.note and e.note.id == id then
                return e.note, e
            end
        end
        return nil
    end

    -- Pen down: the page whose band holds the pen becomes the active one,
    -- unless the pen key pans, mouse mode or a selection or writing in a
    -- box holds the pen to this page, or it lands on a bar. Returns "none"
    -- when that page's note cannot be read or made (the owner is told):
    -- the contact then draws nothing. Otherwise nil, and the pen does what
    -- it does in any note.
    function Canvas:column_pen_mode(sx, sy, wanted)
        local col = self.column
        if self.writing or self.selection or wanted == "pan" or self.state.mouse or self:on_chrome(sx, sy) then
            return nil
        end
        local __, cy = self:column_view():to_canvas(sx, sy)
        local e = col.held[col.layout:page_at(cy, col.active)]
        if not e or e.n == col.active then
            return nil
        end
        if e.unreadable then
            local u = e.unreadable
            tell(Messages.note_unreadable(u.kind, u.err, u.path))
            return "none"
        end
        if not self:switch_page(e) then
            return "none"
        end
        return nil
    end

    -- A finger tap on the free sheet while a page is the active one: the
    -- sheet becomes the active one first (as under the pen), so a tap on
    -- a drawing's header or a page stamp, which only the sheet holds,
    -- finds it (Canvas:tap_place).
    function Canvas:column_tap_at(sx, sy)
        local col = self.column
        local __, cy = self:column_view():to_canvas(sx, sy)
        local e = col.held[0]
        if col.active ~= 0 and e and e.note and col.layout:page_at(cy, col.active) == 0 then
            self:switch_page(e)
        end
    end

    -- Makes a held page the active one, at `view` (a viewport of its note)
    -- or where the column shows now. Nothing is written, rendered or
    -- listed: the notes in memory change places.
    function Canvas:switch_page(e, view)
        local col = self.column
        if not e.note then
            local note = e.n == 0 and self.pages:sheet() or e.n > 0 and self.pages:note(e.n, true)
            if not note then
                return false
            end
            self:page_note_in(e, note)
        end
        local old = col.held[col.active]
        if old then
            old.images, old.paper, old.autosaver = self.images, self.renderer.paper, self.autosaver
        end
        local note = e.note
        note.view:set(view or Column.note_view(self:column_view(), self:entry_origin(e), e.k))
        col.active = e.n
        self.note, self.view = note, note.view
        self.images, self.renderer.images = e.images, e.images
        self.renderer.paper = e.paper
        self.autosaver = e.autosaver or self:new_autosaver()
        e.autosaver = self.autosaver
        -- The highlights first: the hub is sent the note as it shows.
        local box = self:show_highlights()
        self:sync_page_note()
        self:show_box(box)
        return true
    end

    -- Ends what is under way before the view jumps: the stroke, write in
    -- box mode, a drag or zoom.
    function Canvas:stop_for_jump()
        self:lift_pen()
        self:leave_write_mode(false)
        self:end_hover()
        local g = self.gesture
        g.pan_start, g.zoom_start = nil, nil
        UIManager:unschedule(self.zoom_end_fn)
        self:stop_gesture()
    end

    -- Shows the column after the view jumped: holds what is on screen,
    -- draws it with one refresh and tells the hub.
    function Canvas:show_jump()
        self:column_moved()
        self:full_repaint("partial")
        if self.sync then
            self.sync:send_view(self.note, true)
        end
        self.autosaver:mark_dirty()
    end

    -- The page buttons: the next or previous page's top where this page's
    -- top was (this page: the one in the middle of the screen; the sheet
    -- before page 1), at the same zoom and sideways place. Nothing past
    -- the sheet or the last page.
    function Canvas:scroll_page(step)
        local col = self.column
        local L = col.layout
        local n = self:middle_page()
        local m = n + step
        if not self.active or m < L.lowest or m > L.of then
            return
        end
        self:stop_for_jump()
        self.view.y = self.view.y + (L:top(m) - L:top(n)) / col.held[col.active].k
        self:show_jump()
    end

    -- Makes entry n (0 for the free sheet) the active one and the column
    -- anchored on it (Column:anchor), so no page in between is measured:
    -- at `at` ({ x, dy, scale }: a column view with its y from n's top),
    -- or at n's top edge at the zoom of the column now, the sheet with
    -- its left edge at the left of the screen, as an ordinary note
    -- shows, a page slid aside as the canvas opened. `quiet` while the canvas opens: nothing is shown.
    -- Returns false when n's note cannot be read or made (the owner is
    -- told).
    function Canvas:jump_to(n, at, quiet)
        local col = self.column
        local L = col.layout
        local cv = self:column_view()
        local e = col.held[n] or self:page_entry(n, true)
        local note = e.note
        if e.unreadable then
            local u = e.unreadable
            tell(Messages.note_unreadable(u.kind, u.err, u.path))
        elseif not note then
            note = n == 0 and self.pages:sheet() or n > 0 and self.pages:note(n, true)
        end
        if not note then
            if not col.held[n] and e.backdrop then
                e.backdrop:free()
            end
            return false
        end
        if not e.note then
            self:page_note_in(e, note)
        end
        if not quiet then
            self:stop_for_jump()
        end
        at = at or { x = n == 0 and 0 or col.opened_x * (self.opened_scale or cv.scale) / cv.scale,
            dy = 0, scale = cv.scale }
        L:anchor(n)
        col.held[n] = e
        local view = Column.note_view(Geometry.Viewport.new(at.x, at.dy, at.scale), self:entry_origin(e), e.k)
        if n == col.active then
            self.view:set(view)
        else
            self:switch_page(e, view)
        end
        if not quiet then
            self:show_jump()
        end
        return true
    end

    -- The Sheet button: from a page to the free sheet, and from the sheet
    -- back to the page it was pressed on (page 1 when it was not), at the
    -- view it had there.
    function Canvas:toggle_sheet()
        local col = self.column
        if not (self:in_column() and self.active) then
            return
        end
        local n = self:middle_page()
        if n == 0 then
            local back = col.back
            if self:jump_to(back and back.n or 1, back) then
                col.back = nil
            end
            return
        end
        local cv = self:column_view()
        local back = { n = n, x = cv.x, dy = cv.y - col.layout:top(n), scale = cv.scale }
        if self:jump_to(0) then
            col.back = back
        end
    end

    -- Paints the screen rect (x, y, w, h) of the column at the active
    -- note's viewport `view`. Returns true when anything painted is not
    -- black.
    function Canvas:render_column(x, y, w, h, view)
        local col, r, bb = self.column, self.renderer, self.canvas_bb
        local L = col.layout
        local cv = self:column_view(view)
        local s = cv.scale
        r:set_clip(x, y, w, h)
        r:fill(bb, x, y, w, h, Renderer.WHITE)
        local colored = false
        local y1, y2 = cv.y + y / s, cv.y + (y + h) / s
        for __, n in ipairs(L:pages_in(y1, y2, col.active)) do
            local e = col.held[n]
            local paper = n == col.active and r.paper or e and e.paper
            if paper and (not r.rough or paper:plain()) then
                local b1, b2 = L:band(n)
                local py1 = max(y, floor((max(b1, y1) - cv.y) * s + 0.5))
                local py2 = min(y + h, floor((min(b2, y2) - cv.y) * s + 0.5))
                if py2 > py1 then
                    r:set_clip(x, py1, w, py2 - py1)
                    paper:draw(bb, Column.note_view(cv, self:entry_origin(e), e.k), x, py1, w, py2 - py1)
                    r:set_clip(x, y, w, h)
                end
            end
            -- The sheet has no document page and no outline.
            if n > 0 then
                if e and e.backdrop:draw(bb, Column.note_view(cv, L:top(n), 1), r) then
                    colored = true
                end
                if not (e and e.backdrop.held) then
                    self:outline_page(n, cv, x, y, w, h)
                end
            end
        end
        -- The ink: that of other layouts, then the passive pages', then
        -- the active one's, each with its own view.
        local images, hidden, paper = r.images, r.hidden, r.paper
        r.paper, r.hidden, r.images = nil, nil, nil
        local order, placed = {}, {}
        for n, e in pairs(col.held) do
            if n ~= col.active and e.note then
                order[#order + 1] = n
            end
            if e.placed then
                placed[#placed + 1] = n
            end
        end
        table.sort(order)
        table.sort(placed)
        for __, n in ipairs(placed) do
            local note = col.held[n].placed
            if r:draw(bb, note, Column.note_view(cv, L:top(n), L.w / note.page.w), x, y, w, h, Renderer.KEEP) then
                colored = true
            end
        end
        for __, n in ipairs(order) do
            local e = col.held[n]
            r.images = e.images
            if r:draw(bb, e.note, Column.note_view(cv, self:entry_origin(e), e.k), x, y, w, h, Renderer.KEEP) then
                colored = true
            end
        end
        r.images, r.hidden = images, hidden
        if r:draw(bb, self.note, view, x, y, w, h, Renderer.KEEP) then
            colored = true
        end
        r.paper = paper
        return colored
    end

    -- A thin black outline at page n's rect, inside the rect being painted:
    -- where a page is while nothing of it is held.
    function Canvas:outline_page(n, cv, x, y, w, h)
        local r, bb = self.renderer, self.canvas_bb
        local px, py, pw, ph = self.column.layout:screen_rect(n, cv)
        local black = r:color("#000000")
        for __, l in ipairs({ { px, py, pw, 1 }, { px, py + ph - 1, pw, 1 }, { px, py, 1, ph }, { px + pw - 1, py, 1, ph } }) do
            local lx, ly, lw, lh = Geometry.rect_clip(l[1], l[2], l[3], l[4], x, y, w, h)
            if lx and lw > 0 and lh > 0 then
                r:fill(bb, lx, ly, lw, lh, black)
            end
        end
    end

    -- Renders the document page nearest the middle of the screen that
    -- waits for a render and shows it, then comes again for the next. A
    -- gesture under way stops it (its end starts it again); while the pen
    -- touches it waits.
    function Canvas:render_next_page()
        local col = self.column
        if not (self.active and self:in_column() and self.canvas_bb) then
            return
        end
        local g = self.gesture
        if g.pan_start or g.zoom_start or g.rough then
            return
        end
        if self.pen.down then
            UIManager:scheduleIn(CanvasColumn.RENDER_WAIT, col.render_fn)
            return
        end
        local L = col.layout
        local cv = self:column_view()
        local middle = cv.y + self.sh / 2 / cv.scale
        local best, gap
        for n, e in pairs(col.held) do
            if e.backdrop and e.backdrop.due then
                local d = abs(L:top(n) + L:height(n) / 2 - middle)
                if not best or d < gap or (d == gap and n < best.n) then
                    best, gap = e, d
                end
            end
        end
        if not best then
            return
        end
        local view = Column.note_view(cv, L:top(best.n), 1)
        if best.backdrop:prepare(self.canvas_bb, view) then
            local rx, ry, rw, rh = self:redraw_rect(best.backdrop:screen_rect(view))
            if rx then
                self:refresh_chrome(rx, ry, rw, rh)
            end
        end
        UIManager:scheduleIn(0, col.render_fn)
    end

    -- Clean was tapped: the pages on screen are drawn sharp now, when the
    -- setting page_text leaves that to it, and what they wait for.
    function Canvas:clean_pages()
        if self.backdrop then
            self.backdrop:prepare(self.canvas_bb, self.view, true)
        end
        if not (self.column and self:in_column()) then
            return
        end
        local cv = self:column_view()
        for n, e in pairs(self.column.held) do
            if e.backdrop then
                e.backdrop:prepare(self.canvas_bb, Column.note_view(cv, self.column.layout:top(n), 1), true)
            end
        end
    end

    -- A change from the hub to the note of a passive page (or the sheet):
    -- applied to the note in memory (Note:apply_remote), which is saved
    -- later as the active one is, and drawn again only where it shows.
    -- Returns true when the message was for a passive page.
    function Canvas:on_remote_page(msg)
        local id = msg.note
        if msg.t == "note" then
            id = type(msg.note) == "table" and type(msg.note.kobodraw) == "table" and msg.note.kobodraw.id
        end
        if id == self.note.id then
            return false
        end
        local note, e = self:page_note(id)
        if not note then
            return false
        end
        local changed, box = note:apply_remote(msg)
        if changed then
            e.autosaver = e.autosaver or self:new_autosaver(note)
            e.autosaver:mark_dirty()
            self:show_page_change(e, box)
        end
        return true
    end

    -- Draws again the part of the screen a change from the hub to a
    -- passive page touched: its box (in that note's units) or, for a
    -- whole note, the page (all of the screen for the sheet, whose ink
    -- may run past it). Nothing when it is off screen or the card screen
    -- shows.
    function Canvas:show_page_change(e, box)
        if not self:in_column() then
            return
        end
        local cv = self:column_view()
        local x, y, w, h
        if box then
            local v = Column.note_view(cv, self:entry_origin(e), e.k)
            local pad = self.renderer:widest(v.scale) + 2
            x, y, w, h = v:box_to_screen_rect(box)
            x, y, w, h = x - pad, y - pad, w + 2 * pad, h + 2 * pad
        elseif e.n ~= 0 then
            x, y, w, h = self.column.layout:screen_rect(e.n, cv)
        else
            x, y, w, h = 0, 0, self.sw, self.sh
        end
        x, y, w, h = self:redraw_rect(x, y, w, h)
        if x then
            self:refresh_changed(x, y, w, h)
        end
    end

    -- A passive page's note is being deleted (NotesBrowser.delete_notes): it
    -- is saved and let go of, and the page shows without it.
    function Canvas:drop_page_note(id)
        local __, e = self:page_note(id)
        if not e then
            return
        end
        if e.autosaver then
            e.autosaver:flush()
        end
        if e.images then
            e.images:free()
        end
        e.note, e.images, e.paper, e.autosaver = nil, nil, nil, nil
        self:show_canvas(false, self:redraw_all(), "ui")
    end

    -- The book's own note, which Rename in a book canvas renames: the
    -- sheet's in memory while held (it holds the latest ink), else read
    -- now, or a new one. nil when it cannot be read or made (the owner is
    -- told).
    function Canvas:book_note()
        local e = self.column.held[0]
        if e and e.note then
            return e.note
        end
        local note, unreadable = self.pages:sheet()
        if unreadable then
            tell(Messages.note_unreadable(unreadable.kind, unreadable.err, unreadable.path))
        end
        return note
    end

    -- The canvas closes, its notes saved: the reader goes to the page in
    -- the middle of the screen and hears of every page that may have
    -- changed, and what is held is let go of.
    function Canvas:close_column()
        local col = self.column
        UIManager:unschedule(col.render_fn)
        local middle = self:shown_page()
        self:note_reaches()
        for n, e in pairs(col.held) do
            if (e.autosaver or n == col.active) and n ~= middle then
                self.pages:left(n)
            end
            if e.backdrop then
                e.backdrop:free()
            end
            if e.images and n ~= col.active then
                e.images:free()
            end
        end
        col.held = { [col.active] = col.held[col.active] }
        self.pages:closed(middle)
    end
end

return CanvasColumn
