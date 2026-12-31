--[[
Page patterns drawn under the ink: none, lined, grid, dotted or
millimetre paper.

The pattern belongs to the note. It is kept in the note's appState under
Paper.KEY, which the tablet's own file keeps; the hub does not keep
unknown appState fields, so the pattern stays on the tablet. It is never
an element and never exported as one.

A book's canvas has one pattern instead, kept with the book (Pages:paper in
page_notes.lua), so it does not change from page to page.

The pattern is fixed to the canvas: it pans and zooms with the ink. Its
spacing is in canvas units, which are screen pixels at zoom 1, so on the
300 ppi screen lines lie about 8 mm apart and grid lines and dots about
5 mm. Lines are LINE pixels thick and dots DOT pixels square at every zoom.
When zoomed out so far that marks would lie closer than MIN_GAP pixels the
pattern is left out.

The renderer calls draw(bb, view, x, y, w, h) right after it cleared that
rect and set it as its clip rect, so only marks in the rect are painted,
each line one filled rect and each dot one small rect. The mark positions
are pure; only draw paints.

Millimetre paper ("mm") has a line every millimetre and stronger ones
every 5 and every 10 mm. Its lines are one pixel thick and made of black
pixels only: the weakest has one black pixel in every four, the next one
in every two and the strongest is solid. Black and white is all the fast
screen updates know, so this pattern looks the same while ink is written
over it and is also drawn in the rough frames of a drag (plain()). The
dots of a line are counted from the canvas, not from the screen, so a
picture moved by whole pixels and the strips rendered next to it fit.
Zoomed out, the lines that would lie closer than MM_MIN_GAP pixels are
left out and the remaining ones take the weaker looks.
]]

local floor, ceil = math.floor, math.ceil

local Paper = {}
Paper.__index = Paper

-- The appState field that holds a note's pattern.
Paper.KEY = "kobodrawPaper"
Paper.KINDS = { "none", "lined", "grid", "dotted", "mm" }
Paper.NAMES = { "None", "Lined", "Grid", "Dots", "mm" }
-- The kind the side bar's Page button gives a note that has `kind`: plain,
-- lined, millimetre and plain again. The other kinds, which only the Style
-- panel offers, go back to plain.
Paper.NEXT = { none = "lined", lined = "mm", mm = "none", grid = "none", dotted = "none" }
-- Distance between marks in canvas units: 94 is 8 mm and 59 is 5 mm at
-- 300 ppi and zoom 1.
Paper.SPACING = { lined = 94, grid = 59, dotted = 59 }
-- Thickness of a line and side of a dot, in screen pixels.
Paper.LINE = 2
Paper.DOT = 4
-- Closest the marks may lie on screen before the pattern is left out.
Paper.MIN_GAP = 28
-- Light grey that the panel still shows after a clean refresh; dots are a
-- little darker since they cover less.
Paper.LINE_COLOR = "#b4b4b4"
Paper.DOT_COLOR = "#8c8c8c"

-- Millimetre paper. Canvas units in a millimetre at 300 ppi and zoom 1.
Paper.MM = 300 / 25.4
-- Millimetres between the lines of each level, from the finest up. Each
-- must divide the next.
Paper.MM_STEPS = { 1, 5, 10 }
-- Looks from the weakest up: a line has one black pixel in every this
-- many. The finest level on screen takes the first. 4 and 2 share no
-- factor with the 3 pixel period of the colour filter of a Kaleido panel,
-- so the dots do not all land on one filter colour.
Paper.MM_PERIODS = { 4, 2, 1 }
-- Closest the lines of a level may lie on screen before it is left out.
Paper.MM_MIN_GAP = 8
Paper.MM_COLOR = "#000000"

local VALID = {}
for __, kind in ipairs(Paper.KINDS) do
    VALID[kind] = true
end

-- True for a pattern kind this module knows.
function Paper.valid(kind)
    return VALID[kind] == true
end

-- The pattern of a note: "none" unless its appState holds a known kind.
function Paper.of(note)
    local kind = note.app_state and note.app_state[Paper.KEY]
    return VALID[kind] and kind or "none"
end

-- Gives a note a pattern. "none" removes the field. Returns true when the
-- note changed.
function Paper.set(note, kind)
    if not VALID[kind] or Paper.of(note) == kind then
        return false
    end
    note.app_state[Paper.KEY] = kind ~= "none" and kind or nil
    return true
end

-- The kind the Page button moves a note with `kind` to.
function Paper.next(kind)
    return Paper.NEXT[kind] or "none"
end

-- The finest level of millimetre paper that shows at a zoom, as an index
-- into MM_STEPS, or nil when even the coarsest lines would lie too close.
function Paper.mm_level(scale)
    local steps = Paper.MM_STEPS
    for i = 1, #steps do
        if steps[i] * Paper.MM * scale >= Paper.MM_MIN_GAP then
            return i
        end
    end
    return nil
end

-- The look of the millimetre line at `mm` millimetres from the canvas
-- origin while `first` is the finest level on screen: its period (see
-- MM_PERIODS). `mm` must be a multiple of that level's step.
function Paper.mm_period(mm, first)
    local steps = Paper.MM_STEPS
    local level = first
    for i = #steps, first + 1, -1 do
        if mm % steps[i] == 0 then
            level = i
            break
        end
    end
    return Paper.MM_PERIODS[level - first + 1]
end

-- Screen positions, as the first pixel of each mark, of the marks that
-- meet the screen span [from, to) along one axis. Marks lie at every
-- multiple of `spacing` canvas units; `origin` is the canvas position at
-- screen 0 and `scale` the zoom. `thick` is the mark's size in pixels.
-- Results go into `out` (a new list when nil), which is returned with the
-- count.
function Paper.marks(origin, scale, spacing, from, to, thick, out)
    out = out or {}
    local half = floor(thick / 2)
    local first = ceil(((from - thick) / scale + origin) / spacing)
    local last = floor(((to + thick) / scale + origin) / spacing)
    local n = 0
    for k = first, last do
        local p = floor((k * spacing - origin) * scale + 0.5) - half
        if p < to and p + thick > from then
            n = n + 1
            out[n] = p
        end
    end
    for i = n + 1, #out do
        out[i] = nil
    end
    return out, n
end

-- True when the pattern of a kind shows at a zoom: there is one, and its
-- marks lie at least MIN_GAP pixels apart.
function Paper.shows(kind, scale)
    if kind == "mm" then
        return Paper.mm_level(scale) ~= nil
    end
    local spacing = Paper.SPACING[kind]
    return spacing ~= nil and spacing * scale >= Paper.MIN_GAP
end

-- A painter of a note's pattern for the renderer. `renderer` gives the
-- colours and paints through its fill, which clips to the rect it draws.
function Paper.new(renderer, kind)
    return setmetatable({ renderer = renderer, kind = VALID[kind] and kind or "none", xs = {}, ys = {} },
        Paper)
end

-- True when the pattern is made of black pixels only, so that it can be
-- in the rough frames of a drag.
function Paper:plain()
    return self.kind == "mm"
end

-- Paints the millimetre lines that cross the screen span [from, to) of one
-- axis. `origin` is the canvas position at screen 0 on that axis. Each
-- line starts at `start` on the other axis and is `len` pixels long; it
-- runs down when `down` is true. `phase` keeps its dots in place on the
-- canvas.
local function mm_lines(r, bb, first, origin, scale, from, to, start, len, down, phase)
    local step = Paper.MM_STEPS[first]
    local unit = Paper.MM * step
    local color = r:color(Paper.MM_COLOR)
    for k = ceil(((from - 1) / scale + origin) / unit), floor(((to + 1) / scale + origin) / unit) do
        local p = floor((k * unit - origin) * scale + 0.5)
        if p >= from and p < to then
            local period = Paper.mm_period(k * step, first)
            if down then
                r:dots(bb, p, start, len, true, period, phase, color)
            else
                r:dots(bb, start, p, len, false, period, phase, color)
            end
        end
    end
end

-- Paints millimetre paper into the screen rect (x, y, w, h).
function Paper:draw_mm(bb, view, x, y, w, h)
    local scale = view.scale
    local first = Paper.mm_level(scale)
    if not first then
        return
    end
    local r = self.renderer
    -- Dots lie where the canvas pixel under them is a multiple of the
    -- period, so they move with the page.
    local px, py = floor(view.x * scale + 0.5), floor(view.y * scale + 0.5)
    mm_lines(r, bb, first, view.y, scale, y, y + h, x, w, false, px)
    mm_lines(r, bb, first, view.x, scale, x, x + w, y, h, true, py)
end

-- Paints the pattern into the screen rect (x, y, w, h) of bb for a view.
function Paper:draw(bb, view, x, y, w, h)
    local kind, scale = self.kind, view.scale
    if kind == "mm" then
        return self:draw_mm(bb, view, x, y, w, h)
    end
    if not Paper.shows(kind, scale) then
        return
    end
    local r = self.renderer
    local spacing = Paper.SPACING[kind]
    if kind == "dotted" then
        local d = Paper.DOT
        local xs, nx = Paper.marks(view.x, scale, spacing, x, x + w, d, self.xs)
        local ys, ny = Paper.marks(view.y, scale, spacing, y, y + h, d, self.ys)
        local color = r:color(Paper.DOT_COLOR)
        for j = 1, ny do
            local py = ys[j]
            for i = 1, nx do
                r:fill(bb, xs[i], py, d, d, color)
            end
        end
        return
    end
    local t = Paper.LINE
    local color = r:color(Paper.LINE_COLOR)
    local ys, ny = Paper.marks(view.y, scale, spacing, y, y + h, t, self.ys)
    for j = 1, ny do
        r:fill(bb, x, ys[j], w, t, color)
    end
    if kind == "grid" then
        local xs, nx = Paper.marks(view.x, scale, spacing, x, x + w, t, self.xs)
        for i = 1, nx do
            r:fill(bb, xs[i], y, t, h, color)
        end
    end
end

return Paper
