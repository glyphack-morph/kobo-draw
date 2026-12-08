local T = require("helper")
local SpeedTest = require("kobodraw.speedtest")
local Perf = require("kobodraw.perf")
local Inflight = require("kobodraw.inflight")

local Stats = SpeedTest.Stats

-- Statistics and numbers.

T.case("summary gives median, nearest rank p95, extremes and mean", function()
    local s = Stats.summary({ 5, 1, 4, 2, 3 })
    T.eq(s.n, 5)
    T.eq(s.min, 1)
    T.eq(s.median, 3)
    T.eq(s.max, 5)
    T.eq(s.p95, 5)
    T.eq(s.mean, 3)
    T.eq(Stats.summary({ 1, 2, 3, 4 }).median, 2.5)
    local list = {}
    for i = 1, 100 do
        list[i] = i
    end
    T.eq(Stats.summary(list).p95, 95)
    T.eq(Stats.summary({}), nil)
    T.eq(Stats.text(nil, "ms"), "no samples")
end)

T.case("numbers keep a sensible count of decimals and their unit", function()
    T.eq(SpeedTest.num(123.4), "123")
    T.eq(SpeedTest.num(12.34), "12.3")
    T.eq(SpeedTest.num(1.234), "1.23")
    T.eq(SpeedTest.num(0.1234), "0.123")
    T.eq(SpeedTest.num(nil), "n/a")
    T.eq(Stats.text(Stats.summary({ 1, 2, 3 }), "ms"), "median 2.00 ms, p95 3.00, max 3.00, min 1.00, n 3")
end)

T.case("the synthetic note is the same for the same seed and leaves math.random alone", function()
    math.randomseed(5)
    local want = math.random()
    math.randomseed(5)
    local a = SpeedTest.synthetic_elements{ strokes = 5, points = 4, shapes = 6 }
    T.eq(math.random(), want)
    local b = SpeedTest.synthetic_elements{ strokes = 5, points = 4, shapes = 6 }
    T.eq(#a, 11)
    T.eq(a[1].x, b[1].x)
    T.eq(a[3].points[2][1], b[3].points[2][1])
    T.eq(a[9].strokeStyle, "dashed")
    T.eq(a[11].backgroundColor, "#ffc9c9")
end)

-- Driver log.

local LOG = table.concat({
    "[  1.0] [HWTCON LOG 2]hwtcon_core: update end marker=7",
    "[  1.1] [HWTCON LOG 2]end time=100, time taken=231 ms",
    "[  1.2] unrelated line time taken=5 ms",
    "[  1.3] [HWTCON LOG 2]driver update 8 [0 0 64 64] wfm=1(DU)->10(GCC16) flags 0",
    "[  1.4] [HWTCON LOG 2]hwtcon_core: update end marker=8",
    "[  1.5] [HWTCON LOG 2]end time=200, time taken=650 ms",
}, "\n")

T.case("the driver log gives time taken per marker and waveform changes", function()
    local log = SpeedTest.parse_driver_log(LOG)
    T.eq(log.lines, 5)
    T.eq(log.taken[7], 231)
    T.eq(log.taken[8], 650)
    T.eq(#log.changes, 1)
    T.same(log.changes[1], { marker = 8, from = "DU", to = "GCC16" })
    T.same(SpeedTest.driver_times(log, { 7, 8, 9 }), { 231, 650 })
    T.eq(SpeedTest.parse_driver_log(nil).lines, 0)
end)

-- Analysis.

T.case("pen samples give rate from gaps inside strokes, input age, handler and lag", function()
    local rec = {
        samples = {
            { 1000, 3000, 3100, true },
            { 6000, 8000, 8200, true },
            { 11000, 13000, 13100, true },
            { false, 20000, 20050, false },
            { 900000, 902000, 902100, true },
        },
        updates = { { 10000, 1000, 6000 } },
        frames = {},
    }
    local a = SpeedTest.analyse_pen(rec)
    T.eq(a.touching, 4)
    T.eq(a.hovering, 1)
    T.same(a.gaps, { 5, 5 })
    T.eq(a.rate, 200)
    T.same(a.input, { 2, 2, 2, 2 })
    T.same(a.handler, { 0.1, 0.2, 0.1, 0.1 })
    T.same(a.lag_newest, { 4 })
    T.same(a.lag_oldest, { 9 })
    T.eq(a.no_time, 1)
end)

T.case("finger reports and drag frames give rates without the pauses", function()
    local r = SpeedTest.analyse_reports({ 0, 10000, 20000, 30000, 900000, 910000 })
    T.same(r.gaps, { 10, 10, 10, 10 })
    T.eq(r.rate, 100)
    local f = SpeedTest.analyse_frames({ { 0, 20000 }, { 200000, 220000 }, { 400000, 420000 }, { 5000000, 5030000 } })
    T.eq(f.count, 4)
    T.same(f.draw, { 20, 20, 20, 30 })
    T.same(f.interval, { 200, 200 })
    T.eq(f.fps, 5)
end)

T.case("time_runs prepares untimed, divides per item and always tears down", function()
    local now = 0
    local log = {}
    local times, garbage = SpeedTest.time_runs(function() return now end, {
        n = 3, per = 10,
        setup = function() log[#log + 1] = "setup" end,
        prepare = function(i) log[#log + 1] = "prepare" .. i now = now + 100 end,
        run = function(i) log[#log + 1] = "run" .. i now = now + 0.02 end,
        teardown = function() log[#log + 1] = "teardown" end,
    })
    T.eq(#times, 3)
    T.near(times[1], 2, 1e-6)
    T.truthy(garbage >= 0)
    T.same(log, { "setup", "prepare0", "run0", "prepare1", "run1", "prepare2", "run2", "prepare3", "run3", "teardown" })
    local torn = false
    local ok, err = pcall(SpeedTest.time_runs, function() return 0 end, {
        run = function(i) if i == 2 then error("boom") end end,
        teardown = function() torn = true end,
    })
    T.falsy(ok)
    T.truthy(tostring(err):find("boom"))
    T.truthy(torn)
end)

-- The plan, on a fake device.

local function fake_ui(answers)
    local ui = { said = {}, asked = {}, slept = 0, held = {} }
    function ui.say(text) ui.said[#ui.said + 1] = text end
    function ui.sleep(sec) ui.slept = ui.slept + sec end
    function ui.ask(q)
        ui.asked[#ui.asked + 1] = q
        return answers and answers.ask or "yes"
    end
    function ui.start(text)
        if answers and answers.skip and text:find(answers.skip, 1, true) then
            return false
        end
        return true
    end
    function ui.hold(on) ui.held[#ui.held + 1] = on end
    return ui
end

-- A display driver that takes 1 ms to accept an update and `wfm` ms to
-- show it, on a clock the fake moves.
local function fake_hw(clock, opts)
    opts = opts or {}
    local marker = 0
    local done_at = {}
    local hw = {
        sent = {}, delay = 500, delays = {}, wakes = 0, resets = 0,
        modes = {
            { name = "DU partial", ms = 200 },
            { name = "GC16 full", ms = 600 },
            { name = "REFUSED", refuse = true },
        },
        rects = {
            { name = "pen box", x = 10, y = 10, w = 64, h = 64 },
            { name = "quarter screen", x = 0, y = 0, w = 300, h = 400 },
            { name = "full screen", x = 0, y = 0, w = 600, h = 800 },
        },
        square = { x = 200, y = 80, w = 200, h = 200 },
        visible = { { name = "A2, no flags", ms = 100 } },
    }
    function hw.paint() end
    function hw.send(rect, m)
        if m.refuse then
            return nil, "errno 22"
        end
        clock.t = clock.t + 0.001
        marker = marker + 1
        done_at[marker] = clock.t + (m.ms or 100) / 1000
        hw.sent[#hw.sent + 1] = { rect = rect.name, mode = m.name, marker = marker }
        return marker
    end
    function hw.wait_submission()
        if opts.no_submission then
            return false, "not defined in this KOReader"
        end
        clock.t = clock.t + 0.002
        return true
    end
    function hw.wait_complete(m)
        if done_at[m] and done_at[m] > clock.t then
            clock.t = done_at[m]
        end
        return true
    end
    function hw.get_delay() return hw.delay end
    function hw.set_delay(ms)
        hw.delays[#hw.delays + 1] = ms
        hw.delay = ms
        return true
    end
    function hw.wake()
        hw.wakes = hw.wakes + 1
        return true
    end
    function hw.koreader_fast() end
    function hw.reset() hw.resets = hw.resets + 1 end
    return hw
end

local function fake_sys(opts)
    opts = opts or {}
    local clock = { t = 0 }
    local sys = {
        clock = function()
            clock.t = clock.t + 0.0001
            return clock.t
        end,
        plugin_delay = 5000,
        cmds = {},
        phases = {},
    }
    sys.hw = not opts.no_hw and fake_hw(clock, opts) or nil
    function sys.facts() return { { "device model", "Fake" }, { "screen", "600 x 800 px" } } end
    function sys.cpu_tests()
        return {
            { label = "work", unit = "ms per item", n = 2, per = 4, run = function() clock.t = clock.t + 0.008 end },
            { label = "broken", run = function() error("no buffer") end },
        }
    end
    function sys.hwtcon_cmd(text)
        sys.cmds[#sys.cmds + 1] = text
        return not opts.no_cmd
    end
    function sys.dmesg()
        local lines = {}
        for _, s in ipairs(sys.hw and sys.hw.sent or {}) do
            lines[#lines + 1] = "[HWTCON LOG 2]update end marker=" .. s.marker
            lines[#lines + 1] = "[HWTCON LOG 2]end time=1, time taken=" .. (s.mode == "GC16 full" and 610 or 210) .. " ms"
        end
        lines[#lines + 1] = "[HWTCON LOG 2]driver update 9 [0 0 1 1] wfm=1(DU)->10(GCC16)"
        return table.concat(lines, "\n")
    end
    function sys.phase(o)
        sys.phases[#sys.phases + 1] = o
        if opts.no_touch then
            return nil, "no touch in 40 s"
        end
        return {
            rec = {
                samples = { { 1000, 2000, 2100, true }, { 6000, 7000, 7100, true } },
                updates = { { 8000, 1000, 6000 } },
                frames = { { 0, 20000 }, { 200000, 220000 } },
            },
            reports = { 0, 8000, 16000 },
            estimate = 0.21,
            event_clock = "monotonic",
        }
    end
    sys.drag_modes = { "du", "a2_pen" }
    return sys
end

T.case("the plan measures every part and puts the driver back", function()
    local sys = fake_sys()
    local ui = fake_ui()
    local text = SpeedTest.run(sys, ui):text()
    for _, want in ipairs({
        "== Device and settings ==", "device model: Fake",
        "work: median 2.02 ms per item",
        "broken: skipped, error:",
        "DU partial, pen box (64x64):",
        "  complete: median 201 ms",
        "  submitted: median",
        "REFUSED, pen box (64x64): skipped, errno 22",
        "DU partial same rect, both complete",
        "DU partial two rects apart, both complete",
        "handwriting burst, 40 overlapping pen box DU updates",
        "pen box DU complete, delay 500 ms, after a 1.5 s pause",
        "writing fiti_power 1 to /proc/hwtcon/cmd",
        "WAIT_FOR_UPDATE_COMPLETE on a marker never sent",
        "driver time, DU partial, pen box (64x64): median 210 ms",
        "driver time, GC16 full, full screen (600x800): median 610 ms",
        "all waveform changes the driver logged: 1",
        "A2, no flags: answer yes",
        "event clock: monotonic",
        "scribble: pen sample rate while touching: 200 per s",
        "scribble: newest sample to refresh sent: median 2.00 ms",
        "finger: report rate while moving: 125 per s",
        "finger: drag frames per second (fast): 5.00 fps",
        "drag du: frames per second: 5.00 fps",
        "drag a2_pen: pacer frame time at the end: 210 ms",
        "scribble: driver time per update: median",
        "scribble: updates the driver redrew with another waveform (collisions): 1 (DU->GCC16 1)",
        "drag du: updates the driver redrew with another waveform (collisions): 1",
    }) do
        T.truthy(text:find(want, 1, true), "missing: " .. want .. "\n" .. text)
    end
    -- The log level goes back to 0 and the delay to what it was; the
    -- screen is held for the display part only and given back.
    T.eq(sys.cmds[1], "log 2")
    T.eq(sys.cmds[#sys.cmds], "log 0")
    -- Every "log 2" is put back with a "log 0" before the next one.
    local level = 0
    for _, c in ipairs(sys.cmds) do
        if c == "log 2" then
            T.eq(level, 0, "log 2 sent twice without log 0")
            level = 2
        elseif c == "log 0" then
            level = 0
        end
    end
    T.eq(sys.hw.delay, 500)
    T.same(ui.held, { true, false })
    T.eq(#ui.asked, 1)
    T.truthy(sys.hw.resets >= 2)
    T.same(sys.phases[1], { kind = "pen", seconds = 5 })
    T.eq(sys.phases[2].drag_mode, "fast")
    T.eq(#sys.phases, 4)
end)

T.case("missing driver pieces, skipped parts and no touch are reported as skipped", function()
    local sys = fake_sys{ no_cmd = true, no_submission = true, no_touch = true }
    local ui = fake_ui{ skip = "Drag refresh du" }
    local text = SpeedTest.run(sys, ui):text()
    for _, want in ipairs({
        "  submitted: n/a, not defined in this KOReader",
        "driver log: skipped, /proc/hwtcon/cmd cannot be written",
        "pen input: skipped, no touch in 40 s",
        "finger input: skipped, no touch in 40 s",
        "drag du: skipped, skipped by the owner",
        "drag a2_pen: skipped, no touch in 40 s",
    }) do
        T.truthy(text:find(want, 1, true), "missing: " .. want .. "\n" .. text)
    end
    local none = SpeedTest.run(fake_sys{ no_hw = true }, fake_ui()):text()
    T.truthy(none:find("display driver tests: skipped, no direct access", 1, true))
end)

T.case("an error inside the display part still gives the screen and the log level back", function()
    local sys = fake_sys()
    sys.hw.rects = nil
    local ui = fake_ui()
    local text = SpeedTest.run(sys, ui):text()
    T.truthy(text:find("skipped, error:", 1, true), text)
    T.eq(sys.cmds[#sys.cmds], "log 0")
    T.same(ui.held, { true, false })
end)

-- Perf.

local function perf_at(t)
    local clock = { t = t }
    local p = Perf.new{ clock = function() return clock.t end, realtime = function() return clock.t + 5e9 end }
    return p, clock
end

T.case("perf decides the event clock from the first event and moves realtime events onto it", function()
    local p, clock = perf_at(1000000)
    T.eq(p:event_time(990000, clock.t), 990000)
    T.eq(p.event_clock, "monotonic")
    local r = perf_at(1000000)
    T.eq(r:event_time(5e9 + 995000, 1000000), 995000)
    T.eq(r.event_clock, "realtime")
    local u = perf_at(1000000)
    T.eq(u:event_time(123, 1000000 + 20e6), nil)
    T.eq(u.event_clock, "unknown")
    T.eq(u:event_time(nil, 1), nil)
end)

T.case("perf counts handler time, input age, ink lag and frames, and records them", function()
    local p, clock = perf_at(1000000)
    local rec = p:record()
    local start = p:before_sample(997000)
    clock.t = clock.t + 200
    p:after_sample(start, true)
    clock.t = clock.t + 1000
    start = p:before_sample(999000)
    clock.t = clock.t + 100
    p:after_sample(start, true)
    p:update_sent()
    T.eq(p.samples, 2)
    T.eq(p.handler_max, 200)
    T.eq(p.input_max, 3000)
    T.eq(p.lag_n, 1)
    T.same(rec.updates[1], { clock.t, 997000, 999000 })
    T.eq(#rec.samples, 2)
    -- A hover sample is never drawn: it does not wait for a refresh.
    start = p:before_sample(clock.t)
    p:after_sample(start, false)
    p:update_sent()
    T.eq(p.lag_n, 1)
    p:frame_sent(clock.t - 20000)
    clock.t = clock.t + 200000
    p:frame_sent(clock.t - 30000, clock.t - 10000)
    T.eq(#rec.frames, 2)
    T.eq(rec.frames[1][3], false, "no send time given")
    T.eq(rec.frames[2][3], clock.t - 10000, "the send call's start")
    local line = p:text(0.25)
    T.truthy(line:find("pen 0.10 ms max 0.2  input 2 ms max 3  ink 2 ms max 2", 1, true), line)
    T.truthy(line:find("drag 5.0 fps draw 25 ms max 30 pacer 250 ms", 1, true), line)
    p:reset()
    T.eq(p:text(), nil)
end)

-- Inflight.

T.case("inflight says when an area is free and waits only on overlapping updates", function()
    local waited = {}
    local clock = { t = 0 }
    local f = Inflight.new{ estimate = 0.2, low = 0.05, high = 1, clock = function() return clock.t end,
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
    T.near(f.estimate, 0.19, 1e-9)
    T.eq(f:free_at(50, 50, 10, 10, 0.26), 0.26)
    f:clear()
    T.eq(f:free_at(550, 550, 10, 10, 0.15), 0.15)
end)

T.case("inflight grows the estimate when a wait blocks and stops waiting when the call fails", function()
    local clock = { t = 0 }
    local block = 0.3
    local ok = true
    local f = Inflight.new{ estimate = 0.2, low = 0.05, high = 1, clock = function() return clock.t end,
        wait = function()
            clock.t = clock.t + block
            return ok
        end }
    f:sent_update(0, 0, 10, 10, 0, 1)
    clock.t = 0.2
    f:settle(0, 0, 10, 10, 0.2)
    T.near(f.estimate, 0.55, 1e-9)
    T.eq(f.blocked, 1)
    ok = false
    f:sent_update(0, 0, 10, 10, 1, 2)
    f:settle(0, 0, 10, 10, 2)
    T.eq(f.broken, "the wait call failed")
    f:sent_update(0, 0, 10, 10, 3, 3)
    local waits = f.waits
    f:settle(0, 0, 10, 10, 4)
    T.eq(f.waits, waits)
end)
