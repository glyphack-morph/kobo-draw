--[[
The speed test inside KOReader: builds the `sys` and `ui` that
speedtest.lua's plan talks to, runs the plan as a coroutine on the UI
loop, and then saves the report on the tablet, sends it to the paired Mac
when Wi-Fi is on, and shows it.

What it touches and how it puts it back:

- an open note is closed (and saved) first and opened again at the end;
- the display tests draw straight into the framebuffer under a blank
  full screen widget, and end with a clean full refresh; the driver's log
  level is set back to 0 and its power down delay to what it was;
- CPU tests run a hidden canvas whose display calls are stubbed for the
  length of each test, on a store that writes nothing;
- the input phases open a throwaway note on a settings proxy that never
  writes the real settings;
- standby is held off while the test runs.

The picture speed test (picturebench_ui.lua) runs through the same
runner: SpeedTestUI.start with its own kind, title and body, and uses the
facts, the settings proxy and the throwaway canvases from here.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")
local bit = require("bit")
local ffi = require("ffi")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Canvas = require("kobodraw.canvas_widget")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local Paper = require("kobodraw.paper")
local Raster = require("kobodraw.raster")
local Renderer = require("kobodraw.render")
local Scroll = require("kobodraw.scroll")
local Settings = require("kobodraw.settings")
local SpeedTest = require("kobodraw.speedtest")
local Store = require("kobodraw.store")
local SyncClient = require("kobodraw.sync")
local codec = require("kobodraw.jsoncodec")

local C = ffi.C
local Screen = Device.screen

local SpeedTestUI = {}

-- How long an input phase waits for the first touch, in seconds.
SpeedTestUI.PHASE_TIMEOUT = 40

-- Seconds the run waits after a Start or Skip, after an answer, and after
-- the cover of the display test goes up or comes down, so that KOReader's
-- own painting and refresh are over before the run touches the screen.
SpeedTestUI.START_PAUSE = 0.5
SpeedTestUI.ANSWER_PAUSE = 1
SpeedTestUI.COVER_PAUSE = 1.5

-- The size of the synthetic note of the CPU tests (the desktop tests use
-- a smaller one).
SpeedTestUI.SYNTHETIC = { strokes = 2000, points = 60, shapes = 120 }

-- Seconds on a monotonic clock.
function SpeedTestUI.clock()
    return time.to_s((time.monotonic or time.now)())
end
local clock = SpeedTestUI.clock

local function read_file(path, limit)
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local s = f:read(limit or "*a")
    f:close()
    return s
end

local function trim(s)
    return s and (s:gsub("^%s+", ""):gsub("%s+$", "")) or nil
end

-- Facts.

-- The name of a BlitBuffer type, as "TYPE_BBRGB32".
function SpeedTestUI.bb_type_name(t)
    for k, v in pairs(Blitbuffer) do
        if type(k) == "string" and k:sub(1, 5) == "TYPE_" and v == t then
            return k
        end
    end
    return tostring(t)
end
local bb_type_name = SpeedTestUI.bb_type_name

local function proc_line(path, pattern)
    local text = read_file(path)
    if not text then
        return nil
    end
    for line in text:gmatch("[^\n]+") do
        local v = line:match(pattern)
        if v then
            return trim(v)
        end
    end
    return nil
end

local function facts(ctx)
    local out = {}
    local function add(label, value)
        if value ~= nil and value ~= "" then
            out[#out + 1] = { label, value }
        end
    end
    local ok, Version = pcall(require, "version")
    add("device model", Device.model or "unknown")
    add("KOReader", ok and Version:getCurrentRevision() or "unknown")
    add("screen", string.format("%d x %d px", Screen:getWidth(), Screen:getHeight()))
    add("rotation", Screen:getRotationMode())
    add("framebuffer bits per pixel", Screen.fb_bpp)
    add("framebuffer buffer type", bb_type_name(Screen.bb:getType()))
    add("canvas buffer type", bb_type_name(Screen.bb:getType()) .. " (the same as the framebuffer)")
    add("C blitter", Blitbuffer.getUseCBB and tostring(Blitbuffer:getUseCBB()) or "unknown")
    add("colour screen", Screen.isColorEnabled and tostring(Screen:isColorEnabled()) or "no")
    add("MTK display driver", ctx.hwtcon and "yes, direct access" or "no")
    add("LuaJIT", jit.version .. ", " .. jit.arch .. (ffi.abi("32bit") and ", 32 bit" or ", 64 bit"))
    add("jit.status()", table.concat({ tostring(select(1, jit.status())), select(2, jit.status()) }, " "))
    add("JSON backend", codec.backend)
    add("safe painting", Raster.safe and "on" or "off")
    add("CPU", proc_line("/proc/cpuinfo", "^Hardware%s*:(.*)") or proc_line("/proc/cpuinfo", "^model name%s*:(.*)"))
    local cores = 0
    for line in (read_file("/proc/cpuinfo") or ""):gmatch("[^\n]+") do
        if line:match("^processor%s*:") then
            cores = cores + 1
        end
    end
    add("CPU cores", cores > 0 and cores or nil)
    local cpufreq = "/sys/devices/system/cpu/cpu0/cpufreq/"
    local cur = tonumber(trim(read_file(cpufreq .. "scaling_cur_freq")))
    local maxf = tonumber(trim(read_file(cpufreq .. "scaling_max_freq")))
    add("CPU clock now / max", cur and string.format("%d / %s MHz", cur / 1000, maxf and (maxf / 1000) or "?"))
    add("CPU governor", trim(read_file(cpufreq .. "scaling_governor")))
    add("memory total", proc_line("/proc/meminfo", "^MemTotal:(.*)"))
    add("memory available", proc_line("/proc/meminfo", "^MemAvailable:(.*)"))
    add("Lua heap", string.format("%.0f KB", collectgarbage("count")))
    add("display waveform version", trim(read_file("/proc/hwtcon/waveform_version", 200)))
    add("display temperature", trim(read_file("/proc/hwtcon/temp", 50)))
    if ctx.hwtcon then
        add("display power down delay", (ctx.hw.get_delay() or "unknown") .. " ms")
    end
    local settings = ctx.settings
    local keys = {}
    for k in pairs(Settings.DEFAULTS) do
        if not Settings.PRIVATE[k] then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local v = settings:get(k)
        add("setting " .. k, type(v) == "table" and "(table)" or tostring(v))
    end
    return out
end

SpeedTestUI.facts = facts

-- Settings seen by the canvases the test opens: the real ones, with a few
-- overridden, and writes kept here.
local function settings_proxy(real, overrides)
    local own = {}
    for k, v in pairs(overrides or {}) do
        own[k] = v
    end
    return {
        get = function(_, key)
            if own[key] ~= nil then
                return own[key]
            end
            return real:get(key)
        end,
        set = function(_, key, value)
            own[key] = value
        end,
        paired_macs = function() return real:paired_macs() end,
    }
end

SpeedTestUI.settings_proxy = settings_proxy

-- A store that keeps nothing.
local function null_store()
    return {
        dir = DataStorage:getDataDir() .. "/kobodraw",
        save = function() return true end,
        file_path = function() return nil end,
        has_file = function() return false end,
        read_file = function() return nil end,
        write_file = function() return false, "the speed test keeps no files" end,
        missing_files = function() return {} end,
    }
end

-- The canvases of the test turn the screen the way it is now, so opening
-- them never turns it.
local function canvas_overrides(extra)
    local o = { landscape = Screen:getWidth() > Screen:getHeight(), pen_diagnostics = false }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return o
end

-- A canvas for a throwaway note, on a store that keeps nothing unless
-- `store` is given, never syncing, with the settings of `ctx` seen through
-- a proxy that never writes them.
local function new_canvas(ctx, note, extra, store)
    note.view = note.view or Geometry.Viewport.new(0, 0, 1)
    return Canvas:new{
        note = note,
        store = store or null_store(),
        sync = nil,
        settings = settings_proxy(ctx.settings, canvas_overrides(extra)),
        on_exit = nil,
    }
end

local function free_canvas(c)
    for k, v in pairs(c) do
        if type(k) == "string" and k:sub(-3) == "_fn" and type(v) == "function" then
            UIManager:unschedule(v)
        end
    end
    if c.autosaver then
        UIManager:unschedule(c.autosaver.task)
    end
    if c.free_pictures then
        c:free_pictures()
    end
    if c.canvas_bb then
        c.canvas_bb:free()
        c.canvas_bb = nil
    end
end

SpeedTestUI.new_canvas = new_canvas
SpeedTestUI.free_canvas = free_canvas

-- Display calls stubbed while a CPU test runs, so it measures the work
-- and not the panel; put back by unstub.
local STUBBED = { "refreshFast", "refreshUI", "refreshA2", "refreshPartial", "refreshFull", "refreshFlashUI",
    "refreshFlashPartial", "refreshNoMergeUI", "refreshNoMergePartial" }

local function stub_display()
    local saved = { setDirty = rawget(UIManager, "setDirty") }
    for _, name in ipairs(STUBBED) do
        saved[name] = rawget(Screen, name)
        Screen[name] = function() end
    end
    UIManager.setDirty = function() end
    return saved
end

local function unstub_display(saved)
    for _, name in ipairs(STUBBED) do
        Screen[name] = saved[name]
    end
    UIManager.setDirty = saved.setDirty
end

-- CPU tests.

-- A handwriting like path in screen points.
local function path_point(k, sw, sh)
    local t = k * 0.07
    local lines = math.max(1, math.floor((sh - 400) / 90))
    local line = math.floor(k / 900) % lines
    local x = 120 + (k % 900) * (sw - 300) / 900 + 18 * math.cos(t * 3.1)
    local y = 260 + line * 90 + 22 * math.sin(t * 2.3)
    return math.floor(x), math.floor(y)
end

local function cpu_tests(ctx)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local bb_type = Screen.bb:getType()
    local settings = ctx.settings
    local renderer = Renderer.new{ width_multiplier = settings:get("width_multiplier"),
        pen_multiplier = settings:get("pen_multiplier") }
    local synthetic
    local function note()
        if not synthetic then
            local size = SpeedTestUI.SYNTHETIC
            synthetic = Ink.new_note{ id = "speedtest", elements = SpeedTest.synthetic_elements{ w = sw, h = sh,
                strokes = size.strokes, points = size.points, shapes = size.shapes } }
        end
        return synthetic
    end
    local scratch
    local function new_scratch()
        scratch = Blitbuffer.new(sw, sh, bb_type)
        scratch:fill(Blitbuffer.COLOR_WHITE)
    end
    local function free_scratch()
        if scratch then
            scratch:free()
            scratch = nil
        end
    end
    local size = SpeedTestUI.SYNTHETIC
    local dense = string.format("synthetic note: %d pen strokes of %d points and %d shapes over three screens",
        size.strokes, size.points, size.shapes)
    local tests = {}
    local function add(t)
        tests[#tests + 1] = t
    end
    local function render(label, view, n, rough)
        add{
            label = label, what = dense, n = n, unit = "ms per frame",
            setup = function() note() new_scratch() end,
            run = function()
                renderer.rough = rough or false
                renderer:draw(scratch, synthetic, view, 0, 0, sw, sh)
                renderer.rough = false
            end,
            teardown = free_scratch,
        }
    end
    render("full screen render, zoom 1", Geometry.Viewport.new(0, sh, 1), 5)
    render("full screen render, zoom 1, rough (first drag frame)", Geometry.Viewport.new(0, sh, 1), 5, true)
    render("full screen render, zoom 0.33 (whole note)", Geometry.Viewport.new(-1000, 0, 0.33), 3)
    render("full screen render, zoom 2", Geometry.Viewport.new(0, sh, 2), 5)
    render("full screen render, zoom 4", Geometry.Viewport.new(300, sh + 400, 4), 5)
    if ctx.open_id then
        local open
        add{
            label = "full screen render of the open note, at its view",
            unit = "ms per frame", n = 5,
            setup = function()
                open = ctx.store:load(ctx.open_id)
                if not open then
                    error("the note could not be loaded")
                end
                renderer.paper = Paper.new(renderer, Paper.of(open))
                open.measure_text = function(el) return renderer:measure_text(el) end
                new_scratch()
            end,
            run = function() renderer:draw(scratch, open, open.view, 0, 0, sw, sh) end,
            teardown = function()
                renderer.paper = nil
                free_scratch()
            end,
            what_fn = function() return open and (#open.elements .. " elements") end,
        }
    end
    -- The current page of the book open in the reader rendered as the
    -- canvas of a page note renders it at a new zoom, at fit width.
    local reader = package.loaded["apps/reader/readerui"]
    reader = reader and reader.instance
    if reader and reader.paging and reader.document then
        add{
            label = "book page render at fit width", n = 3, unit = "ms per render",
            what = "the reader's current page, as under a page note (page_backdrop.lua)",
            setup = new_scratch,
            run = function()
                local doc, n, w = reader.document, reader:getCurrentPage(), math.min(sw, sh)
                local b = PageBackdrop.new{ document = doc, page = n, w = w, h = PageBackdrop.height(doc, n, w) }
                local held = b:hold(scratch, 1, w, math.floor(b.h + 0.5), 0, 0)
                b:free()
                if not held then
                    error("the page could not be drawn")
                end
            end,
            teardown = free_scratch,
        }
    end
    add{
        label = "drag frame strips, 1264x28 and 28x1680 at zoom 1", what = dense, n = 20, unit = "ms per frame",
        setup = function() note() new_scratch() end,
        run = function(i)
            local v = Geometry.Viewport.new(i * 7, sh + i * 9, 1)
            renderer:draw(scratch, synthetic, v, 0, 0, sw, 28)
            renderer:draw(scratch, synthetic, v, 0, 0, 28, sh)
        end,
        teardown = free_scratch,
    }
    add{
        label = "shift the screen buffer in place by 9,-7", n = 20, unit = "ms per shift",
        setup = new_scratch,
        run = function(i) Scroll.shift(scratch, i % 2 == 0 and 9 or -9, i % 2 == 0 and -7 or 7) end,
        teardown = free_scratch,
    }
    add{
        label = "copy canvas to framebuffer, full screen", n = 10, unit = "ms per copy",
        what = "blitFrom into the real framebuffer, no refresh",
        setup = new_scratch,
        run = function() Screen.bb:blitFrom(scratch, 0, 0, 0, 0, sw, sh) end,
        teardown = free_scratch,
    }
    add{
        label = "copy canvas to framebuffer, 64x64 pen box", n = 5, per = 200, unit = "ms per copy",
        setup = new_scratch,
        run = function()
            for k = 1, 200 do
                Screen.bb:blitFrom(scratch, (k * 37) % (sw - 64), (k * 53) % (sh - 64),
                    (k * 37) % (sw - 64), (k * 53) % (sh - 64), 64, 64)
            end
        end,
        teardown = free_scratch,
    }
    -- The real ink path on a hidden canvas: pen_down, pen_move and pen_up
    -- as the stylus callback calls them, with the display calls stubbed.
    local canvas, stubs, k, now
    local STROKE = 100
    local function canvas_setup()
        stubs = stub_display()
        canvas = new_canvas(ctx, Ink.new_note{ id = "speedtest-ink", name = "Speed test" })
        canvas.hwtcon = nil
        canvas.refresh = canvas:new_refresh_state()
        canvas.pacer = canvas:new_pacer()
        canvas.inflight = canvas:new_inflight()
        k, now = 0, clock()
    end
    local function canvas_teardown()
        if canvas then
            if canvas.pen.down then
                canvas.pen.down = false
            end
            free_canvas(canvas)
            canvas = nil
        end
        if stubs then
            unstub_display(stubs)
            stubs = nil
        end
    end
    local function pen_down()
        if canvas.pen.down then
            now = now + 0.005
            canvas:pen_up(now)
        end
        now = now + 1
        k = k + 7
        local x, y = path_point(k, sw, sh)
        canvas:pen_down(x, y, 0.5, nil, now)
    end
    local function strokes(n)
        for _ = 1, n do
            k = k + 1
            now = now + 0.005
            local x, y = path_point(k, sw, sh)
            canvas:pen_move(x, y, 0.5, now)
        end
    end
    add{
        label = "pen sample through the live ink path", n = 10, per = STROKE, unit = "ms per sample",
        what = "pen_move on a hidden canvas, both buffers painted, refresh queued, display calls stubbed",
        setup = canvas_setup, prepare = pen_down, run = function() strokes(STROKE) end, teardown = canvas_teardown,
    }
    add{
        label = "finish a 100 sample stroke (pen up)", n = 10, unit = "ms per stroke",
        what = "element built and indexed, autosave marked",
        setup = canvas_setup,
        prepare = function() pen_down() strokes(STROKE) end,
        run = function() now = now + 0.005 canvas:pen_up(now) end,
        teardown = canvas_teardown,
    }
    add{
        label = "toolbar repaint", n = 10, unit = "ms per paint",
        what = "both bars painted into the canvas buffer",
        setup = function()
            canvas_setup()
            canvas.state.top_open = true
            canvas.state.side_open = true
        end,
        run = function() canvas.toolbar:paint(canvas.canvas_bb, canvas:toolbar_state()) end,
        teardown = canvas_teardown,
    }
    local text
    add{
        label = "JSON encode of the whole note", what = dense .. ", " .. codec.backend, n = 3, unit = "ms per note",
        setup = note,
        run = function() text = codec.encode(synthetic:to_table()) end,
    }
    add{
        label = "JSON decode of the whole note", n = 3, unit = "ms per note",
        what = codec.backend,
        setup = function() text = text or codec.encode(note():to_table()) end,
        run = function() codec.decode(text) end,
    }
    local path = DataStorage:getDataDir() .. "/kobodraw/.speedtest.tmp"
    add{
        label = "write the whole note to storage", n = 3, unit = "ms per write",
        what = "write to a new file, fsync, rename",
        setup = function()
            util.makePath(DataStorage:getDataDir() .. "/kobodraw")
            text = text or codec.encode(note():to_table())
        end,
        run = function()
            local ok, err = Store.write_atomic(path, text)
            if not ok then
                error(err)
            end
        end,
        teardown = function() os.remove(path) end,
        what_fn = function() return text and string.format("%.1f MB", #text / 1048576) end,
    }
    add{
        label = "elements in one screen (spatial query)", what = dense, n = 5, per = 100, unit = "ms per query",
        setup = note,
        run = function()
            for q = 1, 100 do
                local y = (q % 20) * 100
                synthetic:elements_in_box({ 0, y, sw, y + sh })
            end
        end,
    }
    add{
        label = "hit test at a point, radius 12", what = dense, n = 5, per = 1000, unit = "ms per test",
        setup = note,
        run = function()
            for q = 1, 1000 do
                synthetic:hit_test((q * 37) % sw, (q * 91) % (sh * 3), 12)
            end
        end,
    }
    return tests
end

-- The display driver. SpeedTestUI.new_hw can be replaced by a test.

local function new_hw(ctx)
    if not (Device:isKobo() and Device.isMTK and Device:isMTK() and Screen.fd) then
        return nil
    end
    if not pcall(require, "ffi/mxcfb_kobo_h") then
        return nil
    end
    pcall(require, "ffi/posix_h")
    local upd = ffi.new("struct hwtcon_update_data")
    local marker_data = ffi.new("struct hwtcon_update_marker_data")
    local submission = ffi.new("uint32_t[1]")
    local delay = ffi.new("int32_t[1]")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local function const(name)
        local ok, v = pcall(function() return C[name] end)
        return ok and v or nil
    end
    local function ioctl(request, arg)
        if not request then
            return false, "not defined in this KOReader"
        end
        local ok, rv = pcall(C.ioctl, Screen.fd, request, arg)
        if not ok then
            return false, tostring(rv)
        end
        if rv == -1 then
            return false, "errno " .. ffi.errno()
        end
        return true
    end
    local PARTIAL, FULL = C.UPDATE_MODE_PARTIAL, C.UPDATE_MODE_FULL
    local DITHER, FORCE = C.HWTCON_FLAG_USE_DITHERING, C.HWTCON_FLAG_FORCE_A2_OUTPUT
    local SKIP = const("HWTCON_FLAG_CFA_SKIP") or 0x8000
    local Y1 = C.HWTCON_FLAG_USE_DITHERING_Y8_Y1_S
    local Y4 = C.HWTCON_FLAG_USE_DITHERING_Y8_Y4_S
    local CFA = bit.bor(DITHER, Screen.CFA_PROCESSING_FLAG or 0)
    local function mode(name, wfm, update, flags, dither, question)
        local w = const("HWTCON_WAVEFORM_MODE_" .. wfm)
        if not w then
            return nil
        end
        return { name = name, waveform = w, mode = update, flags = flags or 0, dither = dither or 0,
            question = question }
    end
    local function list(...)
        local out = {}
        for i = 1, select("#", ...) do
            local m = select(i, ...)
            if m then
                out[#out + 1] = m
            end
        end
        return out
    end
    local pen = { name = "pen box", x = 400, y = 400, w = 64, h = 64 }
    local hw = {
        modes = list(
            mode("DU partial", "DU", PARTIAL),
            mode("DU partial, CFA_SKIP", "DU", PARTIAL, SKIP),
            mode("A2 partial", "A2", PARTIAL),
            mode("A2 partial, CFA_SKIP", "A2", PARTIAL, SKIP),
            mode("A2 partial, FORCE_A2_OUTPUT", "A2", PARTIAL, FORCE),
            mode("A2 partial, dithered to 1 bit", "A2", PARTIAL, DITHER, Y1),
            mode("AUTO partial", "AUTO", PARTIAL),
            mode("GL16 partial", "GL16", PARTIAL),
            mode("GLR16 full", "GLR16", FULL),
            mode("GC16 partial", "GC16", PARTIAL),
            mode("GC16 full", "GC16", FULL),
            mode("GCC16 full (colour)", "GCC16", FULL),
            mode("GLRC16 full, dithered, colour processing", "GLRC16", FULL, CFA, Y4)),
        rects = {
            pen,
            { name = "quarter screen", x = 0, y = 0, w = math.floor(sw / 2), h = math.floor(sh / 2) },
            { name = "full screen", x = 0, y = 0, w = sw, h = sh },
        },
        square = { name = "square", x = math.floor(sw / 2) - 100, y = math.floor(sh / 10), w = 200, h = 200 },
    }
    local question = "Did a sharp, fully black square appear near the top of the screen?"
    hw.visible = list(
        mode("A2, no flags", "A2", PARTIAL, 0, 0, question),
        mode("A2 with FORCE_A2_OUTPUT, no dithering", "A2", PARTIAL, FORCE, 0, question),
        mode("A2 with FORCE_A2_OUTPUT and dithering (what live ink sent before)", "A2", PARTIAL,
            bit.bor(FORCE, DITHER), Y1, question),
        mode("A2 with CFA_SKIP", "A2", PARTIAL, SKIP, 0, question),
        mode("A2 with FORCE_A2_OUTPUT and CFA_SKIP", "A2", PARTIAL, bit.bor(FORCE, SKIP), 0, question),
        mode("DU with CFA_SKIP", "DU", PARTIAL, SKIP, 0, question))
    local full = hw.rects[3]
    function hw.paint(rect, k)
        Screen.bb:paintRect(rect.x, rect.y, rect.w, rect.h, k == 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
    end
    function hw.send(rect, m)
        local bb = Screen.full_bb or Screen.bb
        local px, py, pw, ph = bb:getPhysicalRect(rect.x, rect.y, rect.w, rect.h)
        local r = upd.update_region
        r.top, r.left, r.width, r.height = py, px, pw, ph
        upd.waveform_mode = m.waveform
        upd.update_mode = m.mode
        local marker = Screen:_get_next_marker()
        upd.update_marker = marker
        upd.flags = m.flags
        upd.dither_mode = m.dither
        local ok, err = ioctl(C.HWTCON_SEND_UPDATE, upd)
        if not ok then
            return nil, err
        end
        return marker
    end
    function hw.wait_submission(marker)
        submission[0] = marker
        return ioctl(const("HWTCON_WAIT_FOR_UPDATE_SUBMISSION"), submission)
    end
    function hw.wait_complete(marker)
        marker_data.update_marker = marker
        marker_data.collision_test = 0
        return ioctl(C.HWTCON_WAIT_FOR_UPDATE_COMPLETE, marker_data)
    end
    function hw.get_delay()
        if ioctl(const("MXCFB_GET_PWRDOWN_DELAY"), delay) then
            return tonumber(delay[0])
        end
        return nil
    end
    function hw.set_delay(ms)
        delay[0] = ms
        return (ioctl(const("MXCFB_SET_PWRDOWN_DELAY"), delay))
    end
    function hw.wake()
        return ctx.hwtcon_cmd("fiti_power 1")
    end
    function hw.koreader_fast(rect)
        Screen:refreshFast(rect.x, rect.y, rect.w, rect.h)
    end
    function hw.reset()
        hw.paint(full, 0)
        local m = mode("GC16 full", "GC16", FULL)
        local marker = hw.send(full, m)
        if marker then
            hw.wait_complete(marker)
        end
    end
    return hw
end

SpeedTestUI.new_hw = new_hw

-- A full screen widget that shows white and swallows touches, under which
-- the display tests own the framebuffer. It is not modal: KOReader keeps
-- modal widgets above all others, so a question shown while a modal cover
-- is up would open underneath it, unseen and out of reach.
local Blank = Widget:extend{
    covers_fullscreen = true,
}

function Blank:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
end

function Blank:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
end

function Blank:handleEvent()
    return true
end

-- The run.

local Run = {}
Run.__index = Run

local running = nil

-- Raw input reports of the finger phases, through one event adjust hook
-- (hooks cannot be removed); it records only while a phase asks.
local hook_installed = false

-- Each report is kept twice: its kernel time as it came (for the report
-- rate), and in `report_times` on the clock of the drag frames, so gaps
-- between frames can be checked for reports inside them. The phase
-- canvas's Perf moves a kernel time onto that clock; when it cannot tell
-- the kernel's clock, the time the report arrived stands in.
local function report_hook(_, ev)
    local run = running
    local list = run and run.reports
    if list and ev.type == C.EV_SYN and ev.code == C.SYN_REPORT then
        local t = ev.time
        local raw = tonumber(t.sec) * 1000000 + tonumber(t.usec)
        list[#list + 1] = raw
        local times, perf = run.report_times, run.report_perf
        if times then
            local now = (time.monotonic or time.now)()
            times[#times + 1] = perf and perf:event_time(raw, now) or now
        end
    end
end

-- opts: shared (settings, store, sync, net, macs), hub_target() ({ host,
-- port } or nil, without telling the owner anything), reopen(canvas)
-- (called with the open note as the test closes it; returns the function
-- that opens it again at the end as it was). For another test on the same runner: kind (the report's
-- kind and the start of its file name, "speed" when nil), title (shown on
-- its messages and the report) and body(run, ui) (runs inside the
-- coroutine and returns the report text, or false when the owner did not
-- start it; the speed test when nil) and after(run) (called at the end,
-- also after an error, before the report is saved).
function SpeedTestUI.start(opts)
    if running then
        UIManager:show(InfoMessage:new{ text = T(_("%1 is already running."), running.title), timeout = 3 })
        return
    end
    local self = setmetatable({
        opts = opts,
        kind = opts.kind or "speed",
        title = opts.title or _("Speed test"),
        settings = opts.shared.settings,
        store = opts.shared.store,
        status = nil,
        held = nil,
        reports = nil,
        cancelled = false,
    }, Run)
    running = self
    local open = Canvas.current()
    if open then
        self.open_id = open.note.id
        self.reopen = opts.reopen and opts.reopen(open)
        UIManager:close(open)
    end
    self.co = coroutine.create(function() return self:body() end)
    UIManager:nextTick(function() self:resume() end)
end

function Run:resume(...)
    local ok, err = coroutine.resume(self.co, ...)
    if not ok then
        logger.err("kobodraw: the speed test failed:", err)
        self:finish(nil, tostring(err))
    end
end

-- A callback that resumes the coroutine once.
function Run:waiter()
    local done = false
    return function(...)
        if done then
            return
        end
        done = true
        self:resume(...)
    end
end

function Run:close_status()
    if self.status then
        UIManager:close(self.status)
        self.status = nil
    end
end

function Run:ui()
    local ui = {}
    function ui.say(text)
        logger.info("kobodraw:", self.title, text)
        if self.held then
            return
        end
        self:close_status()
        self.status = InfoMessage:new{ text = self.title .. "\n\n" .. text, dismissable = false }
        UIManager:show(self.status)
    end
    -- Shows `text` with a Cancel button and waits `sec` seconds so that
    -- it can be tapped; ui.cancelled() is true from then on. The window
    -- stays until the next ui.say, ui.progress or ui.close_status.
    function ui.progress(text, sec)
        logger.info("kobodraw:", self.title, text)
        self:close_status()
        local dialog
        dialog = ButtonDialog:new{
            title = self.title .. "\n\n" .. text,
            title_align = "center",
            dismissable = false,
            modal = true,
            buttons = { { { text = _("Cancel"), callback = function()
                self.cancelled = true
                if self.status == dialog then
                    self.status = nil
                end
                UIManager:close(dialog)
            end } } },
        }
        self.status = dialog
        UIManager:show(dialog)
        ui.sleep(sec or 0)
    end
    function ui.cancelled()
        return self.cancelled
    end
    function ui.close_status()
        self:close_status()
    end
    function ui.sleep(sec)
        local cb = self:waiter()
        if sec <= 0 then
            UIManager:nextTick(cb)
        else
            UIManager:scheduleIn(sec, cb)
        end
        return coroutine.yield()
    end
    -- Resumes the run from a task of its own, after the dialog that was
    -- answered has closed and the screen under it was painted again. A
    -- ConfirmBox closes only after its callback returns, and the run paints
    -- and blocks for a long time once it goes on.
    local function later(sec, cb, answer)
        UIManager:scheduleIn(sec, function() cb(answer) end)
    end
    -- `choices`: a list of answers, one button per row (they are long),
    -- returned as written; without it Yes, No and Not sure in one row.
    function ui.ask(question, choices)
        local cb = self:waiter()
        local dialog
        local function button(text, answer)
            return { text = text, callback = function()
                UIManager:close(dialog)
                later(SpeedTestUI.ANSWER_PAUSE, cb, answer)
            end }
        end
        local buttons
        if choices then
            buttons = {}
            for i, c in ipairs(choices) do
                buttons[i] = { button(c, c) }
            end
        else
            buttons = { { button(_("Yes"), "yes"), button(_("No"), "no"), button(_("Not sure"), "skip") } }
        end
        dialog = ButtonDialog:new{
            title = question,
            title_align = "center",
            buttons = buttons,
            tap_close_callback = function() later(SpeedTestUI.ANSWER_PAUSE, cb, "skip") end,
            -- Above the cover of the display test whatever else is shown.
            modal = true,
        }
        UIManager:show(dialog)
        return coroutine.yield()
    end
    -- `cancel_text` names the button that does not start, Skip when nil.
    function ui.start(text, cancel_text)
        self:close_status()
        local cb = self:waiter()
        UIManager:show(ConfirmBox:new{
            text = text,
            ok_text = _("Start"),
            cancel_text = cancel_text or _("Skip"),
            ok_callback = function() later(SpeedTestUI.START_PAUSE, cb, true) end,
            cancel_callback = function() later(SpeedTestUI.START_PAUSE, cb, false) end,
        })
        return coroutine.yield()
    end
    -- Puts the white cover up or takes it away, and waits until KOReader
    -- has painted that and the panel has shown it: its paint would wipe
    -- what a test drew, and its refresh would collide with a test's own.
    function ui.hold(on)
        if on and not self.held then
            self:close_status()
            self.held = Blank:new{}
            UIManager:show(self.held, "full")
            ui.sleep(SpeedTestUI.COVER_PAUSE)
        elseif not on and self.held then
            UIManager:close(self.held, "full")
            self.held = nil
            ui.sleep(SpeedTestUI.COVER_PAUSE)
        end
    end
    return ui
end

-- Writes a command to the display driver; true when it worked. A test
-- may replace it (the simulator has no driver).
function SpeedTestUI.write_cmd(text)
    local ok, ffiUtil = pcall(require, "ffi/util")
    if not ok or type(ffiUtil) ~= "table" or not ffiUtil.writeToSysfs then
        return false
    end
    -- nil when the file cannot be opened, false on a failed write.
    local wok, written = pcall(ffiUtil.writeToSysfs, text, "/proc/hwtcon/cmd")
    return wok and written == true
end

-- The whole kernel log as text, or nil. A test may replace it.
function SpeedTestUI.read_dmesg()
    local ok, p = pcall(io.popen, "dmesg 2>/dev/null")
    if not ok or not p then
        return nil
    end
    local text = p:read("*a")
    p:close()
    return text ~= "" and text or nil
end

function Run:hwtcon_cmd(text)
    if text == "log 2" then
        -- Only lines after these belong to the test.
        local _, mark = SpeedTest.lines_after(SpeedTestUI.read_dmesg(), nil)
        self.dmesg_mark = mark
    end
    return SpeedTestUI.write_cmd(text)
end

-- The kernel log lines written since the previous read (or since "log
-- 2"), and the mark moves past them.
function Run:dmesg()
    local text, mark = SpeedTest.lines_after(SpeedTestUI.read_dmesg(), self.dmesg_mark)
    self.dmesg_mark = mark
    return text
end

-- One input phase: a throwaway note for the owner to scribble or drag on.
-- Ends `opts.seconds` after the first touch, or after PHASE_TIMEOUT
-- without one, or when the owner closes the note.
function Run:phase(ui, opts)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local elements = {}
    if opts.kind == "finger" then
        local size = SpeedTestUI.SYNTHETIC
        elements = SpeedTest.synthetic_elements{ w = sw, h = sh, strokes = math.ceil(size.strokes / 2),
            points = size.points, shapes = size.shapes }
    end
    local note = Ink.new_note{ id = "speedtest-" .. opts.kind, name = "Speed test", elements = elements }
    -- refresh_mode nil keeps the owner's setting.
    local canvas = new_canvas(self, note, { drag_refresh = opts.drag_mode or self.settings:get("drag_refresh"),
        refresh_mode = opts.refresh_mode, show_toolbar = false, pan_lock = false })
    canvas.perf = Canvas.new_perf()
    local rec = canvas.perf:record()
    self.reports, self.report_times, self.report_perf = nil, nil, nil
    if opts.kind == "finger" then
        if not hook_installed and Device.input.registerEventAdjustHook then
            Device.input:registerEventAdjustHook(report_hook)
            hook_installed = true
        end
        self.reports, self.report_times, self.report_perf = {}, {}, canvas.perf
    end
    self:close_status()
    self.phase_canvas = canvas
    UIManager:show(canvas, "full")
    local started_at
    local waited = 0
    local function touched()
        if opts.kind == "pen" then
            return canvas.pen.down or #rec.updates > 0
        end
        return #rec.frames > 0 or (self.reports and #self.reports > 0)
    end
    local function busy()
        return canvas.pen.down or (canvas.gesture and (canvas.gesture.pan_start ~= nil or canvas.gesture.zoom_start ~= nil))
    end
    while canvas.active do
        ui.sleep(0.25)
        waited = waited + 0.25
        if not started_at and touched() then
            started_at = waited
        end
        if started_at then
            -- After the time is up, a stroke or drag still going may end,
            -- for at most five seconds more.
            local over = waited - started_at - opts.seconds
            if over >= 0 and (not busy() or over >= 5) then
                break
            end
        elseif waited >= SpeedTestUI.PHASE_TIMEOUT then
            break
        end
    end
    local clock_kind = canvas.perf.event_clock
    local result = {
        rec = rec,
        reports = self.reports,
        report_times = self.report_times,
        -- The finger phases have no pen samples, so the first report
        -- decided the Perf's event clock.
        report_clock = self.report_times and (clock_kind == "unknown" and "arrival time"
            or ("kernel event time (" .. tostring(clock_kind) .. " clock)")) or nil,
        estimate = canvas.pacer and canvas.pacer.estimate,
        broken = canvas.inflight and canvas.inflight.broken,
        event_clock = clock_kind,
    }
    self.reports, self.report_times, self.report_perf = nil, nil, nil
    self.phase_canvas = nil
    if canvas.active then
        UIManager:close(canvas, "full")
    end
    ui.sleep(0.5)
    if not started_at then
        return nil, string.format("no touch in %d s", SpeedTestUI.PHASE_TIMEOUT)
    end
    return result
end

function Run:sys(ui)
    local sys = { clock = clock, plugin_delay = self.settings:get("display_pwrdown_delay") }
    self.hwtcon_cmd = function(text) return Run.hwtcon_cmd(self, text) end
    self.hw = SpeedTestUI.new_hw(self)
    self.hwtcon = self.hw ~= nil
    sys.hw = self.hw
    sys.facts = function() return facts(self) end
    sys.cpu_tests = function() return cpu_tests(self) end
    sys.hwtcon_cmd = self.hwtcon_cmd
    sys.dmesg = function() return self:dmesg() end
    sys.phase = function(opts) return self:phase(ui, opts) end
    -- a2_pen and a2_fast need the driver; without it the canvas would
    -- fall back to DU and fast.
    sys.scribble_modes = self.hw and { "du", "a2", "a2_pen" } or { "du", "a2" }
    sys.drag_modes = self.hw and { "fast", "a2_fast", "du" } or { "fast", "du" }
    return sys
end

function Run:body()
    self.saved_pause = PluginShare.pause_auto_suspend
    PluginShare.pause_auto_suspend = true
    UIManager:preventStandby()
    self.standby_held = true
    local ui = self:ui()
    if self.opts.body then
        self:finish(self.opts.body(self, ui))
        return
    end
    ui.say(_("Starting."))
    ui.sleep(0.2)
    local report = SpeedTest.run(self:sys(ui), ui)
    self:finish(report:text())
end

-- Saves, sends and shows the report, and gives back what the test took.
-- `text` false: the owner did not start the test, only give back.
function Run:finish(text, failure)
    if running ~= self then
        return
    end
    running = nil
    self.reports = nil
    self:close_status()
    local phase = self.phase_canvas
    if phase and phase.active then
        UIManager:close(phase, "full")
    end
    if self.held then
        UIManager:close(self.held, "full")
        self.held = nil
    end
    if self.standby_held then
        PluginShare.pause_auto_suspend = self.saved_pause
        UIManager:allowStandby()
        self.standby_held = false
    end
    if self.hwtcon_cmd and self.hwtcon then
        self.hwtcon_cmd("log 0")
    end
    if self.opts.after then
        local ok, err = pcall(self.opts.after, self)
        if not ok then
            logger.err("kobodraw:", self.title, "could not clean up:", err)
            failure = (failure and (tostring(failure) .. "\n") or "") .. "clean up failed: " .. tostring(err)
            if text then
                text = text .. "Clean up failed: " .. tostring(err) .. "\n"
            end
        end
    end
    if text == false then
        -- The owner did not start it: nothing to save, send or show.
        if self.reopen then
            self.reopen()
        else
            UIManager:setDirty("all", "full")
        end
        return
    end
    text = text or ("kobo-draw " .. self.title:lower() .. " stopped by an error:\n" .. tostring(failure) .. "\n")
    local lines = {}
    local path, err = SpeedTestUI.save(text, self.kind)
    lines[#lines + 1] = path and ("Saved on the tablet: " .. path) or ("Not saved: " .. tostring(err))
    lines[#lines + 1] = self:send(text)
    if self.reopen then
        self.reopen()
    else
        UIManager:setDirty("all", "full")
    end
    -- Modal, or it would open underneath the note that was opened again:
    -- the canvas is modal and KOReader keeps modal widgets on top.
    UIManager:show(TextViewer:new{
        title = self.title,
        text = table.concat(lines, "\n") .. "\n\n" .. text,
        modal = true,
    })
end

-- Writes the report to kobodraw/reports in KOReader's data folder, as
-- KIND-YYYYMMDD-HHMMSS.txt (kind "speed" when nil). Returns the path, or
-- nil and why.
function SpeedTestUI.save(text, kind)
    local dir = DataStorage:getDataDir() .. "/kobodraw/reports"
    util.makePath(dir)
    local path = dir .. "/" .. (kind or "speed") .. "-" .. os.date("%Y%m%d-%H%M%S") .. ".txt"
    local ok, err = Store.write_atomic(path, text)
    if not ok then
        return nil, err
    end
    return path
end

-- Sends the report to the paired Mac when Wi-Fi is on. Returns one line
-- saying what happened.
function Run:send(text)
    local s = self.opts.shared
    local target = self.opts.hub_target and self.opts.hub_target()
    if not target then
        return "Not sent to a Mac: no hub address is set."
    end
    local missing = SyncClient.missing(s.macs, s.net)
    if missing then
        return "Not sent to a Mac: " .. Messages.block(missing)
    end
    if not NetworkMgr:isConnected() then
        return "Not sent to a Mac: Wi-Fi is off."
    end
    local result = SyncClient.send_report{
        net = s.net, host = target.host, port = target.port, macs = s.macs, timeout = 3,
        now = clock, kind = self.kind, text = text,
    }
    if result.ok then
        return string.format("Sent to %s, saved there as %s", result.mac and result.mac.hub or "the Mac",
            tostring(result.path or result.file))
    end
    if result.kind == "denied" and s.sync then
        s.sync:pairings_changed()
    end
    return "Not sent to a Mac: " .. tostring(result.kind) .. (result.error and (", " .. tostring(result.error)) or "")
end

return SpeedTestUI
