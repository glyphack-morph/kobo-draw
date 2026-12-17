--[[
The page under a page note's ink (page_backdrop.lua) against KOReader's
real document code and real MuPDF, on a real KOReader build: no fakes.
Run by tests/real/run.sh, from the build's folder with the build's luajit:

  ./luajit <plugin>/tests/real/render.lua <plugin> <out folder>

Every check compares PageBackdrop with what KOReader's own
Document:renderPage gives for the same page, zoom and contrast, and
writes PNG files to look at into <out folder>.
]]

local plugin_dir, out = arg[1], arg[2]
assert(plugin_dir and out, "usage: render.lua <plugin folder> <out folder>")

require("setupkoenv")
require("dbg"):turnOff()
local logger = require("logger")
logger:setLevel(logger.levels.warn)
local DataStorage = require("datastorage")
G_defaults = require("luadefaults"):open(DataStorage:getDataDir() .. "/defaults.real.lua")
G_reader_settings = require("luasettings"):open(DataStorage:getDataDir() .. "/settings.real.lua")
einkfb = require("ffi/framebuffer") -- luacheck: ignore
einkfb.dummy = true -- luacheck: ignore
local Device = require("device")
Device.screen:init()
Device.input.dummy = true
local CanvasContext = require("document/canvascontext")
CanvasContext:init(Device)
CanvasContext:setColorRenderingEnabled(true)

dofile(plugin_dir .. "/loader.lua").register(plugin_dir)
package.path = plugin_dir .. "/tests/?.lua;" .. package.path
local T = require("helper")
local MakePdf = dofile(plugin_dir .. "/tests/real/make_pdf.lua")

local Blitbuffer = require("ffi/blitbuffer")
local DocCache = require("document/doccache")
local DocumentRegistry = require("document/documentregistry")
local Geom = require("ui/geometry")
local Mupdf = require("ffi/mupdf")
local ffi = require("ffi")
local time = require("ui/time")
local PageBackdrop = require("kobodraw.page_backdrop")
local Geometry = require("kobodraw.geometry")
local Renderer = require("kobodraw.render")

local floor, abs, max = math.floor, math.abs, math.max
local SW, SH = 1264, 1680

T.file("real/render.lua (KOReader " .. require("version"):getCurrentRevision() .. ")")

local pdf = out .. "/test.pdf"
MakePdf.write(pdf)
local koreader_src = plugin_dir .. "/../../vendor/koreader"
local alice = koreader_src .. "/base/spec/unit/data/Alice.pdf"

local function open(path)
    local provider = DocumentRegistry:getProvider(path)
    local doc = assert(DocumentRegistry:openDocument(path, provider), "cannot open " .. path)
    return doc
end

local function set_color(doc, on)
    CanvasContext:setColorRenderingEnabled(on)
    doc:updateColorRendering()
end

-- KOReader's own render of page n at zoom, as the reader asks for it
-- (Document:renderPage through koptinterface), copied into a buffer of
-- type bbtype. The whole page: the rect is the page.
local function reference(doc, n, zoom, gamma, bbtype)
    local size = doc:getPageDimensions(n, zoom, 0)
    local rect = Geom:new{ x = 0, y = 0, w = size.w, h = size.h }
    local tile = doc:renderPage(n, rect, zoom, 0, gamma or 1.0, 1.0)
    assert(tile, "no tile")
    local bb = Blitbuffer.new(tile.bb:getWidth(), tile.bb:getHeight(), bbtype)
    bb:blitFrom(tile.bb)
    return bb
end

-- Pixel differences of the w by h rect at (ax, ay) of a and (bx, by) of
-- b, as RGB: the largest channel difference and the share of pixels that
-- differ by more than `tol`.
local function diff(a, ax, ay, b, bx, by, w, h, tol)
    tol = tol or 2
    local worst, off = 0, 0
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local p = a:getPixel(ax + x, ay + y):getColorRGB32()
            local q = b:getPixel(bx + x, by + y):getColorRGB32()
            local d = max(abs(p.r - q.r), abs(p.g - q.g), abs(p.b - q.b))
            if d > worst then worst = d end
            if d > tol then off = off + 1 end
        end
    end
    return worst, off / (w * h)
end

-- Share of pixels in a rect that are not white, so a blank render fails.
local function ink(bb, x, y, w, h)
    local n = 0
    for py = y, y + h - 1 do
        for px = x, x + w - 1 do
            local c = bb:getPixel(px, py):getColor8().a
            if c < 0xF0 then n = n + 1 end
        end
    end
    return n / (w * h)
end

local function rgb(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return p.r, p.g, p.b
end

local function png(bb, name)
    local path = out .. "/" .. name .. ".png"
    bb:writePNG(path)
    io.write("       wrote ", path, "\n")
end

local function note(...)
    io.write("       ", table.concat({ ... }, " "), "\n")
end

local TYPES = { { "BBRGB32", Blitbuffer.TYPE_BBRGB32 }, { "BB8", Blitbuffer.TYPE_BB8 } }

local doc = open(pdf)
local adoc = open(alice)

T.case("the test PDF opens with its pages and sizes", function()
    T.eq(doc:getPageCount(), #MakePdf.PAGES)
    for n, p in ipairs(MakePdf.PAGES) do
        local size = doc:getNativePageDimensions(n)
        local w, h = p.w, p.h
        if p.rotate == 90 or p.rotate == 270 then w, h = h, w end
        T.near(size.w, w, 0.01, "page " .. n .. " w")
        T.near(size.h, h, 0.01, "page " .. n .. " h")
        note("page", n, "native", size.w, "x", size.h, p.rotate and ("(/Rotate " .. p.rotate .. ")") or "")
    end
end)

T.case("PageBackdrop.height follows getNativePageDimensions, rotated page too", function()
    for n, p in ipairs(MakePdf.PAGES) do
        local size = doc:getNativePageDimensions(n)
        local h = PageBackdrop.height(doc, n, SW)
        T.near(h, SW * size.h / size.w, 1e-6)
        note("page", n, "height at w", SW, "=", string.format("%.1f", h))
    end
    local ah = PageBackdrop.height(adoc, 1, SW)
    note("Alice.pdf p. 1 height", string.format("%.1f", ah))
end)

-- render_part of the whole page and of a part equal KOReader's own render.
for _, d in ipairs({ { "test.pdf", doc, 1 }, { "test.pdf", doc, 3 }, { "Alice.pdf", adoc, 2 } }) do
    local name, D, n = d[1], d[2], d[3]
    for _, ty in ipairs(TYPES) do
        for _, zf in ipairs({ { "fit width", 1 }, { "low", 0.4 } }) do
            T.case(string.format("%s p. %d, %s, %s: render_part equals renderPage", name, n, ty[1], zf[1]), function()
                set_color(D, true)
                local zoom = SW / D:getNativePageDimensions(n).w * zf[2]
                local ref = reference(D, n, zoom, 1.0, ty[2])
                local W, H = ref:getWidth(), ref:getHeight()
                local bb = Blitbuffer.new(W, H, ty[2])
                PageBackdrop.render_part(D, n, zoom, 0, 0, bb)
                local worst, share = diff(bb, 0, 0, ref, 0, 0, W, H)
                note(string.format("%dx%d zoom %.3f: max channel diff %d, %.4f%% pixels off", W, H, zoom, worst, share * 100))
                T.truthy(ink(bb, 0, 0, W, H) > 0.005, "the render is blank")
                T.truthy(share < 0.001, "differs from renderPage")
                -- A part at (x, y) is the same region of the whole page.
                local px, py, pw, ph = floor(W / 3), floor(H / 4), floor(W / 2), floor(H / 3)
                local part = Blitbuffer.new(pw, ph, ty[2])
                PageBackdrop.render_part(D, n, zoom, px, py, part)
                worst, share = diff(part, 0, 0, ref, px, py, pw, ph)
                note(string.format("part (%d, %d) %dx%d: max diff %d, %.4f%% off", px, py, pw, ph, worst, share * 100))
                T.truthy(share < 0.001, "the part is not that region of the page")
                if zf[2] == 1 then
                    png(bb, string.format("%s-p%d-%s-fit", name:gsub("%.pdf", ""), n, ty[1]))
                end
                bb:free(); part:free(); ref:free()
            end)
        end
    end
end

-- A screen of the canvas: the page at a view, drawn by PageBackdrop:draw.
local function screen_draw(D, n, scale, vx, vy, bbtype)
    local w = SW
    local b = PageBackdrop.new{ document = D, page = n, w = w, h = PageBackdrop.height(D, n, w) }
    local bb = Blitbuffer.new(SW, SH, bbtype)
    bb:fill(Blitbuffer.COLOR_WHITE)
    local view = Geometry.Viewport.new(vx, vy, scale)
    local r = Renderer.new{}
    r:set_clip(0, 0, SW, SH)
    local painted = b:draw(bb, view, r)
    return b, bb, painted, view
end

for _, ty in ipairs(TYPES) do
    for _, zc in ipairs({ { "fit width", 1, 0, 0 }, { "zoomed 2.5x", 2.5, 500, 900 }, { "low 0.4x", 0.4, -200, -300 } }) do
        T.case(string.format("draw at %s into %s equals renderPage at the view", zc[1], ty[1]), function()
            local D, n = adoc, 2
            set_color(D, true)
            local b, bb, painted, view = screen_draw(D, n, zc[2], zc[3], zc[4], ty[2])
            T.truthy(painted, "nothing painted")
            T.falsy(b.broken, "render failed")
            local zoom = zc[2] * SW / D:getNativePageDimensions(n).w
            local ref = reference(D, n, zoom, 1.0, ty[2])
            local sx, sy, W, H = b:screen_rect(view)
            -- The page's part on screen, inside its edge line.
            local x1, y1 = max(0, sx + 1), max(0, sy + 1)
            local x2, y2 = math.min(SW, sx + W - 1, sx + ref:getWidth()), math.min(SH, sy + H - 1, sy + ref:getHeight())
            local worst, share = diff(bb, x1, y1, ref, x1 - sx, y1 - sy, x2 - x1, y2 - y1)
            note(string.format("page %dx%d at screen (%d, %d), held %d,%d %dx%d of %dx%d (renderPage %dx%d): max diff %d, %.4f%% off",
                W, H, sx, sy, b.held.x, b.held.y, b.held.w, b.held.h, b.held.W, b.held.H,
                ref:getWidth(), ref:getHeight(), worst, share * 100))
            T.truthy(share < 0.001, "the screen does not show the page as the reader renders it")
            T.truthy(abs(ref:getWidth() - W) <= 1 and abs(ref:getHeight() - H) <= 1, "page size on screen differs from the reader's")
            -- The edge line where a side of the page is on screen.
            local mx, my = floor((x1 + x2) / 2), floor((y1 + y2) / 2)
            local edge = PageBackdrop.EDGE
            for _, pt in ipairs({ { sx, my }, { sx + W - 1, my }, { mx, sy }, { mx, sy + H - 1 } }) do
                if pt[1] >= 0 and pt[1] < SW and pt[2] >= 0 and pt[2] < SH then
                    local r, g, bl = rgb(bb, pt[1], pt[2])
                    if ty[1] == "BB8" then
                        T.truthy(abs(r - edge.r) <= 2, "no grey edge at " .. pt[1] .. "," .. pt[2] .. ": " .. r)
                    else
                        T.truthy(r == edge.r and g == edge.g and bl == edge.b, "no grey edge at " .. pt[1] .. "," .. pt[2])
                    end
                end
            end
            if zc[2] == 2.5 then
                T.truthy(b.held.w < W or b.held.h < H, "a high zoom should hold a part only")
            end
            if ty[1] == "BBRGB32" then
                png(bb, "draw-" .. zc[1]:gsub("[ .]", "_") .. "-" .. ty[1])
            end
            b:free(); bb:free(); ref:free()
        end)
    end
end

T.case("colour on: red block is red, RGB order; colour off: grey", function()
    local bx, by, bw, bh = MakePdf.block(1)
    local zoom = SW / doc:getNativePageDimensions(1).w
    local cx, cy = floor((bx + bw / 2) * zoom), floor((by + bh / 2) * zoom)
    local bb = Blitbuffer.new(SW, floor(842 * zoom), Blitbuffer.TYPE_BBRGB32)
    set_color(doc, true)
    PageBackdrop.render_part(doc, 1, zoom, 0, 0, bb)
    local r, g, b = rgb(bb, cx, cy)
    note("colour on, red block:", r, g, b)
    T.truthy(r > 200 and g < 60 and b < 60, "red block is not red")
    local br, bg_, bbl = rgb(bb, floor((bx + bw + 20 + bw / 2) * zoom), cy)
    note("colour on, blue block:", br, bg_, bbl)
    T.truthy(bbl > 200 and br < 60, "blue block is not blue")
    png(bb, "colour-on")
    set_color(doc, false)
    T.falsy(doc.render_color)
    PageBackdrop.render_part(doc, 1, zoom, 0, 0, bb)
    r, g, b = rgb(bb, cx, cy)
    note("colour off, red block:", r, g, b)
    T.truthy(r == g and g == b, "colour off is not grey")
    png(bb, "colour-off")
    set_color(doc, true)
    bb:free()
end)

T.case("BGR framebuffer (Kobo): the same channel order as the reader's own render", function()
    local zoom = SW / doc:getNativePageDimensions(1).w
    set_color(doc, true)
    local was = Mupdf.bgr
    -- The tile cache keys do not know bgr: drop the tiles of before.
    DocCache:clear()
    Mupdf.bgr = true
    local ok, err = pcall(function()
        local ref = reference(doc, 1, zoom, 1.0, Blitbuffer.TYPE_BBRGB32)
        local bb = Blitbuffer.new(ref:getWidth(), ref:getHeight(), Blitbuffer.TYPE_BBRGB32)
        PageBackdrop.render_part(doc, 1, zoom, 0, 0, bb)
        local bx, by, bw, bh = MakePdf.block(1)
        local r, g, b = rgb(bb, floor((bx + bw / 2) * zoom), floor((by + bh / 2) * zoom))
        note("bgr on, red block in buffer as r,g,b:", r, g, b, "(the Kobo screen shows it as red)")
        local worst, share = diff(bb, 0, 0, ref, 0, 0, ref:getWidth(), ref:getHeight())
        T.truthy(share < 0.001, "differs from the reader's own render with bgr")
        bb:free(); ref:free()
    end)
    Mupdf.bgr = was
    DocCache:clear()
    assert(ok, err)
end)

T.case("contrast (gamma) is applied as the reader applies it", function()
    set_color(adoc, true)
    local zoom = SW / adoc:getNativePageDimensions(2).w
    for _, gamma in ipairs({ 0.5, 2.0 }) do
        adoc.configurable.contrast = gamma
        local ref = reference(adoc, 2, zoom, gamma, Blitbuffer.TYPE_BBRGB32)
        local plain = reference(adoc, 2, zoom, 1.0, Blitbuffer.TYPE_BBRGB32)
        local bb = Blitbuffer.new(ref:getWidth(), ref:getHeight(), Blitbuffer.TYPE_BBRGB32)
        PageBackdrop.render_part(adoc, 2, zoom, 0, 0, bb)
        local worst, share = diff(bb, 0, 0, ref, 0, 0, ref:getWidth(), ref:getHeight())
        local _, changed = diff(plain, 0, 0, ref, 0, 0, ref:getWidth(), ref:getHeight())
        note(string.format("gamma %.1f: vs reader %.4f%% off (max %d); the gamma itself changes %.2f%% of pixels",
            gamma, share * 100, worst, changed * 100))
        T.truthy(changed > 0.001, "this gamma changes nothing, the check proves nothing")
        T.truthy(share < 0.001, "contrast not applied as the reader does")
        if gamma == 2.0 then png(bb, "alice-p2-gamma2") end
        bb:free(); ref:free(); plain:free()
    end
    adoc.configurable.contrast = 1.0
end)

T.case("the black and white copy of a text page is readable", function()
    set_color(adoc, true)
    for _, ty in ipairs(TYPES) do
        local zoom = SW / adoc:getNativePageDimensions(2).w
        local W, H = SW, floor(adoc:getNativePageDimensions(2).h * zoom)
        local bb = Blitbuffer.new(W, H, ty[2])
        PageBackdrop.render_part(adoc, 2, zoom, 0, 0, bb)
        local bw = PageBackdrop.threshold(bb)
        local grey = 0
        for y = 0, H - 1, 3 do
            for x = 0, W - 1, 3 do
                local c = bw:getPixel(x, y):getColor8().a
                if c ~= 0 and c ~= 0xFF then grey = grey + 1 end
            end
        end
        local black = 1 - ink(bw, 0, 0, W, H)
        note(string.format("%s: %.2f%% black (page has %.2f%% non-white), %d grey samples",
            ty[1], (1 - black) * 100, ink(bb, 0, 0, W, H) * 100, grey))
        T.eq(grey, 0, "the copy has grey pixels")
        T.truthy(1 - black > 0.01, "the copy is (nearly) blank")
        png(bw, "alice-p2-bw-" .. ty[1])
        local crop = Blitbuffer.new(600, 400, ty[2])
        crop:blitFrom(bw, 0, 0, 100, 200, 600, 400)
        png(crop, "alice-p2-bw-crop-" .. ty[1])
        crop:free(); bb:free(); bw:free()
    end
end)

T.case("time of one render at fit width (BBRGB32)", function()
    local function ms(t0) return time.to_us(time.since(t0)) / 1000 end
    local scan = open(koreader_src .. "/base/spec/unit/data/2col.jbig2.pdf")
    local paper = open(koreader_src .. "/base/spec/unit/data/Paper.pdf")
    for _, d in ipairs({ { "Alice.pdf", adoc, 1 }, { "Alice.pdf", adoc, 2 }, { "test.pdf", doc, 1 },
            { "2col.jbig2.pdf (scan)", scan, 1 }, { "Paper.pdf", paper, 1 } }) do
        local D, n = d[2], d[3]
        set_color(D, true)
        local zoom = SW / D:getNativePageDimensions(n).w
        local bb = Blitbuffer.new(SW, floor(D:getNativePageDimensions(n).h * zoom), Blitbuffer.TYPE_BBRGB32)
        local t0 = time.now()
        PageBackdrop.render_part(D, n, zoom, 0, 0, bb)
        local first = ms(t0)
        local best = math.huge
        for _ = 1, 5 do
            t0 = time.now()
            PageBackdrop.render_part(D, n, zoom, 0, 0, bb)
            best = math.min(best, ms(t0))
        end
        t0 = time.now()
        local th = PageBackdrop.threshold(bb)
        local tth = ms(t0)
        th:free()
        note(string.format("%s p. %d %dx%d: first render %.1f ms, then %.1f ms (MuPDF at 5 to 10x on the device: %.0f to %.0f ms); threshold %.1f ms (at 12 to 16x: %.0f to %.0f ms)",
            d[1], n, bb:getWidth(), bb:getHeight(), first, best, first * 5, first * 10, tth, tth * 12, tth * 16))
        if d[2] ~= doc and d[2] ~= adoc then
            png(bb, "time-" .. d[1]:gsub("[^%w]", "_"))
        end
        bb:free()
    end
    scan:close()
    paper:close()
end)

doc:close()
adoc:close()
T.report()
os.exit(T.failed == 0 and 0 or 1)
