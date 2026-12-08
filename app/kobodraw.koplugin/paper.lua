--[[
Page patterns drawn under the ink: none, lined, grid or dotted.

The pattern belongs to the note. It is kept in the note's appState under
Paper.KEY, which the tablet's own file keeps; the hub does not keep
unknown appState fields, so the pattern stays on the tablet. It is never
an element and never exported as one.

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
]]

local floor, ceil = math.floor, math.ceil

local Paper = {}
Paper.__index = Paper

-- The appState field that holds a note's pattern.
Paper.KEY = "kobodrawPaper"
Paper.KINDS = { "none", "lined", "grid", "dotted" }
Paper.NAMES = { "None", "Lined", "Grid", "Dots" }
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
    local spacing = Paper.SPACING[kind]
    return spacing ~= nil and spacing * scale >= Paper.MIN_GAP
end

-- A painter of a note's pattern for the renderer. `renderer` gives the
-- colours and paints through its fill, which clips to the rect it draws.
function Paper.new(renderer, kind)
    return setmetatable({ renderer = renderer, kind = VALID[kind] and kind or "none", xs = {}, ys = {} },
        Paper)
end

-- Paints the pattern into the screen rect (x, y, w, h) of bb for a view.
function Paper:draw(bb, view, x, y, w, h)
    local kind, scale = self.kind, view.scale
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
