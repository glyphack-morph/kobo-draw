--[[
Smoke test of display timing: runs whole flows on the real canvas over
the panel model of tests/panel_model.lua, which knows how long each kind
of update runs on a Kobo Libra Colour, and checks the one rule of the
canvas's display updates: no update starts over an area where an earlier
one still runs. The only exception is live ink: it only adds black pixels,
goes out at once whatever runs, and is counted apart.

Every flow runs with the clean refresh delay at 30 ms (the owner's) and
600 ms (the default), each with dithered live ink on and off, and ends
with 3 s of quiet, after which what the panel shows must equal a full
render: nothing that waited for the panel may be lost. Run on its own:

  luajit tests/smoke_panel.lua

SMOKE_VERBOSE=1 prints the timeline of every flow.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_panel.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Model = dofile(tests_dir .. "/panel_model.lua")

local plugin = KoboDraw:new{}
local settings = plugin.shared.settings
local full_render, pen_tap = Env.full_render, Env.pen_tap
local verbose = os.getenv("SMOKE_VERBOSE")

-- Live ink that started over a running update other than live ink, per
-- flow, for the report at the end.
local live_over = {}

-- Runs one flow on the open canvas, then 3 s of quiet, and checks the
-- rule and the panel.
local function flow(m, label, fn)
    local c = Canvas.current()
    m:mark()
    fn(c, m)
    Env.advance(3)
    Env.check_errors()
    local bad, live = m:collisions()
    if verbose or #bad > 0 then
        io.write("    ", label, "\n      ", table.concat(m:timeline(), "\n      "), "\n")
    end
    if #live > 0 then
        live_over[#live_over + 1] = label .. ": " .. #live
    end
    T.eq(#bad, 0, label .. ": updates started over running ones:\n" .. table.concat(bad, "\n"))
    T.eq(Env.differing(full_render(c), m.panel, 0, 0, c.sw, c.sh), 0, label .. ": the panel after 3 s of quiet")
end

-- The x of the Delete button on the open top bar.
local function delete_x(c)
    for x = 5, c.sw - 5, 5 do
        if c.toolbar:hit(x, 30, c.state) == "delete" then
            return x
        end
    end
    error("no Delete button on the top bar")
end

-- A stroke in the middle of the page, the pen lifted and gone.
local function write(after)
    Env.stroke({ 200, 400, 240, 420, 280, 400, 320, 430 }, { after = after or 0 })
end

-- Holds the pen on the stroke until it is selected, then lifts it.
local function hold_select(c)
    Env.hold_select(c, 240, 420, 0)
end

local MOVES = {}
for i = 1, 12 do
    MOVES[i] = { (i % 3 - 1) * 9, (i % 5 - 2) * 7 }
end

-- Holds the pen still beside the stroke with the pan key: the pen menu.
local function open_menu(c)
    Env.input.stylus_highlighter_active = true
    Env.pen_down(400, 600, 1000)
    Env.advance(0.7)
    Env.pen_up(400, 600)
    Env.input.stylus_highlighter_active = false
end

local FLOWS = {
    { "the pen menu, Undo and a colour in it, a touch outside", function(c, m)
        write(3)
        local from = #m.updates
        open_menu(c)
        local menu = c.toolbar.menu
        T.eq(#m.updates, from + 1, "one update opens it")
        local u = m.updates[from + 1]
        T.truthy(u.w * u.h < menu[3] * menu[4] * 1.5, "of its own rect: " .. u.w .. " by " .. u.h)
        local function press(id)
            for _, b in ipairs(c.toolbar.menu_cells) do
                if b.def.id == id then
                    pen_tap(menu[1] + 20, b.y + 20)
                end
            end
        end
        press("undo")
        Env.advance(0.1)
        press("redo")
        Env.advance(0.1)
        press("color")
        T.eq(c.toolbar.popup, "color")
        Env.advance(0.1)
        pen_tap(500, 100)
        T.eq(c.toolbar.menu, nil)
        Env.advance(0.1)
        open_menu(c)
        press("pen")
        T.eq(c.toolbar.menu, nil)
        write()
    end },
    { "write strokes then lift the pen away", function()
        write(0.1)
        write(1.5)
    end },
    { "hold to select, Delete with the pen 0.1 s after lifting", function(c)
        write(3)
        hold_select(c)
        Env.advance(0.1)
        pen_tap(delete_x(c), 30)
        T.falsy(c.selection)
    end },
    { "hold to select, Delete with the pen 0.25 s after lifting", function(c)
        write(3)
        hold_select(c)
        Env.advance(0.25)
        pen_tap(delete_x(c), 30)
        T.falsy(c.selection)
    end },
    { "hold to select, Delete with the pen 0.5 s after lifting", function(c)
        write(3)
        hold_select(c)
        Env.advance(0.5)
        pen_tap(delete_x(c), 30)
        T.falsy(c.selection)
    end },
    { "deselect with a pen tap beside the selection", function(c)
        write(3)
        hold_select(c)
        Env.advance(0.2)
        pen_tap(450, 650)
        T.falsy(c.selection)
    end },
    { "undo and redo right after writing", function(c)
        write(0.1)
        c:on_button("undo")
        Env.advance(0.1)
        c:on_button("redo")
    end },
    { "erase a stroke", function(c)
        write(0.5)
        c:on_button("eraser")
        Env.stroke({ 190, 410, 250, 415, 330, 420 }, { after = 0.2 })
        c:on_button("pen")
    end },
    { "move a selection with the pen", function(c)
        write(3)
        Env.pen_down(240, 420, 1000)
        Env.advance(0.7)
        T.truthy(c.selection, "the hold selected")
        for i = 1, 6 do
            Env.pen_move(240 + i * 8, 420 + i * 5)
            Env.advance(0.03)
        end
        Env.pen_up(288, 450)
        Env.advance(0.2)
        c:deselect()
    end },
    { "drag a selection for 2 s after writing: a frame each time the panel is done", function(c, m)
        -- The ink ran long: its second update landed on the first and was
        -- held back. The clean refresh's wait for it learned that time.
        write(1)
        Env.pen_down(240, 420, 1000)
        Env.advance(0.7)
        T.truthy(c.selection, "the hold selected")
        local from = #m.updates + 1
        local started = Env.clock
        for i = 1, 100 do
            Env.pen_move(240 + i * 1.5, 420 + i)
            Env.advance(0.01)
        end
        local lifted = Env.clock
        Env.pen_up(390, 520)
        local sends = {}
        for i = from, #m.updates do
            local u = m.updates[i]
            if not u.live and u.start <= lifted then
                sends[#sends + 1] = u.start
            end
        end
        local gaps = {}
        for i = 2, #sends do
            gaps[#gaps + 1] = string.format("%.0f", (sends[i] - sends[i - 1]) * 1000)
        end
        local what = "ms between the updates of the drag: " .. table.concat(gaps, " ")
        T.truthy(#sends >= 7, what)
        -- DU takes 225 ms in the model; the frames trail the pen by at most
        -- one pen sample.
        for i = 3, #sends do
            T.truthy(sends[i] - sends[i - 1] <= 0.225 + 0.03, what)
        end
        T.truthy(sends[1] - started <= 0.3, "the first frame " .. (sends[1] - started) .. " s after the drag started")
        Env.advance(0.2)
        c:deselect()
    end },
    { "drag the page right after writing", function(c)
        write(0.35)
        c:onTouch()
        local x, y = 0, 0
        for _, mv in ipairs(MOVES) do
            x, y = x + mv[1], y + mv[2]
            Env.advance(0.04)
            c:onPan(nil, { relative = { x = x, y = y } })
        end
        c:onPanRelease()
    end },
    { "pinch zoom, then release", function(c)
        write(1)
        c:onTouch()
        for i = 1, 8 do
            Env.advance(0.05)
            c:onZoomMoveOut(nil, { span = 100 + i * 8, start_span = 100, start_pos = { x = 300, y = 400 },
                pos = { x = 300 + i, y = 400 } })
        end
        c:onSpread(nil, { span = 170, start_span = 100, start_pos = { x = 300, y = 400 }, pos = { x = 309, y = 400 } })
        Env.advance(1)
        c:on_button("home")
    end },
    { "open and close the top bar twice quickly", function(c)
        for _ = 1, 4 do
            c:on_button("top")
            Env.advance(0.1)
        end
    end },
}

for _, delay in ipairs({ 30, 600 }) do
    for _, dither in ipairs({ false, true }) do
        local combo = string.format("clean delay %d ms, dither %s", delay, dither and "on" or "off")
        settings:set("cleanup_delay_ms", delay)
        settings:set("live_dither", dither)
        settings:set("refresh_interval_ms", 15)
        settings:set("show_toolbar", true)
        settings:set("pan_lock", false)
        plugin:new_note()
        Env.tick()
        local c = Canvas.current()
        local m = Model.attach(Env, c)
        Env.advance(3)
        m:collisions()
        for _, f in ipairs(FLOWS) do
            T.case(combo .. ": " .. f[1], function()
                T.truthy(c.state.top_open, "the top bar is open")
                flow(m, combo .. ": " .. f[1], f[2])
            end)
        end
        m:detach()
        c:onClose()
        Env.tick()
    end
end

-- Settings changed in the menu over the note in the middle of the work,
-- through the real menu items: the clean delay from 600 to 30 ms while a
-- clean refresh waits, dithered live ink on and another drag refresh, then
-- back. The note stays open. A drag goes through MOVES `rounds` times (1
-- when nil).
local function drag(c, rounds)
    c:onTouch()
    local x, y = 0, 0
    for _ = 1, rounds or 1 do
        for _, mv in ipairs(MOVES) do
            x, y = x + mv[1], y + mv[2]
            Env.advance(0.04)
            c:onPan(nil, { relative = { x = x, y = y } })
        end
    end
    c:onPanRelease()
end

settings:set("cleanup_delay_ms", 600)
settings:set("live_dither", false)
settings:set("drag_refresh", "fast")
plugin:new_note()
Env.tick()
do
    local c = Canvas.current()
    local m = Model.attach(Env, c)
    Env.advance(3)
    m:collisions()
    T.case("settings changed in the menu in the middle: clean delay, dither, drag refresh", function()
        flow(m, "settings changed in the menu in the middle", function()
            write(0.3)
            T.truthy(c.refresh.cw > 0, "the clean refresh waits")
            local menu = Env.open_menu(c)
            Env.type_setting(plugin, "Clean refresh delay", 30)
            Env.toggle_setting(plugin, "Dither live refresh")
            Env.choose_setting(plugin, "Refresh while dragging the page", "A2, fastest")
            T.eq(c.refresh.cleanup_delay, 0.03)
            T.eq(c.refresh.dither, true)
            T.eq(c.refresh.drag_mode, "a2_fast")
            Env.advance(2)
            Env.close_menu(menu)
            -- The refresh UIManager sends as the menu closes is not one the
            -- canvas knows of; the pen comes back after it ended.
            Env.advance(0.5)
            write(0.35)
            -- Its first frame waits for the ink, which the driver held
            -- back where it landed on the ink before; the second is A2.
            drag(c, 2)
            write(0.35)
            hold_select(c)
            Env.advance(0.1)
            pen_tap(delete_x(c), 30)
            T.falsy(c.selection)
            Env.advance(1)
            menu = Env.open_menu(c)
            Env.type_setting(plugin, "Clean refresh delay", 600)
            Env.toggle_setting(plugin, "Dither live refresh")
            Env.choose_setting(plugin, "Refresh while dragging the page", "DU")
            T.eq(c.refresh.drag_mode, "du")
            Env.advance(2)
            Env.close_menu(menu)
            -- The refresh UIManager sends as the menu closes is not one the
            -- canvas knows of; the pen comes back after it ended.
            Env.advance(0.5)
            write(0.35)
            drag(c)
            c:on_button("undo")
            Env.advance(0.1)
            c:on_button("redo")
        end)
        local a2 = false
        for _, s in ipairs(m.hw.sent) do
            a2 = a2 or s[1] == "a2_skip"
        end
        T.truthy(a2, "the drag after the change sent A2 frames")
    end)
    m:detach()
    c:onClose()
    Env.tick()
    settings:set("drag_refresh", "fast")
end

-- With colour on, as on the Libra Colour: the screen after a drag over a
-- picture is GCC16, the colour flash of the Full setting, which runs about
-- one and a half times as long as GC16 (GLRC16 with Partial, about twice
-- GLR16); nothing may start over it either, also with a second drag right
-- after the first.
local function png(w, h)
    local function u32(v)
        return string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256,
            v % 256)
    end
    return "\137PNG\r\n\26\n" .. u32(13) .. "IHDR" .. u32(w) .. u32(h) .. "\8\2\0\0\0" .. "fakepixels"
end

settings:set("cleanup_delay_ms", 600)
plugin:new_note()
Env.tick()
do
    local real_colour = Env.Screen.isColorEnabled
    Env.Screen.isColorEnabled = function() return true end
    local c = Canvas.current()
    local m = Model.attach(Env, c)
    Env.advance(3)
    m:collisions()
    T.case("colour on: the screens after drags over a picture are GCC16 and nothing starts over them", function()
        flow(m, "colour on, drags over a picture", function()
            T.truthy(c:add_image(png(200, 100), { box = { 100, 300, 400, 450 } }))
            Env.advance(1)
            drag(c)
            Env.advance(0.05)
            drag(c)
        end)
        local kinds = {}
        for _, u in ipairs(m.updates) do
            kinds[u.kind] = (kinds[u.kind] or 0) + 1
        end
        T.truthy((kinds.gcc16 or 0) >= 2, "no GCC16 after the drags")
        T.falsy(kinds.gc16, "a GC16 with colour on")
        T.falsy(kinds.glr16, "a GLR16 with colour on")
    end)
    m:detach()
    Env.Screen.isColorEnabled = real_colour
    c:onClose()
    Env.tick()
end

if #live_over > 0 then
    io.write("  live ink that started over a running update other than live ink (allowed by design):\n    ",
        table.concat(live_over, "\n    "), "\n")
end

os.exit(T.report() and 0 or 1)
