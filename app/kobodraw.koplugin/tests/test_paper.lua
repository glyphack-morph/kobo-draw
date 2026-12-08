local T = require("helper")
local G = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Paper = require("kobodraw.paper")

-- A renderer stand-in that records every fill as { x, y, w, h, color } and
-- every dotted line as { x, y, len, down, period, phase, color }.
local function recorder()
    local r = { fills = {}, lines = {} }
    function r:color(hex) return hex end
    function r:fill(__, x, y, w, h, color)
        self.fills[#self.fills + 1] = { x, y, w, h, color }
    end
    function r:dots(__, x, y, len, down, period, phase, color)
        self.lines[#self.lines + 1] = { x, y, len, down, period, phase, color }
    end
    return r
end

-- The recorded dotted lines going down (true) or right (false), as a map
-- from their screen position across to their period.
local function periods(r, down)
    local out = {}
    for __, l in ipairs(r.lines) do
        if l[4] == down then
            out[down and l[1] or l[2]] = l[5]
        end
    end
    return out
end

local function new_note()
    return Ink.new_note{ id = "20261109-143012-k7x2", name = "Test", created = 1762700000,
        updated = 1762700000 }
end

T.case("marks lie at every multiple of the spacing that meets the span", function()
    -- Spacing 50 at zoom 1 from canvas 0: marks at 0, 50, 100 ... centred
    -- on those pixels, 2 thick.
    local out, n = Paper.marks(0, 1, 50, 0, 160, 2)
    T.eq(n, 4)
    T.same(out, { -1, 49, 99, 149 })
    -- A mark that only reaches into the span by one pixel is kept; one
    -- that misses it is not.
    out, n = Paper.marks(0, 1, 50, 50, 99, 2)
    T.same(out, { 49 })
    T.eq(n, 1)
    out, n = Paper.marks(0, 1, 50, 51, 98, 2)
    T.same(out, {})
    T.eq(n, 0)
end)

T.case("marks follow the view: panned and zoomed", function()
    -- The view starts at canvas 30: the mark at canvas 50 shows at pixel 20.
    local out = Paper.marks(30, 1, 50, 0, 100, 2)
    T.same(out, { 19, 69 })
    -- At zoom 2 the same marks lie twice as far apart.
    out = Paper.marks(30, 2, 50, 0, 200, 2)
    T.same(out, { 39, 139 })
    -- A negative origin works as well.
    out = Paper.marks(-60, 1, 50, 0, 100, 4)
    T.same(out, { 8, 58 })
end)

T.case("a reused list is cut to the new count", function()
    local list = { 1, 2, 3, 4, 5, 6 }
    local out, n = Paper.marks(0, 1, 50, 0, 60, 2, list)
    T.eq(out, list)
    T.eq(n, 2)
    T.eq(#list, 2)
end)

T.case("lined paper paints one rect per line across the rect", function()
    local r = recorder()
    local p = Paper.new(r, "lined")
    p:draw(nil, G.Viewport.new(0, 0, 1), 100, 0, 300, 200)
    T.eq(#r.fills, 3)
    T.same(r.fills[1], { 100, -1, 300, 2, Paper.LINE_COLOR })
    T.same(r.fills[2], { 100, 93, 300, 2, Paper.LINE_COLOR })
    T.same(r.fills[3], { 100, 187, 300, 2, Paper.LINE_COLOR })
end)

T.case("a grid adds the vertical lines", function()
    local r = recorder()
    Paper.new(r, "grid"):draw(nil, G.Viewport.new(0, 0, 1), 0, 0, 120, 120)
    -- Lines at 0, 59 and 118 both ways.
    T.eq(#r.fills, 6)
    T.same(r.fills[4], { -1, 0, 2, 120, Paper.LINE_COLOR })
    T.same(r.fills[6], { 117, 0, 2, 120, Paper.LINE_COLOR })
end)

T.case("dots lie on the grid points inside the rect", function()
    local r = recorder()
    Paper.new(r, "dotted"):draw(nil, G.Viewport.new(0, 0, 1), 50, 50, 100, 30)
    -- Columns at 59 and 118, one row at 59.
    T.eq(#r.fills, 2)
    T.same(r.fills[1], { 57, 57, 4, 4, Paper.DOT_COLOR })
    T.same(r.fills[2], { 116, 57, 4, 4, Paper.DOT_COLOR })
end)

T.case("no pattern, or zoomed out too far, paints nothing", function()
    local r = recorder()
    Paper.new(r, "none"):draw(nil, G.Viewport.new(0, 0, 1), 0, 0, 500, 500)
    Paper.new(r, "grid"):draw(nil, G.Viewport.new(0, 0, 0.4), 0, 0, 500, 500)
    Paper.new(r, "lined"):draw(nil, G.Viewport.new(0, 0, 0.25), 0, 0, 500, 500)
    T.eq(#r.fills, 0)
    T.truthy(Paper.shows("lined", 0.3))
    T.truthy(Paper.shows("dotted", 0.5))
    T.falsy(Paper.shows("dotted", 0.45))
    T.falsy(Paper.shows("none", 1))
end)

T.case("the spacing gives about 8 mm lines and 5 mm grid at 300 ppi", function()
    local mm = 300 / 25.4
    T.near(Paper.SPACING.lined / mm, 8, 0.1)
    T.near(Paper.SPACING.grid / mm, 5, 0.1)
    T.near(Paper.SPACING.dotted / mm, 5, 0.1)
end)

T.case("the pattern is kept in the note's appState and survives the file", function()
    local note = new_note()
    T.eq(Paper.of(note), "none")
    T.truthy(Paper.set(note, "grid"))
    T.falsy(Paper.set(note, "grid"))
    T.falsy(Paper.set(note, "plaid"))
    T.eq(Paper.of(note), "grid")
    local doc = note:to_table()
    T.eq(doc.appState[Paper.KEY], "grid")
    local back = Ink.note_from_table(doc)
    T.eq(Paper.of(back), "grid")
    T.eq(#back.elements, 0)
    T.truthy(Paper.set(back, "none"))
    T.eq(back:to_table().appState[Paper.KEY], nil)
    back.app_state[Paper.KEY] = "plaid"
    T.eq(Paper.of(back), "none")
end)

T.case("millimetre paper has a line every mm, a stronger one every 5 and a solid one every 10", function()
    local r = recorder()
    local p = Paper.new(r, "mm")
    T.truthy(p:plain())
    T.falsy(Paper.new(r, "lined"):plain() or Paper.new(r, "grid"):plain() or Paper.new(r, "none"):plain())
    p:draw(nil, G.Viewport.new(0, 0, 1), 0, 0, 131, 60)
    T.eq(#r.fills, 0, "only black pixels, no grey rects")
    local across, down = periods(r, false), periods(r, true)
    -- 1 mm is 11.81 pixels: lines at 0, 12, 24, 35, 47, 59 ... 118.
    T.eq(across[0], 1)
    T.eq(across[12], 4)
    T.eq(across[24], 4)
    T.eq(across[47], 4)
    T.eq(across[59], 2)
    T.eq(across[11], nil)
    T.eq(down[0], 1)
    T.eq(down[59], 2)
    T.eq(down[118], 1)
    T.eq(down[106], 4)
    local n = 0
    for __ in pairs(down) do n = n + 1 end
    T.eq(n, 12, "0 to 11 mm lie in 131 pixels: 11 mm is pixel 130")
    for __, l in ipairs(r.lines) do
        T.eq(l[7], "#000000")
        T.same({ l[4] and l[2] or l[1], l[3] }, { 0, l[4] and 60 or 131 }, "a line spans the rect")
    end
end)

T.case("millimetre lines are an exact millimetre apart at 300 ppi", function()
    T.near(Paper.MM * 25.4, 300, 1e-9)
    local r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(0, 0, 1), 0, 1000, 10, 300)
    -- 100 mm from the origin is pixel 1181.1.
    T.eq(periods(r, false)[1181], 1)
    T.eq(periods(r, false)[1240], 2)
end)

T.case("zoomed out, millimetre paper drops its finest lines and the rest take the weaker looks", function()
    T.eq(Paper.mm_level(1), 1)
    T.eq(Paper.mm_level(0.68), 1)
    T.eq(Paper.mm_level(0.67), 2)
    T.eq(Paper.mm_level(0.14), 2)
    T.eq(Paper.mm_level(0.13), 3)
    T.eq(Paper.mm_level(0.068), 3)
    T.eq(Paper.mm_level(0.067), nil)
    T.truthy(Paper.shows("mm", 0.1))
    T.falsy(Paper.shows("mm", 0.05))
    local r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(0, 0, 0.5), 0, 0, 70, 10)
    -- 5 mm is 29.5 pixels at zoom 0.5: lines at 0, 30 and 59, no mm lines.
    T.same(periods(r, true), { [0] = 2, [30] = 4, [59] = 2 })
    r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(0, 0, 0.1), 0, 0, 30, 10)
    T.same(periods(r, true), { [0] = 4, [12] = 4, [24] = 4 })
    r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(0, 0, 0.05), 0, 0, 500, 500)
    T.eq(#r.lines, 0)
    r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(0, 0, 3), 0, 0, 80, 10)
    T.same(periods(r, true), { [0] = 1, [35] = 4, [71] = 4 })
end)

T.case("millimetre paper moves with the page: lines and their dots are counted from the canvas", function()
    local r = recorder()
    -- The view starts 100 canvas pixels right and 7 down of the origin.
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(100, 7, 1), 10, 0, 40, 30)
    -- 9 mm is canvas 106.3, so screen 6: left of the rect. 10 mm is 118.1.
    local down = periods(r, true)
    T.eq(down[6], nil)
    T.eq(down[18], 1)
    T.eq(down[30], 4)
    for __, l in ipairs(r.lines) do
        T.eq(l[6], l[4] and 7 or 100, "phase is the canvas pixel at screen 0")
    end
    -- Negative canvas positions count the same way.
    r = recorder()
    Paper.new(r, "mm"):draw(nil, G.Viewport.new(-130, 0, 1), 0, 0, 40, 5)
    down = periods(r, true)
    T.eq(down[12], 1, "-10 mm")
    T.eq(down[0], 4, "-11 mm")
    T.eq(down[24], 4, "-9 mm")
end)

T.case("the Page button goes from plain to lined to millimetre and back", function()
    T.eq(Paper.next("none"), "lined")
    T.eq(Paper.next("lined"), "mm")
    T.eq(Paper.next("mm"), "none")
    T.eq(Paper.next("grid"), "none")
    T.eq(Paper.next("dotted"), "none")
    T.eq(Paper.next("nonsense"), "none")
    for __, kind in ipairs(Paper.KINDS) do
        T.truthy(Paper.valid(Paper.next(kind)), kind)
    end
    local note = new_note()
    T.truthy(Paper.set(note, "mm"))
    T.eq(Paper.of(note), "mm")
    T.eq(#Paper.KINDS, #Paper.NAMES)
end)
