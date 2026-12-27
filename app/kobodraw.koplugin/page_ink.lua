--[[
Pen writes on the page (a test version): with the setting on, the pen
writes straight on the book page KOReader's reader shows, with no canvas
opening. A finger still turns pages and opens menus. The ink goes into
the page's note, the note Draw on this page opens (book.lua), in its
page units, and the reader paints it over the page as it paints any page
note (page_overlay.lua).

Who gets a pen contact. page_notes.lua installs the reader's one stylus
callback and asks PageInk:sample for every pen sample first. A sample is
read by the rules the canvas uses (pen_input.lua, the one place): touch
or hover by the raw pressure, tip or eraser end by the raw tool type, a
finger in KOReader's pen slot is not the pen, and slot.tool is put back
to the pen when no key is held. A contact is decided when it touches
down, and stays the ink's or KOReader's until it lifts (its contact id
is kept, so a lift that never came does not decide the next contact).
It is KOReader's when the pen key that pans in the canvas is held
(PenInput.button_mode), when a dialog or menu lies over the reader (a
toast does not count: the pen writes under it), when the book shows no
page the ink can go on (a flowing book in scroll mode, with two pages or
laid out again, a PDF reflowed; said once, Messages.page_ink_unready),
when the overlay that paints the ink failed, and when it touches down
off every page. Otherwise the ink keeps it from KOReader (the callback
returns true): the tip writes, the eraser end (or the other pen key)
erases. Hover is KOReader's. An error in this code is logged and the
rest of that contact is KOReader's.

Which page. A stroke belongs to the page it starts on
(PagePoint.place_of over PageOverlay.places), in that page note's units
(PagePoint.view, the one formula the overlay paints with).

Live ink. While the pen moves each segment is painted straight into the
screen buffer (Raster, as the canvas paints live ink) in the colour and
width the canvas would use (the current pen settings), and the screen
rect is sent with the canvas's live ink refresh (Canvas.send_live: A2
with the handwriting flag straight to the driver in A2 pen mode, else
KOReader's refresh of the mode chosen), batched by Refresh every N
samples and the refresh interval as in the canvas.

The note. When the pen touches the page, the page's note is held, by
layout and page (PageOverlay.held_key), so notes of two layouts with the
same page number never meet: the note the overlay shows for the page
when it shows one (Overlay:shown_note, no second load), else the stored
one, else a new note that is not on disk yet (the Pages:note of
page_notes.lua, handed in as page_note). A note that cannot be read
leaves the contact to KOReader. When the pen lifts the stroke is put
into that note on the next tick (never in the stylus callback), and the
overlay paints the held note for the page (Overlay:hold), so any repaint
of the reader shows the stroke. A stroke whose note cannot be had then is
kept and tried again, never dropped. An eraser that touched nothing,
and a new note the pen left empty, are let go unchanged and unwritten.
After the clean refresh delay the rect of the strokes is repainted by
the reader (the page and the stored ink; "ui", or a dithered "partial"
for coloured ink), which wipes the live ink. The eraser end erases the
strokes of the page's note it touched, as the canvas's stroke eraser
does, when it lifts.

The pen as a highlighter. With the setting page_pen on "highlight", in a
reader that keeps highlights (Highlights.supported), what the tip draws
shows as it goes like ink, but when it lifts the words it went over become
a KOReader highlight in the pen's colour, as with the canvas's Highlighter
(Highlights.find and save, canvas_highlight.lua): no text under it makes
nothing and says so, the same words again make no second one, and nothing
goes into the note. KOReader draws the highlight and keeps it on its words
in every layout. The eraser end still erases ink only.

Parentheses make a highlight. With the setting paren_highlights on (the
default) a stroke that is a "(" or ")" and finds its partner in the page's
note makes the words between them a KOReader highlight, here as in the
canvas (Highlights.parentheses decides, for both). Only once KOReader has
it the two strokes leave the note, as an erasure (erased). Any other
stroke costs one look at its shape.

Its place in the text. The first stroke of a page of a flowing book also
finds where that page is in the book's text (opts.page_anchor, about 2 ms
here), while the layout it was written in still shows; the first save
writes it with the stroke. So a font size changed right after the pen
lifted leaves no note without its place. Each stroke also gets the word it
was drawn at (FlowingPage.anchor_elements), before it goes into the note,
so the ink can be shown at that word in every layout (word_anchor.lua).
With the debug_log setting on, the time both take is logged.

Saving. Each held note is saved by a Store.Autosaver two seconds after
its last change, never while the pen is near (it waits, as the canvas's
does), then the hub hears of it (SyncClient:send_saved), the overlay
lets go of it and the plugin is told (opts.saved: a flowing book's page
gets its picture, the pages with highlights are brought up to date). Any write of the note from elsewhere (the hub, a picture or
anchor filled in, the pages with highlights) marks a held note stale
(PageOverlay.changed); before saving, the stored note is read again and
this pen's strokes and erasures not saved yet are put into it again.
While the pen writes or is near, or a held note waits, that work in the
background waits (busy, PageNotes.pen_busy). flush() ends a stroke in
progress and saves at once: on a page turn, when the book closes, before
the device sleeps, when the setting is turned off and before a canvas
opens. A save that fails keeps the note held and painted and is tried
again. Such a note is also kept in the plugin's shared state
(shared.unsaved), which outlives the reader: KOReader makes the reader anew
when it laid the book out again, and the next one of the same book holds the
note again (attach), so its ink shows at its words in the new layout too
(PageOverlay). While no pen ink of a reader holds it, retry() saves it, every
RETRY seconds and at every flush.

The palm. A finger gesture while the pen writes, or within
PenInput.FINGER_BLOCK (0.3 s) after it lifted, is dropped before the
reader sees it (PageInk:attach wraps the reader's handleEvent), as the
canvas drops one. A palm that stays down longer than that after the pen
lifted still reaches the reader.

Cost. Without a pen contact nothing runs; the overlay's paint looks at
an empty table of held notes.
]]

local Device = require("device")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local Book = require("kobodraw.book")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageOverlay = require("kobodraw.page_overlay")
local PagePoint = require("kobodraw.page_point")
local PenInput = require("kobodraw.pen_input")
local Protocol = require("kobodraw.protocol")
local Raster = require("kobodraw.raster")
local Renderer = require("kobodraw.render")
local Store = require("kobodraw.store")
local Style = require("kobodraw.style")
local WordAnchor = require("kobodraw.word_anchor")

local ceil, max, min, sqrt = math.ceil, math.max, math.min, math.sqrt

local PageInk = {}
PageInk.__index = PageInk

-- As in the canvas: refreshes go out in rects aligned to this many
-- pixels, and the pen counts as near for saving this long after its last
-- sample.
local ALIGN = 16
local PEN_NEAR = 1
-- Seconds after the last change a held note is saved, and the longest a
-- pen held near may hold off a save.
PageInk.SAVE_DELAY = 2
-- Seconds between two tries to save notes no reader holds any more.
PageInk.RETRY = 30
local STALE_SAVE = 30

local function now_s()
    return time.to_s(time.now())
end

-- The ink of one reader.

--[[
opts:
  plugin       the reader's plugin instance (ui, shared.settings, store, sync)
  page_note(n, layout) the note of page n of that layout (nil for fixed
               pages), stored or new (nil and the owner is told when it
               cannot be read or made)
  page_anchor(n) optional: where page n of the layout shown is in the
               text of a flowing book (Pages:anchor_of)
  saved(n, layout) optional: called after the held note of page n of that
               layout was saved
]]
function PageInk.new(opts)
    local plugin = opts.plugin
    local shared = plugin.shared
    local self = setmetatable({
        plugin = plugin,
        ui = plugin.ui,
        settings = shared.settings,
        store = shared.store,
        page_note = opts.page_note,
        page_anchor = opts.page_anchor,
        saved = opts.saved,
        -- The pen: down, its slot, its mode ("draw" or "erase"), whether a
        -- stroke highlights, the page it writes on, the screen points of the contact.
        -- last_seen: the last sample of a contact the ink took (the
        -- palm); near: the last pen sample of any kind (saving waits).
        pen = { down = false, slot = nil, mode = nil, place = nil, last_seen = -math.huge, near = -math.huge,
            lx = 0, ly = 0, points = Protocol.PointBuffer.new(4096),
            -- The contact id of a contact left to KOReader, and of one
            -- whose stroke was ended early (flush) or failed, whose rest
            -- is dropped: until that contact lifts.
            koreader = nil, ended = nil },
        -- Strokes and erasures that lifted and wait for the next tick.
        finished = {},
        -- The held notes by PageOverlay.held_key: { n, layout, key, note,
        -- ops (what this pen did since the last save), saver, anchor
        -- (the page's place in the text, for a note that has none) }.
        held = {},
        -- The screen rect of ink drawn since the last clean repaint, and
        -- whether coloured ink is in it.
        clean = { x = 0, y = 0, w = 0, h = 0, color = false },
        told = false,
    }, PageInk)
    self.target = Raster.target()
    self.commit_fn = function() self:commit() end
    self.cleanup_fn = function() self:cleanup() end
    return self
end

-- Reads the pen and refresh settings, as the canvas reads them when it
-- opens: at attach, and before every stroke, so a changed setting shows
-- on the next stroke.
function PageInk:read_settings()
    local settings = self.settings
    self.hw = self.hw or Canvas.live_hwtcon(settings)
    if settings:get("koreader_updates") then
        self.hw = nil
    end
    local r = self.refresh or { x = 0, y = 0, w = 0, h = 0, pending = 0, last = 0 }
    Canvas.read_live_settings(r, settings, self.hw)
    self.refresh = r
    self.renderer = self.renderer or Renderer.new{ width_multiplier = settings:get("width_multiplier"),
        pen_multiplier = settings:get("pen_multiplier") }
    self.renderer:set_multipliers(settings:get("width_multiplier"), settings:get("pen_multiplier"))
end

-- Starts: the palm guard on the reader. The stylus callback is
-- page_notes.lua's, which asks sample().
function PageInk:attach()
    self:read_settings()
    PenInput.listen(Device.input)
    local ui = self.ui
    local own = rawget(ui, "handleEvent")
    self.own_handle = own
    local ink = self
    ui.handleEvent = function(widget, ev)
        if ev.handler == "onGesture" and ink:palm() then
            return true
        end
        if own then
            return own(widget, ev)
        end
        return getmetatable(widget).handleEvent(widget, ev)
    end
    self.wrapped = ui.handleEvent
    for __, u in ipairs(PageInk.show_unsaved(self.plugin)) do
        local h = self:hold_note(u.n, u.layout, u.note)
        h.ops, h.anchor, h.told, u.ink = u.ops, u.anchor, true, self
        h.saver:mark_dirty()
    end
end

-- The notes whose save failed so far, by id: { note, ops, n, layout, book,
-- anchor, ink (the PageInk that holds it, nil for none) }.
local function unsaved(shared)
    shared.unsaved = shared.unsaved or {}
    return shared.unsaved
end

-- Lets the overlay of the plugin's reader paint the notes of its book whose
-- save failed so far. They may have changed on disk since: marked stale, they
-- are read again before they are saved. Returns their entries.
function PageInk.show_unsaved(plugin)
    local out = {}
    if next(unsaved(plugin.shared)) == nil then
        return out
    end
    local book, overlay = plugin:open_book(), PageOverlay.of(plugin.ui)
    for __, u in pairs(unsaved(plugin.shared)) do
        if book and Book.match(u.book, book) then
            if overlay then
                overlay:hold(u.n, u.note, u.layout)
                overlay.held[PageOverlay.held_key(u.layout, u.n)].stale = true
            end
            out[#out + 1] = u
        end
    end
    return out
end

local retry_shared

-- True for a note whose save failed and that no reader holds any more.
function PageInk.waits(id)
    return retry_shared ~= nil and retry_shared.unsaved[id] ~= nil
end

local function retry_later()
    PageInk.retry(retry_shared)
end

-- Tries to save the notes whose save failed and which no PageInk holds any
-- more: into the stored note as it is now, or as a new one. What fails again
-- is tried again after RETRY.
function PageInk.retry(shared)
    UIManager:unschedule(retry_later)
    local left = false
    for id, u in pairs(unsaved(shared)) do
        if not u.ink then
            local stored = shared.store:load(id, u.book)
            local note = stored and stored.page and stored or u.note
            PageInk.replay(note, u.ops)
            if u.anchor and not note.page.anchor then
                note.page.anchor = Book.anchor(u.anchor)
            end
            note:touch(os.time())
            if shared.store:save(note) then
                shared.unsaved[id] = nil
                PageOverlay.changed(u.book, u.n)
                PageOverlay.release_all(u.book, u.n, u.layout)
                shared.sync:send_saved(id)
            else
                left = true
            end
        end
    end
    if left then
        retry_shared = shared
        UIManager:scheduleIn(PageInk.RETRY, retry_later)
    end
end

-- Stops: saves what is written and takes the palm guard out. A note that
-- cannot be saved now is left to the next reader or to retry().
function PageInk:detach()
    self:flush()
    for __, h in pairs(self.held) do
        UIManager:unschedule(h.saver.task)
        local u = unsaved(self.plugin.shared)[h.note.id]
        if u then
            u.ink, retry_shared = nil, self.plugin.shared
            UIManager:unschedule(retry_later)
            UIManager:scheduleIn(PageInk.RETRY, retry_later)
        end
    end
    self.held = {}
    UIManager:unschedule(self.commit_fn)
    UIManager:unschedule(self.cleanup_fn)
    local ui = self.ui
    if rawget(ui, "handleEvent") == self.wrapped then
        ui.handleEvent = self.own_handle
    end
    self.wrapped = nil
end

-- True while a finger gesture is the palm: the pen writes or lifted
-- less than PenInput.FINGER_BLOCK ago.
function PageInk:palm()
    local pen = self.pen
    return pen.down or now_s() - pen.last_seen < PenInput.FINGER_BLOCK
end

-- True while the pen writes or is near, or a held note waits to be saved:
-- work on the book's notes in the background waits then
-- (PageNotes.pen_busy). `asked`: the pen being near does not count.
function PageInk:busy(asked)
    local pen = self.pen
    return pen.down or not asked and now_s() - pen.near < PEN_NEAR or next(self.held) ~= nil
end

-- True when the reader is the topmost widget shown, under toasts (the
-- pen writes under a message that goes by itself), so the pen is not
-- meant for a dialog or menu over it.
function PageInk:reader_on_top()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not (w.invisible or Canvas.is_toast(w)) then
            return w == self.ui
        end
    end
    return false
end

-- True when the book shows no page the ink can go on: a flowing book in
-- scroll mode, with two pages or being laid out again
-- (FlowingPage.unready), or a PDF reflowed (its text no longer where the
-- page note's page has it).
function PageInk:unready()
    local ui = self.ui
    if FlowingPage.is(ui.document) then
        return FlowingPage.unready(ui) and true or false
    end
    local c = ui.document.configurable
    return c ~= nil and c.text_wrap == 1
end

-- The page a contact at (sx, sy) writes on, or nil when it is KOReader's:
-- something over the reader, no page shown the ink can go on (said once),
-- the overlay that would paint the ink failed, or off every page.
function PageInk:page_at(sx, sy)
    local ui = self.ui
    if not (ui.document and ui.view and self:reader_on_top()) then
        return nil
    end
    local overlay = PageOverlay.of(ui)
    if not overlay or overlay.failed then
        return nil
    end
    if self:unready() then
        if not self.told then
            self.told = true
            UIManager:nextTick(function()
                UIManager:show(InfoMessage:new{ text = Messages.page_ink_unready(), timeout = 4 })
            end)
        end
        return nil
    end
    self.told = false
    return PagePoint.place_of(PageOverlay.places(ui.view, 0, 0), sx, sy)
end

-- The stylus callback's question, for every pen sample: true when the ink
-- takes it from KOReader. KOReader calls the callback unprotected, so an
-- error is logged and the rest of that contact is KOReader's (once, not
-- for every sample).
function PageInk:sample(input, slot)
    local ok, taken = xpcall(self.handle, debug.traceback, self, input, slot)
    if not ok then
        logger.err("kobodraw: the pen on the page failed:", taken)
        local pen = self.pen
        pen.down, pen.mode, pen.ended = false, nil, nil
        pen.koreader = slot.id ~= nil and slot.id >= 0 and slot.id or nil
        -- The live ink of the stroke given up is wiped by the clean repaint.
        pcall(self.flush_refresh, self, now_s())
        UIManager:scheduleIn(self.refresh.cleanup_delay, self.cleanup_fn)
        return false
    end
    return taken
end

-- Whether `id`, the contact id kept for a decision that lasts until its
-- contact lifts, still names the contact of this sample: false once it
-- lifted or another contact began.
local function same_contact(id, slot, contact)
    return contact and slot.id == id
end

-- Decides a pen sample by the rules the canvas uses (PenInput): a finger
-- in the pen slot is not the pen; touch by the raw pressure (or contact
-- id), eraser by the raw tool type; slot.tool put back to the pen. A
-- contact is decided when it touches down and stays the ink's or
-- KOReader's until it lifts.
function PageInk:handle(input, slot)
    local index = slot.slot or 0
    if PenInput.is_finger(index) then
        return false
    end
    local pen = self.pen
    local by_id = PenInput.by_id(self.settings)
    if not by_id then
        PenInput.watch(slot, index)
    end
    PenInput.repair_tool(slot, index, input)
    local contact = PenInput.touches(slot, index, by_id)
    local now = now_s()
    pen.near = now
    if pen.down then
        if index ~= pen.slot then
            return true
        end
        pen.last_seen = now
        if not contact then
            self:pen_up(now)
            return true
        end
        local sx, sy = self:screen_xy(slot)
        self:pen_move(sx, sy, now)
        return true
    end
    if pen.ended ~= nil then
        if same_contact(pen.ended, slot, contact) then
            return true
        end
        pen.ended = nil
    end
    if pen.koreader ~= nil then
        if same_contact(pen.koreader, slot, contact) then
            return false
        end
        pen.koreader = nil
    end
    if not contact then
        return false
    end
    local sx, sy = self:screen_xy(slot)
    local wanted = PenInput.button_mode(self.settings:get("pan_button"), input, index)
    local place = wanted ~= "pan" and self:page_at(sx, sy)
    -- The page's note is held from the touch on, so a stroke never has
    -- nowhere to go: a note that cannot be read leaves the pen to KOReader.
    local h = place and self:hold(place.page, FlowingPage.layout(self.ui.document))
    if not h then
        pen.koreader = slot.id
        return false
    end
    pen.slot, pen.contact, pen.last_seen = index, slot.id, now
    self:pen_down(h, place, wanted == "erase" and "erase" or "draw", sx, sy, now)
    return true
end

function PageInk:screen_xy(slot)
    local screen = Device.screen
    local sx, sy = Geometry.rotate_touch(slot.x or self.pen.lx, slot.y or self.pen.ly,
        screen:getTouchRotation(), screen:getWidth(), screen:getHeight())
    return sx, sy
end

-- The pen.

-- The pen touched `place` (places), whose page's note `h` is held, in
-- `mode` ("draw" or "erase").
function PageInk:pen_down(h, place, mode, sx, sy, now)
    local pen = self.pen
    UIManager:unschedule(self.cleanup_fn)
    pen.down, pen.mode, pen.place, pen.layout = true, mode, place, h.layout
    pen.points:clear()
    pen.points:push(sx, sy, 0.5)
    pen.lx, pen.ly = sx, sy
    if mode ~= "draw" then
        return
    end
    self:read_settings()
    local settings, r = self.settings, self.refresh
    pen.highlight = settings:get("page_pen") == "highlight" and Highlights.supported(self.ui)
    local page_w = h.note.page.w
    local native_w = PageBackdrop.size(self.ui.document, place.page).w
    local renderer = self.renderer
    pen.color_hex, pen.stroke_width = settings:get("color"), settings:get("width")
    local color = renderer:color(pen.color_hex)
    pen.live_color = r.live_black and renderer:color("#000000") or color
    pen.pixel_w = renderer:pen_width(pen.stroke_width, place.zoom * native_w / page_w)
    local screen = Device.screen
    Raster.bind(self.target, screen.bb, 0, 0, screen:getWidth(), screen:getHeight())
    self:segment(sx, sy, sx, sy, now, false)
end

function PageInk:pen_move(sx, sy, now)
    local pen = self.pen
    if sx == pen.lx and sy == pen.ly then
        local r = self.refresh
        if pen.mode == "draw" and r.pending > 0 and self:refresh_due(now) then
            self:flush_refresh(now)
        end
        return
    end
    pen.points:push(sx, sy, 0.5)
    if pen.mode == "draw" then
        self:segment(pen.lx, pen.ly, sx, sy, now, true)
    end
    pen.lx, pen.ly = sx, sy
end

-- The pen lifted: the stroke or erasure goes into the note on the next
-- tick, the live ink is wiped after the clean refresh delay.
function PageInk:pen_up(now)
    local pen = self.pen
    pen.down = false
    if pen.mode == "draw" then
        self:flush_refresh(now)
    end
    local xs, ys = pen.points:lists()
    local mode = pen.mode == "draw" and pen.highlight and "highlight" or pen.mode
    self.finished[#self.finished + 1] = { mode = mode, place = pen.place, xs = xs, ys = ys,
        color = pen.color_hex, width = pen.stroke_width, layout = pen.layout }
    pen.mode, pen.place, pen.layout = nil, nil, nil
    UIManager:nextTick(self.commit_fn)
end

-- Paints a segment into the screen buffer and queues its refresh.
function PageInk:segment(x1, y1, x2, y2, now, continued)
    local pen = self.pen
    local w = pen.pixel_w
    Raster.segment(self.target, x1, y1, x2, y2, w, Raster.pack(pen.live_color), pen.live_color, continued)
    local half = w / 2 + 1
    local rx, ry = min(x1, x2) - half, min(y1, y2) - half
    self:queue_refresh(rx, ry, max(x1, x2) + half - rx, max(y1, y2) + half - ry, now)
end

function PageInk:refresh_due(now)
    local r = self.refresh
    return r.pending >= r.every or (r.interval > 0 and now - r.last >= r.interval)
end

function PageInk:queue_refresh(x, y, w, h, now)
    local r = self.refresh
    r.x, r.y, r.w, r.h = Geometry.rect_union(r.x, r.y, r.w, r.h, x, y, w, h)
    r.pending = r.pending + 1
    if self:refresh_due(now) then
        self:flush_refresh(now)
    end
end

function PageInk:flush_refresh(now)
    local r = self.refresh
    if r.pending == 0 then
        return
    end
    local screen = Device.screen
    local ax, ay, aw, ah = Geometry.align_rect(r.x, r.y, r.w, r.h, ALIGN, screen:getWidth(), screen:getHeight())
    if ax then
        Canvas.send_live(self.hw, r, ax, ay, aw, ah)
        local c = self.clean
        c.x, c.y, c.w, c.h = Geometry.rect_union(c.x, c.y, c.w, c.h, ax, ay, aw, ah)
    end
    r.x, r.y, r.w, r.h, r.pending, r.last = 0, 0, 0, 0, 0, now
end

-- The note.

-- The held entry of page n of `layout` (nil for fixed pages), holding
-- the page's note from now on: the one the overlay shows, the stored one
-- or a new one. nil when there is none (the owner was told).
function PageInk:hold(n, layout)
    local key = PageOverlay.held_key(layout, n)
    local h = self.held[key]
    if h then
        return h
    end
    local overlay = PageOverlay.of(self.ui)
    local note = overlay and overlay:shown_note(n, layout) or self.page_note(n, layout)
    return note and self:hold_note(n, layout, note) or nil
end

-- Holds `note`, the note of page n of `layout`.
function PageInk:hold_note(n, layout, note)
    local key = PageOverlay.held_key(layout, n)
    local overlay = PageOverlay.of(self.ui)
    local h = { n = n, layout = layout, key = key, note = note, ops = {} }
    local ink = self
    -- The saver writes through save_held, which puts this pen's changes
    -- into the stored note again when it changed on disk meanwhile. A new
    -- note the pen left empty (all erased) is never written: let go.
    h.saver = Store.Autosaver.new{
        store = {
            unwritten = function(_, __)
                local unwritten = ink.store:unwritten(h.note)
                if unwritten then
                    ink:let_go(h)
                end
                return unwritten
            end,
            save = function(_, __) return ink:save_held(h) end,
        },
        note = note,
        delay = PageInk.SAVE_DELAY,
        schedule = function(sec, fn) UIManager:scheduleIn(sec, fn) end,
        unschedule = function(fn) UIManager:unschedule(fn) end,
        busy = function() return ink.pen.down or now_s() - ink.pen.near < PEN_NEAR end,
        down = function() return ink.pen.down end,
        max_age = STALE_SAVE,
    }
    self.held[key] = h
    if overlay then
        overlay:hold(n, note, layout)
    end
    return h
end

-- Puts the strokes and erasures that lifted into their pages' notes,
-- held since the touch (or held again: saved meanwhile). A stroke whose
-- note cannot be had now is kept and tried again after SAVE_DELAY,
-- never dropped.
function PageInk:commit()
    local list = self.finished
    if #list == 0 then
        return
    end
    self.finished = {}
    local left = {}
    for __, f in ipairs(list) do
        local h = self:hold(f.place.page, f.layout)
        if not h then
            if not f.logged then
                f.logged = true
                logger.warn("kobodraw: a stroke on page", f.place.page, "waits for its note")
            end
            left[#left + 1] = f
        elseif f.mode == "draw" then
            self:parentheses(h, f, self:add_stroke(h, f))
        else
            if f.mode == "highlight" then
                self:highlight(h, f)
            else
                self:erase(h, f)
            end
            if #h.ops == 0 and not h.saver.dirty then
                self:let_go(h)
            end
        end
    end
    for __, f in ipairs(left) do
        self.finished[#self.finished + 1] = f
    end
    if left[1] then
        UIManager:scheduleIn(PageInk.SAVE_DELAY, self.commit_fn)
    end
    local c = self.clean
    if c.w > 0 then
        UIManager:unschedule(self.cleanup_fn)
        UIManager:scheduleIn(self.refresh.cleanup_delay, self.cleanup_fn)
    end
end

function PageInk:page_view(h, place)
    local native_w = PageBackdrop.size(self.ui.document, place.page).w
    return PagePoint.view(place, native_w, h.note.page)
end

-- True while the reader shows the layout of the flowing book the held note
-- `h` belongs to, laid out: crengine can say then where its page and its
-- words are.
function PageInk:in_layout(h)
    return h.layout ~= nil and not self:unready() and FlowingPage.layout(self.ui.document) == h.layout
end

-- Finds, while the layout of `h` shows, the word the new element `el` was
-- drawn at, and where the page of `h` is in the book's text, once, for the
-- first save of a note that does not say so. The stroke is kept whatever
-- happens here.
function PageInk:find_places(h, el)
    local t0 = time.now()
    local ok, err = pcall(function()
        if not (h.anchor or h.note.page.anchor) and self.page_anchor then
            h.anchor = self.page_anchor(h.n)
            -- In the note at once: should the save fail, the ink is placed
            -- by it in the next layout.
            h.note.page.anchor = Book.anchor(h.anchor)
        end
        local a = FlowingPage.anchor_elements(self.ui.document, h.note, el)[el]
        if a then
            WordAnchor.fresh(el, a)
        end
    end)
    if not ok then
        logger.warn("kobodraw: the place of a stroke on page", h.n, "in the text was not found:", err)
    end
    if self.settings:get("debug_log") then
        logger.info("kobodraw: finding the word of a stroke took ms", time.to_ms(time.now() - t0))
    end
end

function PageInk:add_stroke(h, f)
    local note = h.note
    local view = self:page_view(h, f.place)
    local xs, ys, ps = {}, {}, {}
    for i = 1, #f.xs do
        xs[i], ys[i] = view:to_canvas(f.xs[i], f.ys[i])
        ps[i] = 0.5
    end
    local el = Excalidraw.freedraw(note:next_id("freedraw"), f.color, f.width, xs, ys, ps,
        note:next_seed(), note:now_ms())
    Style.apply(el, Style.new(self.settings:get("style")))
    if self:in_layout(h) then
        self:find_places(h, el)
    end
    note:apply(Ink.change({}, { el }))
    h.ops[#h.ops + 1] = { add = el }
    if f.color ~= Ink.BLACK then
        self.clean.color = true
    end
    self:changed(h)
    return el
end

-- The stroke `el` that lifted (f) is in the note: when it closes a pair of
-- parentheses around words, those are a KOReader highlight now and the two
-- strokes go.
function PageInk:parentheses(h, f, el)
    if not (self.settings:get("paren_highlights") and Highlights.supported(self.ui))
            or (h.layout and not self:in_layout(h)) then
        return
    end
    local item, __, marks = Highlights.parentheses(self.ui, h.note, el)
    if item then
        h.note:apply(Ink.change(marks, {}))
        self:erased(h, f.place, { marks[1].id, marks[2].id })
        self:highlighted()
    end
end

-- KOReader has a new highlight on the page: it shows with the clean
-- refresh, and the notes of the book get their copy.
function PageInk:highlighted()
    self.clean.color = true
    if self.plugin.highlight_pages then
        self.plugin.highlight_pages:soon()
    end
end

-- Makes the words a stroke went over a KOReader highlight. The page is
-- painted again with the clean refresh, which also wipes the live line.
function PageInk:highlight(h, f)
    local c, place, ui = self.clean, f.place, self.ui
    c.x, c.y, c.w, c.h = Geometry.rect_union(c.x, c.y, c.w, c.h, place.x, place.y, place.w, place.h)
    if h.layout and not self:in_layout(h) then
        UIManager:show(InfoMessage:new{ text = Messages.highlight_relaid(), timeout = 4 })
        return
    end
    local view = self:page_view(h, place)
    local xs, ys = {}, {}
    for i = 1, #f.xs do
        xs[i], ys[i] = view:to_canvas(f.xs[i], f.ys[i])
    end
    local found = Highlights.find(ui, h.note.page, xs, ys, #xs)
    if not (found and found.boxes[1]) then
        UIManager:show(InfoMessage:new{ text = Messages.no_text_to_highlight(), timeout = 3 })
        return
    end
    if Highlights.taken(ui, found.pos0, found.pos1) then
        return
    end
    if Highlights.save(ui, found, Highlights.color_name(f.color)) then
        self:highlighted()
    else
        logger.warn("kobodraw: KOReader did not keep the highlight of a stroke on page", h.n)
        UIManager:show(InfoMessage:new{ text = Messages.highlight_not_kept(), timeout = 4 })
    end
end

-- Erases the strokes of the held note the eraser end touched along its
-- path, as the canvas's stroke eraser does: the eraser radius in screen
-- pixels, in steps of half of it.
function PageInk:erase(h, f)
    local note = h.note
    local view = self:page_view(h, f.place)
    local r = self.settings:get("eraser_radius") / view.scale
    local step = max(1, r / 2)
    local removed = {}
    local px, py
    for i = 1, #f.xs do
        local cx, cy = view:to_canvas(f.xs[i], f.ys[i])
        local n = 1
        if px then
            n = max(1, ceil(sqrt((cx - px) ^ 2 + (cy - py) ^ 2) / step))
        end
        for k = 1, n do
            local ex, ey = cx, cy
            if px then
                ex, ey = px + (cx - px) * k / n, py + (cy - py) * k / n
            end
            local change = note:erase_whole(ex, ey, r)
            if change then
                for __, el in ipairs(change.removed) do
                    removed[#removed + 1] = el.id
                end
            end
        end
        px, py = cx, cy
    end
    if #removed > 0 then
        self:erased(h, f.place, removed)
    end
end

-- The strokes with these ids left the held note: the next save takes them
-- out of the stored one too, and the page where they were (`place`) is
-- painted again with the clean refresh.
function PageInk:erased(h, place, ids)
    h.ops[#h.ops + 1] = { erase = ids }
    local c = self.clean
    c.x, c.y, c.w, c.h = Geometry.rect_union(c.x, c.y, c.w, c.h, place.x, place.y, place.w, place.h)
    self:changed(h)
end

function PageInk:changed(h)
    h.note:touch(os.time())
    h.saver:mark_dirty()
    local overlay = PageOverlay.of(self.ui)
    if overlay then
        overlay:held_changed(h.n, h.layout)
    end
end

-- The reader paints the rect of the strokes again, with the page and the
-- stored ink, which wipes the live ink.
function PageInk:cleanup()
    local c = self.clean
    if c.w <= 0 or self.pen.down then
        return
    end
    local x, y, w, h, color = c.x, c.y, c.w, c.h, c.color
    c.x, c.y, c.w, c.h, c.color = 0, 0, 0, 0, false
    local region = Geom:new{ x = x, y = y, w = w, h = h }
    UIManager:setDirty(self.ui, function()
        if color then
            return "partial", region, true
        end
        return "ui", region
    end)
end

-- Saves the held note `h` (its saver calls this): the stored note read
-- again first when it changed on disk meanwhile (the hub, a picture or
-- anchor filled in, the pages with highlights), with this pen's changes
-- put into it again. A note without its place in the text gets the one
-- its first stroke found. Then the hub hears of it, the overlay lets go
-- and the plugin is told (opts.saved).
function PageInk:save_held(h)
    if self.held[h.key] ~= h then
        return true
    end
    local overlay = PageOverlay.of(self.ui)
    if overlay and overlay:held_stale(h.n, h.layout) then
        local fresh = self.store:load(h.note.id, h.note.book)
        if fresh and fresh.page then
            PageInk.replay(fresh, h.ops)
            fresh:touch(os.time())
            h.note = fresh
            h.saver.note = fresh
            overlay:release(h.n, h.layout)
            overlay:hold(h.n, fresh, h.layout)
        end
    end
    if h.anchor and not h.note.page.anchor then
        h.note.page.anchor = Book.anchor(h.anchor)
    end
    local ok, err = self.store:save(h.note)
    if not ok then
        logger.warn("kobodraw: the page note", h.note.id, "was not saved:", err)
        -- Kept and painted; its saver tries again after its delay.
        h.saver:mark_dirty()
        unsaved(self.plugin.shared)[h.note.id] = { note = h.note, ops = h.ops, n = h.n, layout = h.layout,
            book = h.note.book, anchor = h.anchor, ink = self }
        if not h.told then
            h.told = true
            UIManager:show(InfoMessage:new{ text = Messages.page_ink_not_saved(err) })
        end
        return ok, err
    end
    self:let_go(h)
    self.plugin.shared.sync:send_saved(h.note.id)
    if self.saved then
        self.saved(h.n, h.layout)
    end
    return true
end

-- Stops holding the note `h`: saved, or the pen changed nothing in it.
function PageInk:let_go(h)
    if self.held[h.key] ~= h then
        return
    end
    self.held[h.key] = nil
    unsaved(self.plugin.shared)[h.note.id] = nil
    local overlay = PageOverlay.of(self.ui)
    if overlay then
        overlay:release(h.n, h.layout)
    end
end

-- Puts this pen's changes (ops: { add = element } or { erase = ids })
-- into `note` again, as far as they are not in it: a stroke it lacks is
-- added, a stroke it still has that the pen erased is erased.
function PageInk.replay(note, ops)
    for __, op in ipairs(ops) do
        if op.add then
            if not note.by_id[op.add.id] then
                note:apply(Ink.change({}, { op.add }))
            end
        else
            local gone = {}
            for __, id in ipairs(op.erase) do
                local el = note.by_id[id]
                if el then
                    gone[#gone + 1] = el
                end
            end
            if #gone > 0 then
                note:apply(Ink.change(gone, {}))
            end
        end
    end
end

-- Ends a stroke in progress, puts what lifted into the notes and saves
-- every held note now. True when all are on disk.
function PageInk:flush()
    local pen = self.pen
    if pen.down then
        self:pen_up(now_s())
        pen.ended = pen.contact
    end
    UIManager:unschedule(self.commit_fn)
    self:commit()
    local all = true
    for __, h in pairs(self.held) do
        if h.saver:flush() ~= true then
            all = false
        end
    end
    return all
end

return PageInk
