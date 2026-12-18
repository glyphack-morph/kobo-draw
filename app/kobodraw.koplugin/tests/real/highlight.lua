--[[
The Highlighter (canvas_highlight.lua, highlights.lua) in the real KOReader
reader: run inside a real KOReader build started headless on test.epub,
Alice.pdf or scan.pdf (a scan without a text layer; tests/real/run.sh
writes or copies them, installs the plugin and a user patch that loads
this file). It drives the real ReaderUI, crengine or MuPDF, the real Input
path and the plugin (drive.lua), then quits with status 0 when every check
passed. Screenshots go to $KOBODRAW_REAL_OUT.

Checks: a pen stroke with the tool makes a real KOReader highlight (with
the reader's own data, in the annotation list) and see-through rectangles
under the ink of the page note; the reader paints only KOReader's own
highlight there (the page notes overlay adds nothing on it); the
highlight is still there after closing and opening the book; undo and
redo; Select and Remove highlight; a highlight deleted in the reader
leaves the note when it opens again; a hand-made highlight is left alone
throughout; a scan makes nothing and says so. Logs the time from the pen
lifting to the highlight shown (word lookup, KOReader's save, the note's
change and its render) and the word lookup alone.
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

    local function marked()
        local out = {}
        for _, a in ipairs(cur_ui().annotation.annotations) do
            if a[Highlights.MARK] then out[#out + 1] = a end
        end
        return out
    end

    local function rects(n)
        local out = {}
        for _, el in ipairs(n.elements) do
            if Highlights.is(el) then out[#out + 1] = el end
        end
        return out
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

    local k = rolling and 1 or (Screen:getWidth() < Screen:getHeight() and SW or SH) / PageBackdrop.size(doc, PAGE).w
    local ls = lines(k)
    note(tag, "page", PAGE, "has", #ls, "text lines; note units per page unit", k)
    T.truthy(#ls > 12, "too few lines on the page")
    -- The lines a stroke goes over: in the middle of the page, below the
    -- corner column.
    local mid = math.floor(#ls / 2)
    local own = hand_made(ls, mid - 4, k)
    local own_copy = { text = own.text, color = own.color, pos0 = own.pos0, datetime = own.datetime }
    note("hand-made highlight:", own.text)
    local function own_untouched(label)
        local found
        for _, a in ipairs(cur_ui().annotation.annotations) do
            if a.text == own_copy.text and a.datetime == own_copy.datetime then found = a end
        end
        T.truthy(found, label .. ": the hand-made highlight is gone")
        if found then
            T.eq(found[Highlights.MARK], nil, label)
            T.eq(found.color, own_copy.color, label)
        end
    end

    local before_reader = D.grab()
    local c, made
    T.case(tag .. ": a stroke over three lines makes a KOReader highlight and rectangles under the ink", function()
        c = open_canvas()
        -- Ink first, beside the text.
        c:on_button("pen")
        local w = c.note.page.w
        pen(c, w * 0.3, ls[mid + 5][2] + 30, w * 0.7, ls[mid + 6][2] + 30)
        local n0 = #c.note.elements
        T.truthy(n0 >= 1, "no ink")
        c:on_button("highlighter")
        local a, b = ls[mid], ls[mid + 2]
        local x1, y1 = a[1] + a[3] * 0.25, a[2] + a[4] / 2
        local x2, y2 = b[1] + b[3] * 0.6, b[2] + b[4] / 2
        -- The word lookup alone, at the stroke's two ends.
        local t0 = time.monotonic()
        local found = Highlights.find(ui, c.note.page, { x1, x2 }, { y1, y2 }, 2)
        note(string.format("%s: word lookup at lift: %.1f ms", tag, ms(t0)))
        T.truthy(found, "no words found")
        pen(c, x1, y1, x2, y2, 24)
        local items = marked()
        T.eq(#items, 1, "one KOReader highlight")
        made = items[1]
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
        T.eq(made[Highlights.MARK], c.note.id)
        if not rolling then
            T.truthy(#(made.pboxes or {}) >= 3, "pboxes")
            T.eq(made.page, PAGE)
        end
        local rs = rects(c.note)
        T.truthy(#rs >= 3, "a rectangle per line")
        T.eq(c.note.elements[1], rs[1], "the rectangles are at the bottom")
        T.truthy(#c.note.elements == n0 + #rs and not Highlights.is(c.note.elements[#c.note.elements]), "the ink on top")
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
        own_untouched("after highlighting")
    end)

    T.case(tag .. ": the same words again make no second highlight; the margin makes none", function()
        local a, b = ls[mid], ls[mid + 2]
        pen(c, a[1] + a[3] * 0.25, a[2] + a[4] / 2, b[1] + b[3] * 0.6, b[2] + b[4] / 2, 24)
        T.eq(#marked(), 1)
        local n = #c.note.elements
        -- Down the right margin, beside the lines.
        -- Down the right edge, beside the lines (EPUB: crengine's word boxes
        -- of justified lines reach into its narrow margin).
        local right = c.note.page.w - 1
        pen(c, right - 3, ls[mid][2], right, ls[mid + 3][2])
        T.truthy(told(Messages.no_text_to_highlight()), "not told")
        T.eq(#marked(), 1)
        T.eq(#c.note.elements, n)
    end)

    T.case(tag .. ": the reader paints KOReader's own highlight there, and the overlay nothing on it", function()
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
        local boxes = r.highlight:getHighlightVisibleBoxes(r.annotation:getItemIndex(made)) or {}
        if rolling then
            boxes = doc:getScreenBoxesFromPositions(made.pos0, made.pos1, true)
        end
        T.truthy(#boxes >= 3, "KOReader has no boxes for it")
        local inside, tinted = 0, 0
        for _, b in ipairs(boxes) do
            local sb = rolling and b or r.view:pageToScreenTransform(PAGE, b)
            if sb then
                local w, h = math.floor(sb.w), math.floor(sb.h)
                inside = inside + D.differ(with, sb.x, sb.y, without, sb.x, sb.y, w, h) * w * h
                tinted = tinted + D.differ(with, sb.x, sb.y, before_reader, sb.x, sb.y, w, h) * w * h
            end
        end
        note(string.format("in KOReader's boxes of the highlight: %d pixels painted by the overlay, %d differ from the page before",
            inside, tinted))
        T.eq(inside, 0, "the overlay painted over KOReader's highlight (double tint)")
        T.truthy(tinted > 500, "KOReader does not paint the highlight")
        with:free()
        without:free()
        -- The annotation list.
        local n = r.annotation:getNumberOfHighlightsAndNotes()
        note("highlights and notes in KOReader's list:", n)
        r.bookmark:onShowBookmark()
        wait(1)
        shot("hl-" .. tag .. "-03-annotation-list")
        local top = UIManager._window_stack[#UIManager._window_stack].widget
        local listed = false
        for _, it in ipairs(top.item_table or (top[1] and top[1].item_table) or {}) do
            if it.text and it.text:find(made.text:sub(1, 12), 1, true) then listed = true end
        end
        note("listed in the annotation list:", tostring(listed))
        UIManager:close(top)
        wait(0.5)
        T.truthy(listed, "not in KOReader's list")
        own_untouched("in the reader")
    end)

    T.case(tag .. ": closing and opening the book keeps the highlight and the group", function()
        local text, id = made.text, made[Highlights.MARK]
        ui = reopen(cur_ui())
        doc = ui.document
        plugin = ui.kobodraw
        plugin.shared.settings:set("page_notes", "page")
        local found = marked()
        T.eq(#found, 1)
        T.eq(found[1] and found[1].text, text)
        T.eq(found[1] and found[1][Highlights.MARK], id)
        made = found[1]
        ui:handleEvent(Event:new("GotoPage", PAGE))
        wait(0.5)
        c = open_canvas()
        T.eq(c.note.id, id)
        T.truthy(#rects(c.note) >= 3, "the group left the note")
        own_untouched("after reopening")
    end)

    T.case(tag .. ": undo takes both away, redo brings both back", function()
        -- A new one, to undo.
        c:on_button("highlighter")
        local a = ls[mid + 3]
        pen(c, a[1] + a[3] * 0.3, a[2] + a[4] / 2, a[1] + a[3] * 0.7, a[2] + a[4] / 2, 12)
        T.eq(#marked(), 2)
        local stamp = marked()[2].datetime
        c:undo()
        wait(0.5)
        T.eq(#marked(), 1, "undo left the KOReader highlight")
        c:redo()
        wait(0.5)
        T.eq(#marked(), 2, "redo did not make it again")
        local again
        for _, m in ipairs(marked()) do
            if m ~= made then again = m end
        end
        T.eq(again and again.datetime, stamp, "with its time")
        own_untouched("undo and redo")
    end)

    T.case(tag .. ": a Select tap picks the group; Remove highlight removes both in one undo step", function()
        c:on_button("select")
        local r = rects(c.note)[1]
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
        local before = #marked()
        remove()
        wait(1)
        T.eq(#marked(), before - 1, "the KOReader highlight stayed")
        c:undo()
        wait(0.5)
        T.eq(#marked(), before, "undo did not bring it back")
        own_untouched("Remove highlight")
        close(c)
    end)

    T.case(tag .. ": a highlight deleted in the reader leaves the note when it opens", function()
        local r = cur_ui()
        local id = made[Highlights.MARK]
        local n = #rects(plugin.shared.store:load(id))
        r.highlight:deleteHighlight(r.annotation:getItemIndex(made))
        wait(0.5)
        c = open_canvas()
        T.eq(c.note.id, id)
        T.truthy(#rects(c.note) < n, "the group stayed")
        for _, el in ipairs(rects(c.note)) do
            T.truthy(Highlights.data(el).pos0 ~= made.pos0, "its rectangle stayed")
        end
        T.eq(#marked(), 1, "the other one is still there")
        own_untouched("deleted in the reader")
        close(c)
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

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("highlight.lua (" .. tag .. ")", PAGE, main)
