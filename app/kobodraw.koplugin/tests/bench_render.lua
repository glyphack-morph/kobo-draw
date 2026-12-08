--[[
Rendering benchmark, not part of run.lua. Renders a synthetic dense note
(2000 pen strokes of 60 points and 120 shapes over three screens) the way
the canvas does, plus notes of text and of dashed shapes and the page
patterns, and prints for each line the median time of a call and the
garbage one call leaves. Usage, from the plugin folder:

  luajit tests/bench_render.lua

With a KOReader clone in vendor/koreader it uses KOReader's real
BlitBuffer; set KOBODRAW_LIBBLITBUFFER to a libblitbuffer.so built from
vendor/koreader/base/blitbuffer.c (gcc -O2 -shared -fPIC) to use the C
blitter as the device does. Without the clone it uses tests/fakebb.lua
and leaves out the text lines. KOBODRAW_ROUNDS sets the rounds per line,
KOBODRAW_ONLY a pattern of the lines to time and KOBODRAW_LOOPUNROLL the
tracer setting. Run it with luajit -joff to time the interpreter.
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
-- Stand-in fonts: a face per size and a glyph per size and code point, a
-- grey box of about the size a real glyph has, found by a string key per
-- call as KOReader's RenderText:getGlyph finds it in its glyph cache.
local faces, glyphs = {}, {}
package.preload["ui/font"] = function()
    return {
        getFace = function(__, name, size)
            local face = faces[size]
            if not face then
                local asc = math.floor(size * 0.8 + 0.5)
                face = {
                    hash = name .. size, size = size,
                    ftsize = { getHeightAndAscender = function() return size, asc end },
                }
                faces[size] = face
            end
            return face
        end,
    }
end
package.preload["ui/rendertext"] = function()
    local Blitbuffer = require("ffi/blitbuffer")
    return {
        getGlyph = function(__, face, cp)
            local key = "glyph|" .. face.hash .. "|" .. cp .. "|0"
            local glyph = glyphs[key]
            if not glyph then
                local size = face.size
                local w, h = math.max(1, math.floor(size * 0.55)), math.max(1, math.floor(size * 0.7))
                local gbb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
                gbb:fill(Blitbuffer.Color8(0xFF))
                glyph = { bb = gbb, l = 1, t = h, ax = w + 2 }
                glyphs[key] = glyph
            end
            return glyph
        end,
        sizeUtf8Text = function(__, x, w, face, text)
            return { x = #text * math.floor(face.size * 0.55 + 2) }
        end,
    }
end

-- The tracer setting KOReader runs with: reader.lua sets loopunroll=45
-- when the C blitter is off, and BlitBuffer.enableCBB keeps LuaJIT's
-- default of 15 while it is on. KOBODRAW_LOOPUNROLL overrides it.
local unroll = os.getenv("KOBODRAW_LOOPUNROLL") or (os.getenv("KOBODRAW_LIBBLITBUFFER") and "15" or "45")
jit.opt.start("loopunroll=" .. unroll)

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

-- Timings jitter, so each line runs ROUNDS rounds of n calls and prints
-- the median round.
local ROUNDS = tonumber(os.getenv("KOBODRAW_ROUNDS") or "") or 9

-- KOBODRAW_ONLY, a Lua pattern, times only the lines whose label has it
-- (for the profiler: luajit -jp=Fl tests/bench_render.lua).
local only = os.getenv("KOBODRAW_ONLY")

local function time(label, n, fn)
    if only and not label:find(only) then
        return nil
    end
    fn(1)
    local rounds = {}
    for r = 1, ROUNDS do
        collectgarbage()
        local t0 = os.clock()
        for i = 1, n do
            fn(i)
        end
        rounds[r] = (os.clock() - t0) * 1000 / n
    end
    table.sort(rounds)
    local ms = rounds[math.floor(ROUNDS / 2) + 1]
    -- Garbage one call leaves, with the collector stopped.
    collectgarbage()
    collectgarbage("stop")
    local kb = collectgarbage("count")
    fn(n + 1)
    kb = collectgarbage("count") - kb
    collectgarbage("restart")
    io.write(string.format("%-54s %9.3f ms %9.1f KB\n", label, ms, kb))
    return ms
end

io.write(string.format("%d strokes of %d points, %d shapes; %s, loopunroll=%s\n", STROKES, POINTS, SHAPES,
    blitter, unroll))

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
local view4 = Geometry.Viewport.new(300, SH + 400, 4)
time("full screen render, zoom 4 (thick lines)", 10, function()
    renderer:draw(bb, note, view4, 0, 0, SW, SH)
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
-- Text: 160 text elements of one to four lines (some centred) on one
-- screen, with the stand-in fonts above.
local texts = {}
local words = { "kobo", "draw", "note", "über", "Straße", "line", "e-ink", "pen", "ellipse", "arrow" }
for i = 1, 160 do
    local lines = {}
    for l = 1, rnd(4) do
        local line = {}
        for k = 1, rnd(5) do
            line[k] = words[rnd(#words)]
        end
        lines[l] = table.concat(line, " ")
    end
    local el = Excalidraw.text("t" .. i, "#1e1e1e", rnd() * (SW - 200), rnd() * (SH - 100),
        table.concat(lines, "\n"), ({ 16, 20, 28, 36 })[rnd(4)], i, 0)
    if i % 3 == 0 then
        el.textAlign = "center"
    end
    texts[#texts + 1] = el
end
local text_note = Ink.new_note{ id = "text", elements = texts }
-- Broken outlines: 150 dashed or dotted shapes on one screen.
local broken = {}
for i = 1, 150 do
    local kind = kinds[(i - 1) % #kinds + 1]
    local x1, y1 = rnd() * SW, rnd() * SH
    local x2, y2 = x1 + rnd() * 400 - 200, y1 + rnd() * 400 - 200
    local el
    if kind == "arrow" or kind == "line" then
        el = Excalidraw.linear("d" .. i, kind, "#1e1e1e", rnd(2), x1, y1, x2, y2, i, 0)
    else
        el = Excalidraw.box("d" .. i, kind, "#1e1e1e", rnd(2), x1, y1, x2, y2, i, 0)
    end
    el.strokeStyle = i % 2 == 0 and "dashed" or "dotted"
    if i % 3 == 0 then
        el.backgroundColor = "#a5d8ff"
    end
    broken[#broken + 1] = el
end
local broken_note = Ink.new_note{ id = "broken", elements = broken }
local view0 = Geometry.Viewport.new(0, 0, 1)
if have_base then
    -- The fake BlitBuffer has no colorblitFrom.
    time("full screen render, zoom 1, 160 text elements", 10, function()
        renderer:draw(bb, text_note, view0, 0, 0, SW, SH)
    end)
    time("pan strip 1264x28 + 28x1680, text", strips, function(i)
        local v = Geometry.Viewport.new(i * 3, i * 5, 1)
        renderer:draw(bb, text_note, v, 0, 0, SW, 28)
        renderer:draw(bb, text_note, v, 0, 0, 28, SH)
    end)
end
time("full screen render, zoom 1, 150 dashed, dotted, filled shapes", 10, function()
    renderer:draw(bb, broken_note, view0, 0, 0, SW, SH)
end)
local Paper = require("kobodraw.paper")
local empty = Ink.new_note{ id = "empty", elements = {} }
for __, kind in ipairs({ "lined", "grid", "dotted", "mm" }) do
    time("full screen render, zoom 1, empty, " .. kind .. " page", 10, function()
        renderer.paper = Paper.new(renderer, kind)
        renderer:draw(bb, empty, view1, 0, 0, SW, SH)
        renderer.paper = nil
    end)
end
time("pan strip 1264x28 + 28x1680, dotted page", strips, function(i)
    renderer.paper = Paper.new(renderer, "dotted")
    local v = Geometry.Viewport.new(i * 7, SH + i * 9, 1)
    renderer:draw(bb, note, v, 0, 0, SW, 28)
    renderer:draw(bb, note, v, 0, 0, 28, SH)
    renderer.paper = nil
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
