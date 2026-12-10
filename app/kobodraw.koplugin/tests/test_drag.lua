local T = require("helper")
local FakeBB = require("fakebb")
local Scroll = require("kobodraw.scroll")

-- A buffer whose every pixel holds its own coordinates.
local function numbered(w, h)
    local bb = FakeBB.new(w, h)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            bb.data[y * w + x] = y * 1000 + x
        end
    end
    return bb
end

local function inside(rects, n, x, y)
    for i = 0, n - 1 do
        local rx, ry, rw, rh = rects[4 * i + 1], rects[4 * i + 2], rects[4 * i + 3], rects[4 * i + 4]
        if x >= rx and x < rx + rw and y >= ry and y < ry + rh then
            return true
        end
    end
    return false
end

T.case("shift moves the picture and exposed lists exactly the uncovered pixels", function()
    local W, H = 23, 17
    local rects = {}
    for dy = -H, H, 3 do
        for dx = -W, W, 2 do
            local bb = numbered(W, H)
            T.truthy(Scroll.shift(bb, dx, dy))
            local n = Scroll.exposed(W, H, dx, dy, rects)
            for y = 0, H - 1 do
                for x = 0, W - 1 do
                    local sx, sy = x - dx, y - dy
                    local covered = sx >= 0 and sx < W and sy >= 0 and sy < H
                    T.eq(inside(rects, n, x, y), not covered, string.format("exposed %d,%d by %d,%d", x, y, dx, dy))
                    if covered then
                        T.eq(bb.data[y * W + x], sy * 1000 + sx, string.format("pixel %d,%d by %d,%d", x, y, dx, dy))
                    end
                end
            end
            -- The exposed rects do not overlap.
            local area = 0
            for i = 0, n - 1 do area = area + rects[4 * i + 3] * rects[4 * i + 4] end
            local covered_w, covered_h = math.max(0, W - math.abs(dx)), math.max(0, H - math.abs(dy))
            T.eq(area, W * H - covered_w * covered_h)
        end
    end
end)

T.case("shift and exposed work on a band of rows and leave the rest alone", function()
    local W, H, TOP, BAND = 13, 20, 6, 9
    local rects = {}
    for dy = -BAND, BAND, 2 do
        for dx = -W, W, 3 do
            local bb = numbered(W, H)
            T.truthy(Scroll.shift(bb, dx, dy, TOP, BAND))
            local n = Scroll.exposed(W, BAND, dx, dy, rects, TOP)
            for y = 0, H - 1 do
                for x = 0, W - 1 do
                    local v = bb.data[y * W + x]
                    if y < TOP or y >= TOP + BAND then
                        T.eq(v, y * 1000 + x, string.format("outside %d,%d by %d,%d", x, y, dx, dy))
                        T.falsy(inside(rects, n, x, y))
                    else
                        local sx, sy = x - dx, y - dy
                        local covered = sx >= 0 and sx < W and sy >= TOP and sy < TOP + BAND
                        T.eq(inside(rects, n, x, y), not covered, string.format("exposed %d,%d by %d,%d", x, y, dx, dy))
                        if covered then
                            T.eq(v, sy * 1000 + sx, string.format("pixel %d,%d by %d,%d", x, y, dx, dy))
                        end
                    end
                end
            end
        end
    end
end)

T.case("shift leaves rotated buffers alone", function()
    local bb = FakeBB.new(10, 6, 1)
    T.falsy(Scroll.can_shift(bb))
    T.falsy(Scroll.shift(bb, 1, 1))
end)
