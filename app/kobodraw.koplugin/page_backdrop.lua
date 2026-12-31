--[[
One page of the open KOReader document drawn under the ink of a canvas, at
the note rect (0, 0, w, h): the page of a page note. The renderer calls
backdrop:draw(bb, view, renderer) right after it cleared a rect and
painted the page pattern, so the page covers the pattern and every
element is painted over it (render.lua). The page is never an element
and nothing of it is stored: it is rendered from the document, held in
memory while the canvas shows it and freed with free().

Rendering is the expensive step (MuPDF, hundreds of ms on the device), so
it happens once per zoom, never per stroke, strip or frame:

- A clean render needs the page at the view's zoom. When the part it
  needs is not held at that zoom, the page is rendered once at that zoom
  into a buffer of the canvas buffer's type (part()): the whole page
  while it has at most HOLD_SCREENS screens of pixels, else the part on
  screen and MARGIN of a screen around it, as KOReader renders only part
  of a page too large for its cache. Every later render at that zoom (the
  strips under a finished or erased stroke, a pan that ends inside the
  held part) is one blit from it.
- Rough frames (pans, pinches, drags) are black and white fast updates,
  which leave grey and coloured pixels where they were. They draw a black
  and white copy of the held page instead (threshold at BLACK_BELOW),
  made with one pass over the held page the first time a rough frame
  needs it after a render, then blitted like the page, or stretched with
  nearest neighbour sampling (stretch.lua) while a pinch changes the
  zoom, as pictures are. Text stays readable while it moves. What the held
  part does not cover is left white in those frames.
- The page's edge is a one pixel line over its outermost pixels (EDGE),
  four clipped fills after the page's pixels.

How the page is rendered mirrors Document.renderPage (KOReader's
frontend/document/document.lua, the part from "We need a draw context"
to page:close()): a DrawContext with the zoom, the reader's contrast
(configurable.contrast, the gamma ReaderKoptListener gives the reader's
view), saturation and background cleanup, then page:draw of the
document's own page into the buffer at an offset. It does not go through
the DocCache: the page part is held here anyway, so a cached tile would
be a second copy that pushes the reader's own pages out of the cache, and
a tile in the cache can be freed by it at any time. It skips the reflow
and page optimisation of koptinterface.lua, which would move the page's
content away from the note rect. Colour follows the document: MuPDF
renders in colour when the reader does (document.render_color).

Memory: the held part is at most HOLD_SCREENS screens of pixels of the
canvas buffer's type, its black and white copy as much again once a
gesture needed it. On the Libra Colour (32 bpp) at fit width (the page
1264 pixels wide, 1264 x 1788 for an A4 page) that is 9 MB, 18 MB with
the copy; at any higher zoom at most 2.25 screens, 19 MB, 38 MB with the
copy.

The document goes through this object only: document:getNativePageDimensions
(page) and document._document:openPage(page) with :draw(dc, bb, x, y,
render_mode) and :close(), so tests pass a fake document.

Pages that cannot zoom. A page of a flowing book (flowing_page.lua) is
drawn by crengine at the view's size only, and a picture of a page (the
PNG kept beside a note of a flowing book made with another layout, given
as `picture`) is a file at one size. So are the lines of text
such a note has without a picture (given as `lines`), drawn in the font of
the open document (page_lines.lua). All are the page at zoom 1, w by h
pixels. At zoom 1 the page of a flowing book is drawn straight into the
held part, which is then the whole page; at any other zoom the page at
zoom 1 is made in a buffer of its own (drawn, or decoded from the
picture or drawn from the lines), the held part is scaled smoothly from it (scale_part) and the
buffer is freed at once, so it is held only while one page renders. The
words of a flowing book's page are drawn again at the zoom over that
(page_words.lua), so its text is as sharp as at zoom 1, and only what else
the page shows is scaled. They are looked for once per page and kept with
it; when that fails the whole page is scaled. The setting page_text says
when all this is done (quick()); else the page at zoom 1 is stretched with
nearest neighbour sampling, less work and jagged.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local logger = require("logger")

local FlowingPage = require("kobodraw.flowing_page")
local Images = require("kobodraw.images")
local PageLines = require("kobodraw.page_lines")
local PageWords = require("kobodraw.page_words")
local Raster = require("kobodraw.raster")
local Stretch = require("kobodraw.stretch")

local ceil, floor, max, min, sqrt = math.ceil, math.floor, math.max, math.min, math.sqrt

local PageBackdrop = {}
PageBackdrop.__index = PageBackdrop

-- The whole page is held while it has at most this many screens of
-- pixels; a larger one holds the part on screen and MARGIN of the
-- screen's width and height around it on each side, as many pixels.
PageBackdrop.HOLD_SCREENS = 2.25
PageBackdrop.MARGIN = (sqrt(PageBackdrop.HOLD_SCREENS) - 1) / 2
-- Grey level under which a page pixel is black in rough frames.
PageBackdrop.BLACK_BELOW = 0xA0
-- The page's edge, a one pixel line over its outermost pixels, so a page
-- with white margins stands apart from the white canvas: light grey in
-- clean renders, black in rough frames. Their fast update shows only
-- black and white, so a grey line would be lost there, and while the page
-- moves its edge is what shows where the page ends.
PageBackdrop.EDGE = Blitbuffer.ColorRGB32(0xAA, 0xAA, 0xAA, 0xFF)
PageBackdrop.EDGE_ROUGH = Blitbuffer.ColorRGB32(0, 0, 0, 0xFF)

local uint8pt = ffi.typeof("uint8_t *")
local uint32pt = ffi.typeof("uint32_t *")

-- o: document, page (1 based), w, h (the page rect in note units); or
-- picture (the path of a picture of the page) or else lines (Book.lines) with
-- the open document for its font, w, h. settings: the
-- plugin's, for page_text; without them the page is always drawn sharp.
function PageBackdrop.new(o)
    return setmetatable({
        document = o.document, page = o.page, w = o.w, h = o.h, picture = o.picture,
        lines = not o.picture and o.lines or nil,
        settings = o.settings,
        -- The held part: { bb, rough, scale, x, y, w, h, quick }, the part's
        -- rect in page pixels at scale, rough its black and white copy or
        -- nil, quick true when it was only stretched.
        held = nil,
        -- The zoom at which Clean was tapped with this page on screen.
        cleaned = nil,
        -- Page renders done, for tests and the log.
        renders = 0,
        -- True once a render failed: the page is left out from then on.
        broken = false,
        -- The words of a flowing book's page (page_words.lua), false when
        -- they cannot be drawn, nil until a zoom needs them.
        words = nil,
        -- With `later` set (the column of pages, canvas_pages.lua) a clean
        -- draw never renders: it paints what is held, stretched when of
        -- another zoom, and sets `due`; prepare() renders.
        later = o.later or false,
        due = false,
    }, PageBackdrop)
end

-- The size of page `page` of a document in its own units, { w, h }: its
-- native size, or the view's for a flowing book.
function PageBackdrop.size(document, page)
    if FlowingPage.is(document) then
        return FlowingPage.size()
    end
    return document:getNativePageDimensions(page)
end

-- The height in note units of page `page` of a document that is `w` note
-- units wide.
function PageBackdrop.height(document, page, w)
    local size = PageBackdrop.size(document, page)
    return w * size.h / size.w
end

-- The page's screen rect at `view`: x, y, w, h in whole pixels.
function PageBackdrop:screen_rect(view)
    local s = view.scale
    local x, y = view:to_screen(0, 0)
    return floor(x + 0.5), floor(y + 0.5), floor(self.w * s + 0.5), floor(self.h * s + 0.5)
end

-- The part of a page of W by H pixels placed at screen (sx, sy) to hold
-- for a screen of sw by sh: x, y, w, h in page pixels. The whole page
-- when small enough (HOLD_SCREENS), else the screen grown by MARGIN on
-- each side, inside the page. Pure.
function PageBackdrop.part(W, H, sx, sy, sw, sh)
    if W * H <= PageBackdrop.HOLD_SCREENS * sw * sh then
        return 0, 0, W, H
    end
    local mx, my = floor(sw * PageBackdrop.MARGIN), floor(sh * PageBackdrop.MARGIN)
    local x1, y1 = max(0, -sx - mx), max(0, -sy - my)
    local x2, y2 = min(W, -sx + sw + mx), min(H, -sy + sh + my)
    if x2 <= x1 or y2 <= y1 then
        return 0, 0, 0, 0
    end
    return x1, y1, x2 - x1, y2 - y1
end

-- Renders the part (x, y) of the page at `zoom` into bb, its size, the
-- way Document.renderPage does (see the top of this file).
function PageBackdrop.render_part(document, page, zoom, x, y, bb)
    local DrawContext = require("ffi/drawcontext")
    local dc = DrawContext.new()
    dc:setZoom(zoom)
    local c = document.configurable or {}
    local gamma = c.contrast or 1.0
    if gamma ~= 1.0 then
        dc:setGamma(gamma)
    end
    local saturation = c.saturation or 1.0
    if saturation ~= 1.0 and dc.setSaturation then
        dc:setSaturation(saturation)
    end
    dc:setBackgroundCleanup((c.background_cleanup or 0) ~= 0)
    local p = document._document:openPage(page)
    local ok, err = pcall(p.draw, p, dc, bb, x, y, document.render_mode)
    p:close()
    if not ok then
        error(err, 0)
    end
end

-- Frees what is held. The next draw renders again.
function PageBackdrop:free()
    local held = self.held
    if held then
        held.bb:free()
        if held.rough then
            held.rough:free()
        end
        self.held = nil
    end
end

-- True when the page is what a note kept of it, not one of the document as
-- it shows now.
function PageBackdrop:kept()
    return self.picture ~= nil or self.lines ~= nil
end

-- True when the page is only to be stretched at `scale`, not drawn sharp:
-- a page that cannot zoom, at another zoom than 1, by the setting page_text
-- ("zoom": sharp after every zoom, "clean": once Clean is tapped, until the
-- zoom changes, "off": never).
function PageBackdrop:quick(scale)
    if not (self:kept() or FlowingPage.is(self.document)) or scale * self.w / self:native_w() == 1 then
        return false
    end
    local when = self.settings and self.settings:get("page_text") or "zoom"
    return when == "off" or when == "clean" and self.cleaned ~= scale
end

-- Renders and holds the part of the page for a screen the size of bb at
-- `scale`, the page W by H pixels at screen (sx, sy). Returns the held
-- part, or nil when there is nothing to hold or the render failed.
function PageBackdrop:hold(bb, scale, W, H, sx, sy)
    self:free()
    local x, y, w, h = PageBackdrop.part(W, H, sx, sy, bb:getWidth(), bb:getHeight())
    if w < 1 or h < 1 then
        return nil
    end
    -- MuPDF clears what it draws into to white (run_page) and page:draw
    -- writes every pixel of the buffer.
    local part = Blitbuffer.new(w, h, bb:getType())
    local quick = self:quick(scale)
    local ok, err = pcall(self.render, self, scale * self.w / self:native_w(), x, y, part, quick)
    self.renders = self.renders + 1
    if not ok then
        part:free()
        self.broken = true
        logger.warn("kobodraw: page", self.page, "could not be drawn:", err)
        return nil
    end
    self.held = { bb = part, scale = scale, x = x, y = y, w = w, h = h, W = W, H = H, quick = quick }
    return self.held
end

-- Renders the part (x, y) of the page at `zoom` into bb, its size; with
-- `quick` a page that cannot zoom is stretched.
function PageBackdrop:render(zoom, x, y, bb, quick)
    local flowing = not self:kept() and FlowingPage.is(self.document)
    if not (flowing or self:kept()) then
        PageBackdrop.render_part(self.document, self.page, zoom, x, y, bb)
        return
    end
    if flowing and zoom == 1 and x == 0 and y == 0 and bb:getWidth() == self.w and bb:getHeight() == self.h then
        FlowingPage.draw(self.document, self.page, bb)
        return
    end
    -- The page at zoom 1, when it is needed.
    local full
    local function page()
        full = full or flowing and FlowingPage.bitmap(self.document, self.page, bb:getType())
            or self.lines and PageLines.bitmap(self.document, self.lines, self.w, self.h, bb:getType())
            or PageBackdrop.load(self.picture, bb)
        return full
    end
    local ok, err = pcall(function()
        if quick and Stretch.can(bb, page()) then
            Stretch.blit(bb, 0, 0, bb:getWidth(), bb:getHeight(), page(), -x, -y, 1 / zoom, 1 / zoom)
            return
        end
        if flowing and zoom ~= 1 and self:draw_words(page, zoom, x, y, bb) then
            return
        end
        bb:fill(Blitbuffer.COLOR_WHITE)
        PageBackdrop.scale_part(page(), zoom, x, y, bb)
    end)
    if full then
        full:free()
    end
    if not ok then
        error(err, 0)
    end
end

-- Renders a flowing book's page like render with its words drawn again
-- (page_words.lua), looked for once, in what page() gives. Returns false
-- when they cannot be drawn.
function PageBackdrop:draw_words(page, zoom, x, y, bb)
    if self.words == false then
        return false
    end
    local ok, err = pcall(function()
        self.words = self.words or PageWords.find(self.document, self.page, page)
        bb:fill(Blitbuffer.COLOR_WHITE)
        for _, part in ipairs(self.words.rest) do
            PageBackdrop.scale_part(page(), zoom, x, y, bb, part)
        end
        PageWords.paint(self.words, zoom, x, y, bb)
    end)
    if not ok then
        logger.warn("kobodraw: the words of page", self.page, "stay a picture:", err)
        self.words = false
    end
    return ok
end

-- The picture at `path` decoded into a new buffer of bb's type.
function PageBackdrop.load(path, bb)
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then
        f:close()
    end
    local decoded = data and require("ui/renderimage"):renderImageData(data, #data, false)
    if not decoded then
        error("cannot read " .. path, 0)
    end
    if decoded:getType() == bb:getType() then
        return decoded
    end
    local out = Blitbuffer.new(decoded:getWidth(), decoded:getHeight(), bb:getType())
    out:blitFrom(decoded, 0, 0, 0, 0, decoded:getWidth(), decoded:getHeight())
    decoded:free()
    return out
end

-- Paints into bb the part (x, y) at `zoom` of `full`, the page at zoom 1
-- in a buffer of bb's type: one blit at zoom 1, else scaled smoothly, the
-- pixels the part needs and no others; of these only the rect `only` { x1,
-- y1, x2, y2 } of the page when given. The rest of bb is left as it is.
function PageBackdrop.scale_part(full, zoom, x, y, bb, only)
    local w, h = bb:getWidth(), bb:getHeight()
    only = only or { 0, 0, full:getWidth(), full:getHeight() }
    local x1, y1 = max(only[1], floor(x / zoom)), max(only[2], floor(y / zoom))
    local x2, y2 = min(only[3], ceil((x + w) / zoom)), min(only[4], ceil((y + h) / zoom))
    if x2 <= x1 or y2 <= y1 then
        return
    end
    -- Where it lands in bb.
    local dx, dy = floor(x1 * zoom - x + 0.5), floor(y1 * zoom - y + 0.5)
    local dw, dh = max(1, floor(x2 * zoom - x + 0.5) - dx), max(1, floor(y2 * zoom - y + 0.5) - dy)
    local src = full:viewport(x1, y1, x2 - x1, y2 - y1)
    local scaled = Images.scale_bb(src, dw, dh)
    bb:blitFrom(scaled, max(0, dx), max(0, dy), max(0, -dx), max(0, -dy), dw, dh)
    if scaled ~= src then
        scaled:free()
    end
end

-- The page's width in its own units, asked once.
function PageBackdrop:native_w()
    if not self.nw then
        self.nw = self:kept() and self.w or PageBackdrop.size(self.document, self.page).w
    end
    return self.nw
end

-- The black and white copy of the held part, made on first use.
function PageBackdrop:rough_copy()
    local held = self.held
    if not held.rough then
        held.rough = PageBackdrop.threshold(held.bb)
    end
    return held.rough
end

-- A new buffer of src's size and type with each pixel black where src is
-- darker than BLACK_BELOW and white elsewhere: one pass over the memory
-- of an unrotated 8 or 32 bit buffer, each pixel's own calls otherwise
-- (and with Safe painting).
function PageBackdrop.threshold(src)
    local w, h = src:getWidth(), src:getHeight()
    local dst = Blitbuffer.new(w, h, src:getType())
    local limit = PageBackdrop.BLACK_BELOW
    local bpp = src:getBpp()
    if Raster.safe or src:getRotation() ~= 0 or src:getInverse() ~= 0 or (bpp ~= 8 and bpp ~= 32) then
        for y = 0, h - 1 do
            for x = 0, w - 1 do
                local v = src:getPixel(x, y):getColor8().a
                dst:setPixel(x, y, v < limit and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
            end
        end
        return dst
    end
    local sstride, dstride = tonumber(src.stride), tonumber(dst.stride)
    local s, d = ffi.cast(uint8pt, src.data), ffi.cast(uint8pt, dst.data)
    if bpp == 8 then
        for y = 0, h - 1 do
            local si, di = y * sstride, y * dstride
            for x = 0, w - 1 do
                d[di + x] = s[si + x] < limit and 0 or 0xFF
            end
        end
        return dst
    end
    -- 32 bit: red and blue weigh the same, so the pixel order does not
    -- matter; black and white keep the alpha byte, the last in memory.
    local d32 = ffi.cast(uint32pt, dst.data)
    local black, white = 0xFF000000, 0xFFFFFFFF
    local limit4 = 4 * limit
    for y = 0, h - 1 do
        local si, di = y * sstride, y * dstride / 4
        for x = 0, w - 1 do
            local i = si + 4 * x
            d32[di + x] = s[i] + 2 * s[i + 1] + s[i + 2] < limit4 and black or white
        end
    end
    return dst
end

-- Paints the page and its edge into the renderer's clip rect of bb for
-- `view`. Returns true when page pixels were painted; the edge is painted
-- only then, so it changes no update kind.
function PageBackdrop:draw(bb, view, r)
    local sx, sy, W, H = self:screen_rect(view)
    if not self:draw_page(bb, view, r, sx, sy, W, H) then
        return false
    end
    local c = r.rough and PageBackdrop.EDGE_ROUGH or PageBackdrop.EDGE
    r:fill(bb, sx, sy, W, 1, c)
    r:fill(bb, sx, sy + H - 1, W, 1, c)
    r:fill(bb, sx, sy + 1, 1, H - 2, c)
    r:fill(bb, sx + W - 1, sy + 1, 1, H - 2, c)
    return true
end

-- The page's pixels for draw, the page at the screen rect (sx, sy, W, H).
function PageBackdrop:draw_page(bb, view, r, sx, sy, W, H)
    if self.broken then
        return false
    end
    local x1, y1 = max(sx, r.cx), max(sy, r.cy)
    local x2, y2 = min(sx + W, r.cx + r.cw), min(sy + H, r.cy + r.ch)
    if x2 <= x1 or y2 <= y1 then
        return false
    end
    local held = self.held
    if r.rough then
        if not held then
            return false
        end
        return self:draw_rough(bb, view.scale, sx, sy, W, H, x1, y1, x2, y2)
    end
    if not self:holds(view.scale, sx, sy, x1, y1, x2, y2) then
        if self.later then
            self.due = true
            return held ~= nil and self:draw_scaled(bb, held.bb, view.scale, sx, sy, W, H, x1, y1, x2, y2)
        end
        held = self:hold(bb, view.scale, W, H, sx, sy)
        if not held then
            return false
        end
    end
    return self:blit(bb, held.bb, sx, sy, x1, y1, x2, y2)
end

-- True when the held part is of `scale`, as sharp as it is to be, and
-- covers the screen rect x1 <= x < x2, y1 <= y < y2 of the page placed at
-- screen (sx, sy).
function PageBackdrop:holds(scale, sx, sy, x1, y1, x2, y2)
    local held = self.held
    return held ~= nil and held.scale == scale and held.x <= x1 - sx and held.y <= y1 - sy
        and held.x + held.w >= x2 - sx and held.y + held.h >= y2 - sy
        and (not held.quick or self:quick(scale))
end

-- Renders now what a clean draw at `view` on a screen the size of bb
-- needs, unless it is held already or none of the page is on screen.
-- `clean`: Clean was tapped (quick()). Returns true when it rendered.
function PageBackdrop:prepare(bb, view, clean)
    self.due = false
    if self.broken then
        return false
    end
    local sx, sy, W, H = self:screen_rect(view)
    local x1, y1 = max(sx, 0), max(sy, 0)
    local x2, y2 = min(sx + W, bb:getWidth()), min(sy + H, bb:getHeight())
    if x2 <= x1 or y2 <= y1 then
        return false
    end
    if clean then
        self.cleaned = view.scale
    end
    if self:holds(view.scale, sx, sy, x1, y1, x2, y2) then
        return false
    end
    self:hold(bb, view.scale, W, H, sx, sy)
    return true
end

-- Blits the part of the held page, or of its copy `src`, that lies in the
-- screen rect x1 <= x < x2, y1 <= y < y2, the page at screen (sx, sy).
function PageBackdrop:blit(bb, src, sx, sy, x1, y1, x2, y2)
    local held = self.held
    local hx, hy = sx + held.x, sy + held.y
    x1, y1 = max(x1, hx), max(y1, hy)
    x2, y2 = min(x2, hx + held.w), min(y2, hy + held.h)
    if x2 <= x1 or y2 <= y1 then
        return false
    end
    bb:blitFrom(src, x1, y1, x1 - hx, y1 - hy, x2 - x1, y2 - y1)
    return true
end

-- A rough frame: the black and white copy, stretched when the held part
-- is of another zoom (a pinch). Nothing is rendered.
function PageBackdrop:draw_rough(bb, scale, sx, sy, W, H, x1, y1, x2, y2)
    return self:draw_scaled(bb, self:rough_copy(), scale, sx, sy, W, H, x1, y1, x2, y2)
end

-- Paints `src`, the held part or its black and white copy, at `scale`:
-- one blit at the held zoom, else stretched.
function PageBackdrop:draw_scaled(bb, src, scale, sx, sy, W, H, x1, y1, x2, y2)
    local held = self.held
    if held.scale == scale then
        return self:blit(bb, src, sx, sy, x1, y1, x2, y2)
    end
    if not Stretch.can(bb, src) then
        return false
    end
    -- Where the held part lands at the new zoom: its pixels are kx by ky
    -- of a new pixel.
    local kx, ky = held.W / W, held.H / H
    local fx, fy = sx + held.x / kx, sy + held.y / ky
    x1, y1 = max(x1, ceil(fx - 0.5)), max(y1, ceil(fy - 0.5))
    x2, y2 = min(x2, ceil(fx + held.w / kx - 0.5)), min(y2, ceil(fy + held.h / ky - 0.5))
    if x2 <= x1 or y2 <= y1 then
        return false
    end
    Stretch.blit(bb, x1, y1, x2, y2, src, fx, fy, kx, ky)
    return true
end

return PageBackdrop
