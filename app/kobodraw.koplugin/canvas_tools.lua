--[[
Canvas methods of the Select tool, the Delete button, the page pattern
picked in the style panel and the snapping of a stroke to a shape, kept
apart from canvas_widget.lua, which calls them from its pen handling.
install(Canvas) adds them to the canvas class.

The lasso is drawn like live ink, but only into the framebuffer: the
canvas buffer never holds it, so re-rendering the area it covered when the
pen lifts wipes it.

Snapping: while a pen stroke is drawn, the canvas notes where the pen last
came to rest (the first sample more than SNAP_SLOP from the spot before)
and when. One timer runs at a time; when it finds the pen has rested there
for SNAP_TIME, the stroke is handed to snap.lua. A recognised shape takes
the stroke's place on screen as a shape preview, a line keeps following
the pen with its far end, and lifting the pen adds the shape as one
element in one undo step. The freehand stroke is dropped, also on the hub.
]]

local Device = require("device")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local Lasso = require("kobodraw.lasso")
local Paper = require("kobodraw.paper")
local Selection = require("kobodraw.selection")
local Snap = require("kobodraw.snap")
local Style = require("kobodraw.style")

local Screen = Device.screen
local max, min, sqrt = math.max, math.min, math.sqrt

-- Width of the lasso line in screen pixels.
local LASSO_WIDTH = 3
-- Screen pixels the pen moves before the lasso takes its next point.
local LASSO_STEP = 6
-- A lasso whose box is smaller than this both ways, in screen pixels, is a
-- tap: it selects what lies under the pen, or nothing.
local LASSO_TINY = 24

-- Seconds the pen must rest at the end of a stroke before it snaps.
local SNAP_TIME = 0.6
-- How far, in screen pixels, a resting pen may wander and still rest.
local SNAP_SLOP = 10
-- How far, in screen pixels, a stroke must have run before it may snap:
-- three times the hold slop, so a pen held still to select never snaps.
local SNAP_TRAVEL = 60
-- Lines and shapes shorter than this, in screen pixels, never snap.
local SNAP_MIN_SIZE = 40
-- Seconds between redraws of a snapped line that follows the pen.
local SNAP_PREVIEW_INTERVAL = 0.04

local function now_s()
    return time.to_s(time.now())
end

local Tools = {}

-- The drawing order key of the topmost card header element
-- (Selection.header) whose frame holds a canvas point, or nil. A header is
-- opaque to a tap and a resting pen: nothing under it is picked, while
-- what was drawn on it still is.
function Tools:header_key(cx, cy)
    local note = self.note
    local hits = note:elements_in_box({ cx, cy, cx, cy })
    for i = #hits, 1, -1 do
        local el = hits[i]
        if Selection.header(el) and Ink.frame_holds(el, cx, cy, note.measure_text) then
            return note.keys[el]
        end
    end
    return nil
end

-- The topmost element within `reach` canvas units of a canvas point that
-- the pen selects by resting on it (Selection.selectable: drawn, not a
-- picture, not locked), or nil. Nothing under a card header at the point
-- counts (header_key).
function Tools:element_at(cx, cy, reach)
    local note = self.note
    local hits = note:hit_test(cx, cy, reach)
    local floor = #hits > 0 and self:header_key(cx, cy)
    for i = #hits, 1, -1 do
        local el = hits[i]
        if floor and note.keys[el] < floor then
            return nil
        end
        if Selection.selectable(el) then
            return el
        end
    end
    return nil
end

-- The topmost picture at a canvas point that a selection may hold
-- (Selection.picture), or nil; also nil when a card header lies on it
-- there, which no tap goes through. With `reach` (canvas units), a locked
-- element (Selection.locked) within reach of the point counts as well,
-- whichever of the two is on top: a tap that selects (tap_target) picks
-- it, the only way to select a locked element. The eraser held on a
-- picture removes it (canvas_pictures.lua) and never asks for locked
-- elements.
function Tools:picture_at(cx, cy, reach)
    local note = self.note
    local r = reach or 0
    local hits = note:elements_in_box({ cx - r, cy - r, cx + r, cy + r })
    for i = #hits, 1, -1 do
        local el = hits[i]
        if reach and Selection.locked(el) and Ink.element_hit(el, cx, cy, r, note.measure_text, true) then
            return el
        end
        local picture = Selection.picture(el)
        if (picture or Selection.header(el)) and Ink.frame_holds(el, cx, cy, note.measure_text) then
            return picture and el or nil
        end
    end
    return nil
end

-- Starts a lasso at a screen point. Whatever was selected is dropped.
function Tools:lasso_begin(sx, sy)
    self:deselect()
    local cx, cy = self.view:to_canvas(sx, sy)
    self.pen.lasso = {
        xs = { cx }, ys = { cy }, n = 1,
        -- The last point kept, on screen.
        sx = sx, sy = sy,
        -- The screen box the lasso covers.
        x1 = sx, y1 = sy, x2 = sx, y2 = sy,
        top = self:ink_top(), left = self:drawable_left(), right = self:drawable_right(),
        color = self.renderer:color("#000000"),
    }
end

-- Draws the lasso on to a screen point once the pen has moved far enough.
function Tools:lasso_move(sx, sy, now)
    local l = self.pen.lasso
    if not l then
        return
    end
    local dx, dy = sx - l.sx, sy - l.sy
    if dx * dx + dy * dy < LASSO_STEP * LASSO_STEP then
        return
    end
    local r = self.renderer
    r:set_clip(l.left, l.top, l.right - l.left, self.sh - l.top)
    r:segment(Screen.bb, l.sx, l.sy, sx, sy, LASSO_WIDTH, l.color, l.n > 1)
    local half = LASSO_WIDTH
    local rx, ry = max(min(l.sx, sx) - half, l.left), max(min(l.sy, sy) - half, l.top)
    local rw, rh = max(l.sx, sx) + half - rx, max(l.sy, sy) + half - ry
    if rw > 0 and rh > 0 then
        -- The line passes under the toggles and the Done button.
        self:paint_chrome_over(rx, ry, rw, rh, true)
        self:queue_refresh(rx, ry, rw, rh, now)
    end
    local cx, cy = self.view:to_canvas(sx, sy)
    l.n = l.n + 1
    l.xs[l.n], l.ys[l.n] = cx, cy
    l.sx, l.sy = sx, sy
    l.x1, l.y1 = min(l.x1, sx), min(l.y1, sy)
    l.x2, l.y2 = max(l.x2, sx), max(l.y2, sy)
end

-- Forgets the lasso and puts back what it covered on screen. Returns it.
function Tools:lasso_cancel()
    local l = self.pen.lasso
    if not l then
        return nil
    end
    self.pen.lasso = nil
    local pad = LASSO_WIDTH + 2
    self:show_rect(l.x1 - pad, l.y1 - pad, l.x2 - l.x1 + 2 * pad, l.y2 - l.y1 + 2 * pad)
    return l
end

-- What a tap that selects picks at a canvas point: the element there,
-- within `reach` screen pixels, else the picture or locked element, or nil.
function Tools:tap_target(cx, cy, reach)
    local r = reach / self.view.scale
    return self:element_at(cx, cy, r) or self:picture_at(cx, cy, r)
end

-- Ends the lasso when the pen lifts: wipes it and selects what it went
-- around. A tap or a tiny loop selects what lies under the pen
-- (tap_target), or nothing.
function Tools:lasso_end(reach)
    self:flush_refresh(now_s())
    local l = self:lasso_cancel()
    if not l then
        return
    end
    local ids
    if l.x2 - l.x1 < LASSO_TINY and l.y2 - l.y1 < LASSO_TINY then
        local el = self:tap_target(l.xs[1], l.ys[1], reach)
        ids = el and { el.id } or {}
    else
        local view = self.view
        ids = Lasso.pick(self.note, l.xs, l.ys, l.n, function(x, y)
            return self:in_ink_area(view:to_screen(x, y))
        end)
    end
    if #ids > 0 then
        self:select(ids)
    end
end

-- True when Delete may remove the selection: there is one and it is not
-- locked (Selection:is_locked). Delete on the top bar is greyed out
-- otherwise, and the menu leaves it out.
function Tools:selection_deletable()
    return self.selection ~= nil and not self.selection:is_locked()
end

-- Removes the selected elements and the texts inside them as one undo
-- step. A Mac screen picture among them takes Hide screen off the side
-- bar.
function Tools:delete_selection()
    if not self:selection_deletable() or self.pen.down then
        return
    end
    self:remove_selected(self.selection:with_text())
end

-- Drops the selection and removes `doomed`, elements of it, as one undo
-- step (Delete, Remove highlight).
function Tools:remove_selected(doomed)
    if not self.selection or self.pen.down then
        return
    end
    local x, y, w, h = self:selection_area()
    self.selection = nil
    self.renderer:hide(nil)
    self.taps:reset()
    if #doomed > 0 then
        self:sync_effects({ self.note:apply(Ink.change(doomed, {})) })
        self:after_change()
    end
    self:show_rect(x, y, w, h)
    self:selection_changed()
    self:check_background()
end

-- Gives the canvas another page pattern and repaints the whole screen: a
-- book's canvas shows one pattern everywhere, kept with the book
-- (Pages:paper), any other that of its note. No line tells the hub of a
-- pattern, so it gets the note whole.
function Tools:set_paper(kind)
    if self.pages then
        self.pages:set_paper(kind)
    elseif Paper.set(self.note, kind) then
        self:after_change()
        if self.sync then
            self.sync:send_saved(self.note.id)
        end
    else
        return
    end
    self.renderer.paper.kind = kind
    self:full_repaint("partial")
end

-- Snapping.

-- Gets a new pen stroke ready to snap, unless snapping is turned off or
-- write in box mode is on.
function Tools:snap_arm(sx, sy, now)
    local pen = self.pen
    UIManager:unschedule(self.snap_fn)
    pen.snap_pending = false
    pen.snap = nil
    pen.snap_armed = not self.writing and self.settings:get("snap_shapes") == true
    pen.travel = 0
    pen.rest_sx, pen.rest_sy, pen.rest_at = sx, sy, now
end

-- Follows a pen stroke to a new screen point: counts how far it ran and
-- notes where and when the pen last came to rest. Runs for every sample
-- that moved, so it only does arithmetic, and schedules the snap timer
-- once the stroke ran far enough and no timer is waiting yet.
function Tools:snap_watch(sx, sy, now)
    local pen = self.pen
    if not pen.snap_armed then
        return
    end
    local dx, dy = sx - pen.last_sx, sy - pen.last_sy
    pen.travel = pen.travel + sqrt(dx * dx + dy * dy)
    dx, dy = sx - pen.rest_sx, sy - pen.rest_sy
    if dx * dx + dy * dy <= SNAP_SLOP * SNAP_SLOP then
        return
    end
    pen.rest_sx, pen.rest_sy, pen.rest_at = sx, sy, now
    if not pen.snap_pending and pen.travel >= SNAP_TRAVEL then
        pen.snap_pending = true
        UIManager:scheduleIn(SNAP_TIME, self.snap_fn)
    end
end

-- The snap timer: waits on while the pen has not rested long enough,
-- otherwise turns the stroke into the shape it stands for, if any.
function Tools:snap_fire()
    local pen = self.pen
    pen.snap_pending = false
    if not (self.active and pen.down and pen.mode == "draw" and pen.snap_armed) then
        return
    end
    local wait = pen.rest_at + SNAP_TIME - now_s()
    if wait > 0.02 then
        pen.snap_pending = true
        UIManager:scheduleIn(wait, self.snap_fn)
        return
    end
    local pts, scale = self.points, self.view.scale
    local shape = Snap.recognize(pts.xs, pts.ys, pts.count, SNAP_MIN_SIZE / scale, SNAP_SLOP / scale)
    if shape then
        self:snap_to(shape)
    end
end

-- Replaces the stroke being drawn by a shape: the freehand ink leaves the
-- screen and the hub, and the shape shows as a preview until the pen lifts.
function Tools:snap_to(shape)
    local pen, pts = self.pen, self.points
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for i = 1, pts.count do
        local x, y = pts.xs[i], pts.ys[i]
        x1, x2 = min(x1, x), max(x2, x)
        y1, y2 = min(y1, y), max(y2, y)
    end
    local x, y, w, h = self.view:box_to_screen_rect({ x1, y1, x2, y2 })
    local pad = pen.pixel_w + 2
    if self.sync then
        self.sync:stroke_cancel()
    end
    pts:clear()
    local r = self.refresh
    r.x, r.y, r.w, r.h, r.pending = 0, 0, 0, 0, 0
    self:dbgf("kobodraw: stroke snapped to %s", shape.kind)
    pen.mode = "snap"
    pen.snap = shape
    pen.last_redraw = now_s()
    -- The preview wipes the stroke's area as if it were an earlier preview.
    pen.preview_x, pen.preview_y, pen.preview_w, pen.preview_h = x - pad, y - pad, w + 2 * pad, h + 2 * pad
    self:preview_element(self:snap_element(shape, nil))
end

-- A snapped shape as an element in the pen's colour and width and the
-- current style; a preview when `id` is nil.
function Tools:snap_element(s, id)
    local pen, note = self.pen, self.note
    local seed = id and note:next_seed() or 1
    local el
    if s.kind == "line" then
        el = Excalidraw.linear(id or "preview", "line", pen.color_hex, pen.stroke_width,
            s.x1, s.y1, s.x2, s.y2, seed, note:now_ms())
    else
        el = Excalidraw.box(id or "preview", s.kind, pen.color_hex, pen.stroke_width,
            s.x1, s.y1, s.x2, s.y2, seed, note:now_ms())
    end
    return Style.apply(el, self.state.style)
end

-- While the pen stays down after a line snapped, its far end follows the
-- pen; the preview redraws at most every SNAP_PREVIEW_INTERVAL. Closed
-- shapes stay as they were recognised.
function Tools:snap_move(sx, sy, now)
    local pen = self.pen
    local s = pen.snap
    if not s or s.kind ~= "line" or (sx == pen.last_sx and sy == pen.last_sy) then
        return
    end
    s.x2, s.y2 = self.view:to_canvas(sx, sy)
    if now - pen.last_redraw < SNAP_PREVIEW_INTERVAL then
        return
    end
    pen.last_redraw = now
    self:preview_element(self:snap_element(s, nil))
end

-- Adds the snapped shape when the pen lifts. A line pulled back onto its
-- start is dropped.
function Tools:snap_commit()
    local pen = self.pen
    local s = pen.snap
    pen.snap = nil
    if not s then
        return
    end
    local ox, oy, ow, oh = self:take_shape_preview()
    local dx, dy = (s.x2 - s.x1) * self.view.scale, (s.y2 - s.y1) * self.view.scale
    if s.kind == "line" and dx * dx + dy * dy < 9 then
        if ow > 0 then
            self:redraw_rect(ox, oy, ow, oh)
            self:send_fast_refresh(ox, oy, ow, oh)
        end
        return
    end
    self:add_shape(self:snap_element(s, self.note:next_id(s.kind)), ox, oy, ow, oh)
end

function Tools.install(Canvas)
    for name, fn in pairs(Tools) do
        if name ~= "install" then
            Canvas[name] = fn
        end
    end
end

return Tools
