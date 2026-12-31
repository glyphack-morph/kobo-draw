--[[
A stand-in for an open KOReader paging document (PDF, DjVu) for the page
under a page note (page_backdrop.lua). MuPDF is not in the simulator, so
it mirrors exactly what page_backdrop.lua uses of the real one:

- document:getNativePageDimensions(pageno) returns a size with w and h
  (frontend/document/document.lua, Document:getNativePageDimensions,
  lines 139 to 151);
- document._document:openPage(pageno) returns a page whose
  page:draw(dc, bb, offset_x, offset_y, render_mode) fills the whole of bb
  with the part of the page at dc's zoom that starts at the offset, in
  zoomed pixels, and page:close() (document.lua lines 514 to 516, and
  base/ffi/mupdf.lua page:draw, lines 706 to 710, and draw_new, lines 717
  to 750: the bbox from the offset and bb's size, white first);
- document.configurable.contrast, saturation and background_cleanup,
  document.render_mode and document.render_color (document.lua lines 504
  to 511, pdfdocument.lua line 39, Document:updateColorRendering).

Every page is the same 300 by 420 points: a light grey band at the top,
twelve lines of four dark "words" and a block that is red when the
document renders colour and grey otherwise. FakeDocument.color_at gives
the colour of a native point. Every draw is recorded in doc.draws as
{ page, zoom, x, y, w, h, gamma }.
]]

local Blitbuffer = require("ffi/blitbuffer")

local floor, max, min = math.floor, math.max, math.min

local FakeDocument = {}

FakeDocument.W, FakeDocument.H = 300, 420
FakeDocument.TEXT = { 0x10, 0x10, 0x10 }
FakeDocument.BAND = { 0xD0, 0xD0, 0xD0 }
FakeDocument.RED = { 0xE0, 0x30, 0x30 }
FakeDocument.GREY = { 0x70, 0x70, 0x70 }

-- The rects of a page in points, each { x, y, w, h, colour }.
local function rects(color)
    local out = { { 20, 2, 260, 18, FakeDocument.BAND } }
    for k = 0, 11 do
        for j = 0, 3 do
            out[#out + 1] = { 20 + 70 * j, 30 + 30 * k, 50, 10, FakeDocument.TEXT }
        end
    end
    out[#out + 1] = { 150, 385, 120, 25, color and FakeDocument.RED or FakeDocument.GREY }
    return out
end

-- The colour { r, g, b } of the native point (x, y) of a page.
function FakeDocument.color_at(x, y, color)
    local found = { 0xFF, 0xFF, 0xFF }
    for _, r in ipairs(rects(color)) do
        if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then
            found = r[5]
        end
    end
    return found
end

-- A new document of `pages` pages; render_color as given.
function FakeDocument.new(opts)
    opts = opts or {}
    local doc = {
        draws = {},
        render_color = opts.color ~= false,
        render_mode = 0,
        configurable = { contrast = opts.contrast or 1.0, saturation = 1.0, background_cleanup = 0 },
        pages = opts.pages or 10,
    }
    function doc:getNativePageDimensions(pageno)
        assert(pageno >= 1 and pageno <= self.pages, "no page " .. tostring(pageno))
        return { w = FakeDocument.W, h = FakeDocument.H }
    end
    local page_mt = {}
    page_mt.__index = page_mt
    function page_mt:draw(dc, bb, ox, oy)
        local zoom = dc:getZoom()
        local w, h = bb:getWidth(), bb:getHeight()
        doc.draws[#doc.draws + 1] = { page = self.n, zoom = zoom, x = ox, y = oy, w = w, h = h,
            gamma = dc:getGamma() }
        bb:fill(Blitbuffer.COLOR_WHITE)
        for _, r in ipairs(rects(doc.render_color)) do
            local x1 = max(0, floor(r[1] * zoom + 0.5) - ox)
            local y1 = max(0, floor(r[2] * zoom + 0.5) - oy)
            local x2 = min(w, floor((r[1] + r[3]) * zoom + 0.5) - ox)
            local y2 = min(h, floor((r[2] + r[4]) * zoom + 0.5) - oy)
            if x2 > x1 and y2 > y1 then
                local c = r[5]
                bb:paintRectRGB32(x1, y1, x2 - x1, y2 - y1, Blitbuffer.ColorRGB32(c[1], c[2], c[3], 0xFF))
            end
        end
    end
    function page_mt:close()
        self.closed = true
    end
    doc._document = {
        openPage = function(_, n)
            return setmetatable({ n = n }, page_mt)
        end,
    }
    -- The text layer: the dark words, unless the document is a scan.
    doc.scan = opts.scan == true
    function doc:getPageTextBoxes(n)
        assert(n >= 1 and n <= self.pages, "no page " .. tostring(n))
        return not self.scan and FakeDocument.text_lines() or {}
    end
    function doc:getTextFromPositions(p0, p1)
        return FakeDocument.text_between(p0, p1)
    end
    -- KoptInterface:getPageBoxesFromPositions: the boxes of the words
    -- between two page points, in page points.
    function doc:getPageBoxesFromPositions(n, p0, p1)
        assert(n >= 1 and n <= self.pages, "no page " .. tostring(n))
        return FakeDocument.text_between(p0, p1).pboxes
    end
    return doc
end

-- The text layer of every page of FakeDocument.new, as
-- PdfDocument:getPageTextBoxes gives it: lines with x0, y0, x1, y1 of
-- words with x0, y0, x1, y1 and word ("k.j", line k and word j from 0).
function FakeDocument.text_lines()
    local lines = {}
    for k = 0, 11 do
        local y0 = 30 + 30 * k
        local line = { x0 = 20, y0 = y0, x1 = 280, y1 = y0 + 10 }
        for j = 0, 3 do
            line[#line + 1] = { x0 = 20 + 70 * j, y0 = y0, x1 = 70 + 70 * j, y1 = y0 + 10, word = k .. "." .. j }
        end
        lines[#lines + 1] = line
    end
    return lines
end

-- What KoptInterface:getTextFromNativePositions gives for two page points:
-- the words from the one nearest p0 to the one nearest p1 in reading
-- order, a pbox per line, and p0, p1 as they came.
function FakeDocument.text_between(p0, p1)
    local lines = FakeDocument.text_lines()
    local function nearest(p)
        local best, bi, bj
        for i, line in ipairs(lines) do
            for j, w in ipairs(line) do
                local dx, dy = (w.x0 + w.x1) / 2 - p.x, (w.y0 + w.y1) / 2 - p.y
                local d = dx * dx + dy * dy
                if not best or d < best then
                    best, bi, bj = d, i, j
                end
            end
        end
        return bi, bj
    end
    local i0, j0 = nearest(p0)
    local i1, j1 = nearest(p1)
    if i1 < i0 or (i1 == i0 and j1 < j0) then
        i0, j0, i1, j1 = i1, j1, i0, j0
    end
    local words, boxes = {}, {}
    for i = i0, i1 do
        local a, b = i == i0 and j0 or 1, i == i1 and j1 or 4
        local line = lines[i]
        for j = a, b do
            words[#words + 1] = line[j].word
        end
        boxes[#boxes + 1] = { x = line[a].x0, y = line.y0, w = line[b].x1 - line[a].x0, h = line.y1 - line.y0 }
    end
    return { text = table.concat(words, " "), pos0 = p0, pos1 = p1, pboxes = boxes, sboxes = boxes }
end

--[[
A stand-in for an open flowing book (crengine, flowing_page.lua), with what
flowing_page.lua uses of KOReader's CreDocument (credocument.lua) and its
raw document (base/cre.cpp):

- provider "crengine", getPageCount(), getDocumentRenderingHash(extended),
  getVisiblePageCount(), isRerenderingDelayed(), _nightmode_images,
  _smooth_scaling;
- _document:getCurrentPos(), gotoPage(n), gotoPos(pos) and
  drawCurrentPage(bb, color, ...), which draws the page crengine is on into
  the whole of bb: 32 bit with color, 8 bit without;
- scroll mode: _view_mode, _document:setViewMode(mode), setVisiblePageCount,
  and getCurrentPage. In it the document stands at any
  pixel, and drawing a page or asking for its words fails, as crengine
  would place them by the screen;
- _document:getPageXPointer(n), getPageFromXPointer(xp),
  isXPointerInDocument(xp), getTextFromXPointers(xp0, xp1) and
  clearSelection(), over a text of numbered words that flows into pages
  of FakeDocument.words_per_page(size) words: page n starts at word
  (n - 1) * that, xpointer "/body/w[k]", text "w<k>" separated by spaces.
  doc.selected is true while getTextFromXPointers left a selection;
- getFullHeight(), getHeaderHeight(), getPrevVisibleChar(xp) and the word
  boxes from one page start to the next: the lines of the page crengine is
  on. doc.salt goes into the rendering hash and moves nothing;
- _document:getTextFromPositions(x0, y0, x1, y1) over the dark words the
  page draws, the nearest word to a point as crengine gives it (also from
  the margins and between two lines), getWordBoxesFromPositions, and
  getPageMargins(). The words have xpointers of the page they are drawn on,
  "/p[n]/l[i]/w[j].e", which name the same place in every layout. With
  doc.words_flow the words flow as the text of the page anchors does: an
  xpointer then also names the layout it was made in ("/s[size]" in
  front), and in another layout it is the word that lies as far into the
  book (FakeDocument.flowed), usually on another page.

A page is white with lines of dark "words" `size` pixels high (the layout:
a new size moves every line, as a new font size does), the first word of
each line as wide as the page number times 4, and a red block (grey
without colour) at the bottom right. FakeDocument.flowing_color_at gives
the colour of a pixel. Every draw is recorded in doc.draws as { page, w,
h, color }.
]]

function FakeDocument.flowing_rects(n, size, w, h)
    local out = {}
    local y = 30
    while y + size < h - 80 do
        out[#out + 1] = { 20, y, 4 * n, size, FakeDocument.TEXT }
        out[#out + 1] = { 30 + 4 * n, y, w - 60 - 4 * n, size, FakeDocument.TEXT }
        y = y + 2 * size
    end
    out[#out + 1] = { w - 140, h - 60, 120, 40, FakeDocument.RED }
    return out
end

function FakeDocument.flowing_color_at(n, size, w, h, x, y, color)
    local found = { 0xFF, 0xFF, 0xFF }
    for _, r in ipairs(FakeDocument.flowing_rects(n, size, w, h)) do
        if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then
            found = r[5] == FakeDocument.RED and not color and FakeDocument.GREY or r[5]
        end
    end
    return found
end

-- The words of a page of the layout `size`: fewer as the font grows.
function FakeDocument.words_per_page(size)
    return math.floor(4800 / (size * size))
end

-- How many words a page of the layout `size` draws on a w by h screen.
local function drawn_words(size, w, h)
    return #FakeDocument.flowing_rects(1, size, w, h) - 1
end

-- The word k (from 1, in reading order) of page n in the layout `from`,
-- in the layout `to`: its page and number there.
function FakeDocument.flowed(n, k, from, to, w, h)
    if from == to then
        return n, k
    end
    local per_from, per_to = FakeDocument.words_per_page(from), FakeDocument.words_per_page(to)
    local at = (n - 1) * per_from + (k - 1) * per_from / drawn_words(from, w, h)
    local page = floor(at / per_to)
    return page + 1, floor((at - page * per_to) / per_to * drawn_words(to, w, h) + 1e-9) + 1
end

-- opts: pages (default 30), size (the layout, default 12), words_flow.
function FakeDocument.flowing(opts)
    opts = opts or {}
    local doc = {
        provider = "crengine", draws = {}, pages = opts.pages or 30, size = opts.size or 12,
        visible = 1, delayed = false, _nightmode_images = true, _smooth_scaling = false,
        words_flow = opts.words_flow == true,
        SCROLL_VIEW_MODE = 0, PAGE_VIEW_MODE = 1, _view_mode = 1,
    }
    function doc:getHeaderHeight() return 0 end
    function doc:getCurrentPos() return self._document:getCurrentPos() end
    doc.margins = { left = 20, right = 30, top = 30, bottom = 80 }
    function doc:getPageMargins() return self.margins end
    function doc:getPageCount() return self.pages end
    function doc:getDocumentRenderingHash() return 1000 + self.size + (self.salt or 0) end
    function doc:getVisiblePageCount() return self.visible end
    function doc:isRerenderingDelayed() return self.delayed end
    local cre = { page = 1 }
    -- The document whose layout counts: the reader's copy of this one
    -- when tests/page_reader.lua made one (cre.owner).
    local function book() return cre.owner or doc end
    -- Page n starts at n * 1000; `into` is how far past it scroll mode is.
    cre.mode, cre.into, cre.settled = 1, 0, true
    function cre:getCurrentPos()
        self.settled = true
        return self.page * 1000 + self.into
    end
    function cre:getCurrentPage() return self.page end
    function cre:gotoPage(n)
        if self.settled then
            self.page, self.into = n, 0
        end
        self.settled = true
    end
    function cre:gotoPos(pos)
        self.page = math.floor(pos / 1000)
        self.into = self.mode == 0 and pos % 1000 or 0
    end
    -- After a switch the first gotoPage ends where crengine stood, unless
    -- it was asked for the position before.
    function cre:setViewMode(mode) self.mode, self.settled = mode, false end
    function cre:getVisiblePageCount() return 1 end
    local function in_pages()
        assert(cre.mode == 1, "crengine is not in page mode")
    end
    -- Text, as base/cre.cpp gives it for the page crengine is on: the
    -- words are the dark rects of a line, xpointer "/p[n]/l[i]/w[j].0"
    -- at the start of word j of line i of page n and ".1" at its end.
    local function words()
        local list = {}
        local screen = require("device").screen
        local rs = FakeDocument.flowing_rects(cre.page, book().size, screen:getWidth(), screen:getHeight())
        for k = 1, #rs - 1 do
            local r = rs[k]
            list[#list + 1] = { x0 = r[1], y0 = r[2], x1 = r[1] + r[3], y1 = r[2] + r[4],
                i = math.floor((k + 1) / 2), j = (k + 1) % 2 + 1 }
        end
        return list
    end
    -- The word nearest a point: of the line it is on, the space down to the
    -- next line included, the nearest word. None on a page that is a
    -- picture (doc.no_words).
    local function at(x, y)
        local best, dx, line
        for _, w in ipairs(book().no_words and {} or words()) do
            local gx = max(w.x0 - x, x - w.x1 + 1, 0)
            if not best or (w.i ~= line and w.y0 <= y) or (w.i == line and gx < dx) then
                best, dx, line = w, gx, w.i
            end
        end
        return best
    end
    local function xp(w, e)
        return string.format("%s/p[%d]/l[%d]/w[%d].%d", book().words_flow and "/s[" .. book().size .. "]" or "",
            cre.page, w.i, w.j, e)
    end
    local function parse(p)
        local size, rest = tostring(p):match("^/s%[(%d+)%](/.*)$")
        local n, i, j, e = (rest or tostring(p)):match("^/p%[(%d+)%]/l%[(%d+)%]/w%[(%d+)%]%.(%d)$")
        n, i, j, e = tonumber(n), tonumber(i), tonumber(j), tonumber(e)
        if n and size then
            local screen = require("device").screen
            local k
            n, k = FakeDocument.flowed(n, 2 * i + j - 2, tonumber(size), book().size, screen:getWidth(), screen:getHeight())
            i, j = math.floor((k + 1) / 2), (k + 1) % 2 + 1
        end
        return n, i, j, e
    end
    doc.text_calls = 0
    function cre:getTextFromPositions(x0, y0, x1, y1)
        in_pages()
        book().text_calls = book().text_calls + 1
        local a, b = at(x0, y0), at(x1, y1)
        if not (a and b) then
            return nil
        end
        if b.i < a.i or (b.i == a.i and b.j < a.j) then
            a, b = b, a
        end
        local text = {}
        for _, w in ipairs(words()) do
            local k, ka, kb = w.i * 10 + w.j, a.i * 10 + a.j, b.i * 10 + b.j
            if k >= ka and k <= kb then
                text[#text + 1] = string.format("p%dl%dw%d", cre.page, w.i, w.j)
            end
        end
        return { text = table.concat(text, " "), pos0 = xp(a, 0), pos1 = xp(b, 1) }
    end
    -- The y of an xpointer in the book (page n starts at n * 1000), its x
    -- and the bottom of its word.
    function cre:getPosFromXPointer(p)
        local n, i, j = parse(p)
        local screen = require("device").screen
        local r = FakeDocument.flowing_rects(n, book().size, screen:getWidth(), screen:getHeight())[2 * i + j - 2]
        return n * 1000 + r[2], r[1], n * 1000 + r[2] + r[4]
    end
    function doc:getPosFromXPointer(p) return cre:getPosFromXPointer(p) end
    -- CreDocument:getPageFromXPointer: the page an xpointer is on.
    function doc:getPageFromXPointer(p)
        return (parse(p))
    end
    function cre:compareXPointers(p1, p2)
        local n1, i1, j1, e1 = parse(p1)
        local n2, i2, j2, e2 = parse(p2)
        if not (n1 and n2) then
            return nil
        end
        local a, b = ((n1 * 1000 + i1) * 10 + j1) * 2 + e1, ((n2 * 1000 + i2) * 10 + j2) * 2 + e2
        return a == b and 0 or (a < b and 1 or -1)
    end
    doc.box_calls = 0
    function cre:getHeaderHeight() return 0 end
    function cre:getFullHeight() return book().pages * 1000 end
    function cre:getPrevVisibleChar(p) return p end
    function cre:getWordBoxesFromPositions(p0, p1)
        in_pages()
        if p0:find("^/body/") then
            return words()
        end
        book().box_calls = book().box_calls + 1
        local n0, i0, j0 = parse(p0)
        local n1, i1, j1 = parse(p1)
        assert(n0 == cre.page and n1 == cre.page, "word boxes of another page than the one crengine is on")
        local out = {}
        for i = i0, i1 do
            local line
            for _, w in ipairs(words()) do
                if w.i == i and (i > i0 or w.j >= j0) and (i < i1 or w.j <= j1) then
                    line = line and { x0 = line.x0, y0 = line.y0, x1 = w.x1, y1 = w.y1 }
                        or { x0 = w.x0, y0 = w.y0, x1 = w.x1, y1 = w.y1 }
                end
            end
            out[#out + 1] = line
        end
        return out
    end
    function cre:drawCurrentPage(bb, color)
        in_pages()
        local n, w, h = self.page, bb:getWidth(), bb:getHeight()
        assert(n >= 1 and n <= doc.pages, "no page " .. tostring(n))
        assert((bb:getType() == Blitbuffer.TYPE_BBRGB32) == (color == true), "color goes with a 32 bit buffer")
        doc.draws[#doc.draws + 1] = { page = n, w = w, h = h, color = color }
        bb:fill(Blitbuffer.COLOR_WHITE)
        for _, r in ipairs(FakeDocument.flowing_rects(n, book().size, w, h)) do
            local c = r[5] == FakeDocument.RED and not color and FakeDocument.GREY or r[5]
            bb:paintRectRGB32(r[1], r[2], r[3], r[4], Blitbuffer.ColorRGB32(c[1], c[2], c[3], 0xFF))
        end
    end
    local function word_of(p)
        return tonumber(tostring(p):match("^/body/w%[(%d+)%]$"))
    end
    book().anchor_calls = 0
    function cre:getPageXPointer(n)
        return string.format("/body/w[%d]", (n - 1) * FakeDocument.words_per_page(book().size))
    end
    function cre:isXPointerInDocument(p)
        local k = word_of(p)
        if not k and tostring(p):find("^/s%[") then
            return parse(p) ~= nil
        end
        return k ~= nil and k < book().pages * FakeDocument.words_per_page(12)
    end
    function cre:getPageFromXPointer(p)
        book().anchor_calls = book().anchor_calls + 1
        local k = word_of(p)
        if not k then
            return parse(p) or 1
        end
        return math.min(book().pages, math.floor(k / FakeDocument.words_per_page(book().size)) + 1)
    end
    function cre:getTextFromXPointers(p0, p1)
        local a, b = word_of(p0), word_of(p1)
        local out = {}
        for k = a, b - 1 do
            out[#out + 1] = "w" .. k
        end
        book().selected = true
        return table.concat(out, " ")
    end
    function cre:clearSelection()
        book().selected = false
    end
    doc._document = cre
    return doc
end

return FakeDocument
