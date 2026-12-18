--[[
Arrowheads the way Excalidraw sizes and places them, so an arrow looks the
same on the tablet as on the computer. Pure: no KOReader requires.

This follows packages/element/src/bounds.ts of Excalidraw
(getArrowheadSize, getArrowheadAngle, getArrowheadSizeBeyondLastSegment and
getArrowheadPoints). Excalidraw has no size setting for arrowheads: the size
follows from the arrowhead type and the length of the arrow's last segment,
and the stroke width only adds to the diameter of a circle and keeps the
open sides of an arrowhead past a sharp corner off the segment before it.
Only arrows draw arrowheads; lines may carry the fields but Excalidraw
never draws them.

Points are in the element's own coordinates, scene units, like el.points.
Excalidraw aims curved arrows along their bezier curve; here the last
segment gives the direction, which is the same for the straight two point
arrows the tablet draws.

The tablet draws a line `width_multiplier` device pixels wide per unit of
strokeWidth where Excalidraw draws one scene unit, so a head at
Excalidraw's size sits on a line several times heavier and looks tiny.
Every size here (the full sizes, the stroke width as the sides' clearance
and in a circle's diameter) is therefore times Arrowhead.factor, the shape
width multiplier, which the renderer sets (Renderer:set_multipliers). Line
and head keep Excalidraw's proportion; at factor 1 every number is
Excalidraw's. The stored element never changes.
]]

local codec = require("kobodraw.jsoncodec")
local rotate = require("kobodraw.geometry").rotate

local acos, sin, sqrt, tan = math.acos, math.sin, math.sqrt, math.tan
local huge, max, min, rad = math.huge, math.max, math.min, math.rad

local Arrowhead = {}

-- How many times Excalidraw's size heads are drawn: the shape width
-- multiplier in force. A module value, not a parameter, because the boxes
-- of arrows (Ink.element_bbox, the note's spatial index) depend on it too
-- and are made where no renderer is at hand.
Arrowhead.factor = 1

-- The arrowheads the style panel offers, in Excalidraw's own spelling.
-- "none" stands for null.
Arrowhead.KINDS = {
    "none", "arrow", "triangle", "triangle_outline", "bar",
    "circle", "circle_outline", "diamond", "diamond_outline",
}

-- Old names Excalidraw still reads and turns into these (normalizeArrowhead).
local LEGACY = {
    dot = "circle",
    crowfoot_one = "cardinality_one",
    crowfoot_many = "cardinality_many",
    crowfoot_one_or_many = "cardinality_one_or_many",
}

-- Corner radius of elbow arrows (ELBOW_ARROW_CORNER_RADIUS in shape.ts).
Arrowhead.ELBOW_CORNER_RADIUS = 16

-- The arrowhead a field holds: nil for none, otherwise its current name.
function Arrowhead.normalize(value)
    if value == nil or codec.is_null(value) or type(value) ~= "string" or value == "none" then
        return nil
    end
    return LEGACY[value] or value
end

-- Full size of an arrowhead in scene units (getArrowheadSize), times the
-- factor `f` (default Arrowhead.factor).
function Arrowhead.size(kind, f)
    f = f or Arrowhead.factor
    if kind == "arrow" then
        return 25 * f
    end
    if kind == "diamond" or kind == "diamond_outline" then
        return 12 * f
    end
    if kind == "cardinality_one" or kind == "cardinality_exactly_one" or kind == "cardinality_zero_or_one" then
        return 20 * f
    end
    return 15 * f
end

-- How far an arrowhead can reach past the points of its arrow, in scene
-- units: a bar reaches its full size (15) to each side of the tip, with
-- one unit to spare; every other head stays nearer, its far points along
-- the last segment. Boxes of arrows grow by this.
function Arrowhead.reach()
    return 16 * Arrowhead.factor
end

-- Angle in degrees between the arrow and each side of the arrowhead
-- (getArrowheadAngle). An `arrow` drawn smaller than its full size opens
-- up from 20 to at most 30 degrees.
function Arrowhead.angle(kind, size, f)
    if kind == "bar" then
        return 90
    end
    if kind == "arrow" then
        f = f or Arrowhead.factor
        local full = Arrowhead.size(kind, f)
        local shrinkage = max(0, min(1, (full - (size or full)) / (full - 10 * f)))
        return 20 + 10 * shrinkage
    end
    return 25
end

local function dist(a, b)
    local dx, dy = a[1] - b[1], a[2] - b[2]
    return sqrt(dx * dx + dy * dy)
end

-- The tip, the point before it and the one before that, from the end or
-- the start of the points.
local function corner_points(pts, position)
    local n = #pts
    if position == "end" then
        return pts[n], pts[n - 1], pts[n - 2]
    end
    return pts[1], pts[2], pts[3]
end

-- The last segment at the arrowhead and how much the arrow turns into it
-- from the segment before (getArrowheadCorner). Nil without a segment
-- before it.
local function arrow_corner(el, position)
    local tip, corner, prev = corner_points(el.points, position)
    if not (tip and corner and prev) then
        return nil
    end
    local length, prev_length = dist(tip, corner), dist(corner, prev)
    if length == 0 or prev_length == 0 then
        return nil
    end
    if el.elbowed == true then
        local rounding = min(Arrowhead.ELBOW_CORNER_RADIUS, length / 2, prev_length / 2) / 2
        length = length - rounding
        prev_length = prev_length - rounding
    end
    local dot = (tip[1] - corner[1]) * (corner[1] - prev[1]) + (tip[2] - corner[2]) * (corner[2] - prev[2])
    local turn = acos(max(-1, min(1, dot / (length * prev_length))))
    return { length = length, prev_length = prev_length, turn = turn }
end

-- Size up to which an arrowhead reaching past the start of the last
-- segment keeps its sides `clearance` away from the segment before it
-- (getSidesClearSize).
local function sides_clear_size(c, side_angle, clearance)
    local a = rad(side_angle)
    if c.turn <= a then
        return huge
    end
    return (c.length * sin(c.turn) - clearance) / sin(c.turn - a)
end

-- Size an arrowhead may grow to when the last segment is too short for it
-- (getArrowheadSizeBeyondLastSegment); 0 when it does not grow. The
-- cardinality markers, which the tablet only approximates, never grow.
-- `f` as for Arrowhead.size.
function Arrowhead.size_beyond_last_segment(el, position, kind, f)
    f = f or Arrowhead.factor
    local c = arrow_corner(el, position)
    if not c or kind:sub(1, 12) == "cardinality_" then
        return 0
    end
    local max_size = (c.length + c.prev_length) / 2
    if kind == "circle" or kind == "circle_outline" then
        return max_size
    end
    local curved = not codec.is_null(el.roundness) and el.roundness ~= nil and el.elbowed ~= true
    if curved then
        return 0
    end
    if kind == "bar" then
        return min(max_size, c.length / tan(c.turn / 2))
    end
    if kind == "diamond" or kind == "diamond_outline" then
        return c.length / 2
    end
    if kind == "triangle" or kind == "triangle_outline" then
        return min(max_size, sides_clear_size(c, Arrowhead.angle(kind, nil, f), 0))
    end
    if kind == "arrow" then
        local legible = Arrowhead.size(kind, f) / 2
        local width = (tonumber(el.strokeWidth) or 0) * f
        return min(legible, max_size,
            sides_clear_size(c, Arrowhead.angle(kind, legible, f), width),
            sides_clear_size(c, Arrowhead.angle(kind, 0, f), width))
    end
    return 0
end

-- Excalidraw's size of an arrowhead at factor f: its full size, shrunk to
-- half the last segment (a quarter for diamonds), and grown again as far
-- as the segments before allow. Also returns the length of the last
-- segment and that share.
local function excalidraw_size(el, position, kind, f)
    local tip, prev = corner_points(el.points, position)
    local full = Arrowhead.size(kind, f)
    local length = dist(tip, prev)
    local share = (kind == "diamond" or kind == "diamond_outline") and 0.25 or 0.5
    local size = min(full, length * share)
    if size < full then
        size = min(full, max(size, Arrowhead.size_beyond_last_segment(el, position, kind, f)))
    end
    return size, length, share
end

-- The size an arrowhead is drawn at on an element: Excalidraw's rule with
-- the factor, but at most a third of the last segment (a sixth for
-- diamonds), so a short arrow is not all head, and never less than
-- Excalidraw's own size (factor 1). At factor 1 it is Excalidraw's.
function Arrowhead.drawn_size(el, position, kind)
    local f = Arrowhead.factor
    local size, length, share = excalidraw_size(el, position, kind, f)
    if f <= 1 then
        return size
    end
    return max(excalidraw_size(el, position, kind, 1), min(size, length * share * 2 / 3))
end

--[[
The shape of the arrowhead at the "start" or "end" of a line or arrow, in
the element's coordinates, or nil when it has none there or its last
segment has no length. The result has `kind` and `size`, and:
- circle and circle_outline: cx, cy (the tip) and diameter;
- diamond and diamond_outline: points, a flat list of its four corners
  from the tip around;
- triangle and triangle_outline: points, its three corners from the tip;
- every other kind (arrow, bar, and the ones the tablet does not know):
  lines, a flat list of segments x1, y1, x2, y2, each ending at the tip.
`filled` is true for the solid kinds and `outline` for the outlined ones,
which Excalidraw fills with the canvas colour.
]]
function Arrowhead.shape(el, position)
    local kind = Arrowhead.normalize(position == "end" and el.endArrowhead or el.startArrowhead)
    local pts = el.points
    if not kind or type(pts) ~= "table" or #pts < 2 then
        return nil
    end
    local tip, prev = corner_points(pts, position)
    local d = dist(tip, prev)
    if d == 0 then
        return nil
    end
    local nx, ny = (tip[1] - prev[1]) / d, (tip[2] - prev[2]) / d
    local size = Arrowhead.drawn_size(el, position, kind)
    local tx, ty = tip[1], tip[2]
    local xs, ys = tx - nx * size, ty - ny * size
    local out = { kind = kind, size = size }
    local outline = kind:match("_outline$") ~= nil
    if kind == "circle" or kind == "circle_outline" then
        out.cx, out.cy = tx, ty
        out.diameter = size + ((tonumber(el.strokeWidth) or 0) - 2) * Arrowhead.factor
        out.filled, out.outline = not outline, outline
        return out
    end
    local a = rad(Arrowhead.angle(kind, size))
    local x3, y3 = rotate(xs, ys, tx, ty, -a)
    local x4, y4 = rotate(xs, ys, tx, ty, a)
    if kind == "diamond" or kind == "diamond_outline" then
        out.points = { tx, ty, x3, y3, tx - 2 * size * nx, ty - 2 * size * ny, x4, y4 }
        out.filled, out.outline = not outline, outline
        return out
    end
    if kind == "triangle" or kind == "triangle_outline" then
        out.points = { tx, ty, x3, y3, x4, y4 }
        out.filled, out.outline = not outline, outline
        return out
    end
    out.lines = { x3, y3, tx, ty, x4, y4, tx, ty }
    return out
end

return Arrowhead
