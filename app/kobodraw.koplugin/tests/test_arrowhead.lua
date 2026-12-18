local T = require("helper")
local Arrowhead = require("kobodraw.arrowhead")
local X = require("kobodraw.excalidraw")
local Style = require("kobodraw.style")
local codec = require("kobodraw.jsoncodec")

-- An arrow through the given points, sharp unless `round`.
local function arrow(points, start_head, end_head, round)
    local el = X.linear("a1", "arrow", "#1e1e1e", 2, 0, 0, 1, 0, 1, 1000)
    el.points = codec.array(points)
    el.startArrowhead = start_head or codec.null
    el.endArrowhead = end_head or codec.null
    if not round then
        el.roundness = codec.null
    end
    return el
end

T.case("arrowhead names follow Excalidraw, with old names read as new ones", function()
    T.eq(Arrowhead.normalize(codec.null), nil)
    T.eq(Arrowhead.normalize(nil), nil)
    T.eq(Arrowhead.normalize("none"), nil)
    T.eq(Arrowhead.normalize("dot"), "circle")
    T.eq(Arrowhead.normalize("crowfoot_many"), "cardinality_many")
    T.eq(Arrowhead.normalize("triangle_outline"), "triangle_outline")
    T.eq(Arrowhead.size("arrow"), 25)
    T.eq(Arrowhead.size("diamond_outline"), 12)
    T.eq(Arrowhead.size("bar"), 15)
    T.eq(Arrowhead.size("circle"), 15)
    T.eq(Arrowhead.angle("bar"), 90)
    T.eq(Arrowhead.angle("triangle"), 25)
    T.eq(Arrowhead.angle("arrow", 25), 20)
    T.eq(Arrowhead.angle("arrow", 10), 30)
    T.eq(Arrowhead.angle("arrow", 0), 30)
end)

T.case("a long arrow gets the full arrowhead with sides 20 degrees off the shaft", function()
    local s = Arrowhead.shape(arrow({ { 0, 0 }, { 100, 0 } }, nil, "arrow"), "end")
    T.eq(s.kind, "arrow")
    T.eq(s.size, 25)
    local l = s.lines
    T.near(l[1], 100 - 25 * math.cos(math.rad(20)), 1e-9)
    T.near(math.abs(l[2]), 25 * math.sin(math.rad(20)), 1e-9)
    T.same({ l[3], l[4], l[7], l[8] }, { 100, 0, 100, 0 })
    T.eq(Arrowhead.shape(arrow({ { 0, 0 }, { 100, 0 } }, nil, "arrow"), "start"), nil)
end)

T.case("a short last segment shrinks the arrowhead and opens an arrow wider", function()
    local s = Arrowhead.shape(arrow({ { 0, 0 }, { 20, 0 } }, nil, "arrow"), "end")
    T.eq(s.size, 10)
    T.near(s.lines[1], 20 - 10 * math.cos(math.rad(30)), 1e-9)
    local d = Arrowhead.shape(arrow({ { 0, 0 }, { 20, 0 } }, nil, "diamond"), "end")
    T.eq(d.size, 5)
end)

T.case("the start arrowhead sits on the first point and points away from the second", function()
    local s = Arrowhead.shape(arrow({ { 0, 0 }, { 0, 100 } }, "triangle", nil), "start")
    T.eq(s.size, 15)
    T.truthy(s.filled)
    T.same({ s.points[1], s.points[2] }, { 0, 0 })
    T.near(s.points[4], 15 * math.cos(math.rad(25)), 1e-9)
    T.near(s.points[6], 15 * math.cos(math.rad(25)), 1e-9)
end)

T.case("circles sit on the tip and grow with the stroke, diamonds reach back twice their size", function()
    local el = arrow({ { 0, 0 }, { 100, 0 } }, "dot", "diamond_outline")
    local c = Arrowhead.shape(el, "start")
    T.eq(c.kind, "circle")
    T.same({ c.cx, c.cy, c.diameter }, { 0, 0, 15 })
    el.strokeWidth = 4
    T.eq(Arrowhead.shape(el, "start").diameter, 17)
    local d = Arrowhead.shape(el, "end")
    T.truthy(d.outline)
    T.falsy(d.filled)
    T.same({ d.points[1], d.points[2], d.points[5], d.points[6] }, { 100, 0, 76, 0 })
end)

T.case("an arrowhead grows past a short last segment of a sharp bent arrow only", function()
    local points = { { 0, 0 }, { 100, 0 }, { 110, 0 } }
    T.eq(Arrowhead.shape(arrow(points, nil, "triangle"), "end").size, 15)
    T.eq(Arrowhead.shape(arrow(points, nil, "arrow"), "end").size, 12.5)
    T.eq(Arrowhead.shape(arrow(points, nil, "triangle", true), "end").size, 5)
    T.eq(Arrowhead.shape(arrow(points, nil, "circle", true), "end").size, 15)
    -- A right angle: the triangle's base may rest on the segment before.
    local bent = { { 0, 0 }, { 100, 0 }, { 100, 10 } }
    local want = 10 * math.sin(math.pi / 2) / math.sin(math.pi / 2 - math.rad(25))
    T.near(Arrowhead.shape(arrow(bent, nil, "triangle"), "end").size, math.min(15, want), 1e-9)
end)

T.case("arrowheads are style rows that only arrows take", function()
    local el = arrow({ { 0, 0 }, { 100, 0 } }, "dot", "arrow")
    T.eq(Style.get(el, "startArrowhead"), "circle")
    T.eq(Style.get(el, "endArrowhead"), "arrow")
    Style.set(el, "endArrowhead", "none")
    T.truthy(codec.is_null(el.endArrowhead))
    T.eq(Style.get(el, "endArrowhead"), "none")
    local styled = Style.apply(arrow({ { 0, 0 }, { 100, 0 } }), Style.new{ startArrowhead = "bar" })
    T.eq(styled.startArrowhead, "bar")
    T.eq(styled.endArrowhead, "arrow")
    local line = Style.apply(X.linear("l1", "line", "#1e1e1e", 2, 0, 0, 10, 0, 1, 1000),
        Style.new{ startArrowhead = "bar" })
    T.truthy(codec.is_null(line.startArrowhead))
    T.falsy(Style.applies("line", "endArrowhead"))
    local copy = Style.restyled(styled, "endArrowhead", "triangle", 2000)
    T.eq(copy.endArrowhead, "triangle")
    T.eq(Style.restyled(copy, "endArrowhead", "triangle", 3000), nil)
end)

T.case("an arrow without an arrowhead encodes null as Excalidraw does", function()
    local el = Style.apply(arrow({ { 0, 0 }, { 100, 0 } }), Style.new{ endArrowhead = "none" })
    local json = codec.encode(el)
    T.truthy(json:find('"endArrowhead":null', 1, true), json)
    T.truthy(json:find('"startArrowhead":null', 1, true), json)
end)

T.case("arrowheads survive saving a note and reading it back", function()
    local Ink = require("kobodraw.ink")
    local note = Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1, updated = 1,
        clock = function() return 1000 end }
    local el = arrow({ { 0, 0 }, { 100, 0 } }, "triangle_outline", nil)
    note:apply(Ink.change({}, { el }))
    local back = assert(Ink.note_from_table(codec.decode(codec.encode(note:to_table()))))
    local got = back.by_id[el.id]
    T.eq(got.startArrowhead, "triangle_outline")
    -- The pure Lua decoder reads null as a missing field, which gets the
    -- default back (as roundness does); lua-rapidjson, which KOReader
    -- ships, keeps null.
    if codec.backend == "rapidjson" then
        T.truthy(codec.is_null(got.endArrowhead))
        T.eq(Style.get(got, "endArrowhead"), "none")
    end
end)

-- Runs fn with Arrowhead.factor at f, as the renderer sets it.
local function at_factor(f, fn)
    local old = Arrowhead.factor
    Arrowhead.factor = f
    local ok, err = pcall(fn)
    Arrowhead.factor = old
    assert(ok, err)
end

T.case("the tablet draws heads bigger by the shape width multiplier, capped at half the last segment", function()
    for _, f in ipairs({ 2, 3 }) do
        at_factor(f, function()
            T.eq(Arrowhead.size("arrow"), 25 * f)
            T.eq(Arrowhead.size("bar"), 15 * f)
            T.eq(Arrowhead.size("diamond"), 12 * f)
            T.eq(Arrowhead.reach(), 16 * f)
            T.eq(Arrowhead.angle("arrow", 25 * f), 20)
            T.eq(Arrowhead.angle("arrow", 10 * f), 30)
            local s = Arrowhead.shape(arrow({ { 0, 0 }, { 300, 0 } }, nil, "arrow"), "end")
            T.eq(s.size, 25 * f)
            T.near(s.lines[1], 300 - 25 * f * math.cos(math.rad(20)), 1e-9)
            T.near(math.abs(s.lines[2]), 25 * f * math.sin(math.rad(20)), 1e-9)
            -- 100 units: the arrow head is capped at 50, a diamond at 25.
            T.eq(Arrowhead.shape(arrow({ { 0, 0 }, { 100, 0 } }, nil, "arrow"), "end").size, math.min(25 * f, 50))
            T.eq(Arrowhead.shape(arrow({ { 0, 0 }, { 100, 0 } }, nil, "diamond"), "end").size, math.min(12 * f, 25))
            local el = arrow({ { 0, 0 }, { 300, 0 } }, "circle", "bar")
            el.strokeWidth = 4
            T.eq(Arrowhead.shape(el, "start").diameter, 15 * f + 2 * f)
            local b = Arrowhead.shape(el, "end")
            T.near(math.abs(b.lines[2]), 15 * f, 1e-9)
        end)
    end
    at_factor(3, function()
        local s = Arrowhead.shape(arrow({ { 0, 0 }, { 100, 0 } }, nil, "arrow"), "end")
        T.near(Arrowhead.angle("arrow", s.size), 20 + 10 * (75 - 50) / (75 - 30), 1e-9)
    end)
end)

-- Every number of a shape times f.
local function scaled(shape, f)
    local out = {}
    for k, v in pairs(shape) do
        if type(v) == "number" then
            out[k] = v * f
        elseif type(v) == "table" then
            out[k] = scaled(v, f)
        else
            out[k] = v
        end
    end
    return out
end

local function near_same(a, b, path)
    for k, v in pairs(b) do
        if type(v) == "number" then
            T.near(a[k], v, 1e-6, path .. "." .. tostring(k))
        elseif type(v) == "table" then
            near_same(a[k], v, path .. "." .. tostring(k))
        else
            T.eq(a[k], v, path .. "." .. tostring(k))
        end
    end
end

T.case("a head at factor f is Excalidraw's head on the arrow made f times smaller, made f times bigger", function()
    local shapes = {
        { { 0, 0 }, { 300, 0 } }, { { 0, 0 }, { 40, 30 } }, { { 0, 0 }, { 100, 0 }, { 110, 0 } },
        { { 0, 0 }, { 100, 0 }, { 100, 12 } }, { { 0, 0 }, { 60, 0 }, { 20, 9 } },
    }
    for _, f in ipairs({ 2, 3, 2.5 }) do
        for _, pts in ipairs(shapes) do
            for _, kind in ipairs(Arrowhead.KINDS) do
                for _, round in ipairs({ false, true }) do
                    if kind ~= "none" then
                        local small = {}
                        for i, p in ipairs(pts) do
                            small[i] = { p[1] / f, p[2] / f }
                        end
                        local el, el1 = arrow(pts, nil, kind, round), arrow(small, nil, kind, round)
                        local want = scaled(Arrowhead.shape(el1, "end"), f)
                        at_factor(f, function()
                            near_same(Arrowhead.shape(el, "end"), want, kind .. " f" .. f)
                        end)
                    end
                end
            end
        end
    end
end)

T.case("the box of an arrow covers its heads as drawn, at every factor, kind, direction and length", function()
    local Ink = require("kobodraw.ink")
    local function covers(box, x, y, r, what)
        T.truthy(x - r >= box[1] - 1e-9 and x + r <= box[3] + 1e-9
            and y - r >= box[2] - 1e-9 and y + r <= box[4] + 1e-9, what)
    end
    for _, f in ipairs({ 1, 2, 3, 4 }) do
        at_factor(f, function()
            for _, len in ipairs({ 12, 40, 80, 100, 300 }) do
                for a = 0, 330, 30 do
                    local dx, dy = len * math.cos(math.rad(a)), len * math.sin(math.rad(a))
                    for _, kind in ipairs(Arrowhead.KINDS) do
                        for _, w in ipairs({ 1, 2, 4 }) do
                            for _, pts in ipairs({ { { 0, 0 }, { dx, dy } },
                                { { 0, 0 }, { 200, 0 }, { 200 + dx, dy } } }) do
                                local el = arrow(pts, kind ~= "none" and kind or nil, kind)
                                el.x, el.y, el.strokeWidth = 500, 400, w
                                local box = Ink.element_bbox(el)
                                local what = kind .. " f" .. f .. " len " .. len .. " at " .. a
                                for _, pos in ipairs({ "start", "end" }) do
                                    local s = Arrowhead.shape(el, pos)
                                    if s and s.diameter then
                                        covers(box, el.x + s.cx, el.y + s.cy, s.diameter / 2, what)
                                    elseif s then
                                        local p = s.lines or s.points
                                        for i = 1, #p, 2 do
                                            covers(box, el.x + p[i], el.y + p[i + 1], 0, what)
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end)
    end
end)

T.case("a note's boxes of arrows follow a changed factor", function()
    local Ink = require("kobodraw.ink")
    local note = Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1, updated = 1,
        clock = function() return 1000 end }
    local el = arrow({ { 0, 0 }, { 300, 0 } }, nil, "bar")
    note:apply(Ink.change({}, { el }))
    local before = note:bbox(el)
    at_factor(3, function()
        local box = note:bbox(el)
        T.eq(box[2], before[2] - 32)
        T.eq(#note:elements_in_box({ 290, -44, 310, -40 }), 1)
    end)
    T.same(note:bbox(el), before)
end)
