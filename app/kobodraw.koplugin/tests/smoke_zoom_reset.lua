--[[
Smoke test of the zoom reset button (1:1) on the side bar in an ordinary
note: back to zoom 1 around the middle of the screen after a pinch and a
pan, ink written after it at its normal size, a pen press, Bars on the
right, a note reopened with a saved zoom, and write in box mode, over the
stand-ins of tests/smoke_env.lua. Notes beside a book page are in
smoke_page_canvas.lua, smoke_page_column.lua and smoke_page_flowing.lua,
the card screen in smoke_book.lua. Run on its own:

  luajit tests/smoke_zoom_reset.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_zoom_reset.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}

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

-- The middle of the side bar cell `id`, which must show.
local function cell_middle(c, id)
    local r = c.toolbar:side_cell_rect(id)
    T.truthy(r, id .. " is on the side bar")
    return r[1] + r[3] / 2, r[2] + r[4] / 2
end

-- Presses the side bar cell `id` with a finger; returns how many times the
-- note was drawn for it.
local function press(c, id)
    local renders = 0
    local real = c.redraw_all
    c.redraw_all = function(...)
        renders = renders + 1
        return real(...)
    end
    tap(c, cell_middle(c, id))
    c.redraw_all = nil
    Env.advance(1)
    return renders
end

local function pinch(c, ratio, x, y)
    c:onTouch()
    for i = 1, 5 do
        Env.advance(0.04)
        c:onZoomMoveOut(nil, { span = 100 * (1 + (ratio - 1) * i / 5), start_span = 100,
            start_pos = { x = x, y = y }, pos = { x = x, y = y } })
    end
    c:onSpread(nil, { span = 100 * ratio, start_span = 100, start_pos = { x = x, y = y }, pos = { x = x, y = y } })
    Env.advance(1)
end

local function pan(c, dx, dy)
    c:onTouch()
    for i = 1, 5 do
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = dx * i / 5, y = dy * i / 5 } })
    end
    c:onPanRelease()
    Env.advance(1)
end

T.case("after a pinch and a pan the button gives zoom 1, the middle of the screen stays, one clean render", function()
    local c = new_canvas()
    c:on_button("side")
    Env.advance(1)
    -- Between zoom out and Fit.
    local ids = {}
    for i, cell in ipairs(c.toolbar.side_cells) do ids[i] = cell.def.id end
    local list = "," .. table.concat(ids, ",") .. ","
    T.truthy(list:find(",zoom_in,zoom_out,zoom_reset,fit,home,", 1, true), list)
    pinch(c, 2.2, 350, 450)
    pan(c, -120, 90)
    T.truthy(c.view.scale > 2, "zoomed in")
    local mx, my = c.view:to_canvas(c.sw / 2, c.sh / 2)
    local x0, y0 = c.view.x, c.view.y
    local renders = press(c, "zoom_reset")
    T.eq(c.view.scale, 1)
    local nx, ny = c.view:to_canvas(c.sw / 2, c.sh / 2)
    T.near(nx, mx, 1e-9, "the note point in the middle stays there")
    T.near(ny, my, 1e-9)
    T.truthy(c.view.x ~= x0 or c.view.y ~= y0, "not moved to the start like Home")
    T.eq(renders, 1, "drawn once")
    T.eq(press(c, "zoom_out"), renders, "as many renders as a zoom button")
    T.near(c.view.scale, 0.8, 1e-12)
    press(c, "zoom_reset")
    T.eq(c.view.scale, 1)
    Env.shows_full_render(c, "after zoom reset")
    -- Ink written now has its normal size: a 200 pixel stroke is 200
    -- note units long, with the pen's own width.
    local n = #c.note.elements
    Env.stroke({ 150, 500, 250, 500, 350, 500 })
    T.eq(#c.note.elements, n + 1)
    local el = last(c)
    local xs = {}
    for _, p in ipairs(el.points) do xs[#xs + 1] = p[1] end
    T.near(math.max(unpack(xs)) - math.min(unpack(xs)), 200, 1e-6, "the stroke's length in the note")
    T.eq(el.strokeWidth, c.state.width, "the pen's width")
    Env.check_errors()
end)

T.case("the pen presses it, and leaves no ink", function()
    local c = Canvas.current()
    c:on_button("zoom_in")
    c:on_button("zoom_in")
    Env.advance(1)
    local n = #c.note.elements
    Env.pen_tap(cell_middle(c, "zoom_reset"))
    Env.advance(1)
    T.eq(c.view.scale, 1, "the pen pressed it")
    T.eq(#c.note.elements, n, "no ink")
    Env.check_errors()
end)

T.case("a note reopened at a saved zoom goes back to 1, the zoom a new note opens with", function()
    local c = Canvas.current()
    c:on_button("zoom_in")
    Env.advance(1)
    local id = c.note.id
    c:on_button("close")
    Env.tick()
    plugin:open_note(id)
    Env.tick()
    c = Canvas.current()
    T.near(c.view.scale, 1.25, 1e-12, "opened at the saved zoom")
    T.eq(c:start_scale(), 1)
    c:on_button("zoom_reset")
    Env.advance(1)
    T.eq(c.view.scale, 1)
    Env.check_errors()
end)

T.case("with the bars on the right", function()
    local c = new_canvas()
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    c:on_button("side")
    pinch(c, 1.7, 300, 400)
    local x = cell_middle(c, "zoom_reset")
    T.truthy(x > c.sw / 2, "the cell is on the right")
    press(c, "zoom_reset")
    T.eq(c.view.scale, 1)
    menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    c:on_button("side")
    Env.check_errors()
end)

T.case("write in box mode: zoom 1 around the middle, as the zoom buttons zoom there; Done brings the old view back", function()
    local c = new_canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 350, 400, 400 })
    c:on_button("pen")
    pinch(c, 1.5, 300, 400)
    local before = c.view:copy()
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    T.truthy(c.writing and c.view.scale > 1.5, "the box fills the screen")
    local mx, my = c.view:to_canvas(c.sw / 2, c.sh / 2)
    c:on_button("side")
    press(c, "zoom_reset")
    T.truthy(c.writing, "still writing in the box")
    T.eq(c.view.scale, 1)
    local nx, ny = c.view:to_canvas(c.sw / 2, c.sh / 2)
    T.near(nx, mx, 1e-9)
    T.near(ny, my, 1e-9)
    c:on_button("side")
    c:on_button("done")
    Env.advance(2)
    T.falsy(c.writing)
    T.same({ c.view.x, c.view.y, c.view.scale }, { before.x, before.y, before.scale }, "the view from before the mode")
    Env.shows_full_render(c, "after write in box mode")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
