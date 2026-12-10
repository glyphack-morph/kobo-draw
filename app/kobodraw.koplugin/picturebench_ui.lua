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

The pictures are the plugin's own, PictureBench.PICTURES in its
benchmark-pictures folder (PictureBenchUI.pictures_dir()), read as they
are: nothing is made or encoded on the tablet.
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

-- The built-in pictures. A test may replace it.
function PictureBenchUI.pictures_dir()
    return require("kobodraw.plugin_dir") .. "/benchmark-pictures"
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

local function bb_type_name(t)
    for k, v in pairs(Blitbuffer) do
        if type(k) == "string" and k:sub(1, 5) == "TYPE_" and v == t then
            return k:sub(6)
        end
    end
    return tostring(t)
end

-- The built-in pictures, read from the plugin's folder in the order of
-- PictureBench.PICTURES.
local function read_pictures(say)
    local list = {}
    local dir = PictureBenchUI.pictures_dir()
    for __, entry in ipairs(PictureBench.PICTURES) do
        say(_("Reading the pictures:") .. " " .. entry.name)
        local p = { file = entry.file, kind = entry.kind, name = entry.name }
        local t0 = clock()
        local data = read_all(dir .. "/" .. entry.file)
        p.read_ms = (clock() - t0) * 1000
        if not data then
            p.error = "could not be read from " .. dir
        else
            local mime, why, w, h = ImageFiles.check(data)
            if mime then
                p.mime, p.w, p.h, p.bytes = mime, w, h, data
            else
                p.error = tostring(why)
            end
        end
        list[#list + 1] = p
    end
    return { list = list, notes = { string.format("%d pictures in %s", #list, dir) } }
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
        -- What the painter's stretching did in this frame (images.lua):
        -- the gesture record holds the frame's counts until the next
        -- begin_frame, and this runs inside the same drag frame.
        local st = c.images and c.images.stretching
        if st then
            entry.stretched, entry.stretch_ms, entry.stretch_off = st.n, st.spent * 1000, st.off
            entry.stretch_budget = st.budget
        end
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
        return read_pictures(say)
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

-- The text of the question before the test starts.
PictureBenchUI.START_TEXT = [[
The picture speed test measures how fast notes with pictures add, open, pan, zoom and move, and how much memory the pictures take. It uses pictures that come with the plugin. It runs by itself for about nine minutes: do not touch the screen while it runs. A Cancel button shows between the steps.

It works on throwaway notes in a folder of its own, which it deletes at the end, and never touches your notes.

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
            if not ui.start(PictureBenchUI.START_TEXT, _("Cancel")) then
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
