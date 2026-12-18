--[[
Pure parts of write in box mode: a selected rectangle, diamond or ellipse
is zoomed to fill the screen, the pen writes into it at normal hand size,
and every stroke joins the box's group. This module decides the screen area
the box is fitted into, the stored width of a stroke written while zoomed,
how far the box grows when ink ends up outside it, and when two pen taps
make a double tap.
]]

local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")

local abs, ceil, floor, max, min, sqrt = math.abs, math.ceil, math.floor, math.max, math.min, math.sqrt
local round = Geometry.round

local WriteBox = {}

-- Screen pixels left free around the box when it is zoomed to fill the
-- screen.
WriteBox.MARGIN = 24
-- Canvas units kept between the ink and the outline when the box grows.
WriteBox.PAD = 8
-- The thinnest and the thickest stroke width written in the mode. The
-- thinnest is the thinnest pen at the highest zoom; the thickest is
-- Excalidraw's own thickest width.
WriteBox.MIN_WIDTH = 0.1
WriteBox.MAX_WIDTH = 4
-- A pen contact shorter than this that did not move is a tap, in seconds.
WriteBox.TAP_TIME = 0.4
-- The longest pause between the lift of the first tap and the touch of
-- the second, in seconds, and how far apart the two may land, in screen
-- pixels (about 3.4 mm).
WriteBox.DOUBLE_TAP_GAP = 0.4
WriteBox.DOUBLE_TAP_SLOP = 40

-- The stroke width to store for ink written with pen width `width` at zoom
-- `scale`, so it shows as wide while zoomed as the pen does at zoom 1. On
-- screen a width takes width times scale times the pen width multiplier
-- pixels, so the stored width is the pen width divided by the zoom.
function WriteBox.stroke_width(width, scale)
    local w = round(width / max(scale, 1e-6), 2)
    return max(WriteBox.MIN_WIDTH, min(WriteBox.MAX_WIDTH, w))
end

-- The screen area x, y, w, h the box is fitted into: under the top inset
-- and the strip that holds the Done button, beside the side bar's inset,
-- or beside the toggle column `toggle_w` when the side bar is closed. They
-- are on the left, or on the right with `bars_right`.
function WriteBox.fit_area(sw, sh, top_inset, side_inset, toggle_w, done_strip, bars_right)
    local side = max(side_inset, toggle_w)
    local top = top_inset + done_strip
    return bars_right and 0 or side, top, max(1, sw - side), max(1, sh - top)
end

-- Points around the ink of the elements as it shows, as flat lists xs, ys
-- and the reach of each point (half its stroke width): the samples of
-- strokes, lines and arrows, turned with them, and the corners of the box
-- around anything else (Ink.turned_frame).
function WriteBox.ink_points(elements, measure_text)
    local xs, ys, rs, n = {}, {}, {}, 0
    local function add(x, y, r)
        n = n + 1
        xs[n], ys[n], rs[n] = x, y, r
    end
    for __, el in ipairs(elements) do
        local r = (tonumber(el.strokeWidth) or 0) / 2
        if type(el.points) == "table" and #el.points > 0 then
            local a = Ink.angle(el)
            local px, py
            if a then
                px, py = Ink.pivot(el, Ink.element_frame(el, measure_text))
            end
            for __, p in ipairs(el.points) do
                local x, y = el.x + p[1], el.y + p[2]
                if a then
                    x, y = Geometry.rotate(x, y, px, py, a)
                end
                add(x, y, r)
            end
        else
            local f = Ink.turned_frame(el, measure_text)
            add(f[1], f[2], r)
            add(f[3], f[2], r)
            add(f[1], f[4], r)
            add(f[3], f[4], r)
        end
    end
    return { xs = xs, ys = ys, rs = rs, n = n }
end

-- How far a point lies out from the middle of a shape that fills the box
-- {x1, y1, x2, y2}: 1 on the outline, below 1 inside.
local NORMS = {
    rectangle = function(u, v) return max(abs(u), abs(v)) end,
    diamond = function(u, v) return abs(u) + abs(v) end,
    ellipse = function(u, v) return sqrt(u * u + v * v) end,
}

local DIAGONAL = sqrt(0.5)
-- Directions the reach of a point is checked in.
local OFFSETS = {
    { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
    { DIAGONAL, DIAGONAL }, { DIAGONAL, -DIAGONAL }, { -DIAGONAL, DIAGONAL }, { -DIAGONAL, -DIAGONAL },
}

-- Calls fn(x, y) for each point and for each point moved by its reach plus
-- `extra` in the eight directions.
local function each_reach(points, extra, fn)
    for i = 1, points.n do
        local x, y, r = points.xs[i], points.ys[i], points.rs[i] + extra
        fn(x, y)
        if r > 0 then
            for __, o in ipairs(OFFSETS) do
                fn(x + o[1] * r, y + o[2] * r)
            end
        end
    end
end

-- The largest norm of the points with their reach plus `extra` in the
-- shape that fills box.
local function largest_norm(norm, box, points, extra)
    local cx, cy = (box[1] + box[3]) / 2, (box[2] + box[4]) / 2
    local hw, hh = max((box[3] - box[1]) / 2, 1e-6), max((box[4] - box[2]) / 2, 1e-6)
    local most = 0
    each_reach(points, extra, function(x, y)
        most = max(most, norm((x - cx) / hw, (y - cy) / hh))
    end)
    return most
end

-- The box {x1, y1, x2, y2} a rectangle, diamond or ellipse filling `frame`
-- must grow to so that `points` (see ink_points) lie inside it with `pad`
-- to spare, or nil when the ink already lies inside it. Each side moves out
-- only as far as the ink needs; a diamond or an ellipse then grows evenly
-- around its middle until its outline clears the ink. A box never shrinks.
function WriteBox.grown_frame(shape_type, frame, points, pad)
    local norm = NORMS[shape_type] or NORMS.rectangle
    if points.n == 0 or largest_norm(norm, frame, points, 0) <= 1 + 1e-9 then
        return nil
    end
    local box = { frame[1], frame[2], frame[3], frame[4] }
    each_reach(points, pad, function(x, y)
        box[1], box[2] = min(box[1], x), min(box[2], y)
        box[3], box[4] = max(box[3], x), max(box[4], y)
    end)
    local k = largest_norm(norm, box, points, pad)
    if k > 1 then
        local cx, cy = (box[1] + box[3]) / 2, (box[2] + box[4]) / 2
        local hw, hh = (box[3] - box[1]) / 2 * k, (box[4] - box[2]) / 2 * k
        box = { cx - hw, cy - hh, cx + hw, cy + hh }
    end
    return {
        floor(box[1] * 100) / 100, floor(box[2] * 100) / 100,
        ceil(box[3] * 100) / 100, ceil(box[4] * 100) / 100,
    }
end

-- The box of write in box mode grown so that the ink elements lie inside
-- it with PAD to spare (grown_frame), as a newer copy of it, or nil when
-- the ink lies inside already. A box turned on the computer grows in its
-- own frame: the ink is turned back with it first, and the grown box
-- keeps the angle and shows its unchanged sides where they were
-- (Ink.keep_turned_place).
function WriteBox.grown(box, ink, measure_text, now_ms)
    local frame = Ink.element_frame(box, measure_text)
    local points = WriteBox.ink_points(ink, measure_text)
    if Ink.angle(box) then
        local xs, ys = points.xs, points.ys
        for i = 1, points.n do
            xs[i], ys[i] = Ink.to_local(box, xs[i], ys[i], frame)
        end
    end
    local f = WriteBox.grown_frame(box.type, frame, points, WriteBox.PAD)
    if not f then
        return nil
    end
    local grown = Excalidraw.revised(box, now_ms)
    grown.x, grown.y = f[1], f[2]
    grown.width = round(f[3] - f[1], 2)
    grown.height = round(f[4] - f[2], 2)
    return Ink.keep_turned_place(grown, box, measure_text)
end

--[[
DoubleTap tells two quick pen taps on the same spot from a single tap, a
long touch or a drag.
]]
local DoubleTap = {}
DoubleTap.__index = DoubleTap
WriteBox.DoubleTap = DoubleTap

function DoubleTap.new()
    return setmetatable({ last = nil }, DoubleTap)
end

-- Forgets the tap before, so the next tap starts over.
function DoubleTap:reset()
    self.last = nil
end

-- Counts a pen contact that went down at screen point (x, y) at time
-- `down_t` and lifted at `up_t`, in seconds; `moved` says it travelled.
-- Returns true when it is the second tap of a double tap.
function DoubleTap:contact(x, y, down_t, up_t, moved)
    if moved or up_t - down_t > WriteBox.TAP_TIME then
        self.last = nil
        return false
    end
    local last = self.last
    if last and down_t - last.up_t <= WriteBox.DOUBLE_TAP_GAP
        and abs(x - last.x) <= WriteBox.DOUBLE_TAP_SLOP and abs(y - last.y) <= WriteBox.DOUBLE_TAP_SLOP then
        self.last = nil
        return true
    end
    self.last = { x = x, y = y, up_t = up_t }
    return false
end

return WriteBox
