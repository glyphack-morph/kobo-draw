local T = require("helper")
local FakeBB = require("fakebb")
local Scroll = require("kobodraw.scroll")
local Pacing = require("kobodraw.pacing")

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

-- A fake panel: an update sent at t is shown at t + duration; waiting for
-- it advances the clock to then.
local function panel(duration)
    local p = { now = 0, duration = duration, done = {}, waits = 0, blocked = 0 }
    p.clock = function() return p.now end
    p.send = function(marker) p.done[marker] = p.now + p.duration end
    p.wait = function(marker)
        p.waits = p.waits + 1
        local at = p.done[marker] or 0
        if at > p.now then
            p.blocked = p.blocked + (at - p.now)
            p.now = at
        end
        return true
    end
    return p
end

-- Runs a drag of `frames` frames as the canvas does: wait for the delay,
-- let the pacer wait for the panel, send.
local function drag(pacer, p, frames)
    for marker = 1, frames do
        p.now = p.now + pacer:delay(p.now)
        p.now = pacer:ready(p.now)
        p.send(marker)
        pacer:sent(p.now, marker)
        p.now = p.now + 0.002
    end
end

T.case("the pacer grows a short estimate to the panel's time", function()
    local p = panel(0.3)
    local pacer = Pacing.new{ estimate = 0.1, wait = p.wait, clock = p.clock }
    drag(pacer, p, 5)
    -- It overshoots a little, then shrinks back towards the panel time.
    T.truthy(pacer.estimate >= 0.27 and pacer.estimate <= 0.35, "estimate " .. pacer.estimate)
    -- Once it knows, frames rarely have to block.
    p.blocked = 0
    drag(pacer, p, 30)
    T.truthy(p.blocked < 0.2, "blocked " .. p.blocked)
end)

T.case("the pacer shrinks a long estimate slowly", function()
    local p = panel(0.12)
    local pacer = Pacing.new{ estimate = 0.5, wait = p.wait, clock = p.clock }
    drag(pacer, p, 3)
    T.truthy(pacer.estimate > 0.4, "not at once")
    drag(pacer, p, 80)
    T.truthy(pacer.estimate < 0.16 and pacer.estimate >= 0.12, "estimate " .. pacer.estimate)
end)

T.case("the pacer stays inside its bounds and works without a wait call", function()
    local p = panel(5)
    local pacer = Pacing.new{ estimate = 0.2, high = 0.8, wait = p.wait, clock = p.clock }
    drag(pacer, p, 2)
    -- A wait that blocks for seconds is given up.
    T.truthy(pacer.broken)
    T.truthy(pacer.estimate <= 0.8)
    local timer = Pacing.new{ estimate = 0.25 }
    T.eq(timer:delay(10), 0)
    T.eq(timer:ready(10), 10)
    timer:sent(10, 7)
    T.near(timer:delay(10.1), 0.15, 1e-9)
    T.near(timer:done_at(), 10.25, 1e-9)
    timer:reset()
    T.eq(timer:delay(10.1), 0)
end)

T.case("a failing wait call turns waiting off", function()
    local now = 0
    local pacer = Pacing.new{ estimate = 0.2, wait = function() return false end, clock = function() return now end }
    pacer:sent(0, 1)
    now = 0.2
    T.eq(pacer:ready(0.2), 0.2)
    T.truthy(pacer.broken)
    T.eq(pacer.estimate, 0.2)
end)
