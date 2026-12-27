--[[
Smoke test of the Highlighter tool (canvas_highlight.lua, highlights.lua):
the real main.lua and canvas over the stand-ins of tests/smoke_env.lua,
with the fake readers of tests/page_reader.lua: a flowing book (EPUB) and
a PDF, whose fake documents (tests/fake_document.lua) have text.

The tool shows only beside a page the reader shows; a stroke over words
makes a KOReader highlight and a locked group of see-through rectangles
under the ink; a stroke over no text or over the same words again makes
nothing; undo and redo take both away and bring both back; a Select tap
picks the group, whose menu removes it or shows its text; the reader's
overlay leaves the rectangles out. A highlight made by hand in the reader
shows in the canvas like one of the tool, follows a colour changed in the
reader, goes when deleted there, and Remove highlight in the canvas
removes it from KOReader, undo gives it back with its note. A page only
looked at or only highlighted writes no file from the canvas; a moment
after it closed the pages with highlights (highlight_pages.lua) write the
note of a highlighted page and bring a written copy in step. A note of
another layout shows its copy as it was, with no tool and no Remove. A
reader without highlights gets no tool and the note keeps its copy.
Parentheses written with the pen around words make the same highlight, and
undo brings the two strokes back. Run on its own:

  luajit tests/smoke_highlight.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_highlight.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Canvas = require("kobodraw.canvas_widget")
local FlowingPage = require("kobodraw.flowing_page")
local HighlightPages = require("kobodraw.highlight_pages")
local Highlights = require("kobodraw.highlights")
local Messages = require("kobodraw.messages")
local PageBackdrop = require("kobodraw.page_backdrop")
local PageNotes = require("kobodraw.page_notes")
local PageOverlay = require("kobodraw.page_overlay")
local PageReader = dofile(tests_dir .. "/page_reader.lua")

local close, has_text = PageReader.close, PageReader.has_text

-- A reader of `kind` ("epub" or "pdf") with the plugin attached.
local function open_book(kind)
    local file = Env.data_dir .. (kind == "epub" and "/Novel.epub" or "/Paper.pdf")
    io.open(file, "wb"):close()
    local reader = PageReader.new_reader(Env, { file = file, page = 3, title = kind, epub = kind == "epub" })
    Env.ReaderUI.instance = reader
    local view = reader.view
    view.view_modules = {}
    function view:registerViewModule(name, widget)
        widget.view = self
        widget.ui = reader
        self.view_modules[name] = widget
    end
    local plugin = KoboDraw:new{ ui = reader }
    plugin.shared.settings:set("page_notes", "page")
    plugin:open_book()
    -- The pen swipe opens the canvas: the pen writing on the page is off.
    plugin.shared.settings:set("pen_on_page", false)
    plugin:onReaderReady()
    return reader, plugin
end

-- Opens the page canvas with a pen swipe and moves the view so the page
-- shows from its top, its left edge 120 units right of the screen's (the
-- left edge of the screen is the bars' corner column).
local function pen_swipe(reader)
    Env.pen_down(500, 400)
    Env.pen_move(300, 400)
    Env.pen_up(100, 400)
    reader:gesture{ ges = "swipe", direction = "west", time = Env.clock,
        pos = { x = 500, y = 400 }, end_pos = { x = 100, y = 400 } }
    Env.tick()
    local c = Canvas.current()
    if c then
        c.view.x, c.view.y = -120, 0
        c:full_repaint("partial")
        Env.tick()
    end
    return c
end

-- A stroke through note points { x, y, ... } of the open note.
local function stroke(c, pts)
    local s = {}
    for i = 1, #pts, 2 do
        s[i], s[i + 1] = c.view:to_screen(pts[i], pts[i + 1])
    end
    Env.stroke(s)
    Env.tick()
    Env.check_errors()
end

local function highlight(c, pts)
    c:on_button("highlighter")
    stroke(c, pts)
end

local function rgb(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return { p.r, p.g, p.b }
end

-- The colour of the canvas at a note point.
local function at(c, x, y)
    local sx, sy = c.view:to_screen(x, y)
    return rgb(c.canvas_bb, math.floor(sx), math.floor(sy))
end

-- The reader's highlights but `own` (the hand-made one each book starts
-- with), in KOReader's order.
local own
local function made(reader)
    local out = {}
    for _, a in ipairs(reader.annotation.annotations) do
        if a.drawer and a ~= own then
            out[#out + 1] = a
        end
    end
    return out
end

-- The note's highlight rectangles; those of the highlight `of` only when
-- given.
local function rects(note, of)
    local out = {}
    for _, el in ipairs(note.elements) do
        local d = Highlights.data(el)
        if d and (not of or Highlights.id(d) == Highlights.id(of)) then
            out[#out + 1] = el
        end
    end
    return out
end

local function undo(c)
    c:on_button("undo")
    Env.advance(1)
    Env.tick()
end

local function redo(c)
    c:on_button("redo")
    Env.advance(1)
    Env.tick()
end

-- Opens the selection's menu and returns its entries' texts.
local function menu(c)
    c:open_selection_menu()
    Env.tick()
    local m = Env.top()
    T.eq(m.kind, "buttons", "the menu opened")
    local out = {}
    for i, row in ipairs(m.buttons) do
        out[i] = row[1].text
    end
    return out
end

local function has(list, v)
    for _, x in ipairs(list) do
        if x == v then
            return true
        end
    end
    return false
end

-- The flowing book ------------------------------------------------------

local reader, plugin = open_book("epub")
local store = plugin.shared.store
local doc = reader.document
-- A highlight the owner made by hand in the reader on page 3, line 5,
-- word 2, with a note typed on it.
own = { pos0 = "/p[3]/l[5]/w[2].0", pos1 = "/p[3]/l[5]/w[2].1", text = "own", page = "/p[3]/l[5]/w[2].0",
    drawer = "lighten", color = "red", datetime = "2026-01-01 00:00:00", note = "typed in KOReader" }
table.insert(reader.annotation.annotations, own)

local note_id

T.case("EPUB: the tool shows beside the page, not in an ordinary note", function()
    local c = pen_swipe(reader)
    T.truthy(c and c.pages, "a page canvas")
    T.truthy(c:toolbar_state().can_highlight, "the Highlighter is on the top bar")
    close(c)
    plugin:new_note()
    Env.tick()
    c = Canvas.current()
    T.falsy(c:toolbar_state().can_highlight, "not in an ordinary note")
    close(c)
end)

T.case("EPUB: a hand-made highlight shows in the canvas; the page only looked at writes no file", function()
    local c = pen_swipe(reader)
    local rs = rects(c.note, own)
    T.eq(#rs, 1, "its line")
    -- Line 5's second word: x 42..570, y 126..138 (fake_document.lua).
    T.same({ rs[1].x, rs[1].y, rs[1].width, rs[1].height }, { 42, 126, 528, 12 })
    T.eq(rs[1].backgroundColor, "#FF3300")
    T.eq(Highlights.data(rs[1]).note, "typed in KOReader")
    T.same(at(c, 36, 132), { 0xFF, 0xFF, 0xFF }, "white before the word")
    T.same(at(c, 300, 124), { 0xFF, 0xFF, 0xFF }, "no outline")
    T.falsy(c.note:can_undo(), "not an undo step")
    T.eq(doc._document.page, 1, "crengine is back where it was")
    local id, book = c.note.id, c.pages.book
    close(c)
    T.falsy(store:exists(id), "no file")
    T.eq(store:book_pages(book, FlowingPage.layout(doc))[3], nil, "not a page with notes")
end)

T.case("EPUB: a stroke over words makes a KOReader highlight and see-through rectangles under the ink", function()
    local c = pen_swipe(reader)
    -- Ink first, so the rectangles must go under it.
    c:on_button("pen")
    stroke(c, { 100, 400, 300, 404, 560, 400 })
    local ink = c.note.elements[#c.note.elements]
    -- Lines 7 and 8 of page 3 (y 174..186 and 198..210), drawn
    -- backwards from line 8's second word to line 7's second word.
    local t0 = os.clock()
    highlight(c, { 400, 204, 300, 194, 300, 180 })
    local items = made(reader)
    T.eq(#items, 1, "one KOReader highlight")
    local it = items[1]
    T.eq(it.text, "p3l7w2 p3l8w1 p3l8w2")
    T.eq(it.pos0, "/p[3]/l[7]/w[2].0", "in reading order")
    T.eq(it.pos1, "/p[3]/l[8]/w[2].1")
    T.eq(it.color, "yellow", "black ink gives yellow")
    T.eq(it.drawer, "lighten")
    local rs = rects(c.note, it)
    T.eq(#rs, 2, "one rectangle per line")
    T.eq(c.note.elements[1], rects(c.note, own)[1], "the hand-made one at the bottom")
    T.eq(c.note.elements[2], rs[1], "then the new one")
    T.eq(c.note.elements[4], ink, "the ink on top")
    T.same({ rs[1].x, rs[1].y, rs[1].width, rs[1].height }, { 42, 174, 528, 12 })
    T.same({ rs[2].x, rs[2].y, rs[2].width, rs[2].height }, { 20, 198, 550, 12 })
    T.same(Highlights.data(rs[1]), Highlights.data_of(it), "the whole annotation")
    T.truthy(rs[1].locked and rs[2].locked)
    T.eq(rs[1].groupIds[1], rs[2].groupIds[1])
    -- Multiplied into the page: the dark word stays dark, white turns
    -- yellow, and no outline.
    local function dark(p)
        return p[1] < 0x20 and p[2] < 0x20 and p[3] < 0x20
    end
    T.truthy(dark(at(c, 500, 180)), "the text shows through")
    T.truthy(dark(at(c, 100, 204)))
    T.same(at(c, 36, 204), { 0xFF, 0xFF, 0x33 }, "the gap between two words is yellow")
    T.same(at(c, 300, 172), { 0xFF, 0xFF, 0xFF }, "no outline above the line")
    T.eq(doc._document.page, 1, "crengine is back where it was")
    T.truthy(os.clock() - t0 < 2)
    note_id = c.note.id
    close(c)
end)

T.case("EPUB: in the reader the overlay paints the ink but not the rectangles", function()
    local screen = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BBRGB32)
    FlowingPage.draw(doc, 3, screen)
    local page = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BBRGB32)
    page:blitFrom(screen, 0, 0, 0, 0, 600, 800)
    for _, m in pairs(reader.view.view_modules) do
        m:paintTo(screen, 0, 0)
    end
    T.truthy(Env.differing(screen, page, 0, 390, 600, 20) > 0, "the ink is painted")
    T.eq(Env.differing(screen, page, 0, 120, 600, 100), 0, "nothing on the highlighted lines")
    screen:free()
    page:free()
end)

T.case("EPUB: no text, or the same words again, make nothing", function()
    local c = pen_swipe(reader)
    T.eq(c.note.id, note_id)
    local n, count = #c.note.elements, #reader.annotation.annotations
    highlight(c, { 5, 300, 15, 500 })
    T.truthy(has_text(Messages.no_text_to_highlight()), "the owner is told")
    Env.dismiss("info")
    T.eq(#c.note.elements, n)
    highlight(c, { 300, 180, 400, 204 })
    T.eq(#c.note.elements, n, "no second group")
    T.eq(#reader.annotation.annotations, count, "no second highlight")
    -- Over the hand-made highlight's word exactly: nothing either.
    highlight(c, { 150, 132, 200, 132 })
    T.eq(#reader.annotation.annotations, count, "the owner's highlight is not doubled")
    close(c)
end)

T.case("EPUB: undo takes both away, redo brings both back", function()
    local c = pen_swipe(reader)
    c.state.color = "#e03131"
    highlight(c, { 300, 228, 25, 228 })
    T.eq(#made(reader), 2)
    local red = made(reader)[2]
    T.eq(red.color, "red")
    T.eq(red.text, "p3l9w1 p3l9w2")
    -- The gap between the words (x 32..42) is red over white.
    T.same(at(c, 36, 230), { 0xFF, 0x33, 0x00 }, "multiplied into the white page")
    local stamp = red.datetime
    undo(c)
    T.eq(#made(reader), 1, "undo deletes the KOReader highlight")
    T.eq(#rects(c.note), 3)
    redo(c)
    T.eq(#made(reader), 2, "redo makes it again")
    T.eq(made(reader)[2].datetime, stamp, "with its time")
    T.eq(made(reader)[2].color, "red")
    T.eq(#rects(c.note), 4)
    T.same(at(c, 36, 230), { 0xFF, 0x33, 0x00 }, "shown again")
    close(c)
end)

T.case("EPUB: a Select tap picks the group; its menu removes it or shows its text, and has no Unlock", function()
    local c = pen_swipe(reader)
    c:on_button("select")
    local sx, sy = c.view:to_screen(300, 228)
    Env.pen_tap(sx, sy)
    Env.advance(1)
    T.truthy(c.selection and c.selection:is_locked(), "a locked selection")
    T.eq(#c.selection:elements(), 1)
    T.truthy(Highlights.is(c.selection:elements()[1]))
    local entries = menu(c)
    T.truthy(has(entries, "Remove highlight"), "Remove highlight")
    T.truthy(has(entries, "Show the text"), "Show the text")
    T.truthy(has(entries, "Send to computer"))
    T.falsy(has(entries, "Unlock"), "no Unlock")
    T.falsy(has(entries, "Delete"), "no Delete")
    Env.press_top("Show the text")
    Env.tick()
    local viewer = Env.widgets_of("textviewer")
    T.eq(viewer[#viewer].text, "p3l9w1 p3l9w2")
    Env.dismiss("textviewer")
    -- Erasing over it, and Clear, leave it.
    c:on_button("eraser")
    stroke(c, { 150, 220, 300, 236, 450, 220 })
    T.eq(#rects(c.note), 4, "the eraser passes over it")
    c:on_button("select")
    Env.pen_tap(sx, sy)
    Env.advance(1)
    menu(c)
    Env.press_top("Remove highlight")
    Env.advance(1)
    Env.tick()
    T.eq(#rects(c.note), 3)
    T.eq(#made(reader), 1, "its KOReader highlight went too")
    undo(c)
    T.eq(#rects(c.note), 4, "one undo step brings it back")
    T.eq(#made(reader), 2)
    close(c)
end)

T.case("EPUB: the hand-made one: changed in the reader it changes, removed in the canvas it leaves KOReader, undo gives it back", function()
    own.color = "blue"
    own.drawer = "underscore"
    local c = pen_swipe(reader)
    local rs = rects(c.note, own)
    T.eq(#rs, 1)
    T.eq(rs[1].backgroundColor, "#0066FF", "the colour changed in the reader")
    T.same({ rs[1].y, rs[1].height }, { 136, 2 }, "an underline")
    T.falsy(c.note:can_undo(), "not an undo step")
    c:on_button("select")
    local sx, sy = c.view:to_screen(300, 137)
    Env.pen_tap(sx, sy)
    Env.advance(1)
    T.truthy(c:selected_highlight(), "the underline selects")
    menu(c)
    Env.press_top("Show the text")
    Env.tick()
    local viewer = Env.widgets_of("textviewer")
    T.truthy(viewer[#viewer].text:find("typed in KOReader", 1, true), "with the KOReader note")
    Env.dismiss("textviewer")
    c:on_button("select")
    Env.pen_tap(sx, sy)
    Env.advance(1)
    menu(c)
    Env.press_top("Remove highlight")
    Env.advance(1)
    Env.tick()
    local function find_own()
        for _, a in ipairs(reader.annotation.annotations) do
            if a.datetime == own.datetime and a.pos0 == own.pos0 then
                return a
            end
        end
    end
    T.eq(find_own(), nil, "gone from KOReader")
    T.eq(#rects(c.note, own), 0)
    undo(c)
    local back = find_own()
    T.truthy(back, "undo gives it back")
    T.eq(back.note, "typed in KOReader", "with its note")
    T.same({ back.color, back.drawer, back.text, back.page }, { "blue", "underscore", "own", own.page })
    T.eq(#rects(c.note, own), 1)
    own = back
    close(c)
end)

T.case("EPUB: a highlight deleted in the reader leaves the copy when the page shows, not as an undo step", function()
    local red = made(reader)[2]
    for i, a in ipairs(reader.annotation.annotations) do
        if a == red then
            table.remove(reader.annotation.annotations, i)
        end
    end
    local count = #reader.annotation.annotations
    local c = pen_swipe(reader)
    T.eq(#rects(c.note, red), 0, "its rectangle left the copy")
    T.eq(#rects(c.note), 3)
    T.falsy(c.note:can_undo(), "no undo step")
    T.eq(#reader.annotation.annotations, count, "nothing made or deleted in KOReader")
    close(c)
    -- Only looked at: the canvas leaves the file as it was, and a moment
    -- later the pages with highlights (highlight_pages.lua) bring its
    -- copy in step with KOReader, for the Mac.
    T.eq(#rects(store:load(note_id)), 4, "the canvas wrote nothing")
    Env.advance(HighlightPages.WAIT)
    for __ = 1, 20 do
        Env.advance(HighlightPages.STEP)
    end
    T.eq(#rects(store:load(note_id)), 3, "the pass did")
end)

T.case("EPUB: a note of another layout shows its copy as it was, with no tool and no Remove", function()
    -- The picture of its page, written once no canvas is open.
    for __ = 1, 3 do
        Env.advance(PageNotes.PICTURE_WAIT)
        Env.tick()
    end
    T.truthy(store:page_picture(store:load(note_id)), "the picture of its page")
    PageNotes.open_other(plugin, note_id)
    Env.tick()
    local c = Canvas.current()
    T.truthy(c and not c.pages, "opened without the book's pages")
    T.falsy(c:toolbar_state().can_highlight)
    T.eq(#rects(c.note), 3, "the copy in its file, as it was")
    c:on_button("select")
    local sx, sy = c.view:to_screen(300, 180)
    Env.pen_tap(sx, sy)
    Env.advance(1)
    local entries = menu(c)
    T.falsy(has(entries, "Remove highlight"), "no Remove highlight")
    T.truthy(has(entries, "Show the text"))
    close(c)
    Env.dismiss("info")
end)

T.case("EPUB: a reader without highlights gets no tool and the note keeps its copy", function()
    local annotation = reader.annotation
    reader.annotation = nil
    local c = pen_swipe(reader)
    T.falsy(c:toolbar_state().can_highlight)
    local n = #rects(c.note)
    T.truthy(n > 0)
    c:on_button("highlighter")
    stroke(c, { 100, 300, 300, 300 })
    T.eq(#rects(c.note), n)
    close(c)
    reader.annotation = annotation
end)

T.case("EPUB: an old note file without the copy costs no highlight", function()
    local saved = store:load(note_id)
    local keep = {}
    for _, el in ipairs(saved.elements) do
        if not Highlights.is(el) then
            keep[#keep + 1] = el
        end
    end
    saved.elements = keep
    saved:reindex()
    store:save(saved)
    local count = #reader.annotation.annotations
    local c = pen_swipe(reader)
    T.eq(#reader.annotation.annotations, count, "KOReader keeps every highlight")
    T.eq(#rects(c.note), 3, "the copy is back")
    close(c)
end)

T.case("EPUB: a page only highlighted with the tool writes no file either", function()
    local c = pen_swipe(reader)
    PageReader.key("RPgFwd")
    T.eq(c.note.page.n, 4)
    highlight(c, { 100, 180, 300, 180 })
    T.eq(#rects(c.note), 1)
    local id, book = c.note.id, c.pages.book
    close(c)
    T.falsy(store:exists(id), "no file")
    T.eq(store:book_pages(book, FlowingPage.layout(doc))[4], nil, "not a page with notes")
    -- A moment later the pass writes the page's note for the Mac: empty,
    -- so listed nowhere.
    Env.advance(HighlightPages.WAIT)
    for __ = 1, 20 do
        Env.advance(HighlightPages.STEP)
    end
    local p4 = store:book_pages(book, FlowingPage.layout(doc))[4]
    T.truthy(p4 and p4.empty, "an empty note of page 4")
    -- It is there at the next look, from KOReader.
    reader.page = 4
    c = pen_swipe(reader)
    T.eq(c.note.page.n, 4)
    T.eq(#rects(c.note), 1)
    close(c)
    reader.page = 3
end)

-- The PDF ---------------------------------------------------------------

reader, plugin = open_book("pdf")
doc = reader.document

T.case("PDF: a stroke over words makes a highlight with pboxes; the scan has no text", function()
    own = { pos0 = { x = 30, y = 185, page = 3 }, pos1 = { x = 60, y = 185, page = 3 }, text = "5.0", page = 3,
        drawer = "strikeout", color = "green", datetime = "2026-01-01 00:00:00" }
    table.insert(reader.annotation.annotations, own)
    local c = pen_swipe(reader)
    T.truthy(c:toolbar_state().can_highlight)
    local k = c.note.page.w / PageBackdrop.size(doc, 3).w
    local o = rects(c.note, own)
    T.eq(#o, 1, "the hand-made one shows")
    T.near(o[1].y, 180 * k + (10 * k - 2) / 2, 1e-6, "a line through the word")
    T.eq(o[1].backgroundColor, "#00AA66")
    -- Over the first two words of line 2 (native y 90..100), then on.
    highlight(c, { 100 * k, 95 * k, 30 * k, 95 * k, 5 * k, 95 * k })
    local items = made(reader)
    T.eq(#items, 1)
    local it = items[1]
    T.eq(it.text, "2.0 2.1")
    T.eq(it.page, 3)
    T.same({ it.pos0.x, it.pos0.y, it.pos0.page }, { 30, 95, 3 })
    T.same(it.pboxes, { { x = 20, y = 90, w = 120, h = 10 } })
    local rs = rects(c.note, it)
    T.eq(#rs, 1)
    T.near(rs[1].x, 20 * k, 1e-9)
    T.near(rs[1].width, 120 * k, 1e-9)
    T.same(Highlights.data(rs[1]).pboxes, { { x = 20, y = 90, w = 120, h = 10 } })
    -- The gap between the words (native 70..90) turns yellow.
    local px = at(c, 80 * k, 95 * k)
    T.truthy(px[1] > 0xF0 and px[2] > 0xF0 and px[3] < 0x60, "yellow between the words")
    undo(c)
    T.eq(#made(reader), 0)
    redo(c)
    T.eq(#made(reader), 1)
    T.eq(made(reader)[1].pboxes[1].w, 120, "with its pboxes")
    close(c)
    doc.scan = true
    c = pen_swipe(reader)
    highlight(c, { 100 * k, 95 * k, 5 * k, 95 * k })
    T.truthy(has_text(Messages.no_text_to_highlight()), "a scan has no text")
    Env.dismiss("info")
    T.eq(#made(reader), 1)
    close(c)
    doc.scan = false
    T.eq(reader.annotation.annotations[1], own, "the hand-made one stays")
end)

T.case("PDF: one page at a time, a highlight after a page turn is the new page's", function()
    local c = pen_swipe(reader)
    PageReader.key("RPgFwd")
    T.eq(c.note.page.n, 4)
    local k = c.note.page.w / PageBackdrop.size(doc, 4).w
    highlight(c, { 100 * k, 125 * k, 160 * k, 125 * k })
    local it = made(reader)[#made(reader)]
    T.eq(it.page, 4)
    T.eq(it.text, "3.1 3.2")
    T.eq(#rects(c.note), 1, "page 4's only")
    close(c)
end)

T.case("PDF, all pages on one canvas: the stroke is the page's it starts on; the pages in view show theirs", function()
    plugin.shared.settings:set("page_notes", "column")
    local before = #made(reader)
    Env.pen_down(500, 400)
    Env.pen_move(300, 400)
    Env.pen_up(100, 400)
    reader:gesture{ ges = "swipe", direction = "west", time = Env.clock,
        pos = { x = 500, y = 400 }, end_pos = { x = 100, y = 400 } }
    Env.tick()
    local c = Canvas.current()
    T.truthy(c.column, "a column of pages")
    T.eq(#rects(c.column.held[4].note), 1, "page 4, in view, shows its highlight")
    c:on_button("highlighter")
    local px, py, pw = c.column.layout:screen_rect(4, c:column_view())
    local s = pw / 300
    -- From line 1 of page 4 (native y 60..70), word 1, up across the gap
    -- into page 3.
    local sx, sy = px + 110 * s, py + 65 * s
    Env.stroke({ sx, sy, px + 40 * s, sy, px + 40 * s, py - 60 })
    Env.tick()
    T.eq(c.note.page.n, 4, "page 4 became the active page")
    T.eq(#made(reader), before + 1)
    local it = made(reader)[#made(reader)]
    T.eq(it.page, 4)
    T.eq(it.text, "1.0 1.1", "only page 4's words")
    T.eq(#rects(c.column.held[3].note), 2, "page 3 shows only its own two")
    T.eq(#rects(c.note), 2)
    close(c)
    plugin.shared.settings:set("page_notes", "page")
end)

T.case("the pen on the page as a highlighter: words get a KOReader highlight and no ink, the margin nothing, the eraser still erases ink", function()
    own = nil
    reader, plugin = open_book("epub")
    Env.dismiss("buttons")
    Env.UIManager:show(reader)
    local settings, words = plugin.shared.settings, reader.document
    local entry = plugin:book_menu_items()[4]
    T.eq(entry.text, "Pen highlights on the page")
    T.falsy(entry.enabled_func(), "only while the pen writes on the page")
    settings:set("pen_on_page", true)
    plugin:pen_settings_changed()
    T.truthy(entry.enabled_func())
    T.falsy(entry.checked_func(), "off from the start")
    entry.callback()
    T.truthy(entry.checked_func())
    reader:handleEvent(require("ui/event"):new("GotoPage", 12))
    local store, book = plugin.shared.store, plugin:open_book()
    -- No note of the owner's, so highlights alone make no page notes.
    for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
    local sheet = store:find_book(book)
    if sheet then store:delete(sheet) end
    local layout = FlowingPage.layout(words)
    local function pen(points)
        Env.pen_down(points[1], points[2])
        for i = 3, #points, 2 do Env.pen_move(points[i], points[i + 1]) end
        Env.pen_up(points[#points - 1], points[#points])
        Env.tick()
        Env.advance(3)
        Env.tick()
    end
    local before = #made(reader)
    settings:set("color", "#e03131")
    -- Page 12, line 5 at y 126..138: word 1 at 20..68, word 2 from 78 on.
    pen({ 30, 132, 200, 133, 400, 132 })
    local list = made(reader)
    T.eq(#list, before + 1, "one highlight")
    local item = list[#list]
    T.eq(item.pos0, "/p[12]/l[5]/w[1].0")
    T.eq(item.pos1, "/p[12]/l[5]/w[2].1")
    T.eq(item.color, "red", "in the pen's colour")
    T.eq(store:book_pages(book, layout)[12], nil, "nothing in a note")
    T.eq(next(PageOverlay.of(reader).held), nil, "and none held")
    pen({ 30, 132, 200, 133, 400, 132 })
    T.eq(#made(reader), before + 1, "the same words again: no second one")
    local from = #Env.widgets + 1
    pen({ 2, 300, 8, 340 })
    T.eq(#made(reader), before + 1, "nothing in the margin")
    T.eq(#Env.widgets_of("info", from), 1, "said once")
    T.eq(Env.widgets_of("info", from)[1].text, Messages.no_text_to_highlight())
    Env.dismiss("info")
    -- The book is laid out again while the pen is down: said, nothing made.
    from = #Env.widgets + 1
    Env.pen_down(30, 180)
    Env.pen_move(400, 180)
    reader.rolling.rendering_state = 1
    Env.pen_up(400, 180)
    Env.tick()
    T.eq(#Env.widgets_of("info", from), 1)
    T.eq(Env.widgets_of("info", from)[1].text, Messages.highlight_relaid())
    reader.rolling.rendering_state = nil
    Env.dismiss("info")
    Env.advance(3)
    -- KOReader does not keep it: said.
    local save = reader.highlight.saveHighlight
    reader.highlight.saveHighlight = function() error("not kept") end
    from = #Env.widgets + 1
    pen({ 30, 180, 200, 180, 400, 180 })
    reader.highlight.saveHighlight = save
    T.eq(#Env.widgets_of("info", from), 1)
    T.eq(Env.widgets_of("info", from)[1].text, Messages.highlight_not_kept())
    T.eq(#made(reader), before + 1)
    Env.dismiss("info")
    -- Back to writing: ink, which the eraser end erases also in highlight mode.
    T.truthy(plugin:onKoboDrawPagePen(), "the Dispatcher action")
    Env.dismiss("info")
    pen({ 200, 400, 300, 420 })
    T.eq(#made(reader), before + 1)
    local p = store:book_pages(book, layout)[12]
    T.truthy(p and not p.empty, "a stroke in the note")
    plugin:onKoboDrawPagePen()
    Env.dismiss("info")
    Env.pen_tool = 2
    pen({ 200, 400, 300, 420 })
    Env.pen_tool = 1
    T.truthy(store:book_pages(book, layout)[12].empty, "erased")
    -- A reader without highlights: the pen writes and the entry is not there.
    local annotation = reader.annotation
    reader.annotation = nil
    T.eq(plugin:book_menu_items()[4], nil)
    pen({ 200, 400, 300, 420 })
    T.falsy(store:book_pages(book, layout)[12].empty, "written")
    reader.annotation = annotation
    settings:set("page_pen", "write")
    settings:set("pen_on_page", false)
    plugin:pen_settings_changed()
    Env.check_errors()
end)

-- Parentheses around words, on both kinds of book: marks { kind, x, y },
-- in note units of page 3, and the words between them.
local function parentheses(kind, marks, text, h)
    T.case(kind .. ": parentheses in the canvas make a highlight, one undo brings the two strokes back, redo makes it again", function()
        own = nil
        reader, plugin = open_book(kind)
        reader.annotation.annotations = {}
        local settings = plugin.shared.settings
        local store, book = plugin.shared.store, plugin:open_book()
        for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
        local c = pen_swipe(reader)
        c:on_button("pen")
        local function write(m)
            stroke(c, T.paren(m[1], m[2], m[3], h))
        end
        local function ink()
            local n = 0
            for _, el in ipairs(c.note.elements) do
                if el.type == "freedraw" then n = n + 1 end
            end
            return n
        end
        settings:set("paren_highlights", false)
        write(marks[1])
        write(marks[2])
        T.eq(#made(reader), 0, "nothing with the setting off")
        T.eq(ink(), 2)
        undo(c)
        settings:set("paren_highlights", true)
        T.eq(ink(), 1, "one alone is ink")
        write(marks[2])
        local list = made(reader)
        T.eq(#list, 1, "a KOReader highlight")
        T.eq(list[1].text, text)
        T.eq(ink(), 0, "the two strokes went")
        T.truthy(#rects(c.note, list[1]) >= 1, "and it shows")
        undo(c)
        T.eq(#made(reader), 0, "one undo removes it from KOReader")
        T.eq(#rects(c.note), 0)
        T.eq(ink(), 2, "and brings both strokes back")
        redo(c)
        T.eq(#made(reader), 1, "redo makes it again")
        T.eq(made(reader)[1].text, text)
        T.eq(ink(), 0)
        -- The same words again: ink, no second highlight.
        write(marks[2])
        write(marks[1])
        T.eq(#made(reader), 1)
        T.eq(ink(), 2, "the ink stays")
        -- Bars around words, and marks of the highlighter tool.
        undo(c)
        undo(c)
        stroke(c, { marks[1][2], marks[1][3] - 10, marks[1][2], marks[1][3], marks[1][2], marks[1][3] + 10 })
        stroke(c, { marks[2][2], marks[2][3] - 10, marks[2][2], marks[2][3], marks[2][2], marks[2][3] + 10 })
        T.eq(#made(reader), 1, "bars do nothing")
        T.eq(ink(), 2)
        close(c)
        -- An ordinary note: plain ink.
        plugin:new_note()
        Env.tick()
        c = Canvas.current()
        c:on_button("pen")
        write(marks[1])
        write(marks[2])
        T.eq(#made(reader), 1, "nothing in an ordinary note")
        T.eq(ink(), 2)
        close(c)
    end)
end
-- Page 3, line 7 at y 174..186 and line 8 at 198..210: word 1 at 20..32,
-- word 2 at 42..570 (fake_document.lua).
parentheses("epub", { { "(", 14, 180 }, { ")", 37, 204 } }, "p3l7w1 p3l7w2 p3l8w1", 16)
do
    local k = 600 / 300
    -- Line 2 (y 90..100), its second and third word (90..140, 160..210).
    parentheses("pdf", { { "(", 85 * k, 95 * k }, { ")", 215 * k, 95 * k } }, "2.1 2.2", 13 * k)
end

T.case("a ( written on the page in the reader and its ) in the canvas make one highlight", function()
    own = nil
    reader, plugin = open_book("epub")
    reader.annotation.annotations = {}
    Env.UIManager:show(reader)
    local store, book = plugin.shared.store, plugin:open_book()
    for __, id in ipairs(store:book_page_ids(book)) do store:delete(id) end
    plugin.shared.settings:set("pen_on_page", true)
    plugin:pen_settings_changed()
    Env.stroke(T.paren("(", 14, 180, 16))
    Env.tick()
    Env.advance(3)
    plugin.shared.settings:set("pen_on_page", false)
    plugin:pen_settings_changed()
    local c = pen_swipe(reader)
    T.eq(#c.note.elements, 1, "the ( is in the canvas")
    c:on_button("pen")
    stroke(c, T.paren(")", 37, 204, 16))
    T.eq(#made(reader), 1)
    T.eq(made(reader)[1].text, "p3l7w1 p3l7w2 p3l8w1")
    T.eq(#c.note.elements, #rects(c.note), "no ink left")
    close(c)
end)

T.report()
