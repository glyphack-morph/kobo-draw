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

T.case("binding the same buffer again keeps the target unless the clip changed", function()
    local t = Raster.target()
    local b = FakeBB.new(10, 8)
    Raster.bind(t, b, 1, 2, 3, 4)
    local ptr = t.ptr
    Raster.bind(t, b, 1, 2, 3, 4)
    T.truthy(t.ptr == ptr, "no new pointer")
    Raster.bind(t, b, 0, 1, 5, 5)
    T.same({ t.x0, t.y0, t.x1, t.y1 }, { 0, 1, 5, 6 })
    Raster.clip(t, 2, 2, 2, 2)
    Raster.bind(t, b, 0, 1, 5, 5)
    T.same({ t.x0, t.y0, t.x1, t.y1 }, { 0, 1, 5, 6 }, "after Raster.clip")
    Raster.bind(t, b)
    T.same({ t.x0, t.y0, t.x1, t.y1 }, { 0, 0, 10, 8 }, "whole buffer")
    local other = FakeBB.new(6, 6, 1)
    Raster.bind(t, other)
    T.truthy(t.ptr ~= ptr and t.bb == other and t.ax ~= 1, "another buffer")
end)

T.case("safe painting binds without direct access and takes effect at the next bind", function()
    local t = Raster.target()
    local b = FakeBB.new(30, 20)
    Raster.bind(t, b, 0, 0, 30, 20)
    T.truthy(t.fast)
    Raster.safe = true
    local calls = 0
    local paint = b.paintRectRGB32
    b.paintRectRGB32 = function(...)
        calls = calls + 1
        return paint(...)
    end
    local ok, err = pcall(function()
        Raster.bind(t, b, 0, 0, 30, 20)
        T.falsy(t.fast, "safe")
        T.truthy(t.ptr == nil, "no pointer kept")
        Raster.polyline(t, { 3, 3, 20, 12 }, 2, 3, Raster.pack(INK), INK)
        Raster.fill(t, 1, 1, 5, 5, Raster.pack(INK), INK)
        T.truthy(calls > 2, "painted through paintRectRGB32")
    end)
    Raster.safe = false
    if not ok then
        error(err, 0)
    end
    Raster.bind(t, b, 0, 0, 30, 20)
    T.truthy(t.fast, "fast again")
end)

-- Both painters, square by square (narrow brushes) and by runs (wide
-- ones), with spans written by wmemset and by plain stores, and the safe
-- painter, must paint what the stamp painter paints.
local STAMP_MAX = Raster.STAMP_MAX
local PAINTERS = {
    { "squares", STAMP_MAX, true, false },
    { "runs", 0, true, false },
    { "runs without wmemset", 0, false, false },
    { "safe painting", STAMP_MAX, true, true },
}

for __, painter in ipairs(PAINTERS) do
    local name, stamp_max, memset, safe = painter[1], painter[2], painter[3], painter[4]
    local function case(what, fn)
        T.case(what .. " (" .. name .. ")", function()
            Raster.STAMP_MAX = stamp_max
            Raster.use_wmemset(memset)
            Raster.safe = safe
            local ok, err = pcall(fn)
            Raster.STAMP_MAX = STAMP_MAX
            Raster.use_wmemset(true)
            Raster.safe = false
            if not ok then
                error(err, 0)
            end
        end)
    end

    case("single segments match the stamp painter", function()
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
    
    case("polylines match the stamp painter", function()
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
    
    case("long polylines in and out of the clip match the stamp painter", function()
        math.randomseed(5)
        local W, H = 140, 100
        local t = Raster.target()
        local flat = {}
        for n = 1, 150 do
            local a, b = new_pair(W, H)
            local w = n % 5 == 0 and math.random(16, 30) or math.random(1, 15)
            local cx, cy = math.random(0, 50), math.random(0, 40)
            local cw, ch = math.random(1, W - cx), math.random(1, H - cy)
            if n % 4 == 0 then
                -- A narrow strip, as a drag frame paints.
                ch = min(ch, math.random(1, 6))
            end
            Raster.bind(t, b, cx, cy, cw, ch)
            local x, y = math.random() * W, math.random() * H
            local dx, dy = 0, 0
            local points = math.random(1, 80)
            for i = 1, points do
                flat[2 * i - 1], flat[2 * i] = x, y
                local r = math.random()
                if r < 0.15 then
                    -- Stay on the same pixel.
                    x, y = floor(x) + math.random() * 0.99, floor(y) + math.random() * 0.99
                elseif r < 0.2 then
                    -- Jump far, often out of the buffer.
                    x, y = math.random() * 3 * W - W, math.random() * 3 * H - H
                else
                    dx = max(-9, min(9, dx + math.random() * 4 - 2))
                    dy = max(-9, min(9, dy + math.random() * 4 - 2))
                    x, y = x + dx, y + dy
                end
            end
            stamp_segment(a, flat[1], flat[2], flat[1], flat[2], w, INK, false, cx, cy, cw, ch)
            for i = 2, points do
                stamp_segment(a, flat[2 * i - 3], flat[2 * i - 2], flat[2 * i - 1], flat[2 * i], w, INK, true,
                    cx, cy, cw, ch)
            end
            Raster.polyline(t, flat, points, w, Raster.pack(INK), INK)
            check_same(a, b, string.format("polyline %d, %d points, w %d", n, points, w))
        end
    end)

    case("every rotation writes the same logical pixels", function()
        math.randomseed(3)
        local t = Raster.target()
        for rotation = 0, 3 do
            local a, b = new_pair(40, 30, rotation)
            T.eq(Raster.bind(t, b).fast, not safe)
            for __ = 1, 30 do
                local x1, y1 = math.random() * 50 - 5, math.random() * 40 - 5
                local x2, y2 = math.random() * 50 - 5, math.random() * 40 - 5
                local w = math.random(1, 9)
                stamp_segment(a, x1, y1, x2, y2, w, INK, false, 0, 0, 40, 30)
                Raster.segment(t, x1, y1, x2, y2, w, Raster.pack(INK), INK, false)
            end
            a:paintRectRGB32(3, 4, 20, 9, INK)
            Raster.fill(t, 3, 4, 20, 9, Raster.pack(INK), INK)
            -- Narrow rects, which are filled down their columns.
            a:paintRectRGB32(30, 2, 2, 25, INK)
            Raster.fill(t, 30, 2, 2, 25, Raster.pack(INK), INK)
            a:paintRectRGB32(34, 20, 4, 4, INK)
            Raster.fill(t, 34, 20, 4, 4, Raster.pack(INK), INK)
            check_same(a, b, "rotation " .. rotation)
        end
    end)
end

T.case("buffers without direct access go through paintRectRGB32", function()
    local a, b = new_pair(40, 30, 0, 1)
    local t = Raster.bind(Raster.target(), b)
    T.falsy(t.fast)
    stamp_segment(a, 2.5, 3.5, 30.2, 20.7, 5, INK, false, 0, 0, 40, 30)
    Raster.segment(t, 2.5, 3.5, 30.2, 20.7, 5, Raster.pack(INK), INK, false)
    check_same(a, b, "inverted buffer")
    T.truthy(b.rects > 0)
end)

T.case("dots paint every period-th pixel of a line, counted from the phase and cut by the clip", function()
    -- { x, y, len, down, period, phase } inside the clip rect 3,2 26x20.
    local lines = { { 0, 5, 40, false, 4, 0 }, { -7, 6, 30, false, 4, 3 }, { 0, 7, 40, false, 2, -5 },
        { 0, 8, 40, false, 1, 9 }, { 10, 0, 30, true, 4, 0 }, { 11, -4, 20, true, 4, 2 }, { 12, 0, 30, true, 2, 1 },
        { 13, 0, 30, true, 1, 0 }, { 0, 0, 40, false, 4, 0 }, { 0, 25, 40, false, 4, 0 }, { 1, 0, 30, true, 2, 0 },
        { 30, 0, 30, true, 2, 0 }, { 5, 9, 2, false, 4, 0 }, { 5.9, 10.9, 12, false, 4, 1 } }
    for rotation = 0, 3 do
        for inverse = 0, 1 do
            local a, b = new_pair(40, 30, rotation, inverse)
            local t = Raster.bind(Raster.target(), b, 3, 2, 26, 20)
            T.eq(t.fast, inverse == 0)
            for __, l in ipairs(lines) do
                local x, y, len, down, period, phase = floor(l[1]), floor(l[2]), l[3], l[4], l[5], l[6]
                for i = 0, len - 1 do
                    local px, py = down and x or x + i, down and y + i or y
                    local at = down and py or px
                    if (at + phase) % period == 0 and px >= 3 and px < 29 and py >= 2 and py < 22 then
                        a:paintRectRGB32(px, py, 1, 1, INK)
                    end
                end
                Raster.dots(t, l[1], l[2], len, down, period, phase, Raster.pack(INK), INK)
            end
            check_same(a, b, "rotation " .. rotation .. " inverse " .. inverse)
        end
    end
end)

T.case("the dots of a line do not depend on where the clip rect cuts it", function()
    local whole, parts = new_pair(60, 6)
    Raster.dots(Raster.bind(Raster.target(), whole), 0, 3, 60, false, 4, 7, Raster.pack(INK), INK)
    local t = Raster.target()
    for __, cut in ipairs({ { 0, 13 }, { 13, 1 }, { 14, 30 }, { 44, 16 } }) do
        Raster.bind(t, parts, cut[1], 0, cut[2], 6)
        Raster.dots(t, 0, 3, 60, false, 4, 7, Raster.pack(INK), INK)
    end
    check_same(whole, parts, "cut line")
    T.eq(whole:pixel(1, 3), Raster.pack(INK))
    T.truthy(whole:pixel(0, 3) ~= Raster.pack(INK))
end)

T.case("a diagonal paints the pixels whose centres lie within half its width of it, inside its rect and the clip", function()
    -- { x, y, w, h, line, rising } with the clip rect 3,2 30x24.
    local diagonals = { { 4, 3, 27, 17, 2, false }, { 4, 3, 27, 17, 2, true }, { 6, 1, 13, 23, 2, false },
        { 6, 1, 13, 23, 3, true }, { -9, -5, 31, 41, 2, false }, { 20, 10, 25, 19, 2, true },
        { 10, 12, 9, 9, 1, false }, { 2, 2, 0, 9, 2, false } }
    for rotation = 0, 3 do
        for inverse = 0, 1 do
            local a, b = new_pair(40, 30, rotation, inverse)
            local t = Raster.bind(Raster.target(), b, 3, 2, 30, 24)
            for __, d in ipairs(diagonals) do
                local x, y, w, h, line, rising = d[1], d[2], d[3], d[4], d[5], d[6]
                local len = math.sqrt(w * w + h * h)
                for py = max(y, 2), min(y + h, 26) - 1 do
                    for px = max(x, 3), min(x + w, 33) - 1 do
                        local dx, dy = px + 0.5 - x, py + 0.5 - y
                        if rising then dx = w - dx end
                        if math.abs(dx * h - dy * w) / len <= line / 2 then
                            a:paintRectRGB32(px, py, 1, 1, INK)
                        end
                    end
                end
                Raster.diagonal(t, x, y, w, h, line, rising, Raster.pack(INK), INK)
            end
            check_same(a, b, "rotation " .. rotation .. " inverse " .. inverse)
        end
    end
end)

T.case("a diagonal does not depend on which rows the clip rect lets through", function()
    local whole, parts = new_pair(50, 40)
    Raster.diagonal(Raster.bind(Raster.target(), whole), 3, 2, 44, 35, 2, false, Raster.pack(INK), INK)
    Raster.diagonal(Raster.bind(Raster.target(), whole), 3, 2, 44, 35, 2, true, Raster.pack(INK), INK)
    local t = Raster.target()
    for __, rows in ipairs({ { 0, 7 }, { 7, 1 }, { 8, 13 }, { 21, 19 } }) do
        Raster.bind(t, parts, 0, rows[1], 50, rows[2])
        Raster.diagonal(t, 3, 2, 44, 35, 2, false, Raster.pack(INK), INK)
        Raster.diagonal(t, 3, 2, 44, 35, 2, true, Raster.pack(INK), INK)
    end
    check_same(whole, parts, "cut cross")
    T.eq(whole:pixel(3, 2), Raster.pack(INK), "starts in the corner")
    T.eq(whole:pixel(46, 36), Raster.pack(INK), "ends in the corner")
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

T.case("painting and binding again allocate nothing, compiled or interpreted", function()
    local a, b = FakeBB.new(300, 300), FakeBB.new(300, 300)
    local ta, tb = Raster.target(), Raster.target()
    local v = Raster.pack(INK)
    -- One pen sample as the live ink path paints it, plus a fill.
    local function sample(k, w)
        local x, y = 50 + k % 200, 50 + k * 7 % 200
        Raster.bind(ta, a, 10, 10, 280, 280)
        Raster.segment(ta, x, y, x + 3.3, y + 2.1, w, v, INK, true)
        Raster.bind(tb, b, 10, 10, 280, 280)
        Raster.segment(tb, x, y, x + 3.3, y + 2.1, w, v, INK, true)
        Raster.fill(tb, x, y, 40, 3, v, INK)
    end
    local function garbage(w)
        collectgarbage()
        collectgarbage("stop")
        local kb = collectgarbage("count")
        for k = 1, 2000 do
            sample(k, w)
        end
        kb = collectgarbage("count") - kb
        collectgarbage("restart")
        return kb
    end
    for __, on in ipairs({ true, false }) do
        if not on then
            jit.off()
        end
        for __, w in ipairs({ 1, 4, 9, 24 }) do
            -- Compiling traces makes collected objects, so take the
            -- round with the least garbage.
            local kb = math.huge
            for __ = 1, 6 do
                kb = min(kb, garbage(w))
            end
            if kb > 0.5 then
                jit.on()
                error(string.format("w %d, JIT %s: %.2f KB for 2000 samples", w, on and "on" or "off", kb))
            end
        end
    end
    jit.on()
end)
