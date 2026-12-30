--[[
Smoke test of a tap with the pen key that pans held: it selects what lies
under the pen, whatever tool is picked, while a drag with the key pans.
Driven through the stylus callback over the stand-ins of
tests/smoke_env.lua; each case opens a note of its own. The tap in the
column of pages is in smoke_page_column.lua. Run on its own:

  luajit tests/smoke_key_tap.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_key_tap.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")

local plugin = KoboDraw:new{}

-- A new note, open and shown, with two strokes; returns both.
local function new_canvas()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    Env.stroke({ 200, 300, 300, 310, 400, 320 })
    Env.stroke({ 200, 500, 300, 510, 400, 520 })
    return c, c.note.elements[1], c.note.elements[2]
end

-- Runs `fn` with the pen key that pans held.
local function with_key(fn)
    Env.input.stylus_highlighter_active = true
    fn()
    Env.input.stylus_highlighter_active = false
end

local function key_tap(x, y)
    with_key(function() Env.pen_tap(x, y) end)
end

local function selected(c, el)
    return c.selection ~= nil and #c.selection.ids == 1 and c.selection.ids[1] == el.id
end

-- Refreshes of the whole screen since refresh number `from`.
local function whole_screen(c, from)
    local n = 0
    for i = from + 1, #Env.Screen.refreshes do
        local r = Env.Screen.refreshes[i]
        n = n + (r.w * r.h >= c.sw * c.sh and 1 or 0)
    end
    return n
end

T.case("a tap with the key selects the ink under it with any tool: no ink, no pan, no refresh of the whole screen", function()
    local c, first = new_canvas()
    for _, tool in ipairs({ "pen", "eraser", "rectangle", "text", "select" }) do
        c:on_button(tool)
        c:deselect()
        Env.advance(2)
        local x, y, n, from = c.view.x, c.view.y, #c.note.elements, #Env.Screen.refreshes
        Env.panel_check(c, tool, function() key_tap(300, 318) end)
        T.truthy(selected(c, first), tool .. ": selected")
        T.eq(#c.note.elements, n, tool .. ": nothing drawn or erased")
        T.truthy(c.view.x == x and c.view.y == y, tool .. ": the page stays")
        T.eq(whole_screen(c, from), 0, tool .. ": no refresh of the whole screen")
        T.eq(c.state.tool, tool, "the tool stays")
    end
    c:on_button("pen")
    -- The pen moves the selection from inside the frame, as after a hold.
    c:deselect()
    key_tap(300, 310)
    local x = first.x
    Env.stroke({ 300, 310, 320, 330, 350, 360 })
    T.near(c.note.by_id[first.id].x, x + 50 / c.view.scale, 1, "moved")
    Env.check_errors()
end)

T.case("another item replaces the selection, an empty spot drops it", function()
    local c, first, second = new_canvas()
    key_tap(300, 310)
    T.truthy(selected(c, first))
    Env.panel_check(c, "the other one", function() key_tap(300, 510) end)
    T.truthy(selected(c, second), "the other stroke")
    Env.panel_check(c, "an empty spot", function() key_tap(300, 700) end)
    T.eq(c.selection, nil, "dropped")
    T.eq(#c.note.elements, 2)
    Env.check_errors()
end)

T.case("a picture and a locked item are picked, as by a tap with Select", function()
    local c, first = new_canvas()
    local picture = Env.add_picture(c, 100, 600, 300, 700)
    -- Locked in Excalidraw on the Mac.
    local locked = Excalidraw.revised(first, c.note:now_ms() + 1000)
    locked.locked = true
    c:on_remote({ t = "update", note = c.note.id, el = locked })
    Env.advance(2)
    key_tap(200, 650)
    T.truthy(selected(c, picture), "the picture")
    key_tap(300, 310)
    T.truthy(selected(c, first), "the locked stroke")
    Env.check_errors()
end)

T.case("the page waits for the pen to leave the spot, then follows the whole way", function()
    local c, first = new_canvas()
    local x, y, scale = c.view.x, c.view.y, c.view.scale
    with_key(function()
        Env.pen_down(300, 310)
        Env.pen_move(306, 314)
        Env.pen_move(303, 308)
        T.truthy(c.view.x == x and c.view.y == y, "a wobble moves nothing")
        Env.pen_up(303, 308)
        Env.advance(1)
        T.truthy(selected(c, first), "and still selects")
        c:deselect()
        Env.pen_down(300, 310)
        for i = 1, 10 do Env.pen_move(300 - 8 * i, 310 + 5 * i) end
        Env.pen_up(220, 360)
    end)
    Env.advance(2)
    T.near(math.abs(c.view.x - x) * scale, 80, 0.01, "across")
    T.near(math.abs(c.view.y - y) * scale, 50, 0.01, "down")
    T.eq(c.selection, nil, "a drag selects nothing")
    Env.shows_full_render(c, "after the drag")
    Env.check_errors()
end)

T.case("a key pressed during a stroke and a contact cut short select nothing", function()
    local c = new_canvas()
    Env.pen_down(300, 310)
    with_key(function()
        Env.pen_move(301, 310)
        T.eq(c.pen.mode, "pan")
        Env.pen_up(301, 310)
    end)
    Env.advance(2)
    T.eq(c.selection, nil, "the key came late")
    with_key(function()
        Env.pen_down(300, 510)
        c:lift_pen()
        T.eq(c.selection, nil, "the app ended the contact")
        Env.pen_up(300, 510)
    end)
    Env.advance(2)
    Env.shows_full_render(c, "after both")
    Env.check_errors()
end)

T.case("nothing hidden under a bar is picked; the menu button opens the menu; write in box mode keeps writing", function()
    local c = new_canvas()
    Env.stroke({ 200, 30, 300, 35, 400, 40 })
    c:on_button("top")
    Env.advance(1)
    key_tap(300, 35)
    T.eq(c.selection, nil, "under the top bar")
    c:on_button("top")
    Env.advance(1)
    key_tap(300, 510)
    local x, y, w, h = c:selection_button()
    key_tap(x + w / 2, y + h / 2)
    T.eq(Env.top().kind, "buttons", "the menu opened")
    T.truthy(c.selection, "the selection stays")
    Env.dismiss("buttons")
    c:deselect()
    -- A box, written in after two quick taps inside its frame.
    c:on_button("rectangle")
    Env.stroke({ 150, 560, 300, 650, 450, 740 })
    c:on_button("pen")
    key_tap(150, 650)
    T.truthy(c.selection, "the box")
    Env.pen_tap(300, 650)
    Env.pen_tap(300, 650)
    Env.advance(1)
    T.truthy(c.writing, "writing in the box")
    local n = #c.note.elements
    Env.stroke({ 200, 400, 300, 410, 400, 400 })
    key_tap(300, 408)
    T.truthy(c.writing and not c.selection, "still writing, nothing selected")
    T.eq(#c.note.elements, n + 1)
    Env.advance(2)
    Env.check_errors()
end)

T.case("in mouse mode the tap clicks on the computer and selects nothing", function()
    local c = new_canvas()
    local clicks = 0
    c.click = function() clicks = clicks + 1 end
    c.state.mouse = true
    key_tap(300, 310)
    c.state.mouse = false
    c.click = nil
    T.eq(clicks, 1)
    T.eq(c.selection, nil)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
