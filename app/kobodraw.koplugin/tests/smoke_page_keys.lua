--[[
Smoke test of the Kobo's page buttons in a note: back scrolls up and
forward down, the step of Up and Down on the side bar, one step per press
(held buttons repeat, which does nothing), also with Lock on, on a turned
screen, on the card screen of a book note (never above the start of the
drawing area) and in write in box mode. Nothing while the pen is down or
while KOReader's menu lies over the note. Loads the real main.lua and
canvas over the stand-ins of tests/smoke_env.lua. Run on its own:

  luajit tests/smoke_page_keys.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_keys.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")

-- A book open in a fake reader, for the card screen.
local book_file = Env.data_dir .. "/A Book.pdf"
io.open(book_file, "wb"):close()
local reader = Env.new_reader{ file = book_file, page = 12 }
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }

local function canvas()
    return Canvas.current()
end

-- The canvas buffer equals a full render, and the screen shows it.
local function clean(c, label)
    Env.advance(1)
    Env.UIManager:repaint_dirty()
    Env.shows_full_render(c, label)
end

-- The view as x, y, scale.
local function view(c)
    return { c.view.x, c.view.y, c.view.scale }
end

-- Presses a page button and checks that the canvas took it.
local function press(name, held)
    T.truthy(Env.press_key(name, held), name .. " is taken by the note")
end

T.case("forward scrolls down and back up, by the step of Down and Up on the side bar", function()
    plugin:new_note()
    Env.tick()
    local c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    local start = view(c)
    c:on_button("page_down")
    local down = view(c)
    T.truthy(down[2] > start[2], "Down scrolls down")
    c:on_button("page_up")
    T.same(view(c), start)
    press("RPgFwd")
    T.same(view(c), down, "forward goes where Down goes")
    clean(c, "after forward")
    press("RPgBack")
    T.same(view(c), start, "back goes where Up goes")
    clean(c, "after back")
    -- The buttons on the other side do the same.
    press("LPgFwd")
    T.same(view(c), down)
    press("LPgBack")
    T.same(view(c), start)
    Env.check_errors()
end)

T.case("a held button scrolls one step: its repeats do nothing", function()
    local c = canvas()
    local start = view(c)
    press("RPgFwd")
    local once = view(c)
    for _ = 1, 5 do
        press("RPgFwd", true)
    end
    T.same(view(c), once, "one step")
    press("RPgBack")
    for _ = 1, 5 do
        press("RPgBack", true)
    end
    T.same(view(c), start)
    clean(c, "after holding")
    Env.check_errors()
end)

T.case("Lock does not stop the buttons; the pen down and a menu over the note do", function()
    local c = canvas()
    c:on_button("lock")
    T.truthy(c.state.pan_lock)
    local start = view(c)
    press("RPgFwd")
    T.truthy(view(c)[2] > start[2], "scrolled with Lock on")
    press("RPgBack")
    T.same(view(c), start)
    c:on_button("lock")
    -- While the pen draws, a press changes nothing; the stroke goes on.
    local count = #c.note.elements
    Env.advance(1)
    Env.pen_down(200, 500)
    Env.pen_move(240, 520)
    press("RPgFwd")
    T.same(view(c), start, "not while the pen is down")
    Env.pen_move(280, 540)
    Env.pen_up(280, 540)
    T.eq(#c.note.elements, count + 1, "the stroke was drawn")
    -- KOReader's menu over the note gets the button, not the note.
    local menu = Env.open_menu(c)
    Env.press_key("RPgFwd")
    T.same(view(c), start, "not under the menu")
    Env.close_menu(menu)
    clean(c, "after the menu")
    Env.check_errors()
end)

T.case("on a turned screen forward still goes toward the bottom of the note as it shows", function()
    local c = canvas()
    c:on_button("rotate")
    Env.tick()
    T.eq(c.sw > c.sh, true, "the screen lies on its side")
    local __, top = c.view:to_canvas(0, 0)
    press("RPgFwd")
    local __, after = c.view:to_canvas(0, 0)
    T.truthy(after > top, "the top of the screen shows a lower part of the note")
    T.eq(math.floor((after - top) * c.view.scale + 0.5), math.floor((c.sh - c:ink_top()) * 0.7),
        "most of a screen of the turned screen")
    press("RPgBack")
    local __, back = c.view:to_canvas(0, 0)
    T.truthy(math.abs(back - top) < 1e-6, "and back")
    clean(c, "turned")
    c:on_button("rotate")
    Env.tick()
    Env.check_errors()
end)

T.case("in write in box mode the buttons move the zoomed box view; Done brings the view back", function()
    local c = canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 380, 350, 420 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    T.eq(box.type, "rectangle")
    local before = view(c)
    c:enter_write_mode(box.id)
    Env.tick()
    local zoomed = view(c)
    press("RPgFwd")
    T.truthy(c.writing, "still writing in the box")
    T.eq(view(c)[3], zoomed[3], "at the same zoom")
    T.truthy(view(c)[2] > zoomed[2], "scrolled down")
    clean(c, "writing, scrolled")
    press("RPgBack")
    T.same(view(c), zoomed)
    c:on_button("done")
    Env.tick()
    T.falsy(c.writing)
    T.same(view(c), before, "the view from before the box")
    clean(c, "after Done")
    Env.check_errors()
end)

T.case("on the card screen the buttons scroll the drawing pane, never above its start", function()
    canvas():onClose()
    Env.tick()
    Env.dismiss("buttondialog")
    local hl = reader.highlight
    hl.selected_text = {
        pos0 = { x = 10, y = 20, page = 12 }, pos1 = { x = 200, y = 40, page = 12 },
        text = "A sentence the reader highlighted.",
        datetime = "2026-12-09 10:00:00",
    }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.tick()
    local c = canvas()
    T.truthy(c and c.card, "on the card screen")
    local start = view(c)
    T.eq(start[2], c.card.layout.min_y, "at the start of the drawing area")
    press("RPgBack")
    T.same(view(c), start, "back at the start stays there")
    clean(c, "card screen, back at the start")
    press("RPgFwd")
    T.truthy(view(c)[2] > start[2], "forward scrolls the pane down")
    T.eq(view(c)[1], start[1], "not sideways")
    T.eq(view(c)[3], start[3], "at the card's zoom")
    clean(c, "card screen, forward")
    press("RPgBack")
    press("RPgBack")
    T.same(view(c), start, "back to the start, not above")
    clean(c, "card screen, back")
    c:onClose()
    Env.tick()
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
