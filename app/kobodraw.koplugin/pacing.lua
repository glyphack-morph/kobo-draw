--[[
Paces the frames of a page drag or zoom by the panel instead of a fixed
timer. A frame sent while the panel still shows the one before mixes the
two on screen, and one sent long after it wastes time, so frames go out
as soon as the panel is done with the previous one.

When the display driver can say when an update completed (MTK Kobos), the
frames are timed like every other update the canvas sends, by inflight.lua:
the next frame is due when the updates over the drag band should be done
(Inflight:free_at, with one estimate per kind of update, so the DU first
frame of an A2 drag and the A2 frames after it each have their own), and
right before it is sent Inflight:settle asks the driver to wait for them
and corrects those estimates. One estimate per kind and one wait per
update: an earlier pacer kept a second estimate of the same updates and
waited on them first, so inflight's own waits never blocked and its
estimates only shrank, and a DU frame that blocked made the A2 frames
after it, and in later drags, as slow as DU.

The pacer adds what inflight cannot know: how long a frame takes to draw.
The next frame starts that much before the band should be free, so it is
drawn while the panel still shows the one before and goes out the moment
the panel is done. Starting early is safe because the driver's wait, not
the estimate, keeps a frame from going out over a running update. The
draw time is the smaller of the last two frames' (from the moment a frame
was due until Pacing:ready), so one slow frame (a picture decoded on the
way, or the first frame of a drag, which draws everything) does not make
the next one start too early; until two frames of a drag ran it is 0.

Without the driver's wait (Screen updates through KOReader, other
devices, or once the wait call failed) nothing tells when the panel is
done: frames go out a fixed frame time apart and no earlier than the band
should be free.

No KOReader requires: time comes from the caller, in seconds.
]]

local max, min = math.max, math.min

local Pacing = {}
Pacing.__index = Pacing

-- opts: estimate (seconds from one frame's send call to the next when the
-- driver cannot wait: a fixed frame time).
function Pacing.new(opts)
    return setmetatable({
        fixed = opts.estimate or 0.25,
        -- The frame time the drag is paced to, for the speed counters: from
        -- the last frame's send until the band should be free, or the fixed
        -- frame time; nil until a frame was paced.
        estimate = nil,
        -- How much before the band should be free the next frame starts.
        lead = 0,
        -- When the last frame of the drag was sent, when the next one was
        -- due, and how long the last one took to draw (nil when unknown).
        sent_at = nil,
        due = nil,
        took = nil,
    }, Pacing)
end

-- Forgets the frames of the last drag, for a new one.
function Pacing:reset()
    self.sent_at, self.due, self.took = nil, nil, nil
    self.lead = 0
end

-- Seconds until the next frame should start, 0 when it can start now.
-- `free_at` is when every update over the drag band should be done
-- (Inflight:free_at); `waits` is true when the driver will be asked to wait
-- for them right before the send (Inflight:can_wait).
function Pacing:delay(now, free_at, waits)
    local at
    if waits then
        at = free_at - self.lead
        if self.sent_at and free_at > now then
            self.estimate = free_at - self.sent_at
        end
    else
        at = self.sent_at and max(free_at, self.sent_at + self.fixed) or free_at
        self.estimate = self.fixed
    end
    local delay = max(0, at - now)
    self.due = now + delay
    return delay
end

-- Call when the frame is drawn, right before the wait for the panel and the
-- send: measures how long it took to draw. Returns `now`.
function Pacing:ready(now)
    local due = self.due
    if due then
        local took = max(0, now - due)
        self.lead = self.took and min(self.took, took) or 0
        self.took = took
        self.due = nil
    end
    return now
end

-- Records a frame whose send call returned at `now`.
function Pacing:sent(now)
    self.sent_at = now
end

return Pacing
