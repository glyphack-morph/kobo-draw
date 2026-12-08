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

-- The lines one update writes with log 2, in the kernel's format.
local function update_lines(m, wfm, ms, chosen, start)
    start = start or 1000 * m
    local out = {
        string.format("[  %d.1] [HWTCON LOG 1]user update %d [400 300 64 32] wfm=1(%s)->1(%s), partial,flags=0x8000,dither=0x0,upd interval=5ms",
            m, m, wfm, wfm),
        string.format("[  %d.2] [HWTCON LOG 2]SUBMIT:task:0x%x marker:%d wf_mode:1(%s)", m, m, m, wfm),
        string.format("[  %d.3] [HWTCON LOG 2][%d] update start marker=%d, start time=%d", m, m, m, start),
    }
    if chosen then
        out[#out + 1] = string.format("[  %d.4] [HWTCON LOG 2]driver update %d [400 300 64 32] wfm=1(%s)->3(%s), partial,flags=0x0,dither=0x0",
            m, m, wfm, chosen)
    end
    out[#out + 1] = string.format("[  %d.5] [HWTCON LOG 2][%d] update end marker=%d,", m, m, m)
    out[#out + 1] = string.format("[  %d.6] [HWTCON LOG 2]end time=%d, time taken=%d ms", m, start + ms, ms)
    return out
end

T.case("the driver log keeps waveform, region and times per marker, across reads split anywhere", function()
    local lines = {}
    for _, l in ipairs(update_lines(1, "du", 220)) do lines[#lines + 1] = l end
    for _, l in ipairs(update_lines(2, "a2", 120, nil, 1500)) do lines[#lines + 1] = l end
    for _, l in ipairs(update_lines(3, "auto", 300, "gc16")) do lines[#lines + 1] = l end
    -- Every place to split the text in two reads gives the same log,
    -- including between an "update end" line and its "time taken".
    for cut = 0, #lines do
        local log = SpeedTest.new_log()
        SpeedTest.read_log(log, table.concat(lines, "\n", 1, cut))
        SpeedTest.read_log(log, table.concat(lines, "\n", cut + 1, #lines))
        T.eq(log.taken[1], 220, "cut " .. cut)
        T.eq(log.taken[2], 120, "cut " .. cut)
        T.eq(log.taken[3], 300, "cut " .. cut)
        T.eq(log.lines, #lines)
        T.eq(log.reads, 2)
    end
    local log = SpeedTest.parse_driver_log(table.concat(lines, "\n"))
    T.same(log.order, { 1, 2, 3 })
    T.same(log.user[1].region, { top = 400, left = 300, w = 64, h = 32 })
    T.eq(log.start[2], 1500)
    T.eq(log.ended[2], 1620)
    T.eq(log.submit[3], "auto")
    T.eq(log.driver[3], "gc16")
    -- The waveform used: the driver's choice, else SUBMIT, else the user
    -- update's target.
    T.eq(SpeedTest.waveform_of(log, 3), "gc16")
    T.eq(SpeedTest.waveform_of(log, 1), "du")
    log.submit[1] = nil
    T.eq(SpeedTest.waveform_of(log, 1), "du")
    log.user[1] = nil
    T.eq(SpeedTest.waveform_of(log, 1), nil)
    T.eq(SpeedTest.waveform_of(log, 99), nil)
    T.eq(select(1, SpeedTest.change_summary(log)), 1)
end)

T.case("a read returns only lines after the previous read's mark", function()
    local a = "[1] one\n[2] two\n[3] three\n"
    local text, mark = SpeedTest.lines_after(a, nil)
    T.eq(text, a)
    T.eq(mark, "[1] one\n[2] two\n[3] three")
    local b = a .. "[4] four\n[5] five\n"
    text, mark = SpeedTest.lines_after(b, mark)
    T.eq(text, "[4] four\n[5] five\n")
    T.eq(mark, "[3] three\n[4] four\n[5] five")
    -- Nothing new: nothing returned, the mark stays.
    text, mark = SpeedTest.lines_after(b, mark)
    T.eq(text, "")
    T.eq(mark, "[3] three\n[4] four\n[5] five")
    -- The ring dropped the mark: everything is new.
    text = SpeedTest.lines_after("[9] nine\n[10] ten\n", mark)
    T.eq(text, "[9] nine\n[10] ten\n")
    -- A line repeated word for word does not pass for the mark.
    local c = "x\ny\nz\nz\n"
    local _, m2 = SpeedTest.lines_after("w\nx\nz\n", nil)
    T.eq(SpeedTest.lines_after(c, m2), c)
    T.eq(SpeedTest.lines_after(nil, "m"), nil)
end)

T.case("updates per waveform with median and max, and the three slowest with area", function()
    local lines = {}
    local function add(m, wfm, ms, chosen)
        for _, l in ipairs(update_lines(m, wfm, ms, chosen)) do lines[#lines + 1] = l end
    end
    add(1, "du", 220)
    add(2, "du", 240)
    add(3, "du", 10)
    add(4, "a2", 120, "gc16")
    add(5, "a2", 130)
    -- Submitted but not finished in the log.
    lines[#lines + 1] = "[ 6.1] [HWTCON LOG 2]SUBMIT:task:0x6 marker:6 wf_mode:2(a2)"
    local log = SpeedTest.parse_driver_log(table.concat(lines, "\n"))
    local rows = SpeedTest.waveform_table(log)
    T.eq(#rows, 3)
    T.eq(rows[1].name, "a2")
    T.eq(rows[1].n, 2)
    T.eq(rows[1].s.median, 130)
    T.eq(rows[2].name, "du")
    T.eq(rows[2].n, 3)
    T.eq(rows[2].s.median, 220)
    T.eq(rows[2].s.max, 240)
    T.eq(rows[3].name, "gc16")
    T.eq(rows[3].s.max, 120)
    -- Only the markers asked about; markers the log never saw are left out.
    rows = SpeedTest.waveform_table(log, { 1, 2, 77 })
    T.eq(#rows, 1)
    T.eq(rows[1].n, 2)
    local slow = SpeedTest.slowest(log, nil, 3)
    T.eq(#slow, 3)
    T.same({ slow[1].marker, slow[1].ms, slow[1].waveform }, { 2, 240, "du" })
    T.same({ slow[2].marker, slow[3].marker }, { 1, 5 })
    T.eq(SpeedTest.region_text(slow[1].region), "64x32 at left 300 top 400")
    T.eq(SpeedTest.region_text(nil), "area unknown")
    T.eq(#SpeedTest.slowest(log, { 3 }, 3), 1)
end)

T.case("the driver's median per live update reads as A2, DU or nothing drawn", function()
    T.truthy(SpeedTest.driver_reading(10):find("nothing to draw", 1, true))
    T.truthy(SpeedTest.driver_reading(119):find("A2", 1, true))
    T.truthy(SpeedTest.driver_reading(217):find("DU", 1, true))
    T.truthy(SpeedTest.driver_reading(613):find("another waveform", 1, true))
    T.eq(SpeedTest.driver_reading(nil), "no driver times")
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
    T.same(f.render, {})
end)

T.case("a frame's time splits into render and copy and the send call when its send start is known", function()
    local f = SpeedTest.analyse_frames({ { 0, 90000, 85000 }, { 300000, 395000, false }, { 600000, 700000, 680000 } })
    T.same(f.draw, { 90, 95, 100 })
    T.same(f.render, { 85, 80 })
    T.same(f.send, { 5, 20 })
end)

T.case("the longest gaps between frames come with the input reports inside them", function()
    local frames = { { 0, 100000 }, { 150000, 350000 }, { 400000, 1400000 }, { 1450000, 1700000 } }
    -- Reports every 50 ms up to 600 ms, then none: the finger stopped.
    local times = {}
    for t = 0, 600000, 50000 do
        times[#times + 1] = t
    end
    local gaps = SpeedTest.frame_gaps(frames, times, 3)
    T.eq(#gaps, 3)
    T.same(gaps[1], { ms = 1050, reports = 5, frame = 3 })
    T.same(gaps[2], { ms = 300, reports = 0, frame = 4 })
    T.same(gaps[3], { ms = 250, reports = 4, frame = 2 })
    T.eq(#SpeedTest.frame_gaps(frames, nil, 5), 3)
    T.eq(SpeedTest.frame_gaps(frames, nil, 1)[1].reports, 0)
    T.same(SpeedTest.frame_gaps({ { 0, 1 } }, times, 3), {})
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
    function ui.ask(q, choices)
        ui.asked[#ui.asked + 1] = q
        return answers and answers.ask or (choices and choices[1]) or "yes"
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

-- A display driver that takes 1 ms to accept an update and `ms` ms to
-- show it, on a clock the fake moves. `wfm` is the waveform it logs.
local function fake_hw(clock, opts)
    opts = opts or {}
    local marker = 0
    local done_at = {}
    local hw = {
        sent = {}, delay = 500, delays = {}, wakes = 0, resets = 0,
        modes = {
            { name = "DU partial", ms = 200, wfm = "du" },
            { name = "GC16 full", ms = 600, wfm = "gc16" },
            { name = "GLR16 full", ms = 300, wfm = "glr16" },
            { name = "AUTO partial", ms = 200, wfm = "auto" },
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
        if hw.on_send then
            hw.on_send(marker, m)
        end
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
    -- The kernel log: lines written while the level is 2. Each read gives
    -- the lines since the previous one, and every other read leaves its
    -- last line for the next, so reads split an update's end lines.
    local klog, read_to, reads = {}, 0, 0
    local level = 0
    local function update(m, wfm, ms, chosen)
        if level < 2 then
            return
        end
        local start = math.floor(clock.t * 1000)
        klog[#klog + 1] = string.format("[HWTCON LOG 1]user update %d [10 20 64 64] wfm=1(%s)->1(%s), partial", m, wfm, wfm)
        klog[#klog + 1] = string.format("[HWTCON LOG 2][%d] update start marker=%d, start time=%d", m, m, start)
        if chosen then
            klog[#klog + 1] = string.format("[HWTCON LOG 2]driver update %d [10 20 64 64] wfm=1(%s)->2(%s)", m, wfm, chosen)
        end
        klog[#klog + 1] = string.format("[HWTCON LOG 2][%d] update end marker=%d,", m, m)
        klog[#klog + 1] = string.format("[HWTCON LOG 2]end time=%d, time taken=%d ms", start + ms, ms)
    end
    sys.klog = klog
    if sys.hw then
        sys.hw.on_send = function(m, mode)
            update(m, mode.wfm or "du", mode.wfm == "gc16" and 610 or 210, mode.wfm == "auto" and "du" or nil)
        end
    end
    function sys.hwtcon_cmd(text)
        sys.cmds[#sys.cmds + 1] = text
        if opts.no_cmd then
            return false
        end
        if text == "log 2" then
            read_to = #klog
        end
        level = tonumber(text:match("^log (%d+)$")) or level
        return true
    end
    function sys.dmesg()
        reads = reads + 1
        local to = #klog
        if reads % 2 == 1 and to > read_to + 1 then
            to = to - 1
        end
        local text = table.concat(klog, "\n", read_to + 1, to)
        read_to = to
        return text
    end
    local next_marker = 10000
    function sys.phase(o)
        sys.phases[#sys.phases + 1] = o
        if opts.no_touch then
            return nil, "no touch in 40 s"
        end
        -- The phase's own updates: A2 live ink for a2 and a2_pen, DU else.
        for _ = 1, 3 do
            next_marker = next_marker + 1
            local a2 = o.refresh_mode == "a2" or o.refresh_mode == "a2_pen"
            update(next_marker, a2 and "a2" or "du", a2 and 120 or 220)
        end
        return {
            rec = {
                samples = { { 1000, 2000, 2100, true }, { 6000, 7000, 7100, true } },
                updates = { { 8000, 1000, 6000 } },
                frames = { { 0, 20000, 15000 }, { 200000, 220000, 212000 }, { 1200000, 1220000, 1210000 } },
            },
            reports = { 0, 8000, 16000, 400000, 800000 },
            report_times = { 0, 8000, 16000, 400000, 800000 },
            report_clock = "kernel event time (monotonic clock)",
            estimate = 0.21,
            event_clock = "monotonic",
        }
    end
    sys.scribble_modes = { "du", "a2", "a2_pen" }
    sys.drag_modes = { "fast", "a2_fast", "du" }
    return sys
end

T.case("the plan measures every part and puts the driver back", function()
    local sys = fake_sys()
    local ui = fake_ui()
    local text = SpeedTest.run(sys, ui):text()
    for _, want in ipairs({
        "kobo-draw speed test, version 3",
        "== Device and settings ==", "device model: Fake",
        "work: median 2.02 ms per item",
        "broken: skipped, error:",
        "DU partial, pen box (64x64):",
        "  complete: median 201 ms",
        "  submitted: median",
        "REFUSED, pen box (64x64): skipped, errno 22",
        "DU partial same rect, both complete",
        "DU partial two rects apart, both complete",
        "handwriting burst, 40 overlapping pen box DU updates 16 ms apart, until the last completed",
        "handwriting burst, 100 overlapping pen box DU updates 8 ms apart, time between sends: median",
        "handwriting burst, 100 overlapping pen box DU updates 4 ms apart, until the last completed",
        "pen box DU complete, delay 500 ms, after a 1.5 s pause",
        "writing fiti_power 1 to /proc/hwtcon/cmd",
        "WAIT_FOR_UPDATE_COMPLETE on a marker never sent",
        -- Every mode is in the log: the reads split end lines, and none
        -- is lost.
        "driver time, DU partial, pen box (64x64): median 210 ms, p95 210, max 210, min 210, n 5",
        "driver time, GC16 full, full screen (600x800): median 610 ms, p95 610, max 610, min 610, n 5",
        "driver time, AUTO partial, quarter screen (300x400): median 210 ms, p95 210, max 210, min 210, n 5",
        "matrix: waveform du, 30 updates, time taken median 210 ms, max 210",
        "matrix: waveform gc16, 15 updates, time taken median 610 ms, max 610",
        "matrix: slowest 1: marker ",
        ", gc16, 610 ms, 64x64 at left 20 top 10",
        "burst 4 ms: updates the driver redrew with another waveform (collisions): 0",
        "burst 4 ms: driver time: median 210 ms, p95 210, max 210, min 210, n 100",
        "burst 8 ms: waveform du, 100 updates",
        "unpaced drag: waveform du, 6 updates",
        "X1, the old Delete path: answer yes  (question: X1: Is the square gone, the screen all white?)",
        "  X1 step 1, square painted black, DU partial: marker ",
        "  X1 step 3, square painted white, AUTO partial: marker ",
        "; driver used du, log start +",
        "  X1 waveform changes by the driver: 1 (auto->du 1)",
        "X2, the 0.4.1 Delete path: answer yes",
        "  X2 step 4, GLR16 full over it again: marker ",
        "X3, control, nothing overlaps: answer yes",
        "X4, ink over a running clean refresh: answer yes",
        "  X4 last update complete 201 ms after its send (wait)",
        "experiments: waveform glr16, 5 updates, time taken median 210 ms",
        "A2, no flags: answer yes",
        "scribble du: did ink appear under the pen? answer: yes, sharp; driver median per update 220 ms, near 220 ms, which means pixels were driven with DU",
        "scribble a2_pen: did ink appear under the pen? answer: yes, sharp; driver median per update 120 ms, near 120 ms, which means pixels were driven with A2",
        "scribble a2: waveform a2, 3 updates, time taken median 120 ms, max 120",
        "scribble du: event clock: monotonic",
        "scribble du: pen sample rate while touching: 200 per s",
        "scribble du: newest sample to refresh sent: median 2.00 ms",
        "scribble du: driver time per update: median 220 ms",
        "scribble du: updates the driver redrew with another waveform (collisions): 0",
        "drag fast: did the page follow your finger? answer: yes, and it looked right",
        "drag a2_fast: frames per second: 1.67 fps  (3 frames)",
        "drag du: render and copy per frame: median 12.0 ms, p95 15.0, max 15.0, min 10.0, n 3",
        "drag du: send call per frame: median 8.00 ms, p95 10.0, max 10.0, min 5.00, n 3",
        "drag du: report rate while moving: 125 per s",
        "drag fast: input reports: 5",
        "drag fast: longest gap 1 between frames: 1000 ms before frame 3, 2 input reports inside it (reports by kernel event time (monotonic clock))",
        "drag fast: longest gap 2 between frames: 200 ms before frame 2, 0 input reports inside it",
        "drag a2_fast: pacer frame time at the end: 210 ms",
        "drag du: waveform du, 3 updates",
        "drag du: slowest 1: marker ",
    }) do
        T.truthy(text:find(want, 1, true), "missing: " .. want .. "\n" .. text)
    end
    T.falsy(text:find("not in the log", 1, true), text)
    -- The display part reads the log after every mode and every burst.
    local reads = tonumber(text:match("driver lines read: %d+ in (%d+) reads"))
    T.eq(reads, #sys.hw.modes + #SpeedTest.BURSTS + 1)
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
    -- Four experiments, one visible square, three scribbles, three drags.
    T.eq(#ui.asked, 4 + 1 + 3 + 3)
    T.truthy(sys.hw.resets >= 2)
    T.same(sys.phases[1], { kind = "pen", seconds = 5, refresh_mode = "du" })
    T.eq(sys.phases[3].refresh_mode, "a2_pen")
    T.eq(sys.phases[4].drag_mode, "fast")
    T.eq(sys.phases[5].drag_mode, "a2_fast")
    T.eq(#sys.phases, 6)
end)

T.case("the matrix settles each mode and area untimed before five runs that alternate the content", function()
    local sys = fake_sys()
    local painted = {}
    sys.hw.paint = function(rect, k) painted[#painted + 1] = rect.name .. " " .. k end
    SpeedTest.run(sys, fake_ui())
    -- After the first reset: white settle, then black, white, black, white,
    -- black; the settle update is sent with the same mode.
    T.same({ painted[1], painted[2], painted[3], painted[4], painted[5], painted[6] },
        { "pen box 0", "pen box 1", "pen box 0", "pen box 1", "pen box 0", "pen box 1" })
    T.eq(sys.hw.sent[1].mode, "DU partial")
    T.eq(sys.hw.sent[2].mode, "DU partial")
    -- Each burst starts on its area painted white.
    local areas = 0
    for _, p in ipairs(painted) do
        if p == "burst area 0" then
            areas = areas + 1
        end
    end
    T.eq(areas, #SpeedTest.BURSTS)
end)

T.case("missing driver pieces, skipped parts and no touch are reported as skipped", function()
    local sys = fake_sys{ no_cmd = true, no_submission = true, no_touch = true }
    local ui = fake_ui{ skip = "drag refresh du" }
    local text = SpeedTest.run(sys, ui):text()
    for _, want in ipairs({
        "  submitted: n/a, not defined in this KOReader",
        "driver log: skipped, /proc/hwtcon/cmd cannot be written",
        "X1, the old Delete path: answer yes",
        "scribble du: skipped, no touch in 40 s",
        "scribble a2_pen: skipped, no touch in 40 s",
        "drag fast: skipped, no touch in 40 s",
        "drag du: skipped, skipped by the owner",
    }) do
        T.truthy(text:find(want, 1, true), "missing: " .. want .. "\n" .. text)
    end
    T.falsy(text:find("driver used", 1, true), text)
    local none = SpeedTest.run(fake_sys{ no_hw = true }, fake_ui()):text()
    T.truthy(none:find("display driver tests: skipped, no direct access", 1, true))
    T.truthy(none:find("scribble du: did ink appear under the pen? answer: yes, sharp; no driver log", 1, true), none)
end)

T.case("an experiment whose mode the driver lacks is skipped and the others run", function()
    local sys = fake_sys()
    table.remove(sys.hw.modes, 4)
    local text = SpeedTest.run(sys, fake_ui()):text()
    T.truthy(text:find("X1, the old Delete path: skipped, this driver has no AUTO partial", 1, true), text)
    T.truthy(text:find("X2, the 0.4.1 Delete path: answer yes", 1, true), text)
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
