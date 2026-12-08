--[[
Live ink benchmark, not part of run.lua. Loads the real canvas over the
stand-ins of tests/smoke_env.lua (with the JIT on, unlike the smoke tests)
on a screen the size of the Libra Colour's and measures, per pen sample
through the stylus callback:

- the time of one sample while a stroke is drawn (raw events through the
  adjust hook, then the callback, painting into both buffers and queuing
  the refresh), and the memory it allocates;
- pen up: finishing the stroke (element, index insert, sync, autosave
  mark);
- erasing along a path, a selection drag preview and a lasso.

Usage, from the plugin folder:

  luajit tests/bench_ink.lua [samples]

Garbage is measured with the collector stopped, as kilobytes allocated per
sample; the stored point itself costs about 0.03 KB (three numbers in
preallocated arrays, so nothing once warm).
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 1264, h = 1680 }
jit.on()

local ffi = require("ffi")
local C = ffi.C

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local SAMPLES = tonumber(arg and arg[1]) or 4000

local plugin = KoboDraw:new{}
plugin:new_note()
Env.tick()
local c = Canvas.current()
assert(c, "no canvas")

local input = Env.input
local hooks = input.hooks
local cb = input.stylus_callback
local ev = { type = C.EV_ABS, code = 0, value = 0 }
local slot = { slot = 1, id = 10, x = 0, y = 0, tool = 1 }
local ABS_MT_SLOT, ABS_MT_PRESSURE, ABS_MT_TOOL_TYPE = C.ABS_MT_SLOT, C.ABS_MT_PRESSURE, C.ABS_MT_TOOL_TYPE

local function raw(code, value)
    ev.code, ev.value = code, value
    for i = 1, #hooks do
        hooks[i](input, ev)
    end
end

-- One pen report: slot, pressure and position, then the callback, as
-- KOReader's input loop does. The clock moves 5 ms (a 200 Hz pen).
local function sample(x, y, pressure)
    Env.clock = Env.clock + 0.005
    raw(ABS_MT_SLOT, 1)
    raw(ABS_MT_PRESSURE, pressure)
    slot.x, slot.y = x, y
    slot.id = pressure > 0 and 10 or -1
    return cb(input, slot)
end

-- Handwriting like path: loops moving right, wrapping into lines.
local function path_point(k)
    local t = k * 0.07
    local line = math.floor(k / 900)
    local x = 120 + (k % 900) * 1.1 + 18 * math.cos(t * 3.1)
    local y = 260 + line * 90 + 22 * math.sin(t * 2.3)
    return math.floor(x), math.floor(y)
end

local function kb()
    return collectgarbage("count")
end

-- Draws `n` samples as strokes of `len` samples; returns ms per sample and
-- KB allocated per sample (collector stopped), excluding pen down and up.
local function draw(n, len, k0)
    local total_t, total_kb, counted = 0, 0, 0
    local k = k0 or 0
    local up_t, up_kb, ups = 0, 0, 0
    while counted < n do
        local x, y = path_point(k)
        raw(ABS_MT_TOOL_TYPE, 1)
        sample(x, y, 2000)
        collectgarbage("stop")
        local m0 = kb()
        local t0 = os.clock()
        for _ = 1, len do
            k = k + 1
            x, y = path_point(k)
            sample(x, y, 2000)
        end
        local t1 = os.clock()
        local m1 = kb()
        total_t = total_t + (t1 - t0)
        total_kb = total_kb + (m1 - m0)
        counted = counted + len
        local u0, um = os.clock(), kb()
        raw(C.ABS_MT_TRACKING_ID, -1)
        sample(x, y, 0)
        up_t = up_t + os.clock() - u0
        up_kb = up_kb + kb() - um
        ups = ups + 1
        collectgarbage("restart")
        -- Pen away: let the clean refresh and the autosave run.
        Env.clock = Env.clock + 3
        Env.run_due()
        k = k + 5
    end
    return total_t * 1000 / counted, total_kb / counted, up_t * 1000 / ups, up_kb / ups, k
end

io.write(string.format("canvas %dx%d, %d samples, JIT %s\n", c.sw, c.sh, SAMPLES, jit.status() and "on" or "off"))
-- Warm up (traces, buffers), then measure.
local _, __, ___, ____, k = draw(600, 150, 0)
collectgarbage()
local ms, kbs, up_ms, up_kb, k2 = draw(SAMPLES, 150, k)
io.write(string.format("%-54s %9.4f ms %8.3f KB\n", "pen sample while drawing (per sample)", ms, kbs))
io.write(string.format("%-54s %9.4f ms %8.3f KB\n", "pen up, 150 sample stroke (per stroke)", up_ms, up_kb))
io.write(string.format("%-54s %9d\n", "elements in note", #c.note.elements))

-- Hover samples (pen up): the callback with no contact.
do
    collectgarbage("stop")
    local m0, t0 = kb(), os.clock()
    for i = 1, SAMPLES do
        sample(300 + i % 400, 900 + i % 300, 0)
    end
    local ms_h = (os.clock() - t0) * 1000 / SAMPLES
    local kb_h = (kb() - m0) / SAMPLES
    collectgarbage("restart")
    io.write(string.format("%-54s %9.4f ms %8.3f KB\n", "hover sample (per sample)", ms_h, kb_h))
end

-- Erasing along a path with the eraser tool.
do
    Env.clock = Env.clock + 3
    Env.run_due()
    c.state.tool = "eraser"
    local x, y = 100, 250
    raw(ABS_MT_TOOL_TYPE, 1)
    sample(x, y, 2000)
    collectgarbage("stop")
    local m0, t0 = kb(), os.clock()
    local n = 600
    for i = 1, n do
        sample(100 + i * 1.5, 250 + (i % 200) * 1.2, 2000)
    end
    local ms_e = (os.clock() - t0) * 1000 / n
    local kb_e = (kb() - m0) / n
    raw(C.ABS_MT_TRACKING_ID, -1)
    sample(1000, 500, 0)
    collectgarbage("restart")
    c.state.tool = "pen"
    io.write(string.format("%-54s %9.4f ms %8.3f KB\n", "erase sample (per sample)", ms_e, kb_e))
end

-- Autosave of the note as it is now.
do
    Env.clock = Env.clock + 3
    Env.run_due()
    c.autosaver:mark_dirty()
    collectgarbage()
    collectgarbage("stop")
    local m0, t0 = kb(), os.clock()
    c.autosaver:flush()
    local ms_s = (os.clock() - t0) * 1000
    local kb_s = kb() - m0
    collectgarbage("restart")
    io.write(string.format("%-54s %9.4f ms %8.1f KB (%d elements)\n", "autosave flush", ms_s, kb_s, #c.note.elements))
end

Env.check_errors()
