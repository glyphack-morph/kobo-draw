--[[
The words of a page of a flowing book, drawn sharp at any zoom.

crengine draws a page at one size only, the reader's, and laying the book
out at another size moves the words. So the page at another zoom is that
picture scaled (page_backdrop.lua), and this draws the words again over
it, at the zoom, each where crengine has it: the page stays the reader's
page, line for line, and ink stays on its words.

Finding them (find), once per page:
- crengine gives the text of each text node and the box of any part of it
  (getTextFromXPointer, getWordBoxesFromPositions). A word here is what
  stands between two spaces, its punctuation with it; one broken over
  lines is one per line, with the hyphen crengine draws.
- It does not say which font a word is in. The tags give a first guess
  (bold, italic, monospace), HarfBuzz lays the word out in that font as
  crengine does (libs/libkoreader-xtext, which KOReader's own text uses),
  and the result is held against the word's pixels in the reader's page
  (mismatch). Only a word that looks the same there is drawn: the other
  fonts are tried next, those the book brings along too, and a word that
  fits none (a letter the font lacks, small capitals, coloured or underlined
  text) stays the scaled picture. On the books tried a word in its own font
  scores under LIMIT and one in another font above it.
- The size comes from the word's width, once per font and height of the
  line; the box's height itself grows with the line spacing.
- With a heavier weight, other kerning or a font of the book, letters stand
  elsewhere than HarfBuzz puts them: crengine is asked where each one is.
- What is left of the page without these words (rest) says which parts of the
  picture are needed: next to none on a page of text.

Drawing them (paint), once per zoom: every letter from FreeType at the
size nearest to the zoom's, as far apart as on the page.

crengine calls run inside FlowingPage.on_page, which goes to the page and
back. The fonts and the words of the last pages are kept for the book open, as
long as its layout stays.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")

local FlowingPage = require("kobodraw.flowing_page")

local abs, ceil, floor, max, min = math.abs, math.ceil, math.floor, math.max, math.min

local PageWords = {}

-- The most a word may differ from the reader's page to be drawn: 0 is the
-- same pixels, 1 no ink in common. Under SURE nothing better is looked for.
local LIMIT, SURE = 0.1, 0.06
-- The limit where letters stand between two pixels, which here they never do,
-- and for a word whose font is known: one of two letters has little ink.
local LIMIT_BETWEEN = 0.14
-- The size words are laid out at; positions are in parts of the font size.
local EM = 1000
-- The fonts after this many are the book's own, at most MOST_OWN of them.
local BOOKS_OWN, MOST_OWN = 8, 12
-- How far a line may lie from where the box says, in pixels.
local SHIFT = 2
-- How far right of its box's edge a word may start: crengine moves one whose
-- first letter leans out to the left.
local STARTS = { 0, 1, 2, 3, -1 }
-- How many words of a text node, all in one font as they are, are tried before
-- the node is left a picture; and how many of one box height and page for the
-- size of a font the tags do not speak for.
local TRIES = 3
-- After this many pages in a row with next to no word in a font known here, no
-- more are looked for in this layout: looking in vain takes the longest.
local MOST_VAIN = 3
-- The words of this many pages are kept.
local MOST_PAGES = 12
-- What is left of the page this close together, in rows, is scaled in one go.
local BAND_GAP = 8
-- The pictures of letters of this many sizes are kept, all fonts together.
local MOST_SIZES = 60
-- A word that differs this much where it should look best is not in this font.
local HOPELESS = 0.4
-- How much of what is left to a bolder weight FreeType adds, as crengine does.
local BOLDER = 0.15
-- Ink lighter than this is not black text, and lighter than LIGHT none.
local BLACK, LIGHT = 0x30, 0xC0

local uint8pt = ffi.typeof("uint8_t *")
local uint32pt = ffi.typeof("uint32_t *")

-- The font files a book brings along, by path: copied out of the open book the
-- first time its words are looked for, as FreeType opens files only. One book
-- at a time; the last one's are deleted then, which leaves an open one whole.
-- The names come back with every start of KOReader, so what one leaves in
-- memory (/tmp on the Kobo) the next replaces; a book gets names of its own,
-- as KOReader keeps an open font by its name.
local own = { files = {}, books = 0 }
local FILE = "/tmp/kobodraw-font-%d-%d"

local function own_fonts(document)
    if own.book == document.file then
        return own.files
    end
    for _, file in ipairs(own.files) do
        os.remove(file)
    end
    own = { book = document.file, files = {}, books = own.books + 1 }
    local cre = document._document
    if not (cre.getDocumentFileContent and cre.getEmbeddedFontList and next(cre:getEmbeddedFontList() or {})) then
        return own.files
    end
    local package = (cre:getDocumentFileContent("META-INF/container.xml") or ""):match('full%-path="([^"]+)"')
    local folder = (package or ""):match("^(.*/)") or ""
    for href in (package and cre:getDocumentFileContent(package) or ""):gmatch('href="([^"]+)"') do
        if #own.files < MOST_OWN and href:lower():find("%.[tow][to]f[f2]*$") then
            local name = (folder .. href):gsub("%%(%x%x)", function(x) return string.char(tonumber(x, 16)) end)
            while name:find("[^/]+/%.%./") do
                name = name:gsub("[^/]+/%.%./", "", 1)
            end
            local data = cre:getDocumentFileContent(name)
            local path = FILE:format(own.books, #own.files + 1)
            os.remove(path)
            local f = data and io.open(path, "wb")
            if f and f:write(data) and f:close() then
                own.files[#own.files + 1] = path
            else
                os.remove(path)
            end
        end
    end
    return own.files
end

-- The fonts a word can be in: the reader's font and the monospace one, each
-- plain, italic, bold and bold italic, as crengine picks their files (1 to
-- 8), then the book's own.
local Fonts = {}
Fonts.__index = Fonts

function Fonts.new(document)
    local cre = require("libs/libkoreader-cre")
    local c = document.configurable or {}
    -- known: the size and the line, { size, base }, of the words of one font
    -- and box height; was: the font the last word with a guess was in, by it;
    -- pages: what find gave, the last page last; vain: see MOST_VAIN.
    local self = setmetatable({ files = {}, laid = {}, sizes = {}, count = 0, known = {}, was = {}, pages = {},
        vain = 0 }, Fonts)
    local heavier = 100 * (tonumber(c.font_base_weight) or 0)
    for f, family in ipairs({ document:getFontFace(), document.monospace_font }) do
        local weights = cre.getFontFaceAvailableWeights and cre.getFontFaceAvailableWeights(family) or {}
        for style = 0, 3 do
            -- As crengine does: the font file nearest to the weight wanted,
            -- its letters made bolder or thinner by what is left.
            local want, have = (style >= 2 and 700 or 400) + heavier, nil
            for _, w in ipairs(weights) do
                if not have or abs(w - want) < abs(have - want) then have = w end
            end
            have = have or style >= 2 and 700 or 400
            local file, index = cre.getFontFaceFilenameAndFaceIndex(family, have >= 600, style % 2 == 1)
            self.files[4 * (f - 1) + style + 1] = file and { file, max(0, index or 0), (want - have) / 100 } or false
        end
    end
    for _, file in ipairs(own_fonts(document)) do
        if pcall(require("ffi/freetype").newFaceSize, file, EM, 0) then
            self.files[#self.files + 1] = { file, 0, heavier / 100 }
        end
    end
    -- Its kerning modes are off, simple, light and full HarfBuzz.
    local kerning = tonumber(c.font_kerning) or 3
    self.features = { kerning > 0 and "+kern" or "-kern", kerning >= 3 and "+liga" or "-liga" }
    -- Letters stand whole pixels apart, but not with the last mode in KOReader
    -- newer than 2026.07.
    self.whole = not (document.setFontFractionalPositioning and kerning >= 3)
    self.limit = self.whole and LIMIT or LIMIT_BETWEEN
    return self
end

-- Font i at `px` pixels: { ftsize, bold (the strength to embolden by) }.
function Fonts:size(i, px)
    local key = i .. ":" .. px
    local s = self.sizes[key]
    if not s then
        local file = self.files[i]
        s = { ftsize = require("ffi/freetype").newFaceSize(file[1], px, file[2]), glyphs = {} }
        if file[3] ~= 0 then
            s.bold = s.ftsize:getEmboldenHalfStrength(file[3] * BOLDER)
        end
        if self.count >= MOST_SIZES then
            self.sizes, self.count = {}, 0
        end
        self.sizes[key], self.count = s, self.count + 1
    end
    return s
end

-- The fonts of the document as it is laid out now, kept from page to page:
-- the first page of a book takes the longest.
local kept = {}
function Fonts.of(document)
    local layout = document.file .. FlowingPage.layout(document)
    if kept.layout ~= layout then
        kept = { layout = layout, fonts = Fonts.new(document) }
    end
    return kept.fonts
end

-- The picture of a glyph: { bb, l, t }.
function Fonts:glyph(i, px, index)
    local s = self:size(i, px)
    local g = s.glyphs[index]
    if not g then
        g = s.ftsize:renderGlyphByIndex(index, s.bold)
        s.glyphs[index] = g
    end
    return g
end

-- Lays `text` out in font i: its glyphs { index, dx, dy, advance, char (the
-- number of its first letter) } and its width, in parts of the font size; nil
-- when the font lacks a letter. The space after a word can move its end
-- (kerning), so it is laid out with one.
function Fonts:lay(i, text)
    local font = self.laid[i]
    if not font then
        font = { ftsize = require("ffi/freetype").newFaceSize(self.files[i][1], EM, self.files[i][2]),
            hb_features = self.features }
        font.getFallbackFont = function(n) return n == 0 and font or false end
        local face = font.ftsize.face
        font.ascender = face.ascender / face.units_per_EM
        font.height = font.ascender - face.descender / face.units_per_EM
        self.laid[i] = font
    end
    local xt = require("libs/libkoreader-xtext").new(text .. " ", font, false, false, nil)
    xt:measure()
    local line = xt:shapeLine(1, #xt)
    xt:free()
    local glyphs, x = {}, 0
    for k = 1, #line - 1 do
        local g = line[k]
        if g.font_num ~= 0 or g.glyph == 0 then
            return nil
        end
        glyphs[k] = { g.glyph, g.x_offset / EM, g.y_offset / EM, g.x_advance / EM, g.text_index }
        x = x + g.x_advance
    end
    return x > 0 and glyphs or nil, x / EM
end

-- The font the tags around a text node speak for.
local ITALIC = { i = true, em = true, cite = true, dfn = true, var = true }
local BOLD = { b = true, strong = true, th = true, h1 = true, h2 = true, h3 = true, h4 = true, h5 = true, h6 = true }
local MONO = { code = true, pre = true, tt = true, kbd = true, samp = true }
local function guess(node)
    local bold, italic, mono = 0, 0, 0
    for tag in node:gmatch("/([%a%d]+)") do
        bold = BOLD[tag] and 2 or bold
        italic = ITALIC[tag] and 1 or italic
        mono = MONO[tag] and 4 or mono
    end
    return 1 + bold + italic + mono
end

-- What stands between words; the last is the no-break space.
local SPACE = { [" "] = true, ["\n"] = true, ["\t"] = true, ["\r"] = true, ["\194\160"] = true }

-- A letter crengine puts a hyphen after when it breaks a word there; after a dash
-- or a slash, or between Chinese signs, a line ends without one. The last is the
-- soft hyphen.
local function hyphenated(char)
    return char:find("^[%a\195-\223\225]") or char == "\194\173"
end

-- True when the word with the box b on the page (8 bit) ends in a hyphen: a
-- short bar halfway up the small letters, and nothing over or under it. Not
-- looked at are the rows a line under the text may be in.
local function ends_in_bar(page, b)
    local h = b.y1 - b.y0
    local y1, y2 = max(0, b.y0 + floor(h / 4)), min(page:getHeight(), b.y0 + floor(3 * h / 4)) - 1
    local bar = 0
    for x = min(page:getWidth() - 1, b.x1), max(0, b.x0), -1 do
        local top, bottom
        for y = y1, y2 do
            if ffi.cast(uint8pt, page.data)[y * tonumber(page.stride) + x] < LIGHT then
                top, bottom = top or y, y
            end
        end
        local middle = top and ((top + bottom) / 2 - b.y0) / h
        if top and bottom - top < h / 6 and middle > 0.45 and middle < 0.74 then
            bar = bar + 1
        elseif top or bar > 0 then
            break
        end
    end
    return bar >= h / 10
end

-- The words of page n, crengine on it: { text, x, y, w, h, guess (a font), node,
-- at (where the text starts in the node), before, after (true when its node has a
-- space there) }. page() gives the page as it is drawn (8 bit): a word too long
-- for a line is broken anywhere, without a hyphen, and only that tells.
function PageWords.of(cre, n, page)
    local split = require("util").splitToChars
    local out = {}
    local function boxes(node, i, j)
        return cre:getWordBoxesFromPositions(node .. i, node .. j, true) or {}
    end
    local function add(node, font, b, chars, i, j, hyphen)
        if b.x1 > b.x0 and b.y1 > b.y0 then
            -- A soft hyphen shows only where the word is broken.
            local text, last = table.concat(chars, "", i, j):gsub("\194\173", ""), out[#out]
            if hyphen and not (last and last.y == b.y0 and last.x < b.x0) then
                hyphen = ends_in_bar(page(), b)
            end
            out[#out + 1] = { text = text .. (hyphen and not text:find("-$") and "-" or ""),
                x = b.x0, y = b.y0, w = b.x1 - b.x0, h = b.y1 - b.y0, guess = font,
                node = node, at = i - 1, before = SPACE[chars[i - 1]], after = SPACE[chars[j + 1]] }
        end
    end
    local function parts(xp)
        local node, at = (xp or ""):match("^(.*%.)(%d+)$")
        return node, tonumber(at)
    end
    -- The start of the next page that has one: it is empty for a page without
    -- text of its own and after the last page.
    local stop
    for m = n + 1, cre:getPages() do
        stop = cre:getPageXPointer(m)
        if stop and stop ~= "" then break end
        stop = nil
    end
    local stop_node, stop_at = parts(stop)
    local function next_node(xp)
        xp = cre:getNextVisibleChar(xp)
        if xp and not (stop and cre:compareXPointers(xp, stop) ~= 1) then
            return (parts(xp))
        end
    end
    local start = cre:getPageXPointer(n)
    local node, at = parts(start)
    if not (node and node:find("text%(%)")) then
        node, at = start and next_node(start), 0
    end
    while node do
        local chars, font = split(cre:getTextFromXPointer(node .. at) or ""), guess(node)
        local last = node == stop_node and stop_at or #chars
        local i = at
        while true do
            while i < last and SPACE[chars[i + 1]] do i = i + 1 end
            local j = i
            while j < last and not SPACE[chars[j + 1]] do j = j + 1 end
            local b = j > i and boxes(node, i, j) or {}
            if not b[1] then
                break
            end
            while b[2] do
                -- Broken over lines: a is the first letter on the second.
                local a, z = i + 1, j
                while a < z do
                    local m = floor((a + z) / 2)
                    if boxes(node, i, m)[2] then z = m else a = m + 1 end
                end
                local first = boxes(node, i, a - 1)[1]
                if not first then
                    break
                end
                add(node, font, first, chars, i + 1, a - 1, hyphenated(chars[a - 1]) and hyphenated(chars[a]))
                i, b = a - 1, boxes(node, a - 1, j)
            end
            if b[1] and not b[2] then
                -- Cut short by the end of the page it goes on after it.
                add(node, font, b[1], chars, i + 1, j,
                    chars[j + 1] and hyphenated(chars[j]) and hyphenated(chars[j + 1]))
            end
            i = j
        end
        local after = next_node(node .. #chars)
        node, at = after ~= node and after or nil, 0
    end
    return out
end

-- Where the glyphs of a word stand at the font size `size`: { index, x (from
-- the word's left end), y (above the line) }, in pixels of the page: `whole`
-- pixels apart or not, with `x_of` where it says for each letter.
local function placed(glyphs, size, whole, x_of)
    local out, x = {}, 0
    for k, g in ipairs(glyphs) do
        x = x_of and x_of(g[5]) or x
        out[k] = { g[1], x + g[2] * size, g[3] * size }
        x = x + (whole and floor(g[4] * size + 0.5) or g[4] * size)
    end
    return out
end

-- Draws placed glyphs of font i, `px` pixels large, into bb: the word's left
-- end at x, its line at `base`, `zoom` times as far apart as on the page.
local function draw_glyphs(fonts, bb, i, px, glyphs, x, base, zoom)
    for _, g in ipairs(glyphs) do
        local r = fonts:glyph(i, px, g[1])
        local w, h = r.bb:getWidth(), r.bb:getHeight()
        if w > 0 and h > 0 then
            bb:colorblitFrom(r.bb, floor(x + g[2] * zoom + 0.5) + r.l, floor(base - g[3] * zoom + 0.5) - r.t,
                0, 0, w, h, Blitbuffer.COLOR_BLACK)
        end
    end
end

-- How much word w drawn in font i differs from the page (8 bit), see LIMIT.
-- `size` is the font size, `base` the line's height in the box, `start` how
-- far the first letter stands from the box's left edge.
local function mismatch(fonts, page, w, i, glyphs, size, base, start)
    local x1, x2 = max(0, w.x), min(page:getWidth(), w.x + w.w)
    local y1, y2 = max(0, w.y), min(page:getHeight(), w.y + w.h)
    if x2 <= x1 or y2 <= y1 then
        return 1
    end
    local mine = fonts.scratch
    if not mine or mine:getWidth() < x2 - x1 or mine:getHeight() < y2 - y1 then
        mine = Blitbuffer.new(page:getWidth(), max(200, y2 - y1), Blitbuffer.TYPE_BB8)
        fonts.scratch = mine
    end
    mine:paintRect(0, 0, x2 - x1, y2 - y1, Blitbuffer.COLOR_WHITE)
    draw_glyphs(fonts, mine, i, size, glyphs, w.x - x1 + start, w.y - y1 + base, 1)
    local diff, ink, darkest, line = 0, 0, 0xFF, false
    local a0, b0 = ffi.cast(uint8pt, page.data) + x1, ffi.cast(uint8pt, mine.data)
    -- Every other row says as much as all of them.
    for y = 0, y2 - y1 - 1, 2 do
        local a, b = a0 + (y1 + y) * tonumber(page.stride), b0 + y * tonumber(mine.stride)
        local more = 0
        for x = 0, x2 - x1 - 1 do
            local p, q = a[x], b[x]
            diff, ink, more = diff + abs(p - q), ink + 510 - p - q, more + q - p
            if p < darkest then darkest = p end
        end
        -- A line under or through the word is lost when it is drawn again.
        line = line or more > 0.6 * 255 * (x2 - x1)
    end
    return (line or ink == 0 or darkest > BLACK) and 1 or diff / ink
end

-- Finds the words of page n that can be drawn sharp, crengine on it.
local function find(cre, fonts, n, page)
    local known, was = fonts.known, fonts.was
    local words = fonts.vain >= MOST_VAIN and {} or PageWords.of(cre, n, function() return page end)
    -- How many words of one font and box height were tried for their size.
    local out, tried = {}, {}

    -- Word w in font i when it looks there as on the page: true, with what
    -- paint needs written into it. `sure`: its text node is in that font.
    local function fits(w, i, glyphs, width, sure)
        local key = i .. ":" .. w.h
        local font, near = fonts.laid[i], floor(w.w / width + 0.5)
        local at = known[key]
        if not at and i ~= w.guess and (tried[key] or 0) >= TRIES or near < 1
                or at and i ~= w.guess and abs(width * at.size - w.w) > max(8, 0.1 * w.w) then
            return false
        end
        -- With the size known, a word a pixel off its place is over LIMIT.
        local enough = at and fonts.limit or SURE
        local x_of, best
        local function try(size, base, start)
            local set = placed(glyphs, size, fonts.whole, x_of)
            start = start or max(0, -fonts:glyph(i, size, set[1][1]).l)
            local score = mismatch(fonts, page, w, i, set, size, base, start)
            if not best or score < best.score then
                best = { size = size, base = base, start = start, glyphs = set, score = score }
            end
        end
        local function look()
            best = nil
            if at then
                try(at.size, at.base)
            else
                for _, size in ipairs({ near, near - 1, near + 1 }) do
                    local base = floor((w.h - font.height * size) / 2 + font.ascender * size + 0.5)
                    for _, shift in ipairs({ 0, -1, 1, -SHIFT, SHIFT }) do
                        if size > 0 and not (best and best.score <= enough) then
                            try(size, base + shift)
                        end
                    end
                end
            end
            for _, start in ipairs(STARTS) do
                if best.score > enough and best.score < HOPELESS then
                    try(best.size, best.base, start)
                end
            end
            return best.score <= (sure and LIMIT_BETWEEN or fonts.limit)
        end
        local good = look()
        if not good and (i == w.guess or i > BOOKS_OWN) then
            -- crengine sets letters otherwise for a heavier weight, other
            -- kerning or spacing: it says where each one is.
            local xs = {}
            x_of = function(char)
                local x = xs[char]
                if not x then
                    local b = cre:getWordBoxesFromPositions(w.node .. w.at + char - 1, w.node .. w.at + char, true)
                    b = b and b[1]
                    -- A hyphen added at the end of a line is no letter of it.
                    x = b and b.x0 >= w.x and b.x0 <= w.x + w.w and b.y0 == w.y and b.x0 - w.x or nil
                    xs[char] = x
                end
                return x
            end
            good = look()
        end
        if not at then
            tried[key] = (tried[key] or 0) + 1
            known[key] = good and { size = best.size, base = best.base } or nil
        end
        if good then
            w.font, w.glyphs, w.size, w.base, w.start = i, best.glyphs, best.size, best.base, best.start
            was[w.guess] = i
        end
        return good
    end

    -- The font of each text node, or how many of its words fit none.
    local font_of, missed = {}, {}
    local function in_font(w, i, sure)
        local glyphs, width
        if fonts.files[i] then
            glyphs, width = fonts:lay(i, w.text)
        end
        if glyphs and fits(w, i, glyphs, width, sure) then
            font_of[w.node] = i
            out[#out + 1] = w
            return true
        end
    end
    local function in_any(w)
        -- What the last word with this guess turned out to be in, the guess,
        -- then the others.
        local last, first = was[w.guess], w.guess
        if last and in_font(w, last) or first ~= last and in_font(w, first) then
            return true
        end
        for i = 1, #fonts.files do
            if i ~= last and i ~= first and in_font(w, i) then
                return true
            end
        end
    end
    -- The widest first: they say font and size best.
    table.sort(words, function(a, b) return a.w > b.w end)
    for _, w in ipairs(words) do
        local i, misses = font_of[w.node], missed[w.node] or 0
        if i then
            in_font(w, i, true)
        elseif misses < TRIES and not in_any(w) then
            missed[w.node] = misses + 1
        end
    end
    fonts.scratch = nil
    if #words > 20 then
        fonts.vain = #out < #words / 10 and fonts.vain + 1 or 0
    end
    out.fonts, out.all = fonts, #words
    return out
end

-- What is left of the page (8 bit) without the words: rects { x1, y1, x2, y2 }
-- from top to bottom, BAND_GAP or more apart. The words go from the page. A
-- letter may lean a little out of its word's box.
local function rest_of(page, words)
    local W, H = page:getWidth(), page:getHeight()
    for _, w in ipairs(words) do
        local lean = ceil(w.h / 8)
        local x, y = max(0, w.x - lean), max(0, w.y)
        page:paintRect(x, y, min(W, w.x + w.w + lean) - x, min(H, w.y + w.h) - y, Blitbuffer.COLOR_WHITE)
    end
    -- Four pixels at a time.
    local rest = {}
    for y = 0, H - 1 do
        local row = ffi.cast(uint32pt, ffi.cast(uint8pt, page.data) + y * tonumber(page.stride))
        local x1, x2 = W, 0
        for x = 0, floor(W / 4) - 1 do
            if row[x] ~= 0xFFFFFFFF then
                x1, x2 = min(x1, 4 * x), 4 * x + 4
            end
        end
        if x2 > 0 then
            local last = rest[#rest]
            if not last or y - last[4] >= BAND_GAP then
                last = { W, y, 0, 0 }
                rest[#rest + 1] = last
            end
            last[1], last[3], last[4] = min(last[1], x1), max(last[3], x2), y + 1
        end
    end
    return rest
end

-- The words of page n of the document that can be drawn sharp: { font,
-- glyphs, size, x, y, w, h, base, start }, with the fonts to draw them in,
-- the rest of the page (rest_of) and how many words it has (all). `page` is
-- the page as the reader shows it (FlowingPage.bitmap), given by a function.
function PageWords.find(document, n, page)
    local fonts = Fonts.of(document)
    for _, words in ipairs(fonts.pages) do
        if words.n == n then
            return words
        end
    end
    page = page()
    local grey = Blitbuffer.new(page:getWidth(), page:getHeight(), Blitbuffer.TYPE_BB8)
    grey:blitFrom(page, 0, 0, 0, 0, page:getWidth(), page:getHeight())
    local ok, out = FlowingPage.on_page(document, n, find, fonts, n, grey)
    if ok then
        out.n, out.rest = n, rest_of(grey, out)
        if #fonts.pages >= MOST_PAGES then
            table.remove(fonts.pages, 1)
        end
        table.insert(fonts.pages, out)
    end
    grey:free()
    if not ok then
        error(out, 0)
    end
    return out
end

-- Paints the words over bb, which holds the part (x, y) of the page scaled
-- by `zoom`, or of its rest.
function PageWords.paint(words, zoom, x, y, bb)
    local fonts, W, H = words.fonts, bb:getWidth(), bb:getHeight()
    local shown = {}
    for _, w in ipairs(words) do
        local x1, y1 = floor(w.x * zoom - x), floor(w.y * zoom - y)
        local x2, y2 = ceil((w.x + w.w) * zoom - x), ceil((w.y + w.h) * zoom - y)
        if x1 < W and y1 < H and x2 > 0 and y2 > 0 then
            shown[#shown + 1] = w
            x1, y1 = max(0, x1), max(0, y1)
            bb:paintRect(x1, y1, min(W, x2) - x1, min(H, y2) - y1, Blitbuffer.COLOR_WHITE)
        end
    end
    for _, w in ipairs(shown) do
        draw_glyphs(fonts, bb, w.font, max(1, floor(w.size * zoom + 0.5)), w.glyphs, (w.x + w.start) * zoom - x,
            (w.y + w.base) * zoom - y, zoom)
    end
end

return PageWords
