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
local verbose = os.getenv("SMOKE_VERBOSE")

local function full_render(c)
    local bb = Env.Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
    local saved = c.canvas_bb
    c.canvas_bb = bb
    c:redraw_all()
    c.canvas_bb = saved
    return bb
end

-- Live ink that started over a running update other than live ink, per
-- flow, for the report at the end.
local live_over = {}

-- Runs one flow on the open canvas, then 3 s of quiet, and checks the
-- rule and the panel.
local function flow(m, label, fn)
    local c = Canvas.current()
    m:mark()
    fn(c)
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

local function pen_tap(x, y)
    Env.pen_down(x, y, 1000)
    Env.advance(0.05)
    Env.pen_up(x, y)
    Env.tick()
end

-- A stroke in the middle of the page, the pen lifted and gone.
local function write(after)
    Env.stroke({ 200, 400, 240, 420, 280, 400, 320, 430 }, { after = after or 0 })
end

-- Holds the pen on the stroke until it is selected, then lifts it.
local function hold_select(c)
    Env.pen_down(240, 420, 1000)
    Env.advance(0.7)
    Env.pen_up(240, 420)
    T.truthy(c.selection, "the hold selected")
end

local MOVES = {}
for i = 1, 12 do
    MOVES[i] = { (i % 3 - 1) * 9, (i % 5 - 2) * 7 }
end

local FLOWS = {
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

if #live_over > 0 then
    io.write("  live ink that started over a running update other than live ink (allowed by design):\n    ",
        table.concat(live_over, "\n    "), "\n")
end

os.exit(T.report() and 0 or 1)
