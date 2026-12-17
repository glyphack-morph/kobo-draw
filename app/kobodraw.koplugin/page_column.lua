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

A page note keeps its own units (its page at 0..page.w, 0..page.h): k =
w / page.w column units per note unit. note_view and column_view turn a
viewport of the column into the viewport of a page's note and back.
]]

local Geometry = require("kobodraw.geometry")

local floor = math.floor

local Column = {}
Column.__index = Column

-- The gap between two pages, as a share of the page width.
Column.GAP_SHARE = 1 / 32

-- opts: first (the page at y 0), of (the page count), w (the page width
-- in column units), height(n) (page n's height in column units), gap
-- (default w * GAP_SHARE).
function Column.new(opts)
    return setmetatable({
        first = opts.first, of = opts.of, w = opts.w,
        gap = opts.gap or opts.w * Column.GAP_SHARE,
        height_of = opts.height,
        heights = {}, tops = { [opts.first] = 0 },
        low = opts.first, high = opts.first,
    }, Column)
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

-- The band of page n: from y1 up to (not including) y2.
function Column:band(n)
    local top, half = self:top(n), self.gap / 2
    local y1 = n == 1 and -math.huge or top - half
    local y2 = n == self.of and math.huge or top + self:height(n) + half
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
