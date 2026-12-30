--[[
Smoke test of the pen menu: the top bar's buttons in a column beside the
pen, opened by holding the pen still with the pan key held. Driven through
the stylus callback over the stand-ins of tests/smoke_env.lua; each case
opens a note of its own. Where the menu goes at the Kobo's screen size is
in test_toolbar.lua, its updates of the panel in smoke_panel.lua. Run on
its own:

  luajit tests/smoke_pen_menu.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_pen_menu.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")
local PageReader = dofile(tests_dir .. "/page_reader.lua")
local Toolbar = require("kobodraw.toolbar")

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

-- Holds the pen still with the key for `sec` seconds, then lifts it.
local function key_hold(x, y, sec)
    with_key(function()
        Env.pen_down(x, y)
        Env.advance(sec or 0.6)
        Env.pen_up(x, y)
    end)
    Env.advance(1)
end

-- The middle of the menu's button with an id.
local function at(c, id)
    for _, b in ipairs(c.toolbar.menu_cells) do
        if b.def.id == id then
            return c.toolbar.menu[1] + c.toolbar.menu[3] / 2, b.y + b.h / 2
        end
    end
    error("not in the menu: " .. id)
end

-- Opens the menu and taps a button of it with the pen.
local function pick(c, id)
    key_hold(300, 650)
    local x, y = at(c, id)
    Env.pen_tap(x, y)
end

-- Taps the value number i of the colours, widths or style panel.
local function pick_value(c, i)
    local v = c.toolbar.popup_cells[i]
    Env.pen_tap(v.x + v.w / 2, v.y + v.h / 2)
    return v.value
end

-- A finger tap away from the pen.
local function finger_tap(c, x, y)
    Env.advance(0.5)
    c:onTouch(nil, { time = Env.clock })
    c:onTap(nil, { pos = { x = x, y = y } })
    Env.tick()
end

-- The menu lies whole on the screen, clear of the open bars and the
-- toggles, and not under the point the pen held.
local function placed(c, x, y, label)
    local m = c.toolbar.menu
    T.truthy(m, label .. ": open")
    T.truthy(m[1] >= 0 and m[2] >= 0 and m[1] + m[3] <= c.sw and m[2] + m[4] <= c.sh, label .. ": on the screen")
    T.truthy(x < m[1] or x >= m[1] + m[3], label .. ": beside the pen")
    for _, r in ipairs(c.toolbar:rects(c.state)) do
        T.truthy(m[1] >= r[1] + r[3] or r[1] >= m[1] + m[3] or m[2] >= r[2] + r[4] or r[2] >= m[2] + m[4],
            label .. ": clear of the bars")
    end
end

T.case("the pen held still with the key opens it anywhere: on ink, on a picture, on nothing, with a selection", function()
    local c, first = new_canvas()
    Env.add_picture(c, 420, 600, 560, 700)
    Env.advance(3)
    for _, p in ipairs({ { 300, 310, "ink" }, { 500, 650, "a picture" }, { 300, 700, "nothing" } }) do
        local n, x, y = #c.note.elements, c.view.x, c.view.y
        Env.panel_check(c, "opened on " .. p[3], function() key_hold(p[1], p[2]) end)
        placed(c, p[1], p[2], p[3])
        T.eq(#c.toolbar.menu_cells, 15, "every button of the bar")
        T.falsy(c.selection, p[3] .. ": selects nothing")
        T.falsy(c.refresh.color)
        Env.panel_check(c, "closed on " .. p[3], function()
            Env.pen_tap(550, 750)
            T.eq(c.refresh.color, p[3] == "a picture", p[3] .. ": a clean refresh in colour where there is colour")
        end)
        T.eq(c.toolbar.menu, nil, "closed")
        T.truthy(#c.note.elements == n and c.view.x == x and c.view.y == y, p[3] .. ": the note stays as it was")
    end
    -- A selection stays, for its colour, style and Delete.
    c:select({ first.id })
    key_hold(300, 700)
    T.truthy(c.toolbar.menu and c.selection, "with a selection")
    Env.check_errors()
end)

T.case("it shows while the pen still rests, and nothing else the pen does opens it", function()
    local c, first = new_canvas()
    local function closed(label)
        Env.advance(2)
        T.eq(c.toolbar.menu, nil, label)
    end
    with_key(function() Env.pen_tap(300, 700) end)
    closed("a tap with the key on an empty spot")
    with_key(function() Env.pen_tap(300, 310) end)
    closed("and on ink")
    T.truthy(c.selection, "which selects")
    c:deselect()
    -- A drag with the key, resting on the way and at its end.
    with_key(function()
        Env.pen_down(300, 700)
        Env.pen_move(320, 700)
        Env.advance(1)
        Env.pen_move(340, 700)
        Env.advance(1)
        Env.pen_up(340, 700)
    end)
    closed("a drag that rests")
    c:home()
    Env.advance(2)
    -- The key pressed during a stroke.
    Env.pen_down(300, 700)
    with_key(function()
        Env.pen_move(301, 700)
        Env.advance(1)
        Env.pen_up(301, 700)
    end)
    closed("a key that came late")
    Env.hold_select(c, 300, 310)
    T.truthy(c.selection and c.selection.ids[1] == first.id, "a resting pen selects")
    closed("a resting pen without the key")
    c:deselect()
    Env.pen_tap(500, 700)
    Env.pen_tap(500, 700)
    closed("a double tap")
    local function hold()
        Env.pen_down(500, 750)
        Env.advance(1)
        Env.pen_up(500, 750)
    end
    Env.input.stylus_eraser_active = true
    hold()
    Env.input.stylus_eraser_active = false
    Env.pen_tool = 2
    hold()
    Env.pen_tool = 1
    closed("the eraser key and the eraser end held still")
    with_key(function()
        Env.pen_down(300, 700)
        Env.advance(0.4)
        T.eq(c.toolbar.menu, nil, "not yet")
        Env.advance(0.15)
        T.truthy(c.toolbar.menu, "while the pen is down")
        Env.pen_move(303, 702)
        Env.pen_up(303, 702)
    end)
    Env.advance(1)
    T.truthy(c.toolbar.menu, "it stays when the pen lifts")
    Env.check_errors()
end)

T.case("every tool of the bar is in the menu, picked it closes and the next touch uses it", function()
    local c = new_canvas()
    for _, def in ipairs(Toolbar.TOP_BUTTONS) do
        if def.tool and not def.only_if then
            Env.panel_check(c, def.id, function() pick(c, def.id) end)
            T.eq(c.state.tool, def.id)
            T.eq(c.toolbar.menu, nil, def.id .. ": closed")
        end
    end
    pick(c, "rectangle")
    Env.stroke({ 60, 600, 100, 640, 160, 700 })
    T.eq(c.note.elements[#c.note.elements].type, "rectangle")
    pick(c, "eraser")
    key_hold(300, 650)
    T.eq(#c.toolbar.menu_cells, 16, "the kind of eraser shows with the eraser")
    -- A word too wide for its cell gets smaller and stays inside the menu.
    local RenderText, menu, words, outside = require("ui/rendertext"), c.toolbar.menu, 0, 0
    local real = RenderText.renderUtf8Text
    RenderText.renderUtf8Text = function(_, _, x, _, face, text)
        words = words + 1
        if x < menu[1] or x + RenderText:sizeUtf8Text(0, nil, face, text).x > menu[1] + menu[3] then
            outside = outside + 1
        end
    end
    c.toolbar.face = require("ui/font"):getFace("smallinfofont", 40)
    c.toolbar:paint_menu(c.canvas_bb, c.state)
    RenderText.renderUtf8Text = real
    T.truthy(words > 0, "a word")
    T.eq(outside, 0, "words outside the menu")
    local mode = c.state.eraser_mode
    Env.pen_tap(at(c, "eraser_mode"))
    T.truthy(c.state.eraser_mode ~= mode and not c.toolbar.menu, "it changes and the menu closes")
    c:on_button("eraser_mode")
    c:on_button("pen")
    Env.check_errors()
end)

T.case("one movement: hold, slide onto a button, lift", function()
    local c = new_canvas()
    local n = #c.note.elements
    with_key(function()
        Env.pen_down(300, 650)
        Env.advance(0.6)
        local x, y = at(c, "arrow")
        Env.pen_move((300 + x) / 2, (650 + y) / 2)
        Env.pen_move(x, y)
        Env.pen_up(x, y)
    end)
    Env.advance(2)
    T.eq(c.state.tool, "arrow")
    T.truthy(not c.toolbar.menu and #c.note.elements == n, "closed, nothing drawn")
    Env.shows_full_render(c, "after the slide")
    c:on_button("pen")
    Env.check_errors()
end)

T.case("colour, width and style show their values in the menu's place; a pick goes to the pen or the selection", function()
    local c, first = new_canvas()
    Env.panel_check(c, "the colours", function() pick(c, "color") end)
    placed(c, -1, 0, "the colours")
    T.eq(#c.toolbar.popup_cells, #Ink.PALETTE)
    T.falsy(c.state.top_open, "the bar stays closed")
    local color
    Env.panel_check(c, "a colour", function() color = pick_value(c, 3) end)
    T.eq(c.state.color, color)
    T.truthy(not c.toolbar.menu and not c.toolbar.popup, "a colour closes it")
    pick(c, "width")
    T.eq(#c.toolbar.popup_cells, #Ink.WIDTHS)
    T.eq(pick_value(c, 2), c.state.width)
    T.eq(c.toolbar.menu, nil, "a width closes it")
    Env.stroke({ 60, 600, 100, 640, 160, 700 })
    local el = c.note.elements[#c.note.elements]
    T.truthy(el.strokeColor == color and el.strokeWidth == c.state.width, "the next stroke has both")
    c:on_button("undo")
    Env.panel_check(c, "the style panel", function() pick(c, "style") end)
    placed(c, -1, 0, "the style panel")
    for i, v in ipairs(c.toolbar.popup_cells) do
        if v.value.key == "opacity" and v.value.value == 50 then
            pick_value(c, i)
            break
        end
    end
    T.eq(c.state.style.opacity, 50)
    T.eq(c.toolbar.popup, "style", "the panel stays for more")
    Env.shows_full_render(c, "a style picked")
    Env.panel_check(c, "the panel closed", function() Env.pen_tap(20, 780) end)
    T.falsy(c.toolbar.menu or c.toolbar.popup, "a touch outside closes it")
    c:select({ first.id })
    pick(c, "color")
    pick_value(c, 4)
    T.eq(c.note.by_id[first.id].strokeColor, Ink.PALETTE[4], "the selected stroke")
    c:on_button("color")
    c.toolbar:close_popup()
    Env.check_errors()
end)

T.case("Undo and Redo leave it open and show what is left, Delete closes it", function()
    local c, first, second = new_canvas()
    key_hold(300, 650)
    local ux, uy = at(c, "undo")
    local rx, ry = at(c, "redo")
    Env.panel_check(c, "undo", function() Env.pen_tap(ux, uy) end)
    T.eq(c.note.by_id[second.id], nil, "the last stroke went")
    T.truthy(c.state.can_undo and c.state.can_redo)
    Env.panel_check(c, "undo again", function() Env.pen_tap(ux, uy) end)
    T.truthy(#c.note.elements == 0 and not c.state.can_undo, "both went")
    Env.panel_check(c, "redo", function() Env.pen_tap(rx, ry) end)
    T.truthy(c.note.by_id[first.id] and c.toolbar.menu, "one is back, the menu is still open")
    Env.pen_tap(550, 750)
    c:select({ first.id })
    Env.panel_check(c, "delete", function() pick(c, "delete") end)
    T.truthy(#c.note.elements == 0 and not c.toolbar.menu, "deleted and closed")
    Env.check_errors()
end)

T.case("a touch outside closes it at once and does nothing else, however long it goes on", function()
    local c, first = new_canvas()
    local n = #c.note.elements
    -- The pen: a stroke, one that ends on a button, one over ink with the
    -- eraser end, one with the key.
    local function outside(label, touch)
        key_hold(300, 650)
        local x, y = c.view.x, c.view.y
        Env.panel_check(c, label, touch)
        T.truthy(not c.toolbar.menu and #c.note.elements == n, label .. ": closed, no ink")
        T.truthy(c.view.x == x and c.view.y == y and c.state.tool == "pen" and not c.selection, label .. ": nothing else")
    end
    outside("a stroke", function() Env.stroke({ 400, 100, 450, 150, 500, 100 }) end)
    outside("a stroke onto a button", function()
        local x, y = at(c, "eraser")
        Env.stroke({ x + 150, y, x + 50, y, x, y })
    end)
    outside("the eraser end", function()
        Env.pen_tool = 2
        Env.stroke({ 400, 320, 300, 310, 200, 300 })
        Env.pen_tool = 1
    end)
    outside("the key, a tap on ink", function() with_key(function() Env.pen_tap(300, 310) end) end)
    outside("the key, a drag", function() with_key(function() Env.stroke({ 300, 100, 350, 150, 400, 200 }) end) end)
    outside("a finger", function() finger_tap(c, 450, 100) end)
    -- A finger leaves a selection too.
    c:select({ first.id })
    key_hold(300, 650)
    finger_tap(c, 450, 100)
    T.truthy(c.selection and not c.toolbar.menu, "the selection stays")
    c:deselect()
    Env.stroke({ 400, 100, 450, 150, 500, 100 })
    T.eq(#c.note.elements, n + 1, "the next stroke draws")
    Env.check_errors()
end)

T.case("a finger presses it, a palm does not, a drag or the page button is no trap", function()
    local c = new_canvas()
    key_hold(300, 650)
    local x, y = at(c, "line")
    -- The palm: it comes down while the pen hovers.
    Env.pen_sample(320, 660, 0)
    c:onTouch(nil, { time = Env.clock })
    c:onTap(nil, { pos = { x = x, y = y } })
    c:onTap(nil, { pos = { x = 500, y = 700 } })
    Env.tick()
    T.truthy(c.state.tool == "pen" and c.toolbar.menu, "the palm presses nothing and closes nothing")
    Env.advance(1)
    finger_tap(c, x, y)
    T.truthy(c.state.tool == "line" and not c.toolbar.menu, "a finger picks")
    c:on_button("pen")
    -- A finger drag moves the page and closes it.
    key_hold(300, 650)
    local from = c.view.x
    c:onTouch(nil, { time = Env.clock })
    for i = 1, 5 do
        Env.advance(0.1)
        c:onPan(nil, { relative = { x = 10 * i, y = 0 } })
    end
    c:onPanRelease()
    Env.advance(2)
    T.truthy(c.view.x ~= from and not c.toolbar.menu, "a drag")
    Env.shows_full_render(c, "after the drag")
    key_hold(300, 650)
    Env.advance(2)
    c:onPageKeyFwd()
    Env.advance(2)
    Env.shows_full_render(c, "the page button")
    Env.check_errors()
end)

T.case("with Lock on a finger still presses the menu", function()
    local c = new_canvas()
    c.state.pan_lock = true
    key_hold(300, 650)
    local x, y = at(c, "ellipse")
    finger_tap(c, x, y)
    c.state.pan_lock = false
    T.truthy(c.state.tool == "ellipse" and not c.toolbar.menu)
    c:on_button("pen")
    Env.check_errors()
end)

T.case("in the corners, upright and on its side, with the bars on the right and open, it closes without a trace", function()
    local c = new_canvas()
    local function corners(label)
        Env.advance(2)
        local left, right = c:drawable_left(), c:drawable_right()
        for _, p in ipairs({ { left + 90, 170 }, { right - 90, 170 }, { left + 3, c.sh - 3 }, { right - 3, c.sh - 3 } }) do
            local where = label .. " " .. p[1] .. "," .. p[2]
            key_hold(p[1], p[2])
            placed(c, p[1], p[2], where)
            c:close_pen_menu()
            Env.advance(1)
            Env.shows_full_render(c, where)
        end
    end
    corners("upright")
    c:on_button("rotate")
    corners("sideways")
    -- Turned with the menu open: it is gone.
    key_hold(300, 300)
    c.toolbar.right = true
    c:on_button("rotate")
    Env.advance(2)
    T.eq(c.toolbar.menu, nil)
    Env.shows_full_render(c, "turned back")
    c.toolbar.right = true
    c:full_repaint("partial")
    corners("bars right")
    c:on_button("top")
    c:on_button("side")
    corners("bars right and open")
    Env.check_errors()
end)

T.case("with the top bar open it works the same: the bar's own popup closes, the bar shows the new tool", function()
    local c = new_canvas()
    c:on_button("top")
    c:on_button("color")
    Env.advance(1)
    key_hold(300, 650)
    T.truthy(c.toolbar.menu and not c.toolbar.popup, "the menu instead of the colours")
    Env.shows_full_render(c, "the colours of the bar are gone")
    local x, y = at(c, "color")
    Env.pen_tap(x, y)
    T.eq(c:drawable_top(), Toolbar.HEIGHT, "the values show in the menu, not under the bar")
    pick_value(c, 2)
    Env.advance(1)
    Env.shows_full_render(c, "a colour picked")
    Env.panel_check(c, "diamond", function() pick(c, "diamond") end)
    T.eq(c.state.tool, "diamond")
    -- On the bar itself the key and a resting pen do nothing.
    key_hold(300, 30)
    T.eq(c.toolbar.menu, nil, "held on the bar")
    -- A touch on the bar only closes the menu.
    key_hold(300, 650)
    Env.pen_tap(c.toolbar.buttons[2].x + 5, 30)
    T.truthy(c.state.tool == "diamond" and not c.toolbar.menu)
    c:on_button("top")
    c:on_button("pen")
    Env.check_errors()
end)

T.case("a change from the Mac under the open menu leaves it whole", function()
    local c, first = new_canvas()
    key_hold(300, 310)
    local el = Excalidraw.revised(first, c.note:now_ms() + 1000)
    el.strokeColor = "#e03131"
    Env.panel_check(c, "from the Mac", function()
        c:on_remote({ t = "update", note = c.note.id, el = el })
    end)
    T.truthy(c.toolbar.menu)
    Env.panel_check(c, "then closed", function() Env.pen_tap(550, 750) end)
    Env.check_errors()
end)

T.case("in mouse mode the key stays the computer's; writing in a box it opens and the pen writes on", function()
    local c = new_canvas()
    c.state.mouse = true
    key_hold(300, 650)
    c.state.mouse = false
    T.eq(c.toolbar.menu, nil, "mouse mode")
    c:on_button("rectangle")
    Env.stroke({ 150, 560, 300, 650, 450, 740 })
    c:on_button("pen")
    c:enter_write_mode(c.note.elements[#c.note.elements].id)
    Env.advance(2)
    local n = #c.note.elements
    -- Beside the Done button as well.
    Env.panel_check(c, "beside Done", function() key_hold(590, 120) end)
    Env.panel_check(c, "beside Done, closed", function() Env.pen_tap(200, 780) end)
    pick(c, "color")
    pick_value(c, 3)
    T.truthy(c.writing and #c.note.elements == n, "still writing")
    Env.stroke({ 200, 400, 300, 410, 400, 400 })
    T.eq(c.note.elements[#c.note.elements].strokeColor, Ink.PALETTE[3])
    c:on_button("done")
    Env.advance(2)
    c.state.color = Ink.PALETTE[1]
    Env.check_errors()
end)

-- The canvas beside a book page.
local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })

T.case("in the column of book pages it stays on the active page and holds the highlighter", function()
    Env.ReaderUI.instance = reader
    plugin = KoboDraw:new{ ui = reader }
    plugin:open_book()
    plugin.shared.settings:set("pen_on_page", false)
    plugin:onReaderReady()
    plugin:onKoboDrawPageNotes()
    Env.advance(2)
    local c = Canvas.current()
    T.truthy(c.column, "all pages on one canvas")
    -- On page 4, in the gap above it and in the free space beside it.
    for _, p in ipairs({ { 380, 720 }, { 380, 657 }, { 10, 400 } }) do
        Env.panel_check(c, "at " .. p[1] .. "," .. p[2], function() key_hold(p[1], p[2]) end)
        placed(c, p[1], p[2], "at " .. p[1] .. "," .. p[2])
        T.eq(c.note.page.n, 3, "page 3 stays the active one")
        Env.panel_check(c, "closed", function() Env.pen_tap(560, 780) end)
        T.eq(c.note.page.n, 3, "also when it closes")
    end
    pick(c, "highlighter")
    T.eq(c.state.tool, "highlighter")
    c:on_button("pen")
    PageReader.close(c)
    Env.check_errors()
end)

T.case("on the card screen it opens over the drawing and over the header", function()
    local hl = reader.highlight
    hl.selected_text = {
        pos0 = { x = 10, y = 20, page = 3 }, pos1 = { x = 200, y = 40, page = 3 },
        text = "A sentence the reader highlighted.", datetime = "2026-12-09 10:00:00",
    }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.advance(2)
    local c = Canvas.current()
    T.truthy(c.card, "on the card screen")
    for _, y in ipairs({ c.card.layout.pane[2] - 20, 600 }) do
        Env.panel_check(c, "at " .. y, function() key_hold(400, y) end)
        placed(c, 400, y, "at " .. y)
        Env.panel_check(c, "closed at " .. y, function() Env.pen_tap(560, 780) end)
    end
    pick(c, "ellipse")
    T.eq(c.state.tool, "ellipse")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
