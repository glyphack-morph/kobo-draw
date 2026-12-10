local T = require("helper")
local Pacing = require("kobodraw.pacing")
local Inflight = require("kobodraw.inflight")

-- The pacer alone.

T.case("the pacer starts a frame its draw time before the band is free, the smaller of the last two", function()
    local p = Pacing.new{ estimate = 0.29 }
    -- The first frame of a drag: at once when the band is free.
    T.eq(p:delay(10, 10, true), 0)
    p:ready(10.05)
    p:sent(10.05)
    -- One frame drawn: no lead yet, the next is due when the band is free.
    T.near(p:delay(10.06, 10.3, true), 0.24, 1e-9)
    T.near(p.estimate, 0.25, 1e-9, "the frame time paced to")
    p:ready(10.32)
    p:sent(10.32)
    -- Two frames drawn, in 50 and 20 ms: it leads by 20.
    T.near(p.lead, 0.02, 1e-9)
    T.near(p:delay(10.33, 10.45, true), 0.1, 1e-9)
    -- A slow frame (a picture decoded on the way) does not make the next
    -- start early.
    p:ready(10.43 + 0.3)
    p:sent(10.74)
    T.near(p.lead, 0.02, 1e-9)
    -- A new drag starts afresh.
    p:reset()
    T.eq(p.lead, 0)
    T.near(p:delay(20, 20.1, true), 0.1, 1e-9)
end)

T.case("without the driver's wait frames go a fixed time apart and not before the band is free", function()
    local p = Pacing.new{ estimate = 0.29 }
    T.eq(p:delay(10, 10, false), 0)
    p:ready(10.2)
    p:sent(10.2)
    T.near(p:delay(10.25, 10.4, false), 0.24, 1e-9)
    T.eq(p.estimate, 0.29)
    T.near(p:delay(10.25, 10.6, false), 0.35, 1e-9, "a later update over the band")
    p:ready(10.49)
    p:sent(10.49)
    p:ready(10.79)
    p:sent(10.8)
    T.near(p:delay(10.8, 10.8, false), 0.29, 1e-9, "no lead without the wait")
end)

-- The canvas's drag frames with a fake panel and driver.

-- A panel that runs each kind of update for its own time from the send
-- call's return, and a driver whose wait jumps the clock to the end of
-- the update. Every update covers the same band, as drag frames and the
-- refresh after a drag do; `collisions` counts updates sent while
-- another one ran.
local function panel(times)
    local p = { now = 0, times = times, ends = {}, busy = 0, marker = 0, collisions = 0 }
    p.clock = function() return p.now end
    p.wait = function(marker)
        local at = p.ends[marker] or 0
        if at > p.now then
            p.now = at
        end
        return true
    end
    function p:send(kind)
        if self.now < self.busy - 1e-9 then
            self.collisions = self.collisions + 1
        end
        -- The send call.
        self.now = self.now + 0.003
        self.marker = self.marker + 1
        local ends = self.now + self.times[kind]
        self.ends[self.marker] = ends
        self.busy = math.max(self.busy, ends)
        return self.marker
    end
    return p
end

local W, H = 1264, 1680

-- One drag of `frames` frames as the canvas sends them (request_frame,
-- drag_frame, send_rough_frame): when the pacer says, draw for `draw(k)`
-- seconds, wait for the band, send a DU first frame and then A2 frames.
-- Then gesture_end: the pacer resets and the refresh after the drag goes
-- out once the band is free. Returns the seconds between the frames.
local function drag(p, pacer, inflight, frames, draw)
    local sends = {}
    for k = 1, frames do
        local now = p.now
        p.now = now + pacer:delay(now, inflight:free_at(0, 0, W, H, now), inflight:can_wait())
        p.now = p.now + (draw and draw(k) or 0.01)
        p.now = pacer:ready(p.now)
        p.now = inflight:settle(0, 0, W, H, p.now)
        local kind = k == 1 and "frame_du" or "frame_a2"
        local marker = p:send(kind)
        inflight:sent_update(0, 0, W, H, p.now, marker, kind)
        pacer:sent(p.now)
        sends[k] = p.now
    end
    pacer:reset()
    p.now = math.max(p.now, inflight:free_at(0, 0, W, H, p.now))
    p.now = inflight:settle(0, 0, W, H, p.now)
    local marker = p:send("flash_color")
    inflight:sent_update(0, 0, W, H, p.now, marker, "flash_color")
    p.now = p.now + 1.5
    local gaps = {}
    for k = 2, #sends do
        gaps[k - 1] = sends[k] - sends[k - 1]
    end
    return gaps
end

local function setup(times)
    local p = panel(times)
    local inflight = Inflight.new{ low = 0.06, high = 1.5, wait = p.wait, clock = p.clock }
    return p, Pacing.new{ estimate = 0.29 }, inflight
end

local function ms(gaps)
    local out = {}
    for i, g in ipairs(gaps) do
        out[i] = string.format("%.0f", g * 1000)
    end
    return table.concat(out, " ")
end

-- The times of the panel model (tests/panel_model.lua), from the send
-- call's return. Frames can come no closer than that plus the send call.
local MODEL = { frame_du = 0.22, frame_a2 = 0.13, flash_color = 0.62 }
local SEND = 0.003

T.case("drag frames keep the panel's pace drag after drag", function()
    local p, pacer, inflight = setup(MODEL)
    for d = 1, 12 do
        local gaps = drag(p, pacer, inflight, 10)
        local what = "drag " .. d .. ": " .. ms(gaps)
        -- The DU first frame: its time, at most its guess, plus the
        -- second frame's 10 ms to draw (no lead before two frames were
        -- drawn).
        T.truthy(gaps[1] >= 0.22 + SEND - 1e-9 and gaps[1] <= 0.24 + 0.01 + SEND + 1e-9, what)
        -- Then A2 frames at the A2 time; the first drag starts from the
        -- guess, 140 ms, and comes down to it.
        for i = 2, #gaps do
            T.truthy(gaps[i] >= 0.13 + SEND - 1e-9 and gaps[i] <= (d == 1 and 0.14 or 0.132) + SEND + 1e-9, what)
        end
    end
    -- Both estimates stay just below the panel's times, without drifting.
    local a2, du = inflight.estimate.frame_a2, inflight.estimate.frame_du
    T.truthy(a2 >= 0.13 * (1 - Inflight.SHRINK) - Inflight.BLOCK and a2 <= 0.13 + 1e-9, "A2 estimate " .. a2)
    T.truthy(du >= 0.22 * (1 - Inflight.SHRINK) - Inflight.BLOCK - 0.01 and du <= 0.22 + 1e-9, "DU estimate " .. du)
    T.eq(p.collisions, 0, "no update started over a running one")
end)

T.case("a slow DU frame does not slow the A2 frames after it, nor later drags", function()
    -- DU slower than its guess, so the second frame's wait blocks.
    local p, pacer, inflight = setup{ frame_du = 0.31, frame_a2 = 0.13, flash_color = 0.62 }
    for d = 1, 4 do
        local gaps = drag(p, pacer, inflight, 8)
        local what = "drag " .. d .. ": " .. ms(gaps)
        T.truthy(gaps[1] >= 0.31 and gaps[1] <= 0.33, what)
        for i = 3, #gaps do
            T.truthy(gaps[i] <= 0.142, what)
        end
    end
    T.near(inflight.estimate.frame_du, 0.31, 0.31 * Inflight.SHRINK + Inflight.BLOCK + 1e-9)
    T.eq(p.collisions, 0)
end)

T.case("frames are drawn while the panel finishes the one before", function()
    local p, pacer, inflight = setup(MODEL)
    drag(p, pacer, inflight, 10)
    -- 60 ms to draw a frame, and one picture decoded on the way.
    local gaps = drag(p, pacer, inflight, 10, function(k) return k == 6 and 0.3 or 0.06 end)
    local what = ms(gaps)
    for i = 3, #gaps do
        if i == 5 then
            T.truthy(gaps[i] >= 0.3, what)
        else
            T.truthy(gaps[i] <= 0.13 + 0.006, what)
        end
    end
    T.eq(p.collisions, 0)
end)

T.case("the frames follow a panel that gets slower, then faster", function()
    local p, pacer, inflight = setup(MODEL)
    drag(p, pacer, inflight, 10)
    -- Colder: A2 takes 170 ms. The first slower frame blocks, then the
    -- frames keep the new pace.
    p.times.frame_a2 = 0.17
    local gaps = drag(p, pacer, inflight, 10)
    for i = 2, #gaps do
        T.truthy(gaps[i] >= 0.17 + SEND and gaps[i] <= 0.172 + SEND, ms(gaps))
    end
    -- Warmer: A2 takes 150 ms. Within a few frames they come every 150.
    p.times.frame_a2 = 0.15
    gaps = drag(p, pacer, inflight, 10)
    for i = 5, #gaps do
        T.truthy(gaps[i] >= 0.15 + SEND and gaps[i] <= 0.152 + SEND, ms(gaps))
    end
    T.eq(p.collisions, 0)
end)

T.case("without the driver's wait frames keep the fixed frame time", function()
    local p = panel(MODEL)
    local inflight = Inflight.new{ low = 0.06, high = 1.5 }
    local pacer = Pacing.new{ estimate = 0.29 }
    local gaps = drag(p, pacer, inflight, 5)
    for _, g in ipairs(gaps) do
        T.truthy(g >= 0.29 and g <= 0.29 + 0.014, ms(gaps))
    end
end)
