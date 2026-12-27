-- What pen stroke counts as a "(" or ")" (paren_marks.lua).

local T = require("helper")
local ParenMarks = require("kobodraw.paren_marks")
local X = require("kobodraw.excalidraw")

local function el(pts, change)
    local xs, ys, ps = {}, {}, {}
    for i = 1, #pts, 2 do
        xs[#xs + 1], ys[#ys + 1], ps[#ps + 1] = pts[i], pts[i + 1], 0.5
    end
    local e = X.freedraw("s1", "#1e1e1e", 2, xs, ys, ps, 1, 1000)
    for k, v in pairs(change or {}) do e[k] = v end
    return e
end

-- A stroke of n points along f(t) for t from 0 to 1.
local function along(f, n)
    local pts = {}
    for i = 0, n or 20 do
        pts[#pts + 1], pts[#pts + 2] = f(i / (n or 20))
    end
    return pts
end

-- An arc of a circle around (100, 100), from angle a to b in degrees.
local function arc(r, a, b)
    return along(function(t)
        local w = math.rad(a + (b - a) * t)
        return 100 + r * math.cos(w), 100 + r * math.sin(w)
    end)
end

local function backwards(pts)
    local out = {}
    for i = #pts - 1, 1, -2 do
        out[#out + 1], out[#out + 2] = pts[i], pts[i + 1]
    end
    return out
end

T.case("a ( and a ), drawn down or up, flat or full, slanted or shaky", function()
    local shapes = {
        ["usual"] = T.paren("(", 50, 60, 40),
        ["up"] = backwards(T.paren("(", 50, 60, 40)),
        ["flat arc"] = arc(40, 145, 215),
        ["full arc"] = arc(20, 115, 245),
        ["slanted"] = along(function(t) return 50 - 6 * math.sin(math.pi * t) + 8 * (1 - t), 40 + 40 * t end),
        ["shaky"] = along(function(t) return 50 - 7 * math.sin(math.pi * t) + 0.6 * math.sin(40 * t), 40 + 40 * t end),
        ["few points"] = { 50, 40, 43, 52, 42, 62, 44, 72, 50, 80 },
    }
    for name, pts in pairs(shapes) do
        local m = ParenMarks.of(el(pts))
        T.truthy(m, name .. " is one")
        T.eq(m.open, true, name .. " opens")
        local mirrored = {}
        for i = 1, #pts, 2 do mirrored[i], mirrored[i + 1] = 200 - pts[i], pts[i + 1] end
        m = ParenMarks.of(el(mirrored))
        T.truthy(m, name .. " mirrored is one")
        T.eq(m.open, false, name .. " mirrored closes")
    end
    local m = ParenMarks.of(el(T.paren("(", 50, 60, 40)))
    T.near(m.x, 50, 0.01)
    T.near(m.y, 60, 0.01)
    T.near(m.h, 40, 0.01)
end)

T.case("no parenthesis: bars, slashes, letters, brackets, dots, loops", function()
    local shapes = {
        ["bar"] = { 50, 40, 50, 60, 50, 80 },
        ["shaky bar"] = along(function(t) return 50 + 1.5 * math.sin(9 * t), 40 + 40 * t end),
        ["slash"] = { 60, 40, 50, 60, 40, 80 },
        ["C as wide as tall"] = arc(20, 40, 320),
        ["half circle and more"] = arc(20, 80, 280),
        ["S"] = along(function(t) return 50 + 7 * math.sin(2 * math.pi * t), 40 + 40 * t end),
        ["J"] = { 60, 40, 60, 50, 60, 60, 60, 70, 58, 77, 52, 80, 47, 77 },
        ["square bracket"] = { 60, 40, 48, 40, 48, 60, 48, 80, 60, 80 },
        ["angle bracket"] = along(function(t) return 50 - 10 * (1 - math.abs(2 * t - 1)), 40 + 40 * t end),
        ["dot"] = { 50, 50, 50, 50, 50, 50 },
        ["one point"] = { 50, 50 },
        ["two points"] = { 50, 50, 52, 60 },
        ["underline"] = { 50, 50, 100, 52, 150, 50 },
        ["loop"] = arc(20, 0, 360),
        ["there and back"] = { 50, 40, 44, 60, 50, 80, 44, 60, 50, 40 },
        ["3"] = along(function(t) return 50 + 10 * math.abs(math.sin(2 * math.pi * t)), 40 + 40 * t end),
    }
    for name, pts in pairs(shapes) do
        T.eq(ParenMarks.of(el(pts)), nil, name)
    end
end)

T.case("only a free pen stroke: no line, no locked and no turned one", function()
    local pts = T.paren("(", 50, 60, 40)
    T.eq(ParenMarks.of(el(pts, { type = "line" })), nil)
    T.eq(ParenMarks.of(el(pts, { locked = true })), nil)
    T.eq(ParenMarks.of(el(pts, { angle = 1 })), nil)
end)

T.case("about as high as its line: no tick, no bracket over many lines", function()
    local function high(h)
        return ParenMarks.line_high(ParenMarks.of(el(T.paren(")", 50, 60, h))), 20)
    end
    T.falsy(high(8), "a tick")
    T.truthy(high(16))
    T.truthy(high(30))
    T.truthy(high(45))
    T.falsy(high(70), "three lines")
end)
