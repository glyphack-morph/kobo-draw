-- Elements turned on the computer (Excalidraw's angle, radians, clockwise
-- around the middle of the element's frame): their boxes, hit tests, the
-- lasso, the selection and its resize, the pixel eraser's pieces and the
-- growth of a box written into all follow the turn, and the angle stays.

local T = require("helper")
local Ink = require("kobodraw.ink")
local Lasso = require("kobodraw.lasso")
local Selection = require("kobodraw.selection")
local WriteBox = require("kobodraw.writebox")
local X = require("kobodraw.excalidraw")
local G = require("kobodraw.geometry")

local pi = math.pi

local function clock() return 1762700500123 end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000, clock = clock }
end

local function add(note, el, angle)
    el.angle = angle
    note:apply(Ink.change({}, { el }))
    return el
end

local function stroke(note, xs, ys)
    local ps = {}
    for i = 1, #xs do ps[i] = 0.5 end
    return X.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, xs, ys, ps, note:next_seed(), clock())
end

local function near_box(got, want, eps, msg)
    for i = 1, 4 do
        T.near(got[i], want[i], eps or 1e-6, (msg or "box") .. " [" .. i .. "]")
    end
end

-- Where the points of a stroke, line or arrow show, turned with it, as
-- lists xs and ys.
local function shown_points(el)
    local f = Ink.element_frame(el)
    local px, py = Ink.pivot(el, f)
    local xs, ys = {}, {}
    for i, p in ipairs(el.points) do
        xs[i], ys[i] = G.rotate(el.x + p[1], el.y + p[2], px, py, el.angle or 0)
    end
    return xs, ys
end

T.case("the box of a turned element holds what it shows", function()
    local note = new_note()
    local r = add(note, X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 100, 50, 1, 1), pi / 2)
    near_box(note:bbox(r), { 24, -26, 76, 76 }, 1e-6, "rectangle a quarter turned")
    local e = add(note, X.box("e1", "ellipse", "#1e1e1e", 2, 0, 0, 100, 50, 1, 1), pi / 4)
    local ex, ey = math.sqrt(2500 / 2 + 625 / 2), math.sqrt(2500 / 2 + 625 / 2)
    near_box(note:bbox(e), { 50 - ex - 1, 25 - ey - 1, 50 + ex + 1, 25 + ey + 1 }, 1e-6, "ellipse")
    local d = add(note, X.box("d1", "diamond", "#1e1e1e", 2, 0, 0, 100, 50, 1, 1), pi / 2)
    near_box(note:bbox(d), { 24, -26, 76, 76 }, 1e-6, "diamond")
    local s = add(note, stroke(note, { 0, 100 }, { 0, 0 }), pi / 2)
    near_box(note:bbox(s), { 49, -51, 51, 51 }, 1e-6, "stroke")
    -- Not turned: as before.
    local flat = add(note, X.box("r2", "rectangle", "#1e1e1e", 2, 0, 0, 100, 50, 1, 1), 0)
    T.same(note:bbox(flat), { -1, -1, 101, 51 })
    -- The spatial index finds the turned shape where it shows.
    local found = {}
    for _, el in ipairs(note:elements_in_box({ 45, 60, 55, 70 })) do found[el.id] = true end
    T.truthy(found.r1 and found.d1 and not found.r2, "found where it shows")
end)

T.case("hit tests take the turn: the erasers and a resting pen find a turned element where it shows", function()
    local note = new_note()
    -- 100 by 20, a quarter turned around (50, 10): it shows from x 40 to 60
    -- and from y -40 to 60.
    local r = add(note, X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 100, 20, 1, 1), pi / 2)
    T.eq(#note:hit_test(50, -38, 4), 1, "near its top end")
    T.eq(#note:hit_test(59, 0, 4), 1, "near its right side")
    T.eq(#note:hit_test(95, 10, 4), 0, "where its right end was before the turn")
    T.eq(#note:hit_test(50, 10, 4), 0, "its inside, without a fill")
    local s = add(note, stroke(note, { 200, 300 }, { 0, 0 }), pi / 2)
    T.eq(note:hit_test(250, 45, 4)[1], s, "a turned stroke where it shows")
    T.eq(#note:hit_test(210, 0, 4), 0, "and not where it was")
    local t = add(note, X.text("t1", "#1e1e1e", 400, 0, "hello there", 20, 1, 1), pi / 2)
    local cx, cy = 400 + t.width / 2, t.height / 2
    T.eq(note:hit_test(cx, cy + t.width / 2 - 2, 1)[1], t, "a turned text along its turned box")
    T.eq(#note:hit_test(400 + 2, cy, 1), 0, "and not at the start of its line")
    T.truthy(r)
end)

T.case("the lasso judges a turned element where it shows", function()
    local note = new_note()
    local s = add(note, stroke(note, { 0, 20, 40, 60, 80, 100 }, { 0, 0, 0, 0, 0, 0 }), pi / 2)
    -- Shown from (50, -50) to (50, 50).
    local around_shown = { { 30, -60 }, { 70, -60 }, { 70, 60 }, { 30, 60 } }
    local around_old = { { -10, -10 }, { 110, -10 }, { 110, 10 }, { -10, 10 } }
    local function loop(pts)
        local xs, ys = {}, {}
        for i, p in ipairs(pts) do xs[i], ys[i] = p[1], p[2] end
        return xs, ys, #pts
    end
    T.truthy(Lasso.encloses(s, loop(around_shown)), "a loop round where it shows")
    T.falsy(Lasso.encloses(s, loop(around_old)), "a loop round where it was")
    -- A text turned around its stored box: its middle stays.
    local t = add(note, X.text("t1", "#1e1e1e", 300, 0, "hi", 20, 1, 1), 1.2)
    local mx, my = 300 + t.width / 2, t.height / 2
    T.truthy(Lasso.encloses(t, loop({ { mx - 2, my - 2 }, { mx + 2, my - 2 }, { mx + 2, my + 2 }, { mx - 2, my + 2 } })))
end)

T.case("the selection frame holds a turned element, and a resize keeps the turn and the proportions", function()
    local note = new_note()
    local r = add(note, X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 100, 20, 1, 1), pi / 6)
    local sel = Selection.new(note, { r.id })
    T.same(sel:box(), note:bbox(r), "the frame is the turned box")
    local from = Ink.turned_frame(r)
    -- Drag the south east corner out by 30 to the right only.
    sel:begin_drag("se", from[3], from[4])
    sel:drag_to(from[3] + 30, from[4], 1, clock())
    local out = sel:end_drag()
    local new = out[1].new
    T.near(new.angle, pi / 6, 1e-12, "the angle stays")
    local k = new.width / r.width
    T.truthy(k > 1, "it grew")
    T.near(new.height / r.height, k, 1e-3, "evenly")
    local to = Ink.turned_frame(new)
    -- The north west corner of the turned box stays, the rest scales.
    T.near(to[1], from[1], 0.02)
    T.near(to[2], from[2], 0.02)
    T.near(to[3] - to[1], (from[3] - from[1]) * k, 0.05)
    T.near(to[4] - to[2], (from[4] - from[2]) * k, 0.05)
    -- A move keeps the angle too.
    local sel2 = Selection.new(note, { r.id })
    sel2:begin_drag("inside", 0, 0)
    sel2:drag_to(10, 5, 1, clock())
    T.eq(sel2:end_drag()[1].new.angle, pi / 6)
end)

T.case("a turned text in a resize lands with its middle where the resize takes it", function()
    local note = new_note()
    local t = add(note, X.text("t1", "#1e1e1e", 0, 0, "hello", 20, 1, 1), pi / 2)
    local frame = Ink.turned_frame(t)
    local sel = Selection.new(note, { t.id })
    sel:begin_drag("se", frame[3], frame[4])
    sel:drag_to(frame[3] + 40, frame[4] + 40, 1, clock())
    local new = sel:end_drag()[1].new
    local to = Ink.turned_frame(new)
    T.near(to[1], frame[1], 0.05, "the north west corner stays")
    T.near(to[2], frame[2], 0.05)
    T.near(new.angle, pi / 2, 1e-12)
end)

T.case("the pixel eraser cuts a turned stroke where it shows, and the pieces stay there, turned", function()
    local note = new_note()
    local xs, ys = {}, {}
    for i = 0, 10 do xs[#xs + 1] = i * 10; ys[#ys + 1] = 0 end
    -- Shown from (50, -50) to (50, 50).
    local s = add(note, stroke(note, xs, ys), pi / 2)
    T.eq(note:erase_pixels(10, 0, 4), nil, "where the stroke was before the turn")
    local changes = note:erase_pixels(50, 0, 12)
    T.truthy(changes, "where it shows")
    local added = changes[1].added
    T.eq(#added, 2)
    local want = { { -50, -20 }, { 20, 50 } }
    for i, piece in ipairs(added) do
        T.eq(piece.angle, pi / 2, "a piece keeps the angle")
        local px, py = shown_points(piece)
        for k = 1, #px do
            T.near(px[k], 50, 1e-6, "piece " .. i .. " point " .. k .. " x")
        end
        T.near(py[1], want[i][1], 1e-6, "piece " .. i .. " starts where it showed")
        T.near(py[#py], want[i][2], 1e-6, "piece " .. i .. " ends where it showed")
    end
end)

T.case("the angle survives saving and loading", function()
    local note = new_note()
    add(note, X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 100, 20, 1, 1), 0.7853981633974483)
    local json = require("kobodraw.json")
    local back = Ink.note_from_table(json.decode(json.encode(note:to_table())), clock)
    T.near(back.by_id.r1.angle, 0.7853981633974483, 1e-13)
end)

T.case("a turned box written into grows in its own frame and keeps its place", function()
    local note = new_note()
    -- 200 by 100, a quarter turned around (100, 50): shows from x 50 to 150
    -- and from y -50 to 150.
    local box = add(note, X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 200, 100, 1, 1), pi / 2)
    local inside = stroke(note, { 100, 100 }, { 120, 135 })
    T.eq(WriteBox.grown(box, { inside }), nil, "ink inside where the box shows")
    local below = stroke(note, { 100, 100 }, { 120, 170 })
    local grown = WriteBox.grown(box, { below })
    T.truthy(grown, "ink below where it shows grows it")
    T.near(grown.angle, pi / 2, 1e-12)
    T.eq(grown.height, box.height, "only along its own width")
    T.truthy(grown.width > box.width)
    -- Its other end, the top of the turned box at y -50, stays.
    local to = Ink.turned_frame(grown)
    T.near(to[2], -50, 0.02, "the far end stays")
    T.truthy(to[4] >= 170 + WriteBox.PAD, "the near end clears the ink")
    T.near(to[1], 50, 0.02)
    T.near(to[3], 150, 0.02)
end)
