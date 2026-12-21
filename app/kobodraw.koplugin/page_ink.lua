--[[
Pen writes on the page (a test version): with the setting on, the pen
writes straight on the book page KOReader's reader shows, with no canvas
opening. A finger still turns pages and opens menus. The ink goes into
the page's note, the note Draw on this page opens (book.lua), in its
page units, and the reader paints it over the page as it paints any page
note (page_overlay.lua).

Who gets a pen contact. page_notes.lua installs the reader's one stylus
callback and asks PageInk:sample for every pen sample first. A contact
is decided when it touches down, and stays the ink's or KOReader's until
it lifts. It is KOReader's when the pen key that pans in the canvas is
held (Canvas.pen_button_mode), when a dialog or menu lies over the
reader, when the book shows no page the ink can go on (FlowingPage.
unready: scroll mode, two pages, laid out again; said once,
Messages.page_ink_unready), and when it touches down off every page.
Otherwise the ink keeps it from KOReader (the callback returns true):
the tip writes, the eraser end (or the other pen key) erases. Hover is
KOReader's: on a Kobo, KOReader reports a hovering pen as lifted (input.lua
drops hovering pen events), so a contact here is exactly what its
gesture detector would see.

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

The note. When the pen touches the page, the page's note is held: the
note the overlay shows for the page when it shows one
(Overlay:shown_note, no second load), else the stored one, else a new
note that is not on disk yet (the Pages:note of page_notes.lua, handed
in as page_note). A note that cannot be read leaves the contact to
KOReader, so a stroke never has nowhere to go. When the pen lifts the
stroke is put into that note on the next tick (never in the stylus
callback), and the overlay paints the held note for the page
(Overlay:hold), so any repaint of the reader shows the stroke. An
eraser that touched nothing lets go of the note unchanged. After the clean refresh delay the rect of
the strokes is repainted by the reader (the page and the stored ink;
"ui", or a dithered "partial" for coloured ink), which wipes the live
ink. The eraser end erases the strokes of the page's note it touched, as
the canvas's stroke eraser does, when it lifts.

Saving. Each held note is saved by a Store.Autosaver two seconds after
its last change, never while the pen is near (it waits, as the canvas's
does), then the hub hears of it (SyncClient:send_saved) and the overlay
lets go of it. A change from the hub to a held note marks it stale
(PageOverlay.changed); before saving, the stored note is read again and
this pen's strokes and erasures not saved yet are put into it again.
flush() ends a stroke in progress and saves at once: on a page turn, when
the book closes, before the device sleeps, when the setting is turned
off and before a canvas opens.

The palm. A finger gesture while the pen writes, or within 0.3 s after it
lifted, is dropped before the reader sees it (PageInk:attach wraps the
reader's handleEvent), as the canvas drops one. A palm that stays down
longer than that after the pen lifted still reaches the reader.

Cost. Without a pen contact nothing runs; the overlay's paint looks at
an empty table of held notes.
]]

local Device = require("device")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local FlowingPage = require("kobodraw.flowing_page")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageOverlay = require("kobodraw.page_overlay")
local PagePoint = require("kobodraw.page_point")
local Protocol = require("kobodraw.protocol")
local Raster = require("kobodraw.raster")
local Renderer = require("kobodraw.render")
local Store = require("kobodraw.store")
local Style = require("kobodraw.style")

local ceil, max, min, sqrt = math.ceil, math.max, math.min, math.sqrt

local PageInk = {}
PageInk.__index = PageInk

-- As in the canvas: refreshes go out in rects aligned to this many
-- pixels, a finger gesture this soon after the pen is the palm, and the
-- pen counts as near for saving this long after its last sample.
local ALIGN = 16
PageInk.FINGER_BLOCK = 0.3
local PEN_NEAR = 1
-- Seconds after the last change a held note is saved, and the longest a
-- pen held near may hold off a save.
PageInk.SAVE_DELAY = 2
local STALE_SAVE = 30

local function now_s()
    return time.to_s(time.now())
end

-- The ink of one reader.

--[[
opts:
  plugin       the reader's plugin instance (ui, shared.settings, store, sync)
  page_note(n, layout) the note of page n of that layout (nil for fixed
               pages), stored or new (nil and
               the owner is told when it cannot be read or made)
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
        -- The pen: down, its slot, its mode ("draw" or "erase"), the page
        -- it writes on, the screen points of the contact.
        pen = { down = false, slot = nil, mode = nil, place = nil, last_seen = -math.huge,
            lx = 0, ly = 0, points = Protocol.PointBuffer.new(4096),
            -- The slot of a contact left to KOReader, and of one whose
            -- stroke was ended early (flush) and whose rest is dropped,
            -- until it lifts.
            koreader = nil, ended = nil },
        -- Strokes and erasures that lifted and wait for the next tick.
        finished = {},
        -- The held notes by page: { note, layout, ops (what this pen did
        -- since the last save), saver }.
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
end

-- Stops: saves what is written and takes the palm guard out.
function PageInk:detach()
    self:flush()
    UIManager:unschedule(self.commit_fn)
    UIManager:unschedule(self.cleanup_fn)
    local ui = self.ui
    if rawget(ui, "handleEvent") == self.wrapped then
        ui.handleEvent = self.own_handle
    end
    self.wrapped = nil
end

-- True while a finger gesture is the palm: the pen writes or lifted
-- less than FINGER_BLOCK ago.
function PageInk:palm()
    local pen = self.pen
    return pen.down or now_s() - pen.last_seen < PageInk.FINGER_BLOCK
end

-- True when the reader is the topmost widget shown, so the pen is not
-- meant for a dialog or menu over it.
function PageInk:reader_on_top()
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.invisible then
            return w == self.ui
        end
    end
    return false
end

-- The page a contact at (sx, sy) writes on, or nil when it is KOReader's.
function PageInk:page_at(sx, sy)
    local ui = self.ui
    if not (ui.document and ui.view and self:reader_on_top()) then
        return nil
    end
    if FlowingPage.is(ui.document) and FlowingPage.unready(ui) then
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
-- error is logged, the contact is dropped and the pen is KOReader's.
function PageInk:sample(input, slot)
    local ok, taken = xpcall(self.handle, debug.traceback, self, input, slot)
    if not ok then
        logger.err("kobodraw: the pen on the page failed:", taken)
        local pen = self.pen
        pen.down, pen.mode = false, nil
        return false
    end
    return taken
end

function PageInk:handle(input, slot)
    local pen = self.pen
    local contact = slot.id ~= nil and slot.id ~= -1
    local index = slot.slot
    if pen.down then
        if index ~= pen.slot then
            return true
        end
        local now = now_s()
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
        if index == pen.ended and not contact then
            pen.ended = nil
        end
        return true
    end
    if pen.koreader ~= nil then
        if index == pen.koreader and not contact then
            pen.koreader = nil
        end
        return false
    end
    if not contact then
        return false
    end
    local sx, sy = self:screen_xy(slot)
    local wanted = Canvas.pen_button_mode(self.settings:get("pan_button"), input, slot.tool)
    local place = wanted ~= "pan" and self:page_at(sx, sy)
    if not place then
        pen.koreader = index
        return false
    end
    -- The page's note is held from the touch on, so a stroke never has
    -- nowhere to go: a note that cannot be read leaves the pen to KOReader.
    if not self:hold(place.page, FlowingPage.layout(self.ui.document)) then
        pen.koreader = index
        return false
    end
    local now = now_s()
    pen.slot, pen.last_seen = index, now
    self:pen_down(place, wanted == "erase" and "erase" or "draw", sx, sy, now)
    return true
end

function PageInk:screen_xy(slot)
    local screen = Device.screen
    local sx, sy = Geometry.rotate_touch(slot.x or self.pen.lx, slot.y or self.pen.ly,
        screen:getTouchRotation(), screen:getWidth(), screen:getHeight())
    return sx, sy
end

-- The pen.

function PageInk:pen_down(place, mode, sx, sy, now)
    local pen = self.pen
    UIManager:unschedule(self.cleanup_fn)
    pen.down, pen.mode, pen.place = true, mode, place
    pen.points:clear()
    pen.points:push(sx, sy, 0.5)
    pen.lx, pen.ly = sx, sy
    if mode ~= "draw" then
        return
    end
    self:read_settings()
    local settings, r = self.settings, self.refresh
    local page_w = self.held[place.page].note.page.w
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
    self.finished[#self.finished + 1] = { mode = pen.mode, place = pen.place, xs = xs, ys = ys,
        color = pen.color_hex, width = pen.stroke_width,
        layout = FlowingPage.layout(self.ui.document) }
    pen.mode, pen.place = nil, nil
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

-- The held entry of page n, holding the page's note from now on: the one
-- the overlay shows, the stored one or a new one. nil when there is none
-- (the owner was told).
function PageInk:hold(n, layout)
    local h = self.held[n]
    if h then
        return h
    end
    local overlay = PageOverlay.of(self.ui)
    local shown = overlay and layout == FlowingPage.layout(self.ui.document) and overlay:shown_note(n, layout)
    local note = shown or self.page_note(n, layout)
    if not note then
        return nil
    end
    h = { note = note, layout = layout, ops = {} }
    local ink = self
    -- The saver writes through save_held, which puts this pen's changes
    -- into the stored note again when the hub changed it meanwhile.
    h.saver = Store.Autosaver.new{
        store = {
            unwritten = function(_, __) return ink.store:unwritten(h.note) end,
            save = function(_, __) return ink:save_held(n) end,
        },
        note = note,
        delay = PageInk.SAVE_DELAY,
        schedule = function(sec, fn) UIManager:scheduleIn(sec, fn) end,
        unschedule = function(fn) UIManager:unschedule(fn) end,
        busy = function() return ink.pen.down or now_s() - ink.pen.last_seen < PEN_NEAR end,
        down = function() return ink.pen.down end,
        max_age = STALE_SAVE,
    }
    self.held[n] = h
    if overlay then
        overlay:hold(n, note, layout)
    end
    return h
end

-- Puts the strokes and erasures that lifted into their pages' notes,
-- held since the touch. A stroke whose page's note was saved meanwhile,
-- or whose layout is not the held note's (the font changed meanwhile),
-- holds its page's note of its own layout, the other one saved first.
function PageInk:commit()
    local list = self.finished
    if #list == 0 then
        return
    end
    self.finished = {}
    for __, f in ipairs(list) do
        local n = f.place.page
        local h = self.held[n]
        if h and h.layout ~= f.layout then
            h.saver:flush()
            h = self.held[n]
        end
        if not (h and h.layout == f.layout) then
            h = not h and self:hold(n, f.layout)
        end
        if not h then
            logger.warn("kobodraw: a stroke on page", n, "has no note to go into")
        elseif f.mode == "draw" then
            self:add_stroke(h, f)
        else
            self:erase(h, f)
            if #h.ops == 0 then
                self:let_go(n)
            end
        end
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
    note:apply(Ink.change({}, { el }))
    h.ops[#h.ops + 1] = { add = el }
    if f.color ~= Ink.BLACK then
        self.clean.color = true
    end
    self:changed(h, f.place.page)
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
    if #removed == 0 then
        return
    end
    h.ops[#h.ops + 1] = { erase = removed }
    -- The page where the strokes were is painted again with the clean
    -- refresh.
    local c = self.clean
    local place = f.place
    c.x, c.y, c.w, c.h = Geometry.rect_union(c.x, c.y, c.w, c.h, place.x, place.y, place.w, place.h)
    self:changed(h, place.page)
end

function PageInk:changed(h, n)
    h.note:touch(os.time())
    h.saver:mark_dirty()
    local overlay = PageOverlay.of(self.ui)
    if overlay then
        overlay:held_changed(n)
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

-- Saves the held note of page n (its saver calls this): the stored note
-- read again first when the hub changed it, with this pen's changes put
-- into it again. Then the hub hears of it and the overlay lets go.
function PageInk:save_held(n)
    local h = self.held[n]
    if not h then
        return true
    end
    local overlay = PageOverlay.of(self.ui)
    if overlay and overlay:held_stale(n) then
        local fresh = self.store:load(h.note.id)
        if fresh and fresh.page then
            PageInk.replay(fresh, h.ops)
            h.note = fresh
            overlay:release(n)
            overlay:hold(n, fresh, h.layout)
        end
    end
    local ok, err = self.store:save(h.note)
    if not ok then
        logger.warn("kobodraw: the page note", h.note.id, "was not saved:", err)
        -- Kept and painted; its saver tries again after its delay.
        h.saver:mark_dirty()
        if not h.told then
            h.told = true
            UIManager:show(InfoMessage:new{ text = Messages.page_ink_not_saved(err) })
        end
        return ok, err
    end
    self:let_go(n)
    self.plugin.shared.sync:send_saved(h.note.id)
    return true
end

-- Stops holding page n's note: saved, or the pen changed nothing in it.
function PageInk:let_go(n)
    self.held[n] = nil
    local overlay = PageOverlay.of(self.ui)
    if overlay then
        overlay:release(n)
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
        pen.ended = pen.slot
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
