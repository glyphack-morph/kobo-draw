--[[
Notes beside a page of a flowing book (flowing_page.lua) in the real
KOReader reader: run inside a real KOReader build started headless on
test.epub (make_epub.lua; tests/real/run.sh writes it and installs the
plugin and a user patch that loads this file). It drives the real
ReaderUI, crengine, the real Input path and the plugin (drive.lua), then
quits with status 0 when every check passed. Screenshots go to
$KOBODRAW_REAL_OUT.

Checks: the page under the canvas is the reader's own page pixel for
pixel at zoom 1; a pen swipe opens the note and a finger swipe turns the
page; ink shows over the page in the reader; the page keys in both ways of
the setting; after a layout change the old ink is drawn at its words only
(reflow.lua checks where), its note
opens on the lines of its page and a new note of the same page number
is a note of its own, and once the old layout is back its ink is drawn
again; the note's anchor (where its page is in the text) finds the page
of the new layout that holds the old page's start, by crengine's own text
and xpointers, shows the grey flag there, lists the note at that page,
and Draw on this page there asks first and opens the old note on its
lines; a page of text gets its lines (page_lines.lua), the one with a picture
in the book a picture; two pages side by side and a book being laid out again
open nothing and say why (scroll.lua has scroll mode). Times of opening the
canvas are logged (run.sh's reader.lua logs the
same for a PDF).
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local T = D.T
local Screen = Device.screen
local note, shot, wait, contact, key = D.note, D.shot, D.wait, D.contact, D.key
local TOOL_FINGER, TOOL_PEN = D.TOOL_FINGER, D.TOOL_PEN

-- The page the runs start on: well inside the book, away from a chapter
-- start.
local START = 12

local function cur_ui()
    return require("apps/reader/readerui").instance
end

-- The screen as the reader shows it now, repainted whole.
local function grab(ui)
    UIManager:setDirty(ui, "full")
    return D.grab()
end

-- Pixels that differ at all between a rect of a at (ax, ay) and of b at
-- (bx, by).
local function exact_diff(a, ax, ay, b, bx, by, w, h)
    local n = 0
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local p = a:getPixel(ax + x, ay + y):getColorRGB32()
            local q = b:getPixel(bx + x, by + y):getColorRGB32()
            if p.r ~= q.r or p.g ~= q.g or p.b ~= q.b then n = n + 1 end
        end
    end
    return n
end

local function ms(t0)
    return time.to_s(time.monotonic() - t0) * 1000
end

-- The InfoMessage over everything with this text, closed; true when one
-- showed.
local function told(text)
    for i = #UIManager._window_stack, 1, -1 do
        local w = UIManager._window_stack[i].widget
        if w.text == text then
            UIManager:close(w)
            return true
        end
    end
    return false
end

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local plugin = ui.kobodraw
    local Canvas = require("kobodraw.canvas_widget")
    local FlowingPage = require("kobodraw.flowing_page")
    local Messages = require("kobodraw.messages")
    local PageLines = require("kobodraw.page_lines")
    local PageNotes = require("kobodraw.page_notes")
    local PageOverlay = require("kobodraw.page_overlay")
    local settings, store = plugin.shared.settings, plugin.shared.store
    local book = plugin:open_book()
    settings:set("page_notes", "page")
    -- Layout changes below render the whole book at once, in this ReaderUI;
    -- the last check turns KOReader's partial rerendering on again.
    ui.rolling.partial_rerendering = false
    ui.document:enablePartialRerendering(false)

    local function page_texts()
        local out = {}
        for i, it in ipairs(PageOverlay.page_items(plugin:page_notes_opts())) do out[i] = it.text end
        return out
    end

    -- The crengine page n by itself, the view's size, in the screen's type.
    local function page_alone(n)
        local bb = Blitbuffer.new(SW, SH, Screen.bb:getType())
        FlowingPage.draw(ui.document, n, bb)
        return bb
    end

    -- Checks lines against page n by what crengine selects from one end of
    -- each to the other, and that nothing of the page's text is left out.
    local function same_as_page(n, lines)
        local cre = ui.document._document
        local all = {}
        local ok, err = FlowingPage.on_page(ui.document, n, function()
            for i, l in ipairs(lines) do
                T.truthy(i == 1 or l.y > lines[i - 1].y, "not from top to bottom")
                local y = l.y + l.h / 2
                local got = cre:getTextFromPositions(l.x + 1, y, l.x + l.w - 1, y, false, false)
                local text = l.text:gsub("%-$", "")
                -- crengine gives a word broken at either end whole.
                T.truthy(got and got.text:find(text, 1, true), "line " .. i .. " of page " .. n .. ": " .. text)
                all[i] = l.text:find("%-$") and text or text .. " "
            end
        end)
        cre:clearSelection()
        T.truthy(ok, tostring(err))
        local function letters(t) return (t:gsub("[%s%-]", ""):gsub("\194\173", "")) end
        if n < ui.document:getPageCount() then
            local page = cre:getTextFromXPointers(cre:getPageXPointer(n), cre:getPageXPointer(n + 1), false) or ""
            cre:clearSelection()
            T.eq(letters(table.concat(all)), letters(page), "the text of page " .. n)
        else
            T.truthy(table.concat(all):find("Chapter 6, paragraph 6.", 1, true), "the last paragraph is not on the last page")
        end
        note("page", n, "has", #lines, "lines")
    end

    T.case("the plugin is set up in the reader of an EPUB: the overlay and the pen swipe zones", function()
        T.truthy(FlowingPage.is(ui.document), "not a crengine document")
        T.truthy(ui.view.view_modules[PageOverlay.NAME], "no overlay")
        T.eq(FlowingPage.unready(ui), nil, "page notes unready in page mode")
        note("layout:", FlowingPage.layout(ui.document))
    end)

    T.case("a finger swipe turns the page; a pen swipe opens the page canvas", function()
        local gs = contact(TOOL_FINGER, 0, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(0.5)
        T.eq(ui:getCurrentPage(), START + 1, "the finger swipe did not turn the page: " .. D.names(gs))
        T.eq(Canvas.current(), nil)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        local c = Canvas.current()
        T.truthy(c and c.pages, "no page canvas")
        T.eq(c and c.note.page.n, START)
        if c then
            c:onClose()
            wait(1)
        end
        T.eq(ui:getCurrentPage(), START, "the reader moved")
    end)

    local before = grab(ui)
    local c
    T.case("the page under the canvas is the reader's page pixel for pixel, at zoom 1", function()
        local cre = ui.document._document
        local pos = cre:getCurrentPos()
        c = D.time_open(plugin, "an EPUB page")
        T.eq(cre:getCurrentPos(), pos, "crengine moved")
        T.truthy(c and c.backdrop, "no canvas with the page")
        T.eq(c.view.scale, 1, "not at zoom 1")
        local sx, sy, W, H = c.backdrop:screen_rect(c:shown_view())
        T.same({ sx, sy, W, H }, { math.floor(-SW * 2 / 3 + 0.5), 0, SW, SH }, "the page is not the view slid aside")
        -- The strip of the page on screen, below the corner column, left
        -- of the page's edge line and above the reader's footer.
        local now = D.grab()
        local top, w = D.below_toolbar(c), sx + W - 1
        local h = SH - 80 - top
        local n = exact_diff(now, 0, top, before, -sx, top, w, h)
        note(string.format("%dx%d pixels of the page compared with the reader's: %d differ", w, h, n))
        T.eq(n, 0, "the page under the canvas differs from the reader's")
        now:free()
    end)

    local page_with_ink = START
    local first_id
    T.case("pen strokes go into the note; the page keys turn and come back", function()
        local n0 = #c.note.elements
        contact(TOOL_PEN, 1, SW * 0.05, SH * 0.45, SW * 0.28, SH * 0.55, 12)
        wait(1)
        contact(TOOL_PEN, 1, SW * 0.5, SH * 0.3, SW * 0.9, SH * 0.35, 12)
        wait(1)
        T.eq(#c.note.elements, n0 + 2, "the strokes are not in the note")
        first_id = c.note.id
        shot("flowing-01-canvas-ink")
        key("RPgFwd")
        wait(1)
        T.eq(c.note.page.n, START + 1, "RPgFwd did not turn")
        local now = D.grab()
        local fresh = page_alone(START + 1)
        local top = D.below_toolbar(c)
        T.eq(exact_diff(now, 0, top, fresh, -math.floor(-SW * 2 / 3 + 0.5), top, math.floor(SW / 3) - 2, SH - 80 - top), 0,
            "the next page is not crengine's page")
        now:free()
        fresh:free()
        key("RPgBack")
        wait(1)
        T.eq(c.note.page.n, START)
        T.eq(c.note.id, first_id)
        T.eq(ui:getCurrentPage(), START, "the reader moved")
    end)

    T.case("closing shows the reader with the ink over the page; the lines of the page are written after, no picture", function()
        c:onClose()
        wait(0.5)
        local after = grab(ui)
        shot("flowing-02-reader-ink")
        local dx = math.floor(SW * 2 / 3 + 0.5)
        local rx, ry, rw, rh = math.floor(SW * 0.05) + dx, math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1)
        local ink = D.dark(after, rx, ry, rw, rh) - D.dark(before, rx, ry, rw, rh)
        note("dark pixels added where the stroke is:", ink)
        T.truthy(ink > 200, "no ink over the page")
        after:free()
        local saved = store:load(first_id)
        T.eq(saved and saved.page.layout, FlowingPage.layout(ui.document), "the layout is not in the file")
        wait(PageNotes.PICTURE_WAIT * 3)
        saved = store:load(first_id)
        T.truthy(saved and saved.page.lines, "the note has no lines of its page")
        T.eq(saved.page.picture, nil, "a picture too")
        T.eq(store:page_picture(saved), nil)
        T.eq(#store:folder_files(first_id), 0, "a file beside the note")
        same_as_page(START, saved.page.lines)
        local out = os.getenv("KOBODRAW_REAL_OUT") .. "/picture-timing.png"
        for _, w in ipairs({ { "its lines", PageLines.of }, { "its picture", FlowingPage.write_picture } }) do
            local t0 = time.monotonic()
            for __ = 1, 10 do w[2](ui.document, START, out) end
            note(string.format("%s of a page: %.1f ms", w[1], ms(t0) / 10))
        end
    end)

    T.case("the page with the picture in the book and the one with a footnote at its foot get a picture and no lines, all others are text; one that has a picture keeps it", function()
        local count = ui.document:getPageCount()
        local pic, foot
        for n = 1, count do
            local lines = PageLines.of(ui.document, n)
            if not lines then
                T.eq(foot, nil, "page " .. n .. " is no text either")
                pic, foot = pic or n, pic and n
            elseif n % 10 == 0 or n == count then
                same_as_page(n, lines)
            end
        end
        T.truthy(pic and foot, "less than two pages are a picture")
        note("the picture is on page", pic, "the footnote on page", foot, "of", count)
        local function filled(n, picture)
            local page = store:new_page(os.time(), book, PageNotes.Pages.new(plugin, book):page_block(n))
            page.page.picture = picture
            assert(store:save(page))
            if picture then
                assert(store:write_file(page.id, picture, assert(io.open(os.getenv("KOBODRAW_REAL_OUT") .. "/picture-timing.png", "rb")):read("*a")))
            end
            PageNotes.wake(plugin, page.id)
            wait(PageNotes.PICTURE_WAIT * 3)
            local got = store:load(page.id)
            T.eq(got.page.lines, nil, "lines on page " .. n)
            T.truthy(store:page_picture(got), "no picture of page " .. n)
            T.eq(#store:folder_files(page.id), 1)
            store:delete(page.id)
            return got.page.picture
        end
        filled(pic)
        local old = ("e"):rep(40)
        T.eq(filled(START + 2, old), old, "another picture than it had")
    end)

    T.case("all pages on one canvas: the page keys move by one page, closing goes to the page in the middle", function()
        settings:set("page_notes", "column")
        PageNotes.open(plugin)
        wait(1.5)
        local cc = Canvas.current()
        T.truthy(cc and cc.column, "no column")
        T.eq(cc:middle_page(), START)
        key("RPgFwd")
        wait(1.5)
        T.eq(cc:middle_page(), START + 1, "RPgFwd did not move by one page")
        shot("flowing-03-column")
        cc:onClose()
        wait(1)
        T.eq(ui:getCurrentPage(), START + 1, "the reader is not on the page in the middle")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("KOReader saves the page read to in the canvas while that is open, as it does before sleep", function()
        PageNotes.open(plugin)
        wait(1.5)
        local cc = Canvas.current()
        key("RPgFwd")
        key("RPgFwd")
        wait(1.5)
        T.eq(cc:middle_page(), START + 2)
        local shown = D.grab()
        UIManager:flushSettings()
        local saved = ui.doc_settings:readSetting("last_xpointer")
        T.eq(saved and ui.document:getPageFromXPointer(saved), START + 2, "the place saved")
        wait(1)
        T.eq(Canvas.current(), cc, "the canvas stays")
        T.eq(cc:middle_page(), START + 2, "where it was")
        local now = D.grab()
        T.eq(exact_diff(now, 0, 0, shown, 0, 0, SW, SH), 0, "and nothing on it changed")
        now:free()
        shown:free()
        -- Back to the page the canvas opened on: the reader goes back too.
        key("RPgBack")
        key("RPgBack")
        wait(1.5)
        cc:onClose()
        wait(1)
        T.eq(ui:getCurrentPage(), START, "the reader is not on the page in the middle")
        settings:set("page_notes", "page")
    end)

    T.case("zoomed, the words of the page are drawn again, each where crengine has it", function()
        local PageBackdrop = require("kobodraw.page_backdrop")
        local alone = page_alone(START)
        local b = PageBackdrop.new{ document = ui.document, page = START, w = SW, h = SH }
        -- How much of a word's ink may lie elsewhere: made smaller and
        -- larger again a letter loses its edges.
        for zoom, most in pairs({ [2] = 0.15, [1.7] = 0.15, [0.6] = 0.5 }) do
            local big = Blitbuffer.new(math.floor(SW * zoom + 0.5), math.floor(SH * zoom + 0.5), Screen.bb:getType())
            local t0 = time.monotonic()
            b:render(zoom, 0, 0, big)
            local took = ms(t0)
            T.truthy(b.words and #b.words >= 0.95 * b.words.all, "words left a picture")
            -- Made as large as the page again it is that page.
            local back = Blitbuffer.new(SW, SH, Screen.bb:getType())
            back:fill(Blitbuffer.COLOR_WHITE)
            PageBackdrop.scale_part(big, SW / big:getWidth(), 0, 0, back)
            local worst, which = 0, nil
            for _, w in ipairs(b.words) do
                local dark, off = 0, 0
                for y = w.y, math.min(SH, w.y + w.h) - 1 do
                    for x = w.x, w.x + w.w - 1 do
                        local p, q = alone:getPixel(x, y):getColor8().a, back:getPixel(x, y):getColor8().a
                        dark = dark + (p < 0x40 and 1 or 0)
                        off = off + ((p < 0x40 and q > 0xC0 or p > 0xC0 and q < 0x40) and 1 or 0)
                    end
                end
                if off / dark > worst then worst, which = off / dark, w.text end
            end
            note(string.format("zoom %.1f: %d of %d words, %.1f ms; worst word %s, %.3f of its ink elsewhere", zoom,
                #b.words, b.words.all, took, tostring(which), worst))
            T.truthy(worst < most, "a word is not where it was")
            big:free()
            back:free()
        end
        alone:free()
    end)

    T.case("a page in a font nobody knows leaves the other pages their words, and a page's words are looked for once", function()
        local PageBackdrop = require("kobodraw.page_backdrop")
        local big = Blitbuffer.new(math.floor(SW * 1.5), math.floor(SH * 1.5), Screen.bb:getType())
        local function words(n)
            local b = PageBackdrop.new{ document = ui.document, page = n, w = SW, h = SH }
            local t0 = time.monotonic()
            b:render(1.5, 0, 0, big)
            note(string.format("page %d: %d of %d words, %.1f ms", n, #b.words, b.words.all, ms(t0)))
            return b.words
        end
        local last = words(ui.document:getPageCount())
        T.truthy(last.all > 20 and #last < 0.1 * last.all, "the last chapter is in the reader's font")
        local next_page = words(START + 1)
        T.truthy(#next_page >= 0.95 * next_page.all, "words left a picture")
        T.eq(words(START + 1), next_page, "looked for again")
        big:free()
    end)

    T.case("Sharp book text when zoomed, on Clean: stretched after a zoom, sharp with a tap on Clean", function()
        settings:set("page_notes", "column")
        settings:set("page_text", "clean")
        PageNotes.open(plugin)
        wait(1.5)
        local cc = Canvas.current()
        cc:zoom_by(1.6)
        wait(1.5)
        local b = cc.column.held[cc:middle_page()].backdrop
        T.eq(b.held.quick, true, "drawn sharp after the zoom")
        T.falsy(b.words, "its words were looked for")
        shot("flowing-05-zoomed-stretched")
        local t0 = time.monotonic()
        cc:on_button("clean")
        note(string.format("Clean with sharp pages: %.1f ms", ms(t0)))
        T.eq(b.held.quick, false, "not sharp with Clean")
        T.truthy(b.words and #b.words > 0, "no words drawn")
        wait(1)
        shot("flowing-06-zoomed-clean")
        cc:onClose()
        wait(1)
        settings:set("page_text", "zoom")
        settings:set("page_notes", "page")
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("turned on its side the canvas shows the reader's page whole, and turned back too", function()
        PageNotes.open(plugin)
        wait(1)
        local cc = Canvas.current()
        local alone = page_alone(START)
        for _, side in ipairs({ true, false }) do
            cc:on_button("rotate")
            wait(1)
            T.eq(Screen:getWidth() > Screen:getHeight(), side)
            shot("flowing-04-turned-" .. tostring(side))
            local full = FlowingPage.bitmap(ui.document, START, Screen.bb:getType())
            T.same({ full:getWidth(), full:getHeight() }, { SW, SH })
            T.eq(exact_diff(full, 0, 0, alone, 0, 0, SW, SH), 0, "another page than the reader's")
            full:free()
            T.eq(cc.backdrop.held.W / cc.backdrop.held.H, cc.backdrop.w / cc.backdrop.h)
        end
        alone:free()
        cc:onClose()
        wait(1)
        T.eq(FlowingPage.layout(ui.document), store:load(first_id).page.layout, "the layout is as before")
    end)

    local font = ui.document.configurable.font_size
    local first_layout = FlowingPage.layout(ui.document)
    local cre = ui.document._document
    -- The text crengine gives of page n of the layout shown.
    local function page_text(n)
        local text = cre:getTextFromXPointers(cre:getPageXPointer(n), cre:getPageXPointer(n + 1), false)
        cre:clearSelection()
        return text or ""
    end
    -- The grey flag of notes of another layout, in the reader: its rect.
    local mm = Screen:getDPI() / 25.4
    local fx, fy, fw, fh = PageOverlay.moved_flag_rect(0, 0, SW, 0, mm)
    local function grey_flag(bb, alone)
        return exact_diff(bb, fx, fy, alone, fx, fy, fw, fh) > fw * fh / 2
    end
    -- Draw on this page: when the window of notes of another layout shows,
    -- the button with `text` (or the page's own note); the window, if any.
    local function draw_here(text)
        PageNotes.open(plugin)
        wait(1)
        local top = UIManager._window_stack[#UIManager._window_stack].widget
        if top.title ~= Messages.page_notes_moved() then
            return nil
        end
        for _, row in ipairs(top.buttons) do
            for _, b in ipairs(row) do
                if b.text == (text or "Draw on this page") then
                    b.callback()
                    wait(1)
                    return top
                end
            end
        end
        error("no button " .. tostring(text))
    end
    local anchor_page
    T.case("the note has its anchor: where its page is in the text, with the page's text and chapter", function()
        local a = store:load(first_id).page.anchor
        T.truthy(a and a.from and a.to and a.text, "no anchor")
        if not a then return end
        note("anchor:", a.from, a.to, a.chapter, #a.text, "bytes of text")
        T.eq(a.from, cre:getPageXPointer(START), "not the page's start")
        T.eq(a.text, page_text(START):sub(1, #a.text), "not the page's text")
        T.truthy(#a.text > 200, "the text is short")
    end)
    T.case("another font size: the old ink is drawn only at its words; the note is placed on the page that holds its text, flagged, listed there, and opens on the lines of its page", function()
        ui:handleEvent(Event:new("SetFontSize", font + 2))
        wait(0.5)
        local layout = FlowingPage.layout(ui.document)
        note("layout now:", layout)
        T.truthy(layout ~= first_layout, "the layout did not change")
        local a = store:load(first_id).page.anchor
        anchor_page = FlowingPage.anchor_page(ui.document, layout, a.from)
        note("the old page " .. START .. " starts on page", anchor_page, "of the new layout")
        T.truthy(anchor_page, "the anchor is not found")
        -- The page found holds the old page's start: by xpointers and by
        -- crengine's own text.
        T.truthy(cre:compareXPointers(cre:getPageXPointer(anchor_page), a.from) >= 0
            and cre:compareXPointers(a.from, cre:getPageXPointer(anchor_page + 1)) == 1, "the start is not inside that page")
        local first_words = a.text:match("^%s*(%S+%s+%S+%s+%S+)")
        note("the old page starts with:", first_words)
        T.truthy(first_words and page_text(anchor_page):find(first_words, 1, true)
            or (page_text(anchor_page) .. " " .. page_text(anchor_page + 1)):find(first_words, 1, true),
            "the old page's first words are not on the page found")
        T.truthy(page_text(anchor_page):find(a.text:match("^%s*(%S+)"), 1, true), "not even its first word")
        -- The page of each element's word, and where the ink may be there.
        local WordAnchor = require("kobodraw.word_anchor")
        local at, pages, all = {}, { START, anchor_page }, 0
        for _, el in ipairs(store:load(first_id).elements) do
            local wa = WordAnchor.of(el)
            T.truthy(wa and wa.from, "an element without its word")
            local on = wa and wa.from and FlowingPage.anchor_page(ui.document, layout, wa.from)
            if on then
                at[on] = true
                if on ~= START and on ~= anchor_page then pages[#pages + 1] = on end
            end
        end
        for _, n in ipairs(pages) do
            ui:handleEvent(Event:new("GotoPage", n))
            wait(0.5)
            local now = grab(ui)
            local alone = page_alone(n)
            local diff = exact_diff(now, 0, 0, alone, 0, 0, fx - 1, SH - 80)
            local inked = 0
            if at[n] then
                local entry = ui.view.view_modules[PageOverlay.NAME].placed.entry
                local placed = entry.note
                for _, el in ipairs(placed.elements) do
                    local bx = placed:bbox(el)
                    if bx[1] >= SW then
                        -- The stroke beside the page stays beside it.
                        T.truthy(entry.right, "no flag for the ink beside the page")
                    else
                        local x, y = math.max(0, math.floor(bx[1]) - 6), math.max(0, math.floor(bx[2]) - 6)
                        local got = exact_diff(now, x, y, alone, x, y,
                            math.min(fx - 1, math.ceil(bx[3]) + 6) - x, math.min(SH - 80, math.ceil(bx[4]) + 6) - y)
                        T.truthy(got > 200, "the ink does not show on the page of its word")
                        inked = inked + got
                    end
                end
                all = all + #placed.elements
            end
            note("page", n, "pixels of the reader's page that are not crengine's own page, left of the flags:", diff,
                "of them in the ink's boxes:", inked)
            T.truthy(diff <= inked, "ink is drawn away from its words")
            T.eq(grey_flag(now, alone), n == anchor_page, "the grey flag on page " .. n)
            if n == anchor_page then
                shot("flowing-04-moved-flag")
            end
            now:free()
            alone:free()
        end
        T.eq(all, #store:load(first_id).elements, "an element shows nowhere")
        local calls, real = 0, cre.getPageFromXPointer
        -- Paints ask crengine nothing more: what it found is kept.
        local mt = getmetatable(cre)
        local index = mt and mt.__index
        if type(index) == "table" then
            index.getPageFromXPointer = function(...) calls = calls + 1 return real(...) end
        end
        for __ = 1, 3 do
            UIManager:setDirty(ui, "full")
            UIManager:forceRePaint()
        end
        if type(index) == "table" then
            index.getPageFromXPointer = real
            T.eq(calls, 0, "crengine asked again at a paint")
        end
        local texts = page_texts()
        T.same(texts, { "p. " .. anchor_page .. " (written in another layout)" })
        local items = PageOverlay.page_items(plugin:page_notes_opts())
        items[1].callback()
        wait(1)
        local oc = Canvas.current()
        T.truthy(oc and oc.backdrop and oc.backdrop.lines, "not opened on its lines")
        T.eq(oc and oc.note.id, first_id)
        local now = D.grab()
        local text = D.dark(now, 0, D.below_toolbar(oc), math.floor(SW / 3) - 2, SH / 2)
        note("dark pixels of the lines on screen:", text)
        T.truthy(text > 5000, "the lines of the page do not show")
        now:free()
        shot("flowing-05-other-layout-on-lines")
        if oc then
            oc:onClose()
            wait(0.5)
        end
    end)

    T.case("Draw on this page where the old note lies asks first; the old note opens on its lines", function()
        ui:handleEvent(Event:new("GotoPage", anchor_page))
        wait(0.5)
        local dialog = draw_here("Note of p. " .. START .. " in the other layout")
        T.truthy(dialog, "no window")
        local oc = Canvas.current()
        T.eq(oc and oc.note.id, first_id, "not the old note")
        T.truthy(oc and oc.backdrop and oc.backdrop.lines, "not on its lines")
        if oc then
            oc:onClose()
            wait(0.5)
        end
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    local second_id
    T.case("a new note of the same page number under the new layout is a note of its own", function()
        draw_here()
        local nc = Canvas.current()
        T.truthy(nc and nc.pages, "no page canvas")
        T.truthy(nc.note.id ~= first_id, "the old note opened")
        T.eq(#nc.note.elements, 0)
        contact(TOOL_PEN, 1, SW * 0.05, SH * 0.2, SW * 0.28, SH * 0.25, 12)
        wait(1)
        second_id = nc.note.id
        nc:onClose()
        wait(PageNotes.PICTURE_WAIT * 3)
        local moved = "p. " .. anchor_page .. " (written in another layout)"
        T.same(page_texts(), anchor_page < START and { moved, "p. " .. START } or { "p. " .. START, moved })
        local a = store:load(second_id).page.anchor
        T.truthy(a and a.from == cre:getPageXPointer(START), "the new note got no anchor")
    end)

    T.case("back to the first font size: the first note's ink is drawn again, the second's is not", function()
        ui:handleEvent(Event:new("SetFontSize", font))
        wait(0.5)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
        T.eq(FlowingPage.layout(ui.document), first_layout, "the layout did not come back")
        local now = grab(ui)
        local dx = math.floor(SW * 2 / 3 + 0.5)
        local rx, ry, rw, rh = math.floor(SW * 0.05) + dx, math.floor(SH * 0.45), math.floor(SW * 0.23), math.floor(SH * 0.1)
        T.truthy(D.dark(now, rx, ry, rw, rh) - D.dark(before, rx, ry, rw, rh) > 200, "the first ink is not back")
        local alone = page_alone(START)
        local sy = math.floor(SH * 0.2)
        T.eq(exact_diff(now, rx, sy, alone, rx, sy, rw, math.floor(SH * 0.05)), 0, "the second note's ink is drawn")
        now:free()
        alone:free()
        local back = FlowingPage.anchor_page(ui.document, first_layout, store:load(second_id).page.anchor.from)
        local moved = "p. " .. back .. " (written in another layout)"
        T.same(page_texts(), back < START and { moved, "p. " .. START } or { "p. " .. START, moved })
        T.truthy(store:load(second_id), "the second note is gone")
    end)

    T.case("two pages side by side: a pen swipe is the reader's; Draw on this page says why in a window and opens nothing", function()
        ui:handleEvent(Event:new("SetVisiblePages", 2))
        wait(1)
        D.clear_popups(ui)
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        T.eq(Canvas.current(), nil, "a canvas opened with two pages")
        plugin:draw_on_page()
        wait(0.5)
        T.eq(Canvas.current(), nil)
        local stack = UIManager._window_stack
        local dialog = stack[#stack].widget
        T.eq(dialog.title, Messages.page_notes_mode(), "the window does not say why")
        UIManager:close(dialog)
        wait(0.3)
        ui:handleEvent(Event:new("SetVisiblePages", 1))
        wait(1)
        D.clear_popups(ui)
        ui:handleEvent(Event:new("GotoPage", START))
        wait(0.5)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)

    T.case("while KOReader lays the book out again (partial rerendering): no note opens, no ink is drawn", function()
        ui.rolling.partial_rerendering = true
        ui.document:enablePartialRerendering(true)
        ui:handleEvent(Event:new("SetFontSize", font + 1))
        wait(0.3)
        UIManager:forceRePaint()
        note("rendering state", tostring(ui.rolling.rendering_state), "delayed", tostring(ui.document:isRerenderingDelayed()))
        T.truthy(FlowingPage.unready(ui) == "rendering", "not seen as being laid out again")
        PageNotes.open(plugin)
        wait(0.2)
        T.eq(Canvas.current(), nil, "a canvas opened")
        T.truthy(told(Messages.page_notes_rendering()), "not told to wait")
        T.eq(#PageOverlay.places(ui.view, 0, 0), 0, "a page shows to the overlay")
        before:free()
    end)
end

D.run("flowing.lua", START, main)
