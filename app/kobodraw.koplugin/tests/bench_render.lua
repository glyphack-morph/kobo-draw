--[[
Rendering benchmark, not part of run.lua. Renders a synthetic dense note
(2000 pen strokes of 60 points and 120 shapes over three screens) the way
the canvas does and prints timings. Usage, from the plugin folder:

  luajit tests/bench_render.lua

With a KOReader clone in vendor/koreader it uses KOReader's real
BlitBuffer; set KOBODRAW_LIBBLITBUFFER to a libblitbuffer.so built from
vendor/koreader/base/blitbuffer.c (gcc -O2 -shared -fPIC) to use the C
blitter as the device does. Without the clone it uses tests/fakebb.lua.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local plugin_dir = tests_dir:match("^(.*)/[^/]+$")
package.path = tests_dir .. "/?.lua;" .. package.path
dofile(plugin_dir .. "/loader.lua").register(plugin_dir)

local ffi = require("ffi")

local base = plugin_dir .. "/../../vendor/koreader/base"
local have_base = io.open(base .. "/ffi/blitbuffer.lua", "r")
local blitter = "fake"
if have_base then
    have_base:close()
    package.path = base .. "/?.lua;" .. package.path
    package.preload["ffi/util"] = function()
        return { idiv = function(a, b) return math.floor(a / b) end }
    end
    package.preload["ffi/posix_h"] = function()
        pcall(ffi.cdef, [[
void *malloc(size_t);
void *calloc(size_t, size_t);
void free(void *);
]])
    end
    local lib = os.getenv("KOBODRAW_LIBBLITBUFFER")
    ffi.loadlib = function()
        if not lib then
            error("no C blitter")
        end
        return ffi.load(lib)
    end
    blitter = lib and "KOReader BlitBuffer, C blitter" or "KOReader BlitBuffer, Lua blitter"
else
    local FakeBB = require("fakebb")
    package.preload["ffi/blitbuffer"] = function()
        return {
            TYPE_BBRGB32 = FakeBB.TYPE_BBRGB32,
            ColorRGB32 = function(r, g, b) return FakeBB.color(r, g, b) end,
            new = function(w, h) return FakeBB.new(w, h) end,
            COLOR_WHITE = 0, COLOR_BLACK = 1, COLOR_GRAY = 2,
        }
    end
end
package.preload["device"] = function()
    return { screen = { scaleBySize = function(__, v) return v end } }
end
package.preload["ui/font"] = function() return { getFace = function() return {} end } end
package.preload["ui/rendertext"] = function() return {} end

local Blitbuffer = require("ffi/blitbuffer")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Renderer = require("kobodraw.render")

local SW, SH = 1264, 1680
local STROKES, POINTS, SHAPES = 2000, 60, 120

math.randomseed(42)
local rnd = math.random
local elements = {}
local colors = { "#1e1e1e", "#1e1e1e", "#1e1e1e", "#e03131", "#1971c2" }
for i = 1, STROKES do
    local x, y = rnd() * SW, rnd() * SH * 3
    local xs, ys, ps = {}, {}, {}
    local dx, dy = rnd() * 6 - 3, rnd() * 6 - 3
    for k = 1, POINTS do
        dx = math.max(-5, math.min(5, dx + rnd() * 2 - 1))
        dy = math.max(-5, math.min(5, dy + rnd() * 2 - 1))
        x, y = x + dx, y + dy
        xs[k], ys[k], ps[k] = x, y, 0.5
    end
    elements[#elements + 1] = Excalidraw.freedraw("s" .. i, colors[rnd(#colors)], rnd(2), xs, ys, ps, i, 0)
end
local kinds = { "rectangle", "ellipse", "diamond", "arrow", "line" }
for i = 1, SHAPES do
    local kind = kinds[(i - 1) % #kinds + 1]
    local x1, y1 = rnd() * SW, rnd() * SH * 3
    local x2, y2 = x1 + rnd() * 300 - 150, y1 + rnd() * 300 - 150
    local el
    if kind == "arrow" or kind == "line" then
        el = Excalidraw.linear("x" .. i, kind, "#1e1e1e", 2, x1, y1, x2, y2, i, 0)
    else
        el = Excalidraw.box("x" .. i, kind, "#1e1e1e", 2, x1, y1, x2, y2, i, 0)
    end
    if i % 4 == 0 then
        el.strokeStyle = "dashed"
    end
    if i % 6 == 0 then
        el.backgroundColor = "#ffc9c9"
    end
    elements[#elements + 1] = el
end

local note = Ink.new_note{ id = "bench", elements = elements }
local renderer = Renderer.new{}
local bb = Blitbuffer.new(SW, SH, Blitbuffer.TYPE_BBRGB32)

local function time(label, n, fn)
    fn(1)
    collectgarbage()
    local t0 = os.clock()
    for i = 1, n do
        fn(i)
    end
    local ms = (os.clock() - t0) * 1000 / n
    io.write(string.format("%-54s %9.3f ms\n", label, ms))
    return ms
end

io.write(string.format("%d strokes of %d points, %d shapes; %s\n", STROKES, POINTS, SHAPES, blitter))

local view1 = Geometry.Viewport.new(0, SH, 1)
time("full screen render, zoom 1 (middle screen)", 10, function()
    renderer:draw(bb, note, view1, 0, 0, SW, SH)
end)
local view_fit = Geometry.Viewport.new(-1000, 0, 0.33)
time("full screen render, zoom 0.33 (whole note)", 5, function()
    renderer:draw(bb, note, view_fit, 0, 0, SW, SH)
end)
local view2 = Geometry.Viewport.new(0, SH, 2)
time("full screen render, zoom 2", 10, function()
    renderer:draw(bb, note, view2, 0, 0, SW, SH)
end)
local strips = 60
time("pan strip 1264x28 + 28x1680 (one drag frame)", strips, function(i)
    local v = Geometry.Viewport.new(i * 7, SH + i * 9, 1)
    renderer:draw(bb, note, v, 0, 0, SW, 28)
    renderer:draw(bb, note, v, 0, 0, 28, SH)
end)
time("full screen render, zoom 1, rough (first drag frame)", 10, function()
    renderer.rough = true
    renderer:draw(bb, note, view1, 0, 0, SW, SH)
    renderer.rough = false
end)
local Scroll = require("kobodraw.scroll")
time("scroll the screen buffer in place by 9,-7", 60, function(i)
    Scroll.shift(bb, i % 2 == 0 and 9 or -9, i % 2 == 0 and -7 or 7)
end)
time("elements_in_box, one screen", 200, function(i)
    note:elements_in_box({ 0, (i % 20) * 100, SW, (i % 20) * 100 + SH })
end)
time("hit_test, 1000 points", 5, function()
    for k = 1, 1000 do
        note:hit_test((k * 37) % SW, (k * 91) % (SH * 3), 12)
    end
end)
