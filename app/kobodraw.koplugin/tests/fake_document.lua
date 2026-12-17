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
    return doc
end

return FakeDocument
