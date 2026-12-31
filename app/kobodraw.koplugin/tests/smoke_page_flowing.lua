--[[
Smoke test of notes beside a page of a flowing book (EPUB and the rest
crengine opens; flowing_page.lua): the real main.lua and canvas over the
stand-ins of tests/smoke_env.lua, with the fake reader of
tests/page_reader.lua showing the flowing document of
tests/fake_document.lua in page mode.

The pen swipe, the menu entry and the action open the page under the ink;
the page keys turn pages in both ways of the setting; ink shows over the
page in the reader; from scroll mode it opens with the lines where the
reader shows them and closes to the same pixel; with two pages a window offers the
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

-- The pen away long enough for `count` pages to get what their notes lack.
local function pages_filled(count)
    for __ = 1, count + 1 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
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

T.case("the same pages keep the layout's name when the hash changes, other pages get another", function()
    local ds = reader.doc_settings
    local kept = ds[FlowingPage.KEY]
    -- The layout of the book opened anew: a document nothing is known of.
    local function opened(o)
        local d = FakeDocument.flowing{ pages = o.pages or 30, size = o.size }
        d.salt = o.salt
        reader.document = d
        if o.with then o.with(d._document) end
        local page = d._document.page
        local ok, name = pcall(FlowingPage.layout, d)
        reader.document = doc
        T.truthy(ok, tostring(name))
        T.eq(d._document.page, page, "crengine was left on another page")
        return name, d
    end
    ds[FlowingPage.KEY] = nil
    -- Before KOReader turned partial rerendering on: the name is not kept.
    local on = false
    reader.rolling.partial_rerendering = true
    local function partial()
        function reader.document:isPartialRerenderingEnabled() return on end
        function reader.document:canBePartiallyRerendered() return true end
    end
    T.eq(opened{ salt = 90, with = partial }, "1102 30 600x800")
    T.eq(ds[FlowingPage.KEY], nil, "a passing hash was recorded")
    on = true
    T.eq(opened{ with = partial }, "1012 30 600x800")
    on = false
    T.eq(opened{ salt = 90, with = partial }, "1012 30 600x800", "a recorded name counts from the first paint")
    reader.rolling.partial_rerendering = nil
    ds[FlowingPage.KEY] = nil
    T.eq(opened{}, "1012 30 600x800", "no record: the name by the hash")
    T.eq(opened{ salt = 500 }, "1012 30 600x800", "the same pages")
    T.eq(opened{ size = 16 }, "1016 30 600x800", "other lines and page starts")
    T.eq(opened{ pages = 31, salt = 500 }, "1512 31 600x800", "another page count")
    T.eq(opened{ salt = 7, with = function(cre)
        local boxes = cre.getWordBoxesFromPositions
        function cre:getWordBoxesFromPositions(...)
            local out = boxes(self, ...)
            out[#out].x1 = out[#out].x1 + 1
            return out
        end
    end }, "1019 30 600x800", "the same page starts, a line that lies elsewhere")
    T.eq(opened{ salt = 8, with = function()
        reader.document.margins = { left = 30, right = 20, top = 30, bottom = 80 }
    end }, "1020 30 600x800", "the same lines, all of them moved aside")

    -- In one document: worked out once per hash.
    local _, d = opened{ salt = 1 }
    local calls = d.box_calls
    reader.document = d
    d._document.getFullHeight = function() error("asked again") end
    T.eq(FlowingPage.layout(d), "1012 30 600x800")
    T.eq(d.box_calls, calls)
    -- Not while the book is being laid out again, nor kept from then.
    d.salt, d.delayed = 2, true
    T.eq(FlowingPage.layout(d), "1014 30 600x800")
    reader.document = doc

    -- A book opened again under a hash seen before: its pages are not asked.
    local function unasked(cre) cre.getFullHeight = function() error("asked for a hash seen before") end end
    T.eq(opened{ salt = 500, with = unasked }, "1012 30 600x800")

    T.eq(opened{ salt = 600, with = function(cre) cre.getFullHeight = nil end }, "1612 30 600x800",
        "no fingerprint: the name by the hash")
    ds[FlowingPage.KEY] = "broken"
    T.eq(opened{ salt = 500 }, "1512 30 600x800", "a record that cannot be read")
    ds[FlowingPage.KEY] = kept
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

T.case("two pages side by side: the pen swipe is the reader's; Draw on this page says why and offers the free sheet or a picture", function()
    doc.visible = 2
    T.eq(pen_swipe(500, 100, 400, "west"), "rolling_swipe")
    T.eq(Canvas.current(), nil)
    menu_entry().callback()
    Env.tick()
    T.eq(Canvas.current(), nil)
    local dialog = Env.top()
    T.eq(dialog.kind, "buttons", "a window of buttons")
    T.eq(dialog.title, Messages.page_notes_mode(), "says why")
    T.truthy(dialog.modal, "above a canvas the menu was opened over")
    local texts = {}
    for _, row in ipairs(dialog.buttons) do
        for _, b in ipairs(row) do texts[#texts + 1] = b.text end
    end
    T.same(texts, { "Free sheet", "Picture of this page", "Cancel" })
    Env.press_top("Cancel")
    T.falsy(Env.shown(dialog), "Cancel closes it")
    T.eq(Canvas.current(), nil, "and opens nothing")
    doc.visible = 1
end)

T.case("with two pages, the window's buttons: Free sheet opens the book's note alone, Picture the crop screen", function()
    doc.visible = 2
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
    doc.visible = 1
    Env.check_errors()
end)

T.case("scroll mode: the canvas opens with the lines where the reader shows them; closed on that page the reader is at the same pixel, else at the start of the page shown", function()
    local layout = FlowingPage.layout(doc)
    local ids = {}
    for _, kind in ipairs({ "page", "column" }) do
        settings:set("page_notes", kind)
        PageReader.scroll(reader, 5250)
        T.eq(pen_swipe(500, 100, 400, "west"), PageNotes.ZONE, kind)
        local c = Canvas.current()
        T.eq(c and c.note.page.n, 5, kind)
        -- 250 pixels into the page's text, which starts below its margin of 30.
        T.near(c.view.y, 280, 1e-9, "the line at the top of the screen")
        T.eq(c.note.page.layout, layout)
        T.same({ cre.mode, cre:getCurrentPos() }, { 0, 5250 }, "crengine is as the reader has it")
        Env.stroke({ 60, 250, 120, 280, 180, 250 })
        local id = c.note.id
        ids[id] = true
        close(c)
        T.same({ cre.mode, cre:getCurrentPos() }, { 0, 5250 }, "the same pixel")
        T.truthy(#store:load(id).elements > 0, "the stroke is kept")
        pages_filled(2)
        T.truthy(store:page_picture(store:load(id)), "its picture is made while the book scrolls")
        T.same({ cre.mode, cre:getCurrentPos() }, { 0, 5250 })
        -- Another page, KOReader saves, and back to the page opened.
        c = open_page()
        local shown = c:shown_page()
        key("RPgFwd")
        close(c)
        T.eq(cre:getCurrentPos(), (shown + 1) * 1000, "the start of the page shown")
        PageReader.scroll(reader, 5250)
        c = open_page()
        key("RPgFwd")
        c:onFlushSettings()
        T.eq(cre:getCurrentPos(), (shown + 1) * 1000)
        key("RPgBack")
        close(c)
        T.eq(cre:getCurrentPos(), 5250, "back on the page it opened on")
        -- The last lines of a page at the top of the screen: the column has
        -- the pages below them too, one page alone is the one in the middle.
        PageReader.scroll(reader, 5950)
        c = open_page()
        T.eq(c.note.page.n, kind == "page" and 6 or 5, kind)
        T.near(c.view.y, kind == "page" and -20 or 980, 1e-9, "its lines where the reader has them")
        close(c)
        T.eq(cre:getCurrentPos(), 5950, "the same pixel")
        paint()
        T.eq(next(overlay.shown), nil, "no ink over the scrolling page")
    end
    for id in pairs(ids) do
        store:delete(id)
    end
    PageReader.scroll(reader, nil)
    T.eq(#PageOverlay.places(view, 0, 0), 1)
    settings:set("page_notes", "page")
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
    -- The picture of page 3 comes once the pen is away, none of page 4 or
    -- 5, which have no note, also while a canvas is open again, but not with
    -- the pen near it.
    local sync, sent = plugin.shared.sync, {}
    local send_saved = sync.send_saved
    sync.send_saved = function(self, id)
        sent[#sent + 1] = id
        return send_saved(self, id)
    end
    T.eq(store:page_picture(saved), nil, "not while the canvas closes")
    local again = open_page()
    local pen_near = again.pen_near
    again.pen_near = function() return true end
    pages_filled(3)
    T.eq(store:load(first_id).page.picture, nil, "not while the pen is near")
    again.pen_near = pen_near
    pages_filled(1)
    T.truthy(store:load(first_id).page.picture, "with a canvas open")
    close(again)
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

T.case("another layout: old ink not drawn where it was, listed as such, a new note of the same page is its own", function()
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
    -- A note from before Draw kept the words: its ink knows none.
    local before = store:load(first_id)
    for __, el in ipairs(before.elements) do
        el.customData = nil
    end
    assert(store:save(before))
    PageOverlay.changed(book, 3)
    local asked = doc.text_calls + doc.box_calls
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
    T.eq(doc.text_calls + doc.box_calls, asked, "and for no word")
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

-- The box { x1, y1, x2, y2 } of the red pixels of the screen above the red
-- block every page has at its bottom, or nil.
local function red_box()
    local x1, y1, x2, y2
    for y = 0, 719 do
        for x = 0, 599 do
            local c = rgb(screen, x, y)
            if c[1] > 0xA0 and c[2] < 0x80 and c[3] < 0x80 then
                x1, y1 = math.min(x1 or x, x), y1 or y
                x2, y2 = math.max(x2 or x, x), y
            end
        end
    end
    return x1 and { x1, y1, x2 + 1, y2 + 1 }
end

local function near(got, want, msg)
    T.truthy(got, (msg or "") .. ": no ink")
    for i = 1, 4 do
        T.truthy(math.abs(got[i] - want[i]) <= 3,
            string.format("%s: side %d at %s, want %s", msg or "", i, tostring(got[i]), tostring(want[i])))
    end
end

local RED = "#e03131"

-- A stored note of page n of the layout shown with red boxes, each { x1,
-- y1, x2, y2 }, that know their words and the page its place.
local function red_note(n, boxes)
    local Ink, X = require("kobodraw.ink"), require("kobodraw.excalidraw")
    local note = assert(store:new_page(os.time(), book, { n = n, w = 600, h = 800, of = 30, layout = FlowingPage.layout(doc) }))
    local els = {}
    for i, b in ipairs(boxes) do
        els[i] = X.box("r" .. n .. "_" .. i, "rectangle", RED, 2, b[1], b[2], b[3], b[4], 1, 1)
    end
    note:apply(Ink.change({}, els))
    assert(store:save(note))
    PageNotes.Pages.new(plugin, book):fill_page(n)
    return store:load(note.id)
end

T.case("another layout: ink shows at the word it was drawn at, on the page that holds it, asked for once; back in its own it is where it was", function()
    doc.size = 12
    -- Page 14 draws word 1 of a line at 20..76 and word 2 at 86..570, line
    -- 8 at 198..210. The box is round the start of word 2.
    local note = red_note(14, { { 80, 194, 200, 214 } })
    go_to(14)
    paint()
    local there = red_box()
    near(there, { 79, 193, 201, 215 }, "in its own layout")
    -- The same word at size 16: page 25, line 7, at 130..570 and 222..238.
    doc.size = 16
    T.eq((FakeDocument.flowed(14, 16, 12, 16, 600, 800)), 25)
    go_to(14)
    paint()
    T.eq(red_box(), nil, "not on the old page number")
    for __, n in ipairs({ 24, 26 }) do
        go_to(n)
        paint()
        T.eq(red_box(), nil, "nor on the pages next to the word's")
    end
    T.eq(cre.page, 1, "crengine is back where it was")
    go_to(25)
    local words, loads, load = doc.box_calls, 0, store.load
    store.load = function(...)
        loads = loads + 1
        return load(...)
    end
    paint()
    -- 6 left of the word's start and 114 right of it, by its new width.
    local kx = 440 / 484
    near(red_box(), { 130 - 6 * kx - 1, 222 - 4 * 16 / 12 - 1, 130 + 114 * kx + 1, 222 + 16 * 16 / 12 + 1 }, "at its word")
    T.eq(doc.box_calls - words, 1, "one word looked up")
    paint()
    paint()
    T.eq(doc.box_calls - words, 1, "and not again per paint")
    T.eq(loads, 0, "its note was read for the page before")
    store.load = load
    -- Being laid out again: nothing.
    reader.rolling.rendering_state = 1
    paint()
    T.eq(red_box(), nil)
    reader.rolling.rendering_state = nil
    -- A page note of this layout goes over it; the pen's page is its own.
    T.eq(overlay.shown[25], nil, "it is no note of this page")
    T.eq(store:book_pages(book, FlowingPage.layout(doc))[25], nil)
    -- Changed from elsewhere while it shows: the hub moves it.
    local got = store:load(note.id)
    local X, Ink = require("kobodraw.excalidraw"), require("kobodraw.ink")
    got:apply(Ink.change({ got.elements[1] }, { X.moved(got.elements[1], 100, 0, 5) }, true))
    assert(store:save(got))
    paint()
    PageOverlay.changed(book, 14)
    paint()
    near(red_box(), { 130 + 94 * kx - 1, 222 - 4 * 16 / 12 - 1, 130 + 214 * kx + 1, 222 + 16 * 16 / 12 + 1 },
        "moved: by its old word, as far as it was moved")
    -- Back: exactly the page as it was, once.
    got = store:load(note.id)
    got:apply(Ink.change({ got.elements[1] }, { X.moved(got.elements[1], -100, 0, 6) }, true))
    assert(store:save(got))
    PageOverlay.changed(book, 14)
    doc.size = 12
    go_to(14)
    paint()
    T.same(red_box(), there, "where it was drawn")
    store:delete(note.id)
    Env.check_errors()
end)

T.case("another layout: margin ink keeps its distance from the edge, ink beside the page shows its flag, a page without words keeps its place", function()
    doc.size = 12
    local note = red_note(14, { { 4, 198, 14, 210 }, { 650, 300, 690, 340 } })
    doc.size = 16
    go_to(25)
    paint()
    -- Beside word 1 of its line, whose place in the book is a little
    -- earlier: line 7 again.
    near(red_box(), { 3, 221, 15, 239 }, "in the margin")
    T.falsy(overlay.placed.entry.left)
    -- The one beside the page goes with its own line, further on.
    local at = FakeDocument.flowed(14, 24, 12, 16, 600, 800)
    go_to(at)
    paint()
    T.truthy(overlay.placed.entry and overlay.placed.entry.right, "a flag at the right edge")
    store:delete(note.id)
    doc.size = 12
    doc.no_words = true
    note = red_note(14, { { 300, 200, 340, 240 } })
    doc.no_words = nil
    doc.size = 16
    go_to(FlowingPage.anchor_page(doc, FlowingPage.layout(doc), note.page.anchor.from))
    paint()
    near(red_box(), { 299, 199, 341, 241 }, "on the page that holds the start of its own")
    store:delete(note.id)
    doc.size = 12
    Env.check_errors()
end)

T.case("another layout: ink of two layouts on one page; one that cannot be read, a word crengine cannot give, a failure: the rest shows", function()
    doc.size = 12
    local one = red_note(14, { { 80, 194, 200, 214 } })
    doc.size = 14
    local at14, k14 = FakeDocument.flowed(14, 16, 12, 14, 600, 800)
    local y14 = 30 + 28 * (math.floor((k14 + 1) / 2) - 1)
    local two = red_note(at14, { { 300, y14 + 60, 340, y14 + 70 } })
    doc.size = 16
    go_to(25)
    paint()
    T.eq(#overlay.placed.list, 2)
    local n2 = FakeDocument.flowed(at14, k14 + 4, 14, 16, 600, 800)
    T.eq(n2, 25, "both on this page")
    T.eq(#overlay.placed.entry.note.elements, 2)
    -- Their place gone from the book.
    local real = cre.getWordBoxesFromPositions
    cre.getWordBoxesFromPositions = function() return {} end
    PageOverlay.changed(book)
    paint()
    T.eq(red_box(), nil)
    cre.getWordBoxesFromPositions = function() error("crengine") end
    PageOverlay.changed(book)
    paint()
    T.falsy(overlay.failed, "the page notes still show")
    T.eq(cre.page, 1, "crengine is back where it was")
    cre.getWordBoxesFromPositions = real
    -- One note is broken.
    local load = store.load
    store.load = function(self, id, ...)
        if id == two.id then return nil, "broken", "invalid" end
        return load(self, id, ...)
    end
    PageOverlay.changed(book)
    paint()
    T.eq(#overlay.placed.entry.note.elements, 1)
    store.load = load
    store:delete(one.id)
    store:delete(two.id)
    doc.size = 12
end)

T.case("all pages on one canvas: ink of another layout shows at its word, is no part of the page's note, and writes nothing", function()
    settings:set("page_notes", "column")
    doc.size = 12
    local note = red_note(14, { { 80, 194, 200, 214 } })
    doc.size = 16
    local layout = FlowingPage.layout(doc)
    go_to(25)
    local files = #store:book_page_ids(book)
    PageNotes.open(plugin, { asked = true, page = 25, whole = true })
    Env.tick()
    Env.advance(1)
    local c = Canvas.current()
    T.truthy(c.column)
    local function red_at(x, y)
        local p = rgb(c.canvas_bb, math.floor(x), math.floor(y))
        return p[1] > 0xA0 and p[2] < 0x80 and p[3] < 0x80
    end
    -- The left side of the box, at 130 - 6 * 440 / 484, in the page at
    -- the reader's scale.
    local function shows()
        for x = 121, 127 do
            if red_at(x, 230) then return true end
        end
        return false
    end
    T.truthy(shows(), "the first page of the canvas")
    T.eq(#c.note.elements, 0, "not in its note")
    -- The old note of page 3 cannot follow (tell_unplaced).
    Env.dismiss("info")
    -- It comes and goes with its page.
    key("RPgFwd")
    key("RPgFwd")
    Env.advance(1)
    T.falsy(shows())
    key("RPgBack")
    key("RPgBack")
    Env.advance(1)
    T.truthy(shows(), "back")
    close(c)
    Env.advance(3)
    T.eq(#store:book_page_ids(book), files, "no file written")
    T.eq(store:book_pages(book, layout)[25], nil)
    T.eq(#store:load(note.id).elements, 1)
    store:delete(note.id)
    settings:set("page_notes", "page")
    doc.size = 12
    Env.check_errors()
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
    -- Also with a canvas open (on page 7, which has no note).
    go_to(7)
    overlay.layout_told = nil
    paint()
    local c = open_page()
    pages_filled(2)
    T.eq(Canvas.current(), c)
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
    close(c)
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

T.case("a page written on gets its place and its picture, and the hub hears of both, while the canvas is open", function()
    settings:set("page_notes", "column")
    go_to(20)
    local sync, send_saved, told = plugin.shared.sync, plugin.shared.sync.send_saved, {}
    function sync:send_saved(id)
        told[id] = true
        return send_saved(self, id)
    end
    local c = open_page()
    Env.stroke({ 60, 250, 120, 280, 180, 250 })
    local id = c.note.id
    T.eq(c.note.page.n, 20)
    for _ = 1, 20 do
        Env.advance(1)
        Env.tick()
    end
    T.eq(Canvas.current(), c, "the canvas is open")
    local note = store:load(id)
    sync.send_saved = send_saved
    local anchor, picture = note.page.anchor, store:page_picture(note)
    close(c)
    settings:set("page_notes", "page")
    store:delete(id)
    T.truthy(anchor, "its place in the text")
    T.truthy(picture, "its picture")
    T.truthy(told[id], "the hub gets the note with them")
end)

-- Writes on the page the canvas shows; the id of its note.
local function write_page(c, n)
    Env.stroke({ 60, 250, 120, 280, 180, 250 })
    T.eq(c.note.page.n, n)
    return c.note.id
end

local function whole(id)
    local note = store:load(id)
    return note.page.anchor ~= nil and store:page_picture(note) ~= nil
end

T.case("one page at a time: a page written on, then the one before it with the page key, both whole with the canvas open, all ink kept, undo too", function()
    settings:set("page_notes", "page")
    go_to(22)
    local c = open_page()
    local later = write_page(c, 22)
    key("RPgBack")
    local earlier = write_page(c, 21)
    Env.advance(2.5)
    pages_filled(2)
    T.eq(Canvas.current(), c)
    T.truthy(whole(earlier) and whole(later), "both")
    -- The worker saved the note in the canvas's memory: the canvas goes on
    -- with it.
    Env.stroke({ 60, 350, 120, 380, 180, 350 })
    T.eq(c.note.id, earlier)
    c:undo()
    Env.stroke({ 60, 450, 120, 480, 180, 450 })
    close(c)
    local note = store:load(earlier)
    T.eq(#note.elements, 2)
    T.truthy(whole(earlier), "still whole")
    store:delete(earlier)
    store:delete(later)
end)

T.case("a page written on is whole though the canvas closed and opened again at once, or the pages could not show meanwhile", function()
    go_to(23)
    local c = open_page()
    local id = write_page(c, 23)
    close(c)
    c = open_page()
    pages_filled(1)
    T.truthy(whole(id) and Canvas.current() == c, "closed and opened again")
    close(c)
    store:delete(id)
    -- Two pages: nothing is done, and nothing is forgotten.
    go_to(24)
    c = open_page()
    id = write_page(c, 24)
    close(c)
    doc.visible = 2
    pages_filled(3)
    T.falsy(whole(id), "not with two pages")
    doc.visible = 1
    plugin:onChangeViewMode()
    pages_filled(1)
    T.truthy(whole(id), "back to one page")
    store:delete(id)
end)

T.case("a canvas turned on its side shows the page as the reader laid it out, whole, and keeps its note and picture that size", function()
    go_to(25)
    local layout = FlowingPage.layout(doc)
    local c = open_page()
    c:on_button("rotate")
    T.eq(Env.Screen:getWidth(), 800, "on its side")
    T.eq(FlowingPage.layout(doc), layout, "the same layout")
    local draws = #doc.draws
    local id = write_page(c, 25)
    Env.advance(2.5)
    pages_filled(1)
    T.truthy(#doc.draws > draws, "drawn since")
    for k = draws + 1, #doc.draws do
        T.same({ doc.draws[k].w, doc.draws[k].h }, { 600, 800 })
    end
    T.truthy(whole(id), "with its picture")
    c:on_button("rotate")
    close(c)
    local note = store:load(id)
    T.same({ note.page.w, note.page.h, note.page.layout }, { 600, 800, layout })
    store:delete(id)
end)

T.case("the words of a page as lines: by their box, left to right, joined by a space; none for more than plain text", function()
    local PageLines = require("kobodraw.page_lines")
    -- Words given as { text, x, y, w, node, before, after }, 40 high.
    local function join(...)
        local words = {}
        for i, w in ipairs({ ... }) do
            words[i] = { text = w[1], x = w[2], y = w[3], w = w[4], h = w.h or 40, node = w[5] or "/p/text().",
                before = w[6], after = w[7] }
        end
        local out = {}
        for i, l in ipairs(PageLines.join(words) or {}) do
            out[i] = { l.x, l.y, l.w, l.h, l.text }
        end
        return out
    end
    T.same(join({ "times", 100, 50, 90, nil, true }, { "best", 10, 50, 60, nil, nil, true }, { "Title", 60, 0, 90, h = 50 }),
        { { 60, 0, 90, 50, "Title" }, { 10, 50, 180, 40, "best times" } })
    local EM = "/p/em/text()."
    T.same(join({ "said", 10, 0, 50, nil, nil, true }, { "you", 59, 0, 40, EM }, { "!”", 98, 0, 10 }),
        { { 10, 0, 98, 40, "said you!”" } }, "pieces of one word; a slanted letter over the space before it")
    T.same(join({ "a", 10, 0, 10 }, { "b", 32, 0, 10, EM }), { { 10, 0, 32, 40, "a b" } }, "a space of its own tag")
    T.same(join({ "left", 10, 0, 50 }, { "right", 200, 0, 50, EM }), {}, "side by side")
    T.eq(#join({ "wide", 10, 0, 50, nil, nil, true }, { "gap", 120, 0, 50, nil, true }), 1, "justified")
    T.same(join({ "cell", 10, 0, 50, "/table/tr/td[2]/text()." }), {}, "a table")
    T.same(join({ "10", 10, 0, 50 }, { "5", 60, 0, 10, "/p/sup/text()." }), {}, "a power")
    T.eq(join({ "word", 10, 0, 50 }, { "5", 60, 0, 10, "/p/sup/a/text()." })[1][5], "word5", "a footnote's mark")
    T.eq(#join({ "justified", 10, 0, 50, nil, nil, true }, { "gaps", 110, 0, 50, nil, true, true },
        { "alike", 212, 0, 50, nil, true }), 1, "all gaps wide")
    T.same(join({ "Cream", 10, 0, 50, nil, nil, true }, { "Dropped", 110, 0, 50, nil, true, true },
        { "Eggs", 170, 0, 50, nil, true }), {}, "two dishes in a line of a menu")
    T.same(join({ "*", 10, 0, 10, nil, nil, true }, { "*", 110, 0, 10, nil, true, true },
        { "*", 210, 0, 10, nil, true }), {}, "a row of stars")
    T.same(join({ "Wales’", 10, 0, 50 }, { "Jellies", 130, 0, 50 }, { "HOME", 70, 0, 50, h = 20 },
        { "MADE", 70, 20, 50, h = 20 }), {}, "a block of lines inside a line")
    T.eq(#join({ "I", 10, 0, 50, h = 90 }, { "t was", 62, 5, 80 }, { "quiet", 62, 45, 80 }), 3, "a large first letter")
    T.eq(#join({ "tight", 10, 0, 50 }, { "lines", 10, 32, 50 }), 2, "boxes that share a little")
    T.same(join({ "سلام", 10, 0, 50 }), {}, "read from the right")
    T.same(join(), {}, "an empty page")
end)

T.case("a word broken over lines is one per line, with a hyphen only where the page shows one; the page after has no start", function()
    local PageWords = require("kobodraw.page_words")
    local util = require("util")
    local real_split = util.splitToChars
    util.splitToChars = function(str)
        local out = {}
        for c in str:gmatch(".") do out[#out + 1] = c end
        return out
    end
    -- One text of letters 10 wide in lines 40 high; `breaks` are the numbers of
    -- the letters that start a line.
    local text, breaks = "ab abcdefghij z", { 1, 4, 8, 12 }
    local NODE = "/p/text()."
    local function line(k)
        local l = 1
        for i, from in ipairs(breaks) do l = k >= from and i or l end
        return l
    end
    local cre = {}
    function cre.getPages() return 3 end
    function cre.getPageXPointer(_, n) return ({ NODE .. 0, "", "/q/text().0" })[n] end
    function cre.getTextFromXPointer(_, xp) return xp == NODE .. 0 and text or "next page" end
    function cre.getNextVisibleChar() return "/q/text().0" end
    function cre.compareXPointers(_, a, b) return a == b and 0 or 1 end
    function cre.getWordBoxesFromPositions(_, from, to)
        local out = {}
        for k = tonumber(from:match("%d+$")) + 1, tonumber(to:match("%d+$")) do
            local l, last = line(k), out[#out]
            local x = 10 * (k - breaks[l])
            if last and last.y0 == 40 * l then
                last.x1 = x + 10
            else
                out[#out + 1] = { x0 = x, y0 = 40 * l, x1 = x + 10, y1 = 40 * l + 40 }
            end
        end
        return out
    end
    local page = Env.Blitbuffer.new(200, 250, Env.Blitbuffer.TYPE_BB8)
    page:fill(Env.Blitbuffer.COLOR_WHITE)
    local function words()
        local out = {}
        for i, w in ipairs(PageWords.of(cre, 1, function() return page end)) do out[i] = w.text end
        return out
    end
    T.same(words(), { "ab", "abcd", "efgh", "ij", "z" })
    -- A bar in the second line, a letter's foot in the third.
    page:paintRect(32, 102, 7, 4, Env.Blitbuffer.COLOR_BLACK)
    page:paintRect(32, 154, 7, 3, Env.Blitbuffer.COLOR_BLACK)
    T.same(words(), { "ab", "abcd-", "efgh", "ij", "z" })
    page:free()
    util.splitToChars = real_split
end)

T.case("a page of nothing but text gets its lines, no picture, once; another layout opens it on them", function()
    local PageLines = require("kobodraw.page_lines")
    local real_of, real_bitmap = PageLines.of, PageLines.bitmap
    local L = { { x = 20, y = 30, w = 500, h = 24, text = "It was the best of times" } }
    local asked = 0
    PageLines.of = function(_, n)
        asked = asked + 1
        return n == 27 and L or nil
    end
    go_to(27)
    local c = open_page()
    local id = write_page(c, 27)
    close(c)
    pages_filled(5)
    local note = store:load(id)
    T.same(note.page.lines, L)
    T.eq(note.page.picture, nil)
    T.eq(store:page_picture(note), nil)
    T.eq(asked, 1, "asked once")
    T.eq(#PageNotes.Pages.new(plugin, book):lacking(), 0, "it lacks nothing now")
    local of_document
    PageLines.bitmap = function(document, lines, w, h, kind)
        of_document = document
        T.same(lines, L)
        local bb = Blitbuffer.new(w, h, kind)
        bb:fill(Blitbuffer.ColorRGB32(0x40, 0x40, 0x40, 0xFF))
        return bb
    end
    PageNotes.open_other(plugin, id, { whole = true })
    Env.tick()
    c = Canvas.current()
    T.eq(c.note.id, id)
    T.eq(of_document, doc, "in the font of the open book")
    T.same(rgb(c.canvas_bb, 300, 400), { 0x40, 0x40, 0x40 }, "the page under the ink")
    T.truthy(Env.top().kind ~= "info", "no message that it has none")
    -- A page that cannot be drawn leaves the ink on white.
    PageLines.bitmap = function() error("no font") end
    c:on_button("zoom_in")
    Env.advance(1)
    T.eq(c.backdrop.broken, true)
    T.eq(#c.note.elements, 1)
    close(c)
    PageLines.of, PageLines.bitmap = real_of, real_bitmap
    store:delete(id)
    Env.check_errors()
end)

T.case("a picture that cannot be written is tried once, and again when its note is saved or its layout shows", function()
    go_to(26)
    local tries, write_picture = 0, FlowingPage.write_picture
    FlowingPage.write_picture = function()
        tries = tries + 1
        return false, "no space"
    end
    local c = open_page()
    local id = write_page(c, 26)
    Env.advance(2.5)
    pages_filled(5)
    T.eq(tries, 1, "once")
    Env.stroke({ 60, 350, 120, 380, 180, 350 })
    Env.advance(2.5)
    pages_filled(5)
    T.eq(tries, 2, "saved again")
    close(c)
    pages_filled(5)
    T.eq(#store:load(id).elements, 2, "the ink is there")
    tries = 0
    plugin:onPageUpdate(26)
    pages_filled(5)
    T.eq(tries, 0, "a page turn tries nothing")
    FlowingPage.write_picture = write_picture
    overlay.layout_told = nil
    paint()
    pages_filled(1)
    T.truthy(whole(id), "its layout showed again")
    store:delete(id)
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

T.case("the book's line in the notes list: the page written on last where its ink is now; ink without a place on its own picture; while the book is laid out again, the sheet and why", function()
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
    T.eq(c:middle_page(), 14, "in another layout at the page its ink is on now (its own page starts on 13)")
    T.eq(#c.column.held[14].placed.elements, 1, "and shows it")
    T.eq(reader:getCurrentPage(), 14)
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
    doc.visible = 2
    c = from_list()
    T.truthy(has_text(Messages.book_pages_mode()), "two pages")
    Env.dismiss("info")
    close(c)
    doc.visible = 1
    -- In scroll mode at the page, whole.
    doc.size = 12
    PageReader.scroll(reader, 2300)
    c = from_list()
    T.eq(c and c.note.id, last.id, "scroll mode")
    T.same({ c.view.x, c.view.y }, { 0, 0 }, "the whole page on the screen")
    close(c)
    PageReader.scroll(reader, nil)
    doc.size = 16
    -- No place in the text known, or none for its ink: the note itself.
    for __, id in ipairs(store:book_page_ids(book)) do
        store:delete(id)
    end
    local lost = page_note(8, os.time() + 100)
    c = from_list()
    T.eq(c and c.note.id, lost.id, "the ink shows")
    T.eq(c.pages, nil, "on the picture of its page, or white and why")
    T.truthy(has_text(Messages.no_page_picture()))
    Env.dismiss("info")
    close(c)
    store:delete(lost.id)
    local own = store:find_book(book)
    if own then store:delete(own) end
    settings:set("page_notes", "page")
    doc.size = 12
    Env.check_errors()
end)

T.case("a font change with ink that knows no word says that it is kept; not as a book opens, not for ink that follows", function()
    doc.size = 12
    local note = red_note(14, { { 80, 194, 200, 214 } })
    for __, id in ipairs(store:book_page_ids(book)) do
        if id ~= note.id then store:delete(id) end
    end
    local old = red_note(9, { { 80, 194, 200, 214 } })
    for __, el in ipairs(old.elements) do el.customData = nil end
    assert(store:save(old))
    local function shown(size)
        local from = #Env.widgets_of("info") + 1
        doc.size = size
        paint()
        Env.tick()
        local all, told = Env.widgets_of("info"), false
        for i = from, #all do
            told = told or all[i].text == Messages.ink_not_placed(1)
        end
        Env.dismiss("info")
        return told
    end
    plugin.shared.layouts_shown = nil
    overlay.layout_told = nil
    T.eq(shown(16), false, "the first layout of the session")
    T.eq(shown(14), true, "one page cannot follow")
    T.eq(shown(14), false, "once")
    -- A reader made anew, as after partial rerendering.
    overlay.layout_told = nil
    T.eq(shown(14), false)
    T.eq(shown(12), false, "its own layout")
    Env.advance(3)
    T.eq(shown(16), false, "and now it knows its word")
    T.truthy(Messages.ink_not_placed(3):find("on 3 pages", 1, true))
    store:delete(note.id)
    store:delete(old.id)
    doc.size = 12
end)

-- A stored note of page n of the layout shown, last changed at `at`
-- (seconds), its elements without words and the page without its place.
local function old_note(n, at, els)
    local note = assert(store:new_page(at, book, { n = n, w = 600, h = 800, of = 30, layout = FlowingPage.layout(doc) }))
    note:apply(require("kobodraw.ink").change({}, els))
    assert(store:save(note))
    return note
end

local function red(id, x1, y1, x2, y2, ms)
    return require("kobodraw.excalidraw").box(id, "rectangle", RED, 2, x1, y1, x2, y2, 1, ms or 1)
end

local function wipe()
    for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
    local own = store:find_book(book)
    if own then store:delete(own) end
    Env.dismiss("info")
    doc.size = 12
end

-- Shows the book at `size` and gives how many messages about ink that
-- cannot follow showed, and the last one's text.
local function said(fn)
    local from, count, text = #Env.widgets_of("info") + 1, 0, nil
    fn()
    Env.tick()
    local all = Env.widgets_of("info")
    for i = from, #all do
        if all[i].text:find("cannot follow the text", 1, true) then
            count, text = count + 1, all[i].text
        end
    end
    Env.dismiss("info")
    return count, text
end

local function change_font(size)
    doc.size = size
    paint()
end

T.case("old ink that got its words does not undo what the Mac changed meanwhile", function()
    wipe()
    local X, Ink = require("kobodraw.excalidraw"), require("kobodraw.ink")
    local now = os.time() * 1000
    local note = old_note(14, os.time() - 1000, { red("a", 100, 200, 140, 215, now - 900000), red("b", 100, 300, 140, 315, now - 900000) })
    local mac = store:load(note.id)
    mac:apply(Ink.change({ mac.by_id.a }, { X.moved(mac.by_id.a, 200, 0, now - 60000) }, true))
    local t = mac:to_table()
    t.elements, t.kobodraw.deleted = { mac.by_id.a }, { b = now - 60000 }
    PageNotes.Pages.new(plugin, book):fill_page(14, { picture = false })
    local got = store:load(note.id)
    T.eq(select(2, require("kobodraw.word_anchor").counts(got)), 0, "both know their words")
    got:merge_document(t)
    T.eq(got.by_id.a.x, 300, "moved on the Mac")
    T.eq(got.by_id.b, nil, "deleted on the Mac")
    wipe()
end)

T.case("words found in the background send nothing and do not change which page was written on last", function()
    wipe()
    settings:set("page_notes", "column")
    reader.kobodraw = plugin
    local now = os.time()
    local first = old_note(20, now - 50000, { red("o", 100, 200, 140, 215, (now - 50000) * 1000) })
    local last = old_note(8, now - 100, { red("p", 100, 200, 140, 215, (now - 100) * 1000) })
    go_to(2)
    overlay.layout_told = nil
    paint()
    for __ = 1, 6 do Env.advance(1.1) Env.tick() end
    local note = store:load(first.id)
    T.truthy(note.page.anchor and note.page.picture, "filled in after the other")
    T.truthy(note.updated > store:load(last.id).updated - 1, "a change of the note")
    local function opened()
        plugin:open_book_entry(book, store:find_book(book))
        Env.tick()
        Env.tick()
        local c = Canvas.current()
        local n = c:middle_page()
        close(c)
        return n
    end
    T.eq(opened(), 8)
    -- Entries of an index from before it kept that time.
    for __, s in pairs(store.summaries) do s.written = nil end
    go_to(2)
    T.eq(opened(), 8, "looked up")
    -- Only the words lacking: saved, not a newer note, not sent.
    note = store:load(first.id)
    note.elements[1].customData = nil
    assert(store:save(note))
    local sync, sent = plugin.shared.sync, 0
    local send = sync.send_saved
    sync.send_saved = function() sent = sent + 1 end
    PageNotes.Pages.new(plugin, book):fill_page(20)
    sync.send_saved = send
    T.eq(sent, 0)
    T.eq(store:load(first.id).updated, note.updated)
    T.truthy(require("kobodraw.word_anchor").of(store:load(first.id).elements[1]))
    settings:set("page_notes", "page")
    wipe()
end)

T.case("ink added to a note of another layout shows with ink it goes with, else the owner is told; so for ink from the Mac and pictures", function()
    wipe()
    plugin.shared.layouts_shown = nil
    local X, Ink = require("kobodraw.excalidraw"), require("kobodraw.ink")
    local note = red_note(14, { { 80, 194, 200, 214 } })
    change_font(12)
    T.eq((said(function() change_font(16) end)), 0, "all of it follows")
    go_to(25)
    paint()
    T.eq(#overlay.placed.entry.note.elements, 1)
    -- In the canvas on its picture: a stroke onto the box, then a far one.
    local function write(points)
        PageNotes.open_other(plugin, note.id, { whole = true })
        Env.tick()
        local c = Canvas.current()
        Env.stroke(points)
        Env.tick()
        c:onClose()
    end
    T.eq((said(function() write({ 180, 204, 240, 230, 260, 204 }) end)), 0, "drawn onto the box")
    paint()
    T.eq(#overlay.placed.entry.note.elements, 2, "it shows with it")
    local count, text = said(function() write({ 300, 500, 340, 520, 380, 500 }) end)
    T.eq(count, 1, "told as the canvas closed")
    T.eq(text, Messages.ink_not_placed(1))
    T.eq((said(function() PageNotes.open_other(plugin, note.id, { whole = true }) Env.tick() Canvas.current():onClose() end)), 0,
        "not again for the same")
    T.eq((said(function() change_font(14) end)), 1, "and with the next layout")
    -- The Mac adds to it, one element after the other: once.
    local function hub(id, y)
        local got = store:load(note.id)
        got:apply(Ink.change({}, { red(id, 400, y, 420, y + 10) }))
        assert(store:save(got))
        store.on_hub_change(got)
    end
    T.eq((said(function() hub("m1", 600) hub("m2", 650) end)), 1, "from the Mac")
    -- Back in its own layout every one of them gets its word.
    change_font(12)
    for __ = 1, 4 do Env.advance(1.1) Env.tick() end
    T.eq(store:book_pages(book, FlowingPage.layout(doc))[14].unplaced, 0)
    T.eq((said(function() change_font(16) end)), 0)
    -- A picture beside ink that follows.
    local got = store:load(note.id)
    got:apply(Ink.change({}, { X.image("i1", "file", 200, 300, 100, 100, 1, 1) }))
    assert(store:save(got))
    T.eq((said(function() change_font(14) end)), 1, "a picture stays behind")
    wipe()
end)

T.case("ink on something that is no word, as a note at the foot of the page, is told and not shown at a word far from it", function()
    wipe()
    local WordAnchor = require("kobodraw.word_anchor")
    plugin.shared.layouts_shown, overlay.layout_told = nil, nil
    change_font(12)
    -- The text ends near 714; the block at the foot of the page is at
    -- 740..780, from 460 on, and crengine gives a word of the last line there.
    local note = red_note(14, { { 480, 745, 520, 775 }, { 80, 194, 200, 214 } })
    T.eq(WordAnchor.of(note.elements[1]).none, true)
    T.truthy(WordAnchor.of(note.elements[2]).from)
    local p = store:book_pages(book, FlowingPage.layout(doc))[14]
    T.same({ p.placed, p.loose, p.unplaced }, { 1, 0, 1 })
    T.eq((said(function() change_font(16) end)), 1, "told")
    local shown = 0
    for n = 1, 30 do
        go_to(n)
        paint()
        shown = shown + (overlay.placed.entry and #overlay.placed.entry.note.elements or 0)
    end
    T.eq(shown, 1, "only the ink at its word")
    wipe()
end)

T.case("ink in the empty space after the text follows the last line, keeps its place across and stays on the page", function()
    wipe()
    local WordAnchor = require("kobodraw.word_anchor")
    plugin.shared.layouts_shown = nil
    -- A page whose text ends at 210, with nothing below it.
    local text, draw = cre.getTextFromPositions, cre.drawCurrentPage
    cre.getTextFromPositions = function(self, x0, y0, x1, y1, ...)
        return text(self, x0, math.min(y0, 205), x1, math.min(y1, 205), ...)
    end
    cre.drawCurrentPage = function(self, bb, ...)
        draw(self, bb, ...)
        bb:paintRect(0, 211, 600, 589, Blitbuffer.COLOR_WHITE)
    end
    change_font(12)
    local draws = #doc.draws
    local note = red_note(15, { { 300, 400, 340, 420 }, { 300, 440, 340, 460 } })
    cre.getTextFromPositions, cre.drawCurrentPage = text, draw
    local a, b = WordAnchor.of(note.elements[1]), WordAnchor.of(note.elements[2])
    T.truthy(a.from and a.side == "right", "a place at the last line")
    T.eq(b.from, a.from)
    T.truthy(#doc.draws - draws <= 2, "the page looked at once, besides its picture")
    -- At size 16 its line is at 222: the ink keeps its height below it.
    local PlacedInk = require("kobodraw.placed_ink")
    doc.size = 16
    local layout = FlowingPage.layout(doc)
    local n = FlowingPage.anchor_page(doc, layout, a.from)
    local list = PlacedInk.candidates(doc, layout, store:page_notes(book), n)
    local got = PlacedInk.note(doc, layout, store, book, n, list, {})
    T.eq(#got.elements, 2)
    T.eq(got.elements[1].x, 300, "at the same place across the page")
    T.near(got.elements[2].y - got.elements[1].y, 40 * 16 / 12, 0.1, "in one piece")
    -- The line at the end of a page: both move up together.
    local real = cre.getWordBoxesFromPositions
    cre.getWordBoxesFromPositions = function() return { { x0 = 86, y0 = 700, x1 = 570, y1 = 716 } } end
    got = PlacedInk.note(doc, layout, store, book, n, list, {})
    cre.getWordBoxesFromPositions = real
    T.near(got.elements[2].y - got.elements[1].y, 40 * 16 / 12, 0.1)
    T.truthy(got.elements[2].y + got.elements[2].height <= 801 and got.elements[1].y > 600, "at the foot of the page")
    wipe()
end)

T.case("Sharp book text when zoomed: after every zoom, on a tap on Clean, or never; one page at a time and all pages", function()
    wipe()
    for __, mode in ipairs({ "page", "column" }) do
        settings:set("page_notes", mode)
        settings:set("page_text", "clean")
        go_to(10)
        plugin:onKoboDrawPageNotes()
        Env.tick()
        Env.advance(1)
        local c = Canvas.current()
        local function page()
            return c.column and c.column.held[c:middle_page()].backdrop or c.backdrop
        end
        local function zoom(by)
            c:zoom_by(by)
            Env.advance(2)
        end
        T.eq(page().held.quick, false, "at the reader's size it is the reader's page")
        zoom(1.5)
        T.eq(page().held.scale, c:shown_view().scale)
        T.eq(page().held.quick, true, mode .. ": stretched after a zoom")
        local renders = page().renders
        c:on_button("clean")
        T.eq(page().held.quick, false, "sharp at once with Clean")
        T.eq(page().renders, renders + 1, "drawn once")
        Env.advance(2)
        c:on_button("clean")
        Env.advance(2)
        T.eq(page().renders, renders + 1, "Clean again draws nothing anew")
        zoom(1.25)
        T.eq(page().held.quick, true, "until the next zoom")
        -- Changed in the menu with the canvas open.
        settings:set("page_text", "zoom")
        plugin:setting_changed("page_text")
        Env.advance(2)
        T.eq(page().held.quick, false, "after every zoom: at once")
        zoom(0.8)
        T.eq(page().held.quick, false)
        settings:set("page_text", "off")
        plugin:setting_changed("page_text")
        zoom(1.25)
        c:on_button("clean")
        Env.advance(2)
        T.eq(page().held.quick, true, "never: not with Clean either")
        close(c)
    end
    settings:set("page_text", "zoom")
    settings:set("page_notes", "page")
    wipe()
end)

T.case("ink that goes with a word now at the end of its line moves back onto the page; ink in the margin beside it stays", function()
    wipe()
    local WordAnchor, PlacedInk = require("kobodraw.word_anchor"), require("kobodraw.placed_ink")
    change_font(12)
    local note = red_note(14, { { 80, 194, 200, 214 } })
    T.eq(WordAnchor.of(note.elements[1]).side, false, "it goes with its word")
    doc.size = 16
    local layout = FlowingPage.layout(doc)
    local n = FlowingPage.anchor_page(doc, layout, WordAnchor.of(note.elements[1]).from)
    local real = cre.getWordBoxesFromPositions
    -- Its word, before it on the line then, is the last of a line now.
    local function shown(side)
        local got = store:load(note.id)
        local a = WordAnchor.of(got.elements[1])
        a.box, a.side = require("kobodraw.jsoncodec").array({ 40, 194, 35, 20 }), side
        assert(store:save(got))
        cre.getWordBoxesFromPositions = function() return { { x0 = 560, y0 = 300, x1 = 595, y1 = 320 } } end
        local placed = PlacedInk.note(doc, layout, store, book, n,
            PlacedInk.candidates(doc, layout, store:page_notes(book), n), {})
        cre.getWordBoxesFromPositions = real
        return placed.elements[1]
    end
    local el = shown(false)
    T.near(el.x + el.width, 600, 1.5, "on the page, its line too")
    T.eq(shown("left").x, 80, "at its place in the margin")
    wipe()
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
