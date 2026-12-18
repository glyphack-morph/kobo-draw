local T = require("helper")
local WriteBox = require("kobodraw.writebox")
local X = require("kobodraw.excalidraw")

local function points_of(list, r)
    local xs, ys, rs = {}, {}, {}
    for i, p in ipairs(list) do
        xs[i], ys[i], rs[i] = p[1], p[2], r or 0
    end
    return { xs = xs, ys = ys, rs = rs, n = #list }
end

T.case("ink written while zoomed is stored thinner by the zoom", function()
    T.eq(WriteBox.stroke_width(2, 1), 2)
    T.eq(WriteBox.stroke_width(2, 4), 0.5)
    T.eq(WriteBox.stroke_width(2, 5.5), 0.36)
    T.eq(WriteBox.stroke_width(1, 10), 0.1)
    T.eq(WriteBox.stroke_width(1, 20), WriteBox.MIN_WIDTH)
    T.eq(WriteBox.stroke_width(4, 0.5), WriteBox.MAX_WIDTH)
end)

T.case("the stored width shows at the pen's normal pixel width while zoomed", function()
    -- render.lua: pixels = floor(width * multiplier * scale + 0.5).
    local function pixels(width, scale) return math.max(1, math.floor(width * 2 * scale + 0.5)) end
    for __, scale in ipairs({ 1.5, 3, 4.7, 7.25, 10 }) do
        for __, width in ipairs({ 1, 2, 4 }) do
            local px = pixels(WriteBox.stroke_width(width, scale), scale)
            T.truthy(math.abs(px - pixels(width, 1)) <= 1, width .. " at " .. scale .. " gives " .. px)
        end
    end
end)

T.case("the box is fitted under the bars, the Done strip and right of the toggles", function()
    T.same({ WriteBox.fit_area(1264, 1680, 0, 0, 76, 84) }, { 76, 84, 1188, 1596 })
    T.same({ WriteBox.fit_area(1264, 1680, 76, 76, 76, 84) }, { 76, 160, 1188, 1520 })
    T.same({ WriteBox.fit_area(1680, 1264, 152, 76, 76, 84) }, { 76, 236, 1604, 1028 })
end)

T.case("with the bars on the right the box is fitted left of the toggles", function()
    T.same({ WriteBox.fit_area(1264, 1680, 0, 0, 76, 84, true) }, { 0, 84, 1188, 1596 })
    T.same({ WriteBox.fit_area(1680, 1264, 76, 76, 76, 84, true) }, { 0, 160, 1604, 1104 })
end)

T.case("ink points are the samples of strokes and the corners of other elements", function()
    local s = X.freedraw("s1", "#1e1e1e", 0.5, { 10, 20 }, { 30, 40 }, { 0.5, 0.5 }, 1, 1)
    local r = X.box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 6, 1, 1)
    local pts = WriteBox.ink_points({ s, r })
    T.eq(pts.n, 6)
    T.same({ pts.xs[1], pts.ys[1], pts.rs[1] }, { 10, 30, 0.25 })
    T.same({ pts.xs[2], pts.ys[2] }, { 20, 40 })
    T.same({ pts.xs[6], pts.ys[6], pts.rs[6] }, { 5, 6, 1 })
end)

T.case("ink inside the box leaves it alone", function()
    local frame = { 0, 0, 100, 50 }
    T.eq(WriteBox.grown_frame("rectangle", frame, points_of({ { 10, 10 }, { 90, 40 } }, 1), 8), nil)
    T.eq(WriteBox.grown_frame("ellipse", frame, points_of({ { 50, 25 }, { 20, 20 } }, 1), 8), nil)
    T.eq(WriteBox.grown_frame("diamond", frame, points_of({ { 50, 25 }, { 40, 20 } }, 1), 8), nil)
    T.eq(WriteBox.grown_frame("rectangle", frame, points_of({}), 8), nil)
end)

T.case("a rectangle grows only on the sides the ink crosses, by the pad", function()
    local frame = { 0, 0, 100, 50 }
    T.same(WriteBox.grown_frame("rectangle", frame, points_of({ { 50, 25 }, { 120, 30 } }), 8), { 0, 0, 128, 50 })
    T.same(WriteBox.grown_frame("rectangle", frame, points_of({ { -5, -10 } }, 1), 8), { -14, -19, 100, 50 })
end)

T.case("a stroke half outside because of its width still grows the box", function()
    local frame = { 0, 0, 100, 50 }
    local grown = WriteBox.grown_frame("rectangle", frame, points_of({ { 99, 25 } }, 2), 8)
    T.same(grown, { 0, 0, 109, 50 })
end)

T.case("an ellipse and a diamond grow until their outline clears the ink", function()
    local frame = { 0, 0, 100, 50 }
    -- Inside the frame but outside the curve, near a corner.
    local corner = points_of({ { 95, 45 } })
    for __, t in ipairs({ "ellipse", "diamond" }) do
        local g = WriteBox.grown_frame(t, frame, corner, 8)
        T.truthy(g, t .. " grew")
        local cx, cy = (g[1] + g[3]) / 2, (g[2] + g[4]) / 2
        local u, v = (95 - cx) / ((g[3] - g[1]) / 2), (45 - cy) / ((g[4] - g[2]) / 2)
        local norm = t == "ellipse" and math.sqrt(u * u + v * v) or math.abs(u) + math.abs(v)
        T.truthy(norm < 1, t .. " holds the ink")
        T.truthy(g[1] <= 0 and g[2] <= 0 and g[3] >= 100 and g[4] >= 50, t .. " never shrinks")
    end
end)

T.case("two quick taps on one spot make a double tap", function()
    local taps = WriteBox.DoubleTap.new()
    T.falsy(taps:contact(100, 100, 0, 0.1, false))
    T.truthy(taps:contact(105, 98, 0.3, 0.4, false))
    -- A third tap starts over.
    T.falsy(taps:contact(105, 98, 0.5, 0.6, false))
end)

T.case("a slow, far, long or moving second tap is no double tap", function()
    local taps = WriteBox.DoubleTap.new()
    taps:contact(100, 100, 0, 0.1, false)
    T.falsy(taps:contact(100, 100, 0.1 + WriteBox.DOUBLE_TAP_GAP + 0.01, 0.6, false), "too late")
    T.falsy(taps:contact(100 + WriteBox.DOUBLE_TAP_SLOP + 1, 100, 0.7, 0.8, false), "too far")
    T.falsy(taps:contact(100, 100, 0.9, 0.9 + WriteBox.TAP_TIME + 0.1, false), "too long")
    T.falsy(taps:contact(100, 100, 1.5, 1.6, false))
    T.falsy(taps:contact(100, 100, 1.7, 1.8, true), "moved")
    T.falsy(taps:contact(100, 100, 1.9, 2.0, false))
    taps:reset()
    T.falsy(taps:contact(100, 100, 2.1, 2.2, false), "reset forgets the tap before")
end)
