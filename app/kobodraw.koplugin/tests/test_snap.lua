local T = require("helper")
local Snap = require("kobodraw.snap")

local cos, sin, pi = math.cos, math.sin, math.pi

-- How far a resting pen may wander, in canvas units.
local REST = 8

-- A small deterministic random source, so every run draws the same strokes.
local function rng(seed)
    local state = seed
    return function()
        state = (state * 1103515245 + 12345) % 2147483648
        return state / 2147483648
    end
end

-- Samples a path(t) for t from 0 to 1 the way a hand moves: unevenly in
-- time, with `noise` canvas units of jitter on every sample, and with the
-- pen resting at the end: 40 samples that jitter up to 3 units around the
-- last point, as a pen held still for half a second does.
local function stroke(path, samples, noise, seed)
    local rand = rng(seed or 1)
    local xs, ys = {}, {}
    local t = 0
    for i = 1, samples do
        -- Speed changes along the stroke: slower near the ends.
        local u = (i - 1) / (samples - 1)
        t = u * u * (3 - 2 * u)
        local x, y = path(t)
        xs[i] = x + (rand() - 0.5) * 2 * noise
        ys[i] = y + (rand() - 0.5) * 2 * noise
    end
    local lx, ly = path(1)
    for i = samples + 1, samples + 40 do
        xs[i] = lx + (rand() - 0.5) * 6
        ys[i] = ly + (rand() - 0.5) * 6
    end
    return xs, ys, #xs
end

-- Paths around the outline of a box (x, y, w, h), starting at `start`
-- (share of the way round) and running `turns` times round (1.05 for a
-- small overshoot).
local function rect_path(x, y, w, h, start, turns)
    local per = 2 * (w + h)
    return function(t)
        local d = ((start + t * turns) % 1) * per
        if d < w then return x + d, y end
        d = d - w
        if d < h then return x + w, y + d end
        d = d - h
        if d < w then return x + w - d, y + h end
        d = d - w
        return x, y + h - d
    end
end

local function ellipse_path(cx, cy, a, b, start, turns)
    return function(t)
        local ang = 2 * pi * (start + t * turns)
        return cx + a * cos(ang), cy + b * sin(ang)
    end
end

local function diamond_path(cx, cy, a, b, start, turns)
    local corners = { { cx, cy - b }, { cx + a, cy }, { cx, cy + b }, { cx - a, cy } }
    return function(t)
        local s = ((start + t * turns) % 1) * 4
        local i = math.floor(s)
        local f = s - i
        local p, q = corners[i + 1], corners[(i + 1) % 4 + 1]
        return p[1] + (q[1] - p[1]) * f, p[2] + (q[2] - p[2]) * f
    end
end

local function line_path(x1, y1, x2, y2)
    return function(t) return x1 + (x2 - x1) * t, y1 + (y2 - y1) * t end
end

T.case("resampling spaces the points evenly along the stroke", function()
    local rx, ry, total = Snap.resample({ 0, 10, 10 }, { 0, 0, 10 }, 3, 5)
    T.near(total, 20)
    T.same({ rx[1], rx[2], rx[3], rx[4], rx[5] }, { 0, 5, 10, 10, 10 })
    T.same({ ry[1], ry[2], ry[3], ry[4], ry[5] }, { 0, 0, 0, 5, 10 })
end)

T.case("a nearly straight stroke becomes a line between its ends", function()
    for seed = 1, 10 do
        local xs, ys, n = stroke(line_path(100, 100, 420, 260), 60, 3, seed)
        local s = Snap.recognize(xs, ys, n, 40, REST)
        T.truthy(s, "seed " .. seed)
        T.eq(s.kind, "line")
        T.near(s.x1, xs[1], 1e-9)
        T.near(s.y2, ys[n], 1e-9)
    end
    local xs, ys, n = stroke(line_path(50, 300, 50, 40), 30, 2, 3)
    T.eq(Snap.recognize(xs, ys, n, 40, REST).kind, "line", "a vertical line")
end)

T.case("a line shorter than the minimum size does not snap", function()
    local xs, ys, n = stroke(line_path(100, 100, 125, 100), 20, 0.2, 1)
    T.eq(Snap.recognize(xs, ys, n, 40, REST), nil)
    T.eq(Snap.recognize(xs, ys, n, 10, REST).kind, "line")
end)

T.case("a closed noisy rectangle becomes a rectangle with its box", function()
    for seed = 1, 12 do
        local start = (seed % 4) / 4 + 0.1
        local xs, ys, n = stroke(rect_path(100, 200, 300, 180, start, 1.03), 120, 4, seed)
        local s = Snap.recognize(xs, ys, n, 40, REST)
        T.truthy(s, "seed " .. seed)
        T.eq(s.kind, "rectangle", "seed " .. seed)
        T.near(s.x1, 100, 6)
        T.near(s.y1, 200, 6)
        T.near(s.x2, 400, 6)
        T.near(s.y2, 380, 6)
    end
end)

T.case("a closed noisy ellipse becomes an ellipse, a circle too", function()
    for seed = 1, 12 do
        local xs, ys, n = stroke(ellipse_path(300, 300, 160, 90, seed / 12, 1.04), 100, 4, seed)
        local s = Snap.recognize(xs, ys, n, 40, REST)
        T.truthy(s, "seed " .. seed)
        T.eq(s.kind, "ellipse", "seed " .. seed)
        T.near(s.x1, 140, 8)
        T.near(s.y2, 390, 8)
    end
    local xs, ys, n = stroke(ellipse_path(200, 200, 70, 70, 0.3, 0.97), 80, 3, 5)
    T.eq(Snap.recognize(xs, ys, n, 40, REST).kind, "ellipse", "a circle with a small gap")
end)

T.case("a closed noisy diamond becomes a diamond", function()
    for seed = 1, 12 do
        local xs, ys, n = stroke(diamond_path(300, 300, 150, 110, seed / 12, 1.03), 100, 4, seed)
        local s = Snap.recognize(xs, ys, n, 40, REST)
        T.truthy(s, "seed " .. seed)
        T.eq(s.kind, "diamond", "seed " .. seed)
    end
end)

T.case("a shape drawn counter clockwise snaps as well", function()
    local path = ellipse_path(300, 300, 120, 80, 0, 1.03)
    local xs, ys, n = stroke(function(t) return path(1 - t) end, 90, 3, 7)
    T.eq(Snap.recognize(xs, ys, n, 40, REST).kind, "ellipse")
end)

T.case("handwriting and scribbles do not snap", function()
    local cases = {}
    -- Cursive loops along a line, like a written word.
    cases["cursive"] = { stroke(function(t)
        local a = t * 6 * 2 * pi
        return 100 + t * 400 + 25 * sin(a), 200 - 30 * cos(a)
    end, 200, 2, 1) }
    -- A zigzag scribble that ends where it began.
    cases["zigzag"] = { stroke(function(t)
        local k = t * 8
        local f = k - math.floor(k)
        local up = math.floor(k) % 2 == 0
        return 100 + (up and f or 1 - f) * 200, 100 + t * 10
    end, 160, 2, 2) }
    -- A figure eight.
    cases["eight"] = { stroke(function(t)
        local a = 2 * pi * t
        return 300 + 120 * sin(a), 300 + 80 * sin(2 * a)
    end, 120, 2, 3) }
    -- A blob with deep dents: closed and round, but no clean shape.
    cases["blob"] = { stroke(function(t)
        local a = 2 * pi * t * 1.02
        local r = 100 * (1 + 0.35 * sin(5 * a))
        return 300 + r * cos(a), 300 + r * sin(a)
    end, 140, 2, 4) }
    -- A letter C: a curve that is far from closed.
    cases["c"] = { stroke(ellipse_path(300, 300, 80, 100, 0.15, 0.7), 80, 2, 5) }
    -- A spiral of two turns.
    cases["spiral"] = { stroke(function(t)
        local a = 4 * pi * t
        local r = 30 + 90 * t
        return 300 + r * cos(a), 300 + r * sin(a)
    end, 160, 2, 6) }
    -- An L: two straight strokes at a right angle.
    cases["l"] = { stroke(function(t)
        if t < 0.5 then return 100, 100 + t * 2 * 200 end
        return 100 + (t - 0.5) * 2 * 150, 300
    end, 80, 2, 7) }
    -- A tight back and forth stroke over the same line.
    cases["back and forth"] = { stroke(function(t)
        local f = t < 0.5 and t * 2 or 2 - t * 2
        return 100 + f * 300, 100 + f * 4
    end, 80, 2, 8) }
    -- A hand written lower case e: a bar from left to right through the
    -- middle, then round over the top and the left side and out at the
    -- bottom right.
    cases["e"] = { stroke(function(t)
        if t < 0.25 then return 240 + t * 4 * 120, 300 end
        local a = (t - 0.25) / 0.75 * 1.75 * pi
        return 300 + 60 * cos(a), 300 - 60 * sin(a)
    end, 90, 2, 9) }
    for name, c in pairs(cases) do
        local s = Snap.recognize(c[1], c[2], c[3], 40, REST)
        T.eq(s and s.kind or nil, nil, name .. " must not snap")
    end
end)

T.case("the jitter of a resting pen is trimmed from both ends", function()
    local xs = { 0, 2, -1, 50, 100, 101, 99, 100 }
    local ys = { 0, 1, 2, 0, 0, 2, -1, 0 }
    local tx, ty, n = Snap.trim(xs, ys, 8, 5)
    T.eq(n, 3)
    T.same(tx, { 0, 50, 100 })
    T.same(ty, { 0, 0, 0 })
    -- Without trimming, the resting tail makes a short line look bent.
    local sx, sy, sn = stroke(line_path(100, 100, 180, 100), 30, 0.5, 2)
    T.eq(Snap.recognize(sx, sy, sn, 40), nil)
    T.eq(Snap.recognize(sx, sy, sn, 40, REST).kind, "line")
end)

T.case("a stroke too short or of one point never snaps", function()
    T.eq(Snap.recognize({ 1 }, { 1 }, 1, 40), nil)
    T.eq(Snap.recognize({ 1, 1, 1 }, { 1, 1, 1 }, 3, 40), nil)
    local xs, ys, n = stroke(ellipse_path(100, 100, 10, 10, 0, 1.02), 40, 0.5, 1)
    T.eq(Snap.recognize(xs, ys, n, 40, REST), nil)
end)

T.case("the fit tells the three kinds apart", function()
    local xs, ys, n = stroke(rect_path(0, 0, 200, 100, 0, 1), 200, 0, 1)
    local rx, ry = Snap.resample(xs, ys, n, 64)
    local r = Snap.fit("rectangle", rx, ry, 64, 100, 50, 100, 50)
    local e = Snap.fit("ellipse", rx, ry, 64, 100, 50, 100, 50)
    local d = Snap.fit("diamond", rx, ry, 64, 100, 50, 100, 50)
    T.truthy(r < 0.01, "rectangle error " .. r)
    T.truthy(e > Snap.FIT_MEAN, "ellipse error " .. e)
    T.truthy(d > e, "diamond error " .. d)
end)
