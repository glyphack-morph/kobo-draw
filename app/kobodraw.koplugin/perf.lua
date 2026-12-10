--[[
Speed counters of the open canvas: how long the stylus callback takes per
pen sample, how old the newest pen sample is when its live refresh goes
to the display, and how often drag frames go out and what they cost.

The canvas keeps one Perf only while the pen diagnostics are on or the
speed test runs; otherwise it has none, and every hook is a single nil
check. The counters gather a window (the diagnostics line shows and
resets it every half second) and, for the speed test, can also record
every value (Perf:record).

Times are whole microseconds from the caller's clock (KOReader's fts).
Event times come from the kernel's input event timestamps, which may be
in the realtime or the monotonic clock: the first one seen decides which,
by which clock it lies just behind, and they are moved onto the monotonic
clock from then on.

No KOReader requires.
]]

local floor = math.floor

local Perf = {}
Perf.__index = Perf

-- An event older than this when its handler starts means the clock guess
-- does not fit.
local MAX_EVENT_AGE = 10 * 1000000

-- opts: clock() (monotonic microseconds), realtime() (wall clock
-- microseconds, optional: without it event times count as monotonic).
function Perf.new(opts)
    local self = setmetatable({
        clock = opts.clock,
        realtime = opts.realtime,
        -- nil until the first event time decides; then "monotonic",
        -- "realtime" or "unknown", and the offset that moves an event
        -- time onto the monotonic clock.
        event_clock = nil,
        event_offset = 0,
        -- Event times of the oldest and newest pen sample not yet sent to
        -- the display (monotonic, 0 when none).
        oldest = 0,
        newest = 0,
        -- Recorded values for the speed test, or nil.
        rec = nil,
    }, Perf)
    self:reset()
    return self
end

-- Starts a new window.
function Perf:reset()
    self.samples, self.handler_sum, self.handler_max = 0, 0, 0
    self.lag_n, self.lag_sum, self.lag_max = 0, 0, 0
    self.input_n, self.input_sum, self.input_max = 0, 0, 0
    self.frames, self.frame_first, self.frame_last, self.frame_cpu_sum, self.frame_cpu_max = 0, 0, 0, 0, 0
end

-- Keeps every value from now on, for the speed test: lists of samples
-- (event time, handler start, handler end, touching), updates (sent at,
-- oldest and newest event) and frames (start, sent at, send call start,
-- copy start and copy end, each or false). Perf.on_frame, when set, is
-- called with each frame's entry as it is recorded.
function Perf:record()
    self.rec = {
        samples = {}, updates = {}, frames = {},
    }
    return self.rec
end

-- The monotonic time of an input event timestamp `ev` (microseconds in
-- the input's clock), or nil when there is none. `now` is the monotonic
-- time the handler started.
function Perf:event_time(ev, now)
    if not ev then
        return nil
    end
    local kind = self.event_clock
    if not kind then
        local age = now - ev
        if age >= 0 and age < MAX_EVENT_AGE then
            kind = "monotonic"
            self.event_offset = 0
        elseif self.realtime then
            local real = self.realtime()
            local rage = real - ev
            if rage >= 0 and rage < MAX_EVENT_AGE then
                kind = "realtime"
                self.event_offset = now - real
            else
                kind = "unknown"
            end
        else
            kind = "unknown"
        end
        self.event_clock = kind
    end
    if kind == "unknown" then
        return nil
    end
    return ev + self.event_offset
end

-- Called before the stylus callback handles a sample. `ev` is the
-- sample's input event time (slot.timev) or nil. Returns the start time.
function Perf:before_sample(ev)
    local now = self.clock()
    local t = self:event_time(ev, now)
    self.current_event = t
    if t then
        if self.oldest == 0 then
            self.oldest = t
        end
        self.newest = t
        local age = now - t
        self.input_n = self.input_n + 1
        self.input_sum = self.input_sum + age
        if age > self.input_max then
            self.input_max = age
        end
    end
    return now
end

-- Called after the stylus callback handled a sample that started at
-- `start`. `touching` is whether the pen touched the screen.
function Perf:after_sample(start, touching)
    local now = self.clock()
    local dt = now - start
    self.samples = self.samples + 1
    self.handler_sum = self.handler_sum + dt
    if dt > self.handler_max then
        self.handler_max = dt
    end
    local rec = self.rec
    if rec then
        local s = rec.samples
        s[#s + 1] = { self.current_event or false, start, now, touching and true or false }
    end
    if not touching then
        -- Hover samples are never drawn, so they never wait for a refresh.
        self.oldest, self.newest = 0, 0
    end
end

-- Called when a live ink refresh went to the display. The newest and
-- oldest samples it shows are forgotten.
function Perf:update_sent()
    local newest = self.newest
    if newest == 0 then
        return
    end
    local now = self.clock()
    local lag = now - newest
    self.lag_n = self.lag_n + 1
    self.lag_sum = self.lag_sum + lag
    if lag > self.lag_max then
        self.lag_max = lag
    end
    local rec = self.rec
    if rec then
        local u = rec.updates
        u[#u + 1] = { now, self.oldest, newest }
    end
    self.oldest, self.newest = 0, 0
end

-- Called when a drag frame went to the display. `start` is when the frame
-- began to be drawn, `send` (optional) when the display update was asked
-- for, after the frame was rendered and copied: the frame's time splits
-- into render and copy (start to send) and the send call (send to now).
-- `copy` and `copied` (optional) are when the copy to the framebuffer
-- began and ended, so that render, copy and the wait for the panel before
-- the send can be told apart (the picture speed test).
function Perf:frame_sent(start, send, copy, copied)
    local now = self.clock()
    local cpu = now - start
    if self.frames == 0 then
        self.frame_first = now
    end
    self.frames = self.frames + 1
    self.frame_last = now
    self.frame_cpu_sum = self.frame_cpu_sum + cpu
    if cpu > self.frame_cpu_max then
        self.frame_cpu_max = cpu
    end
    local rec = self.rec
    if rec then
        local f = rec.frames
        local entry = { start, now, send or false, copy or false, copied or false }
        f[#f + 1] = entry
        if self.on_frame then
            self.on_frame(entry)
        end
    end
end

local function ms(us)
    return us / 1000
end

-- The window as a short line for the diagnostics, or nil when nothing was
-- counted. `estimate` is the drag pacer's frame time in seconds, or nil.
function Perf:text(estimate)
    local parts = {}
    if self.samples > 0 then
        parts[#parts + 1] = string.format("pen %.2f ms max %.1f", ms(self.handler_sum / self.samples),
            ms(self.handler_max))
    end
    if self.input_n > 0 then
        parts[#parts + 1] = string.format("input %.0f ms max %.0f", ms(self.input_sum / self.input_n),
            ms(self.input_max))
    end
    if self.lag_n > 0 then
        parts[#parts + 1] = string.format("ink %.0f ms max %.0f", ms(self.lag_sum / self.lag_n), ms(self.lag_max))
    end
    if self.frames > 1 then
        local span = self.frame_last - self.frame_first
        parts[#parts + 1] = string.format("drag %.1f fps draw %.0f ms max %.0f%s", (self.frames - 1) * 1000000 / span,
            ms(self.frame_cpu_sum / self.frames), ms(self.frame_cpu_max),
            estimate and string.format(" pacer %d ms", floor(estimate * 1000 + 0.5)) or "")
    end
    if #parts == 0 then
        return nil
    end
    return table.concat(parts, "  ")
end

return Perf
