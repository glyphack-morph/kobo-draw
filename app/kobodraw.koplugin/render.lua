--[[
Paints note elements into a BlitBuffer for a viewport, clipped to a screen
rectangle. Strokes and outlines are runs of small filled squares
(paintRectRGB32), ellipses are short segments, arrows get Excalidraw's
arrowheads (arrowhead.lua), and text goes through KOReader's glyph cache in
the element's colour.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen

local Arrowhead = require("kobodraw.arrowhead")
local Geometry = require("kobodraw.geometry")
local Ink = require("kobodraw.ink")
local Style = require("kobodraw.style")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min
local segment_stamps = Geometry.segment_stamps

local Renderer = {}
Renderer.__index = Renderer

Renderer.FONT = "cfont"
-- Excalidraw draws a freedraw stroke this many times its strokeWidth wide.
Renderer.PEN_MULTIPLIER = 4.25
Renderer.WHITE = Blitbuffer.ColorRGB32(0xFF, 0xFF, 0xFF, 0xFF)

-- opts: width_multiplier (device pixels per strokeWidth unit at zoom 1 for
-- shapes, lines and arrows) and pen_multiplier (the same for pen strokes).
function Renderer.new(opts)
    return setmetatable({
        width_multiplier = opts.width_multiplier or 2,
        pen_multiplier = opts.pen_multiplier or Renderer.PEN_MULTIPLIER,
        colors = {},
        stamps = {},
        text_sizes = {},
        line_widths = {},
        -- Ids of elements that draw() leaves out, as a set, or nil.
        hidden = nil,
        -- Optional page pattern painter: paper:draw(bb, view, x, y, w, h)
        -- paints lines, a grid or dots into the cleared rect.
        paper = nil,
        -- Optional image painter: images:draw(bb, el, view, renderer)
        -- paints one image element inside the renderer's clip rect.
        images = nil,
        -- True while fast drag frames are painted: the page pattern is left
        -- out and painters may draw a cheaper stand-in.
        rough = false,
        -- Clip rect used by the stamp painter: x, y, w, h.
        cx = 0, cy = 0, cw = 0, ch = 0,
    }, Renderer)
end

-- Cached ColorRGB32 for a "#rrggbb" string. An `opacity` under 100 mixes
-- the colour with white by that share.
function Renderer:color(hex, opacity)
    local share = max(0, min(100, tonumber(opacity) or 100))
    local key = share == 100 and hex or (tostring(hex) .. "@" .. share)
    local c = self.colors[key]
    if c then
        return c
    end
    local r, g, b = (hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then
        r, g, b = "1e", "1e", "1e"
    end
    local function mixed(v)
        return floor(255 - (255 - tonumber(v, 16)) * share / 100 + 0.5)
    end
    c = Blitbuffer.ColorRGB32(mixed(r), mixed(g), mixed(b), 0xFF)
    self.colors[key] = c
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
end

-- Paints a thick segment between two screen points as square stamps of
-- side `w`, clipped to the clip rect. With `continued` the start point was
-- painted by the segment before it and is not painted again.
function Renderer:segment(bb, x1, y1, x2, y2, w, color, continued)
    local cx1, cy1 = self.cx, self.cy
    local cx2, cy2 = cx1 + self.cw, cy1 + self.ch
    -- A segment that lies wholly outside the clip rect paints nothing.
    if (x1 < cx1 - w and x2 < cx1 - w) or (x1 > cx2 + w and x2 > cx2 + w)
        or (y1 < cy1 - w and y2 < cy1 - w) or (y1 > cy2 + w and y2 > cy2 + w) then
        return
    end
    local out = self.stamps
    local n = segment_stamps(x1, y1, x2, y2, w, out, continued)
    for i = 1, n do
        local sx, sy = out[2 * i - 1], out[2 * i]
        local ax, ay = max(sx, cx1), max(sy, cy1)
        local bx, by = min(sx + w, cx2), min(sy + w, cy2)
        if bx > ax and by > ay then
            bb:paintRectRGB32(ax, ay, bx - ax, by - ay, color)
        end
    end
end

-- Paints an axis aligned filled rect clipped to the clip rect.
function Renderer:fill(bb, x, y, w, h, color)
    local rx, ry, rw, rh = Geometry.rect_clip(x, y, w, h, self.cx, self.cy, self.cw, self.ch)
    if not rx then
        return
    end
    bb:paintRectRGB32(rx, ry, rw, rh, color)
end

-- Paints the polyline of a freedraw, line or arrow. Returns the screen
-- points of its last segment: start x, y and end x, y.
function Renderer:draw_points(bb, el, view, w, color)
    local pts = el.points
    local scale = view.scale
    local ox, oy = (el.x - view.x) * scale, (el.y - view.y) * scale
    local lx, ly = ox + pts[1][1] * scale, oy + pts[1][2] * scale
    local x0, y0 = lx, ly
    self:segment(bb, lx, ly, lx, ly, w, color)
    for i = 2, #pts do
        local p = pts[i]
        local qx, qy = ox + p[1] * scale, oy + p[2] * scale
        self:segment(bb, lx, ly, qx, qy, w, color, true)
        x0, y0 = lx, ly
        lx, ly = qx, qy
    end
    return x0, y0, lx, ly
end

function Renderer:draw_rectangle(bb, el, view, w, color)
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

-- Draws a flat list x1, y1, x2, y2, ... of screen points as joined
-- segments.
function Renderer:draw_outline(bb, flat, w, color)
    for i = 1, #flat - 3, 2 do
        self:segment(bb, flat[i], flat[i + 1], flat[i + 2], flat[i + 3], w, color, i > 1)
    end
end

function Renderer:draw_ellipse(bb, el, view, w, color)
    local x, y = view:to_screen(el.x, el.y)
    self:draw_outline(bb, Geometry.ellipse_points(x, y, el.width * view.scale, el.height * view.scale), w, color)
end

function Renderer:draw_diamond(bb, el, view, w, color)
    local x, y = view:to_screen(el.x, el.y)
    self:draw_outline(bb, Geometry.diamond_points(x, y, el.width * view.scale, el.height * view.scale), w, color)
end

-- Screen points of an element's outline as a flat list x1, y1, x2, y2,
-- ...: the sides of a box shape or the points of a line or arrow.
function Renderer:outline_points(el, view)
    local t = el.type
    local scale = view.scale
    local x, y = view:to_screen(el.x, el.y)
    if t == "ellipse" then
        return Geometry.ellipse_points(x, y, el.width * scale, el.height * scale)
    end
    if t == "diamond" then
        return Geometry.diamond_points(x, y, el.width * scale, el.height * scale)
    end
    if t == "rectangle" then
        local x2, y2 = x + el.width * scale, y + el.height * scale
        return { x, y, x2, y, x2, y2, x, y2, x, y }
    end
    local flat = {}
    for i, p in ipairs(el.points) do
        flat[2 * i - 1], flat[2 * i] = x + p[1] * scale, y + p[2] * scale
    end
    return flat
end

-- Paints an element's outline as dashes or dots. Returns the screen points
-- of its last side: start x, y and end x, y.
function Renderer:draw_broken(bb, el, view, w, color)
    local flat = self:outline_points(el, view)
    local on, off = 8 * view.scale, 6 * view.scale + w
    if el.strokeStyle == "dotted" then
        on, off = 1, 4 * view.scale + 2 * w
    end
    local d = Geometry.dashes(flat, on, off)
    for i = 1, #d - 3, 4 do
        self:segment(bb, d[i], d[i + 1], d[i + 2], d[i + 3], w, color)
    end
    local n = #flat
    return flat[n - 3], flat[n - 2], flat[n - 1], flat[n]
end

-- Fills the inside of a rectangle, diamond or ellipse with one colour.
-- Only the rows inside the clip rect are painted.
function Renderer:draw_fill(bb, el, view, color)
    local x, y = view:to_screen(el.x, el.y)
    local w, h = el.width * view.scale, el.height * view.scale
    if el.type == "rectangle" then
        self:fill(bb, floor(x), floor(y), floor(w + 0.5), floor(h + 0.5), color)
        return
    end
    local first = max(floor(y), self.cy)
    local last = min(floor(y + h), self.cy + self.ch - 1)
    for row = first, last do
        local sx, len = Geometry.shape_span(el.type, x, y, w, h, row + 0.5)
        if sx and len >= 1 then
            self:fill(bb, floor(sx), row, floor(len + 0.5), 1, color)
        end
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
    local xs = {}
    for row = first, last do
        local py = row + 0.5
        local k = 0
        local jx, jy = flat[2 * n - 1], flat[2 * n]
        for i = 1, n do
            local ix, iy = flat[2 * i - 1], flat[2 * i]
            if (iy > py) ~= (jy > py) then
                k = k + 1
                xs[k] = ix + (py - iy) * (jx - ix) / (jy - iy)
            end
            jx, jy = ix, iy
        end
        for i = k + 1, #xs do
            xs[i] = nil
        end
        table.sort(xs)
        for i = 1, k - 1, 2 do
            local x1, x2 = floor(xs[i] + 0.5), floor(xs[i + 1] + 0.5)
            if x2 > x1 then
                self:fill(bb, x1, row, x2 - x1, 1, color)
            end
        end
    end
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
    local function screen(flat)
        local out = {}
        for i = 1, #flat, 2 do
            out[i], out[i + 1] = ox + flat[i] * scale, oy + flat[i + 1] * scale
        end
        return out
    end
    if shape.lines then
        local l = screen(shape.lines)
        for i = 1, #l - 3, 4 do
            self:segment(bb, l[i], l[i + 1], l[i + 2], l[i + 3], w, color)
        end
        return
    end
    local outline
    if shape.diameter then
        local d = max(shape.diameter, 1) * scale
        outline = Geometry.ellipse_points(ox + shape.cx * scale - d / 2, oy + shape.cy * scale - d / 2, d, d)
    else
        outline = screen(shape.points)
        outline[#outline + 1], outline[#outline + 2] = outline[1], outline[2]
    end
    self:fill_polygon(bb, outline, shape.outline and Renderer.WHITE or color)
    self:draw_outline(bb, outline, w, color)
end

-- Paints both arrowheads of an arrow.
function Renderer:draw_arrowheads(bb, el, view, w, color)
    self:draw_arrowhead(bb, el, "start", view, w, color)
    self:draw_arrowhead(bb, el, "end", view, w, color)
end

-- The screen itself as a view: scene units are screen pixels.
local SCREEN_VIEW = { x = 0, y = 0, scale = 1 }

-- Paints a short horizontal arrow across the box (x, y, w, h) with one
-- arrowhead at its "start" (left) or "end" (right), at Excalidraw's size
-- for stroke width 1: a sample for the style panel. `kind` "none" draws
-- the bare line.
function Renderer:draw_arrow_sample(bb, kind, position, x, y, w, h, color)
    local margin = floor(w * 0.15)
    local el = {
        type = "arrow", x = x + margin, y = y + floor(h / 2), strokeWidth = 1,
        points = { { 0, 0 }, { w - 2 * margin, 0 } },
        startArrowhead = position == "start" and kind or nil,
        endArrowhead = position == "end" and kind or nil,
    }
    local pw = self:pixel_width(1, 1)
    self:draw_points(bb, el, SCREEN_VIEW, pw, color)
    self:draw_arrowhead(bb, el, position, SCREEN_VIEW, pw, color)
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

-- Iterates the code points of a UTF-8 string.
local function codepoints(s)
    local i, n = 1, #s
    return function()
        if i > n then
            return nil
        end
        local c = s:byte(i)
        local len, cp
        if c < 0x80 then len, cp = 1, c
        elseif c >= 0xF0 then len, cp = 4, c % 0x08
        elseif c >= 0xE0 then len, cp = 3, c % 0x10
        elseif c >= 0xC0 then len, cp = 2, c % 0x20
        else len, cp = 1, 0xFFFD end
        for k = 1, len - 1 do
            local b = s:byte(i + k) or 0x80
            cp = cp * 64 + (b % 0x40)
        end
        i = i + len
        return cp
    end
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

-- Width in screen pixels of a line drawn glyph by glyph with a face.
local function glyph_run_width(face, line)
    local w = 0
    for cp in codepoints(line) do
        local glyph = RenderText:getGlyph(face, cp, false)
        if glyph then
            w = w + glyph.ax
        end
    end
    return w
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

function Renderer:draw_text(bb, el, view, color)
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
    for i, line in ipairs(split_lines(el.text)) do
        local baseline = floor(y + (i - 1) * line_h + (line_h - px) / 2 + ascender + 0.5)
        local line_x = x
        if share > 0 then
            line_x = x - glyph_run_width(face, line) * share
        end
        local pen_x = floor(line_x + 0.5)
        for cp in codepoints(line) do
            local glyph = RenderText:getGlyph(face, cp, false)
            if glyph then
                self:blit_glyph(bb, glyph, pen_x + glyph.l, baseline - glyph.t, color, rgb)
                pen_x = pen_x + glyph.ax
            end
        end
    end
end

-- Paints one element, clipped to the current clip rect.
function Renderer:draw_element(bb, el, view)
    local t = el.type
    if t == "image" then
        if self.images then
            self.images:draw(bb, el, view, self)
        end
        return
    end
    local color = self:color(el.strokeColor, el.opacity)
    if t == "text" then
        self:draw_text(bb, el, view, color)
        return
    end
    local w = t == "freedraw" and self:pen_width(el.strokeWidth, view.scale)
        or self:pixel_width(el.strokeWidth, view.scale)
    local fill = el.backgroundColor
    if fill and fill ~= "transparent" and Style.applies(t, "backgroundColor") then
        self:draw_fill(bb, el, view, self:color(fill, el.opacity))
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
-- (a screen sized BlitBuffer) when one is given. Returns true when any
-- painted element is not black.
function Renderer:draw(bb, note, view, x, y, w, h, background)
    self:set_clip(x, y, w, h)
    if background then
        bb:blitFrom(background, x, y, x, y, w, h)
    else
        bb:paintRectRGB32(x, y, w, h, Renderer.WHITE)
    end
    if self.paper and not self.rough then
        self.paper:draw(bb, view, x, y, w, h)
    end
    -- Grow the visible box by the widest pen so thick ink at the edge shows.
    local pad = self:widest(1) / view.scale + Ink.ARROW_HEAD
    local box = Geometry.box_expand(view:screen_rect_to_box(x, y, w, h), pad)
    local colored = false
    local hidden = self.hidden
    for __, el in ipairs(note:elements_in_box(box)) do
        if not (hidden and hidden[el.id]) then
            self:draw_element(bb, el, view)
            if Style.has_color(el) then
                colored = true
            end
        end
    end
    return colored
end

return Renderer
