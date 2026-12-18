--[[
Smoke test of arrowheads drawn at the tablet's size (arrowhead.lua: heads
grow with the shape width multiplier): an arrow drawn with the arrow tool,
moved with Select, erased, undone and redone leaves no piece of a head on
the screen and cuts none, at the default multiplier and at a bigger one.
Run on its own:

  luajit tests/smoke_arrowheads.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_arrowheads.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Arrowhead = require("kobodraw.arrowhead")
local Canvas = require("kobodraw.canvas_widget")

local plugin = KoboDraw:new{}
local shared = plugin.shared

local function the_arrow(c)
    for _, el in ipairs(c.note.elements) do
        if el.type == "arrow" then
            return el
        end
    end
end

-- Draws an arrow with a bar at its end and a dot at its start, the heads
-- that reach furthest to the side, from (x1, y) to (x2, y), then moves it
-- with Select, erases it, undoes and redoes; after each step the canvas
-- buffer and the screen equal a full render.
local function arrow_round(c, x1, x2, y, label)
    c.state.style.startArrowhead = "circle"
    c.state.style.endArrowhead = "bar"
    c:on_button("arrow")
    local pts = {}
    for x = x1, x2, 15 do
        pts[#pts + 1] = x
        pts[#pts + 1] = y
    end
    pts[#pts + 1], pts[#pts + 2] = x2, y
    Env.stroke(pts)
    Env.advance(1)
    local el = the_arrow(c)
    T.truthy(el, label .. ": an arrow was drawn")
    -- The bar's size by the rule: the full size times the factor, at most
    -- a third of the arrow, at least Excalidraw's own.
    local len = math.abs(el.points[#el.points][1])
    local want = math.min(15 * Arrowhead.factor, math.max(len / 3, math.min(15, len / 2)))
    T.near(len, x2 - x1, 1, label .. ": the arrow's length")
    T.near(Arrowhead.shape(el, "end").size, want, 1e-9, label .. ": the bar has the tablet's size")
    Env.shows_full_render(c, label .. ": drawn")
    -- Move it down by a little less than the bar is long, so pieces of the
    -- old bar would stay beside the new one.
    c:on_button("select")
    local mx = (x1 + x2) / 2
    Env.pen_down(mx, y)
    Env.advance(0.6)
    T.eq(c.pen.mode, "move", label .. ": the hold picked the arrow")
    for i = 1, 6 do
        Env.pen_move(mx, y + i * 6)
    end
    Env.pen_up(mx, y + 36)
    Env.advance(1)
    T.near(the_arrow(c).y, el.y + 36, 1.0, label .. ": moved")
    Env.shows_full_render(c, label .. ": moved")
    c:deselect()
    Env.advance(1)
    Env.shows_full_render(c, label .. ": deselected")
    -- Erase it across the shaft.
    c:on_button("eraser")
    Env.stroke({ mx, y, mx, y + 20, mx, y + 50, mx, y + 70 })
    Env.advance(1)
    T.falsy(the_arrow(c), label .. ": erased")
    Env.shows_full_render(c, label .. ": erased")
    c:on_button("undo")
    Env.advance(1)
    T.truthy(the_arrow(c), label .. ": undo brings it back")
    Env.shows_full_render(c, label .. ": undone")
    c:on_button("undo")
    Env.advance(1)
    T.near(the_arrow(c).y, el.y, 1e-6, label .. ": the move undone")
    Env.shows_full_render(c, label .. ": move undone")
    c:on_button("redo")
    c:on_button("redo")
    Env.advance(1)
    T.falsy(the_arrow(c), label .. ": redone")
    Env.shows_full_render(c, label .. ": redone")
    c:on_button("pen")
    Env.check_errors()
end

T.case("an arrow drawn, moved, erased, undone and redone leaves its heads whole and nothing behind", function()
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.renderer.width_multiplier, 3, "the default shape width multiplier")
    T.eq(Arrowhead.factor, 3, "heads follow it")
    arrow_round(c, 150, 450, 300, "default")
    arrow_round(c, 260, 340, 300, "short")
end)

T.case("the same at a bigger multiplier set from the menu", function()
    local c = Canvas.current()
    local menu = Env.open_menu(c)
    Env.type_setting(plugin, "Shape width multiplier", 5)
    Env.close_menu(menu)
    T.eq(Arrowhead.factor, 5)
    Env.shows_full_render(c, "multiplier 5")
    arrow_round(c, 100, 500, 500, "multiplier 5")
    arrow_round(c, 260, 340, 500, "short, multiplier 5")
    menu = Env.open_menu(c)
    Env.type_setting(plugin, "Shape width multiplier", 3)
    Env.close_menu(menu)
    T.eq(Arrowhead.factor, 3)
    c:onClose()
    Env.advance(2)
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
