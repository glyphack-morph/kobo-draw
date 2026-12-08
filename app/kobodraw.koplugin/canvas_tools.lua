--[[
Canvas methods of the Select tool, the Delete button and the page pattern
picked in the style panel, kept apart from
canvas_widget.lua, which calls them from its pen handling. install(Canvas)
adds them to the canvas class.

The lasso is drawn like live ink, but only into the framebuffer: the
canvas buffer never holds it, so re-rendering the area it covered when the
pen lifts wipes it.
]]

local Device = require("device")
local time = require("ui/time")

local Ink = require("kobodraw.ink")
local Lasso = require("kobodraw.lasso")
local Paper = require("kobodraw.paper")
local Selection = require("kobodraw.selection")

local Screen = Device.screen
local max, min = math.max, math.min

-- Width of the lasso line in screen pixels.
local LASSO_WIDTH = 3
-- Screen pixels the pen moves before the lasso takes its next point.
local LASSO_STEP = 6
-- A lasso whose box is smaller than this both ways, in screen pixels, is a
-- tap: it selects what lies under the pen, or nothing.
local LASSO_TINY = 24

local Tools = {}

-- The topmost element that is not locked within `reach` canvas units of a
-- canvas point, or nil.
function Tools:element_at(cx, cy, reach)
    local hits = self.note:hit_test(cx, cy, reach)
    for i = #hits, 1, -1 do
        if Selection.selectable(hits[i]) then
            return hits[i]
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
        top = self:drawable_top(), left = self:drawable_left(),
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
    r:set_clip(l.left, l.top, self.sw - l.left, self.sh - l.top)
    r:segment(Screen.bb, l.sx, l.sy, sx, sy, LASSO_WIDTH, l.color, l.n > 1)
    local half = LASSO_WIDTH
    local rx, ry = max(min(l.sx, sx) - half, l.left), max(min(l.sy, sy) - half, l.top)
    local rw, rh = max(l.sx, sx) + half - rx, max(l.sy, sy) + half - ry
    if rw > 0 and rh > 0 then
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

-- Ends the lasso when the pen lifts: wipes it and selects what it went
-- around. A tap or a tiny loop selects the element under the pen, within
-- `reach` screen pixels, or nothing.
function Tools:lasso_end(reach)
    self:flush_refresh(time.to_s(time.now()))
    local l = self:lasso_cancel()
    if not l then
        return
    end
    local ids
    if l.x2 - l.x1 < LASSO_TINY and l.y2 - l.y1 < LASSO_TINY then
        local el = self:element_at(l.xs[1], l.ys[1], reach / self.view.scale)
        ids = el and { el.id } or {}
    else
        ids = Lasso.pick(self.note, l.xs, l.ys, l.n)
    end
    if #ids > 0 then
        self:select(ids)
    end
end

-- Removes the selected elements and the texts inside them as one undo
-- step.
function Tools:delete_selection()
    local sel = self.selection
    if not sel or self.pen.down then
        return
    end
    local doomed = sel:with_text()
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
end

-- Gives the note another page pattern and repaints the whole screen.
function Tools:set_paper(kind)
    if not Paper.set(self.note, kind) then
        return
    end
    self.renderer.paper.kind = kind
    self.autosaver:mark_dirty()
    self:full_repaint("partial")
end

function Tools.install(Canvas)
    for name, fn in pairs(Tools) do
        if name ~= "install" then
            Canvas[name] = fn
        end
    end
end

return Tools
