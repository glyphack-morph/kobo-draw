--[[
Remembers the display updates that may still be running, by screen rect
and kind, so that no update is sent over an area whose last update the
panel is still driving, and keeps the rects that wait for that.

Why: the MTK display driver (hwtcon) holds back the pixels of a new update
that a running update is still driving and redraws them when that one
ends, with the waveform chosen again by the driver: on the colour screen a
DU or A2 update then becomes GCC16, the slow colour waveform. On the Libra
Colour six full screen DU frames sent 50 ms apart took 1.4 to 1.7 s
instead of 0.3. Updates over separate areas run in parallel.

Each update is kept with its kind, marker and the time its send call
returned. An update counts as running until its expected end: sent plus
the estimate of its kind. The kinds and their first guesses, in seconds
after the send call returned, are the times measured on a Libra Colour at
22 C plus a small margin (see Inflight.GUESS). Waveform times change with
the temperature, so nothing may depend on a guess being right: before an
update is sent over an area, Inflight:free_at says when the updates over
it should be done; once that time has come, Inflight:settle asks the
driver to wait for them (the wait returns at once for a finished update)
and corrects the estimate of each kind. A wait that blocked returned when
the update completed, so the estimate becomes what the update took. A
wait that returned at once only says the update took no longer than the
time since its send; when it was asked about on time, the estimate is
lowered a little (Inflight.SHRINK) to find out whether the panel got
faster, and the next wait that blocks sets it right again. So the
estimate stays just below the panel's time (by at most Inflight.SHRINK of
it plus Inflight.BLOCK), the waits block rarely and briefly, and an update
scheduled by it goes out when the panel is done. One settle lowers at
most one estimate, and none after one of its waits blocked: the clock has
moved on, so the other waits say nothing new. For the same reason each
update is waited for once only (drag frames too, see pacing.lua): a second
wait always returns at once.

Inflight.Waiting is a few rects that wait for their area to be free, each
with the kind of update it will be sent with. A new rect that overlaps one
already waiting joins it, so one update shows both.

Fixed arrays, nothing is allocated per update. No KOReader requires: time
comes from the caller, in seconds.
]]

local max, min = math.max, math.min

local Inflight = {}
Inflight.__index = Inflight

-- Update kinds and their first guesses in seconds from the moment the
-- send call returned until the driver says the update is complete. The
-- driver's own times on the Libra Colour: A2 120 to 127 ms, DU and AUTO
-- on black and white 212 to 223 (AUTO picks GL16, 307 to 322, when grey
-- levels changed), GLR16 314 to 322, GC16 full 401 to 410, GCC16 612 to
-- 621, GLRC16 632 to 642, each plus about 10 ms. Measured from the send
-- call's return these do not grow with the area: the send call itself
-- does the colour processing, up to 66 ms for the full screen.
Inflight.GUESS = {
    -- DU partial of live ink, also through KOReader's fast refresh. Live
    -- ink goes out over whatever runs, and the driver redraws the pixels
    -- it lands on after the running update with a slow waveform, so an ink
    -- update can take far longer than DU: on the Libra Colour the clean
    -- refresh after a black zigzag went out 0.6 to 0.8 s after the pen
    -- lift with a clean delay of 30 ms (picture speed test of 2026-12-11),
    -- which fits its wait for the ink blocking that long.
    du = 0.24,
    -- A2 partial of live ink.
    a2 = 0.14,
    -- AUTO partial of live ink and the lasso line over a picture, sent in
    -- place of DU or A2 there (GL16 when grey levels change, 307 to 322
    -- ms). Held back by the driver like du; kept apart from gentle below,
    -- so the time ink took never paces the toolbar.
    auto = 0.33,
    -- DU and A2 over an area where nothing runs: drag and zoom frames over
    -- the drag band, the frames of a selection drag and changed areas,
    -- which all wait until their area is free, with or without CFA_SKIP.
    -- The driver's answer is the waveform's own time. On the kinds above
    -- the time ink took would pace them: a selection drag sent as "du" got
    -- a frame only every 0.38 to 0.79 s on the Libra Colour.
    frame_du = 0.24,
    frame_a2 = 0.14,
    -- AUTO partial: the gentle clean refresh, toolbar repaints, KOReader's
    -- "ui" refresh, a changed area over a picture.
    gentle = 0.33,
    -- GLR16 full: the clean refresh of black ink.
    clean = 0.34,
    -- GLRC16 full with colour processing: the clean refresh of colour.
    clean_color = 0.66,
    -- GC16 full: the flashing refresh after a drag or the Refresh button.
    flash = 0.43,
    -- GCC16 full: the same with colour.
    flash_color = 0.64,
}

-- Updates remembered. Live ink sends one about every 17 ms, so this
-- covers about a second of ink; a slot whose update still runs is only
-- reused when every slot holds a running update.
Inflight.SLOTS = 64
-- A wait shorter than this did not block.
Inflight.BLOCK = 0.004
-- Share an estimate is lowered by after a wait that did not block.
Inflight.SHRINK = 0.05
-- A wait longer than this means the driver call misbehaves: stop using it.
Inflight.STUCK = 1.5

-- opts: guesses (kind to seconds, Inflight.GUESS when nil; a kind missing
-- there falls back to du), low and high (bounds for every estimate), wait
-- (function(marker) returning true once the update with that marker
-- completed, false when the call failed; optional), clock (function
-- returning seconds; needed with wait).
function Inflight.new(opts)
    local n = Inflight.SLOTS
    local guesses = opts.guesses or Inflight.GUESS
    local estimate = {}
    for kind, guess in pairs(Inflight.GUESS) do
        estimate[kind] = guesses[kind] or guesses.du or guess
    end
    local self = setmetatable({
        -- Seconds each kind takes, adapted as the driver answers.
        estimate = estimate,
        low = opts.low or 0.05,
        high = opts.high or 1.5,
        wait = opts.wait,
        clock = opts.clock,
        broken = nil,
        -- The updates: rect, kind, marker (0 when none), when the send
        -- call returned, and whether it is known to be done. `next` is
        -- where the search for a free slot starts.
        x = {}, y = {}, w = {}, h = {}, kind = {}, marker = {}, sent = {}, done = {},
        next = 1,
        -- Waits asked of the driver and how many blocked, for the speed
        -- counters.
        waits = 0, blocked = 0,
    }, Inflight)
    for i = 1, n do
        self.x[i], self.y[i], self.w[i], self.h[i] = 0, 0, 0, 0
        self.kind[i], self.marker[i], self.sent[i], self.done[i] = "du", 0, 0, true
    end
    return self
end

-- When the update in slot i should be done.
local function ends(self, i)
    return self.sent[i] + self.estimate[self.kind[i]]
end

-- Remembers an update of `kind` (a key of Inflight.GUESS, "du" when nil)
-- over the rect (x, y, w, h) whose send call returned at `now`, with its
-- marker or nil.
function Inflight:sent_update(x, y, w, h, now, marker, kind)
    kind = kind or "du"
    if not self.estimate[kind] then
        error("unknown update kind " .. tostring(kind), 2)
    end
    local n = Inflight.SLOTS
    local done = self.done
    -- A slot that is done or should be, from `next` on; otherwise the one
    -- that ends first.
    local i, first, first_end = nil, nil, math.huge
    local s = self.next
    for _ = 1, n do
        if done[s] or ends(self, s) <= now then
            i = s
            break
        end
        local e = ends(self, s)
        if e < first_end then
            first, first_end = s, e
        end
        s = s % n + 1
    end
    i = i or first
    self.x[i], self.y[i], self.w[i], self.h[i] = x, y, w, h
    self.kind[i], self.marker[i], self.sent[i], done[i] = kind, marker or 0, now, false
    self.next = i % n + 1
end

local function overlaps(self, i, x, y, w, h)
    local ix, iy = self.x[i], self.y[i]
    return ix < x + w and x < ix + self.w[i] and iy < y + h and y < iy + self.h[i]
end

-- When every remembered update over the rect should be done: `now` or
-- earlier when none is running there.
function Inflight:free_at(x, y, w, h, now)
    local at = now
    local done = self.done
    for i = 1, Inflight.SLOTS do
        if not done[i] then
            local e = ends(self, i)
            if e <= now - 2 * self.estimate[self.kind[i]] then
                -- Long over, whatever the driver says.
                done[i] = true
            elseif e > at and overlaps(self, i, x, y, w, h) then
                at = e
            end
        end
    end
    return at
end

-- True when settle asks the driver to wait for the updates.
function Inflight:can_wait()
    return self.wait ~= nil and not self.broken
end

-- Waits until the updates over the rect are done, when the driver can
-- tell, and corrects the estimates. Call once free_at says the time has
-- come, so the waits return at once or nearly. Returns the time after the
-- waits.
function Inflight:settle(x, y, w, h, now)
    local wait = self.wait
    local sent, done, marker, kind = self.sent, self.done, self.marker, self.kind
    -- Whether a wait of this settle blocked or lowered an estimate already.
    local moved = false
    for i = 1, Inflight.SLOTS do
        if not done[i] and overlaps(self, i, x, y, w, h) then
            done[i] = true
            if wait and marker[i] ~= 0 and not self.broken then
                local k = kind[i]
                local est = self.estimate[k]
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
                    -- The driver answered when the update completed.
                    self.blocked = self.blocked + 1
                    self.estimate[k] = max(self.low, min(self.high, after - sent[i]))
                    moved = true
                elseif not moved and before - sent[i] < est * 1.5 then
                    -- Done before we asked, and we asked about on time:
                    -- try a little shorter.
                    self.estimate[k] = max(self.low, min(est, before - sent[i]) * (1 - Inflight.SHRINK))
                    moved = true
                end
                now = after
            end
        end
    end
    return now
end

-- Forgets every update.
function Inflight:clear()
    for i = 1, Inflight.SLOTS do
        self.done[i] = true
    end
end

-- Rects that wait for their area to be free.

local Waiting = {}
Waiting.__index = Waiting
Inflight.Waiting = Waiting

Waiting.SLOTS = 6

-- `ranks` maps each kind a rect may wait with to a number: when rects of
-- two kinds join, the kind with the higher number is kept (it must show
-- what the other would have).
function Waiting.new(ranks)
    local self = setmetatable({ ranks = ranks, x = {}, y = {}, w = {}, h = {}, kind = {}, count = 0 }, Waiting)
    for i = 1, Waiting.SLOTS do
        self.x[i], self.y[i], self.w[i], self.h[i], self.kind[i] = 0, 0, 0, 0, false
    end
    return self
end

local function union(ax, ay, aw, ah, bx, by, bw, bh)
    local x, y = min(ax, bx), min(ay, by)
    return x, y, max(ax + aw, bx + bw) - x, max(ay + ah, by + bh) - y
end

-- Adds a rect that waits to be sent with an update of `kind`. It joins
-- every waiting rect it overlaps, and those its union then overlaps; when
-- all slots are taken it joins the one it grows least.
function Waiting:add(kind, x, y, w, h)
    if w <= 0 or h <= 0 then
        return
    end
    local ranks = self.ranks
    local xs, ys, ws, hs, kinds = self.x, self.y, self.w, self.h, self.kind
    local n = Waiting.SLOTS
    local joined = true
    while joined do
        joined = false
        for i = 1, n do
            local k = kinds[i]
            if k and xs[i] < x + w and x < xs[i] + ws[i] and ys[i] < y + h and y < ys[i] + hs[i] then
                x, y, w, h = union(x, y, w, h, xs[i], ys[i], ws[i], hs[i])
                if ranks[k] > ranks[kind] then
                    kind = k
                end
                kinds[i] = false
                self.count = self.count - 1
                joined = true
            end
        end
    end
    local best, best_growth = nil, math.huge
    for i = 1, n do
        if not kinds[i] then
            best = i
            break
        end
        local _, _, uw, uh = union(x, y, w, h, xs[i], ys[i], ws[i], hs[i])
        local growth = uw * uh - ws[i] * hs[i]
        if growth < best_growth then
            best, best_growth = i, growth
        end
    end
    if kinds[best] then
        x, y, w, h = union(x, y, w, h, xs[best], ys[best], ws[best], hs[best])
        if ranks[kinds[best]] > ranks[kind] then
            kind = kinds[best]
        end
    else
        self.count = self.count + 1
    end
    xs[best], ys[best], ws[best], hs[best], kinds[best] = x, y, w, h, kind
end

-- The kind and rect waiting in slot i, or false when the slot is empty.
function Waiting:get(i)
    local k = self.kind[i]
    if not k then
        return false
    end
    return k, self.x[i], self.y[i], self.w[i], self.h[i]
end

-- Empties slot i.
function Waiting:remove(i)
    if self.kind[i] then
        self.kind[i] = false
        self.count = self.count - 1
    end
end

-- Empties every slot.
function Waiting:clear()
    for i = 1, Waiting.SLOTS do
        self.kind[i] = false
    end
    self.count = 0
end

-- True when a waiting rect overlaps the rect.
function Waiting:overlaps(x, y, w, h)
    for i = 1, Waiting.SLOTS do
        if self.kind[i] and self.x[i] < x + w and x < self.x[i] + self.w[i]
            and self.y[i] < y + h and y < self.y[i] + self.h[i] then
            return true
        end
    end
    return false
end

return Inflight
