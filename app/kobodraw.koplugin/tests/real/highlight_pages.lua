--[[
The pages with highlights (highlight_pages.lua) in the real KOReader
reader, on hl-pages.epub or hl-pages-alice.pdf (tests/real/run.sh copies
them into a KOReader home of their own). Drives the real ReaderUI,
crengine or MuPDF and KOReader's own highlight save and delete, which
send AnnotationsModified to the plugin.

Checks: a book without a note of the owner's gets no highlight page; with
its own note, a highlight made by hand through KOReader's own path on a
page never opened in the canvas gets a written page note whose rectangles
are KOReader's boxes of the highlight, listed nowhere (Notes in this
book), and the line the tablet would send the hub carries the copy; on
the EPUB the picture of the page is written (its size is logged); closing
the book with a new highlight runs the pass then; deleting the highlight
in KOReader takes the copy out and the note stays empty; on the EPUB a new
font size takes the old layout's page out and makes the new layout's.
Logs the time of one step and of a pass with nothing to do.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Event = require("ui/event")
local time = require("ui/time")

local T = D.T
local note, wait = D.note, D.wait

local function cur_ui()
    return require("apps/reader/readerui").instance
end

local function ms(t0)
    return time.to_s(time.monotonic() - t0) * 1000
end

-- KOBODRAW_HLP: "epub" or "pdf".
local tag = os.getenv("KOBODRAW_HLP") or "epub"
local PAGE = ({ epub = 3, pdf = 2 })[tag]
local OTHER = ({ epub = 9, pdf = 5 })[tag]

-- Closes and opens the book again, as highlight.lua does.
local function reopen(ui)
    local ReaderUI = require("apps/reader/readerui")
    local old = ReaderUI.instance
    ui:reloadDocument(nil, true)
    for _ = 1, 100 do
        wait(0.2)
        local now = ReaderUI.instance
        if now and now ~= old and now.document and now.postReaderReadyCallback == nil then break end
    end
    wait(0.3)
    D.clear_popups(ReaderUI.instance)
    return ReaderUI.instance
end

local function main(ui)
    local HighlightPages = require("kobodraw.highlight_pages")
    local Highlights = require("kobodraw.highlights")
    local PageNotes = require("kobodraw.page_notes")
    local PageOverlay = require("kobodraw.page_overlay")
    local FlowingPage = require("kobodraw.flowing_page")
    local Protocol = require("kobodraw.protocol")
    local rolling = ui.rolling ~= nil
    local plugin = ui.kobodraw
    local store = plugin.shared.store

    local function book()
        return cur_ui().kobodraw:open_book()
    end
    local function layout()
        local r = cur_ui()
        return r and r.document and FlowingPage.layout(r.document)
    end
    local function page_note(n)
        local p = store:book_pages(book(), layout())[n]
        return p and store:load(p.id), p
    end
    local function rects(n)
        local out = {}
        for _, el in ipairs(n.elements) do
            if Highlights.is(el) then out[#out + 1] = el end
        end
        return out
    end
    -- The pass after the moment that asked for it, run to its end.
    local function settle()
        wait(HighlightPages.WAIT + 0.3)
        for _ = 1, 60 do
            local hp = cur_ui().kobodraw.highlight_pages
            if not hp.work then break end
            wait(HighlightPages.STEP)
        end
        wait(0.3)
    end

    -- A highlight made by hand on page n, through KOReader's own save
    -- (which sends AnnotationsModified): the first words of the page's
    -- third text line. The reader goes back to PAGE after it.
    local function hand_made(n)
        local r = cur_ui()
        local doc = r.document
        r:handleEvent(Event:new("GotoPage", n))
        wait(0.5)
        local sel
        if rolling then
            local m = doc:getPageMargins()
            local cre = doc._document
            local all = cre:getTextFromPositions(m.left + 2, m.top + 2, 1264 - m.right - 2, 1680 - m.bottom - 2, false, false)
            local boxes = cre:getWordBoxesFromPositions(all.pos0, all.pos1, true)
            local b = boxes[3]
            local y = (b.y0 + b.y1) / 2
            sel = doc:getTextFromPositions({ x = b.x0 + 2, y = y }, { x = b.x0 + (b.x1 - b.x0) * 0.4, y = y }, true)
        else
            local l = doc:getPageTextBoxes(n)[3]
            local st = r.view.state
            local y = (l.y0 + l.y1) / 2
            sel = doc:getTextFromPositions({ x = l.x0 + 2, y = y, page = n, zoom = st.zoom, rotation = st.rotation },
                { x = l.x0 + (l.x1 - l.x0) * 0.4, y = y, page = n, zoom = st.zoom, rotation = st.rotation })
        end
        local hl = r.highlight
        hl.selected_text = { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = sel.pboxes, sboxes = sel.sboxes,
            drawer = "lighten", color = "green" }
        local index = hl:saveHighlight()
        hl:clear()
        hl.selected_text = nil
        local item = r.annotation.annotations[index]
        -- KOReader's own boxes of it on page n, in note units.
        local boxes = {}
        if rolling then
            for _, b in ipairs(doc:getScreenBoxesFromPositions(item.pos0, item.pos1, true) or {}) do
                if b.h ~= 0 then boxes[#boxes + 1] = { b.x, b.y, b.w, b.h } end
            end
        else
            local k = math.min(1264, 1680) / doc:getNativePageDimensions(n).w
            for _, b in ipairs(doc:getPageBoxesFromPositions(n, item.pos0, item.pos1) or {}) do
                boxes[#boxes + 1] = { b.x * k, b.y * k, b.w * k, b.h * k }
            end
        end
        r:handleEvent(Event:new("GotoPage", PAGE))
        wait(0.5)
        return item, boxes
    end

    local function index_of(item)
        for i, a in ipairs(cur_ui().annotation.annotations) do
            if a.drawer and Highlights.id(a) == Highlights.id(item) then return i end
        end
    end

    T.case(tag .. ": a book without a note of the owner's gets no highlight page", function()
        hand_made(OTHER)
        settle()
        T.eq(store:book_pages(book(), layout())[OTHER], nil, "a note was made")
        cur_ui().highlight:deleteHighlight(index_of(cur_ui().annotation.annotations[1]))
        settle()
    end)

    local hl_note_id, item
    T.case(tag .. ": a highlight made by hand on a page never opened gets a written note at KOReader's boxes", function()
        T.truthy(cur_ui().kobodraw:book_note_id(book()), "the book's own note")
        local boxes
        item, boxes = hand_made(OTHER)
        local t0 = time.monotonic()
        settle()
        note(string.format("%s: the highlight made to its note on disk: %.0f ms (the pass waits %.1f s first)",
            tag, ms(t0), HighlightPages.WAIT))
        local n, p = page_note(OTHER)
        T.truthy(n, "no note of the page")
        if not n then return end
        hl_note_id = n.id
        T.eq(p.empty, true, "it holds nothing of the owner's")
        local rs = rects(n)
        T.eq(#rs, #boxes, "one rectangle per KOReader box")
        for i, r in ipairs(rs) do
            local b = boxes[i]
            T.truthy(b and math.abs(r.x - b[1]) < 1.5 and math.abs(r.y - b[2]) < 1.5
                and math.abs(r.width - b[3]) < 1.5 and math.abs(r.height - b[4]) < 1.5,
                string.format("rectangle %d at %.1f,%.1f %.1fx%.1f, KOReader %s", i, r.x, r.y, r.width, r.height,
                    b and string.format("%.1f,%.1f %.1fx%.1f", b[1], b[2], b[3], b[4]) or "none"))
        end
        T.same(Highlights.data(rs[1]).pos0, item.pos0)
        local listed = {}
        for _, it in ipairs(PageOverlay.page_items(cur_ui().kobodraw:page_notes_opts())) do
            listed[#listed + 1] = it.text
        end
        T.same(listed, {}, "Notes in this book lists no page")
        local sent = false
        for _, id in ipairs(Protocol.notes_to_resend(store:list(), {}, nil)) do
            if id == n.id then sent = true end
        end
        T.truthy(sent, "the note goes to the hub at the next connection")
        local line = plugin.shared.sync:_raw_snapshot_line(n.id)
        T.truthy(line and line:find(Highlights.FIELD, 1, true), "the line carries the copy")
        note(string.format("%s: the note's line to the hub: %d bytes for %d rectangles", tag, #line, #rs))
    end)

    if rolling then
        T.case("epub: the picture of the highlight page is written; its size", function()
            wait(PageNotes.PICTURE_WAIT * 3)
            local n = store:load(hl_note_id)
            local path = n and store:page_picture(n)
            T.truthy(path, "no picture of the page")
            if path then
                local f = io.open(path, "rb")
                local size = f:seek("end")
                f:close()
                note(string.format("epub: the picture of a page: %d bytes (%.0f KB)", size, size / 1024))
            end
        end)
    end

    T.case(tag .. ": one step and a pass with nothing to do", function()
        local hp = cur_ui().kobodraw.highlight_pages
        local t0 = time.monotonic()
        hp:now(10)
        note(string.format("%s: a pass with nothing to do: %.1f ms for %d highlights", tag, ms(t0),
            #cur_ui().annotation.annotations))
        cur_ui().doc_settings:saveSetting(HighlightPages.KEY, nil)
        t0 = time.monotonic()
        hp:now(10)
        note(string.format("%s: a pass over every page again, nothing to change: %.1f ms", tag, ms(t0)))
    end)

    T.case(tag .. ": closing the book with a new highlight runs the pass then", function()
        local wait_before = HighlightPages.WAIT
        HighlightPages.WAIT = 1000
        local other2 = OTHER + 2
        hand_made(other2)
        local before = layout()
        local r = reopen(cur_ui())
        HighlightPages.WAIT = wait_before
        local pages = {}
        for l, ps in pairs(store:page_notes(book())) do
            for n in pairs(ps) do pages[#pages + 1] = (l == before and "" or "other:") .. n end
        end
        T.truthy(store:book_pages(book(), before)[other2], "no note of page " .. other2 .. " after closing; notes: "
            .. table.concat(pages, " ") .. "; layout " .. tostring(before) .. " then " .. tostring(layout()))
        r.kobodraw.highlight_pages:soon()
        settle()
    end)

    T.case(tag .. ": deleting the highlight in KOReader takes the copy out; the note stays, empty", function()
        local i = index_of(item)
        T.truthy(i, "the highlight is in KOReader")
        cur_ui().highlight:deleteHighlight(i)
        settle()
        local n = store:load(hl_note_id)
        T.truthy(n, "the note stays")
        T.eq(n and #n.elements, 0, "no elements: the hub leaves the page out")
    end)

    if rolling then
        T.case("epub: a new font size takes the old layout's page out and makes the new layout's", function()
            local r = cur_ui()
            local old = layout()
            local other2 = OTHER + 2
            local old_n = page_note(other2)
            T.truthy(old_n and #rects(old_n) > 0, "the page of the old layout has its copy")
            local size = r.document.configurable.font_size
            r:handleEvent(Event:new("SetFontSize", size + 4))
            for _ = 1, 60 do
                D.wait_real(0.5)
                local now = cur_ui()
                if layout() and layout() ~= old and not FlowingPage.unready(now) then break end
            end
            wait(0.5)
            cur_ui().kobodraw.highlight_pages:soon()
            settle()
            T.truthy(layout() ~= old, "the layout changed")
            local again = old_n and store:load(old_n.id)
            T.eq(again and #again.elements, 0, "the old layout's highlight page lost its copy")
            local found = false
            for _, p in pairs(store:book_pages(book(), layout())) do
                local n = store:load(p.id)
                if n and #rects(n) > 0 then found = true end
            end
            T.truthy(found, "a page of the new layout has the copy")
            cur_ui():handleEvent(Event:new("SetFontSize", size))
            for _ = 1, 60 do
                D.wait_real(0.5)
                local now = cur_ui()
                if layout() == old and not FlowingPage.unready(now) then break end
            end
            T.eq(layout(), old, "the layout is back")
            settle()
        end)
    end

    T.case(tag .. ": the cost with many highlights: planning, each step, a pass with nothing to do", function()
        local r = cur_ui()
        local doc = r.document
        local hl = r.highlight
        local first, made = PAGE + 1, 0
        -- Five highlights on each of 30 pages, through KOReader's save.
        for n = first, first + 29 do
            r:handleEvent(Event:new("GotoPage", n))
            local lines = {}
            if rolling then
                local m = doc:getPageMargins()
                local cre = doc._document
                local all = cre:getTextFromPositions(m.left + 2, m.top + 2, 1264 - m.right - 2, 1680 - m.bottom - 2, false, false)
                for _, b in ipairs(all and cre:getWordBoxesFromPositions(all.pos0, all.pos1, true) or {}) do
                    lines[#lines + 1] = { b.x0, (b.y0 + b.y1) / 2, b.x1 }
                end
            else
                for _, l in ipairs(doc:getPageTextBoxes(n) or {}) do
                    if l.x0 then lines[#lines + 1] = { l.x0, (l.y0 + l.y1) / 2, l.x1 } end
                end
            end
            for i = 1, math.min(5, #lines) do
                local l = lines[i]
                local a, b = { x = l[1] + 2, y = l[2] }, { x = l[1] + (l[3] - l[1]) * 0.5, y = l[2] }
                if not rolling then
                    local st = r.view.state
                    a.page, a.zoom, a.rotation = n, st.zoom, st.rotation
                    b.page, b.zoom, b.rotation = n, st.zoom, st.rotation
                end
                local sel = doc:getTextFromPositions(a, b, true)
                if sel and sel.pos0 then
                    hl.selected_text = { text = sel.text, pos0 = sel.pos0, pos1 = sel.pos1, pboxes = sel.pboxes,
                        drawer = "lighten", color = "yellow" }
                    if hl:saveHighlight() then made = made + 1 end
                    hl:clear()
                    hl.selected_text = nil
                end
            end
        end
        r:handleEvent(Event:new("GotoPage", PAGE))
        local hp = r.kobodraw.highlight_pages
        require("ui/uimanager"):unschedule(hp.task)
        hp.work = nil
        local t0 = time.monotonic()
        local work = hp:work_for(book())
        local plan_ms = ms(t0)
        local steps = {}
        while work do
            t0 = time.monotonic()
            local more = hp:step(work)
            steps[#steps + 1] = ms(t0)
            if not more then break end
        end
        table.sort(steps)
        local total = 0
        for _, v in ipairs(steps) do total = total + v end
        t0 = time.monotonic()
        hp:now(10)
        local idle = ms(t0)
        note(string.format("%s: %d highlights on 30 pages: planning %.1f ms, %d steps of median %.1f ms, at most %.1f ms (%.0f ms in all); then a pass with nothing to do %.1f ms",
            tag, made, plan_ms, #steps, steps[math.floor((#steps + 1) / 2)] or 0, steps[#steps] or 0, total, idle))
        T.truthy(made >= 100, "highlights made: " .. made)
        local n = 0
        for _, p in pairs(store:book_pages(book(), layout())) do
            if p.empty then n = n + 1 end
        end
        T.truthy(n >= 30, "highlight pages: " .. n)
        T.truthy((steps[#steps] or 0) < 500, "a step stalls the UI")
    end)

    if rolling then
        T.case("epub: the pictures of the highlight pages come one a second; their sizes", function()
            local sizes
            for _ = 1, 50 do
                wait(1)
                sizes = {}
                local missing = 0
                for _, p in pairs(store:book_pages(book(), layout())) do
                    local n = p.empty and store:load(p.id)
                    if n and #rects(n) > 0 then
                        local path = store:page_picture(n)
                        local f = path and io.open(path, "rb")
                        if f then
                            sizes[#sizes + 1] = f:seek("end")
                            f:close()
                        else
                            missing = missing + 1
                        end
                    end
                end
                if missing == 0 and #sizes > 0 then break end
            end
            table.sort(sizes)
            local total = 0
            for _, v in ipairs(sizes) do total = total + v end
            T.truthy(#sizes >= 30, "pictures: " .. #sizes)
            note(string.format("epub: %d page pictures: %.0f KB on average, %.0f to %.0f KB, %.1f MB in all", #sizes,
                total / math.max(#sizes, 1) / 1024, (sizes[1] or 0) / 1024, (sizes[#sizes] or 0) / 1024, total / 1048576))
        end)
    end

    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("highlight_pages.lua (" .. tag .. ")", PAGE, main)
