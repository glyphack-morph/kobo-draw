--[[
The Highlighter (canvas_highlight.lua, highlights.lua) in the real KOReader
reader: run inside a real KOReader build started headless on test.epub,
Alice.pdf or scan.pdf (a scan without a text layer; tests/real/run.sh
writes or copies them, installs the plugin and a user patch that loads
this file). It drives the real ReaderUI, crengine or MuPDF, the real Input
path and the plugin (drive.lua), then quits with status 0 when every check
passed. Screenshots go to $KOBODRAW_REAL_OUT.

Checks: a highlight made by hand through KOReader's own path shows in the
canvas at KOReader's boxes, and a page only looked at writes no file; a
pen stroke with the tool makes a real KOReader highlight (with the
reader's own data, in the annotation list) and see-through rectangles
under the ink of the page note; the reader paints only KOReader's own
highlights there (the page notes overlay adds nothing on them); a colour
and a note changed in the reader show after the book is closed and
opened; undo and redo; Select and Remove highlight on the hand-made one,
and undo gives it back with its note; a highlight deleted in the reader
is gone from the canvas; an old note file without the copy costs no
highlight; a scan makes nothing and says so; parentheses written with the
pen make a highlight and undo gives the strokes back. On the PDF the column of
pages shows the highlights of the pages in view, and the cost is logged.
Logs the time from the pen lifting to the highlight shown (word lookup,
KOReader's save, the note's change and its render) and the word lookup
alone.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local time = require("ui/time")

local T = D.T
local Screen = Device.screen
local note, shot, wait, contact = D.note, D.shot, D.wait, D.contact
local TOOL_PEN = D.TOOL_PEN

local function cur_ui()
    return require("apps/reader/readerui").instance
end

local function ms(t0)
    return time.to_s(time.monotonic() - t0) * 1000
end

local function median(list)
    local s = {}
    for i, v in ipairs(list) do s[i] = v end
    table.sort(s)
    return s[math.floor((#s + 1) / 2)] or 0, s[1] or 0, s[#s] or 0
end

-- Closes and opens the book again (KOReader's reloadDocument), as the
-- spike did; returns the new ReaderUI.
local function reopen(ui)
    local ReaderUI = require("apps/reader/readerui")
    local old = ReaderUI.instance
    ui:reloadDocument(nil, true)
    for _ = 1, 100 do
        wait(0.2)
        local now = ReaderUI.instance
        if now and now ~= old and now.document and now.postReaderReadyCallback == nil then break end
    end
    wait(1)
    D.clear_popups(ReaderUI.instance)
    wait(0.3)
    return ReaderUI.instance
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

-- KOBODRAW_HL: "epub" (test.epub), "pdf" (Alice.pdf) or "scan".
local tag = os.getenv("KOBODRAW_HL") or "epub"
local PAGE = ({ epub = 12, pdf = 2, scan = 1 })[tag]

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local Canvas = require("kobodraw.canvas_widget")
    local Highlights = require("kobodraw.highlights")
    local Messages = require("kobodraw.messages")
    local PageBackdrop = require("kobodraw.page_backdrop")
    local PageNotes = require("kobodraw.page_notes")
    local PageOverlay = require("kobodraw.page_overlay")
    ui:handleEvent(Event:new("GotoPage", PAGE))
    wait(0.5)
    local plugin = ui.kobodraw
    plugin.shared.settings:set("page_notes", "page")
    local doc = ui.document
    local rolling = ui.rolling ~= nil

    -- The time from the pen lifting to the highlight shown, per stroke.
    local lifts = {}
    local highlight_end = Canvas.highlight_end
    Canvas.highlight_end = function(self)
        local t0 = time.monotonic()
        highlight_end(self)
        UIManager:forceRePaint()
        lifts[#lifts + 1] = ms(t0)
    end

    -- The text lines of the page, in the note's units of a note of this
    -- page (x, y, w, h). EPUB: crengine's line boxes on the reader's page
    -- (note units are its window pixels); PDF: the text layer in page
    -- points, times the note's units per point.
    local function lines(k)
        local out = {}
        if rolling then
            local m = doc:getPageMargins()
            local cre = doc._document
            local r = cre:getTextFromPositions(m.left + 2, m.top + 2, SW - m.right - 2, SH - m.bottom - 2, false, false)
            for _, b in ipairs(r and cre:getWordBoxesFromPositions(r.pos0, r.pos1, true) or {}) do
                out[#out + 1] = { b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0 }
            end
        else
            for _, l in ipairs(doc:getPageTextBoxes(PAGE) or {}) do
                if l.x0 then
                    out[#out + 1] = { l.x0 * k, l.y0 * k, (l.x1 - l.x0) * k, (l.y1 - l.y0) * k }
                end
            end
        end
        return out
    end

    local function highlights()
        local out = {}
        for _, a in ipairs(cur_ui().annotation.annotations) do
            if a.drawer then out[#out + 1] = a end
        end
        return out
    end

    -- KOReader's highlight with the identity of `h`, or nil.
    local function in_reader(h)
        for _, a in ipairs(cur_ui().annotation.annotations) do
            if a.drawer and Highlights.id(a) == Highlights.id(h) then return a end
        end
        return nil
    end

    local function rects(n, of)
        local out = {}
        for _, el in ipairs(n.elements) do
            local d = Highlights.data(el)
            if d and (not of or Highlights.id(d) == Highlights.id(of)) then out[#out + 1] = el end
        end
        return out
    end

    -- KOReader's own boxes of a highlight on PAGE, in note units.
    local function reader_boxes(item, k)
        local out = {}
        if rolling then
            for _, b in ipairs(doc:getScreenBoxesFromPositions(item.pos0, item.pos1, true) or {}) do
                if b.h ~= 0 then out[#out + 1] = { b.x, b.y, b.w, b.h } end
            end
        else
            for _, b in ipairs(doc:getPageBoxesFromPositions(PAGE, item.pos0, item.pos1) or {}) do
                out[#out + 1] = { b.x * k, b.y * k, b.w * k, b.h * k }
            end
        end
        return out
    end

    -- As KOReader's colour and note dialogs change a highlight.
    local function change_in_reader(item, color, text)
        local r = cur_ui()
        item.color = color
        item.note = text
        r:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = -1, nb_notes_added = 1 }))
    end

    -- Opens the page canvas with a pen swipe and moves its view so the
    -- page shows from its left edge, at the zoom it opened with.
    local function open_canvas()
        contact(TOOL_PEN, 1, SW * 0.8, SH / 2, SW * 0.2, SH / 2)
        wait(1)
        local c = Canvas.current()
        if c then
            c.view.x, c.view.y = 0, 0
            c:full_repaint("full")
            wait(0.5)
        end
        return c
    end

    local function close(c)
        c:onClose()
        wait(1)
    end

    -- A pen stroke in the open canvas from note point (x1, y1) to (x2, y2).
    local function pen(c, x1, y1, x2, y2, steps)
        local a, b = c.view:to_screen(x1, y1)
        local e, f = c.view:to_screen(x2, y2)
        contact(TOOL_PEN, 1, a, b, e, f, steps or 20)
        wait(1)
    end

    -- A hand-made highlight, as KOReader's highlight dialog saves one
    -- (no mark), over line i of the reader's page.
    local function hand_made(ls, i, k)
        local l = { ls[i][1] / k, ls[i][2] / k, ls[i][3] / k, ls[i][4] / k }
        local hl = cur_ui().highlight
        local sel
        if rolling then
            sel = doc:getTextFromPositions({ x = l[1] + 2, y = l[2] + l[4] / 2 }, { x = l[1] + l[3] * 0.4, y = l[2] + l[4] / 2 }, true)
        else
            local st = ui.view.state
            sel = doc:getTextFromPositions({ x = l[1] + 2, y = l[2] + l[4] / 2, page = PAGE, zoom = st.zoom, rotation = st.rotation },
                { x = l[1] + l[3] * 0.4, y = l[2] + l[4] / 2, page = PAGE, zoom = st.zoom, rotation = st.rotation })
        end
        hl.selected_text = { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = sel.pboxes, sboxes = sel.sboxes,
            drawer = "lighten", color = "green" }
        local index = hl:saveHighlight()
        hl:clear()
        hl.selected_text = nil
        return cur_ui().annotation.annotations[index]
    end

    T.case(tag .. ": the Highlighter is on the top bar of the page canvas", function()
        local c = open_canvas()
        T.truthy(c and c.pages, "no page canvas")
        T.eq(c:toolbar_state().can_highlight, Highlights.supported(ui))
        T.truthy(c:can_highlight(), "this reader keeps highlights")
        close(c)
    end)

    if tag == "scan" then
        T.case("scan: a stroke over the page makes nothing and says why", function()
            local c = open_canvas()
            local n0 = #ui.annotation.annotations
            c:on_button("highlighter")
            local w, h = c.note.page.w, c.note.page.h
            pen(c, w * 0.2, h * 0.3, w * 0.6, h * 0.32)
            shot("hl-scan-01-no-text")
            T.truthy(told(Messages.no_text_to_highlight()), "not told")
            T.eq(#ui.annotation.annotations, n0, "an annotation was made")
            T.eq(#rects(c.note), 0)
            local lift = median(lifts)
            note(string.format("scan: the pen lifting to the message: %.1f ms", lift))
            close(c)
        end)
        T.case("nothing was logged as an error by the plugin", function()
            local bad = D.plugin_errors()
            T.eq(#bad, 0, table.concat(bad, "\n"))
        end)
        return
    end

    local store = plugin.shared.store

    local k = rolling and 1 or (Screen:getWidth() < Screen:getHeight() and SW or SH) / PageBackdrop.size(doc, PAGE).w
    local ls = lines(k)
    note(tag, "page", PAGE, "has", #ls, "text lines; note units per page unit", k)
    T.truthy(#ls > 12, "too few lines on the page")
    local mid = math.floor(#ls / 2)
    local own = hand_made(ls, mid - 4, k)
    note("hand-made highlight:", own.text)
    local c, made

    T.case(tag .. ": a highlight made by hand in the reader shows in the canvas at KOReader's boxes; no file", function()
        c = open_canvas()
        local rs = rects(c.note, own)
        local want = reader_boxes(own, k)
        note(string.format("%s: hand-made: %d rectangles, KOReader has %d boxes", tag, #rs, #want))
        T.truthy(#rs >= 1 and #rs == #want, "a rectangle per box")
        for i, r in ipairs(rs) do
            local b = want[i]
            if b then
                T.near(r.x, b[1], 1, "x")
                T.near(r.y, b[2], 1, "y")
                T.near(r.width, b[3], 1, "w")
                T.near(r.height, b[4], 1, "h")
            end
        end
        T.eq(rs[1] and rs[1].backgroundColor, Highlights.hex("green", "lighten"))
        T.falsy(c.note:can_undo(), "not an undo step")
        local id, book = c.note.id, c.pages.book
        close(c)
        T.falsy(store:exists(id), "a page only looked at writes no file")
        local FlowingPage = require("kobodraw.flowing_page")
        T.eq(store:book_pages(book, FlowingPage.layout(doc))[PAGE], nil, "nor is listed")
    end)

    local before_reader = D.grab()
    T.case(tag .. ": a stroke over three lines makes a KOReader highlight and rectangles under the ink", function()
        c = open_canvas()
        -- Ink first, beside the text.
        c:on_button("pen")
        local w = c.note.page.w
        pen(c, w * 0.3, ls[mid + 5][2] + 30, w * 0.7, ls[mid + 6][2] + 30)
        local n0 = #c.note.elements
        T.truthy(n0 >= 2, "no ink")
        c:on_button("highlighter")
        local a, b = ls[mid], ls[mid + 2]
        local x1, y1 = a[1] + a[3] * 0.25, a[2] + a[4] / 2
        local x2, y2 = b[1] + b[3] * 0.6, b[2] + b[4] / 2
        -- The word lookup alone, at the stroke's two ends.
        local t0 = time.monotonic()
        local found = Highlights.find(ui, c.note.page, { x1, x2 }, { y1, y2 }, 2)
        note(string.format("%s: word lookup at lift: %.1f ms", tag, ms(t0)))
        T.truthy(found, "no words found")
        local count = #highlights()
        pen(c, x1, y1, x2, y2, 24)
        T.eq(#highlights(), count + 1, "one KOReader highlight")
        for _, h in ipairs(highlights()) do
            if h ~= own then made = h end
        end
        if not made then return end
        note(string.format("%s: text %q", tag, made.text))
        note(string.format("   page %s pageno %s chapter %q datetime %s drawer %s colour %s pboxes %d", tostring(made.page),
            tostring(made.pageno), tostring(made.chapter), tostring(made.datetime), tostring(made.drawer),
            tostring(made.color), #(made.pboxes or {})))
        note(string.format("%s: the pen lifting to the highlight shown: %.1f ms", tag, lifts[#lifts]))
        T.truthy(#made.text > 10, "no text")
        T.eq(made.color, "yellow")
        T.eq(made.drawer, "lighten")
        T.truthy(made.datetime and made.chapter ~= nil, "KOReader's data")
        if not rolling then
            T.truthy(#(made.pboxes or {}) >= 3, "pboxes")
            T.eq(made.page, PAGE)
        end
        local rs = rects(c.note, made)
        T.truthy(#rs >= 3, "a rectangle per line")
        T.eq(#reader_boxes(made, k), #rs, "as many as KOReader's boxes")
        -- The copy made at the lift is what the reader gives for the page:
        -- showing the page again replaces nothing (undo keeps its elements).
        T.eq(c:show_highlights(), nil, "the copy made at the lift differs from the reader's")
        T.eq(#rects(c.note, made), #rs)
        local all = rects(c.note)
        T.eq(c.note.elements[#all], all[#all], "the rectangles are at the bottom")
        T.truthy(not Highlights.is(c.note.elements[#c.note.elements]), "the ink on top")
        -- The canvas tints the page there: pixels in the rectangles that
        -- are yellow (blue well below red and green).
        local now = D.grab()
        local yellow = 0
        for _, r in ipairs(rs) do
            local sx, sy = c.view:to_screen(r.x, r.y)
            for py = math.floor(sy) + 1, math.floor(sy + r.height * c.view.scale) - 2, 2 do
                for px = math.floor(sx) + 1, math.floor(sx + r.width * c.view.scale) - 2, 4 do
                    local p = now:getPixel(px, py):getColorRGB32()
                    if p.r > 0xD0 and p.g > 0xD0 and p.b < 0xA0 then yellow = yellow + 1 end
                end
            end
        end
        note("yellow pixels sampled in the rectangles:", yellow)
        T.truthy(yellow > 100, "the page is not tinted under the rectangles")
        now:free()
        shot("hl-" .. tag .. "-01-canvas-highlight-and-ink")
    end)

    T.case(tag .. ": the same words again make no second highlight; the margin makes none", function()
        local a, b = ls[mid], ls[mid + 2]
        local count = #highlights()
        pen(c, a[1] + a[3] * 0.25, a[2] + a[4] / 2, b[1] + b[3] * 0.6, b[2] + b[4] / 2, 24)
        T.eq(#highlights(), count)
        local n = #c.note.elements
        -- Down the right edge, beside the lines (EPUB: crengine's word boxes
        -- of justified lines reach into its narrow margin).
        local right = c.note.page.w - 1
        pen(c, right - 3, ls[mid][2], right, ls[mid + 3][2])
        T.truthy(told(Messages.no_text_to_highlight()), "not told")
        T.eq(#highlights(), count)
        T.eq(#c.note.elements, n)
    end)

    T.case(tag .. ": the reader paints KOReader's own highlights there, and the overlay nothing on them", function()
        close(c)
        local r = cur_ui()
        UIManager:setDirty(r, "full")
        local with = D.grab()
        shot("hl-" .. tag .. "-02-reader")
        -- The same screen without the page notes overlay.
        local overlay = r.view.view_modules[PageOverlay.NAME]
        r.view.view_modules[PageOverlay.NAME] = nil
        UIManager:setDirty(r, "full")
        local without = D.grab()
        r.view.view_modules[PageOverlay.NAME] = overlay
        UIManager:setDirty(r, "full")
        wait(0.3)
        local inside, tinted = 0, 0
        for _, h in ipairs({ made, own }) do
            local boxes = rolling and doc:getScreenBoxesFromPositions(h.pos0, h.pos1, true)
                or doc:getPageBoxesFromPositions(PAGE, h.pos0, h.pos1) or {}
            T.truthy(#boxes >= 1, "KOReader has no boxes for it")
            for _, b in ipairs(boxes) do
                local sb = rolling and b or r.view:pageToScreenTransform(PAGE, b)
                if sb then
                    local w, hh = math.floor(sb.w), math.floor(sb.h)
                    inside = inside + D.differ(with, sb.x, sb.y, without, sb.x, sb.y, w, hh) * w * hh
                    tinted = tinted + D.differ(with, sb.x, sb.y, before_reader, sb.x, sb.y, w, hh) * w * hh
                end
            end
        end
        note(string.format("in KOReader's boxes of both highlights: %d pixels painted by the overlay, %d differ from the page before",
            inside, tinted))
        T.eq(inside, 0, "the overlay painted over KOReader's highlight (double tint)")
        T.truthy(tinted > 500, "KOReader does not paint the highlight")
        with:free()
        without:free()
        -- The annotation list.
        r.bookmark:onShowBookmark()
        wait(1)
        shot("hl-" .. tag .. "-03-annotation-list")
        local top = UIManager._window_stack[#UIManager._window_stack].widget
        local listed = 0
        for _, h in ipairs({ made, own }) do
            for _, it in ipairs(top.item_table or (top[1] and top[1].item_table) or {}) do
                if it.text and it.text:find(h.text:sub(1, 12), 1, true) then
                    listed = listed + 1
                    break
                end
            end
        end
        note("of the two, listed in the annotation list:", listed)
        UIManager:close(top)
        wait(0.5)
        T.eq(listed, 2, "not both in KOReader's list")
    end)

    T.case(tag .. ": colour and note changed in the reader; after closing and opening the book both show", function()
        change_in_reader(own, "blue", "typed in KOReader")
        ui = reopen(cur_ui())
        doc = ui.document
        plugin = ui.kobodraw
        store = plugin.shared.store
        plugin.shared.settings:set("page_notes", "page")
        made, own = in_reader(made), in_reader(own)
        T.truthy(made, "the tool's highlight is still there")
        T.truthy(own and own.color == "blue" and own.note == "typed in KOReader", "the hand-made one as changed")
        ui:handleEvent(Event:new("GotoPage", PAGE))
        wait(0.5)
        c = open_canvas()
        T.truthy(#rects(c.note, made) >= 3, "the tool's group")
        local rs = rects(c.note, own)
        T.truthy(rs[1] and rs[1].backgroundColor == Highlights.hex("blue", "lighten"), "the colour from the reader")
        T.eq(rs[1] and Highlights.data(rs[1]).note, "typed in KOReader")
        T.falsy(c.note:can_undo(), "not an undo step")
    end)

    T.case(tag .. ": undo takes a new one away from both, redo brings it back", function()
        c:on_button("highlighter")
        local a = ls[mid + 3]
        local count = #highlights()
        pen(c, a[1] + a[3] * 0.3, a[2] + a[4] / 2, a[1] + a[3] * 0.7, a[2] + a[4] / 2, 12)
        T.eq(#highlights(), count + 1)
        local new
        for _, h in ipairs(highlights()) do
            if h ~= own and h ~= made then new = h end
        end
        local stamp = new and new.datetime
        c:undo()
        wait(0.5)
        T.eq(#highlights(), count, "undo left the KOReader highlight")
        c:redo()
        wait(0.5)
        T.eq(#highlights(), count + 1, "redo did not make it again")
        T.truthy(new and in_reader(new), "with its time")
        T.eq(new and in_reader(new).datetime, stamp)
    end)

    T.case(tag .. ": Select and Remove highlight on the hand-made one; undo gives it back with its note", function()
        c:on_button("select")
        local r = rects(c.note, own)[1]
        local sx, sy = c.view:to_screen(r.x + r.width / 2, r.y + r.height / 2)
        contact(TOOL_PEN, 1, sx, sy, sx, sy, 1)
        wait(1)
        T.truthy(c.selection and c.selection:is_locked(), "not selected")
        c:open_selection_menu()
        wait(0.5)
        local menu = UIManager._window_stack[#UIManager._window_stack].widget
        local entries, remove = {}, nil
        for _, row in ipairs(menu.buttons or {}) do
            entries[#entries + 1] = row[1].text
            if row[1].text == "Remove highlight" then remove = row[1].callback end
        end
        note("menu:", table.concat(entries, " | "))
        shot("hl-" .. tag .. "-04-menu")
        T.truthy(remove, "no Remove highlight")
        T.falsy(table.concat(entries, "|"):find("Unlock"), "Unlock offered")
        local count = #highlights()
        local function listed_count()
            local a, b = cur_ui().annotation:getNumberOfHighlightsAndNotes()
            return a + (b or 0)
        end
        local listed = listed_count()
        remove()
        wait(1)
        T.eq(#highlights(), count - 1)
        T.eq(in_reader(own), nil, "gone from KOReader")
        T.eq(listed_count(), listed - 1, "one fewer in KOReader's list")
        c:undo()
        wait(0.5)
        local back = in_reader(own)
        T.truthy(back, "undo did not bring it back")
        T.eq(back and back.note, "typed in KOReader", "its note")
        T.eq(back and back.color, "blue")
        T.eq(#rects(c.note, own), #reader_boxes(own, k))
        own = back or own
        close(c)
    end)

    T.case(tag .. ": a highlight deleted in the reader is gone from the canvas", function()
        local r = cur_ui()
        r.highlight:deleteHighlight(r.annotation:getItemIndex(made))
        wait(0.5)
        c = open_canvas()
        T.eq(#rects(c.note, made), 0, "the group stayed")
        T.truthy(#rects(c.note, own) >= 1, "the other one is still there")
        T.falsy(c.note:can_undo(), "not an undo step")
        close(c)
    end)

    T.case(tag .. ": an old note file without the copy costs no highlight", function()
        c = open_canvas()
        local id = c.note.id
        close(c)
        local old = store:load(id)
        T.truthy(old, "the page has a note file (it has ink)")
        local keep = {}
        for _, el in ipairs(old.elements) do
            if not Highlights.is(el) then keep[#keep + 1] = el end
        end
        old.elements = keep
        old:reindex()
        store:save(old)
        local count = #highlights()
        c = open_canvas()
        T.eq(#highlights(), count, "KOReader keeps every highlight")
        T.truthy(#rects(c.note, own) >= 1, "the copy is back")
        close(c)
        T.eq(#highlights(), count)
    end)

    T.case(tag .. ": lift times on this page", function()
        c = open_canvas()
        c:on_button("highlighter")
        local from = #lifts + 1
        for i = 1, 5 do
            local a = ls[mid + 6 + i]
            if a then
                pen(c, a[1] + a[3] * 0.2, a[2] + a[4] / 2, a[1] + a[3] * 0.8, a[2] + a[4] / 2, 12)
            end
        end
        local list = {}
        for i = from, #lifts do list[#list + 1] = lifts[i] end
        local m, lo, hi = median(list)
        note(string.format("%s: the pen lifting to the highlight shown: median %.1f ms of %d (%.1f to %.1f)", tag, m, #list, lo, hi))
        T.truthy(#list >= 3)
        for _ = 1, #list do
            c:undo()
        end
        wait(0.5)
        close(c)
    end)

    if not rolling then
        T.case("pdf: all pages on one canvas: the pages in view show their highlights; what it costs", function()
            -- A hand-made one on the next page.
            ui:handleEvent(Event:new("GotoPage", PAGE + 1))
            wait(0.5)
            local next_lines = {}
            for _, l in ipairs(doc:getPageTextBoxes(PAGE + 1) or {}) do
                if l.x0 then next_lines[#next_lines + 1] = { l.x0 * k, l.y0 * k, (l.x1 - l.x0) * k, (l.y1 - l.y0) * k } end
            end
            local saved_page = PAGE
            PAGE = PAGE + 1
            local other = hand_made(next_lines, 2, k)
            PAGE = saved_page
            ui:handleEvent(Event:new("GotoPage", PAGE))
            wait(0.5)
            local times = {}
            local show = Canvas.show_highlights
            Canvas.show_highlights = function(self, n, wanted)
                local t0 = time.monotonic()
                local box = show(self, n, wanted)
                times[#times + 1] = ms(t0)
                return box
            end
            plugin.shared.settings:set("page_notes", "column")
            c = open_canvas()
            T.truthy(c and c.column, "a column")
            -- Down by one page, so the next page comes into view.
            c:book_page_key(1)
            wait(1)
            local e = c.column.held[PAGE + 1]
            T.truthy(e and e.note and #rects(e.note, other) >= 1, "the next page shows its highlight")
            local held = 0
            for _ in pairs(c.column.held) do held = held + 1 end
            local total = 0
            for _, t in ipairs(times) do total = total + t end
            local m, lo, hi = median(times)
            note(string.format("pdf column: %d calls for %d pages held, %.1f ms in all, median %.1f ms (%.1f to %.1f)",
                #times, held, total, m, lo, hi))
            shot("hl-pdf-05-column")
            close(c)
            Canvas.show_highlights = show
            plugin.shared.settings:set("page_notes", "page")
            T.falsy(store:exists(e and e.note and e.note.id or ""), "the next page writes no file")
        end)
    end

    T.case(tag .. ": parentheses written with the pen: a KOReader highlight, one undo gives the strokes back", function()
        c = open_canvas()
        c:on_button("pen")
        local text, open, shut, bar1, bar2 = D.parentheses(cur_ui(), c.note.page, c.view)
        local function ink()
            local n = 0
            for _, el in ipairs(c.note.elements) do
                if el.type == "freedraw" then n = n + 1 end
            end
            return n
        end
        local function write(path)
            D.stroke_path(TOOL_PEN, 1, path)
            wait(1)
        end
        local count, had = #highlights(), ink()
        write(bar1)
        write(bar2)
        T.eq(#highlights(), count, "bars do nothing")
        T.eq(ink(), had + 2)
        write(open)
        T.eq(#highlights(), count, "one alone does nothing")
        T.eq(ink(), had + 3, "and stays")
        shot("hl-" .. tag .. "-06-one-parenthesis")
        write(shut)
        shot("hl-" .. tag .. "-07-parentheses")
        T.eq(#highlights(), count + 1, "no highlight")
        T.eq(ink(), had + 2, "the two strokes are still there")
        local function there()
            for _, h in ipairs(highlights()) do
                if h.text == text then return h end
            end
        end
        T.truthy(there(), "not the words between them")
        T.truthy(#rects(c.note, there()) >= 1, "it does not show")
        c:on_button("undo")
        wait(0.5)
        T.eq(#highlights(), count, "undo leaves it in KOReader")
        T.eq(ink(), had + 4, "undo gives both strokes back")
        c:on_button("redo")
        wait(0.5)
        T.truthy(there(), "redo makes it again")
        T.eq(ink(), had + 2)
        close(c)
    end)

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("highlight.lua (" .. tag .. ")", PAGE, main)
