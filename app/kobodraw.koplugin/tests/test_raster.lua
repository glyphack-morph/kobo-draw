local T = require("helper")
local FakeBB = require("fakebb")
local Geometry = require("kobodraw.geometry")
local Raster = require("kobodraw.raster")

local floor, max, min = math.floor, math.max, math.min

-- The painter the renderer used before raster.lua: one clipped
-- paintRectRGB32 per square stamp.
local stamps = {}
local function stamp_segment(bb, x1, y1, x2, y2, w, color, continued, cx, cy, cw, ch)
    local cx2, cy2 = cx + cw, cy + ch
    local n = Geometry.segment_stamps(x1, y1, x2, y2, w, stamps, continued)
    for i = 1, n do
        local sx, sy = stamps[2 * i - 1], stamps[2 * i]
        local ax, ay = max(sx, cx), max(sy, cy)
        local bx, by = min(sx + w, cx2), min(sy + w, cy2)
        if bx > ax and by > ay then
            bb:paintRectRGB32(ax, ay, bx - ax, by - ay, color)
        end
    end
end

local INK = FakeBB.color(0x1e, 0x40, 0xe0)

local function new_pair(w, h, rotation, inverse)
    return FakeBB.new(w, h, rotation, inverse), FakeBB.new(w, h, rotation, inverse)
end

local function check_same(a, b, what)
    local x, y = a:diff(b)
    if x then
        error(string.format("%s: pixel %d,%d differs: %08x vs %08x", what, x, y, a:pixel(x, y), b:pixel(x, y)), 2)
    end
end

T.case("pack puts the bytes in memory order", function()
    T.eq(Raster.pack(FakeBB.color(0x11, 0x22, 0x33)), 0xFF332211)
    T.eq(Raster.pack(FakeBB.color(0xFF, 0xFF, 0xFF)), 0xFFFFFFFF)
end)

T.case("bind picks direct access only for plain RGB32 buffers", function()
    local t = Raster.target()
    T.truthy(Raster.bind(t, FakeBB.new(10, 8)).fast)
    T.truthy(Raster.bind(t, FakeBB.new(10, 8, 1)).fast)
    T.falsy(Raster.bind(t, FakeBB.new(10, 8, 0, 1)).fast, "inverted")
    T.falsy(Raster.bind(t, FakeBB.new(10, 8, 0, 0, FakeBB.TYPE_BB8)).fast, "8 bit")
    Raster.bind(t, FakeBB.new(10, 8), -5, 3, 100, 100)
    T.same({ t.x0, t.y0, t.x1, t.y1 }, { 0, 3, 10, 8 })
end)

T.case("single segments match the stamp painter", function()
    math.randomseed(7)
    local W, H = 90, 70
    local t = Raster.target()
    for n = 1, 600 do
        local a, b = new_pair(W, H)
        local w = n % 7 == 0 and math.random(20, 45) or math.random(1, 19)
        local x1, y1 = math.random() * (W + 60) - 30, math.random() * (H + 60) - 30
        local x2, y2 = x1 + math.random() * 80 - 40, y1 + math.random() * 80 - 40
        if n % 11 == 0 then
            x2, y2 = x1, y1
        elseif n % 13 == 0 then
            x2 = floor(x1) + 0.0
        elseif n % 17 == 0 then
            y2 = y1
        end
        local cx, cy = math.random(-10, W - 10), math.random(-10, H - 10)
        local cw, ch = math.random(1, W), math.random(1, H)
        local continued = n % 3 == 0
        stamp_segment(a, x1, y1, x2, y2, w, INK, continued, max(cx, 0), max(cy, 0),
            min(cx + cw, W) - max(cx, 0), min(cy + ch, H) - max(cy, 0))
        Raster.bind(t, b, cx, cy, cw, ch)
        Raster.segment(t, x1, y1, x2, y2, w, Raster.pack(INK), INK, continued)
        check_same(a, b, string.format("segment %d (%.3f,%.3f)-(%.3f,%.3f) w %d", n, x1, y1, x2, y2, w))
    end
end)

T.case("polylines match the stamp painter", function()
    math.randomseed(11)
    local W, H = 120, 90
    local t = Raster.target()
    for n = 1, 120 do
        local a, b = new_pair(W, H)
        local w = math.random(1, 24)
        local cx, cy, cw, ch = math.random(0, 40), math.random(0, 30), math.random(30, W), math.random(30, H)
        cw, ch = min(cw, W - cx), min(ch, H - cy)
        Raster.bind(t, b, cx, cy, cw, ch)
        local v = Raster.pack(INK)
        local x, y = math.random() * W, math.random() * H
        stamp_segment(a, x, y, x, y, w, INK, false, cx, cy, cw, ch)
        Raster.segment(t, x, y, x, y, w, v, INK, false)
        for __ = 1, 40 do
            local nx, ny = x + math.random() * 12 - 6, y + math.random() * 12 - 6
            stamp_segment(a, x, y, nx, ny, w, INK, true, cx, cy, cw, ch)
            Raster.segment(t, x, y, nx, ny, w, v, INK, true)
            x, y = nx, ny
        end
        check_same(a, b, "polyline " .. n)
    end
end)

T.case("every rotation writes the same logical pixels", function()
    math.randomseed(3)
    local t = Raster.target()
    for rotation = 0, 3 do
        local a, b = new_pair(40, 30, rotation)
        T.truthy(Raster.bind(t, b).fast)
        for __ = 1, 30 do
            local x1, y1 = math.random() * 50 - 5, math.random() * 40 - 5
            local x2, y2 = math.random() * 50 - 5, math.random() * 40 - 5
            local w = math.random(1, 9)
            stamp_segment(a, x1, y1, x2, y2, w, INK, false, 0, 0, 40, 30)
            Raster.segment(t, x1, y1, x2, y2, w, Raster.pack(INK), INK, false)
        end
        a:paintRectRGB32(3, 4, 20, 9, INK)
        Raster.fill(t, 3, 4, 20, 9, Raster.pack(INK), INK)
        check_same(a, b, "rotation " .. rotation)
    end
end)

T.case("buffers without direct access go through paintRectRGB32", function()
    local a, b = new_pair(40, 30, 0, 1)
    local t = Raster.bind(Raster.target(), b)
    T.falsy(t.fast)
    stamp_segment(a, 2.5, 3.5, 30.2, 20.7, 5, INK, false, 0, 0, 40, 30)
    Raster.segment(t, 2.5, 3.5, 30.2, 20.7, 5, Raster.pack(INK), INK, false)
    check_same(a, b, "inverted buffer")
    T.truthy(b.rects > 0)
end)

T.case("fills clip to the clip rect and snap like paintRect", function()
    local t = Raster.target()
    local white = FakeBB.color(0xFF, 0xFF, 0xFF)
    for __, rect in ipairs({ { -5, -5, 20, 12 }, { 10, 3, 0.4, 5 }, { 3.5, 2.25, 6.5, 4.5 }, { 0, 0, 40, 30 } }) do
        local a, b = new_pair(40, 30)
        a:fill(0)
        b:fill(0)
        local x, y, w, h = rect[1], rect[2], rect[3], rect[4]
        local rx, ry, rw, rh = Geometry.rect_clip(x, y, w, h, 2, 1, 36, 27)
        if rx then
            a:paintRectRGB32(floor(rx), floor(ry), math.ceil(rw), math.ceil(rh), INK)
        end
        Raster.bind(t, b, 2, 1, 36, 27)
        Raster.fill(t, x, y, w, h, Raster.pack(INK), INK)
        check_same(a, b, "fill " .. table.concat(rect, ","))
    end
    -- White takes the memset path, for part of a row and for whole rows.
    local a, b = new_pair(40, 30)
    a:fill(0)
    b:fill(0)
    a:paintRectRGB32(0, 5, 40, 10, white)
    a:paintRectRGB32(7, 20, 9, 4, white)
    Raster.bind(t, b)
    Raster.fill(t, 0, 5, 40, 10, Raster.pack(white), white)
    Raster.fill(t, 7, 20, 9, 4, Raster.pack(white), white)
    check_same(a, b, "white fills")
end)

T.case("spans stay inside the clip rect", function()
    local a, b = new_pair(20, 10)
    local t = Raster.bind(Raster.target(), b, 5, 2, 10, 5)
    Raster.span(t, -4, 30, 3, Raster.pack(INK), INK)
    Raster.span(t, 0, 30, 1, Raster.pack(INK), INK)
    Raster.span(t, 7, 9, 6, Raster.pack(INK), INK)
    a:paintRectRGB32(5, 3, 10, 1, INK)
    a:paintRectRGB32(7, 6, 2, 1, INK)
    check_same(a, b, "spans")
end)
