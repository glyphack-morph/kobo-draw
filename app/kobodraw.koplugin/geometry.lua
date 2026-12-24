--[[
Pure geometry helpers: viewport math, rectangles, distances, rasterising
segments into square stamps, and touch rotation. No KOReader requires.

Boxes are tables {x1, y1, x2, y2} in canvas units with x1 <= x2, y1 <= y2.
]]

local floor, ceil, sqrt, max, min = math.floor, math.ceil, math.sqrt, math.max, math.min
local cos, sin = math.cos, math.sin

local Geometry = {}

Geometry.MIN_SCALE = 0.1
Geometry.MAX_SCALE = 10

-- Viewport: the canvas point shown at the top left of the screen and the zoom.
local Viewport = {}
Viewport.__index = Viewport
Geometry.Viewport = Viewport

function Viewport.new(x, y, scale)
    return setmetatable({ x = x or 0, y = y or 0, scale = scale or 1 }, Viewport)
end

function Viewport:copy()
    return Viewport.new(self.x, self.y, self.scale)
end

function Viewport:set(other)
    self.x, self.y, self.scale = other.x, other.y, other.scale
end

-- Excalidraw's terms: a scene point p shows at (p + scroll) * zoom, so the
-- top left canvas point is (-scrollX, -scrollY).
function Viewport.from_scroll(scroll_x, scroll_y, zoom)
    return Viewport.new(-(tonumber(scroll_x) or 0), -(tonumber(scroll_y) or 0), tonumber(zoom) or 1)
end

function Viewport:scroll()
    return -self.x, -self.y, self.scale
end

function Viewport:to_canvas(sx, sy)
    return self.x + sx / self.scale, self.y + sy / self.scale
end

function Viewport:to_screen(cx, cy)
    return (cx - self.x) * self.scale, (cy - self.y) * self.scale
end

-- Canvas box visible on a screen rect (x, y, w, h).
function Viewport:screen_rect_to_box(x, y, w, h)
    local x1, y1 = self:to_canvas(x, y)
    local x2, y2 = self:to_canvas(x + w, y + h)
    return { x1, y1, x2, y2 }
end

-- Screen rect (x, y, w, h) covering a canvas box.
function Viewport:box_to_screen_rect(box)
    local x1, y1 = self:to_screen(box[1], box[2])
    local x2, y2 = self:to_screen(box[3], box[4])
    return x1, y1, x2 - x1, y2 - y1
end

local function clamp_scale(scale)
    return max(Geometry.MIN_SCALE, min(Geometry.MAX_SCALE, scale))
end
Geometry.clamp_scale = clamp_scale

-- Moves the view by a screen distance, so content follows the finger.
function Viewport:pan_screen(dx, dy)
    self.x = self.x - dx / self.scale
    self.y = self.y - dy / self.scale
end

-- Changes the zoom while keeping the canvas point under (sx, sy) in place.
function Viewport:zoom_at(sx, sy, factor)
    self:zoom_to(sx, sy, self.scale * factor)
end

-- Sets the zoom to `scale` (within MIN_SCALE and MAX_SCALE), the canvas
-- point under the screen point (sx, sy) staying there.
function Viewport:zoom_to(sx, sy, scale)
    local cx, cy = self:to_canvas(sx, sy)
    self.scale = clamp_scale(scale)
    self.x = cx - sx / self.scale
    self.y = cy - sy / self.scale
end

-- Sets this view to `start` zoomed by `ratio`, with the canvas point that
-- was under (sx0, sy0) in `start` now shown at (sx1, sy1).
function Viewport:pinch_from(start, sx0, sy0, sx1, sy1, ratio)
    local cx, cy = start:to_canvas(sx0, sy0)
    self.scale = clamp_scale(start.scale * ratio)
    self.x = cx - sx1 / self.scale
    self.y = cy - sy1 / self.scale
end

-- Fits a canvas box into a screen area (left, top, width, height) with a margin.
function Viewport:fit(box, left, top, width, height, margin)
    if not box then
        return
    end
    margin = margin or 0
    local bw = max(box[3] - box[1], 1)
    local bh = max(box[4] - box[2], 1)
    local aw = max(width - 2 * margin, 1)
    local ah = max(height - 2 * margin, 1)
    self.scale = clamp_scale(min(aw / bw, ah / bh))
    local cx = (box[1] + box[3]) / 2
    local cy = (box[2] + box[4]) / 2
    local sx = left + width / 2
    local sy = top + height / 2
    self.x = cx - sx / self.scale
    self.y = cy - sy / self.scale
end

-- Box helpers.

function Geometry.box_union(a, b)
    if not a then
        return b and { b[1], b[2], b[3], b[4] } or nil
    end
    if not b then
        return { a[1], a[2], a[3], a[4] }
    end
    return { min(a[1], b[1]), min(a[2], b[2]), max(a[3], b[3]), max(a[4], b[4]) }
end

function Geometry.box_intersects(a, b)
    return a[1] <= b[3] and b[1] <= a[3] and a[2] <= b[4] and b[2] <= a[4]
end

function Geometry.box_expand(a, d)
    return { a[1] - d, a[2] - d, a[3] + d, a[4] + d }
end

function Geometry.box_contains_point(a, x, y)
    return x >= a[1] and x <= a[3] and y >= a[2] and y <= a[4]
end

-- Rect helpers on plain numbers (x, y, w, h), used where tables would be waste.

-- Grows a rect outward to multiples of `align` and clamps it to the screen.
-- Returns nil when nothing of it is on screen.
function Geometry.align_rect(x, y, w, h, align, max_w, max_h)
    local x1 = floor(x / align) * align
    local y1 = floor(y / align) * align
    local x2 = ceil((x + w) / align) * align
    local y2 = ceil((y + h) / align) * align
    if x1 < 0 then x1 = 0 end
    if y1 < 0 then y1 = 0 end
    if x2 > max_w then x2 = max_w end
    if y2 > max_h then y2 = max_h end
    if x2 <= x1 or y2 <= y1 then
        return nil
    end
    return x1, y1, x2 - x1, y2 - y1
end

-- Union of two rects given as numbers; a rect with w <= 0 counts as empty.
function Geometry.rect_union(ax, ay, aw, ah, bx, by, bw, bh)
    if aw <= 0 or ah <= 0 then
        return bx, by, bw, bh
    end
    if bw <= 0 or bh <= 0 then
        return ax, ay, aw, ah
    end
    local x1, y1 = min(ax, bx), min(ay, by)
    local x2, y2 = max(ax + aw, bx + bw), max(ay + ah, by + bh)
    return x1, y1, x2 - x1, y2 - y1
end

-- Intersection of two rects, or nil when they do not overlap.
function Geometry.rect_clip(ax, ay, aw, ah, bx, by, bw, bh)
    local x1, y1 = max(ax, bx), max(ay, by)
    local x2, y2 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    if x2 <= x1 or y2 <= y1 then
        return nil
    end
    return x1, y1, x2 - x1, y2 - y1
end

-- Distances.

function Geometry.dist_sq_point_segment(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local len_sq = dx * dx + dy * dy
    local t = 0
    if len_sq > 0 then
        t = ((px - ax) * dx + (py - ay) * dy) / len_sq
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local qx, qy = ax + t * dx - px, ay + t * dy - py
    return qx * qx + qy * qy
end

-- True when the segment (ax, ay) to (bx, by) has a part in the box x1..x2,
-- y1..y2: what is left of it between the box's sides, first across, then
-- down.
function Geometry.segment_in_box(ax, ay, bx, by, x1, y1, x2, y2)
    local from, to = 0, 1
    local function cut(at, d, low, high)
        if d == 0 then
            return at >= low and at <= high
        end
        local t1, t2 = (low - at) / d, (high - at) / d
        from, to = max(from, min(t1, t2)), min(to, max(t1, t2))
        return from <= to
    end
    return cut(ax, bx - ax, x1, x2) and cut(ay, by - ay, y1, y2)
end

-- Writes the top left corners of the square stamps covering the segment
-- (x1, y1) to (x2, y2) into `out` as x, y pairs and returns the stamp count.
-- Stamps are half a width apart, so neighbours overlap, and the last one
-- sits exactly on the end point. With `continued` the start point counts as
-- painted already and gets no stamp, which is how the segments of one
-- polyline chain without painting each joint twice. `out` is reused by the
-- caller, so this allocates nothing.
function Geometry.segment_stamps(x1, y1, x2, y2, width, out, continued)
    local half = floor(width / 2)
    local sx, sy = floor(x1) - half, floor(y1) - half
    local ex, ey = floor(x2) - half, floor(y2) - half
    local n = 0
    if not continued then
        out[1], out[2] = sx, sy
        n = 1
    end
    if ex == sx and ey == sy then
        return n
    end
    local dx, dy = x2 - x1, y2 - y1
    local step = width > 2 and width / 2 or 1
    local steps = ceil(sqrt(dx * dx + dy * dy) / step)
    for i = 1, steps - 1 do
        local t = i / steps
        out[2 * n + 1] = floor(x1 + dx * t) - half
        out[2 * n + 2] = floor(y1 + dy * t) - half
        n = n + 1
    end
    out[2 * n + 1], out[2 * n + 2] = ex, ey
    return n + 1
end

-- Corners of a diamond inscribed in the box (x, y, w, h) as a flat list
-- x1, y1, x2, y2, ... closing on the first point.
function Geometry.diamond_points(x, y, w, h)
    local cx, cy = x + w / 2, y + h / 2
    return { cx, y, x + w, cy, cx, y + h, x, cy, cx, y }
end

-- Points of an ellipse inscribed in the box (x, y, w, h) as a flat list
-- x1, y1, x2, y2, ... closing on the first point, and its length. With
-- `out` the points go into that list (entries past them are cleared),
-- else into a new one.
function Geometry.ellipse_points(x, y, w, h, segments, out)
    local cx, cy = x + w / 2, y + h / 2
    local rx, ry = w / 2, h / 2
    segments = segments or max(24, min(180, ceil((rx + ry) / 4)))
    local pts = out or {}
    for i = 0, segments do
        local a = 2 * math.pi * i / segments
        pts[2 * i + 1] = cx + rx * math.cos(a)
        pts[2 * i + 2] = cy + ry * math.sin(a)
    end
    local n = 2 * segments + 2
    for i = n + 1, #pts do
        pts[i] = nil
    end
    return pts, n
end

-- Cuts the polyline x1, y1, x2, y2, ... into dashes that are `on` long
-- with gaps that are `off` long, measured along the line. Returns the
-- dashes as a flat list ax, ay, bx, by, ... A dash that passes a corner
-- comes back as one piece per side.
function Geometry.dashes(flat, on, off)
    local out, n = {}, 0
    local drawing, left = true, on
    for i = 1, #flat - 3, 2 do
        local x1, y1 = flat[i], flat[i + 1]
        local dx, dy = flat[i + 2] - x1, flat[i + 3] - y1
        local len = sqrt(dx * dx + dy * dy)
        local at = 0
        while len - at > 1e-9 do
            local step = min(left, len - at)
            if drawing then
                local t1, t2 = at / len, (at + step) / len
                out[n + 1], out[n + 2] = x1 + dx * t1, y1 + dy * t1
                out[n + 3], out[n + 4] = x1 + dx * t2, y1 + dy * t2
                n = n + 4
            end
            at = at + step
            left = left - step
            if left <= 1e-9 then
                drawing = not drawing
                left = drawing and on or off
            end
        end
    end
    return out
end

-- The horizontal span of a diamond or ellipse inside the box (x, y, w, h)
-- at height py: its left end and its length, or nil outside the shape.
function Geometry.shape_span(shape, x, y, w, h, py)
    if w <= 0 or h <= 0 then
        return nil
    end
    local k = (py - (y + h / 2)) / (h / 2)
    if k < -1 or k > 1 then
        return nil
    end
    local half
    if shape == "ellipse" then
        half = w / 2 * sqrt(1 - k * k)
    else
        half = w / 2 * (1 - math.abs(k))
    end
    return x + w / 2 - half, 2 * half
end

-- The two wing tips of an arrow head at (x2, y2) pointing away from (x1, y1).
function Geometry.arrow_head(x1, y1, x2, y2, length, spread)
    spread = spread or math.rad(28)
    local angle = math.atan2(y2 - y1, x2 - x1)
    local a1, a2 = angle + math.pi - spread, angle + math.pi + spread
    return x2 + length * math.cos(a1), y2 + length * math.sin(a1),
           x2 + length * math.cos(a2), y2 + length * math.sin(a2)
end

-- Distance from a point to the outline of the box (x, y, w, h).
function Geometry.dist_sq_point_rect_outline(px, py, x, y, w, h)
    local d = Geometry.dist_sq_point_segment(px, py, x, y, x + w, y)
    d = min(d, Geometry.dist_sq_point_segment(px, py, x + w, y, x + w, y + h))
    d = min(d, Geometry.dist_sq_point_segment(px, py, x + w, y + h, x, y + h))
    d = min(d, Geometry.dist_sq_point_segment(px, py, x, y + h, x, y))
    return d
end

-- Distance from a point to a polyline given as a flat list.
function Geometry.dist_sq_point_polyline(px, py, flat)
    local best = math.huge
    for i = 1, #flat - 3, 2 do
        local d = Geometry.dist_sq_point_segment(px, py, flat[i], flat[i + 1], flat[i + 2], flat[i + 3])
        if d < best then best = d end
    end
    return best
end

-- True when a point lies inside the closed polygon whose n corners are in
-- the lists xs and ys, by the even-odd rule.
function Geometry.point_in_polygon(px, py, xs, ys, n)
    local inside = false
    local j = n
    for i = 1, n do
        local xi, yi, xj, yj = xs[i], ys[i], xs[j], ys[j]
        if (yi > py) ~= (yj > py) and px < (xj - xi) * (py - yi) / (yj - yi) + xi then
            inside = not inside
        end
        j = i
    end
    return inside
end

-- Turns (x, y) around (cx, cy) by `a` radians (clockwise on screen, as
-- Excalidraw turns elements).
local function rotate(x, y, cx, cy, a)
    local c, s = cos(a), sin(a)
    local dx, dy = x - cx, y - cy
    return cx + dx * c - dy * s, cy + dx * s + dy * c
end
Geometry.rotate = rotate

-- The four corners of the box (x, y, w, h) turned by `angle` radians
-- around its middle, as lists xs and ys, top left first.
function Geometry.turned_corners(x, y, w, h, angle)
    local xs, ys = { x, x + w, x + w, x }, { y, y, y + h, y + h }
    angle = tonumber(angle) or 0
    if angle ~= 0 then
        local cx, cy = x + w / 2, y + h / 2
        for i = 1, 4 do
            xs[i], ys[i] = rotate(xs[i], ys[i], cx, cy, angle)
        end
    end
    return xs, ys
end

-- True when a point lies inside the box (x, y, w, h) turned by `angle`
-- radians around its middle.
function Geometry.in_turned_box(px, py, x, y, w, h, angle)
    angle = tonumber(angle) or 0
    if angle ~= 0 then
        px, py = rotate(px, py, x + w / 2, y + h / 2, -angle)
    end
    return px >= x and px <= x + w and py >= y and py <= y + h
end

-- True when a point lies inside a rectangle, diamond or ellipse that fills
-- the box (x, y, w, h).
function Geometry.inside_shape(shape, x, y, w, h, px, py)
    if shape == "rectangle" then
        return px >= x and px <= x + w and py >= y and py <= y + h
    end
    local left, len = Geometry.shape_span(shape, x, y, w, h, py)
    return left ~= nil and px >= left and px <= left + len
end

-- Maps a raw touch position to the current screen rotation, the same way
-- KOReader rotates gesture positions. Mode 0 upright, 1 clockwise,
-- 2 upside down, 3 counter clockwise; w and h are the rotated screen size.
function Geometry.rotate_touch(x, y, mode, w, h)
    if mode == 1 then
        return w - y, x
    elseif mode == 2 then
        return w - x, h - y
    elseif mode == 3 then
        return y, h - x
    end
    return x, y
end

function Geometry.round(v, digits)
    local m = 10 ^ (digits or 2)
    return floor(v * m + 0.5) / m
end

return Geometry
