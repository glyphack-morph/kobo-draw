--[[
Smoke test of Bars on the right (left hand): the toolbar in the top right
corner, turned on over an open note, with the pen, the Done button of
write in box mode, the selection's menu button and a turned screen, over
the stand-ins of tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_left_hand.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_left_hand.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Toolbar = require("kobodraw.toolbar")

local plugin = KoboDraw:new{}
local C = Toolbar.CELL

local function new_canvas()
    plugin:new_note()
    Env.tick()
    return Canvas.current()
end

local function last(c)
    return c.note.elements[#c.note.elements]
end

-- A finger tap at a screen point, away from the pen.
local function tap(c, x, y)
    Env.advance(0.5)
    c:onTouch()
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

local function overlaps(a, b)
    return a[1] < b[1] + b[3] and b[1] < a[1] + a[3] and a[2] < b[2] + b[4] and b[2] < a[2] + a[4]
end

-- Fails when the rect r overlaps a toolbar rect.
local function clear_of_bars(c, r, label)
    for _, t in ipairs(c.toolbar:rects(c.state)) do
        T.falsy(overlaps(r, t), label .. ": clear of the toolbar rect " .. table.concat(t, ","))
    end
end

T.case("turned on over an open note, the bars open from the top right corner", function()
    local c = new_canvas()
    T.falsy(c.toolbar.right, "off by default")
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    T.truthy(c.toolbar.right, "on at once in the open note")
    Env.shows_full_render(c, "the toggles moved")
    -- The toggles answer finger taps in the right corner.
    tap(c, c.sw - 10, 10)
    T.truthy(c.state.top_open, "the top bar opened")
    tap(c, c.sw - 10, C + 10)
    T.truthy(c.state.side_open, "the side bar opened")
    T.eq(c:drawable_left(), 0)
    T.eq(c:drawable_right(), c.sw - C)
    -- The pen draws where the side bar used to be, not under it. The
    -- strokes that start under the bar lift on the page, where the pen
    -- presses nothing, so they do not depend on which button lies where.
    local n = #c.note.elements
    Env.stroke({ c.sw - 30, 300, c.sw - 200, 400 })
    T.eq(#c.note.elements, n, "no ink under the side bar")
    Env.stroke({ 20, 300, 25, 400 })
    T.eq(#c.note.elements, n + 1, "ink where the side bar used to be")
    local ink = last(c)
    -- The eraser end does not reach under the bar either.
    Env.stroke({ c.sw - 40, 500, c.sw - 200, 560 })
    Env.pen_tool = 2
    Env.stroke({ 20, 350, 22, 352 })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[ink.id], "the eraser works where the side bar used to be")
    -- A button of the top bar, next to the toggle.
    tap(c, c.sw - C - 10, 30)
    T.eq(c.state.tool, "pen")
    tap(c, c.sw - C - c.toolbar.buttons[1].w * 1.5, 30)
    T.eq(c.state.tool, "select", "the second button from the corner is Select")
    tap(c, c.sw - C - 10, 30)
    Env.advance(2)
    Env.shows_full_render(c, "both bars open on the right")
    -- The colour row opens under the top bar beside the toggle column.
    for _, b in ipairs(c.toolbar.buttons) do
        if b.def.id == "color" then
            tap(c, b.x + b.w / 2, 30)
        end
    end
    T.eq(c.toolbar.popup, "color")
    local cells = c.toolbar.popup_cells
    T.eq(cells[1].x, 0, "reading order from the left edge")
    T.truthy(cells[#cells].x + cells[#cells].w <= c.sw - C, "clear of the toggle column")
    tap(c, cells[2].x + cells[2].w / 2, cells[2].y + cells[2].h / 2)
    T.eq(c.toolbar.popup, nil)
    Env.advance(2)
    Env.shows_full_render(c, "after the colour row")
    c:on_button("top")
    c:on_button("side")
    Env.advance(2)
    Env.shows_full_render(c, "bars closed")
    Env.check_errors()
end)

T.case("the Done button and the selection's menu button keep clear of the bars", function()
    local c = Canvas.current()
    T.truthy(c.toolbar.right)
    -- A selection close to the top right corner, side bar open: its menu
    -- button stays left of the bar.
    c:on_button("side")
    c:on_button("rectangle")
    Env.stroke({ 420, 200, 480, 240, 515, 300 })
    c:on_button("pen")
    Env.hold_select(c, 420, 250)
    T.truthy(c.selection, "selected")
    local x, y, w, h = c:selection_button()
    T.truthy(x, "the menu button shows")
    T.truthy(x + w <= c:drawable_right(), "left of the side bar")
    clear_of_bars(c, { x, y, w, h }, "the menu button")
    c:deselect()
    c:on_button("side")
    Env.advance(2)
    -- Write in a box: Done sits in the top left corner.
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    T.truthy(c.writing)
    local d = c.toolbar:done_rect(c.state)
    T.eq(d[1], Toolbar.DONE_GAP, "Done in the top left corner")
    for _, open in ipairs({ false, true }) do
        if open then
            c:on_button("top")
            c:on_button("side")
            Env.advance(1)
            d = c.toolbar:done_rect(c.state)
        end
        for _, t in ipairs(c.toolbar:rects(c.state)) do
            if not (t[1] == d[1] and t[2] == d[2]) then
                T.falsy(overlaps(d, t), "Done is clear of the bars")
            end
        end
        Env.shows_full_render(c, open and "write in a box, bars open" or "write in a box")
    end
    c:on_button("top")
    c:on_button("side")
    Env.advance(1)
    d = c.toolbar:done_rect(c.state)
    tap(c, d[1] + d[3] / 2, d[2] + d[4] / 2)
    T.falsy(c.writing, "Done left the mode")
    Env.advance(2)
    Env.shows_full_render(c, "after write in a box")
    Env.check_errors()
end)

T.case("a turned screen keeps the bars in the top right corner", function()
    local c = Canvas.current()
    c:on_button("side")
    Env.tick()
    local r = c.toolbar:side_cell_rect("rotate")
    tap(c, c.sw - 30, r[2] + r[4] / 2)
    c = Canvas.current()
    T.eq(c.sw, 800, "the screen is turned")
    T.truthy(c.toolbar.right, "the bars stay on the right")
    T.eq(c.toolbar:hit(c.sw - 10, 10, c.state), "top")
    T.eq(c.toolbar:hit(10, 10, c.state), nil)
    T.eq(c:drawable_right(), c.sw - C)
    Env.shows_full_render(c, "turned")
    r = c.toolbar:side_cell_rect("rotate")
    tap(c, c.sw - 30, r[2] + r[4] / 2)
    c = Canvas.current()
    T.eq(c.sw, 600, "upright again")
    c:on_button("side")
    -- Off again, at once.
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    T.falsy(c.toolbar.right)
    T.eq(c.toolbar:hit(10, 10, c.state), "top")
    Env.shows_full_render(c, "back on the left")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
