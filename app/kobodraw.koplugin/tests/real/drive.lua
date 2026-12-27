--[[
What the drivers of the real reader (reader.lua and the like) share: run
inside a real KOReader build started headless on a PDF (run.sh installs
the plugin and a user patch that loads the driver). Logging capture,
screenshots, waiting on the real UIManager, and input through the real
Input path: evdev-style events through the adjust hooks, handleTouchEv
(whose SYN_REPORT runs routeStylusEvents and the gesture detector) and
UIManager:handleInputEvent.

Environment: KOBODRAW_REAL (the plugin folder), KOBODRAW_REAL_OUT (where
screenshots go).
]]

local plugin_dir = assert(os.getenv("KOBODRAW_REAL"), "KOBODRAW_REAL not set")
local out = assert(os.getenv("KOBODRAW_REAL_OUT"), "KOBODRAW_REAL_OUT not set")
package.path = plugin_dir .. "/tests/?.lua;" .. package.path

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local logger = require("logger")
local time = require("ui/time")
require("ffi/linux_input_h")
local C = ffi.C

local T = require("helper")
local Screen = Device.screen
local input = Device.input

-- In the fast gate, advance KOReader's clocks over an idle UI wait. Input
-- already queued is still handled first; drawing and Lua work still take
-- real time. Release runs leave this disabled to catch wall time faults.
local skipped_us = 0
if os.getenv("KOBODRAW_REAL_CLOCK") == "skip" then
    local clocks = { "now", "monotonic", "monotonic_coarse", "realtime", "realtime_coarse", "boottime" }
    for _, name in ipairs(clocks) do
        local clock = time[name]
        if clock then
            time[name] = function(...) return clock(...) + skipped_us end
        end
    end
    local wall_time = os.time
    os.time = function(t)
        if t then return wall_time(t) end
        return wall_time() + math.floor(skipped_us / 1000000)
    end
    local backend = input.input
    local wait = backend.waitForEvent
    backend.waitForEvent = function(sec, usec, ...)
        if sec == nil then return wait(sec, usec, ...) end
        local ok, ev, extra = wait(0, 0)
        if ok or ok == nil then return ok, ev, extra end
        local delta = sec * 1000000 + (usec or 0)
        if delta > 0 then skipped_us = skipped_us + delta end
        return ok, ev, extra
    end
end

local D = { T = T, input = input, TOOL_FINGER = 0, TOOL_PEN = 1 }

-- Every error and warning logged, so a plugin failure KOReader catches
-- (plugin init, a view module, a callback) still shows.
D.logged = {}
for _, level in ipairs({ "err", "warn" }) do
    local real = logger[level]
    logger[level] = function(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[#parts + 1] = tostring((select(i, ...)))
        end
        D.logged[#D.logged + 1] = level .. ": " .. table.concat(parts, " ")
        return real(...)
    end
end

-- The lines logged that name the plugin or a traceback, but for the
-- warning about the _meta.lua name.
function D.plugin_errors()
    local bad = {}
    for _, l in ipairs(D.logged) do
        if (l:find("kobodraw") or l:find("traceback")) and not l:find("_meta.lua") then bad[#bad + 1] = l end
    end
    return bad
end

function D.note(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[#parts + 1] = tostring((select(i, ...)))
    end
    io.write("       ", table.concat(parts, " "), "\n")
end

function D.shot(name)
    UIManager:forceRePaint()
    local path = out .. "/" .. name .. ".png"
    Screen.bb:writePNG(path, Device:hasBGRFrameBuffer())
    D.note("screenshot", path)
    return path
end

-- A copy of the screen buffer.
function D.grab()
    UIManager:forceRePaint()
    local bb = Screen.bb
    local copy = Blitbuffer.new(bb:getWidth(), bb:getHeight(), bb:getType())
    copy:blitFrom(bb)
    return copy
end

-- Closes what a first start shows over the reader (info messages about
-- colour rendering, the book info cache), which would take the gestures.
function D.clear_popups(ui)
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w ~= ui then
            UIManager:close(w)
        end
    end
end

local co
local function resume()
    local ok, err = coroutine.resume(co)
    if not ok then
        io.write("DRIVER ERROR ", tostring(err), "\n", debug.traceback(co), "\n")
        os.exit(2)
    end
end
function D.wait(s)
    UIManager:scheduleIn(s, resume)
    coroutine.yield()
end

-- Waits s seconds of real time too when the fast gate skips idle time
-- (KOBODRAW_REAL_CLOCK=skip): for work KOReader does outside its event
-- loop, which no skipped clock speeds up, like laying a book out again
-- in the background.
function D.wait_real(s)
    if os.getenv("KOBODRAW_REAL_CLOCK") == "skip" then
        require("ffi/util").usleep(s * 1000000)
    end
    D.wait(s)
end

-- Runs main(ui) once the reader is ready on `page`, with popups closed
-- (and Pen writes on the page off unless D.ink is set), then last(ui),
-- then quits with status 0 when every check passed.
function D.run(name, page, main, last)
    co = coroutine.create(function()
        local ReaderUI = require("apps/reader/readerui")
        for _ = 1, 100 do
            local ui = ReaderUI.instance
            if ui and ui.postReaderReadyCallback == nil then break end
            D.wait(0.2)
        end
        local ui = ReaderUI.instance
        if ui and ui.document then
            ui:handleEvent(Event:new("GotoPage", page))
        end
        D.wait(1)
        D.clear_popups(ui)
        D.wait(0.5)
        -- The drivers written before Pen writes on the page test the pen
        -- swipe and the pen as KOReader's: for them it is off, as it
        -- would be after a tap on its setting. page_ink.lua sets D.ink.
        local plugin = ui and ui.kobodraw
        if plugin and not D.ink then
            plugin.shared.settings:set("pen_on_page", false)
            plugin:pen_settings_changed()
        end
        T.file(string.format("real/%s (KOReader %s, screen %dx%d)", name,
            require("version"):getCurrentRevision(), Screen:getWidth(), Screen:getHeight()))
        main(ui)
        if last then
            -- The reader may be gone after it: nothing waits from here on.
            last(require("apps/reader/readerui").instance)
        end
        local ok = T.report()
        if skipped_us > 0 then D.note(string.format("idle time skipped %.1f s", skipped_us / 1000000)) end
        io.flush()
        os.exit(ok and 0 or 1)
    end)
    UIManager:scheduleIn(1, resume)
end

-- Input: evdev frames through the real path, as Input:waitEvent hands
-- them on, the gestures to UIManager:handleInputEvent.
local clock = time.now()
local function ev(type_, code, value)
    local sec = math.floor(clock / 1000000)
    return { type = type_, code = code, value = value, time = { sec = sec, usec = clock - sec * 1000000 } }
end
local function feed(events)
    local gestures = {}
    for _, e in ipairs(events) do
        input:eventAdjustHook(e)
        local handled
        if e.type == C.EV_KEY then
            handled = { input:handleKeyBoardEv(e) }
        else
            handled = input:handleTouchEv(e)
        end
        for _, h in ipairs(handled or {}) do
            if h.args and h.args[1] and h.args[1].ges then
                gestures[#gestures + 1] = h.args[1]
            end
            UIManager:handleInputEvent(h)
        end
    end
    return gestures
end

local next_id = 100
-- Contacts that touch together: each { tool, slot, path } (path a list
-- of { x, y }, all of the same length), one frame 15 ms apart per point,
-- then one frame that lifts them all. Returns the gestures. With
-- `after(i)`, it runs after frame i (the lift is frame #path + 1), for
-- example to let the UIManager loop run (D.wait) between frames, as on
-- the device; the frames after it are timed from then on.
function D.contacts(list, after)
    local gestures = {}
    -- From now on: the detector's timers (hold) count from these times.
    clock = math.max(clock, time.now())
    local n = 0
    local function frame(events)
        clock = clock + 15000
        events[#events + 1] = ev(C.EV_SYN, C.SYN_REPORT, 0)
        for _, g in ipairs(feed(events)) do
            gestures[#gestures + 1] = g
        end
        n = n + 1
        if after then
            after(n)
            clock = math.max(clock, time.now())
        end
    end
    for _, c in ipairs(list) do
        next_id = next_id + 1
        c.id = next_id
    end
    for i = 1, #list[1][3] do
        local events = {}
        for _, c in ipairs(list) do
            local pt = c[3][i]
            events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_SLOT, c[2])
            if i == 1 then
                events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_TRACKING_ID, c.id)
                events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_TOOL_TYPE, c[1])
            end
            events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_PRESSURE, 2000)
            events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_POSITION_X, math.floor(pt[1]))
            events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_POSITION_Y, math.floor(pt[2]))
        end
        frame(events)
    end
    local events = {}
    for _, c in ipairs(list) do
        events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_SLOT, c[2])
        events[#events + 1] = ev(C.EV_ABS, C.ABS_MT_TRACKING_ID, -1)
    end
    frame(events)
    return gestures
end

-- One contact of the tool type given in slot `slot` along `path`.
function D.stroke_path(tool, slot, path, after)
    return D.contacts({ { tool, slot, path } }, after)
end

-- The points of a straight line from (x1, y1) to (x2, y2) in `steps` steps.
local function line(x1, y1, x2, y2, steps)
    local path = {}
    for i = 0, steps do
        path[#path + 1] = { x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps }
    end
    return path
end

-- A straight contact from (x1, y1) to (x2, y2) in `steps` frames.
function D.contact(tool, slot, x1, y1, x2, y2, steps)
    return D.stroke_path(tool, slot, line(x1, y1, x2, y2, steps or 8))
end

-- Two fingers in the detector's two main slots (0 and 1), from a1 and b1
-- to a2 and b2 (points { x, y }), in `steps` frames.
function D.two(a1, b1, a2, b2, steps)
    steps = steps or 10
    return D.contacts({ { 0, 0, line(a1[1], a1[2], a2[1], a2[2], steps) },
        { 0, 1, line(b1[1], b1[2], b2[1], b2[2], steps) } })
end

-- A page key as the Kobo reports it (frontend/device/kobo/device.lua:
-- event_map 193 RPgBack, 194 RPgFwd), press and release.
input.event_map[193] = input.event_map[193] or "RPgBack"
input.event_map[194] = input.event_map[194] or "RPgFwd"
function D.key(name)
    local code = name == "RPgFwd" and 194 or 193
    clock = clock + 50000
    feed({ ev(C.EV_KEY, code, 1) })
    clock = clock + 50000
    feed({ ev(C.EV_KEY, code, 0) })
end

-- The gestures as "name/direction" words.
function D.names(gs)
    local t = {}
    for _, g in ipairs(gs) do t[#t + 1] = g.ges .. (g.direction and ("/" .. g.direction) or "") end
    return table.concat(t, " ")
end

-- Pixels darker than 0x80 in a rect of a buffer.
function D.dark(bb, x, y, w, h)
    local n = 0
    for py = math.max(0, y), math.min(bb:getHeight(), y + h) - 1 do
        for px = math.max(0, x), math.min(bb:getWidth(), x + w) - 1 do
            if bb:getPixel(px, py):getColor8().a < 0x80 then n = n + 1 end
        end
    end
    return n
end

-- Share of pixels that differ (any channel by more than 8) between a
-- rect of a at (ax, ay) and of b at (bx, by).
function D.differ(a, ax, ay, b, bx, by, w, h)
    local n = 0
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local p = a:getPixel(ax + x, ay + y):getColorRGB32()
            local q = b:getPixel(bx + x, by + y):getColorRGB32()
            if math.abs(p.r - q.r) > 8 or math.abs(p.g - q.g) > 8 or math.abs(p.b - q.b) > 8 then n = n + 1 end
        end
    end
    return n / (w * h)
end

-- Opens the page canvas beside the reader's page 5 times with
-- PageNotes.open(plugin), each time until the screen is
-- repainted, and notes the median and the range of the times in ms
-- under `what`. The last canvas stays open; returns it and the median.
function D.time_open(plugin, what)
    local PageNotes = require("kobodraw.page_notes")
    local Canvas = require("kobodraw.canvas_widget")
    local times = {}
    for i = 1, 5 do
        if i > 1 then
            Canvas.current():onClose()
            D.wait(0.5)
        end
        local t0 = time.monotonic()
        PageNotes.open(plugin)
        UIManager:forceRePaint()
        times[i] = time.to_s(time.monotonic() - t0) * 1000
    end
    table.sort(times)
    D.note(string.format("opening the canvas on %s (open, render, refresh): median %.1f ms of 5 (%.1f to %.1f)",
        what, times[3], times[1], times[5]))
    return Canvas.current(), times[3]
end

-- The first screen row clear of a canvas's corner column (the toolbar
-- toggles, and the Book button of a page canvas), with a margin.
function D.below_toolbar(c)
    return c.toolbar:corner_height() + 8
end

-- The screen shows page n of the reader's document placed at the screen
-- rect (sx, sy, W, H), in the part of it inside (cx, cy, cw, ch), as the
-- reader's own document:drawPage renders it at that zoom (or at `zoom`,
-- when W is rounded from it). Returns the share of differing pixels and
-- the share of the part that is not white, or nil when none of the page
-- is in it.
function D.screen_shows_page(ui, n, sx, sy, W, H, cx, cy, cw, ch, zoom)
    local x1, y1 = math.max(sx, cx), math.max(sy, cy)
    local x2, y2 = math.min(sx + W, cx + cw), math.min(sy + H, cy + ch)
    if x2 <= x1 or y2 <= y1 then
        return nil
    end
    zoom = zoom or W / ui.document:getNativePageDimensions(n).w
    local screen = D.grab()
    local ref = Blitbuffer.new(x2 - x1, y2 - y1, screen:getType())
    ui.document:drawPage(ref, 0, 0, Geom:new{ x = x1 - sx, y = y1 - sy, w = x2 - x1, h = y2 - y1 }, n, zoom, 0,
        ui.view.state.gamma, ui.view.state.saturation)
    local share = D.differ(screen, x1, y1, ref, 0, 0, x2 - x1, y2 - y1)
    local nonwhite = 0
    for y = 0, y2 - y1 - 1, 2 do
        for x = 0, x2 - x1 - 1, 2 do
            if ref:getPixel(x, y):getColor8().a < 0xF0 then nonwhite = nonwhite + 1 end
        end
    end
    nonwhite = nonwhite / (math.ceil((x2 - x1) / 2) * math.ceil((y2 - y1) / 2))
    D.note(string.format("screen shows page %d part (%d, %d) %dx%d at zoom %.3f: %.3f%% differ from drawPage; %.2f%% of it is not white",
        n, x1 - sx, y1 - sy, x2 - x1, y2 - y1, zoom, share * 100, nonwhite * 100))
    screen:free()
    ref:free()
    return share, nonwhite
end

-- The reader painted without and with the page overlay: the pixels the
-- ink changed must lie where the ink of `notes` (page notes, each on its
-- page) belongs at the reader's current view (PageOverlay.layout), plus
-- the flags of their pages, and nowhere else. Every note's page must be
-- shown, with ink over it where its ink is on screen. Returns the
-- overlay's places.
function D.check_overlay(ui, label, file, notes)
    local PageOverlay = require("kobodraw.page_overlay")
    local o = ui.view.view_modules[PageOverlay.NAME]
    T.falsy(o.failed, "the overlay failed: " .. table.concat(D.logged, "\n"))
    o.failed = true
    UIManager:setDirty(ui, "full")
    local without = D.grab()
    o.failed = false
    UIManager:setDirty(ui, "full")
    local with = D.grab()
    D.shot(file)
    local places = PageOverlay.places(ui.view, 0, 0)
    local list, by_page = {}, {}
    for _, pl in ipairs(places) do
        list[#list + 1] = string.format("p%d z%.3f o(%.0f,%.0f) r(%d,%d,%d,%d)", pl.page, pl.zoom, pl.ox, pl.oy, pl.x, pl.y, pl.w, pl.h)
        by_page[pl.page] = pl
    end
    D.note(label, "scroll", tostring(ui.view.page_scroll), "places:", table.concat(list, "; "))
    -- Expected: the boxes of each note's elements on its page, on screen,
    -- grown by 4 pixels (owned by the note), and the flags.
    local boxes, ink, seen = {}, {}, {}
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local mm = Screen:getDPI() / 25.4
    for i, nt in ipairs(notes) do
        ink[i] = 0
        local place = by_page[nt.page.n]
        T.truthy(place, "page " .. nt.page.n .. " with ink is not shown")
        if place then
            local native = ui.document:getNativePageDimensions(place.page)
            local view, px, py, pw = PageOverlay.layout(place, native.w, nt.page)
            for _, el in ipairs(nt.elements) do
                local b = nt:bbox(el)
                if b[3] > 0 and b[1] < nt.page.w then
                    local x1, y1 = view:to_screen(b[1], b[2])
                    local x2, y2 = view:to_screen(b[3], b[4])
                    boxes[#boxes + 1] = { x1 - 4, y1 - 4, x2 + 4, y2 + 4, i }
                    seen[i] = seen[i] or (x2 > 0 and x1 < SW and y2 > 0 and y1 < SH)
                end
            end
            local __, top = view:to_screen(0, 0)
            for _, side in ipairs({ "left", "right" }) do
                local fx, fy, fw, fh = PageOverlay.flag_rect(side, px, py, pw, top, mm)
                boxes[#boxes + 1] = { fx, fy, fx + fw, fy + fh }
            end
        end
    end
    local outside = 0
    for y = 0, SH - 1 do
        for x = 0, SW - 1 do
            local p = with:getPixel(x, y):getColorRGB32()
            local q = without:getPixel(x, y):getColorRGB32()
            if p.r ~= q.r or p.g ~= q.g or p.b ~= q.b then
                local hit
                for _, b in ipairs(boxes) do
                    if x >= b[1] and x < b[3] and y >= b[2] and y < b[4] then hit = hit or b end
                end
                if not hit then
                    outside = outside + 1
                elseif hit[5] then
                    ink[hit[5]] = ink[hit[5]] + 1
                end
            end
        end
    end
    D.note(label, string.format("ink pixels where each note's ink belongs: %s; elsewhere: %d", table.concat(ink, ", "), outside))
    for i, n in ipairs(ink) do
        T.truthy(n > 50 or not seen[i], "no ink over page " .. notes[i].page.n)
    end
    T.eq(outside, 0, "ink painted where no note has any")
    with:free()
    without:free()
    return places
end

-- The button of a dialog with this text, the widget KOReader taps.
function D.find_button(w, text)
    if type(w) ~= "table" then return nil end
    if w.text == text and w.onTapSelectButton then return w end
    for _, child in ipairs(w) do
        local found = D.find_button(child, text)
        if found then return found end
    end
end

-- Two words apart on one line in the middle of the screen, on `page` (a
-- page note's page block) seen through `view`: the text from the one to the
-- other, and the screen points { { x, y }, ... } of a "(" before the first,
-- a ")" behind the last and a bar at each of the two places.
function D.parentheses(ui, page, view)
    local Highlights = require("kobodraw.highlights")
    local SW, SH = Device.screen:getWidth(), Device.screen:getHeight()
    for sy = SH * 0.4, SH * 0.8, 4 do
        local x1, y = view:to_canvas(SW * 0.35, sy)
        local x2 = view:to_canvas(SW * 0.6, sy)
        local a = Highlights.find(ui, page, { x1 }, { y }, 1)
        local b = Highlights.find(ui, page, { x2 }, { y }, 1)
        local all = a and b and Highlights.find(ui, page, { x1, x2 }, { y, y }, 2)
        -- A point in the gap behind a word gives the word with its space.
        if all and #all.boxes == 1 and #a.boxes == 1 and not (a.text .. b.text):find("%s")
                and #all.text > #a.text + #b.text + 2 then
            local p, q = a.boxes[1], b.boxes[1]
            local h = p[4] * 1.1
            local function points(shape, x)
                local out = {}
                local flat = shape and T.paren(shape, x, p[2] + p[4] / 2, h)
                    or { x, p[2], x, p[2] + p[4] / 2, x, p[2] + p[4] }
                for i = 1, #flat, 2 do
                    local px, py = view:to_screen(flat[i], flat[i + 1])
                    out[#out + 1] = { math.floor(px + 0.5), math.floor(py + 0.5) }
                end
                return out
            end
            local l, r = p[1] - h * 0.1, q[1] + q[3] + h * 0.1
            D.note(string.format("parentheses around %q, line %.1f high", all.text, p[4]))
            return all.text, points("(", l), points(")", r), points(nil, l), points(nil, r)
        end
    end
    error("no line of text for the parentheses")
end

-- Runs body, then cleanup even when body failed, so one failed case does
-- not leave the reader in a mode the next cases do not expect.
function D.guarded(body, cleanup)
    return function()
        local ok, err = pcall(body)
        cleanup()
        if not ok then error(err, 0) end
    end
end

return D
