--[[
Smoke test of the document page under a page note's ink
(page_backdrop.lua): the real main.lua and canvas_widget.lua over the
stand-ins of tests/smoke_env.lua, KOReader's real BlitBuffer, the panel
model (tests/panel_model.lua) and a fake document (tests/fake_document.lua,
which mirrors what page_backdrop.lua uses of KOReader's document code;
MuPDF is not in the simulator).

Covers: the page under the ink at two zooms, each rendered once at its
own zoom; a pan that renders nothing, black and white frames and the page
again at its end; a pinch that stretches the page and ends in exactly one
render at the new zoom; a high zoom that holds only part of the page and
renders again only when a pan ends outside it; an erased stroke giving the
page pixels back without a render; the page pattern off the page; the
page's edge, light grey in clean renders and black in rough frames; live
ink over the page going out as AUTO and its clean refresh in colour;
free() and the canvas freeing the page when it closes; the pure parts
(part, threshold) on 32 and 8 bit buffers. Run on its own:

  luajit tests/smoke_page.lua
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_page.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local PageBackdrop = require("kobodraw.page_backdrop")
local Paper = require("kobodraw.paper")
local FakeDocument = dofile(tests_dir .. "/fake_document.lua")
local Model = dofile(tests_dir .. "/panel_model.lua")
local Blitbuffer = Env.Blitbuffer

local floor = math.floor
local plugin = KoboDraw:new{}
local settings = plugin.shared.settings

-- The Libra Colour with colour on.
Env.Screen.isColorEnabled = function() return true end
Env.Device.hasKaleidoWfm = function() return true end
settings:set("cleanup_delay_ms", 30)
settings:set("cleanup_mode", "full")

-- The page note's page rect: the screen's short side wide.
local PW = 600
local PH = PageBackdrop.height(FakeDocument.new(), 1, PW)
-- Note units per native point.
local K = PW / FakeDocument.W

-- Opens a new note with page `page` of `doc` under its ink and returns
-- the canvas and the backdrop.
local function open(doc, page)
    local b = PageBackdrop.new{ document = doc, page = page or 3, w = PW, h = PH }
    local note = assert(plugin.shared.store:create(os.time()))
    plugin:open_note(note.id, { backdrop = b })
    Env.tick()
    return Canvas.current(), b
end

local function close(c)
    c:onClose()
    Env.tick()
    Env.check_errors()
end

-- The screen point of the native point (x, y) at the view the canvas
-- shows, whole pixels.
local function at(c, x, y)
    local sx, sy = c:shown_view():to_screen(x * K, y * K)
    return floor(sx), floor(sy)
end

local function rgb(bb, x, y)
    local p = bb:getPixel(x, y):getColorRGB32()
    return { p.r, p.g, p.b }
end

local function same(a, b)
    return a[1] == b[1] and a[2] == b[2] and a[3] == b[3]
end

-- True when the canvas buffer shows the page's own colour at native (x, y).
local function shows_page_at(c, x, y)
    local sx, sy = at(c, x, y)
    return same(rgb(c.canvas_bb, sx, sy), FakeDocument.color_at(x, y, true)), sx, sy
end

-- Pixels in the rect of a buffer that have one of the page's grey or
-- coloured values, which rough frames must not show.
local PAGE_COLOURS = { FakeDocument.TEXT, FakeDocument.BAND, FakeDocument.RED, FakeDocument.GREY }
local function page_colour_pixels(bb, x, y, w, h)
    local n = 0
    for py = y, y + h - 1 do
        for px = x, x + w - 1, 2 do
            local p = rgb(bb, px, py)
            for _, c in ipairs(PAGE_COLOURS) do
                if same(p, c) then
                    n = n + 1
                end
            end
        end
    end
    return n
end

-- Black pixels in the rect (every second column), so a rough frame shows
-- the text.
local function black_pixels(bb, x, y, w, h)
    local n = 0
    for py = y, y + h - 1 do
        for px = x, x + w - 1, 2 do
            local p = rgb(bb, px, py)
            if p[1] == 0 and p[2] == 0 and p[3] == 0 then
                n = n + 1
            end
        end
    end
    return n
end

-- Runs fn while recording, for each drag frame that was sent, the page
-- colour pixels and the black pixels in the drag band of the screen.
local function frames_of(c, fn)
    local out = {}
    local real = c.send_rough_frame
    c.send_rough_frame = function(self, ...)
        local top, band = self:drag_band()
        out[#out + 1] = { colour = page_colour_pixels(Env.Screen.bb, 0, top, self.sw, band),
            black = black_pixels(Env.Screen.bb, 0, top, self.sw, band) }
        return real(self, ...)
    end
    local ok, err = pcall(fn)
    c.send_rough_frame = nil
    if not ok then
        error(err, 0)
    end
    return out
end

local function pan(c, dx, dy, steps)
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.06)
        c:onPan(nil, { relative = { x = dx * i / steps, y = dy * i / steps } })
    end
    c:onPanRelease()
    Env.advance(1)
end

local function pinch(c, ratio, steps)
    local centre = { x = 300, y = 400 }
    c:onTouch()
    for i = 1, steps do
        Env.advance(0.1)
        local span = 100 * (1 + (ratio - 1) * i / steps)
        c:onZoomMoveOut(nil, { span = span, start_span = 100, start_pos = centre, pos = centre })
    end
    c:onSpread(nil, { span = 100 * ratio, start_span = 100, start_pos = centre, pos = centre })
    Env.advance(1)
end

local function check_frames(frames, label)
    T.truthy(#frames > 1, label .. ": frames were sent: " .. #frames)
    for i, f in ipairs(frames) do
        T.eq(f.colour, 0, label .. ": grey or coloured page pixels in frame " .. i)
        T.truthy(f.black > 0, label .. ": the page's text is black in frame " .. i)
    end
end

T.case("the page lies under the ink at two zooms, rendered by the document at each", function()
    local doc = FakeDocument.new()
    local c, b = open(doc)
    T.eq(#doc.draws, 1, "one render when the note opens")
    T.eq(doc.draws[1].page, 3, "of the page asked for")
    T.eq(doc.draws[1].zoom, K, "at the zoom of the view")
    T.eq(doc.draws[1].w * doc.draws[1].h, PW * PH, "the whole page at fit width")
    T.truthy(shows_page_at(c, 115, 245), "a word")
    T.truthy(shows_page_at(c, 210, 397), "the coloured block in colour")
    -- A stroke through the middle of a word: ink over the page.
    local x, y = at(c, 115, 245)
    Env.stroke({ x - 60, y, x - 20, y, x + 20, y, x + 60, y })
    Env.advance(2)
    local p = rgb(c.canvas_bb, x, y)
    T.truthy(same(p, { 0x1e, 0x1e, 0x1e }), "ink over the word: " .. table.concat(p, ","))
    T.truthy(shows_page_at(c, 185, 245), "the next word stays")
    T.eq(#doc.draws, 1, "writing renders nothing")
    Env.shows_full_render(c, "after the stroke")
    -- Zoomed in: rendered again, once, at the new zoom, only the part
    -- around the screen.
    c:zoom_by(2)
    Env.advance(2)
    T.eq(#doc.draws, 2, "one render at the new zoom")
    T.eq(doc.draws[2].zoom, 2 * K, "at the new zoom")
    T.truthy(b.held.w * b.held.h <= PageBackdrop.HOLD_SCREENS * c.sw * c.sh, "only part of the page held")
    T.truthy(b.held.w * b.held.h < 4 * PW * PH, "less than the whole page")
    local ok, sx, sy = shows_page_at(c, 125, 155)
    T.truthy(ok, "a word at the new zoom")
    -- Sharp: the word's left edge falls exactly where the zoom puts it.
    local ex = at(c, 90, 155)
    T.truthy(same(rgb(c.canvas_bb, ex, sy), FakeDocument.TEXT), "the first pixel of the word")
    T.truthy(same(rgb(c.canvas_bb, ex - 1, sy), { 0xFF, 0xFF, 0xFF }), "white before it")
    T.truthy(sx > ex, "the word's middle lies right of its edge")
    Env.shows_full_render(c, "after the zoom")
    close(c)
end)

T.case("a pan renders nothing: black and white frames, the page again at its end", function()
    local doc = FakeDocument.new()
    local c = open(doc)
    local frames = frames_of(c, function() pan(c, 0, -180, 6) end)
    check_frames(frames, "pan")
    Env.advance(2)
    T.eq(#doc.draws, 1, "no render for the pan")
    T.truthy(shows_page_at(c, 115, 245), "the page in colour where the pan left it")
    Env.shows_full_render(c, "after the pan")
    -- A second pan, sideways.
    frames = frames_of(c, function() pan(c, -120, 40, 12) end)
    check_frames(frames, "sideways pan")
    Env.advance(2)
    T.eq(#doc.draws, 1, "no render for the second pan")
    Env.shows_full_render(c, "after the second pan")
    close(c)
end)

T.case("a pinch stretches the page and ends in exactly one render at the new zoom", function()
    local doc = FakeDocument.new()
    local c = open(doc)
    local frames = frames_of(c, function() pinch(c, 1.5, 4) end)
    check_frames(frames, "pinch")
    Env.advance(2)
    T.eq(#doc.draws, 2, "one render, at the end")
    T.truthy(math.abs(doc.draws[2].zoom - c.view.scale * K) < 1e-9, "at the zoom the pinch left")
    T.truthy(math.abs(c.view.scale - 1.5) < 0.01, "zoomed by the pinch: " .. c.view.scale)
    T.truthy(shows_page_at(c, 115, 245), "the page at the new zoom")
    Env.shows_full_render(c, "after the pinch")
    close(c)
end)

T.case("at a high zoom a pan inside the held part renders nothing, one ending outside it renders once", function()
    local doc = FakeDocument.new()
    local c, b = open(doc)
    c:zoom_by(3)
    Env.advance(2)
    T.eq(#doc.draws, 2, "rendered at zoom 3")
    local held = b.held
    T.truthy(held.w * held.h <= PageBackdrop.HOLD_SCREENS * c.sw * c.sh, "only part of the page held")
    pan(c, -60, -60, 3)
    Env.advance(2)
    T.eq(#doc.draws, 2, "a short pan stays inside the held part")
    Env.shows_full_render(c, "after the short pan")
    local frames = frames_of(c, function() pan(c, -500, -700, 6) end)
    Env.advance(2)
    for i, f in ipairs(frames) do
        T.eq(f.colour, 0, "long pan: grey or coloured page pixels in frame " .. i)
    end
    T.eq(#doc.draws, 3, "a long pan renders once, at its end")
    Env.shows_full_render(c, "after the long pan")
    close(c)
end)

T.case("erasing a stroke on the page brings the page pixels back without a render", function()
    local doc = FakeDocument.new()
    local c = open(doc)
    local before = Blitbuffer.new(c.sw, c.sh, c.canvas_bb:getType())
    before:blitFrom(c.canvas_bb, 0, 0, 0, 0, c.sw, c.sh)
    local x, y = at(c, 115, 245)
    Env.stroke({ x - 60, y, x, y + 10, x + 60, y })
    Env.advance(2)
    T.truthy(Env.differing(before, c.canvas_bb, 0, 0, c.sw, c.sh) > 0, "the stroke shows")
    c:on_button("eraser")
    Env.stroke({ x - 60, y + 4, x, y + 4, x + 60, y + 4 })
    Env.advance(2)
    c:on_button("pen")
    T.eq(#c.note.elements, 0, "the stroke was erased")
    T.eq(Env.differing(before, c.canvas_bb, 0, 100, c.sw, c.sh - 100), 0, "the page as before")
    T.eq(#doc.draws, 1, "no render for the stroke or the eraser")
    Env.shows_full_render(c, "after the eraser")
    before:free()
    close(c)
end)

T.case("the page pattern shows beside the page, not on it", function()
    local doc = FakeDocument.new()
    local c = open(doc)
    c:set_paper("lined")
    c:zoom_by(0.5)
    Env.advance(2)
    local px, py, pw, ph = c.backdrop:screen_rect(c.view)
    local line = c.renderer:color(Paper.LINE_COLOR):getColorRGB32()
    local on, beside = 0, 0
    for y = 100, c.sh - 1 do
        for x = 0, c.sw - 1, 3 do
            if same(rgb(c.canvas_bb, x, y), { line.r, line.g, line.b }) then
                if x >= px and x < px + pw and y >= py and y < py + ph then
                    on = on + 1
                else
                    beside = beside + 1
                end
            end
        end
    end
    T.eq(on, 0, "no pattern on the page")
    T.truthy(beside > 0, "the pattern beside the page")
    close(c)
end)

-- The colour of the page's edge at the middle of each side of its screen
-- rect in bb, and of the pixels just outside and just inside the top.
local function edge_of(bb, px, py, pw, ph)
    local mx, my = px + floor(pw / 2), py + floor(ph / 2)
    return { rgb(bb, mx, py), rgb(bb, mx, py + ph - 1), rgb(bb, px, my), rgb(bb, px + pw - 1, my) },
        rgb(bb, mx, py - 1), rgb(bb, mx, py + 1)
end

T.case("the page's edge: light grey in clean renders, black in rough frames, over the page's outermost pixels", function()
    local doc = FakeDocument.new()
    local c = open(doc)
    c:zoom_by(0.5)
    Env.advance(2)
    local px, py, pw, ph = c.backdrop:screen_rect(c.view)
    local grey = PageBackdrop.EDGE
    local sides, above, below = edge_of(c.canvas_bb, px, py, pw, ph)
    for i, p in ipairs(sides) do
        T.truthy(same(p, { grey.r, grey.g, grey.b }), "side " .. i .. ": " .. table.concat(p, ","))
    end
    T.truthy(same(above, { 0xFF, 0xFF, 0xFF }), "white above the page")
    T.truthy(same(below, { 0xFF, 0xFF, 0xFF }), "the page's white margin under the edge")
    T.eq(#doc.draws, 2, "the edge renders nothing")
    -- Every rough frame of a pan shows the edge black where it moved to.
    local seen = {}
    local real = c.send_rough_frame
    c.send_rough_frame = function(self, ...)
        local x, y, w, h = self.backdrop:screen_rect(self:shown_view())
        local list = edge_of(self.canvas_bb, x, y, w, h)
        for _, p in ipairs(list) do
            seen[#seen + 1] = p
        end
        return real(self, ...)
    end
    pan(c, 40, 60, 4)
    c.send_rough_frame = nil
    T.truthy(#seen >= 4, "rough frames: " .. #seen / 4)
    for i, p in ipairs(seen) do
        T.truthy(same(p, { 0, 0, 0 }), "rough frame side " .. i .. ": " .. table.concat(p, ","))
    end
    Env.advance(2)
    px, py, pw, ph = c.backdrop:screen_rect(c.view)
    sides = edge_of(c.canvas_bb, px, py, pw, ph)
    T.truthy(same(sides[1], { grey.r, grey.g, grey.b }), "grey again after the pan")
    Env.shows_full_render(c, "after the pan")
    close(c)
end)

T.case("live ink over the page goes out as AUTO and its clean refresh in colour", function()
    settings:set("refresh_mode", "du")
    local doc = FakeDocument.new()
    local c = open(doc)
    local m = Model.attach(Env, c)
    local ok, err = pcall(function()
        Env.advance(3)
        m:mark()
        local x, y = at(c, 115, 245)
        Env.stroke({ x - 80, y, x - 40, y + 8, x, y, x + 40, y + 8, x + 80, y }, { after = 0 })
        local live = 0
        for i = m.first, #m.updates do
            local u = m.updates[i]
            if u.live then
                live = live + 1
                T.eq(u.kind, "auto", "live ink over the page")
                T.eq(u.via, "gentle", "straight to the driver")
            end
        end
        T.truthy(live > 0, "live updates sent")
        Env.advance(1)
        local clean
        for i = m.first, #m.updates do
            if m.updates[i].via == "clean" then
                clean = m.updates[i].kind
            end
        end
        T.eq(clean, "glrc16", "the clean refresh")
        Env.advance(3)
        local bad = m:collisions()
        T.eq(#bad, 0, "updates started over running ones:\n" .. table.concat(bad, "\n"))
        local ref = Env.full_render(c)
        T.eq(Env.differing(ref, m.panel, 0, 0, c.sw, c.sh), 0, "the panel after 3 s of quiet")
        ref:free()
    end)
    m:detach()
    close(c)
    if not ok then
        error(err, 0)
    end
end)

T.case("free releases the page; the canvas frees it when it closes", function()
    local doc = FakeDocument.new()
    local c, b = open(doc)
    T.truthy(b.held, "held while shown")
    b:free()
    T.eq(b.held, nil, "nothing held after free")
    c:full_repaint("full")
    T.eq(#doc.draws, 2, "the next render draws the page again")
    pan(c, 0, -100, 3)
    T.truthy(b.held.rough, "the black and white copy made for the pan")
    local freed = 0
    local real = b.free
    b.free = function(self)
        freed = freed + 1
        return real(self)
    end
    close(c)
    T.eq(freed, 1, "the canvas freed the page")
    T.eq(b.held, nil, "nothing held after the canvas closed")
end)

T.case("a render that fails leaves the page out and the note usable", function()
    local doc = FakeDocument.new()
    doc._document.openPage = function() error("broken page") end
    local c, b = open(doc)
    T.truthy(b.broken, "marked broken")
    T.eq(b.held, nil, "nothing held")
    Env.stroke({ 100, 300, 200, 300 })
    T.eq(#c.note.elements, 1, "ink still goes in")
    Env.check_errors()
    close(c)
end)

T.case("the reader's contrast goes to the render", function()
    local doc = FakeDocument.new{ contrast = 1.6 }
    local c = open(doc)
    T.truthy(math.abs(doc.draws[1].gamma - 1.6) < 1e-9, "gamma " .. tostring(doc.draws[1].gamma))
    close(c)
end)

T.case("a flowing book's page: drawn straight in at zoom 1, stretched from one draw at another zoom", function()
    local doc = FakeDocument.flowing{ size = 12 }
    local b = PageBackdrop.new{ document = doc, page = 3, w = 600, h = 800 }
    local note = assert(plugin.shared.store:create(os.time()))
    plugin:open_note(note.id, { backdrop = b })
    Env.tick()
    local c = Canvas.current()
    T.eq(#doc.draws, 1, "one draw when the note opens")
    T.same(doc.draws[1], { page = 3, w = 600, h = 800, color = true }, "the view's size, in colour")
    T.eq(b.held.w * b.held.h, 600 * 800, "the whole page held, no second copy")
    local function shows(x, y)
        local sx, sy = c:shown_view():to_screen(x, y)
        return same(rgb(c.canvas_bb, floor(sx), floor(sy)), FakeDocument.flowing_color_at(3, 12, 600, 800, x, y, true))
    end
    T.truthy(shows(25, 275) and shows(300, 275) and shows(300, 285) and shows(500, 760), "words, a gap and the block where crengine drew them")
    T.eq(doc._document.page, 1, "crengine back where it was")
    c:zoom_by(2)
    Env.advance(2)
    T.eq(#doc.draws, 2, "drawn once more for the new zoom")
    T.same({ doc.draws[2].w, doc.draws[2].h }, { 600, 800 }, "again at the view's size")
    T.truthy(shows(310, 395) and shows(200, 395) and shows(310, 384), "the page at twice the size")
    close(c)
end)

T.case("a picture of a page lies under the ink, decoded at each render", function()
    local path = Env.data_dir .. "/page.png"
    local bb = Blitbuffer.new(600, 800, Blitbuffer.TYPE_BB8)
    bb:writePNG(path)
    bb:free()
    local b = PageBackdrop.new{ picture = path, w = 600, h = 800 }
    local note = assert(plugin.shared.store:create(os.time()))
    local decoded = Env.decoded or 0
    plugin:open_note(note.id, { backdrop = b })
    Env.tick()
    local c = Canvas.current()
    T.eq(Env.decoded, decoded + 1)
    local sx, sy = c:shown_view():to_screen(300, 400)
    T.same(rgb(c.canvas_bb, floor(sx), floor(sy)), { 0x80, 0x80, 0x80 }, "the smoke decoder's grey")
    close(c)
    os.remove(path)
end)

T.case("part holds the whole page while small enough, else the screen and a margin", function()
    T.same({ PageBackdrop.part(600, 840, 0, 0, 600, 800) }, { 0, 0, 600, 840 })
    local x, y, w, h = PageBackdrop.part(1800, 2520, -600, -800, 600, 800)
    local mx, my = floor(600 * PageBackdrop.MARGIN), floor(800 * PageBackdrop.MARGIN)
    T.same({ x, y, w, h }, { 600 - mx, 800 - my, 600 + 2 * mx, 800 + 2 * my })
    T.truthy(w * h <= PageBackdrop.HOLD_SCREENS * 600 * 800, "within the budget")
    -- At the page's corner the part stops at its edge.
    T.same({ PageBackdrop.part(1800, 2520, 0, 0, 600, 800) }, { 0, 0, 600 + mx, 800 + my })
    -- A page off the screen holds nothing.
    local _, _, ow, oh = PageBackdrop.part(1800, 2520, 5000, 0, 600, 800)
    T.eq(ow * oh, 0)
end)

T.case("threshold makes a black and white copy of 32 and 8 bit buffers", function()
    for _, t in ipairs({ Blitbuffer.TYPE_BBRGB32, Blitbuffer.TYPE_BB8 }) do
        local src = Blitbuffer.new(8, 2, t)
        src:fill(Blitbuffer.COLOR_WHITE)
        src:paintRectRGB32(0, 0, 2, 2, Blitbuffer.ColorRGB32(0x10, 0x10, 0x10, 0xFF))
        src:paintRectRGB32(2, 0, 2, 2, Blitbuffer.ColorRGB32(0xD0, 0xD0, 0xD0, 0xFF))
        src:paintRectRGB32(4, 0, 2, 2, Blitbuffer.ColorRGB32(0x20, 0x30, 0xC0, 0xFF))
        local dst = PageBackdrop.threshold(src)
        local want = { 0, 0xFF, 0, 0xFF }
        for i, v in ipairs(want) do
            local p = rgb(dst, 2 * i - 2, 1)
            T.truthy(same(p, { v, v, v }), string.format("type %d, column %d: %s", t, 2 * i - 2,
                table.concat(p, ",")))
        end
        src:free()
        dst:free()
    end
end)

Env.check_errors()
Env.done = true
os.exit(T.report() and 0 or 1)
