--[[
Smoke test of book notes, cards and picture cards: the real main.lua and
canvas over the stand-ins of tests/smoke_env.lua, with a fake reader.
Run on its own:

  luajit tests/smoke_book.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_book.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Book = require("kobodraw.book")
local BookUI = require("kobodraw.book_ui")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")

local function canvas()
    return Canvas.current()
end

local differing = Env.differing
local full_render = Env.full_render

local function clean(c, label)
    T.eq(differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, c.sh), 0, label)
end

local function pan_and_check(c, moves, label)
    c:onTouch()
    local x, y = 0, 0
    for i, m in ipairs(moves) do
        x, y = x + m[1], y + m[2]
        Env.advance(0.03)
        c:onPan(nil, { relative = { x = x, y = y } })
        if c.gesture.frame_view and not c.gesture.frame_due then
            -- Drag frames move only the band of the drawing pane, with
            -- boxes for its pictures; the pinned header above it stays as
            -- it was drawn.
            local top = c:drag_band()
            local n = differing(full_render(c, true, true), c.canvas_bb, 0, top, c.sw, c.sh - top)
                + differing(full_render(c, false), c.canvas_bb, 0, 0, c.sw, top)
            if n > 0 then
                error(string.format("%s: frame %d differs from a full rough render in %d pixels", label, i, n))
            end
        end
    end
    c:onPanRelease()
    Env.advance(1)
    T.falsy(c.gesture.frame_view, "the drag ended")
    clean(c, label .. ": the end of the drag shows a clean render")
    Env.check_errors()
end

-- A book file on disk, so going back to it can open it.
local book_file = Env.data_dir .. "/A Book.pdf"
io.open(book_file, "wb"):close()

local reader = Env.new_reader{ file = book_file, page = 12 }
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
local shared = plugin.shared

local function ref_elements(note)
    local out = {}
    for _, el in ipairs(note.elements) do
        if Book.ref_of(el) and not Cards.data_of(el) then
            out[#out + 1] = el
        end
    end
    return out
end

-- Draw > Notes in this book of plugin p, all its lines.
local function book_list(p)
    local entry = p:book_menu_items()[2]
    assert(entry.text == "Notes in this book", entry.text)
    return entry.sub_item_table_func()
end

-- The drawings in that list: the lines after the free sheet that are
-- neither a page, the hint nor Picture of this page.
local function drawings(p)
    local items, out = book_list(p), {}
    for i = 2, #items - 1 do
        local it = items[i]
        if it.enabled ~= false and not it.text:match("^p%. ") then
            out[#out + 1] = it
        end
    end
    return out
end

T.case("the book note opens from the reader and stamps the first stroke", function()
    T.truthy(plugin:open_book(), "the book is known")
    T.truthy(reader.highlight._highlight_buttons["12_draw_note"], "Draw note is in the highlight dialog")
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    T.truthy(c, "the note is open")
    T.truthy(c.note.book, "it is a book note")
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    local stamps = ref_elements(c.note)
    T.eq(#stamps, 1, "one page stamp")
    T.eq(Book.ref_of(stamps[1]).page, 12)
    clean(c, "after the first stroke and its stamp")
    Env.stroke({ 150, 400, 200, 420, 260, 430 })
    T.eq(#ref_elements(c.note), 1, "only the first element gets a stamp")
    c:on_button("undo")
    clean(c, "after the first undo")
    c:on_button("undo")
    T.eq(#c.note.elements, 0, "undo takes the stroke and its stamp in one step")
    clean(c, "after the second undo")
    c:on_button("redo")
    T.eq(#c.note.elements, 2)
    clean(c, "after undo and redo")
    Env.check_errors()
end)

T.case("a tap on the stamp goes back to the page in the reader", function()
    local c = canvas()
    local stamp = ref_elements(c.note)[1]
    local sx, sy = c.view:to_screen(stamp.x + 5, stamp.y + 5)
    reader.page = 30
    reader.paging.current_page = 30
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press("Go to p. 12")
    Env.advance(0.1)
    T.falsy(canvas(), "the note closed")
    T.eq(reader.page, 12, "the reader is back on page 12")
    T.eq(reader.link.stack, 1, "the place left is on the location stack")
    Env.check_errors()
end)

local card_note_id

T.case("Draw note on a selection makes a card and opens the card screen", function()
    local hl = reader.highlight
    hl.selected_text = {
        pos0 = { x = 10, y = 20, page = 12 }, pos1 = { x = 200, y = 40, page = 12 },
        text = "A long sentence that the reader highlighted, long enough to wrap over a few lines of the header.",
        datetime = "2026-12-08 10:00:00",
    }
    local button = hl._highlight_buttons["12_draw_note"](hl, nil)
    T.truthy(button.enabled)
    button.callback()
    Env.tick()
    local c = canvas()
    T.truthy(c, "a canvas opened")
    T.truthy(c.card, "on the card screen")
    card_note_id = c.note.id
    local item = reader.annotation.annotations[1]
    T.truthy(item, "the highlight was saved")
    T.truthy(BookUI.is_marked(item), "and marked as having a drawing")
    T.eq(#Cards.list(c.note), 1)
    -- The note had ink already (the stroke and stamp above): the card's
    -- column is clear of it.
    local card = Cards.list(c.note)[1]
    local others = 0
    for _, el in ipairs(c.note.elements) do
        if not Cards.data_of(el) then
            others = others + 1
            local b = c.note:bbox(el)
            T.truthy(b[3] < card.x or b[1] > card.x + card.w, "the card column is clear of " .. el.id)
        end
    end
    T.eq(others, 2, "the stroke and its stamp")
    clean(c, "card screen")
    Env.check_errors()
end)

local MOVES = {}
for i = 1, 20 do
    MOVES[i] = { (i % 3 - 1) * 4, -9.3 + (i % 4) }
end

T.case("draw in the pane, nothing in the header, scroll with drag frames", function()
    local c = canvas()
    local L = c.card.layout
    local pane_top = L.pane[2]
    local n = #c.note.elements
    Env.stroke({ 200, pane_top - 40, 260, pane_top - 30 })
    T.eq(#c.note.elements, n, "the header takes no ink")
    Env.stroke({ 150, pane_top + 50, 250, pane_top + 80, 350, pane_top + 120 })
    T.eq(#c.note.elements, n + 1, "the pane takes ink, without a stamp")
    local header_before = Env.Blitbuffer.new(c.sw, pane_top, c.canvas_bb:getType())
    header_before:blitFrom(c.canvas_bb, 0, 0, 0, 0, c.sw, pane_top)
    pan_and_check(c, MOVES, "card pane scroll")
    T.eq(differing(header_before, c.canvas_bb, 0, 0, c.sw, pane_top), 0, "the header stayed")
    local y = c.view.y
    c:on_button("page_down")
    T.truthy(c.view.y > y)
    c:on_button("page_up")
    c:on_button("page_up")
    T.near(c.view.y, c.card.layout.min_y, 1e-6, "never above the drawing area")
    clean(c, "after paging")
    -- Zoom is off on the card screen. Zoom reset shows with the zoom
    -- buttons, and does nothing either.
    local scale = c.view.scale
    c:zoom_by(1.25)
    T.eq(c.view.scale, scale)
    c:on_button("side")
    T.truthy(c.toolbar:side_cell_rect("zoom_in") and c.toolbar:side_cell_rect("zoom_reset"), "shown")
    local view = { c.view.x, c.view.y, c.view.scale }
    c:on_button("zoom_reset")
    T.same({ c.view.x, c.view.y, c.view.scale }, view, "the view stays")
    c:on_button("side")
    Env.check_errors()
end)

T.case("the eraser end over the header leaves drawing scrolled under it alone", function()
    local c = canvas()
    local top = c.card.layout.pane[2]
    c:on_button("page_up")
    c:on_button("page_up")
    Env.stroke({ 150, top + 30, 300, top + 35, 560, top + 30 })
    local n = #c.note.elements
    local el = c.note.elements[n]
    c.view.y = c.view.y + 60
    c:redraw_all()
    local sx, sy = c.view:to_screen(el.x + el.points[2][1], el.y + el.points[2][2])
    T.truthy(sy < top, "the stroke is under the header now")
    Env.input.stylus_eraser_active = true
    Env.stroke({ sx - 20, sy, sx, sy, sx + 20, sy })
    Env.input.stylus_eraser_active = false
    T.eq(#c.note.elements, n, "nothing hidden was erased")
    c:on_button("eraser")
    Env.stroke({ sx - 20, sy, sx, sy, sx + 20, sy })
    T.eq(#c.note.elements, n, "nor with the eraser tool")
    -- An eraser stroke from the pane up into the header stops at its edge.
    sx = c.view:to_screen(el.x + el.points[3][1] - 10, 0)
    Env.input.stylus_eraser_active = true
    Env.stroke({ sx, top + 200, sx, top + 100, sx, sy })
    Env.input.stylus_eraser_active = false
    T.eq(#c.note.elements, n, "nor from the pane")
    c:on_button("pen")
    c:on_button("page_up")
    Env.check_errors()
end)

T.case("lasso, snap and selection in the pane", function()
    local c = canvas()
    local top = c.card.layout.pane[2]
    c:on_button("select")
    Env.stroke({ 120, top + 20, 420, top + 20, 420, top + 200, 120, top + 200, 120, top + 25 })
    T.truthy(c.selection, "the lasso selected the stroke")
    clean(c, "after the lasso")
    -- Move it by the pen, then scroll with it selected.
    local x, y, w, h = c.selection:frame(c.view)
    Env.pen_down(x + w / 2, y + h / 2)
    Env.pen_move(x + w / 2 + 20, y + h / 2 + 10)
    Env.pen_move(x + w / 2 + 40, y + h / 2 + 20)
    Env.pen_up(x + w / 2 + 40, y + h / 2 + 20)
    Env.advance(1)
    clean(c, "after the move")
    pan_and_check(c, MOVES, "scroll with a selection")
    c:on_button("delete")
    c:on_button("pen")
    shared.settings:set("snap_shapes", true)
    Env.pen_down(150, top + 300)
    for px = 160, 400, 10 do Env.pen_move(px, top + 300) end
    for _ = 1, 16 do Env.advance(0.05) Env.pen_sample(400, top + 300, 2000) end
    T.eq(c.pen.mode, "snap")
    Env.pen_move(420, top + 310)
    Env.pen_up(420, top + 310)
    Env.advance(1)
    shared.settings:set("snap_shapes", false)
    clean(c, "after the snap")
    Env.check_errors()
end)

T.case("open and close the top bar on the card screen", function()
    local c = canvas()
    local y = c.card.layout.pane[2]
    c:on_button("top")
    T.truthy(c.card.layout.pane[2] > y, "the pane moved down")
    clean(c, "top bar open")
    pan_and_check(c, MOVES, "scroll with the top bar open")
    c:on_button("top")
    clean(c, "top bar closed")
    Env.check_errors()
end)

T.case("settings changed in the menu over the card screen", function()
    local c = canvas()
    T.truthy(c.card)
    local view = c.view:copy()
    c:on_button("top")
    local pane = c.card.layout.pane[2]
    local menu = Env.open_menu(c)
    Env.type_setting(plugin, "Pen width multiplier", 8)
    T.eq(c.renderer.pen_multiplier, 8)
    clean(c, "wider strokes on the card screen")
    Env.toggle_setting(plugin, "Show pen diagnostics")
    T.truthy(c.card.layout.pane[2] > pane, "the pane moved down under the diagnostics line")
    clean(c, "with the diagnostics line")
    Env.toggle_setting(plugin, "Show pen diagnostics")
    T.eq(c.card.layout.pane[2], pane)
    clean(c, "without the diagnostics line")
    Env.choose_setting(plugin, "Refresh while dragging the page", "DU")
    T.eq(c.refresh.drag_mode, "du")
    c:apply_settings("no_such_setting")
    c:apply_settings("koreader_updates")
    Env.type_setting(plugin, "Pen width multiplier", 4.25)
    Env.choose_setting(plugin, "Refresh while dragging the page", "Fast")
    Env.close_menu(menu)
    T.truthy(c.card, "still on the card screen")
    T.near(c.view.x, view.x, 1e-9)
    clean(c, "back as before")
    T.eq(differing(Env.Screen.bb, c.canvas_bb, 0, 0, c.sw, c.sh), 0, "the screen shows the canvas")
    pan_and_check(c, MOVES, "scroll after the changes")
    c:on_button("top")
    Env.check_errors()
end)

T.case("bars on the right move the header's margin to the right on the card screen", function()
    local c = canvas()
    T.truthy(c.card)
    local card = c.card.card
    local menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    T.truthy(c.toolbar.right, "the bars are on the right")
    local function header_edges()
        local hv = c.card.hview
        return hv:to_screen(card.x, 0), hv:to_screen(card.x + card.w, 0)
    end
    for _, side in ipairs({ false, true }) do
        if side then
            c:on_button("side")
        end
        local x0, x1 = header_edges()
        T.near(x0, Cards.HEADER_PAD, 1e-6, "the header starts at the left edge")
        T.near(x1, c.sw - Cards.HEADER_LEFT - Cards.HEADER_PAD, 1e-6, "and keeps clear of the toggles on the right")
        T.eq(c.card.layout.pane[1], 0, "the pane starts at the left edge")
        T.near(c.view:to_screen(card.x + card.w, 0), c:drawable_right(), 1e-6, "the column ends at the bars")
        clean(c, side and "side bar open on the right" or "bars on the right")
    end
    -- Ink goes where the side bar used to be, not under it.
    local pane_top = c.card.layout.pane[2]
    local n = #c.note.elements
    Env.stroke({ c.sw - 20, pane_top + 60, c.sw - 15, pane_top + 120 })
    T.eq(#c.note.elements, n, "no ink under the side bar on the right")
    Env.stroke({ 15, pane_top + 60, 20, pane_top + 120 })
    T.eq(#c.note.elements, n + 1, "ink where the side bar used to be")
    c:undo()
    c:on_button("side")
    menu = Env.open_menu(c)
    Env.toggle_setting(plugin, "Bars on the right")
    Env.close_menu(menu)
    T.falsy(c.toolbar.right)
    local x0 = header_edges()
    T.near(x0, Cards.HEADER_LEFT + Cards.HEADER_PAD, 1e-6, "the margin is back on the left")
    clean(c, "bars back on the left")
    Env.check_errors()
end)

T.case("a double tap on a box does not write into it on the card screen", function()
    local c = canvas()
    T.truthy(c.card)
    local top = c.card.layout.pane[2]
    c:on_button("rectangle")
    Env.stroke({ 150, top + 250, 300, top + 300, 400, top + 380 })
    c:on_button("pen")
    local box = c.note.elements[#c.note.elements]
    T.eq(box.type, "rectangle")
    c:select({ box.id })
    local x, y, w, h = c.selection:frame(c.view)
    local cx, cy = x + w / 2, y + h / 2
    for _ = 1, 2 do
        Env.pen_down(cx, cy)
        Env.pen_up(cx, cy)
        Env.advance(0.1)
    end
    Env.tick()
    -- The card screen keeps its zoom, so a box is not written into there.
    T.falsy(c.writing, "no write in box mode")
    T.truthy(c.selection, "the box stays selected")
    T.near(c.view.scale, c.card.layout.scale, 1e-9, "the card scale stays")
    c:on_button("delete")
    clean(c, "after the double tap")
    Env.check_errors()
end)

T.case("turn the screen on the card screen and back", function()
    local c = canvas()
    T.truthy(c.card)
    c:on_button("rotate")
    T.eq(c.sw, 800, "wide now")
    clean(c, "after the turn")
    local top = c.card.layout.pane[2]
    local n = #c.note.elements
    Env.stroke({ 200, top + 40, 300, top + 70, 420, top + 60 })
    T.eq(#c.note.elements, n + 1)
    pan_and_check(c, MOVES, "scroll when wide")
    c:on_button("rotate")
    T.eq(c.sw, 600, "tall again")
    clean(c, "after turning back")
    pan_and_check(c, MOVES, "scroll when tall again")
    Env.check_errors()
end)

T.case("the card header goes away while its card screen shows", function()
    local c = canvas()
    T.truthy(c.card, "on the card screen")
    local card = c.card.card
    local n = #c.note.elements
    c:on_button("clear")
    Env.press("Clear")
    Env.advance(1)
    Env.check_errors()
    -- Taps, scrolling and drawing keep working.
    local top = c.card.layout.pane[2]
    pan_and_check(c, MOVES, "scroll after the clear")
    Env.stroke({ 150, top + 60, 250, top + 90 })
    c:onTouch()
    c:onTap(nil, { pos = { x = 300, y = 40 } })
    Env.tick()
    Env.press("Cancel")
    Env.check_errors()
    c:on_button("undo")
    c:on_button("undo")
    T.eq(#c.note.elements, n, "the clear is undone")
    Env.advance(1)
    clean(c, "after the undo")
    -- The hub deletes the header.
    local ids = {}
    for _, el in ipairs(c.note.elements) do
        if el.customData and el.customData.kobodraw_card and el.customData.kobodraw_card.id == card.id then ids[#ids + 1] = el.id end
    end
    T.truthy(#ids > 0, "the header has elements")
    local copies = {}
    for i, id in ipairs(ids) do
        local copy = {}
        for k, v in pairs(c.note.by_id[id]) do copy[k] = v end
        copies[i] = copy
    end
    c:on_remote({ t = "delete", note = c.note.id, ids = ids })
    Env.advance(1)
    clean(c, "after the hub delete")
    pan_and_check(c, MOVES, "scroll after the hub delete")
    -- And sends it back.
    for _, copy in ipairs(copies) do
        copy.updated = c.note.deleted[copy.id] + 1
        copy.version = (copy.version or 1) + 1
        c:on_remote({ t = "update", note = c.note.id, el = copy })
    end
    Env.advance(1)
    T.eq(#c.note.elements, n, "the header is back")
    clean(c, "after the hub put it back")
    Env.check_errors()
end)

T.case("a tap on the header offers the whole note, then the card again", function()
    local c = canvas()
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = 300, y = 40 } })
    Env.tick()
    Env.press("Whole note")
    T.falsy(c.card, "the whole note shows")
    clean(c, "whole note")
    -- Tap the card's header in the whole note.
    local card = Cards.list(c.note)[1]
    local sx, sy = c.view:to_screen(card.x + card.w / 2, card.bottom / 2)
    if sx < 0 or sx >= c.sw or sy < 0 or sy >= c.sh then
        c.view.x, c.view.y = card.x, -50
        c:gesture_end()
        sx, sy = c.view:to_screen(card.x + card.w / 2, card.bottom / 2)
    end
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press("Open drawing")
    T.truthy(c.card, "the card screen again")
    -- The back key leaves for the whole note.
    c:onClose()
    T.falsy(c.card)
    T.truthy(canvas(), "still open")
    c:onClose()
    Env.tick()
    T.falsy(canvas(), "closed")
    Env.check_errors()
end)

T.case("Close on a card opened from the whole note goes back to the whole note", function()
    plugin:open_note(card_note_id, { book = plugin:open_book(), from_book = true })
    Env.tick()
    local c = canvas()
    T.falsy(c.card, "the whole note shows")
    local card = Cards.list(c.note)[1]
    c.view.x, c.view.y = card.x, -50
    c:gesture_end()
    local sx, sy = c.view:to_screen(card.x + card.w / 2, card.bottom / 2)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press_top("Open drawing")
    T.truthy(c.card, "on the card screen")
    c:on_button("close")
    Env.tick()
    T.eq(canvas(), c, "still open")
    T.falsy(c.card, "the whole note shows again")
    clean(c, "back on the whole note")
    c:on_button("close")
    Env.tick()
    T.falsy(canvas(), "closed")
    Env.check_errors()
end)

T.case("after a speed test a book note opens again with its book, on the card screen it showed", function()
    local card_id = Cards.list(shared.store:load(card_note_id))[1].id
    plugin:open_card(card_note_id, card_id)
    Env.tick()
    local c = canvas()
    T.truthy(c and c.card, "on the card screen")
    T.eq(c.on_exit, nil, "Close goes back to the book")
    -- The picture speed test closes the note and asks first; not started,
    -- it opens the note again at once. The speed test does the same.
    plugin:picture_test()
    Env.tick()
    T.falsy(canvas(), "closed for the test")
    Env.press_top("Cancel")
    Env.advance(1)
    local again = canvas()
    T.truthy(again and again ~= c, "opened again")
    T.eq(again.note.id, card_note_id)
    T.truthy(again.card and again.card.id == card_id, "on the same card screen")
    T.eq(again.on_exit, nil, "Close still goes back to the book")
    T.truthy(again.note.book, "with its book")
    again:on_button("close")
    Env.tick()
    T.falsy(canvas(), "closed")
    T.falsy(Env.top() and Env.top().title == "Draw", "back in the book, no Draw window")
    Env.check_errors()
end)

T.case("opening a card draws only the card, never the whole note first", function()
    -- The whole note's view shows the cards, whose pictures would be
    -- decoded for nothing.
    local note = assert(shared.store:load(card_note_id))
    note.view.x, note.view.y = 0, -100
    shared.store:save(note)
    local renders = {}
    local render = Canvas.render
    Canvas.render = function(self, ...)
        renders[#renders + 1] = self.card ~= nil
        return render(self, ...)
    end
    local ok, err = pcall(function()
        plugin:open_card(card_note_id, Cards.list(note)[1].id)
        Env.tick()
    end)
    Canvas.render = render
    assert(ok, err)
    local c = canvas()
    T.truthy(c and c.card, "the card screen shows")
    T.truthy(#renders > 0, "something was drawn")
    for i, on_card in ipairs(renders) do
        T.truthy(on_card, "render " .. i .. " drew the card screen")
    end
    clean(c, "the card screen")
    c:on_button("close")
    Env.tick()
    Env.check_errors()
end)

T.case("tapping the highlight offers its drawing", function()
    local hl = reader.highlight
    hl:showHighlightNoteOrDialog(1)
    Env.tick()
    T.falsy(hl.shown_note, "KOReader's own dialog is not shown first")
    Env.press("Open drawing")
    local c = canvas()
    T.truthy(c and c.card, "the card screen opened")
    c:on_button("close")
    Env.tick()
    T.falsy(canvas())
    -- Draw note on the same selection again opens the same card.
    hl.selected_text = { pos0 = { x = 10, y = 20, page = 12 }, pos1 = { x = 200, y = 40, page = 12 },
        text = "again", datetime = "2026-12-08 10:00:00" }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.tick()
    c = canvas()
    T.eq(#Cards.list(c.note), 1, "no second card")
    c:on_button("close")
    Env.tick()
    Env.check_errors()
end)

T.case("the drawing of a highlight is found after a language change, old marks too", function()
    local hl = reader.highlight
    local item = reader.annotation.annotations[1]
    local english, note = BookUI.MARK, item.note
    T.eq(note, "Drawing in Draw")
    T.eq(item.kobodraw_drawing, true, "the mark carries a field no language changes")
    local function offers(label)
        hl.shown_note = nil
        hl:showHighlightNoteOrDialog(1)
        Env.tick()
        T.falsy(hl.shown_note, label .. ": KOReader's own dialog is not shown first")
        Env.press_top("Open drawing")
        local c = canvas()
        T.truthy(c and c.card, label .. ": the card screen opened")
        c:on_button("close")
        Env.tick()
    end
    -- KOReader in another language: the mark written in English.
    BookUI.MARK = "Zeichnung in Draw"
    offers("an English mark read in German")
    -- A mark written in German, read in French.
    item.note = "Zeichnung in Draw"
    BookUI.MARK = "Dessin dans Draw"
    offers("a German mark read in French")
    -- A mark from before the field, in English.
    item.kobodraw_drawing = nil
    item.note = "Drawing in Draw"
    offers("an old English mark")
    BookUI.MARK, item.note, item.kobodraw_drawing = english, note, true
    Env.check_errors()
end)

T.case("picture of the page: crop, Draw on it and Draw under it", function()
    -- Something on the screen to copy.
    Env.Screen.bb:paintRect(100, 100, 200, 150, Env.Blitbuffer.COLOR_BLACK)
    for _, on_it in ipairs({ true, false }) do
        plugin:onKoboDrawPagePicture()
        Env.tick()
        local crop = Env.top()
        T.eq(crop.on_rect ~= nil, true, "the crop screen shows")
        crop:onCropPan(nil, { start_pos = { x = 80, y = 80 }, pos = { x = 320, y = 270 } })
        crop:onCropRelease(nil, {})
        Env.tick()
        Env.press(on_it and "Draw on it" or "Draw under it")
        Env.tick()
        T.falsy(Env.shown(crop), "the crop screen closed")
        local c = canvas()
        T.truthy(c and c.card, "a picture card opened")
        local images = 0
        for _, el in ipairs(c.note.elements) do
            if el.type == "image" then
                images = images + 1
                T.truthy(shared.store:file_path(c.note.id, el.fileId), "picture bytes stored")
                T.truthy(c.note.files[el.fileId], "picture in the files map")
            end
        end
        T.eq(images, on_it and 1 or 2)
        clean(c, "picture card")
        pan_and_check(c, MOVES, "scroll a picture card")
        c:on_button("close")
        Env.tick()
    end
    -- Cancel frees the copy and leaves.
    plugin:onKoboDrawPagePicture()
    Env.tick()
    local crop = Env.top()
    crop:onClose()
    T.falsy(Env.shown(crop))
    Env.check_errors()
end)

T.case("picture of this page from the menu over the book note copies the page", function()
    -- The reader shows a page with a black block on it.
    function reader:paintTo(bb, x, y)
        bb:paintRect(x, y, Env.Screen:getWidth(), Env.Screen:getHeight(), Env.Blitbuffer.COLOR_WHITE)
        bb:paintRect(x + 100, y + 500, 200, 150, Env.Blitbuffer.COLOR_BLACK)
    end
    Env.UIManager:show(reader)
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    T.truthy(c, "the book note opened over the reader")
    c:on_button("menu")
    local list = book_list(plugin)
    local item = list[#list]
    T.eq(item.text, "Picture of this page", "last in Notes in this book")
    item.callback()
    Env.tick()
    local crop = Env.top()
    T.truthy(crop.picture, "the crop screen shows")
    T.eq(crop.picture:getPixel(150, 550):getColorRGB32().r, 0, "the copy shows the page")
    crop:onClose()
    Env.tick()
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    Env.UIManager:close(reader)
    reader.paintTo = nil
    Env.check_errors()
end)

T.case("the book note keeps its book, cards and pictures after a reload", function()
    local note = assert(shared.store:load(card_note_id))
    T.truthy(note.book and note.book.title == "A Book", "book block kept")
    T.eq(#Cards.list(note), 3, "three cards")
    for id in pairs(note.files) do
        T.truthy(shared.store:file_path(note.id, id), "file " .. id)
    end
    -- Opening the note again keeps every picture file.
    plugin:open_card(note.id, Cards.list(note)[3].id)
    Env.tick()
    local c = canvas()
    T.truthy(c.card)
    for id in pairs(note.files) do
        T.truthy(shared.store:file_path(note.id, id), "file kept after opening " .. id)
    end
    c:on_button("close")
    Env.tick()
    Env.check_errors()
end)

T.case("Notes in this book names each card's place once", function()
    local items = drawings(plugin)
    T.eq(#items, #Cards.list(assert(shared.store:load(card_note_id))), "one entry per card")
    local placed = 0
    for _, item in ipairs(items) do
        T.falsy(item.text:match("^(.+) %(%1%)$"), "the place twice: " .. item.text)
        if item.text == "Ch. Chapter One, p. 12" then
            placed = placed + 1
        end
    end
    -- The Draw on it card of the page picture has no quote: its place is
    -- its title.
    T.truthy(placed > 0, "a card named by its place")
end)

T.case("in a PDF, Draw note on highlighted text selected again opens its card", function()
    local hl = reader.highlight
    local text = "Words over two lines of a PDF page."
    -- KOReader's word boxes of the selection, in page units.
    local boxes = { { x = 72 + 1 / 3, y = 300.1, w = 400 + 2 / 3, h = 12.7 }, { x = 72 + 1 / 3, y = 316.1, w = 120.25, h = 12.7 } }
    local function draw_note(x0, y0, x1, y1, pboxes)
        hl.selected_text = { pos0 = { x = x0, y = y0, page = 12 }, pos1 = { x = x1, y = y1, page = 12 }, text = text,
            pboxes = pboxes }
        hl._highlight_buttons["12_draw_note"](hl, nil).callback()
        Env.tick()
        Env.advance(2)
        local c = canvas()
        T.truthy(c and c.card, "a card screen opened")
        local id, n = c.card.id, #Cards.list(c.note)
        c:on_button("close")
        Env.tick()
        return id, n
    end
    local id, cards = draw_note(80, 305, 180, 320, boxes)
    local highlights = #reader.annotation.annotations
    local item = reader.annotation.annotations[highlights]
    T.eq(item.text, text)
    -- KOReader writes its settings with 14 digits and reads them back.
    for _, b in ipairs(item.pboxes) do
        for _, k in ipairs({ "x", "y", "w", "h" }) do
            b[k] = tonumber(tostring(b[k]))
        end
    end
    -- The same words, with the finger down and up a little elsewhere.
    local again = {}
    for i, b in ipairs(boxes) do
        again[i] = { x = b.x, y = b.y, w = b.w, h = b.h }
    end
    local id2, cards2 = draw_note(76, 303, 185, 322, again)
    T.eq(id2, id, "the same card opened")
    T.eq(cards2, cards, "no second card")
    T.eq(#reader.annotation.annotations, highlights, "no second highlight")
    -- Other words on the page make a card of their own.
    local id3, cards3 = draw_note(76, 303, 120, 308, { { x = 72 + 1 / 3, y = 300.1, w = 80, h = 12.7 } })
    T.truthy(id3 ~= id, "another card")
    T.eq(cards3, cards + 1)
    -- The highlight deleted in KOReader: the same words selected again
    -- still open their card, found by its own copy of the word boxes.
    for i, it in ipairs(reader.annotation.annotations) do
        if it == item then
            table.remove(reader.annotation.annotations, i)
            break
        end
    end
    local id4, cards4 = draw_note(78, 304, 182, 321, again)
    T.eq(id4, id, "the same card opened after its highlight was deleted")
    T.eq(cards4, cards + 1, "no new card")
    Env.check_errors()
end)

T.case("Draw note on a tapped highlight: in KOReader's dialog, keeps a typed note, opens its one card", function()
    local hl, list = reader.highlight, reader.annotation.annotations
    local index = #list + 1
    list[index] = { pos0 = { x = 30, y = 500, page = 12 }, pos1 = { x = 90, y = 500, page = 12 }, page = 12, pageno = 12,
        text = "highlighted before", note = "typed in KOReader", drawer = "lighten", datetime = "2026-12-09 10:00:00",
        pboxes = { { x = 30, y = 495, w = 60, h = 12 } } }
    local before = #Cards.list(assert(shared.store:load(card_note_id)))
    local function draw_note()
        hl:showHighlightDialog(index)
        local dialog = Env.top()
        T.eq(dialog.name, "edit_highlight_dialog")
        T.eq(dialog.buttons[1][2].text, "Note", "KOReader's own rows stay")
        T.eq(dialog.buttons[2][1].text, "Draw note")
        T.eq(#dialog.buttons, 3)
        T.eq(dialog.laid_out, 3, "laid out again with it")
        T.eq(dialog.layout, nil)
        Env.press_top("Draw note")
        Env.advance(2)
        local c = canvas()
        T.truthy(c and c.card, "the card screen")
        local id, n = c.card.id, #Cards.list(c.note)
        c:on_button("close")
        Env.tick()
        T.truthy(Env.top() ~= dialog, "the dialog closed")
        return id, n
    end
    local id, n = draw_note()
    T.eq(n, before + 1, "a new card")
    T.eq(list[index].note, "typed in KOReader", "the typed note stays")
    T.truthy(BookUI.is_marked(list[index]), "marked as having a drawing")
    T.eq(#list, index, "no second highlight")
    local id2, n2 = draw_note()
    T.eq(id2, id, "the same card")
    T.eq(n2, n, "not doubled")
    T.eq(list[index].note, "typed in KOReader")
    -- The button cannot be added: KOReader's own dialog shows, once.
    local add = plugin.add_draw_row
    plugin.add_draw_row = function() error("changed") end
    local open = #Env.UIManager._window_stack
    hl:showHighlightDialog(index)
    plugin.add_draw_row = add
    T.eq(#Env.UIManager._window_stack, open + 1, "one dialog")
    T.eq(#Env.top().buttons, 2)
    Env.UIManager:close(Env.top())
    Env.check_errors()
end)

T.case("Draw note reads the book note from its file once before the card screen does", function()
    local store = shared.store
    local loads = 0
    local load = store.load
    store.load = function(...)
        loads = loads + 1
        return load(...)
    end
    local ok, err = pcall(function()
        local hl = reader.highlight
        hl.selected_text = { pos0 = { x = 30, y = 600, page = 12 }, pos1 = { x = 300, y = 615, page = 12 },
            text = "A sentence of its own, read once.", pboxes = { { x = 30, y = 600, w = 270, h = 15 } } }
        hl._highlight_buttons["12_draw_note"](hl, nil).callback()
        Env.tick()
    end)
    store.load = load
    assert(ok, err)
    local c = canvas()
    T.truthy(c and c.card, "the card opened")
    T.eq(loads, 2, "once by Draw note, once by the canvas")
    T.falsy(c.note:can_undo(), "making the card is no undo step on its screen")
    c:on_button("close")
    Env.tick()
    Env.check_errors()
end)

-- The kind of the last update the panel model saw from index `from` on
-- that went out by `via`.
local function last_kind(m, from, via)
    local kind
    for i = from, #m.updates do
        if m.updates[i].via == via then
            kind = m.updates[i].kind
        end
    end
    return kind
end

T.case("a picture card refreshes in colour only where its picture shows", function()
    local Model = dofile(tests_dir .. "/panel_model.lua")
    local real_colour = Env.Screen.isColorEnabled
    Env.Screen.isColorEnabled = function() return true end
    for _, on_it in ipairs({ true, false }) do
        local before = {}
        for _, el in ipairs(assert(shared.store:load(card_note_id)).elements) do
            before[el.id] = true
        end
        plugin:onKoboDrawPagePicture()
        Env.tick()
        local crop = Env.top()
        crop:onCropPan(nil, { start_pos = { x = 80, y = 80 }, pos = { x = 320, y = 180 } })
        crop:onCropRelease(nil, {})
        Env.tick()
        Env.press(on_it and "Draw on it" or "Draw under it")
        Env.tick()
        local c = canvas()
        local m = Model.attach(Env, c)
        local ok, err = pcall(function()
            local top = c.card.layout.pane[2]
            local bottom = top
            if on_it then
                -- The new picture, at the top of the drawing pane.
                local pic
                for _, el in ipairs(c.note.elements) do
                    if el.type == "image" and not before[el.id] then
                        pic = el
                    end
                end
                local x, y, w, h = c:shown_view():box_to_screen_rect({ pic.x, pic.y, pic.x + pic.width,
                    pic.y + pic.height })
                T.truthy(y >= top - 1 and x < 100 and x + w > 500, "the picture is in the pane, as wide as it")
                bottom = y + h
                -- Ink across the picture.
                local from = #m.updates + 1
                local mid = math.floor(y + h / 2)
                Env.stroke({ 150, mid, 250, mid + 20, 350, mid })
                Env.advance(2)
                T.eq(last_kind(m, from, "clean"), "glrc16", "ink over the picture")
            end
            -- Black ink in the pane well below the picture: the plain clean
            -- refresh, though the header or the pane shows a picture.
            local y = math.floor(bottom + 60)
            T.truthy(y + 40 < c.sh, "room below the picture")
            local from = #m.updates + 1
            Env.stroke({ 150, y, 250, y + 30, 350, y })
            Env.advance(2)
            T.eq(last_kind(m, from, "clean"), "glr16", "ink away from the picture")
            clean(c, "after the ink")
            -- A pan ends with the picture of the header or the pane on
            -- screen: the colour flash of the Full setting.
            from = #m.updates + 1
            c:onTouch()
            for i = 1, 5 do
                Env.advance(0.06)
                c:onPan(nil, { relative = { x = 0, y = -4 * i } })
            end
            c:onPanRelease()
            Env.advance(1)
            T.eq(last_kind(m, from, "full"), "gcc16", "the pan ends in colour")
            T.eq(last_kind(m, from, "clean"), nil, "with the flash")
            clean(c, "after the pan")
            local v = m:collisions()
            T.eq(#v, 0, table.concat(v, "\n"))
        end)
        m:detach()
        c:on_button("close")
        Env.tick()
        if not ok then
            Env.Screen.isColorEnabled = real_colour
            error(err, 0)
        end
    end
    Env.Screen.isColorEnabled = real_colour
    Env.check_errors()
end)

T.case("an EPUB reader: xpointer stamps and going back", function()
    local epub_file = Env.data_dir .. "/Other.epub"
    io.open(epub_file, "wb"):close()
    local r2 = Env.new_reader{ file = epub_file, epub = true, title = "Other", md5 = "md5other" }
    Env.ReaderUI.instance = r2
    local p2 = KoboDraw:new{ ui = r2 }
    p2:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    local stamp = ref_elements(c.note)[1]
    T.truthy(stamp and Book.ref_of(stamp).xp, "the stamp has the xpointer")
    local sx, sy = c.view:to_screen(stamp.x + 3, stamp.y + 3)
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press("Go to p. 12")
    Env.advance(0.1)
    local last = r2.events[#r2.events]
    T.eq(last and last.name, "GotoXPointer")
    -- A selection in an EPUB.
    r2.highlight.selected_text = { pos0 = "/body/p[2]/text().0", pos1 = "/body/p[2]/text().20", text = "epub text",
        datetime = "2026-12-08 11:00:00" }
    r2.highlight._highlight_buttons["12_draw_note"](r2.highlight, nil).callback()
    Env.tick()
    c = canvas()
    T.truthy(c and c.card)
    c:on_button("close")
    Env.tick()
    -- The book note of a book that is not open: going back opens it.
    Env.ReaderUI.instance = nil
    local p3 = KoboDraw:new{}
    p3:open_note(c.note.id)
    Env.tick()
    c = canvas()
    stamp = ref_elements(c.note)[1]
    sx, sy = c.view:to_screen(stamp.x + 3, stamp.y + 3)
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press("Go to p. 12")
    Env.advance(0.1)
    T.eq(Env.ReaderUI.opened[#Env.ReaderUI.opened], epub_file, "the book was opened")
    Env.check_errors()
end)

T.case("an EPUB with its own page labels: stamps and cards show them, Go to goes by the xpointer", function()
    local epub_file = Env.data_dir .. "/Labelled.epub"
    io.open(epub_file, "wb"):close()
    local r = Env.new_reader{ file = epub_file, epub = true, title = "Labelled", md5 = "md5labels", page = 17 }
    r.page_labels = { [17] = "xii" }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    p:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    local stamp = ref_elements(c.note)[1]
    T.eq(stamp.text, "Ch. Chapter One, p. xii", "the stamp shows the book's label")
    T.eq(Book.ref_of(stamp).page, 17, "the page number is kept")
    local sx, sy = c.view:to_screen(stamp.x + 3, stamp.y + 3)
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press("Go to p. xii")
    Env.advance(0.1)
    T.eq(r.events[#r.events].name, "GotoXPointer", "going there uses the xpointer")
    -- A card from a selection on that page.
    r.highlight.selected_text = { pos0 = "/body/p[5]/text().0", pos1 = "/body/p[5]/text().9", text = "labelled",
        datetime = "2026-12-09 09:00:00" }
    r.highlight._highlight_buttons["12_draw_note"](r.highlight, nil).callback()
    Env.tick()
    c = canvas()
    T.truthy(c and c.card, "on the card screen")
    T.eq(Book.label(c.card.card.ref), "Ch. Chapter One, p. xii", "the card's place shows the label")
    local items = drawings(p)
    T.truthy(items[1].text:find("p. xii", 1, true), items[1].text)
    c:on_button("close")
    Env.tick()
    Env.check_errors()
end)

-- Taps the first page stamp of the open note and its Go to button.
local function go_to_stamp(label)
    local c = canvas()
    local stamp = ref_elements(c.note)[1]
    local sx, sy = c.view:to_screen(stamp.x + 3, stamp.y + 3)
    Env.advance(1)
    c:onTouch()
    c:onTap(nil, { pos = { x = sx, y = sy } })
    Env.tick()
    Env.press_top(label)
    Env.advance(0.1)
end

T.case("a moved book: Go to opens it at its new place, a gone one says so", function()
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    local old = Env.data_dir .. "/Old place.pdf"
    io.open(old, "wb"):close()
    local r = Env.new_reader{ file = old, title = "Moved", md5 = "md5moved", page = 5 }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    p:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    Env.stroke({ 150, 300, 200, 320, 260, 330 })
    local id = c.note.id
    c:on_button("close")
    Env.tick()
    -- The file moves and is opened from its new place.
    local new = Env.data_dir .. "/New place.pdf"
    assert(os.rename(old, new))
    r = Env.new_reader{ file = new, title = "Moved", md5 = "md5moved", page = 9 }
    Env.ReaderUI.instance = r
    p = KoboDraw:new{ ui = r }
    p:onKoboDrawBookNote()
    Env.tick()
    c = canvas()
    T.eq(c.note.id, id, "the same note")
    T.eq(c.note.book.file, new, "which knows the new place")
    c:on_button("close")
    Env.tick()
    -- With the book closed, the note opens from the notes list; its stamp
    -- still names the old place.
    Env.ReaderUI.instance = nil
    KoboDraw:new{}:open_note(id)
    Env.tick()
    T.eq(Book.ref_of(ref_elements(canvas().note)[1]).file, old)
    local opened = #Env.ReaderUI.opened
    go_to_stamp("Go to p. 5")
    T.falsy(canvas(), "the note closed")
    T.eq(#Env.ReaderUI.opened, opened + 1, "a book was opened")
    T.eq(Env.ReaderUI.opened[opened + 1], new, "at its new place")
    T.falsy(Env.top() and Env.top().kind == "info", "no message")
    -- Gone from the new place too.
    os.remove(new)
    KoboDraw:new{}:open_note(id)
    Env.tick()
    go_to_stamp("Go to p. 5")
    T.eq(#Env.ReaderUI.opened, opened + 1, "nothing was opened")
    local top = Env.top()
    T.truthy(top and top.kind == "info" and top.text:find("not on the tablet", 1, true), "a message says so")
    Env.UIManager:close(top)
    Env.check_errors()
end)

T.case("a book without a usable web link is a book as before: its note opens, is saved, and names no link", function()
    local cases = { false, "a string", {}, { identifiers = "" }, { identifiers = 7 }, { identifiers = { "https://ex.org" } },
        { identifiers = "ISBN:9780441172696\nurn:uuid:12" }, { identifiers = "someapp:https://" },
        { identifiers = "https://ex.org/" .. ("x"):rep(3000) } }
    for i, stored in ipairs(cases) do
        local f = Env.data_dir .. "/Plain " .. i .. ".pdf"
        io.open(f, "wb"):close()
        local r = Env.new_reader{ file = f, title = "Plain " .. i, md5 = "md5plain" .. i, stored_props = stored }
        if not stored then
            -- KOReader stored nothing at all.
            local read = r.doc_settings.readSetting
            r.doc_settings.readSetting = function(s, k) if k ~= "doc_props" then return read(s, k) end end
        end
        Env.ReaderUI.instance = r
        local p = KoboDraw:new{ ui = r }
        T.same(p:open_book(), { title = "Plain " .. i, authors = { "Some One" }, file = f, id = "md5plain" .. i }, "case " .. i)
        local id = p:book_note_id(p:open_book())
        T.truthy(id, "case " .. i .. ": its note")
        T.same(p.shared.store:load(id, p:open_book()).book, p:open_book(), "case " .. i .. ": as before in the file")
    end
    Env.ReaderUI.instance = nil
    Env.check_errors()
end)

T.case("a title of only white space: the note is named after the file", function()
    local f = Env.data_dir .. "/No title here.pdf"
    io.open(f, "wb"):close()
    local r = Env.new_reader{ file = f, title = " \n ", md5 = "md5blank" }
    Env.ReaderUI.instance = r
    local p = KoboDraw:new{ ui = r }
    T.eq(p:open_book().title, "No title here")
    p:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    T.eq(c.note.name, "No title here")
    c:on_button("close")
    Env.tick()
    Env.ReaderUI.instance = nil
    Env.check_errors()
end)

T.case("a title changed in KOReader while the book is open is the one Draw uses", function()
    local title = reader.doc_props.title
    T.eq(plugin:open_book().title, title)
    -- Book information, edit the title: KOReader changes doc_props.
    reader.doc_props.title = "A Book, Revised"
    T.eq(plugin:open_book().title, "A Book, Revised")
    Env.ReaderUI.instance = reader
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    T.eq(c.note.book.title, "A Book, Revised", "the note's book block follows")
    -- Somewhere empty, away from the cards, so the stroke gets a stamp.
    c.view.x, c.view.y = -5000, -5000
    c:gesture_end()
    local before = #ref_elements(c.note)
    Env.stroke({ 150, 500, 200, 520, 260, 530 })
    local stamps = ref_elements(c.note)
    T.eq(#stamps, before + 1, "a stamp")
    T.eq(Book.ref_of(stamps[#stamps]).title, "A Book, Revised", "and the place a stamp keeps")
    c:on_button("close")
    Env.tick()
    reader.doc_props.title = title
    Env.check_errors()
end)

T.case("a book note that cannot be read: said, never replaced by a second note, no highlight saved", function()
    local f = Env.data_dir .. "/Broken book.pdf"
    io.open(f, "wb"):close()
    local r = Env.new_reader{ file = f, title = "Broken book", md5 = "md5broken" }
    Env.ReaderUI.instance = r
    local last = shared.settings:get("last_note")
    local p = KoboDraw:new{ ui = r }
    p:onKoboDrawBookNote()
    Env.tick()
    local c = canvas()
    local id = c.note.id
    c:on_button("close")
    Env.tick()
    local store = shared.store
    local data = '{"type":"excalidraw","elements":[{"id":"cut'
    local fh = assert(io.open(store:path(id), "wb"))
    fh:write(data)
    fh:close()
    local function count()
        local notes, broken = store:list()
        return #notes + #broken
    end
    local before = count()
    local function said(label)
        local top = Env.top()
        T.truthy(top and top.text and top.text:find("cannot be read", 1, true), label .. ": said why")
        while Env.top() do
            Env.UIManager:close(Env.top())
        end
        Env.tick()
    end
    -- The free sheet.
    p:onKoboDrawBookNote()
    Env.tick()
    T.falsy(canvas(), "no note opened")
    said("Free sheet")
    -- Draw note on a selection.
    local hl = r.highlight
    hl.selected_text = { pos0 = { x = 1, y = 2, page = 3 }, pos1 = { x = 50, y = 2, page = 3 }, text = "Some words" }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.tick()
    T.falsy(canvas(), "no card opened")
    said("Draw note")
    T.eq(#r.annotation.annotations, 0, "no highlight saved for a card that cannot be made")
    -- Notes in this book says it too, after the sheet.
    local items = book_list(p)
    T.truthy(items[2].text:find("cannot be read", 1, true), items[2].text)
    T.eq(count(), before, "no second note of the book")
    local back = assert(io.open(store:path(id), "rb"))
    T.eq(back:read("*a"), data, "the file is left as it was")
    back:close()
    store:delete(id)
    shared.settings:set("last_note", last)
    Env.ReaderUI.instance = nil
    Env.check_errors()
end)

T.case("the file manager's instance: no book, the Draw menu and actions", function()
    if canvas() then
        canvas():onClose()
        Env.tick()
    end
    local fm = { menu = { registerToMainMenu = function() end, onShowMenu = function() end } }
    local p = KoboDraw:new{ ui = fm }
    T.falsy(p:open_book())
    T.eq(p:onKoboDrawBookNote(), false)
    T.eq(p:onKoboDrawPagePicture(), false)
    local texts = {}
    for _, it in ipairs(p:draw_menu()) do texts[#texts + 1] = it.text end
    T.falsy(table.concat(texts, "|"):find("this book", 1, true), "no book entries")
    T.falsy(table.concat(texts, "|"):find("this page", 1, true), "no book entries")
    -- The last note is the book's: Open last note opens the book in the
    -- reader, whose own instance opens the book canvas.
    local last = shared.store:load(shared.settings:get("last_note"))
    T.truthy(last and last.book, "the last note is the book's")
    local opened = #Env.ReaderUI.opened
    p:onKoboDrawOpen()
    Env.tick()
    T.eq(#Env.ReaderUI.opened, opened + 1, "the book opened")
    T.eq(Env.ReaderUI.opened[#Env.ReaderUI.opened], last.book.file)
    Env.ReaderUI.instance = nil
    -- An ordinary note opens as itself.
    local plain = assert(shared.store:create(os.time()))
    shared.settings:set("last_note", plain.id)
    p:onKoboDrawOpen()
    Env.tick()
    local c = canvas()
    T.truthy(c, "the last note opened")
    T.eq(c.note.id, plain.id)
    c:on_button("close")
    Env.tick()
    -- Closing a note from the file manager shows the Draw dialog.
    T.eq(Env.top().title, "Draw")
    Env.press("Close")
    Env.check_errors()
end)

os.exit(T.report() and 0 or 1)
