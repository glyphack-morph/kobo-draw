--[[
The reader side of a long press on a picture in a book (book_pictures.lua
has the pure part): what picture lies under the press, as KOReader's image
viewer shows it, the card made of it before, its bytes, and the place in
the book it belongs to.

Reflowable books (crengine): the picture comes from getImageFromPosition,
the call KOReader's own long press makes, so a press on text costs what it
did. The picture's own file bytes are read only when a card is made of it,
or when a card of the book was made of a picture and might be this one.

PDFs and other books MuPDF shows page by page: one structured text pass
lists the image blocks, vector blocks (drawn paths) and text lines of the
page, and book_pictures.lua finds the picture around the press from them;
its part of the page is drawn for the viewer. The lists are kept per
document and page, as a page never changes.

The parts that need crengine or MuPDF are with_cre_data and page_boxes,
kept small. The smoke tests run everything else with fakes in their
place, and page_boxes with structured text pages built in memory with
KOReader's MuPDF declarations and a stand-in for the library (mupdf).
]]

local Device = require("device")
local logger = require("logger")

local BookPictures = require("kobodraw.book_pictures")
local BookUI = require("kobodraw.book_ui")
local Cards = require("kobodraw.cards")
local Highlights = require("kobodraw.highlights")
local ImageFiles = require("kobodraw.image_files")

local BookPicturesUI = {}

-- Reflowable books.

-- Hands the file bytes of the picture at screen point x, y of a
-- reflowable book to fn(pointer, size) and returns what fn returns, or nil
-- when there is no picture there. crengine gives a copy made with malloc,
-- freed here; with false as the last argument an SVG comes as its SVG
-- bytes.
function BookPicturesUI.with_cre_data(doc, x, y, fn)
    local data, size = doc._document:getImageDataFromPosition(x, y, false)
    if not data then
        return nil
    end
    local ffi = require("ffi")
    require("ffi/posix_h")
    local ok, result = pcall(fn, ffi.cast("const uint8_t *", data), tonumber(size) or 0)
    ffi.C.free(data)
    if not ok then
        error(result, 0)
    end
    return result
end

-- The key of the picture at screen point x, y (book_pictures.lua), or nil.
function BookPicturesUI.cre_key(doc, x, y)
    return BookPicturesUI.with_cre_data(doc, x, y, function(p, size)
        if size <= 0 then
            return nil
        end
        return BookPictures.key(p, size)
    end)
end

-- The file bytes of the picture at screen point x, y, or nil.
function BookPicturesUI.cre_bytes(doc, x, y)
    return BookPicturesUI.with_cre_data(doc, x, y, function(p, size)
        if size <= 0 then
            return nil
        end
        return require("ffi").string(p, size)
    end)
end

-- Page based books.

-- MuPDF's structured text options and block types, from structured-text.h
-- of MuPDF 1.28 (KOReader's cdef has only the text block type).
local FZ_STEXT_PRESERVE_IMAGES = 4
local FZ_STEXT_COLLECT_VECTORS = 1024
local BLOCK_TEXT, BLOCK_IMAGE, BLOCK_VECTOR = 0, 1, 3

-- The boxes (book_pictures.lua) of a MuPDF structured text page
-- (fz_stext_page *): its image blocks, vector blocks and text lines.
function BookPicturesUI.text_page_boxes(text)
    local images, vectors, lines = {}, {}, {}
    local function push(list, r)
        local n = #list
        list[n + 1], list[n + 2], list[n + 3], list[n + 4] = r.x0, r.y0, r.x1, r.y1
    end
    local block = text.first_block
    while block ~= nil do
        local kind = block.type
        if kind == BLOCK_TEXT then
            local line = block.u.t.first_line
            while line ~= nil do
                push(lines, line.bbox)
                line = line.next
            end
        elseif kind == BLOCK_IMAGE then
            push(images, block.bbox)
        elseif kind == BLOCK_VECTOR then
            push(vectors, block.bbox)
        end
        block = block.next
    end
    local box = text.mediabox
    return { x0 = box.x0, y0 = box.y0, x1 = box.x1, y1 = box.y1, images = images, vectors = vectors, lines = lines }
end

local wrap_mupdf

-- KOReader's MuPDF library, loaded with its declarations by ffi/mupdf
-- when a PDF opens.
function BookPicturesUI.mupdf()
    if not wrap_mupdf then
        require("ffi/mupdf")
        wrap_mupdf = require("ffi").loadlib("wrap-mupdf")
    end
    return wrap_mupdf
end

-- The boxes of page `pageno` of a MuPDF document, from one structured
-- text pass that keeps images and collects vectors.
function BookPicturesUI.page_boxes(doc, pageno)
    local ffi = require("ffi")
    local W = BookPicturesUI.mupdf()
    local page = doc._document:openPage(pageno)
    local opts = ffi.new("fz_stext_options[1]")
    opts[0].flags = FZ_STEXT_PRESERVE_IMAGES + FZ_STEXT_COLLECT_VECTORS
    opts[0].scale = 1
    local text = W.mupdf_new_stext_page_from_page(page.ctx, page.page, opts)
    if text == nil then
        page:close()
        error("MuPDF made no structured text of page " .. tostring(pageno))
    end
    local ok, boxes = pcall(BookPicturesUI.text_page_boxes, text)
    W.fz_drop_stext_page(page.ctx, text)
    page:close()
    if not ok then
        error(boxes, 0)
    end
    return boxes
end

-- How many pages of boxes are kept per document.
BookPicturesUI.KEEP_PAGES = 32

-- The boxes of each document's pages, by document (weak: a closed book's
-- go with it), then by page, with the pages in the order they came.
local kept = setmetatable({}, { __mode = "k" })

-- The boxes of a page, made once. A page whose pass failed is kept as
-- false and finds no picture, so the pass is not tried again on every
-- press.
function BookPicturesUI.page(doc, pageno)
    local pages = kept[doc]
    if not pages then
        pages = { order = {} }
        kept[doc] = pages
    end
    local boxes = pages[pageno]
    if boxes ~= nil then
        return boxes
    end
    local ok, result = pcall(BookPicturesUI.page_boxes, doc, pageno)
    if not ok then
        logger.warn("kobodraw: cannot read the boxes of page", pageno, result)
        result = false
    end
    pages[pageno] = result
    table.insert(pages.order, pageno)
    if #pages.order > BookPicturesUI.KEEP_PAGES then
        pages[table.remove(pages.order, 1)] = nil
    end
    return result
end

-- The part `rect` ({ x0, y0, x1, y1 } in page units) of page `pageno`
-- drawn to fit the screen, without the turn Document:drawPagePart may
-- add. The BlitBuffer belongs to KOReader's cache: never free it, and
-- copy what must outlive the next drawing.
function BookPicturesUI.render(doc, pageno, rect)
    local Geom = require("ui/geometry")
    local screen = Device.screen
    local r = Geom:new{ x = rect[1], y = rect[2], w = rect[3] - rect[1], h = rect[4] - rect[2] }
    local zoom = math.min(screen:getWidth() / r.w, screen:getHeight() / r.h)
    r.scaled_rect = doc:transformRect(r, zoom, 0)
    local tile = doc:renderPage(pageno, r, zoom, 0, 1.0, 1.0, true)
    if not (tile and tile.bb) then
        error("page " .. tostring(pageno) .. " could not be drawn")
    end
    return tile.bb
end

-- The press.

-- True for a book MuPDF shows page by page (PDF, XPS, CBZ...), not DjVu
-- or a single picture.
local function is_mupdf(doc)
    return doc.provider == "mupdf" and doc._document ~= nil
end

-- The picture under a long press, or nil. hl is the reader's
-- ReaderHighlight and ges the hold. Returns
--   { image, x, y }              in a reflowable book: the picture as
--                                getImageFromPosition gives it (a
--                                BlitBuffer, a list of frames or the
--                                drawing function of an SVG) and the
--                                screen point
--   { image, page, rect, x, y }  in a page based book: a copy of its part
--                                of the page drawn to fit the screen, the
--                                rect and the point, in page units
-- The image is for KOReader's image viewer, which frees it; drop frees it
-- when it never gets there. Finds nothing for a press from the keys
-- (keyboard selection) or while one is under way, with panel zoom on, in
-- reflow mode, and in books other than crengine's and MuPDF's.
function BookPicturesUI.find(ui, hl, ges)
    local doc = ui.document
    if not (doc and ges and ges.pos) or ges.from_keyselection or hl._hold_from_keyselection ~= nil then
        return nil
    end
    if ui.paging then
        if hl.panel_zoom_enabled or not is_mupdf(doc) then
            return nil
        end
        if Highlights.reflowed(doc) then
            return nil
        end
        local pos = hl.view:screenToPageTransform({ x = ges.pos.x, y = ges.pos.y })
        if not (pos and pos.page) or (pos.rotation or 0) ~= 0 then
            return nil
        end
        local boxes = BookPicturesUI.page(doc, pos.page)
        local rect = boxes and BookPictures.region(boxes, pos.x, pos.y)
        if not rect then
            return nil
        end
        local image = BookPicturesUI.render(doc, pos.page, rect):copy()
        return { image = image, page = pos.page, rect = rect, x = pos.x, y = pos.y }
    end
    if ui.rolling then
        local pos = hl.view:screenToPageTransform({ x = ges.pos.x, y = ges.pos.y })
        if not pos then
            return nil
        end
        -- As KOReader's long press asks: the frames of an animated
        -- picture, and an SVG as a function that draws it at any size.
        local image = doc:getImageFromPosition(pos, true, true)
        if not image then
            return nil
        end
        return { image = image, x = pos.x, y = pos.y }
    end
    return nil
end

-- Frees the image of a picture found by find that no viewer took.
function BookPicturesUI.drop(pic)
    local image = pic.image
    pic.image = nil
    if type(image) == "function" then
        image(false)
    elseif image and image.free then
        -- A BlitBuffer, or a list of frames, which closes its decoder.
        image:free()
    end
end

-- The newest card made of a picture found by find, among `cards` (nil
-- when the book has no note). In a reflowable book the picture's bytes are
-- read for its key only when some card was made of a picture by its key.
function BookPicturesUI.card_of(ui, pic, cards)
    if not cards then
        return nil
    end
    if pic.page then
        return Cards.find_picture(cards, { page = pic.page, x = pic.x, y = pic.y })
    end
    for __, card in ipairs(cards) do
        if card.pic and card.pic.key then
            pic.key = pic.key or BookPicturesUI.cre_key(ui.document, pic.x, pic.y)
            return pic.key and Cards.find_picture(cards, { key = pic.key }) or nil
        end
    end
    return nil
end

-- The place in the book of a picture found by find: the page shown, whose
-- top holds the picture, in a reflowable book; the page pressed in a page
-- based book.
function BookPicturesUI.ref(ui, book, pic)
    if pic.page then
        return BookUI.page_ref(ui, book, pic.page)
    end
    return BookUI.here(ui, book)
end

-- The PNG bytes of the picture an image viewer holds, made to fit twice
-- the screen when it is larger: the frame shown of an animated picture,
-- an SVG (pic.svg, its drawing function) drawn at that size.
local function shown_png(pic, viewer, dir)
    local screen = Device.screen
    local w, h = 2 * screen:getWidth(), 2 * screen:getHeight()
    if pic.svg then
        -- crengine draws the SVG at the size asked for (scale 0 fits it
        -- into w by h) and keeps the result until the viewer frees it.
        local bb = pic.svg(0, w, h)
        if not bb then
            return nil, "the picture could not be drawn"
        end
        return BookUI.png_bytes(bb, dir)
    end
    local bb = viewer.image
    if not bb then
        return nil, "the viewer holds no picture"
    end
    local bw, bh = bb:getWidth(), bb:getHeight()
    local fit = math.min(1, w / bw, h / bh, math.sqrt(ImageFiles.MAX_PIXELS / (bw * bh)))
    if fit >= 1 then
        return BookUI.png_bytes(bb, dir)
    end
    local RenderImage = require("ui/renderimage")
    local small = RenderImage:scaleBlitBuffer(bb, math.max(1, math.floor(bw * fit)), math.max(1, math.floor(bh * fit)),
        false)
    local data, err = BookUI.png_bytes(small, dir)
    if small ~= bb then
        small:free()
    end
    return data, err
end

-- The PNG or JPEG bytes of a picture found by find, while `viewer` (the
-- image viewer its image was given to, with an SVG's drawing function
-- kept in pic.svg) still holds it; written through a file in `dir` when
-- they must be made. A PNG or JPEG of a reflowable book is kept
-- as it is; its bytes also give the picture its key (pic.key). Returns
-- the bytes, or nil and why not.
function BookPicturesUI.image_data(ui, pic, viewer, dir)
    if pic.page then
        return BookUI.png_bytes(viewer.image, dir)
    end
    local data = BookPicturesUI.cre_bytes(ui.document, pic.x, pic.y)
    if data then
        pic.key = pic.key or BookPictures.key(data)
        if ImageFiles.check(data) then
            return data
        end
    end
    return shown_png(pic, viewer, dir)
end

return BookPicturesUI
