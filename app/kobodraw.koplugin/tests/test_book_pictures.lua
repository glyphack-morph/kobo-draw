local T = require("helper")
local BookPictures = require("kobodraw.book_pictures")
local ffi = require("ffi")

-- A US letter page with lists of rects { x0, y0, x1, y1 }.
local function page(o)
    local function flat(rects)
        local out = {}
        for _, r in ipairs(rects or {}) do
            for i = 1, 4 do
                out[#out + 1] = r[i]
            end
        end
        return out
    end
    return {
        x0 = o.x0 or 0, y0 = o.y0 or 0, x1 = o.x1 or 612, y1 = o.y1 or 792,
        images = flat(o.images), vectors = flat(o.vectors), lines = flat(o.lines),
    }
end

-- Body text: lines of 12 units every 16, from y to y + 16 * n.
local function body(y, n, x0, x1)
    local out = {}
    for i = 0, n - 1 do
        out[#out + 1] = { x0 or 72, y + 16 * i, x1 or 540, y + 16 * i + 12 }
    end
    return out
end

local function append(a, b)
    for _, v in ipairs(b) do
        a[#a + 1] = v
    end
    return a
end

T.case("a press inside an image finds it, with the caption that touches it", function()
    local p = page{
        images = { { 100, 100, 300, 250 } },
        lines = append({ { 120, 251, 280, 263 } }, body(300, 5)),
    }
    T.same(BookPictures.region(p, 150, 150), { 94, 94, 306, 269 })
    -- A press on the caption is a press on text.
    T.eq(BookPictures.region(p, 200, 255), nil)
    -- Nor does the body text far below join.
    T.eq(BookPictures.region(page{ images = { { 100, 100, 300, 250 } }, lines = body(300, 5) }, 150, 150)[4], 256)
end)

T.case("a drawn figure grows to its axes and the labels touching them", function()
    local p = page{
        vectors = {
            { 110, 420, 290, 540 }, -- the curve
            { 100, 400, 102, 550 }, -- y axis
            { 100, 548, 300, 550 }, -- x axis
            { 200, 545, 201, 552 }, -- a tick
        },
        lines = append({
            { 90, 552, 110, 562 },  -- "0" under the axes
            { 295, 551, 310, 561 }, -- "x" at the end of the x axis
            { 320, 540, 340, 550 }, -- a label too far away
        }, body(600, 4)),
    }
    T.same(BookPictures.region(p, 200, 480), { 84, 394, 316, 568 })
    -- Within 6 units of a line of the drawing counts too.
    T.same(BookPictures.region(p, 97, 450), { 84, 394, 316, 568 })
    -- Empty paper finds nothing.
    T.eq(BookPictures.region(p, 450, 300), nil)
end)

T.case("parts listed in any order join in a few passes", function()
    -- A chain of strokes, each touching the next, listed backwards.
    local vectors = {}
    for i = 10, 1, -1 do
        vectors[#vectors + 1] = { 100 + 20 * (i - 1), 300, 100 + 20 * i, 330 }
    end
    local r = BookPictures.region(page{ vectors = vectors }, 105, 310)
    T.same(r, { 94, 294, 306, 336 })
end)

T.case("a boxed example takes the text inside the box", function()
    local inside = body(110, 6, 60, 540)
    local p = page{
        vectors = { { 50, 100, 550, 300 } },
        lines = append(append(inside, body(310, 3)), body(40, 3)),
    }
    -- Empty space in the box.
    T.same(BookPictures.region(p, 300, 250), { 44, 94, 556, 306 })
    -- On a line in the box: text, so text selection goes on.
    T.eq(BookPictures.region(p, 300, 115), nil)
end)

T.case("a press on text finds nothing, even next to a drawing", function()
    local p = page{
        vectors = { { 100, 200, 300, 260 } },
        lines = { { 100, 262, 500, 274 } },
    }
    T.eq(BookPictures.region(p, 400, 268), nil)
    T.eq(BookPictures.region(p, 150, 263), nil)
end)

T.case("underlines, rules and lone fraction bars are no pictures, a fraction is", function()
    -- An underline under its text line: too low together.
    local p = page{ vectors = { { 100, 130, 200, 131 } }, lines = append({ { 100, 118, 200, 129 } }, body(300, 3)) }
    T.eq(BookPictures.region(p, 150, 131), nil)
    -- A rule across the page.
    T.eq(BookPictures.region(page{ vectors = { { 72, 400, 540, 401 } } }, 300, 401), nil)
    -- A short vertical stroke: too narrow.
    T.eq(BookPictures.region(page{ vectors = { { 300, 100, 302, 200 } } }, 301, 150), nil)
    -- A fraction: numerator, bar and denominator.
    local f = page{
        vectors = { { 140, 394, 190, 395 } },
        lines = { { 150, 380, 180, 392 }, { 150, 397, 180, 409 } },
    }
    T.same(BookPictures.region(f, 145, 395), { 134, 374, 196, 415 })
    -- A display fraction: the "F =" a few points left of the bar joins.
    f.lines[#f.lines + 1], f.lines[#f.lines + 2], f.lines[#f.lines + 3], f.lines[#f.lines + 4] = 105, 388, 137, 400
    T.same(BookPictures.region(f, 145, 395), { 99, 374, 196, 415 })
end)

-- True when rect r holds all of rect l.
local function covers(r, l)
    return r[1] <= l[1] and r[2] <= l[2] and r[3] >= l[3] and r[4] >= l[4]
end

T.case("a fraction bar in a paragraph does not take the lines around it", function()
    -- Ten lines of body text that touch each other, as MuPDF's lines do.
    local lines = {}
    for k = 1, 10 do
        lines[k] = { 72, 100 + 16 * (k - 1), 540, 116 + 16 * (k - 1) }
    end
    local function check(bar, x, y)
        local r = BookPictures.region(page{ vectors = { bar }, lines = lines }, x, y)
        if r then
            for _, k in ipairs({ 1, 2, 3, 7, 8, 9, 10 }) do
                T.falsy(covers(r, lines[k]), "line " .. k .. " is no part of it")
            end
        end
        return r
    end
    -- An inline bar at the end of line 5, pressed in the margin next to
    -- it: line 5 joins, and with it the bar is too low for a picture.
    T.eq(check({ 500, 171, 540, 172 }, 545, 171), nil)
    -- A bar on the bottom edge of line 5 touches line 6 as well: the two
    -- lines it touches, no more.
    T.same(check({ 500, 179, 540, 180 }, 545, 180), { 66, 158, 546, 202 })
end)

T.case("of a caption only the line next to the picture joins", function()
    -- Two caption lines touching each other, the first 3 points under the
    -- picture.
    local p = page{
        images = { { 100, 100, 300, 250 } },
        lines = { { 110, 253, 290, 265 }, { 110, 265, 290, 277 } },
    }
    T.same(BookPictures.region(p, 200, 200), { 94, 94, 306, 271 })
end)

T.case("backgrounds and scanned pages are never the picture", function()
    -- A scanned page: one image over the whole page, with OCR text.
    local scan = page{ images = { { 0, 0, 612, 792 } }, lines = body(100, 10) }
    T.eq(BookPictures.region(scan, 300, 500), nil)
    -- A filled background behind a figure: the figure alone.
    local p = page{ vectors = { { 0, 0, 612, 792 }, { 200, 200, 400, 300 } }, lines = body(400, 3) }
    T.same(BookPictures.region(p, 300, 250), { 194, 194, 406, 306 })
    T.eq(BookPictures.region(p, 500, 100), nil)
    -- A picture that grows past 85 percent of the page is refused.
    local big = page{ vectors = { { 10, 10, 600, 400 }, { 10, 395, 600, 780 } } }
    T.eq(BookPictures.region(big, 300, 200), nil)
end)

T.case("a press on text over an image is text: a scan with margins, a label on a figure", function()
    -- A scan placed with margins: its image covers 83 percent of the page,
    -- under the OCR text.
    local scan = page{ images = { { 30, 30, 582, 762 } }, lines = body(60, 40, 60, 552) }
    T.eq(BookPictures.region(scan, 300, 65), nil)
    T.eq(BookPictures.region(scan, 300, 60 + 16 * 20 + 6), nil)
    -- A label written over a figure: the label is text, the rest of the
    -- figure is the picture, label included.
    local fig = page{ images = { { 100, 100, 300, 250 } }, lines = { { 150, 150, 200, 162 } } }
    T.eq(BookPictures.region(fig, 160, 155), nil)
    T.same(BookPictures.region(fig, 120, 200), { 94, 94, 306, 256 })
end)

T.case("the margin stops at the page box", function()
    T.same(BookPictures.region(page{ images = { { 0, 0, 200, 100 } } }, 50, 50), { 0, 0, 206, 106 })
    T.same(BookPictures.region(page{ images = { { 500, 700, 612, 792 } } }, 550, 750), { 494, 694, 612, 792 })
    -- A page box that does not start at 0.
    local p = page{ x0 = 20, y0 = 30, x1 = 632, y1 = 822, images = { { 22, 32, 200, 100 } } }
    T.same(BookPictures.region(p, 50, 50), { 20, 30, 206, 106 })
end)

T.case("the key is FNV-1a 32 of the ends of the bytes, with the size", function()
    T.eq(BookPictures.key(""), "img:0:811c9dc5")
    T.eq(BookPictures.key("a"), "img:1:e40c292c")
    T.eq(BookPictures.key("foobar"), "img:6:bf9cf968")
    -- A pointer with a size gives the same key as the string.
    local s = "foobar"
    T.eq(BookPictures.key(ffi.cast("const uint8_t *", s), #s), "img:6:bf9cf968")
end)

T.case("a large picture is keyed by its first and last 16 KiB", function()
    local part = BookPictures.KEY_PART
    local head, middle, tail = string.rep("h", part), string.rep("m", 1000), string.rep("t", part)
    local key = BookPictures.key(head .. middle .. tail)
    T.truthy(key:match("^img:" .. (2 * part + 1000) .. ":%x%x%x%x%x%x%x%x$"), key)
    -- The middle is not read.
    T.eq(BookPictures.key(head .. string.rep("M", 1000) .. tail), key)
    -- The ends and the size are.
    T.truthy(BookPictures.key(head .. middle .. tail:sub(2) .. "u") ~= key)
    T.truthy(BookPictures.key("H" .. head:sub(2) .. middle .. tail) ~= key)
    T.truthy(BookPictures.key(head .. middle .. "m" .. tail) ~= key)
    -- Up to twice the part, every byte counts.
    local small = string.rep("x", 2 * part)
    T.truthy(BookPictures.key(small) ~= BookPictures.key(small:sub(1, part) .. "y" .. small:sub(part + 2)))
end)

T.case("a picture's identity is its key, or its page and rect", function()
    T.same(BookPictures.identity({ key = "img:1:e40c292c", x = 5, y = 6 }), { key = "img:1:e40c292c" })
    local rect = { 1, 2, 3, 4 }
    local id = BookPictures.identity({ page = 7, rect = rect, x = 2, y = 3 })
    T.same(id, { page = 7, rect = { 1, 2, 3, 4 } })
    T.truthy(id.rect ~= rect, "a copy of the rect")
    T.eq(BookPictures.identity({ x = 1, y = 2 }), nil)
end)
