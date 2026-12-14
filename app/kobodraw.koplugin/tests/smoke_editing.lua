--[[
Smoke test of editing on the open note: the erasers, the selection, undo
and redo, and the tools of the top bar, driven through the stylus
callback, finger gestures and toolbar taps over the stand-ins of
tests/smoke_env.lua. Each case opens a note of its own. Run on its own:

  luajit tests/smoke_editing.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_editing.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}
local shared = plugin.shared

-- A new note, open and shown.
local function new_canvas()
    plugin:new_note()
    Env.tick()
    return Canvas.current()
end

-- The last element of the note.
local function last(c)
    return c.note.elements[#c.note.elements]
end

-- The ways to erase with the pen: the eraser end, and the tip with the
-- eraser key held. Each is { name, start, stop }.
local function erasers()
    local key = shared.settings:get("pan_button") == "btn332" and "stylus_eraser_active" or "stylus_highlighter_active"
    return {
        { "eraser end", function() Env.pen_tool = 2 end, function() Env.pen_tool = 1 end },
        { "eraser key", function() Env.input[key] = true end, function() Env.input[key] = false end },
    }
end

T.case("the erasers leave ink hidden under the open bars alone", function()
    local c = new_canvas()
    -- Ink where the bars will lie: along the top and down the left edge.
    Env.stroke({ 200, 30, 300, 35, 400, 40 })
    local top_ink = last(c)
    Env.stroke({ 20, 300, 25, 400, 30, 500 })
    local side_ink = last(c)
    c:on_button("top")
    c:on_button("side")
    Env.advance(1)
    T.truthy(c:drawable_top() > 45 and c:drawable_left() > 35, "the bars cover the ink")
    local function both_kept(label)
        T.truthy(c.note.by_id[top_ink.id], label .. ": the ink under the top bar stays")
        T.truthy(c.note.by_id[side_ink.id], label .. ": the ink under the side bar stays")
    end
    for _, e in ipairs(erasers()) do
        local name, start, stop = e[1], e[2], e[3]
        start()
        -- Touching the bars.
        Env.stroke({ 300, 35, 302, 36 })
        Env.stroke({ 25, 400, 26, 402 })
        -- From the page onto the bars.
        Env.stroke({ 300, 300, 300, 150, 300, 35 })
        Env.stroke({ 300, 400, 150, 400, 25, 400 })
        stop()
        both_kept(name)
    end
    -- The eraser tool, from the page onto the bars.
    c:on_button("eraser")
    Env.stroke({ 300, 300, 300, 150, 300, 35 })
    Env.stroke({ 300, 400, 150, 400, 25, 400 })
    both_kept("eraser tool")
    -- On the page the erasers still erase.
    c:on_button("pen")
    Env.stroke({ 200, 600, 300, 610, 400, 620 })
    local page_ink = last(c)
    Env.pen_tool = 2
    Env.stroke({ 300, 560, 300, 660 })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[page_ink.id], "the eraser end erases on the page")
    c:on_button("top")
    c:on_button("side")
    Env.advance(2)
    Env.shows_full_render(c, "the bars closed")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
