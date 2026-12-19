--[[
The selection: the elements picked by holding the pen on them or by drawing
a lasso around them (lasso.lua), the frame drawn around them with a handle on each
corner, and the drag that moves or resizes them.

While nothing is dragged, a small button with three dots sits beside the
frame, above its top right corner or, without room there, below its bottom
right corner. It opens the menu of the selection (Send to computer, Share
by email, Unlock or Lock, Delete; canvas_clip.lua). Where it may go
depends on the screen: the caller passes the drawable area and the rects
to keep clear of as `bounds` (see Selection:button).

A shape and the text inside it act as one: the selection holds the shape,
and its text follows every move, resize and new colour, opacity or text
size. Text inside a shape is never selected on its own.

Elements in a group act as one as well, the way Excalidraw does it: the
selection holds every element of the outermost group of each element it
was made from, so a move, a resize and a new style apply to all of them.

Holding the pen never selects a picture, another locked element nor a
kind of element the tablet does not draw, such as a frame
(Selection.selectable). The lasso may pick a picture (Selection.picture:
any image element outside a card header, locked or not), and the
selection keeps it, also when it comes along with its group
(Selection.keeps). A locked element (Selection.locked: a card header
part, or anything locked on the computer) is selected only by a tap with
Select, with its group. Such a selection is locked: no handles, no drag,
no new style, no Delete; its menu has Unlock, and the menu of a selection
without a locked element has Lock (Selection:lock_changes).

While the selection holds a picture or an element turned on the computer,
a corner drag scales everything evenly from the opposite corner, so the
picture keeps its proportions and the turned element its shape
(scaled_box).

While a drag runs, `preview` holds moved or resized copies of the selected
elements and their texts, and the box around them. The note itself changes
only when the caller applies the pairs that end_drag returns.

Drawing text costs for every letter, so a drag whose texts hold more than
Selection.TEXT_BARS bytes together shows them as bars, one per line
(preview.text_bars, Renderer:draw_text_bars), until the pen lifts.
]]

local BoundText = require("kobodraw.boundtext")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local Ink = require("kobodraw.ink")

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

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
-- Bytes of text a drag draws as letters: more, and its texts show as
-- bars. Every letter costs a glyph lookup and blit, about 5 microseconds
-- on the tablet, so this many take about 5 ms a frame.
Selection.TEXT_BARS = 1000
-- Side of the menu button in screen pixels: about 4.7 mm, a touch target
-- for a finger as well as the pen.
Selection.BUTTON = 56
-- Screen pixels between the menu button and the corner handle it sits by.
Selection.BUTTON_GAP = 8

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

-- True when the pen selects an element by resting on it, or by a tap with
-- Select: what the erasers find (Ink.touchable), so anything the tablet
-- draws but a picture and a locked element.
Selection.selectable = Ink.touchable

-- True for an element made as part of the header of a book card
-- (cards.lua): it carries customData.kobodraw_card.
local function card_part(el)
    local data = el.customData
    return type(data) == "table" and data.kobodraw_card ~= nil
end

-- True for an element of the header of a book card (cards.lua): its
-- label, quote or picture, while it is locked. A header is opaque to a
-- tap or a resting pen: nothing under it is picked (canvas_tools.lua,
-- Tools:element_at and Tools:picture_at). Unlocked, a part is an ordinary
-- text or picture that only keeps its card data, so Lock makes it a header
-- part again.
function Selection.header(el)
    return el.locked == true and card_part(el)
end

-- True for a picture (an image element) that a selection may hold: any
-- picture but those in the header of a book card. The tablet stores its
-- pictures locked and leaves the flag as it is; the rule is the tablet's
-- own. The lasso picks a picture only when it goes round all of it
-- (lasso.lua), and a picture comes along when its group is selected.
function Selection.picture(el)
    return el.type == "image" and not Selection.header(el)
end

-- True when a selection may hold an element: what the pen selects and the
-- pictures above.
function Selection.keeps(el)
    return Selection.selectable(el) or Selection.picture(el)
end

-- True for a locked element the tablet draws, such as a card header part
-- or anything locked in Excalidraw on the computer; not a picture, whose
-- locked flag the tablet leaves aside (Selection.picture). Only a tap with
-- Select picks one (Tools:picture_at), and a selection that holds one is
-- locked (Selection:is_locked).
function Selection.locked(el)
    return el.locked == true and Ink.DRAWN[el.type] == true and not Selection.picture(el)
end

-- True for an element that Lock in the menu locks: one that is
-- Selection.locked once its flag is set. A picture outside a card header
-- is not: the tablet moves it either way.
function Selection.lockable(el)
    return el.locked ~= true and Ink.DRAWN[el.type] == true and (el.type ~= "image" or card_part(el))
end

-- The ids of the elements with the given ids and of every other member of
-- their outermost groups. The id of a text inside a shape stands for the
-- shape. Elements a selection may not hold (Selection.keeps) are left out,
-- also when their group is selected; but when one of the given elements is
-- locked (a tap with Select on it), the locked members of its groups come
-- along, as Excalidraw locks a group as a whole. Each element is kept once;
-- ids not in the note are kept as they are.
function Selection.expand(note, ids)
    local found, missing = {}, {}
    local locked = false
    for __, id in ipairs(ids) do
        local el = note.by_id[id]
        if el then
            found[#found + 1] = el
            locked = locked or Selection.locked(BoundText.owner(note, el))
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
        local owner = BoundText.owner(note, el)
        if Selection.keeps(owner) or (locked and Selection.locked(owner)) then
            add(owner.id)
        end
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

-- True when every selected element still in the note is a picture
-- (Selection.picture). Such a selection was made with Select, the only
-- tool that picks pictures, and is dropped when another tool is picked:
-- a picture often fills the view, and its frame would leave no outside to
-- tap while every pen stroke inside it moved the picture.
function Selection:pictures_only()
    local elements = self:elements()
    for __, el in ipairs(elements) do
        if not Selection.picture(el) then
            return false
        end
    end
    return #elements > 0
end

-- True when the selection holds a locked element (Selection.locked). A
-- locked selection shows its frame without corner handles and never moves,
-- resizes, takes a new style or goes with Delete: only its menu button
-- acts, and its menu offers Unlock.
function Selection:is_locked()
    for __, el in ipairs(self:elements()) do
        if Selection.locked(el) then
            return true
        end
    end
    return false
end

-- The changes that Unlock (`lock` false) or Lock (`lock` true) in the menu
-- makes: a list of { old, new } with a newer copy of each selected element
-- and each text inside a selected shape whose locked flag it turns, for
-- Canvas:replace_elements. Pictures outside a card header are left as
-- they are (Selection.lockable).
function Selection:lock_changes(lock, now_ms)
    local out = {}
    for __, el in ipairs(self:with_text()) do
        if (lock and Selection.lockable(el)) or (not lock and Selection.locked(el)) then
            local copy = Excalidraw.revised(el, now_ms)
            copy.locked = lock
            out[#out + 1] = { old = el, new = copy }
        end
    end
    return out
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

-- Screen rect x, y, w, h that the frame and its handles cover, and the
-- menu button when `bounds` is given and the button shows, or nil.
function Selection:area(view, bounds)
    local x, y, w, h = self:frame(view)
    if not x then
        return nil
    end
    local half = ceil(Selection.HANDLE / 2)
    x, y, w, h = x - half, y - half, w + 2 * half, h + 2 * half
    local bx, by, bw, bh = self:button(view, bounds)
    if bx then
        return Geometry.rect_union(x, y, w, h, bx, by, bw, bh)
    end
    return x, y, w, h
end

-- True when the rect x, y, w, h overlaps one of the rects { x, y, w, h }
-- in `list`.
local function overlaps_any(list, x, y, w, h)
    for __, r in ipairs(list or {}) do
        if x < r[1] + r[3] and r[1] < x + w and y < r[2] + r[4] and r[2] < y + h then
            return true
        end
    end
    return false
end

-- Screen rect x, y, w, h of the menu button, or nil while it does not
-- show: during a drag preview, without `bounds`, or when the frame lies
-- outside the drawable area. `bounds` is { left, top, right, bottom,
-- avoid }: the drawable area and a list of rects { x, y, w, h } the button
-- must not cover (the toolbar toggles). The button goes outside the frame
-- above its top right corner, clear of the corner handle; when there is no
-- room there, below the bottom right corner; and when there is room in
-- neither place, at the top of the drawable area. It moves left as far as
-- needed to stay on screen, and right of a rect it must avoid, or left of
-- it when there is no room on its right (toggles in the top right corner).
function Selection:button(view, bounds)
    if self.preview or not bounds then
        return nil
    end
    local x, y, w, h = self:frame(view)
    if not x then
        return nil
    end
    local left, top, right, bottom = bounds[1], bounds[2], bounds[3], bounds[4]
    if x >= right or x + w <= left or y >= bottom or y + h <= top then
        return nil
    end
    local size = Selection.BUTTON
    local half = ceil(Selection.HANDLE / 2)
    local bx = max(left, min(x + w + half - size, right - size))
    local above = y - half - Selection.BUTTON_GAP - size
    local below = y + h + half + Selection.BUTTON_GAP
    for __, by in ipairs({ above, below }) do
        if by >= top and by + size <= bottom and not overlaps_any(bounds.avoid, bx, by, size, size) then
            return bx, by, size, size
        end
    end
    local by = max(top, min(above, bottom - size))
    for __, r in ipairs(bounds.avoid or {}) do
        if overlaps_any({ r }, bx, by, size, size) then
            bx = r[1] + r[3] + size <= right and r[1] + r[3] or max(left, r[1] - size)
        end
    end
    return bx, by, size, size
end

-- The handles as a list of { name, x, y } with the screen point each one
-- is centred on; none while the selection is locked.
function Selection:handles(view)
    local x, y, w, h = self:frame(view)
    if not x or self:is_locked() then
        return {}
    end
    local out = {}
    for i, c in ipairs(CORNERS) do
        out[i] = { name = c.name, x = c.west and x or x + w, y = c.north and y or y + h }
    end
    return out
end

-- What lies at a screen point: "menu" on the menu button (only looked
-- for with `bounds`, see Selection:button), the name of the nearest handle
-- within reach, "inside" for the rest of the frame, or nil outside it. A
-- locked selection has only its menu button: the rest is nil, as outside,
-- so the pen never drags it and a touch there drops it.
function Selection:part_at(view, sx, sy, bounds)
    local x, y, w, h = self:frame(view)
    if not x then
        return nil
    end
    local bx, by, bw, bh = self:button(view, bounds)
    if bx and sx >= bx and sx < bx + bw and sy >= by and sy < by + bh then
        return "menu"
    end
    if self:is_locked() then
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
    local uniform = false
    local letters = 0
    for i, el in ipairs(originals) do
        uniform = uniform or el.type == "image" or Ink.angle(el) ~= nil
        from = Geometry.box_union(from, Ink.turned_frame(el, note.measure_text))
        start_box = Geometry.box_union(start_box, note:bbox(el))
        letters = letters + (el.type == "text" and #el.text or 0)
        local text = BoundText.text_of(note, el)
        if text then
            followers[#followers + 1] = { text = text, index = i }
            start_box = Geometry.box_union(start_box, note:bbox(text))
            letters = letters + #text.text
        end
    end
    -- `from` is the box around the geometry of the elements as it shows
    -- (turned elements turned), without their stroke widths; a resize maps
    -- it onto the stretched box. `start_box` is the box around everything
    -- drawn, which a move only shifts. With a picture or a turned element
    -- among the elements a resize keeps the proportions (`uniform`), as
    -- Excalidraw does for a turned one: the picture never stretches, and a
    -- turned element scaled evenly stays the same shape at the same angle.
    self.drag = { part = part, cx = cx, cy = cy, from = from, start_box = start_box,
        originals = originals, followers = followers, now_ms = nil, uniform = uniform,
        text_bars = letters > Selection.TEXT_BARS }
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

-- The box the dragged handle scales the selection to, keeping its
-- proportions: the corner opposite the handle stays, and the scale is the
-- one that brings the dragged corner closest to where the pen pulls it.
-- The shorter side stays at least `min_side` long, or as long as it was
-- when that is shorter.
local function scaled_box(from, corner, dx, dy, min_side)
    local w, h = from[3] - from[1], from[4] - from[2]
    if w <= 0 or h <= 0 then
        return stretched_box(from, corner, dx, dy, min_side)
    end
    local nw = w + (corner.west and -dx or dx)
    local nh = h + (corner.north and -dy or dy)
    local k = max((nw * w + nh * h) / (w * w + h * h), min(1, min_side / min(w, h)))
    local to = { from[1], from[2], from[3], from[4] }
    if corner.west then
        to[1] = from[3] - w * k
    else
        to[3] = from[1] + w * k
    end
    if corner.north then
        to[2] = from[4] - h * k
    else
        to[4] = from[2] + h * k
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
    local to = corner and (drag.uniform and scaled_box or stretched_box)(drag.from, corner, dx, dy, min_side)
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
    self.preview = { elements = elements, box = box, text_bars = drag.text_bars }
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

return Selection
