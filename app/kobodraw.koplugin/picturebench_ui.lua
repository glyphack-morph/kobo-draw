--[[
The picture speed test inside KOReader: builds the `sys` that
picturebench.lua's plan talks to and runs it on the speed test's runner
(speedtest_ui.lua), which closes an open note first and opens it again at
the end, holds off standby, and saves, sends (kind "pictures") and shows
the report.

What it touches and how it puts it back:

- The notes it measures live in a folder of their own,
  kobodraw/picture-test in KOReader's data folder, never among the notes:
  one throwaway note per run, deleted with its picture files after the
  run, and the folder is deleted at the end (and at the start, should an
  earlier run have been cut off).
- The canvases see the settings through the speed test's proxy, which
  never writes them, and have no sync client, so nothing reaches the hub.
- While it runs, the picture painter's decode, read, copy, draw and
  outline functions (images.lua) and Screen.afterPaint are wrapped to
  count and time them; the wrappers are taken off at the end, also after
  an error, so normal drawing pays nothing.
- Pen and finger input is made up: finger gestures go to the canvas's
  gesture handlers (onTouch, onPan, onPanRelease, onZoomMove, onPinch and
  friends) as KOReader's gesture detector sends them; pen samples go
  through KOReader's event adjust hooks (pressure, tool type, slot) and the
  stylus callback, as a real pen does.

The owner's pictures come from kobodraw/benchmark in KOReader's data
folder (PictureBenchUI.folder()): every PNG and JPEG there, by name, at
most MAX_FOLDER of them and MAX_FOLDER_BYTES together. The report names
them only by number.
]]

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Canvas = require("kobodraw.canvas_widget")
local ImageFiles = require("kobodraw.image_files")
local Images = require("kobodraw.images")
local Ink = require("kobodraw.ink")
local Perf = require("kobodraw.perf")
local PictureBench = require("kobodraw.picturebench")
local SpeedTestUI = require("kobodraw.speedtest_ui")
local Store = require("kobodraw.store")
local Style = require("kobodraw.style")

require("ffi/linux_input_h")

local C = ffi.C
local Screen = Device.screen
local floor, max, min = math.floor, math.max, math.min

local PictureBenchUI = {}

-- The owner's pictures: at most this many files and bytes together.
PictureBenchUI.MAX_FOLDER = 10
PictureBenchUI.MAX_FOLDER_BYTES = 64 * 1024 * 1024
-- Seconds between made up finger moves and pen samples.
PictureBenchUI.INPUT_INTERVAL = 0.01
-- Seconds between looks at the screen while waiting for it to settle.
PictureBenchUI.POLL = 0.02
-- The screen counts as settled once no update went out for this long
-- after the clean refresh delay, and nothing waits to go out.
PictureBenchUI.QUIET = 0.6
-- The longest wait for the screen to settle, in seconds.
PictureBenchUI.MAX_WAIT = 10
-- Pressure of the made up pen, of KOReader's 0 to 4095.
PictureBenchUI.PRESSURE = 2000
-- Seconds from the update that follows a pan's lift to the next pan, in
-- the back to back pans.
PictureBenchUI.BACK_TO_BACK = 0.05
-- Pen samples of the move and the resize of a picture, one per input
-- interval: about a second and 0.6 s.
PictureBenchUI.MOVE_SAMPLES = 100
PictureBenchUI.RESIZE_SAMPLES = 60
-- Lines put at the top of the report (the simulator says what it is).
PictureBenchUI.header = nil
-- False where the display driver is a stand-in whose waits mean nothing.
PictureBenchUI.measure_panel = true
-- Where the driver cannot be asked: panel_done(t0) returns when (clock)
-- the panel finished every update sent since t0, or nil. The simulator
-- reads it from its panel model.
PictureBenchUI.panel_done = nil
-- Called as on_session("open" or "close", session) around each canvas the
-- test opens, or nil: the simulator puts its panel model on it there.
PictureBenchUI.on_session = nil
-- sys.footer for the report, or nil (the simulator's notes).
PictureBenchUI.footer = nil

-- Seconds on a monotonic clock, for every time measured. A test may
-- replace it.
function PictureBenchUI.clock()
    return time.to_s((time.monotonic or time.now)())
end

-- Seconds on the canvas's own clock, which its timers and pacing use.
local function canvas_now()
    return time.to_s(time.now())
end

local function clock()
    return PictureBenchUI.clock()
end

-- The folders.

function PictureBenchUI.folder()
    return DataStorage:getDataDir() .. "/kobodraw/benchmark"
end

function PictureBenchUI.work_dir()
    return DataStorage:getDataDir() .. "/kobodraw/picture-test"
end

local function list_dir(dir)
    local out = {}
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then
        return out
    end
    for name in iter, dir_obj do
        if name ~= "." and name ~= ".." then
            out[#out + 1] = name
        end
    end
    table.sort(out)
    return out
end

-- Deletes a folder and everything in it. Only ever called on the work
-- folder.
local function remove_tree(dir)
    for __, name in ipairs(list_dir(dir)) do
        local path = dir .. "/" .. name
        if lfs.attributes(path, "mode") == "directory" then
            remove_tree(path)
        else
            os.remove(path)
        end
    end
    os.remove(dir)
end

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then
        return nil
    end
    local data = f:read("*a")
    f:close()
    return data
end

-- Memory.

local function status_kb(text, key)
    local v = text and text:match("\n" .. key .. ":%s*(%d+)")
    return v and tonumber(v) or nil
end

function PictureBenchUI.memory()
    local text = read_all("/proc/self/status")
    text = text and ("\n" .. text)
    return { rss_kb = status_kb(text, "VmRSS"), hwm_kb = status_kb(text, "VmHWM"), heap_kb = collectgarbage("count") }
end

-- The meter: counts and times inside the picture painter, while the test
-- runs.

local meter = { decodes = 0, decode = 0, scales = 0, scale = 0, outlines = 0, draws = 0, write = 0, render = 0 }
local wrapped = nil
-- The session whose canvas the wrappers report to.
local current = nil

local function meter_snapshot()
    local s = {}
    for k, v in pairs(meter) do
        s[k] = v
    end
    return s
end

local function meter_since(s)
    local d = {}
    for k, v in pairs(meter) do
        d[k] = v - (s[k] or 0)
    end
    return d
end

-- Wraps the painter's functions to feed the meter. Undone by unwrap.
local function wrap_painter()
    if wrapped then
        return
    end
    wrapped = { read_file = Images.read_file, decode = Images.decode, make_copy = Images.make_copy,
        draw = Images.draw, outline = Images.outline, own_after_paint = rawget(Screen, "afterPaint") }
    local w = wrapped
    -- KOReader calls Screen:afterPaint() after the refreshes of each
    -- repaint: the time the canvas's paint reached the panel.
    local after_paint = Screen.afterPaint
    if after_paint then
        Screen.afterPaint = function(...)
            local r = after_paint(...)
            if current then
                current:after_paint()
            end
            return r
        end
    end
    Images.read_file = function(path)
        local t = clock()
        local data = w.read_file(path)
        meter.decode = meter.decode + (clock() - t) * 1000
        return data
    end
    Images.decode = function(data)
        local t = clock()
        local ok, bb = pcall(w.decode, data)
        meter.decode = meter.decode + (clock() - t) * 1000
        meter.decodes = meter.decodes + 1
        if not ok then
            error(bb, 0)
        end
        return bb
    end
    Images.make_copy = function(self, ...)
        local t = clock()
        local ok, copy = pcall(w.make_copy, self, ...)
        meter.scale = meter.scale + (clock() - t) * 1000
        meter.scales = meter.scales + 1
        if not ok then
            error(copy, 0)
        end
        return copy
    end
    Images.draw = function(self, ...)
        meter.draws = meter.draws + 1
        return w.draw(self, ...)
    end
    Images.outline = function(self, ...)
        meter.outlines = meter.outlines + 1
        return w.outline(self, ...)
    end
end

local function unwrap_painter()
    local w = wrapped
    if not w then
        return
    end
    wrapped = nil
    Images.read_file, Images.decode, Images.make_copy = w.read_file, w.decode, w.make_copy
    Images.draw, Images.outline = w.draw, w.outline
    -- nil when the screen had none of its own: its class's shows again.
    Screen.afterPaint = w.own_after_paint
end

-- Pictures.

-- Park and Miller's generator, so the same pictures come every time.
local function generator(seed)
    local state = seed
    return function()
        state = state * 16807 % 2147483647
        return state / 2147483647
    end
end

-- A writer of pixels into a BBRGB24 buffer, or a BBRGB32 one with alpha
-- (a, 0 to 255, opaque when not given).
local function painter(bb)
    local p = ffi.cast("uint8_t *", bb.data)
    local stride = tonumber(bb.stride)
    local w, h = bb:getWidth(), bb:getHeight()
    local n = bb:getType() == Blitbuffer.TYPE_BBRGB32 and 4 or 3
    local pt = { w = w, h = h }
    function pt.set(x, y, r, g, b, a)
        if x >= 0 and y >= 0 and x < w and y < h then
            local i = y * stride + x * n
            p[i], p[i + 1], p[i + 2] = r, g, b
            if n == 4 then
                p[i + 3] = a or 255
            end
        end
    end
    function pt.rect(x, y, rw, rh, r, g, b, a)
        local x1, y1 = max(0, floor(x)), max(0, floor(y))
        local x2, y2 = min(w, floor(x + rw)), min(h, floor(y + rh))
        for yy = y1, y2 - 1 do
            local i = yy * stride + x1 * n
            for __ = x1, x2 - 1 do
                p[i], p[i + 1], p[i + 2] = r, g, b
                if n == 4 then
                    p[i + 3] = a or 255
                end
                i = i + n
            end
        end
    end
    return pt
end

-- Glyph like marks: 8 by 14 masks of ink coverage 0 to 255 with soft
-- edges, made of stems, bars and bowls.
local GW, GH = 8, 14
local function make_glyphs(rnd)
    local glyphs = {}
    for g = 1, 96 do
        local m = {}
        for i = 0, GW * GH - 1 do
            m[i] = 0
        end
        local function ink(x, y)
            if x >= 0 and x < GW and y >= 0 and y < GH then
                m[y * GW + x] = 255
            end
        end
        local tall = rnd() < 0.3
        local top = tall and 1 or 5
        for __ = 1, 1 + floor(rnd() * 3) do
            local kind = rnd()
            if kind < 0.4 then
                local x = 1 + floor(rnd() * 5)
                for y = top, 12 do ink(x, y) end
            elseif kind < 0.7 then
                local y = top + floor(rnd() * (13 - top))
                for x = 1, 6 do ink(x, y) end
            else
                local cx, cy, rx, ry = 3.5, (top + 12) / 2, 2.5, (12 - top) / 2
                for k = 0, 23 do
                    local a = k * math.pi / 12
                    ink(floor(cx + rx * math.cos(a) + 0.5), floor(cy + ry * math.sin(a) + 0.5))
                end
            end
        end
        -- Soft edges: a 3 by 3 blur over the strokes, ink kept dark.
        local soft = {}
        for y = 0, GH - 1 do
            for x = 0, GW - 1 do
                local sum = 0
                for dy = -1, 1 do
                    for dx = -1, 1 do
                        local xx, yy = x + dx, y + dy
                        if xx >= 0 and xx < GW and yy >= 0 and yy < GH then
                            sum = sum + m[yy * GW + xx]
                        end
                    end
                end
                soft[y * GW + x] = max(m[y * GW + x], min(255, floor(sum / 5)))
            end
        end
        glyphs[g] = soft
    end
    return glyphs
end

-- Paints one glyph at (x + f, y), f a fraction of a pixel, in colour
-- (r, g, b) over the background (br, bg, bb), with colour fringes at its
-- edges like subpixel smoothed text: the same letter looks a little
-- different at each place, as in a real screenshot.
local function paint_glyph(pt, glyph, x, y, f, r, g, b, br, bg, bb)
    local function cov(row, gx)
        if gx < 0 or gx > GW then
            return 0
        end
        local here = gx < GW and glyph[row + gx] or 0
        local left = gx > 0 and glyph[row + gx - 1] or 0
        return here * (1 - f) + left * f
    end
    for gy = 0, GH - 1 do
        local row = gy * GW
        for gx = 0, GW do
            local c = cov(row, gx)
            local l = cov(row, gx - 1)
            local rr = cov(row, gx + 1)
            if c > 0 or l > 0 or rr > 0 then
                local cr = (l + 2 * c) / 3 / 255
                local cg = c / 255
                local cb = (2 * c + rr) / 3 / 255
                pt.set(x + gx, y + gy, floor(br + (r - br) * cr), floor(bg + (g - bg) * cg), floor(bb + (b - bb) * cb))
            end
        end
    end
end

local CODE_COLOURS = {
    { 0x24, 0x29, 0x2e }, { 0x24, 0x29, 0x2e }, { 0x24, 0x29, 0x2e }, { 0x05, 0x50, 0xae },
    { 0x82, 0x50, 0xdf }, { 0x11, 0x63, 0x29 }, { 0x95, 0x38, 0x00 }, { 0xcf, 0x22, 0x2e },
}

-- Rows of code like text in the rect, on a background colour.
local function paint_text(pt, glyphs, rnd, x0, y0, w, h, line_h, bg, colours)
    local rows = floor(h / line_h)
    for row = 0, rows - 1 do
        local y = y0 + row * line_h + floor((line_h - GH) / 2)
        local x = x0 + floor(rnd() * 5) * 2 * (GW + 1)
        local stop = x0 + floor(w * (0.45 + 0.55 * rnd()))
        while x < stop do
            local col = colours[floor(rnd() * #colours) + 1]
            local len = 2 + floor(rnd() * 9)
            for __ = 1, len do
                if x + GW + 1 > x0 + w then
                    break
                end
                paint_glyph(pt, glyphs[floor(rnd() * #glyphs) + 1], x, y, rnd(), col[1], col[2], col[3], bg[1], bg[2],
                    bg[3])
                x = x + GW + 1
            end
            x = x + GW + 1
        end
    end
end

-- (a) A screenshot of a text editor, the typical picture: white, a grey
-- gutter with line numbers, dense rows of code coloured by syntax, the
-- line of the cursor tinted, and wavy underlines under a few words.
local function make_text(w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB24)
    local pt = painter(bb)
    local rnd = generator(11)
    local glyphs = make_glyphs(rnd)
    pt.rect(0, 0, w, h, 255, 255, 255)
    local line_h = 18
    pt.rect(0, 3 * line_h, w, line_h, 0xff, 0xf8, 0xc5)
    pt.rect(0, 0, 56, h, 0xf6, 0xf8, 0xfa)
    for row = 0, floor(h / line_h) - 1 do
        local y = row * line_h + 4
        for k = 0, 1 + row % 2 do
            paint_glyph(pt, glyphs[(row * 3 + k) % #glyphs + 1], 12 + k * (GW + 1), y, 0, 0x6e, 0x77, 0x81, 0xf6, 0xf8,
                0xfa)
        end
    end
    paint_text(pt, glyphs, rnd, 70, 0, w - 80, h, line_h, { 255, 255, 255 }, CODE_COLOURS)
    for k = 1, 4 do
        local x = 80 + floor(rnd() * (w - 300))
        local y = (1 + floor(rnd() * (floor(h / line_h) - 1))) * line_h - 3
        local colour = k % 2 == 0 and { 0xcf, 0x22, 0x2e } or { 0xbf, 0x87, 0x00 }
        for i = 0, 120 do
            local dy = (floor(i / 3) % 2 == 0) and 0 or 1
            pt.set(x + i, y + dy, colour[1], colour[2], colour[3])
            pt.set(x + i, y + dy + 1, colour[1], colour[2], colour[3])
        end
    end
    return bb
end

-- (b) A large Mac screen capture: a wallpaper with a soft gradient, the
-- menu bar, three windows with title bars, toolbars, a sidebar and rows
-- of text (one dark code window), and the dock.
local function make_mac(w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB24)
    local pt = painter(bb)
    local rnd = generator(23)
    local glyphs = make_glyphs(rnd)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local t = (x / w + y / h) / 2
            local n = floor(rnd() * 4)
            pt.set(x, y, floor(40 + 90 * t) + n, floor(70 + 60 * t) + n, floor(140 - 40 * t) + n)
        end
    end
    pt.rect(0, 0, w, 48, 0xec, 0xec, 0xec)
    paint_text(pt, glyphs, rnd, 80, 10, 900, 30, 30, { 0xec, 0xec, 0xec }, { { 0x20, 0x20, 0x20 } })
    local windows = {
        { 120, 140, 1300, 900, false }, { 900, 420, 1400, 1000, true }, { 300, 700, 900, 700, false },
    }
    for i, win in ipairs(windows) do
        local x, y, ww, wh, dark = win[1], win[2], win[3], win[4], win[5]
        pt.rect(x + 12, y + 16, ww, wh, 0x30, 0x30, 0x40)
        local bg = dark and { 0x1e, 0x1e, 0x1e } or { 0xff, 0xff, 0xff }
        pt.rect(x, y, ww, wh, bg[1], bg[2], bg[3])
        pt.rect(x, y, ww, 56, 0xe8, 0xe8, 0xe8)
        for k, c in ipairs({ { 0xff, 0x5f, 0x57 }, { 0xfe, 0xbc, 0x2e }, { 0x28, 0xc8, 0x40 } }) do
            pt.rect(x + 20 + (k - 1) * 34, y + 18, 22, 22, c[1], c[2], c[3])
        end
        pt.rect(x, y + 56, ww, 52, 0xf2, 0xf2, 0xf2)
        for k = 0, 7 do
            pt.rect(x + 24 + k * 70, y + 66, 44, 32, 0xd8, 0xd8, 0xd8)
        end
        local left = x
        if i == 1 then
            pt.rect(x, y + 108, 300, wh - 108, 0xf0, 0xf0, 0xf5)
            paint_text(pt, glyphs, rnd, x + 20, y + 130, 260, wh - 150, 36, { 0xf0, 0xf0, 0xf5 }, { { 0x40, 0x40, 0x40 } })
            left = x + 300
        end
        local colours = dark and { { 0xd4, 0xd4, 0xd4 }, { 0x56, 0x9c, 0xd6 }, { 0xc5, 0x86, 0xc0 }, { 0x6a, 0x99, 0x55 },
            { 0xce, 0x91, 0x78 } } or CODE_COLOURS
        paint_text(pt, glyphs, rnd, left + 30, y + 130, x + ww - left - 60, wh - 160, 24, bg, colours)
    end
    local dock_w = 1100
    local dx, dy = floor((w - dock_w) / 2), h - 130
    pt.rect(dx, dy, dock_w, 110, 0xdd, 0xdd, 0xe8)
    for k = 0, 11 do
        local r, g, b = floor(rnd() * 200) + 30, floor(rnd() * 200) + 30, floor(rnd() * 200) + 30
        for yy = 0, 79 do
            local f = 1 - yy / 160
            pt.rect(dx + 24 + k * 88, dy + 15 + yy, 80, 1, floor(r * f), floor(g * f), floor(b * f))
        end
    end
    return bb
end

-- (c) A photo like picture: smooth colour fields with grain in every
-- pixel, the hardest case for PNG.
local function make_photo(w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB24)
    local pt = painter(bb)
    local rnd = generator(37)
    local sin = math.sin
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local a = sin(x / 97) + sin(y / 61) + sin((x + y) / 151)
            local b = sin(x / 43 - y / 79)
            local n = rnd() * 48 - 24
            pt.set(x, y, max(0, min(255, floor(128 + 40 * a + n))), max(0, min(255, floor(110 + 50 * b + n))),
                max(0, min(255, floor(90 + 30 * (a - b) + n))))
        end
    end
    return bb
end

-- (d) A Mac window capture: a window with rounded corners and its soft
-- shadow on a see-through background, as macOS saves one window (PNG with
-- alpha, decoded into a 32 bit buffer and blended onto white).
local function make_alpha(w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
    local pt = painter(bb)
    local rnd = generator(41)
    local glyphs = make_glyphs(rnd)
    local m = floor(min(w, h) * 0.05)
    local x1, y1, x2, y2 = m, floor(m * 0.7), w - m, h - floor(m * 1.3)
    local drop = floor(m * 0.3)
    local sqrt = math.sqrt
    -- The shadow, darkest under the window and fading out over m pixels.
    for y = 0, h - 1 do
        local dy = max(y1 + drop - y, 0, y - (y2 + drop))
        for x = 0, w - 1 do
            local dx = max(x1 - x, 0, x - x2)
            local d = sqrt(dx * dx + dy * dy)
            pt.set(x, y, 0, 0, 0, d < m and floor(110 * (1 - d / m) ^ 2) or 0)
        end
    end
    -- The window: title bar, sidebar and text.
    pt.rect(x1, y1, x2 - x1, y2 - y1, 0xff, 0xff, 0xff)
    pt.rect(x1, y1, x2 - x1, 56, 0xe8, 0xe8, 0xe8)
    for k, c in ipairs({ { 0xff, 0x5f, 0x57 }, { 0xfe, 0xbc, 0x2e }, { 0x28, 0xc8, 0x40 } }) do
        pt.rect(x1 + 20 + (k - 1) * 34, y1 + 18, 22, 22, c[1], c[2], c[3])
    end
    pt.rect(x1, y1 + 56, 260, y2 - y1 - 56, 0xf0, 0xf0, 0xf5)
    paint_text(pt, glyphs, rnd, x1 + 20, y1 + 80, 220, y2 - y1 - 100, 36, { 0xf0, 0xf0, 0xf5 }, { { 0x40, 0x40, 0x40 } })
    paint_text(pt, glyphs, rnd, x1 + 290, y1 + 80, x2 - x1 - 320, y2 - y1 - 100, 22, { 0xff, 0xff, 0xff }, CODE_COLOURS)
    -- Rounded corners: outside the radius the shadow shows through.
    local r = 20
    for __, c in ipairs({ { x1, y1, 1, 1 }, { x2 - 1, y1, -1, 1 }, { x1, y2 - 1, 1, -1 }, { x2 - 1, y2 - 1, -1, -1 } }) do
        for i = 0, r - 1 do
            for j = 0, r - 1 do
                local ddx, ddy = r - i - 0.5, r - j - 0.5
                if ddx * ddx + ddy * ddy > r * r then
                    pt.set(c[1] + c[3] * i, c[2] + c[4] * j, 0, 0, 0, 110)
                end
            end
        end
    end
    return bb
end

-- Writes a buffer as PNG with KOReader's encoder and reads the bytes back.
local function encode_png(bb, dir)
    local path = dir .. "/.encoded.png"
    local ok, written, err = pcall(bb.writePNG, bb, path)
    local data = ok and written and read_all(path)
    os.remove(path)
    if not data then
        error("PNG encoding failed: " .. tostring(ok and err or written), 0)
    end
    return data
end

-- JPEG quality of the made up photo, as a phone or a Mac saves one.
PictureBenchUI.JPEG_QUALITY = 85

-- Writes a buffer as JPEG with KOReader's encoder (TurboJPEG) and reads
-- the bytes back.
local function encode_jpeg(bb, dir)
    local path = dir .. "/.encoded.jpg"
    local ok, err = pcall(bb.writeJPG, bb, path, PictureBenchUI.JPEG_QUALITY)
    local data = ok and read_all(path)
    os.remove(path)
    if not data or #data == 0 then
        error("JPEG encoding failed: " .. tostring(ok and "no file written" or err), 0)
    end
    return data
end

-- The made up pictures. A costs_only one is only decoded and scaled in the
-- Pictures part (the larger capture of a 16 inch MacBook Pro's screen).
PictureBenchUI.MAKERS = {
    { kind = "text", w = 1280, h = 326, make = make_text },
    { kind = "mac", w = 2560, h = 1600, make = make_mac },
    { kind = "mac_large", w = 3456, h = 2234, make = make_mac, costs_only = true },
    { kind = "photo", w = 1600, h = 1200, make = make_photo },
    { kind = "alpha", w = 1600, h = 1100, make = make_alpha },
    { kind = "jpeg", w = 1600, h = 1200, make = make_photo, jpeg = true },
}

local function bb_type_name(t)
    for k, v in pairs(Blitbuffer) do
        if type(k) == "string" and k:sub(1, 5) == "TYPE_" and v == t then
            return k:sub(6)
        end
    end
    return tostring(t)
end

-- The pictures: the made up ones, then the owner's.
local function make_pictures(say, work)
    local list, notes = {}, {}
    for __, m in ipairs(PictureBenchUI.MAKERS) do
        local label = PictureBench.KIND_LABELS[m.kind] .. " (synthetic)"
        say(_("Making the pictures:") .. " " .. label)
        local ok, err = pcall(function()
            local t0 = clock()
            local bb = m.make(m.w, m.h)
            local t1 = clock()
            local ok2, data = pcall(m.jpeg and encode_jpeg or encode_png, bb, work)
            local t2 = clock()
            bb:free()
            if not ok2 then
                error(data, 0)
            end
            local mime, __, w, h = ImageFiles.check(data)
            list[#list + 1] = { label = label, kind = m.kind, w = w or m.w, h = h or m.h,
                mime = mime or (m.jpeg and ImageFiles.JPEG or ImageFiles.PNG), bytes = data,
                gen_ms = (t1 - t0) * 1000, encode_ms = (t2 - t1) * 1000, costs_only = m.costs_only }
        end)
        if not ok then
            list[#list + 1] = { label = label, kind = m.kind, error = "error: " .. tostring(err) }
        end
        collectgarbage()
    end
    local folder = PictureBenchUI.folder()
    local names = {}
    for __, name in ipairs(list_dir(folder)) do
        local ext = name:lower():match("%.(%a+)$")
        if ext == "png" or ext == "jpg" or ext == "jpeg" then
            names[#names + 1] = name
        end
    end
    if #names == 0 then
        notes[#notes + 1] = "your pictures: none in " .. folder
        return { list = list, notes = notes }
    end
    notes[#notes + 1] = string.format("your pictures: %d PNG or JPEG files in %s", #names, folder)
    local total, taken = 0, 0
    for i, name in ipairs(names) do
        local label = string.format("%s %d", PictureBench.KIND_LABELS.folder, i)
        if taken >= PictureBenchUI.MAX_FOLDER then
            notes[#notes + 1] = string.format("%s and the rest: left out, at most %d are used", label,
                PictureBenchUI.MAX_FOLDER)
            break
        end
        say(_("Reading your pictures:") .. " " .. label)
        local t0 = clock()
        local data = read_all(folder .. "/" .. name)
        local t1 = clock()
        local mime, why, w, h
        if data then
            mime, why, w, h = ImageFiles.check(data)
        else
            why = "could not be read"
        end
        if not mime then
            list[#list + 1] = { label = label, kind = "folder", error = tostring(why) }
        elseif total + #data > PictureBenchUI.MAX_FOLDER_BYTES then
            list[#list + 1] = { label = label, kind = "folder",
                error = string.format("left out, your pictures may take at most %d MB together",
                    PictureBenchUI.MAX_FOLDER_BYTES / 1048576) }
        else
            total = total + #data
            taken = taken + 1
            list[#list + 1] = { label = label, kind = "folder", w = w, h = h, mime = mime, bytes = data,
                gen_ms = 0, encode_ms = 0, read_ms = (t1 - t0) * 1000 }
        end
    end
    return { list = list, notes = notes }
end

-- The picture decoded three times and scaled for each box, outside any
-- note.
local function picture_costs(picture, boxes, sw, sh)
    local images = Images.new{ screen_w = sw, screen_h = sh }
    local out = { decode = {}, copies = {} }
    local src
    local ok, err = pcall(function()
        for i = 1, PictureBench.DECODES do
            local t = clock()
            local bb = images.decode(picture.bytes)
            out.decode[i] = (clock() - t) * 1000
            if not bb then
                error("the picture did not decode", 0)
            end
            if i < PictureBench.DECODES then
                bb:free()
            else
                src = bb
            end
        end
        out.decoded_type = bb_type_name(src:getType())
        out.decoded_bytes = src:getWidth() * src:getHeight() * max(1, (src.getBpp and src:getBpp() or 32) / 8)
        for i, b in ipairs(boxes) do
            local w, h = b[1], b[2]
            local pw, ph, part = w, h, false
            if w * h > sw * sh then
                pw, ph, part = min(w, sw), min(h, sh), true
            end
            local el = { id = "cost" .. i, fileId = "cost" }
            local t = clock()
            local copy = images:make_copy(el, src, w, h, 0, 0, pw, ph, Screen.bb:getType())
            local dt = (clock() - t) * 1000
            out.copies[i] = { label = b[3], w = w, h = h, ms = dt, bytes = copy and copy.bytes, part = part }
            images:drop_copy(el.id)
        end
    end)
    if src then
        src:free()
    end
    images:free()
    collectgarbage()
    if not ok then
        error(err, 0)
    end
    return out
end

-- Sessions: one open canvas each.

local Session = {}
Session.__index = Session

function Session.new(run, ui, store, note)
    local self = setmetatable({ run = run, ui = ui, store = store, id = note.id, updates = {}, contact = 900,
        peak_decoded = 0, peak_copies = 0 }, Session)
    local settings = run.settings
    local canvas = SpeedTestUI.new_canvas(run, note, { pan_lock = false }, store)
    self.canvas = canvas
    -- The clean refresh comes this long after the last change.
    self.quiet = (tonumber(settings:get("cleanup_delay_ms")) or 600) / 1000 + PictureBenchUI.QUIET
    self:instrument()
    return self
end

-- Feeds the canvas's frames, display updates, renders and store writes to
-- this session.
function Session:instrument()
    local c = self.canvas
    local perf = Perf.new{ clock = function() return clock() * 1000000 end }
    self.rec = perf:record()
    local mark = meter_snapshot()
    perf.on_frame = function(entry)
        local d = meter_since(mark)
        mark = meter_snapshot()
        entry.outlines = d.outlines
        entry.draws = d.draws
        entry.estimate = c.pacer and c.pacer.estimate
        -- What the painter's stretching did in this frame (images.lua).
        local images = c.images
        local lf = images and images.last_frame
        if lf then
            entry.stretched, entry.stretch_ms, entry.stretch_off = lf.stretched, lf.ms, lf.off
            images.last_frame = nil
        end
        local st = images and images.stretching
        entry.stretch_budget = st and st.budget
        self:note_peaks()
    end
    c.perf = perf
    local updates = self.updates
    local function record(kind, x, y, w, h)
        updates[#updates + 1] = { t = clock(), tc = canvas_now(), kind = kind,
            full = (w or 0) >= c.sw and (h or 0) >= c.sh, marker = Screen.marker }
    end
    c.note_sent = function(canvas, kind, x, y, w, h)
        local now = Canvas.note_sent(canvas, kind, x, y, w, h)
        record(kind, x, y, w, h)
        return now
    end
    c.paintTo = function(canvas, bb, x, y)
        Canvas.paintTo(canvas, bb, x, y)
        record("koreader", 0, 0, c.sw, c.sh)
    end
    c.render = function(canvas, ...)
        local t = clock()
        local colored = Canvas.render(canvas, ...)
        meter.render = meter.render + (clock() - t) * 1000
        return colored
    end
    local store = self.store
    if not rawget(store, "write_file") then
        store.write_file = function(s, ...)
            local t = clock()
            local a, b, d = Store.write_file(s, ...)
            meter.write = meter.write + (clock() - t) * 1000
            return a, b, d
        end
    end
end

-- KOReader refreshes the screen after painting the canvas: the time of
-- the refresh and its marker replace those of the paint.
function Session:after_paint()
    local last = self.updates[#self.updates]
    if last and last.kind == "koreader" and not last.refreshed then
        last.refreshed = true
        last.t = clock()
        last.marker = Screen.marker
    end
end

function Session:note_peaks()
    local images = self.canvas.images
    if images then
        self.peak_decoded = max(self.peak_decoded, images.decoded_bytes)
        self.peak_copies = max(self.peak_copies, images.copy_bytes)
    end
end

function Session:show()
    current = self
    self.run.phase_canvas = self.canvas
    if PictureBenchUI.on_session then
        PictureBenchUI.on_session("open", self)
    end
    UIManager:show(self.canvas, "full")
end

-- True while the canvas still has something to send or a gesture runs.
function Session:busy()
    local c = self.canvas
    local g, r = c.gesture, c.refresh
    return c.pen.down or g.frame_due or g.rough or g.pan_start ~= nil or g.zoom_start ~= nil or r.show
        or (r.waiting and r.waiting.count > 0) or (r.cw or 0) > 0
end

-- Waits until the screen settles after an action that started at `t0`
-- (clock) with the updates from index `from` on. On the device it waits
-- for the panel to finish each new update as it goes out. Returns a lift
-- record without redraw and counts.
function Session:wait_final(t0, from)
    local ui, c = self.ui, self.canvas
    local hw = PictureBenchUI.measure_panel and c.hwtcon or nil
    local start = canvas_now()
    local updates = self.updates
    while true do
        ui.sleep(PictureBenchUI.POLL)
        local last = #updates >= from and updates[#updates] or nil
        if hw and last and last.marker and not last.done then
            if hw:wait_complete(last.marker) then
                last.done = clock()
            end
        end
        local idle = canvas_now() - (last and last.tc or start)
        if (idle >= self.quiet and not self:busy()) or canvas_now() - start > PictureBenchUI.MAX_WAIT then
            break
        end
    end
    self:note_peaks()
    local out = {}
    for i = from, #updates do
        local u = updates[i]
        if u.full and not out.shown then
            out.shown = (u.t - t0) * 1000
        end
    end
    local last = #updates >= from and updates[#updates] or nil
    if last then
        out.last, out.last_kind = (last.t - t0) * 1000, last.kind
        out.panel = last.done and (last.done - t0) * 1000 or nil
        if not out.panel and PictureBenchUI.panel_done then
            local done = PictureBenchUI.panel_done(t0)
            out.panel = done and (done - t0) * 1000 or nil
        end
    end
    return out
end

local function merge(into, d)
    into.decodes, into.decode = d.decodes, d.decode
    into.scales, into.scale = d.scales, d.scale
    return into
end

-- Settles the screen before an action, so each starts from a still
-- screen.
function Session:settle()
    self:wait_final(clock(), #self.updates + 1)
end

function Session:add(picture, box)
    self:settle()
    local c = self.canvas
    local from = #self.updates + 1
    local m = meter_snapshot()
    local t0 = clock()
    local el, err = c:add_image(picture.bytes, { box = box })
    local t1 = clock()
    local d = meter_since(m)
    if not el then
        error("add_image: " .. tostring(err), 0)
    end
    local out = self:wait_final(t0, from)
    out.ms = (t1 - t0) * 1000
    out.write = d.write
    merge(out, d)
    out.paint = max(0, d.render - d.decode - d.scale)
    out.el_id = el.id
    return out
end

-- A gesture: `drive(step)` is called every input interval with the share
-- of the gesture done, 0 to 1, and `lift()` ends it. It starts from a
-- still screen and waits for the screen to settle after the lift, unless
-- opts.settle or opts.wait is false.
function Session:gesture(seconds, begin, drive, lift, opts)
    opts = opts or {}
    if opts.settle ~= false then
        self:settle()
    end
    local ui, c = self.ui, self.canvas
    local frames = self.rec.frames
    local first = #frames + 1
    local images = c.images
    local ev_d, ev_c = images.evicted_decoded, images.evicted_copies
    local m = meter_snapshot()
    begin()
    local tc0 = canvas_now()
    local t0 = clock()
    local moves = 0
    while true do
        ui.sleep(PictureBenchUI.INPUT_INTERVAL)
        local share = min(1, (canvas_now() - tc0) / seconds)
        drive(share)
        moves = moves + 1
        if share >= 1 then
            break
        end
    end
    local out = { moves = moves, seconds = clock() - t0, t0 = t0 }
    out.during = merge({ evicted_decoded = images.evicted_decoded - ev_d,
        evicted_copies = images.evicted_copies - ev_c }, meter_since(m))
    local from = #self.updates + 1
    local lm = meter_snapshot()
    ev_d, ev_c = images.evicted_decoded, images.evicted_copies
    local tl = clock()
    lift()
    local redraw = (clock() - tl) * 1000
    local lifted = merge(opts.wait == false and {} or self:wait_final(tl, from), meter_since(lm))
    lifted.redraw = redraw
    lifted.evicted_decoded = images.evicted_decoded - ev_d
    lifted.evicted_copies = images.evicted_copies - ev_c
    lifted.at, lifted.from = tl, from
    out.lift = lifted
    out.frames = {}
    for i = first, #frames do
        out.frames[#out.frames + 1] = frames[i]
    end
    if out.frames[1] then
        out.first_frame = out.frames[1][2] / 1000 - t0 * 1000
    end
    return out
end

function Session:pan(dy, seconds, opts)
    local c = self.canvas
    return self:gesture(seconds,
        function() c:onTouch() end,
        function(share)
            local y = floor(dy * share + 0.5)
            c:onPan(nil, { ges = "pan", relative = { x = 0, y = y }, pos = { x = floor(c.sw / 2), y = floor(c.sh / 2) + y } })
        end,
        function() c:onPanRelease() end, opts)
end

-- Two pans back to back: by dy, then back as soon as the full screen
-- update that follows the first one's lift went out (BACK_TO_BACK seconds
-- later), while the panel still runs it. Returns the second pan's record
-- with gap (ms from the first lift to the second touch) and after = {
-- kind, ago (ms from that update to the touch) }, nil when none came
-- within MAX_WAIT.
function Session:pan_pair(dy, seconds)
    local first = self:pan(dy, seconds, { wait = false })
    local updates, from = self.updates, first.lift.from
    local start = canvas_now()
    local sent
    while not sent and canvas_now() - start < PictureBenchUI.MAX_WAIT do
        for i = from, #updates do
            if updates[i].full then
                sent = updates[i]
                break
            end
        end
        if not sent then
            self.ui.sleep(PictureBenchUI.POLL)
        end
    end
    self.ui.sleep(PictureBenchUI.BACK_TO_BACK)
    local second = self:pan(-dy, seconds, { settle = false })
    second.gap = (second.t0 - first.lift.at) * 1000
    second.after = sent and { kind = sent.kind, ago = (second.t0 - sent.t) * 1000 } or nil
    return second
end

-- A screen rect of w by h pixels inside the drawable area where neither a
-- picture nor coloured ink lies, with ALIGN pixels around it (the clean
-- refresh of ink covers its rects aligned to 16 pixels), or nil.
function Session:clear_spot(w, h)
    local c = self.canvas
    local pad = 16 + c.renderer:widest(c.view.scale)
    local left = max(c:drawable_left(), 0) + 100
    local top = max(c:drawable_top(), 160) + 40
    for y = top, c.sh - h - 40, 40 do
        for x = left, c.sw - w - 40, 40 do
            local px, py, pw, ph = x - pad, y - pad, w + 2 * pad, h + 2 * pad
            local clear = true
            -- Pictures count as colour (Style.has_color).
            for _, el in ipairs(c.note:elements_in_box(c.view:screen_rect_to_box(px, py, pw, ph))) do
                if el.type == "image" or Style.has_color(el) then
                    clear = false
                    break
                end
            end
            if clear then
                return x, y
            end
        end
    end
    return nil
end

-- Black ink where no picture and no coloured ink lies, then a pan by dy
-- started as soon as the ink's clean refresh went out (BACK_TO_BACK
-- later), while the panel still runs it, then a settled pan back. Returns
-- the first pan's record with clean = { kind, at (ms from the pen lift
-- until it went out) } or nil when none came, gap (ms from the pen lift to
-- the touch) and after = { kind, ago } as pan_pair gives; or nil and why.
function Session:ink_pair(dy, seconds)
    self:settle()
    local c = self.canvas
    local w, h = 240, 80
    local x, y = self:clear_spot(w, h)
    if not x then
        return nil, "no spot without pictures and coloured ink on the screen"
    end
    local points = {}
    for i = 0, 24 do
        points[#points + 1] = { x + floor(w * i / 24), y + (i % 2 == 0 and 0 or h) }
    end
    local ui, p = self.ui, PictureBenchUI.PRESSURE
    self:pen_sample(points[1][1], points[1][2], p)
    for i = 2, #points do
        ui.sleep(PictureBenchUI.INPUT_INTERVAL)
        self:pen_sample(points[i][1], points[i][2], p)
    end
    ui.sleep(PictureBenchUI.INPUT_INTERVAL)
    local from = #self.updates + 1
    local lifted = clock()
    self:pen_up(points[#points][1], points[#points][2])
    local updates = self.updates
    local start = canvas_now()
    local sent
    while not sent and canvas_now() - start < PictureBenchUI.MAX_WAIT do
        for i = from, #updates do
            local kind = updates[i].kind
            if kind == "clean" or kind == "clean_color" or kind == "gentle" or kind == "koreader" then
                sent = updates[i]
                break
            end
        end
        if not sent then
            ui.sleep(PictureBenchUI.POLL)
        end
    end
    ui.sleep(PictureBenchUI.BACK_TO_BACK)
    local pan = self:pan(dy, seconds, { settle = false })
    pan.clean = sent and { kind = sent.kind, at = (sent.t - lifted) * 1000 } or nil
    pan.gap = (pan.t0 - lifted) * 1000
    pan.after = sent and { kind = sent.kind, ago = (pan.t0 - sent.t) * 1000 } or nil
    self:pan(-dy, seconds)
    return pan
end

function Session:pinch(ratio, seconds)
    local c = self.canvas
    local centre = { x = floor(c.sw / 2), y = floor(c.sh / 2) }
    local start_span = floor(min(c.sw, c.sh) / 4)
    local function ges(share)
        local span = start_span * (1 + (ratio - 1) * share)
        if ratio > 1 then
            return { ges = "outward_pan", pos = centre, end_pos = centre, span = span, start_span = start_span }
        end
        return { ges = "inward_pan", pos = centre, start_pos = centre, span = span, start_span = start_span }
    end
    return self:gesture(seconds,
        function() c:onTouch() end,
        function(share)
            if ratio > 1 then
                c:onZoomMoveOut(nil, ges(share))
            else
                c:onZoomMove(nil, ges(share))
            end
        end,
        function()
            if ratio > 1 then
                c:onSpread(nil, ges(1))
            else
                c:onPinch(nil, ges(1))
            end
        end)
end

-- A side bar button that acts at once, such as the zoom buttons.
function Session:zoom_button(id)
    self:settle()
    local from = #self.updates + 1
    local m = meter_snapshot()
    local t0 = clock()
    self.canvas:on_button(id)
    local redraw = (clock() - t0) * 1000
    local out = merge(self:wait_final(t0, from), meter_since(m))
    out.redraw = redraw
    return out
end

-- Made up pen input.

local function raw_event(input, code, value)
    if not input.eventAdjustHook then
        return
    end
    local now = clock()
    local sec = floor(now)
    input:eventAdjustHook({ type = C.EV_ABS, code = code, value = value,
        time = { sec = sec, usec = floor((now - sec) * 1000000) } })
end

function Session:pen_sample(sx, sy, pressure)
    local input = Device.input
    local slot_index = input.pen_slot or 0
    raw_event(input, C.ABS_MT_SLOT, slot_index)
    raw_event(input, C.ABS_MT_TOOL_TYPE, 1)
    raw_event(input, C.ABS_MT_PRESSURE, pressure)
    local c = self.canvas
    local x, y = PictureBench.touch_point(sx, sy, Screen:getTouchRotation(), c.sw, c.sh)
    local slot = { slot = slot_index, id = pressure > 0 and self.contact or -1, x = x, y = y, tool = 1,
        timev = time.now() }
    if input.stylus_callback then
        input.stylus_callback(input, slot)
    end
end

function Session:pen_up(sx, sy)
    local input = Device.input
    raw_event(input, C.ABS_MT_SLOT, input.pen_slot or 0)
    raw_event(input, C.ABS_MT_TRACKING_ID, -1)
    self:pen_sample(sx, sy, 0)
    self.contact = self.contact + 1
    -- Later raw events of real input go to the slot KOReader is on.
    raw_event(input, C.ABS_MT_SLOT, input.cur_slot or 0)
end

-- A pen stroke through the screen points { { x, y }, ... }, one sample
-- per input interval, and what its lift brought: a lift record with the
-- time of the pen up call as its redraw.
function Session:stroke(points)
    local ui = self.ui
    local p = PictureBenchUI.PRESSURE
    local started = clock()
    self:pen_sample(points[1][1], points[1][2], p)
    for i = 2, #points do
        ui.sleep(PictureBenchUI.INPUT_INTERVAL)
        self:pen_sample(points[i][1], points[i][2], p)
    end
    ui.sleep(PictureBenchUI.INPUT_INTERVAL)
    local last = points[#points]
    local from = #self.updates + 1
    local m = meter_snapshot()
    local tl = clock()
    self:pen_up(last[1], last[2])
    local redraw = (clock() - tl) * 1000
    local lift = merge(self:wait_final(tl, from), meter_since(m))
    lift.redraw = redraw
    -- Where the updates of the lift start, and when the pen went down and
    -- up.
    lift.from, lift.started, lift.lifted = from, started, tl
    return lift
end

-- Points from (x1, y1) to (x2, y2), `n` of them or about `step` pixels
-- apart, without the first.
local function line(points, x1, y1, x2, y2, step, n)
    n = n or max(1, math.ceil(math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2) / step))
    for i = 1, n do
        points[#points + 1] = { floor(x1 + (x2 - x1) * i / n + 0.5), floor(y1 + (y2 - y1) * i / n + 0.5) }
    end
    return points
end

-- The display updates from index `first` to `last`: { n, kinds = { kind
-- = count }, interval = { ms between one and the next, ... } }.
function Session:updates_between(first, last)
    local out = { n = 0, kinds = {}, interval = {} }
    local updates = self.updates
    for i = first, last do
        local u = updates[i]
        out.n = out.n + 1
        out.kinds[u.kind] = (out.kinds[u.kind] or 0) + 1
        if i > first then
            out.interval[#out.interval + 1] = (u.t - updates[i - 1].t) * 1000
        end
    end
    return out
end

-- A pen drag that previews as it goes: preview_drag calls are timed, and
-- the display updates that went out before the pen lifted are counted.
function Session:pen_drag(points)
    local c = self.canvas
    local first = #self.updates + 1
    local previews = {}
    c.preview_drag = function(canvas, ...)
        local t = clock()
        Canvas.preview_drag(canvas, ...)
        previews[#previews + 1] = (clock() - t) * 1000
    end
    local m = meter_snapshot()
    local ok, lift = pcall(self.stroke, self, points)
    c.preview_drag = nil
    if not ok then
        error(lift, 0)
    end
    -- What the lift brought is counted in the lift.
    local d = meter_since(m)
    d.decodes, d.decode = d.decodes - lift.decodes, d.decode - lift.decode
    d.scales, d.scale = d.scales - lift.scales, d.scale - lift.scale
    local updates = self:updates_between(first, lift.from - 1)
    updates.seconds = lift.lifted - lift.started
    return merge({ previews = previews, lift = lift, updates = updates }, d)
end

function Session:move(el_id)
    local c = self.canvas
    c:on_button("home")
    self:settle()
    c:on_button("select")
    local ok, result = pcall(function()
        local el = c.note.by_id[el_id]
        if not el then
            error("the picture is not in the note", 0)
        end
        local x, y, w, h = c.view:box_to_screen_rect(c.note:bbox(el))
        -- A loop around the picture, kept clear of the bars and toggles.
        local margin = 30
        local left = max(c:drawable_left(), 0) + 90
        local top = max(c:drawable_top(), 160) + 8
        local x1, y1 = max(left, floor(x - margin)), max(top, floor(y - margin))
        local x2, y2 = min(c.sw - 8, floor(x + w + margin)), min(c.sh - 8, floor(y + h + margin))
        local loop = { { x1, y1 } }
        line(loop, x1, y1, x2, y1, 16)
        line(loop, x2, y1, x2, y2, 16)
        line(loop, x2, y2, x1, y2, 16)
        line(loop, x1, y2, x1, y1 + 16, 16)
        local lasso = { samples = #loop, lift = self:stroke(loop) }
        local sel = c.selection
        local picked = false
        for __, id in ipairs(sel and sel.ids or {}) do
            if id == el_id then
                picked = true
            end
        end
        if not picked then
            return { selected = false, others = sel and #sel.ids or 0 }
        end
        -- Move: from the middle of the picture down by an eighth of the
        -- screen and a little left.
        local fx, fy, fw, fh = sel:frame(c.view)
        local mx, my = floor(fx + fw / 2), floor(fy + fh / 2)
        local path = { { mx, my } }
        line(path, mx, my, mx - floor(c.sw / 16), my + floor(c.sh / 8), nil, PictureBenchUI.MOVE_SAMPLES)
        local move = self:pen_drag(path)
        -- Resize: the bottom right corner out and down a little.
        local corner
        for __, hd in ipairs(c.selection and c.selection:handles(c.view) or {}) do
            if hd.name == "se" then
                corner = hd
            end
        end
        local resize
        if corner then
            local sx, sy = floor(corner.x), floor(corner.y)
            local ex, ey = min(c.sw - 10, sx + floor(c.sw / 12)), min(c.sh - 10, sy + floor(c.sh / 24))
            local rpath = { { sx, sy } }
            line(rpath, sx, sy, ex, ey, nil, PictureBenchUI.RESIZE_SAMPLES)
            resize = self:pen_drag(rpath)
        end
        return { selected = true, selected_n = #sel.ids, lasso = lasso, move = move, resize = resize }
    end)
    c:on_button("pen")
    if not ok then
        error(result, 0)
    end
    return result
end

function Session:memory()
    local images = self.canvas.images or {}
    self:note_peaks()
    local function count(t)
        local n = 0
        for __ in pairs(t or {}) do
            n = n + 1
        end
        return n
    end
    return { decoded_bytes = images.decoded_bytes, copy_bytes = images.copy_bytes,
        decoded_n = count(images.decoded), copy_n = count(images.copies),
        peak_decoded = self.peak_decoded, peak_copies = self.peak_copies,
        evicted_decoded = images.evicted_decoded, evicted_copies = images.evicted_copies,
        decoded_budget = images.decoded_budget, copy_budget = images.copy_budget }
end

function Session:close()
    local c = self.canvas
    if c.active then
        UIManager:close(c, "full")
    end
    if PictureBenchUI.on_session then
        PictureBenchUI.on_session("close", self)
    end
    SpeedTestUI.free_canvas(c)
    if current == self then
        current = nil
    end
    if self.run.phase_canvas == c then
        self.run.phase_canvas = nil
    end
    self.ui.sleep(0.2)
end

-- sys.

local function new_store(dir)
    util.makePath(dir)
    return Store.new{
        dir = dir,
        list_dir = list_dir,
        make_dir = function(d) util.makePath(d) end,
        clock = function() return floor(time.to_ms(time.realtime())) end,
    }
end

local function extra_facts(run)
    local out = {}
    local function add(label, value)
        out[#out + 1] = { label, value }
    end
    local hw_ok, hw = pcall(Canvas.new_hwtcon)
    add("direct display driver", (hw_ok and hw) and (run.settings:get("koreader_updates")
        and "present, but Screen updates through KOReader is on" or "yes") or "no, updates go through KOReader")
    add("picture caches", string.format("decoded pictures at most %d MB, scaled copies at most %d MB",
        Images.DECODED_BUDGET / 1048576, Images.COPY_BUDGET / 1048576))
    add("picture limits", string.format("%d MB, %d pixels", ImageFiles.MAX_BYTES / 1048576, ImageFiles.MAX_PIXELS))
    local mem = PictureBenchUI.memory()
    add("VmRSS at the start", mem.rss_kb and (mem.rss_kb .. " kB") or "n/a")
    add("VmHWM at the start", mem.hwm_kb and (mem.hwm_kb .. " kB") or "n/a")
    add("your pictures folder", PictureBenchUI.folder())
    add("work folder (deleted at the end)", PictureBenchUI.work_dir())
    return out
end

local function build_sys(run, ui)
    local work = PictureBenchUI.work_dir()
    remove_tree(work)
    local store = new_store(work)
    local sys = { clock = clock, header = PictureBenchUI.header, memory = PictureBenchUI.memory,
        footer = PictureBenchUI.footer }
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    function sys.screen_size()
        return sw, sh
    end
    function sys.facts()
        local list = SpeedTestUI.facts(run)
        for __, f in ipairs(extra_facts(run)) do
            list[#list + 1] = f
        end
        return list
    end
    function sys.pictures(say)
        return make_pictures(say, work)
    end
    function sys.costs(picture, boxes)
        return picture_costs(picture, boxes, sw, sh)
    end
    local count = 0
    function sys.new_note(elements)
        count = count + 1
        local note = Ink.new_note{ id = string.format("picture-test-%d", count), name = "Picture speed test",
            elements = elements }
        local ok, err = store:save(note)
        if not ok then
            return nil, "the note could not be saved: " .. tostring(err)
        end
        local session = Session.new(run, ui, store, note)
        session:show()
        session:settle()
        return session
    end
    function sys.open_note(id)
        collectgarbage()
        local m = meter_snapshot()
        local t0 = clock()
        local note, err = store:load(id)
        local t1 = clock()
        if not note then
            return nil, "the note could not be loaded: " .. tostring(err)
        end
        local session = Session.new(run, ui, store, note)
        local t2 = clock()
        local d = meter_since(m)
        session:show()
        local out = session:wait_final(t0, 1)
        out.load = (t1 - t0) * 1000
        out.init = (t2 - t1) * 1000
        merge(out, d)
        for __, u in ipairs(session.updates) do
            if u.kind == "koreader" then
                out.painted = (u.t - t0) * 1000
                break
            end
        end
        return session, out
    end
    function sys.delete_note(id)
        store:delete(id)
    end
    return sys
end

-- The text of the question before the test starts; %1 is the folder of
-- the owner's pictures.
PictureBenchUI.START_TEXT = [[
The picture speed test measures how fast notes with pictures add, open, pan, zoom and move, and how much memory the pictures take. It runs by itself for about ten minutes, about two more with pictures of your own: do not touch the screen while it runs. A Cancel button shows between the steps.

It works on throwaway notes in a folder of its own, which it deletes at the end, and never touches your notes. PNG and JPEG files you put into %1 are measured too.

The report is saved on the tablet and sent to the paired Mac when Wi-Fi is on.]]

-- opts as for SpeedTestUI.start: shared, hub_target(), reopen(id).
function PictureBenchUI.start(opts)
    SpeedTestUI.start{
        shared = opts.shared,
        hub_target = opts.hub_target,
        reopen = opts.reopen,
        kind = "pictures",
        title = _("Picture speed test"),
        body = function(run, ui)
            if not ui.start(T(PictureBenchUI.START_TEXT, PictureBenchUI.folder()), _("Cancel")) then
                return false
            end
            ui.say(_("Starting."))
            ui.sleep(0.2)
            wrap_painter()
            -- A message shown while a note is open would lie under the
            -- canvas (which is modal) and only make KOReader repaint it:
            -- the steps inside a note are only logged.
            local bench_ui = setmetatable({
                say = function(text)
                    if current then
                        logger.info("kobodraw: picture speed test:", text)
                    else
                        ui.say(text)
                    end
                end,
            }, { __index = ui })
            local report = PictureBench.run(build_sys(run, bench_ui), bench_ui)
            return report:text()
        end,
        after = function()
            current = nil
            unwrap_painter()
            local ok, err = pcall(remove_tree, PictureBenchUI.work_dir())
            if not ok then
                logger.warn("kobodraw: the picture test's folder could not be deleted:", err)
            end
            collectgarbage()
        end,
    }
end

return PictureBenchUI
