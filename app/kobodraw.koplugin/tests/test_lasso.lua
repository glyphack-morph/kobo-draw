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

T.case("a box and a text count by the middle of their box", function()
    local note = new_note()
    local r = box(note, 100, 100, 300, 200)
    local t = add(note, X.text(note:next_id("text"), "#1e1e1e", 400, 100, "hello", 20, 1, clock()))
    -- A loop around the left half of the rectangle misses its middle.
    T.same(Lasso.pick(note, { 90, 190, 190, 90 }, { 90, 90, 210, 210 }, 4), {})
    -- A loop over its middle only picks it.
    T.same(Lasso.pick(note, { 180, 220, 220, 180 }, { 130, 130, 170, 170 }, 4), { r.id })
    local tx, ty, tn = loop(380, 80, 500, 140)
    T.same(Lasso.pick(note, tx, ty, tn), { t.id })
end)

-- A picture as the tablet stores it: locked, customData `custom`.
local function picture(note, x, y, w, h, custom, groups)
    return add(note, X.image(note:next_id("image"), "0123456789abcdef0123456789abcdef01234567", x, y, w, h, 1,
        clock(), custom), groups)
end

T.case("a picture is picked only when the loop goes round all of it", function()
    local note = new_note()
    local img = picture(note, 100, 300, 100, 100)
    T.truthy(img.locked, "stored locked")
    -- Round its middle only, as a box would be picked.
    T.same(Lasso.pick(note, { 120, 180, 180, 120 }, { 320, 320, 380, 380 }, 4), {})
    -- Round three of its corners.
    T.same(Lasso.pick(note, { 90, 210, 210, 150, 90 }, { 290, 290, 410, 410, 350 }, 5), {})
    -- Round all of it, just outside its edges.
    T.same(Lasso.pick(note, { 99, 201, 201, 99 }, { 299, 299, 401, 401 }, 4), { img.id })
    local xs, ys, n = loop(60, 260, 240, 440)
    T.same(Lasso.pick(note, xs, ys, n), { img.id })
    -- An open loop is closed with a straight line, as for ink.
    T.same(Lasso.pick(note, { 90, 210, 210, 90 }, { 290, 290, 410, 410 }, 4), { img.id })
    T.truthy(img.locked, "the flag stays")
    -- The Mac screen picture and a picture drawn on in a card are pictures
    -- like any other.
    local screen = picture(note, 500, 300, 100, 60, { kobodraw_role = "screen" })
    T.same(Lasso.pick(note, { 490, 610, 610, 490 }, { 290, 290, 370, 370 }, 4), { screen.id })
end)

T.case("a turned picture needs its turned corners inside", function()
    local note = new_note()
    -- 200 by 20, turned a quarter: it stands 20 wide and 200 high round
    -- its middle (200, 110).
    local img = picture(note, 100, 100, 200, 20)
    img.angle = math.pi / 2
    note.boxes[img] = nil
    note.index = nil
    -- Round the box it has unturned: its turned ends stick out.
    T.same(Lasso.pick(note, { 95, 305, 305, 95 }, { 95, 95, 125, 125 }, 4), {})
    -- Round where it shows turned.
    T.same(Lasso.pick(note, { 185, 215, 215, 185 }, { 5, 5, 215, 215 }, 4), { img.id })
end)

T.case("card headers and other locked elements are never picked, by the lasso or through their group", function()
    local note = new_note()
    local header = picture(note, 100, 100, 50, 50, { kobodraw_card = { id = "c1", part = "picture" } }, { "g" })
    local label = add(note, X.text(note:next_id("text"), "#868e96", 100, 20, "Ch. 1, p. 4", 20, 1, clock()), { "g" })
    label.locked = true
    local s = stroke(note, { 100, 150 }, { 200, 220 }, { "g" })
    local xs, ys, n = loop(0, 0, 400, 400)
    T.same(Lasso.pick(note, xs, ys, n), { s.id })
    T.same(Selection.new(note, { s.id }).ids, { s.id })
    -- Made from a locked element (a tap with Select), a selection holds
    -- the locked members of the group as well.
    T.same(Selection.new(note, { header.id, label.id }).ids, { header.id, label.id, s.id })
    T.falsy(Selection.keeps(header))
    T.falsy(Selection.keeps(label))
    T.truthy(Selection.keeps(s))
end)

T.case("frames, embeds and kinds the tablet does not draw are never picked, by the lasso or through their group", function()
    local note = new_note()
    local s = stroke(note, { 100, 150 }, { 200, 220 }, { "g" })
    local hidden = {}
    for i, t in ipairs({ "frame", "magicframe", "embeddable", "iframe", "sticker" }) do
        hidden[i] = add(note, X.complete({ id = t, type = t, x = 50, y = 150, width = 200, height = 100 }), { "g" })
        T.falsy(Selection.keeps(hidden[i]), t)
        T.falsy(Selection.selectable(hidden[i]), t)
    end
    local xs, ys, n = loop(0, 0, 400, 400)
    T.same(Lasso.pick(note, xs, ys, n), { s.id })
    T.same(Selection.new(note, { s.id }).ids, { s.id })
    T.same(Selection.new(note, { "frame", "iframe" }).ids, { s.id })
end)

T.case("a picture comes along with its group; a pen hold never selects one", function()
    local note = new_note()
    local img = picture(note, 100, 100, 50, 50, nil, { "g" })
    local s = stroke(note, { 300, 350 }, { 200, 220 }, { "g" })
    -- A loop round the stroke alone selects the group, picture included.
    local xs, ys, n = loop(280, 180, 370, 240)
    T.same(Lasso.pick(note, xs, ys, n), { s.id })
    T.same(ids_of(Selection.new(note, { s.id }).ids), ids_of({ img.id, s.id }))
    T.falsy(Selection.selectable(img), "not by a resting pen or a tap")
    T.truthy(Selection.picture(img))
    T.truthy(Selection.keeps(img))
    -- An image the Mac added without the flag follows the same rules.
    local open = add(note, X.complete({ id = "i9", type = "image", x = 500, y = 100, width = 50, height = 50,
        fileId = "0123456789abcdef0123456789abcdef01234567" }))
    T.falsy(open.locked)
    T.falsy(Selection.selectable(open))
    T.same(Lasso.pick(note, { 520, 530, 530, 520 }, { 120, 120, 130, 130 }, 4), {})
    T.same(Lasso.pick(note, { 490, 560, 560, 490 }, { 90, 90, 160, 160 }, 4), { open.id })
    T.falsy(Ink.element_hit(open, 525, 125, 10), "the eraser passes through it")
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

T.case("a point the screen does not show is never inside", function()
    local note = new_note()
    -- Above y = 100 lies an open bar.
    local function visible(__, y) return y >= 100 end
    local hidden = stroke(note, { 100, 120, 140 }, { 50, 55, 60 })
    local half = stroke(note, { 100, 120, 140, 160 }, { 50, 60, 150, 160 })
    local shown = stroke(note, { 100, 120, 140 }, { 150, 155, 160 })
    local r = box(note, 200, 40, 260, 80)
    local xs, ys, n = { 50, 300, 300, 50 }, { 0, 0, 200, 200 }, 4
    T.same(Lasso.pick(note, xs, ys, n), { hidden.id, half.id, shown.id, r.id })
    T.same(Lasso.pick(note, xs, ys, n, visible), { half.id, shown.id })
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
