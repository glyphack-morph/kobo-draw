--[[
Ink on a page of a flowing book through a change of the font size
(word_anchor.lua, placed_ink.lua) in the real KOReader reader: run inside a
real KOReader build started headless on test.epub (tests/real/run.sh
installs the plugin and a user patch that loads this file), with partial
rerendering as the build has it, so KOReader lays the book out in the
background and then makes the reader anew. Screenshots go to
$KOBODRAW_REAL_OUT.

Checks: a loop drawn round a word with the pen and the font size changed at
once, before anything was saved, is on disk with its page's place and its
word; in the new layout it shows round the same word, wherever that is
now, and nowhere else; the book's line in the notes list opens the canvas
at that ink; back at the first size it is where it was drawn, pixel for
pixel; crengine keeps no selection and the reader's page is its own.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
D.ink = true
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local T = D.T
local Screen = Device.screen
local note, shot, wait = D.note, D.shot, D.wait

local START = 12
-- How far the loop goes outside the word's box, in pixels.
local OUT_X, OUT_Y = 26, 16

local function main(ui)
    local SW, SH = Screen:getWidth(), Screen:getHeight()
    local Canvas = require("kobodraw.canvas_widget")
    local FlowingPage = require("kobodraw.flowing_page")
    local PageOverlay = require("kobodraw.page_overlay")
    local WordAnchor = require("kobodraw.word_anchor")
    local ReaderUI = require("apps/reader/readerui")
    local font = ui.document.configurable.font_size
    local plugin = ui.kobodraw
    local store = plugin.shared.store
    -- The footer shows the time and the battery.
    local PAGE_H = SH - 80

    local function go_to(u, n)
        u:handleEvent(Event:new("GotoPage", n))
        wait(0.5)
    end
    -- Changes the font size and waits until the book is laid out: with
    -- partial rerendering KOReader makes a new reader for it.
    local function set_font(size)
        local old, partial = ReaderUI.instance, ReaderUI.instance.rolling.partial_rerendering
        old:handleEvent(Event:new("SetFontSize", size))
        for i = 1, 90 do
            D.wait_real(1)
            local u = ReaderUI.instance
            if u and u.postReaderReadyCallback == nil and u.kobodraw and u.document and not FlowingPage.unready(u)
                    and (not partial or u ~= old) then
                note("laid out after about", i, "s; reader made anew:", tostring(u ~= old))
                wait(1)
                return u
            end
        end
        error("the book was not laid out again")
    end
    -- The word at a point of the page shown: its text, its xpointers and
    -- its first box { x, y, w, h }.
    local function word_at(u, n, x, y)
        local ok, w = FlowingPage.on_page(u.document, n, function(cre)
            local got = FlowingPage.word_at(cre, x, y)
            local r = cre:getTextFromPositions(x, y, x, y, false, false)
            got.text = r and r.text
            return got
        end)
        T.truthy(ok, tostring(w))
        return w
    end
    local function box_of(u, n, from, to)
        local ok, boxes = FlowingPage.on_page(u.document, n, FlowingPage.word_boxes, from, to)
        T.truthy(ok and boxes, "no box: " .. tostring(boxes))
        return boxes[1]
    end
    -- The reader's screen with and without the page notes: where they
    -- differ ({ x1, y1, x2, y2 }), the flags left out, and how many pixels.
    local mm = Screen:getDPI() / 25.4
    local fx, fy, fw, fh = PageOverlay.moved_flag_rect(0, 0, SW, 0, mm)
    local function ink_on(u)
        local o = u.view.view_modules[PageOverlay.NAME]
        T.falsy(o.failed, "the overlay failed")
        o.failed = true
        UIManager:setDirty(u, "full")
        local without = D.grab()
        o.failed = false
        UIManager:setDirty(u, "full")
        local with = D.grab()
        local n, flag, box = 0, 0, nil
        for y = 0, SH - 1 do
            for x = 0, SW - 1 do
                local p, q = with:getPixel(x, y):getColorRGB32(), without:getPixel(x, y):getColorRGB32()
                if p.r ~= q.r or p.g ~= q.g or p.b ~= q.b then
                    if x >= fx and x < fx + fw and y >= fy and y < fy + fh then
                        flag = flag + 1
                    else
                        n = n + 1
                        box = box or { x, y, x, y }
                        box[1], box[2] = math.min(box[1], x), math.min(box[2], y)
                        box[3], box[4] = math.max(box[3], x), math.max(box[4], y)
                    end
                end
            end
        end
        without:free()
        return box, n, flag > 0, with
    end
    local function show(b)
        return b and string.format("(%.0f, %.0f) to (%.0f, %.0f)", b[1], b[2], b[3], b[4]) or "none"
    end
    -- The page as crengine draws it, against the reader's without notes.
    local function own_page(u, n)
        local o = u.view.view_modules[PageOverlay.NAME]
        o.failed = true
        UIManager:setDirty(u, "full")
        local now = D.grab()
        o.failed = false
        local alone = Blitbuffer.new(SW, SH, now:getType())
        FlowingPage.draw(u.document, n, alone)
        local share = D.differ(now, 0, 0, alone, 0, 0, SW, PAGE_H)
        now:free()
        alone:free()
        return share
    end

    local first = FlowingPage.layout(ui.document)
    T.case("a book opened for the first time: its layout goes by the hash it keeps, not by the one of the first paint", function()
        T.eq(first:match("^%S+"), tostring(ui.document:getDocumentRenderingHash(true)))
        T.eq(select(2, next(ui.doc_settings:readSetting(FlowingPage.KEY))), first)
    end)
    local word, drawn, before
    note("partial rerendering:", tostring(ui.rolling.partial_rerendering), "font size", font)

    go_to(ui, START)
    word = word_at(ui, START, SW * 0.4, SH * 0.3)
    local b = word.boxes[1]
    note("the word:", word.text, "at", b[1], b[2], b[3], b[4])
    local reader
    T.case("a loop round a word, the font size changed at once: the note is on disk with its page's place and its word", function()
        local path = {}
        local cx, cy = b[1] + b[3] / 2, b[2] + b[4] / 2
        for i = 0, 40 do
            local a = i / 40 * 2 * math.pi
            path[#path + 1] = { math.floor(cx + (b[3] / 2 + OUT_X) * math.cos(a)), math.floor(cy + (b[4] / 2 + OUT_Y) * math.sin(a)) }
        end
        D.stroke_path(D.TOOL_PEN, 1, path)
        wait(0.1)
        local n, flag
        drawn, n, flag, before = ink_on(ui)
        note("ink drawn", show(drawn), n, "pixels")
        T.truthy(drawn and n > 200, "no ink on the page")
        T.falsy(flag)
        shot("reflow-01-before")
        T.eq(store:book_pages(plugin:open_book(), first)[START], nil, "saved already: the test comes too late")
        reader = set_font(font + 2)
        local pages = store:page_notes(plugin:open_book() or reader.kobodraw:open_book())[first]
        local p = pages and pages[START]
        T.truthy(p, "no note in the first layout")
        local saved = store:load(p.id)
        T.eq(#saved.elements, 1)
        T.truthy(saved.page.anchor and saved.page.anchor.from, "no place of the page")
        local a = WordAnchor.of(saved.elements[1])
        T.truthy(a, "no word")
        note("its word:", a.from, a.to)
        T.eq(a.from, word.from)
        T.eq(a.to, word.to)
        T.same({ a.box[1], a.box[2], a.box[3], a.box[4] }, b)
    end)
    local at
    T.case("in the new layout the loop is round the same word, and nowhere else", function()
        local layout = FlowingPage.layout(reader.document)
        T.truthy(layout ~= first, "the layout did not change")
        at = FlowingPage.anchor_page(reader.document, layout, word.from)
        go_to(reader, at)
        local now = box_of(reader, at, word.from, word.to)
        local same = word_at(reader, at, now[1] + now[3] / 2, now[2] + now[4] / 2)
        note("the word is", same.text, "on page", at, "at", now[1], now[2], now[3], now[4])
        T.eq(same.text, word.text)
        T.truthy(now[1] ~= b[1] or now[2] ~= b[2] or at ~= START, "the word did not move: nothing is tested")
        local box, n, flag, bb = ink_on(reader)
        bb:free()
        note("ink now", show(box), n, "pixels; grey flag:", tostring(flag))
        T.truthy(box, "the ink does not show")
        local kx, ky = now[3] / b[3], now[4] / b[4]
        T.truthy(math.abs((box[1] + box[3]) / 2 - now[1] - now[3] / 2) <= 5
            and math.abs((box[2] + box[4]) / 2 - now[2] - now[4] / 2) <= 5, "its middle is not the word's")
        T.truthy(box[1] < now[1] and box[2] < now[2] and box[3] > now[1] + now[3] and box[4] > now[2] + now[4],
            "it is not round the word")
        T.truthy(box[1] >= now[1] - OUT_X * kx - 6 and box[3] <= now[1] + now[3] + OUT_X * kx + 6
            and box[2] >= now[2] - OUT_Y * ky - 6 and box[4] <= now[2] + now[4] + OUT_Y * ky + 6, "ink away from the word")
        shot("reflow-02-after")
        T.eq(own_page(reader, at), 0, "the reader's page is not crengine's own: a selection was left")
        for _, m in ipairs({ at - 1, at + 1 }) do
            go_to(reader, m)
            local other, __, ___, obb = ink_on(reader)
            obb:free()
            T.eq(show(other), "none", "ink on page " .. m)
        end
    end)
    T.case("the book's line in the notes list opens the canvas at that ink, not an empty sheet", function()
        go_to(reader, 3)
        reader.kobodraw:open_book_note({ from_list = true })
        wait(2)
        local c = Canvas.current()
        T.truthy(c and c.column, "no book canvas")
        T.eq(c and c:middle_page(), at)
        local e = c and c.column.held[at]
        T.truthy(e and e.placed and #e.placed.elements == 1, "the ink is not in the canvas")
        local now = box_of(reader, at, word.from, word.to)
        local bb = D.grab()
        local x, y = math.floor(now[1] - OUT_X - 10), math.floor(now[2] + now[4] / 2 - 4)
        note("dark pixels left of the word in the canvas:", D.dark(bb, x, y, OUT_X + 6, 8))
        T.truthy(D.dark(bb, x, y, OUT_X + 6, 8) > 0, "no ink beside the word")
        bb:free()
        shot("reflow-03-canvas")
        if c then c:onClose() end
        wait(1)
        T.eq(#store:book_page_ids(reader.kobodraw:open_book()), 1, "opening it made another note")
    end)
    T.case("back at the first font size the ink is where it was drawn", function()
        reader = set_font(font)
        T.eq(FlowingPage.layout(reader.document), first, "the layout did not come back")
        go_to(reader, START)
        local box, n, flag, bb = ink_on(reader)
        note("ink now", show(box), n, "pixels")
        T.eq(D.differ(bb, 0, 0, before, 0, 0, SW, PAGE_H), 0, "the page is not as it was")
        T.falsy(flag)
        bb:free()
        before:free()
        T.eq(own_page(reader, START), 0, "the reader's page is not crengine's own")
    end)
    T.case("a bar in the blank margin beside the text stays there after a font change", function()
        go_to(reader, START + 3)
        local w = word_at(reader, START + 3, 0, SH * 0.4)
        local edge, h = w.boxes[1][1], w.boxes[1][4]
        note("text starts at", edge, "KOReader's margin", reader.document:getPageMargins().left)
        T.truthy(edge > 2 * reader.document:getPageMargins().left, "no blank margin of the book's own")
        local x, y = math.floor(edge / 2), math.floor(SH * 0.4)
        D.stroke_path(D.TOOL_PEN, 1, { { x, y }, { x, y + h }, { x, y + 2 * h }, { x, y + 3 * h } })
        wait(0.1)
        reader = set_font(font + 2)
        go_to(reader, FlowingPage.anchor_page(reader.document, FlowingPage.layout(reader.document), w.from))
        local box, _, _, bb = ink_on(reader)
        bb:free()
        shot("reflow-04-bar")
        note("the bar now", show(box))
        T.truthy(box and box[3] < edge and math.abs((box[1] + box[3]) / 2 - x) <= 4, "not in the margin")
        reader = set_font(font)
    end)
    T.case("nothing was logged as an error by the plugin", function()
        local bad = D.plugin_errors()
        T.eq(#bad, 0, table.concat(bad, "\n"))
    end)
end

D.run("reflow.lua", START, main)
