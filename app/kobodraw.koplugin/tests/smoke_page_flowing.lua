--[[
Smoke test of notes beside a page of a flowing book (EPUB and the rest
crengine opens; flowing_page.lua): the real main.lua and canvas over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua showing the flowing document of
tests/fake_document.lua in page mode.

The pen swipe, the menu entry and the action open the page under the ink;
the page keys turn pages in both ways of the setting; ink shows over the
page in the reader; in scroll mode and with two pages a window offers the
free sheet or a picture of the page, and a book being laid out again is
refused; after a layout change the old notes are not drawn, are
listed as of another layout and open on the picture of their page (or on
white, saying why), a new note of the same page is a note of its own, and
the old ink shows again once the old layout is back. A note's anchor
(where its page is in the text) places it in another layout: a grey flag
on the page that holds its start, listed at that page, Draw on this page
there asks which note to open; a note without one gets it when its
layout shows again. Run on its own:

  luajit tests/smoke_page_flowing.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page_flowing.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Canvas = require("kobodraw.canvas_widget")
local Event = require("ui/event")
local FakeDocument = dofile(tests_dir .. "/fake_document.lua")
local FlowingPage = require("kobodraw.flowing_page")
local Messages = require("kobodraw.messages")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local PageReader = dofile(tests_dir .. "/page_reader.lua")

local book_file = Env.data_dir .. "/Novel.epub"
io.open(book_file, "wb"):close()
local reader = PageReader.new_reader(Env, { file = book_file, page = 3, title = "Novel", epub = true })
Env.ReaderUI.instance = reader
local doc, cre = reader.document, reader.document._document
doc.words_flow = true
local view = reader.view
view.view_modules = {}
function view:registerViewModule(name, widget)
    widget.view = self
    widget.ui = reader
    self.view_modules[name] = widget
end

local plugin = KoboDraw:new{ ui = reader }
local store, settings = plugin.shared.store, plugin.shared.settings
settings:set("page_notes", "page")
local book = plugin:open_book()
-- The pen swipe is tested here; the pen writing on the page, on by
-- default, is off (smoke_page_ink.lua tests it).
settings:set("pen_on_page", false)
plugin:onReaderReady()
local overlay = view.view_modules[PageOverlay.NAME]

local close, key, has_text = PageReader.close, PageReader.key, PageReader.has_text

local function pen_swipe(x1, x2, y, direction)
    Env.pen_down(x1, y)
    Env.pen_move((x1 + x2) / 2, y)
    Env.pen_up(x2, y)
    local kept = reader:gesture{ ges = "swipe", direction = direction, time = Env.clock,
        pos = { x = x1, y = y }, end_pos = { x = x2, y = y } }
    Env.tick()
    return kept
end

-- Opens the canvas beside the page shown with the action.
local function open_page()
    plugin:onKoboDrawPageNotes()
    Env.tick()
    return Canvas.current()
end

local function finger_swipe(x1, x2, y, direction)
    Env.advance(0.2)
    local kept = reader:gesture{ ges = "swipe", direction = direction, time = Env.clock,
        pos = { x = x1, y = y }, end_pos = { x = x2, y = y } }
    Env.tick()
    return kept
end

local function go_to(n)
    reader:handleEvent(Event:new("GotoPage", n))
end

local function rgb(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return { p.r, p.g, p.b }
end

-- The reader's paint: the page as crengine draws it, then the view
-- modules (readerview.lua line 258).
local screen = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BBRGB32)
local function paint()
    FlowingPage.draw(doc, view.state.page, screen)
    for _, m in pairs(view.view_modules) do
        m:paintTo(screen, 0, 0)
    end
end

local function is_ink(bb, x, y)
    local c = rgb(bb, x, y)
    return c[1] < 0x40 and c[2] < 0x40 and c[3] < 0x40 and not (c[1] == 0x10 and c[2] == 0x10)
end

-- Notes in this book, all its lines, and their texts.
local function book_list()
    local items = plugin:book_menu_items()[2].sub_item_table_func()
    local texts = {}
    for i, it in ipairs(items) do
        texts[i] = it.text
    end
    return items, texts
end

-- The page lines of Notes in this book, and their texts.
local function page_items()
    local items, texts = {}, {}
    for _, it in ipairs((book_list())) do
        if it.text:match("^p%. ") then
            items[#items + 1] = it
            texts[#items] = it.text
        end
    end
    return items, texts
end

local function menu_entry()
    local item = plugin:book_menu_items()[1]
    assert(item.text == "Draw on this page", item.text)
    return item
end

T.case("the layout names the hash, the page count and the view's size", function()
    T.eq(FlowingPage.layout(doc), "1012 30 600x800")
    T.eq(FlowingPage.layout(FakeDocument.new{}), nil, "fixed pages have none")
end)

T.case("the pen swipe zone runs first; a finger swipe turns the page", function()
    T.truthy(overlay, "the overlay is a view module")
    T.eq(reader.zones[1].id, PageNotes.ZONE)
    local before = #reader.events
    T.eq(finger_swipe(500, 100, 400, "west"), "rolling_swipe")
    T.eq(Canvas.current(), nil)
    T.eq(reader.events[before + 1].name, "GotoViewRel")
end)

T.case("a pen swipe opens the page as crengine draws it, at zoom 1, beside the canvas", function()
    local draws = #doc.draws
    T.eq(pen_swipe(500, 100, 400, "west"), PageNotes.ZONE)
    local c = Canvas.current()
    T.truthy(c and c.pages, "a page canvas")
    T.same({ c.note.page.n, c.note.page.w, c.note.page.h, c.note.page.of, c.note.page.layout },
        { 3, 600, 800, 30, "1012 30 600x800" }, "the page is the view, with the layout")
    T.near(c.view.scale, 1, 1e-12)
    T.near((c.view:to_screen(600, 0)), 200, 1e-9, "the page's right edge at a third")
    T.eq(#doc.draws, draws + 1, "drawn once")
    T.same(doc.draws[#doc.draws], { page = 3, w = 600, h = 800, color = true },
        "the whole view, in colour, straight into the held page")
    T.eq(cre.page, 1, "crengine is back where it was")
    -- The red block at (460..580, 740..780) of the page shows 400 pixels
    -- to the left.
    T.same(rgb(c.canvas_bb, 100, 760), FakeDocument.RED, "the page under the canvas")
    close(c)
    T.eq(next(store:book_pages(book, FlowingPage.layout(doc))), nil, "a page only looked at leaves no file")
end)

T.case("the menu entry and the action open it too", function()
    menu_entry().callback()
    Env.tick()
    T.truthy(Canvas.current() and Canvas.current().pages)
    close(Canvas.current())
    T.truthy(plugin:onKoboDrawPageNotes())
    Env.tick()
    T.truthy(Canvas.current() and Canvas.current().pages)
    close(Canvas.current())
end)

T.case("scroll mode and two pages: the pen swipe is the reader's; Draw on this page says why and offers the free sheet or a picture", function()
    for _, mode in ipairs({ "scroll", "two" }) do
        if mode == "scroll" then
            view.view_mode = "scroll"
        else
            doc.visible = 2
        end
        T.eq(pen_swipe(500, 100, 400, "west"), "rolling_swipe", mode)
        T.eq(Canvas.current(), nil)
        menu_entry().callback()
        Env.tick()
        T.eq(Canvas.current(), nil)
        local dialog = Env.top()
        T.eq(dialog.kind, "buttons", mode .. ": a window of buttons")
        T.eq(dialog.title, Messages.page_notes_mode(), mode .. ": says why")
        T.truthy(dialog.modal, "above a canvas the menu was opened over")
        local texts = {}
        for _, row in ipairs(dialog.buttons) do
            for _, b in ipairs(row) do texts[#texts + 1] = b.text end
        end
        T.same(texts, { "Free sheet", "Picture of this page", "Cancel" })
        Env.press_top("Cancel")
        T.falsy(Env.shown(dialog), "Cancel closes it")
        T.eq(Canvas.current(), nil, "and opens nothing")
        view.view_mode, doc.visible = "page", 1
    end
end)

T.case("in scroll mode, the window's buttons: Free sheet opens the book's note alone, Picture the crop screen", function()
    view.view_mode = "scroll"
    -- The action does what the menu entry does.
    open_page()
    T.eq(Env.top().title, Messages.page_notes_mode(), "the action shows the same window")
    Env.press_top("Free sheet")
    local c = Canvas.current()
    T.truthy(c and not c.pages, "the free sheet alone, as an ordinary note")
    T.eq(c and c.note.id, store:find_book(book), "the book's own note, made on first use")
    -- Over that note, from the menu: the window shows above it, and the
    -- picture closes the note first.
    menu_entry().callback()
    Env.tick()
    T.eq(Env.top().title, Messages.page_notes_mode(), "above the open note")
    Env.press_top("Picture of this page")
    T.falsy(Canvas.current(), "the note closed for the picture")
    local crop = Env.top()
    T.truthy(crop and crop.picture, "the crop screen shows")
    crop:onClose()
    Env.tick()
    store:delete(store:find_book(book))
    view.view_mode = "page"
    Env.check_errors()
end)

T.case("while the book is laid out again nothing opens and the owner is told", function()
    for _, how in ipairs({ "state", "delayed" }) do
        if how == "state" then
            reader.rolling.rendering_state = 1
        else
            doc.delayed = true
        end
        T.eq(pen_swipe(500, 100, 400, "west"), PageNotes.ZONE, how)
        T.eq(Canvas.current(), nil)
        T.truthy(has_text(Messages.page_notes_rendering()), how)
        Env.dismiss("info")
        reader.rolling.rendering_state, doc.delayed = nil, false
    end
end)

local first_id

T.case("one page at a time: write, turn with the page keys, close; the ink shows over the page", function()
    go_to(3)
    pen_swipe(500, 100, 400, "west")
    local c = Canvas.current()
    Env.stroke({ 60, 250, 120, 280, 180, 250 })
    first_id = c.note.id
    key("RPgFwd")
    T.eq(c.note.page.n, 4)
    T.eq(doc.draws[#doc.draws].page, 4, "page 4 drawn")
    key("RPgFwd")
    key("RPgBack")
    key("RPgBack")
    T.eq(c.note.page.n, 3)
    T.eq(c.note.id, first_id, "page 3's note again")
    key("RPgFwd")
    close(c)
    T.eq(reader:getCurrentPage(), 4, "the reader on the last page shown")
    local saved = store:load(first_id)
    T.eq(#saved.elements, 1)
    T.eq(saved.page.layout, "1012 30 600x800", "the layout is in the file")
    -- The picture of page 3 comes after the canvas closed, none of page 4
    -- or 5, which have no note, and none while a canvas is open again
    -- (it may hold the note).
    local sync, sent = plugin.shared.sync, {}
    local send_saved = sync.send_saved
    sync.send_saved = function(self, id)
        sent[#sent + 1] = id
        return send_saved(self, id)
    end
    T.eq(store:page_picture(saved), nil, "not while the canvas closes")
    local again = open_page()
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    T.eq(store:load(first_id).page.picture, nil, "not while a canvas is open")
    close(again)
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    saved = store:load(first_id)
    local path = store:page_picture(saved)
    T.truthy(saved.page.picture and path == store:file_path(first_id, saved.page.picture),
        "the picture of page 3 is written into the note's pictures, and the note names it")
    T.truthy(saved.updated > saved.created, "a change of the note")
    T.same(sent, { first_id }, "sent to the hub, which asks for the bytes")
    T.same(store:missing_files(first_id, { saved.page.picture }), {}, "the bytes the hub asks for are there")
    sync.send_saved = send_saved
    T.eq(#saved.elements, 1, "the ink as it was")
    -- Left again, it has its picture: the index says so, nothing is read.
    local loads, load = 0, store.load
    store.load = function(...)
        loads = loads + 1
        return load(...)
    end
    again.pages:fill_page(3)
    store.load = load
    T.eq(loads, 0, "a page with its picture is not read again")
    T.eq(cre.page, 1, "crengine is back where it was")
    -- The reader shows the ink at the screen point it was written at:
    -- the canvas showed the page 400 pixels to the left.
    go_to(3)
    paint()
    T.truthy(is_ink(screen, 520, 280), "the stroke over the page")
    T.truthy(not is_ink(screen, 120, 280), "nowhere else")
    go_to(4)
    paint()
    T.truthy(not is_ink(screen, 520, 280), "not over page 4")
end)

T.case("all pages on one canvas: the page keys move by one page, each page drawn when shown", function()
    settings:set("page_notes", "column")
    go_to(10)
    plugin:onKoboDrawPageNotes()
    Env.tick()
    Env.advance(1)
    local c = Canvas.current()
    T.truthy(c.column, "the column")
    T.eq(c.column.layout:height(11), 800, "every page is the view's height")
    key("RPgFwd")
    Env.advance(1)
    T.eq(c:middle_page(), 11)
    local drawn = {}
    for _, d in ipairs(doc.draws) do
        drawn[d.page] = true
    end
    T.truthy(drawn[11] and not drawn[13], "only pages shown are drawn")
    close(c)
    T.eq(reader:getCurrentPage(), 11, "the reader on the page in the middle")
    settings:set("page_notes", "page")
end)

local second_id

T.case("another layout: old ink not drawn, listed as such, a new note of the same page is its own", function()
    doc.size = 16
    go_to(3)
    paint()
    T.truthy(not is_ink(screen, 520, 280), "no old ink over the new text")
    local items, texts = page_items()
    T.same(texts, { "p. 4 (written in another layout)" })
    pen_swipe(500, 100, 400, "west")
    local c = Canvas.current()
    T.truthy(c.note.id ~= first_id, "a new note")
    T.eq(c.note.page.layout, "1016 30 600x800")
    T.eq(#c.note.elements, 0)
    Env.stroke({ 60, 450, 120, 480, 180, 450 })
    second_id = c.note.id
    close(c)
    items, texts = page_items()
    T.same(texts, { "p. 3", "p. 4 (written in another layout)" })
    paint()
    T.truthy(is_ink(screen, 520, 480), "the new note's ink")
    T.truthy(not is_ink(screen, 520, 280), "not the old one's")
end)

T.case("Notes in this book: the sheet, the drawings, the pages, those of another layout, the picture", function()
    local note, cards = plugin:book_cards(true)
    plugin:add_card(note, cards, { quote = "A quote", ref = { page = 3 } })
    local items, texts = book_list()
    T.same(texts, { "Free sheet", "A quote (p. 3)", "p. 3", "p. 4 (written in another layout)", "Picture of this page" })
    T.truthy(items[4].separator, "a line above Picture of this page")
    T.falsy(items[1].separator or items[2].separator or items[3].separator)
    store:delete(note.id)
end)

T.case("a note of another layout opens on the picture of its page", function()
    local items, texts = page_items()
    T.eq(texts[2], "p. 4 (written in another layout)")
    local decoded = Env.decoded or 0
    items[2].callback()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.note.id, first_id)
    T.eq(c.pages, nil, "no page turns: its page is no page of the book as shown")
    T.eq(c.toolbar:hit(10, 2 * c.toolbar.CELL + 10, c.state), "book", "the Book button goes back to reading here too")
    T.falsy(c:can_rename(), "no Rename for one page's piece")
    T.truthy(c.backdrop and c.backdrop.picture, "on its picture")
    T.eq((Env.decoded or 0), decoded + 1, "decoded once")
    -- The smoke decoder gives a grey picture.
    local sx, sy = c.view:to_screen(500, 400)
    T.same(rgb(c.canvas_bb, math.floor(sx), math.floor(sy)), { 0x80, 0x80, 0x80 }, "the picture under the ink")
    T.eq(#c.note.elements, 1, "with its ink")
    -- Zoom reset goes back to the zoom it opened with, the page's own
    -- size.
    local opened = c.view.scale
    T.eq(c.opened_scale, opened)
    c:on_button("zoom_in")
    c:on_button("zoom_in")
    c:on_button("zoom_reset")
    T.eq(c.view.scale, opened)
    close(c)
    Env.check_errors()
end)

T.case("without its picture it opens on white and says why", function()
    os.remove(store:page_picture(store:load(first_id)))
    local items = page_items()
    items[2].callback()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.note.id, first_id)
    T.eq(c.backdrop, nil)
    T.eq(Env.top().kind, "info", "the message shows over the canvas")
    T.truthy(has_text(Messages.no_page_picture()))
    Env.dismiss("info")
    close(c)
end)

T.case("back to the old layout: its ink shows again, the other is listed as of another layout", function()
    doc.size = 12
    go_to(3)
    paint()
    T.truthy(is_ink(screen, 520, 280), "the old ink again")
    T.truthy(not is_ink(screen, 520, 480), "not the other layout's")
    local __, texts = page_items()
    T.same(texts, { "p. 2 (written in another layout)", "p. 3" }, "it has its place in the text since its canvas closed")
end)

-- The grey flag of notes written in another layout: under the right flag,
-- at the right edge (PageOverlay.moved_flag_rect).
local function moved_flag()
    local scr = require("device").screen
    local mm = (scr.getDPI and scr:getDPI() or 300) / 25.4
    local fx, fy, fw, fh = PageOverlay.moved_flag_rect(0, 0, 600, 0, mm)
    local c = rgb(screen, fx + math.floor(fw / 2), fy + math.floor(fh / 2))
    return c[1] == 0x86 and c[2] == 0x8e and c[3] == 0x96
end

T.case("another layout: an old note with an anchor shows a grey flag on the page that holds its text, never its ink", function()
    doc.size = 16
    go_to(3)
    paint()
    T.falsy(moved_flag(), "page 3 holds no old note's text")
    go_to(4)
    local calls = doc.anchor_calls
    paint()
    T.truthy(moved_flag(), "page 4 holds the start of the old page 3")
    T.truthy(not is_ink(screen, 520, 280), "no old ink over the new text")
    paint()
    paint()
    T.truthy(doc.anchor_calls - calls <= 1, "crengine asked at most once per anchor and layout, not per paint")
    -- The page the anchor gives really starts the old page's text.
    local anchor = store:load(first_id).page.anchor
    T.eq(anchor.from, "/body/w[66]")
    T.eq(anchor.text:match("^(%S+)"), "w66", "the text of the page")
    T.eq(anchor.chapter, "Chapter One", "and its chapter")
    T.falsy(doc.selected, "crengine keeps no selection")
    T.eq(FlowingPage.anchor_page(doc, FlowingPage.layout(doc), anchor.from), 4)
    T.eq(cre.page, 1, "crengine is back where it was")
    -- Being laid out again: nothing.
    reader.rolling.rendering_state = 1
    paint()
    T.falsy(moved_flag(), "no flag while KOReader lays the book out")
    reader.rolling.rendering_state = nil
    doc.size = 12
end)

T.case("an empty note of another layout (only highlights, or wiped) costs no lookup and shows no flag", function()
    local calls = doc.anchor_calls
    local layout = FlowingPage.layout(doc)
    local moved = PageOverlay.moved(doc, layout, { ["an old layout"] = {
        [5] = { id = "e5", empty = true, anchor = "/body/w[99]" } } })
    T.eq(doc.anchor_calls, calls, "crengine not asked")
    T.eq(next(moved), nil, "nothing placed")
    moved = PageOverlay.moved(doc, layout, { ["an old layout"] = {
        [5] = { id = "i5", anchor = "/body/w[99]" } } })
    T.eq(doc.anchor_calls, calls + 1, "the same note with ink is looked up")
    T.truthy(next(moved), "and placed")
end)

T.case("Draw on this page where an old note lies asks: the page's own note, the old one on its picture, or Cancel", function()
    doc.size = 16
    go_to(4)
    menu_entry().callback()
    Env.tick()
    T.eq(Canvas.current(), nil, "asks first")
    local dialog = Env.top()
    T.eq(dialog.title, Messages.page_notes_moved())
    local texts = {}
    for _, row in ipairs(dialog.buttons) do
        for _, b in ipairs(row) do texts[#texts + 1] = b.text end
    end
    T.same(texts, { "Draw on this page", "Note of p. 3 in the other layout", "Cancel" })
    Env.press_top("Note of p. 3 in the other layout")
    local c = Canvas.current()
    T.eq(c and c.note.id, first_id, "the old note")
    T.eq(c.pages, nil, "on its picture, as from Notes in this book")
    close(c)
    open_page()
    Env.press_top("Draw on this page")
    c = Canvas.current()
    T.truthy(c and c.pages and c.note.page.n == 4 and c.note.page.layout == "1016 30 600x800",
        "the note of page 4 of this layout")
    close(c)
    go_to(5)
    T.truthy(open_page(), "a page without old notes opens at once")
    close(Canvas.current())
    doc.size = 12
    Env.check_errors()
end)

T.case("a note without an anchor and picture gets both when its layout shows again", function()
    doc.size = 12
    local layout = FlowingPage.layout(doc)
    local old = assert(store:new_page(os.time(), book, { n = 6, w = 600, h = 800, of = 30, layout = layout }))
    old:apply(require("kobodraw.ink").change({}, { require("kobodraw.excalidraw").box("r1", "rectangle", "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
    assert(store:save(old))
    T.eq(store:book_pages(book, layout)[6].anchor, nil)
    local sent, send_saved = {}, plugin.shared.sync.send_saved
    plugin.shared.sync.send_saved = function(self, id)
        sent[#sent + 1] = id
        return send_saved(self, id)
    end
    -- Not while a canvas is open (one on page 7, which has no note).
    go_to(7)
    overlay.layout_told = nil
    paint()
    local c = open_page()
    Env.advance(PageNotes.PICTURE_WAIT)
    Env.tick()
    T.eq(store:load(old.id).page.anchor, nil, "not while a canvas is open")
    close(c)
    Env.advance(PageNotes.PICTURE_WAIT)
    Env.tick()
    Env.advance(PageNotes.PICTURE_WAIT)
    Env.tick()
    local got = store:load(old.id)
    T.eq(got.page.anchor and got.page.anchor.from, "/body/w[165]", "where page 6 starts")
    T.truthy(store:page_picture(got), "and its picture")
    T.eq(#got.elements, 1, "the ink as it was")
    T.same({ got.elements[1].id, got.elements[1].x, got.elements[1].width }, { "r1", 0, 5 })
    local WordAnchor = require("kobodraw.word_anchor")
    T.eq(WordAnchor.of(got.elements[1]).from, "/s[12]/p[6]/l[1]/w[1].0", "its ink the word it lies at")
    T.truthy(require("util").arrayContains(sent, old.id), "sent to the hub")
    local times = 0
    for __, id in ipairs(sent) do
        times = times + (id == old.id and 1 or 0)
    end
    T.eq(times, 1, "once, for all of it")
    plugin.shared.sync.send_saved = send_saved
    doc.size = 16
    go_to(10)
    paint()
    local _, texts = page_items()
    local found = false
    for _, t in ipairs(texts) do
        found = found or t == "p. 10 (written in another layout)"
    end
    T.truthy(found, "listed at the page that holds it now: " .. table.concat(texts, ", "))
    doc.size = 12
    store:delete(old.id)
end)

T.case("old ink gets its words when its layout shows: not in a note the canvas holds, moved ink anew, nothing written when nothing is lacking", function()
    doc.size = 12
    local WordAnchor = require("kobodraw.word_anchor")
    local Ink, X = require("kobodraw.ink"), require("kobodraw.excalidraw")
    local layout = FlowingPage.layout(doc)
    local pages = PageNotes.Pages.new(plugin, book)
    local note = assert(store:new_page(os.time(), book, { n = 14, w = 600, h = 800, of = 30, layout = layout }))
    note:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 100, 200, 140, 215, 1, 1),
        X.box("r2", "rectangle", "#1e1e1e", 2, 100, 300, 140, 315, 1, 1), X.box("r3", "rectangle", "#1e1e1e", 2, 100, 400, 140, 415, 1, 1) }))
    assert(store:save(note))
    go_to(14)
    local c = open_page()
    T.eq(c.note.id, note.id)
    local held = c.note
    pages:fill_page(14, { picture = false })
    T.eq(WordAnchor.of(held.elements[1]), nil, "the canvas's note is left alone")
    T.truthy(store:load(note.id).page.anchor, "its page block is filled in")
    close(c)
    local got = store:load(note.id)
    T.eq(#got.elements, 3)
    for i, line in ipairs({ 8, 12, 16 }) do
        T.eq(got.elements[i].id, "r" .. i, "in their order")
        T.eq(WordAnchor.of(got.elements[i]).from, "/s[12]/p[14]/l[" .. line .. "]/w[2].0")
    end
    T.falsy(got:can_undo(), "no undo step")
    -- One moved on the Mac.
    got:apply(Ink.change({ got.by_id.r1 }, { X.moved(got.by_id.r1, 0, 48, 5) }, true))
    assert(store:save(got))
    T.eq(store:book_pages(book, layout)[14].loose, 1)
    pages:fill_page(14, { picture = false })
    got = store:load(note.id)
    T.eq(WordAnchor.of(got.by_id.r1).from, "/s[12]/p[14]/l[10]/w[2].0", "the word it lies at now")
    -- An index from before: read once, not written.
    pages:fill_page(14)
    for __, s in pairs(store.summaries) do
        if s.id == note.id then s.placed, s.loose = nil, nil end
    end
    local saves, save = 0, store.save
    store.save = function(...) saves = saves + 1 return save(...) end
    overlay.layout_told = nil
    paint()
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    store.save = save
    T.eq(saves, 0, "needs nothing, is not written")
    local p = store:book_pages(book, layout)[14]
    T.same({ p.placed, p.loose }, { 3, 0 }, "but known now")
    store:delete(note.id)
end)

T.case("a font size changed right after the canvas closed: the note has its anchor", function()
    doc.size = 12
    local layout = FlowingPage.layout(doc)
    go_to(11)
    local c = open_page()
    Env.stroke({ 60, 250, 120, 280, 180, 250 })
    local id = c.note.id
    c:onClose()
    doc.size = 16
    local note = store:load(id)
    T.eq(note.page.layout, layout)
    T.eq(note.page.anchor and note.page.anchor.from, "/body/w[330]", "where page 11 started")
    T.eq(note.page.picture, nil, "the picture waits")
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    T.eq(store:load(id).page.picture, nil, "and is not made of another layout's page")
    go_to(19)
    paint()
    local __, texts = page_items()
    T.truthy(require("util").arrayContains(texts, "p. 19 (written in another layout)"), table.concat(texts, ", "))
    doc.size = 12
    store:delete(id)
end)

T.case("the canvas closed while the Mac was connected: the picture made after it goes there too, once", function()
    local sync, quiet, runs = plugin.shared.sync, plugin.send_quietly, 0
    function plugin:send_quietly(opts)
        runs = runs + 1
        T.eq(opts.limit, 10)
        T.truthy(store:page_picture(assert(store:load(store:book_pages(book, FlowingPage.layout(doc))[9].id))), "written by then")
    end
    for _, live in ipairs({ true, false }) do
        go_to(9)
        local c = open_page()
        c.note:apply(require("kobodraw.ink").change({}, { require("kobodraw.excalidraw").box(live and "r1" or "r2", "rectangle",
            "#1e1e1e", 2, 0, 0, 5, 5, 1, 1) }))
        c.autosaver:mark_dirty()
        sync.was_ready, sync.unsent = live, false
        close(c)
        T.eq(runs, live and 0 or 1, "the reader shows first")
        for _ = 1, 10 do
            Env.advance(1)
        end
        T.eq(runs, 1, "with the Mac there, and not again without it")
    end
    plugin.send_quietly = quiet
    store:delete(store:book_pages(book, FlowingPage.layout(doc))[9].id)
end)

T.case("deleting the whole note of the book deletes the notes of every layout and their pictures", function()
    doc.size = 16
    -- Page 3 of this layout has a note; its picture comes after it closed.
    go_to(3)
    close(open_page())
    Env.advance(PageNotes.PICTURE_WAIT)
    Env.tick()
    local path = store:page_picture(store:load(second_id))
    T.truthy(path, "the picture of page 3 of this layout")
    local all = store:book_page_ids(book)
    T.truthy(#all >= 2, "notes of two layouts")
    require("kobodraw.notes_browser").delete_book(store, nil, book)
    T.eq(store:load(second_id), nil, "the note is gone")
    T.eq(io.open(path, "rb"), nil, "and its picture")
    T.eq(#store:book_page_ids(book), 0, "every page note of the book")
    doc.size = 12
end)

T.case("the book's line in the notes list: the page written on last where its text is now; while the book is laid out again, or without a place, the sheet and why", function()
    reader.kobodraw = plugin
    settings:set("page_notes", "column")
    doc.size = 12
    local layout = FlowingPage.layout(doc)
    local Ink, X = require("kobodraw.ink"), require("kobodraw.excalidraw")
    local function page_note(n, at, anchor)
        local note = assert(store:new_page(at, book, { n = n, w = 600, h = 800, of = 30, layout = layout, anchor = anchor }))
        note:apply(Ink.change({}, { X.freedraw("n" .. n, "#1e1e1e", 2, { 300, 340, 380 }, { 300, 310, 300 }, { 0.5, 0.5, 0.5 }, 1, 1) }))
        assert(store:save(note))
        return note
    end
    local function from_list()
        plugin:open_book_entry(book, store:find_book(book))
        Env.tick()
        Env.tick()
        return Canvas.current()
    end
    local last = page_note(8, os.time() + 100, { from = "/body/w[231]" })
    go_to(2)
    local c = from_list()
    T.eq(c and c.note.id, last.id, "its own page while its layout shows")
    T.eq(c.view.x, 0, "the whole page on the screen")
    close(c)
    doc.size = 16
    go_to(2)
    c = from_list()
    T.truthy(c and c.column)
    T.eq(c:middle_page(), 13, "in another layout at the page that holds its place now")
    T.eq(reader:getCurrentPage(), 13)
    close(c)
    -- One page at a time: the note itself, on its picture.
    settings:set("page_notes", "page")
    c = from_list()
    T.eq(c and c.note.id, last.id)
    T.eq(c.pages, nil)
    Env.dismiss("info")
    close(c)
    settings:set("page_notes", "column")
    -- Laid out again: the sheet alone, and why.
    reader.rolling.rendering_state = 1
    c = from_list()
    T.truthy(c and not c.pages and not c.note.page, "the sheet alone")
    T.truthy(has_text(Messages.book_pages_rendering()), "and why it is empty")
    Env.dismiss("info")
    close(c)
    reader.rolling.rendering_state = nil
    view.view_mode = "scroll"
    c = from_list()
    T.truthy(has_text(Messages.book_pages_mode()), "scroll mode")
    Env.dismiss("info")
    close(c)
    view.view_mode = "page"
    -- No place in the text known: the sheet, and where the ink is.
    for __, id in ipairs(store:book_page_ids(book)) do
        store:delete(id)
    end
    local lost = page_note(8, os.time() + 100)
    c = from_list()
    T.eq(c and c.column and c.column.active, 0, "the sheet")
    T.truthy(has_text(Messages.book_ink_elsewhere()))
    Env.dismiss("info")
    close(c)
    store:delete(lost.id)
    local own = store:find_book(book)
    if own then store:delete(own) end
    settings:set("page_notes", "page")
    doc.size = 12
    Env.check_errors()
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
