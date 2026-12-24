--[[
Where the pages of a book lie when the page canvas shows them all in one
column (canvas_pages.lua): pure, so it is tested without KOReader.

Column units are the units of the page the canvas opened on: every page
is `w` wide, as tall as its own shape makes it (height(n), from the
document), left edge at x 0, with `gap` between one page and the next.
The page the canvas opened on (`first`) has its top at y 0; later pages
lie below it, earlier ones above. A page's place is worked out the first
time it is asked for, outward from the pages already placed, so only the
sizes of the pages between `first` and the one asked for are ever
needed, never those of the whole book. Nothing of the column is stored.

A page's band reaches from half the gap above the page to half the gap
below it, without limit to the left and right; the first page's band also
reaches up without limit and the last page's down. A point belongs to the
page whose band holds it: a new element belongs to the page its first
point is on.

The column of a book canvas has the book's own note above page 1 as a
free sheet, number 0 here (`sheet` set): it lies like a page, a gap above
page 1, and its band reaches up without limit instead of page 1's. Its
height is asked for only once a place at or above the sheet is needed
(height(0), which the canvas works out by reading the note), never to
find a page's band, so a column far from page 1 never reads it.
sheet_span says how much of the note the sheet shows.

A page note keeps its own units (its page at 0..page.w, 0..page.h): k =
w / page.w column units per note unit. note_view and column_view turn a
viewport of the column into the viewport of a page's note and back.
]]

local Geometry = require("kobodraw.geometry")

local floor, max, min = math.floor, math.max, math.min

local Column = {}
Column.__index = Column

-- The gap between two pages, as a share of the page width.
Column.GAP_SHARE = 1 / 32

-- opts: first (the page at y 0), of (the page count), w (the page width
-- in column units), height(n) (page n's height in column units), gap
-- (default w * GAP_SHARE), sheet (the free sheet lies above page 1 as
-- number 0).
function Column.new(opts)
    return setmetatable({
        first = opts.first, of = opts.of, w = opts.w,
        gap = opts.gap or opts.w * Column.GAP_SHARE,
        height_of = opts.height,
        lowest = opts.sheet and 0 or 1,
        heights = {}, tops = { [opts.first] = 0 },
        low = opts.first, high = opts.first,
    }, Column)
end

-- Puts page n's top at y 0 and forgets where the others were: they are
-- placed again from n when asked for. The heights stay known. The
-- canvas does this when it jumps to a page far away (the free sheet and
-- back), so no page between the two is ever measured.
function Column:anchor(n)
    self.first, self.low, self.high = n, n, n
    self.tops = { [n] = 0 }
end

function Column:height(n)
    local h = self.heights[n]
    if not h then
        h = self.height_of(n)
        self.heights[n] = h
    end
    return h
end

-- The top of page n, placing the pages up to it first.
function Column:top(n)
    local tops = self.tops
    while n > self.high do
        local p = self.high
        tops[p + 1] = tops[p] + self:height(p) + self.gap
        self.high = p + 1
    end
    while n < self.low do
        local p = self.low
        tops[p - 1] = tops[p] - self.gap - self:height(p - 1)
        self.low = p - 1
    end
    return tops[n]
end

-- The band of page n: from y1 up to (not including) y2. Worked out from
-- the tops of n and n + 1 only, so the sheet's band needs page 1's top,
-- not the sheet's height (unless the column is anchored on the sheet).
function Column:band(n)
    local half = self.gap / 2
    local y1 = n == self.lowest and -math.huge or self:top(n) - half
    local y2 = n == self.of and math.huge or self:top(n + 1) - half
    return y1, y2
end

-- The page whose band holds y, starting the walk at page `from` (the
-- first page by default).
function Column:page_at(y, from)
    local n = from or self.first
    while true do
        local y1, y2 = self:band(n)
        if y < y1 then
            n = n - 1
        elseif y >= y2 then
            n = n + 1
        else
            return n
        end
    end
end

-- The pages whose band meets y1 <= y < y2, top to bottom.
function Column:pages_in(y1, y2, from)
    local out = {}
    if y2 <= y1 then
        return out
    end
    local n = self:page_at(y1, from)
    while n <= self.of do
        out[#out + 1] = n
        local __, b = self:band(n)
        if b >= y2 then
            break
        end
        n = n + 1
    end
    return out
end

-- The part of the book's own note the sheet shows, in note units: from
-- y `top` to y `bottom`, at least `screen` high. An empty note shows
-- from -screen to 0, where a new note of a book opens (the cards of
-- highlights grow downward from y 0); otherwise everything in it
-- (`box`, its content box) and `margin` around it.
function Column.sheet_span(box, screen, margin)
    if not box then
        return -screen, 0
    end
    local bottom = max(0, box[4] + margin)
    return min(box[2] - margin, bottom - screen), bottom
end

-- True when the element `el` with the box `box` (Note:bbox), in the units
-- of its note, reaches into x1..x2, y1..y2 there: a stroke, line or arrow
-- with a part of its line, any other element with its box. The hub's rule
-- too (Element.Touches in svg.go).
function Column.touches(el, box, x1, y1, x2, y2)
    if box[3] < x1 or box[1] > x2 or box[4] < y1 or box[2] > y2 then
        return false
    end
    local points = el.points
    if not points or not points[1] or (el.angle or 0) ~= 0 then
        return true
    end
    local last = points[1]
    for __, p in ipairs(points) do
        if Geometry.segment_in_box(el.x + last[1], el.y + last[2], el.x + p[1], el.y + p[2], x1, y1, x2, y2) then
            return true
        end
        last = p
    end
    return false
end

-- The viewport of a page's note for the column viewport cv: the note's
-- page lies at the page's top, k column units per note unit.
function Column.note_view(cv, top, k)
    return Geometry.Viewport.new(cv.x / k, (cv.y - top) / k, cv.scale * k)
end

-- The column viewport for the viewport v of a page's note.
function Column.column_view(v, top, k)
    return Geometry.Viewport.new(v.x * k, top + v.y * k, v.scale / k)
end

-- The screen rect of page n for the column viewport cv, in whole pixels.
function Column:screen_rect(n, cv)
    local s = cv.scale
    local x = floor((0 - cv.x) * s + 0.5)
    local y = floor((self:top(n) - cv.y) * s + 0.5)
    return x, y, floor((self.w - cv.x) * s + 0.5) - x, floor((self:top(n) + self:height(n) - cv.y) * s + 0.5) - y
end

return Column
