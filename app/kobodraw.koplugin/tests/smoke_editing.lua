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
local BoundText = require("kobodraw.boundtext")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local Ink = require("kobodraw.ink")

local plugin = KoboDraw:new{}
local shared = plugin.shared

-- A new note, open and shown, with the default colour, width, text size
-- and style.
local function new_canvas()
    for _, key in ipairs({ "color", "width", "text_size", "style" }) do
        shared.settings:set(key, nil)
    end
    plugin:new_note()
    Env.tick()
    return Canvas.current()
end

-- The last element of the note.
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

-- A finger tap on a button of the open top bar.
local function tap_button(c, id)
    for _, b in ipairs(c.toolbar.buttons) do
        if b.def.id == id then
            tap(c, b.x + b.w / 2, c.toolbar.height / 2)
            return
        end
    end
    error("no button " .. id)
end

-- A finger tap on the cell of the open popup that holds `value`; in the
-- style panel, the cell of `key` with that value.
local function tap_value(c, value, key)
    for _, cell in ipairs(c.toolbar.popup_cells) do
        local v = cell.value
        if (key and type(v) == "table" and v.key == key and v.value == value) or (not key and v == value) then
            tap(c, cell.x + cell.w / 2, cell.y + cell.h / 2)
            return
        end
    end
    error("no popup cell " .. tostring(value))
end

-- Adds a rectangle with a text inside it, as one undo step, and shows it.
-- Returns both.
local function boxed_text(c, x1, y1, x2, y2, words)
    local note = c.note
    local box = Excalidraw.box(note:next_id("rectangle"), "rectangle", "#1e1e1e", 2, x1, y1, x2, y2,
        note:next_seed(), note:now_ms())
    local text = BoundText.new_text(note:next_id("text"), box, words, 20, "#1e1e1e", note:next_seed(),
        note:now_ms())
    box.boundElements = BoundText.links(box, text.id)
    BoundText.fit(box, text, note.measure_line)
    note:apply(Ink.change({}, { box, text }))
    c:full_repaint("partial")
    Env.advance(2)
    return box, text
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

-- A short stroke through a screen point, put into the note as the Mac
-- would, and shown.
local function ink_at(c, sx, sy)
    local note = c.note
    local x, y = c.view:to_canvas(sx, sy)
    local el = Excalidraw.freedraw(note:next_id("freedraw"), "#1e1e1e", 2, { x - 5, x + 5 }, { y, y },
        { 0.5, 0.5 }, note:next_seed(), note:now_ms())
    note:apply(Ink.change({}, { el }))
    c:full_repaint("partial")
    Env.advance(2)
    return el
end

T.case("the erasers leave ink under the corner toggles and the Done button alone", function()
    local c = new_canvas()
    -- The lower of the two toggles in the top left corner.
    local under = ink_at(c, 38, 110)
    local function rub(label, x, y)
        for _, e in ipairs(erasers()) do
            local name, start, stop = e[1], e[2], e[3]
            start()
            Env.stroke({ x, y, x + 1, y + 1 })
            Env.stroke({ 300, y, 150, y, x, y })
            stop()
            T.truthy(c.note.by_id[under.id], label .. ", " .. name .. ": the ink under it stays")
        end
        c:on_button("eraser")
        Env.stroke({ 300, y, 150, y, x, y })
        c:on_button("pen")
        T.truthy(c.note.by_id[under.id], label .. ", eraser tool: the ink under it stays")
    end
    rub("the toggles", 38, 110)
    Env.shows_full_render(c, "the toggles")
    -- The Done button of write in box mode.
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 350, 400, 400 })
    c:on_button("pen")
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    T.truthy(c.writing, "write in box mode is on")
    local d = c.toolbar:done_rect(c.state)
    local dx, dy = d[1] + d[3] / 2, d[2] + d[4] / 2
    under = ink_at(c, dx, dy)
    rub("the Done button", dx, dy)
    T.truthy(c.writing, "still in write in box mode")
    c:leave_write_mode(true)
    Env.advance(2)
    Env.shows_full_render(c, "after write in box mode")
    Env.check_errors()
end)

T.case("the eraser circle never reaches under the bars, the toggles or the Done button", function()
    local c = new_canvas()
    local r = c.eraser_radius * c.view.scale
    T.truthy(r > 8, "the circle is wider than the gaps below")
    -- Ink just inside where each part lies, and the eraser's middle just
    -- outside it, closer than its radius.
    local function rub(label, under, x, y)
        for _, e in ipairs(erasers()) do
            local name, start, stop = e[1], e[2], e[3]
            for _, mode in ipairs({ "stroke", "pixel" }) do
                c.state.eraser_mode = mode
                start()
                Env.stroke({ x, y, x + 1, y })
                stop()
                T.truthy(c.note.by_id[under.id], label .. ", " .. name .. ", " .. mode .. ": the ink under it stays")
            end
        end
        c.state.eraser_mode = "stroke"
    end
    -- The toggles: ink 3 pixels inside their right edge.
    local c76 = c.toolbar.CELL or 76
    rub("the toggles", ink_at(c, c76 - 3 - 5, 110), c76 + 5, 110)
    -- The open top bar and side bar.
    c:on_button("top")
    c:on_button("side")
    Env.advance(1)
    local top, left = c:drawable_top(), c:drawable_left()
    rub("the top bar", ink_at(c, 300, top - 3), 300, top + 5)
    rub("the side bar", ink_at(c, left - 3 - 5, 400), left + 5, 400)
    -- Ink on the page right by the bar still erases.
    local near = ink_at(c, 300, top + 5)
    Env.pen_tool = 2
    Env.stroke({ 300, top + 5, 301, top + 5 })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[near.id], "ink by the bar, on the page, still erases")
    c:on_button("top")
    c:on_button("side")
    Env.advance(1)
    -- The Done button of write in box mode.
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 350, 400, 400 })
    c:on_button("pen")
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    T.truthy(c.writing, "write in box mode is on")
    local d = c.toolbar:done_rect(c.state)
    -- The box is zoomed to fill the screen: ink_at's stroke is 10 canvas
    -- units long.
    local half = 5 * c.view.scale
    rub("the Done button", ink_at(c, d[1] + 3 + half, d[2] + 30), d[1] - 5, d[2] + 30)
    c:leave_write_mode(true)
    Env.advance(2)
    Env.shows_full_render(c, "after the erasers")
    Env.check_errors()
end)

-- A copy of the screen rect x, y, w, h of `bb`.
local function grab(bb, x, y, w, h)
    local copy = Env.Blitbuffer.new(w, h, bb:getType())
    copy:blitFrom(bb, 0, 0, x, y, w, h)
    return copy
end

-- Fails unless `bb` shows `copy` at x, y.
local function still(copy, bb, x, y, label)
    local w, h = copy:getWidth(), copy:getHeight()
    local now = grab(bb, x, y, w, h)
    T.eq(Env.differing(copy, now, 0, 0, w, h), 0, label)
    now:free()
end

T.case("live ink, a lasso and a shape preview pass under the toggles and the Done button", function()
    local c = new_canvas()
    local c76 = 76
    -- The backing squares of both toggles, as they show before; the canvas
    -- shows between and around them.
    local squares = { grab(c.canvas_bb, 10, 10, c76 - 20, c76 - 20), grab(c.canvas_bb, 10, c76 + 10, c76 - 20, c76 - 20) }
    local function check(label)
        for i, sq in ipairs(squares) do
            local y = i == 1 and 10 or c76 + 10
            still(sq, c.canvas_bb, 10, y, label .. ", toggle " .. i .. ": the canvas buffer")
            still(sq, Env.Screen.bb, 10, y, label .. ", toggle " .. i .. ": the screen")
        end
    end
    -- Live ink from the page across both toggles, checked before the pen
    -- lifts.
    Env.pen_down(200, 38)
    Env.pen_move(120, 38)
    Env.pen_move(40, 38)
    Env.pen_move(40, 120)
    Env.pen_move(5, 120)
    check("live ink")
    Env.pen_up(5, 120)
    Env.advance(2)
    check("after the stroke")
    -- A lasso over them.
    c:on_button("select")
    Env.pen_down(200, 110)
    Env.pen_move(140, 110)
    Env.pen_move(80, 110)
    Env.pen_move(20, 110)
    Env.pen_move(20, 30)
    Env.pen_move(140, 30)
    check("the lasso")
    Env.pen_up(140, 30)
    Env.advance(2)
    c:deselect()
    -- A rectangle dragged over them.
    c:on_button("rectangle")
    Env.pen_down(200, 200)
    Env.pen_move(150, 150)
    Env.pen_move(30, 30)
    check("the shape preview")
    Env.pen_up(30, 30)
    Env.advance(2)
    c:on_button("pen")
    squares[1]:free()
    squares[2]:free()
    -- Live ink across the Done button of write in box mode.
    c:on_button("rectangle")
    Env.stroke({ 200, 400, 300, 450, 400, 500 })
    c:on_button("pen")
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    local d = c.toolbar:done_rect(c.state)
    local done = grab(c.canvas_bb, d[1], d[2], d[3], d[4])
    local y = d[2] + d[4] / 2
    Env.pen_down(d[1] - 60, y + 200)
    Env.pen_move(d[1] - 30, y + 100)
    Env.pen_move(d[1] + 20, y)
    Env.pen_move(d[1] + d[3] - 10, y)
    still(done, c.canvas_bb, d[1], d[2], "Done, the canvas buffer")
    still(done, Env.Screen.bb, d[1], d[2], "Done, the screen")
    Env.pen_up(d[1] + d[3] - 10, y)
    Env.advance(2)
    done:free()
    c:leave_write_mode(true)
    Env.advance(2)
    Env.shows_full_render(c, "after the strokes")
    Env.check_errors()
end)

T.case("in write in box mode the erasers never take the box or its text, only the ink", function()
    local c = new_canvas()
    local box, text = boxed_text(c, 150, 300, 350, 400, "words")
    c:enter_write_mode(box.id)
    Env.advance(1)
    T.truthy(c.writing, "write in box mode is on")
    local x, y, w, h = c.view:box_to_screen_rect(Ink.element_frame(box))
    Env.stroke({ x + w * 0.2, y + h * 0.3, x + w * 0.5, y + h * 0.35, x + w * 0.8, y + h * 0.3 })
    local ink = last(c)
    T.eq(ink.type, "freedraw", "the pen wrote")
    for _, mode in ipairs({ "stroke", "pixel" }) do
        c.state.eraser_mode = mode
        for _, e in ipairs(erasers()) do
            local name, start, stop = e[1], e[2], e[3]
            start()
            -- Along the outline, inside and outside it, and over the text.
            Env.stroke({ x + 10, y, x + w / 2, y + 2, x + w - 10, y - 2 })
            Env.stroke({ x + 2, y + 10, x - 2, y + h / 2, x + 1, y + h - 10 })
            local tx, ty = c.view:to_screen(text.x + text.width / 2, text.y + text.height / 2)
            Env.stroke({ tx - 20, ty, tx + 20, ty })
            stop()
            T.truthy(c.note.by_id[box.id], mode .. ", " .. name .. ": the box stays")
            T.truthy(c.note.by_id[text.id], mode .. ", " .. name .. ": its text stays")
        end
    end
    c.state.eraser_mode = "stroke"
    Env.pen_tool = 2
    Env.stroke({ x + w * 0.5, y + h * 0.2, x + w * 0.5, y + h * 0.45 })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[ink.id], "the ink written in the box is erased")
    c:leave_write_mode(true)
    Env.advance(2)
    T.truthy(c.note.by_id[box.id], "the box is there after the mode")
    -- Out of the mode the box erases as before.
    local fx, fy, fw = c.view:box_to_screen_rect(Ink.element_frame(c.note.by_id[box.id]))
    Env.pen_tool = 2
    Env.stroke({ fx + 10, fy, fx + fw / 2, fy })
    Env.pen_tool = 1
    T.falsy(c.note.by_id[box.id], "out of the mode the eraser takes the box")
    Env.advance(2)
    Env.shows_full_render(c, "after the erasers")
    Env.check_errors()
end)

T.case("a lasso across an open bar or the corner toggles leaves the ink hidden under them out", function()
    local c = new_canvas()
    Env.stroke({ 200, 30, 230, 35, 260, 40 })
    local hidden = last(c)
    Env.stroke({ 200, 300, 230, 305, 260, 310 })
    local shown = last(c)
    c:on_button("top")
    Env.advance(1)
    T.truthy(c:drawable_top() > 45, "the top bar covers the ink")
    c:on_button("select")
    -- A loop from the page over the bar, round both strokes.
    Env.stroke({ 150, 400, 150, 10, 320, 10, 320, 400, 150, 400 })
    T.truthy(c.selection, "the lasso picked something")
    T.same(c.selection.ids, { shown.id }, "only the ink on the page")
    c:deselect()
    c:on_button("top")
    Env.advance(1)
    -- Ink under the lower toggle, and a loop round it over the toggles.
    local under = ink_at(c, 38, 110)
    Env.stroke({ 10, 300, 10, 60, 150, 60, 150, 300, 10, 300 })
    T.falsy(c.selection and c.selection.ids[1] == under.id, "the ink under the toggle is not picked")
    c:deselect()
    c:on_button("pen")
    Env.advance(2)
    Env.shows_full_render(c, "after the loops")
    Env.check_errors()
end)

T.case("live ink is the stroke as every redraw paints it, at any zoom and in write in box mode", function()
    local c = new_canvas()
    -- Writes a wavy stroke of whole screen points, as the panel reports
    -- them, and compares the canvas while the pen is still down with a
    -- full render after it lifted.
    local function live_vs_redrawn(label, x0, y0)
        local pts = {}
        for i = 0, 30 do
            pts[#pts + 1] = x0 + i * 9
            pts[#pts + 1] = y0 + math.floor(40 * math.sin(i / 4) + 0.5)
        end
        Env.pen_down(pts[1], pts[2])
        for i = 3, #pts - 1, 2 do
            Env.advance(0.01)
            Env.pen_move(pts[i], pts[i + 1])
        end
        local live = Env.Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
        live:blitFrom(c.canvas_bb, 0, 0, 0, 0, c.sw, c.sh)
        Env.pen_up(pts[#pts - 1], pts[#pts])
        Env.advance(1.5)
        T.eq(last(c).type, "freedraw", label .. ": the pen wrote")
        local ref = Env.full_render(c)
        T.eq(Env.differing(live, ref, 0, 0, c.sw, c.sh), 0, label .. ": live ink and the redraw")
        live:free()
        ref:free()
    end
    -- The view where a pan and a pinch leave it: zoomed and moved by
    -- fractions of a canvas unit.
    for _, zoom in ipairs({ 1, 1.37, 2.34, 3.1 }) do
        c.view.scale = zoom
        c.view.x, c.view.y = 13.37, 7.913
        c:redraw_all()
        Env.tick()
        live_vs_redrawn("zoom " .. zoom, 150, 420)
    end
    c:on_button("home")
    Env.advance(1)
    c:on_button("rectangle")
    Env.stroke({ 150, 300, 300, 400, 450, 500 })
    c:on_button("pen")
    c:enter_write_mode(last(c).id)
    Env.advance(1)
    T.truthy(c.writing, "write in box mode is on")
    local x, y, w, h = c.view:box_to_screen_rect(Ink.element_frame(last(c)))
    live_vs_redrawn("write in box mode", math.floor(x + 20), math.floor(y + h / 2))
    c:leave_write_mode(true)
    Env.advance(2)
    Env.check_errors()
end)

T.case("colour, text size and opacity of a selected shape reach the text inside it", function()
    local c = new_canvas()
    local box, text = boxed_text(c, 150, 300, 350, 400, "words in a box")
    c:on_button("top")
    Env.advance(1)
    Env.hold_select(c, 150, 350)
    T.same(c.selection.ids, { box.id })
    tap_button(c, "color")
    tap_value(c, "#e03131")
    T.eq(c.note.by_id[box.id].strokeColor, "#e03131", "the shape")
    T.eq(c.note.by_id[text.id].strokeColor, "#e03131", "the text inside it")
    tap_button(c, "style")
    tap_value(c, 50, "opacity")
    T.eq(c.note.by_id[box.id].opacity, 50)
    T.eq(c.note.by_id[text.id].opacity, 50)
    tap_button(c, "style")
    -- The width button sets the text size while the text tool is picked.
    tap_button(c, "text")
    tap_button(c, "width")
    local cells = c.toolbar.popup_cells
    local size = cells[#cells].value
    tap_value(c, size)
    local grown = c.note.by_id[text.id]
    T.eq(grown.fontSize, size, "the text inside takes the size")
    T.eq(grown.containerId, box.id)
    local shape = c.note.by_id[box.id]
    -- Wrapped and centred in its shape again.
    T.truthy(grown.width <= BoundText.max_width(shape) + 0.01, "wrapped to the shape")
    T.near(grown.x + grown.width / 2, shape.x + shape.width / 2, 0.01)
    T.near(grown.y + grown.height / 2, shape.y + shape.height / 2, 0.01)
    Env.advance(2)
    Env.shows_full_render(c, "after the new size")
    -- One undo each: the size, the opacity, the colour.
    c:on_button("undo")
    T.eq(c.note.by_id[text.id].fontSize, 20)
    T.eq(c.note.by_id[box.id].height, box.height, "the shape is back to its height")
    c:on_button("undo")
    T.eq(c.note.by_id[text.id].opacity, 100)
    c:on_button("undo")
    T.eq(c.note.by_id[text.id].strokeColor, "#1e1e1e")
    T.eq(c.note.by_id[box.id].strokeColor, "#1e1e1e")
    Env.advance(2)
    Env.shows_full_render(c, "after the undos")
    Env.check_errors()
end)

T.case("the open style panel shows the selected item's style after undo, redo and a change from the hub", function()
    local c = new_canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 350, 400, 400 })
    c:on_button("pen")
    local box = last(c)
    c:on_button("top")
    Env.advance(1)
    Env.hold_select(c, 200, 350)
    tap_button(c, "style")
    tap_value(c, 50, "opacity")
    tap_value(c, 25, "opacity")
    tap_value(c, "dashed", "strokeStyle")
    T.eq(c.note.by_id[box.id].opacity, 25)
    T.eq(c.note.by_id[box.id].strokeStyle, "dashed")
    for i = 1, 3 do
        c:on_button("undo")
        Env.advance(2)
        Env.shows_full_render(c, "undo " .. i)
    end
    T.eq(c.note.by_id[box.id].opacity, 100)
    for i = 1, 3 do
        c:on_button("redo")
        Env.advance(2)
        Env.shows_full_render(c, "redo " .. i)
    end
    -- The Mac gives the selected box another fill.
    local copy = Excalidraw.revised(c.note.by_id[box.id], c.note:now_ms() + 1000)
    copy.backgroundColor = "#a5d8ff"
    c:on_remote({ t = "update", note = c.note.id, el = copy })
    Env.advance(2)
    Env.shows_full_render(c, "a change from the hub")
    tap_button(c, "style")
    c:deselect()
    Env.check_errors()
end)

T.case("a pen pressed on a bar and lifted on the page presses nothing", function()
    local c = new_canvas()
    c:on_button("rectangle")
    Env.stroke({ 200, 300, 300, 350, 400, 400 })
    c:on_button("pen")
    c:on_button("top")
    Env.advance(1)
    Env.hold_select(c, 200, 350)
    local b
    for _, button in ipairs(c.toolbar.buttons) do
        if button.def.id == "select" then
            b = button
        end
    end
    local x = b.x + b.w / 2
    -- From the Select button down onto the page, away from the frame.
    Env.pen_down(x, 30, 1000)
    Env.pen_move(x, 120, 1000)
    Env.pen_move(x, 600, 1000)
    Env.pen_up(x, 600)
    Env.tick()
    Env.advance(1)
    T.eq(c.state.tool, "pen", "the tool stays")
    T.truthy(c.selection, "the selection stays")
    -- Lifted on the button it presses it, as always.
    Env.pen_down(x, 30, 1000)
    Env.pen_move(x + 5, 35, 1000)
    Env.pen_up(x + 5, 35)
    Env.tick()
    T.eq(c.state.tool, "select", "a press on the button picks Select")
    c:on_button("pen")
    c:deselect()
    Env.advance(2)
    Env.shows_full_render(c, "after the presses")
    Env.check_errors()
end)

T.case("the eraser tool erases inside a selection as the eraser end does, and the menu button still answers", function()
    local c = new_canvas()
    Env.stroke({ 200, 300, 300, 310, 400, 320 })
    local ink = last(c)
    Env.stroke({ 200, 500, 300, 510, 400, 520 })
    local other = last(c)
    Env.hold_select(c, 300, 310)
    c:on_button("eraser")
    T.truthy(c.selection, "a selection of ink stays when the eraser is picked")
    -- Rubbing over the selected stroke, inside the frame.
    Env.stroke({ 300, 290, 300, 330 })
    T.falsy(c.note.by_id[ink.id], "the selected stroke is erased")
    T.falsy(c.selection, "the selection went at the touch")
    Env.advance(2)
    Env.shows_full_render(c, "erased inside the frame")
    -- The menu button of a selection still opens the menu.
    c:on_button("pen")
    Env.hold_select(c, 300, 510)
    c:on_button("eraser")
    local x, y, w, h = c:selection_button()
    Env.pen_tap(x + w / 2, y + h / 2)
    Env.tick()
    T.eq(Env.top().kind, "buttons", "the menu opened")
    Env.press_top("Delete")
    T.falsy(c.note.by_id[other.id], "Delete in the menu removed it")
    c:on_button("pen")
    Env.advance(2)
    Env.shows_full_render(c, "after the menu")
    Env.check_errors()
end)

T.case("a tap with a shape tool makes no shape, also when the pen wobbles", function()
    local c = new_canvas()
    for _, tool in ipairs({ "rectangle", "diamond", "ellipse", "line", "arrow" }) do
        c:on_button(tool)
        local n = #c.note.elements
        Env.pen_down(300, 400, 1000)
        Env.pen_move(304, 403, 1000)
        Env.pen_move(306, 398, 1000)
        Env.pen_up(306, 398)
        Env.advance(1)
        T.eq(#c.note.elements, n, tool .. ": a wobbling tap made nothing")
        -- A drag past the tap's reach makes one, even a short one.
        Env.stroke({ 300, 400, 310, 410, 316, 412 })
        T.eq(#c.note.elements, n + 1, tool .. ": a short drag makes a shape")
    end
    c:on_button("pen")
    Env.shows_full_render(c, "after the taps")
    Env.check_errors()
end)

T.case("a frame from the computer is never erased or selected; ink moved out of it leaves it", function()
    local c = new_canvas()
    local note = c.note
    -- A frame made in Excalidraw on the computer, with a rectangle in it.
    local x1, y1 = c.view:to_canvas(100, 200)
    local x2, y2 = c.view:to_canvas(400, 500)
    local frame = Excalidraw.complete({ id = "macFrame", type = "frame", x = x1, y = y1, width = x2 - x1,
        height = y2 - y1, name = "Frame 1", strokeWidth = 2, updated = note:now_ms() })
    local bx1, by1 = c.view:to_canvas(150, 250)
    local bx2, by2 = c.view:to_canvas(250, 350)
    local child = Excalidraw.box("macChild", "rectangle", "#1e1e1e", 2, bx1, by1, bx2, by2, 1, note:now_ms())
    child.frameId = frame.id
    note:apply(Ink.change({}, { frame, child }))
    c:full_repaint("partial")
    Env.advance(2)
    -- A resting pen on the frame's outline selects nothing.
    Env.pen_down(300, 200, 1000)
    Env.advance(0.7)
    Env.pen_up(300, 200)
    Env.advance(1.5)
    T.falsy(c.selection, "the frame's outline is not selected")
    -- The erasers pass over its outline.
    for _, e in ipairs(erasers()) do
        e[2]()
        Env.stroke({ 90, 450, 110, 450, 130, 450 })
        e[3]()
        T.truthy(note.by_id[frame.id], e[1] .. ": the frame stays")
    end
    c:on_button("eraser")
    Env.stroke({ 250, 190, 250, 210, 260, 210 })
    c:on_button("pen")
    T.truthy(note.by_id[frame.id], "the eraser tool leaves it too")
    -- A lasso round all of it picks only the rectangle.
    c:on_button("select")
    Env.stroke({ 80, 180, 420, 180, 420, 520, 80, 520, 80, 185 })
    c:on_button("pen")
    local picked = {}
    for _, id in ipairs(c.selection and c.selection.ids or {}) do
        picked[id] = true
    end
    T.truthy(picked[child.id], "the lasso picked the rectangle")
    T.falsy(picked[frame.id], "but not the frame")
    c:deselect()
    Env.advance(1)
    -- The rectangle moved within the frame stays in it.
    Env.hold_select(c, 150, 300)
    local sx, sy = 150, 300
    Env.pen_down(sx, sy, 1000)
    for i = 1, 5 do
        Env.pen_move(sx + i * 10, sy + i * 6, 1000)
    end
    Env.pen_up(sx + 50, sy + 30)
    Env.advance(1)
    T.near(note.by_id[child.id].x, child.x + 50 / c.view.scale, 1, "moved")
    T.eq(note.by_id[child.id].frameId, frame.id, "still in the frame")
    -- Moved out of it, it leaves the frame, so the computer shows it.
    sx, sy = 200, 330
    Env.pen_down(sx, sy, 1000)
    for i = 1, 10 do
        Env.pen_move(sx + i * 30, sy, 1000)
    end
    Env.pen_up(sx + 300, sy)
    Env.advance(3)
    local moved = note.by_id[child.id]
    T.truthy(moved.x > frame.x + frame.width, "out of the frame")
    T.truthy(require("kobodraw.jsoncodec").is_null(moved.frameId), "out of the frame in the file too")
    T.truthy(note.by_id[frame.id], "the frame stays where it was")
    T.near(note.by_id[frame.id].x, frame.x, 1e-9)
    c:on_button("clear")
    Env.press_top("Clear")
    T.falsy(note.by_id[child.id], "Clear takes the rectangle")
    T.truthy(note.by_id[frame.id], "and leaves the frame it does not show")
    c:deselect()
    Env.shows_full_render(c, "after the frame")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
