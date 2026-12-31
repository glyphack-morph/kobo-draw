--[[
Smoke test of the pages with highlights (highlight_pages.lua): the real
main.lua, page_notes.lua and canvas over the stand-ins of
tests/smoke_env.lua, with the fake readers of tests/page_reader.lua (a PDF
of 10 pages, an EPUB of 30).

A highlight made by hand in the reader on a page never opened in the
canvas gets a page note holding its copy, written, listed nowhere, and the
line the tablet would send the hub carries it; a changed colour follows;
removing the last highlight takes the copy out and the note stays, empty.
Ink drawn later on that page lands in the same note. A book without a
note of the owner's gets nothing. Nothing runs while a canvas is open, nor
in scroll mode; it runs after. Notes sent with a canvas open take its pages'
highlights and pictures along, and the canvas stays as it was. KOReader saving the book's settings runs
the pass at once and keeps its record. An EPUB page gets its picture; a
new layout takes the old layout's highlight-only page out and makes the
new one. Run on its own:

  luajit tests/smoke_highlight_pages.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_highlight_pages.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Book = require("kobodraw.book")
local Canvas = require("kobodraw.canvas_widget")
local FlowingPage = require("kobodraw.flowing_page")
local HighlightPages = require("kobodraw.highlight_pages")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local PageReader = dofile(tests_dir .. "/page_reader.lua")
local Protocol = require("kobodraw.protocol")
local X = require("kobodraw.excalidraw")
local codec = require("kobodraw.jsoncodec")

local close = PageReader.close

-- A reader of `kind` ("epub" or "pdf") with the plugin attached and
-- KOReader's settings of the book (DocSettings) as a table.
local function open_book(kind, name)
    local file = Env.data_dir .. "/" .. name
    io.open(file, "wb"):close()
    local reader = PageReader.new_reader(Env, { file = file, page = 3, title = name, epub = kind == "epub",
        md5 = "md5-" .. name })
    local settings = {}
    local read = reader.doc_settings.readSetting
    function reader.doc_settings:readSetting(k)
        if settings[k] ~= nil then
            return settings[k]
        end
        return read(self, k)
    end
    function reader.doc_settings:saveSetting(k, v) settings[k] = v end
    reader.saved = settings
    Env.ReaderUI.instance = reader
    local plugin = KoboDraw:new{ ui = reader }
    reader.kobodraw = plugin
    plugin.shared.settings:set("page_notes", "page")
    return reader, plugin
end

-- The pass after a moment that asks for it, run to its end.
local function settle(plugin)
    plugin:onAnnotationsModified()
    Env.advance(HighlightPages.WAIT)
    for _ = 1, 100 do
        Env.advance(HighlightPages.STEP)
    end
    Env.check_errors()
end

local function hl_rects(note)
    local out = {}
    for _, el in ipairs(note.elements) do
        if Highlights.is(el) then
            out[#out + 1] = el
        end
    end
    return out
end

local function texts(items)
    local out = {}
    for i, item in ipairs(items) do
        out[i] = item.text
    end
    return out
end

-- The line the tablet sends the hub for the note `id` at the next
-- connection, when the hub knows the notes `known` ({ id, updated }).
local function line_for(plugin, id, known)
    local store = plugin.shared.store
    for _, want in ipairs(Protocol.notes_to_resend(store:list(), known or {}, nil)) do
        if want == id then
            return store:encode(store:load(id))
        end
    end
    return nil
end

-- The PDF ----------------------------------------------------------------

local reader, plugin = open_book("pdf", "Paper.pdf")
local store = plugin.shared.store
local book = plugin:open_book()

-- A highlight made by hand in the reader on page 5 (line 2, words 1 and 2).
local by_hand = { pos0 = { x = 30, y = 95, page = 5 }, pos1 = { x = 100, y = 95, page = 5 }, text = "2.0 2.1",
    page = 5, pboxes = { { x = 20, y = 90, w = 120, h = 10 } }, drawer = "lighten", color = "yellow",
    datetime = "2026-12-20 10:00:00", chapter = "One" }

T.case("PDF: a book without a note of the owner's gets no page for its highlights", function()
    table.insert(reader.annotation.annotations, by_hand)
    settle(plugin)
    T.eq(store:book_pages(book)[5], nil, "no note")
    T.falsy(store:has_book_notes(book))
end)

local ink_page, hl_id

T.case("PDF: a hand-made highlight on a page never opened gets a written note listed nowhere", function()
    -- Ink on page 2: the book has a file on the Mac.
    local p2 = assert(store:new_page(os.time(), book, { n = 2, w = 600, h = 840, of = 10 }))
    p2:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 10, 10, 50, 50, 1, 1) }))
    assert(store:save(p2))
    ink_page = p2.id
    settle(plugin)
    local p = store:book_pages(book)[5]
    T.truthy(p, "page 5 has a note now")
    T.eq(p.empty, true, "it holds nothing of the owner's")
    hl_id = p.id
    local note = assert(store:load(p.id))
    T.same(note.page, { n = 5, w = 600, h = 840, of = 10 })
    local rs = hl_rects(note)
    T.eq(#rs, 1, "one rectangle on line 2")
    T.near(rs[1].x, 20 * 2, 1e-9)
    T.near(rs[1].width, 120 * 2, 1e-9)
    T.same(Highlights.data(rs[1]), Highlights.data_of(by_hand))
    -- Listed nowhere: Notes in this book, the notes list.
    local items = texts(PageOverlay.page_items(plugin:page_notes_opts()))
    T.same(items, { "p. 2" }, "Notes in this book lists the page written on only")
    local lines = Book.entries(store:list())
    T.eq(#lines, 1)
    T.eq(lines[1].stand_in, true)
    T.eq(lines[1].updated, store:load(ink_page).updated, "dated by the page written on")
    -- The hub gets it at the next connection, with the copy.
    local line = line_for(plugin, p.id)
    T.truthy(line and line:find(Highlights.FIELD, 1, true), "the line carries the highlight's copy")
    T.truthy(line:find('"page":{', 1, true) or line:find('"page": {', 1, true), "as a page note")
    -- The record keeps the page's signature.
    local rec = reader.saved[HighlightPages.KEY]
    T.eq(rec.layout, "")
    T.truthy(rec.pages[5])
end)

T.case("PDF: nothing is done again when nothing changed", function()
    local before = store:load(hl_id).updated
    local saves = 0
    local save = store.save
    store.save = function(...) saves = saves + 1; return save(...) end
    settle(plugin)
    store.save = save
    T.eq(saves, 0, "no note written")
    T.eq(store:load(hl_id).updated, before)
end)

T.case("PDF: a colour changed in the reader follows; the hub gets the newer note", function()
    local known = { { id = hl_id, updated = store:load(hl_id).updated } }
    T.eq(line_for(plugin, hl_id, known), nil, "the hub has it")
    Env.clock = Env.clock + 5
    by_hand.color = "red"
    settle(plugin)
    local note = store:load(hl_id)
    T.eq(hl_rects(note)[1].backgroundColor, "#FF3300")
    T.eq(#hl_rects(note), 1)
end)

T.case("PDF: nothing runs while a canvas is open; it runs after the canvas closed", function()
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    T.truthy(c, "a canvas")
    by_hand.color = "green"
    settle(plugin)
    T.eq(hl_rects(store:load(hl_id))[1].backgroundColor, "#FF3300", "not while the canvas is open")
    close(c)
    Env.advance(HighlightPages.WAIT)
    for _ = 1, 20 do
        Env.advance(HighlightPages.STEP)
    end
    T.eq(hl_rects(store:load(hl_id))[1].backgroundColor, "#00AA66", "after it closed")
end)

T.case("PDF: KOReader saving the book's settings runs the pass at once", function()
    by_hand.color = "blue"
    reader.saved[HighlightPages.KEY] = nil
    plugin:onSaveSettings()
    T.eq(hl_rects(store:load(hl_id))[1].backgroundColor, "#0066FF")
    T.truthy(reader.saved[HighlightPages.KEY], "the record goes with the settings")
end)

T.case("PDF: ink drawn later on the highlighted page lands in the same note", function()
    reader.view.state.page = 5
    reader.paging.current_page = 5
    plugin:onKoboDrawPageNotes()
    Env.tick()
    local c = Canvas.current()
    T.eq(c.note.id, hl_id, "the canvas opens the highlight page's note")
    T.eq(#hl_rects(c.note), 1)
    close(c)
    reader.view.state.page = 3
    reader.paging.current_page = 3
end)

T.case("PDF: removing the last highlight takes the copy out; the note stays, empty, with the deletion", function()
    local rect_id = hl_rects(store:load(hl_id))[1].id
    table.remove(reader.annotation.annotations, 1)
    settle(plugin)
    local note = assert(store:load(hl_id), "the note stays")
    T.eq(#note.elements, 0, "no elements: the hub leaves the page out")
    T.truthy(note.deleted[rect_id], "the rectangle is recorded deleted, for the hub")
    T.truthy(store:load(ink_page), "the page with ink is untouched")
    T.eq(#store:load(ink_page).elements, 1)
    T.same(texts(PageOverlay.page_items(plugin:page_notes_opts())), { "p. 2" })
    T.eq(reader.saved[HighlightPages.KEY].pages[5], nil)
end)

T.case("PDF: the ink page's own highlight copy follows too, its ink stays", function()
    local on2 = { pos0 = { x = 30, y = 35, page = 2 }, pos1 = { x = 60, y = 35, page = 2 }, text = "0.0", page = 2,
        drawer = "underscore", color = "yellow", datetime = "2026-12-20 11:00:00" }
    table.insert(reader.annotation.annotations, on2)
    settle(plugin)
    local note = store:load(ink_page)
    T.eq(#note.elements, 2, "the ink and the copy")
    T.eq(note.elements[2].id, "r1", "the ink stays on top")
    table.remove(reader.annotation.annotations, 1)
    settle(plugin)
    note = store:load(ink_page)
    T.eq(#note.elements, 1)
    T.eq(note.elements[1].id, "r1")
end)

plugin:onCloseDocument()

T.case("PDF: the owner's notes deleted while a pass runs: no page is made again, and Restore brings all back", function()
    for n = 6, 8 do
        table.insert(reader.annotation.annotations, { pos0 = { x = 30, y = 35, page = n }, pos1 = { x = 60, y = 35, page = n },
            text = "0.0", page = n, drawer = "underscore", color = "yellow", datetime = "2026-12-20 12:00:0" .. n })
    end
    plugin:onAnnotationsModified()
    Env.advance(HighlightPages.WAIT)
    T.truthy(store:book_pages(book)[6] and not store:book_pages(book)[8], "the pass is under way")
    local ids = store:book_page_ids(book)
    T.eq(store.deleted:put(ids), #ids)
    for _ = 1, 20 do
        Env.advance(HighlightPages.STEP)
    end
    settle(plugin)
    T.eq(#store:list(), 0, "no page of its own for a highlight")
    T.truthy(store.deleted:restore(ids))
    settle(plugin)
    T.truthy(store:load(ink_page))
    T.truthy(store:book_pages(book)[8], "and the pages with highlights go on")
    reader.annotation.annotations = {}
    settle(plugin)
end)

-- The EPUB ----------------------------------------------------------------

reader, plugin = open_book("epub", "Novel.epub")
book = plugin:open_book()
local doc = reader.document

T.case("EPUB: a hand-made highlight on page 7 gets a note of this layout and the picture of its page", function()
    local p2 = assert(store:new_page(os.time(), book, { n = 2, w = 600, h = 800, of = 30,
        layout = FlowingPage.layout(doc) }))
    p2:apply(Ink.change({}, { X.box("r1", "rectangle", "#1e1e1e", 2, 10, 10, 50, 50, 1, 1) }))
    assert(store:save(p2))
    table.insert(reader.annotation.annotations, { pos0 = "/p[7]/l[5]/w[2].0", pos1 = "/p[7]/l[6]/w[1].1",
        text = "words", page = "/p[7]/l[5]/w[2].0", drawer = "lighten", color = "yellow",
        datetime = "2026-12-20 12:00:00" })
    settle(plugin)
    local layout = FlowingPage.layout(doc)
    local p = store:book_pages(book, layout)[7]
    T.truthy(p, "page 7 has a note")
    local note = store:load(p.id)
    T.eq(#hl_rects(note), 2, "one rectangle per line")
    T.eq(note.page.layout, layout)
    T.eq(doc._document.page, 1, "crengine is back where it was")
    Env.advance(PageNotes.PICTURE_WAIT)
    note = store:load(p.id)
    T.truthy(note.page.picture and store:has_file(p.id, note.page.picture), "the picture of its page")
    T.same(texts(PageOverlay.page_items(plugin:page_notes_opts())), { "p. 2" })
end)

T.case("EPUB: a page highlighted just now has its note and its picture before the notes are sent, and when the book closes", function()
    local layout = FlowingPage.layout(doc)
    for _, how in ipairs({ { 11, function() plugin:finish_pages(2) end }, { 13, function() plugin:onCloseDocument() end } }) do
        local n = how[1]
        local xp = "/p[" .. n .. "]/l[2]/w[1].0"
        table.insert(reader.annotation.annotations, { pos0 = xp, pos1 = "/p[" .. n .. "]/l[2]/w[2].1", text = "now",
            page = xp, drawer = "lighten", color = "yellow", datetime = "2026-12-20 12:1" .. n % 10 .. ":00" })
        plugin:onAnnotationsModified()
        how[2]()
        local p = store:book_pages(book, layout)[n]
        T.truthy(p and store:page_picture(store:load(p.id)), "page " .. n)
        table.remove(reader.annotation.annotations)
    end
    plugin:onReaderReady()
    settle(plugin)
end)

T.case("EPUB: nothing runs with two pages side by side; it runs in scroll mode", function()
    local layout = FlowingPage.layout(doc)
    table.insert(reader.annotation.annotations, { pos0 = "/p[9]/l[2]/w[1].0", pos1 = "/p[9]/l[2]/w[2].1",
        text = "more", page = "/p[9]/l[2]/w[1].0", drawer = "lighten", color = "yellow",
        datetime = "2026-12-20 12:30:00" })
    doc.visible = 2
    settle(plugin)
    plugin:onSaveSettings()
    T.eq(store:book_pages(book, layout)[9], nil, "not with two pages")
    doc.visible = 1
    PageReader.scroll(reader, 4200)
    plugin:onChangeViewMode()
    Env.advance(HighlightPages.WAIT)
    for _ = 1, 20 do
        Env.advance(HighlightPages.STEP)
    end
    T.truthy(store:book_pages(book, layout)[9], "while the book scrolls")
    T.eq(doc._document:getCurrentPos(), 4200, "at the same place")
    PageReader.scroll(reader, nil)
end)

T.case("EPUB: a new layout takes the old layout's highlight-only pages out and makes the new ones", function()
    local old = FlowingPage.layout(doc)
    local old7 = store:book_pages(book, old)[7].id
    local old2 = store:book_pages(book, old)[2].id
    doc.size = 14
    plugin:onDocumentRerendered()
    Env.advance(HighlightPages.WAIT)
    for _ = 1, 40 do
        Env.advance(HighlightPages.STEP)
    end
    Env.check_errors()
    local new = FlowingPage.layout(doc)
    T.truthy(new ~= old)
    T.eq(#store:load(old7).elements, 0, "the old layout's page 7 lost its copy")
    T.eq(#store:load(old2).elements, 1, "the old layout's page with ink keeps it")
    local p = store:book_pages(book, new)[7]
    T.truthy(p, "page 7 of the new layout")
    T.eq(#hl_rects(store:load(p.id)), 2)
    T.eq(reader.saved[HighlightPages.KEY].layout, new)
end)

-- The notes sent with the canvas open -------------------------------------

for _, mode in ipairs({ "column", "page" }) do
    T.case("notes sent with the canvas open (" .. mode .. "): its pages get their highlights and pictures, and it stays", function()
        plugin:onCloseDocument()
        reader, plugin = open_book("epub", "Open " .. mode .. ".epub")
        plugin.shared.settings:set("page_notes", mode)
        book, doc = plugin:open_book(), reader.document
        for n = 4, 6 do
            local xp = "/p[" .. n .. "]/l[2]/w[1].0"
            table.insert(reader.annotation.annotations, { pos0 = xp, pos1 = "/p[" .. n .. "]/l[2]/w[2].1", text = "now",
                page = xp, drawer = "lighten", color = "yellow", datetime = "2026-12-21 12:1" .. n .. ":00" })
        end
        plugin:onKoboDrawPageNotes()
        Env.tick()
        local c = Canvas.current()
        local layout = FlowingPage.layout(doc)
        Env.stroke({ 60, 250, 120, 280, 180, 250 })
        PageReader.key("RPgFwd")
        local new = c:held_page_note(4)
        T.truthy(new and store:unwritten(new), "page 4 shows its highlight, in memory only")
        local shows = { c.view.x, c.view.y, c.view.scale }
        plugin:finish_pages(10)
        Env.check_errors()

        -- Every page is on disk, once, with its picture.
        local function pages_on_disk(what)
            local seen = {}
            for _, id in ipairs((store:book_page_ids(book))) do
                local note = assert(store:load(id))
                T.eq(seen[note.page.n], nil, what .. ": one note of page " .. note.page.n)
                seen[note.page.n] = note
                T.truthy(store:page_picture(note), what .. ": the picture of page " .. note.page.n)
            end
            return seen
        end
        local disk = pages_on_disk("sent")
        T.eq(#disk[3].elements, 1, "the ink of page 3")
        T.eq(disk[4].id, new.id, "page 4's note is the one the canvas holds")
        for n = 4, 6 do
            T.eq(#hl_rects(disk[n]), 1, "the highlight of page " .. n)
        end
        T.eq(doc._document.page, 1, "crengine is back where it was")

        -- The canvas goes on: same view, and what it writes keeps the pictures.
        T.eq(Canvas.current(), c, "the canvas is still open")
        T.same({ c.view.x, c.view.y, c.view.scale }, shows, "at the same place")
        T.eq(c:held_page_note(4), new)
        Env.stroke({ 60, 450, 120, 480, 180, 450 })
        T.eq(c.note.id, new.id, "ink on page 4 goes to that note")
        PageReader.key("RPgBack")
        Env.stroke({ 60, 350, 120, 380, 180, 350 })
        T.eq(c.note.page.n, 3)
        T.eq(#c.note.elements, 2)
        if mode == "column" then
            c:undo()
            c:undo()
            T.eq(#c.note.elements, 0, "undo still reaches what was written before")
            c:redo()
            c:redo()
        end
        plugin:finish_pages(10)
        close(c)
        settle(plugin)
        disk = pages_on_disk("closed")
        T.eq(#disk[3].elements, 2, "all the ink of page 3")
        T.eq(#disk[4].elements, 2, "the highlight and the ink of page 4")
        T.eq(#store:book_page_ids(book), 4)
    end)
end

T.report()
