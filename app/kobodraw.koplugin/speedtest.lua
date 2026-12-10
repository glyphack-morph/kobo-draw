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
  sys.dmesg()                 the kernel log lines written since the
                              previous call (or since "log 2" was
                              written), as text, or nil
  sys.phase(opts)             opens a throwaway note for the owner to
                              scribble or drag on; yields until done and
                              returns { rec, reports, report_times,
                              report_clock, estimate, broken } or nil and
                              why
  sys.scribble_modes, sys.drag_modes   the live ink and drag refresh
                              settings to try, one phase each

and through `ui`, the coroutine's way to wait for the owner or the clock:
ui.say(text), ui.sleep(sec), ui.ask(question, choices) (one of the
choices, a list of texts; without choices "yes", "no" or "skip"; "skip"
too when the dialog was closed without an answer), ui.start(text) (true
to go on, false to skip the part).

Every measurement is guarded: a call that fails or is missing is skipped
and the reason goes into the report.
]]

local SpeedTest = {}

SpeedTest.VERSION = 3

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

-- The driver's log, gathered over one or more reads:
--   lines     driver lines seen
--   reads     reads merged
--   taken     [marker] = the driver's time taken in ms
--   start, ended  [marker] = the driver's start and end time, in ms of
--             the wall clock (only differences mean something)
--   user      [marker] = { from, to, region = { top, left, w, h } } from
--             "user update": the waveform asked for and the one it maps
--             to, and the region in panel (physical) coordinates
--   submit    [marker] = the waveform name of "SUBMIT"
--   driver    [marker] = the last waveform "driver update" chose
--   changes   list of { marker, from, to }, one per "driver update"
--   order     markers in the order first seen
--   pending   the marker of an "update end" line still waiting for its
--             "time taken" line, which the next read may bring
function SpeedTest.new_log()
    return { lines = 0, reads = 0, taken = {}, start = {}, ended = {}, user = {}, submit = {}, driver = {},
        changes = {}, order = {}, seen = {}, pending = nil }
end

local function seen(log, m)
    if not log.seen[m] then
        log.seen[m] = true
        log.order[#log.order + 1] = m
    end
end

-- Adds the driver lines of `text` to `log` and returns it. With the log
-- level at 2 the driver writes, per update (hwtcon_fb.c, hwtcon_core.c):
--   user update N [top left width height] wfm=A(a)->B(b),...
--   SUBMIT:task:0x... marker:N wf_mode:D(d)
--   [N] update start marker=N, start time=T
--   driver update N [...] wfm=A(a)->B(b),...   (only when the driver
--       chooses the waveform again: a collision, or queued tasks merged)
--   [N] update end marker=N,
--   end time=T, time taken=MS ms
-- The last two are separate lines, so a read may end between them.
function SpeedTest.read_log(log, text)
    if not text then
        return log
    end
    log.reads = log.reads + 1
    for line in text:gmatch("[^\n]+") do
        if line:find("HWTCON", 1, true) then
            log.lines = log.lines + 1
            -- One kind per line: the cheapest tests first, most lines are
            -- of these kinds.
            local m = line:match("update end marker=(%d+)")
            if m then
                log.pending = tonumber(m)
            else
                local ms = line:match("time taken=(%-?%d+) ms")
                if ms then
                    local p = log.pending
                    if p then
                        log.taken[p] = tonumber(ms)
                        log.ended[p] = tonumber(line:match("end time=(%-?%d+)"))
                        seen(log, p)
                        log.pending = nil
                    end
                else
                    local sm, st = line:match("update start marker=(%d+), start time=(%-?%d+)")
                    if sm then
                        sm = tonumber(sm)
                        log.start[sm] = tonumber(st)
                        seen(log, sm)
                    else
                        local um, top, left, w, h, from, to = line:match(
                            "user update (%d+) %[(%-?%d+) (%-?%d+) (%-?%d+) (%-?%d+)%] wfm=%-?%d+%((%w*)%)%->%-?%d+%((%w*)%)")
                        if um then
                            um = tonumber(um)
                            log.user[um] = { from = from, to = to, region = { top = tonumber(top),
                                left = tonumber(left), w = tonumber(w), h = tonumber(h) } }
                            seen(log, um)
                        else
                            local dm, dfrom, dto = line:match("driver update (%d+) .-wfm=%-?%d+%((%w*)%)%->%-?%d+%((%w*)%)")
                            if dm then
                                dm = tonumber(dm)
                                log.changes[#log.changes + 1] = { marker = dm, from = dfrom, to = dto }
                                log.driver[dm] = dto
                                seen(log, dm)
                            else
                                local km, name = line:match("SUBMIT:.-marker:(%d+) wf_mode:%-?%d+%((%w*)%)")
                                if km then
                                    km = tonumber(km)
                                    log.submit[km] = name
                                    seen(log, km)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return log
end

-- One read of the log as a new log.
function SpeedTest.parse_driver_log(text)
    return SpeedTest.read_log(SpeedTest.new_log(), text)
end

-- The part of a kernel log `text` after the lines that ended the previous
-- read, and the mark for the next read: the last three lines of `text`.
-- Three lines, so a line that repeats word for word does not pass for the
-- mark. When the mark is not found it was pushed out of the kernel's ring
-- buffer, and everything in `text` is new.
SpeedTest.MARK_LINES = 3

local function tail_lines(text, n)
    local e = #text
    while e > 0 and text:byte(e) == 10 do
        e = e - 1
    end
    local s, count = e, 0
    while s > 0 do
        if text:byte(s) == 10 then
            count = count + 1
            if count == n then
                break
            end
        end
        s = s - 1
    end
    return text:sub(s + 1, e)
end

function SpeedTest.lines_after(text, mark)
    if not text or text == "" then
        return nil, mark
    end
    local new_mark = tail_lines(text, SpeedTest.MARK_LINES)
    if not mark or mark == "" then
        return text, new_mark
    end
    local at, last = 1, nil
    while true do
        local s, e = text:find(mark, at, true)
        if not s then
            break
        end
        last, at = e, s + 1
    end
    if not last then
        return text, new_mark
    end
    local rest = text:sub(last + 1):gsub("^\n+", "")
    return rest, new_mark
end

-- The waveform the driver used for a marker: the last one it chose
-- again, else the one it submitted, else the one the user's waveform maps
-- to; nil when the log says nothing.
function SpeedTest.waveform_of(log, m)
    local u = log.user[m]
    return log.driver[m] or log.submit[m] or (u and u.to) or nil
end

-- Updates per waveform the driver used, among `markers` (all in the log
-- when nil): a list sorted by name of { name, n, s } where s is the
-- summary (Stats.summary) of their times taken, or nil when none was
-- logged.
function SpeedTest.waveform_table(log, markers)
    local by = {}
    local names = {}
    for _, m in ipairs(markers or log.order) do
        if log.seen[m] then
            local name = SpeedTest.waveform_of(log, m) or "unknown"
            local row = by[name]
            if not row then
                row = { name = name, n = 0, times = {} }
                by[name] = row
                names[#names + 1] = name
            end
            row.n = row.n + 1
            if log.taken[m] then
                row.times[#row.times + 1] = log.taken[m]
            end
        end
    end
    table.sort(names)
    local out = {}
    for i, name in ipairs(names) do
        local row = by[name]
        out[i] = { name = name, n = row.n, s = Stats.summary(row.times) }
    end
    return out
end

-- The `k` slowest updates among `markers` (all when nil) by the driver's
-- time taken, slowest first: list of { marker, ms, waveform, region }.
function SpeedTest.slowest(log, markers, k)
    local list = {}
    for _, m in ipairs(markers or log.order) do
        local ms = log.taken[m]
        if ms then
            list[#list + 1] = { marker = m, ms = ms }
        end
    end
    table.sort(list, function(a, b)
        if a.ms ~= b.ms then
            return a.ms > b.ms
        end
        return a.marker < b.marker
    end)
    local out = {}
    for i = 1, math.min(k or 3, #list) do
        local e = list[i]
        local u = log.user[e.marker]
        out[i] = { marker = e.marker, ms = e.ms, waveform = SpeedTest.waveform_of(log, e.marker) or "unknown",
            region = u and u.region or nil }
    end
    return out
end

-- "64x64 at left 400 top 400", or "area unknown".
function SpeedTest.region_text(r)
    if not r then
        return "area unknown"
    end
    return string.format("%dx%d at left %d top %d", r.w, r.h, r.left, r.top)
end

-- What the driver's median time per live ink update says about how the
-- pixels were driven, from what the matrix measured on this panel: A2
-- takes about 120 ms, DU about 220 ms, and an update whose pixels did not
-- change about 10 ms.
function SpeedTest.driver_reading(ms)
    if not ms then
        return "no driver times"
    elseif ms < 50 then
        return "near 10 ms, which means the driver found nothing to draw"
    elseif ms < 170 then
        return "near 120 ms, which means pixels were driven with A2"
    elseif ms < 300 then
        return "near 220 ms, which means pixels were driven with DU"
    end
    return "longer than A2 (about 120 ms) or DU (about 220 ms), so another waveform"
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

-- Drag frames: { start, sent, send_start or false } in microseconds. Each
-- frame's time splits into render and copy (start to send_start) and the
-- send call (send_start to sent) when the frame knows when its send began.
function SpeedTest.analyse_frames(frames)
    local out = { count = #frames, draw = {}, interval = {}, render = {}, send = {} }
    for i, f in ipairs(frames) do
        out.draw[#out.draw + 1] = (f[2] - f[1]) / 1000
        if f[3] then
            out.render[#out.render + 1] = (f[3] - f[1]) / 1000
            out.send[#out.send + 1] = (f[2] - f[3]) / 1000
        end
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

-- The `k` longest gaps between drag frames (from one frame sent to the
-- next sent), longest first, each with how many input reports fall inside
-- it: reports that kept coming mean the finger moved on while no frame
-- went out. `times` are the reports' times on the frames' clock (both in
-- microseconds on the device). Returns list of { ms, reports, frame }
-- where frame is the number of the frame that ended the gap.
function SpeedTest.frame_gaps(frames, times, k)
    local gaps = {}
    for i = 2, #frames do
        gaps[#gaps + 1] = { from = frames[i - 1][2], to = frames[i][2], frame = i }
    end
    table.sort(gaps, function(a, b)
        local da, db = a.to - a.from, b.to - b.from
        if da ~= db then
            return da > db
        end
        return a.frame < b.frame
    end)
    local out = {}
    for i = 1, math.min(k or 3, #gaps) do
        local g = gaps[i]
        local n = 0
        for _, t in ipairs(times or {}) do
            if t > g.from and t < g.to then
                n = n + 1
            end
        end
        out[i] = { ms = (g.to - g.from) / 1000, reports = n, frame = g.frame }
    end
    return out
end

-- The plan.

-- Runs fn(...); an error skips `label` in the report. Returns pcall's ok
-- and the error or fn's first result.
function SpeedTest.guarded(report, label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        report:skip(label, "error: " .. tostring(err))
    end
    return ok, err
end
local guarded = SpeedTest.guarded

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

-- Paints the area white, sends it with `mode` and waits until the panel
-- is done, untimed: the timed runs after it then start from a known
-- picture, and the first one changes pixels (an update whose pixels did
-- not change completes in about 10 ms and measures nothing). Returns
-- true, or nil and why.
local function settle_area(hw, rect, mode)
    hw.paint(rect, 0)
    local marker, err = hw.send(rect, mode)
    if not marker then
        return nil, err
    end
    hw.wait_complete(marker)
    return true
end

-- `read()` merges the driver's newest log lines; it runs after every
-- mode, so the kernel's ring buffer never holds more than one mode's lines
-- the test still needs.
local function part_display_matrix(sys, report, ui, hw, markers_of, read)
    report:heading("2. Display driver: one update at a time, content changes every run")
    report:note("ioctl = the send call itself; submitted = until WAIT_FOR_UPDATE_SUBMISSION returned;")
    report:note("complete = until WAIT_FOR_UPDATE_COMPLETE returned; all from the start of the send, in ms.")
    report:note("Before the timed runs of a mode and area, an untimed update of the same mode paints it white.")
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
            else
                local ok, err = settle_area(hw, rect, mode)
                if not ok then
                    failure = err
                end
            end
            for k = 1, (too_slow or failure) and 0 or SpeedTest.REPEATS do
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
        read()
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
-- at three paces, to tell how often live ink may refresh, and full
-- screen frames sent without waiting for the one before (what an unpaced
-- drag does). The driver's log tells which were redrawn with another
-- waveform.
SpeedTest.BURSTS = {
    { n = 40, gap = 0.016 },
    { n = 100, gap = 0.008 },
    { n = 100, gap = 0.004 },
}

-- The k-th pen box of a burst (k from 0): rows of 20 boxes 12 px apart,
-- so each overlaps the one before, as live ink updates do.
local function burst_box(pen, k)
    return { name = "ink", x = pen.x + (k % 20) * 12, y = pen.y + math.floor(k / 20) * 40, w = pen.w, h = pen.h }
end

-- The area the n boxes of a burst cover.
local function burst_area(pen, n)
    return { name = "burst area", x = pen.x, y = pen.y, w = (math.min(n, 20) - 1) * 12 + pen.w,
        h = (math.ceil(n / 20) - 1) * 40 + pen.h }
end

-- Returns a list of { label, markers }, one per burst, for the log.
local function part_display_bursts(sys, report, ui, hw, read)
    report:heading("Display driver: scripted bursts")
    report:note("Each handwriting burst starts on an area painted white and sent with DU, waited for and untimed,")
    report:note("so every box of the burst changes pixels.")
    local du = hw.modes[1]
    local pen = hw.rects[1]
    local out = {}
    for _, b in ipairs(SpeedTest.BURSTS) do
        local gap_ms = math.floor(b.gap * 1000 + 0.5)
        local label = string.format("handwriting burst, %d overlapping pen box DU updates %d ms apart", b.n, gap_ms)
        ui.say("Display: " .. label)
        settle_area(hw, burst_area(pen, b.n), du)
        local markers, spacing = {}, {}
        local t0 = sys.clock()
        local last
        for k = 0, b.n - 1 do
            local r = burst_box(pen, k)
            hw.paint(r, 1)
            local t = sys.clock()
            local m = hw.send(r, du)
            if m then
                markers[#markers + 1] = m
            end
            if last then
                spacing[#spacing + 1] = (t - last) * 1000
            end
            last = t
            ui.sleep(b.gap)
        end
        if #markers > 0 then
            hw.wait_complete(markers[#markers])
            report:value(label .. ", until the last completed", (sys.clock() - t0) * 1000, "ms")
            report:stats(label .. ", time between sends", spacing, "ms", "a sleep may last longer than asked")
        else
            report:skip(label, "the driver refused every update")
        end
        read()
        out[#out + 1] = { label = string.format("burst %d ms", gap_ms), markers = markers }
    end
    local frames = {}
    local full = hw.rects[#hw.rects]
    local t0 = sys.clock()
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
    read()
    out[#out + 1] = { label = "unpaced drag", markers = frames }
    return out
end

local function changes_text(log, markers)
    local n, kinds = SpeedTest.change_summary(log, markers)
    return n .. (kinds ~= "" and (" (" .. kinds .. ")") or "")
end

-- The updates of one part per waveform the driver used, and its three
-- slowest updates.
local function report_waveforms(report, what, log, markers)
    local rows = SpeedTest.waveform_table(log, markers)
    if #rows == 0 then
        report:add(what .. ": none of its updates is in the driver's log")
        return
    end
    for _, row in ipairs(rows) do
        report:add(string.format("%s: waveform %s, %d updates, time taken %s", what, row.name, row.n,
            row.s and string.format("median %s ms, max %s", num(row.s.median), num(row.s.max)) or "not logged"))
    end
    for i, u in ipairs(SpeedTest.slowest(log, markers, 3)) do
        report:add(string.format("%s: slowest %d: marker %d, %s, %s ms, %s", what, i, u.marker, u.waveform,
            num(u.ms), SpeedTest.region_text(u.region)))
    end
end

local LOG_NOTES = {
    "waveform = the one the driver used: the last it chose again (driver update), else the one it submitted,",
    "else the one the asked waveform maps to (user update). Areas are the logged update regions, in panel",
    "(physical) coordinates, which are turned from the screen's when the screen is rotated.",
}

local function report_display_log(report, logging, log, markers_of, bursts)
    report:heading("Display driver: its own log (echo log 2 > /proc/hwtcon/cmd, read with dmesg)")
    if not logging then
        report:skip("driver log", "/proc/hwtcon/cmd cannot be written")
        return
    elseif log.lines == 0 then
        report:skip("driver log", "dmesg showed no driver lines")
        return
    end
    report:fact("driver lines read", string.format("%d in %d reads", log.lines, log.reads))
    for _, line in ipairs(LOG_NOTES) do
        report:note(line)
    end
    local labels = {}
    for label in pairs(markers_of) do
        labels[#labels + 1] = label
    end
    table.sort(labels)
    local all = {}
    for _, label in ipairs(labels) do
        local list = markers_of[label]
        local times = SpeedTest.driver_times(log, list)
        if #times > 0 then
            report:stats("driver time, " .. label, times, "ms")
        else
            report:add("driver time, " .. label .. ": not in the log")
        end
        for _, m in ipairs(list) do
            all[#all + 1] = m
        end
    end
    report_waveforms(report, "matrix", log, all)
    for _, b in ipairs(bursts) do
        report:fact(b.label .. ": updates the driver redrew with another waveform (collisions)",
            changes_text(log, b.markers))
        report:stats(b.label .. ": driver time", SpeedTest.driver_times(log, b.markers), "ms")
        report_waveforms(report, b.label, log, b.markers)
    end
    report:fact("all waveform changes the driver logged so far", #log.changes)
end

-- Overlapping updates on the square of a white screen, each ending in a
-- question about the final picture. They ask whether updates that overlap
-- leave something on the panel. X1 and X2 are named after the updates the
-- Delete button sent before and since 0.4.1.
-- Steps: paint (pattern for the rect first, or none: the same content
-- again), mode (by name, from hw.modes), box (the small box inside the
-- square instead of the square), wait (wait for this update before the
-- next step), after (seconds to the next step). `settle`: seconds from
-- the last send to the question.
SpeedTest.EXPERIMENTS = {
    { id = "X1", title = "the old Delete path", settle = 3,
        question = "X1: Is the square gone, the screen all white?",
        steps = {
            { label = "square painted black, DU partial", paint = 1, mode = "DU partial", after = 0.05 },
            { label = "GLR16 full over it, same content", mode = "GLR16 full", after = 0.2 },
            { label = "square painted white, AUTO partial", paint = 0, mode = "AUTO partial" },
        } },
    { id = "X2", title = "the 0.4.1 Delete path", settle = 3,
        question = "X2: Is the square gone, the screen all white?",
        steps = {
            { label = "square painted black, DU partial", paint = 1, mode = "DU partial", after = 0.05 },
            { label = "GLR16 full over it, same content", mode = "GLR16 full", after = 0.2 },
            { label = "square painted white, DU partial", paint = 0, mode = "DU partial", after = 0.03 },
            { label = "GLR16 full over it again", mode = "GLR16 full" },
        } },
    { id = "X3", title = "control, nothing overlaps", settle = 0.5,
        question = "X3: Is the square gone, the screen all white?",
        steps = {
            { label = "square painted black, DU partial, waited for", paint = 1, mode = "DU partial", wait = true },
            { label = "GLR16 full over it, waited for", mode = "GLR16 full", wait = true },
            { label = "square painted white, DU partial, waited for", paint = 0, mode = "DU partial", wait = true },
        } },
    { id = "X4", title = "ink over a running clean refresh", settle = 1,
        question = "X4: Is there a small black box near the top of the screen?",
        steps = {
            { label = "GLR16 full over the white square area", mode = "GLR16 full", after = 0.05 },
            { label = "small black box inside it, DU partial", paint = 1, mode = "DU partial", box = true },
        } },
}

function SpeedTest.find_mode(hw, name)
    for _, m in ipairs(hw.modes or {}) do
        if m.name == name then
            return m
        end
    end
    return nil
end

-- A 40 px box in the middle of the square.
local function small_box(square)
    local s = 40
    return { name = "small box", x = square.x + math.floor((square.w - s) / 2),
        y = square.y + math.floor((square.h - s) / 2), w = s, h = s }
end

-- Runs one experiment and asks its question. Returns what to report:
-- { name, x, answer, sent (list of { step, marker, sent, wait }), t0 }, or
-- { name, skip = why }.
local function run_experiment(sys, ui, hw, read, x, all)
    local name = x.id .. ", " .. x.title
    local modes = {}
    for i, s in ipairs(x.steps) do
        modes[i] = SpeedTest.find_mode(hw, s.mode)
        if not modes[i] then
            return { name = name, skip = "this driver has no " .. s.mode }
        end
    end
    ui.say("Display: " .. name)
    hw.reset()
    local square = hw.square
    local box = small_box(square)
    local sent = {}
    local t0
    for i, s in ipairs(x.steps) do
        local rect = s.box and box or square
        if s.paint then
            hw.paint(rect, s.paint)
        end
        local t = sys.clock()
        local marker, err = hw.send(rect, modes[i])
        if not marker then
            return { name = name, skip = "the driver refused step " .. i .. ": " .. tostring(err) }
        end
        t0 = t0 or t
        local e = { step = s, marker = marker, sent = t }
        if s.wait then
            hw.wait_complete(marker)
            e.wait = sys.clock()
        end
        sent[i] = e
        all[#all + 1] = marker
        if s.after then
            ui.sleep(s.after)
        end
    end
    -- Waits after the last send, newest first: the newest update's own
    -- time is what X4 asks for, and the older ones are likely done by then.
    for i = #sent, 1, -1 do
        local e = sent[i]
        if not e.wait then
            hw.wait_complete(e.marker)
            e.wait = sys.clock()
        end
    end
    local rest = x.settle - (sys.clock() - sent[#sent].sent)
    if rest > 0 then
        ui.sleep(rest)
    end
    -- Keeps the ring buffer small; the lines are reported after a last
    -- read, since an update's end line may only come in the next one.
    read()
    return { name = name, x = x, answer = ui.ask(x.question), sent = sent, t0 = t0 }
end

local function report_experiment(report, log, r)
    local x, sent, t0 = r.x, r.sent, r.t0
    report:add(string.format("%s: answer %s  (question: %s)", r.name, r.answer, x.question))
    local first = log and log.start[sent[1].marker]
    local markers = {}
    for i, e in ipairs(sent) do
        local m = e.marker
        markers[i] = m
        local line = string.format("  %s step %d, %s: marker %d, sent +%s, wait returned +%s", x.id, i, e.step.label, m,
            num((e.sent - t0) * 1000), num((e.wait - t0) * 1000))
        if log then
            local st, en = log.start[m], log.ended[m]
            line = line .. string.format("; driver used %s", SpeedTest.waveform_of(log, m) or "unknown")
            if first and st and en then
                line = line .. string.format(", log start +%d, end +%d, took %s ms", st - first, en - first,
                    num(log.taken[m]))
            else
                line = line .. ", not in the log"
            end
        end
        report:add(line)
    end
    local last = sent[#sent]
    report:add(string.format("  %s last update complete %s ms after its send (wait)", x.id,
        num((last.wait - last.sent) * 1000)))
    if log then
        report:add(string.format("  %s waveform changes by the driver: %s", x.id, changes_text(log, markers)))
    end
end

local function part_display_experiments(sys, report, ui, hw, log, read)
    report:heading("Display driver: overlapping updates on a square (answers from the owner)")
    report:note("Each starts on a white screen. sent = when the send call began; wait = when WAIT_FOR_UPDATE_COMPLETE")
    report:note("returned, waits called after the last send, newest first, unless the step waited itself;")
    report:note("both in ms after the first send. log start, end and took = the driver's own times from its log,")
    report:note("in ms after the first update's start.")
    local all, results = {}, {}
    for _, x in ipairs(SpeedTest.EXPERIMENTS) do
        local ok, r = pcall(run_experiment, sys, ui, hw, read, x, all)
        results[#results + 1] = ok and r or { name = x.id, skip = "error: " .. tostring(r) }
    end
    read()
    for _, r in ipairs(results) do
        if r.skip then
            report:skip(r.name, r.skip)
        else
            guarded(report, r.name, report_experiment, report, log, r)
        end
    end
    if log and log.lines > 0 then
        report_waveforms(report, "experiments", log, all)
    end
    hw.reset()
end

local function part_display(sys, report, ui)
    local hw = sys.hw
    if not hw then
        report:heading("2. Display driver")
        report:skip("display driver tests", "no direct access to the display driver (not an MTK Kobo)")
        return
    end
    local questions = #SpeedTest.EXPERIMENTS + #(hw.visible or {})
    if not ui.start(string.format("The display test shows flashing boxes for about three minutes, then asks %d questions about what shows near the top of the screen. Do not touch the screen until a question shows.", questions)) then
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
    -- One log for the whole part, read often: the kernel's ring buffer
    -- holds about 5400 lines, fewer than the whole part writes, and an
    -- update's last line may come in the next read, whichever part reads
    -- it.
    local log = SpeedTest.new_log()
    local function read()
        if logging and sys.dmesg then
            SpeedTest.read_log(log, sys.dmesg())
        end
    end
    local markers_of = {}
    hw.reset()
    guarded(report, "display matrix", part_display_matrix, sys, report, ui, hw, markers_of, read)
    local bursts_ok, bursts = pcall(part_display_bursts, sys, report, ui, hw, read)
    if not bursts_ok then
        report:skip("scripted bursts", "error: " .. tostring(bursts))
        bursts = {}
    end
    guarded(report, "driver log", report_display_log, report, logging, log, markers_of, bursts)
    guarded(report, "overlap", part_display_overlap, sys, report, ui, hw)
    guarded(report, "power", part_display_power, sys, report, ui, hw, sys.plugin_delay or 5000)
    -- Not reported; read so that the experiments' reads hold their own
    -- lines only.
    read()
    guarded(report, "experiments", part_display_experiments, sys, report, ui, hw, logging and log or nil, read)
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
-- turned on. Returns the phase's result (or nil and why) and the log, or
-- nil.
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

-- The driver's times of every update of a phase's log.
local function phase_times(log)
    local times = {}
    for _, m in ipairs(log.order) do
        if log.taken[m] then
            times[#times + 1] = log.taken[m]
        end
    end
    return times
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
    report:stats(what .. ": driver time per update", phase_times(log), "ms",
        "the driver's own time, every update of the phase")
    report:fact(what .. ": updates the driver redrew with another waveform (collisions)", changes_text(log))
    report_waveforms(report, what, log)
end

SpeedTest.SCRIBBLE_CHOICES = { "yes, sharp", "yes, but faint or broken", "no" }
SpeedTest.DRAG_CHOICES = { "yes, and it looked right", "yes, but with marks or missing parts", "no, it stood still" }

local function part_scribble(sys, report, ui)
    report:heading("3. Scribble per live ink refresh mode")
    local modes = sys.scribble_modes or { "du" }
    for i, mode in ipairs(modes) do
        local what = "scribble " .. mode
        if not ui.start(string.format("Scribble %d of %d, live ink refresh %s: a note opens. Write or scribble with the pen for 5 seconds, then lift it. The note closes by itself.", i, #modes, mode)) then
            report:skip(what, "skipped by the owner")
        else
            local result, why, log = logged_phase(sys, { kind = "pen", seconds = 5, refresh_mode = mode })
            if not result then
                report:skip(what, why)
            else
                local answer = ui.ask("Did ink appear under the pen as you wrote?", SpeedTest.SCRIBBLE_CHOICES)
                local s = log and Stats.summary(phase_times(log))
                report:add(string.format("%s: did ink appear under the pen? answer: %s; %s", what, answer,
                    s and string.format("driver median per update %s ms, %s", num(s.median),
                        SpeedTest.driver_reading(s.median)) or "no driver log"))
                report_phase_log(report, what, log)
                report:fact(what .. ": event clock", result.event_clock or "unknown")
                report_pen(report, SpeedTest.analyse_pen(result.rec), what)
            end
        end
    end
end

local function report_drag(report, what, result)
    local f = SpeedTest.analyse_frames(result.rec.frames)
    report:value(what .. ": frames per second", f.fps, "fps", string.format("%d frames", f.count))
    report:stats(what .. ": draw time per frame", f.draw, "ms", "start of the frame to its send call returned")
    if #f.render > 0 then
        report:stats(what .. ": render and copy per frame", f.render, "ms")
        report:stats(what .. ": send call per frame", f.send, "ms")
    else
        report:add(what .. ": render and send split: n/a, the frames carry no send time")
    end
    report:stats(what .. ": time between frames", f.interval, "ms")
    report:value(what .. ": pacer frame time at the end", result.estimate and result.estimate * 1000, "ms",
        result.broken and ("waiting given up: " .. result.broken) or nil)
    local r = SpeedTest.analyse_reports(result.reports or {})
    report:fact(what .. ": input reports", r.reports)
    report:value(what .. ": report rate while moving", r.rate, "per s", "kernel SYN_REPORT times")
    report:stats(what .. ": gap between reports", r.gaps, "ms")
    local clock_note = result.report_clock and ("reports by " .. result.report_clock) or "reports by unknown times"
    for k, g in ipairs(SpeedTest.frame_gaps(result.rec.frames, result.report_times, 3)) do
        report:add(string.format("%s: longest gap %d between frames: %s ms before frame %d, %d input reports inside it (%s)",
            what, k, num(g.ms), g.frame, g.reports, clock_note))
    end
end

local function part_drag(sys, report, ui)
    report:heading("4. Drag per drag refresh mode")
    report:note("render and copy = start of a frame to its send call; send call = the send call itself.")
    report:note("Gaps between frames run from one frame sent to the next; input reports inside one mean the")
    report:note("finger kept moving while no frame went out.")
    local modes = sys.drag_modes or { "fast", "du" }
    for i, mode in ipairs(modes) do
        local what = "drag " .. mode
        if not ui.start(string.format("Drag %d of %d, drag refresh %s: a note opens. Drag it around with one finger for 5 seconds, then lift it.", i, #modes, mode)) then
            report:skip(what, "skipped by the owner")
        else
            local result, why, log = logged_phase(sys, { kind = "finger", seconds = 5, drag_mode = mode })
            if not result then
                report:skip(what, why)
            else
                local answer = ui.ask("Did the page follow your finger while you dragged?", SpeedTest.DRAG_CHOICES)
                report:add(string.format("%s: did the page follow your finger? answer: %s", what, answer))
                report_phase_log(report, what, log)
                report_drag(report, what, result)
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
    guarded(report, "scribble", part_scribble, sys, report, ui)
    guarded(report, "drag", part_drag, sys, report, ui)
    report:heading("End")
    report:fact("parts skipped", report.skipped)
    return report
end

return SpeedTest
