--[[
Pictures in books, the pure part: finding the picture around a long press
on a page of a PDF from the boxes MuPDF reports for that page, and telling
the pictures of a reflowable book apart by their bytes. book_pictures_ui.lua
reads the boxes and bytes from the open book.

The boxes of a page are
  { x0, y0, x1, y1, images, vectors, lines }
with x0 .. y1 the page box and images, vectors and lines flat lists of
rects { x0, y0, x1, y1, x0, y0, x1, y1, ... }: the image blocks, the
vector blocks (drawn paths) and the text lines of MuPDF's structured text,
all in page units, the units of KOReader's hold position.

No KOReader requires. Uses LuaJIT's ffi and bit for the key.
]]

local bit = require("bit")
local ffi = require("ffi")

local BookPictures = {}

-- An image or vector block larger than this share of the page is a
-- background or a scanned page, never the picture.
BookPictures.BIG = 0.85
-- How far from the press a drawn path may be to count, and how far apart
-- the parts of a drawing may be: in page units (points).
BookPictures.NEAR = 6
-- How close a text line must come to the drawn part of the picture (its
-- images and paths, not its text) to belong to it: a label, the "F =" to
-- the left of a fraction bar, the text inside a box.
BookPictures.TEXT_NEAR = 4
-- A picture lower or narrower than this is a rule, an underline or a
-- fraction bar: not a picture.
BookPictures.MIN_H = 20
BookPictures.MIN_W = 30
-- Margin around the picture found.
BookPictures.PAD = 6

-- True when rect i of a flat list holds the point, with a margin d.
local function holds(list, i, x, y, d)
    return x >= list[i] - d and x <= list[i + 2] + d and y >= list[i + 1] - d and y <= list[i + 3] + d
end

-- Marks the rects of a flat list larger than `limit` as taken, so they
-- are never added.
local function skip_big(list, limit, taken)
    for i = 1, #list, 4 do
        if (list[i + 2] - list[i]) * (list[i + 3] - list[i + 1]) > limit then
            taken[i] = true
        end
    end
end

-- The rect of the picture around the point x, y of a page (see above), as
-- { x0, y0, x1, y1 } in page units, or nil when the point is on text or on
-- nothing that looks like a picture.
--
-- A press on a text line finds nothing, also over an image: the OCR text
-- of a scanned page, a label on a figure. A press inside an image block
-- starts from it; otherwise the drawn paths within NEAR of the press start
-- a drawing. Two rects grow from the start: g, the images and paths
-- joined, and r, g with the text lines joined. An image or path joins when
-- it comes within NEAR of r (a label may join two parts of a drawing), a
-- text line when it comes within TEXT_NEAR of g, never because of another
-- text line, so a rule or a fraction bar in a paragraph does not take the
-- lines around it, which touch each other. This goes on until nothing
-- more joins: a figure with its labels, an equation with its fraction bars
-- and radicals, a box with the text inside it. Each round is one pass over
-- each list.
function BookPictures.region(page, x, y)
    local images, vectors, lines = page.images or {}, page.vectors or {}, page.lines or {}
    local area = (page.x1 - page.x0) * (page.y1 - page.y0)
    local limit = BookPictures.BIG * area
    local near, text_near = BookPictures.NEAR, BookPictures.TEXT_NEAR
    local min, max = math.min, math.max
    local taken_images, taken_vectors, taken_lines = {}, {}, {}
    skip_big(images, limit, taken_images)
    skip_big(vectors, limit, taken_vectors)
    -- g and r, as above. r holds g.
    local gx0, gy0, gx1, gy1
    local x0, y0, x1, y1
    -- Adds rect i of a list of images or paths to g and r.
    local function add(list, i, taken)
        taken[i] = true
        local a, b, c, d = list[i], list[i + 1], list[i + 2], list[i + 3]
        if not gx0 then
            gx0, gy0, gx1, gy1 = a, b, c, d
            x0, y0, x1, y1 = a, b, c, d
            return
        end
        gx0, gy0, gx1, gy1 = min(gx0, a), min(gy0, b), max(gx1, c), max(gy1, d)
        x0, y0, x1, y1 = min(x0, a), min(y0, b), max(x1, c), max(y1, d)
    end
    for i = 1, #lines, 4 do
        if holds(lines, i, x, y, 0) then
            return nil
        end
    end
    for i = 1, #images, 4 do
        if not taken_images[i] and holds(images, i, x, y, 0) then
            add(images, i, taken_images)
        end
    end
    if not gx0 then
        for i = 1, #vectors, 4 do
            if not taken_vectors[i] and holds(vectors, i, x, y, near) then
                add(vectors, i, taken_vectors)
            end
        end
        if not gx0 then
            return nil
        end
    end
    -- One pass over a list of images or paths: adds what comes within NEAR
    -- of r. r grows during the pass, so a chain in list order joins in one
    -- pass.
    local function grow(list, taken)
        local added = false
        for i = 1, #list, 4 do
            if not taken[i] and list[i] <= x1 + near and list[i + 2] >= x0 - near
                    and list[i + 1] <= y1 + near and list[i + 3] >= y0 - near then
                add(list, i, taken)
                added = true
            end
        end
        return added
    end
    -- One pass over the text lines: adds to r those within TEXT_NEAR of g.
    local function grow_text()
        local added = false
        for i = 1, #lines, 4 do
            local a, b, c, d = lines[i], lines[i + 1], lines[i + 2], lines[i + 3]
            if not taken_lines[i] and a <= gx1 + text_near and c >= gx0 - text_near
                    and b <= gy1 + text_near and d >= gy0 - text_near then
                taken_lines[i] = true
                x0, y0, x1, y1 = min(x0, a), min(y0, b), max(x1, c), max(y1, d)
                added = true
            end
        end
        return added
    end
    while true do
        local added = grow(images, taken_images)
        added = grow(vectors, taken_vectors) or added
        added = grow_text() or added
        if (x1 - x0) * (y1 - y0) > limit then
            return nil
        end
        if not added then
            break
        end
    end
    if y1 - y0 < BookPictures.MIN_H or x1 - x0 < BookPictures.MIN_W then
        return nil
    end
    local pad = BookPictures.PAD
    return {
        max(page.x0, x0 - pad), max(page.y0, y0 - pad),
        min(page.x1, x1 + pad), min(page.y1, y1 + pad),
    }
end

-- How many bytes from each end of a picture the key reads.
BookPictures.KEY_PART = 16 * 1024

-- FNV-1a 32 of bytes from..to-1 of a byte pointer, going on from h.
local function fnv(p, from, to, h)
    local bxor, lshift, tobit = bit.bxor, bit.lshift, bit.tobit
    for i = from, to - 1 do
        h = bxor(h, p[i])
        -- h * 16777619 modulo 2^32, as 16777619 = 2^24 + 403.
        h = tobit(h * 403 + lshift(h, 24))
    end
    return h
end

-- The FNV-1a 32 hash of a whole string in hex: a short name of a longer
-- text (highlight_pages.lua keeps one per page).
function BookPictures.hash(s)
    return bit.tohex(fnv(ffi.cast("const uint8_t *", s), 0, #s, bit.tobit(2166136261)))
end

-- The key of a picture of a reflowable book: "img:<size>:<hash>", with
-- the FNV-1a 32 hash of its first and last KEY_PART bytes in hex. Cheap
-- for a picture of several megabytes, and the same picture always gets
-- the same key. `data` is a string, or a byte pointer with its `size`.
function BookPictures.key(data, size)
    size = size or #data
    local p = ffi.cast("const uint8_t *", data)
    local part = BookPictures.KEY_PART
    local h = bit.tobit(2166136261)
    if size <= 2 * part then
        h = fnv(p, 0, size, h)
    else
        h = fnv(p, 0, part, h)
        h = fnv(p, size - part, size, h)
    end
    return string.format("img:%d:%s", size, bit.tohex(h))
end

-- What a card made of a picture keeps to find it again (cards.lua): the
-- key in a reflowable book, the page and rect in a PDF; nil when the
-- picture has neither (its bytes could not be read).
function BookPictures.identity(pic)
    if pic.key then
        return { key = pic.key }
    end
    if pic.page and pic.rect then
        return { page = pic.page, rect = { pic.rect[1], pic.rect[2], pic.rect[3], pic.rect[4] } }
    end
    return nil
end

return BookPictures
