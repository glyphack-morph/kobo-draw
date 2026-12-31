--[[
Stand-ins for KOReader, enough to load the real canvas_widget.lua and
main.lua under plain LuaJIT and drive them end to end. Used by the
tests/smoke_*.lua scripts, each of which runs in a process of its own
(run.lua starts them), since these stand-ins replace modules that the unit
tests fake differently.

Real KOReader modules are used where that is practical: ffi/blitbuffer
(its Lua blitter), ui/geometry and ffi/linux_input_h from the clone in
vendor/koreader. Everything else is a small fake:

- a clock the script moves (Env.advance), and a UIManager whose scheduled
  tasks run when the clock passes their time, with a window stack, show
  and close that send Show, FlushSettings and CloseWidget like the real one;
- a screen whose bb is a real BlitBuffer, which records every refresh;
- an input object with the stylus callback and the event adjust hook, and
  Env.pen_* helpers that send pen samples the way KOReader does;
- widgets (dialogs, menus, toasts) that remember what they were built with,
  so a script can find a button by its text and press it;
- a reader (Env.reader) with a document, highlights and a table of
  contents, for book notes and cards.

Usage: local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 300, h = 400 }
]]

local Env = {}

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local plugin_dir = tests_dir:match("^(.*)/[^/]+$")
local vendor = plugin_dir .. "/../../vendor/koreader"
Env.tests_dir, Env.plugin_dir = tests_dir, plugin_dir

local ffi = require("ffi")

local function unpack_args(t)
    return unpack(t, 1, t.n or #t)
end

-- Clock and scheduler.

Env.clock = 1000
-- The wall clock at clock 0, in unix seconds (setup's epoch).
Env.epoch = 1762700000
Env.tasks = {}
Env.errors = {}

function Env.now()
    return Env.clock
end

-- Runs one task, recording an error instead of stopping the script, the
-- way KOReader logs an error raised by a scheduled task.
local function run_task(fn, args)
    local ok, err = xpcall(function() fn(unpack_args(args or {})) end, debug.traceback)
    if not ok then
        Env.errors[#Env.errors + 1] = err
    end
end

-- Runs every task due by the clock, in time order, including tasks they
-- schedule that are due too.
function Env.run_due()
    local runs = {}
    for _ = 1, 10000 do
        local best, best_i
        for i, t in ipairs(Env.tasks) do
            if t.at <= Env.clock and (not best or t.at < best.at or (t.at == best.at and t.seq < best.seq)) then
                best, best_i = t, i
            end
        end
        if not best then
            return
        end
        table.remove(Env.tasks, best_i)
        runs[best.fn] = (runs[best.fn] or 0) + 1
        run_task(best.fn, best.args)
    end
    local names = {}
    for fn, n in pairs(runs) do
        if n > 100 then
            local info = debug.getinfo(fn, "S")
            names[#names + 1] = info.short_src .. ":" .. info.linedefined .. " ran " .. n .. " times"
        end
    end
    error("scheduled tasks keep rescheduling themselves at once: " .. table.concat(names, ", "))
end

-- Moves the clock forward by `sec`, running tasks as they come due.
function Env.advance(sec)
    local target = Env.clock + sec
    while true do
        local next_at
        for _, t in ipairs(Env.tasks) do
            if t.at <= target and (not next_at or t.at < next_at) then
                next_at = t.at
            end
        end
        if not next_at then
            break
        end
        if next_at > Env.clock then
            Env.clock = next_at
        end
        Env.run_due()
    end
    -- A stand-in that blocks (a driver wait) may have moved the clock
    -- past the target already.
    Env.clock = math.max(Env.clock, target)
    Env.UIManager:repaint_dirty()
end

-- Runs the tasks queued with nextTick (and anything due now).
function Env.tick()
    Env.run_due()
    Env.UIManager:repaint_dirty()
end

local seq = 0
local function schedule(sec, fn, ...)
    seq = seq + 1
    sec = sec or 0
    -- A task asked for a moment later never runs in the same instant, as
    -- on the device where time moves on; float rounding could otherwise
    -- make it due again at once.
    if sec > 0 then
        sec = math.max(sec, 1e-4)
    end
    Env.tasks[#Env.tasks + 1] = { at = Env.clock + math.max(0, sec), fn = fn, seq = seq,
        args = { n = select("#", ...), ... } }
end

-- True when a task with this function is waiting.
function Env.scheduled(fn)
    for _, t in ipairs(Env.tasks) do
        if t.fn == fn then
            return true
        end
    end
    return false
end

-- Module stand-ins.

local function preload(name, value)
    package.loaded[name] = nil
    package.preload[name] = function() return value end
end

-- tostring of every argument, for the logger.
local function tostringall(...)
    local out = {}
    for i = 1, select("#", ...) do
        out[i] = tostring((select(i, ...)))
    end
    return unpack(out, 1, select("#", ...))
end

-- Events as KOReader's ui/event: handler "on" .. name, args.
local Event = {}
Event.__index = Event
function Event:new(name, ...)
    return setmetatable({ name = name, handler = "on" .. name, args = { n = select("#", ...), ... } }, Event)
end

-- The widget base: extend, new (calls init), handleEvent (calls the
-- handler, then the children's when it returns nothing).
local Widget = {}
Widget.__index = Widget
function Widget:extend(subclass)
    subclass = subclass or {}
    setmetatable(subclass, self)
    subclass.__index = subclass
    return subclass
end
function Widget:new(o)
    o = self:extend(o)
    if o.init then
        o:init()
    end
    return o
end
function Widget:handleEvent(event)
    for i = 1, #self do
        local child = self[i]
        if type(child) == "table" and child.handleEvent and child:handleEvent(event) then
            return true
        end
    end
    local fn = self[event.handler]
    if fn then
        return fn(self, unpack_args(event.args))
    end
end
function Widget:getSize()
    return { w = self.width or 100, h = self.height or 40 }
end
function Widget:paintTo() end
function Widget:free() end

-- Every dialog, toast and menu built, in order, for the script to inspect.
Env.widgets = {}
local function recorded(kind)
    local w = Widget:extend{ kind = kind }
    function w:init()
        Env.widgets[#Env.widgets + 1] = self
    end
    return w
end

-- UIManager.

local UIManager = { _window_stack = {}, dirty = {}, repaints = 0, zmq = {}, event_handlers = {} }
Env.UIManager = UIManager

function UIManager:show(widget, refreshtype)
    if not widget then
        return
    end
    local stack = self._window_stack
    local window = { x = 0, y = 0, widget = widget }
    for i = #stack, 0, -1 do
        local top = stack[i]
        if top and top.widget.toast then
            if widget.toast then
                table.insert(stack, i + 1, window)
                break
            end
        elseif widget.modal or not top or not top.widget.modal then
            table.insert(stack, i + 1, window)
            break
        end
    end
    self:setDirty(widget, refreshtype)
    widget:handleEvent(Event:new("Show"))
end

function UIManager:close(widget, refreshtype)
    if not widget then
        return
    end
    widget:handleEvent(Event:new("FlushSettings"))
    widget:handleEvent(Event:new("CloseWidget"))
    local stack = self._window_stack
    for i = #stack, 1, -1 do
        if stack[i].widget == widget then
            table.remove(stack, i)
        end
    end
    self:setDirty(nil, refreshtype)
end

function UIManager:isWidgetShown(widget)
    for _, entry in ipairs(self._window_stack) do
        if entry.widget == widget then
            return true
        end
    end
    return false
end

function UIManager:getTopmostVisibleWidget()
    local stack = self._window_stack
    for i = #stack, 1, -1 do
        if not stack[i].widget.invisible then
            return stack[i].widget
        end
    end
end

function UIManager:setDirty(widget, refreshtype, region)
    if type(refreshtype) == "function" then
        refreshtype, region = refreshtype()
    end
    self.dirty[#self.dirty + 1] = { widget = widget, mode = refreshtype, region = region }
end

-- Paints the window stack into the screen buffer, bottom up, like
-- UIManager's repaint, and forgets the dirty list. As there, widgets under
-- the topmost one that covers the full screen are not painted.
function UIManager:forceRePaint()
    self.repaints = self.repaints + 1
    local bb = Env.Screen.bb
    local stack = self._window_stack
    local first = 1
    for i = #stack, 1, -1 do
        if stack[i].widget.covers_fullscreen then
            first = i
            break
        end
    end
    local painted = false
    for i = first, #stack do
        local w = stack[i]
        if w.widget.paintTo then
            w.widget:paintTo(bb, w.x, w.y)
            painted = true
        end
    end
    self.dirty = {}
    -- As KOReader's, after a repaint that painted something.
    if painted then
        Env.Screen:afterPaint()
    end
end

-- KOReader's main loop repaints after running the due tasks when
-- something was marked dirty.
function UIManager:repaint_dirty()
    if #self.dirty > 0 then
        self:forceRePaint()
    end
end

function UIManager:scheduleIn(sec, fn, ...)
    assert(type(fn) == "function", "scheduleIn needs a function")
    schedule(sec, fn, ...)
end
function UIManager:nextTick(fn, ...)
    assert(type(fn) == "function", "nextTick needs a function")
    schedule(0, fn, ...)
end
UIManager.tickAfterNext = UIManager.nextTick
function UIManager:unschedule(fn)
    local removed = false
    for i = #Env.tasks, 1, -1 do
        if Env.tasks[i].fn == fn then
            table.remove(Env.tasks, i)
            removed = true
        end
    end
    return removed
end
function UIManager:preventStandby() self.standby_held = (self.standby_held or 0) + 1 end
function UIManager:allowStandby() self.standby_held = (self.standby_held or 0) - 1 end
-- KOReader's timers listen here (auto suspend): how often each hook ran.
Env.hooks = {}
UIManager.event_hook = {
    execute = function(_, name)
        Env.hooks[name] = (Env.hooks[name] or 0) + 1
    end,
}
function UIManager:insertZMQ(z) self.zmq[z] = true return z end
function UIManager:removeZMQ(z) self.zmq[z] = nil end
function UIManager:broadcastEvent(event)
    for i = #self._window_stack, 1, -1 do
        local w = self._window_stack[i]
        if w then
            w.widget:handleEvent(event)
        end
    end
end
function UIManager:sendEvent(event)
    local top = self._window_stack[#self._window_stack]
    if top then
        return top.widget:handleEvent(event)
    end
end

-- Presses the hardware key `name` (such as "RPgFwd"), or with `held` sends
-- the repeat KOReader sends while it is held, to the top widget, as
-- KOReader's input loop does. Returns whether a widget took it.
function Env.press_key(name, held)
    local handled = UIManager:sendEvent(Event:new(held and "KeyRepeat" or "KeyPress", Env.key(name)))
    Env.tick()
    return handled
end

-- The topmost widget, and whether one is shown.
function Env.top()
    local top = UIManager._window_stack[#UIManager._window_stack]
    return top and top.widget
end

function Env.shown(widget)
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget == widget then
            return true
        end
    end
    return false
end

-- Screen and device.

local Blitbuffer

local function load_blitbuffer()
    package.path = vendor .. "/base/?.lua;" .. vendor .. "/frontend/?.lua;" .. package.path
    preload("ffi/util", {
        idiv = function(a, b) return math.floor(a / b) end,
        template = function(text, ...)
            local args = { ... }
            return (tostring(text):gsub("%%(%d+)", function(i) return tostring(args[tonumber(i)]) end))
        end,
        writeToSysfs = function(value, path) Env.sysfs[#Env.sysfs + 1] = { path, value } end,
        orderedPairs = pairs,
        usleep = function() end,
        purgeDir = function(dir)
            os.execute("rm -rf '" .. dir .. "'")
            return true
        end,
    })
    preload("ffi/posix_h", true)
    pcall(ffi.cdef, "void *malloc(size_t); void *calloc(size_t, size_t); void free(void *);")
    pcall(ffi.cdef, "void *memmove(void *dest, const void *src, size_t n);")
    pcall(ffi.cdef, "int memcmp(const void *a, const void *b, size_t n);")
    -- The Lua blitter, unless a benchmark set Env.libblitbuffer to a
    -- libblitbuffer.so built from KOReader's blitbuffer.c.
    ffi.loadlib = function(name)
        if name == "blitbuffer" and Env.libblitbuffer then
            return ffi.load(Env.libblitbuffer)
        end
        error("no C blitter in the smoke harness")
    end
    -- PNG: a real signature and IHDR with the size, then the raw pixels'
    -- first byte, enough for image_files.lua and the fake decoder.
    preload("ffi/png", {
        encodeToFile = function(filename, data, w, h)
            local function u32(v)
                return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256,
                    math.floor(v / 256) % 256, v % 256)
            end
            local f = assert(io.open(filename, "wb"))
            f:write("\137PNG\r\n\26\n", u32(13), "IHDR", u32(w), u32(h), "\8\6\0\0\0", "fakepixels")
            f:close()
            return true
        end,
    })
    -- JPEG: the start of image and a start of frame with the size, as
    -- BlitBuffer:writeJPG writes through TurboJPEG on the device.
    preload("ffi/jpeg", {
        encodeToFile = function(filename, _, w, h)
            local function u16(v)
                return string.char(math.floor(v / 256) % 256, v % 256)
            end
            local f = assert(io.open(filename, "wb"))
            f:write("\255\216", "\255\192", u16(17), "\8", u16(h), u16(w), "\3\1\34\0\2\17\1\3\17\1",
                "\255\217")
            f:close()
            return true
        end,
    })
    Blitbuffer = require("ffi/blitbuffer")
    return Blitbuffer
end

Env.sysfs = {}

local function new_screen(w, h, bb_type)
    local bb = Blitbuffer.new(w, h, bb_type or Blitbuffer.TYPE_BBRGB32)
    local Screen = {
        bb = bb,
        marker = 0,
        refreshes = {},
        night_mode = false,
        rotation = 0,
        fb_bpp = bb:getBpp(),
    }
    Screen.bb:fill(Blitbuffer.COLOR_WHITE)
    function Screen:getWidth() return self.bb:getWidth() end
    function Screen:getHeight() return self.bb:getHeight() end
    function Screen:getRotationMode() return self.rotation end
    function Screen:setRotationMode(mode)
        self.rotation = mode
        self.bb:setRotation(mode)
    end
    function Screen:getTouchRotation() return self.rotation end
    function Screen:scaleBySize(v) return v end
    function Screen:isColorEnabled() return false end
    function Screen:afterPaint() end
    function Screen:_get_next_marker()
        self.marker = self.marker + 1
        return self.marker
    end
    for _, kind in ipairs({ "Fast", "A2", "UI", "Partial", "Full", "FlashUI", "FlashPartial" }) do
        Screen["refresh" .. kind] = function(self, x, y, rw, rh)
            self:_get_next_marker()
            self.refreshes[#self.refreshes + 1] = { kind = kind, x = x, y = y, w = rw, h = rh, at = Env.clock }
        end
    end
    return Screen
end

local function new_input()
    local input = {
        cur_slot = 0, ev_slots = {},
        -- The key groups the plugin uses (device/input.lua, line 119).
        group = { Back = { "Back" }, PgFwd = { "RPgFwd", "LPgFwd" }, PgBack = { "RPgBack", "LPgBack" } },
        stylus_callback = nil, hooks = {},
        stylus_eraser_active = false, stylus_highlighter_active = false,
    }
    function input:registerStylusCallback(fn) self.stylus_callback = fn end
    function input:unregisterStylusCallback() self.stylus_callback = nil end
    function input:registerEventAdjustHook(hook) self.hooks[#self.hooks + 1] = hook end
    -- KOReader chains the registered hooks into this one method.
    function input:eventAdjustHook(ev)
        for _, hook in ipairs(self.hooks) do
            hook(self, ev)
        end
    end
    return input
end

-- A key as KOReader makes it for a key press (device/key.lua).
function Env.key(name)
    return require("device/key"):new(name, {})
end

-- Pen helpers: raw events through the adjust hooks, then the slot through
-- the stylus callback, as KOReader's input loop does at each report.
local C = ffi.C
local function raw_event(code, value)
    local ev = { type = C.EV_ABS, code = code, value = value }
    for _, hook in ipairs(Env.input.hooks) do
        hook(Env.input, ev)
    end
end

Env.pen_slot = 1
Env.pen_id = 10
-- The tool type the pen reports: 1 for the tip, 2 for the eraser end.
Env.pen_tool = 1

-- The raw touch position of a screen point: the inverse of the rotation
-- KOReader's gesture detector (and Geometry.rotate_touch) applies.
local function screen_to_touch(sx, sy)
    local screen = Env.Screen
    local mode, w, h = screen:getTouchRotation(), screen:getWidth(), screen:getHeight()
    if mode == 1 then
        return sy, w - sx
    elseif mode == 2 then
        return w - sx, h - sy
    elseif mode == 3 then
        return h - sy, sx
    end
    return sx, sy
end

-- Sends one pen sample at a screen point; pressure 0 means hovering.
function Env.pen_sample(sx, sy, pressure)
    local input = Env.input
    raw_event(C.ABS_MT_SLOT, Env.pen_slot)
    raw_event(C.ABS_MT_TOOL_TYPE, Env.pen_tool)
    raw_event(C.ABS_MT_PRESSURE, pressure or 0)
    local x, y = screen_to_touch(sx, sy)
    -- timev: the event's time as KOReader's input gives it, in the units of
    -- the ui/time stand-in.
    -- KOReader's slot: its tool as KOReader keeps it (Env.slot_tool: a
    -- tool it rewrote while a pen key was held and never reset), and the
    -- contact id it leaves on a hover it does not drop (Env.hover_id: only
    -- a slot whose tool is the pen loses it).
    local id = ((pressure or 0) > 0 or Env.hover_id) and Env.pen_id or -1
    local slot = { slot = Env.pen_slot, id = id, x = x, y = y,
        tool = Env.slot_tool or Env.pen_tool, timev = Env.clock }
    if input.stylus_callback then
        return input.stylus_callback(input, slot)
    end
    return false
end

function Env.pen_down(sx, sy, pressure)
    return Env.pen_sample(sx, sy, pressure or 2000)
end

function Env.pen_move(sx, sy, pressure)
    Env.advance(0.01)
    return Env.pen_sample(sx, sy, pressure or 2000)
end

function Env.pen_up(sx, sy)
    Env.advance(0.01)
    raw_event(C.ABS_MT_TRACKING_ID, -1)
    local r = Env.pen_sample(sx, sy, 0)
    Env.pen_id = Env.pen_id + 1
    return r
end

-- A pen stroke through a list of screen points { x, y, ... }, then the pen
-- lifts and moves away (no hover for a second).
function Env.stroke(points, opts)
    opts = opts or {}
    Env.pen_down(points[1], points[2])
    for i = 3, #points - 1, 2 do
        Env.pen_move(points[i], points[i + 1])
    end
    if opts.rest then
        for _ = 1, math.floor(opts.rest / 0.05) do
            Env.advance(0.05)
            Env.pen_sample(points[#points - 1], points[#points], 2000)
        end
    end
    Env.pen_up(points[#points - 1], points[#points])
    Env.advance(opts.after or 1.5)
end

-- KOReader widgets.

local function setup_modules(opts)
    preload("ui/time", {
        now = function() return Env.clock end,
        realtime = function() return Env.epoch + Env.clock end,
        to_s = function(t) return t end,
        to_ms = function(t) return t * 1000 end,
        s = function(t) return t end,
    })
    preload("logger", {
        info = function() end, dbg = function() end,
        warn = function(...) Env.warnings[#Env.warnings + 1] = table.concat({ tostringall(...) }, " ") end,
        err = function(...) Env.errors[#Env.errors + 1] = "logger.err: " .. table.concat({ tostringall(...) }, " ") end,
    })
    preload("gettext", function(s) return s end)
    preload("dbg", { guard = function() end, dassert = function(c) return c end, turnOn = function() end,
        turnOff = function() end, is_on = false })
    preload("version", { getCurrentRevision = function() return "v2026.07-smoke" end })
    preload("pluginshare", {})
    preload("ui/event", Event)
    preload("libs/libkoreader-lfs", require("lfs"))

    -- opts.bb_type: the name of the framebuffer's BlitBuffer type, "BBRGB32"
    -- by default as on the Libra Colour, "BB8" as on a grey Kobo.
    Env.Screen = new_screen(opts.w or 300, opts.h or 400,
        opts.bb_type and assert(Blitbuffer["TYPE_" .. opts.bb_type], opts.bb_type))
    Env.input = new_input()
    local Device = {
        screen = Env.Screen, input = Env.input,
        isMTK = function() return false end,
        isKobo = function() return false end,
        isEmulator = function() return false end,
        hasKaleidoWfm = function() return true end,
        hasFrontlight = function() return true end,
        hasWifiToggle = function() return true end,
        hasKeys = function() return true end,
        hasDPad = function() return false end,
        hasBGRFrameBuffer = function() return false end,
        hasClipboard = function() return false end,
        enableCPUCores = function() end,
        performanceCPUGovernor = function() end,
        defaultCPUGovernor = function() end,
    }
    Env.Device = Device
    preload("device", Device)
    -- ffi/linux_input_h from the clone needs ffi/posix_h, faked above.
    package.loaded["ffi/linux_input_h"] = nil

    preload("ui/gesturerange", { new = function(_, o) return o end })
    -- Key presses and repeats go to key_events as in KOReader
    -- (ui/widget/container/inputcontainer.lua, onKeyPress at line 238 and
    -- onKeyRepeat at line 253); Env.press_key sends them.
    local InputContainer = Widget:extend{}
    function InputContainer:onKeyPress(key)
        for name, seq in pairs(self.key_events or {}) do
            for _, oneseq in ipairs(seq) do
                if key:match(oneseq) then
                    return self:handleEvent(Event:new(seq.event or name, seq.args, key))
                end
            end
        end
    end
    InputContainer.onKeyRepeat = InputContainer.onKeyPress
    preload("ui/widget/container/inputcontainer", InputContainer)
    preload("ui/widget/container/widgetcontainer", Widget:extend{})
    preload("ui/widget/widget", Widget)
    preload("ui/uimanager", UIManager)

    -- Modal and toast as in KOReader, so they stack above the canvas.
    local InfoMessage = recorded("info")
    InfoMessage.modal = true
    preload("ui/widget/infomessage", InfoMessage)
    local Notification = recorded("notification")
    Notification.toast = true
    preload("ui/widget/notification", Notification)
    -- Both close themselves after their timeout, as in KOReader.
    for _, w in ipairs({ InfoMessage, Notification }) do
        function w:onShow()
            if self.timeout then
                self._timeout_func = function()
                    self._timeout_func = nil
                    UIManager:close(self)
                end
                UIManager:scheduleIn(self.timeout, self._timeout_func)
            end
        end
        function w:onCloseWidget()
            if self._timeout_func then
                UIManager:unschedule(self._timeout_func)
                self._timeout_func = nil
            end
        end
    end
    Notification.timeout = 2
    local ConfirmBox = recorded("confirm")
    ConfirmBox.modal = true
    preload("ui/widget/confirmbox", ConfirmBox)
    local InputDialog = recorded("input")
    function InputDialog:getInputText() return self.typed or self.input end
    function InputDialog:onShowKeyboard() end
    preload("ui/widget/inputdialog", InputDialog)
    preload("ui/widget/buttondialog", recorded("buttons"))
    -- Button and IconButton: only the tap handlers unpainted_taps.lua wraps.
    preload("ui/widget/button", Widget:extend{ onTapSelectButton = function() return true end })
    preload("ui/widget/iconbutton", Widget:extend{ onTapIconButton = function() return true end })
    preload("ui/widget/textviewer", recorded("textviewer"))
    -- Menu pages through its item table like KOReader's ui/widget/menu.lua:
    -- `perpage` items a page; switchItemTable shows page 1 for no item
    -- number, the page of a number >= 0 and keeps the page for a negative
    -- one. Like KOReader's, switchItemTable changes the title bar
    -- (`shown_title` here) but not the `title` field, which init and
    -- onScreenResize (a rotation) build the title bar from. `shown` lists the lines of the page shown as laid out: copies
    -- of text and dim, as MenuItem takes them, with the item as `entry`;
    -- `layouts` counts how often a page was laid out. A tap runs the item's callback, as
    -- Menu:onMenuChoice does, and then close_callback, as Menu:onMenuSelect
    -- does after every tap on an item. The X and the back key (onClose)
    -- close the menu and then call close_callback; closing runs
    -- onCloseWidget, which marks the screen for a "ui" refresh while a file
    -- manager or reader is there, as KOReader's does. Unlike KOReader's,
    -- init marks nothing dirty (the panel smoke tests count the updates a
    -- shown menu causes).
    local Menu = recorded("menu")
    Menu.perpage = 8
    local record_menu = Menu.init
    function Menu:init()
        record_menu(self)
        self.item_table = self.item_table or {}
        self.page, self.layouts = 1, 0
        self.shown_title = self.title
        self:updateItems(true)
    end
    function Menu:getPageNumber(n)
        if #self.item_table == 0 or n == 0 then
            return 1
        end
        return math.ceil(math.min(n, #self.item_table) / self.perpage)
    end
    function Menu:updateItems(clean)
        self.page_num = self:getPageNumber(#self.item_table)
        self.page = math.min(self.page, self.page_num)
        self.layouts = self.layouts + 1
        self.shown = {}
        for i = (self.page - 1) * self.perpage + 1, math.min(self.page * self.perpage, #self.item_table) do
            local item = self.item_table[i]
            self.shown[#self.shown + 1] = { text = item.text, dim = item.dim, entry = item }
        end
        if not clean then
            UIManager:setDirty(self, "ui")
        end
    end
    function Menu:switchItemTable(title, items, itemnumber)
        self.item_table = items or self.item_table
        self.shown_title = title or self.shown_title
        if itemnumber == nil then
            self.page = 1
        elseif itemnumber >= 0 then
            self.page = self:getPageNumber(itemnumber)
        end
        self:updateItems()
    end
    -- KOReader's runs init again: page 1, the title bar from `title`.
    function Menu:onScreenResize()
        self.page = 1
        self.shown_title = self.title
        self:updateItems()
        return false
    end
    function Menu:onNextPage()
        if self.page < self.page_num then
            self.page = self.page + 1
            self:updateItems()
        end
        return true
    end
    function Menu:onMenuSelect(item)
        if item.callback then
            item.callback()
        end
        if self.close_callback then
            self.close_callback()
        end
        return true
    end
    Menu.onMenuHold = function() return true end
    Menu.onLeftButtonTap = function() end
    function Menu:onClose()
        return self:onCloseAllMenus()
    end
    function Menu:onCloseAllMenus()
        UIManager:close(self)
        if self.close_callback then
            self.close_callback()
        end
        return true
    end
    function Menu.onCloseWidget()
        local FileManager = require("apps/filemanager/filemanager")
        local ReaderUI = require("apps/reader/readerui")
        if (FileManager.instance and not FileManager.instance.tearing_down)
                or (ReaderUI.instance and not ReaderUI.instance.tearing_down) then
            UIManager:setDirty(nil, "ui")
        end
    end
    preload("ui/widget/menu", Menu)
    -- ButtonTable keeps its rows in `buttons` and finds a button by id,
    -- as KOReader's does.
    local ButtonTable = recorded("buttontable")
    local record_table = ButtonTable.init
    function ButtonTable:init()
        record_table(self)
        self.button_by_id = {}
        for _, row in ipairs(self.buttons or {}) do
            for _, b in ipairs(row) do
                if b.id then
                    self.button_by_id[b.id] = { id = b.id, text = b.text, width = 100,
                        setText = function(button, text) button.text = text end }
                end
            end
        end
    end
    function ButtonTable:getButtonById(id) return self.button_by_id[id] end
    function ButtonTable:getSize() return { w = self.width or 100, h = 40 * #(self.buttons or {}) } end
    function ButtonTable:free() self.freed = true end
    preload("ui/widget/buttontable", ButtonTable)
    preload("ui/widget/container/centercontainer", Widget:extend{})
    -- KOReader's ImageViewer, as far as picture_viewer.lua builds on it:
    -- init takes over the image (a BlitBuffer, a list of frames, or the
    -- drawing function of an SVG, called with 1 for its own size), builds
    -- the row Scale, Rotate, Close as a ButtonTable in button_table inside
    -- button_container and ends with update, which reads the scale and
    -- rotate buttons back by id while buttons_visible is set. Closing
    -- frees the image as KOReader's does: the BlitBuffer, the list (its
    -- free) and the SVG (its function called with false). With
    -- `ImageViewer.other_layout` set it keeps its buttons under another
    -- name, as a future KOReader might.
    local ImageViewer = Widget:extend{ kind = "imageviewer", image_disposable = true, buttons_visible = false,
        button_padding = 5 }
    function ImageViewer:init()
        Env.widgets[#Env.widgets + 1] = self
        if type(self.image) == "table" then
            self._images_list = self.image
            self.image = self._images_list[1]
            if type(self.image) == "function" then
                self.image = self.image()
            end
            self._images_list_disposable = self.image_disposable
            self.image_disposable = self._images_list.image_disposable
        end
        if type(self.image) == "function" then
            self._scaled_image_func = self.image
            self.image = self._scaled_image_func(1)
        end
        self.width = Env.Screen:getWidth()
        self._scale_to_fit = true
        local rows = {
            {
                { id = "scale", text = "Original size", callback = function()
                    self._scale_to_fit = not self._scale_to_fit
                    self:update()
                end },
                { id = "rotate", text = "Rotate", callback = function()
                    self.rotated = not self.rotated
                    self:update()
                end },
                { id = "close", text = "Close", callback = function() self:onClose() end },
            },
        }
        local table_ = ButtonTable:new{ width = self.width - 2 * self.button_padding, buttons = rows,
            zero_sep = true, show_parent = self }
        local container = require("ui/widget/container/centercontainer"):new{ table_ }
        if self.other_layout then
            self.buttons_table, self.buttons_container = table_, container
        else
            self.button_table, self.button_container = table_, container
        end
        self:update()
    end
    function ImageViewer:update()
        self.layouts = (self.layouts or 0) + 1
        local bt = self.other_layout and self.buttons_table or self.button_table
        if self.buttons_visible then
            bt:getButtonById("scale"):setText(self._scale_to_fit and "Original size" or "Scale")
            bt:getButtonById("rotate"):setText(self.rotated and "No rotation" or "Rotate")
        end
        UIManager:setDirty(self, "ui")
    end
    function ImageViewer:onClose()
        UIManager:close(self)
        return true
    end
    function ImageViewer:onCloseWidget()
        if self.image and self.image_disposable and self.image.free then
            self.image:free()
            self.image = nil
        end
        if self._images_list and self._images_list_disposable and self._images_list.free then
            self._images_list:free()
        end
        if self._scaled_image_func then
            self._scaled_image_func(false)
            self._scaled_image_func = nil
        end
        local container = self.other_layout and self.buttons_container or self.button_container
        container:free()
        self.closed = (self.closed or 0) + 1
    end
    Env.ImageViewer = ImageViewer
    preload("ui/widget/imageviewer", ImageViewer)
    preload("ui/widget/textwidget", recorded("text"))
    preload("ui/widget/verticalgroup", Widget:extend{})
    local Frame = Widget:extend{}
    function Frame:getSize() return { w = Env.Screen:getWidth(), h = 60 } end
    preload("ui/widget/container/framecontainer", Frame)
    preload("ui/size", { padding = { default = 5 }, border = { window = 2 } })

    -- Fonts and text: fixed width glyphs, each a small block.
    local glyphs = {}
    preload("ui/font", {
        getFace = function(_, name, size)
            size = size or 12
            return { name = name, size = size, orig_size = size,
                ftsize = { getHeightAndAscender = function() return size * 1.2, size * 0.8 end } }
        end,
    })
    preload("ui/rendertext", {
        sizeUtf8Text = function(_, __, ___, face, text)
            local size = face and face.size or 12
            return { x = #tostring(text) * math.ceil(size / 2), y_top = size, y_bottom = math.ceil(size / 4) }
        end,
        renderUtf8Text = function(_, bb, x, y, face, text)
            Env.texts[#Env.texts + 1] = text
        end,
        getGlyph = function(_, face, cp)
            local size = math.max(2, math.floor(face.size))
            local g = glyphs[size]
            if not g then
                local gw, gh = math.ceil(size / 2), size
                local gbb = Blitbuffer.new(gw, gh, Blitbuffer.TYPE_BB8)
                gbb:fill(Blitbuffer.COLOR_WHITE)
                g = { bb = gbb, l = 0, t = math.floor(size * 0.8), ax = gw }
                glyphs[size] = g
            end
            return g
        end,
    })
    -- Images: PNG sizes from the header, decoded as a grey picture; SVG
    -- icons as small transparent squares.
    local ImageFiles = require("kobodraw.image_files")
    preload("ui/renderimage", {
        renderImageData = function(_, data)
            local mime, _, w, h = ImageFiles.check(data)
            if not mime then
                return nil
            end
            local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
            bb:fill(Blitbuffer.ColorRGB32(0x80, 0x80, 0x80, 0xFF))
            Env.decoded = (Env.decoded or 0) + 1
            return bb
        end,
        scaleBlitBuffer = function(_, bb, w, h, free_orig)
            if bb:getWidth() == w and bb:getHeight() == h then
                return bb
            end
            local scaled = bb:scale(w, h)
            if free_orig ~= false then
                bb:free()
            end
            return scaled
        end,
        renderSVGImageFile = function(_, __, w, h)
            local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
            bb:fill(Blitbuffer.ColorRGB32(0, 0, 0, 0))
            return bb, true
        end,
    })

    -- pending_connection is true while KOReader tries to connect, as in
    -- the real one; Env.koreader_wifi models an attempt.
    local NetworkMgr = { wifi = false, pending_connection = false }
    function NetworkMgr:isConnected() return self.wifi end
    function NetworkMgr:isWifiOn() return self.wifi end
    function NetworkMgr:isOnline() return self.wifi end
    function NetworkMgr:queryNetworkState() end
    function NetworkMgr:runWhenConnected(fn) if self.wifi then fn() end end
    function NetworkMgr:turnOnWifiAndWaitForConnection(fn) Env.wifi_requests = (Env.wifi_requests or 0) + 1 end
    function NetworkMgr:toggleWifiOn() end
    function NetworkMgr:toggleWifiOff() end
    function NetworkMgr:promptWifi() end
    Env.NetworkMgr = NetworkMgr
    preload("ui/network/manager", NetworkMgr)

    -- Settings files: a table per path.
    Env.settings_files = {}
    local LuaSettings = {}
    LuaSettings.__index = LuaSettings
    function LuaSettings:open(path)
        local data = Env.settings_files[path] or {}
        Env.settings_files[path] = data
        return setmetatable({ data = data }, LuaSettings)
    end
    function LuaSettings:readSetting(k) return self.data[k] end
    function LuaSettings:saveSetting(k, v) self.data[k] = v end
    function LuaSettings:flush() end
    preload("luasettings", LuaSettings)
    Env.data_dir = os.tmpname()
    os.remove(Env.data_dir)
    os.execute('mkdir -p "' .. Env.data_dir .. '"')
    -- Smoke scripts use os.tmpname for disposable data roots and files.
    -- Keep a per-process list so these are removed even when a check fails.
    Env.tmp_paths = { Env.data_dir }
    local tmpname, exit = os.tmpname, os.exit
    os.tmpname = function(...)
        local path = tmpname(...)
        Env.tmp_paths[#Env.tmp_paths + 1] = path
        return path
    end
    os.exit = function(...)
        for _, path in ipairs(Env.tmp_paths) do
            os.execute('rm -rf "' .. path .. '"')
        end
        return exit(...)
    end
    preload("datastorage", {
        getDataDir = function() return Env.data_dir end,
        getSettingsDir = function() return Env.data_dir .. "/settings" end,
    })
    preload("util", {
        makePath = function(dir) os.execute('mkdir -p "' .. dir .. '"') end,
        trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end,
        arrayContains = function(t, v)
            for i, x in ipairs(t) do
                if x == v then return i end
            end
            return false
        end,
        tableEquals = function(a, b)
            local function eq(x, y)
                if type(x) ~= type(y) then return false end
                if type(x) ~= "table" then return x == y end
                for k, v in pairs(x) do
                    if not eq(v, y[k]) then return false end
                end
                for k in pairs(y) do
                    if x[k] == nil then return false end
                end
                return true
            end
            return eq(a, b)
        end,
    })
    preload("dispatcher", { registerAction = function() end })
    -- No network at all: the hub is never reached.
    preload("socket", {
        tcp = function() return nil, "no network in the smoke harness" end,
        dns = { toip = function() return nil, "no network" end, getaddrinfo = function() return nil, "no network" end },
        gettime = function() return Env.clock end,
        sleep = function(s) Env.clock = Env.clock + s end,
        select = function() return {}, {}, "timeout" end,
    })
    preload("ssl", nil)
    package.preload["ssl"] = function() error("no LuaSec in the smoke harness") end
    preload("ffi/sha2", { hmac = function() return string.rep("0", 64) end, sha256 = function() return string.rep("0", 64) end })
    preload("rapidjson", nil)
    package.preload["rapidjson"] = function() error("no rapidjson") end
    preload("apps/reader/readerui", Env.ReaderUI)
    preload("apps/filemanager/filemanager", { instance = nil })
end

Env.warnings = {}
Env.texts = {}

-- A fake reader for book notes: a document with a file, pages, an optional
-- xpointer (EPUB), highlights and the highlight module's hooks. A reader
-- whose page_labels maps page numbers to labels has the book's own page
-- labels, as KOReader's ReaderAnnotation:getPageRef gives them for an
-- EPUB with a page map; new highlights carry pageno and pageref as its
-- addItem sets them.
Env.ReaderUI = { instance = nil, opened = {} }
function Env.ReaderUI:showReader(file, _, __, ___, after)
    self.opened[#self.opened + 1] = file
    local reader = Env.new_reader{ file = file }
    if after then
        after(reader)
    end
end

function Env.new_reader(o)
    o = o or {}
    local events = {}
    local reader = {
        events = events,
        rolling = o.epub and {} or nil,
        paging = (not o.epub) and { current_page = o.page or 12 } or nil,
        page = o.page or 12,
        doc_props = { title = o.title or "A Book", authors = o.authors or "Some One" },
        doc_settings = { saveSetting = function(self, k, v) self[k] = v end, readSetting = function(self, k)
            if k == "partial_md5_checksum" then return o.md5 or "md5abc" end
            if k == "doc_props" then return o.stored_props or { identifiers = o.identifiers } end
            return self[k]
        end },
        toc = { getTocTitleByPage = function() return "Chapter One" end },
        annotation = { annotations = {} },
        link = { stack = 0, addCurrentLocationToStack = function(self) self.stack = self.stack + 1 end },
    }
    reader.document = {
        file = o.file or (Env.data_dir .. "/book.pdf"),
        is_pdf = not o.epub,
        getXPointer = function() return "/body/DocFragment[3]/body/p[7]/text().0" end,
        getCurrentPage = function() return reader.page end,
        extendXPointersToSentenceSegment = function(_, p0, p1) return { pos0 = p0, pos1 = p1, text = "text" } end,
    }
    function reader.annotation.getPageRef(_, __, pn)
        return reader.page_labels and reader.page_labels[pn]
    end
    function reader:getCurrentPage()
        return self.paging and self.paging.current_page or self.page
    end
    function reader:handleEvent(ev)
        events[#events + 1] = ev
        if ev.name == "GotoPage" then
            self.page = ev.args[1]
            if self.paging then self.paging.current_page = ev.args[1] end
        end
    end
    function reader:switchDocument(file, _, after)
        Env.ReaderUI.opened[#Env.ReaderUI.opened + 1] = file
        local new = Env.new_reader{ file = file }
        Env.ReaderUI.instance = new
        if after then after(new) end
    end
    -- ReaderHighlight with a selection made by the script.
    local hl = { ui = reader, _highlight_buttons = {}, view = { highlight = {} } }
    function hl:addToHighlightDialog(idx, fn) self._highlight_buttons[idx] = fn end
    function hl:showHighlightNoteOrDialog(index) self.shown_note = index end
    -- KOReader's dialog of a tapped highlight, its first row cut short.
    -- As ButtonDialog, reinit lays it out again from its buttons.
    function hl:showHighlightDialog(index)
        self.shown_dialog = index
        local dialog = require("ui/widget/buttondialog"):new{ name = "edit_highlight_dialog", layout = {},
            buttons = { { { text = "Style" }, { text = "Note" } }, { { text = "Extend" } } } }
        function dialog:reinit() self.laid_out = #self.buttons end
        Env.UIManager:show(dialog)
    end
    function hl:clear() self.selected_text = nil self.hold_pos = nil self.cleared = (self.cleared or 0) + 1 end
    function hl:highlightFromHoldPos() end
    function hl:writePdfAnnotation(action, item, content) self.pdf_writes = (self.pdf_writes or 0) + 1 end
    function hl:saveHighlight()
        local sel = self.selected_text
        if not (sel and sel.pos0 and sel.pos1) then return nil end
        -- As ReaderAnnotation:addItem, a new highlight is stamped with the
        -- time, in seconds, of the fake clock.
        local item = { pos0 = sel.pos0, pos1 = sel.pos1, text = sel.text,
            datetime = sel.datetime or os.date("!%Y-%m-%d %H:%M:%S", os.time()),
            chapter = "Chapter One", drawer = sel.drawer or "lighten", color = sel.color }
        if reader.paging then
            item.page = sel.pos0.page
            item.pboxes = sel.pboxes
            item.pageno = item.page
        else
            item.page = sel.pos0
            item.pageno = reader.page
        end
        item.pageref = reader.annotation:getPageRef(item.page, item.pageno)
        local list = reader.annotation.annotations
        list[#list + 1] = item
        return #list
    end
    -- ReaderHighlight:getPageSavedHighlights: the highlights of page n.
    function hl:getPageSavedHighlights(n)
        local out = {}
        for _, it in ipairs(reader.annotation.annotations) do
            if it.drawer and it.pos0.page <= n and n <= it.pos1.page then
                out[#out + 1] = it
            end
        end
        return out
    end
    -- ReaderAnnotation:addItem: KOReader keeps the list in book order; the
    -- scripts add in that order.
    function reader.annotation:addItem(item)
        item.datetime = item.datetime or os.date("!%Y-%m-%d %H:%M:%S", os.time())
        local list = self.annotations
        list[#list + 1] = item
        return #list
    end
    reader.highlight = hl
    reader.menu = { registerToMainMenu = function() end, onShowMenu = function() Env.menus_opened = (Env.menus_opened or 0) + 1 end }
    return reader
end

-- Finds the newest recorded widget with a button labelled `text`, and
-- that button. A ConfirmBox's ok and cancel count as buttons; as in
-- KOReader, the box closes only after its callback has returned.
function Env.find_button(text)
    for i = #Env.widgets, 1, -1 do
        local w = Env.widgets[i]
        if w.kind == "confirm" then
            if (w.ok_text or "OK") == text then
                return { text = text, callback = function()
                    if w.ok_callback then w.ok_callback() end
                    Env.UIManager:close(w)
                end }, w
            elseif (w.cancel_text or "Cancel") == text then
                return { text = text, callback = function()
                    if w.cancel_callback then w.cancel_callback() end
                    Env.UIManager:close(w)
                end }, w
            end
        end
        for _, row in ipairs(w.buttons or {}) do
            for _, b in ipairs(row) do
                if b.text == text then
                    return b, w
                end
            end
        end
    end
    return nil
end

-- Presses the button with this text on the newest widget that has one.
function Env.press(text)
    local b, w = Env.find_button(text)
    assert(b, "no button " .. text)
    assert(b.enabled ~= false, "button " .. text .. " is disabled")
    b.callback()
    Env.tick()
    return w
end

-- The item on the page shown by the top widget, a menu, whose text starts
-- with `text`. Fails when the top widget is no menu or the page lacks it.
function Env.menu_item(text)
    local menu = Env.top()
    assert(menu and menu.kind == "menu", "the top widget is no menu")
    for _, line in ipairs(menu.shown) do
        if line.text:sub(1, #text) == text then
            return line.entry, menu
        end
    end
    error("no item " .. text .. " on the page shown")
end

-- Taps or long presses that item, the way MenuItem does.
function Env.tap_item(text)
    local item, menu = Env.menu_item(text)
    menu:onMenuSelect(item)
    Env.tick()
end

function Env.hold_item(text)
    local item, menu = Env.menu_item(text)
    menu:onMenuHold(item)
    Env.tick()
end

-- The Draw settings menu of a plugin (main.lua), used the way the owner
-- does: KOReader's top menu opened over the note with its Menu button,
-- items found by the start of their text, a choice picked, a switch
-- turned, a value typed into the dialog an item opens and Save pressed
-- there.

-- Opens a stand-in for KOReader's top menu over the canvas with the Menu
-- button on the side bar, and returns it.
function Env.open_menu(canvas)
    local menu = require("ui/widget/menu"):new{ name = "top menu" }
    canvas.on_menu = function() UIManager:show(menu) end
    canvas:on_button("menu")
    Env.tick()
    assert(Env.top() == menu, "the menu is not above the note")
    return menu
end

-- Closes the menu; UIManager repaints what lay under it.
function Env.close_menu(menu)
    UIManager:close(menu, "ui")
    Env.tick()
end

-- The text an entry of a menu shows.
function Env.item_text(item)
    return item.text or (item.text_func and item.text_func())
end

-- Every entry of Draw > Settings, as the owner reaches it: the groups, then
-- the entries of each group, built as opening the group builds them
-- (main.lua, SETTINGS). Each as { item, path }, path the texts from
-- Settings down to it.
function Env.settings_entries(plugin)
    local out = {}
    for _, group in ipairs(plugin:settings_menu()) do
        local name = Env.item_text(group)
        out[#out + 1] = { item = group, path = { name } }
        for _, item in ipairs(group.sub_item_table_func()) do
            out[#out + 1] = { item = item, path = { name, Env.item_text(item) } }
        end
    end
    return out
end

-- The entry of Draw > Settings, a group or an entry in a group, whose text
-- starts with `label`. Fails when none or more than one does.
function Env.settings_item(plugin, label)
    local found, where
    for _, e in ipairs(Env.settings_entries(plugin)) do
        local text = e.path[#e.path]
        if text and text:sub(1, #label) == label then
            if found then
                error("settings item " .. label .. " found twice: in "
                    .. table.concat(where, " > ") .. " and " .. table.concat(e.path, " > "))
            end
            found, where = e.item, e.path
        end
    end
    return found or error("no settings item " .. label)
end

-- Picks the choice whose text starts with `choice` in a settings item
-- with a list of choices.
function Env.choose_setting(plugin, label, choice)
    for _, sub in ipairs(Env.settings_item(plugin, label).sub_item_table) do
        if sub.text:sub(1, #choice) == choice then
            sub.callback()
            Env.tick()
            return
        end
    end
    error("no choice " .. choice .. " in " .. label)
end

-- Turns a switch of the settings menu.
function Env.toggle_setting(plugin, label)
    Env.settings_item(plugin, label).callback()
    Env.tick()
end

-- Opens the dialog of a settings item, types `value` and presses Save,
-- which must be on top of the screen.
function Env.type_setting(plugin, label, value)
    local from = #Env.widgets + 1
    Env.settings_item(plugin, label).callback(nil)
    local dialog = Env.widgets_of("input", from)[1]
    assert(dialog and Env.top() == dialog, "the dialog of " .. label .. " is not on top")
    dialog.typed = tostring(value)
    Env.press("Save")
    assert(not Env.shown(dialog), "the dialog of " .. label .. " stayed open")
end

-- Closes every shown widget of a kind, as a tap outside it would.
function Env.dismiss(kind)
    local stack = Env.UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i] and stack[i].widget
        if w and w.kind == kind then
            Env.UIManager:close(w)
        end
    end
    Env.tick()
end

-- The widgets of a kind shown since index `from`.
function Env.widgets_of(kind, from)
    local out = {}
    for i = from or 1, #Env.widgets do
        if Env.widgets[i].kind == kind then
            out[#out + 1] = Env.widgets[i]
        end
    end
    return out
end

-- Counts the pixels whose colour differs between two buffers in the rect
-- x0, y0, w, h. Rows whose bytes are equal are skipped quickly when both
-- buffers are unrotated, of one type with whole bytes per pixel (not 4
-- bit grey) and of the same inversion: equal bytes are then equal colours.
-- Other rows go pixel by pixel.
function Env.differing(a, b, x0, y0, w, h)
    local bytes = a:getBytesPerPixel()
    local fast = a:getRotation() == 0 and b:getRotation() == 0 and a:getInverse() == b:getInverse()
        and a:getType() == b:getType() and bytes % 1 == 0
    local n = 0
    local fx, fy, lx, ly
    for y = y0, y0 + h - 1 do
        local same = false
        if fast then
            local pa = ffi.cast("uint8_t *", a.data) + y * a.stride + x0 * bytes
            local pb = ffi.cast("uint8_t *", b.data) + y * b.stride + x0 * bytes
            same = ffi.C.memcmp(pa, pb, w * bytes) == 0
        end
        if not same then
            for x = x0, x0 + w - 1 do
                local p, q = a:getPixel(x, y):getColorRGB32(), b:getPixel(x, y):getColorRGB32()
                if p.r ~= q.r or p.g ~= q.g or p.b ~= q.b then
                    n = n + 1
                    fx, fy = fx or x, fy or y
                    lx, ly = x, y
                end
            end
        end
    end
    if n > 0 and os.getenv("SMOKE_VERBOSE") then
        io.write(string.format("    %d pixels differ, first %d,%d last %d,%d\n", n, fx, fy, lx, ly))
    end
    return n
end

-- Helpers the smoke scripts share. They check with tests/helper.lua.

-- A full render of the canvas at its current view into a new buffer,
-- rough as a drag frame or clean; with `boxes` the pictures are the boxes
-- of a pan's frames (images.lua).
function Env.full_render(c, rough, boxes)
    local bb = Env.Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
    local saved = c.canvas_bb
    c.canvas_bb = bb
    c.renderer.rough = rough or false
    c.renderer.boxes = boxes or false
    c:redraw_all()
    c.renderer.rough = false
    c.renderer.boxes = false
    c.canvas_bb = saved
    return bb
end

-- The canvas buffer and the framebuffer both equal a full render.
function Env.shows_full_render(c, label)
    local T = require("helper")
    local ref = Env.full_render(c)
    T.eq(Env.differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": the canvas buffer")
    T.eq(Env.differing(ref, Env.Screen.bb, 0, 0, c.sw, c.sh), 0, label .. ": the screen")
    ref:free()
end

-- What the panel shows: a copy of the framebuffer that only takes the
-- areas a refresh was sent for, at the moment it was sent, the way e-ink
-- keeps whatever no update touched. Returns the copy and a function that
-- puts the screen's refresh calls back.
function Env.watch_panel(c)
    local Screen = Env.Screen
    local sw, sh = c.sw, c.sh
    local panel = Env.Blitbuffer.new(sw, sh, Screen.bb:getType())
    panel:blitFrom(Screen.bb, 0, 0, 0, 0, sw, sh)
    local function take(x, y, w, h)
        x, y, w, h = x or 0, y or 0, w or sw, h or sh
        panel:blitFrom(Screen.bb, x, y, x, y, w, h)
    end
    local saved = {}
    for _, kind in ipairs({ "Fast", "A2", "UI", "Partial", "Full", "FlashUI", "FlashPartial" }) do
        local name = "refresh" .. kind
        local real = Screen[name]
        saved[name] = real
        Screen[name] = function(self, x, y, w, h, ...)
            take(x, y, w, h)
            return real(self, x, y, w, h, ...)
        end
    end
    -- A region marked dirty is refreshed after the repaint.
    local real_dirty, real_paint = UIManager.setDirty, UIManager.forceRePaint
    local pending = {}
    UIManager.setDirty = function(self, widget, mode, area)
        if type(mode) == "function" then
            mode, area = mode()
        end
        pending[#pending + 1] = area or false
        return real_dirty(self, widget, mode, area)
    end
    UIManager.forceRePaint = function(self)
        real_paint(self)
        for _, r in ipairs(pending) do
            if r then take(r.x, r.y, r.w, r.h) else take() end
        end
        pending = {}
    end
    return panel, function()
        for name, fn in pairs(saved) do
            Screen[name] = fn
        end
        UIManager.setDirty, UIManager.forceRePaint = real_dirty, real_paint
    end
end

-- Runs `fn` while watching the panel, then checks that the panel shows a
-- full render 0.6 s later, and after the clean refresh that the canvas
-- buffer, the screen and the panel do.
function Env.panel_check(c, label, fn)
    local T = require("helper")
    local panel, restore = Env.watch_panel(c)
    local function panel_shows(when)
        local ref = Env.full_render(c)
        T.eq(Env.differing(ref, panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel " .. when)
        ref:free()
    end
    local ok, err = pcall(function()
        fn()
        Env.advance(0.6)
        panel_shows("right after")
        Env.advance(6)
        Env.shows_full_render(c, label)
        panel_shows("after the clean refresh")
    end)
    restore()
    panel:free()
    if not ok then
        error(err, 0)
    end
end

-- A quick pen tap.
function Env.pen_tap(x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.05)
    Env.pen_up(x, y)
    Env.tick()
end

-- Selects the topmost element under a screen point by resting the pen,
-- then waits `after` seconds (default 1.5).
function Env.hold_select(c, x, y, after)
    Env.pen_down(x, y, 1000)
    Env.advance(0.7)
    Env.pen_up(x, y)
    after = after or 1.5
    if after > 0 then
        Env.advance(after)
    end
    require("helper").truthy(c.selection, "the hold selected")
end

-- Presses the button labelled `text` on the top widget, or OK, Cancel or
-- another button of a confirm box on top, and repaints at once after a
-- button's callback the way KOReader's Button does. Returns the widget.
function Env.press_top(text)
    local top = Env.top()
    assert(top, "nothing is shown")
    if top.kind == "confirm" then
        if (top.ok_text or "OK") == text then
            if top.ok_callback then top.ok_callback() end
            UIManager:close(top)
            Env.tick()
            return top
        elseif (top.cancel_text or "Cancel") == text then
            if top.cancel_callback then top.cancel_callback() end
            UIManager:close(top)
            Env.tick()
            return top
        end
        -- Its other buttons close it after their callback too.
        for _, row in ipairs(top.other_buttons or {}) do
            for _, b in ipairs(row) do
                if b.text == text then
                    if b.callback then b.callback() end
                    UIManager:close(top)
                    Env.tick()
                    return top
                end
            end
        end
    end
    local texts = {}
    -- An image viewer keeps its buttons in a button table.
    local rows = top.buttons or (top.button_table and top.button_table.buttons) or {}
    for _, row in ipairs(rows) do
        for _, b in ipairs(row) do
            if b.text == text then
                b.callback()
                UIManager:forceRePaint()
                Env.tick()
                return top
            end
            texts[#texts + 1] = b.text
        end
    end
    error("no button " .. text .. " on top (" .. tostring(top.kind) .. ": " .. table.concat(texts, ", ") .. ")", 2)
end

-- KOReader's turnOnWifiAndWaitForConnection as it goes on a Kobo: it
-- shows "Connecting to Wi-Fi…", an info message the canvas lets the pen
-- close, returns it, and calls back once connected; NetworkMgr's
-- pending_connection is true meanwhile. up() brings Wi-Fi up. give_up()
-- is KOReader giving up after about 45 s: it closes its message, shows
-- its error (wifi.error) and calls nothing back. end_quietly() ends the
-- attempt without a word, as closing KOReader's list of networks does.
function Env.koreader_wifi()
    local InfoMessage = require("ui/widget/infomessage")
    local NetworkMgr = Env.NetworkMgr
    local wifi = { asked = 0 }
    function NetworkMgr.turnOnWifiAndWaitForConnection(_, fn)
        wifi.asked = wifi.asked + 1
        wifi.fn = fn
        NetworkMgr.pending_connection = true
        wifi.info = InfoMessage:new{ text = "Connecting to Wi-Fi…" }
        UIManager:show(wifi.info)
        return wifi.info
    end
    function wifi.up()
        NetworkMgr.wifi = true
        UIManager:close(wifi.info)
        wifi.fn()
        NetworkMgr.pending_connection = false
        Env.tick()
    end
    function wifi.give_up()
        NetworkMgr.pending_connection = false
        UIManager:close(wifi.info)
        wifi.error = InfoMessage:new{ text = "Error connecting to the network" }
        UIManager:show(wifi.error)
        Env.tick()
    end
    function wifi.end_quietly()
        NetworkMgr.pending_connection = false
        UIManager:close(wifi.info)
        Env.tick()
    end
    return wifi
end

-- A picture of 160 by 80 pixels stretched over the screen rect from (x1,
-- y1) to (x2, y2), added the way code adds one (canvas_pictures.lua).
-- `opts` go to add_image. The decoder stand-in makes every picture plain
-- grey 0x80.
function Env.add_picture(c, x1, y1, x2, y2, opts)
    local Blitbuffer = Env.Blitbuffer
    local pic = Blitbuffer.new(160, 80, Blitbuffer.TYPE_BBRGB32)
    pic:fill(Blitbuffer.ColorRGB32(0x30, 0x60, 0x90, 0xFF))
    local cx1, cy1 = c.view:to_canvas(x1, y1)
    local cx2, cy2 = c.view:to_canvas(x2, y2)
    local o = { box = { cx1, cy1, cx2, cy2 } }
    for k, v in pairs(opts or {}) do
        o[k] = v
    end
    local el = assert(c:add_image_bb(pic, o))
    pic:free()
    Env.advance(2)
    return el
end

-- Pixels of the pictures' grey (the decoder stand-in's 0x80, see
-- add_picture) in the rect x, y, w, h of an unrotated buffer, read
-- through its memory: 32 bit RGB (the Libra Colour) or 8 bit grey.
function Env.picture_pixels(bb, x, y, w, h)
    local Blitbuffer = Env.Blitbuffer
    assert(bb:getRotation() == 0, "an unrotated buffer")
    local rgb = bb:getType() == Blitbuffer.TYPE_BBRGB32
    assert(rgb or bb:getType() == Blitbuffer.TYPE_BB8, "a 32 bit RGB or 8 bit grey buffer")
    local n = 0
    local stride = tonumber(bb.stride)
    local p = ffi.cast("uint8_t *", bb.data)
    for py = y, y + h - 1 do
        local row = py * stride
        for px = x, x + w - 1 do
            if rgb then
                local i = row + 4 * px
                if p[i] == 0x80 and p[i + 1] == 0x80 and p[i + 2] == 0x80 then
                    n = n + 1
                end
            elseif p[row + px] == 0x80 then
                n = n + 1
            end
        end
    end
    return n
end

-- The screen rect of a picture element at `view`, rounded as the picture
-- painter rounds it (images.lua).
function Env.screen_rect(view, el)
    local x, y = view:to_screen(el.x, el.y)
    local floor = math.floor
    return floor(x + 0.5), floor(y + 0.5), floor(el.width * view.scale + 0.5), floor(el.height * view.scale + 0.5)
end

-- True when the rect x, y, w, h of a buffer shows the box that stands in
-- for a picture during a pan or a drag (images.lua): a black border two
-- pixels wide, a black cross from corner to corner, white elsewhere
-- inside and nothing of the picture. Returns false and why not
-- otherwise. Pixels for which skip(x, y) (optional) is true are not
-- looked at, such as those under the handles of a selection.
function Env.shows_box(bb, x, y, w, h, skip)
    local floor = math.floor
    local function black(px, py)
        if skip and skip(px, py) then
            return true
        end
        local p = bb:getPixel(px, py):getColorRGB32()
        return p.r == 0 and p.g == 0 and p.b == 0
    end
    local function white(px, py)
        if skip and skip(px, py) then
            return true
        end
        local p = bb:getPixel(px, py):getColorRGB32()
        return p.r == 0xFF and p.g == 0xFF and p.b == 0xFF
    end
    for i = 0, w - 1 do
        for k = 0, 1 do
            if not (black(x + i, y + k) and black(x + i, y + h - 1 - k)) then
                return false, string.format("border not black at column %d", x + i)
            end
        end
    end
    for j = 0, h - 1 do
        for k = 0, 1 do
            if not (black(x + k, y + j) and black(x + w - 1 - k, y + j)) then
                return false, string.format("border not black at row %d", y + j)
            end
        end
    end
    -- Each diagonal is black about where it should be.
    for _, t in ipairs({ 0.2, 0.5, 0.8 }) do
        local py = floor(y + 2 + (h - 4) * t)
        for _, d in ipairs({ { x + 2, x + w - 2 }, { x + w - 2, x + 2 } }) do
            local px = floor(d[1] + (d[2] - d[1]) * t)
            local found = false
            for dx = -2, 2 do
                found = found or black(px + dx, py)
            end
            if not found then
                return false, string.format("no cross near %d,%d", px, py)
            end
        end
    end
    -- White between the arms of the cross.
    for _, p in ipairs({ { 0.5, 0.25 }, { 0.5, 0.75 }, { 0.2, 0.5 }, { 0.8, 0.5 } }) do
        local px, py = floor(x + w * p[1]), floor(y + h * p[2])
        if not white(px, py) then
            return false, string.format("not white at %d,%d", px, py)
        end
    end
    local grey = Env.picture_pixels(bb, x, y, w, h)
    if grey > 0 then
        return false, string.format("%d picture pixels", grey)
    end
    return true
end

-- Counts the scaled copies of pictures made while `fn` runs, by the
-- scaler or, larger than the picture, by stretching (images.lua).
function Env.scalings(c, fn)
    local images = c.images
    local own = rawget(images, "make_copy")
    local real = images.make_copy
    local n = 0
    images.make_copy = function(...)
        n = n + 1
        return real(...)
    end
    local ok, err = pcall(fn)
    images.make_copy = own
    if not ok then
        error(err, 0)
    end
    return n
end

-- A copy of the plugin's saved settings.
function Env.settings_snapshot()
    local out = {}
    for k, v in pairs(Env.settings_files[next(Env.settings_files)] or {}) do
        out[k] = v
    end
    return out
end

-- Fails when a scheduled task or logger.err recorded an error.
function Env.check_errors()
    if #Env.errors > 0 then
        local all = table.concat(Env.errors, "\n\n")
        Env.errors = {}
        error("errors inside scheduled tasks or callbacks:\n" .. all, 2)
    end
end

function Env.setup(opts)
    opts = opts or {}
    -- Use KOReader's C blitter when the smoke runner points at the build's
    -- libblitbuffer.so. The default remains the Lua implementation.
    Env.libblitbuffer = Env.libblitbuffer or os.getenv("KOBODRAW_LIBBLITBUFFER")
    -- The same run every time: random ids and the wall clock follow the
    -- fake clock.
    math.randomseed(opts.seed or 7)
    Env.epoch = opts.epoch or Env.epoch
    -- The JIT may fuse a multiply and an add (on ARM64), which rounds
    -- differently from the interpreter, so a compiled render can differ
    -- from an interpreted one of the same view by a pixel. Interpreted
    -- only, renders compare exactly.
    jit.off()
    local os_time = os.time
    os.time = function(t)
        if t then
            return os_time(t)
        end
        return math.floor(Env.epoch + Env.clock)
    end
    package.path = tests_dir .. "/?.lua;" .. package.path
    dofile(plugin_dir .. "/loader.lua").register(plugin_dir)
    load_blitbuffer()
    setup_modules(opts)
    Env.Blitbuffer = Blitbuffer
    return Env
end

return Env
