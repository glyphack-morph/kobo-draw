--[[
Smoke test of a long press on a picture in a book: the real main.lua,
picture_viewer.lua and book_pictures_ui.lua over the stand-ins of
tests/smoke_env.lua, with a fake EPUB reader whose crengine gives picture
bytes and pictures, and a fake PDF reader whose page boxes stand in for
MuPDF's structured text. Run on its own:

  luajit tests/smoke_picture_hold.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_picture_hold.lua")

local ffi = require("ffi")
local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local BookPictures = require("kobodraw.book_pictures")
local BookPicturesUI = require("kobodraw.book_pictures_ui")
local Canvas = require("kobodraw.canvas_widget")
local Cards = require("kobodraw.cards")
local Fakes = require("fakes")
local Blitbuffer = Env.Blitbuffer

local function canvas()
    return Canvas.current()
end

local function close_canvas()
    local c = canvas()
    if c then
        c:on_button("close")
        Env.tick()
    end
    T.falsy(canvas(), "the note closed")
end

-- The texts of the rows of buttons of a widget.
local function rows_of(w)
    local out = {}
    local rows = w.buttons or (w.button_table and w.button_table.buttons) or {}
    for i, row in ipairs(rows) do
        local texts = {}
        for _, b in ipairs(row) do
            texts[#texts + 1] = b.text
        end
        out[i] = table.concat(texts, " | ")
    end
    return out
end

local function allocated(bb)
    return bb:getAllocated() == 1
end

local function grey_bb(w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
    bb:fill(Blitbuffer.ColorRGB32(0x50, 0x50, 0x50, 0xFF))
    return bb
end

-- The PNG of a picture element's file, as w, h.
local function png_size(store, note, el)
    local data = assert(store:read_file(note.id, el.fileId))
    local ImageFiles = require("kobodraw.image_files")
    local mime, __, w, h = ImageFiles.check(data)
    return mime, w, h, data
end

-- The picture elements of a card: its header picture, or the locked
-- picture at the top of its drawing area.
local function card_picture(note, card)
    if card.picture then
        return card.picture, "header"
    end
    for _, el in ipairs(note.elements) do
        if el.type == "image" and el.y >= card.top - 1 and el.x >= card.x and el.x <= card.x + card.w then
            return el, "drawing area"
        end
    end
    return nil
end

-- An EPUB reader. Pictures on the page are screen rects with their file
-- bytes and what getImageFromPosition gives for them.

local epub_file = Env.data_dir .. "/Physics.epub"
io.open(epub_file, "wb"):close()
local reader = Env.new_reader{ file = epub_file, epub = true, title = "Physics", md5 = "md5physics" }
Env.ReaderUI.instance = reader
local doc, hl = reader.document, reader.highlight

local pictures = {}
local calls = { data = 0, image = 0, accept = {} }
local function picture_at(x, y)
    for _, p in ipairs(pictures) do
        if x >= p.rect[1] and x <= p.rect[3] and y >= p.rect[2] and y <= p.rect[4] then
            return p
        end
    end
    return nil
end
-- crengine's copy of the bytes, made with malloc as crengine does.
doc._document = {
    getImageDataFromPosition = function(_, x, y, accept)
        calls.data = calls.data + 1
        calls.accept[#calls.accept + 1] = accept
        local p = picture_at(x, y)
        if not p then
            return
        end
        local mem = ffi.C.malloc(#p.data)
        ffi.copy(mem, p.data, #p.data)
        return mem, #p.data
    end,
}
function doc:getImageFromPosition(pos, want_frames, accept_scalable)
    calls.image = calls.image + 1
    calls.last_image_args = { want_frames, accept_scalable }
    if calls.image_error then
        error(calls.image_error)
    end
    local p = picture_at(pos.x, pos.y)
    return p and p.make() or nil
end
-- ReaderView's for a reflowable book: the screen point with the page.
hl.view.screenToPageTransform = function(_, pos)
    pos.page = 12
    return pos
end
local stops = 0
reader.keyselection = { isActive = function() return false end, stopHighlightIndicator = function() stops = stops + 1 end }
-- KOReader's own long press, which shows its viewer for a picture.
local originals = {}
function hl:onHold(arg, ges)
    originals[#originals + 1] = { arg = arg, ges = ges }
    return "original"
end

local plugin = KoboDraw:new{ ui = reader }
local shared = plugin.shared
T.truthy(hl.onHold ~= nil and #originals == 0)

-- A long press at screen point x, y; returns what the hold handler
-- returned.
local function hold(x, y, extra)
    local ges = { pos = { x = x, y = y } }
    for k, v in pairs(extra or {}) do
        ges[k] = v
    end
    local result = hl:onHold(nil, ges)
    Env.tick()
    return result, ges
end

-- A PNG picture of 320 by 200 near the top of the page.
local png_data = Fakes.png(320, 200, string.rep("p", 5000))
local png_bbs = {}
pictures[1] = {
    rect = { 100, 100, 420, 300 },
    data = png_data,
    make = function()
        local bb = grey_bb(320, 200)
        png_bbs[#png_bbs + 1] = bb
        return bb
    end,
}
local png_key = BookPictures.key(png_data)
local first_card

T.case("a long press on a picture shows it with the Draw row above KOReader's buttons", function()
    local result = hold(200, 150)
    T.eq(result, true, "handled")
    T.eq(#originals, 0, "KOReader's long press did not run")
    T.eq(calls.image, 1, "one getImageFromPosition, as KOReader's")
    T.same(calls.last_image_args, { true, true }, "with frames and SVG as KOReader asks")
    T.eq(calls.data, 0, "no bytes read: no card of a picture yet")
    local v = Env.top()
    T.eq(v.kind, "imageviewer")
    T.eq(v.buttons_visible, true, "buttons shown from the start")
    T.eq(v.fullscreen, true)
    T.eq(v.with_title_bar, false)
    T.same(rows_of(v), { "Draw on it | Draw under it", "Original size | Rotate | Close" })
    T.eq(v.layouts, 1, "laid out once, with the row in")
    T.eq(v.image, png_bbs[1], "the viewer shows the picture KOReader's call gave")
    T.eq(stops, 1, "the key selection indicator is stopped, as KOReader does")
    T.eq(hl.hold_pos, nil)
    Env.check_errors()
end)

T.case("KOReader's own buttons keep working in the row under ours", function()
    local v = Env.top()
    Env.press_top("Original size")
    T.eq(v.button_table:getButtonById("scale").text, "Scale", "the scale button's text follows")
    Env.press_top("Rotate")
    T.eq(v.rotated, true)
    T.eq(v.button_table:getButtonById("rotate").text, "No rotation")
    Env.press_top("Close")
    T.falsy(Env.shown(v), "closed")
    T.falsy(allocated(png_bbs[1]), "the viewer freed the picture")
    T.falsy(canvas())
    Env.check_errors()
end)

T.case("Draw on it makes a card with the picture locked in its drawing area", function()
    hold(200, 150)
    local v = Env.top()
    Env.press_top("Draw on it")
    T.falsy(Env.shown(v), "the viewer closed")
    T.falsy(allocated(png_bbs[2]), "and freed its picture")
    T.eq(calls.data, 1, "the bytes were read once, for the card")
    T.same(calls.accept, { false }, "an SVG would come as its bytes")
    local c = canvas()
    T.truthy(c and c.card, "the card screen opened")
    local cards = Cards.list(c.note)
    T.eq(#cards, 1)
    first_card = cards[1]
    T.same(first_card.pic, { key = png_key })
    T.eq(Cards.title(first_card), "Picture")
    T.eq(first_card.ref.page, 12)
    T.truthy(first_card.ref.xp, "the place is the top of the page shown")
    local el, where = card_picture(c.note, first_card)
    T.eq(where, "drawing area")
    T.eq(el.locked, true)
    local mime, w, h, data = png_size(shared.store, c.note, el)
    T.eq(mime, "image/png")
    T.eq(w, 320)
    T.eq(h, 200)
    T.eq(data, png_data, "the PNG is stored as the book has it")
    close_canvas()
    Env.check_errors()
end)

T.case("a second press offers Open drawing first, which opens that card", function()
    local data_calls = calls.data
    hold(200, 150)
    T.eq(calls.data, data_calls + 1, "the bytes are read once for the key, now that a card has one")
    local v = Env.top()
    T.same(rows_of(v), { "Open drawing | Draw on it | Draw under it", "Original size | Rotate | Close" })
    Env.press_top("Open drawing")
    T.falsy(Env.shown(v))
    local c = canvas()
    T.truthy(c and c.card)
    T.eq(c.card.card.id, first_card.id)
    T.eq(#Cards.list(c.note), 1, "no new card")
    close_canvas()
    Env.check_errors()
end)

T.case("Draw under it makes a card with the picture as its header, found next time", function()
    hold(200, 150)
    Env.press_top("Draw under it")
    local c = canvas()
    local cards = Cards.list(c.note)
    T.eq(#cards, 2)
    local card = cards[2]
    T.same(card.pic, { key = png_key })
    local el, where = card_picture(c.note, card)
    T.eq(where, "header")
    T.eq(select(2, png_size(shared.store, c.note, el)), 320)
    close_canvas()
    -- Open drawing opens the newest.
    hold(200, 150)
    Env.press_top("Open drawing")
    T.eq(canvas().card.card.id, card.id)
    close_canvas()
    -- Listed under Notes in this book, after the free sheet.
    local items = plugin:book_menu_items()[2].sub_item_table_func()
    T.eq(#items, 4)
    T.truthy(items[3].text:find("^Picture %(") ~= nil, items[3].text)
    Env.check_errors()
end)

T.case("an animated GIF: the frame shown is written as a PNG, keyed by the GIF's bytes", function()
    local gif = "GIF89a" .. string.rep("g", 3000)
    local frames_freed = 0
    local frame_bbs = {}
    pictures[2] = {
        rect = { 100, 400, 260, 480 },
        data = gif,
        make = function()
            local frames = { image_disposable = true }
            for i = 1, 2 do
                frames[i] = function()
                    local bb = grey_bb(160 + i, 80)
                    frame_bbs[#frame_bbs + 1] = bb
                    return bb
                end
            end
            function frames:free() frames_freed = frames_freed + 1 end
            return frames
        end,
    }
    hold(150, 440)
    local v = Env.top()
    T.eq(v.kind, "imageviewer")
    Env.press_top("Draw on it")
    T.eq(frames_freed, 1, "the viewer closed the frames")
    T.falsy(allocated(frame_bbs[1]))
    local c = canvas()
    local cards = Cards.list(c.note)
    local card = cards[#cards]
    T.same(card.pic, { key = BookPictures.key(gif) })
    local mime, w, h = png_size(shared.store, c.note, card_picture(c.note, card))
    T.eq(mime, "image/png")
    T.eq(w, 161, "the first frame, shown")
    T.eq(h, 80)
    close_canvas()
    Env.check_errors()
end)

T.case("an SVG is drawn to fit twice the screen for the card", function()
    local svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 200 100'/>"
    local svg_calls, svg_freed = {}, 0
    local owned = {}
    pictures[3] = {
        rect = { 100, 500, 300, 600 },
        data = svg,
        make = function()
            return function(scale, w, h)
                if scale == false then
                    svg_freed = svg_freed + 1
                    for _, bb in ipairs(owned) do bb:free() end
                    return
                end
                svg_calls[#svg_calls + 1] = { scale, w, h }
                local bw, bh = 200, 100
                if scale == 0 then
                    local s = math.min(w / 200, h / 100)
                    bw, bh = math.floor(200 * s), math.floor(100 * s)
                end
                local bb = grey_bb(bw, bh)
                owned[#owned + 1] = bb
                return bb, scale
            end
        end,
    }
    hold(150, 550)
    Env.press_top("Draw under it")
    T.same(svg_calls[#svg_calls], { 0, 1200, 1600 }, "drawn to fit twice the screen")
    T.eq(svg_freed, 1, "and freed once, by the viewer")
    local c = canvas()
    local cards = Cards.list(c.note)
    local card = cards[#cards]
    T.same(card.pic, { key = BookPictures.key(svg) })
    local __, w, h = png_size(shared.store, c.note, card_picture(c.note, card))
    T.eq(w, 1200)
    T.eq(h, 600)
    close_canvas()
    Env.check_errors()
end)

T.case("a press on text goes to KOReader's long press and reads no bytes", function()
    local image, data = calls.image, calls.data
    local result, ges = hold(500, 700)
    T.eq(result, "original")
    T.eq(#originals, 1)
    T.eq(originals[1].ges, ges, "with the same gesture")
    T.eq(calls.image, image + 1, "only the picture check KOReader makes")
    T.eq(calls.data, data, "no bytes read")
    T.falsy(Env.top() and Env.top().kind == "imageviewer")
    Env.check_errors()
end)

T.case("presses from the keys, while a key selection runs, or with the setting off go to KOReader", function()
    local image = calls.image
    hold(200, 150, { from_keyselection = true })
    T.eq(#originals, 2)
    hl._hold_from_keyselection = false
    hold(200, 150)
    hl._hold_from_keyselection = nil
    T.eq(#originals, 3)
    Env.toggle_setting(plugin, "Draw buttons on pictures in books")
    T.eq(shared.settings:get("picture_hold"), false)
    hold(200, 150)
    T.eq(#originals, 4)
    T.eq(calls.image, image, "nothing of ours ran")
    Env.toggle_setting(plugin, "Draw buttons on pictures in books")
    T.eq(shared.settings:get("picture_hold"), true)
    Env.check_errors()
end)

T.case("a failure falls back to KOReader's long press and frees the picture", function()
    calls.image_error = "crengine broke"
    local warnings = #Env.warnings
    T.eq(hold(200, 150), "original")
    T.eq(#originals, 5)
    T.truthy(#Env.warnings > warnings and Env.warnings[#Env.warnings]:find("crengine broke", 1, true))
    calls.image_error = nil
    -- A failure once the picture is in hand.
    local real = plugin.book_cards
    plugin.book_cards = function() error("the note is broken") end
    T.eq(hold(200, 150), "original")
    plugin.book_cards = real
    T.eq(#originals, 6)
    T.falsy(allocated(png_bbs[#png_bbs]), "the picture was freed")
    T.falsy(Env.top() and Env.top().kind == "imageviewer")
    Env.check_errors()
end)

T.case("a KOReader whose viewer takes no row gets the Draw buttons in a dialog", function()
    Env.ImageViewer.other_layout = true
    local warnings = #Env.warnings
    hold(200, 150)
    local d = Env.top()
    T.eq(d.kind, "buttons")
    T.eq(d.title, "Picture")
    T.same(rows_of(d), { "Open drawing", "Draw on it | Draw under it", "Show picture | Cancel" })
    T.truthy(#Env.warnings > warnings, "the failure is logged")
    -- Show picture: the viewer as KOReader shows it.
    Env.press_top("Show picture")
    local v = Env.top()
    T.eq(v.kind, "imageviewer")
    T.eq(v.buttons_visible, false)
    T.truthy(allocated(v.image))
    v:onClose()
    Env.tick()
    T.falsy(allocated(png_bbs[#png_bbs]))
    -- Cancel frees the picture the viewer took.
    hold(200, 150)
    local bb = png_bbs[#png_bbs]
    Env.press_top("Cancel")
    T.falsy(allocated(bb))
    T.falsy(Env.top() and (Env.top().kind == "imageviewer" or Env.top().kind == "buttons"))
    -- So does a tap outside.
    hold(200, 150)
    bb = png_bbs[#png_bbs]
    Env.top():tap_close_callback()
    Env.UIManager:close(Env.top())
    T.falsy(allocated(bb))
    -- Draw on it still makes a card.
    hold(200, 150)
    bb = png_bbs[#png_bbs]
    local n = #Cards.list(shared.store:load(shared.store:find_book(plugin:open_book())))
    Env.press_top("Draw on it")
    T.falsy(allocated(bb))
    local c = canvas()
    T.truthy(c and c.card)
    T.eq(#Cards.list(c.note), n + 1)
    close_canvas()
    Env.ImageViewer.other_layout = nil
    Env.check_errors()
end)

T.case("MuPDF's structured text gives the boxes of its images, drawn paths and text lines", function()
    -- KOReader's declarations of MuPDF's structures, filled in memory the
    -- way MuPDF fills them.
    require("ffi/mupdf_h")
    local keep = {}
    local function new(ct)
        local a = ffi.new(ct .. "[1]")
        keep[#keep + 1] = a
        return ffi.cast(ct .. " *", a)
    end
    local function rect(r, x0, y0, x1, y1)
        r.x0, r.y0, r.x1, r.y1 = x0, y0, x1, y1
    end
    local function block(kind, x0, y0, x1, y1)
        local b = new("fz_stext_block")
        b.type = kind
        rect(b.bbox, x0, y0, x1, y1)
        return b
    end
    local page = new("fz_stext_page")
    rect(page.mediabox, 0, 0, 612, 792)
    local image = block(1, 10, 20, 30, 40)
    local text = block(0, 0, 100, 500, 130)
    local l1, l2 = new("fz_stext_line"), new("fz_stext_line")
    rect(l1.bbox, 0, 100, 500, 112)
    rect(l2.bbox, 0, 116, 480, 130)
    l1.next = l2
    text.u.t.first_line = l1
    local vector = block(3, 50, 60, 70, 80.5)
    local struct = block(2, 0, 0, 612, 792)
    page.first_block = image
    image.next, text.next, vector.next, struct.next = text, vector, struct, nil
    T.same(BookPicturesUI.text_page_boxes(page), {
        x0 = 0, y0 = 0, x1 = 612, y1 = 792,
        images = { 10, 20, 30, 40 },
        vectors = { 50, 60, 70, 80.5 },
        lines = { 0, 100, 500, 112, 0, 116, 480, 130 },
    })
    -- An empty page.
    local empty = new("fz_stext_page")
    rect(empty.mediabox, 0, 0, 300, 400)
    T.same(BookPicturesUI.text_page_boxes(empty), { x0 = 0, y0 = 0, x1 = 300, y1 = 400, images = {}, vectors = {},
        lines = {} })
    -- page_boxes: one pass that keeps images and collects vectors, then
    -- the text page and the page are let go, also after a failure.
    local log = {}
    local W = {
        mupdf_new_stext_page_from_page = function(ctx, pg, opts)
            log[#log + 1] = "stext " .. ctx .. " " .. pg .. " flags " .. opts[0].flags .. " scale " .. opts[0].scale
            if log.fail_pass then
                return nil
            end
            return page
        end,
        fz_drop_stext_page = function(ctx, t)
            log[#log + 1] = "drop " .. ctx .. (t == page and " page" or " other")
        end,
    }
    local real_mupdf = BookPicturesUI.mupdf
    BookPicturesUI.mupdf = function() return W end
    local fake_doc = { _document = { openPage = function(_, n)
        log[#log + 1] = "open " .. n
        return { ctx = "ctx", page = "page" .. n, close = function() log[#log + 1] = "close " .. n end }
    end } }
    local ok, boxes = pcall(BookPicturesUI.page_boxes, fake_doc, 3)
    T.truthy(ok, boxes)
    T.same(boxes.images, { 10, 20, 30, 40 })
    T.same(log, { "open 3", "stext ctx page3 flags 1028 scale 1", "drop ctx page", "close 3" })
    log = { fail_pass = true }
    T.falsy(pcall(BookPicturesUI.page_boxes, fake_doc, 4))
    T.same(log, { fail_pass = true, "open 4", "stext ctx page4 flags 1028 scale 1", "close 4" })
    BookPicturesUI.mupdf = real_mupdf
end)

-- A PDF reader: pages of 300 by 400 points shown at zoom 2, with the
-- boxes of each page standing in for MuPDF's structured text.

local pdf_file = Env.data_dir .. "/Maths.pdf"
io.open(pdf_file, "wb"):close()
local pdf = Env.new_reader{ file = pdf_file, page = 5, title = "Maths", md5 = "md5maths" }
Env.ReaderUI.instance = pdf
local pdoc, phl = pdf.document, pdf.highlight
pdoc.provider = "mupdf"
pdoc._document = {}
pdoc.configurable = { text_wrap = 0 }

local function body(y, n)
    local out = {}
    for i = 0, n - 1 do
        out[#out + 1] = 20
        out[#out + 1] = y + 16 * i
        out[#out + 1] = 280
        out[#out + 1] = y + 16 * i + 12
    end
    return out
end
local page_boxes = {
    -- A drawn figure: two strokes and a label touching them, then body
    -- text.
    [5] = { x0 = 0, y0 = 0, x1 = 300, y1 = 400, images = {}, vectors = { 50, 50, 200, 150, 45, 148, 210, 151 },
        lines = { 30, 152, 60, 162 } },
    -- A picture above body text.
    [6] = { x0 = 0, y0 = 0, x1 = 300, y1 = 400, images = { 100, 200, 250, 300 }, vectors = {}, lines = body(20, 5) },
}
for _, v in ipairs(body(250, 6)) do
    page_boxes[5].lines[#page_boxes[5].lines + 1] = v
end
local boxes_calls = {}
BookPicturesUI.page_boxes = function(d, n)
    T.eq(d, pdoc)
    boxes_calls[n] = (boxes_calls[n] or 0) + 1
    if page_boxes.error then
        error(page_boxes.error)
    end
    return page_boxes[n]
end
-- The page shown, or in scroll mode the page under the point.
local scroll_page
phl.view.screenToPageTransform = function(_, pos)
    return { x = pos.x / 2, y = pos.y / 2, page = scroll_page or pdf.paging.current_page, zoom = 2, rotation = 0 }
end
function pdoc:transformRect(r, zoom)
    local c = r:copy()
    c:transformByScale(zoom)
    return c
end
local tiles = {}
function pdoc:renderPage(pageno, rect, zoom, rotation, gamma, saturation, hinting)
    local s = rect.scaled_rect
    local tile = { bb = grey_bb(s.w, s.h), pageno = pageno, rect = rect, zoom = zoom, rotation = rotation,
        hinting = hinting }
    tiles[#tiles + 1] = tile
    return tile
end
local poriginals = 0
function phl:onHold()
    poriginals = poriginals + 1
    return "original"
end
local pplugin = KoboDraw:new{ ui = pdf }

local function phold(x, y)
    local result = phl:onHold(nil, { pos = { x = x, y = y } })
    Env.tick()
    return result
end

T.case("a long press inside a drawn figure of a PDF shows the part found", function()
    T.eq(phold(240, 200), true)
    T.eq(poriginals, 0)
    local v = Env.top()
    T.eq(v.kind, "imageviewer")
    T.same(rows_of(v), { "Draw on it | Draw under it", "Original size | Rotate | Close" })
    local tile = tiles[#tiles]
    T.eq(tile.pageno, 5)
    T.same({ tile.rect.x, tile.rect.y, tile.rect.w, tile.rect.h }, { 24, 44, 192, 124 })
    T.near(tile.zoom, math.min(600 / 192, 800 / 124), 1e-9, "drawn to fit the screen")
    T.eq(tile.rotation, 0, "never turned")
    T.truthy(v.image ~= tile.bb, "the viewer has a copy")
    T.eq(v.image:getWidth(), tile.bb:getWidth())
    T.eq(boxes_calls[5], 1)
    Env.press_top("Draw on it")
    T.falsy(Env.shown(v))
    T.truthy(allocated(tile.bb), "the cache's drawing is never freed")
    local c = canvas()
    T.truthy(c and c.card)
    local card = Cards.list(c.note)[1]
    T.same(card.pic, { page = 5, rect = { 24, 44, 216, 168 } })
    T.eq(card.ref.page, 5)
    T.eq(card.ref.chapter, "Chapter One")
    T.eq(card.ref.xp, nil)
    T.eq(select(2, png_size(shared.store, c.note, card_picture(c.note, card))), tile.bb:getWidth())
    close_canvas()
    Env.check_errors()
end)

T.case("the PDF card is found again by a press inside its rect; the boxes are read once a page", function()
    phold(100, 150)
    local v = Env.top()
    T.same(rows_of(v), { "Open drawing | Draw on it | Draw under it", "Original size | Rotate | Close" })
    T.eq(boxes_calls[5], 1, "the page's boxes are kept")
    Env.press_top("Open drawing")
    T.truthy(canvas() and canvas().card)
    close_canvas()
    -- Text and empty paper go to KOReader.
    T.eq(phold(100, 520), "original")
    T.eq(phold(560, 740), "original")
    T.eq(poriginals, 2)
    T.eq(boxes_calls[5], 1)
    Env.check_errors()
end)

T.case("in scroll mode the card gets the page pressed, and Close frees the copy", function()
    scroll_page = 6
    phold(300, 500)
    local v = Env.top()
    T.eq(tiles[#tiles].pageno, 6)
    local copy = v.image
    Env.press_top("Close")
    T.falsy(allocated(copy))
    phold(300, 500)
    Env.press_top("Draw under it")
    local c = canvas()
    local cards = Cards.list(c.note)
    T.eq(cards[#cards].ref.page, 6, "the page pressed, not the page shown")
    T.eq(cards[#cards].pic.page, 6)
    close_canvas()
    scroll_page = nil
    Env.check_errors()
end)

T.case("panel zoom, reflow, other engines and a failed pass go to KOReader", function()
    local before = poriginals
    phl.panel_zoom_enabled = true
    phold(240, 200)
    phl.panel_zoom_enabled = nil
    pdoc.configurable.text_wrap = 1
    phold(240, 200)
    pdoc.configurable.text_wrap = 0
    pdoc.provider = "djvulibre"
    phold(240, 200)
    pdoc.provider = "mupdf"
    T.eq(poriginals, before + 3)
    -- A page whose pass fails is not tried again.
    page_boxes.error = "MuPDF broke"
    pdf.paging.current_page = 7
    T.eq(phold(240, 200), "original")
    T.eq(phold(240, 200), "original")
    T.eq(boxes_calls[7], 1)
    page_boxes.error = nil
    pdf.paging.current_page = 5
    T.falsy(Env.top() and Env.top().kind == "imageviewer")
    Env.check_errors()
end)

os.exit(T.report() and 0 or 1)
