local T = require("helper")
local Ink = require("kobodraw.ink")
local X = require("kobodraw.excalidraw")
local G = require("kobodraw.geometry")
local Selection = require("kobodraw.selection")

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

-- A note with one rectangle from (100, 100) to (200, 160), stroke width 2.
local function note_with_box()
    local note = new_note()
    local el = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 100, 100, 200, 160, 1, clock())
    note:apply(Ink.change({}, { el }))
    return note, el
end

local view = G.Viewport.new(0, 0, 1)

T.case("the frame lies a pad outside the elements and has four handles", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    T.same(sel:box(), { 99, 99, 201, 161 })
    local x, y, w, h = sel:frame(view)
    T.same({ x, y, w, h }, { 91, 91, 118, 78 })
    local names = {}
    for i, hd in ipairs(sel:handles(view)) do names[i] = hd.name end
    T.eq(table.concat(names, ","), "nw,ne,sw,se")
end)

T.case("a point is on a handle, inside the frame or outside", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    T.eq(sel:part_at(view, 92, 92), "nw")
    T.eq(sel:part_at(view, 208, 168), "se")
    T.eq(sel:part_at(view, 150, 130), "inside")
    T.eq(sel:part_at(view, 400, 400), nil)
end)

-- The frame of note_with_box at zoom 1 is 91, 91, 118 by 78; a handle
-- reaches 14 pixels past it.
local SCREEN = { 0, 0, 600, 800 }

T.case("the menu button sits above the top right corner, clear of the handle", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    local x, y, w, h = sel:button(view, SCREEN)
    T.same({ x, y, w, h }, { 209 + 14 - 56, 91 - 14 - 8 - 56, 56, 56 })
    T.truthy(Selection.BUTTON >= 56)
    -- Below the handle's square, apart from it by the gap.
    T.truthy(y + h <= 91 - 14 - Selection.BUTTON_GAP)
    T.eq(sel:part_at(view, x + 10, y + 10, SCREEN), "menu")
    T.eq(sel:part_at(view, x + w - 1, y + h - 1, SCREEN), "menu")
    -- Without bounds there is no button, and the spot is outside.
    T.eq(sel:button(view, nil), nil)
    T.eq(sel:part_at(view, x + 10, y + 10), nil)
    -- The handle and the inside keep working.
    T.eq(sel:part_at(view, 208, 92, SCREEN), "ne")
    T.eq(sel:part_at(view, 150, 130, SCREEN), "inside")
end)

T.case("the menu button goes below the frame without room above, and stays inside the area", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    -- An open top bar 40 pixels high.
    T.same({ sel:button(view, { 0, 40, 600, 800 }) }, { 167, 169 + 14 + 8, 56, 56 })
    -- A toggle in the way above.
    T.same({ sel:button(view, { 0, 0, 600, 800, avoid = { { 150, 0, 60, 80 } } }) }, { 167, 191, 56, 56 })
    -- The right edge of the screen pushes it left.
    T.same({ sel:button(view, { 0, 0, 200, 800 }) }, { 144, 13, 56, 56 })
    -- No room above nor below: at the top of the area, inside it.
    T.same({ sel:button(view, { 0, 40, 600, 240 }) }, { 167, 40, 56, 56 })
    -- And right of a toggle there.
    T.same({ sel:button(view, { 0, 40, 600, 240, avoid = { { 0, 0, 180, 100 } } }) }, { 180, 40, 56, 56 })
    -- Left of the toggles when they are in the top right corner and
    -- there is no room right of them.
    T.same({ sel:button(view, { 0, 40, 240, 240, avoid = { { 164, 0, 76, 152 } } }) }, { 108, 40, 56, 56 })
    -- A frame outside the drawable area has no button.
    T.eq(sel:button(view, { 300, 0, 600, 800 }), nil)
    T.eq(sel:button(view, { 0, 200, 600, 800 }), nil)
end)

T.case("the area of the selection covers the menu button", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    T.same({ sel:area(view) }, { 77, 77, 146, 106 })
    local ax, ay, aw, ah = sel:area(view, SCREEN)
    local bx, by, bw, bh = sel:button(view, SCREEN)
    T.truthy(ax <= bx and ay <= by and ax + aw >= bx + bw and ay + ah >= by + bh, "the button is in the area")
    T.truthy(ax <= 77 and ay <= 77 and ax + aw >= 223 and ay + ah >= 183, "the frame is in the area")
end)

T.case("the menu button hides while a drag preview shows", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    sel:begin_drag("inside", 150, 130)
    T.truthy(sel:button(view, SCREEN), "not before the pen moves")
    sel:drag_to(170, 150, 1, clock())
    T.eq(sel:button(view, SCREEN), nil)
    T.eq(sel:part_at(view, 190, 50, SCREEN), nil)
    sel:end_drag()
    T.truthy(sel:button(view, SCREEN), "back after the drag")
end)

T.case("the middle of a small selection moves it, its corners still resize it", function()
    local note = new_note()
    local el = X.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, 100, 100, 110, 106, 1, clock())
    note:apply(Ink.change({}, { el }))
    local sel = Selection.new(note, { el.id })
    local x, y, w, h = sel:frame(view)
    T.eq(sel:part_at(view, x + w / 2, y + h / 2), "inside")
    T.eq(sel:part_at(view, x + 2, y + 2), "nw")
    T.eq(sel:part_at(view, x - 30, y - 30), "nw")
    T.eq(sel:part_at(view, x + w + 30, y + h + 30), "se")
    T.eq(sel:part_at(view, x + w + 50, y + h + 50), nil)
end)

T.case("dragging inside moves the elements", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    sel:begin_drag("inside", 150, 130)
    T.eq(sel:end_drag(), nil)
    sel:begin_drag("inside", 150, 130)
    sel:drag_to(180, 120, 16, clock())
    T.truthy(sel:hidden()[el.id])
    T.same(sel:box(), { 129, 89, 231, 151 })
    local changed = sel:end_drag()
    T.eq(#changed, 1)
    T.eq(changed[1].old, el)
    T.eq(changed[1].new.id, el.id)
    T.eq(changed[1].new.x, 130)
    T.eq(changed[1].new.y, 90)
    T.eq(changed[1].new.width, 100)
    T.truthy(changed[1].new.updated > el.updated)
    T.eq(el.x, 100)
    T.eq(sel:hidden(), nil)
end)

T.case("dragging a handle resizes and never turns the box inside out", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id })
    sel:begin_drag("se", 201, 161)
    sel:drag_to(301, 221, 16, clock())
    local grown = sel:end_drag()[1].new
    T.near(grown.x, 100, 0.01)
    T.near(grown.width, 200, 0.01)
    T.near(grown.height, 120, 0.01)
    sel:begin_drag("nw", 99, 99)
    sel:drag_to(900, 900, 16, clock())
    T.same(sel:box(), { 183, 143, 201, 161 })
end)

T.case("with a picture selected a corner keeps the proportions, out, in and at the minimum", function()
    local note = new_note()
    local pic = X.image(note:next_id("image"), "0123456789abcdef0123456789abcdef01234567", 100, 100, 200, 100, 1,
        clock())
    local s = X.freedraw("s1", "#1e1e1e", 2, { 320, 340 }, { 150, 180 }, { 0.5, 0.5 }, 1, clock())
    note:apply(Ink.change({}, { pic, s }))
    local sel = Selection.new(note, { pic.id })
    T.same(sel.ids, { pic.id }, "a selection holds a picture")
    local function ratio(el)
        return el.width / el.height
    end
    -- Outward from the south east corner, pulled more in x than in y.
    sel:begin_drag("se", 300, 200)
    sel:drag_to(500, 220, 16, clock())
    local out = sel:end_drag()[1].new
    T.near(ratio(out), 2, 0.001)
    T.same({ out.x, out.y }, { 100, 100 }, "the opposite corner stays")
    T.truthy(out.width > 200 and out.width < 400, "between the pulls in x and in y: " .. out.width)
    -- Inward from the north west corner.
    sel:begin_drag("nw", 100, 100)
    sel:drag_to(150, 120, 16, clock())
    local inward = sel:end_drag()[1].new
    T.near(ratio(inward), 2, 0.001)
    T.near(inward.x + inward.width, 300, 0.01, "the south east corner stays")
    T.near(inward.y + inward.height, 200, 0.01)
    T.truthy(inward.width < 200)
    -- Past the opposite corner: the shorter side stops at the minimum.
    sel:begin_drag("ne", 300, 100)
    sel:drag_to(-500, 900, 16, clock())
    local least = sel:end_drag()[1].new
    T.near(least.height, 16, 0.01)
    T.near(least.width, 32, 0.01)
    -- With a stroke beside it the whole selection keeps its proportions.
    local both = Selection.new(note, { pic.id, s.id })
    local from = both:box()
    both:begin_drag("se", from[3], from[4])
    both:drag_to(from[3] + 100, from[4], 16, clock())
    local pair = both:end_drag()
    local to = nil
    for _, p in ipairs(pair) do
        to = G.box_union(to, Ink.element_frame(p.new))
    end
    local f0 = nil
    for _, el in ipairs({ pic, s }) do
        f0 = G.box_union(f0, Ink.element_frame(el))
    end
    T.near((to[3] - to[1]) / (to[4] - to[2]), (f0[3] - f0[1]) / (f0[4] - f0[2]), 0.01)
    -- Without a picture a corner still stretches freely.
    local alone = Selection.new(note, { s.id })
    local b = alone:box()
    alone:begin_drag("se", b[3], b[4])
    alone:drag_to(b[3] + 100, b[4], 16, clock())
    local stretched = alone:end_drag()[1].new
    T.near(stretched.height, s.height, 0.01)
end)

T.case("a stroke keeps its shape when resized and text scales its font", function()
    local note = new_note()
    local s = X.freedraw("s1", "#1e1e1e", 2, { 10, 20, 30 }, { 10, 30, 10 }, { 0.5, 0.5, 0.5 }, 1, clock())
    local big = X.resized(s, { 10, 10, 30, 30 }, { 10, 10, 50, 70 }, clock())
    T.same({ big.x, big.y }, { 10, 10 })
    T.same(big.points[2], { 20, 60 })
    T.same(big.points[3], { 40, 0 })
    T.eq(big.width, 40)
    T.eq(#s.points, 3)
    T.same(s.points[2], { 10, 20 })
    local t = X.text("t1", "#1e1e1e", 0, 0, "hi", 20, 1, clock())
    local half = X.resized(t, { 0, 0, 24, 25 }, { 0, 0, 12, 12.5 }, clock())
    T.eq(half.fontSize, 10)
    T.eq(half.version, t.version + 1)
end)

T.case("pruning forgets elements that left the note", function()
    local note, el = note_with_box()
    local sel = Selection.new(note, { el.id, "gone" })
    T.eq(sel:prune(), 1)
    note:undo()
    T.eq(sel:prune(), 0)
    T.eq(sel:frame(view), nil)
end)

T.case("a move is one undo step that sends an update", function()
    local note, el = note_with_box()
    local moved = X.moved(el, 5, 5, clock())
    local change = note:apply(Ink.change({ el }, { moved }, true))
    local msgs = Ink.change_messages(note.id, change)
    T.eq(#msgs, 1)
    T.eq(msgs[1].t, "update")
    T.eq(note.by_id[el.id].x, 105)
    note:undo()
    T.eq(note.by_id[el.id].x, 100)
end)

T.case("a selection is of pictures only when every element left in it is a picture", function()
    local note, box = note_with_box()
    local pic = X.image(note:next_id("image"), "f1", 0, 0, 50, 40, 1, clock())
    note:apply(Ink.change({}, { pic }))
    T.truthy(Selection.new(note, { pic.id }):pictures_only())
    T.falsy(Selection.new(note, { pic.id, box.id }):pictures_only())
    T.falsy(Selection.new(note, { box.id }):pictures_only())
    local gone = Selection.new(note, { pic.id })
    note:undo()
    T.falsy(gone:pictures_only(), "nothing left is not pictures only")
end)
