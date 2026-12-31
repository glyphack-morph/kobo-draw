--[[
Smoke test of one note per book (the book canvas): the column of pages
(canvas_column.lua) with the book's own note above page 1 as a free
sheet, its ways in, the notes list's one line per book and Delete of the
whole note of a book. The real main.lua and canvas_widget.lua over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua (a PDF of 10 pages of 300 by 420 points).

The canvas opens on page 3 at the reader's zoom, canvas on the right
(smoke_page_column.lua): scale 0.75, the page's left edge at screen x
-250. The sheet is 1 / 0.75 column units per note unit, so at that zoom
its note shows at zoom 1 (one note unit a pixel).
Run on its own:

  luajit tests/smoke_book_canvas.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_book_canvas.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local Event = require("ui/event")
local Ink = require("kobodraw.ink")
local Paper = require("kobodraw.paper")
local Places = require("kobodraw.places")
local NotesBrowser = require("kobodraw.notes_browser")
local PageReader = dofile(tests_dir .. "/page_reader.lua")
local X = require("kobodraw.excalidraw")

local close, key = PageReader.close, PageReader.key

local book_file = Env.data_dir .. "/Mechanics.pdf"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Mechanics" })
Env.ReaderUI.instance = reader
local plugin = KoboDraw:new{ ui = reader }
reader.kobodraw = plugin
local store, settings = plugin.shared.store, plugin.shared.settings
local book = plugin:open_book()

-- Every note read from disk, by id.
local loads = {}
local real_load = store.load
function store:load(id, ...)
    loads[id] = (loads[id] or 0) + 1
    return real_load(self, id, ...)
end

local function open(n)
    reader:handleEvent(Event:new("GotoPage", n))
    reader.view.state.page = n
    plugin:onKoboDrawPageNotes()
    Env.tick()
    return Canvas.current()
end

local function pan(c, dx, dy, steps)
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
    Env.advance(1)
end

local function stroke_el(id, x, y)
    return X.freedraw(id, "#1e1e1e", 2, { x, x + 40, x + 80 }, { y, y + 10, y }, { 0.5, 0.5, 0.5 }, 1, 1)
end

-- The book's own note: a drawing above y 0 and one card, as the free
-- sheet and Draw note make them.
local function make_book_note()
    local note = assert(store:create_book(os.time(), book))
    note:apply(Ink.change({}, { stroke_el("free1", 20, -200) }))
    plugin:add_card(note, Cards.list(note), { quote = "A quoted sentence.",
        ref = { file = book.file, id = book.id, title = book.title, page = 2, chapter = "One" } })
    assert(store:save(note))
    return note
end

-- A page note of page n with one stroke.
local function make_page_note(n)
    local note = assert(store:new_page(os.time(), book, { n = n, w = 600, h = 840, of = 10 }))
    note:apply(Ink.change({}, { stroke_el("p" .. n, 100, 100) }))
    assert(store:save(note))
    return note
end

local function side_ids(c)
    local ids = {}
    for i, cell in ipairs(c.toolbar.side_cells) do
        ids[i] = cell.def.id
    end
    return table.concat(ids, ",")
end

local own, p2, p5

T.case("opening at a page with a book note reads neither the sheet nor the notes folder for it", function()
    own = make_book_note()
    p2, p5 = make_page_note(2), make_page_note(5)
    -- The index is up to date, as after any earlier listing.
    store:list()
    loads = {}
    local c = open(3)
    T.truthy(c and c.column, "the book canvas")
    T.eq(c.note.page.n, 3)
    T.eq(c.column.sheet, nil, "the sheet's place is not worked out")
    T.eq(loads[own.id], nil, "the book's note is not read")
    T.falsy(c.column.held[0])
    close(c)
end)

T.case("the free sheet opens the book canvas at the top of the sheet, at its ordinary size", function()
    loads = {}
    reader.view.state.page = 3
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.column, "the book canvas")
    T.eq(c.column.active, 0, "the sheet is the active note")
    T.eq(c.note.id, own.id)
    T.eq(loads[own.id], 1, "the book's note read once")
    T.near(c.view.scale, 1, 1e-9, "one note unit a pixel at the opening zoom")
    T.near(c:start_scale(), 1, 1e-9, "zoom reset gives the same size")
    local place = c.column.sheet
    T.near(select(2, c.view:to_screen(0, place.oy)), 0, 1e-6, "the sheet's top at the top of the screen")
    T.near((c.view:to_screen(0, 0)), 0, 1e-6, "its left edge at the left of the screen, as an ordinary note")
    -- The drawing and the card header show.
    local sx, sy = c.view:to_screen(60, -195)
    T.truthy(PageReader.ink_at(c, math.floor(sx), math.floor(sy)), "the drawing above y 0")
    T.eq(#Cards.list(c.note), 1, "the card is there")
    -- The sheet never overlaps page 1.
    local L = c.column.layout
    T.truthy(L:top(0) + L:height(0) + L.gap <= L:top(1) + 1e-9)
    local card = Cards.list(c.note)[1]
    T.truthy(L:top(0) + c.column.held[0].k * (card.bottom - place.oy) <= L:top(1), "the card above page 1")
    -- The Book button and Sheet are there; Rename and Delete too.
    c:on_button("side")
    local ids = side_ids(c)
    T.truthy(ids:find("sheet", 1, true), ids)
    T.truthy(ids:find("rename_note", 1, true), ids)
    T.truthy(ids:find("delete_note", 1, true), ids)
    T.truthy(c.toolbar.book, "the Book button")
    c:on_button("side")
    close(c)
    T.eq(reader:getCurrentPage(), 3, "closed at the sheet, the reader stays where it was")
end)

T.case("the pen writes into the sheet above page 1 and into a page's note on a page", function()
    local c = open(1)
    -- Page 1's top at y 20: pan down to show the sheet above it.
    pan(c, 0, 400, 4)
    T.truthy(c.column.held[0], "the sheet is held once in view")
    local before_own = #store:load(own.id).elements
    Env.stroke({ 300, 100, 350, 120, 400, 100 }, { after = 0.1 })
    T.eq(c.column.active, 0, "the pen made the sheet active")
    T.eq(c.note.id, own.id)
    Env.stroke({ 300, 600, 350, 620, 400, 600 }, { after = 0.1 })
    T.eq(c.column.active, 1, "and page 1 on page 1")
    Env.advance(3)
    close(c)
    T.eq(#store:load(own.id).elements, before_own + 1, "one stroke in the book's note")
    local p1 = store:find_page(book, 1)
    T.truthy(p1, "page 1 got its note")
    T.eq(#store:load(p1).elements, 1, "one stroke in page 1's note")
    T.eq(store:find_book(book), own.id, "still one note of the book")
end)

T.case("Sheet jumps to the sheet and back to the page at its view, without measuring the pages between", function()
    local c = open(5)
    local view = c:column_view()
    local measured = 0
    local height_of = c.column.layout.height_of
    c.column.layout.height_of = function(m)
        measured = measured + 1
        return height_of(m)
    end
    c:on_button("sheet")
    T.eq(c.column.active, 0)
    T.eq(c:middle_page(), 0)
    T.eq(c.column.held[5], nil, "page 5 let go")
    c:on_button("sheet")
    T.eq(c:middle_page(), 5, "back on page 5")
    local back = c:column_view()
    T.near(back.x, view.x, 1e-9)
    T.near(back.scale, view.scale, 1e-9)
    T.near(back.y - c.column.layout:top(5), view.y - 0, 1e-6, "at the same place on the page")
    T.truthy(measured <= 4, "only pages near the two places measured: " .. measured)
    close(c)
    T.eq(reader:getCurrentPage(), 5)
end)

T.case("the reader follows the canvas whenever KOReader saves, so the place read to is kept", function()
    local c = open(5)
    local function saved_at()
        c:onFlushSettings()
        return reader:getCurrentPage()
    end
    T.eq(saved_at(), 5)
    c:scroll_page(1)
    c:scroll_page(1)
    T.eq(reader:getCurrentPage(), 5, "not at every page")
    T.eq(saved_at(), 7)
    T.eq(Canvas.current(), c, "the canvas stays")
    c:on_button("sheet")
    T.eq(saved_at(), 7, "the free sheet is no place in the book")
    c:on_button("sheet")
    c:scroll_page(-1)
    c:scroll_page(-1)
    close(c)
    T.eq(reader:getCurrentPage(), 5, "back at the page it was opened on")
end)

T.case("Places in the book column follows the active page note and free sheet", function()
    local function has_item(menu, text)
        for _, line in ipairs(menu.shown) do
            if line.text == text then return true end
        end
        return false
    end
    local sheet_frame = Places.frame("sheet-place", "Sheet place", { 20, -180, 420, -100 }, 1, 44)
    own:apply(Ink.change({}, { sheet_frame }))
    T.truthy(store:save(own))
    local c = open(3)
    local page_frame = Places.frame("page-place", "Page place", { 20, 120, 420, 200 }, 1, 45)
    c.note:apply(Ink.change({}, { page_frame }))
    c:after_change()
    c:on_button("side")
    c:on_button("places")
    T.truthy(Env.menu_item("Page place"), "the active page's place is listed")
    T.falsy(has_item(Env.top(), "Sheet place"), "the inactive sheet's place is not listed")
    Env.UIManager:close(Env.top())
    c:on_button("sheet")
    T.eq(c.column.active, 0)
    T.eq(c.note.id, own.id, "the free sheet is the active note")
    T.truthy(c.note.by_id["sheet-place"], "the stored frame came with the free sheet")
    local names = {}
    for _, place in ipairs(Places.list(c.note)) do names[#names + 1] = place.name end
    T.truthy(table.concat(names, ","):find("Sheet place", 1, true), table.concat(names, ","))
    c:on_button("places")
    T.truthy(Env.menu_item("Sheet place"), "the active free sheet's place is listed")
    T.falsy(has_item(Env.top(), "Page place"), "the page place is no longer listed")
    Env.UIManager:close(Env.top())
    close(c)
    Env.check_errors()
end)

T.case("the page buttons go from page 1 to the sheet and back", function()
    local c = open(1)
    key("RPgBack")
    T.eq(c:middle_page(), 0, "the sheet")
    key("RPgBack")
    T.eq(c:middle_page(), 0, "nothing before the sheet")
    key("RPgFwd")
    T.eq(c:middle_page(), 1)
    close(c)
end)

T.case("Draw note makes the card in the sheet and opens its card screen in the book canvas", function()
    reader:handleEvent(Event:new("GotoPage", 7))
    reader.view.state.page = 7
    local at = reader:getCurrentPage()
    local hl = reader.highlight
    hl.selected_text = {
        pos0 = { x = 10, y = 20, page = 3 }, pos1 = { x = 200, y = 40, page = 3 },
        text = "Another sentence.", datetime = "2026-12-18 10:00:00",
    }
    hl._highlight_buttons["12_draw_note"](hl, nil).callback()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.column and c.card, "the card screen in the book canvas")
    T.eq(c.note.id, own.id)
    T.eq(#Cards.list(c.note), 2, "the new card is in the book's note")
    -- The card is no page of the book, whatever its view says.
    c:onFlushSettings()
    T.eq(reader:getCurrentPage(), at, "a save sent the reader to another page")
    -- Pens and keys on the card screen stay in the card.
    Env.stroke({ 300, 500, 350, 520 }, { after = 0.1 })
    T.eq(c.column.active, 0)
    c:leave_card(true)
    Env.tick()
    T.eq(c.column.active, 0, "the whole sheet in the column")
    T.eq(#Cards.list(c.note), 2, "both cards show in the sheet")
    close(c)
end)

T.case("a page pattern covers the whole canvas, beside every page and the sheet, and stays with the book", function()
    local kind = "grid"
    local c = open(1)
    c:pick_popup_value("style", { key = "paper", value = kind })
    T.truthy(c:toolbar_state().paper_on)
    c:zoom_by(0.5 / c.view.scale)
    Env.advance(2)
    -- The sheet, page 1, its gap and page 2 are on the screen: grid lines run
    -- from the top to the bottom of it, beside the pages.
    local cv = c:column_view()
    local L = c.column.layout
    local line = c.renderer:color(Paper.LINE_COLOR):getColorRGB32().r
    local __, y1 = cv:to_screen(0, L:top(1))
    local ___, y2 = cv:to_screen(0, L:top(2))
    T.truthy(y1 > c:drawable_top() + 20 and y2 < c.sh - 20, "both in view: " .. y1 .. ", " .. y2)
    local px, _, pw = L:screen_rect(1, cv)
    local lines = 0
    for x = 0, c.sw - 1 do
        if x < px or x >= px + pw then
            local whole = true
            for y = c:drawable_top(), c.sh - 1 do
                whole = whole and c.canvas_bb:getPixel(x, y):getColorRGB32().r == line
            end
            lines = lines + (whole and 1 or 0)
        end
    end
    T.truthy(lines >= 2, "unbroken lines beside the pages: " .. lines)
    T.eq(c.note.app_state[Paper.KEY], nil, "no page's note holds it")
    -- On the sheet, on another page and opened again it is the same one.
    c:jump_to(0)
    T.eq(c:toolbar_state().paper, kind)
    c:jump_to(5)
    T.eq(c:toolbar_state().paper, kind)
    close(c)
    c = open(7)
    T.eq(c:toolbar_state().paper, kind)
    c:pick_popup_value("style", { key = "paper", value = "none" })
    close(c)
    c = open(1)
    T.eq(c:toolbar_state().paper, "none", "none, picked, is kept too")
    close(c)
end)

T.case("Rename renames the book's note, whichever page the pen is on", function()
    local c = open(3)
    T.eq(c.note.page.n, 3)
    c:on_button("side")
    c:rename_note()
    local dialog = Env.top()
    T.eq(dialog.kind, "input")
    dialog.typed = "Mechanics, all of it"
    Env.press_top("Rename")
    T.eq(store:load(own.id).name, "Mechanics, all of it")
    T.eq(c.note.page.n, 3, "page 3 stays the active one")
    close(c)
end)

T.case("the notes list has one line per book; a book with page notes only gets one too, and opens the book", function()
    local other = { title = "Optics", authors = {}, file = Env.data_dir .. "/Optics.pdf", id = "md5-optics" }
    io.open(other.file, "wb"):close()
    local p = assert(store:new_page(os.time() + 20, other, { n = 4, w = 600, h = 840 }))
    p:apply(Ink.change({}, { stroke_el("o1", 10, 10) }))
    assert(store:save(p))
    local plain = assert(store:create(os.time() - 100))
    plugin:show_browser()
    Env.tick()
    local names = {}
    for _, line in ipairs(Env.top().shown) do
        names[#names + 1] = line.text
    end
    local list = table.concat(names, "|")
    T.truthy(list:find("Optics", 1, true), list)
    T.truthy(list:find("Mechanics, all of it", 1, true), list)
    T.falsy(list:find(" p. ", 1, true), "no page note lines: " .. list)
    T.truthy(list:find(plain.name, 1, true), list)
    -- The book in the reader: its line opens the book canvas at the sheet.
    Env.tap_item("Mechanics, all of it")
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.column, "the book canvas")
    T.eq(c.column.active, 0)
    close(c)
    -- The other book: it opens in the reader first.
    local opened = #Env.ReaderUI.opened
    plugin:show_browser()
    Env.tick()
    Env.tap_item("Optics")
    Env.tick()
    T.eq(#Env.ReaderUI.opened, opened + 1)
    T.eq(Env.ReaderUI.opened[#Env.ReaderUI.opened], other.file)
    Env.ReaderUI.instance = reader
    -- Its Delete removes its page notes, and only those.
    plugin:show_browser()
    Env.tick()
    Env.hold_item("Optics")
    Env.press("Delete")
    T.eq(Env.top().kind, "confirm")
    T.truthy(Env.top().text:find("the notes of 1 page", 1, true), Env.top().text)
    Env.press("Delete")
    T.eq(#store:book_page_ids(other), 0)
    T.truthy(store:exists(plain.id), "the ordinary note stays")
    T.truthy(store:exists(own.id), "the other book's note stays")
    Env.top():onClose()
    Env.tick()
    store:delete(plain.id)
    Env.check_errors()
end)

T.case("a book with ink on pages only: its line in the notes list opens the canvas at the page written on last, not an empty sheet", function()
    local ink = { title = "Waves", authors = {}, file = Env.data_dir .. "/Waves.pdf", id = "md5-waves" }
    io.open(ink.file, "wb"):close()
    local r = PageReader.new_reader(Env, { file = ink.file, page = 2, title = "Waves", md5 = ink.id })
    local p = KoboDraw:new{ ui = r }
    r.kobodraw = p
    Env.ReaderUI.instance = r
    local function page_note(n, at)
        local note = assert(store:new_page(at, p:open_book(), { n = n, w = 600, h = 840, of = 10 }))
        note:apply(Ink.change({}, { stroke_el("w" .. n, 100, 100) }))
        assert(store:save(note))
        return note
    end
    local now = os.time()
    page_note(7, now + 1)
    local last = page_note(5, now + 2)
    local function open_line()
        p:show_browser()
        Env.tick()
        Env.tap_item("Waves")
        Env.tick()
        Env.tick()
        return Canvas.current()
    end
    local c = open_line()
    T.truthy(c and c.column, "the book canvas")
    T.eq(c and c.note.id, last.id, "at the page written on last")
    T.eq(r:getCurrentPage(), 5, "the reader went there")
    local sx, sy = c.view:to_screen(140, 110)
    T.truthy(sx > 0 and sx < 600 and sy > 0 and sy < 800, "the ink is on the screen")
    T.truthy(PageReader.ink_at(c, math.floor(sx), math.floor(sy)), "and shows")
    close(c)
    T.eq(store:find_book(p:open_book()), nil, "no file for the sheet not shown")
    -- Free sheet in Notes in this book is still the sheet.
    p:book_notes_menu()[1].callback()
    Env.tick()
    c = Canvas.current()
    T.eq(c and c.column.active, 0, "Free sheet opens the sheet")
    -- A sheet with ink of its own comes first.
    c.note:apply(Ink.change({}, { stroke_el("onsheet", 20, -200) }))
    c.autosaver:mark_dirty()
    close(c)
    c = open_line()
    T.eq(c and c.column.active, 0, "with ink on the sheet its line opens the sheet")
    close(c)
    NotesBrowser.delete_book(store, store:find_book(p:open_book()), p:open_book())
    Env.ReaderUI.instance = reader
    Env.check_errors()
end)

T.case("a book that is gone opens its sheet alone and says so", function()
    local gone = { title = "Lost", authors = {}, file = Env.data_dir .. "/Lost.pdf", id = "md5-lost" }
    local note = assert(store:create_book(os.time(), gone))
    plugin:open_book_entry(gone, note.id)
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and not c.column, "the sheet alone")
    T.eq(c.note.id, note.id)
    T.truthy(PageReader.has_text(require("kobodraw.messages").book_gone(gone.file, true)), "one message")
    Env.dismiss("info")
    close(c)
    store:delete(note.id)
    Env.ReaderUI.instance = reader
end)

T.case("the gesture actions: the old book note action still opens the sheet, unlisted; draw on this page is the menu entry", function()
    local Dispatcher = require("dispatcher")
    local actions, order = {}, {}
    local real = Dispatcher.registerAction
    Dispatcher.registerAction = function(__, name, value)
        actions[name] = value
        order[#order + 1] = name
    end
    plugin:onDispatcherRegisterActions()
    Dispatcher.registerAction = real
    T.same(order, { "kobodraw_open", "kobodraw_book_note", "kobodraw_page_notes", "kobodraw_page_picture",
        "kobodraw_page_ink", "kobodraw_page_pen" })
    T.eq(actions.kobodraw_page_notes.title, "Draw: draw on this page")
    T.truthy(actions.kobodraw_page_notes.reader, "offered in the Reader section")
    T.truthy(actions.kobodraw_page_picture.reader)
    T.truthy(actions.kobodraw_page_ink.reader)
    T.truthy(actions.kobodraw_page_pen.reader)
    local old = actions.kobodraw_book_note
    -- KOReader's gesture manager lists an action only under a section it
    -- names (dispatcher.lua, Dispatcher:_addItem).
    for _, section in ipairs({ "general", "device", "screen", "filemanager", "reader", "rolling", "paging" }) do
        T.falsy(old[section], "not offered for a new binding: " .. section)
    end
    -- A gesture bound before: KOReader sends the action's event.
    reader.view.state.page = 3
    plugin:handleEvent(Event:new(old.event))
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and c.column, "the book canvas")
    T.eq(c and c.column.active, 0, "at the free sheet")
    T.eq(c and c.note.id, own.id)
    close(c)
    -- The retitled action and the menu entry run the same function.
    local calls = 0
    plugin.draw_on_page = function() calls = calls + 1 end
    plugin:handleEvent(Event:new(actions.kobodraw_page_notes.event))
    plugin:book_menu_items()[1].callback()
    plugin.draw_on_page = nil
    T.eq(calls, 2, "both run draw_on_page")
    Env.check_errors()
end)

T.case("one page at a time: the free sheet opens the sheet alone", function()
    settings:set("page_notes", "page")
    plugin:onKoboDrawBookNote()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and not c.column and not c.pages, "an ordinary note")
    T.eq(c.note.id, own.id)
    close(c)
    settings:set("page_notes", "column")
end)

T.case("Delete in the book canvas deletes the whole note of the book, exactly", function()
    local c = open(3)
    -- Ink on page 4 not saved yet: the question counts it.
    Env.stroke({ 300, 700, 350, 720 }, { after = 0.1 })
    T.eq(c.note.page.n, 4)
    local pages = store:book_page_ids(book)
    local annotations = #reader.annotation.annotations
    c:on_button("side")
    c:confirm_delete_note()
    local q = Env.top()
    T.eq(q.kind, "confirm")
    local n = #store:book_page_ids(book)
    T.truthy(n > #pages, "page 4 saved before counting")
    T.truthy(q.text:find("its free sheet and the notes of " .. n .. " pages", 1, true), q.text)
    T.truthy(store:exists(own.id), "nothing deleted before the answer")
    Env.press("Delete")
    T.falsy(Canvas.current(), "the canvas closed")
    T.eq(#store:book_page_ids(book), 0, "every page note gone")
    T.falsy(store:exists(own.id), "and the book's note")
    T.eq(#reader.annotation.annotations, annotations, "KOReader's highlights untouched")
    T.eq(Env.top().kind, "menu", "the notes list shows")
    Env.top():onClose()
    Env.tick()
    Env.check_errors()
end)

T.case("a book with no note of its own: the sheet makes one only once it gets ink", function()
    local c = open(1)
    pan(c, 0, 400, 4)
    T.truthy(c.column.held[0] and c.column.held[0].note, "an empty sheet in memory")
    T.eq(store:find_book(book), nil, "no file for it")
    close(c)
    T.eq(store:find_book(book), nil, "looking leaves no file")
    c = open(1)
    pan(c, 0, 400, 4)
    Env.stroke({ 300, 100, 350, 120 }, { after = 0.1 })
    Env.advance(3)
    close(c)
    local id = store:find_book(book)
    T.truthy(id, "written at its first ink")
    T.eq(store:load(id).name, "Mechanics")
    T.eq(#store:load(id).elements, 1)
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
