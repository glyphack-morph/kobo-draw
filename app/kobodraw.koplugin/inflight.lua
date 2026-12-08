--[[
Remembers the display updates that may still be running, by screen rect,
so an update that changes pixels is not sent over an area whose last
update the panel is still driving.

Why: the MTK display driver (hwtcon) holds back the pixels of a new update
that a running update is still driving and redraws them when that one
ends, with the waveform chosen again by the driver: on the colour screen a
DU or A2 update then becomes GCC16, the slow colour waveform. Live ink
only adds black pixels to white ones the update before did not touch, so
it rarely collides, but a preview, an eraser step or a repair repaints
pixels the update before just changed.

Each update is kept with its marker and the time it went out. An update
counts as running until its expected end (sent + estimate). Before an
update is sent over an area, Inflight:free_at says when the updates over
that area should be done; once that time has come, Inflight:settle asks
the driver to wait for them (the wait returns at once for a finished
update) and adapts the estimate the way pacing.lua does: it grows to what
an update really took when the wait blocked and shrinks a little when it
did not.

A fixed ring of the last SLOTS updates; nothing is allocated per update.
No KOReader requires: time comes from the caller, in seconds.
]]

local max, min = math.max, math.min

local Inflight = {}
Inflight.__index = Inflight

-- Updates remembered. Live ink sends one about every 16 ms, so this
-- covers about half a second of ink.
Inflight.SLOTS = 32
-- A wait shorter than this did not block.
Inflight.BLOCK = 0.004
-- Share the estimate shrinks by after a wait that did not block.
Inflight.SHRINK = 0.05
-- Margin added to a measured update time when the estimate grows.
Inflight.GROW = 1.1
-- A wait longer than this means the driver call misbehaves: stop using it.
Inflight.STUCK = 1.5

-- opts: estimate (seconds a fast update takes, first guess), low and high
-- (bounds for the estimate), wait (function(marker) returning true once
-- the update with that marker completed, false when the call failed;
-- optional), clock (function returning seconds; needed with wait).
function Inflight.new(opts)
    local n = Inflight.SLOTS
    local self = setmetatable({
        estimate = opts.estimate or 0.25,
        low = opts.low or 0.05,
        high = opts.high or 1,
        wait = opts.wait,
        clock = opts.clock,
        broken = nil,
        -- Ring of updates: rect, marker (0 when none), when sent, and
        -- whether it is known to be done. `next` is the slot written next.
        x = {}, y = {}, w = {}, h = {}, marker = {}, sent = {}, done = {},
        next = 1,
        -- Waits asked of the driver and how many blocked, for the speed
        -- counters.
        waits = 0, blocked = 0,
    }, Inflight)
    for i = 1, n do
        self.x[i], self.y[i], self.w[i], self.h[i] = 0, 0, 0, 0
        self.marker[i], self.sent[i], self.done[i] = 0, 0, true
    end
    return self
end

-- Remembers an update over the rect (x, y, w, h) sent at `now`, with its
-- marker or nil.
function Inflight:sent_update(x, y, w, h, now, marker)
    local i = self.next
    self.x[i], self.y[i], self.w[i], self.h[i] = x, y, w, h
    self.marker[i], self.sent[i], self.done[i] = marker or 0, now, false
    self.next = i % Inflight.SLOTS + 1
end

local function overlaps(self, i, x, y, w, h)
    local ix, iy = self.x[i], self.y[i]
    return ix < x + w and x < ix + self.w[i] and iy < y + h and y < iy + self.h[i]
end

-- When every remembered update over the rect should be done: `now` or
-- earlier when none is running there.
function Inflight:free_at(x, y, w, h, now)
    local at = now
    local est = self.estimate
    local sent, done = self.sent, self.done
    for i = 1, Inflight.SLOTS do
        if not done[i] then
            local ends = sent[i] + est
            if ends <= now - 2 * est then
                -- Long over, whatever the driver says.
                done[i] = true
            elseif ends > at and overlaps(self, i, x, y, w, h) then
                at = ends
            end
        end
    end
    return at
end

-- Waits until the updates over the rect are done, when the driver can
-- tell, and adapts the estimate. Call once free_at says the time has
-- come. Returns the time after the waits.
function Inflight:settle(x, y, w, h, now)
    local wait = self.wait
    local sent, done, marker = self.sent, self.done, self.marker
    for i = 1, Inflight.SLOTS do
        if not done[i] and overlaps(self, i, x, y, w, h) then
            done[i] = true
            if wait and marker[i] ~= 0 and not self.broken then
                local before = self.clock()
                local ok = wait(marker[i])
                local after = self.clock()
                local blocked = after - before
                self.waits = self.waits + 1
                if not ok then
                    self.broken = "the wait call failed"
                elseif blocked > Inflight.STUCK then
                    self.broken = string.format("the wait call blocked %.2f s", blocked)
                elseif blocked > Inflight.BLOCK then
                    self.blocked = self.blocked + 1
                    self.estimate = min(self.high, max(self.estimate, (after - sent[i]) * Inflight.GROW))
                elseif before - sent[i] < self.estimate * 1.5 then
                    self.estimate = max(self.low, self.estimate * (1 - Inflight.SHRINK))
                end
                now = after
            end
        end
    end
    return now
end

-- Forgets every update, for example after a full refresh that waited.
function Inflight:clear()
    for i = 1, Inflight.SLOTS do
        self.done[i] = true
    end
end

return Inflight
