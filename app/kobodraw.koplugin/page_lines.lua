--[[
A page of a flowing book as lines of text: what the note of a page that shows
nothing but text keeps of it instead of a picture (page_notes.lua). The Mac
shows the lines as text under the ink, and a note of another layout opens on
them (page_backdrop.lua).

The lines (of): the words of the page (page_words.lua) with the same box top
and height are one line, sorted from left to right, joined by one space;
pieces of a word in different tags, which stand against each other, stay one
word. A page is more than text, and gets a picture as before, when
- it has no words, or more lines than a page block takes (Book.lines);
- a word is in a table, in a line read from right to left, or raised or
  lowered as in a formula (a raised link is the mark of a footnote): a plain
  line would say something else than the page;
- two texts stand side by side in one line: two tags far apart, or a gap much
  wider than another in the line, where justifying widens all of them alike;
- a line is mostly gaps;
- a line lies over another: a small block of lines inside a line;
- it lies far into a tag of very many texts, an index: that takes too long;
- something is left of the page, drawn in grey, once the words are taken from
  it (only_words): a picture, a rule, a border, the bullet or number crengine
  draws before a list item, a footnote shown at the foot of the page. The line
  under a link counts as its text.
In doubt it is a picture.

Drawing them (bitmap): in the reader's font as it is now, not the one the page
had, each line's words spread over the line's width as in justified text, so a
word stands about where it stood. KOReader's own text widget draws, which
takes a letter the font lacks from another one.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")

local Book = require("kobodraw.book")
local FlowingPage = require("kobodraw.flowing_page")
local PageWords = require("kobodraw.page_words")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

local PageLines = {}

-- The most pixels left of a page of text once its words are gone.
PageLines.LIMIT = 24
-- How far a letter may reach out of its word's box, in heights of the box.
local LEAN = 1 / 8
-- The line under a link lies in this part of the box, from below.
local UNDER = 1 / 3
-- Words of two tags without a space in either are one word when they are this
-- near each other, in heights of the box; this far apart two tags are two
-- texts side by side.
local TOUCH, APART = 1 / 20, 2
-- The most texts in one tag before the page's: crengine counts them for every
-- word it is asked for, and an index of 2,500 in one paragraph takes most of a
-- second a page on a fast computer.
local MANY = 300
-- So are two sides of a gap this wide, in heights of the box, when it is
-- UNEVEN times as wide as the narrowest of its line, or its line is more gap
-- than word (a row of stars, which stands close together as one text).
local WIDE, UNEVEN, SPARSE = 1, 3, 1 / 2
-- Lines that share more than this part of the lower one's height, and any of
-- their width, lie over each other.
local OVER = 1 / 4

local uint8pt = ffi.typeof("uint8_t *")
local uint32pt = ffi.typeof("uint32_t *")

-- True when a word cannot be part of a plain line. The bytes are the first
-- of a Hebrew, Arabic, Syriac or Thaana letter.
local function not_plain(w)
    return w.node:find("/t[dh][%[/]") or w.node:find("/su[bp][%[/]") and not w.node:find("/a[%[/]")
        or w.text:find("[\214-\223]")
end

-- The words of a page (PageWords.of) as its lines { x, y, w, h, text, words },
-- from top to bottom; nil when they are no plain lines. Pure.
function PageLines.join(words)
    local lines, by_box = {}, {}
    for _, w in ipairs(words) do
        if not_plain(w) then
            return nil
        end
        local key = w.y .. " " .. w.h
        local line = by_box[key]
        if not line then
            line = { y = w.y, h = w.h, words = {} }
            by_box[key], lines[#lines + 1] = line, line
        end
        table.insert(line.words, w)
    end
    for _, line in ipairs(lines) do
        table.sort(line.words, function(a, b) return a.x < b.x end)
        local text, last, narrow, wide, filled = {}, nil, math.huge, 0, 0
        for _, w in ipairs(line.words) do
            local gap = last and w.x - last.x - last.w
            if gap and w.node ~= last.node and gap > APART * w.h then
                return nil
            end
            if gap and gap > TOUCH * w.h then
                narrow, wide = min(narrow, gap), max(wide, gap)
            end
            -- A slanted letter may reach over the space before it.
            text[#text + 1] = gap and (last.after or w.before or gap > TOUCH * w.h) and " " or ""
            text[#text + 1] = w.text
            last, filled = w, filled + w.w
        end
        line.x, line.w, line.text = line.words[1].x, last.x + last.w - line.words[1].x, table.concat(text)
        if wide > WIDE * line.h and (wide >= UNEVEN * narrow or filled < SPARSE * line.w) then
            return nil
        end
    end
    table.sort(lines, function(a, b)
        if a.y ~= b.y then
            return a.y < b.y
        end
        return a.x < b.x
    end)
    for i, a in ipairs(lines) do
        for k = i + 1, #lines do
            local b = lines[k]
            local shared = min(a.y + a.h, b.y + b.h) - b.y
            if shared <= 0 then
                break
            end
            if shared > OVER * min(a.h, b.h) and a.x < b.x + b.w and b.x < a.x + a.w then
                return nil
            end
        end
    end
    return lines[1] and lines
end

-- True when the page drawn in bb (8 bit) shows nothing but these lines (join),
-- which go from it.
local function only_words(document, bb, lines)
    local W, H = bb:getWidth(), bb:getHeight()
    local function clear(x1, y1, x2, y2)
        x1, y1 = max(0, floor(x1)), max(0, floor(y1))
        bb:paintRect(x1, y1, min(W, ceil(x2)) - x1, min(H, ceil(y2)) - y1, Blitbuffer.COLOR_WHITE)
    end
    -- KOReader's bar at the top is no part of the page.
    clear(0, 0, W, document:getHeaderHeight())
    for _, l in ipairs(lines) do
        local lean = l.h * LEAN
        for _, w in ipairs(l.words) do
            -- Twice as far up and down: tight lines are lower than their letters.
            clear(w.x - lean, l.y - 2 * lean, w.x + w.w + lean, l.y + l.h + 2 * lean)
        end
        clear(l.x, l.y + l.h * (1 - UNDER), l.x + l.w, l.y + l.h)
    end
    local left = 0
    for y = 0, H - 1 do
        local row = ffi.cast(uint8pt, bb.data) + y * tonumber(bb.stride)
        local four = ffi.cast(uint32pt, row)
        for i = 0, floor(W / 4) - 1 do
            if four[i] ~= 0xFFFFFFFF then
                for x = 4 * i, 4 * i + 3 do
                    left = left + (row[x] ~= 0xFF and 1 or 0)
                end
            end
        end
        if left > PageLines.LIMIT then
            break
        end
    end
    return left <= PageLines.LIMIT
end

-- The lines of page n of the layout shown, as a page block keeps them
-- (Book.lines); nil when the page shows more than text, or crengine cannot say.
function PageLines.of(document, n)
    local start = document._document:getPageXPointer(n) or ""
    if (tonumber(start:match("text%(%)%[(%d+)%]")) or 0) > MANY then
        return nil
    end
    local bb
    local function page()
        bb = bb or FlowingPage.bitmap(document, n, Blitbuffer.TYPE_BB8)
        return bb
    end
    local ok, words = FlowingPage.on_page(document, n, PageWords.of, n, page)
    local lines = ok and PageLines.join(words)
    local kept = lines and Book.lines(lines)
    local plain
    if kept and #kept == #lines then
        ok, plain = pcall(function() return only_words(document, page(), lines) end)
    end
    if bb then
        bb:free()
    end
    return ok and plain and kept or nil
end

-- The size of the letters the widgets are first laid out at, in pixels.
local TRY = 40

-- A new buffer of w by h pixels, of `kind` as in FlowingPage.bitmap, with the
-- lines in it, in the font the open `document` shows.
function PageLines.bitmap(document, lines, w, h, kind)
    local Font = require("ui/font")
    local TextWidget = require("ui/widget/textwidget")
    local screen = require("device").screen
    local file, index
    if FlowingPage.is(document) then
        file, index = require("libs/libkoreader-cre").getFontFaceFilenameAndFaceIndex(document:getFontFace(), false, false)
    end
    local function widget(text, px)
        -- getFace makes sizes larger by the screen's.
        local size = px * 100 / screen:scaleBySize(100)
        local face = file and Font:getFace(file, size, index and max(0, index)) or Font:getFace("cfont", size)
        return TextWidget:new{ text = text, face = face, padding = 0 }
    end
    -- The size of the letters by the height of the line: a line is as wide as
    -- its text at that size, or wider when it is justified. One in narrower
    -- letters than the reader's font (slanted ones) gets the size it fits at.
    local fits, sizes = {}, {}
    for i, l in ipairs(lines) do
        local t = widget(l.text, TRY)
        fits[i] = max(1, min(l.h, TRY * l.w / max(1, t:getSize().w)))
        t:free()
        sizes[l.h] = sizes[l.h] or {}
        table.insert(sizes[l.h], fits[i])
    end
    for height, list in pairs(sizes) do
        table.sort(list)
        sizes[height] = list[ceil(#list / 4)]
    end
    local bb = Blitbuffer.new(w, h, kind)
    bb:fill(Blitbuffer.COLOR_WHITE)
    for i, l in ipairs(lines) do
        local row, wide = {}, 0
        for word in l.text:gmatch("[^ ]+") do
            local t = widget(word, min(sizes[l.h], fits[i]))
            row[#row + 1], wide = t, wide + t:getSize().w
        end
        local x, gap = l.x, (l.w - wide) / max(1, #row - 1)
        for _, t in ipairs(row) do
            local size = t:getSize()
            t:paintTo(bb, floor(x + 0.5), floor(l.y + (l.h - size.h) / 2 + 0.5))
            x = x + size.w + gap
            t:free()
        end
    end
    return bb
end

return PageLines
