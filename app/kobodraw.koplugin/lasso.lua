--[[
The lasso of the Select tool: which elements a loop drawn with the pen goes
around.

The loop is the polygon through the pen's points; a loop left open is
closed with a straight line from its last point back to its first. An
element is inside when:

- a pen stroke, line or arrow: at least half of its points lie inside
  (judged by at most SAMPLES of them, spread along it, ends included);
- a picture (an image element): all four corners of its box lie inside,
  turned with the picture when it has an angle, so a loop drawn on a
  screen picture never takes the picture along;
- anything else (rectangle, diamond, ellipse, text): the middle of its box
  lies inside.

The pictures in the header of a book card and the other locked elements
are never picked (Selection.picture, Selection.selectable). Text inside a
shape is never picked on its own; the shape is picked by its own middle
and brings its text along in the selection. The selection adds the rest of
each picked element's group (selection.lua).

No KOReader requires.
]]

local BoundText = require("kobodraw.boundtext")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Selection = require("kobodraw.selection")

local ceil, max, min = math.ceil, math.max, math.min
local point_in_polygon = Geometry.point_in_polygon

local Lasso = {}

-- The share of a stroke's, line's or arrow's points that must lie inside.
Lasso.SHARE = 0.5
-- Strokes, lines and arrows are judged by at most this many of their points.
Lasso.SAMPLES = 24

local LINEAR = { freedraw = true, line = true, arrow = true }

-- True when an element is inside the loop through the first n points of xs
-- and ys.
function Lasso.encloses(el, xs, ys, n, measure_text)
    if el.type == "image" then
        local cx, cy = Geometry.turned_corners(el.x, el.y, tonumber(el.width) or 0, tonumber(el.height) or 0,
            el.angle)
        for i = 1, 4 do
            if not point_in_polygon(cx[i], cy[i], xs, ys, n) then
                return false
            end
        end
        return true
    end
    if LINEAR[el.type] then
        local pts, ox, oy = el.points, el.x, el.y
        local count = #pts
        if count == 0 then
            return false
        end
        local step = max(1, ceil(count / Lasso.SAMPLES))
        local inside, judged = 0, 0
        local function judge(p)
            judged = judged + 1
            if point_in_polygon(ox + p[1], oy + p[2], xs, ys, n) then
                inside = inside + 1
            end
        end
        for i = 1, count, step do
            judge(pts[i])
        end
        if (count - 1) % step ~= 0 then
            judge(pts[count])
        end
        return inside >= judged * Lasso.SHARE
    end
    local f = Ink.element_frame(el, measure_text)
    return point_in_polygon((f[1] + f[3]) / 2, (f[2] + f[4]) / 2, xs, ys, n)
end

-- Ids of the elements inside the loop through the first n points of xs and
-- ys (canvas units), in drawing order. A loop of fewer than three points
-- holds nothing.
function Lasso.pick(note, xs, ys, n)
    if n < 3 then
        return {}
    end
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for i = 1, n do
        x1, x2 = min(x1, xs[i]), max(x2, xs[i])
        y1, y2 = min(y1, ys[i]), max(y2, ys[i])
    end
    local ids = {}
    for __, el in ipairs(note:elements_in_box({ x1, y1, x2, y2 })) do
        if (Selection.selectable(el) or Selection.picture(el)) and not BoundText.container_of(note, el)
            and Lasso.encloses(el, xs, ys, n, note.measure_text) then
            ids[#ids + 1] = el.id
        end
    end
    return ids
end

return Lasso
