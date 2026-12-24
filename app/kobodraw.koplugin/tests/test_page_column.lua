-- The column of pages (page_column.lua): where each page lies, which page
-- a point belongs to, which pages meet a rect, and the views of a page's
-- note.
local T = require("helper")
local Column = require("kobodraw.page_column")
local Geometry = require("kobodraw.geometry")

-- Pages 600 wide; page 5 lies on its side (wider than tall), page 7 is
-- long. asked counts the sizes asked for.
local function column(first, asked)
    return Column.new{ first = first, of = 9, w = 600, gap = 20, height = function(n)
        asked[#asked + 1] = n
        if n == 5 then
            return 400
        elseif n == 7 then
            return 1600
        end
        return 840
    end }
end

T.case("the page opened on is at 0; pages below and above it stack with the gap, sizes as they come", function()
    local asked = {}
    local c = column(4, asked)
    T.eq(c:top(4), 0)
    T.eq(#asked, 0, "nothing asked for the first page's top")
    T.eq(c:top(5), 860)
    T.eq(c:top(6), 860 + 400 + 20)
    T.eq(c:top(8), 1280 + 840 + 20 + 1600 + 20)
    T.eq(c:top(3), -20 - 840)
    T.eq(c:top(1), -3 * 860)
    -- No page overlaps the next.
    for n = 1, 8 do
        T.truthy(c:top(n) + c:height(n) < c:top(n + 1), "page " .. n .. " ends above page " .. (n + 1))
        T.near(c:top(n + 1) - (c:top(n) + c:height(n)), 20, 1e-9)
    end
end)

T.case("only the sizes of the pages between the first and the one asked for are asked, each once", function()
    local asked = {}
    local c = column(4, asked)
    c:top(6)
    T.same(asked, { 4, 5 })
    c:top(6)
    c:top(2)
    T.same(asked, { 4, 5, 3, 2 })
end)

T.case("a point belongs to the page whose band holds it", function()
    local c = column(4, {})
    T.eq(c:page_at(0), 4)
    T.eq(c:page_at(849), 4, "half the gap below the page")
    T.eq(c:page_at(850), 5, "the other half")
    T.eq(c:page_at(-10), 4)
    T.eq(c:page_at(-11), 3)
    T.eq(c:page_at(1000, 9), 5, "from another page")
    T.eq(c:page_at(-1e9), 1, "above the first page")
    T.eq(c:page_at(1e9), 9, "below the last")
    local y1, y2 = c:band(5)
    T.same({ y1, y2 }, { 850, 1270 })
end)

T.case("the pages meeting a rect, top to bottom", function()
    local c = column(4, {})
    T.same(c:pages_in(100, 200), { 4 })
    T.same(c:pages_in(800, 900), { 4, 5 })
    T.same(c:pages_in(-850, 1300), { 3, 4, 5, 6 })
    T.same(c:pages_in(1e8, 1e8 + 10), { 9 })
    T.same(c:pages_in(10, 10), {})
end)

T.case("a page's note view and the column view are each other's inverse", function()
    local c = column(4, {})
    local cv = Geometry.Viewport.new(-100, 900, 0.5)
    -- A note whose page is 1200 units wide: half a column unit each.
    local k = 600 / 1200
    local v = Column.note_view(cv, c:top(5), k)
    -- The note's point (240, 100) is column point (120, 860 + 50).
    local nx, ny = v:to_screen(240, 100)
    local cx, cy = cv:to_screen(120, 910)
    T.near(nx, cx, 1e-9)
    T.near(ny, cy, 1e-9)
    local back = Column.column_view(v, c:top(5), k)
    T.near(back.x, cv.x, 1e-9)
    T.near(back.y, cv.y, 1e-9)
    T.near(back.scale, cv.scale, 1e-12)
end)

T.case("a page's screen rect", function()
    local c = column(4, {})
    local cv = Geometry.Viewport.new(-100, 800, 0.5)
    T.same({ c:screen_rect(5, cv) }, { 50, 30, 300, 200 })
end)

T.case("the free sheet lies above page 1; its band needs no height until a place above page 1 does", function()
    local asked = {}
    local c = Column.new{ first = 3, of = 9, w = 600, gap = 20, sheet = true, height = function(n)
        asked[#asked + 1] = n
        return n == 0 and 300 or 840
    end }
    local y1, y2 = c:band(0)
    T.eq(y1, -math.huge)
    T.eq(y2, c:top(1) - 10)
    for _, n in ipairs(asked) do
        T.truthy(n ~= 0, "the sheet's height is not read")
    end
    T.eq(c:page_at(c:top(1) - 11), 0)
    T.eq(c:top(0), c:top(1) - 20 - 300)
    -- Anchored on the sheet, page 1 lies below it; the pages between are
    -- not measured again.
    local n = #asked
    c:anchor(0)
    T.eq(c:top(0), 0)
    T.eq(c:top(1), 320)
    T.eq(#asked, n)
end)

T.case("the sheet shows an empty note a screen above y 0, else its content with a margin", function()
    T.same({ Column.sheet_span(nil, 800, 20) }, { -800, 0 })
    T.same({ Column.sheet_span({ 0, 100, 400, 300 }, 800, 20) }, { -480, 320 })
    T.same({ Column.sheet_span({ 0, -2000, 400, -1500 }, 800, 20) }, { -2020, 0 })
end)

T.case("ink touches a box with a part of its line, not with the box around it", function()
    local function line(...)
        local p = { ... }
        local el = { type = "freedraw", x = p[1], y = p[2], points = {} }
        local box = { p[1], p[2], p[1], p[2] }
        for i = 1, #p, 2 do
            el.points[#el.points + 1] = { p[i] - p[1], p[i + 1] - p[2] }
            box = { math.min(box[1], p[i]), math.min(box[2], p[i + 1]), math.max(box[3], p[i]), math.max(box[4], p[i + 1]) }
        end
        return Column.touches(el, box, 0, 0, 100, 200)
    end
    T.truthy(line(50, 50), "a dot")
    T.truthy(line(-50, 100, 150, 100), "through it, both ends outside")
    T.falsy(line(90, -30, 130, 60), "past the corner")
    T.falsy(line(120, 50, 300, 90), "beside it")
    T.truthy(line(150, 50, 150, 210, 90, 190), "with its last part")
    T.truthy(Column.touches({ type = "text", x = 90, y = 190 }, { 90, 190, 150, 240 }, 0, 0, 100, 200), "a text with its box")
end)
