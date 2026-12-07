--[[
The selection: the elements picked by holding the pen on them or by drawing
a lasso around them, the frame drawn around them with a handle on each
corner, and the drag that moves or resizes them.

A shape and the text inside it act as one: the selection holds the shape,
and its text follows every move and resize. Text inside a shape is never
selected on its own.

Elements in a group act as one as well, the way Excalidraw does it: the
selection holds every element of the outermost group of each element it
was made from, so a move, a resize and a new style apply to all of them.

While a drag runs, `preview` holds moved or resized copies of the selected
elements and their texts, and the box around them. The note itself changes
only when the caller applies the pairs that end_drag returns.
]]

local BoundText = require("kobodraw.boundtext")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local Ink = require("kobodraw.ink")

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local point_in_polygon = Geometry.point_in_polygon

local Selection = {}
Selection.__index = Selection

-- Screen pixels between the selected elements and the frame.
Selection.PAD = 8
-- Side of a corner handle in screen pixels: about 2.4 mm on a 300 dpi
-- screen.
Selection.HANDLE = 28
-- How far from a corner of the frame the pen still grabs its handle,
-- about 3.4 mm. Inside the frame a handle reaches at most a quarter of the
-- frame's shorter side, so the middle of a small selection still moves it.
Selection.REACH = 40
-- The shortest side, in screen pixels, a resize shrinks the selection to.
Selection.MIN_SIDE = 16
-- The share of an element's sample points that must lie inside a lasso
-- for the lasso to pick it.
Selection.LASSO_SHARE = 0.5
-- Strokes, lines and arrows are judged by at most this many of their points.
Selection.LASSO_SAMPLES = 24

-- The corners of the frame: which box edges each one drags.
local CORNERS = {
    { name = "nw", west = true, north = true },
    { name = "ne", west = false, north = true },
    { name = "sw", west = true, north = false },
    { name = "se", west = false, north = false },
}
local CORNER_BY_NAME = {}
for __, c in ipairs(CORNERS) do
    CORNER_BY_NAME[c.name] = c
end

-- The ids of the elements with the given ids and of every other member of
-- their outermost groups. The id of a text inside a shape stands for the
-- shape. Each element is kept once; ids not in the note are kept as they
-- are.
function Selection.expand(note, ids)
    local found, missing = {}, {}
    for __, id in ipairs(ids) do
        local el = note.by_id[id]
        if el then
            found[#found + 1] = el
        else
            missing[#missing + 1] = id
        end
    end
    local out, seen = {}, {}
    local function add(id)
        if not seen[id] then
            seen[id] = true
            out[#out + 1] = id
        end
    end
    for __, el in ipairs(Groups.expand(note, found)) do
        add(BoundText.owner(note, el).id)
    end
    for __, id in ipairs(missing) do
        add(id)
    end
    return out
end

-- A selection of the elements with the given ids and the rest of their
-- groups. With one id, the element it stands for is remembered as the one
-- the selection was made from.
function Selection.new(note, ids)
    local picked
    if #ids == 1 then
        local el = note.by_id[ids[1]]
        picked = el and BoundText.owner(note, el).id or nil
    end
    return setmetatable({ note = note, ids = Selection.expand(note, ids), picked = picked,
        drag = nil, preview = nil }, Selection)
end

-- The selected elements that are still in the note, in selection order.
function Selection:elements()
    local out = {}
    for __, id in ipairs(self.ids) do
        local el = self.note.by_id[id]
        if el then
            out[#out + 1] = el
        end
    end
    return out
end

-- The selected elements followed each by the text inside it, if any.
function Selection:with_text()
    return BoundText.with_partners(self.note, self:elements())
end

-- Forgets ids that left the note. Returns how many are still selected.
function Selection:prune()
    local kept = {}
    for __, el in ipairs(self:elements()) do
        kept[#kept + 1] = el.id
    end
    self.ids = kept
    return #kept
end

-- Canvas box {x1, y1, x2, y2} around the selection and the texts of its
-- shapes: around the preview while a drag shows one. Nil when nothing
-- selected is left.
function Selection:box()
    if self.preview then
        return self.preview.box
    end
    local box
    for __, el in ipairs(self:with_text()) do
        box = Geometry.box_union(box, self.note:bbox(el))
    end
    return box
end

-- Screen rect x, y, w, h of the frame, in whole pixels, or nil.
function Selection:frame(view)
    local box = self:box()
    if not box then
        return nil
    end
    local x, y, w, h = view:box_to_screen_rect(box)
    local pad = Selection.PAD
    local x1, y1 = floor(x) - pad, floor(y) - pad
    return x1, y1, ceil(x + w) + pad - x1, ceil(y + h) + pad - y1
end

-- Screen rect x, y, w, h that the frame and its handles cover, or nil.
function Selection:area(view)
    local x, y, w, h = self:frame(view)
    if not x then
        return nil
    end
    local half = ceil(Selection.HANDLE / 2)
    return x - half, y - half, w + 2 * half, h + 2 * half
end

-- The handles as a list of { name, x, y } with the screen point each one
-- is centred on.
function Selection:handles(view)
    local x, y, w, h = self:frame(view)
    if not x then
        return {}
    end
    local out = {}
    for i, c in ipairs(CORNERS) do
        out[i] = { name = c.name, x = c.west and x or x + w, y = c.north and y or y + h }
    end
    return out
end

-- What lies at a screen point: the name of the nearest handle within
-- reach, "inside" for the rest of the frame, or nil outside it.
function Selection:part_at(view, sx, sy)
    local x, y, w, h = self:frame(view)
    if not x then
        return nil
    end
    local inside = sx >= x and sx < x + w and sy >= y and sy < y + h
    local reach = Selection.REACH
    if inside then
        reach = min(reach, floor(min(w, h) / 4))
    end
    local best, best_d
    for __, hd in ipairs(self:handles(view)) do
        local d = max(math.abs(sx - hd.x), math.abs(sy - hd.y))
        if d <= reach and (not best_d or d < best_d) then
            best, best_d = hd.name, d
        end
    end
    if best then
        return best
    end
    return inside and "inside" or nil
end

-- The one selected element that holds text or can hold it: a text, or a
-- rectangle, diamond or ellipse. Nil when the selection is anything else.
function Selection:text_target()
    local elements = self:elements()
    if #elements ~= 1 then
        return nil
    end
    local el = elements[1]
    if el.type == "text" or BoundText.CONTAINERS[el.type] then
        return el
    end
    return nil
end

-- The rectangle, diamond or ellipse that write in box mode writes into:
-- the element the selection was made from when it is one, otherwise the
-- only one selected. Nil when there is none or more than one to choose
-- from.
function Selection:write_target()
    local picked = self.note.by_id[self.picked or ""]
    if picked and BoundText.CONTAINERS[picked.type] then
        return picked
    end
    local found
    for __, el in ipairs(self:elements()) do
        if BoundText.CONTAINERS[el.type] then
            if found then
                return nil
            end
            found = el
        end
    end
    return found
end

-- True when a screen point lies inside the frame.
function Selection:frame_contains(view, sx, sy)
    local x, y, w, h = self:frame(view)
    return x ~= nil and sx >= x and sx < x + w and sy >= y and sy < y + h
end

-- Starts a drag of a part ("inside" or a handle name) at a canvas point.
function Selection:begin_drag(part, cx, cy)
    local note = self.note
    local originals = self:elements()
    local from, start_box
    local followers = {}
    for i, el in ipairs(originals) do
        from = Geometry.box_union(from, Ink.element_frame(el, note.measure_text))
        start_box = Geometry.box_union(start_box, note:bbox(el))
        local text = BoundText.text_of(note, el)
        if text then
            followers[#followers + 1] = { text = text, index = i }
            start_box = Geometry.box_union(start_box, note:bbox(text))
        end
    end
    -- `from` is the box around the geometry of the elements, without their
    -- stroke widths; a resize maps it onto the stretched box. `start_box`
    -- is the box around everything drawn, which a move only shifts.
    self.drag = { part = part, cx = cx, cy = cy, from = from, start_box = start_box,
        originals = originals, followers = followers, now_ms = nil }
    self.preview = nil
end

-- The box the dragged handle stretches the selection to. Each side stays
-- at least `min_side` long, or as long as it was when that is shorter.
local function stretched_box(from, corner, dx, dy, min_side)
    local to = { from[1], from[2], from[3], from[4] }
    local min_w = min(min_side, from[3] - from[1])
    local min_h = min(min_side, from[4] - from[2])
    if corner.west then
        to[1] = min(from[1] + dx, from[3] - min_w)
    else
        to[3] = max(from[3] + dx, from[1] + min_w)
    end
    if corner.north then
        to[2] = min(from[2] + dy, from[4] - min_h)
    else
        to[4] = max(from[4] + dy, from[2] + min_h)
    end
    return to
end

-- Moves the drag to a canvas point and rebuilds the preview. `min_side` is
-- the shortest side a resize leaves, in canvas units. A move shifts the
-- box it started with; a resize measures every copy again. The texts of
-- resized shapes stay centred and are wrapped again when the drag ends.
function Selection:drag_to(cx, cy, min_side, now_ms)
    local drag = self.drag
    if not drag or not drag.from then
        return
    end
    drag.now_ms = now_ms
    local measure = self.note.measure_text
    local dx, dy = cx - drag.cx, cy - drag.cy
    local corner = CORNER_BY_NAME[drag.part]
    local to = corner and stretched_box(drag.from, corner, dx, dy, min_side)
    local elements, box = {}, nil
    local n = #drag.originals
    for i, el in ipairs(drag.originals) do
        if to then
            elements[i] = Excalidraw.resized(el, drag.from, to, now_ms)
            box = Geometry.box_union(box, Ink.element_bbox(elements[i], measure))
        else
            elements[i] = Excalidraw.moved(el, dx, dy, now_ms)
        end
    end
    for j, f in ipairs(drag.followers) do
        local copy
        if to then
            copy = Excalidraw.revised(f.text, now_ms)
            BoundText.center(elements[f.index], copy)
            box = Geometry.box_union(box, Ink.element_bbox(copy, measure))
        else
            copy = Excalidraw.moved(f.text, dx, dy, now_ms)
        end
        elements[n + j] = copy
    end
    if not to then
        local b = drag.start_box
        box = { b[1] + dx, b[2] + dy, b[3] + dx, b[4] + dy }
    end
    self.preview = { elements = elements, box = box }
end

-- Ids of the elements the preview stands in for, as a set, or nil while
-- there is no preview.
function Selection:hidden()
    if not self.preview then
        return nil
    end
    local set = {}
    for __, el in ipairs(self.drag.originals) do
        set[el.id] = true
    end
    for __, f in ipairs(self.drag.followers) do
        set[f.text.id] = true
    end
    return set
end

-- Ends the drag. Returns a list of { old = element, new = element } for
-- the caller to apply, or nil when the drag never moved. After a resize
-- the text of each shape is wrapped to its new width, and a shape grows
-- taller when its text no longer fits.
function Selection:end_drag()
    local drag, preview = self.drag, self.preview
    self.drag, self.preview = nil, nil
    if not drag or not preview then
        return nil
    end
    local out = {}
    for i, el in ipairs(drag.originals) do
        out[i] = { old = el, new = preview.elements[i] }
    end
    local n = #drag.originals
    for j, f in ipairs(drag.followers) do
        out[n + j] = { old = f.text, new = preview.elements[n + j] }
    end
    if CORNER_BY_NAME[drag.part] and #drag.followers > 0 then
        BoundText.refit(self.note, out, self.note.measure_line, drag.now_ms)
    end
    return out
end

-- Lasso.

-- Points of an element the lasso judges it by, as lists xs and ys and
-- their count: points along a stroke, line or arrow, otherwise the four
-- corners and the middle of its box.
local function lasso_samples(note, el)
    local t = el.type
    if t == "freedraw" or t == "line" or t == "arrow" then
        local pts, ox, oy = el.points, el.x, el.y
        local count = #pts
        local step = max(1, ceil(count / Selection.LASSO_SAMPLES))
        local xs, ys, n = {}, {}, 0
        for i = 1, count, step do
            n = n + 1
            xs[n], ys[n] = ox + pts[i][1], oy + pts[i][2]
        end
        if (count - 1) % step ~= 0 then
            n = n + 1
            xs[n], ys[n] = ox + pts[count][1], oy + pts[count][2]
        end
        return xs, ys, n
    end
    local f = Ink.element_frame(el, note.measure_text)
    local mx, my = (f[1] + f[3]) / 2, (f[2] + f[4]) / 2
    return { f[1], f[3], f[1], f[3], mx }, { f[2], f[2], f[4], f[4], my }, 5
end

-- Ids of the elements a lasso goes around, in drawing order. The lasso is
-- the closed loop through the first n points of xs and ys; points closer
-- than `gap` canvas units to the one kept before them are skipped. An
-- element is picked when at least LASSO_SHARE of its sample points lie
-- inside. A shape brings its text along; text inside a shape is never
-- picked on its own.
function Selection.pick(note, xs, ys, n, gap)
    local lx, ly, m = {}, {}, 0
    local gap_sq = (gap or 0) ^ 2
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for i = 1, n do
        local x, y = xs[i], ys[i]
        local keep = m == 0
        if not keep then
            local ddx, ddy = x - lx[m], y - ly[m]
            keep = ddx * ddx + ddy * ddy >= gap_sq
        end
        if keep then
            m = m + 1
            lx[m], ly[m] = x, y
            x1, y1, x2, y2 = min(x1, x), min(y1, y), max(x2, x), max(y2, y)
        end
    end
    if m < 3 then
        return {}
    end
    local ids = {}
    for __, el in ipairs(note:elements_in_box({ x1, y1, x2, y2 })) do
        if not BoundText.container_of(note, el) then
            local sx, sy, count = lasso_samples(note, el)
            local inside = 0
            for i = 1, count do
                if point_in_polygon(sx[i], sy[i], lx, ly, m) then
                    inside = inside + 1
                end
            end
            if count > 0 and inside >= count * Selection.LASSO_SHARE then
                ids[#ids + 1] = el.id
            end
        end
    end
    return ids
end

return Selection
