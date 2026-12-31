--[[
One note per book (the book canvas: canvas_column.lua with the free sheet,
page_notes.lua open_sheet, the notes list's one line per book) in the real
KOReader reader: run by tests/real/run.sh like column.lua (drive.lua has
the input and the helpers), on Alice.pdf and on the EPUB make_epub.lua
writes, in a KOReader home of its own. Screenshots go to
$KOBODRAW_REAL_OUT, named b-<book>-*.

The book gets its own note (drawings above y 0 and cards) and notes of
pages 2 and 3, as before this change. Then: opening at a page with and
without a sheet of 300 strokes and 5 cards (timed), every way in (Draw
on this page, the free sheet, Sheet on the side bar, the page
buttons, Draw note on selected text, the notes list), writing in the
sheet and on a page landing in the right files, the notes list's one
line for the book, and Delete of the book's line moving exactly its
note and its page notes to Recently deleted, KOReader's highlights
untouched. Last, the reader closes and the notes list of the file manager
opens the book and its canvas (the hand-over to the reader's plugin
instance).
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait, contact = D.note, D.shot, D.wait, D.contact
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

local function cur_ui()
    return require("apps/reader/readerui").instance
end

-- The topmost widget on the window stack that `test` accepts, or nil.
local function top_widget(test)
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local w = stack[i].widget
        if test(w) then
            return w
        end
    end
    return nil
end

local function notes_menu()
    return top_widget(function(w) return w.item_table ~= nil and w.title == "Notes" end)
end

local function confirm_box()
    return top_widget(function(w) return w.ok_callback ~= nil and w.text ~= nil end)
end

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local plugin = ui.kobodraw
    local epub = ui.rolling ~= nil
    local tag = epub and "epub" or "pdf"
    local function bshot(name) return shot("b-" .. tag .. "-" .. name) end
    local Canvas = require("kobodraw.canvas_widget")
    local Cards = require("kobodraw.cards")
    local Ink = require("kobodraw.ink")
    local BookUI = require("kobodraw.book_ui")
    local X = require("kobodraw.excalidraw")
    local store, settings = plugin.shared.store, plugin.shared.settings
    settings:set("page_notes", "column")
    local book = plugin:open_book()
    local P = 5

    local function go(n)
        cur_ui():handleEvent(Event:new("GotoPage", n))
        wait(0.8)
    end

    local function close(c)
        c:onClose()
        wait(1.2)
    end

    -- A wavy stroke of 30 points from (x, y), in note units.
    local function wave(id, x, y, seed)
        local xs, ys, ps = {}, {}, {}
        for i = 1, 30 do
            xs[i], ys[i], ps[i] = x + i * 6, y + math.sin(i / 3 + seed) * 12, 0.5
        end
        return X.freedraw(id, "#1e1e1e", 3, xs, ys, ps, seed, 1)
    end

    -- The book's own note with `strokes` waves above y 0 and `cards`
    -- cards, made as the free sheet and Draw note make them.
    local function make_sheet(strokes, cards)
        local id = assert(plugin:book_note_id(book))
        local n = assert(store:load(id))
        local els = {}
        for i = 1, strokes do
            local row, col = math.floor((i - 1) / 3), (i - 1) % 3
            els[#els + 1] = wave("w" .. i, 20 + col * 200, -60 - row * 30, i)
        end
        n:apply(Ink.change({}, els))
        assert(store:save(n))
        for i = 1, cards do
            plugin:add_card(n, Cards.list(n), { quote = "Quote number " .. i .. " from the book, as Draw note keeps it.",
                ref = BookUI.page_ref(ui, book, 2) })
        end
        return n.id
    end

    -- A pen stroke in screen pixels.
    local function pen(x1, y1, x2, y2)
        contact(TOOL_PEN, 1, x1, y1, x2, y2, 12)
        wait(1)
    end

    local own

    T.case(tag .. ": opening at a page costs the same with a sheet of 300 strokes and 5 cards as without", function()
        T.eq(store:find_book(book), nil, "no note of the book yet")
        go(P)
        local c, without = D.time_open(plugin, "page " .. P .. ", no note of the book")
        T.eq(c.column.sheet, nil)
        close(c)
        go(1)
        local c1, without1 = D.time_open(plugin, "page 1, no note of the book")
        close(c1)
        own = make_sheet(300, 5)
        go(P)
        local c2, with = D.time_open(plugin, "page " .. P .. ", sheet of 300 strokes and 5 cards")
        T.eq(c2.column.sheet, nil, "the sheet is not read at page " .. P)
        close(c2)
        go(1)
        local c3, with1 = D.time_open(plugin, "page 1, sheet of 300 strokes and 5 cards")
        note("page 1 with the sheet in view:", c3.column.held[0] ~= nil)
        close(c3)
        note(string.format("open at page %d: %.1f ms without, %.1f ms with; page 1: %.1f without, %.1f with",
            P, without, with, without1, with1))
        T.truthy(with < without * 1.5 + 20, "no slower at page " .. P)
    end)

    T.case(tag .. ": the free sheet opens the book canvas at the sheet, the cards and ink in it", function()
        go(3)
        local t0 = require("ui/time").monotonic()
        plugin:onKoboDrawBookNote()
        UIManager:forceRePaint()
        note(string.format("Free sheet, sheet of 300 strokes and 5 cards: %.1f ms",
            require("ui/time").to_ms(require("ui/time").monotonic() - t0)))
        wait(1.5)
        local c = Canvas.current()
        T.truthy(c and c.column, "the book canvas")
        T.eq(c.column.active, 0)
        T.eq(c.note.id, own)
        T.eq(#Cards.list(c.note), 5)
        T.near(c.view.scale, 1, 1e-6, "the sheet at its ordinary size")
        bshot("sheet-top")
        -- Show the end of the sheet and page 1 under it, zoomed out to
        -- half the size.
        local L = c.column.layout
        local cv = c:column_view()
        local e = c.column.held[0]
        local s2 = cv.scale / 2
        c.view:set(require("kobodraw.page_column").note_view(
            require("kobodraw.geometry").Viewport.new(0, L:top(1) - 0.6 * SH / s2, s2), c:entry_origin(e), e.k))
        c:gesture_end()
        wait(3)
        T.eq(c:middle_page(), 0)
        bshot("sheet-above-page-1")
        -- The pen above page 1 writes into the sheet, on page 1 into
        -- page 1's note.
        local before = #c.note.elements
        local y1 = (L:top(1) - c:column_view().y) * c:column_view().scale
        note("page 1's top on screen at", math.floor(y1))
        pen(SW / 2, y1 - 120, SW / 2 + 200, y1 - 100)
        T.eq(c.column.active, 0, "the sheet")
        pen(SW / 2, y1 + 200, SW / 2 + 200, y1 + 220)
        T.eq(c.column.active, 1, "page 1")
        wait(3)
        close(c)
        -- The stroke and the page stamp of this session (opened with
        -- the free sheet, as the book's note always had).
        local saved = store:load(own)
        T.eq(#saved.elements, before + 2, "the stroke and its page stamp in the book's note")
        -- The stamp lies above its stroke, on the hub too: the hub holds
        -- the stroke from the moment the pen goes down.
        T.truthy(require("kobodraw.book").ref_of(saved.elements[#saved.elements]), "a page stamp")
        T.eq(saved.elements[#saved.elements - 1].type, "freedraw", "its stroke under it")
        local p1 = store:find_page(book, 1, require("kobodraw.flowing_page").layout(ui.document))
        T.truthy(p1, "page 1's note")
        T.eq(#store:load(p1).elements, 1, "one stroke in page 1's note")
    end)

    T.case(tag .. ": a page with ink and a highlight; Sheet jumps to the sheet and back", function()
        go(2)
        -- A highlight made in the reader on page 2.
        local hl = cur_ui().highlight
        local doc = cur_ui().document
        local sel
        if epub then
            local m = doc:getPageMargins()
            sel = doc:getTextFromPositions({ x = m.left + 10, y = m.top + 60 }, { x = m.left + 400, y = m.top + 60 }, true)
        else
            local st = cur_ui().view.state
            local lines = doc:getPageTextBoxes(2) or {}
            local l = lines[3] or lines[1]
            sel = doc:getTextFromPositions({ x = l.x0 + 2, y = (l.y0 + l.y1) / 2, page = 2, zoom = st.zoom, rotation = 0 },
                { x = l.x0 + (l.x1 - l.x0) * 0.6, y = (l.y0 + l.y1) / 2, page = 2, zoom = st.zoom, rotation = 0 })
        end
        hl.selected_text = { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = sel.pboxes, sboxes = sel.sboxes,
            drawer = "lighten", color = "yellow" }
        hl:saveHighlight()
        hl:clear()
        wait(0.5)
        plugin:onKoboDrawPageNotes()
        wait(2)
        local c = Canvas.current()
        T.eq(c.note.page.n, 2)
        local hls = 0
        for _, el in ipairs(c.note.elements) do
            if require("kobodraw.highlights").is(el) then hls = hls + 1 end
        end
        T.truthy(hls > 0, "the highlight shows on page 2")
        -- The whole width of the page on the screen, its top at the top.
        c.view.x, c.view.y = 0, 0
        c:gesture_end()
        wait(2)
        local sx, sy = c.view:to_screen(c.note.page.w * 0.3, c.note.page.h * 0.5)
        pen(sx, sy, sx + 250, sy + 40)
        T.eq(c.note.page.n, 2)
        wait(2)
        bshot("page-ink-highlight")
        local before = c:column_view()
        c:on_button("side")
        wait(1)
        local r = c.toolbar:side_cell_rect("sheet")
        T.truthy(r, "Sheet on the side bar")
        bshot("side-bar")
        local x, y = r[1] + r[3] / 2, r[2] + r[4] / 2
        local t0 = require("ui/time").monotonic()
        contact(TOOL_FINGER, 0, x, y, x, y, 1)
        UIManager:forceRePaint()
        note(string.format("Sheet from page 2 to the sheet: %.1f ms", require("ui/time").to_ms(require("ui/time").monotonic() - t0)))
        wait(1.5)
        T.eq(c:middle_page(), 0, "at the sheet")
        T.eq(c.column.active, 0)
        bshot("sheet-by-button")
        contact(TOOL_FINGER, 0, x, y, x, y, 1)
        wait(1.5)
        T.eq(c:middle_page(), 2, "back on page 2")
        local after = c:column_view()
        T.near(after.scale, before.scale, 1e-9)
        T.near(after.y - c.column.layout:top(2), before.y - 0, 1)
        c:on_button("side")
        close(c)
    end)

    T.case(tag .. ": Draw note on selected text: the card in the sheet, its card screen in the book canvas", function()
        go(3)
        local hl = cur_ui().highlight
        local doc = cur_ui().document
        local sel
        if epub then
            local m = doc:getPageMargins()
            sel = doc:getTextFromPositions({ x = m.left + 10, y = m.top + 120 }, { x = m.left + 300, y = m.top + 120 }, true)
        else
            local st = cur_ui().view.state
            local lines = doc:getPageTextBoxes(3) or {}
            local l = lines[2] or lines[1]
            sel = doc:getTextFromPositions({ x = l.x0 + 2, y = (l.y0 + l.y1) / 2, page = 3, zoom = st.zoom, rotation = 0 },
                { x = l.x0 + (l.x1 - l.x0) * 0.5, y = (l.y0 + l.y1) / 2, page = 3, zoom = st.zoom, rotation = 0 })
        end
        hl.selected_text = { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = sel.pboxes, sboxes = sel.sboxes }
        plugin:draw_note{ hl = hl }
        wait(2)
        local c = Canvas.current()
        T.truthy(c and c.column and c.card, "the card screen in the book canvas")
        T.eq(c.note.id, own)
        T.eq(#Cards.list(c.note), 6)
        bshot("card-screen")
        c:leave_card(true)
        wait(1.5)
        T.eq(c.column.active, 0)
        T.eq(#Cards.list(c.note), 6, "the new card shows in the sheet at once")
        close(c)
    end)

    T.case(tag .. ": Draw note in KOReader's dialog of a tapped highlight: a card, the typed note stays, the same card again", function()
        go(3)
        local r = cur_ui()
        local hl, list = r.highlight, r.annotation.annotations
        local index
        for i, a in ipairs(list) do
            if a.kobodraw_drawing then index = i end
        end
        T.truthy(index, "the highlight of the case before")
        local item = list[index]
        -- As if made by hand: no drawing yet, a typed note.
        local n = store:load(own)
        local cards = #Cards.list(n)
        local id = Cards.find_link(Cards.list(n), require("kobodraw.book_ui").item_link(r, item)).id
        item.note, item.kobodraw_drawing = "typed in KOReader", nil
        local function draw_note(file)
            hl:showHighlightDialog(index)
            wait(1)
            local dialog = UIManager:getTopmostVisibleWidget()
            T.eq(dialog.name, "edit_highlight_dialog")
            T.truthy(D.find_button(dialog, "Note"), "KOReader's own button")
            local b = D.find_button(dialog, "Draw note")
            T.truthy(b and b.dimen, "no Draw note button on the screen")
            if file then bshot(file) end
            local x, y = b.dimen.x + b.dimen.w / 2, b.dimen.y + b.dimen.h / 2
            contact(TOOL_FINGER, 0, x, y, x, y, 1)
            wait(2)
            local c = Canvas.current()
            T.truthy(c and c.card, "the card screen")
            local out, count = c.card.id, #Cards.list(c.note)
            close(c)
            return out, count
        end
        local got, count = draw_note("tapped-highlight")
        T.eq(got, id, "the card it has")
        T.eq(count, cards, "not doubled")
        T.eq(item.note, "typed in KOReader")
        T.eq(item.kobodraw_drawing, true)
        T.eq(#list, #r.annotation.annotations)
        -- Another highlight, without a card.
        local one = require("util").tableDeepCopy(item)
        one.kobodraw_drawing, one.datetime = nil, "2026-01-01 00:00:00"
        if epub then
            local m = r.document:getPageMargins()
            local sel = r.document:getTextFromPositions({ x = m.left + 10, y = m.top + 260 }, { x = m.left + 200, y = m.top + 260 }, true)
            one.pos0, one.pos1, one.page, one.text = sel.pos0, sel.pos1, sel.pos0, sel.text
        else
            one.pos0.y, one.pos1.y = one.pos0.y + 60, one.pos1.y + 60
            for _, b in ipairs(one.pboxes) do b.y = b.y + 60 end
        end
        index = r.annotation:addItem(one)
        got, count = draw_note()
        T.truthy(got ~= id, "a card of its own")
        T.eq(count, cards + 1)
        T.eq(one.note, "typed in KOReader", "the typed note stays")
        T.eq(one.kobodraw_drawing, true)
        T.eq(draw_note(), got, "the same card again")
    end)

    T.case(tag .. ": the notes list has one line for the book; it opens the book canvas", function()
        plugin:show_browser()
        wait(1)
        local menu = notes_menu()
        T.truthy(menu, "the notes list")
        local lines, item = {}, nil
        for _, it in ipairs(menu.item_table) do
            lines[#lines + 1] = it.text
            if it.book then item = it end
        end
        note("lines:", table.concat(lines, " | "))
        T.truthy(item, "a line for the book")
        T.eq(item.note_id, own)
        for _, t in ipairs(lines) do
            T.falsy(t:find(" p%. %d+$"), "no page note line: " .. t)
        end
        bshot("notes-list")
        menu:onMenuSelect(item)
        wait(2)
        local c = Canvas.current()
        T.truthy(c and c.column, "the book canvas")
        T.eq(c and c.column.active, 0)
        if c then close(c) end
    end)

    T.case(tag .. ": Delete of the book's line deletes its note and its page notes, exactly", function()
        -- Pages 1 and 2 were written on; the pages with highlights only
        -- (highlight_pages.lua) have notes too, empty, not counted.
        local pages, written = store:book_page_ids(book)
        T.eq(written, 2, "pages 1 and 2 have notes")
        T.truthy(#pages >= 2)
        local others = 0
        for _, s in ipairs(store:list()) do
            if not (s.book and (s.id == own or s.page)) then others = others + 1 end
        end
        local highlights = #cur_ui().annotation.annotations
        plugin:show_browser()
        wait(1)
        local menu = notes_menu()
        local item
        for _, it in ipairs(menu.item_table) do
            if it.book then item = it end
        end
        menu:onMenuHold(item)
        wait(0.5)
        local dialog = top_widget(function(w) return w.buttons ~= nil and w.title == item.text end)
        T.truthy(dialog, "the actions")
        local delete
        for _, row in ipairs(dialog.buttons) do
            for _, b in ipairs(row) do
                if b.text == "Delete" then delete = b end
            end
        end
        delete.callback()
        wait(0.8)
        local q = confirm_box()
        T.truthy(q, "the question")
        note("question:", q.text)
        T.truthy(q.text:find("the notes of " .. written .. " pages", 1, true), q.text)
        bshot("delete-confirm")
        T.truthy(store:exists(own), "nothing deleted before the answer")
        UIManager:close(q)
        q.ok_callback()
        wait(1)
        T.eq(#store:book_page_ids(book), 0, "every page note of the book")
        T.falsy(store:exists(own), "and the book's note")
        local left = 0
        for _, s in ipairs(store:list()) do
            if not (s.book and (s.id == own or s.page)) then left = left + 1 end
        end
        T.eq(left, others, "the other notes stay")
        T.eq(#cur_ui().annotation.annotations, highlights, "KOReader's highlights untouched")
        -- The book is one line in Recently deleted, with everything of it.
        menu = notes_menu()
        for _, it in ipairs(menu.item_table) do
            if it.text:find("Recently deleted", 1, true) then item = it end
        end
        item.callback()
        wait(1)
        local list = top_widget(function(w) return w.title == "Recently deleted" end)
        T.truthy(list, "the list of Recently deleted")
        bshot("recently-deleted")
        note("deleted:", list.item_table[2].text, list.item_table[2].mandatory)
        T.truthy(list.item_table[2].text:find("the notes of " .. written .. " pages", 1, true))
        T.eq(#store.deleted:lines()[1].ids, #pages + 1, "its note and every page note")
        UIManager:close(list)
        wait(0.5)
        UIManager:close(notes_menu())
        wait(0.5)
    end)

    if epub then
        T.case("epub: in scroll mode the old action opens the sheet above the pages, and closing it leaves the reader where it is", function()
            cur_ui():handleEvent(Event:new("SetViewMode", "scroll"))
            wait(2)
            cur_ui().rolling:_gotoPos(20000)
            wait(0.5)
            plugin:onKoboDrawBookNote()
            wait(1.5)
            local c = Canvas.current()
            T.truthy(c and c.column, "no column")
            T.eq(c and c:shown_page(), 0)
            if c then close(c) end
            T.eq(cur_ui().document:getCurrentPos(), 20000)
            cur_ui():handleEvent(Event:new("SetViewMode", "page"))
            wait(2)
        end)

        T.case("epub: with two pages side by side Draw on this page offers the free sheet, which opens alone, as the old action does", function()
            local id = assert(plugin:book_note_id(book))
            cur_ui():handleEvent(Event:new("SetVisiblePages", 2))
            wait(2)
            D.clear_popups(cur_ui())
            plugin:onKoboDrawPageNotes()
            wait(1)
            T.falsy(Canvas.current(), "no canvas beside a page")
            local dialog = top_widget(function(w) return w.buttons ~= nil and w.title ~= nil end)
            note("asked:", dialog and dialog.title)
            local sheet
            for _, row in ipairs(dialog and dialog.buttons or {}) do
                for _, b in ipairs(row) do
                    if b.text == "Free sheet" then sheet = b end
                end
            end
            T.truthy(sheet, "a Free sheet button")
            if sheet then sheet.callback() end
            wait(1.5)
            local c = Canvas.current()
            T.truthy(c and not c.column, "the sheet alone, as an ordinary note")
            T.eq(c and c.note.id, id)
            if c then close(c) end
            -- A gesture bound to the old action before.
            plugin:onKoboDrawBookNote()
            wait(1.5)
            c = Canvas.current()
            T.truthy(c and not c.column, "the old action: the sheet alone")
            T.eq(c and c.note.id, id)
            if c then close(c) end
            cur_ui():handleEvent(Event:new("SetVisiblePages", 1))
            wait(2)
            D.clear_popups(cur_ui())
            store:delete(id)
        end)
    end

    T.case(tag .. ": nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

-- Last: the reader closes; the file manager's notes list opens the book
-- and, in the reader's plugin instance, its canvas at the sheet.
local function last(ui)
    local store
    T.case("from the file manager: the book's line opens the book, then the book canvas", function()
        local plugin = ui.kobodraw
        store = plugin.shared.store
        local book = plugin:open_book()
        local id = assert(plugin:book_note_id(book))
        -- KOReader's Home: the reader closes, the file manager shows.
        ui:onHome()
        wait(2)
        local fm = require("apps/filemanager/filemanager").instance
        T.truthy(fm and fm.kobodraw, "the file manager's plugin instance")
        T.falsy(cur_ui(), "no reader")
        fm.kobodraw:show_browser()
        wait(1)
        local menu = notes_menu()
        local item
        for _, it in ipairs(menu.item_table) do
            if it.note_id == id then item = it end
        end
        T.truthy(item, "the book's line")
        menu:onMenuSelect(item)
        for _ = 1, 40 do
            wait(0.5)
            if require("kobodraw.canvas_widget").current() then break end
        end
        local c = require("kobodraw.canvas_widget").current()
        T.truthy(cur_ui() and cur_ui().document, "the book opened in the reader")
        T.truthy(c and c.column, "the book canvas")
        T.eq(c and c.column.active, 0, "at the sheet")
        T.truthy(c and c.pages.plugin == cur_ui().kobodraw, "opened by the reader's own instance")
        D.shot("b-from-file-manager")
        if c then
            c:onClose()
            wait(1)
        end
        store:delete(id)
    end)
end

D.run("book.lua", 1, main, last)
