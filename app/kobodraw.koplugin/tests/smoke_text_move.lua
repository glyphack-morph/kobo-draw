--[[
Smoke test of moving and resizing a selection that holds a large text
(Selection.TEXT_BARS): every frame of the drag shows the text as black
bars, one per line, at the place it is dragged to, draws no letter and
leaves nothing of the text where it was; when the pen lifts the real text
shows at the new place, drawn once, the screen equals a full render, only
the place of the stored element changed, and undo brings it back. A
small text keeps showing its letters while it moves. Run on its own:

  luajit tests/smoke_text_move.lua

run.lua starts it in a process of its own.
]]

local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = io.popen("pwd"):read("*l") .. "/" .. script
end
local tests_dir = script:match("^(.*)/[^/]+$")
local Env = dofile(tests_dir .. "/smoke_env.lua").setup{ w = 600, h = 800 }

local T = require("helper")
T.file("smoke_text_move.lua")

local KoboDraw = dofile(Env.plugin_dir .. "/main.lua")
local Canvas = require("kobodraw.canvas_widget")
local Excalidraw = require("kobodraw.excalidraw")
local Renderer = require("kobodraw.render")
local Selection = require("kobodraw.selection")

local plugin = KoboDraw:new{}
local shared = plugin.shared
local differing, full_render, shows_full_render = Env.differing, Env.full_render, Env.shows_full_render
local floor = math.floor

-- Glyphs blitted, upright or turned.
local glyphs = 0
for _, name in ipairs({ "blit_glyph", "blit_turned_glyph" }) do
    local real = Renderer[name]
    Renderer[name] = function(...)
        glyphs = glyphs + 1
        return real(...)
    end
end

-- A course schedule pasted on the computer: 75 lines of 20 to 170
-- characters, with tabs and code.
local function schedule()
    local samples = {
        "3\tLoops, rendering & runtime. Introduce ranges, floats, render and execute C programs, and express "
            .. "matrix multiplication and convolutions.",
        "%buf = extern [2 2] slot=0 dtype=f32 device=GPU",
        "Week 4: memory planning",
        "  for i in range(0, 16): acc += a[i] * b[i]  # unrolled into vector loads and fused multiply adds",
        "Lecture notes and exercises are on the course page; bring a laptop with the toolchain installed.",
        "%out = mul %buf, %buf",
    }
    local lines = {}
    for i = 1, 75 do
        lines[i] = i .. " " .. samples[(i - 1) % #samples + 1]
    end
    return table.concat(lines, "\n")
end

-- At zoom 0.3 the text is 6 pixels high, the stand-in glyphs are 3
-- pixels wide and the stand-in measure gives 3 pixels a letter too, so
-- the letters stay inside the measured box (tests/smoke_env.lua).
local function new_canvas(scale)
    for _, key in ipairs({ "color", "width", "text_size", "style" }) do
        shared.settings:set(key, nil)
    end
    plugin:new_note()
    Env.tick()
    local c = Canvas.current()
    c:zoom_middle(scale)
    Env.advance(2)
    return c
end

-- A text arriving from the Mac with its top left corner at screen
-- (sx, sy). Returns the note's copy.
local function text_from_mac(c, sx, sy, value, angle)
    local cx, cy = c.view:to_canvas(sx, sy)
    local el = Excalidraw.text(c.note:next_id("text"), "#1e1e1e", cx, cy, value, 20, 1, 1)
    el.angle = angle
    el.updated = c.note:now_ms() + 1000
    c:on_remote({ t = "add", note = c.note.id, el = el })
    Env.advance(2)
    return c.note.by_id[el.id]
end

-- A pen drag from one screen point to another in `steps` moves, slow
-- enough for a preview at every move.
local function drag(x1, y1, x2, y2, steps)
    Env.pen_down(x1, y1, 1000)
    for i = 1, steps do
        Env.advance(0.04)
        Env.pen_move(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps, 1000)
    end
end

-- The screen rect of a text: its measured box at the view.
local function text_rect(c, el)
    local w, h = c.renderer:measure_text(el)
    local x, y = c.view:to_screen(el.x, el.y)
    return floor(x + 0.5), floor(y + 0.5), floor(w * c.view.scale + 0.5), floor(h * c.view.scale + 0.5)
end

-- In the rect x, y, w, h of a buffer: the pixels of pure black, the other
-- pixels that are not white, and the rows holding pure black.
local function inks(bb, x, y, w, h)
    local black, other, rows = 0, 0, 0
    for py = y, y + h - 1 do
        local row = false
        for px = x, x + w - 1 do
            local p = bb:getPixel(px, py):getColorRGB32()
            if p.r == 0 and p.g == 0 and p.b == 0 then
                black, row = black + 1, true
            elseif p.r ~= 0xFF or p.g ~= 0xFF or p.b ~= 0xFF then
                other = other + 1
            end
        end
        rows = rows + (row and 1 or 0)
    end
    return black, other, rows
end

-- The previews of a drag while `fn` runs: for each, the glyphs it blitted,
-- whether it showed bars, the copy of the text it showed and whether the
-- screen's rect of it equals a full render.
local function previews(c, fn)
    local out = {}
    local real = c.preview_drag
    c.preview_drag = function(self, sx, sy)
        local before = glyphs
        real(self, sx, sy)
        local sel = self.selection
        local p = { glyphs = glyphs - before, bars = sel.preview.text_bars }
        for _, el in ipairs(sel.preview.elements) do
            if el.type == "text" then
                p.el = el
            end
        end
        local ref = full_render(self, false)
        p.equal = differing(ref, Env.Screen.bb, 0, 0, self.sw, self.sh) == 0
        ref:free()
        p.screen = Env.Blitbuffer.new(self.sw, self.sh, Env.Screen.bb:getType())
        p.screen:blitFrom(Env.Screen.bb, 0, 0, 0, 0, self.sw, self.sh)
        out[#out + 1] = p
    end
    local ok, err = pcall(fn)
    c.preview_drag = nil
    if not ok then
        error(err, 0)
    end
    return out
end

local function free(frames)
    for _, p in ipairs(frames) do
        p.screen:free()
    end
end

-- Every field of `b` but its place and revision equals the one of `a`.
local function same_but_place(a, b, label)
    for k, v in pairs(a) do
        if k ~= "x" and k ~= "y" and k ~= "version" and k ~= "versionNonce" and k ~= "updated" then
            T.same(b[k], v, label .. ": " .. k)
        end
    end
    for k in pairs(b) do
        T.truthy(a[k] ~= nil, label .. ": no new field " .. k)
    end
end

local LARGE = schedule()

T.case("a large text moves as a bar per line and lands as itself, drawn once", function()
    T.truthy(#LARGE > Selection.TEXT_BARS, "the text is over the limit")
    local c = new_canvas(0.3)
    local el = text_from_mac(c, 80, 110, LARGE)
    local x0, y0, w0, h0 = text_rect(c, el)
    T.truthy(x0 + w0 + 60 < c.sw and y0 + h0 + 80 < c.sh, "the text and its move fit on the screen")
    -- A full render draws every letter: the cost a frame had before.
    local before = glyphs
    full_render(c):free()
    local letters = glyphs - before
    T.truthy(letters > 1000, "a full render draws the letters")
    c:select({ el.id })
    Env.advance(1)
    local frames = previews(c, function() drag(x0 + 100, y0 + 100, x0 + 160, y0 + 180, 8) end)
    T.truthy(#frames >= 6, "previews were drawn")
    local thick = math.max(1, floor(el.fontSize * c.view.scale / 3 + 0.5))
    for i, p in ipairs(frames) do
        local label = "frame " .. i
        T.eq(p.bars, true, label .. ": bars")
        T.eq(p.glyphs, 0, label .. ": no letter drawn")
        T.truthy(p.equal, label .. ": equals a full render")
        -- At the dragged place: only pure black, a bar of `thick` rows
        -- per line. The margins keep the handles out.
        local x, y, w, h = text_rect(c, p.el)
        local black, other, rows = inks(p.screen, x + 8, y + 8, w - 16, h - 16)
        T.eq(other, 0, label .. ": no letter, no grey")
        T.truthy(black > 0, label .. ": bars show")
        local lines = floor((h - 16) / (h / 75))
        T.truthy(math.abs(rows - lines * thick) <= 2 * thick,
            string.format("%s: %d rows of bars for about %d lines", label, rows, lines))
        -- The part of its first place the frame left: white.
        local dy = y - y0
        if dy > 30 then
            local b, o = inks(p.screen, x0, y0, w0, dy - 24)
            T.eq(b + o, 0, label .. ": nothing left above")
        end
    end
    free(frames)
    -- The lift: the text itself at the new place, its letters drawn once.
    before = glyphs
    Env.pen_up(x0 + 160, y0 + 180)
    Env.tick()
    local lift = glyphs - before
    Env.advance(2)
    T.truthy(lift > 0 and lift <= letters, string.format("the lift drew the letters once: %d of %d", lift, letters))
    local moved = c.note.by_id[el.id]
    T.near(moved.x - el.x, 60 / c.view.scale, 0.01)
    T.near(moved.y - el.y, 80 / c.view.scale, 0.01)
    same_but_place(el, moved, "the stored text")
    local x, y, w, h = text_rect(c, moved)
    local black, other = inks(Env.Screen.bb, x + 8, y + 8, w - 16, h - 16)
    T.eq(black, 0, "no bar at the lift")
    T.truthy(other > 0, "the letters show")
    shows_full_render(c, "after the move")
    T.truthy(c.selection, "still selected")
    -- Undo puts it back.
    c:on_button("undo")
    Env.advance(2)
    T.eq(c.note.by_id[el.id].x, el.x)
    T.eq(c.note.by_id[el.id].y, el.y)
    shows_full_render(c, "after undo")
    Env.check_errors()
end)

T.case("a large text resizes as bars and lands as itself", function()
    local c = new_canvas(0.3)
    local el = text_from_mac(c, 80, 110, LARGE)
    c:select({ el.id })
    Env.advance(1)
    local hx, hy
    for _, hd in ipairs(c.selection:handles(c.view)) do
        if hd.name == "se" then
            hx, hy = hd.x, hd.y
        end
    end
    local frames = previews(c, function() drag(hx, hy, hx - 80, hy - 90, 6) end)
    T.truthy(#frames >= 4, "previews were drawn")
    for i, p in ipairs(frames) do
        T.eq(p.bars, true, "frame " .. i .. ": bars")
        T.eq(p.glyphs, 0, "frame " .. i .. ": no letter drawn")
        T.truthy(p.equal, "frame " .. i .. ": equals a full render")
    end
    free(frames)
    Env.pen_up(hx - 80, hy - 90)
    Env.advance(2)
    T.truthy(c.note.by_id[el.id].fontSize < el.fontSize, "smaller")
    shows_full_render(c, "after the resize")
    Env.check_errors()
end)

T.case("a turned large text moves as turned bars", function()
    local c = new_canvas(0.3)
    local el = text_from_mac(c, 80, 110, LARGE, 0.3)
    c:select({ el.id })
    Env.advance(1)
    local x0, y0 = text_rect(c, el)
    local frames = previews(c, function() drag(x0 + 200, y0 + 200, x0 + 230, y0 + 240, 6) end)
    T.truthy(#frames >= 4, "previews were drawn")
    for i, p in ipairs(frames) do
        T.eq(p.glyphs, 0, "frame " .. i .. ": no letter drawn")
        T.truthy(p.equal, "frame " .. i .. ": equals a full render")
    end
    free(frames)
    Env.pen_up(x0 + 230, y0 + 240)
    Env.advance(2)
    T.near(c.note.by_id[el.id].angle, 0.3, 1e-9, "still turned")
    shows_full_render(c, "after the move")
    Env.check_errors()
end)

T.case("a small text keeps its letters while it moves", function()
    local c = new_canvas(1)
    local el = text_from_mac(c, 150, 200, "Buy milk\nand bread")
    c:select({ el.id })
    Env.advance(1)
    local x0, y0 = text_rect(c, el)
    local frames = previews(c, function() drag(x0 + 10, y0 + 10, x0 + 70, y0 + 90, 6) end)
    T.truthy(#frames >= 4, "previews were drawn")
    for i, p in ipairs(frames) do
        T.falsy(p.bars, "frame " .. i .. ": no bars")
        T.truthy(p.glyphs > 0, "frame " .. i .. ": its letters")
        T.truthy(p.equal, "frame " .. i .. ": equals a full render")
    end
    free(frames)
    Env.pen_up(x0 + 70, y0 + 90)
    Env.advance(2)
    T.near(c.note.by_id[el.id].x - el.x, 60, 0.01)
    shows_full_render(c, "after the move")
    Env.check_errors()
end)

Env.done = true
os.exit(T.report() and 0 or 1)
