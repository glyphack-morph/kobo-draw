local T = require("helper")
local BoundText = require("kobodraw.boundtext")
local Ink = require("kobodraw.ink")
local Lasso = require("kobodraw.lasso")
local Selection = require("kobodraw.selection")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

local function add(note, el, groups)
    el.groupIds = codec.array(groups or {})
    note:apply(Ink.change({}, { el }))
    return el
end

local function box(note, x1, y1, x2, y2, groups)
    return add(note, X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, x1, y1, x2, y2, 1, clock()), groups)
end

local function stroke(note, xs, ys, groups)
    local ps = {}
    for i = 1, #xs do ps[i] = 0.5 end
    return add(note, X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, xs, ys, ps, 1, clock()), groups)
end

-- A loop around the box (x1, y1)-(x2, y2) as lists of points, drawn as a
-- rough circle of 24 points that is left open at the end.
local function loop(x1, y1, x2, y2)
    local xs, ys = {}, {}
    local cx, cy, a, b = (x1 + x2) / 2, (y1 + y2) / 2, (x2 - x1) / 2, (y2 - y1) / 2
    for i = 0, 22 do
        local ang = 2 * math.pi * i / 24
        xs[#xs + 1] = cx + a * math.cos(ang)
        ys[#ys + 1] = cy + b * math.sin(ang)
    end
    return xs, ys, #xs
end

local function ids_of(list)
    local set = {}
    for __, id in ipairs(list) do set[id] = true end
    return set
end

T.case("a loop picks the strokes and shapes inside it, in drawing order", function()
    local note = new_note()
    local r = box(note, 100, 100, 160, 140)
    local s = stroke(note, { 180, 200, 220 }, { 120, 130, 120 })
    local far = stroke(note, { 600, 620 }, { 600, 610 })
    local xs, ys, n = loop(50, 50, 300, 200)
    T.same(Lasso.pick(note, xs, ys, n), { r.id, s.id })
    T.falsy(ids_of(Lasso.pick(note, xs, ys, n))[far.id])
end)

T.case("a stroke needs half of its points inside", function()
    local note = new_note()
    -- Four points, two of them inside the loop.
    local half = stroke(note, { 100, 120, 400, 420 }, { 100, 100, 100, 100 })
    -- Four points, one inside.
    local quarter = stroke(note, { 100, 400, 420, 440 }, { 120, 120, 120, 120 })
    local xs, ys, n = { 50, 200, 200, 50 }, { 50, 50, 200, 200 }, 4
    T.same(Lasso.pick(note, xs, ys, n), { half.id })
    T.falsy(Lasso.encloses(quarter, xs, ys, n))
end)

T.case("a box, a text and an image count by the middle of their box", function()
    local note = new_note()
    local r = box(note, 100, 100, 300, 200)
    local t = add(note, X.text(note:next_id("text"), "#1e1e1e", 400, 100, "hello", 20, 1, clock()))
    local img = add(note, X.complete({ id = "i1", type = "image", x = 100, y = 300, width = 100, height = 100 }))
    -- A loop around the left half of the rectangle misses its middle.
    T.same(Lasso.pick(note, { 90, 190, 190, 90 }, { 90, 90, 210, 210 }, 4), {})
    -- A loop over its middle only picks it.
    T.same(Lasso.pick(note, { 180, 220, 220, 180 }, { 130, 130, 170, 170 }, 4), { r.id })
    local tx, ty, tn = loop(380, 80, 500, 140)
    T.same(Lasso.pick(note, tx, ty, tn), { t.id })
    T.same(Lasso.pick(note, { 120, 180, 180, 120 }, { 320, 320, 380, 380 }, 4), { img.id })
end)

T.case("locked elements are never picked, by the lasso or through their group", function()
    local note = new_note()
    local img = add(note, X.complete({ id = "i1", type = "image", x = 100, y = 100, width = 50, height = 50,
        locked = true }), { "g" })
    local s = stroke(note, { 100, 150 }, { 200, 220 }, { "g" })
    local xs, ys, n = loop(0, 0, 400, 400)
    T.same(Lasso.pick(note, xs, ys, n), { s.id })
    T.same(Selection.new(note, { s.id }).ids, { s.id })
    T.same(Selection.new(note, { img.id }).ids, { s.id })
    T.falsy(Selection.selectable(img))
    T.truthy(Selection.selectable(s))
end)

T.case("text inside a shape comes with its shape, never alone", function()
    local note = new_note()
    local r = box(note, 100, 100, 300, 200)
    local text = BoundText.new_text(note:next_id("text"), r, "hi", 20, "#1e1e1e", 1, clock())
    r.boundElements = BoundText.links(r, text.id)
    BoundText.fit(r, text)
    add(note, text)
    local xs, ys, n = loop(50, 50, 350, 250)
    T.same(Lasso.pick(note, xs, ys, n), { r.id })
    -- A small loop round the text alone, which misses the shape's middle.
    local tx, ty, tn = loop(text.x - 5, text.y - 5, text.x + text.width + 5, text.y + text.height + 5)
    T.same(Lasso.pick(note, tx, ty, tn), { r.id }, "the text sits in the middle of its shape")
    local sel = Selection.new(note, Lasso.pick(note, xs, ys, n))
    T.eq(#sel:with_text(), 2)
end)

T.case("a group is selected whole when the lasso picks any member", function()
    local note = new_note()
    local a = stroke(note, { 100, 110 }, { 100, 110 }, { "g" })
    local b = stroke(note, { 800, 810 }, { 800, 810 }, { "g" })
    local c = stroke(note, { 120, 130 }, { 100, 110 })
    local xs, ys, n = loop(50, 50, 200, 200)
    local picked = Lasso.pick(note, xs, ys, n)
    T.same(picked, { a.id, c.id })
    local sel = Selection.new(note, picked)
    T.same(ids_of(sel.ids), ids_of({ a.id, b.id, c.id }))
end)

T.case("a loop of fewer than three points or around nothing picks nothing", function()
    local note = new_note()
    box(note, 100, 100, 160, 140)
    T.same(Lasso.pick(note, { 0, 500 }, { 0, 500 }, 2), {})
    local xs, ys, n = loop(400, 400, 500, 500)
    T.same(Lasso.pick(note, xs, ys, n), {})
end)

T.case("several loose elements move and resize together", function()
    local note = new_note()
    local r = box(note, 100, 100, 200, 200)
    local s = stroke(note, { 300, 400 }, { 100, 200 })
    local xs, ys, n = loop(50, 50, 450, 250)
    local sel = Selection.new(note, Lasso.pick(note, xs, ys, n))
    T.eq(#sel.ids, 2)
    T.eq(sel:text_target(), nil)
    sel:begin_drag("inside", 0, 0)
    sel:drag_to(10, 20, 16, clock())
    local moved = sel:end_drag()
    T.eq(#moved, 2)
    T.eq(moved[1].new.x, 110)
    T.eq(moved[2].new.y, 120)
    for __, pair in ipairs(moved) do
        note:apply(Ink.change({ pair.old }, { pair.new }, true))
    end
    -- Stretch the pair to twice the width from the east side.
    local from = sel:box()
    sel:begin_drag("se", from[3], from[4])
    sel:drag_to(from[3] + 300, from[4], 16, clock())
    local resized = sel:end_drag()
    T.eq(#resized, 2)
    T.near(resized[1].new.width, 200, 0.5)
    T.near(resized[2].new.x, 110 + 400, 1)
end)
