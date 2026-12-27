--[[
Ink on a footnote shown at the foot of its page, in the real KOReader
reader: run inside a real KOReader build started headless (tests/real/run.sh)
on the EPUB of make_epub.lua with its footnote shown in the page
(-cr-hint: footnote-inpage).

Checks: crengine names a word of the text above for a point on the footnote,
at whatever distance; ink there gets no word (WordAnchor, none), while ink on
the last line of the text and beside it in the margin gets that line; asking
leaves the reader's page as it was. A screenshot goes to
$KOBODRAW_REAL_OUT.
]]

local D = dofile(os.getenv("KOBODRAW_REAL") .. "/tests/real/drive.lua")
local Event = require("ui/event")

local T = D.T

local function main(ui)
    local FlowingPage = require("kobodraw.flowing_page")
    local Ink = require("kobodraw.ink")
    local WordAnchor = require("kobodraw.word_anchor")
    local X = require("kobodraw.excalidraw")
    local doc = ui.document
    local size = FlowingPage.size()

    -- The page whose text holds the link to the footnote.
    local n
    for i = 1, doc:getPageCount() do
        local a = FlowingPage.anchor(doc, i)
        if a and a.text and a.text:find("A sentence with a footnote", 1, true) then
            n = i
            break
        end
    end
    T.case("the page with the footnote is found", function() T.truthy(n) end)
    ui:handleEvent(Event:new("GotoPage", n))
    D.wait(1)
    D.shot("footnote-01-page")

    -- What the page shows by rows: the text lines crengine names a word of,
    -- and the lowest of them.
    local last
    FlowingPage.on_page(doc, n, function(cre)
        for y = 10, size.h - 10, 10 do
            local w = FlowingPage.word_at(cre, size.w / 2, y)
            local b = w and w.boxes[1]
            if b and (not last or b[2] > last[2]) then
                last = b
            end
        end
    end)
    D.note("last line of the text at", last[2], "to", last[2] + last[4], "of", size.h)
    local function anchor(x, y, w, h)
        local note = Ink.new_note{ id = "n", page = { n = n, w = size.w, h = size.h, layout = FlowingPage.layout(doc) } }
        local el = X.box("a", "rectangle", "#1e1e1e", 2, x, y, x + w, y + h, 1, 1)
        return FlowingPage.anchor_elements(doc, note, el)[el]
    end
    T.case("ink on the last line and beside it goes by that line", function()
        local a = anchor(last[1], last[2], 100, last[4])
        T.truthy(a.box, "no word")
        T.eq(a.box[2], last[2])
        a = anchor(-60, last[2], 40, last[4])
        T.eq(a.side, "left")
        T.eq(a.box[2], last[2])
    end)
    -- The footnote is the lowest text above the footer: its rows are the
    -- drawn ones below the last line.
    local bb = FlowingPage.bitmap(doc, n, require("ffi/blitbuffer").TYPE_BB8)
    local rows = {}
    for y = last[2] + last[4] + 4, size.h - 60 do
        for x = 0, size.w - 1 do
            if bb:getPixel(x, y):getColor8().a < 0x80 then
                rows[#rows + 1] = y
                break
            end
        end
    end
    bb:free()
    T.case("ink on the footnote gets no word, though crengine names one", function()
        T.truthy(#rows > 10, "no footnote below the text")
        local first, foot = rows[1], rows[#rows]
        D.note("the footnote is drawn from", first, "to", foot)
        local mid = math.floor(first + (foot - first) * 0.7)
        local ok, w = FlowingPage.on_page(doc, n, FlowingPage.word_at, 200, mid)
        T.truthy(ok and w, "crengine names a word there")
        T.eq(w.boxes[1][2], last[2], "one of the last line")
        T.eq(anchor(150, mid - 15, 100, 30).none, true)
        T.eq(anchor(-60, mid - 15, 40, 30).none, true, "beside it")
    end)
    T.case("the reader's page is as it was", function()
        T.eq(ui:getCurrentPage(), n)
        T.eq(#D.plugin_errors(), 0)
    end)
end

D.run("footnote.lua", 1, main)
