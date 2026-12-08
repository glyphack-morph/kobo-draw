--[[
Paces the frames of a page drag or zoom by the panel instead of a fixed
timer. A frame sent while the panel still shows the one before mixes the
two on screen, and one sent long after it wastes time, so frames go out
as soon as the panel is done with the previous one.

The pacer keeps an estimate of how long the panel takes to show a full
screen frame. The caller asks how long to wait before the next frame
(Pacing:delay), schedules the frame for then, and right before sending it
lets the pacer wait for the previous frame's update to complete
(Pacing:ready). That wait returns at once when the estimate was right. When
it blocks, the panel was slower than the estimate and the estimate grows
to what it took; when it never blocks the estimate shrinks a little each
frame, so it follows the panel both ways.

The wait itself is a function given by the caller (the driver's "wait for
update complete" call on the frame's marker). Without one, or once it
fails or blocks far too long, the pacer runs on its estimate alone.

No KOReader requires: time comes from the caller, in seconds.
]]

local max, min = math.max, math.min

local Pacing = {}
Pacing.__index = Pacing

-- A wait shorter than this did not block.
Pacing.BLOCK = 0.004
-- Share the estimate shrinks by after a frame whose wait did not block.
Pacing.SHRINK = 0.04
-- Margin added to a measured frame time when the estimate grows.
Pacing.GROW = 1.1
-- A wait longer than this means the driver call misbehaves: stop using it.
Pacing.STUCK = 1.5

-- opts: estimate (seconds a full screen frame takes, first guess), low and
-- high (bounds for the estimate), wait (function(marker) returning true
-- once the update with that marker completed, false when the call failed;
-- optional), clock (function returning seconds; needed with wait).
function Pacing.new(opts)
    return setmetatable({
        estimate = opts.estimate or 0.25,
        low = opts.low or 0.08,
        high = opts.high or 1,
        wait = opts.wait,
        clock = opts.clock,
        -- When the last frame was sent and its marker (nil without one).
        sent_at = nil,
        marker = nil,
        -- Why waiting was given up, or nil.
        broken = nil,
    }, Pacing)
end

-- Forgets the last frame, for a new drag.
function Pacing:reset()
    self.sent_at = nil
    self.marker = nil
end

-- Seconds until the next frame should go out, 0 when it can go now.
function Pacing:delay(now)
    if not self.sent_at then
        return 0
    end
    return max(0, self.sent_at + self.estimate - now)
end

-- When the last frame is expected to be fully shown, or nil.
function Pacing:done_at()
    return self.sent_at and self.sent_at + self.estimate or nil
end

-- Waits until the panel finished the last frame, when the driver can tell,
-- and adapts the estimate. Call right before sending the next frame, once
-- Pacing:delay says 0. Returns the time after the wait.
function Pacing:ready(now)
    local sent_at, marker, wait = self.sent_at, self.marker, self.wait
    if not (sent_at and marker and wait) or self.broken then
        return now
    end
    local ok = wait(marker)
    local after = self.clock()
    local blocked = after - now
    if not ok then
        self.broken = "the wait call failed"
        return after
    end
    if blocked > Pacing.STUCK then
        self.broken = string.format("the wait call blocked %.2f s", blocked)
        return after
    end
    if blocked > Pacing.BLOCK then
        -- The panel was still busy: the frame took this long at least.
        self.estimate = min(self.high, max(self.estimate, (after - sent_at) * Pacing.GROW))
    elseif now - sent_at < self.estimate * 1.5 then
        -- Done before we asked, and we asked about on time: try shorter.
        self.estimate = max(self.low, self.estimate * (1 - Pacing.SHRINK))
    end
    return after
end

-- Records a frame sent at `now` with the update marker, if any.
function Pacing:sent(now, marker)
    self.sent_at = now
    self.marker = marker
end

return Pacing
