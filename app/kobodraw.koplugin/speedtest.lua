--[[
The speed test: measures the hardware limits of the tablet and the costs
of this plugin, and writes a plain text report.

This file holds everything that needs no KOReader: statistics, the
report, the parsing of the display driver's kernel log, the analysis of
recorded pen and drag samples, and the plan of the test itself as a
coroutine. The plan talks to the device only through `sys`, which
speedtest_ui.lua builds from KOReader and the tests build from fakes:

  sys.clock()                 seconds, monotonic, microsecond resolution
  sys.facts()                 list of { label, value } about the device
  sys.cpu_tests()             list of { label, what, n, run(i), setup(),
                              teardown() } timed without the display
  sys.hw                      the display driver (see SpeedTest.display),
                              or nil when there is none
  sys.hwtcon_cmd(text)        writes a command to /proc/hwtcon/cmd; true
                              when it worked
  sys.dmesg()                 the kernel log as text, or nil
  sys.phase(opts)             opens a throwaway note for the owner to
                              scribble or drag on; yields until done and
                              returns { rec, events, estimate, broken }
                              or nil and why

and through `ui`, the coroutine's way to wait for the owner or the clock:
ui.say(text), ui.sleep(sec), ui.ask(question) ("yes", "no" or "skip"),
ui.start(text) (true to go on, false to skip the part).

Every measurement is guarded: a call that fails or is missing is skipped
and the reason goes into the report.
]]

local SpeedTest = {}

SpeedTest.VERSION = 2

-- Statistics.

local Stats = {}
SpeedTest.Stats = Stats

-- Count, minimum, median, 95th percentile, maximum and mean of a list of
-- numbers, or nil for an empty list. Percentiles by nearest rank.
function Stats.summary(values)
    local n = #values
    if n == 0 then
        return nil
    end
    local s = {}
    local sum = 0
    for i = 1, n do
        s[i] = values[i]
        sum = sum + values[i]
    end
    table.sort(s)
    local function rank(p)
        return s[math.max(1, math.min(n, math.ceil(p * n)))]
    end
    local median = n % 2 == 1 and s[(n + 1) / 2] or (s[n / 2] + s[n / 2 + 1]) / 2
    return { n = n, min = s[1], median = median, p95 = rank(0.95), max = s[n], mean = sum / n }
end

-- A number with a sensible count of decimals.
function SpeedTest.num(v)
    if v == nil then
        return "n/a"
    end
    local a = math.abs(v)
    if a >= 100 then
        return string.format("%.0f", v)
    elseif a >= 10 then
        return string.format("%.1f", v)
    elseif a >= 1 then
        return string.format("%.2f", v)
    end
    return string.format("%.3f", v)
end
local num = SpeedTest.num

-- "median 1.20 ms, p95 2.00, max 3.10, min 0.900, n 20"
function Stats.text(s, unit)
    if not s then
        return "no samples"
    end
    return string.format("median %s %s, p95 %s, max %s, min %s, n %d",
        num(s.median), unit, num(s.p95), num(s.max), num(s.min), s.n)
end

-- Report.

local Report = {}
Report.__index = Report
SpeedTest.Report = Report

function Report.new()
    return setmetatable({ lines = {}, skipped = 0 }, Report)
end

function Report:add(line)
    self.lines[#self.lines + 1] = line
end

function Report:heading(text)
    if #self.lines > 0 then
        self:add("")
    end
    self:add("== " .. text .. " ==")
end

function Report:note(text)
    self:add("  " .. text)
end

function Report:fact(label, value)
    self:add(string.format("%s: %s", label, tostring(value)))
end

-- One measured number: "label: 1.20 ms (what)".
function Report:value(label, v, unit, what)
    self:add(string.format("%s: %s %s%s", label, num(v), unit, what and ("  (" .. what .. ")") or ""))
end

-- A list of measured values: "label: median ..., p95 ... (what)".
function Report:stats(label, values, unit, what)
    self:add(string.format("%s: %s%s", label, Stats.text(Stats.summary(values), unit),
        what and ("  (" .. what .. ")") or ""))
end

function Report:skip(label, why)
    self.skipped = self.skipped + 1
    self:add(string.format("%s: skipped, %s", label, tostring(why)))
end

function Report:text()
    return table.concat(self.lines, "\n") .. "\n"
end

-- Synthetic note.

-- Elements of a dense note: `strokes` pen strokes of `points` points
-- wandering over three screens of w by h, and `shapes` shapes, every
-- fourth dashed and every sixth filled. The same note for the same seed,
-- so numbers from different runs compare. Uses its own generator, so the
-- caller's math.random is left alone.
function SpeedTest.synthetic_elements(opts)
    local Excalidraw = require("kobodraw.excalidraw")
    local w, h = opts.w or 1264, opts.h or 1680
    local strokes, points, shapes = opts.strokes or 2000, opts.points or 60, opts.shapes or 120
    -- Park and Miller's generator: every product stays below 2^53, so it
    -- is exact in doubles, compiled or not.
    local state = opts.seed or 42
    local function rnd()
        state = state * 16807 % 2147483647
        return state / 2147483647
    end
    local elements = {}
    local colors = { "#1e1e1e", "#1e1e1e", "#1e1e1e", "#e03131", "#1971c2" }
    for i = 1, strokes do
        local x, y = rnd() * w, rnd() * h * 3
        local xs, ys, ps = {}, {}, {}
        local dx, dy = rnd() * 6 - 3, rnd() * 6 - 3
        for k = 1, points do
            dx = math.max(-5, math.min(5, dx + rnd() * 2 - 1))
            dy = math.max(-5, math.min(5, dy + rnd() * 2 - 1))
            x, y = x + dx, y + dy
            xs[k], ys[k], ps[k] = math.floor(x * 100 + 0.5) / 100, math.floor(y * 100 + 0.5) / 100, 0.5
        end
        elements[#elements + 1] = Excalidraw.freedraw("s" .. i, colors[math.floor(rnd() * #colors) + 1],
            1 + math.floor(rnd() * 2), xs, ys, ps, i, 1765000000000)
    end
    local kinds = { "rectangle", "ellipse", "diamond", "arrow", "line" }
    for i = 1, shapes do
        local kind = kinds[(i - 1) % #kinds + 1]
        local x1, y1 = rnd() * w, rnd() * h * 3
        local x2, y2 = x1 + rnd() * 300 - 150, y1 + rnd() * 300 - 150
        local el
        if kind == "arrow" or kind == "line" then
            el = Excalidraw.linear("x" .. i, kind, "#1e1e1e", 2, x1, y1, x2, y2, i, 1765000000000)
        else
            el = Excalidraw.box("x" .. i, kind, "#1e1e1e", 2, x1, y1, x2, y2, i, 1765000000000)
        end
        if i % 4 == 0 then
            el.strokeStyle = "dashed"
        end
        if i % 6 == 0 then
            el.backgroundColor = "#ffc9c9"
        end
        elements[#elements + 1] = el
    end
    return elements
end

-- Kernel log of the display driver.

-- Reads the lines the driver writes with its log level at 2 or more:
-- "update end marker=N" followed by "time taken=T ms" for each finished
-- update, and "driver update N [...] wfm=A(a)->B(b)" when the driver
-- chose a waveform again, which it does for pixels an update collided
-- with. Returns { taken = { [marker] = ms }, changes = list of { marker,
-- from, to }, lines = number of driver lines seen }.
function SpeedTest.parse_driver_log(text)
    local out = { taken = {}, changes = {}, lines = 0 }
    if not text then
        return out
    end
    local marker = nil
    for line in text:gmatch("[^\n]+") do
        if line:find("HWTCON", 1, true) then
            out.lines = out.lines + 1
            local m = line:match("update end marker=(%d+)")
            if m then
                marker = tonumber(m)
            end
            local ms = line:match("time taken=(%-?%d+) ms")
            if ms and marker then
                out.taken[marker] = tonumber(ms)
                marker = nil
            end
            local um, from, to = line:match("driver update (%d+) .-wfm=%d+%((%w+)%)%->%d+%((%w+)%)")
            if um then
                out.changes[#out.changes + 1] = { marker = tonumber(um), from = from, to = to }
            end
        end
    end
    return out
end

-- The driver's own times for a list of markers, in ms.
function SpeedTest.driver_times(log, markers)
    local out = {}
    for _, m in ipairs(markers) do
        local t = log.taken[m]
        if t then
            out[#out + 1] = t
        end
    end
    return out
end

-- How many updates the driver redrew with another waveform, among the
-- markers in `markers` (all logged ones when nil), and a line of the kinds:
-- 3, "DU->GCC16 3".
function SpeedTest.change_summary(log, markers)
    local set
    if markers then
        set = {}
        for _, m in ipairs(markers) do
            set[m] = true
        end
    end
    local n, kinds = 0, {}
    for _, c in ipairs(log.changes) do
        if not set or set[c.marker] then
            n = n + 1
            local key = c.from .. "->" .. c.to
            kinds[key] = (kinds[key] or 0) + 1
        end
    end
    local parts = {}
    for k, v in pairs(kinds) do
        parts[#parts + 1] = k .. " " .. v
    end
    table.sort(parts)
    return n, table.concat(parts, ", ")
end

-- Analysis of recorded samples (perf.lua records).

-- Pen samples recorded while scribbling. Times are microseconds; the
-- result holds lists in ms and the counts.
function SpeedTest.analyse_pen(rec)
    local out = { touching = 0, hovering = 0, gaps = {}, input = {}, handler = {}, handler_hover = {},
        lag_newest = {}, lag_oldest = {}, updates = #rec.updates, no_time = 0 }
    local first, last, prev = nil, nil, nil
    for _, s in ipairs(rec.samples) do
        local ev, start, stop, touching = s[1], s[2], s[3], s[4]
        if touching then
            out.touching = out.touching + 1
            out.handler[#out.handler + 1] = (stop - start) / 1000
            if ev then
                first = first or ev
                last = ev
                if prev then
                    out.gaps[#out.gaps + 1] = (ev - prev) / 1000
                end
                prev = ev
            end
        else
            out.hovering = out.hovering + 1
            out.handler_hover[#out.handler_hover + 1] = (stop - start) / 1000
            prev = nil
        end
        if ev then
            out.input[#out.input + 1] = (start - ev) / 1000
        else
            out.no_time = out.no_time + 1
        end
    end
    for _, u in ipairs(rec.updates) do
        out.lag_newest[#out.lag_newest + 1] = (u[1] - u[3]) / 1000
        out.lag_oldest[#out.lag_oldest + 1] = (u[1] - u[2]) / 1000
    end
    if first and last and last > first then
        out.span = (last - first) / 1000000
    end
    if out.span and #out.gaps > 0 then
        -- Rate from the gaps inside strokes, so pauses between strokes do
        -- not count.
        local sum = 0
        for _, g in ipairs(out.gaps) do
            sum = sum + g
        end
        out.rate = 1000 * #out.gaps / sum
    end
    return out
end

-- Raw input reports (SYN_REPORT times in microseconds) of a finger drag.
function SpeedTest.analyse_reports(times)
    local gaps = {}
    for i = 2, #times do
        local g = (times[i] - times[i - 1]) / 1000
        -- A gap of over a fifth of a second is a lifted finger.
        if g > 0 and g < 200 then
            gaps[#gaps + 1] = g
        end
    end
    local sum = 0
    for _, g in ipairs(gaps) do
        sum = sum + g
    end
    return { gaps = gaps, rate = #gaps > 0 and 1000 * #gaps / sum or nil, reports = #times }
end

-- Drag frames: { start, sent } in microseconds.
function SpeedTest.analyse_frames(frames)
    local out = { count = #frames, draw = {}, interval = {} }
    for i, f in ipairs(frames) do
        out.draw[#out.draw + 1] = (f[2] - f[1]) / 1000
        if i > 1 then
            local g = (f[2] - frames[i - 1][2]) / 1000
            if g < 1500 then
                out.interval[#out.interval + 1] = g
            end
        end
    end
    if #out.interval > 0 then
        local sum = 0
        for _, g in ipairs(out.interval) do
            sum = sum + g
        end
        out.fps = 1000 * #out.interval / sum
    end
    return out
end

-- The plan.

local function guarded(report, label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        report:skip(label, "error: " .. tostring(err))
    end
    return ok
end

-- Times one CPU test: a warm up run, then `n` runs, each after
-- `prepare(i)` when given (not timed). Returns the time per run divided by
-- `per` (ms per item) and the KB allocated per item (the collector is
-- stopped while a run runs). `teardown` runs even when a run fails.
function SpeedTest.time_runs(clock, t)
    local n, per = t.n or 5, t.per or 1
    local times = {}
    local garbage = 0
    local ok, err = pcall(function()
        if t.setup then
            t.setup()
        end
        if t.prepare then
            t.prepare(0)
        end
        t.run(0)
        collectgarbage()
        for i = 1, n do
            if t.prepare then
                t.prepare(i)
            end
            collectgarbage("stop")
            local m0 = collectgarbage("count")
            local t0 = clock()
            t.run(i)
            local t1 = clock()
            garbage = garbage + collectgarbage("count") - m0
            collectgarbage("restart")
            times[#times + 1] = (t1 - t0) * 1000 / per
        end
    end)
    collectgarbage("restart")
    if t.teardown then
        local tok, terr = pcall(t.teardown)
        if ok and not tok then
            ok, err = false, terr
        end
    end
    if not ok then
        error(err, 0)
    end
    return times, garbage / n / per
end

local function part_facts(sys, report)
    report:heading("Device and settings")
    for _, f in ipairs(sys.facts()) do
        report:fact(f[1], f[2])
    end
end

local function part_cpu(sys, report, ui)
    report:heading("1. CPU work, no display (garbage = KB the Lua heap grew per item)")
    for _, t in ipairs(sys.cpu_tests()) do
        ui.say("CPU: " .. t.label)
        ui.sleep(0)
        local ok, times, garbage = pcall(SpeedTest.time_runs, sys.clock, t)
        if ok then
            local what = t.what_fn and t.what_fn() or t.what
            report:stats(t.label, times, t.unit or "ms", string.format("%sgarbage %s KB",
                what and (what .. "; ") or "", num(garbage)))
        else
            report:skip(t.label, "error: " .. tostring(times))
        end
    end
end

-- The display driver. `hw` gives:
--   hw.modes         list of { name, waveform, mode, flags, dither }
--   hw.rects         list of { name, x, y, w, h }
--   hw.paint(rect, k)      paints pattern k (0, 1, ...) into the
--                          framebuffer over rect
--   hw.send(rect, m)       sends one update of mode m; returns the
--                          marker, or nil and why
--   hw.wait_submission(marker), hw.wait_complete(marker): true, or false
--                          and why
--   hw.get_delay(), hw.set_delay(ms): the power down delay of the chip
--   hw.wake()              writes "fiti_power 1", true when it worked
--   hw.koreader_fast(rect) KOReader's own fast refresh of rect
--   hw.reset()             a full clean refresh of a white screen that
--                          waits for the panel
--   hw.visible, hw.square  modes for the experiments the owner judges, and
--                          where their square goes (away from the dialog)
-- While it runs, ui.hold(true) keeps everything else off the screen;
-- ui.hold(false) gives it back.
SpeedTest.REPEATS = 5

-- An update that takes longer than this many ms is not repeated. The
-- driver's waits give up after 20 s and still report success, so a mode
-- the panel never finishes would otherwise hold the test for minutes.
SpeedTest.SLOW_MS = 5000

local function time_update(sys, hw, rect, mode, k)
    hw.paint(rect, k)
    local t0 = sys.clock()
    local marker, err = hw.send(rect, mode)
    local t1 = sys.clock()
    if not marker then
        return nil, err
    end
    local sub_ok, sub_err = hw.wait_submission(marker)
    local t2 = sys.clock()
    local ok, cerr
    if (t2 - t0) * 1000 > SpeedTest.SLOW_MS then
        -- Not worth a second wait of the same length.
        ok = true
    else
        ok, cerr = hw.wait_complete(marker)
    end
    local t3 = sys.clock()
    if not ok then
        return nil, "waiting for completion failed: " .. tostring(cerr)
    end
    return {
        marker = marker,
        ioctl = (t1 - t0) * 1000,
        submission = sub_ok and (t2 - t0) * 1000 or nil,
        submission_err = not sub_ok and sub_err or nil,
        complete = (t3 - t0) * 1000,
        slow = (t3 - t0) * 1000 > SpeedTest.SLOW_MS,
    }
end

local function part_display_matrix(sys, report, ui, hw, markers_of)
    report:heading("2. Display driver: one update at a time, content changes every run")
    report:note("ioctl = the send call itself; submitted = until WAIT_FOR_UPDATE_SUBMISSION returned;")
    report:note("complete = until WAIT_FOR_UPDATE_COMPLETE returned; all from the start of the send, in ms.")
    report:note("driver = the driver's own time taken from its kernel log, when it could be read.")
    for _, mode in ipairs(hw.modes) do
        local too_slow = false
        for _, rect in ipairs(hw.rects) do
            local label = string.format("%s, %s (%dx%d)", mode.name, rect.name, rect.w, rect.h)
            ui.say("Display: " .. label)
            local ioctl, sub, comp, list = {}, {}, {}, {}
            local failure, sub_failure
            if too_slow then
                failure = "not run: this mode took too long on a smaller area"
            end
            for k = 1, too_slow and 0 or SpeedTest.REPEATS do
                local r, err = time_update(sys, hw, rect, mode, k % 2)
                if not r then
                    failure = err
                    break
                end
                ioctl[#ioctl + 1], comp[#comp + 1] = r.ioctl, r.complete
                if r.submission then
                    sub[#sub + 1] = r.submission
                else
                    sub_failure = r.submission_err
                end
                list[#list + 1] = r.marker
                if r.slow then
                    failure = string.format("an update took more than %d ms, the driver's wait may have given up",
                        SpeedTest.SLOW_MS)
                    too_slow = true
                    break
                end
            end
            if failure and #comp == 0 then
                report:skip(label, failure)
            else
                report:add(label .. ":")
                report:stats("  ioctl", ioctl, "ms")
                if #sub > 0 then
                    report:stats("  submitted", sub, "ms")
                else
                    report:add("  submitted: n/a, " .. tostring(sub_failure))
                end
                report:stats("  complete", comp, "ms")
                markers_of[label] = list
                if failure then
                    report:add("  stopped early: " .. tostring(failure))
                end
            end
        end
    end
end

-- Two updates sent back to back over the same rect or over two rects
-- apart: is the second one run in parallel with the first or after it?
local function part_display_overlap(sys, report, ui, hw)
    report:heading("Display driver: two updates back to back")
    local du = hw.modes[1]
    local rects = hw.rects
    local a = rects[2] or rects[1]
    local b = { name = "other quarter", x = a.x + a.w, y = a.y + a.h, w = a.w, h = a.h }
    local function pair(r1, r2, k)
        hw.paint(r1, k)
        local t0 = sys.clock()
        local m1 = hw.send(r1, du)
        hw.paint(r2, 1 - k)
        local m2 = hw.send(r2, du)
        if not (m1 and m2) then
            return nil
        end
        hw.wait_complete(m1)
        local t1 = sys.clock()
        hw.wait_complete(m2)
        local t2 = sys.clock()
        return (t1 - t0) * 1000, (t2 - t0) * 1000
    end
    for _, case in ipairs({ { "same rect", a, a }, { "two rects apart", a, b } }) do
        local first, both = {}, {}
        for k = 1, 3 do
            local f, s = pair(case[2], case[3], k % 2)
            if f then
                first[#first + 1], both[#both + 1] = f, s
            end
        end
        if #both == 0 then
            report:skip(du.name .. " " .. case[1], "the driver refused an update")
        else
            report:stats(string.format("%s %s, first complete", du.name, case[1]), first, "ms")
            report:stats(string.format("%s %s, both complete", du.name, case[1]), both, "ms",
                "about one update time means in parallel, about two means one after the other")
        end
    end
end

-- The first update after the display chip powered down, against one sent
-- while it is awake, and the cost of waking it by hand.
local function part_display_power(sys, report, ui, hw, plugin_delay)
    report:heading("Display driver: power down")
    local pen = hw.rects[1]
    local du = hw.modes[1]
    local before = hw.get_delay()
    report:fact("power down delay before the test", before and (before .. " ms") or "unknown")
    local function after_pause(delay, pause, wake)
        local out = {}
        for k = 1, 3 do
            ui.sleep(pause)
            local cost
            if wake then
                local t0 = sys.clock()
                hw.wake()
                cost = (sys.clock() - t0) * 1000
            end
            local r = time_update(sys, hw, pen, du, k % 2)
            if r then
                out[#out + 1] = r.complete + (cost or 0)
            end
        end
        return out
    end
    local ok, err = pcall(function()
        for _, case in ipairs({
            { 500, 1.5, false, "delay 500 ms, after a 1.5 s pause (chip powered down)" },
            { 500, 0.05, false, "delay 500 ms, after a 0.05 s pause (chip awake)" },
            { plugin_delay, 1.5, false, string.format("delay %d ms (the plugin's), after a 1.5 s pause", plugin_delay) },
            { 500, 1.5, true, "delay 500 ms, 1.5 s pause, fiti_power 1 written first (cost included)" },
        }) do
            if case[1] and case[1] > 0 and hw.set_delay(case[1]) then
                ui.say("Display: " .. case[4])
                report:stats("pen box DU complete, " .. case[4], after_pause(case[1], case[2], case[3]), "ms")
            else
                report:skip(case[4], "the power down delay cannot be set")
            end
        end
    end)
    if before then
        hw.set_delay(before)
    end
    if not ok then
        report:skip("power down", "error: " .. tostring(err))
    end
    -- What waking costs on its own, and KOReader's own fast refresh call,
    -- which wakes the chip on every refresh on MTK Kobos.
    local wakes = {}
    for _ = 1, 5 do
        local t0 = sys.clock()
        if not hw.wake() then
            break
        end
        wakes[#wakes + 1] = (sys.clock() - t0) * 1000
    end
    if #wakes > 0 then
        report:stats("writing fiti_power 1 to /proc/hwtcon/cmd", wakes, "ms", "chip already awake")
    else
        report:skip("writing fiti_power 1", "/proc/hwtcon/cmd cannot be written")
    end
    local calls = {}
    for k = 1, 5 do
        hw.paint(pen, k % 2)
        local t0 = sys.clock()
        hw.koreader_fast(pen)
        calls[#calls + 1] = (sys.clock() - t0) * 1000
        ui.sleep(0.2)
    end
    report:stats("KOReader's refreshFast call for a pen box", calls, "ms",
        "the call only, the update runs on; includes its fiti_power write")
    -- Waiting on an update that is done already, and on a marker never
    -- sent.
    local r = time_update(sys, hw, pen, du, 0)
    if r then
        local again = {}
        for _ = 1, 5 do
            local t0 = sys.clock()
            hw.wait_complete(r.marker)
            again[#again + 1] = (sys.clock() - t0) * 1000
        end
        report:stats("WAIT_FOR_UPDATE_COMPLETE on a finished update", again, "ms")
        local t0 = sys.clock()
        local ok2, why = hw.wait_complete(r.marker + 100000)
        report:value("WAIT_FOR_UPDATE_COMPLETE on a marker never sent", (sys.clock() - t0) * 1000, "ms",
            ok2 and "returned ok" or ("failed: " .. tostring(why)))
    end
end

-- Experiments whose result must be seen: a black square near the top of
-- a white screen, sent with one mode each, then a question.
local function part_display_visible(sys, report, ui, hw)
    report:heading("Display driver: what shows (answers from the owner)")
    for _, mode in ipairs(hw.visible or {}) do
        hw.reset()
        local square = hw.square
        hw.paint(square, 1)
        local marker, err = hw.send(square, mode)
        if not marker then
            report:skip(mode.name, "the driver refused it: " .. tostring(err))
        else
            local t0 = sys.clock()
            hw.wait_complete(marker)
            local took = (sys.clock() - t0) * 1000
            local answer = ui.ask(mode.question or "Did a sharp black square appear near the top of the screen?")
            report:add(string.format("%s: answer %s; complete %s ms after the send returned", mode.name, answer,
                num(took)))
        end
    end
    hw.reset()
end

-- Scripted bursts while the driver logs: handwriting like small updates
-- every 16 ms, and full screen frames sent without waiting for the one
-- before (what an unpaced drag does). The driver's log tells which were
-- redrawn with another waveform.
local function part_display_bursts(sys, report, ui, hw)
    report:heading("Display driver: scripted bursts")
    local du = hw.modes[1]
    local burst = {}
    local pen = hw.rects[1]
    local t0 = sys.clock()
    for k = 0, 39 do
        local r = { name = "ink", x = pen.x + (k % 20) * 12, y = pen.y + math.floor(k / 20) * 40, w = pen.w, h = pen.h }
        hw.paint(r, 1)
        local m = hw.send(r, du)
        if m then
            burst[#burst + 1] = m
        end
        ui.sleep(0.016)
    end
    if #burst > 0 then
        hw.wait_complete(burst[#burst])
        report:value("handwriting burst, 40 overlapping pen box DU updates 16 ms apart, until the last completed",
            (sys.clock() - t0) * 1000, "ms")
    end
    local frames = {}
    local full = hw.rects[#hw.rects]
    t0 = sys.clock()
    for k = 1, 6 do
        hw.paint(full, k % 2)
        local m = hw.send(full, du)
        if m then
            frames[#frames + 1] = m
        end
        ui.sleep(0.05)
    end
    if #frames > 0 then
        hw.wait_complete(frames[#frames])
        report:value("unpaced drag, 6 full screen DU frames 50 ms apart, until the last completed",
            (sys.clock() - t0) * 1000, "ms")
    end
    return burst, frames
end

local function part_display(sys, report, ui)
    local hw = sys.hw
    if not hw then
        report:heading("2. Display driver")
        report:skip("display driver tests", "no direct access to the display driver (not an MTK Kobo)")
        return
    end
    if not ui.start(string.format("The display test shows flashing boxes for two to three minutes, then asks %d yes or no questions about a black square near the top. Do not touch the screen until a question shows.", #(hw.visible or {}))) then
        report:heading("2. Display driver")
        report:skip("display driver tests", "skipped by the owner")
        return
    end
    ui.hold(true)
    local ok, err = pcall(SpeedTest.display_parts, sys, report, ui, hw)
    if sys.hwtcon_cmd then
        sys.hwtcon_cmd("log 0")
    end
    pcall(hw.reset)
    ui.hold(false)
    if not ok then
        report:skip("display", "error: " .. tostring(err))
    end
end

function SpeedTest.display_parts(sys, report, ui, hw)
    local logging = sys.hwtcon_cmd and sys.hwtcon_cmd("log 2")
    local markers_of = {}
    hw.reset()
    guarded(report, "display matrix", part_display_matrix, sys, report, ui, hw, markers_of)
    local bursts_ok, burst, frames = pcall(part_display_bursts, sys, report, ui, hw)
    if not bursts_ok then
        report:skip("scripted bursts", "error: " .. tostring(burst))
        burst, frames = {}, {}
    end
    -- Read the log before more updates push these lines out of the
    -- kernel's ring buffer.
    local log = logging and SpeedTest.parse_driver_log(sys.dmesg()) or nil
    guarded(report, "overlap", part_display_overlap, sys, report, ui, hw)
    guarded(report, "power", part_display_power, sys, report, ui, hw, sys.plugin_delay or 5000)
    hw.reset()
    if sys.hwtcon_cmd then
        sys.hwtcon_cmd("log 0")
    end
    report:heading("Display driver: its own log (echo log 2 > /proc/hwtcon/cmd, read with dmesg)")
    if not logging then
        report:skip("driver log", "/proc/hwtcon/cmd cannot be written")
    elseif not log or log.lines == 0 then
        report:skip("driver log", "dmesg showed no driver lines")
    else
        report:fact("driver lines read", log.lines)
        local labels = {}
        for label in pairs(markers_of) do
            labels[#labels + 1] = label
        end
        table.sort(labels)
        for _, label in ipairs(labels) do
            local times = SpeedTest.driver_times(log, markers_of[label])
            if #times > 0 then
                report:stats("driver time, " .. label, times, "ms")
            end
        end
        local function changed(list)
            return SpeedTest.change_summary(log, list)
        end
        local n, kinds = changed(burst)
        report:fact("handwriting burst: updates the driver redrew with another waveform", n .. (kinds ~= "" and (" (" .. kinds .. ")") or ""))
        report:stats("handwriting burst: driver time", SpeedTest.driver_times(log, burst), "ms")
        n, kinds = changed(frames)
        report:fact("unpaced drag: frames the driver redrew with another waveform", n .. (kinds ~= "" and (" (" .. kinds .. ")") or ""))
        report:stats("unpaced drag: driver time", SpeedTest.driver_times(log, frames), "ms")
        report:fact("all waveform changes the driver logged", #log.changes)
    end
    guarded(report, "visible", part_display_visible, sys, report, ui, hw)
end

local function report_pen(report, a, what)
    report:fact(what .. ": pen samples while touching", a.touching)
    report:fact(what .. ": pen samples while hovering", a.hovering)
    report:value(what .. ": pen sample rate while touching", a.rate, "per s", "from the kernel's event times")
    report:stats(what .. ": gap between pen samples", a.gaps, "ms", "kernel event times, inside strokes")
    report:stats(what .. ": event to handler", a.input, "ms", "kernel event time to the stylus callback")
    report:stats(what .. ": handler time per touching sample", a.handler, "ms", "the stylus callback, ink drawn")
    report:stats(what .. ": handler time per hover sample", a.handler_hover, "ms")
    report:fact(what .. ": live refreshes sent", a.updates)
    report:stats(what .. ": newest sample to refresh sent", a.lag_newest, "ms", "event time of the newest sample in it")
    report:stats(what .. ": oldest sample to refresh sent", a.lag_oldest, "ms", "event time of the oldest sample in it")
    if a.no_time > 0 then
        report:fact(what .. ": samples without a usable event time", a.no_time)
    end
end

-- Runs an input phase with the display driver's log on, when it can be
-- turned on. Returns the phase's result (or nil and why) and the parsed
-- log, or nil.
local function logged_phase(sys, opts)
    local logging = sys.hw and sys.hwtcon_cmd and sys.hwtcon_cmd("log 2")
    local ok, result, why = pcall(sys.phase, opts)
    local log
    if logging then
        log = SpeedTest.parse_driver_log(sys.dmesg())
        sys.hwtcon_cmd("log 0")
    end
    if not ok then
        error(result, 0)
    end
    return result, why, log
end

-- What the driver's log says about every update sent during a phase.
local function report_phase_log(report, what, log)
    if not log then
        return
    end
    if log.lines == 0 then
        report:skip(what .. ": driver log", "dmesg showed no driver lines")
        return
    end
    local times = {}
    for _, ms in pairs(log.taken) do
        times[#times + 1] = ms
    end
    report:stats(what .. ": driver time per update", times, "ms", "the driver's own time, every update of the phase")
    local n, kinds = SpeedTest.change_summary(log)
    report:fact(what .. ": updates the driver redrew with another waveform (collisions)",
        n .. (kinds ~= "" and (" (" .. kinds .. ")") or ""))
end

local function part_input(sys, report, ui)
    report:heading("3. Input")
    if not ui.start("Scribble: a note opens. Write or scribble with the pen for 5 seconds, then lift it. The note closes by itself.") then
        report:skip("pen input", "skipped by the owner")
    else
        local result, why, log = logged_phase(sys, { kind = "pen", seconds = 5 })
        if not result then
            report:skip("pen input", why)
        else
            report:fact("event clock", result.event_clock or "unknown")
            report_pen(report, SpeedTest.analyse_pen(result.rec), "scribble")
            report_phase_log(report, "scribble", log)
        end
    end
    if not ui.start("Finger: a note opens. Drag it around with one finger for 5 seconds, then lift it.") then
        report:skip("finger input", "skipped by the owner")
        return
    end
    local result, why, log = logged_phase(sys, { kind = "finger", seconds = 5, drag_mode = "fast" })
    if not result then
        report:skip("finger input", why)
        return
    end
    report_phase_log(report, "finger drag (fast)", log)
    local r = SpeedTest.analyse_reports(result.reports or {})
    report:fact("finger: input reports", r.reports)
    report:value("finger: report rate while moving", r.rate, "per s", "kernel SYN_REPORT times")
    report:stats("finger: gap between reports", r.gaps, "ms")
    local f = SpeedTest.analyse_frames(result.rec.frames)
    report:value("finger: drag frames per second (fast)", f.fps, "fps")
    report:stats("finger: drag frame draw time", f.draw, "ms", "render and copy, before the refresh is sent")
    report:stats("finger: time between drag frames", f.interval, "ms")
    report:value("finger: pacer frame time at the end", result.estimate and result.estimate * 1000, "ms",
        result.broken and ("waiting given up: " .. result.broken) or nil)
end

local function part_drag(sys, report, ui)
    report:heading("4. Drag frame rate per drag refresh mode")
    for _, mode in ipairs(sys.drag_modes or { "fast", "du" }) do
        if not ui.start(string.format("Drag refresh %s: a note opens. Drag it with one finger for 5 seconds.", mode)) then
            report:skip("drag " .. mode, "skipped by the owner")
        else
            local result, why, log = logged_phase(sys, { kind = "finger", seconds = 5, drag_mode = mode })
            if not result then
                report:skip("drag " .. mode, why)
            else
                report_phase_log(report, "drag " .. mode, log)
                local f = SpeedTest.analyse_frames(result.rec.frames)
                report:value(string.format("drag %s: frames per second", mode), f.fps, "fps",
                    string.format("%d frames", f.count))
                report:stats(string.format("drag %s: draw time per frame", mode), f.draw, "ms")
                report:stats(string.format("drag %s: time between frames", mode), f.interval, "ms")
                report:value(string.format("drag %s: pacer frame time at the end", mode),
                    result.estimate and result.estimate * 1000, "ms",
                    result.broken and ("waiting given up: " .. result.broken) or nil)
            end
        end
    end
end

-- Runs the whole test. Call inside a coroutine (ui functions may yield).
-- Returns the report.
function SpeedTest.run(sys, ui)
    local report = Report.new()
    report:add(string.format("kobo-draw speed test, version %d", SpeedTest.VERSION))
    report:add("Times in ms unless marked. median / p95 (95th percentile) / max / min / n (count).")
    guarded(report, "facts", part_facts, sys, report)
    guarded(report, "CPU work", part_cpu, sys, report, ui)
    guarded(report, "display", part_display, sys, report, ui)
    guarded(report, "input", part_input, sys, report, ui)
    guarded(report, "drag", part_drag, sys, report, ui)
    report:heading("End")
    report:fact("parts skipped", report.skipped)
    return report
end

return SpeedTest
