local T = require("helper")
local G = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Paper = require("kobodraw.paper")

-- A renderer stand-in that records every fill as { x, y, w, h, color }.
local function recorder()
    local r = { fills = {} }
    function r:color(hex) return hex end
    function r:fill(__, x, y, w, h, color)
        self.fills[#self.fills + 1] = { x, y, w, h, color }
    end
    return r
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
