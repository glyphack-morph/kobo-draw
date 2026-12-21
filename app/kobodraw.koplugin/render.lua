--[[
Paints note elements into a BlitBuffer for a viewport, clipped to a screen
rectangle. Strokes and outlines are thick segments drawn with a square
brush, fills are rows of pixels, both written straight into the buffer by
raster.lua; ellipses are short segments, arrows get Excalidraw's
arrowheads (arrowhead.lua), and text goes through KOReader's glyph cache in
the element's colour.

With `rough` set the picture is pure black and white for the fast drag
frames: every stroke and text is black, fills and the page pattern are
left out, and the document page under a page note is its black and
white copy (page_backdrop.lua). With `boxes` set, picture elements are
drawn as black and white boxes (images.lua). With `text_bars` set, texts
are drawn as a black bar per line (draw_text_bars), without a glyph.

An element turned on the computer (Excalidraw's angle) is painted turned
around its pivot (Ink.pivot): its screen points are turned before they
are painted, a turned rectangle is painted as a polygon, fills of turned
shapes are filled polygons, and each glyph of a turned text is turned
pixel by pixel into a reused 8 bit buffer and blended from there. An
element that is not turned is painted exactly as before, with no extra
work.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ffi = require("ffi")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen

local Arrowhead = require("kobodraw.arrowhead")
local Excalidraw = require("kobodraw.excalidraw")
local Geometry = require("kobodraw.geometry")
local Highlights = require("kobodraw.highlights")
local Ink = require("kobodraw.ink")
local Raster = require("kobodraw.raster")
local Settings = require("kobodraw.settings")
local Style = require("kobodraw.style")

local ceil, floor, max, min, sqrt = math.ceil, math.floor, math.max, math.min, math.sqrt
local cos, sin = math.cos, math.sin
local uint8pt = ffi.typeof("uint8_t *")
local byte, find = string.byte, string.find
local pack = Raster.pack
local raster_fill, raster_polyline, raster_segment = Raster.fill, Raster.polyline, Raster.segment
local raster_dots, raster_diagonal = Raster.dots, Raster.diagonal

local Renderer = {}
Renderer.__index = Renderer

Renderer.FONT = "cfont"
-- Excalidraw draws a freedraw stroke this many times its strokeWidth wide.
Renderer.PEN_MULTIPLIER = 4.25
Renderer.WHITE = Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF)
Renderer.BLACK = Blitbuffer.ColorRGB32(0x00, 0x00, 0x00, 0xFF)
local WHITE_PIXEL = pack(Renderer.WHITE)
-- The `background` of draw() that leaves the rect as it is.
Renderer.KEEP = "keep"

-- opts: width_multiplier (device pixels per strokeWidth unit at zoom 1 for
-- shapes, lines and arrows) and pen_multiplier (the same for pen strokes),
-- as in set_multipliers.
-- With bgr set, colours are made with red and blue swapped, for a buffer
-- that holds its pixels in blue, green, red order like the pictures
-- KOReader decodes on a BGR screen (share_png.lua).
function Renderer.new(opts)
    local self = setmetatable({
        bgr = opts.bgr == true,
        -- Colours by hex string, then by opacity share.
        colors = {},
        text_sizes = {},
        line_widths = {},
        -- Ids of elements that draw() leaves out, as a set, or nil.
        hidden = nil,
        -- Optional page pattern painter: paper:draw(bb, view, x, y, w, h)
        -- paints lines, a grid or dots into the cleared rect.
        paper = nil,
        -- Optional painter of a document page under the ink:
        -- backdrop:draw(bb, view, renderer) paints it into the clip rect
        -- over the page pattern and returns true when it painted
        -- (page_backdrop.lua). It counts as a picture.
        backdrop = nil,
        -- Optional image painter: images:draw(bb, el, view, renderer)
        -- paints one image element inside the renderer's clip rect and
        -- returns true when it painted the picture itself there.
        images = nil,
        -- Pictures painted so far (not their outlines), counted up by
        -- draw(): compare before and after to know whether a render
        -- showed one.
        pictures = 0,
        -- True while fast drag frames are painted: the page pattern is left
        -- out and painters may draw a cheaper stand-in.
        rough = false,
        -- True while the frames of a pan and the moved or resized copies
        -- of a selection are painted: the picture painter draws a box
        -- where each picture goes instead of the picture.
        boxes = false,
        -- True while the moved or resized copies of a selection with much
        -- text are painted (Selection.TEXT_BARS): each text is a bar per
        -- line instead of its letters.
        text_bars = false,
        -- Reused corners of one turned bar.
        bar = {},
        -- Clip rect: x, y, w, h. clip_seq counts changes, so the raster
        -- target knows when to pick it up.
        cx = 0, cy = 0, cw = 0, ch = 0, clip_seq = 0,
        -- Where the raster painter writes: the buffer and clip of the
        -- last paint call.
        target = Raster.target(),
        -- Reused list of the elements one draw() paints.
        found = {},
        -- Reused flat lists of the screen points of one polyline and of
        -- one outline, and of the crossings of one row of a polygon.
        flat = {},
        outline = {},
        xs = {},
        -- The turn of the element being painted (begin_turn): its cosine
        -- and sine and its pivot on screen, while `turning` is true.
        turning = false,
        turn_cos = 1, turn_sin = 0, turn_x = 0, turn_y = 0,
        -- Reused 8 bit buffer a turned glyph is turned into, grown as
        -- needed, never shrunk.
        glyph_bb = nil,
    }, Renderer)
    self:set_multipliers(opts.width_multiplier, opts.pen_multiplier)
    return self
end

-- Sets the multipliers, the setting's default for one not given. The
-- shape width multiplier also sizes arrowheads (Arrowhead.factor), so a
-- head keeps Excalidraw's proportion to its line; the boxes of arrows
-- follow it. Nothing is cached by width, so the next draw uses them.
function Renderer:set_multipliers(width_multiplier, pen_multiplier)
    self.width_multiplier = width_multiplier or Settings.DEFAULTS.width_multiplier
    self.pen_multiplier = pen_multiplier or Renderer.PEN_MULTIPLIER
    Arrowhead.factor = self.width_multiplier
end

-- One channel "xx" of a hex colour mixed with white: `share` percent of
-- the colour.
local function mixed(v, share)
    return floor(255 - (255 - tonumber(v, 16)) * share / 100 + 0.5)
end

-- Cached ColorRGB32 for a "#rrggbb" string. An `opacity` under 100 mixes
-- the colour with white by that share.
function Renderer:color(hex, opacity)
    local share = opacity == nil and 100 or max(0, min(100, tonumber(opacity) or 100))
    local row = self.colors[hex or false]
    if not row then
        row = {}
        self.colors[hex or false] = row
    end
    local c = row[share]
    if c then
        return c
    end
    local r, g, b = (hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then
        r, g, b = "1e", "1e", "1e"
    end
    if self.bgr then
        r, b = b, r
    end
    c = Blitbuffer.ColorRGB32(mixed(r, share), mixed(g, share), mixed(b, share), 0xFF)
    row[share] = c
    return c
end

-- Sets the ids of the elements draw() leaves out, as a set; nil shows all.
function Renderer:hide(ids)
    self.hidden = ids
end

-- Square side in screen pixels for a strokeWidth at a zoom.
function Renderer:pixel_width(stroke_width, scale)
    return max(1, floor((stroke_width or 1) * self.width_multiplier * scale + 0.5))
end

-- The same for a pen stroke. Excalidraw draws a freedraw stroke 4.25 times
-- its strokeWidth wide at medium pressure, far wider than a shape outline
-- of the same strokeWidth, so pen strokes get their own multiplier.
function Renderer:pen_width(stroke_width, scale)
    return max(1, floor((stroke_width or 1) * self.pen_multiplier * scale + 0.5))
end

-- The widest anything is drawn at a zoom, in screen pixels.
function Renderer:widest(scale)
    return max(self:pixel_width(4, scale), self:pen_width(4, scale))
end

function Renderer:set_clip(x, y, w, h)
    self.cx, self.cy, self.cw, self.ch = x, y, w, h
    self.clip_seq = self.clip_seq + 1
end

-- The raster target for painting into bb inside the clip rect. It is set
-- up again only when the buffer, its rotation or the clip changed.
function Renderer:target_for(bb)
    local t = self.target
    if t.bb ~= bb or t.config ~= bb.config or t.clip_seq ~= self.clip_seq then
        Raster.bind(t, bb, self.cx, self.cy, self.cw, self.ch)
        t.clip_seq = self.clip_seq
    end
    return t
end

-- Paints a thick segment between two screen points with a square brush of
-- side `w`, clipped to the clip rect. With `continued` the start point was
-- painted by the segment before it and is not painted again.
function Renderer:segment(bb, x1, y1, x2, y2, w, color, continued)
    raster_segment(self:target_for(bb), x1, y1, x2, y2, w, pack(color), color, continued)
end

-- Paints an axis aligned filled rect clipped to the clip rect.
function Renderer:fill(bb, x, y, w, h, color)
    raster_fill(self:target_for(bb), x, y, w, h, pack(color), color)
end

-- Paints a diagonal of the rect (x, y, w, h), `line` pixels thick, from
-- its top left to its bottom right corner or, with `rising`, from its
-- bottom left to its top right corner, inside the rect and the clip rect
-- (Raster.diagonal: row by row, only the rows inside the clip rect).
function Renderer:diagonal(bb, x, y, w, h, line, rising, color)
    raster_diagonal(self:target_for(bb), x, y, w, h, line, rising, pack(color), color)
end

-- Paints every `period`th pixel of a line one pixel thick that starts at
-- (x, y) and runs `len` pixels right, or down when `down` is true, clipped
-- to the clip rect (Raster.dots).
function Renderer:dots(bb, x, y, len, down, period, phase, color)
    raster_dots(self:target_for(bb), x, y, len, down, period, phase, pack(color), color)
end

-- Turned elements.

-- Gets ready to paint a turned element: its angle and its pivot on
-- screen at `view`.
function Renderer:begin_turn(el, view, angle)
    local px, py = Ink.pivot(el, Ink.element_frame(el))
    self.turn_x, self.turn_y = view:to_screen(px, py)
    self.turn_cos, self.turn_sin = cos(angle), sin(angle)
    self.turning = true
end

-- Turns the first n points of a flat list x1, y1, x2, y2, ... of screen
-- points in place with the element being painted.
function Renderer:turn(flat, n)
    local c, s, px, py = self.turn_cos, self.turn_sin, self.turn_x, self.turn_y
    for i = 1, 2 * n - 1, 2 do
        local dx, dy = flat[i] - px, flat[i + 1] - py
        flat[i], flat[i + 1] = px + dx * c - dy * s, py + dx * s + dy * c
    end
end

-- Points are stored rounded to 0.01 of a canvas unit (protocol.lua), so a
-- point the pen gave on a whole screen pixel comes back up to this many
-- canvas units off it, and the painter's floor would put a point that
-- falls a hair short of the pixel on the one before.
Renderer.STORED_OFF = 0.005

-- A screen coordinate within `near` of a whole pixel, put on it.
local function snap(v, near)
    local r = floor(v + 0.5)
    if v - r <= near and r - v <= near then
        return r
    end
    return v
end

-- Paints the polyline of a freedraw, line or arrow. Returns the screen
-- points of its last segment: start x, y and end x, y. A point within the
-- rounding of the stored points of a whole screen pixel is painted on
-- that pixel, so a stroke redrawn at the zoom it was written at paints
-- the pixels its live ink did (Canvas:ink_segment paints the pen's whole
-- pixels); a turned element is turned instead.
function Renderer:draw_points(bb, el, view, w, color)
    local pts = el.points
    local n = #pts
    local scale = view.scale
    local ox, oy = (el.x - view.x) * scale, (el.y - view.y) * scale
    local flat = self.flat
    if self.turning then
        for i = 1, n do
            local p = pts[i]
            flat[2 * i - 1], flat[2 * i] = ox + p[1] * scale, oy + p[2] * scale
        end
        self:turn(flat, n)
    else
        local near = Renderer.STORED_OFF * scale + 1e-6
        for i = 1, n do
            local p = pts[i]
            flat[2 * i - 1], flat[2 * i] = snap(ox + p[1] * scale, near), snap(oy + p[2] * scale, near)
        end
    end
    raster_polyline(self:target_for(bb), flat, n, w, pack(color), color)
    local last = n > 1 and n - 1 or 1
    return flat[2 * last - 1], flat[2 * last], flat[2 * n - 1], flat[2 * n]
end

function Renderer:draw_rectangle(bb, el, view, w, color)
    if self.turning then
        local flat, n = self:outline_points(el, view, self.outline)
        self:draw_outline(bb, flat, w, color, n)
        return
    end
    local x, y = view:to_screen(el.x, el.y)
    local rw, rh = el.width * view.scale, el.height * view.scale
    local h = floor(w / 2)
    x, y = floor(x) - h, floor(y) - h
    rw, rh = floor(rw + 0.5) + w, floor(rh + 0.5) + w
    self:fill(bb, x, y, rw, w, color)
    self:fill(bb, x, y + rh - w, rw, w, color)
    self:fill(bb, x, y, w, rh, color)
    self:fill(bb, x + rw - w, y, w, rh, color)
end

-- Paints a named frame as a one pixel grey rounded marker. Its label uses
-- the same text painter as ordinary text, including black text in rough
-- drag frames. Frames are visible but are never touchable in Ink.
function Renderer:draw_frame(bb, el, view)
    local x, y = view:to_screen(el.x, el.y)
    local w, h = (tonumber(el.width) or 0) * view.scale, (tonumber(el.height) or 0) * view.scale
    local flat, n = self.outline, 0
    local r = min(5, max(0, w / 2), max(0, h / 2))
    local function point(px, py)
        n = n + 1
        flat[2 * n - 1], flat[2 * n] = px, py
    end
    if r < 1 then
        point(x, y); point(x + w, y); point(x + w, y + h); point(x, y + h); point(x, y)
    else
        local function corner(cx, cy, first)
            for i = 0, 3 do
                local a = math.rad(first + i * 30)
                point(cx + r * cos(a), cy + r * sin(a))
            end
        end
        point(x + r, y)
        point(x + w - r, y)
        corner(x + w - r, y + r, -90)
        point(x + w, y + h - r)
        corner(x + w - r, y + h - r, 0)
        point(x + r, y + h)
        corner(x + r, y + h - r, 90)
        point(x, y + r)
        corner(x + r, y + r, 180)
    end
    for i = 2 * n + 1, #flat do flat[i] = nil end
    if self.turning then self:turn(flat, n) end
    local color = self.rough and Renderer.BLACK or self:color("#868e96")
    self:draw_outline(bb, flat, 1, color, 2 * n)
    if type(el.name) == "string" and el.name ~= "" then
        local size = Excalidraw.FRAME_FONT_SIZE
        self:draw_text(bb, { x = el.x, y = el.y - size * Excalidraw.LINE_HEIGHT, text = el.name,
            fontSize = size, lineHeight = Excalidraw.LINE_HEIGHT, textAlign = "left",
            width = self:measure_line(el.name, size) }, view, color)
    end
end

-- Draws a flat list x1, y1, x2, y2, ... of screen points as joined
-- segments: its first `len` entries, all of them when len is nil.
function Renderer:draw_outline(bb, flat, w, color, len)
    local n = floor((len or #flat) / 2)
    if n < 2 then
        return
    end
    raster_polyline(self:target_for(bb), flat, n, w, pack(color), color)
end

-- The outline of an ellipse, diamond or rectangle goes into the reused
-- list self.outline.
function Renderer:draw_ellipse(bb, el, view, w, color)
    local flat, n = self:outline_points(el, view, self.outline)
    self:draw_outline(bb, flat, w, color, n)
end

function Renderer:draw_diamond(bb, el, view, w, color)
    local flat, n = self:outline_points(el, view, self.outline)
    self:draw_outline(bb, flat, w, color, n)
end

-- Screen points of an element's outline as a flat list x1, y1, x2, y2,
-- ...: the sides of a box shape or the points of a line or arrow, turned
-- with a turned element. They go into `out` (entries past them are
-- cleared), else into a new list. Returns the list and its length.
function Renderer:outline_points(el, view, out)
    local t = el.type
    local scale = view.scale
    local x, y = view:to_screen(el.x, el.y)
    local flat, n
    if t == "ellipse" then
        flat, n = Geometry.ellipse_points(x, y, el.width * scale, el.height * scale, nil, out)
        if self.turning then
            self:turn(flat, n / 2)
        end
        return flat, n
    end
    flat, n = out or {}, 0
    if t == "diamond" then
        -- The corners of Geometry.diamond_points.
        local w, h = el.width * scale, el.height * scale
        local cx, cy = x + w / 2, y + h / 2
        flat[1], flat[2], flat[3], flat[4], flat[5] = cx, y, x + w, cy, cx
        flat[6], flat[7], flat[8], flat[9], flat[10] = y + h, x, cy, cx, y
        n = 10
    elseif t == "rectangle" then
        local x2, y2 = x + el.width * scale, y + el.height * scale
        flat[1], flat[2], flat[3], flat[4], flat[5] = x, y, x2, y, x2
        flat[6], flat[7], flat[8], flat[9], flat[10] = y2, x, y2, x, y
        n = 10
    else
        local pts = el.points
        n = 2 * #pts
        for i = 1, #pts do
            local p = pts[i]
            flat[2 * i - 1], flat[2 * i] = x + p[1] * scale, y + p[2] * scale
        end
    end
    for i = n + 1, #flat do
        flat[i] = nil
    end
    if self.turning then
        self:turn(flat, n / 2)
    end
    return flat, n
end

-- Paints the polyline through the first n points of a flat list cut into
-- dashes `on` long with gaps `off` long: the dashes Geometry.dashes lists,
-- with its arithmetic, each painted as soon as it is found instead of
-- collected in a new list.
local function paint_dashes(t, flat, n, on, off, w, v, color)
    local drawing, left = true, on
    for i = 1, 2 * n - 3, 2 do
        local x1, y1 = flat[i], flat[i + 1]
        local dx, dy = flat[i + 2] - x1, flat[i + 3] - y1
        local len = sqrt(dx * dx + dy * dy)
        local at = 0
        while len - at > 1e-9 do
            local step = min(left, len - at)
            if drawing then
                local t1, t2 = at / len, (at + step) / len
                raster_segment(t, x1 + dx * t1, y1 + dy * t1, x1 + dx * t2, y1 + dy * t2, w, v, color)
            end
            at = at + step
            left = left - step
            if left <= 1e-9 then
                drawing = not drawing
                left = drawing and on or off
            end
        end
    end
end

-- Paints an element's outline as dashes or dots. Returns the screen points
-- of its last side: start x, y and end x, y.
function Renderer:draw_broken(bb, el, view, w, color)
    local flat, n = self:outline_points(el, view, self.outline)
    local on, off = 8 * view.scale, 6 * view.scale + w
    if el.strokeStyle == "dotted" then
        on, off = 1, 4 * view.scale + 2 * w
    end
    paint_dashes(self:target_for(bb), flat, n / 2, on, off, w, pack(color), color)
    return flat[n - 3], flat[n - 2], flat[n - 1], flat[n]
end

-- Fills the inside of a rectangle, diamond or ellipse with one colour.
-- Only the rows inside the clip rect are painted. A turned one is the
-- polygon of its turned outline.
function Renderer:draw_fill(bb, el, view, color)
    if self.turning then
        self:fill_polygon(bb, (self:outline_points(el, view, self.outline)), color)
        return
    end
    local x, y = view:to_screen(el.x, el.y)
    local w, h = el.width * view.scale, el.height * view.scale
    if el.type == "rectangle" then
        self:fill(bb, floor(x), floor(y), floor(w + 0.5), floor(h + 0.5), color)
        return
    end
    local t, v = self:target_for(bb), pack(color)
    local first = max(floor(y), self.cy)
    local last = min(floor(y + h), self.cy + self.ch - 1)
    for row = first, last do
        local sx, len = Geometry.shape_span(el.type, x, y, w, h, row + 0.5)
        if sx and len >= 1 then
            raster_fill(t, floor(sx), row, floor(len + 0.5), 1, v, color)
        end
    end
end

-- Fills a rectangle element the way KOReader paints a highlight: its
-- colour multiplied into what lies under it, so the text shows through.
-- Clipped to the clip rect.
function Renderer:multiply_rect(bb, el, view, color)
    local x, y = view:to_screen(el.x, el.y)
    local x1, y1 = max(floor(x), self.cx), max(floor(y), self.cy)
    local x2 = min(floor(x + el.width * view.scale + 0.5), self.cx + self.cw)
    local y2 = min(floor(y + el.height * view.scale + 0.5), self.cy + self.ch)
    if x2 > x1 and y2 > y1 then
        bb:multiplyRectRGB(x1, y1, x2 - x1, y2 - y1, color)
    end
end

-- Fills the polygon whose corners are the flat list x1, y1, x2, y2, ...
-- of screen points, row by row inside the clip rect, by the even-odd rule.
function Renderer:fill_polygon(bb, flat, color)
    local n = #flat / 2
    if n < 3 then
        return
    end
    local top, bottom = math.huge, -math.huge
    for i = 2, #flat, 2 do
        top, bottom = min(top, flat[i]), max(bottom, flat[i])
    end
    local first = max(floor(top), self.cy)
    local last = min(ceil(bottom), self.cy + self.ch - 1)
    local t, v = self:target_for(bb), pack(color)
    local xs = self.xs
    for row = first, last do
        local py = row + 0.5
        local k = 0
        local jx, jy = flat[2 * n - 1], flat[2 * n]
        for i = 1, n do
            local ix, iy = flat[2 * i - 1], flat[2 * i]
            if (iy > py) ~= (jy > py) then
                -- Insertion sort as the crossings come: a row crosses a
                -- few edges, and table.sort is a C call the JIT does not
                -- compile.
                local cx = ix + (py - iy) * (jx - ix) / (jy - iy)
                local j = k
                while j > 0 and xs[j] > cx do
                    xs[j + 1] = xs[j]
                    j = j - 1
                end
                xs[j + 1] = cx
                k = k + 1
            end
            jx, jy = ix, iy
        end
        for i = 1, k - 1, 2 do
            local x1, x2 = floor(xs[i] + 0.5), floor(xs[i + 1] + 0.5)
            if x2 > x1 then
                raster_fill(t, x1, row, x2 - x1, 1, v, color)
            end
        end
    end
end

-- A flat list of element points x1, y1, ... moved to the screen.
local function to_screen(flat, ox, oy, scale)
    local out = {}
    for i = 1, #flat, 2 do
        out[i], out[i + 1] = ox + flat[i] * scale, oy + flat[i + 1] * scale
    end
    return out
end

-- Paints the arrowhead at one end ("start" or "end") of an arrow the way
-- Excalidraw shapes it: open sides and bars as segments, triangles,
-- diamonds and circles filled with the ink colour, or with white for the
-- outlined kinds, and edged with the stroke.
function Renderer:draw_arrowhead(bb, el, position, view, w, color)
    local shape = Arrowhead.shape(el, position)
    if not shape then
        return
    end
    local scale = view.scale
    local ox, oy = (el.x - view.x) * scale, (el.y - view.y) * scale
    if shape.lines then
        local l = to_screen(shape.lines, ox, oy, scale)
        if self.turning then
            self:turn(l, #l / 2)
        end
        local t, v = self:target_for(bb), pack(color)
        for i = 1, #l - 3, 4 do
            raster_segment(t, l[i], l[i + 1], l[i + 2], l[i + 3], w, v, color)
        end
        return
    end
    local outline
    if shape.diameter then
        local d = max(shape.diameter, 1) * scale
        outline = Geometry.ellipse_points(ox + shape.cx * scale - d / 2, oy + shape.cy * scale - d / 2, d, d)
    else
        outline = to_screen(shape.points, ox, oy, scale)
        outline[#outline + 1], outline[#outline + 2] = outline[1], outline[2]
    end
    if self.turning then
        self:turn(outline, #outline / 2)
    end
    self:fill_polygon(bb, outline, shape.outline and Renderer.WHITE or color)
    self:draw_outline(bb, outline, w, color)
end

-- Paints both arrowheads of an arrow.
function Renderer:draw_arrowheads(bb, el, view, w, color)
    self:draw_arrowhead(bb, el, "start", view, w, color)
    self:draw_arrowhead(bb, el, "end", view, w, color)
end

-- Paints a short horizontal arrow across the box (x, y, w, h) with one
-- arrowhead at its "start" (left) or "end" (right), with stroke width 1 as
-- the canvas draws it: a sample for the style panel. The arrow is three
-- times as long as the largest head, so every head shows its full size
-- (Arrowhead.drawn_size gives a head a third of a shorter arrow), and
-- zoomed out to fit the box when that is longer than the box. `kind`
-- "none" draws the bare line.
function Renderer:draw_arrow_sample(bb, kind, position, x, y, w, h, color)
    local margin = floor(w * 0.15)
    local len = w - 2 * margin
    local units = max(len, 3 * Arrowhead.size("arrow"))
    local scale = len / units
    local el = {
        type = "arrow", x = 0, y = 0, strokeWidth = 1,
        points = { { 0, 0 }, { units, 0 } },
        startArrowhead = position == "start" and kind or nil,
        endArrowhead = position == "end" and kind or nil,
    }
    local view = { x = -(x + margin) / scale, y = -(y + floor(h / 2)) / scale, scale = scale }
    local pw = self:pixel_width(1, scale)
    self:draw_points(bb, el, view, pw, color)
    self:draw_arrowhead(bb, el, position, view, pw, color)
end

-- Pixel sizes are rounded to a few steps so zooming does not create a new
-- cached font face at every zoom level.
local function size_step(px)
    if px < 12 then
        return max(1, floor(px + 0.5))
    end
    if px < 48 then
        return floor(px / 4 + 0.5) * 4
    end
    if px < 160 then
        return floor(px / 16 + 0.5) * 16
    end
    return floor(px / 64 + 0.5) * 64
end

-- Font face whose pixel size is about `px`.
local function face_for(px)
    local factor = Screen:scaleBySize(1000) / 1000
    local size = max(1, floor(size_step(px) / factor + 0.5))
    return Font:getFace(Renderer.FONT, size)
end

-- The code point of the UTF-8 sequence at byte i of s, read no further
-- than byte e - 1 (missing bytes count as 0x80), and the index of the
-- next sequence. Returns two numbers instead of an iterator, so walking a
-- string makes no closure.
local function codepoint(s, i, e)
    local c = byte(s, i)
    local len, cp
    if c < 0x80 then len, cp = 1, c
    elseif c >= 0xF0 then len, cp = 4, c % 0x08
    elseif c >= 0xE0 then len, cp = 3, c % 0x10
    elseif c >= 0xC0 then len, cp = 2, c % 0x20
    else len, cp = 1, 0xFFFD end
    for k = 1, len - 1 do
        local b = i + k < e and byte(s, i + k) or 0x80
        cp = cp * 64 + (b % 0x40)
    end
    return cp, i + len
end

local function split_lines(text)
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
    end
    return lines
end

-- Width and height in canvas units of a text element, measured with the
-- real font at zoom 1. Cached per text and size.
function Renderer:measure_text(el)
    local key = el.fontSize .. "|" .. el.text
    local cached = self.text_sizes[key]
    if cached then
        return cached[1], cached[2]
    end
    local w = 0
    local lines = split_lines(el.text)
    for __, line in ipairs(lines) do
        w = max(w, self:measure_line(line, el.fontSize))
    end
    local h = #lines * el.fontSize * (el.lineHeight or 1.25)
    self.text_sizes[key] = { max(w, 1), h }
    return max(w, 1), h
end

-- Width in canvas units of one line of text at a font size, measured with
-- the real font at zoom 1. Cached per size and line.
function Renderer:measure_line(line, font_size)
    local key = font_size .. "|" .. line
    local w = self.line_widths[key]
    if w then
        return w
    end
    w = RenderText:sizeUtf8Text(0, nil, face_for(font_size), line, true, false).x
    self.line_widths[key] = w
    return w
end

-- Width in screen pixels of the line of text between bytes i and e - 1,
-- drawn glyph by glyph with a face.
local function glyph_run_width(face, text, i, e)
    local w, cp = 0, 0
    while i < e do
        cp, i = codepoint(text, i, e)
        local glyph = RenderText:getGlyph(face, cp, false)
        if glyph then
            w = w + glyph.ax
        end
    end
    return w
end

-- The reused 8 bit buffer for turned glyphs, at least w by h pixels.
function Renderer:glyph_buffer(w, h)
    local g = self.glyph_bb
    if g and g:getWidth() >= w and g:getHeight() >= h then
        return g
    end
    local gw, gh = max(w, g and g:getWidth() or 0), max(h, g and g:getHeight() or 0)
    if g then
        g:free()
    end
    g = Blitbuffer.new(gw, gh, Blitbuffer.TYPE_BB8)
    self.glyph_bb = g
    return g
end

-- Blits a glyph placed at (gx, gy) before the turn, turned with the text
-- being painted: each screen pixel inside the clip rect and the turned
-- glyph's box takes the glyph's coverage at the point that turns onto
-- its middle (nearest neighbour), gathered into the reused 8 bit buffer
-- and blended from there in the text's colour, as blit_glyph blends.
function Renderer:blit_turned_glyph(bb, glyph, gx, gy, color, rgb)
    local src = glyph.bb
    local gw, gh = src:getWidth(), src:getHeight()
    if gw < 1 or gh < 1 then
        return
    end
    local c, s, px, py = self.turn_cos, self.turn_sin, self.turn_x, self.turn_y
    -- The turned glyph's box on screen.
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for k = 0, 3 do
        local dx = (k == 1 or k == 2) and gx + gw - px or gx - px
        local dy = k >= 2 and gy + gh - py or gy - py
        local x, y = px + dx * c - dy * s, py + dx * s + dy * c
        x1, x2 = min(x1, x), max(x2, x)
        y1, y2 = min(y1, y), max(y2, y)
    end
    local cx, cy, cw, ch = Geometry.rect_clip(floor(x1), floor(y1), ceil(x2) - floor(x1), ceil(y2) - floor(y1),
        self.cx, self.cy, self.cw, self.ch)
    if not cx then
        return
    end
    local buf = self:glyph_buffer(cw, ch)
    -- Pointers read and write plain 8 bit memory, unless Safe painting
    -- asks for the buffers' own calls.
    local fast = not Raster.safe and src:getType() == Blitbuffer.TYPE_BB8 and src:getRotation() == 0
        and not src:getInverse()
    local sp = fast and ffi.cast(uint8pt, src.data)
    local sstride = fast and tonumber(src.stride)
    local dp, dstride = ffi.cast(uint8pt, buf.data), tonumber(buf.stride)
    local safe = Raster.safe
    for row = 0, ch - 1 do
        -- The middle of the first pixel of the row, turned back into the
        -- glyph: each pixel to the right moves the source by (c, -s).
        local dx, dy = cx + 0.5 - px, cy + row + 0.5 - py
        local sx = px + dx * c + dy * s - gx
        local sy = py - dx * s + dy * c - gy
        local base = row * dstride
        for col = 0, cw - 1 do
            local ix, iy = floor(sx), floor(sy)
            local v = 0
            if ix >= 0 and ix < gw and iy >= 0 and iy < gh then
                if fast then
                    v = sp[iy * sstride + ix]
                else
                    v = src:getPixel(ix, iy):getColor8().a
                end
            end
            if safe then
                buf:setPixel(col, row, Blitbuffer.Color8(v))
            else
                dp[base + col] = v
            end
            sx, sy = sx + c, sy - s
        end
    end
    if rgb then
        bb:colorblitFromRGB32(buf, cx, cy, 0, 0, cw, ch, color)
        return
    end
    bb:colorblitFrom(buf, cx, cy, 0, 0, cw, ch, color)
end

-- Blits the part of a glyph that lies inside the clip rect.
function Renderer:blit_glyph(bb, glyph, gx, gy, color, rgb)
    local cx, cy, cw, ch = Geometry.rect_clip(gx, gy, glyph.bb:getWidth(), glyph.bb:getHeight(),
        self.cx, self.cy, self.cw, self.ch)
    if not cx then
        return
    end
    if rgb then
        bb:colorblitFromRGB32(glyph.bb, cx, cy, cx - gx, cy - gy, cw, ch, color)
        return
    end
    bb:colorblitFrom(glyph.bb, cx, cy, cx - gx, cy - gy, cw, ch, color)
end

-- Paints a text the way a drag of a selection with much text shows it
-- (text_bars): each line a black bar a third of a font size thick in the
-- middle of its row, from its first letter that is not a space or tab to
-- its end. Lengths go by bytes: the longest line spans the text's
-- measured width. Nothing is looked up per letter, so a text costs a fill
-- per line whatever its length. Turned with the text.
function Renderer:draw_text_bars(bb, el, view)
    local scale = view.scale
    local text = el.text
    local n = #text
    local longest, i = 1, 1
    while i <= n + 1 do
        local e = find(text, "\n", i, true) or n + 1
        longest = max(longest, e - i)
        i = e + 1
    end
    local px = el.fontSize * scale
    local line_h = px * (el.lineHeight or 1.25)
    local thick = max(1, floor(px / 3 + 0.5))
    local per_byte = self:measure_text(el) * scale / longest
    local x, y = view:to_screen(el.x, el.y)
    local align = el.textAlign
    local share = align == "center" and 0.5 or align == "right" and 1 or 0
    x = x + (tonumber(el.width) or 0) * scale * share
    local turning = self.turning
    local top, bottom = self.cy - line_h, self.cy + self.ch
    if turning then
        top, bottom = -math.huge, math.huge
    end
    local black = Renderer.BLACK
    local line = 0
    i = 1
    while i <= n + 1 do
        local e = find(text, "\n", i, true) or n + 1
        local by = floor(y + line * line_h + (line_h - thick) / 2 + 0.5)
        local first = find(text, "[^ \t]", i)
        if first and first < e and by > top and by < bottom then
            local x1 = x + ((first - i) - (e - i) * share) * per_byte
            local w = (e - first) * per_byte
            if turning then
                local f = self.bar
                f[1], f[2], f[3], f[4] = x1, by, x1 + w, by
                f[5], f[6], f[7], f[8] = x1 + w, by + thick, x1, by + thick
                self:turn(f, 4)
                self:fill_polygon(bb, f, black)
            else
                local bx = floor(x1 + 0.5)
                self:fill(bb, bx, by, max(1, floor(x1 + w + 0.5) - bx), thick, black)
            end
        end
        i, line = e + 1, line + 1
    end
end

function Renderer:draw_text(bb, el, view, color)
    if self.text_bars then
        self:draw_text_bars(bb, el, view)
        return
    end
    local px = el.fontSize * view.scale
    if px < 3 then
        return
    end
    px = size_step(px)
    local face = face_for(px)
    local __, ascender = face.ftsize:getHeightAndAscender()
    local x, y = view:to_screen(el.x, el.y)
    -- Lines of centred or right aligned text are placed against the middle
    -- or the right edge of the element's box.
    local align = el.textAlign
    local share = align == "center" and 0.5 or align == "right" and 1 or 0
    if share > 0 then
        x = x + (tonumber(el.width) or 0) * view.scale * share
    end
    local line_h = px * (el.lineHeight or 1.25)
    local rgb = bb:getType() == Blitbuffer.TYPE_BBRGB32
    -- A line whose baseline lies further than this from the clip rect
    -- shows none of its glyphs (no glyph reaches three font sizes from its
    -- baseline), so its glyphs are not even looked up: the rows of a drag
    -- frame cross few lines of a text.
    local reach = 3 * px + 2
    local top, bottom = self.cy - reach, self.cy + self.ch + reach
    -- A turned text's lines run across the screen in any direction, and
    -- each glyph is clipped on its own.
    local turning = self.turning
    if turning then
        top, bottom = -math.huge, math.huge
    end
    -- Lines are walked in place, from byte i to the next newline.
    local text = el.text
    local n = #text
    local i, line = 1, 0
    while i <= n + 1 do
        local e = find(text, "\n", i, true) or n + 1
        local baseline = floor(y + line * line_h + (line_h - px) / 2 + ascender + 0.5)
        if baseline > top and baseline < bottom then
            local line_x = x
            if share > 0 then
                line_x = x - glyph_run_width(face, text, i, e) * share
            end
            local pen_x = floor(line_x + 0.5)
            local k, cp = i, 0
            while k < e do
                cp, k = codepoint(text, k, e)
                local glyph = RenderText:getGlyph(face, cp, false)
                if glyph then
                    if turning then
                        self:blit_turned_glyph(bb, glyph, pen_x + glyph.l, baseline - glyph.t, color, rgb)
                    else
                        self:blit_glyph(bb, glyph, pen_x + glyph.l, baseline - glyph.t, color, rgb)
                    end
                    pen_x = pen_x + glyph.ax
                end
            end
        end
        i, line = e + 1, line + 1
    end
end

-- Paints one element, clipped to the current clip rect, turned when it
-- is turned. In rough mode its ink is black and its fill is left out.
-- Returns true when a picture element's picture (not its outline) was
-- painted inside the clip rect.
function Renderer:draw_element(bb, el, view)
    local t = el.type
    if t == "image" then
        if self.images and self.images:draw(bb, el, view, self) then
            self.pictures = self.pictures + 1
            return true
        end
        return false
    end
    local angle = Ink.angle(el)
    if angle then
        self:begin_turn(el, view, angle)
        self:paint_element(bb, el, view, t)
        self.turning = false
        return
    end
    self:paint_element(bb, el, view, t)
end

-- Paints one element other than a picture (draw_element).
function Renderer:paint_element(bb, el, view, t)
    local rough = self.rough
    local color = rough and Renderer.BLACK or self:color(el.strokeColor, el.opacity)
    if t == "frame" then
        self:draw_frame(bb, el, view)
        return
    end
    if t == "text" then
        self:draw_text(bb, el, view, color)
        return
    end
    local w = t == "freedraw" and self:pen_width(el.strokeWidth, view.scale)
        or self:pixel_width(el.strokeWidth, view.scale)
    local fill = el.backgroundColor
    local highlight = t == "rectangle" and Highlights.is(el)
    if not rough and fill and fill ~= "transparent" and Style.applies(t, "backgroundColor") then
        if highlight and not self.turning then
            self:multiply_rect(bb, el, view, self:color(fill))
        else
            self:draw_fill(bb, el, view, self:color(fill, el.opacity))
        end
    end
    -- A highlight of the book is its fill alone: no outline.
    if highlight then
        return
    end
    local style = el.strokeStyle
    if (style == "dashed" or style == "dotted") and Style.applies(t, "strokeStyle") then
        self:draw_broken(bb, el, view, w, color)
        if t == "arrow" then
            self:draw_arrowheads(bb, el, view, w, color)
        end
        return
    end
    if t == "freedraw" or t == "line" then
        self:draw_points(bb, el, view, w, color)
    elseif t == "arrow" then
        self:draw_points(bb, el, view, w, color)
        self:draw_arrowheads(bb, el, view, w, color)
    elseif t == "rectangle" then
        self:draw_rectangle(bb, el, view, w, color)
    elseif t == "ellipse" then
        self:draw_ellipse(bb, el, view, w, color)
    elseif t == "diamond" then
        self:draw_diamond(bb, el, view, w, color)
    end
end

-- Clears the screen rect (x, y, w, h) and paints every element of the note
-- that meets it. The rect is cleared to white, or copied from `background`
-- (a screen sized BlitBuffer) when one is given, or left as it is when
-- `background` is Renderer.KEEP (ink over a page in the reader). The page
-- pattern and the document page (backdrop) go under the elements, the
-- page over the pattern. Returns true when anything painted is not black:
-- coloured ink or fills, or a picture or the page painted inside the rect
-- (a picture is colour; its outline is not, nor is a picture that only
-- lies near the rect).
function Renderer:draw(bb, note, view, x, y, w, h, background)
    self:set_clip(x, y, w, h)
    if background == Renderer.KEEP then
        -- Nothing to clear.
    elseif background then
        bb:blitFrom(background, x, y, x, y, w, h)
    else
        raster_fill(self:target_for(bb), x, y, w, h, WHITE_PIXEL, Renderer.WHITE)
    end
    -- A grey pattern is left out of rough frames, whose fast update only
    -- knows black and white; a pattern made of black pixels is in them.
    if self.paper and (not self.rough or self.paper:plain()) then
        self.paper:draw(bb, view, x, y, w, h)
    end
    local colored = self.backdrop ~= nil and self.backdrop:draw(bb, view, self)
    -- Grow the visible box by the widest pen and an arrowhead so thick ink
    -- and heads at the edge show.
    local pad = self:widest(1) / view.scale + Arrowhead.reach()
    local box = Geometry.box_expand(view:screen_rect_to_box(x, y, w, h), pad)
    local hidden = self.hidden
    local found = note:elements_in_box(box, self.found)
    for i = 1, #found do
        local el = found[i]
        if not (hidden and hidden[el.id]) then
            if self:draw_element(bb, el, view) or (el.type ~= "image" and Style.has_color(el)) then
                colored = true
            end
        end
    end
    return colored
end

return Renderer
