--[[
Full screen drawing canvas.

The pen is read through KOReader's stylus callback, before gesture
detection. Each sample is drawn at once into the private canvas buffer and
into the framebuffer, and only the small rectangle around the new segment
is refreshed with a fast black and white update. A cleaner refresh of the
touched area follows shortly after the pen lifts. Fingers go through the
normal gesture detector: one finger pans, pinch zooms, two finger tap
undoes, taps hit the toolbar.

Nothing in the stylus callback touches the disk or the socket; changes are
handed to the autosaver and the sync client, which do their work from the
main loop.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local InfoMessage = require("ui/widget/infomessage")
local ConfirmBox = require("ui/widget/confirmbox")
local InputDialog = require("ui/widget/inputdialog")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local bit = require("bit")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")

local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Version = require("version")

local Book = require("kobodraw.book")
local BoundText = require("kobodraw.boundtext")
local CanvasClip = require("kobodraw.canvas_clip")
local CanvasPictures = require("kobodraw.canvas_pictures")
local CanvasPlaces = require("kobodraw.canvas_places")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Groups = require("kobodraw.groups")
local Inflight = require("kobodraw.inflight")
local Ink = require("kobodraw.ink")
local Messages = require("kobodraw.messages")
local NotesBrowser = require("kobodraw.notes_browser")
local Pacing = require("kobodraw.pacing")
local PenInput = require("kobodraw.pen_input")
local Paper = require("kobodraw.paper")
local Perf = require("kobodraw.perf")
local Protocol = require("kobodraw.protocol")
local Raster = require("kobodraw.raster")
local Renderer = require("kobodraw.render")
local Scroll = require("kobodraw.scroll")
local Selection = require("kobodraw.selection")
local Store = require("kobodraw.store")
local Style = require("kobodraw.style")
local Toolbar = require("kobodraw.toolbar")
local WriteBox = require("kobodraw.writebox")

require("ffi/linux_input_h")

local C = ffi.C
local Screen = Device.screen

local abs, ceil, floor, max, min, sqrt = math.abs, math.ceil, math.floor, math.max, math.min, math.sqrt
local rotate_touch = Geometry.rotate_touch

local PEN_NEAR = 1
local WAKE_AFTER_IDLE = 0.4
local WAKE_MIN_GAP = 0.1
local HOVER_WAKE_GAP = 0.4
-- Hover positions go to the hub at most this often, and hovering counts as
-- ended once no pen sample came for HOVER_END seconds.
local HOVER_INTERVAL = 0.033
local HOVER_END = 0.15
-- Seconds a two finger tap waits for the pen before it undoes; the pen
-- seen in that time cancels the undo (onTwoFingerTap).
local TAP_UNDO_DELAY = 0.5
local LOOKUP_BACKOFF = { 5, 15, 60 }
-- Seconds after a tap on the sync cell in which an attempt that finds no
-- Mac asks where to sync: time for Wi-Fi to come on and for the attempt.
local SYNC_TAP_WAIT = 60
local STALE_SAVE = 30
local DIAG_INTERVAL = 0.5
local DIAG_LOG_INTERVAL = 2
local DIAG_HEIGHT = 20
-- Samples with a contact id but no pressure ever reported before contact
-- detection switches to the id.
-- Seconds between two full screen drag or zoom frames when the display
-- driver cannot say when an update is done (Screen updates through
-- KOReader, other devices): KOReader's DU took 291 ms a frame on a Libra
-- Colour, of which 66 ms colour processing inside the send call. With the
-- driver's wait, frames follow the estimates of inflight.lua instead, one
-- per kind of frame (pacing.lua).
local FRAME_TIME = 0.29
-- The shortest time to wait for the panel.
local FRAME_TIME_LOW = 0.06
-- Share of the time between two drag or zoom frames (Canvas:frame_time)
-- the pictures of one frame may take to stretch (images.lua). A frame's
-- work starts when the panel should be done with the one before, so
-- stretching adds to the time between frames: on the Libra Colour about
-- 135 to 140 ms of A2 plus some 22 ms of other work, and a fifth of the
-- frame time (28 ms with A2, about 48 ms with DU, 58 ms through KOReader) keeps
-- that at most about a sixth longer. A gesture whose frame needs more
-- draws outlines from then on.
local STRETCH_SHARE = 0.2
-- Bounds for the adapted time of every kind of update (inflight.lua).
local UPDATE_TIME_LOW, UPDATE_TIME_HIGH = 0.06, 1.5
-- A drag or zoom with no frame for this long is treated as ended.
local SETTLE_DELAY = 0.6
local PREVIEW_INTERVAL = 0.04
-- The share of the drawable height one tap on Up or Down scrolls.
local PAGE_STEP = 0.7
local TEXT_TAP_SLOP = 12
-- A pen contact shorter than this that did not move is a tap, in seconds.
local TAP_TIME = 0.4
-- Seconds between scroll messages while the pen scrolls the computer.
local SCROLL_INTERVAL = 0.033
-- A pen that touches down and stays put this long selects what it rests on.
local HOLD_TIME = 0.5
-- How far from the pen, in screen pixels, a hold still finds an element:
-- about 2 mm on a 300 dpi screen, so a thin line or an outline is easy to
-- hit.
local HOLD_REACH = 24
-- How far, in screen pixels, a holding pen may drift and still select.
local HOLD_SLOP = 20
-- The pen modes a hold can turn into a selection. "deselect" is a touch
-- outside the frame of a selection, so holding there selects something
-- else.
local HOLD_MODES = { draw = true, shape = true, text = true, deselect = true, lasso = true }
-- How often, in seconds, the canvas checks whether KOReader opened a book
-- or the file browser over it while its own UI is open on top.
local BURIED_CHECK = 1
local ALIGN = 16
local MAX_SLOTS = 16

local function now_s()
    return time.to_s(time.now())
end

local function region(x, y, w, h)
    return Geom:new{ x = x, y = y, w = w, h = h }
end

-- Direct hwtcon access, only on MTK Kobos where KOReader declares the
-- struct and constants: display updates that do not wait for the panel,
-- and the power down delay of the display chip.
local Hwtcon = {}
Hwtcon.__index = Hwtcon

Hwtcon.DEFAULT_PWRDOWN_DELAY = 500

function Hwtcon.new()
    if not (Device:isKobo() and Device.isMTK and Device:isMTK() and Screen.fd) then
        return nil
    end
    local ok = pcall(require, "ffi/mxcfb_kobo_h")
    if not ok then
        return nil
    end
    pcall(require, "ffi/posix_h")
    local has_skip, skip = pcall(function() return C.HWTCON_FLAG_CFA_SKIP end)
    return setmetatable({
        upd = ffi.new("struct hwtcon_update_data"),
        delay = ffi.new("int32_t[1]"),
        original_delay = nil,
        -- The flag that skips the colour processing of the send call.
        cfa_skip = has_skip and skip or 0x8000,
        -- Set once the driver refused an update with that flag: it is not
        -- used again while this note is open.
        no_skip = false,
        -- Set once the driver refused live ink over a picture as AUTO:
        -- KOReader's "ui" refresh sends it from then on.
        no_auto = false,
    }, Hwtcon)
end

-- True when the screen shows colour with the Kaleido waveforms, so a clean
-- or flashing refresh of coloured content uses GLRC16 or GCC16.
local function colour_waveforms()
    return Device:hasKaleidoWfm() and Screen.isColorEnabled and Screen:isColorEnabled() and true or false
end

-- Sends one update for a logical rect (aligned, on screen) without waiting
-- for it to finish. Returns false when the driver rejects it.
function Hwtcon:send(x, y, w, h, waveform, update_mode, flags, dither_mode)
    local upd = self.upd
    local bb = Screen.full_bb or Screen.bb
    local px, py, pw, ph = bb:getPhysicalRect(x, y, w, h)
    local rect = upd.update_region
    rect.top, rect.left, rect.width, rect.height = py, px, pw, ph
    upd.waveform_mode = waveform
    upd.update_mode = update_mode
    upd.update_marker = Screen:_get_next_marker()
    upd.flags = flags
    upd.dither_mode = dither_mode
    return C.ioctl(Screen.fd, C.HWTCON_SEND_UPDATE, upd) ~= -1
end

-- A drag frame: DU as a PARTIAL update, the update KOReader's fast refresh
-- sends on MTK Kobos (refresh_kobo_mtk) and the one live ink is known to
-- show with, but sent without KOReader's waits on earlier updates. With
-- `skip` the driver skips its colour processing, which the send call does
-- on the CPU: 66 ms of a full screen DU frame, 3 ms with the flag. Rough
-- frames are black and white, and the Libra Colour drew a DU square with
-- the flag correctly.
function Hwtcon:send_du(x, y, w, h, skip)
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_DU, C.UPDATE_MODE_PARTIAL, skip and self.cfa_skip or 0, 0)
end

-- A later frame of the "a2_fast" drag: A2 as a PARTIAL update without the
-- colour processing, no other flag and no dithering. A2 only moves pixels
-- between black and white, so it follows a first DU frame that turned the
-- page's greys to black or white. The Libra Colour drew a still A2 square
-- with this flag; a moving page was never tried.
function Hwtcon:send_a2(x, y, w, h)
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_A2, C.UPDATE_MODE_PARTIAL, self.cfa_skip, 0)
end

-- Live ink: A2 with the handwriting flag, or dithered to black and white
-- without it. The driver applies the flag only to pixels whose processed
-- value is exactly black or white, and dithering changes that processed
-- format, so the two together may match nothing (FBInk drops the flag
-- when it dithers too).
function Hwtcon:send_pen(x, y, w, h, dither)
    if dither then
        return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_A2, C.UPDATE_MODE_PARTIAL,
            C.HWTCON_FLAG_USE_DITHERING, C.HWTCON_FLAG_USE_DITHERING_Y8_Y1_S)
    end
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_A2, C.UPDATE_MODE_PARTIAL,
        C.HWTCON_FLAG_FORCE_A2_OUTPUT, 0)
end

-- The clean refresh, sent the way KOReader sends a dithered partial on MTK:
-- GLRC16 with dithering and colour processing when coloured content is in
-- the rect and the screen shows colour, GLR16 otherwise, both as FULL
-- updates.
function Hwtcon:send_clean(x, y, w, h, colored)
    if colored and colour_waveforms() then
        return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_GLRC16, C.UPDATE_MODE_FULL,
            bit.bor(C.HWTCON_FLAG_USE_DITHERING, Screen.CFA_PROCESSING_FLAG or 0),
            C.HWTCON_FLAG_USE_DITHERING_Y8_Y4_S)
    end
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_GLR16, C.UPDATE_MODE_FULL, 0, 0)
end

-- The gentle clean refresh: AUTO as a PARTIAL update, which is what
-- KOReader sends for every "ui" refresh on MTK Kobos (waveform_ui in
-- framebuffer_mxcfb.lua), so the driver is known to take it. GLR16 and
-- GLRC16 are REAGL and Kaleido waveforms, which KOReader always promotes to
-- FULL updates; a FULL update drives every pixel of the rect, so black ink
-- that the fast refresh already drew blinks white and back. A PARTIAL
-- update only drives pixels whose value changed, and AUTO picks GL16 (no
-- flash) when grey levels changed. It cannot show Kaleido colour and leaves
-- what the fast refresh left on unchanged pixels. With `dither` it is
-- dithered the way KOReader dithers a "ui" refresh on MTK Kobos
-- (refresh_kobo_mtk: USE_DITHERING with Y8_Y4_S), for live ink over a
-- picture with Dither live refresh on (Canvas:send_over_pictures).
function Hwtcon:send_gentle(x, y, w, h, dither)
    if dither then
        return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_AUTO, C.UPDATE_MODE_PARTIAL,
            C.HWTCON_FLAG_USE_DITHERING, C.HWTCON_FLAG_USE_DITHERING_Y8_Y4_S)
    end
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_AUTO, C.UPDATE_MODE_PARTIAL, 0, 0)
end

-- A flashing GC16 refresh, the strongest clean the panel offers; it wipes
-- what the fast waveforms left behind during a drag. With coloured content
-- on a screen that shows colour it is GCC16 with colour processing, what
-- KOReader's full refresh of a dithered widget sends there.
function Hwtcon:send_full(x, y, w, h, colored)
    if colored and colour_waveforms() then
        return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_GCC16, C.UPDATE_MODE_FULL,
            Screen.CFA_PROCESSING_FLAG or 0, 0)
    end
    return self:send(x, y, w, h, C.HWTCON_WAVEFORM_MODE_GC16, C.UPDATE_MODE_FULL, 0, 0)
end

-- Blocks until the update with this marker is shown, or returns at once
-- when it already is. Returns false when the driver call failed.
function Hwtcon:wait_complete(marker)
    local data = self.marker_data
    if not data then
        data = ffi.new("struct hwtcon_update_marker_data")
        self.marker_data = data
    end
    data.update_marker = marker
    data.collision_test = 0
    local ok, rv = pcall(C.ioctl, Screen.fd, C.HWTCON_WAIT_FOR_UPDATE_COMPLETE, data)
    if not ok or rv == -1 then
        logger.warn("kobodraw: waiting for a display update failed:", ok and ffi.errno() or rv)
        return false
    end
    return true
end

-- Reads the driver's current power down delay in ms, or nil.
function Hwtcon:get_powerdown_delay()
    local ok, rv = pcall(C.ioctl, Screen.fd, C.MXCFB_GET_PWRDOWN_DELAY, self.delay)
    if not ok or rv == -1 then
        logger.warn("kobodraw: reading the display power down delay failed:", ok and ffi.errno() or rv)
        return nil
    end
    return tonumber(self.delay[0])
end

-- Sets how long the display chip stays powered after the last update.
function Hwtcon:set_powerdown_delay(ms)
    self.delay[0] = ms
    local ok, rv = pcall(C.ioctl, Screen.fd, C.MXCFB_SET_PWRDOWN_DELAY, self.delay)
    if not ok or rv == -1 then
        logger.warn("kobodraw: setting the display power down delay failed:", ok and ffi.errno() or rv)
        return false
    end
    return true
end

-- The open canvas, for Canvas.current().
local open_canvas = nil

-- True for a widget on top that only tells something and goes by itself
-- or at a touch: a toast, an info message, a notification. The pen
-- dismisses it over the canvas; the ink on a book page writes under it.
local function is_toast(w)
    local mt = getmetatable(w)
    return w.toast or mt == InfoMessage or mt == Notification or false
end

-- Who gets the pen. Returns "canvas" when the canvas is the topmost
-- visible widget, "toast" and the widget when a toast or info message is on
-- top (the pen dismisses it), and "other" when a dialog or menu that takes
-- input is on top (the pen acts like a finger there).
local function pen_target(canvas)
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if not w.invisible then
            if w == canvas then
                return "canvas"
            end
            if is_toast(w) then
                return "toast", w
            end
            return "other"
        end
    end
    return "other"
end

local Canvas = InputContainer:extend{
    name = "kobodraw_canvas",
    covers_fullscreen = true,
    modal = true,
    dithered = true,
    -- Set by the caller.
    note = nil,
    store = nil,
    sync = nil,
    settings = nil,
    -- on_notes(rotation): called after the Notes or Delete button closed
    -- the note, with the rotation to put back (see close_for_list).
    on_notes = nil,
    -- The rotation to put back when the note closes, or nil to leave the
    -- screen as it is. The first turn sets it; a note opened from the notes
    -- list gets the one the list was handed.
    rotation_before = nil,
    -- Called after the note was closed with the Close button or the back key.
    on_exit = nil,
    -- Called when the canvas closed, after the note was saved (optional).
    on_closed = nil,
    -- Opens KOReader's top menu, or nil when there is none.
    on_menu = nil,
    -- on_share(note, ids): shares the note, or the elements with the ids,
    -- by email (share_ui.lua); nil hides Share on the side bar and in the
    -- selection's menu.
    on_share = nil,
    -- pick_mac(after): with more than one paired Mac, asks which one to use
    -- (SyncNow:pick_mac, which also offers to find a Mac or type an
    -- address), calls after() once picked and returns true; false
    -- otherwise. A long press on the sync cell uses it.
    pick_mac = nil,
    -- ask_where(after): asks the same question after a tap on the sync
    -- cell found no Mac answering, even with a single paired Mac, and
    -- calls after() once another Mac or address was chosen. nil asks
    -- nothing.
    ask_where = nil,
    -- The place in the book the note was opened from (book.lua), when it
    -- was opened from a book: the first element drawn gets a page stamp
    -- with it. nil otherwise.
    stamp_ref = nil,
    -- on_goto(ref): called after the note closed to go to a place in a
    -- book; nil when that is not offered.
    on_goto = nil,
    -- The id of a card (cards.lua) to show on the card screen at once, or
    -- nil for the whole note.
    card_id = nil,
    -- For a page note opened beside its page in the reader: the pages of
    -- the book (page_notes.lua, canvas_pages.lua), which the page keys
    -- turn. nil for every other note.
    pages = nil,
}

Canvas.is_toast = is_toast

-- Writes a line to KOReader's log only when the debug logging setting is on.
function Canvas:dbg(...)
    if not self.debug_log then
        return
    end
    logger.info(...)
end

-- Like dbg for a format string; the line is only built when it is logged.
function Canvas:dbgf(fmt, ...)
    if not self.debug_log then
        return
    end
    logger.info(string.format(fmt, ...))
end

local function new_pen_state()
    return {
        down = false, mode = nil, slot = 0, last_seen = -math.huge, last_power = -math.huge,
        -- True while the pen that closed a toast is still touching.
        dismissing = false,
        raw_x = 0, raw_y = 0,
        last_sx = 0, last_sy = 0, start_sx = 0, start_sy = 0, moved = false,
        -- The stroke being drawn: the element without its points
        -- (start_stroke), its colours, widths and the top of the area it
        -- may paint into.
        stroke = nil, color = nil, live_color = nil, color_hex = nil,
        stroke_width = 0, pixel_w = 1, top = 0, left = 0,
        last_redraw = 0, preview_x = 0, preview_y = 0, preview_w = 0, preview_h = 0,
        erase_cx = 0, erase_cy = 0,
        -- True once the eraser erased something in this contact, so a held
        -- eraser removes no picture any more (erase_hold).
        erased = false,
        -- What an entry of the selection's menu does when the pen lifts,
        -- { sel, act } (from_menu), or nil.
        menu_on_lift = nil,
        -- Where the pictures are on the screen, taken at the pen down for
        -- live ink and the lasso line (Canvas:over_pictures): x, y, w, h
        -- for each of picture_count pictures, one flat list reused.
        pictures = {}, picture_count = 0,
    }
end

local function new_gesture_state()
    return {
        pan_start = nil, zoom_start = nil, anchor_x = 0, anchor_y = 0,
        -- True from touch down until the finger first drags the canvas.
        fresh = false,
        -- Finger travel since touch down at the moment the current pan
        -- started.
        base_x = 0, base_y = 0,
        -- True while the screen shows a fast drag frame instead of a clean
        -- render of the current view.
        rough = false,
        -- During a drag, the view the canvas buffer shows (see drag_frame),
        -- and whether its pictures are boxes there.
        frame_view = nil,
        frame_boxes = false,
        -- True while a drag frame is scheduled.
        frame_due = false,
        -- Drag frames sent since the drag began.
        frames = 0,
        -- True when a picture showed on the screen as the drag or zoom
        -- began (gesture_starts): the refresh that ends it uses the colour
        -- waveforms then, even when no picture shows at its end.
        colour = false,
    }
end

-- Drag refresh settings to modes; "a2" was the A2 of older versions and
-- "a2_pen" the A2 pen mode drag of 0.4.1 (A2 with the handwriting flag,
-- measured slower than A2 without it), which the fastest mode replaces.
local DRAG_MODES = { fast = "fast", du = "du", a2_fast = "a2_fast", off = "off", a2 = "fast", a2_pen = "a2_fast" }

-- Rects that wait for the panel are sent with the live ink refresh (pixels
-- that changed, then the clean refresh), as a drag frame (the frames of a
-- selection drag, DU like the live ink refresh) or with AUTO (the
-- toolbar); a rect where several wait gets the kind ranked highest here.
-- AUTO also shows grey.
local WAIT_RANKS = { du = 1, frame = 2, gentle = 3 }

-- The kind of update (inflight.lua) a live ink refresh mode sends: as live
-- ink, which goes out over whatever runs and can be held back by the
-- driver, and for a rect that waited until nothing ran over it, which
-- takes the waveform's own time. "picture" is the AUTO update that goes
-- out over a picture whatever the mode (send_over_pictures); as live ink
-- it has an estimate of its own, so the time held back ink took never
-- paces the toolbar or the gentle clean refresh.
local LIVE_KINDS = { du = "du", a2 = "a2", a2_pen = "a2", ui = "gentle", picture = "auto" }
local WAITED_KINDS = { du = "frame_du", a2 = "frame_a2", a2_pen = "frame_a2", ui = "gentle", picture = "gentle" }

-- The refresh settings, by setting key, each with the function that reads
-- it into the refresh state.
local REFRESH_SETTINGS = {
    refresh_mode = function(r, s) r.mode = s:get("refresh_mode") end,
    refresh_every = function(r, s) r.every = max(1, s:get("refresh_every")) end,
    refresh_interval_ms = function(r, s) r.interval = s:get("refresh_interval_ms") / 1000 end,
    cleanup_delay_ms = function(r, s) r.cleanup_delay = s:get("cleanup_delay_ms") / 1000 end,
    cleanup_mode = function(r, s) r.cleanup_mode = s:get("cleanup_mode") or "full" end,
    display_pwrdown_delay = function(r, s) r.pwrdown_delay = s:get("display_pwrdown_delay") end,
    live_black = function(r, s) r.live_black = s:get("live_black") and true or false end,
    gesture_end_refresh = function(r, s) r.gesture_end_mode = s:get("gesture_end_refresh") or "full" end,
    drag_refresh = function(r, s) r.drag_mode = DRAG_MODES[s:get("drag_refresh")] or "a2_fast" end,
    live_dither = function(r, s) r.dither = s:get("live_dither") and true or nil end,
}

-- Reads the refresh settings into the refresh state `r`: all of them, or
-- only the one under `key`. Without direct driver access the A2 pen mode
-- falls back to DU.
function Canvas:read_refresh_settings(r, key)
    Canvas.read_live_settings(r, self.settings, self.hwtcon, key)
end

-- Reads the refresh settings into `r` as read_refresh_settings does, for
-- the driver `hw` (nil without direct driver access).
function Canvas.read_live_settings(r, settings, hw, key)
    for k, read in pairs(REFRESH_SETTINGS) do
        if key == nil or key == k then
            read(r, settings)
        end
    end
    if r.mode == "a2_pen" and not hw then
        r.mode = "du"
    end
end

-- The driver for live ink outside the canvas (page_ink.lua), as the
-- canvas takes it: none when Screen updates through KOReader is on.
function Canvas.live_hwtcon(settings)
    return not settings:get("koreader_updates") and Canvas.new_hwtcon() or nil
end

-- Live refresh settings, the pending live refresh rect, and the area that
-- waits for a clean refresh.
function Canvas:new_refresh_state()
    local r = {
        -- Pending live refresh rect, its sample count and when it was last sent.
        x = 0, y = 0, w = 0, h = 0, pending = 0, last = 0,
        -- Time of the last update sent to the display.
        last_update = -math.huge,
        -- Area to clean once the pen has been away a while, and whether
        -- coloured ink is in it.
        cx = 0, cy = 0, cw = 0, ch = 0, color = false,
        -- Rects whose pixels are in the framebuffer and that wait until
        -- the updates running over them are done (see inflight.lua): areas
        -- whose pixels changed (not only gained ink), to go out with DU,
        -- and toolbar repaints, to go out with AUTO.
        waiting = Inflight.Waiting.new(WAIT_RANKS),
        -- A refresh of the whole screen that waits likewise, and how it
        -- goes out (see show_canvas).
        show = false, show_flash = false, show_colored = false, show_fallback = nil,
    }
    self:read_refresh_settings(r)
    return r
end

-- How the diagnostics line names the way touch is told from hover.
function Canvas:contact_mode()
    if not self.use_slot_id then
        return "pressure"
    end
    return Device:isEmulator() and "id (emulator)" or "id (setting)"
end

-- Pen diagnostics: counters written by the stylus callback, drawn and
-- logged later by a scheduled task.
function Canvas:new_diag_state()
    return {
        enabled = self.settings:get("pen_diagnostics") and true or false,
        samples = 0, contacts = 0, pressure = 0, tool = -1,
        key331 = false, key332 = false, a2_rejected = false,
        contact_mode = self:contact_mode(),
        -- Counters of the current stroke, for the debug log.
        stroke_samples = 0, refreshes = 0,
        version = 0, drawn = -1, logged = -1, last_log = 0,
        face = Font:getFace("smallinfofont", 10),
    }
end

-- Functions handed to UIManager and the input layer. Each is created once,
-- so it can be scheduled and unscheduled by identity.
function Canvas:bind_tasks()
    self.stylus_fn = function(input, slot)
        local ok, handled = xpcall(self.onStylus, debug.traceback, self, input, slot)
        if ok then
            return handled
        end
        return self:pen_failed(handled)
    end
    self.cleanup_fn = function() self:cleanup_refresh() end
    self.changes_fn = function() self:flush_changes() end
    self.zoom_end_fn = function() self:finish_zoom() end
    self.settle_fn = function() self:settle() end
    self.frame_fn = function() self:due_frame() end
    self.lookup_fn = function() self:run_lookup() end
    self.drive_fn = function() self:drive_sync() end
    self.block_fn = function() self:tell_block() end
    self.where_fn = function() self:tell_unreachable() end
    self.clip_timeout_fn = function() self:clip_timeout() end
    self.buried_fn = function() self:check_buried() end
    self.covered_fn = function() self.autosaver:flush() end
    self.hover_end_fn = function() self:check_hover_end() end
    self.hold_fn = function() self:on_hold() end
    self.snap_fn = function() self:snap_fire() end
    self.diag_fn = function() self:diag_tick() end
    self.diag_draw_fn = function() self:draw_diag(true) end
    self.diag_fallback_fn = function()
        logger.warn("kobodraw: no pen pressure seen after", PenInput.NO_PRESSURE_SAMPLES,
            "samples; telling touch from hover by contact id for this session")
    end
end

-- Opens the display driver for direct updates, or returns nil where
-- there is none. A test may replace it.
Canvas.new_hwtcon = Hwtcon.new

function Canvas:init()
    local settings = self.settings
    self.debug_log = settings:get("debug_log") and true or false
    self.view = self.note.view
    self.renderer = Renderer.new{ width_multiplier = settings:get("width_multiplier"),
        pen_multiplier = settings:get("pen_multiplier") }
    self.note.measure_text = function(el) return self.renderer:measure_text(el) end
    -- The page pattern, painted under the ink by the renderer: the
    -- note's, or on a book's canvas the book's (set_paper).
    self.renderer.paper = Paper.new(self.renderer, self.pages and self.pages:paper() or Paper.of(self.note))
    -- The document page under a page note's ink, when the canvas was
    -- given one (page_backdrop.lua): the canvas holds it and frees it
    -- when it closes.
    self.renderer.backdrop = self.backdrop
    self.pan_button = settings:get("pan_button")
    self.eraser_radius = settings:get("eraser_radius")
    self.use_slot_id = PenInput.by_id(settings)
    self.state = {
        tool = "pen",
        eraser_mode = settings:get("eraser_mode"),
        color = settings:get("color"),
        width = settings:get("width"),
        text_size = settings:get("text_size"),
        -- The style new elements get and the style panel shows.
        style = Style.new(settings:get("style")),
        sync = self.sync and self.sync:status() or nil,
        -- While true, finger drags, pinches and two finger taps leave the
        -- canvas alone.
        pan_lock = settings:get("pan_lock") and true or false,
        -- Which of the two toolbar bars are open.
        top_open = settings:get("show_toolbar") and true or false,
        side_open = false,
        -- While true a pen tap clicks on the computer and the pen key
        -- that pans scrolls the computer.
        mouse = false,
        can_undo = false,
        can_redo = false,
    }
    -- Direct access to the display driver, unless the owner asked for
    -- every update to go through KOReader: the way out if the direct
    -- updates misbehave on a device.
    self.hwtcon = Canvas.live_hwtcon(settings)
    self.refresh = self:new_refresh_state()
    self.pacer = self:new_pacer()
    self.inflight = self:new_inflight()
    -- Rects a drag frame uncovered, as x, y, w, h, ...
    self.exposed = {}
    PenInput.reset()
    self.raw = PenInput.raw
    self.pen = new_pen_state()
    self.gesture = new_gesture_state()
    self.diag = self:new_diag_state()
    -- Speed counters (perf.lua), only while the diagnostics are on or the
    -- speed test runs.
    self.perf = self.diag.enabled and Canvas.new_perf() or nil
    -- Pen hover streaming to the hub. `active` is true between the first
    -- hover position sent and the matching off message.
    self.hover = {
        enabled = settings:get("hover_cursor") and true or false,
        throttle = Protocol.Throttle.new(HOVER_INTERVAL),
        active = false,
    }
    -- The Selection while elements are selected, otherwise nil.
    self.selection = nil
    -- Pen taps inside the selection frame; a double tap there on a box
    -- starts write in box mode.
    self.taps = WriteBox.DoubleTap.new()
    -- While write in box mode is on: { box_id, group_ids (the groupIds its
    -- strokes get), before (ids already in that group when it started),
    -- view (the view to go back to) }. Otherwise nil. state.writing is
    -- true at the same time, for the toolbar.
    self.writing = nil
    self.points = Protocol.PointBuffer.new(8192)
    -- Live ink painters for the canvas buffer and the framebuffer.
    self.ink_canvas = Raster.target()
    self.ink_fb = Raster.target()
    self:bind_tasks()
    self.autosaver = self:new_autosaver()
    self:setup_input()
    -- The zoom a note beside a book page opened with (start_scale), taken
    -- before a book canvas opened for its free sheet jumps there.
    self.opened_scale = self:beside_page() and self.view.scale or nil
    self:setup_pages()
    self:turn_to_saved()
    -- The picture painter first, so the first render shows the pictures.
    self:setup_pictures()
    self:make_buffers()
    -- The card screen (canvas_book.lua): nil while the whole note shows.
    -- It is set up before the first render, so the whole note, with the
    -- pictures its view shows, is not drawn for nothing first.
    if self.card_id then
        self:enter_card(self.card_id, { quiet = true })
    end
    self:redraw_all()
end

-- Saves a note (the open one by default) a moment after it changed.
function Canvas:new_autosaver(note)
    return Store.Autosaver.new{
        now = os.time,
        store = self.store,
        note = note or self.note,
        delay = 2,
        schedule = function(sec, fn) UIManager:scheduleIn(sec, fn) end,
        unschedule = function(fn) UIManager:unschedule(fn) end,
        busy = function() return self:pen_near() end,
        down = function() return self.pen.down end,
        max_age = STALE_SAVE,
    }
end

-- Screen rotation. Even modes are upright, odd modes lie on their side.

-- KOReader calls the pen callback unprotected, so an error in it would end
-- KOReader. It is logged instead, the stroke in progress is dropped and the
-- owner is told once per note. The pen stays the canvas's own.
function Canvas:pen_failed(err)
    logger.err("kobodraw: the pen handler failed:", err)
    local pen = self.pen
    pen.down, pen.mode = false, nil
    pcall(self.points.clear, self.points)
    if not self.pen_failure_told then
        self.pen_failure_told = true
        UIManager:nextTick(function()
            UIManager:show(InfoMessage:new{
                text = _("The pen hit an error and the stroke was dropped. The details are in KOReader's log (crash.log)."),
                timeout = 6,
            })
        end)
    end
    return true
end

local function is_wide(mode)
    return bit.band(mode, 1) == 1
end

-- Turns the screen and remembers the rotation it had before the first
-- turn, so closing the note can put it back. One handed over by the notes
-- list stays.
function Canvas:set_rotation(mode)
    local old = Screen:getRotationMode()
    if mode == old then
        return
    end
    self.rotation_before = self.rotation_before or old
    Screen:setRotationMode(mode)
end

-- Turns the screen on its side when the last note was left that way.
-- The setting follows every turn of an open note (rotate,
-- onSetRotationMode), so a note opened from the notes list, which shows
-- the screen as the last note left it, is never turned here: an upright
-- list means the setting is off, and a sideways one needs no turn. A page
-- canvas keeps the reader's rotation, which its view was placed for.
function Canvas:turn_to_saved()
    local mode = Screen:getRotationMode()
    if self.settings:get("landscape") and not is_wide(mode) and not self.pages then
        self:set_rotation(bit.band(mode + 1, 3))
    end
end

-- Switches between upright and sideways, rebuilds the canvas for the new
-- screen size and tells the hub. In write in box mode the box is fitted to
-- the new screen; leaving the mode still brings back the view from before
-- it.
function Canvas:rotate()
    self:lift_pen()
    self:finish_pan()
    self:finish_zoom()
    local mode = Screen:getRotationMode()
    local wide = not is_wide(mode)
    self:set_rotation(bit.band(mode + (wide and 1 or -1), 3))
    self.settings:set("landscape", wide)
    self:build_buffers()
    if self.writing then
        self:fit_write_box()
        self:redraw_all()
        if self.sync then
            self.sync:send_view(self.note, true)
        end
    end
    self:paint_chrome(self.canvas_bb)
    self:send_screen_size()
    -- Rects that wait and remembered updates are in the old coordinates;
    -- the flashing repaint below shows everything.
    local r = self.refresh
    r.waiting:clear()
    r.show = false
    UIManager:unschedule(self.changes_fn)
    self:take_cleanup_area()
    self.inflight:clear()
    UIManager:setDirty(self, "full")
end

-- Puts the screen back the way it was before this note, or the notes
-- before it on the way through the notes list, turned it.
function Canvas:restore_rotation()
    local mode = self.rotation_before
    self.rotation_before = nil
    if mode and mode ~= Screen:getRotationMode() then
        Screen:setRotationMode(mode)
    end
end

-- Swallows KOReader's own rotation requests, such as tilting the device,
-- so only the Turn button turns the screen while a note is open. A
-- rotation picked in KOReader's menu over the canvas reaches the file
-- manager or reader anyway (it is broadcast) and turns the screen; the
-- canvas then keeps that rotation instead of putting the old one back when
-- it closes, since the widgets under it are laid out for the new one.
function Canvas:onSetRotationMode(mode)
    if not self.modal and type(mode) == "number" then
        self.rotation_before = nil
        self.settings:set("landscape", is_wide(mode))
    end
    return true
end

function Canvas:send_screen_size()
    if self.sync then
        self.sync:set_screen(self.sw, self.sh)
    end
end

-- (Re)creates the canvas buffer and toolbar for the current screen size
-- and draws everything into it.
function Canvas:build_buffers()
    self:make_buffers()
    self:redraw_all()
end

-- (Re)creates the canvas buffer and toolbar for the current screen size,
-- without drawing.
function Canvas:make_buffers()
    if self.canvas_bb then
        self.canvas_bb:free()
    end
    self.sw, self.sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.sw, h = self.sh }
    self:pictures_resized()
    self.canvas_bb = Blitbuffer.new(self.sw, self.sh, Screen.bb:getType())
    self.toolbar = Toolbar.new{ width = self.sw, screen_height = self.sh, renderer = self.renderer,
        icon_dir = Toolbar.icons_dir(), right = self.settings:get("bars_right") and true or false,
        book = self:beside_page() }
    if self.diag.enabled then
        self.toolbar.extra_height = DIAG_HEIGHT
    end
    if self.card then
        self:card_relayout()
        self:constrain_view()
    end
end

function Canvas:setup_input()
    local range = function() return self.dimen end
    self.ges_events = {
        Touch = { GestureRange:new{ ges = "touch", range = range } },
        Tap = { GestureRange:new{ ges = "tap", range = range } },
        Hold = { GestureRange:new{ ges = "hold", range = range } },
        HoldRelease = { GestureRange:new{ ges = "hold_release", range = range } },
        Pan = { GestureRange:new{ ges = "pan", range = range } },
        PanRelease = { GestureRange:new{ ges = "pan_release", range = range } },
        Swipe = { GestureRange:new{ ges = "swipe", range = range } },
        ZoomMove = { GestureRange:new{ ges = "inward_pan", range = range } },
        ZoomMoveOut = { GestureRange:new{ ges = "outward_pan", range = range } },
        Pinch = { GestureRange:new{ ges = "pinch", range = range } },
        Spread = { GestureRange:new{ ges = "spread", range = range } },
        TwoFingerTap = { GestureRange:new{ ges = "two_finger_tap", range = range } },
    }
    for event, ges in pairs(Canvas.GESTURE_ENDS) do
        self.ges_events[event] = { GestureRange:new{ ges = ges, range = range } }
    end
    for event, ges in pairs(Canvas.GESTURE_MOVES) do
        self.ges_events[event] = { GestureRange:new{ ges = ges, range = range } }
    end
    self.key_events = {
        Close = { { Device.input.group.Back } },
        PenButtonEraser = { { "Eraser" } },
        PenButtonHighlighter = { { "Highlighter" } },
        -- The page buttons scroll the note, or move by a page of the book
        -- in a page canvas (page_key).
        PageKeyBack = { { Device.input.group.PgBack } },
        PageKeyFwd = { { Device.input.group.PgFwd } },
    }
end

-- Speed counters on KOReader's clocks, in microseconds.
function Canvas.new_perf()
    return Perf.new{
        clock = time.monotonic or time.now,
        realtime = time.realtime,
    }
end

-- Lifecycle.

function Canvas:onShow()
    self:activate()
    UIManager:setDirty(self, "full")
end

function Canvas:activate()
    if self.active then
        return
    end
    self.active = true
    self:hook_input()
    if self.diag.enabled then
        UIManager:scheduleIn(DIAG_INTERVAL, self.diag_fn)
    end
    self:hold_power()
    self:lend_notes(true)
    self:attach_sync()
end

-- Starts receiving raw pen values and pen samples.
function Canvas:hook_input()
    open_canvas = self
    local input = Device.input
    PenInput.listen(input)
    self:log_screen_facts()
    logger.info("kobodraw: canvas open, KOReader", Version:getCurrentRevision(),
        "stylus callback", input.registerStylusCallback and "present" or "missing",
        "refresh", self.refresh.mode, "contact", self.diag.contact_mode)
    if input.registerStylusCallback then
        self.previous_stylus_callback = input.stylus_callback
        input:registerStylusCallback(self.stylus_fn)
        return
    end
    logger.warn("kobodraw: this KOReader has no stylus callback; the pen cannot draw")
    UIManager:nextTick(function()
        UIManager:show(InfoMessage:new{
            text = _("This KOReader has no stylus support. Update KOReader to 2026.07 or newer. The pen acts as a finger until then."),
        })
    end)
end

function Canvas:log_screen_facts()
    if not self.debug_log then
        return
    end
    local bb = Screen.bb
    local full = Screen.full_bb
    local r = self.refresh
    logger.info("kobodraw: screen facts",
        "bb type", bb and bb:getType(), "bb size", bb and bb:getWidth(), bb and bb:getHeight(),
        "full_bb same", tostring(full == nil or full == bb),
        "screen", Screen:getWidth(), Screen:getHeight(), "widget", self.sw, self.sh,
        "rotation", Screen:getRotationMode(), "touch rotation", Screen:getTouchRotation(),
        "fb bpp", tostring(Screen.fb_bpp), "night", tostring(Screen.night_mode),
        "kaleido", tostring(Device.hasKaleidoWfm and Device:hasKaleidoWfm()),
        "color on", tostring(Screen.isColorEnabled and Screen:isColorEnabled()),
        "hw dither", tostring(Screen.hw_dithering),
        "refresh mode", r.mode, "every", r.every, "interval s", r.interval,
        "live black", tostring(r.live_black), "dither", tostring(r.dither))
end

-- Hands the pen back to whoever had it before the canvas opened.
function Canvas:unhook_input()
    if open_canvas == self then
        open_canvas = nil
    end
    local input = Device.input
    if input.stylus_callback == self.stylus_fn then
        if self.previous_stylus_callback then
            input:registerStylusCallback(self.previous_stylus_callback)
        elseif input.unregisterStylusCallback then
            input:unregisterStylusCallback()
        end
    end
    self.previous_stylus_callback = nil
end

-- Keeps the device fast while the canvas is open: no light standby between
-- strokes. A note left open still lets KOReader's auto suspend put the
-- tablet to sleep, counted from the last touch (PenInput.used).
function Canvas:hold_power()
    UIManager:preventStandby()
    self.standby_prevented = true
    self:boost_cpu(self.settings:get("cpu_boost"))
    self:raise_powerdown_delay()
end

function Canvas:release_power()
    if self.standby_prevented then
        UIManager:allowStandby()
        self.standby_prevented = false
    end
    self:boost_cpu(false)
    self:restore_powerdown_delay()
end

-- Switches the CPU boost on (both cores, performance governor) or back to
-- the defaults; nothing when it already is that way.
function Canvas:boost_cpu(on)
    if on and not self.cpu_boosted and Device.performanceCPUGovernor then
        Device:enableCPUCores(2)
        Device:performanceCPUGovernor()
        self.cpu_boosted = true
    elseif not on and self.cpu_boosted then
        Device:defaultCPUGovernor()
        Device:enableCPUCores(1)
        self.cpu_boosted = false
    end
end

-- Tells the shared sync client which notes are in memory here while the
-- canvas is open, also while a page canvas has not attached it
-- (sync_page_note): a sync may run then too (SyncClient:sync). Closed, notes
-- are read from their files and changes go there.
function Canvas:lend_notes(open)
    local sync = self.page_sync or self.sync
    if not sync then
        return
    end
    sync.live_note = function(id) return open and self:live_note(id) or nil end
    sync.busy = function() return open and self:pen_near() end
    sync.on_remote = open and function(msg) self:on_remote(msg) end or nil
    sync.files.on_file = open and function(note_id, file_id) self:on_picture_file(note_id, file_id) end or nil
    sync.files.hold = open and function() return self:moving() end or nil
end

-- Points the shared sync client at this canvas and starts it. With
-- `later`, an unknown hub address is looked up once the pen is away
-- (run_lookup) instead of now, since a name lookup blocks: for a page note
-- told to the hub at its first stroke, while the pen may go on writing.
function Canvas:attach_sync(later)
    local sync = self.sync
    if not sync then
        return
    end
    sync.on_status = function(status) self:on_sync_status(status) end
    sync.on_due = function() self:sync_each_pass(true) end
    sync.on_background = function(msg) self:on_background(msg) end
    sync.on_clip = function(msg) self:on_clip_saved(msg) end
    if later and not sync.ip then
        self:schedule_lookup(0)
    elseif not sync:resolve_host() then
        self:schedule_lookup(LOOKUP_BACKOFF[1])
    end
    sync:note_opened(self.note)
    sync:send_view(self.note, true)
    sync:set_screen(self.sw, self.sh)
    sync:start()
    self:sync_each_pass(true)
    UIManager:scheduleIn(sync.ONLINE_CHECK_INTERVAL, self.drive_fn)
end

-- Whether KOReader's main loop runs the sync client on every pass, for
-- which it wakes 20 times a second.
function Canvas:sync_each_pass(on)
    UIManager:removeZMQ(self.sync)
    if on then
        UIManager:insertZMQ(self.sync)
    end
end

-- Once a second while the client is attached: looks for Wi-Fi and makes
-- the attempts to connect that waited for their time. Every pass runs the
-- client only while a connection is open or being opened, and when an
-- attempt is due at once (on_due), until the next look.
function Canvas:drive_sync()
    self.sync:waitEvent()
    self:sync_each_pass(self.sync:has_socket())
    UIManager:scheduleIn(self.sync.ONLINE_CHECK_INTERVAL, self.drive_fn)
end

-- The note in memory with this id: the open one, or in the column of
-- pages one of the pages held (canvas_column.lua); nil otherwise.
function Canvas:live_note(id)
    if id == self.note.id then
        return self.note
    end
    return self.column and self:page_note(id) or nil
end

function Canvas:detach_sync()
    local sync = self.sync
    if not sync then
        return
    end
    sync.on_background = nil
    sync.on_clip = nil
    sync.on_status = nil
    sync.on_due = nil
    self:sync_each_pass(false)
    UIManager:unschedule(self.drive_fn)
    -- One last non blocking pass to hand queued messages to the socket.
    sync:waitEvent()
    sync:stop()
end

function Canvas:deactivate()
    if not self.active then
        return
    end
    self.active = false
    self:unhook_input()
    self:release_power()
    UIManager:unschedule(self.cleanup_fn)
    UIManager:unschedule(self.changes_fn)
    UIManager:unschedule(self.hold_fn)
    UIManager:unschedule(self.snap_fn)
    UIManager:unschedule(self.zoom_end_fn)
    UIManager:unschedule(self.settle_fn)
    UIManager:unschedule(self.lookup_fn)
    UIManager:unschedule(self.block_fn)
    UIManager:unschedule(self.where_fn)
    UIManager:unschedule(self.clip_timeout_fn)
    UIManager:unschedule(self.covered_fn)
    UIManager:unschedule(self.diag_fn)
    UIManager:unschedule(self.diag_draw_fn)
    UIManager:unschedule(self.buried_fn)
    self:end_hover()
    self:detach_sync()
    self:lend_notes(false)
end

-- Keeps the display chip powered for a while after each update, so the
-- first update of a stroke does not pay for powering it up. A driver that
-- refuses the new delay is not asked again while this note is open.
function Canvas:raise_powerdown_delay()
    local hw, r = self.hwtcon, self.refresh
    local ms = r.pwrdown_delay
    if not hw or not ms or ms <= 0 or self.pwrdown_raised then
        return
    end
    if not hw.original_delay then
        local current = hw:get_powerdown_delay()
        if current and current > 0 and current < ms then
            hw.original_delay = current
        else
            hw.original_delay = Hwtcon.DEFAULT_PWRDOWN_DELAY
        end
    end
    self.pwrdown_raised = hw:set_powerdown_delay(ms)
    if not self.pwrdown_raised then
        r.pwrdown_delay = 0
    end
end

-- Puts back the delay the driver had before the canvas raised it.
function Canvas:restore_powerdown_delay()
    if not self.pwrdown_raised then
        return
    end
    self.hwtcon:set_powerdown_delay(self.hwtcon.original_delay or Hwtcon.DEFAULT_PWRDOWN_DELAY)
    self.pwrdown_raised = false
end

-- Settings changed in the menu while the note is open.
--
-- The menu covers the canvas and the pen is up while a setting changes.
-- Whatever the canvas read from a setting when it opened is read again and
-- applied in place: the note, the view, the selection, undo, write in box
-- mode, the card screen and the updates that wait for the panel stay as
-- they are. What shows on screen is repainted through show_canvas,
-- refresh_chrome and chrome_changed, which hand the repaint to UIManager
-- while the menu is on top, so the menu stays intact.

-- A refresh setting: read again into the refresh state, which keeps the
-- pending ink, the area to clean and what waits for the panel.
function Canvas:apply_refresh_setting(key)
    local r = self.refresh
    self:read_refresh_settings(r, key)
    if key == "refresh_mode" then
        -- A2 pen mode chosen again is tried again.
        self.diag.a2_rejected = false
        self.diag.version = self.diag.version + 1
    elseif key == "display_pwrdown_delay" then
        self:restore_powerdown_delay()
        self:raise_powerdown_delay()
    elseif key == "cleanup_delay_ms" and r.cw > 0 and r.ch > 0 and not self.pen.down then
        -- A clean refresh that waits goes out after the new delay, counted
        -- from when the pen left, as before.
        UIManager:unschedule(self.cleanup_fn)
        UIManager:scheduleIn(0, self.cleanup_fn)
    end
end

-- Screen updates through KOReader, switched either way: the display
-- driver is let go of (its power down delay put back) or opened again. The
-- tracker waits for its updates through the driver and the pacer times
-- frames by the tracker, so both start afresh, and the refresh settings
-- are read again since the A2 pen mode needs the driver. What waited for
-- the panel is dropped and the whole canvas shown again instead.
function Canvas:apply_driver_setting()
    local direct = not self.settings:get("koreader_updates")
    if direct == (self.hwtcon ~= nil) then
        return
    end
    if direct then
        local hw = Canvas.new_hwtcon()
        if not hw then
            return
        end
        self.hwtcon = hw
    else
        self:restore_powerdown_delay()
        self.hwtcon = nil
    end
    local r = self.refresh
    self:read_refresh_settings(r)
    r.waiting:clear()
    r.show = false
    UIManager:unschedule(self.changes_fn)
    self.inflight = self:new_inflight()
    self.pacer = self:new_pacer()
    if direct then
        self:raise_powerdown_delay()
    end
    logger.info("kobodraw: screen updates", direct and "straight to the driver" or "through KOReader")
    self:full_repaint("partial")
end

-- The pen and shape width multipliers: the whole note is drawn again.
function Canvas:apply_width_setting()
    local settings = self.settings
    self.renderer:set_multipliers(settings:get("width_multiplier"), settings:get("pen_multiplier"))
    self:full_repaint("partial")
end

-- The pen diagnostics: the line under the toolbar and the speed counters
-- appear or go.
function Canvas:apply_diag_setting()
    local d = self.diag
    local on = self.settings:get("pen_diagnostics") and true or false
    if on == d.enabled then
        return
    end
    local old = self:chrome_insets()
    d.enabled = on
    d.version = d.version + 1
    self.toolbar.extra_height = on and DIAG_HEIGHT or 0
    UIManager:unschedule(self.diag_fn)
    UIManager:unschedule(self.diag_draw_fn)
    if on then
        self.perf = self.perf or Canvas.new_perf()
        UIManager:scheduleIn(DIAG_INTERVAL, self.diag_fn)
    else
        self.perf = nil
        d.perf_text = nil
    end
    self:chrome_changed(old)
end

-- The side the bars are on: the toolbar, and all that keeps clear of it,
-- moves to the other corner at once.
function Canvas:apply_bars_setting()
    self.toolbar.right = self.settings:get("bars_right") and true or false
    if self.card then
        self:card_chrome_changed()
        return
    end
    if self.writing then
        self:fit_write_box()
        if self.sync then
            self.sync:send_view(self.note, true)
        end
    end
    self:full_repaint("partial")
end

-- The defaults new elements get: the toolbar shows them.
function Canvas:apply_ink_setting(key)
    self.state[key] = self.settings:get(key)
    self:repaint_toolbar()
end

-- What apply_settings does for each setting the canvas reads, by key.
local SETTING_APPLIERS = {
    koreader_updates = Canvas.apply_driver_setting,
    pen_multiplier = Canvas.apply_width_setting,
    width_multiplier = Canvas.apply_width_setting,
    pen_diagnostics = Canvas.apply_diag_setting,
    bars_right = Canvas.apply_bars_setting,
    page_text = function(self)
        self:full_repaint("partial")
        if self.column and self:in_column() then
            self:column_moved()
        end
    end,
    color = Canvas.apply_ink_setting,
    width = Canvas.apply_ink_setting,
    text_size = Canvas.apply_ink_setting,
    eraser_radius = function(self) self.eraser_radius = self.settings:get("eraser_radius") end,
    pan_button = function(self) self.pan_button = self.settings:get("pan_button") end,
    debug_log = function(self) self.debug_log = self.settings:get("debug_log") and true or false end,
    cpu_boost = function(self) self:boost_cpu(self.settings:get("cpu_boost")) end,
    pen_no_pressure = function(self)
        -- Turned off, the canvas watches again for a pen without pressure.
        PenInput.watch_again()
        self.use_slot_id = PenInput.by_id(self.settings)
        local d = self.diag
        d.contact_mode = self:contact_mode()
        d.version = d.version + 1
    end,
    hover_cursor = function(self)
        local hv = self.hover
        hv.enabled = self.settings:get("hover_cursor") and true or false
        if not hv.enabled then
            self:end_hover()
        end
    end,
}
for key in pairs(REFRESH_SETTINGS) do
    SETTING_APPLIERS[key] = Canvas.apply_refresh_setting
end

-- Applies the setting under `key` to the open note after the menu changed
-- it. Settings the canvas reads as it goes (snap_shapes) or does not read
-- (those for new notes, the hub) and unknown keys change nothing here.
function Canvas:apply_settings(key)
    local apply = SETTING_APPLIERS[key]
    if not (apply and self.active and self.canvas_bb) then
        return
    end
    self:dbg("kobodraw: setting changed:", key)
    apply(self, key)
end

function Canvas:save_now()
    if self.autosaver:flush() and (not self.column or self:flush_pages()) then
        return true
    end
    logger.warn("kobodraw: saving note failed", self.note.id)
    UIManager:show(InfoMessage:new{ text = _("Saving the note failed."), timeout = 3 })
    return false
end

-- Ends a stroke that is still open, as if the pen had lifted. A contact
-- of the pen key cut short like this is no tap (key_tap).
function Canvas:lift_pen()
    local pen = self.pen
    if pen.down then
        pen.moved = pen.moved or pen.mode == "pan"
        self:pen_up(now_s())
    end
end

function Canvas:onCloseWidget()
    self:lift_pen()
    self:leave_write_mode(false)
    -- The note keeps the view of the whole note.
    self:leave_card(false)
    self:deactivate()
    self:save_now()
    local last = self:last_note_id()
    if last then
        self.settings:set("last_note", last)
    end
    -- A page canvas puts the reader on the page it showed last.
    if self.pages then
        self:close_pages()
    end
    if self.canvas_bb then
        self.canvas_bb:free()
        self.canvas_bb = nil
    end
    self:free_pictures()
    if self.backdrop then
        self.backdrop:free()
    end
    if not self.keep_rotation then
        self:restore_rotation()
    end
    if self.on_closed then
        self.on_closed()
    end
end

-- Saves the note and puts the display delay back. KOReader asks every
-- widget to save before USB mode, restart or exit, which all skip
-- CloseWidget; the next pen down raises the delay again if the canvas
-- stays open.
function Canvas:onFlushSettings()
    self:lift_pen()
    self.autosaver:flush()
    if self.column then
        self:flush_pages()
    end
    -- The reader under the canvas saves its place after this.
    if self.pages then
        self.pages:follow(self:shown_page())
    end
    self:restore_powerdown_delay()
end

Canvas.onSuspend = Canvas.onFlushSettings

function Canvas:onResume()
    if not self.active then
        return
    end
    self.pen.last_power = -math.huge
    self:wake_display(now_s(), 0)
    self:raise_powerdown_delay()
    if self.sync then
        self.sync:reconnect()
    end
end

function Canvas:onNetworkConnected()
    if not (self.active and self.sync) then
        return
    end
    if self.sync.ip then
        self.sync:connect_now()
        return
    end
    self.lookup_attempt = 0
    self:schedule_lookup(0)
end

-- Host name lookups block, so they run from a scheduled task that waits
-- until the pen has been away for a second, and failed lookups retry after
-- 5, 15 and then every 60 seconds.
function Canvas:schedule_lookup(delay)
    UIManager:unschedule(self.lookup_fn)
    UIManager:scheduleIn(delay, self.lookup_fn)
end

function Canvas:run_lookup()
    if not (self.active and self.sync) or self.sync.ip then
        return
    end
    if self:pen_near() then
        self:schedule_lookup(PEN_NEAR)
        return
    end
    if self.sync:resolve_host() then
        self.lookup_attempt = 0
        self.sync:connect_now()
        return
    end
    -- The name of the Mac in use does not resolve: nobody to answer.
    self:check_sync_tap({ unreachable = true })
    self.lookup_attempt = (self.lookup_attempt or 0) + 1
    self:schedule_lookup(LOOKUP_BACKOFF[min(self.lookup_attempt, #LOOKUP_BACKOFF)])
end

function Canvas:onNetworkDisconnected()
    if self.active and self.sync then
        self.sync:mark_offline()
    end
end

-- The back key, and KOReader's Close: leaves write in box mode while it is
-- on, otherwise does what the Close button does. KOReader also sends Close
-- to every widget when it powers off or reboots, without FlushSettings and
-- then quits, so whenever the note stays open here it saves now.
function Canvas:onClose()
    if self:leave_write_mode(true) then
        self:onFlushSettings()
        return true
    end
    return self:close_or_back()
end

-- The Close button and the back key: on the card screen of a card opened
-- from the whole note, back to the whole note (saved); otherwise the note
-- closes.
function Canvas:close_or_back()
    if self.card and self.card.back_to_note and self:leave_card(true) then
        self:onFlushSettings()
        return true
    end
    return self:close_note()
end

-- Closes the note; write in box mode, when on, is left first, as the
-- widget closes.
function Canvas:close_note()
    -- With the pages in one column, a note that fails to save keeps the
    -- canvas open (save_now says so).
    if self.column and not self:save_now() then
        return true
    end
    UIManager:close(self, "full")
    if self.on_exit then
        self.on_exit()
    end
    return true
end

function Canvas:onPenButtonEraser()
    return true
end

function Canvas:onPenButtonHighlighter()
    return true
end

function Canvas:paintTo(bb, x, y)
    if not self.canvas_bb then
        return
    end
    if Screen:getWidth() ~= self.sw or Screen:getHeight() ~= self.sh then
        self:build_buffers()
        self:send_screen_size()
    end
    bb:blitFrom(self.canvas_bb, x, y, 0, 0, self.sw, self.sh)
end

-- True while the pen touches or hovers, or did within the last second.
function Canvas:pen_near()
    return self.pen.down or now_s() - self.pen.last_seen < PEN_NEAR
end

-- True while fingers pan or zoom the view.
function Canvas:moving()
    local g = self.gesture
    return g ~= nil and (g.pan_start ~= nil or g.zoom_start ~= nil)
end

-- True while the pen writes or is near, or fingers move the view: work on
-- the book's notes in the background waits then (PageNotes.pen_busy).
-- `asked`: only a pen that writes counts.
function Canvas:busy(asked)
    return self.pen.down or not asked and (self:pen_near() or self:moving())
end

-- Drawing helpers.

-- Top of the area the pen may draw into: below an open top bar.
function Canvas:drawable_top()
    return self.toolbar:top_inset(self.state)
end

-- Left edge of the area the pen may draw into: right of an open side bar
-- on the left.
function Canvas:drawable_left()
    return self.toolbar:left_inset(self.state)
end

-- Right edge of that area: left of an open side bar on the right.
function Canvas:drawable_right()
    return self.sw - self.toolbar:right_inset(self.state)
end

-- Screen distance from a point to the nearest area the pen does not draw
-- into: an open bar, the pinned header of the card screen, the toolbar
-- toggles and the Done button of write in box mode, which lie on the
-- canvas (Toolbar:clearance); 0 in one. What lies there is hidden: the
-- eraser circle never reaches it (erase_step) and the lasso does not pick
-- it. Asking allocates nothing, so the eraser asks at every step.
function Canvas:ink_clearance(sx, sy)
    local d = self.toolbar:clearance(sx, sy, self.state)
    local top = self:ink_top()
    if top > 0 then
        d = min(d, max(sy - top, 0))
    end
    return d
end

-- True when a screen point lies in the area the pen draws into, off every
-- hidden area (ink_clearance).
function Canvas:in_ink_area(sx, sy)
    return self:ink_clearance(sx, sy) > 0
end

-- Paints the toolbar parts that lie on the canvas (Toolbar:canvas_parts:
-- the corner cells and the Done button) into the canvas again where they meet
-- the screen rect x, y, w, h, after something was drawn there, so a
-- redraw, live ink, a lasso and a shape preview pass under them as under
-- the open bars. With `to_screen` the canvas also goes to the screen
-- where those parts meet the rect. The open pen menu lies on top of all of
-- them. Allocates nothing unless a part is met, so live ink asks at every
-- segment.
function Canvas:paint_chrome_over(x, y, w, h, to_screen)
    local tb, state, bb = self.toolbar, self.state, self.canvas_bb
    local first, last, done = tb:canvas_parts(x, y, w, h, state)
    local menu = tb.menu
    if not (first or done or menu) then
        return
    end
    local c = Toolbar.CELL
    local cx = tb:edge_x(0, c)
    local function show(px, py, pw, ph)
        local cx, cy, cw, ch = Geometry.rect_clip(x, y, w, h, px, py, pw, ph)
        if to_screen and cx then
            local x1, y1 = floor(cx), floor(cy)
            local x2, y2 = min(ceil(cx + cw), px + pw), min(ceil(cy + ch), py + ph)
            Screen.bb:blitFrom(bb, x1, y1, x1, y1, x2 - x1, y2 - y1)
        end
    end
    if first then
        for i = first, last do
            tb:paint_corner(bb, state, i)
        end
        show(cx, (first - 1) * c, c, (last - first + 1) * c)
    end
    if done then
        tb:paint_done(bb, state)
        local dx, dy = tb:done_xy(state)
        show(dx, dy, Toolbar.DONE_WIDTH, Toolbar.DONE_HEIGHT)
    end
    if menu then
        tb:paint_menu(bb, state)
        show(menu[1], menu[2], menu[3], menu[4])
    end
end

-- True when a screen point lies on an open bar, on a toolbar toggle or on
-- the open pen menu.
function Canvas:on_chrome(sx, sy)
    if self.toolbar:on_menu(sx, sy) then
        return true
    end
    for __, r in ipairs(self.toolbar:rects(self.state)) do
        if sx >= r[1] and sx < r[1] + r[3] and sy >= r[2] and sy < r[2] + r[4] then
            return true
        end
    end
    return false
end

-- True when no dialog, menu or toast lies over the canvas.
function Canvas:on_top()
    return pen_target(self) == "canvas"
end

-- True when a sync status says the client is connected to the Mac.
local function is_connected(status)
    return status ~= nil and status.state == "ready"
end

function Canvas:toolbar_state()
    local s = self.state
    s.can_undo = self.note:can_undo()
    s.can_redo = self.note:can_redo()
    s.has_background = self:has_screen_picture()
    s.has_menu = self.on_menu ~= nil
    s.connected = is_connected(s.sync)
    s.mouse_shown = s.connected or s.mouse
    s.can_delete_note = self.on_notes ~= nil and self:acts_on_list_note()
    s.can_share = self.on_share ~= nil and not self.card
    s.has_places = self:can_use_places()
    s.can_rename = self:can_rename()
    -- The highlighter stays on the bar on the free sheet of a book canvas,
    -- where it makes nothing, so the bar does not change as the pen moves
    -- between the sheet and a page.
    s.can_highlight = not self.card and self:book_live()
    s.has_sheet = self:in_column()
    s.has_selection = self:selection_deletable()
    s.paper = self.renderer.paper.kind
    s.paper_on = s.paper ~= "none"
    local first = self.selection and self.selection:elements()[1]
    s.style_shown = first and Style.of(first) or nil
    return s
end

-- Paints the open bars and the toolbar toggles into bb.
function Canvas:paint_chrome(bb)
    self.toolbar:paint(bb, self:toolbar_state())
end

-- The space the open bars take: the top strip's height and the side
-- strip's width, the rect of the Done button, which moves down with the
-- top bar, the rect of the selection's menu button, which keeps clear of
-- the bars, and the rect of the open pen menu.
function Canvas:chrome_insets()
    local bx, by, bw, bh = self:selection_button()
    return { top = self:drawable_top(), side = self.toolbar:side_inset(self.state),
        done = self.toolbar:done_rect(self.state), button = bx and { bx, by, bw, bh } or nil,
        menu = self.toolbar.menu }
end

-- Repaints the toolbar after it changed: a bar opened or closed, a popup
-- opened or closed, another tool, a switch. `old` holds the insets from
-- before the change. The note is rendered again only where a bar went away
-- or got smaller.
function Canvas:chrome_changed(old)
    local now = self:chrome_insets()
    if self.card and (old.top ~= now.top or old.side ~= now.side) then
        self:card_chrome_changed()
        return
    end
    if old.menu or now.menu then
        self:pen_menu_changed(old.menu)
    end
    local sw, sh, tb = self.sw, self.sh, self.toolbar
    local top, side = max(old.top, now.top), max(old.side, now.side)
    if old.top > now.top then
        self:render(0, 0, sw, old.top)
    end
    if old.side > now.side then
        self:render(tb:edge_x(0, old.side), 0, old.side, sh)
    end
    local done = old.done
    if done and not (now.done and now.done[2] == done[2]) then
        self:render(done[1], done[2], done[3], done[4])
        self:refresh_chrome(done[1], done[2], done[3], done[4])
    end
    self:paint_chrome(self.canvas_bb)
    self:paint_diag()
    if now.done then
        self:refresh_chrome(now.done[1], now.done[2], now.done[3], now.done[4])
    end
    if top > 0 then
        self:refresh_chrome(0, 0, sw, top)
    end
    self:selection_button_moved(old.button)
    if side > 0 then
        self:refresh_chrome(tb:edge_x(0, side), 0, side, sh)
    elseif top > 0 then
        self:refresh_chrome(tb:edge_x(0, Toolbar.CELL), 0, Toolbar.CELL, tb:corner_height())
    end
end

-- Repaints the pen menu after it opened, closed or changed: one refresh of
-- the rect it takes and of `old`, the rect it had before (nil when it was
-- closed), where the note is rendered again when the menu left it.
function Canvas:pen_menu_changed(old)
    local none, r = { 0, 0, 0, 0 }, self.refresh
    local a, b = old or none, self.toolbar.menu or none
    if a ~= b and old and self:render(a[1], a[2], a[3], a[4]) then
        -- The gentle refresh shows no colour; the clean one brings it back.
        r.cx, r.cy, r.cw, r.ch = Geometry.rect_union(r.cx, r.cy, r.cw, r.ch, a[1], a[2], a[3], a[4])
        r.color = true
    end
    self:paint_chrome(self.canvas_bb)
    self:paint_diag()
    self:refresh_chrome(Geometry.rect_union(a[1], a[2], a[3], a[4], b[1], b[2], b[3], b[4]))
    -- The pen that opened or pressed it held back the clean refresh.
    self:schedule_cleanup()
end

-- Opens the pen menu beside a screen point. A popup of the top bar closes
-- first.
function Canvas:open_pen_menu(sx, sy)
    local tb = self.toolbar
    if tb.popup then
        self:on_button(tb.popup)
    end
    tb:open_menu(sx, sy, self:toolbar_state())
    self:pen_menu_changed()
end

-- Closes the pen menu when it is open.
function Canvas:close_pen_menu()
    local old = self.toolbar.menu
    if old then
        self.toolbar:close_popup()
        self:pen_menu_changed(old)
    end
end

-- Renders a screen rect of the note into the canvas buffer, with the
-- selection frame and the elements being dragged on top, at the view the
-- buffer shows (see shown_view). Returns true when any painted element is
-- not black.
function Canvas:render(x, y, w, h)
    if self.card then
        return self:render_card(x, y, w, h)
    end
    local view = self:shown_view()
    local colored
    if self.column then
        colored = self:render_column(x, y, w, h, view)
    else
        colored = self.renderer:draw(self.canvas_bb, self.note, view, x, y, w, h)
    end
    if self:paint_selection(self.canvas_bb, view) then
        colored = true
    end
    return colored
end

-- Renders the whole note and the toolbar into the canvas buffer. Returns
-- true when any painted element is not black.
function Canvas:redraw_all()
    local colored = self:render(0, 0, self.sw, self.sh)
    self:paint_chrome(self.canvas_bb)
    self:paint_diag()
    return colored
end

-- Diagnostics.

function Canvas:diag_text()
    local d = self.diag
    local sync = self.state.sync and self.state.sync.state or "none"
    return string.format(
        "samples %d  contacts %d  pressure %d max %d  tool %s  key331 %s key332 %s  contact %s  refresh %s%s  sync %s",
        d.samples, d.contacts, d.pressure, self.raw.pressure_max, tostring(d.tool),
        d.key331 and "down" or "up", d.key332 and "down" or "up", d.contact_mode,
        self.refresh.mode, d.a2_rejected and " (a2_pen rejected)" or "", sync)
        .. (d.perf_text and "  " .. d.perf_text or "")
end

-- Paints the diagnostics line, right aligned, into its strip under the
-- toolbar. Returns the strip rect, or nil when nothing was painted.
function Canvas:paint_diag()
    local d = self.diag
    if not d.enabled or not self.state.top_open then
        return nil
    end
    local h = DIAG_HEIGHT
    local y = self:drawable_top() - h
    -- The strip beside the toggle column.
    local w = self.sw - Toolbar.CELL
    local x0 = self.toolbar:edge_x(Toolbar.CELL, w)
    self.canvas_bb:paintRect(x0, y, w, h, Blitbuffer.COLOR_WHITE)
    local text = self:diag_text()
    local size = RenderText:sizeUtf8Text(0, nil, d.face, text, true, false)
    local x = max(x0, x0 + w - size.x - 6)
    local baseline = y + floor((h + size.y_top - size.y_bottom) / 2)
    RenderText:renderUtf8Text(self.canvas_bb, x, baseline, d.face, text, true, false,
        Blitbuffer.COLOR_DARK_GRAY, x0 + w - x)
    d.drawn = d.version
    return 0, y, self.sw, h
end

-- Repaints the diagnostics strip on screen. Never runs while the pen is
-- down unless forced at pen up.
function Canvas:draw_diag(force)
    if not self.active or (self.pen.down and not force) then
        return
    end
    local x, y, w, h = self:paint_diag()
    if x then
        self:refresh_chrome(x, y, w, h)
    end
end

-- Runs every half second while the canvas is open: redraws the line when
-- the counters changed and logs it every 2 seconds while pen samples come in.
function Canvas:diag_tick()
    if not self.active then
        return
    end
    UIManager:scheduleIn(DIAG_INTERVAL, self.diag_fn)
    local d = self.diag
    local now = now_s()
    local perf = self.perf
    if perf and not self.pen.down then
        local text = perf:text(self.pacer.estimate)
        if text then
            d.perf_text = text
            d.version = d.version + 1
            perf:reset()
        end
    end
    if d.version ~= d.logged and now - d.last_log >= DIAG_LOG_INTERVAL then
        d.logged = d.version
        d.last_log = now
        self:dbg("kobodraw diag:", self:diag_text())
    end
    if d.version ~= d.drawn and not self.pen.down then
        self:draw_diag(false)
    end
end

-- Re-renders a screen rect of the canvas outside the open bars and copies
-- it to the framebuffer. Returns the rect clipped to that area, or nil.
function Canvas:redraw_rect(x, y, w, h)
    local sw, sh = self.sw, self.sh
    local top, left = self:drawable_top(), self:drawable_left()
    local rx, ry, rw, rh = Geometry.rect_clip(x, y, w, h, left, top, self:drawable_right() - left, sh - top)
    if not rx then
        return nil
    end
    rx, ry = floor(rx), floor(ry)
    rw, rh = min(ceil(rw) + 1, sw - rx), min(ceil(rh) + 1, sh - ry)
    if self:render(rx, ry, rw, rh) then
        self.refresh.color = true
    end
    self:paint_chrome_over(rx, ry, rw, rh)
    Screen.bb:blitFrom(self.canvas_bb, rx, ry, rx, ry, rw, rh)
    return rx, ry, rw, rh
end

-- Screen rect of a canvas box, padded by the widest visual stroke. On the
-- card screen it also covers where the pinned header shows the box with
-- its own view, so a change to the header is drawn again there.
function Canvas:box_rect(box)
    local view = self:shown_view()
    local x, y, w, h = view:box_to_screen_rect(box)
    local pad = self.renderer:widest(view.scale) + 2
    x, y, w, h = x - pad, y - pad, w + 2 * pad, h + 2 * pad
    local c = self.card
    if c then
        local hx, hy, hw, hh = c.hview:box_to_screen_rect(box)
        local hpad = self.renderer:widest(c.hview.scale) + 2
        hx, hy, hw, hh = Geometry.rect_clip(hx - hpad, hy - hpad, hw + 2 * hpad, hh + 2 * hpad,
            0, 0, self.sw, c.layout.pane[2])
        if hx then
            x, y, w, h = Geometry.rect_union(x, y, w, h, hx, hy, hw, hh)
        end
    end
    return x, y, w, h
end

-- True when a coloured element lies in the canvas box.
function Canvas:box_has_color(box)
    for __, el in ipairs(self.note:elements_in_box(box)) do
        if Style.has_color(el) then
            return true
        end
    end
    return false
end

-- Repaints the open bars and the pen menu, whose buttons show the undo and
-- sync state.
function Canvas:repaint_toolbar()
    local tb = self.toolbar
    local top, side = self:drawable_top(), tb:side_inset(self.state)
    if tb.menu then
        self:pen_menu_changed(tb.menu)
    end
    if top == 0 and side == 0 then
        return
    end
    tb:paint(self.canvas_bb, self:toolbar_state())
    if top > 0 then
        self:refresh_chrome(0, 0, self.sw, top)
    end
    if side > 0 then
        self:refresh_chrome(tb:edge_x(0, side), 0, side, self.sh)
    end
end

-- Repaints the sync cell of the open side bar and refreshes only that cell.
function Canvas:repaint_sync()
    if not self.state.side_open then
        return
    end
    self.toolbar:paint(self.canvas_bb, self:toolbar_state())
    local r = self.toolbar:side_cell_rect("sync")
    if r then
        self:refresh_chrome(r[1], r[2], r[3], r[4])
    end
end

-- Draws the whole canvas again and shows it with a flashing ("full") or
-- clean ("partial") refresh of the whole screen.
function Canvas:full_repaint(mode)
    local colored = self:redraw_all()
    self:show_canvas(mode == "full", colored, mode)
end

-- Refresh.
--
-- The one rule for every update the canvas sends itself: never over an
-- area the panel is still driving. The MTK driver would hold back the
-- colliding pixels and redraw them later with the slow colour waveform
-- (inflight.lua). Every update is remembered with its kind (note_sent),
-- and everything but live ink waits until its area is free: changed areas,
-- the frames of a selection drag and toolbar repaints in refresh.waiting,
-- the whole screen in refresh.show, the clean refresh and page drag
-- frames on their own timers. Live ink only adds black pixels to white
-- ones and goes out at once: latency comes first there. The driver holds
-- an ink update back where it lands on a running one, so it can run far
-- longer than its waveform; an update that waited for its area is
-- remembered with a kind of its own (WAITED_KINDS), so the time ink took
-- never paces the updates that wait.

-- Remembers an update of `kind` (inflight.lua) over a rect whose send call
-- just returned, with the marker it got.
function Canvas:note_sent(kind, x, y, w, h)
    local now = now_s()
    self.refresh.last_update = now
    self.inflight:sent_update(x, y, w, h, now, Screen.marker, kind)
    return now
end

-- Lets a rect whose new pixels are in the framebuffer wait until no
-- update runs over it (flush_changes), to go out with the update of
-- `kind` (WAIT_RANKS): "du" for the live ink refresh, "frame" for a drag
-- frame.
function Canvas:wait_for_panel(kind, x, y, w, h, now)
    local r = self.refresh
    -- A refresh of the whole screen that waits shows these pixels too.
    if r.show then
        return
    end
    local ax, ay, aw, ah = Geometry.align_rect(x, y, w, h, ALIGN, self.sw, self.sh)
    if ax then
        r.waiting:add(kind, ax, ay, aw, ah)
        self:flush_changes(now)
    end
end

-- Sends the fast refresh chosen in the settings for a rect and adds the
-- rect to the area that waits for a clean refresh. With `adds` the rect
-- only gained ink (live ink, the lasso line) and goes out at once;
-- otherwise its pixels changed and it waits until the updates running
-- over it are done (flush_changes), which then sends it with `waited`
-- set. A rect over a picture goes out with AUTO instead of DU or A2
-- (send_over_pictures); the UI mode is AUTO already.
function Canvas:send_fast_refresh(x, y, w, h, now, adds, waited)
    if not adds then
        self:wait_for_panel("du", x, y, w, h, now)
        return
    end
    local r = self.refresh
    local ax, ay, aw, ah = Geometry.align_rect(x, y, w, h, ALIGN, self.sw, self.sh)
    if not ax then
        return
    end
    r.cx, r.cy, r.cw, r.ch = Geometry.rect_union(r.cx, r.cy, r.cw, r.ch, ax, ay, aw, ah)
    local mode, result
    if r.mode ~= "ui" and self:over_pictures(ax, ay, aw, ah, waited) then
        mode, result = "picture", self:send_over_pictures(ax, ay, aw, ah, r.dither)
    else
        mode, result = Canvas.send_live(self.hwtcon, r, ax, ay, aw, ah)
        if result ~= "sent" then
            self.diag.a2_rejected = true
        end
    end
    local kinds = waited and WAITED_KINDS or LIVE_KINDS
    self:note_sent(kinds[mode] or kinds.du, ax, ay, aw, ah)
    if self.perf then
        self.perf:update_sent()
    end
    if self.debug_log then
        self:log_refresh(mode, result, x, y, w, h, ax, ay, aw, ah)
    end
end

-- Sends live ink of an aligned screen rect with the live ink refresh
-- mode of the refresh state `r` (r.mode, r.dither; see
-- live_refresh_state): A2 with the handwriting flag straight to the
-- driver `hw` for "a2_pen", else KOReader's A2, UI or fast (DU) refresh.
-- An A2 pen update the driver refuses goes out as DU, and r.mode is DU
-- from then on. Returns the mode sent and how it went, for the log. The
-- canvas and the ink written on a book page (page_ink.lua) send live ink
-- here.
function Canvas.send_live(hw, r, ax, ay, aw, ah)
    local mode, result = r.mode, "sent"
    if mode == "a2_pen" then
        if hw and hw:send_pen(ax, ay, aw, ah, r.dither) then
            return mode, result
        end
        logger.warn("kobodraw: A2 pen update rejected, using DU from now on")
        r.mode, mode, result = "du", "du", "a2_pen rejected, DU sent"
    end
    if mode == "a2" then
        Screen:refreshA2(ax, ay, aw, ah, r.dither)
    elseif mode == "ui" then
        Screen:refreshUI(ax, ay, aw, ah, r.dither)
    else
        Screen:refreshFast(ax, ay, aw, ah, r.dither)
    end
    return mode, result
end

-- True when the screen rect of a fast refresh lands on a picture. Live ink
-- and the lasso line, an update about every 17 ms, test the few picture
-- rects taken at the pen down (picture_rects), without a query of the
-- note: nothing moves a picture while the pen is down, as changes from
-- the hub and arriving pictures wait until it is away. A rect that waited
-- was drawn again just before, maybe after a pan, an undo or a picture
-- that arrived, and asks the note's spatial index (shows_pictures).
function Canvas:over_pictures(x, y, w, h, waited)
    if waited then
        return self:shows_pictures(x, y, w, h)
    end
    local pen = self.pen
    local p = pen.pictures
    for i = 1, 4 * pen.picture_count, 4 do
        local px, py = p[i], p[i + 1]
        if px < x + w and x < px + p[i + 2] and py < y + h and y < py + p[i + 3] then
            return true
        end
    end
    return false
end

-- Sends a fast refresh over a picture (live ink, the lasso line, an erased
-- or otherwise changed area) as AUTO, a PARTIAL update. DU and A2 only
-- drive pixels to black or white. With Dither live refresh on, KOReader
-- asks the driver to dither DU to one bit (refresh_kobo_mtk, Y8_Y1_S),
-- which turns every grey or coloured pixel of the rect black or white;
-- without it, a picture pixel the driver processes differently than the
-- colour refresh that showed it (no colour boost, no dithering) still
-- does. So the picture showed black and white boxes around the pen until
-- the clean refresh. AUTO drives only the pixels that changed, with DU when
-- they all go to black or white and GL16 when grey levels change: on the
-- Libra Colour 307 to 322 ms instead of DU's 212 to 223. It goes straight
-- to the driver, dithered when `dither` as KOReader's "ui" refresh is,
-- without the wait for its submission that KOReader adds after every
-- partial update but DU and A2 (mxc_update); without the driver, or once
-- it refused the update, through KOReader's "ui" refresh. Returns how it
-- went out, for the log.
function Canvas:send_over_pictures(x, y, w, h, dither)
    local hw = self.hwtcon
    if hw and not hw.no_auto then
        if hw:send_gentle(x, y, w, h, dither) then
            return "AUTO direct"
        end
        logger.warn("kobodraw: direct AUTO update over a picture rejected, using refreshUI from now on")
        hw.no_auto = true
    end
    Screen:refreshUI(x, y, w, h, dither)
    return "AUTO refreshUI"
end

-- The display updates still running, by area and kind (inflight.lua). On
-- MTK Kobos the driver says when one is done.
function Canvas:new_inflight()
    local hw = self.hwtcon
    return Inflight.new{
        low = UPDATE_TIME_LOW,
        high = UPDATE_TIME_HIGH,
        wait = hw and function(marker) return hw:wait_complete(marker) end or nil,
        clock = now_s,
    }
end

-- Sends what waits for the panel once no update runs over it any more, or
-- schedules itself for when that should be: the refresh of the whole
-- screen, otherwise each waiting rect on its own. Sending earlier would
-- make the driver redraw the colliding pixels with a slow waveform after
-- the running update.
function Canvas:flush_changes(now)
    local r = self.refresh
    local waiting = r.waiting
    if not r.show and waiting.count == 0 then
        return
    end
    UIManager:unschedule(self.changes_fn)
    now = now or now_s()
    local inflight = self.inflight
    if r.show then
        local at = inflight:free_at(0, 0, self.sw, self.sh, now)
        if at > now then
            UIManager:scheduleIn(at - now, self.changes_fn)
            return
        end
        self:send_show(inflight:settle(0, 0, self.sw, self.sh, now))
        return
    end
    local next_at
    for i = 1, Inflight.Waiting.SLOTS do
        local kind, x, y, w, h = waiting:get(i)
        if kind then
            local at = inflight:free_at(x, y, w, h, now)
            if at > now then
                next_at = min(next_at or at, at)
            else
                now = inflight:settle(x, y, w, h, now)
                waiting:remove(i)
                if kind == "gentle" then
                    self:gentle_refresh(x, y, w, h, now)
                else
                    if kind == "frame" then
                        self:send_drag_rect(x, y, w, h, now)
                    else
                        self:send_fast_refresh(x, y, w, h, now, true, true)
                    end
                    if not self.pen.down then
                        -- A clean refresh that ran while this waited found
                        -- nothing to clean.
                        self:schedule_cleanup()
                    end
                end
            end
        end
    end
    if next_at then
        UIManager:scheduleIn(next_at - now, self.changes_fn)
    end
end

-- Logs live refreshes: every one of the first ten in a stroke, then one
-- in twenty-five. The physical rect is what the driver receives.
function Canvas:log_refresh(mode, result, x, y, w, h, ax, ay, aw, ah)
    local d = self.diag
    d.refreshes = d.refreshes + 1
    if d.refreshes > 10 and d.refreshes % 25 ~= 0 then
        return
    end
    local bb = Screen.full_bb or Screen.bb
    local px, py, pw, ph = bb:getPhysicalRect(ax, ay, aw, ah)
    logger.info(string.format(
        "kobodraw: refresh #%d %s %s raw %.0f,%.0f %.0fx%.0f aligned %d,%d %dx%d physical %d,%d %dx%d",
        d.refreshes, mode, result, x, y, w, h, ax, ay, aw, ah, px, py, pw, ph))
end

-- True when the pending live refresh has gathered enough samples or time.
function Canvas:refresh_due(now)
    local r = self.refresh
    return r.pending >= r.every or (r.interval > 0 and now - r.last >= r.interval)
end

-- Adds a rect to the pending live refresh and sends it once it is due.
function Canvas:queue_refresh(x, y, w, h, now)
    local r = self.refresh
    r.x, r.y, r.w, r.h = Geometry.rect_union(r.x, r.y, r.w, r.h, x, y, w, h)
    r.pending = r.pending + 1
    if self:refresh_due(now) then
        self:flush_refresh(now)
    end
end

function Canvas:flush_refresh(now)
    local r = self.refresh
    if r.pending == 0 then
        return
    end
    self:send_fast_refresh(r.x, r.y, r.w, r.h, now, true)
    r.x, r.y, r.w, r.h, r.pending, r.last = 0, 0, 0, 0, 0, now
end

function Canvas:schedule_cleanup()
    UIManager:unschedule(self.cleanup_fn)
    UIManager:scheduleIn(self.refresh.cleanup_delay, self.cleanup_fn)
end

-- Empties the area that waits for a clean refresh and returns what it was:
-- x, y, w, h and whether coloured ink was drawn in it.
function Canvas:take_cleanup_area()
    local r = self.refresh
    local x, y, w, h, colored = r.cx, r.cy, r.cw, r.ch, r.color
    r.cx, r.cy, r.cw, r.ch, r.color = 0, 0, 0, 0, false
    return x, y, w, h, colored
end

-- Clean refresh of everything updated fast since the last one. It waits
-- until the pen has been away for the cleanup delay, counting hover, and
-- then until no update runs over the area any more: with a short delay it
-- would otherwise land on the last live ink updates, which run for a
-- quarter of a second and longer where the driver held one back. It never
-- blocks: on MTK Kobos it goes straight to the driver. While a dialog or
-- toast covers the canvas, UIManager repaints the area instead, so what
-- lies on top stays intact; that too waits until nothing runs there.
function Canvas:cleanup_refresh()
    local r = self.refresh
    if r.cw <= 0 or r.ch <= 0 or not self.active or r.show then
        -- A refresh of the whole screen that waits takes the area along.
        return
    end
    local now = now_s()
    if r.waiting:overlaps(r.cx, r.cy, r.cw, r.ch) then
        -- A changed area still waits for the panel; clean after it.
        self:flush_changes(now)
        UIManager:scheduleIn(FRAME_TIME_LOW, self.cleanup_fn)
        return
    end
    local idle = self.pen.down and 0 or now - self.pen.last_seen
    if idle < r.cleanup_delay then
        UIManager:scheduleIn(r.cleanup_delay - idle, self.cleanup_fn)
        return
    end
    local at = self.inflight:free_at(r.cx, r.cy, r.cw, r.ch, now)
    if at > now then
        UIManager:scheduleIn(at - now, self.cleanup_fn)
        return
    end
    now = self.inflight:settle(r.cx, r.cy, r.cw, r.ch, now)
    if not self:on_top() then
        local x, y, w, h, colored = self:take_cleanup_area()
        local mode = (colored or self:shows_pictures(x, y, w, h)) and "full" or r.cleanup_mode
        if mode ~= "off" then
            UIManager:setDirty(self, mode == "gentle" and "ui" or "partial", region(x, y, w, h))
        end
        return
    end
    local x, y, w, h, colored = self:take_cleanup_area()
    colored = colored or self:shows_pictures(x, y, w, h)
    -- Colour only shows with the full refresh. With "off", plain black ink
    -- keeps what the fast refresh drew: pure black for Excalidraw's near
    -- black #1e1e1e when live ink is pure black, which looks the same.
    local mode = colored and "full" or r.cleanup_mode
    if mode == "off" then
        return
    end
    if r.live_black and self.canvas_bb then
        Screen.bb:blitFrom(self.canvas_bb, x, y, x, y, w, h)
    end
    if mode == "gentle" then
        self:gentle_refresh(x, y, w, h, now)
        return
    end
    local kind = colored and colour_waveforms() and "clean_color" or "clean"
    if self.hwtcon then
        self:wake_display(now, 0)
        if self.hwtcon:send_clean(x, y, w, h, colored) then
            self:note_sent(kind, x, y, w, h)
            self:dbgf("kobodraw: cleanup refresh direct %s rect %d,%d %dx%d",
                colored and "GLRC16" or "GLR16", x, y, w, h)
            return
        end
        logger.warn("kobodraw: direct cleanup update rejected, using refreshPartial")
    end
    self:dbgf("kobodraw: cleanup refresh refreshPartial rect %d,%d %dx%d", x, y, w, h)
    Screen:refreshPartial(x, y, w, h, true)
    self:note_sent(kind, x, y, w, h)
end

-- The gentle refresh (AUTO partial) of a rect whose pixels are already in
-- the framebuffer: straight to the driver when possible, otherwise
-- KOReader's "ui" refresh, which is the same update on MTK Kobos. The
-- clean refresh of black ink with the Gentle setting and the toolbar use
-- it.
function Canvas:gentle_refresh(x, y, w, h, now)
    if self.hwtcon then
        self:wake_display(now, 0)
        if self.hwtcon:send_gentle(x, y, w, h) then
            self:note_sent("gentle", x, y, w, h)
            self:dbgf("kobodraw: gentle refresh direct AUTO partial rect %d,%d %dx%d", x, y, w, h)
            return
        end
        logger.warn("kobodraw: direct gentle update rejected, using refreshUI")
    end
    self:dbgf("kobodraw: gentle refresh refreshUI rect %d,%d %dx%d", x, y, w, h)
    Screen:refreshUI(x, y, w, h)
    self:note_sent("gentle", x, y, w, h)
end

-- Shows a rect of the canvas buffer where the toolbar, the Done button or
-- the diagnostics line were painted again: copied to the framebuffer and
-- sent with the gentle refresh once no update runs over it, joined with
-- other rects that wait. While something covers the canvas, or there is no
-- direct driver access, UIManager repaints it with its "ui" refresh as
-- before. During a drag the next frame and the refresh that ends the drag
-- show it, and a refresh of the whole screen that waits does too.
function Canvas:refresh_chrome(x, y, w, h)
    if not (self.hwtcon and self.canvas_bb and self:on_top()) then
        UIManager:setDirty(self, "ui", region(x, y, w, h))
        return
    end
    local r = self.refresh
    if self.gesture.rough or r.show then
        return
    end
    local ax, ay, aw, ah = Geometry.align_rect(x, y, w, h, ALIGN, self.sw, self.sh)
    if not ax then
        return
    end
    Screen.bb:blitFrom(self.canvas_bb, ax, ay, ax, ay, aw, ah)
    r.waiting:add("gentle", ax, ay, aw, ah)
    self:flush_changes()
end

-- Refreshes the whole screen with what the canvas buffer holds, once no
-- update runs anywhere on it: a flashing update when `flash` is set,
-- otherwise a clean one, in colour when `colored` and the screen shows
-- colour. Changed areas, toolbar repaints and the clean refresh that wait
-- go out with it. When something covers the canvas or the driver cannot
-- be reached directly, UIManager repaints at once with the `fallback`
-- refresh type instead. Requests that come while one waits join it.
function Canvas:show_canvas(flash, colored, fallback)
    local r = self.refresh
    self:take_cleanup_area()
    r.waiting:clear()
    if not self.hwtcon or not self:on_top() then
        r.show = false
        UIManager:unschedule(self.changes_fn)
        UIManager:setDirty(self, fallback)
        return
    end
    if not r.show then
        r.show, r.show_flash, r.show_colored, r.show_fallback = true, false, false, fallback
    end
    r.show_flash = r.show_flash or flash and true or false
    r.show_colored = r.show_colored or colored and true or false
    if fallback == "full" then
        r.show_fallback = "full"
    end
    self:flush_changes()
end

-- Sends the refresh of the whole screen that show_canvas asked for.
function Canvas:send_show(now)
    local r = self.refresh
    local flash, colored, fallback = r.show_flash, r.show_colored, r.show_fallback
    r.show = false
    self:take_cleanup_area()
    r.waiting:clear()
    if not (self.active and self.canvas_bb) then
        return
    end
    if not self:on_top() then
        UIManager:setDirty(self, fallback)
        return
    end
    local sw, sh = self.sw, self.sh
    Screen.bb:blitFrom(self.canvas_bb, 0, 0, 0, 0, sw, sh)
    local hw = self.hwtcon
    self:wake_display(now, 0)
    local sent, kind
    local colour = colored and colour_waveforms()
    if flash then
        sent, kind = hw:send_full(0, 0, sw, sh, colored), colour and "flash_color" or "flash"
    else
        sent, kind = hw:send_clean(0, 0, sw, sh, colored), colour and "clean_color" or "clean"
    end
    if sent then
        self:note_sent(kind, 0, 0, sw, sh)
        return
    end
    UIManager:setDirty(self, fallback)
end

-- Wakes the e-ink power chip when no update went out for a while, so the
-- next update does not wait for it to power up. `min_gap` limits how often
-- the wake is written.
function Canvas:wake_display(now, min_gap)
    local pen = self.pen
    if not self.hwtcon or now - self.refresh.last_update < WAKE_AFTER_IDLE then
        return
    end
    if now - pen.last_power < min_gap then
        return
    end
    pen.last_power = now
    ffiUtil.writeToSysfs("fiti_power 1", "/proc/hwtcon/cmd")
end

-- Paints a pen segment in screen coordinates into the canvas and the
-- framebuffer, clipped to the area outside the open bars and under the
-- toggles and the Done button (paint_chrome_over), and queues its
-- refresh. With `continued` the start point was painted by the segment
-- before it.
function Canvas:ink_segment(x1, y1, x2, y2, now, continued)
    local pen = self.pen
    local w = pen.pixel_w
    local top, left = pen.top, pen.left
    local cw, ch = pen.right - left, self.sh - top
    local ct = Raster.bind(self.ink_canvas, self.canvas_bb, left, top, cw, ch)
    Raster.segment(ct, x1, y1, x2, y2, w, Raster.pack(pen.color), pen.color, continued)
    local ft = Raster.bind(self.ink_fb, Screen.bb, left, top, cw, ch)
    Raster.segment(ft, x1, y1, x2, y2, w, Raster.pack(pen.live_color), pen.live_color, continued)
    local half = w / 2 + 1
    local rx, ry = max(min(x1, x2) - half, left), max(min(y1, y2) - half, top)
    local rw, rh = max(x1, x2) + half - rx, max(y1, y2) + half - ry
    if rw <= 0 or rh <= 0 then
        return
    end
    self:paint_chrome_over(rx, ry, rw, rh, true)
    self:queue_refresh(rx, ry, rw, rh, now)
end

-- Stylus.

-- What the pen asks for: "pan", "erase" or nil (PenInput.button_mode).
function Canvas:button_mode(input, slot_index)
    return PenInput.button_mode(self.pan_button, input, slot_index)
end

-- Counts a pen sample for the diagnostics line.
function Canvas:count_sample(input, slot_index)
    local d, raw = self.diag, self.raw
    d.samples = d.samples + 1
    d.version = d.version + 1
    d.pressure = raw.pressure[slot_index] or 0
    d.tool = raw.tool[slot_index] or -1
    d.key331 = input.stylus_eraser_active or false
    d.key332 = input.stylus_highlighter_active or false
end

-- Switches contact detection to the contact id for a pen that has a
-- contact id but never reported pressure (PenInput.watch).
function Canvas:watch_for_missing_pressure(slot, slot_index)
    if not PenInput.watch(slot, slot_index) then
        return
    end
    self.use_slot_id = true
    self.diag.contact_mode = "id, no pressure seen"
    UIManager:nextTick(self.diag_fallback_fn)
end

-- Closes a widget, for UIManager:nextTick. A closure made in the stylus
-- callback would stop LuaJIT from compiling it (closing an upvalue is not
-- compiled), so the callback passes the widget instead.
local function close_widget(widget)
    UIManager:close(widget)
end

-- Decides whether a sample of a lifted pen belongs to the canvas. Returns
-- nil when it does, otherwise the value the stylus callback must return:
-- false hands the pen to a dialog or keyboard on top (the note is saved
-- once while it is covered), true swallows a touch that closes a toast.
-- A pen back over the uncovered canvas makes it modal again.
function Canvas:route_lifted_pen(contact)
    local target, widget = pen_target(self)
    if target == "other" then
        if not self.covered then
            self.covered = true
            UIManager:nextTick(self.covered_fn)
        end
        return false
    end
    self.covered = false
    if target == "canvas" then
        self:rearm_modal()
    end
    if target == "toast" and contact then
        self.pen.dismissing = true
        UIManager:nextTick(close_widget, widget)
        return true
    end
    return nil
end

-- Stylus callback: runs for every pen sample before gesture detection.
-- Returning true keeps the sample away from the gesture detector. The
-- speed counters, when on, time each sample.
function Canvas:onStylus(input, slot)
    local perf = self.perf
    if not perf then
        return self:handle_stylus(input, slot)
    end
    local start = perf:before_sample(slot.timev)
    local result = self:handle_stylus(input, slot)
    perf:after_sample(start, self.pen.down)
    return result
end

function Canvas:handle_stylus(input, slot)
    if not self.active then
        return false
    end
    local pen = self.pen
    local now = now_s()
    local slot_index = slot.slot or 0
    if self.diag.enabled then
        self:count_sample(input, slot_index)
    end
    -- KOReader also routes its pen slot number, which a finger can occupy.
    if PenInput.is_finger(slot_index) then
        return now - pen.last_seen < PenInput.FINGER_BLOCK
    end
    if not self.use_slot_id then
        self:watch_for_missing_pressure(slot, slot_index)
    end
    local contact = PenInput.touches(slot, slot_index, self.use_slot_id)
    if pen.dismissing then
        pen.dismissing = contact
        return true
    end
    if not pen.down then
        local handled = self:route_lifted_pen(contact)
        if handled ~= nil then
            return handled
        end
    elseif slot_index ~= pen.slot then
        return true
    end
    pen.last_seen = now
    self:pen_arrives()
    PenInput.repair_tool(slot, slot_index, input)
    local rx, ry = slot.x or pen.raw_x, slot.y or pen.raw_y
    pen.raw_x, pen.raw_y = rx, ry
    local sx, sy = rotate_touch(rx, ry, Screen:getTouchRotation(), self.sw, self.sh)
    if not contact then
        if pen.down then
            self:pen_up(now)
        else
            self:wake_display(now, HOVER_WAKE_GAP)
            if self.hover.enabled then
                self:hover_at(sx, sy, now)
            end
        end
        pen.last_sx, pen.last_sy = sx, sy
        return true
    end
    local p = PenInput.pressure(slot_index)
    local wanted = self:button_mode(input, slot_index)
    local menu = self.toolbar.menu
    if menu and not pen.down and not self.toolbar:on_menu(sx, sy) then
        -- A touch outside the pen menu closes it, like one that closes a
        -- toast: nothing more until the pen lifts.
        pen.dismissing = true
        UIManager:nextTick(self.close_pen_menu, self)
        return true
    end
    if not pen.down then
        pen.slot = slot_index
        self:pen_down(sx, sy, p, wanted, now)
        return true
    end
    -- On the pen menu the keys mean nothing: the pen that opened it still
    -- holds one.
    if wanted == "pan" and pen.mode ~= "pan" and pen.mode ~= "scroll" and not menu then
        self:pen_up(now)
        self:pen_down(sx, sy, p, wanted, now)
        -- The key came in the middle of a contact: a drag, never a tap
        -- that selects.
        pen.moved = pen.mode == "pan"
        return true
    end
    self:pen_move(sx, sy, p, now)
    return true
end

-- Pen hover.

-- Sends the hovering pen's scene position to the hub, at most every
-- HOVER_INTERVAL. Runs only while the pen is up.
function Canvas:hover_at(sx, sy, now)
    local hv = self.hover
    local sync = self.sync
    if not sync or not sync:wants_hover() or not hv.throttle:allow(now) then
        return
    end
    local cx, cy = self.view:to_canvas(sx, sy)
    sync:send({ t = "hover", note = self.note.id, x = Geometry.round(cx, 2), y = Geometry.round(cy, 2) })
    if not hv.active then
        hv.active = true
        UIManager:scheduleIn(HOVER_END, self.hover_end_fn)
    end
end

-- Ends hovering once no pen sample came for HOVER_END seconds; checks
-- again later while samples still arrive.
function Canvas:check_hover_end()
    if not self.hover.active then
        return
    end
    local idle = now_s() - self.pen.last_seen
    if idle < HOVER_END then
        UIManager:scheduleIn(HOVER_END - idle, self.hover_end_fn)
        return
    end
    self:end_hover()
end

-- Tells the hub the pen stopped hovering, once per hover.
function Canvas:end_hover()
    local hv = self.hover
    if not hv.active then
        return
    end
    hv.active = false
    hv.throttle:reset()
    UIManager:unschedule(self.hover_end_fn)
    if self.sync then
        self.sync:send({ t = "hover", note = self.note.id, off = true })
    end
end

function Canvas:pen_down(sx, sy, p, wanted, now)
    local pen, d = self.pen, self.diag
    d.refreshes = 0
    d.stroke_samples = 0
    d.contacts = d.contacts + 1
    self:dbgf("kobodraw: pen down at %.0f,%.0f pressure %.2f mode %s tool %s wanted %s",
        sx, sy, p, self.state.tool, tostring(self.raw.tool[pen.slot]), tostring(wanted))
    UIManager:unschedule(self.cleanup_fn)
    self:end_hover()
    self:raise_powerdown_delay()
    self:wake_display(now, WAKE_MIN_GAP)
    PenInput.used()
    pen.down = true
    pen.moved = false
    pen.holdable = true
    pen.erased = false
    pen.down_at = now
    pen.start_sx, pen.start_sy = sx, sy
    pen.last_sx, pen.last_sy = sx, sy
    -- In the column of pages the pen's page becomes the active one first.
    pen.mode = self:in_column() and self:column_pen_mode(sx, sy, wanted) or self:pen_mode_at(sx, sy, wanted)
    -- Live ink and the lasso line go out with AUTO where they land on a
    -- picture (over_pictures): where the pictures are is taken here, for
    -- the view and the note of this contact.
    local live = pen.mode == "draw" or pen.mode == "lasso" or pen.mode == "highlight"
    pen.picture_count = live and self:picture_rects(pen.pictures) or 0
    self:begin_pen_mode(sx, sy, p, now)
    UIManager:unschedule(self.hold_fn)
    -- Write in box mode never selects, so a resting pen keeps writing. A
    -- pen held on a toolbar button may still long press it, and a held
    -- eraser may remove a picture (erase_hold). The key that pans opens the
    -- pen menu.
    if (HOLD_MODES[pen.mode] and not self.writing) or pen.mode == "toolbar" or pen.mode == "erase"
        or pen.mode == "pan" then
        UIManager:scheduleIn(HOLD_TIME, self.hold_fn)
    end
end

-- What a pen that touches down at a screen point does: "pan", "scroll",
-- "erase", "toolbar", "none", "menu", "move", "resize", "deselect",
-- "lasso", "highlight", "draw", "text" or "shape". `wanted` is what the
-- pen keys and the eraser end ask for; on the open pen menu they ask for
-- nothing. The key that pans selects with a tap (key_tap), opens the pen
-- menu when held still (on_hold), and works the computer's mouse instead
-- while mouse mode is on. The eraser end erases anywhere the pen draws
-- (in_ink_area), never under an open bar; the eraser tool leaves the
-- toolbar and its dot alone so they can still be tapped. In write in box
-- mode the pen always draws, whatever tool is picked. While elements are
-- selected the pen moves them from inside the frame, resizes them from a
-- handle and only drops the selection anywhere else; with the Select tool
-- it draws a new lasso there, and with the eraser tool it erases
-- everywhere, as the eraser end does. On the selection's menu button it
-- acts as a button.
function Canvas:pen_mode_at(sx, sy, wanted)
    if self.toolbar:on_menu(sx, sy) then
        return "toolbar"
    end
    if wanted == "pan" and self.state.mouse then
        return "scroll"
    end
    -- The open bars and the pinned header of the card screen hide the
    -- drawing under them, which the eraser end must not reach.
    if wanted == "erase" and not self:in_ink_area(sx, sy) then
        return "none"
    end
    if wanted then
        return wanted
    end
    if self:on_chrome(sx, sy) then
        return "toolbar"
    end
    -- The pinned header of the card screen takes no ink.
    if self.card and sy < self.card.layout.pane[2] then
        return "none"
    end
    if self.writing then
        return "draw"
    end
    local tool = self.state.tool
    if self.selection then
        local part = self.selection:part_at(self.view, sx, sy, self:button_bounds())
        if part == "menu" then
            return "menu"
        end
        -- The eraser tool erases here as the eraser end does.
        if tool == "eraser" then
            return "erase"
        end
        if not part then
            return tool == "select" and "lasso" or "deselect"
        end
        return part == "inside" and "move" or "resize"
    end
    if tool == "pen" then
        return "draw"
    end
    if tool == "eraser" then
        return "erase"
    end
    if tool == "select" then
        return "lasso"
    end
    if tool == "text" then
        return "text"
    end
    if tool == "highlighter" then
        return self:can_highlight() and "highlight" or "none"
    end
    return "shape"
end

-- Starts the action of the mode the pen just went down in.
function Canvas:begin_pen_mode(sx, sy, p, now)
    local pen = self.pen
    local mode = pen.mode
    if mode == "scroll" then
        pen.scroll_dx, pen.scroll_dy, pen.scroll_sent = 0, 0, now
    elseif mode == "erase" then
        -- The eraser end and the eraser key erase even while elements are
        -- selected. The selection goes first: erasing redraws only what it
        -- removed, so the frame of an erased element would stay on screen.
        self:deselect()
        self.note:begin_group()
        local cx, cy = self.view:to_canvas(sx, sy)
        pen.erase_cx, pen.erase_cy = cx, cy
        self:erase_at(cx, cy)
    elseif mode == "draw" then
        self:start_stroke(sx, sy, p, now)
    elseif mode == "shape" then
        pen.last_redraw = 0
    elseif mode == "move" or mode == "resize" then
        self:begin_drag(sx, sy)
    elseif mode == "deselect" then
        self:deselect()
    elseif mode == "lasso" or mode == "highlight" then
        self:lasso_begin(sx, sy)
    end
end

function Canvas:start_stroke(sx, sy, p, now)
    local pen, note = self.pen, self.note
    pen.color_hex = self.state.color
    pen.color = self.renderer:color(pen.color_hex)
    pen.live_color = self.refresh.live_black and self.renderer:color("#000000") or pen.color
    pen.stroke_width = self.state.width
    -- In write in box mode the stroke joins the box's group, and is stored
    -- thin enough to show at the pen's normal width while zoomed in.
    local groups = self.writing and self.writing.group_ids
    if groups then
        pen.stroke_width = WriteBox.stroke_width(self.state.width, self.view.scale)
    end
    pen.pixel_w = self.renderer:pen_width(pen.stroke_width, self.view.scale)
    pen.top = self:ink_top()
    pen.left, pen.right = self:drawable_left(), self:drawable_right()
    local cx, cy = self.view:to_canvas(sx, sy)
    self.points:clear()
    self.points:push(cx, cy, p)
    self:ink_segment(sx, sy, sx, sy, now)
    self:snap_arm(sx, sy, now)
    -- The stroke without its points: what the hub is sent now and what the
    -- note gets when the pen lifts are both made of it (Excalidraw.piece).
    local stroke = Style.apply(Excalidraw.freedraw(note:next_id("freedraw"), pen.color_hex, pen.stroke_width,
        { cx }, { cy }, { p }, note:next_seed(), note:now_ms()), self.state.style)
    if groups then
        stroke.groupIds = Groups.copy(groups)
    end
    pen.stroke = stroke
    if self.sync then
        self.sync:stroke_begin(note.id, stroke, self.points)
    end
end

function Canvas:pen_move(sx, sy, p, now)
    local pen = self.pen
    local mode = pen.mode
    local still = sx == pen.last_sx and sy == pen.last_sy
    self.diag.stroke_samples = self.diag.stroke_samples + 1
    if not pen.moved or pen.holdable then
        local dx, dy = sx - pen.start_sx, sy - pen.start_sy
        local d2 = dx * dx + dy * dy
        pen.moved = pen.moved or d2 > TEXT_TAP_SLOP * TEXT_TAP_SLOP
        pen.holdable = pen.holdable and d2 <= HOLD_SLOP * HOLD_SLOP
    end
    if mode == "draw" then
        if still then
            -- A resting pen still gets the ink that waits for a refresh.
            if self:refresh_due(now) then
                self:flush_refresh(now)
            end
            return
        end
        local cx, cy = self.view:to_canvas(sx, sy)
        self.points:push(cx, cy, p)
        self:ink_segment(pen.last_sx, pen.last_sy, sx, sy, now, true)
        self:snap_watch(sx, sy, now)
    elseif mode == "snap" then
        self:snap_move(sx, sy, now)
    elseif mode == "erase" then
        if still then
            return
        end
        self:erase_along(sx, sy)
    elseif mode == "pan" then
        -- Until the pen leaves the spot it may still be a tap that selects
        -- (key_tap): the page stays, and then follows from where the pen
        -- went down.
        if not pen.moved then
            return
        end
        self:pan_starts()
        self.view:pan_screen(sx - pen.last_sx, sy - pen.last_sy)
        self:request_frame()
    elseif mode == "scroll" then
        pen.scroll_dx = pen.scroll_dx + sx - pen.last_sx
        pen.scroll_dy = pen.scroll_dy + sy - pen.last_sy
        -- Until the pen leaves the spot it may still be a tap that clicks.
        if pen.moved and now - pen.scroll_sent >= SCROLL_INTERVAL then
            pen.scroll_sent = now
            self:send_scroll()
        end
    elseif mode == "shape" then
        if now - pen.last_redraw >= PREVIEW_INTERVAL then
            pen.last_redraw = now
            self:preview_shape(sx, sy)
        end
    elseif mode == "move" or mode == "resize" then
        if pen.moved and now - pen.last_redraw >= PREVIEW_INTERVAL then
            pen.last_redraw = now
            self:preview_drag(sx, sy)
        end
    elseif mode == "lasso" or mode == "highlight" then
        self:lasso_move(sx, sy, now)
    end
    pen.last_sx, pen.last_sy = sx, sy
end

-- Mouse mode.

-- Sends a mouse message for the screen point where the pen went down.
function Canvas:send_mouse(kind, dx, dy)
    local sync = self.sync
    if not sync then
        return
    end
    local pen = self.pen
    local cx, cy = self.view:to_canvas(pen.start_sx, pen.start_sy)
    sync:send({ t = "mouse", note = self.note.id, kind = kind,
        x = Geometry.round(cx, 2), y = Geometry.round(cy, 2), dx = dx, dy = dy })
end

-- Sends the distance the pen moved since the last scroll message, in
-- screen pixels.
function Canvas:send_scroll()
    local pen = self.pen
    if pen.scroll_dx == 0 and pen.scroll_dy == 0 then
        return
    end
    self:send_mouse("scroll", pen.scroll_dx, pen.scroll_dy)
    pen.scroll_dx, pen.scroll_dy = 0, 0
end

-- True when the contact that just ended was a tap that clicks on the
-- computer: mouse mode is on, the pen key that pans was held (the "scroll"
-- mode), the pen did not move and it lifted quickly. Without the key the
-- pen draws as always, so mouse mode never leaves stray dots or lines.
function Canvas:is_click(mode, now)
    return mode == "scroll" and not self.pen.moved and now - self.pen.down_at <= TAP_TIME
end

-- Turns the tap that just ended into a click on the computer.
function Canvas:click()
    self:send_mouse("click")
end

-- A tap with the pen key that pans held: selects what a tap with the
-- Select tool selects there (Tools:tap_target), whatever tool is picked,
-- and drops the selection on an empty spot. On the selection's menu
-- button it opens the menu. Nothing happens where the drawing is hidden
-- (in_ink_area) or in write in box mode, which never selects. In the
-- column of pages the page under the pen becomes the active one first.
function Canvas:key_tap()
    local sx, sy = self.pen.start_sx, self.pen.start_sy
    if self.writing or not self:in_ink_area(sx, sy) then
        return
    end
    if self:on_selection_button(sx, sy) then
        self.taps:reset()
        UIManager:nextTick(self.open_selection_menu, self)
        return
    end
    self:deselect()
    if not (self:in_column() and self:column_pen_mode(sx, sy)) then
        local cx, cy = self.view:to_canvas(sx, sy)
        local el = self:tap_target(cx, cy, HOLD_REACH)
        if el then
            self:select({ el.id })
        end
    end
    self:schedule_cleanup()
end

-- Drops the stroke of a pen that has not left the spot it went down on:
-- takes it back from the hub and wipes its dot from the screen.
function Canvas:cancel_stroke()
    local pen = self.pen
    if self.sync then
        self.sync:stroke_cancel()
    end
    self.points:clear()
    local r = self.refresh
    r.x, r.y, r.w, r.h, r.pending = 0, 0, 0, 0, 0
    local pad = pen.pixel_w + max(TEXT_TAP_SLOP, HOLD_SLOP) + 2
    self:show_rect(pen.start_sx - pad, pen.start_sy - pad, 2 * pad, 2 * pad)
end

function Canvas:pen_up(now)
    local pen = self.pen
    local mode = pen.mode
    self:dbgf("kobodraw: pen up, mode %s, %d move samples, %d refreshes sent, pending %d",
        tostring(mode), self.diag.stroke_samples, self.diag.refreshes, self.refresh.pending)
    pen.down = false
    pen.mode = nil
    UIManager:unschedule(self.hold_fn)
    UIManager:unschedule(self.snap_fn)
    if self:is_click(mode, now) then
        self:click(mode)
    elseif mode == "scroll" then
        self:send_scroll()
    elseif mode == "draw" then
        self:flush_refresh(now)
        self:finish_stroke()
        self:restore_done()
        self:schedule_cleanup()
    elseif mode == "erase" then
        self.note:end_group()
        self:after_change()
        self:schedule_cleanup()
    elseif mode == "pan" then
        if pen.moved then
            self.gesture.pan_start = nil
            self:gesture_end()
        else
            self:key_tap()
        end
    elseif mode == "shape" then
        self:commit_shape(pen.last_sx, pen.last_sy)
        self:schedule_cleanup()
    elseif mode == "snap" then
        self:snap_commit()
        self:schedule_cleanup()
    elseif mode == "text" then
        if not pen.moved then
            local cx, cy = self.view:to_canvas(pen.start_sx, pen.start_sy)
            UIManager:nextTick(self.open_text_dialog, self, cx, cy)
        end
    elseif mode == "move" or mode == "resize" then
        -- Previews are throttled, so the last moves may not be shown yet;
        -- the elements land where the pen lifted.
        if pen.moved and self.selection then
            self:preview_drag(pen.last_sx, pen.last_sy)
        end
        self:finish_drag()
        self:schedule_cleanup()
        self:count_frame_tap(now)
    elseif mode == "deselect" then
        self:schedule_cleanup()
    elseif mode == "lasso" then
        self:lasso_end(HOLD_REACH)
        self:schedule_cleanup()
    elseif mode == "highlight" then
        self:highlight_end()
        self:schedule_cleanup()
    elseif mode == "toolbar" then
        -- Like a button: it acts when the pen lifts on the bars; lifted on
        -- the page it presses nothing.
        if self:on_chrome(pen.last_sx, pen.last_sy) then
            UIManager:nextTick(self.handle_tap, self, pen.last_sx, pen.last_sy)
        end
    elseif mode == "menu" then
        -- Like a toolbar button: it acts when the pen lifts on it.
        self.taps:reset()
        if self:on_selection_button(pen.last_sx, pen.last_sy) then
            UIManager:nextTick(self.open_selection_menu, self)
        end
    end
    -- An entry of the selection's menu pressed while the pen was down
    -- (from_menu). A drag has landed by now.
    local later = pen.menu_on_lift
    if later then
        pen.menu_on_lift = nil
        if self.selection == later.sel then
            later.act()
        end
    end
    if self.toolbar_dirty then
        self.toolbar_dirty = false
        self:repaint_toolbar()
    end
    -- Long writing sessions without a pause would otherwise never save.
    self.autosaver:flush_if_overdue()
    if self.diag.enabled then
        UIManager:nextTick(self.diag_draw_fn)
    end
end

function Canvas:finish_stroke()
    local pen, note = self.pen, self.note
    if self.points.count == 0 then
        return
    end
    local xs, ys, ps = self.points:lists()
    local t = pen.stroke
    local el = Excalidraw.piece(t, t.id, xs, ys, ps, t.seed, note:now_ms())
    -- One undo step with the box written into, which joins the stroke's
    -- group, and with the page stamp. Both sides get the stroke first and
    -- then the stamp: the hub holds the stroke since the pen went down.
    note:begin_group()
    self:sync_effects(self:group_write_box())
    note:apply(Ink.change({}, { el }))
    if self.sync then
        self.sync:stroke_end(el.updated)
    end
    self:place_stamp(note:bbox(el))
    note:end_group()
    if pen.color_hex ~= Ink.BLACK or self:box_has_color(note:bbox(el)) then
        self.refresh.color = true
    end
    if el.opacity ~= 100 then
        self:show_rect(self:box_rect(note:bbox(el)))
    end
    self:after_change()
    self:highlight_parentheses(el)
end

-- Marks the note changed: autosave, its updated time on the hub and the
-- undo buttons.
function Canvas:after_change()
    self.note:touch(os.time())
    self.autosaver:mark_dirty()
    if self.sync then
        self.sync:note_changed(self.note)
    elseif self.pages then
        self:sync_page_note()
    end
    local can_undo, can_redo = self.note:can_undo(), self.note:can_redo()
    if can_undo ~= self.state.can_undo or can_redo ~= self.state.can_redo then
        if self.pen.down then
            self.toolbar_dirty = true
        else
            self:repaint_toolbar()
        end
    end
end

-- Sends the protocol messages for a list of effects, and gives KOReader
-- the owner's changes to the page's highlights (highlight_effects).
function Canvas:sync_effects(effects)
    self:highlight_effects(effects)
    if not self.sync then
        return
    end
    self.sync:send_all(Ink.change_messages(self.note, effects))
end

-- Eraser.

-- The ids the eraser leaves alone, as a set: in write in box mode the box
-- and its text, which the ink is written into. Nil otherwise.
function Canvas:eraser_spares()
    local w = self.writing
    local box = w and self.note.by_id[w.box_id]
    if not box then
        return nil
    end
    local text = BoundText.text_of(self.note, box)
    return { [box.id] = true, [text and text.id or box.id] = true }
end

-- Erases what the eraser circle at a canvas point touches and tells the
-- hub. The circle shrinks where it would reach into an area the pen does
-- not draw into (ink_clearance), so what lies hidden under the open bars,
-- the toggles, the Done button and the pinned header of the card screen
-- is never erased; with its middle in one it erases nothing. Returns the
-- canvas box of what changed, or nil.
function Canvas:erase_step(cx, cy)
    local note, view = self.note, self.view
    local r = min(self.eraser_radius, self:ink_clearance(view:to_screen(cx, cy)) / view.scale)
    if r <= 0 then
        return nil
    end
    local spare = self:eraser_spares()
    local changes
    if self.state.eraser_mode == "pixel" then
        changes = note:erase_pixels(cx, cy, r, spare)
    else
        local change = note:erase_whole(cx, cy, r, spare)
        changes = change and { change } or nil
    end
    if not changes then
        return nil
    end
    -- A held eraser no longer removes a picture in this contact.
    self.pen.erased = true
    self:sync_effects(changes)
    return note:effects_box(changes)
end

-- Re-renders and refreshes the screen area of an erased canvas box.
function Canvas:show_erased(box)
    if not box then
        return
    end
    local x, y, w, h = self:redraw_rect(self:box_rect(box))
    if x then
        self:send_fast_refresh(x, y, w, h)
    end
end

function Canvas:erase_at(cx, cy)
    self:show_erased(self:erase_step(cx, cy))
end

-- Erases along the move from the last eraser point, in steps of half the
-- radius so a fast eraser does not skip strokes, then redraws everything
-- the steps erased at once. Each step keeps off the hidden areas
-- (erase_step).
function Canvas:erase_along(sx, sy)
    local pen, view = self.pen, self.view
    local cx, cy = view:to_canvas(sx, sy)
    local dx, dy = cx - pen.erase_cx, cy - pen.erase_cy
    local dist = sqrt(dx * dx + dy * dy)
    local step = max(1, self.eraser_radius / 2)
    local n = max(1, ceil(dist / step))
    local box
    for i = 1, n do
        local ex, ey = pen.erase_cx + dx * i / n, pen.erase_cy + dy * i / n
        local b = self:erase_step(ex, ey)
        if b then
            box = Geometry.box_union(box, b)
        end
    end
    pen.erase_cx, pen.erase_cy = cx, cy
    self:show_erased(box)
end

-- Shapes.

function Canvas:shape_element(sx, sy, id)
    local pen = self.pen
    local x1, y1 = self.view:to_canvas(pen.start_sx, pen.start_sy)
    local x2, y2 = self.view:to_canvas(sx, sy)
    local tool, color, width = self.state.tool, self.state.color, self.state.width
    local seed = id and self.note:next_seed() or 1
    local now_ms = self.note:now_ms()
    local el
    if tool == "rectangle" or tool == "ellipse" or tool == "diamond" then
        el = Excalidraw.box(id or "preview", tool, color, width, x1, y1, x2, y2, seed, now_ms)
    else
        el = Excalidraw.linear(id or "preview", tool, color, width, x1, y1, x2, y2, seed, now_ms)
    end
    return Style.apply(el, self.state.style)
end

-- Draws the shape being dragged after wiping the previous preview.
function Canvas:preview_shape(sx, sy)
    self:preview_element(self:shape_element(sx, sy, nil))
end

-- Draws a shape preview element after wiping the previous preview, the
-- screen rect in pen.preview_x, y, w, h, and refreshes both fast.
function Canvas:preview_element(el)
    local pen = self.pen
    local ox, oy, ow, oh = pen.preview_x, pen.preview_y, pen.preview_w, pen.preview_h
    if ow > 0 then
        self:redraw_rect(ox, oy, ow, oh)
    end
    local x, y, w, h = self:box_rect(Ink.element_bbox(el))
    local top, left = self:ink_top(), self:drawable_left()
    local iw = self:drawable_right() - left
    self.renderer:set_clip(left, top, iw, self.sh - top)
    self.renderer:draw_element(self.canvas_bb, el, self.view)
    self:paint_chrome_over(x, y, w, h)
    local cx, cy, cw, ch = Geometry.rect_clip(x, y, w, h, left, top, iw, self.sh - top)
    if cx then
        cx, cy, cw, ch = floor(cx), floor(cy), ceil(cw) + 1, ceil(ch) + 1
        Screen.bb:blitFrom(self.canvas_bb, cx, cy, cx, cy, cw, ch)
    end
    pen.preview_x, pen.preview_y, pen.preview_w, pen.preview_h = x, y, w, h
    local ux, uy, uw, uh = Geometry.rect_union(ox, oy, ow, oh, x, y, w, h)
    self:send_fast_refresh(ux, uy, uw, uh)
end

-- Forgets the shape preview and returns where it was: x, y, w, h.
function Canvas:take_shape_preview()
    local pen = self.pen
    local x, y, w, h = pen.preview_x, pen.preview_y, pen.preview_w, pen.preview_h
    pen.preview_x, pen.preview_y, pen.preview_w, pen.preview_h = 0, 0, 0, 0
    return x, y, w, h
end

-- Wipes the shape preview from the screen.
function Canvas:drop_shape_preview()
    local ox, oy, ow, oh = self:take_shape_preview()
    if ow > 0 then
        self:show_rect(ox, oy, ow, oh)
    end
end

-- Adds the shape dragged out when the pen lifts. A contact that never
-- left the reach of a tap (pen.moved, as the text tool and the selection
-- judge a tap) makes none, so a tap with a wobbling pen leaves no stray
-- dot of a shape.
function Canvas:commit_shape(sx, sy)
    local pen = self.pen
    local ox, oy, ow, oh = self:take_shape_preview()
    if not pen.moved then
        if ow > 0 then
            self:redraw_rect(ox, oy, ow, oh)
            self:send_fast_refresh(ox, oy, ow, oh)
        end
        return
    end
    self:add_shape(self:shape_element(sx, sy, self.note:next_id(self.state.tool)), ox, oy, ow, oh)
end

-- Adds a new shape to the note as one undo step and shows it in place of
-- the preview that was at the screen rect ox, oy, ow, oh.
function Canvas:add_shape(el, ox, oy, ow, oh)
    local stamped = self:place_stamp(self.note:bbox(el))
    self:sync_effects({ self.note:apply(Ink.change({}, { el })) })
    if stamped then
        self.note:end_group()
    end
    if Style.has_color(el) then
        self.refresh.color = true
    end
    local x, y, w, h = self:box_rect(Ink.element_bbox(el))
    x, y, w, h = Geometry.rect_union(ox, oy, ow, oh, x, y, w, h)
    if self:redraw_rect(x, y, w, h) then
        self:send_fast_refresh(x, y, w, h)
    end
    self:after_change()
end

-- Selection.

-- Refreshes a screen rect whose new pixels are in the framebuffer. While
-- the canvas is on top it goes out the way ink and erasing do: a fast
-- update once nothing runs over the rect (as a drag frame when `kind` is
-- "frame", see wait_for_panel), then the clean refresh that follows the
-- pen, so the canvas knows of every update over its area. Under a dialog
-- or toast UIManager repaints the rect instead, so what lies on top stays
-- intact.
function Canvas:refresh_changed(rx, ry, rw, rh, kind)
    if self.pen.down then
        self:wait_for_panel(kind or "du", rx, ry, rw, rh)
        return
    end
    if self:on_top() then
        self:wait_for_panel(kind or "du", rx, ry, rw, rh)
        self:schedule_cleanup()
        return
    end
    UIManager:setDirty(self, "ui", region(rx, ry, rw, rh))
end

-- Re-renders a screen rect and refreshes it (refresh_changed, with the
-- optional `kind`).
function Canvas:show_rect(x, y, w, h, kind)
    if not x then
        return
    end
    local rx, ry, rw, rh = self:redraw_rect(x, y, w, h)
    if not rx then
        return
    end
    self:refresh_changed(rx, ry, rw, rh, kind)
end

-- Screen rect of the selection frame, its handles, its menu button and
-- the ink of the selected elements, or nil without a selection.
function Canvas:selection_area()
    local sel = self.selection
    if not sel then
        return nil
    end
    local x, y, w, h = sel:area(self.view, self:button_bounds())
    if not x then
        return nil
    end
    local pad = self.renderer:widest(self.view.scale) + 2
    return x - pad, y - pad, w + 2 * pad, h + 2 * pad
end

-- Paints the elements being dragged and the selection frame, a dashed
-- rect with a square handle on each corner (none while the selection is
-- locked, Selection:handles), inside the renderer's clip
-- rect, at `view` (the canvas view when not given). Returns true when a
-- dragged element is not black.
function Canvas:paint_selection(bb, view)
    local sel = self.selection
    if not sel then
        return false
    end
    local r = self.renderer
    view = view or self.view
    local colored = false
    local preview = sel.preview
    if preview then
        -- A moved or resized picture is a box until the pen lifts
        -- (images.lua), and the texts of a selection with much text are
        -- a bar per line (Selection.TEXT_BARS).
        local boxes, text_bars = r.boxes, r.text_bars
        r.boxes, r.text_bars = true, preview.text_bars
        for __, el in ipairs(preview.elements) do
            r:draw_element(bb, el, view)
            colored = colored or Style.has_color(el)
        end
        r.boxes, r.text_bars = boxes, text_bars
    end
    local x, y, w, h = sel:frame(view)
    if not x then
        return colored
    end
    local black, white = r:color("#000000"), r:color("#ffffff")
    for i = 0, w - 1, 12 do
        local len = min(6, w - i)
        r:fill(bb, x + i, y, len, 2, black)
        r:fill(bb, x + i, y + h - 2, len, 2, black)
    end
    for i = 0, h - 1, 12 do
        local len = min(6, h - i)
        r:fill(bb, x, y + i, 2, len, black)
        r:fill(bb, x + w - 2, y + i, 2, len, black)
    end
    local side = Selection.HANDLE
    local half = floor(side / 2)
    for __, hd in ipairs(sel:handles(view)) do
        r:fill(bb, hd.x - half, hd.y - half, side, side, black)
        r:fill(bb, hd.x - half + 3, hd.y - half + 3, side - 6, side - 6, white)
    end
    self:paint_selection_button(bb, sel:button(view, self:button_bounds()))
    return colored
end

-- Paints the menu button of the selection at the screen rect x, y, w, h:
-- a white box with a thin black border and three black dots in a row.
function Canvas:paint_selection_button(bb, x, y, w, h)
    if not x then
        return
    end
    local r = self.renderer
    local black, white = r:color("#000000"), r:color("#ffffff")
    r:fill(bb, x, y, w, h, black)
    r:fill(bb, x + 2, y + 2, w - 4, h - 4, white)
    local cy = y + floor(h / 2)
    local step = floor(w / 4)
    for i = 1, 3 do
        local cx = x + i * step
        -- A dot of 8 pixels with its corners cut off.
        r:fill(bb, cx - 4, cy - 2, 8, 4, black)
        r:fill(bb, cx - 2, cy - 4, 4, 8, black)
        r:fill(bb, cx - 3, cy - 3, 6, 6, black)
    end
end

-- Repaints the toolbar when it shows the style of the selection, or when
-- the Delete button on the open top bar or pen menu turns on or off.
function Canvas:selection_changed()
    local s = self.state
    local delete_changed = (s.top_open or self.toolbar.menu)
        and self:selection_deletable() ~= (s.has_selection == true)
    if self.toolbar.popup ~= "style" and not delete_changed then
        return
    end
    if self.pen.down then
        self.toolbar_dirty = true
        return
    end
    self:repaint_toolbar()
end

-- Selects the elements with the given ids and shows the frame around them.
function Canvas:select(ids)
    self:deselect()
    self.selection = Selection.new(self.note, ids)
    self:show_rect(self:selection_area())
    self:selection_changed()
end

-- Drops the selection and wipes its frame.
function Canvas:deselect()
    self.taps:reset()
    if not self.selection then
        return
    end
    local x, y, w, h = self:selection_area()
    self.selection = nil
    self.renderer:hide(nil)
    self:show_rect(x, y, w, h)
    self:selection_changed()
end

-- After a change to the note that did not come from the selection (undo,
-- redo, the hub): drops the selection when none of its elements is left,
-- otherwise draws its frame again. The toolbar follows, since an open
-- style panel shows the style of the selected item.
function Canvas:check_selection()
    local sel = self.selection
    if not sel then
        return
    end
    local x, y, w, h = self:selection_area()
    if sel:prune() == 0 then
        self.selection = nil
        self:selection_changed()
        return
    end
    self:show_rect(x, y, w, h)
    self:show_rect(self:selection_area())
    self:selection_changed()
end

-- Runs when the pen has rested on one spot for HOLD_TIME: selects the top
-- element under it that is neither a picture nor locked and turns the
-- contact into a move of that element, even when the pen rests near a
-- corner of a small selection. What the pen was doing until now is
-- dropped. A pen resting on a toolbar button that has a long press (the
-- sync cell) does that instead; lifting it then does nothing more. A
-- resting eraser removes the picture under it (erase_hold). A pen resting
-- anywhere off the bars with the key that pans held opens the pen menu and
-- goes on as on a toolbar button: slid onto one and lifted, it presses it.
-- The timer fires even when the pen sends no samples while it rests.
function Canvas:on_hold()
    local pen = self.pen
    if not pen.down or not pen.holdable then
        return
    end
    if pen.mode == "toolbar" then
        local id = self.toolbar:long_press(pen.start_sx, pen.start_sy, self.state)
        if id then
            pen.mode = "held"
            self:long_press(id)
        end
        return
    end
    if pen.mode == "erase" then
        self:erase_hold()
        return
    end
    if pen.mode == "pan" then
        if not pen.moved and not self:on_chrome(pen.last_sx, pen.last_sy) then
            pen.mode = "toolbar"
            self:open_pen_menu(pen.last_sx, pen.last_sy)
        end
        return
    end
    if not HOLD_MODES[pen.mode] then
        return
    end
    local cx, cy = self.view:to_canvas(pen.start_sx, pen.start_sy)
    local el = self:element_at(cx, cy, HOLD_REACH / self.view.scale)
    if not el then
        return
    end
    if pen.mode == "draw" then
        self:cancel_stroke()
    elseif pen.mode == "shape" then
        self:drop_shape_preview()
    elseif pen.mode == "lasso" then
        self:lasso_cancel()
    end
    pen.mode = "move"
    self:select({ el.id })
    self:begin_drag(pen.last_sx, pen.last_sy, "inside")
end

-- Counts a pen contact inside the selection frame that just ended. The
-- second of two quick taps there starts write in box mode on the selected
-- rectangle, diamond or ellipse, once the stylus callback has returned.
function Canvas:count_frame_tap(now)
    local pen, sel = self.pen, self.selection
    -- The card screen keeps its own zoom, so a box is not written into
    -- there.
    if self.card or not (sel and sel:frame_contains(self.view, pen.start_sx, pen.start_sy)) then
        self.taps:reset()
        return
    end
    if not self.taps:contact(pen.start_sx, pen.start_sy, pen.down_at, now, pen.moved) then
        return
    end
    local box = sel:write_target()
    if box then
        UIManager:nextTick(function() self:enter_write_mode(box.id) end)
    end
end

-- Starts dragging `part` of the selection, or else the part under a
-- screen point.
function Canvas:begin_drag(sx, sy, part)
    local sel = self.selection
    local cx, cy = self.view:to_canvas(sx, sy)
    sel:begin_drag(part or sel:part_at(self.view, sx, sy) or "inside", cx, cy)
    self.pen.last_redraw = 0
end

-- Shows the selected elements where the drag has taken them. The screen
-- gets them as drag frames (send_drag_rect): each goes out once the panel
-- is done with the one before, which it always overlaps, showing what the
-- last preview drew.
function Canvas:preview_drag(sx, sy)
    local sel = self.selection
    local ox, oy, ow, oh = self:selection_area()
    local cx, cy = self.view:to_canvas(sx, sy)
    sel:drag_to(cx, cy, Selection.MIN_SIDE / self.view.scale, self.note:now_ms())
    self.renderer:hide(sel:hidden())
    local x, y, w, h = self:selection_area()
    if not x or not ox then
        return
    end
    local ux, uy, uw, uh = Geometry.rect_union(ox, oy, ow, oh, x, y, w, h)
    if uw * uh <= 1.5 * (ow * oh + w * h) then
        self:show_rect(ux, uy, uw, uh, "frame")
        return
    end
    -- Far apart: two rects cost less than the box around both.
    self:show_rect(ox, oy, ow, oh, "frame")
    self:show_rect(x, y, w, h, "frame")
end

-- Ends a drag: the selected elements become their dragged copies as one
-- undo step.
function Canvas:finish_drag()
    local sel = self.selection
    if not sel then
        return
    end
    local changed = sel:end_drag()
    self.renderer:hide(nil)
    if changed then
        self:replace_elements(changed)
        -- The menu button left with the first preview and shows again.
        -- replace_elements redrew the elements, the frame and its
        -- handles, so only the button's place is drawn, not the whole
        -- selection a second time.
        self:show_rect(sel:button(self.view, self:button_bounds()))
    end
end

-- Replaces elements by newer copies of themselves as one undo step, tells
-- the hub and redraws them, unless `quiet` is set because the caller
-- repaints the whole screen. `changed` is a list of { old = element, new =
-- element }. A copy that leaves its Excalidraw frame leaves the frame
-- (Note:fit_frame).
function Canvas:replace_elements(changed, quiet)
    local note = self.note
    local box
    local changes = {}
    note:begin_group()
    for i, pair in ipairs(changed) do
        note:fit_frame(pair.old, pair.new)
        box = Geometry.box_union(box, note:bbox(pair.old))
        changes[i] = note:apply(Ink.change({ pair.old }, { pair.new }, true))
        box = Geometry.box_union(box, note:bbox(pair.new))
        if Style.has_color(pair.new) then
            self.refresh.color = true
        end
    end
    note:end_group()
    self:sync_effects(changes)
    self:after_change()
    if quiet then
        return
    end
    local pad = (Selection.PAD + Selection.HANDLE) / self.view.scale
    self:show_rect(self:box_rect(Geometry.box_expand(box, pad)))
end

-- Gives every selected element that an attribute applies to a new value
-- for it, and the text inside each selected shape too, as Excalidraw
-- does: a text inside a shape is never selected on its own. A text with a
-- new size is wrapped inside its shape again, and the shape grows when the
-- text no longer fits. A locked selection keeps its style; the value is
-- still the one new elements get.
function Canvas:restyle_selection(key, value)
    local sel = self.selection
    if not sel or sel:is_locked() then
        return
    end
    local note = self.note
    local now_ms = note:now_ms()
    local changed = {}
    for __, el in ipairs(sel:with_text()) do
        local copy = Style.restyled(el, key, value, now_ms)
        if copy then
            changed[#changed + 1] = { old = el, new = copy }
        end
    end
    if key == "fontSize" then
        BoundText.refit(note, changed, note.measure_line, now_ms)
    end
    if #changed > 0 then
        -- A new stroke width or font size changes the frame, and the menu
        -- button moves with it.
        local x, y, w, h = self:selection_area()
        self:replace_elements(changed)
        self:show_rect(x, y, w, h)
        self:show_rect(self:selection_area())
    end
end

-- Text.

function Canvas:open_text_dialog(cx, cy)
    local dialog
    local function commit()
        local text = dialog:getInputText()
        UIManager:close(dialog)
        if not text or text:match("^%s*$") then
            return
        end
        self:add_text(cx, cy, text)
    end
    self.autosaver:flush()
    dialog = InputDialog:new{
        title = _("Text"),
        input = "",
        modal = true,
        enter_callback = commit,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Add"),
                    is_enter_default = true,
                    callback = commit,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Canvas:add_text(cx, cy, text)
    local note = self.note
    local el = Style.apply(Excalidraw.text(note:next_id("text"), self.state.color, cx, cy, text,
        self.state.text_size, note:next_seed(), note:now_ms()), self.state.style)
    local stamped = self:place_stamp(note:bbox(el))
    self:sync_effects({ note:apply(Ink.change({}, { el })) })
    if stamped then
        note:end_group()
    end
    local x, y, w, h = self:redraw_rect(self:box_rect(note:bbox(el)))
    if x then
        self:refresh_changed(x, y, w, h)
    end
    self:after_change()
end

-- Write in box mode: a selected rectangle, diamond or ellipse fills the
-- screen, the pen writes into it at normal hand size, and every stroke
-- joins the box's group. Fingers still pan and zoom; leaving brings back
-- the view from before.

-- Starts write in box mode on a box: drops the selection, zooms the box to
-- fill the screen and shows the Done button. A box without a group gets a
-- new group id, which it takes on with the first stroke.
function Canvas:enter_write_mode(box_id)
    local note = self.note
    local box = note.by_id[box_id]
    if self.writing or not self.active or not box or self.pen.down then
        return
    end
    local ids = Groups.ids(box)
    local group_ids = #ids > 0 and ids or { Groups.new_id() }
    local before = {}
    for __, el in ipairs(Groups.members(note, group_ids[1])) do
        before[el.id] = true
    end
    self.writing = { box_id = box_id, group_ids = group_ids, before = before, view = self.view:copy() }
    self.state.writing = true
    self.selection = nil
    self.renderer:hide(nil)
    self.taps:reset()
    self:selection_changed()
    self:fit_write_box()
    self:gesture_end()
end

-- Zooms the box of write in box mode to fill the area under the open bars
-- and the Done button, keeping its shape and a margin around it.
function Canvas:fit_write_box()
    local box = self.note.by_id[self.writing.box_id]
    if not box then
        return
    end
    local tb = self.toolbar
    local left, top, w, h = WriteBox.fit_area(self.sw, self.sh, self:drawable_top(), tb:side_inset(self.state),
        Toolbar.CELL, Toolbar.DONE_STRIP, tb.right)
    self.view:fit(self.note:bbox(box), left, top, w, h, WriteBox.MARGIN)
end

-- Puts the box of write in box mode, and its text, into the mode's group
-- when the box has no group yet. Returns the applied changes.
function Canvas:group_write_box()
    local w, note = self.writing, self.note
    local box = w and note.by_id[w.box_id]
    if not box or #Groups.ids(box) > 0 then
        return {}
    end
    local now_ms = note:now_ms()
    local text = BoundText.text_of(note, box)
    local changes = { note:apply(Ink.change({ box }, { Groups.with_ids(box, w.group_ids, now_ms) }, true)) }
    if text then
        changes[2] = note:apply(Ink.change({ text }, { Groups.with_ids(text, w.group_ids, now_ms) }, true))
    end
    return changes
end

-- Grows the box of write in box mode `w` so the ink written in the mode
-- lies inside it with WriteBox.PAD to spare, as one undo step of its own.
-- Its text is wrapped and centred again. Ink is never shrunk.
function Canvas:grow_write_box(w)
    local note = self.note
    local box = note.by_id[w.box_id]
    if not box then
        return
    end
    local text = BoundText.text_of(note, box)
    local ink = {}
    for __, el in ipairs(Groups.members(note, w.group_ids[1])) do
        if not w.before[el.id] and el.id ~= box.id and not (text and el.id == text.id) then
            ink[#ink + 1] = el
        end
    end
    local now_ms = note:now_ms()
    local grown = WriteBox.grown(box, ink, note.measure_text, now_ms)
    if not grown then
        return
    end
    local changed = { { old = box, new = grown } }
    if text then
        changed[2] = { old = text, new = Excalidraw.revised(text, now_ms) }
        BoundText.refit(note, changed, note.measure_line, now_ms)
    end
    self:replace_elements(changed, true)
end

-- Leaves write in box mode: the view from before it comes back, the box
-- grows around ink written outside it, and with `show` the whole screen is
-- repainted. Returns false when the mode was not on.
function Canvas:leave_write_mode(show)
    local w = self.writing
    if not w then
        return false
    end
    self.writing = nil
    self.state.writing = nil
    self.selection = nil
    self.renderer:hide(nil)
    self.view:set(w.view)
    self:grow_write_box(w)
    if show then
        self:gesture_end()
        return true
    end
    if self.sync then
        self.sync:send_view(self.note, true)
    end
    self.autosaver:mark_moved()
    return true
end

-- Paints the Done button again after fresh ink ran over it, on screen as
-- well, and adds it to the area that waits for the clean refresh.
function Canvas:restore_done()
    local d = self.toolbar:done_rect(self.state)
    local r = self.refresh
    if not d or r.cw <= 0 or not Geometry.rect_clip(r.cx, r.cy, r.cw, r.ch, d[1], d[2], d[3], d[4]) then
        return
    end
    self.toolbar:paint_done(self.canvas_bb, self.state)
    Screen.bb:blitFrom(self.canvas_bb, d[1], d[2], d[1], d[2], d[3], d[4])
    r.cx, r.cy, r.cw, r.ch = Geometry.rect_union(r.cx, r.cy, r.cw, r.ch, d[1], d[2], d[3], d[4])
end

-- View changes from the pen side button or fingers.

-- Marks the screen as showing a fast drag frame and arms the settle timer.
function Canvas:mark_rough()
    self.gesture.rough = true
    UIManager:unschedule(self.settle_fn)
    UIManager:scheduleIn(SETTLE_DELAY, self.settle_fn)
end

-- Runs when no drag frame came for SETTLE_DELAY: ends a pan or zoom that
-- never reported its end, so the screen does not stay in the fast waveform.
-- A pen that still holds its pan key, or a frame still waiting for the
-- panel, keeps the drag open.
function Canvas:settle()
    local g = self.gesture
    if not g.rough or not self.active then
        return
    end
    if g.frame_due or (self.pen.down and self.pen.mode == "pan") then
        UIManager:scheduleIn(SETTLE_DELAY, self.settle_fn)
        return
    end
    self:end_finger_gesture()
end

-- Ends a finger drag or zoom at once, whether or not the fingers are
-- still down: the page is drawn again at the view the fingers left.
function Canvas:end_finger_gesture()
    local g = self.gesture
    UIManager:unschedule(self.zoom_end_fn)
    g.pan_start, g.zoom_start = nil, nil
    self:gesture_end()
end

-- A finger drag or zoom still under way when the pen comes (hovering or
-- touching, before the pen goes down) ends there, since fingers no longer
-- move the page while the pen is near. Ended later, when the fingers lift
-- or the settle timer runs, it would draw the page again under a stroke
-- being written and wipe that stroke's live ink from the screen, while
-- the stroke itself went into the note. Runs for every pen sample, so it
-- only looks at the gesture until there is one.
function Canvas:pen_arrives()
    local g = self.gesture
    if self.pen.down or not (g.pan_start or g.zoom_start or g.rough) then
        return
    end
    self:end_finger_gesture()
end

-- The pacer of drag and zoom frames (pacing.lua). On MTK Kobos the frames
-- follow the tracker's estimates and the driver's waits (inflight.lua).
function Canvas:new_pacer()
    return Pacing.new{ estimate = FRAME_TIME }
end

-- The view the canvas buffer shows: during a drag the view of the last
-- frame, which trails the finger by up to a frame, otherwise the view.
function Canvas:shown_view()
    return self.gesture.frame_view or self.view
end

-- Asks for a drag or zoom frame of the current view. It is drawn at once
-- when the panel should be done with the frame before and with every other
-- update over the drag band (the first frame often follows ink, a clean
-- refresh or a toolbar repaint), otherwise as soon as it should be; moves
-- in between only change what that frame shows.
function Canvas:request_frame()
    self:constrain_view()
    local g = self.gesture
    if g.frame_due or self:skip_rough_frame() then
        return
    end
    local now = now_s()
    local top, band = self:drag_band()
    local inflight = self.inflight
    local delay = self.pacer:delay(now, inflight:free_at(0, top, self.sw, band, now), inflight:can_wait())
    if delay <= 0 then
        self:drag_frame()
        return
    end
    g.frame_due = true
    UIManager:scheduleIn(delay, self.frame_fn)
end

-- The frame request_frame put off, unless the drag ended since.
function Canvas:due_frame()
    local g = self.gesture
    if not g.frame_due then
        return
    end
    g.frame_due = false
    local pen_pan = self.pen.down and self.pen.mode == "pan"
    if self.active and (g.pan_start or g.zoom_start or pen_pan) then
        self:drag_frame()
    end
end

-- Seconds between two frames of a drag or zoom once it runs: the estimate
-- of the frames' own kind (inflight.lua) when the display driver says when
-- an update is done, FRAME_TIME otherwise. Known before the first frame,
-- unlike the pacer's, so the first gesture gets the same budget as later
-- ones.
function Canvas:frame_time()
    local inflight = self.inflight
    if inflight:can_wait() then
        local kind = self.refresh.drag_mode == "a2_fast" and "frame_a2" or "frame_du"
        return inflight.estimate[kind] or FRAME_TIME
    end
    return FRAME_TIME
end

-- One drag or zoom frame: brings the canvas buffer to the current view in
-- rough mode (black ink, no fills) and sends it with the drag refresh.
-- While only the position changes, the picture already in the buffer is
-- moved by whole pixels and only the strips it uncovered and the places
-- the toolbar covered are rendered. The first frame, a new zoom or a Mac
-- screen picture under the ink renders the whole screen.
-- The frames of a pan show a box where each picture goes; those of a
-- pinch zoom show the pictures, stretched from their copies when the zoom
-- changed (images.lua). A pan that turns into a pinch shows the pictures
-- from the frame the pinch starts, and that frame renders the whole drag
-- band, so boxes and pictures never meet in one frame.
function Canvas:drag_frame()
    local perf = self.perf
    local start = perf and perf.clock()
    local g = self.gesture
    local view, shown = self.view, g.frame_view
    local renderer = self.renderer
    local images = self.images
    if images then
        if g.frames == 0 then
            images:begin_gesture(STRETCH_SHARE * self:frame_time())
        end
        images:begin_frame()
    end
    local boxes = g.zoom_start == nil
    renderer.rough = true
    renderer.boxes = boxes
    local changed = true
    if shown and shown.scale == view.scale and g.frame_boxes == boxes and Scroll.can_shift(self.canvas_bb) then
        local s = view.scale
        local dx = floor((shown.x - view.x) * s + 0.5)
        local dy = floor((shown.y - view.y) * s + 0.5)
        if dx == 0 and dy == 0 then
            changed = false
        else
            -- The frame shows the last one moved by whole pixels, so the
            -- moved picture and the new strips fit together exactly.
            shown.x, shown.y = shown.x - dx / s, shown.y - dy / s
            self:scroll_canvas(dx, dy)
        end
    else
        g.frame_view = view:copy()
        g.frame_boxes = boxes
        local top, band = self:drag_band()
        self:render(0, top, self.sw, band)
        self:paint_chrome(self.canvas_bb)
        self:paint_diag()
    end
    renderer.rough = false
    renderer.boxes = false
    if changed then
        if images then
            images:end_frame()
        end
        local top, band = self:drag_band()
        local copy = perf and perf.clock()
        Screen.bb:blitFrom(self.canvas_bb, 0, top, 0, top, self.sw, band)
        local copied = perf and perf.clock()
        self:send_rough_frame()
        if perf then
            perf:frame_sent(start, self.frame_send_start, copy, copied)
        end
    end
end

-- Moves the canvas picture by (dx, dy) pixels and renders what that
-- uncovered: the strips at the edges and the places the moved copy of the
-- toolbar landed. The toolbar is then painted again where it belongs. On
-- the card screen only the drawing pane's band of rows moves.
function Canvas:scroll_canvas(dx, dy)
    local bb, sw = self.canvas_bb, self.sw
    local top, band = self:drag_band()
    Scroll.shift(bb, dx, dy, top, band)
    local rects = self.exposed
    for i = 0, Scroll.exposed(sw, band, dx, dy, rects, top) - 1 do
        self:render(rects[4 * i + 1], rects[4 * i + 2], rects[4 * i + 3], rects[4 * i + 4])
    end
    for __, r in ipairs(self.toolbar:rects(self.state)) do
        local x, y, w, h = Geometry.rect_clip(r[1] + dx, r[2] + dy, r[3], r[4], 0, top, sw, band)
        if x then
            self:render(x, y, w, h)
        end
    end
    self:paint_chrome(bb)
    self:paint_diag()
end

-- Sends a drag frame over a rect whose pixels are in the framebuffer, the
-- way the drag refresh says, and returns the kind of update it sent
-- (inflight.lua). On MTK Kobos "fast" sends DU straight to the driver
-- without its colour processing (CFA_SKIP), so the send call returns at
-- once and nothing waits on earlier updates; a driver that refuses the
-- flag gets the same DU without it. "a2_fast" sends A2 instead when `a2`
-- is set, also without the colour processing, and DU like "fast"
-- otherwise; a driver that refuses A2 gets "fast" frames from then on.
-- "du", "off", other devices and a driver that refused the direct update
-- send DU through KOReader. Nothing here waits for the panel: the caller
-- sends only once no update runs over the rect.
function Canvas:send_frame(x, y, w, h, now, a2)
    local r = self.refresh
    local hw = self.hwtcon
    local sent, kind = false, "frame_du"
    if hw and (r.drag_mode == "fast" or r.drag_mode == "a2_fast") then
        self:wake_display(now, 0)
        if a2 and r.drag_mode == "a2_fast" then
            sent, kind = hw:send_a2(x, y, w, h), "frame_a2"
            if not sent then
                logger.warn("kobodraw: direct A2 drag frame rejected, using fast drag frames from now on")
                r.drag_mode = "fast"
                kind = "frame_du"
            end
        end
        if not sent and not hw.no_skip then
            sent = hw:send_du(x, y, w, h, true)
            if not sent then
                logger.warn("kobodraw: drag frame without colour processing rejected, sending the processing from now on")
                hw.no_skip = true
            end
        end
        if not sent then
            sent = hw:send_du(x, y, w, h, false)
        end
        if not sent then
            logger.warn("kobodraw: direct drag frame rejected, using KOReader's DU for drags from now on")
            r.drag_mode = "du"
        end
    end
    if not sent then
        Screen:refreshFast(x, y, w, h)
    end
    return kind
end

-- A frame of a selection drag, which waited until nothing ran over its
-- (aligned) rect (flush_changes): sent as a DU drag frame (send_frame),
-- never A2, and added to the area that waits for the clean refresh. A2
-- only moves pixels between black and white, and the frame's rect reaches
-- parts of the page the clean refresh left grey or in colour, which only
-- DU turns black or white (a page drag sends its DU first frame over the
-- whole band for that).
function Canvas:send_drag_rect(x, y, w, h, now)
    local r = self.refresh
    r.cx, r.cy, r.cw, r.ch = Geometry.rect_union(r.cx, r.cy, r.cw, r.ch, x, y, w, h)
    self:note_sent(self:send_frame(x, y, w, h, now, false), x, y, w, h)
end

-- Refreshes the drag band with the drag refresh after a frame was copied
-- to the framebuffer (send_frame: with "a2_fast" a first DU frame, which
-- turns the page's greys to black or white, then A2 frames), and tells the
-- hub the view. The panel's previous frame and the other updates over the
-- band are waited for first (see Pacing and Inflight). The first frame of
-- a drag drops what waited for the panel: the frames and the refresh that
-- ends the drag show the whole band anyway, in colour when a dropped
-- refresh of the whole screen was to be.
function Canvas:send_rough_frame()
    local r = self.refresh
    local g = self.gesture
    local top, band = self:drag_band()
    local now = now_s()
    self.pacer:ready(now)
    now = self.inflight:settle(0, top, self.sw, band, now)
    if g.frames == 0 then
        g.colour = g.colour or r.show and r.show_colored
        r.waiting:clear()
        r.show = false
        UIManager:unschedule(self.changes_fn)
        self:take_cleanup_area()
    end
    if self.perf then
        -- Where the frame's time splits: rendered and copied before this,
        -- the send call after it.
        self.frame_send_start = self.perf.clock()
    end
    local kind = self:send_frame(0, top, self.sw, band, now, g.frames > 0)
    now = self:note_sent(kind, 0, top, self.sw, band)
    g.frames = g.frames + 1
    self.pacer:sent(now)
    self:mark_rough()
    if self.sync then
        self.sync:send_view(self.note, false)
    end
end

-- With the drag refresh off the page stays still while it is dragged or
-- zoomed and jumps to its new place when the drag ends. Returns true when
-- the frame must not be painted.
function Canvas:skip_rough_frame()
    if self.refresh.drag_mode ~= "off" then
        return false
    end
    self:mark_rough()
    if self.sync then
        self.sync:send_view(self.note, false)
    end
    return true
end

-- A drag or zoom begins, before the view moves: notes whether a picture
-- shows on the screen, with one query of the note's spatial index. Its
-- pixels showed colour and then go through the black and white drag
-- frames, so the refresh that ends the gesture uses the colour waveforms
-- for them too, even when the picture has left the screen by then
-- (gesture_end).
function Canvas:gesture_starts()
    local g = self.gesture
    -- The pen menu goes with the first frame, which draws all of the note.
    if self.toolbar.menu then
        self.toolbar:close_popup()
    end
    g.colour = g.colour or self:shows_pictures(0, 0, self.sw, self.sh)
end

-- A finger or the pen moves the view: begins a drag unless one runs.
-- Returns true when it did.
function Canvas:pan_starts()
    local g = self.gesture
    if g.pan_start then
        return false
    end
    self:gesture_starts()
    g.pan_start = self.view:copy()
    return true
end

-- Ends a drag or zoom: renders the note at the new view and refreshes the
-- whole screen once the last drag frame is done (show_canvas), without
-- blocking, so the pen can go on at once. The refresh flashes unless the
-- setting asks for a partial one, also while a picture shows: the clean
-- refresh without a flash drives every pixel too (the driver sends REAGL
-- and Kaleido waveforms as FULL updates) but can leave traces of what the
-- fast frames drew, such as a picture at its old place, which the flash
-- clears like the Refresh button. Colour waveforms when the screen shows
-- colour (coloured ink or a picture) or a picture showed as the gesture
-- began.
function Canvas:gesture_end()
    self:constrain_view()
    if self:in_column() then
        self:column_moved()
    end
    self:stop_gesture()
    local g = self.gesture
    local colored = self:redraw_all() or g.colour
    g.colour = false
    local partial = self.refresh.gesture_end_mode == "partial"
    self.pacer:reset()
    self:show_canvas(not partial, colored, partial and "partial" or "full")
    if self.sync then
        self.sync:send_view(self.note, true)
    end
    self.autosaver:mark_moved()
end

-- Forgets the fast frames of a drag or zoom: what gesture_end does before
-- it draws the note again.
function Canvas:stop_gesture()
    UIManager:unschedule(self.settle_fn)
    UIManager:unschedule(self.frame_fn)
    local g = self.gesture
    g.rough = false
    g.frame_due = false
    g.frame_view = nil
    g.frame_boxes = false
    g.frames = 0
    self.renderer.rough = false
    self.renderer.boxes = false
    if self.images then
        self.images:end_gesture()
    end
end

-- Called for every finger gesture event, `touch` for a finger coming down.
-- Returns true when it is the palm's and must be ignored.
function Canvas:finger_blocked(touch)
    return PenInput.palm(self.pen, now_s(), touch)
end

-- Gestures that end a contact without doing anything on the canvas, and
-- gestures that only continue one. Both keep the palm block up to date.
Canvas.GESTURE_ENDS = {
    GestureEndTwoFingerSwipe = "two_finger_swipe",
    GestureEndRotate = "rotate",
    GestureEndMultiswipe = "multiswipe",
    GestureEndDoubleTap = "double_tap",
    GestureEndTwoFingerHold = "two_finger_hold",
    GestureEndTwoFingerPanRelease = "two_finger_pan_release",
    GestureEndTwoFingerHoldRelease = "two_finger_hold_release",
    GestureEndTwoFingerHoldPanRelease = "two_finger_hold_pan_release",
    GestureEndHoldPanRelease = "hold_pan_release",
}
Canvas.GESTURE_MOVES = {
    GestureMoveTwoFingerPan = "two_finger_pan",
    GestureMoveHoldPan = "hold_pan",
    GestureMoveTwoFingerHoldPan = "two_finger_hold_pan",
}

for event in pairs(Canvas.GESTURE_ENDS) do
    Canvas["on" .. event] = function(self)
        self:finger_blocked()
        self:finish_pan()
        self:finish_zoom()
        return true
    end
end

for event in pairs(Canvas.GESTURE_MOVES) do
    Canvas["on" .. event] = function(self)
        self:finger_blocked()
        return true
    end
end

function Canvas:onTouch(__, ges)
    self:rearm_modal()
    self:finger_blocked(ges or {})
    self.gesture.fresh = true
    return true
end

-- A finger held still for half a second: a long press when it rests on a
-- toolbar button that has one.
function Canvas:onHold(__, ges)
    if self:finger_blocked() then
        return true
    end
    local id = ges and ges.pos and self.toolbar:long_press(ges.pos.x, ges.pos.y, self.state)
    if id then
        self:long_press(id)
    end
    return true
end

function Canvas:onHoldRelease()
    self:finger_blocked()
    return true
end

-- One finger drag. The view follows the finger's travel since the pan
-- started. The first pan of a contact starts at its touch down point; a
-- pan that starts later, after the app ended the one before while the
-- finger stayed down, starts where the finger is now.
function Canvas:onPan(__, ges)
    local rel = ges.relative
    if self:finger_blocked() or self.state.pan_lock or not rel then
        return true
    end
    local g = self.gesture
    if self:pan_starts() then
        g.base_x, g.base_y = 0, 0
        if not g.fresh then
            g.base_x, g.base_y = rel.x, rel.y
        end
        g.fresh = false
    end
    self.view:set(g.pan_start)
    self.view:pan_screen(rel.x - g.base_x, rel.y - g.base_y)
    self:request_frame()
    return true
end

-- Ends a finger pan. Returns true when one was in progress.
function Canvas:finish_pan()
    local g = self.gesture
    if not g.pan_start then
        return false
    end
    g.pan_start = nil
    self:gesture_end()
    return true
end

function Canvas:onPanRelease()
    self:finger_blocked()
    self:finish_pan()
    return true
end

-- Screen direction of a swipe as a unit vector.
local SWIPE_DIRECTIONS = {
    east = { 1, 0 }, west = { -1, 0 }, north = { 0, -1 }, south = { 0, 1 },
    northeast = { 0.7071, -0.7071 }, northwest = { -0.7071, -0.7071 },
    southeast = { 0.7071, 0.7071 }, southwest = { -0.7071, 0.7071 },
}

-- A quick flick ends a pan, or pans by the flick when this finger has not
-- dragged the canvas yet.
function Canvas:onSwipe(__, ges)
    local blocked = self:finger_blocked()
    if self:finish_pan() or blocked or self.state.pan_lock or not self.gesture.fresh then
        return true
    end
    local dir = SWIPE_DIRECTIONS[ges.direction]
    if not dir or not ges.distance then
        return true
    end
    self:gesture_starts()
    self.view:pan_screen(dir[1] * ges.distance, dir[2] * ges.distance)
    self:gesture_end()
    return true
end

-- Live zoom while two fingers move apart or together. The canvas point
-- under the first midpoint follows the current midpoint.
function Canvas:zoom_to(ges)
    if self:finger_blocked() or self.state.pan_lock or self.card then
        return true
    end
    if not ges.span or not ges.start_span or ges.start_span <= 0 then
        return true
    end
    local g = self.gesture
    local start_pt = ges.start_pos or ges.pos
    local cur_pt = ges.end_pos or ges.pos
    if not g.zoom_start then
        self:gesture_starts()
        g.zoom_start = self.view:copy()
        g.anchor_x, g.anchor_y = start_pt.x, start_pt.y
    end
    self.view:pinch_from(g.zoom_start, g.anchor_x, g.anchor_y, cur_pt.x, cur_pt.y, ges.span / ges.start_span)
    if self:in_column() then
        self:column_min_zoom(cur_pt.x, cur_pt.y)
    end
    self:request_frame()
    UIManager:unschedule(self.zoom_end_fn)
    UIManager:scheduleIn(0.5, self.zoom_end_fn)
    return true
end

function Canvas:finish_zoom()
    UIManager:unschedule(self.zoom_end_fn)
    if not self.gesture.zoom_start then
        return
    end
    self.gesture.zoom_start = nil
    self:gesture_end()
end

function Canvas:onZoomMove(__, ges)
    return self:zoom_to(ges)
end

Canvas.onZoomMoveOut = Canvas.onZoomMove

function Canvas:onPinch(__, ges)
    self:zoom_to(ges)
    self:finger_blocked()
    self:finish_pan()
    self:finish_zoom()
    return true
end

Canvas.onSpread = Canvas.onPinch

-- A two finger tap undoes once TAP_UNDO_DELAY has passed without the pen:
-- a palm that lands as the hand comes back to write, before the pen is
-- near enough to block it, taps like two fingers, and the pen showing up
-- (hovering or touching) in that time means it was the palm, so nothing
-- is undone. Each tap waits on its own.
function Canvas:onTwoFingerTap()
    if self:finger_blocked() or self.state.pan_lock then
        return true
    end
    local at = now_s()
    UIManager:scheduleIn(TAP_UNDO_DELAY, function() self:tap_undo(at) end)
    return true
end

-- The undo of a two finger tap at time `at`, unless the pen came since.
function Canvas:tap_undo(at)
    local pen = self.pen
    if not self.active or pen.down or pen.last_seen >= at then
        return
    end
    self:undo()
end

function Canvas:onTap(__, ges)
    if self:finger_blocked() then
        return true
    end
    self:handle_tap(ges.pos.x, ges.pos.y, true)
    return true
end

-- Toolbar.

-- A tap at a screen point, by a finger (`finger`) or by the pen on the
-- toolbar. While Lock is on, a finger tap on the page does nothing at all:
-- it neither drops the selection, nor closes a popup, nor opens a place
-- dialog. The bars, the toggles, an open popup, the Done button and the pen
-- menu lie on the toolbar's rects and still answer. While the pen menu is
-- open a tap outside it only closes it.
function Canvas:handle_tap(x, y, finger)
    if finger and self.state.pan_lock and not self:on_chrome(x, y) then
        return
    end
    local tb = self.toolbar
    if tb.popup then
        local old = self:chrome_insets()
        local value = tb:popup_hit(x, y)
        if value ~= nil then
            self:pick_popup_value(tb.popup, value)
        end
        -- The style panel stays open after a pick.
        if value ~= nil and tb.popup == "style" then
            self:chrome_changed(old)
            return
        end
        if value ~= nil or tb.menu or y >= tb.height then
            tb:close_popup()
            self:chrome_changed(old)
            return
        end
    end
    local id, stays = tb:hit(x, y, self.state)
    local menu = tb.menu
    if menu and not stays then
        self:close_pen_menu()
    end
    if id then
        self:on_button(id)
    end
    if id or menu then
        return
    end
    -- A finger on the selection's menu button; the pen opens the menu from
    -- its own "menu" mode. With Lock on a finger tap never gets here.
    if self:on_selection_button(x, y) then
        self:open_selection_menu()
        return
    end
    if self.selection and not self:on_chrome(x, y) and not self.selection:part_at(self.view, x, y) then
        self:deselect()
        return
    end
    if not self.selection and not self:on_chrome(x, y) then
        self:tap_place(x, y)
    end
end

-- Takes a value picked in a popup: it becomes the value new elements get
-- and the selected elements change to it. The page pattern changes the
-- note instead.
function Canvas:pick_popup_value(kind, value)
    if kind == "style" and value.key == "paper" then
        self:set_paper(value.value)
    elseif kind == "style" then
        self.state.style[value.key] = value.value
        self.settings:set("style", self.state.style)
        self:restyle_selection(value.key, value.value)
    elseif kind == "color" then
        self.state.color = value
        self.settings:set("color", value)
        self:restyle_selection("strokeColor", value)
    elseif self.state.tool == "text" then
        self.state.text_size = value
        self.settings:set("text_size", value)
        self:restyle_selection("fontSize", value)
    else
        self.state.width = value
        self.settings:set("width", value)
        self:restyle_selection("strokeWidth", value)
    end
end

-- Toolbar buttons that only change what the toolbar itself shows. Each
-- gets the canvas and the button id.
local CHROME_BUTTONS = {
    eraser_mode = function(self)
        self.state.eraser_mode = self.state.eraser_mode == "pixel" and "stroke" or "pixel"
        self.settings:set("eraser_mode", self.state.eraser_mode)
    end,
    color = function(self, id) self.toolbar:open_popup(id, self.state) end,
    lock = function(self)
        self.state.pan_lock = not self.state.pan_lock
        self.settings:set("pan_lock", self.state.pan_lock)
    end,
    mouse = function(self) self.state.mouse = not self.state.mouse end,
    top = function(self)
        self.toolbar:close_popup()
        self.state.top_open = not self.state.top_open
    end,
    side = function(self) self.state.side_open = not self.state.side_open end,
}
CHROME_BUTTONS.width = CHROME_BUTTONS.color
CHROME_BUTTONS.style = CHROME_BUTTONS.color
-- Picking a tool other than Select drops a selection of pictures only
-- (Selection:pictures_only).
for __, tool in ipairs({ "pen", "select", "eraser", "rectangle", "diamond", "ellipse", "line", "arrow", "text",
        "highlighter" }) do
    CHROME_BUTTONS[tool] = function(self, id)
        self.state.tool = id
        self.toolbar:close_popup()
        if id ~= "select" and self.selection and self.selection:pictures_only() then
            self:deselect()
        end
    end
end

-- Toolbar buttons that act on the note, the view or the canvas.
local ACTION_BUTTONS = {
    undo = function(self) self:undo() end,
    redo = function(self) self:redo() end,
    zoom_in = function(self) self:zoom_by(1.25) end,
    zoom_out = function(self) self:zoom_by(0.8) end,
    zoom_reset = function(self) self:zoom_middle(self:start_scale()) end,
    fit = function(self) self:fit() end,
    home = function(self) self:home() end,
    places = function(self) self:places_menu() end,
    page_up = function(self) self:page(-1) end,
    page_down = function(self) self:page(1) end,
    clear = function(self) self:confirm_clear() end,
    delete_note = function(self) self:confirm_delete_note() end,
    notes = function(self) self:leave_for_notes() end,
    rename_note = function(self) self:rename_note() end,
    share = function(self) self:share_note() end,
    sync = function(self) self:sync_now() end,
    clean = function(self)
        self:clean_pages()
        self:full_repaint("full")
    end,
    sheet = function(self) self:toggle_sheet() end,
    screenshot = function(self) self:request_screenshot() end,
    background_off = function(self) self:hide_background() end,
    rotate = function(self) self:rotate() end,
    paper = function(self) self:set_paper(Paper.next(self.renderer.paper.kind)) end,
    close = function(self) self:close_or_back() end,
    done = function(self) self:leave_write_mode(true) end,
    delete = function(self) self:delete_selection() end,
    menu = function(self)
        if self.on_menu then
            self:open_koreader_ui(self.on_menu)
        end
    end,
}
-- The Book button of a page canvas does what Close does there: back to
-- reading, on the page shown.
ACTION_BUTTONS.book = ACTION_BUTTONS.close

function Canvas:on_button(id)
    local change = CHROME_BUTTONS[id]
    if change then
        local old = self:chrome_insets()
        change(self, id)
        self:chrome_changed(old)
        return
    end
    local action = ACTION_BUTTONS[id]
    if action then
        action(self)
    end
end

-- KOReader's own UI over the canvas: the top menu and what it opens.

-- Runs `open`, which shows KOReader widgets, so that they and whatever
-- they open appear above the canvas. UIManager:show puts a widget that is
-- not modal below the modal ones, and the canvas is modal, so the
-- menu and most of what it opens would end up hidden under it. The canvas stops being modal until it is the topmost
-- widget again and the pen or a finger comes back to it (route_lifted_pen,
-- onTouch). Being modal changes nothing else in UIManager.
function Canvas:open_koreader_ui(open)
    self.autosaver:flush()
    self.modal = false
    UIManager:unschedule(self.buried_fn)
    UIManager:scheduleIn(BURIED_CHECK, self.buried_fn)
    open()
end

-- Makes the canvas modal again, once KOReader's UI on top is gone.
function Canvas:rearm_modal()
    if self.modal then
        return
    end
    self.modal = true
    UIManager:unschedule(self.buried_fn)
end

-- True when KOReader's reader or file manager lies above the canvas: a
-- book or the file browser was opened from the menu over the note.
function Canvas:reader_or_files_above()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local fm = FileManager and FileManager.instance
    local reader = ReaderUI and ReaderUI.instance
    local above = false
    for __, entry in ipairs(UIManager._window_stack) do
        local w = entry.widget
        if w == self then
            above = true
        elseif above and w ~= nil and (w == fm or w == reader) then
            return true
        end
    end
    return false
end

-- While KOReader's UI is open over the canvas: when a book or the file
-- browser opened on top, the user has left the note, so it closes (saved)
-- instead of staying hidden underneath with the pen hooked and standby
-- held off. The rotation stays as it is, since the new screen was laid
-- out for it.
function Canvas:check_buried()
    if self.modal or not self.active then
        return
    end
    if self:reader_or_files_above() then
        logger.info("kobodraw: a book or the file browser opened over the note, closing it")
        self.keep_rotation = true
        UIManager:close(self)
        return
    end
    UIManager:scheduleIn(BURIED_CHECK, self.buried_fn)
end

-- Closes the note for the notes list and leaves the screen turned as it
-- is, so the list shows the same way. Returns the rotation to put back
-- when the owner leaves kobo-draw (nil when this note never turned the
-- screen), which the list takes over. The Notes and Delete buttons and
-- Draw > Notes over the note all close it here.
function Canvas:close_for_list()
    self.keep_rotation = true
    UIManager:close(self, "full")
    return self.rotation_before
end

-- Shares the whole note by email (share_ui.lua) with its latest strokes:
-- open_koreader_ui saves first, and the note in memory is what is sent.
-- Whatever KOReader shows on the way, such as the Wi-Fi messages, shows
-- above the note.
function Canvas:share_note()
    if not self.on_share then
        return
    end
    self:open_koreader_ui(function() self.on_share(self.note, nil) end)
end

-- The note Open last note opens after this one closed, or nil to keep
-- the one it opens now: the open note, but in a page canvas only once it
-- is on disk (Open last note opens the book's note from any note of the
-- book, main.lua open_last), and never a page note alone (another
-- layout's, reached from its page).
function Canvas:last_note_id()
    if self.pages then
        return not self.store:unwritten(self.note) and self.store:exists(self.note.id) and self.note.id or nil
    end
    return not self.note.page and self.note.id or nil
end

-- True when the canvas shows a page of a book: a page canvas (also at the
-- free sheet of a book canvas), or a note of another layout of a flowing
-- book opened on the picture of its page (PageNotes.open_other). It has
-- the Book button.
function Canvas:beside_page()
    return self.pages ~= nil or self.note.page ~= nil
end

-- True when the note the Rename and Delete buttons act on is in the notes
-- list: an ordinary note or the book's own note, which a book canvas
-- (all pages on one canvas, with the free sheet) stands for as a whole.
-- Not a page note alone (one page at a time, another layout's), which is
-- one page's piece of the book's note, and not on the card screen, which
-- shows one drawing of the book's note.
function Canvas:acts_on_list_note()
    return not self.card and (self.column ~= nil or not self:beside_page())
end

function Canvas:can_rename()
    return self:acts_on_list_note()
end

-- The Rename button: asks for a new name over the note, the way Rename in
-- the notes list does (NotesBrowser.ask_rename). The note renamed is the
-- open one in memory, taken when Rename is tapped: it holds every stroke
-- and every change a sync brought meanwhile, of which its file is only
-- the last saved copy, so loading the file here would lose ink. It is
-- saved at once (with what else waits to be saved) and, after a save, the
-- Mac is told the name (SyncClient:note_renamed); when it is not connected
-- the comparison after reconnecting finds the change. Not on the card
-- screen, which shows one card of a book note (see toolbar_state).
--
-- In a book canvas it renames the book's own note (Canvas:book_note),
-- whichever page the pen is on: the one note of the book in the list.
-- When that is not the open note it is saved straight away.
function Canvas:rename_note()
    if not self:can_rename() then
        return
    end
    local note = self.note
    if self.column then
        note = self:book_note()
        if not note then
            return
        end
    end
    self:open_koreader_ui(function()
        NotesBrowser.ask_rename{
            name = note.name,
            get_note = function() return self.active and note or nil end,
            save = function()
                if note ~= self.note then
                    return self.store:save(note)
                end
                self.autosaver:mark_dirty()
                return self.autosaver:flush()
            end,
            on_done = function(ok)
                if ok and self.sync then
                    self.sync:note_renamed(note)
                elseif ok and note == self.note and self.pages then
                    self:sync_page_note()
                end
            end,
        }
    end)
end

-- Closes the note and shows the notes list.
function Canvas:leave_for_notes()
    if not self.on_notes then
        return
    end
    self.on_notes(self:close_for_list())
end

-- Zooms around the middle of the screen by `factor`.
function Canvas:zoom_by(factor)
    self:zoom_middle(self.view.scale * factor)
end

-- Sets the zoom to `scale` around the middle of the screen and draws the
-- note once at the new view: the path of the zoom buttons. The card
-- screen keeps its zoom.
function Canvas:zoom_middle(scale)
    if self.card then
        return
    end
    self.view:zoom_to(self.sw / 2, self.sh / 2, scale)
    self:gesture_end()
end

-- The zoom the canvas starts with, which the zoom reset button goes back
-- to: 1 in an ordinary note, the zoom Home and a new note give; beside a
-- book page the zoom the canvas opened with (opened_scale), at which the
-- ink matches the page in the reader. It holds through page turns and
-- Turn. With all pages on one canvas opened_scale is in the column's
-- units (those of the first page's note) and turned into the units of
-- the active page's note (k column units per note unit).
function Canvas:start_scale()
    local s = self.opened_scale
    if not s then
        return 1
    end
    local col = self.column
    return col and s * col.held[col.active].k or s
end

-- Zooms out to show everything in the note; on the card screen it goes to
-- the start of the drawing area, like Home.
function Canvas:fit()
    local box = self.note:content_box()
    if not box or self.card then
        return self:home()
    end
    local top, left = self:drawable_top(), self:drawable_left()
    self.view:fit(box, left, top, self:drawable_right() - left, self.sh - top, 40)
    self:gesture_end()
end

-- Scrolls most of a screen up (-1) or down (1) in one step with one clean
-- refresh, so moving on while writing needs no drag. A strip of the old
-- view stays visible to keep the place.
function Canvas:page(direction)
    local step = floor((self.sh - self:ink_top()) * PAGE_STEP)
    self.view:pan_screen(0, -direction * step)
    self:gesture_end()
end

-- The Kobo's page buttons: back scrolls up and forward down, the same
-- step as Up and Down on the side bar, in every note, on the card screen
-- (which keeps the pane in its bounds) and in write in box mode. KOReader
-- swaps the buttons with the screen's rotation as it does for books, and
-- the step goes along the screen as shown, so forward always goes toward
-- the bottom of the note as it shows. One step per press: a held button
-- makes KOReader send repeats, which onKeyRepeat drops, since each step
-- is a clean refresh of the whole screen. A press while the pen touches
-- or a finger moves the page does nothing. Lock does not stop the
-- buttons, only fingers on the page. In a page canvas they move by a
-- page of the book instead (book_page_key in canvas_pages.lua). The one
-- place that decides what the buttons do.
function Canvas:page_key(direction)
    if self.pages and not self.card then
        self:book_page_key(direction)
        return true
    end
    local g = self.gesture
    if self.active and not self.pen.down and not g.pan_start and not g.zoom_start then
        self:page(direction)
    end
    return true
end

function Canvas:onPageKeyBack()
    return self:page_key(-1)
end

function Canvas:onPageKeyFwd()
    return self:page_key(1)
end

-- Held keys: KOReader repeats only the page buttons and the cursor keys,
-- and the canvas wants neither repeated.
function Canvas:onKeyRepeat()
    return true
end

-- Shows the canvas origin at the top left at zoom 1, the view a new note
-- opens with. On the card screen it goes to the start of the drawing area.
function Canvas:home()
    if self.card then
        self.view.y = self.card.layout.min_y
        self:gesture_end()
        return
    end
    self.view.x, self.view.y, self.view.scale = 0, 0, 1
    self:gesture_end()
end

function Canvas:confirm_clear()
    if #self.note.elements == 0 then
        return
    end
    UIManager:show(ConfirmBox:new{
        text = _("Clear the whole note? Undo brings it back."),
        ok_text = _("Clear"),
        ok_callback = function() self:clear_note() end,
    })
end

-- The Delete button of the side bar: asks, as the notes list does, and
-- then deletes the open note from the device and shows the notes list.
-- The button only shows while there is a notes list to go to and not on
-- the card screen (see toolbar_state).
--
-- In a book canvas it deletes the whole note of the book, as Delete of
-- the book in the notes list does: everything is saved first, so the
-- question counts every page that has a note, and the canvas closes
-- before the files go.
function Canvas:confirm_delete_note()
    if not (self.on_notes and self:acts_on_list_note()) then
        return
    end
    if not self.column then
        NotesBrowser.confirm_delete(self.note.name, function() self:delete_note() end)
        return
    end
    if not self:save_now() then
        return
    end
    local store, on_notes = self.store, self.on_notes
    local book = self.pages.book
    local sheet = store:find_book(book)
    local name = sheet and (store:load(sheet) or {}).name or Book.note_name(book)
    NotesBrowser.confirm_delete_book(store, name, sheet, book, function()
        if not self.active then
            return
        end
        local rotation = self:close_for_list()
        NotesBrowser.delete_book(store, sheet, book)
        on_notes(rotation)
    end)
end

-- Moves the note to Recently deleted and shows the notes list. It is saved
-- first, since it can be restored (one that cannot be saved stays open,
-- and the owner is told), and the canvas closes, so its tasks, the pen
-- hook and the sync client are let go of before the file goes.
function Canvas:delete_note()
    if not self.active or not self:save_now() then
        return
    end
    local id, store, on_notes = self.note.id, self.store, self.on_notes
    local rotation = self:close_for_list()
    NotesBrowser.delete_notes(store, { id })
    logger.info("kobodraw: deleted note", id)
    on_notes(rotation)
end

-- A note is being deleted from elsewhere (NotesBrowser.delete_notes):
-- the open one closes the canvas; that of another page in the column of
-- pages is let go of. Both are saved first.
function Canvas:note_deleted(id)
    if id == self.note.id then
        UIManager:close(self)
    elseif self.column then
        self:drop_page_note(id)
    end
end

-- Removes every element as one undo step and flashes the screen clean.
function Canvas:clear_note()
    local change = self.note:clear()
    if not change then
        return
    end
    self.selection = nil
    self:sync_effects({ change })
    self:after_change()
    self:full_repaint("full")
end

-- Shows the result of an undo or redo: sends its effects to the hub and
-- re-renders only the area they touched, and the screen rect x, y, w, h
-- the selection frame covered before, when given.
function Canvas:show_effects(effects, x, y, w, h)
    if not effects then
        return
    end
    self:sync_effects(effects)
    local box = self.note:effects_box(effects)
    self:after_change()
    self:show_box(box)
    self:show_rect(x, y, w, h)
    self:check_selection()
    self:check_background()
    self:card_header_changed()
end

function Canvas:undo()
    -- Where the frame was: the selected elements may move or go.
    local x, y, w, h = self:selection_area()
    self:show_effects(self.note:undo(), x, y, w, h)
end

-- Re-renders the screen area of a canvas box and refreshes it.
function Canvas:show_box(box)
    if not box then
        return
    end
    local x, y, w, h = self:redraw_rect(self:box_rect(box))
    if x then
        self:refresh_changed(x, y, w, h)
    end
end

-- Applies a change to this note that was made on the computer: an element
-- that was added or changed, ids that were deleted, or the hub's merged
-- copy of the whole note (Note:apply_remote). The change is saved and is
-- not part of undo. In the column of pages a change to a passive page's
-- note goes there (on_remote_page).
function Canvas:on_remote(msg)
    if not self.active or (self.column and self:on_remote_page(msg)) then
        return
    end
    local note = self.note
    if msg.t ~= "note" and msg.note ~= note.id then
        return
    end
    -- Where the selection frame is before the change moves or removes a
    -- selected element.
    local fx, fy, fw, fh = self:selection_area()
    -- changed: the note's file has to be written, also for a change to an
    -- element the tablet cannot read (kept apart, never shown).
    local changed, box = note:apply_remote(msg)
    if not changed then
        return
    end
    self.autosaver:mark_dirty()
    -- On the card screen a remote change may have grown or shrunk the
    -- card's pinned header.
    if self.card then
        self:card_header_changed()
    end
    if msg.t == "note" then
        if self.selection and self.selection:prune() == 0 then
            self.selection = nil
        end
        self:show_canvas(false, self:redraw_all(), "ui")
        return
    end
    if not box then
        return
    end
    self:show_box(box)
    self:show_rect(fx, fy, fw, fh)
    self:check_selection()
    self:check_background()
end

function Canvas:redo()
    local x, y, w, h = self:selection_area()
    self:show_effects(self.note:redo(), x, y, w, h)
end

local function toast(text, timeout)
    local widget = InfoMessage:new{ text = text, timeout = timeout }
    UIManager:show(widget)
    return widget
end

-- Closes a widget unless it is already gone, for example a toast the pen
-- dismissed or whose timeout ran out.
local function close_if_shown(widget)
    if not widget then
        return
    end
    for __, entry in ipairs(UIManager._window_stack) do
        if entry.widget == widget then
            UIManager:close(widget)
            return
        end
    end
end

-- Shows why the hub cannot be reached for a while.
function Canvas:toast_block(reason)
    toast(Messages.block(reason, self.sync and self.sync.host), 5)
end

CanvasPictures.install(Canvas, { toast = toast, close_if_shown = close_if_shown, pen_wait = PEN_NEAR })
CanvasClip.install(Canvas, { toast = toast, pen_wait = PEN_NEAR })

-- A tap on the sync cell: connects now to the Mac in use, or says why it
-- cannot.
function Canvas:sync_now()
    if not self.sync then
        return
    end
    -- A tap is a request for one more try after an unknown certificate.
    self.sync:retry()
    local reason = self.sync:blocked_reason()
    if reason then
        self:toast_block(reason)
        return
    end
    self:watch_sync_tap()
    local NetworkMgr = require("ui/network/manager")
    self.autosaver:flush()
    if NetworkMgr:isConnected() then
        self:onNetworkConnected()
        return
    end
    NetworkMgr:turnOnWifiAndWaitForConnection(function()
        self:onNetworkConnected()
    end)
end

-- A long press on the sync cell: with more than one paired Mac, asks which
-- one to use and connects to the one picked; otherwise the same as a tap.
function Canvas:choose_mac()
    if not self.sync then
        return
    end
    if self.pick_mac and self.pick_mac(function() self:sync_now() end) then
        return
    end
    self:sync_now()
end

-- After a tap on the sync cell, the end of the next attempt decides: a
-- Mac that does not answer asks where to sync (check_sync_tap); being
-- connected, or stopped for a reason told on its own, ends the watch.
-- Automatic attempts in the background never ask.
function Canvas:watch_sync_tap()
    local state = self.sync.state
    if self.ask_where and state ~= "ready" and state ~= "waiting" then
        self.sync_tap_until = now_s() + SYNC_TAP_WAIT
    end
end

-- A new sync status, or a name lookup that failed, while a tap is watched.
-- At most one question per tap, and none once SYNC_TAP_WAIT went by.
function Canvas:check_sync_tap(status)
    local until_s = self.sync_tap_until
    if not until_s then
        return
    end
    if status.unreachable then
        self.sync_tap_until = nil
        if now_s() <= until_s then
            UIManager:unschedule(self.where_fn)
            UIManager:nextTick(self.where_fn)
        end
    elseif status.state ~= "offline" and status.state ~= "connecting" then
        self.sync_tap_until = nil
    end
end

-- Asks where to sync, once the pen is away. Whatever is picked, nothing is
-- lost: the notes are saved on the tablet, and the Mac the next connection
-- reaches gets every note that is not the same there at its welcome.
function Canvas:tell_unreachable()
    if not self.active then
        return
    end
    if self:pen_near() then
        UIManager:scheduleIn(PEN_NEAR, self.where_fn)
        return
    end
    self.ask_where(function() self:sync_now() end)
end

-- What holding a toolbar button for half a second does, with the pen or a
-- finger. It runs after the stylus callback or gesture handler returned.
function Canvas:long_press(id)
    if id == "sync" then
        UIManager:nextTick(function() self:choose_mac() end)
    end
end

-- A new sync status. Connecting or losing the connection shows or hides
-- the Mouse and Mac buttons, so the open side bar is laid out and
-- repainted as a whole; otherwise only the sync cell's text changed.
function Canvas:on_sync_status(status)
    local was = is_connected(self.state.sync)
    self.state.sync = status
    self:note_block(status)
    self:check_sync_tap(status)
    if self.pen.down then
        self.toolbar_dirty = true
        return
    end
    if was ~= is_connected(status) and self.state.side_open then
        self:repaint_toolbar()
        return
    end
    self:repaint_sync()
end

-- Reasons for a stopped connection that are told as soon as they happen.
-- Not being paired only shows on the sync cell and when it is tapped.
local TOLD_BLOCKS = { cert_changed = true, unknown_mac = true, denied = true, no_tls = true }

-- Remembers why the sync client stopped connecting and tells the user once
-- per stop.
function Canvas:note_block(status)
    local reason = status.state == "blocked" and status.reason or nil
    if reason == self.block_reason then
        return
    end
    self.block_reason = reason
    if not TOLD_BLOCKS[reason] then
        return
    end
    UIManager:unschedule(self.block_fn)
    UIManager:nextTick(self.block_fn)
end

-- Shows why the sync client stopped, once the pen is away.
function Canvas:tell_block()
    local reason = self.block_reason
    if not (self.active and reason) then
        return
    end
    if self:pen_near() then
        UIManager:scheduleIn(PEN_NEAR, self.block_fn)
        return
    end
    self:toast_block(reason)
end

-- The canvas that is open, or nil.
function Canvas.current()
    return open_canvas
end

require("kobodraw.canvas_tools").install(Canvas)
require("kobodraw.canvas_book").install(Canvas)
require("kobodraw.canvas_pages").install(Canvas)
require("kobodraw.canvas_highlight").install(Canvas)
CanvasPlaces.install(Canvas)

return Canvas
