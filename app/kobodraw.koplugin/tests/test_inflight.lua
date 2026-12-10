local T = require("helper")
local Inflight = require("kobodraw.inflight")

local function same_guess(s)
    local g = {}
    for kind in pairs(Inflight.GUESS) do
        g[kind] = s
    end
    return g
end

T.case("inflight says when an area is free and waits only on overlapping updates", function()
    local waited = {}
    local clock = { t = 0 }
    local f = Inflight.new{ guesses = same_guess(0.2), low = 0.05, high = 1, clock = function() return clock.t end,
        wait = function(m) waited[#waited + 1] = m return true end }
    f:sent_update(0, 0, 100, 100, 0, 1)
    f:sent_update(500, 500, 100, 100, 0.1, 2)
    T.eq(f:free_at(50, 50, 10, 10, 0.05), 0.2)
    T.eq(f:free_at(200, 200, 10, 10, 0.05), 0.05)
    T.near(f:free_at(550, 550, 10, 10, 0.15), 0.3, 1e-9)
    clock.t = 0.25
    f:settle(50, 50, 10, 10, 0.25)
    T.same(waited, { 1 })
    -- Done before asked, asked about on time: the estimate shrinks.
    T.near(f.estimate.du, 0.19, 1e-9)
    T.eq(f:free_at(50, 50, 10, 10, 0.26), 0.26)
    f:clear()
    T.eq(f:free_at(550, 550, 10, 10, 0.15), 0.15)
end)

T.case("a wait that blocks sets the estimate to what the update took; a failing call stops the waits", function()
    local clock = { t = 0 }
    local block = 0.3
    local ok = true
    local f = Inflight.new{ guesses = same_guess(0.2), low = 0.05, high = 1, clock = function() return clock.t end,
        wait = function()
            clock.t = clock.t + block
            return ok
        end }
    T.truthy(f:can_wait())
    f:sent_update(0, 0, 10, 10, 0, 1)
    clock.t = 0.2
    f:settle(0, 0, 10, 10, 0.2)
    -- The driver answered when it completed: 0.5 s after the send.
    T.near(f.estimate.du, 0.5, 1e-9)
    T.eq(f.blocked, 1)
    -- Asked too early, it blocks again and the estimate comes down to
    -- what the update took.
    block = 0.1
    f:sent_update(0, 0, 10, 10, 1, 2)
    clock.t = 1.2
    f:settle(0, 0, 10, 10, 1.2)
    T.near(f.estimate.du, 0.3, 1e-9)
    ok = false
    f:sent_update(0, 0, 10, 10, 1, 2)
    f:settle(0, 0, 10, 10, 2)
    T.eq(f.broken, "the wait call failed")
    T.falsy(f:can_wait())
    T.falsy(Inflight.new{}:can_wait(), "nor without a wait call")
    f:sent_update(0, 0, 10, 10, 3, 3)
    local waits = f.waits
    f:settle(0, 0, 10, 10, 4)
    T.eq(f.waits, waits)
end)

T.case("each kind of update runs for its own time and adapts on its own", function()
    local clock = { t = 0 }
    local block = 0
    local f = Inflight.new{ clock = function() return clock.t end,
        wait = function() clock.t = clock.t + block return true end }
    T.eq(f.estimate.du, Inflight.GUESS.du)
    T.eq(f.estimate.clean_color, Inflight.GUESS.clean_color)
    f:sent_update(0, 0, 100, 100, 0, 1, "a2")
    f:sent_update(200, 0, 100, 100, 0, 2, "clean")
    f:sent_update(400, 0, 100, 100, 0, 3, "flash_color")
    T.near(f:free_at(10, 10, 5, 5, 0), Inflight.GUESS.a2, 1e-9)
    T.near(f:free_at(210, 10, 5, 5, 0), Inflight.GUESS.clean, 1e-9)
    T.near(f:free_at(0, 0, 500, 100, 0), Inflight.GUESS.flash_color, 1e-9)
    -- The clean refresh took longer than its guess: only its kind grows.
    clock.t = Inflight.GUESS.clean
    block = 0.1
    f:settle(210, 10, 5, 5, clock.t)
    T.near(f.estimate.clean, Inflight.GUESS.clean + 0.1, 1e-9)
    T.eq(f.estimate.a2, Inflight.GUESS.a2)
    T.eq(f.estimate.du, Inflight.GUESS.du)
    T.truthy(not pcall(f.sent_update, f, 0, 0, 1, 1, 0, 4, "nonsense"), "an unknown kind is an error")
end)

T.case("one settle lowers at most one estimate, and none after one of its waits blocked", function()
    local clock = { t = 0 }
    local ends = {}
    local f = Inflight.new{ guesses = same_guess(0.2), low = 0.05, high = 1, clock = function() return clock.t end,
        wait = function(m)
            clock.t = math.max(clock.t, ends[m])
            return true
        end }
    -- Live ink: five updates over the rect, all done when asked about.
    for i = 1, 5 do
        f:sent_update(0, 0, 10, 10, i * 0.017, i, "du")
        ends[i] = i * 0.017 + 0.15
    end
    clock.t = 0.3
    f:settle(0, 0, 10, 10, 0.3)
    T.eq(f.waits, 5)
    T.near(f.estimate.du, 0.2 * (1 - Inflight.SHRINK), 1e-9, "lowered once, not five times")
    -- A clean refresh still running, then two A2 updates that were done:
    -- the first wait blocks, and the clock it moved says nothing about the
    -- others.
    f:sent_update(0, 0, 10, 10, 1, 10, "clean")
    ends[10] = 1.5
    f:sent_update(0, 0, 10, 10, 1.1, 11, "a2")
    ends[11] = 1.2
    f:sent_update(0, 0, 10, 10, 1.15, 12, "a2")
    ends[12] = 1.25
    clock.t = 1.3
    f:settle(0, 0, 10, 10, 1.3)
    T.near(f.estimate.clean, 0.5, 1e-9)
    T.eq(f.estimate.a2, 0.2)
end)

T.case("a wait that returns at once lowers the estimate below the time asked", function()
    local clock = { t = 0 }
    local f = Inflight.new{ guesses = same_guess(0.2), low = 0.05, high = 1, clock = function() return clock.t end,
        wait = function() return true end }
    f:sent_update(0, 0, 10, 10, 0, 1, "a2")
    -- Asked 120 ms after the send, before the estimated end: the update
    -- took 120 ms at most.
    clock.t = 0.12
    f:settle(0, 0, 10, 10, 0.12)
    T.near(f.estimate.a2, 0.12 * (1 - Inflight.SHRINK), 1e-9)
    -- Asked long after the end: nothing learned.
    f:sent_update(0, 0, 10, 10, 1, 2, "a2")
    clock.t = 2
    f:settle(0, 0, 10, 10, 2)
    T.near(f.estimate.a2, 0.12 * (1 - Inflight.SHRINK), 1e-9)
end)

T.case("drag frames keep their own estimates apart from live ink", function()
    local clock = { t = 0 }
    local f = Inflight.new{ clock = function() return clock.t end,
        wait = function() clock.t = clock.t + 0.2 return true end }
    -- Ink that overlapped the ink before it ran long.
    f:sent_update(0, 0, 10, 10, 0, 1, "du")
    clock.t = Inflight.GUESS.du
    f:settle(0, 0, 10, 10, clock.t)
    T.near(f.estimate.du, Inflight.GUESS.du + 0.2, 1e-9)
    T.eq(f.estimate.frame_du, Inflight.GUESS.frame_du)
    T.eq(f.estimate.frame_a2, Inflight.GUESS.frame_a2)
end)

T.case("estimates stay inside their bounds", function()
    local clock = { t = 0 }
    local f = Inflight.new{ low = 0.1, high = 0.5, clock = function() return clock.t end,
        wait = function() clock.t = clock.t + 1 return true end }
    f:sent_update(0, 0, 10, 10, 0, 1, "flash_color")
    clock.t = 0.64
    f:settle(0, 0, 10, 10, 0.64)
    T.eq(f.estimate.flash_color, 0.5)
    local g = Inflight.new{ low = 0.1, high = 0.5, clock = function() return clock.t end,
        wait = function() return true end }
    for i = 1, 200 do
        local t = i * 10
        clock.t = t + g.estimate.a2
        g:sent_update(0, 0, 10, 10, t, i, "a2")
        g:settle(0, 0, 10, 10, clock.t)
    end
    T.eq(g.estimate.a2, 0.1)
end)

T.case("a long update is not forgotten while many short ones come and go", function()
    local f = Inflight.new{}
    -- A colour clean refresh, then a second of live ink every 17 ms
    -- elsewhere: more updates than slots.
    f:sent_update(0, 0, 300, 300, 0, 1, "clean_color")
    for i = 1, 100 do
        f:sent_update(400 + i, 400, 16, 16, i * 0.017 - 0.5, i + 1, "du")
    end
    T.near(f:free_at(10, 10, 5, 5, 0.1), Inflight.GUESS.clean_color, 1e-9)
    -- When every slot runs, the one that ends first makes room.
    local g = Inflight.new{}
    for i = 1, Inflight.SLOTS do
        g:sent_update(i * 20, 0, 10, 10, 0, i, i == 1 and "a2" or "clean_color")
    end
    g:sent_update(5000, 0, 10, 10, 0.01, 999, "du")
    T.eq(g:free_at(20, 0, 10, 10, 0.01), 0.01, "the a2 update made room")
    T.near(g:free_at(40, 0, 10, 10, 0.01), Inflight.GUESS.clean_color, 1e-9)
end)

T.case("waiting rects join when they overlap and keep the stronger kind", function()
    local w = Inflight.Waiting.new{ du = 1, gentle = 2 }
    w:add("du", 0, 0, 10, 10)
    w:add("du", 100, 100, 10, 10)
    T.eq(w.count, 2)
    -- Overlaps both: all three become one, with the stronger kind.
    w:add("gentle", 5, 5, 100, 100)
    T.eq(w.count, 1)
    local found
    for i = 1, Inflight.Waiting.SLOTS do
        local kind, x, y, ww, hh = w:get(i)
        if kind then
            found = { kind, x, y, ww, hh }
        end
    end
    T.same(found, { "gentle", 0, 0, 110, 110 })
    T.truthy(w:overlaps(50, 50, 1, 1))
    T.falsy(w:overlaps(200, 200, 1, 1))
    w:add("du", 300, 300, 0, 10)
    T.eq(w.count, 1, "an empty rect waits for nothing")
    w:clear()
    T.eq(w.count, 0)
    T.falsy(w:get(1))
end)

T.case("waiting rects join the one they grow least when every slot is taken", function()
    local w = Inflight.Waiting.new{ du = 1, gentle = 2 }
    for i = 1, Inflight.Waiting.SLOTS do
        w:add("du", i * 100, 0, 10, 10)
    end
    T.eq(w.count, Inflight.Waiting.SLOTS)
    w:add("du", 312, 0, 10, 10)
    T.eq(w.count, Inflight.Waiting.SLOTS)
    local kind, x, y, ww, hh = w:get(3)
    T.same({ kind, x, y, ww, hh }, { "du", 300, 0, 22, 10 })
    w:remove(3)
    T.eq(w.count, Inflight.Waiting.SLOTS - 1)
    T.falsy(w:get(3))
end)
