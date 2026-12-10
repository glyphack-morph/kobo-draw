--[[
Smoke test of the selection's menu button, Send to computer and Delete:
loads the real main.lua and canvas_widget.lua over the stand-ins of
tests/smoke_env.lua. Covers where the button goes, that whatever wipes the
selection frame wipes the button too, how the pen and a finger open the
menu, the clip request and its answer, and Delete in the menu: what it
removes, one undo, the sync, the panel after the menu closes, and a finger
pressing it while the pen is still down. Run on its own:

  luajit tests/smoke_clip.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_clip.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local CanvasClip = require("kobodraw.canvas_clip")
local Selection = require("kobodraw.selection")
local Toolbar = require("kobodraw.toolbar")
local codec = require("kobodraw.jsoncodec")

local plugin = KoboDraw:new{}
local differing = Env.differing

local function canvas()
    return Canvas.current()
end

-- A full render of the canvas at its current view into a new buffer.
local function full_render(c)
    local bb = Env.Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
    local saved = c.canvas_bb
    c.canvas_bb = bb
    c:redraw_all()
    c.canvas_bb = saved
    return bb
end

-- The canvas buffer and the framebuffer both equal a full render.
local function shows_full_render(c, label)
    local ref = full_render(c)
    T.eq(differing(ref, c.canvas_bb, 0, 0, c.sw, c.sh), 0, label .. ": the canvas buffer")
    T.eq(differing(ref, Env.Screen.bb, 0, 0, c.sw, c.sh), 0, label .. ": the screen")
end

-- What the panel shows: a copy of the framebuffer that only takes the
-- areas a refresh was sent for, at the moment it was sent. Returns the
-- copy and a function that puts the screen's refresh calls back.
local function watch_panel(c)
    local Screen, UI = Env.Screen, Env.UIManager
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
    local real_dirty, real_paint = UI.setDirty, UI.forceRePaint
    local pending = {}
    UI.setDirty = function(self, widget, mode, area)
        if type(mode) == "function" then
            mode, area = mode()
        end
        pending[#pending + 1] = area or false
        return real_dirty(self, widget, mode, area)
    end
    UI.forceRePaint = function(self)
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
        UI.setDirty, UI.forceRePaint = real_dirty, real_paint
    end
end

-- Runs `fn` while watching the panel, then checks that the panel shows a
-- full render, right away and after the clean refresh.
local function panel_check(c, label, fn)
    local panel, restore = watch_panel(c)
    local ok, err = pcall(function()
        fn()
        Env.advance(0.6)
        T.eq(differing(full_render(c), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel right after")
        Env.advance(6)
        T.eq(differing(full_render(c), panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel after the clean refresh")
    end)
    restore()
    if not ok then
        error(err, 0)
    end
end

-- Selects the topmost element under a screen point by resting the pen.
local function hold_select(c, x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.7)
    Env.pen_up(x, y)
    Env.advance(1.5)
    T.truthy(c.selection, "the hold selected")
end

-- A finger tap, after the pen left long enough ago for fingers to count.
local function finger_tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

-- A quick pen tap.
local function pen_tap(x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.05)
    Env.pen_up(x, y)
    Env.tick()
end

local function button(c)
    local x, y, w, h = c:selection_button()
    return x and { x, y, w, h } or nil
end

local function inside(a, b)
    return a[1] >= b[1] and a[2] >= b[2] and a[1] + a[3] <= b[1] + b[3] and a[2] + a[4] <= b[2] + b[4]
end

local function overlaps(a, b)
    return a[1] < b[1] + b[3] and b[1] < a[1] + a[3] and a[2] < b[2] + b[4] and b[2] < a[2] + a[4]
end

-- The button lies in the drawable area, off the toolbar, and inside the
-- selection's screen area.
local function well_placed(c, label)
    local b = button(c)
    T.truthy(b, label .. ": the button shows")
    local top, left = c:drawable_top(), c:drawable_left()
    T.truthy(inside(b, { left, top, c.sw - left, c.sh - top }), label .. ": inside the drawable area")
    for _, r in ipairs(c.toolbar:rects(c.state)) do
        T.falsy(overlaps(b, r), label .. ": clear of the toolbar")
    end
    T.truthy(inside(b, { c:selection_area() }), label .. ": inside the selection area")
    T.truthy(b[3] >= 56 and b[4] >= 56, label .. ": a touch target of 56 pixels")
    return b
end

-- The note opens with the bars closed; the tests start from a pen stroke.
plugin:new_note()
Env.tick()

local function fresh_stroke(c, points)
    c:deselect()
    Env.stroke(points)
    return c.note.elements[#c.note.elements]
end

T.case("the button shows above the top right corner of the frame", function()
    local c = canvas()
    T.falsy(c.state.top_open)
    fresh_stroke(c, { 250, 400, 300, 420, 350, 400 })
    hold_select(c, 300, 420)
    local b = well_placed(c, "normal")
    local fx, fy, fw = c.selection:frame(c.view)
    local half = math.ceil(Selection.HANDLE / 2)
    T.eq(b[1] + b[3], fx + fw + half, "right edge at the handle's outer edge")
    T.truthy(b[2] + b[4] <= fy - half, "above the corner handle")
    shows_full_render(c, "selected")
    -- The button is drawn: its pixels differ from a render without it.
    local without = c.selection
    c.selection = nil
    local bare = full_render(c)
    c.selection = without
    T.truthy(differing(bare, c.canvas_bb, b[1], b[2], b[3], b[4]) > 100, "the button is painted")
    Env.check_errors()
end)

T.case("the button goes below the frame without room above, and keeps inside the area", function()
    local c = canvas()
    -- Near the top edge with the bars closed.
    fresh_stroke(c, { 250, 30, 300, 40, 350, 30 })
    hold_select(c, 300, 40)
    local b = well_placed(c, "top edge")
    local fy, fh = select(2, c.selection:frame(c.view)), select(4, c.selection:frame(c.view))
    T.truthy(b[2] >= fy + fh, "below the frame")
    -- The open top bar pushes it below as well, and back up when it closes.
    c:on_button("top")
    local bar = c:drawable_top()
    c:on_button("top")
    Env.advance(1)
    local y = bar + 30
    fresh_stroke(c, { 250, y, 300, y + 10, 350, y })
    hold_select(c, 300, y + 10)
    local up = well_placed(c, "below the bar, room above")
    T.truthy(up[2] < select(2, c.selection:frame(c.view)), "above with the bar closed")
    c:on_button("top")
    Env.advance(1)
    local down = well_placed(c, "top bar open")
    T.truthy(down[2] > up[2], "moved below the frame")
    shows_full_render(c, "after the bar opened")
    c:on_button("top")
    Env.advance(1)
    T.same(button(c), up, "back above")
    shows_full_render(c, "after the bar closed")
    -- The corner toggles at the top left.
    fresh_stroke(c, { 10, 175, 30, 180, 50, 175 })
    hold_select(c, 30, 180)
    local t = well_placed(c, "by the toggles")
    T.falsy(overlaps(t, { 0, 0, Toolbar.CELL, 2 * Toolbar.CELL }))
    -- The right edge.
    fresh_stroke(c, { 540, 500, 570, 510, 598, 500 })
    hold_select(c, 570, 510)
    local r = well_placed(c, "right edge")
    T.eq(r[1] + r[3], c.sw, "pushed left to the edge")
    -- A selection taller than the screen: no room above nor below.
    fresh_stroke(c, { 300, 2, 310, 400, 300, 798 })
    hold_select(c, 310, 400)
    well_placed(c, "tall selection")
    shows_full_render(c, "tall selection")
    c:deselect()
    Env.check_errors()
end)

T.case("selecting, deselecting, Delete, a move and undo wipe the button", function()
    local c = canvas()
    fresh_stroke(c, { 250, 500, 300, 520, 350, 500 })
    local el = c.note.elements[#c.note.elements]
    panel_check(c, "select", function() hold_select(c, 300, 520) end)
    T.truthy(inside(button(c), { c:selection_area() }))
    panel_check(c, "deselect", function() pen_tap(100, 700) end)
    T.falsy(c.selection)
    shows_full_render(c, "after deselect")
    -- A move: the button leaves with the first preview and comes back.
    hold_select(c, 300, 520)
    panel_check(c, "move", function()
        Env.pen_down(300, 510, 1000)
        for i = 1, 6 do
            Env.pen_move(300 + i * 30, 510 - i * 40)
        end
        Env.pen_up(480, 270)
    end)
    T.truthy(c.note.by_id[el.id].x > el.x, "moved")
    T.truthy(button(c), "the button is back")
    shows_full_render(c, "after the move")
    panel_check(c, "undo", function() c:on_button("undo") end)
    shows_full_render(c, "after the undo")
    panel_check(c, "Delete", function() c:delete_selection() end)
    T.falsy(c.note.by_id[el.id], "deleted")
    shows_full_render(c, "after Delete")
    c:on_button("undo")
    Env.advance(1)
    Env.check_errors()
end)

T.case("erasing the selected element with the eraser end wipes the button", function()
    local c = canvas()
    fresh_stroke(c, { 250, 620, 300, 640, 350, 620 })
    local n = #c.note.elements
    hold_select(c, 300, 640)
    panel_check(c, "eraser end", function()
        Env.pen_tool = 2
        Env.pen_down(250, 620)
        T.falsy(c.selection, "the selection is dropped when the eraser touches")
        Env.pen_move(300, 640)
        Env.pen_move(350, 620)
        Env.pen_up(350, 620)
        Env.pen_tool = 1
    end)
    Env.pen_tool = 1
    T.truthy(#c.note.elements < n, "erased")
    shows_full_render(c, "after erasing")
    Env.check_errors()
end)

T.case("a change from the hub and a new style move the button", function()
    local c = canvas()
    local el = fresh_stroke(c, { 250, 300, 300, 320, 350, 300 })
    hold_select(c, 300, 320)
    local copy = {}
    for k, v in pairs(el) do copy[k] = v end
    copy.x = copy.x + 60
    copy.y = copy.y + 40
    copy.updated = el.updated + 1000
    copy.version = (el.version or 1) + 1
    c:on_remote({ t = "update", note = c.note.id, el = copy })
    shows_full_render(c, "after a remote move")
    -- A wider stroke makes the frame larger, and the button moves.
    local before = button(c)
    c:restyle_selection("strokeWidth", 16)
    T.truthy(button(c)[2] < before[2], "the button moved up")
    shows_full_render(c, "after a new stroke width")
    c:deselect()
    Env.check_errors()
end)

T.case("a pen tap on the button opens the menu above the note; the selection stays", function()
    local c = canvas()
    fresh_stroke(c, { 250, 400, 300, 420, 350, 400 })
    hold_select(c, 300, 420)
    local n = #c.note.elements
    local b = button(c)
    local from = #Env.widgets + 1
    pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    local menu = Env.widgets_of("buttons", from)[1]
    T.truthy(menu, "a menu opened")
    T.eq(Env.top(), menu, "on top of the canvas")
    T.truthy(menu.modal, "modal, so it shows above the modal canvas")
    T.eq(#menu.buttons, 3)
    T.eq(menu.buttons[1][1].text, "Send to computer")
    T.eq(menu.buttons[2][1].text, "Share by email")
    T.eq(menu.buttons[3][1].text, "Delete")
    T.truthy(c.selection, "the selection stays")
    T.eq(#c.note.elements, n, "no ink, no move")
    Env.dismiss("buttons")
    -- A pen that goes down on the button and lifts elsewhere does nothing.
    from = #Env.widgets + 1
    Env.pen_down(b[1] + 5, b[2] + 5, 1000)
    Env.pen_move(b[1] + 40, b[2] - 60)
    Env.pen_up(b[1] + 40, b[2] - 60)
    Env.tick()
    T.eq(#Env.widgets_of("buttons", from), 0, "no menu")
    T.truthy(c.selection, "still selected")
    T.eq(#c.note.elements, n, "no ink")
    -- Resting the pen on the button selects nothing new.
    Env.pen_down(b[1] + 5, b[2] + 5, 1000)
    Env.advance(0.7)
    T.eq(c.pen.mode, "menu")
    Env.pen_up(b[1] + 5, b[2] + 5)
    Env.tick()
    Env.dismiss("buttons")
    shows_full_render(c, "after the menu closed")
    Env.check_errors()
end)

T.case("a finger tap opens the menu, but not while Lock is on", function()
    local c = canvas()
    local b = button(c)
    T.truthy(b, "still selected")
    local from = #Env.widgets + 1
    finger_tap(c, b[1] + b[3] / 2, b[2] + b[4] / 2)
    T.eq(#Env.widgets_of("buttons", from), 1, "the menu opened")
    Env.dismiss("buttons")
    c.state.pan_lock = true
    from = #Env.widgets + 1
    finger_tap(c, b[1] + b[3] / 2, b[2] + b[4] / 2)
    T.eq(#Env.widgets_of("buttons", from), 0, "no menu with Lock on")
    T.truthy(c.selection, "and the selection stays")
    -- The pen still opens it.
    pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    T.eq(#Env.widgets_of("buttons", from), 1, "the pen opens it with Lock on")
    Env.dismiss("buttons")
    c.state.pan_lock = false
    Env.check_errors()
end)

T.case("the button hides in write in box mode", function()
    local c = canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 200, 300, 260, 380, 300 })
    c:on_button("pen")
    local rect = c.note.elements[#c.note.elements]
    c:select({ rect.id })
    T.truthy(button(c))
    c:enter_write_mode(rect.id)
    Env.advance(1)
    T.truthy(c.writing)
    T.eq(c:button_bounds(), nil)
    T.eq(button(c), nil)
    c:leave_write_mode(true)
    Env.advance(1)
    Env.check_errors()
end)

-- The shared sync client as if connected to a hub that saves clips, with
-- the queue cleared. Returns a function that puts it back.
local function connect(c, opts)
    opts = opts or {}
    local sync = c.sync
    local saved = { state = sync.state, hub_clips = sync.hub_clips, queue = sync.queue }
    sync.state = "ready"
    sync.hub_clips = opts.clips ~= false
    sync.queue = {}
    sync.blocked_reason = function() return opts.blocked end
    return function()
        sync.state, sync.hub_clips, sync.queue = saved.state, saved.hub_clips, saved.queue
        sync.blocked_reason = nil
    end
end

-- Presses Send to computer in the menu of the selection.
local function send(c)
    c:open_selection_menu()
    Env.tick()
    Env.press("Send to computer")
end

local function clip_lines(sync)
    local out = {}
    for _, m in ipairs(sync.queue) do
        if m.t == "clip" then
            out[#out + 1] = m
        end
    end
    return out
end

-- The text of the newest toast shown since index `from`.
local function toast_text(from)
    local list = Env.widgets_of("info", from)
    return list[#list] and list[#list].text
end

T.case("Send to computer asks the hub and the toast says what the Mac saved", function()
    local c = canvas()
    -- A rectangle with a text inside, and a stroke beside it.
    c:on_button("rectangle")
    Env.stroke({ 150, 450, 250, 500, 330, 540 })
    c:on_button("pen")
    local rect = c.note.elements[#c.note.elements]
    local BoundText = require("kobodraw.boundtext")
    local Excalidraw = require("kobodraw.excalidraw")
    local Ink = require("kobodraw.ink")
    local now = c.note:now_ms()
    local text = BoundText.new_text(c.note:next_id("text"), rect, "Hi", 20, "#1e1e1e", 1, now)
    BoundText.center(rect, text)
    local linked = Excalidraw.revised(rect, now)
    linked.boundElements = BoundText.links(rect, text.id)
    c.note:apply(Ink.change({ rect }, { linked, text }))
    c:select({ rect.id })
    T.eq(#c.selection:with_text(), 2, "the shape and its text")
    local restore = connect(c)
    local ok, err = pcall(function()
        local from = #Env.widgets + 1
        send(c)
        local lines = clip_lines(c.sync)
        T.eq(#lines, 1, "one request")
        local want = {}
        for i, el in ipairs(c.selection:with_text()) do want[i] = el.id end
        T.same(lines[1].ids, want, "the selected elements with their texts")
        T.eq(lines[1].note, c.note.id)
        T.truthy(c.selection, "the selection stays")
        local line = codec.encode({ t = "clip_saved", note = c.note.id, req = lines[1].req,
            file = "Note 2026-12-09 10-00-00.svg", excalidraw = "Note 2026-12-09 10-00-00.excalidraw",
            dir = "/Users/me/Downloads/Kobo clips" })
        c.sync:_apply_line(line)
        Env.advance(1.5)
        local said = toast_text(from)
        T.truthy(said and said:find("Note 2026-12-09 10-00-00", 1, true), tostring(said))
        Env.dismiss("info")
        -- The time running out after the answer says nothing more.
        from = #Env.widgets + 1
        Env.advance(CanvasClip.ANSWER_WAIT + 1)
        T.eq(toast_text(from), nil)
        -- A refusal names the reason.
        send(c)
        lines = clip_lines(c.sync)
        c.sync:_apply_line(codec.encode({ t = "clip_saved", note = c.note.id, req = lines[#lines].req,
            error = "none of the selected elements is on the Mac" }))
        Env.advance(1.5)
        said = toast_text(from)
        T.truthy(said and said:find("none of the selected elements", 1, true), tostring(said))
        Env.dismiss("info")
        -- An answer to another request is not taken for this one.
        from = #Env.widgets + 1
        send(c)
        c.sync:_apply_line(codec.encode({ t = "clip_saved", note = c.note.id, req = 999, file = "x.svg" }))
        Env.advance(1.5)
        T.eq(toast_text(from), nil)
        Env.advance(CanvasClip.ANSWER_WAIT)
        said = toast_text(from)
        T.truthy(said and said:find("did not answer", 1, true), tostring(said))
        Env.dismiss("info")
    end)
    restore()
    if not ok then
        error(err, 0)
    end
    shows_full_render(c, "after sending")
    Env.check_errors()
end)

T.case("not connected: nothing is sent and the toast says so at once", function()
    local c = canvas()
    T.truthy(c.selection)
    local sync = c.sync
    sync.blocked_reason = function() return nil end
    sync.queue = {}
    local from = #Env.widgets + 1
    send(c)
    T.eq(#sync.queue, 0, "nothing queued")
    local said = toast_text(from)
    T.truthy(said and said:find("Not connected", 1, true), tostring(said))
    Env.dismiss("info")
    -- Nothing is sent later either, once connected.
    local restore = connect(c)
    sync:waitEvent()
    T.eq(#clip_lines(sync), 0)
    restore()
    sync.blocked_reason = nil
    -- Not paired: the reason the tablet cannot connect.
    from = #Env.widgets + 1
    send(c)
    said = toast_text(from)
    T.truthy(said and said:find("not paired", 1, true), tostring(said))
    Env.dismiss("info")
    Env.check_errors()
end)

T.case("a hub that is too old to save a selection is told at once", function()
    local c = canvas()
    local restore = connect(c, { clips = false })
    local from = #Env.widgets + 1
    send(c)
    T.eq(#clip_lines(c.sync), 0, "nothing sent")
    local said = toast_text(from)
    T.truthy(said and said:find("too old", 1, true), tostring(said))
    Env.dismiss("info")
    restore()
    Env.check_errors()
end)

T.case("no answer in time", function()
    local c = canvas()
    local restore = connect(c)
    local from = #Env.widgets + 1
    send(c)
    T.eq(#clip_lines(c.sync), 1)
    Env.advance(CanvasClip.ANSWER_WAIT - 1)
    T.eq(toast_text(from), nil, "not yet")
    -- The pen is near when the time runs out: the toast waits for it.
    Env.pen_down(100, 100, 1000)
    Env.advance(1.5)
    T.eq(toast_text(from), nil, "not while the pen is down")
    Env.pen_up(100, 100)
    Env.advance(2.5)
    local said = toast_text(from)
    T.truthy(said and said:find("did not answer", 1, true), tostring(said))
    Env.dismiss("info")
    restore()
    Env.check_errors()
end)

-- Delete in the menu.

local BoundText = require("kobodraw.boundtext")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local UIManager = Env.UIManager

-- Presses the button labelled `text` on the top widget, the only widget
-- ever pressed, and repaints at once after its callback the way
-- KOReader's Button does.
local function press_top(text)
    local top = Env.top()
    assert(top, "nothing is shown")
    for _, row in ipairs(top.buttons or {}) do
        for _, b in ipairs(row) do
            if b.text == text then
                b.callback()
                UIManager:forceRePaint()
                Env.tick()
                return top
            end
        end
    end
    error("no button " .. text .. " on top (" .. tostring(top.kind) .. ")", 2)
end

-- The stand-in of ButtonDialog paints nothing. This one paints and
-- refreshes like KOReader's: a grey box in the middle of the screen,
-- shown with a "ui" refresh, and a "flashui" refresh of its area when it
-- closes, so a leftover of it would show in the checks.
local function paint_like_koreader(c, menu)
    local area = { x = math.floor(c.sw / 4), y = math.floor(c.sh / 3), w = math.floor(c.sw / 2),
        h = math.floor(c.sh / 4) }
    function menu.paintTo(_, bb)
        bb:paintRect(area.x, area.y, area.w, area.h, Env.Blitbuffer.COLOR_GRAY)
    end
    function menu.onCloseWidget()
        UIManager:setDirty(nil, function() return "flashui", area end)
    end
    UIManager:setDirty(menu, "ui", area)
    Env.tick()
    T.truthy(differing(full_render(c), Env.Screen.bb, area.x, area.y, area.w, area.h) > 0,
        "the menu shows on the screen")
    return area
end

-- Opens the menu with the pen or a finger on the menu button, and returns
-- it painted like KOReader's.
local function open_menu(c, how)
    local b = button(c)
    local from = #Env.widgets + 1
    if how == "finger" then
        finger_tap(c, b[1] + b[3] / 2, b[2] + b[4] / 2)
    else
        pen_tap(b[1] + b[3] / 2, b[2] + b[4] / 2)
    end
    local menu = Env.top()
    T.eq(Env.widgets_of("buttons", from)[1], menu, "the menu is on top")
    T.eq(menu.buttons[#menu.buttons][1].text, "Delete", "Delete is the last entry")
    paint_like_koreader(c, menu)
    return menu
end

-- A rectangle drawn with the rectangle tool between two screen points,
-- with a text inside it. Returns both.
local function boxed_text(c, x1, y1, x2, y2, words)
    c:deselect()
    c:on_button("rectangle")
    Env.stroke({ x1, y1, (x1 + x2) / 2, (y1 + y2) / 2, x2, y2 })
    c:on_button("pen")
    local rect = c.note.elements[#c.note.elements]
    T.eq(rect.type, "rectangle")
    local now = c.note:now_ms()
    local text = BoundText.new_text(c.note:next_id("text"), rect, words, 20, "#1e1e1e", 1, now)
    BoundText.center(rect, text)
    local linked = Excalidraw.revised(rect, now)
    linked.boundElements = BoundText.links(rect, text.id)
    c.note:apply(Ink.change({ rect }, { linked, text }))
    c:full_repaint("partial")
    Env.advance(1)
    return linked, text
end

-- Puts elements in one group, as one change.
local function group(c, els, id)
    local now = c.note:now_ms()
    local copies = {}
    for i, el in ipairs(els) do
        copies[i] = Excalidraw.revised(el, now)
        copies[i].groupIds = { id }
    end
    c.note:apply(Ink.change(els, copies))
    return copies
end

-- The ids of the elements in a list, sorted.
local function sorted_ids(els)
    local ids = {}
    for i, el in ipairs(els) do
        ids[i] = el.id
    end
    table.sort(ids)
    return ids
end

-- The ids the delete messages in the sync queue name, sorted.
local function deleted_ids(sync)
    local ids = {}
    for _, m in ipairs(sync.queue) do
        if m.t == "delete" then
            for _, id in ipairs(m.ids) do
                ids[#ids + 1] = id
            end
        end
    end
    table.sort(ids)
    return ids
end

-- Presses Delete in an open menu and checks that the elements are gone
-- with the frame and the menu, that the hub was told, and that one undo
-- brings them all back.
local function delete_and_undo(c, label, doomed, kept)
    local sync = c.sync
    sync.queue = {}
    local ids = sorted_ids(doomed)
    panel_check(c, label, function() press_top("Delete") end)
    T.eq(Env.top(), c, label .. ": the menu closed")
    T.falsy(c.selection, label .. ": the selection is gone")
    for _, id in ipairs(ids) do
        T.falsy(c.note.by_id[id], label .. ": deleted " .. id)
    end
    for _, el in ipairs(kept) do
        T.truthy(c.note.by_id[el.id], label .. ": kept " .. el.id)
    end
    T.same(deleted_ids(sync), ids, label .. ": the hub is told")
    shows_full_render(c, label)
    sync.queue = {}
    panel_check(c, label .. ", undo", function() c:on_button("undo") end)
    for _, id in ipairs(ids) do
        T.truthy(c.note.by_id[id], label .. ": back after one undo " .. id)
    end
    local added = {}
    for _, m in ipairs(sync.queue) do
        if m.t == "add" then
            added[#added + 1] = m.el
        end
    end
    T.same(sorted_ids(added), ids, label .. ": the hub gets them back")
    shows_full_render(c, label .. ", undo")
end

T.case("Delete in the menu, opened with the pen, removes a lasso selection with texts and groups", function()
    -- A new note, so the loop goes around nothing from the cases above.
    plugin:new_note()
    Env.tick()
    local c = canvas()
    local rect, text = boxed_text(c, 120, 230, 260, 330, "Hi")
    local a = fresh_stroke(c, { 300, 240, 340, 260, 380, 240 })
    local b = fresh_stroke(c, { 450, 600, 490, 620, 530, 600 })
    local lone = fresh_stroke(c, { 300, 320, 340, 340, 380, 320 })
    local other = fresh_stroke(c, { 450, 700, 490, 720, 530, 700 })
    -- a and b are a group; the loop goes around a only.
    a, b = unpack(group(c, { a, b }, "g1"))
    c:on_button("select")
    Env.stroke({ 100, 210, 420, 210, 420, 360, 100, 360, 100, 210 })
    c:on_button("pen")
    T.truthy(c.selection, "the lasso selected")
    T.same(sorted_ids(c.selection:with_text()), sorted_ids({ rect, text, a, b, lone }),
        "the shape with its text, the whole group and the stroke")
    local restore = connect(c)
    local ok, err = pcall(function()
        local menu = open_menu(c, "pen")
        T.eq(#menu.buttons, 3)
        delete_and_undo(c, "lasso", { rect, text, a, b, lone }, { other })
    end)
    restore()
    if not ok then
        error(err, 0)
    end
    Env.check_errors()
end)

T.case("Delete in the menu, opened with a finger, removes a held shape and the text inside it", function()
    local c = canvas()
    local rect, text = boxed_text(c, 200, 480, 380, 580, "Box")
    hold_select(c, 200, 530)
    T.same(sorted_ids(c.selection:with_text()), sorted_ids({ rect, text }))
    local restore = connect(c)
    local ok, err = pcall(function()
        open_menu(c, "finger")
        delete_and_undo(c, "held", { rect, text }, {})
    end)
    restore()
    if not ok then
        error(err, 0)
    end
    Env.check_errors()
end)

T.case("a finger presses Delete while the pen is down: the selection goes when the pen lifts", function()
    local c = canvas()
    c:deselect()
    local el = fresh_stroke(c, { 150, 650, 200, 670, 250, 650 })
    hold_select(c, 200, 670)
    local b = button(c)
    local fx, fy, fw, fh = c.selection:frame(c.view)
    local mx, my = fx + fw / 2, fy + fh / 2
    -- The pen lifts on the button and, in the same batch of input
    -- events, goes down again inside the frame, before the tick that
    -- opens the menu.
    Env.pen_down(b[1] + b[3] / 2, b[2] + b[4] / 2, 1000)
    Env.advance(0.05)
    Env.pen_up(b[1] + b[3] / 2, b[2] + b[4] / 2)
    Env.pen_down(mx, my, 1000)
    T.eq(c.pen.mode, "move")
    Env.tick()
    local menu = Env.top()
    T.eq(menu.kind, "buttons", "the menu opened")
    T.truthy(c.pen.down, "with the pen down")
    paint_like_koreader(c, menu)
    local restore = connect(c)
    local ok, err = pcall(function()
        panel_check(c, "finger on Delete", function()
            press_top("Delete")
            T.eq(Env.top(), c, "the menu closed")
            T.truthy(c.note.by_id[el.id], "kept while the pen is down")
            T.truthy(c.selection, "still selected")
            -- The pen drags the selection on and lifts: the move lands,
            -- then the selection goes.
            Env.pen_move(mx + 20, my - 30, 1000)
            Env.pen_move(mx + 40, my - 60, 1000)
            Env.pen_up(mx + 40, my - 60)
        end)
        T.falsy(c.note.by_id[el.id], "deleted once the pen lifted")
        T.falsy(c.selection)
        T.same(deleted_ids(c.sync), { el.id }, "the hub is told")
        shows_full_render(c, "after the pen lifted")
        c:on_button("undo")
        Env.advance(1)
        local back = c.note.by_id[el.id]
        T.truthy(back, "one undo brings it back")
        T.truthy(back and back.x > el.x, "where the drag left it")
        shows_full_render(c, "after the undo")
    end)
    restore()
    if not ok then
        error(err, 0)
    end
    Env.check_errors()
end)

T.case("Delete does nothing when the selection changed before it was pressed", function()
    local c = canvas()
    c:deselect()
    local el = fresh_stroke(c, { 150, 120, 200, 140, 250, 120 })
    hold_select(c, 200, 140)
    open_menu(c, "pen")
    -- The hub deletes the element while the menu is open.
    c:on_remote({ t = "delete", note = c.note.id, ids = { el.id } })
    T.falsy(c.selection, "the selection went with it")
    local other = fresh_stroke(c, { 350, 120, 400, 140, 450, 120 })
    local n = #c.note.elements
    press_top("Delete")
    T.eq(#c.note.elements, n, "nothing else deleted")
    T.truthy(c.note.by_id[other.id])
    Env.advance(1)
    shows_full_render(c, "after the menu closed")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
