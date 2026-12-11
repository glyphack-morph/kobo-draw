--[[
A model of the e-ink panel and its driver for the smoke tests: it stands
in for the direct driver access of canvas_widget.lua (Hwtcon), and watches
KOReader's Screen.refresh* calls and the regions UIManager refreshes after
a repaint. Every update gets the time the panel needs for its kind, as
measured on a Kobo Libra Colour (speed test reports 1 and 2), counted from
the moment its send call returned (the simulator's send calls take no
time). When the screen shows colour (Device:hasKaleidoWfm() and
Screen:isColorEnabled(), as on the Libra Colour with colour on), the clean
and flashing refreshes of coloured content become GLRC16 and GCC16 as on
the device: the canvas's when it says the content is coloured, KOReader's
when the refresh is dithered (the canvas widget is). The model records:

- every update: what sent it, its kind, rect, start and end;
- every update that starts over a rect where an earlier update still runs
  (a collision on the device: the driver would redraw those pixels later
  with a slow waveform), except live ink over live ink;
- that slow redraw: an update that starts where another one still drives
  its own waveform is held there and redrawn when that waveform ends,
  with GCC16 (GC16 with colour off), so it ends that much later and the
  driver's wait for it blocks that long. Live ink does this to the ink
  before it, as on the device, where the clean refresh after a black
  zigzag went out 0.6 to 0.8 s after the pen lift with a clean delay of
  30 ms, which fits the canvas's wait for the ink blocking that long
  (picture speed test of 2026-12-11);
- a copy of what the panel shows: the framebuffer's pixels of each update's
  rect at the moment it starts, the way e-ink keeps whatever no update
  touched.

The driver's wait for an update blocks until the model says that update
is done, so the clock moves on as it would on the device.

Usage, after a canvas is open:

  local Model = dofile(Env.tests_dir .. "/panel_model.lua")
  local m = Model.attach(Env, canvas)
  ... drive the canvas ...
  m:collisions() -- lists of strings: updates that started over a running
                 -- one, and live ink that did over anything but live ink
  m.panel        -- the copy of what the panel shows
  m:detach()
]]

local Model = {}
Model.__index = Model

-- Seconds each kind of update runs after its send call returned.
Model.TIME = {
    du = 0.225, du_skip = 0.22, a2 = 0.13, auto = 0.32, glr16 = 0.33, glrc16 = 0.65,
    gc16 = 0.41, gcc16 = 0.62,
}

-- KOReader's refresh calls on an MTK Kobo with colour off, and what
-- UIManager's refresh types become.
local SCREEN_KINDS = { Fast = "du", A2 = "a2", UI = "auto", Partial = "glr16", Full = "gc16",
    FlashUI = "auto", FlashPartial = "glr16" }
local DIRTY_KINDS = { fast = "du", a2 = "a2", ui = "auto", partial = "glr16", full = "gc16",
    flashui = "auto", flashpartial = "glr16" }
-- With colour on, KOReader turns a dithered REAGL refresh into GLRC16 and
-- a dithered full one into GCC16 (framebuffer_mxcfb.lua).
local COLOUR_KINDS = { glr16 = "glrc16", gc16 = "gcc16" }

function Model.attach(Env, canvas)
    local Screen, UI = Env.Screen, Env.UIManager
    local function colour()
        return Env.Device.hasKaleidoWfm() and Screen:isColorEnabled() and true or false
    end
    local function coloured(kind, dithered)
        return dithered and colour() and COLOUR_KINDS[kind] or kind
    end
    local self = setmetatable({
        Env = Env, canvas = canvas, updates = {}, violations = {}, live_over = {}, saved = {}, live = false,
        by_marker = {}, colour = colour,
    }, Model)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.panel = Env.Blitbuffer.new(sw, sh, Screen.bb:getType())
    self.panel:blitFrom(Screen.bb, 0, 0, 0, 0, sw, sh)

    -- The driver stand-in, with the methods of canvas_widget's Hwtcon.
    local hw = { sent = {} }
    local function direct(kind, via)
        return function(_, x, y, w, h)
            local marker = Screen:_get_next_marker()
            self:start(kind, via, x, y, w, h, marker)
            hw.sent[#hw.sent + 1] = { via, x, y, w, h }
            return true
        end
    end
    hw.send_pen = direct("a2", "pen")
    hw.send_gentle = direct("auto", "gentle")
    function hw:send_du(x, y, w, h, skip)
        return direct(skip and "du_skip" or "du", skip and "du_skip" or "du")(self, x, y, w, h)
    end
    function hw:send_a2(x, y, w, h)
        return direct("a2", "a2_skip")(self, x, y, w, h)
    end
    function hw:send_clean(x, y, w, h, colored)
        return direct(coloured("glr16", colored), "clean")(self, x, y, w, h)
    end
    function hw:send_full(x, y, w, h, colored)
        return direct(coloured("gc16", colored), "full")(self, x, y, w, h)
    end
    function hw.wait_complete(_, marker)
        local u = self.by_marker[marker]
        if u and u.finish > Env.clock then
            -- The wait blocks until the panel is done.
            Env.clock = u.finish
        end
        return true
    end
    function hw.get_powerdown_delay() return 500 end
    function hw.set_powerdown_delay() return true end
    self.hw = hw
    canvas.hwtcon = hw
    canvas.refresh = canvas:new_refresh_state()
    canvas.pacer = canvas:new_pacer()
    canvas.inflight = canvas:new_inflight()

    -- KOReader's refresh calls.
    for name, kind in pairs(SCREEN_KINDS) do
        local fn = "refresh" .. name
        local real = Screen[fn]
        self.saved[fn] = real
        Screen[fn] = function(scr, x, y, w, h, dither, ...)
            local r = real(scr, x, y, w, h, dither, ...)
            self:start(coloured(kind, dither), fn, x or 0, y or 0, w or sw, h or sh, Screen.marker)
            return r
        end
    end
    -- UIManager refreshes the regions marked dirty after its repaint.
    local real_dirty, real_paint = UI.setDirty, UI.forceRePaint
    self.saved.setDirty, self.saved.forceRePaint = real_dirty, real_paint
    local pending = {}
    UI.setDirty = function(ui, widget, mode, area)
        if type(mode) == "function" then
            mode, area = mode()
        end
        if mode and DIRTY_KINDS[mode] then
            pending[#pending + 1] = { mode, area, type(widget) == "table" and widget.dithered }
        end
        return real_dirty(ui, widget, mode, area)
    end
    -- UIManager joins the overlapping regions of one repaint into one
    -- refresh, with the slower kind, dithered when a repainted widget is.
    UI.forceRePaint = function(ui)
        real_paint(ui)
        local regions = {}
        local dithered = false
        for _, p in ipairs(pending) do
            dithered = dithered or p[3] and true or false
        end
        for _, p in ipairs(pending) do
            local a = p[2]
            local r = { kind = coloured(DIRTY_KINDS[p[1]], dithered), mode = p[1], x = a and a.x or 0, y = a and a.y or 0,
                w = a and a.w or sw, h = a and a.h or sh }
            local joined = true
            while joined do
                joined = false
                for i, q in ipairs(regions) do
                    if r.x < q.x + q.w and q.x < r.x + r.w and r.y < q.y + q.h and q.y < r.y + r.h then
                        local x, y = math.min(r.x, q.x), math.min(r.y, q.y)
                        r.w, r.h = math.max(r.x + r.w, q.x + q.w) - x, math.max(r.y + r.h, q.y + q.h) - y
                        r.x, r.y = x, y
                        if Model.TIME[q.kind] > Model.TIME[r.kind] then
                            r.kind, r.mode = q.kind, q.mode
                        end
                        table.remove(regions, i)
                        joined = true
                        break
                    end
                end
            end
            regions[#regions + 1] = r
        end
        for _, r in ipairs(regions) do
            self:start(r.kind, "UIManager " .. r.mode, r.x, r.y, r.w, r.h, nil)
        end
        pending = {}
    end
    -- Live ink: what flush_refresh sends.
    local real_flush = canvas.flush_refresh
    canvas.flush_refresh = function(c, ...)
        self.live = true
        local ok, err = pcall(real_flush, c, ...)
        self.live = false
        if not ok then
            error(err, 0)
        end
    end
    return self
end

-- An update starts now over the rect. Where it lands on an update that
-- still drives its own waveform it is held, and redrawn with the slow
-- waveform once that one's waveform ended.
function Model:start(kind, via, x, y, w, h, marker)
    local Env = self.Env
    local now = Env.clock
    local own = now + Model.TIME[kind]
    local u = { kind = kind, via = via, x = x, y = y, w = w, h = h, start = now, own = own,
        finish = own, live = self.live, marker = marker }
    local redraw = Model.TIME[self.colour() and "gcc16" or "gc16"]
    for _, v in ipairs(self.updates) do
        local over = v.finish > now and x < v.x + v.w and v.x < x + w and y < v.y + v.h and v.y < y + h
        if over and v.own > now then
            u.finish = math.max(u.finish, v.own + redraw)
        end
        if over and not (u.live and v.live) then
            -- Live ink never waits, by design: it only adds black pixels and
            -- its latency comes first. Kept apart from the rest.
            local list = u.live and self.live_over or self.violations
            list[#list + 1] = string.format(
                "%s%s %d,%d %dx%d at %.3f s starts over %s%s %d,%d %dx%d sent %.0f ms before",
                u.live and "live " or "", via, x, y, w, h, now - (self.t0 or 0),
                v.live and "live " or "", v.via, v.x, v.y, v.w, v.h, (now - v.start) * 1000)
        end
    end
    self.updates[#self.updates + 1] = u
    if marker then
        self.by_marker[marker] = u
    end
    self.panel:blitFrom(Env.Screen.bb, x, y, x, y, w, h)
end

-- Collisions recorded since the last call, and forgets them: updates
-- other than live ink that started over a running update, and live ink
-- that started over a running update other than live ink.
function Model:collisions()
    local v, l = self.violations, self.live_over
    self.violations, self.live_over = {}, {}
    return v, l
end

-- Marks the start of a flow, for the times in the messages.
function Model:mark()
    self.t0 = self.Env.clock
    self.first = #self.updates + 1
end

-- The updates since the last mark, one line each.
function Model:timeline()
    local out = {}
    for i = self.first or 1, #self.updates do
        local u = self.updates[i]
        out[#out + 1] = string.format("%7.0f ms %s%-22s %4d,%4d %4dx%-4d until %.0f", (u.start - (self.t0 or 0)) * 1000,
            u.live and "live " or "     ", u.via, u.x, u.y, u.w, u.h, (u.finish - (self.t0 or 0)) * 1000)
    end
    return out
end

-- Puts back everything attach replaced.
function Model:detach()
    local Env, c = self.Env, self.canvas
    for name, fn in pairs(self.saved) do
        if name == "setDirty" or name == "forceRePaint" then
            Env.UIManager[name] = fn
        else
            Env.Screen[name] = fn
        end
    end
    c.flush_refresh = nil
    c:restore_powerdown_delay()
    c.hwtcon = nil
    c.refresh = c:new_refresh_state()
    c.pacer = c:new_pacer()
    c.inflight = c:new_inflight()
end

return Model
